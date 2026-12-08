#!/usr/bin/env bash
# tests/shakti/run-shakti-tests.sh — run the AISS demo/unit suite on the
# Shakti-C Verilator RTL, not on rvss.
#
#   bash tests/shakti/run-shakti-tests.sh          # 8 demos: -O1 + -O0 parity
#   bash tests/shakti/run-shakti-tests.sh --unit   # + all build/unit/*.aiir
#
# Requires shakti-c/bin/out (make test-shakti checks/builds it separately).
set -u
cd "$(dirname "$0")/../.."
ROOT=$PWD
CROSS=riscv64-unknown-elf-
MARCH="-march=rv64imafdc -mabi=lp64d -mcmodel=medany -mno-relax"
CFLAGS="$MARCH -std=gnu11 -DCUSTOM -fno-builtin -ffp-contract=off -O2 -nostdlib -static"
LDSCRIPT="shakti-c/benchmarks/common/link.ld"
U=build/shakti
mkdir -p "$U"
pass=0; fail=0
ok() { echo "PASS: $1"; pass=$((pass+1)); }
no() { echo "FAIL: $1"; fail=$((fail+1)); }

if [ ! -x shakti-c/bin/out ]; then
    echo "FAIL: shakti-c/bin/out not found; build Shakti-C first"
    exit 1
fi

build_elf () {  # <base> <mode: -O1|-O0> <aiir> <driver.c> <out.elf>
    local base=$1 mode=$2 aiir=$3 drv=$4 elf=$5
    ./ai-compiler "$mode" -o "$U/$base.kernel.s" "$aiir" >/dev/null 2>&1 || return 1
    ${CROSS}gcc $MARCH -c "$U/$base.kernel.s" -o "$U/$base.kernel.o" 2>/dev/null || return 1
    ${CROSS}gcc $CFLAGS -T "$LDSCRIPT" \
        shakti-c/benchmarks/common/crt.S \
        shakti-c/benchmarks/common/syscalls.c \
        "$drv" runtime/runtime_shakti.c \
        "$U/$base.kernel.o" -o "$elf" 2>/dev/null || return 1
}

run_elf () {  # <elf> <log>
    local elf=$1 log=$2
    elf2hex 8 4194304 "$elf" 2147483648 > shakti-c/bin/code.mem || return 1
    rm -f shakti-c/bin/app_log
    (cd shakti-c/bin && timeout 30 ./out >/dev/null 2>&1)
    [ -f shakti-c/bin/app_log ] || return 1
    cp shakti-c/bin/app_log "$log"
}

extract_abc () {  # <log>
    grep -E '^(A \(operand\)|B \(operand\)|OUT \(result\))' "$1" || true
}

echo "############ SHAKTI-C RTL DEMO SUITE ############"
for d in demo1 demo2 demo3 demo4 demo5 demo6 demo7 demo8; do
    o1=$U/${d}_shakti.elf; o0=$U/${d}_shakti_sw.elf
    l1=$U/${d}_shakti.log; l0=$U/${d}_shakti_sw.log
    if ! build_elf "${d}_shakti" -O1 "demos/$d.aiir" runtime/driver.c "$o1"; then
        no "$d build -O1"; continue
    fi
    if ! build_elf "${d}_shakti_sw" -O0 "demos/$d.aiir" runtime/driver.c "$o0"; then
        no "$d build -O0"; continue
    fi
    if ! run_elf "$o1" "$l1"; then no "$d run -O1"; continue; fi
    if ! run_elf "$o0" "$l0"; then no "$d run -O0"; continue; fi

    exp=$(python3 tests/oracle.py --expect "$d")
    got=$(extract_abc "$l1")
    if [ "$got" = "$exp" ]; then
        ok "$d oracle on Shakti-C RTL"
    else
        no "$d oracle on Shakti-C RTL"
        diff -u <(printf '%s\n' "$exp") <(printf '%s\n' "$got") | sed -n '1,20p'
    fi
    hw_out=$(grep '^OUT (result)' "$l1" || true)
    sw_out=$(grep '^OUT (result)' "$l0" || true)
    if [ -n "$hw_out" ] && [ "$hw_out" = "$sw_out" ]; then
        ok "$d -O1 == -O0 on Shakti-C RTL"
    else
        no "$d -O1 == -O0 on Shakti-C RTL"
        echo "  hw: $hw_out"
        echo "  sw: $sw_out"
    fi
done

if [ "${1:-}" = "--unit" ]; then
    echo
    echo "############ SHAKTI-C RTL UNIT CASES ############"
    shopt -s nullglob
    for aiir in build/unit/*.aiir; do
        base=$(basename "$aiir" .aiir)
        o1=$U/unit_${base}_hw.elf; o0=$U/unit_${base}_sw.elf
        l1=$U/unit_${base}_hw.log; l0=$U/unit_${base}_sw.log
        if ! build_elf "unit_${base}_hw" -O1 "$aiir" tests/unit/unit_driver.c "$o1"; then
            no "unit $base build -O1"; continue
        fi
        if ! build_elf "unit_${base}_sw" -O0 "$aiir" tests/unit/unit_driver.c "$o0"; then
            no "unit $base build -O0"; continue
        fi
        if ! run_elf "$o1" "$l1"; then no "unit $base run -O1"; continue; fi
        if ! run_elf "$o0" "$l0"; then no "unit $base run -O0"; continue; fi
        if diff -q <(extract_abc "$l1") <(extract_abc "$l0") >/dev/null; then
            ok "unit $base -O1 == -O0 on Shakti-C RTL"
        else
            no "unit $base -O1 == -O0 on Shakti-C RTL"
            diff -u <(extract_abc "$l1") <(extract_abc "$l0") | sed -n '1,20p'
        fi
    done
fi

echo
echo "============================================================"
echo "SHAKTI-C TEST SUMMARY: $pass PASS, $fail FAIL"
echo "============================================================"
exit $(( fail > 0 ))
