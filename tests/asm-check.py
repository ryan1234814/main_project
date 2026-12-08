#!/usr/bin/env python3
"""tests/asm-check.py — verify the generated .s files, not just their results.

For every demo this checks the -O1 (hardware) assembly against the .aiir it was
compiled from and against the descriptor ABI, using llvm-mc (built with the XAi
extension) as an independent encoding oracle:

  1. op sequence   - the descriptor .word directives, in order, match the .aiir
  2. encoding      - every word equals llvm-mc's ai.<op> x0, t4, x0 encoding
  3. bit fields    - opcode 0x0B, funct7 0x0A, funct3 per op, rd=0, rs1=t4, rs2=0
  4. descriptor    - t4 points at sp-4096 and the six words are
                     [A, B, OUT, N or M, K, N2] for the declared tensor shapes
  5. operands      - A/B/OUT pointers match the .aiir operands and stack slots
  6. .data table   - the weak demo_operands table matches the `; @operands:` line
  7. -O0 purity    - the software file contains no custom AI word at all

Exit status is non-zero if any demo fails any check.
"""
import os
import re
import struct
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MC = os.path.join(ROOT, 'llvm-build', 'bin', 'llvm-mc')
DESC_SLOT = 4096

FUNCT3 = {'add': 0, 'relu': 1, 'mul': 2, 'matmul': 3}
OP_BY_F3 = {v: k for k, v in FUNCT3.items()}
MNEMONIC = {  # descriptor form: ai.<op> rd, desc, rs2
    'add': 'ai.add x0, t4, x0',
    'relu': 'ai.relu x0, t4, x0',
    'mul': 'ai.mul x0, t4, x0',
    'matmul': 'ai.matmul x0, t4, x0',
}


def f32(x):
    return struct.unpack('<f', struct.pack('<f', float(x)))[0]


def tensor_slot(t):
    return 16 + 64 * (t - 2)


def arg_ref(t):
    if t == 0:
        return ('addr', 'a0', 0)
    if t == 1:
        return ('addr', 'a1', 0)
    return ('addr', 'sp', -tensor_slot(t))


def llvm_encodings():
    """Ask the patched LLVM for the byte encoding of each descriptor AI op."""
    enc = {}
    for op, txt in MNEMONIC.items():
        r = subprocess.run([MC, '-triple', 'riscv64', '-mattr=+xai', '-show-encoding'],
                           input=txt + '\n', capture_output=True, text=True)
        m = re.search(r'encoding: \[(0x[0-9a-f]{2}, *){3}0x[0-9a-f]{2}\]', r.stdout)
        if not m:
            raise SystemExit('llvm-mc did not encode %r:\n%s' % (txt, r.stdout + r.stderr))
        raw = re.findall(r'0x([0-9a-f]{2})', m.group(0))
        b = [int(x, 16) for x in raw]                       # little-endian bytes
        enc[op] = b[0] | b[1] << 8 | b[2] << 16 | b[3] << 24
    return enc


def parse_aiir(path):
    """Return (operands, ops, shapes) where ops is [(dst, op, args, out_dims)]."""
    operands, ops, shapes = None, [], {}
    for raw in open(path):
        m = re.match(r'\s*;\s*@operands:\s*0x[0-9a-f]+((?:\s+-?[\d.]+)+)', raw)
        if m:
            operands = [float(t) for t in m.group(1).split()]
            continue
        m = re.match(r'\s*ai\.func\s+@\w+\((.*?)\)\s*->', raw)
        if m:
            for i, txt in enumerate(re.findall(r'tensor<([^>]*)>', m.group(1))):
                shapes[i] = [int(p) for p in txt.split('x')[:-1] if p.isdigit()]
            continue
        m = re.match(r'\s*%(\d+)\s*=\s*"ai\.(\w+)"\(([^)]*)\)\s*:\s*\(([^)]*)\)\s*->'
                     r'\s*tensor<([^>]*)>', raw)
        if m:
            dst, op, argtxt, intxt, outtxt = m.groups()
            args = [int(x) for x in re.findall(r'%(\d+)', argtxt)]
            ins = [[int(p) for p in t.split('x')[:-1] if p.isdigit()]
                   for t in re.findall(r'tensor<([^>]*)>', intxt)]
            out = [int(p) for p in outtxt.split('x')[:-1] if p.isdigit()]
            for i, d in zip(args, ins):
                shapes.setdefault(i, d)
            shapes[int(dst)] = out
            ops.append((int(dst), op, args, out))
    return operands, ops, shapes


