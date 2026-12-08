# Shakti-C AISS overlay

This directory tracks the AISS changes made on top of the upstream Shakti-C
clone. The full 543 MB clone (with its own `.git` and build outputs) is not
vendored into this repository; only the changed and new source files are kept
here as an overlay.

## Base

- Upstream: <https://gitlab.com/shaktiproject/cores/c-class.git>
- Tag: `6.2.0`
- Commit: `355f2b523cce9bde780e6cba87ac134097e7d037`

## Apply

From the repository root:

```bash
git clone https://gitlab.com/shaktiproject/cores/c-class.git shakti-c
git -C shakti-c checkout 355f2b523cce9bde780e6cba87ac134097e7d037
cp -a hardware/aiss/shakti-c/overlay/. shakti-c/
```

The overlay contains:

```text
boot/Makefile
src/aiss.bsv
src/aiss.defines
src/decoder.bsv
src/fpu/bsv_float/fpu_fm_add_sub.bsv
src/stage3.bsv
src/stage5.bsv
test_soc/c64_c32/Soc.bsv
test_soc/c64_c32/Soc.defines
```

`src/aiss.bsv` and `src/aiss.defines` are new; the other files are the
upstream versions with the AISS integration applied. The bare-metal AISS test
is `hardware/aiss/test/aiss_shakti_test.c`.

## Build and run

```bash
cd shakti-c
export PATH=$PWD/.tools:/opt/homebrew/Cellar/bsc/2026.07.1_1/bin:$PATH
source .venv/bin/activate
gmake -j8 generate_verilog
gmake -j8 link_verilator
```

If BSC does not notice an AISS edit, remove the stale intermediates and
regenerate:

```bash
rm -f build/hw/intermediate/{aiss,Soc,DebugSoc,TbSoc}.bo \
      build/hw/intermediate/{aiss,Soc,DebugSoc,TbSoc}.ba \
      build/hw/verilog/{mkaiss,mkSoc,mkTbSoc,mkDebugSoc}.v
gmake -j8 generate_verilog
gmake -j8 link_verilator
```

Build the test image from the repository root:

```bash
riscv64-unknown-elf-gcc -std=gnu11 -DCUSTOM -fno-builtin \
    -march=rv64imafdc -mabi=lp64d -mcmodel=medany -mno-relax \
    -ffp-contract=off -O2 -nostdlib -static \
    -T shakti-c/benchmarks/common/link.ld \
    shakti-c/benchmarks/common/crt.S \
    shakti-c/benchmarks/common/syscalls.c \
    hardware/aiss/test/aiss_shakti_test.c \
    -o /tmp/aiss_shakti_test.elf
elf2hex 8 4194304 /tmp/aiss_shakti_test.elf 2147483648 > shakti-c/bin/code.mem
cd shakti-c/bin
timeout 30 ./out
```

The UART output is written to `shakti-c/bin/app_log`; success ends with
`AISS PASS`. The `code.mem:4194304: $readmem file ended before specified final
address` warning is harmless.

## Current ABI

The compiler writes a six-word descriptor `[A, B, OUT, N or M, K, N2]` at
`sp-4096`, points `x29/t4` at it, and executes a descriptor-pointer `custom-0`
word (`funct3=op`, `rs1=t4`, `rd=0`, `rs2=0`). The hardware decodes it as an
AISS MMIO store at `0x30000 + op*8` (`AISSBase=0x30000`).

Current encodings: `ai.add=0x140e800b`, `ai.relu=0x140e900b`,
`ai.mul=0x140ea00b`, `ai.matmul=0x140eb00b`. The older fixed-register
`0x14730e0b` form is historical and is not used by this overlay.
