# AISS — AI-instruction Set Sub-extension (custom-0 ISA spec)

A minimal RISC-V **custom extension** for f32 tensor operations. It occupies the
**`custom-0` major opcode (`0x0B`)** with `funct7 = 0x0A`. The current reference
implementation targets **Shakti-C** (Bluespec/BSC); the earlier Rocket/Chipyard
implementation has been removed.

## Instructions

All four operate on **f32** tensors in memory. A single 64-bit descriptor pointer
selects all addresses and dimensions. No memory faults are signalled by the
instruction itself; the accelerator may return an AXI error response.

| funct3 | Mnemonic   | Operation |
|-------:|------------|-----------|
| 0      | `ai.add`   | `dst[i] = A[i] + B[i]` |
| 1      | `ai.relu`  | `dst[i] = max(0, A[i])` |
| 2      | `ai.mul`   | `dst[i] = A[i] * B[i]` |
| 3      | `ai.matmul`| `dst[m,n] = sum_k A[m,k] * B[k,n]` |

## Encoding (R-type)

```
 31       25  24    20  19    15  14  12  11     7  6      0
+-----------+---------+---------+-------+---------+---------+
| funct7    |  rs2    |  rs1    |funct3 |   rd    | opcode  |
| 0x0A      |    0    | desc reg|  op   |    0    |  0x0B   |
+-----------+---------+---------+-------+---------+---------+
```

* `funct7 = 0x0A`, `opcode = 0x0B`, `funct3 = op`.
* `rs1` (bits 19:15) is the integer register containing the 64-bit descriptor
  pointer. The compiler uses `x29`/`t4`, but the hardware reads the encoded
  register number from `inst[19:15]`; any integer register may be used.
* `rd` and `rs2` are zero.
* Encodings emitted by `ai-compiler -O1`:
  * `ai.add`    `0x140e800b`
  * `ai.relu`   `0x140e900b`
  * `ai.mul`    `0x140ea00b`
  * `ai.matmul` `0x140eb00b`

## Descriptor layout

The descriptor is six little-endian 64-bit words:

| Word | Field | Meaning |
|-----:|-------|---------|
| 0 | `A`   | address of source A |
| 1 | `B`   | address of source B (ignored by `ai.relu`) |
| 2 | `OUT` | address of destination |
| 3 | `N` / `M` | element count for elementwise ops; matmul rows M |
| 4 | `K`   | matmul inner dimension K (ignored by elementwise ops) |
| 5 | `N2`  | matmul columns N (ignored by elementwise ops) |

The descriptor must be 8-byte aligned. The compiler places it at `sp - 4096`
and writes it with six `sd` instructions.

## Launch mechanism

The instruction is lowered as an **8-byte store** to an AISS MMIO slave:

```
address = AISSBase + funct3 * 8
AISSBase = 0x0003_0000
AISSEnd  = 0x0003_0FFF
```

The stored value is the descriptor pointer. The AISS slave holds the AXI `B`
response until the accelerator has finished all reads and writes, so the
instruction cannot retire before the operation completes.

### Cache coherence

AISS uses its own AXI master and does not snoop the RISC-V D-cache. The compiler
therefore emits:

1. `fence` before the AISS store, to flush tensor inputs and the descriptor;
2. the AISS store;
3. `fence` after the store, to invalidate stale destination cache lines.

## Semantics

* Arithmetic is IEEE-754 binary32, round-to-nearest-even.
* `ai.matmul` multiplies and accumulates as separate `fmul` and `fadd`
  operations (two roundings), matching the AISS hardware. The compiler's `-O0`
  software fallback may use fused `fmadd.s`; use separate operations or
  `-ffp-contract=off` when bit-exact comparison matters.
* `ai.relu` maps negatives, `-0.0`, and all NaNs to `+0.0`; positive finite
  values and `+inf` are preserved.
* Elementwise operations process `N` elements. Matmul processes `M x K @ K x N`
  with row-major tensors.
* In-place operation is allowed only when `OUT == A` for elementwise ops.
* AXI reads are 8-byte aligned; a 4-byte f32 is selected from the appropriate
  half of the 64-bit beat. AXI writes use `wstrb=0x0F` or `0xF0` accordingly.

## Compiler lowering example

`OUT = relu((A + B) * A)` on 8 elements:

```asm
li      t4, -4096
add     t4, sp, t4        # descriptor at sp-4096
sd      t1, 0(t4)         # A
sd      t2, 8(t4)         # B
sd      t3, 16(t4)        # OUT
li      t5, 8
sd      t5, 24(t4)        # N
sd      x0, 32(t4)        # K
sd      x0, 40(t4)        # N2
fence
.word   0x140e800b        # ai.add, descriptor in t4
fence

li      t4, -4096
add     t4, sp, t4
sd      t1, 0(t4)         # A = previous OUT
sd      t2, 8(t4)         # B = original A
sd      t3, 16(t4)        # next OUT
li      t5, 8
sd      t5, 24(t4)
sd      x0, 32(t4)
sd      x0, 40(t4)
fence
.word   0x140ea00b        # ai.mul, descriptor in t4
fence

li      t4, -4096
add     t4, sp, t4
sd      t1, 0(t4)         # A = previous OUT
sd      x0, 8(t4)         # B unused
sd      t3, 16(t4)        # final OUT
li      t5, 8
sd      t5, 24(t4)
sd      x0, 32(t4)
sd      x0, 40(t4)
fence
.word   0x140e900b        # ai.relu, descriptor in t4
fence
```

The full compiler output is produced by `./ai-compiler -O1 -o out.s demos/demo1.aiir`.

## Shakti-C implementation

* `shakti-c/src/aiss.bsv` — AXI4 slave/master, descriptor fetch, vector add/mul/relu,
  matmul loop, `mkfpu_fm_add_sub#(32,23,8)` datapath, completion/error handling.
* `shakti-c/src/aiss.defines` — AISS MMIO and opcode constants.
* `shakti-c/src/decoder.bsv` — decodes `custom-0`/`funct7=0x0A` as an AISS MMIO store.
* `shakti-c/test_soc/c64_c32/Soc.bsv` — AISS slave at number 6 and AXI master wiring.
* `shakti-c/test_soc/c64_c32/Soc.defines` — AISS/Debug/Trace/Memtrace slave numbering.

The current verification test is `hardware/aiss/test/aiss_shakti_test.c`. It exercises
all four ops plus elementwise and matmul edge cases and ends with `AISS PASS`.

## Verification status

* `gmake generate_verilog`, `gmake link_verilator`, and
  `gmake generate_boot_files` complete successfully for the Shakti-C test SoC.
* `hardware/aiss/test/aiss_shakti_test.c` prints `AISS PASS` under the Verilator
  simulation.
* A compiler-generated `demos/demo1.aiir` kernel was linked against Shakti-C's
  bare-metal startup and produced the expected `OUT` words
  `41c00000 428a0000 43080000 0 43a80000 0 441c0000 0`.