def numel(dims):
    n = 1
    for d in dims:
        n *= d
    return n


def track_calls(lines):
    """Abstract-interpret the six-slot descriptor setup before each .word.

    Returns [(line_number, comment, word, regs, desc)] snapshots at each custom
    AI word.  Register values are ('imm', value) or ('addr', base, offset);
    descriptor values are the same, keyed by byte offset from t4.
    """
    regs, desc, calls = {}, {}, []
    for no, ln in enumerate(lines, 1):
        code = ln.split('#')[0].rstrip()
        m = re.match(r'\s*li\s+(t\d),\s*(-?\d+)', code)
        if m:
            regs[m.group(1)] = ('imm', int(m.group(2)))
            continue
        m = re.match(r'\s*mv\s+(t\d),\s*(a\d|t\d|sp)', code)
        if m:
            src = m.group(2)
            if src.startswith('a') or src == 'sp':
                regs[m.group(1)] = ('addr', src, 0)
            else:
                regs[m.group(1)] = regs.get(src, ('unknown', src))
            continue
        m = re.match(r'\s*addi\s+(t\d),\s*(sp|a\d|t\d),\s*(-?\d+)', code)
        if m:
            regs[m.group(1)] = ('addr', m.group(2), int(m.group(3)))
            continue
        m = re.match(r'\s*add\s+(t\d),\s*(sp|a\d|t\d),\s*(t\d)', code)
        if m:
            src = regs.get(m.group(3))
            if src and src[0] == 'imm':
                regs[m.group(1)] = ('addr', m.group(2), src[1])
            else:
                regs[m.group(1)] = ('unknown', m.group(3))
            continue
        m = re.match(r'\s*sd\s+(t\d),\s*(-?\d+)\(t4\)', code)
        if m:
            desc[int(m.group(2))] = regs.get(m.group(1), ('unknown', m.group(1)))
            continue
        m = re.match(r'\s*\.word\s+(0x[0-9a-f]+)\s*#\s*(.*)', ln)
        if m and int(m.group(1), 16) & 0x7f == 0x0B:      # a custom-0 AI word only
            calls.append((no, m.group(2).strip(), int(m.group(1), 16),
                          dict(regs), dict(desc)))
            desc = {}
    return calls


def check_demo(name, enc):
    operands, ops, shapes = parse_aiir(os.path.join(ROOT, 'demos', name + '.aiir'))
    hw_path = os.path.join(ROOT, 'build', name + '.kernel.s')
    sw_path = os.path.join(ROOT, 'build', name + '_sw.kernel.s')
    hw = open(hw_path).read()
    problems = []

    calls = track_calls(hw.splitlines())
    got_ops = [OP_BY_F3.get(word >> 12 & 7, '?') for _, _, word, _, _ in calls]
    if got_ops != [op for _, op, _, _ in ops]:
        problems.append('op sequence %s != .aiir %s'
                        % (got_ops, [o[1] for o in ops]))
        return problems, len(calls)

    for idx, ((line_no, cmt, word, regs, desc), (dst, ai_op, args, out_dims)) in \
            enumerate(zip(calls, ops), 1):
        op = ai_op
        # --- 2. encoding cross-checked against llvm-mc ---------------------
        if word != enc[op]:
            problems.append('%s: .word 0x%08x but llvm-mc says 0x%08x'
                            % (op, word, enc[op]))
        # --- 3. individual bit fields --------------------------------------
        fields = dict(opcode=word & 0x7f, rd=(word >> 7) & 31, rs1=(word >> 15) & 31,
                      rs2=(word >> 20) & 31, funct3=(word >> 12) & 7, funct7=(word >> 25) & 0x7f)
        want = dict(opcode=0x0B, funct7=0x0A, funct3=FUNCT3[op], rd=0, rs1=29, rs2=0)
        for k, v in want.items():
            if fields[k] != v:
                problems.append('%s (line %d): %s=%d expected %d'
                                % (op, line_no, k, fields[k], v))
        # --- 4. trailing comment -------------------------------------------
        cm = re.match(r'(?:ai\.)?([a-z]+)\s+desc=t4$', cmt)
        if not cm or cm.group(1) != op:
            problems.append('%s (line %d): misleading comment %r' % (op, line_no, cmt))

        # --- 5. descriptor pointer and six words ---------------------------
        if regs.get('t4') != ('addr', 'sp', -DESC_SLOT):
            problems.append('%s (line %d): t4 is %r, expected sp-%d'
                            % (op, line_no, regs.get('t4'), DESC_SLOT))
        want_desc = {0: arg_ref(args[0]), 16: ('addr', 'sp', -tensor_slot(dst))}
        if op == 'relu':
            want_desc[8] = ('imm', 0)
        else:
            want_desc[8] = arg_ref(args[1])
        if op == 'matmul':
            M, N = out_dims
            K = numel(shapes.get(args[0], [1])) // (M or 1)
            want_desc.update({24: ('imm', M), 32: ('imm', K), 40: ('imm', N)})
        else:
            n = numel(out_dims)
            want_desc.update({24: ('imm', n), 32: ('imm', 0), 40: ('imm', 0)})
        for off in sorted(want_desc):
            got = desc.get(off)
            if got != want_desc[off]:
                problems.append('%s (line %d): desc+%d is %r, expected %r'
                                % (op, line_no, off, got, want_desc[off]))
        if desc.get(0) == desc.get(16):
            problems.append('%s (line %d): srcA and dst are the same slot'
                            % (op, line_no))

    # --- 6. operand override table -----------------------------------------
    table = re.search(r'demo_operands:\s*\n\s*\.word\s+(0x[0-9a-f]+)\s*\n'
                      r'\s*\.word\s+(\d+)\s*\n((?:\s*\.float\s+\S+\n)*)', hw)
    if operands:
        if not table:
            problems.append('; @operands: given but no demo_operands table emitted')
        else:
            magic, cnt, body = table.group(1), int(table.group(2)), table.group(3)
            vals = [float(v) for v in re.findall(r'\.float\s+(-?[\d.eE+-]+)', body)]
            if int(magic, 16) != 0x444F5031:
                problems.append('table magic %s != 0x444F5031' % magic)
            if cnt != len(vals) or len(vals) != len(operands):
                problems.append('table count=%d, floats=%d, directive=%d'
                                % (cnt, len(vals), len(operands)))
            for i, (got, want) in enumerate(zip(vals, operands)):
                if f32(got) != f32(want):
                    problems.append('table slot %d: %r != directive %r' % (i, got, want))
            if '.weak' not in hw:
                problems.append('demo_operands is not declared .weak')
            if '.data' not in hw:
                problems.append('no .data section for demo_operands')
    elif table:
        problems.append('demo_operands table emitted without a ; @operands: directive')

    # --- 7. -O0 purity ------------------------------------------------------
    if os.path.exists(sw_path):
        sw = open(sw_path).read()
        for w in re.findall(r'\.word\s+(0x[0-9a-f]{8})', sw):
            word = int(w, 16)
            if word & 0x7f == 0x0B:
                problems.append('-O0 file contains custom AI word %s' % w)
        for op in ('ai.add', 'ai.mul', 'ai.relu', 'ai.matmul'):
            if re.search(r'^\s*%s\s' % op, sw, re.M):
                problems.append('-O0 file contains mnemonic %s' % op)
    else:
        problems.append('no -O0 build present (%s)' % os.path.basename(sw_path))
    return problems, len(calls)


def main():
    if not os.path.exists(MC):
        print('SKIP: llvm-mc not built at %s' % MC)
        return 0
    enc = llvm_encodings()
    print('llvm-mc (+xai) reference encodings: '
          + '  '.join('%s=%s' % (k, hex(v)) for k, v in sorted(enc.items())))
    bad = 0
    demos = sorted((f[:-5] for f in os.listdir(os.path.join(ROOT, 'demos'))
                    if f.endswith('.aiir')), key=lambda s: (len(s), s))
    for name in demos:
        problems, nwords = check_demo(name, enc)
        if problems:
            bad += 1
            print('FAIL: %s (%d AI words)' % (name, nwords))
            for p in problems:
                print('      ', p)
        else:
            print('PASS: %s  %d AI words: encodings, descriptor, operand slots, '
                  'operand table and -O0 purity all check out' % (name, nwords))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
