# AISS — a tiny RISC-V AI-instruction compiler + ISA simulator demo

This project demonstrates, end to end, how a **custom set of AI instructions** can be
added to the **Rocket Chip RV64IMAFD** RISC-V ISA, how a **compiler lowers a small
MLIR-style AI dialect** onto those instructions, and how a **RISC-V chip simulator**
executes the result — including the custom instructions on a simulated AI datapath.
The four AI instructions live in the RISC-V **`custom-0`** opcode space, so they never
clash with Rocket's standard RV64IMAFD instructions and run on the same core.

Everything is intentionally **minimal**: two small C programs, a bare-metal runtime,
eight demo kernels, and a Makefile. No LLVM/MLIR install is required to run the demo
(the input language is an MLIR-*flavoured* text IR, parsed by a ~600-line compiler).

> **Current hardware target (2026-12): Shakti-C.** The AISS accelerator has been
> ported from Rocket/Chipyard to **Shakti-C** in Bluespec/BSC, and the Rocket
> implementation has been removed from `hardware/aiss`. `ai-compiler -O1` now
> emits a **descriptor-pointer** custom-0 store (`funct3=op`, `rs1=descriptor`,
> e.g. `0x140e800b` for `ai.add`), not the legacy fixed-register `0x14730e0b`
> form. The authoritative ISA description is `docs/riscv-aiss-spec.md`; the
> Rocket/Chipyard, `rvss`, and LLVM sections below are retained as historical
> project context.

> **LLVM XAi (current):** the same AISS custom-0 extension (`XAi`, `custom-0 0x0B f7 0x0A`) is implemented as a **real LLVM RISC-V backend extension** (`llvm-project/llvm/lib/Target/RISCV/RISCVInstrInfoAI.td`, `IntrinsicsRISCV.td: int_riscv_ai_*`, `llvm-build/bin/clang|llc|llvm-mc --mattr=+xai / -march=rv64gc_xai`). The LLVM intrinsic path now uses the same **descriptor form** as `ai-compiler -O1` (`rd=0`, `rs1=x29`, `rs2=0`) and emits byte-identical `0x140e800b/0x140e900b/0x140ea00b/0x140eb00b`, verified by `llc` + `llvm-mc --show-encoding` and the test suite (see `TEST_RESULTS.md`).

---

## 1. What is in this repo

| File | What it is |
|------|------------|
| `ai-compiler.c` → `ai-compiler` | Compiler: MLIR-style `.aiir` → RISC-V RV64IMAFD assembly. `-O1` emits the **custom AI instructions** as raw `.word` encodings; default (`-O0`) lowers the same AI ops to plain scalar RV64IMAFD loops. |
| `llvm-project/llvm/lib/Target/RISCV/RISCVInstrInfoAI.td` + `llvm/IR/IntrinsicsRISCV.td` → `llvm-build/bin/clang\|llc\|llvm-mc` | **Real LLVM XAi extension** (`-march=rv64gc_xai` / `-mattr=+xai`): descriptor `AI_*_IMPLICIT` (`rd=0`, `rs1=x29`, `rs2=0`, `Uses=[X29]`) via `llvm.riscv.ai.*` intrinsics **and** generic `ai.add t3,t1,t2` forms. Intrinsic path emits byte-identical `0x140e800b`/`0x140e900b`/`0x140ea00b`/`0x140eb00b` as the standalone compiler (verified `llc` → `llvm-mc --show-encoding` → `rvss`). |
| `rvss.c` → `rvss` | RISC-V instruction-set simulator (ISS): decodes and executes the RV64IMAFD unprivileged ISA **plus the 4 custom AI instructions** on a simulated AI unit, using the descriptor MMIO protocol (`0x30000`) and the legacy `case 0x0B` decode. |
| `runtime/crt0.s` | Bare-metal startup (`_start`: set `gp`/`sp`, call `main`). |
| `runtime/riscv64.ld` | Linker script: everything placed in RAM at `0x80000000`, `_stack_top` on top. |
| `runtime/runtime.c` | Semihosting via the `tohost` mailbox: `print_str`, `print_int`, `print_float`, `exit_sim`. |
| `runtime/driver.c` | The bare-metal `main()` shared by all demos: holds the *fallback* input arrays, applies the demo's own `; @operands:` table if there is one, calls the compiled `ai_kernel(A, B, OUT)`, prints the results. |
| `demos/demo1.aiir` | Elementwise chain `relu((A+B)*A)` on 8×f32 → exercises `ai.add`, `ai.mul`, `ai.relu`. |
| `demos/demo2.aiir` | 4×4×f32 matrix multiply → exercises `ai.matmul`. |
| `demos/demo3.aiir` | Tiny MLP layer `relu((W·x) + (W·x))` → exercises `ai.matmul` + `ai.add` + `ai.relu` chained on one datapath. |
| `demos/demo4..8.aiir` | More shapes and op orders: reversed chains, a non-square `2×4 @ 4×2` matmul, and a demo that overrides only `A` (so `B` stays the driver default). Each one names its own operands in its header. |
| `Makefile` | Builds the tools, compiles every demo `.aiir` → `.s` → `.o` → ELF, and runs them on `rvss`; `make test-shakti` runs the same demo/unit suite on Shakti-C RTL. |

---

## 2. Which RISC-V ISA is this? (Shakti-C current; Rocket provenance historical)

This project targets the **Shakti-C** RV64IMAFDC core and the Shakti-C Verilator RTL,
whose unprivileged base ISA is **RV64IMAFD** plus the optional **C** compressed
extension. The demos are built with `-march=rv64imafdc -mabi=lp64d -mcmodel=medany`
for Shakti and with the corresponding RV64IMAFD flags for `rvss`. The `rvss`
simulator executes the same instruction set, so the same compiled kernels run on
both the ISS and the Shakti-C RTL.

The **Rocket Chip** references later in this section and in the appendix are retained
as historical project context; Rocket/Chipyard is no longer the target and its
implementation has been removed from `hardware/aiss`.

The simulator implements the parts of RV64IMAFD that the demos actually use:

* **RV64I** — all base integer instructions used by `riscv64-unknown-elf-gcc -O2`
  bare-metal output: loads/stores, ALU ops, `lui`/`auipc`, shifts, branches, `jal`/`jalr`,
  64-bit and 32-bit (`*W`) forms.
* **M** — `mul/mulh/mulhu/mulhsu/div/divu/rem/remu` (RV64M).
* **A** — atomics are part of the ISA string (Rocket RV64**A**FD); the ISS executes
  `LR/SC` and all `AMO*.{W,D}` functionally on the single hart (`rvss.c:407`).
* **F/D** — FP loads/stores, `fadd/fsub/fmul/fdiv/fsqrt`, FMA, `fmin/fmax`,
  sign-injection, comparisons, conversions, `fmv.x.w/fmv.w.x`, `fclass` — with the
  RV64 **NaN-boxing** rule for 32-bit floats.
* **C (compressed)** is not used by the demo kernels (`.option norvc`), so the same
  `.s` files run on both the ISS and the Shakti-C RTL.

The `rvss` model matches the official Spike user-level ISA for the instructions the
demos use. Shakti-C additionally provides the UART/syscall path in
`shakti-c/benchmarks/common/`; `tests/shakti/run-shakti-tests.sh` links the shared
drivers against that runtime.

### The custom AI instructions use the *custom-0* opcode space

The RISC-V spec reserves the major opcodes **`custom-0` (0x0B)** and `custom-1` (0x2B)
for per-implementation custom extensions. This is the standard mechanism open-source
cores (Shakti, Rocket, BOOM, Spike) use to attach non-standard accelerators. Our **AISS
(AI-instruction Set Sub-extension)** occupies `custom-0` with `funct7 = 0x0A`:

| Instruction | funct3 | Meaning (all f32, element count / dims in integer regs) |
|-------------|--------|----------------------------------------------------------|
| `ai.add`    | 0      | vector add: `dst[i] = srcA[i] + srcB[i]` |
| `ai.relu`   | 1      | vector ReLU: `dst[i] = max(0, srcA[i])` |
| `ai.mul`    | 2      | vector multiply: `dst[i] = srcA[i] * srcB[i]` |
| `ai.matmul` | 3      | matrix multiply: `dst[M×N] = A[M×K] @ B[K×N]` |

**Encoding** (standard R-type layout):

```
31       25 24    20 19    15 14  12 11     7 6      0
[ funct7 ][  rs2  ][  rs1  ][funct3][  rd   ][opcode ]
[ 0x0A   ][    0     ][  x29   ][funct3][   0   ][ 0x0B  ]
```

The current ABI is **descriptor-based**: `rd=0`, `rs1=x29` (`t4`), `rs2=0`, and
`funct3` selects the op. The descriptor is six little-endian 64-bit words at
`sp-4096`: `[A, B, OUT, N or M, K, N2]`. The core reads the descriptor from
`AISSBase + op*8`, with `AISSBase=0x30000`.

**Descriptor convention** (set up by the compiler immediately before each `.word`):

| Word | Role |
|------|------|
| 0 | pointer to source A |
| 1 | pointer to source B |
| 2 | pointer to destination OUT |
| 3 | element count N (add/relu/mul) or matrix M (matmul) |
| 4 | K (matmul; unused otherwise) |
| 5 | N2 (matmul output columns; unused otherwise) |

Example — `ai.matmul` with the descriptor at `sp-4096`, 4×4×4:

```
li   t4, -4096      # x29: descriptor base
add  t4, sp, t4
li   t0, 4          # M
sd   t0, 24(t4)     # descriptor word 3
li   t0, 4          # K
sd   t0, 32(t4)     # descriptor word 4
li   t0, 4          # N2
sd   t0, 40(t4)     # descriptor word 5
.word 0x140eb00b    # custom-0 / funct7=0x0A / funct3=3  ->  ai.matmul
```

(You can see these `.word` encodings in every compiled demo: `make dump-demo1`.)

---

## 3. Custom instructions implemented in the compiler infrastructure

The `ai-compiler` recognizes exactly this op set. Every op has **two lowerings**:
`-O1` → one custom-0 AISS instruction (AI hardware datapath), `-O0` → plain
RV64IMAFD scalar loops (software fallback). Both paths are bit-identical and
tested (see `make test`).

| # | Dialect op | Type | `-O1` (hardware) | `-O0` (software) | Tested by |
|---|------------|------|------------------|------------------|-----------|
| 1 | `"ai.add"` | tensor<8xf32> | `ai.add` (custom-0, f3=0) | `flw`/`fadd.s`/`fsw` loop | demo1, demo3 |
| 2 | `"ai.relu"` | tensor<8xf32> | `ai.relu` (custom-0, f3=1) | `flw`/`flt.s`+select/`fsw` loop | demo1, demo3 |
| 3 | `"ai.mul"` | tensor<8xf32> | `ai.mul` (custom-0, f3=2) | `flw`/`fmul.s`/`fsw` loop | demo1 |
| 4 | `"ai.matmul"` | tensor<4x4xf32> | `ai.matmul` (custom-0, f3=3, M/K/N in t4/t5/t6) | triple-loop with `fmadd.s` accumulation | demo2, demo3 |

**Basic (scalar) ops** the compiler also accepts — the glue needed to build and
feed the custom instructions:

| Dialect op | Lowering |
|------------|----------|
| `arith.constant` (f32) | `li` + `fmv.w.x` into a scalar stack slot |
| `arith.addf` / `arith.mulf` (scalar f32) | `flw`/`fadd.s`·`fmul.s`/`fsw` between stack slots |
| `ai.return` | copy the result tensor slot to `OUT` (`flw`/`fsw` loop) and `ret` |

Structural forms parsed by the frontend: `ai.func @name(...)` with typed
tensor arguments, `"ai.op"(%t) : (type) -> type` calls, and `ai.entry @name`.

The full binary encoding, register ABI, and semantics of the four custom
instructions are specified in `docs/riscv-aiss-spec.md`.

---

## 4. Compiler pipeline

```
                 MLIR-style AI dialect              plain RISC-V assembly
  demos/*.aiir  ─────────────────────▶  build/*.kernel.s  ──▶  gcc  ──▶  ELF  ──▶  rvss
  (ai.add / ai.mul / ai.relu /      ai-compiler                                   (chip simulator:
   ai.matmul, arith.* scalars)      [-O1: .word custom-0                          ISS decodes AISS
                                     [-O0: scalar RV64IMAFD                        ops on the AI unit)

  LLVM IR (.ll)  ──────────────────▶  build/*.s  ──▶  llvm-mc / clang  ──▶  ELF  ──▶  rvss
  llvm.riscv.ai.* intrinsics         llc -march=riscv64 -mattr=+xai               (same AI unit;
                 or ai.add t3,t1,t2    [-march=rv64gc_xai]                         descriptor words
                 or raw .word 0x...    llvm-mc --show-encoding                     0x140e800b... )
```

* **`-O1` (used by the demos)** — each AI op becomes one *custom-0* instruction, i.e. the
  tensor work happens on the simulated AI hardware datapath in a single instruction.
* **`-O0`** — the same AI ops are lowered to ordinary scalar RV64IMAFD loops
  (`flw` / `fadd.s` / `fsw`, `fmadd.s`), which shows the *fallback software path* every
  real custom-extension chip must provide.
* The **basic instructions** needed to implement the custom ones (address arithmetic,
  `li`/`mv` for the register convention, stack slots for intermediate tensors, copy-back
  loops) are ordinary RV64IMAFD instructions emitted by the compiler.

Kernel ABI (produced for every demo): `void ai_kernel(const float *A, const float *B, float *OUT)`.

---

## 5. The chip simulator (`rvss`)

* Loads the RISC-V ELF (own tiny ELF loader, section headers → RAM at `0x80000000`).
* Implements the instruction subset listed in §2 and **the 4 AISS instructions**:
  opcode `0x0B` is decoded and dispatched to the simulated AI unit
  (`ai_vadd`, `ai_vrelu`, `ai_vmul`, `ai_matmul` in `rvss.c`).
* Reads the `tohost` symbol for semihosting after every retired instruction:
  * `tohost[0] = 1` → exit(0)
  * `tohost[0] = 2` → exit(`tohost[1]`)
  * `tohost[0] = 3` → write `tohost[2]` bytes from `tohost[1]` to stdout
* Useful environment switches: `RVSS_AI_TRACE=1` (print every custom AI op's real
  inputs and output as it executes — shows the intermediate results between chained
  ops), `RVSS_TRACE=1` (dump the last 256 instructions on
  abnormal exit), `RVSS_MAX=n` (instruction budget), `RVSS_BRK=0xADDR` (dump all
  registers when PC hits an address).

---

## 6. Demos and expected results

Every demo ships **its own input numbers** on a `; @operands:` comment line at the top of
`demos/demoN.aiir`, next to a verbatim copy of the three lines the demo prints. Those
comments are checked against the real `./rvss` output on every `make test`
(`tests/oracle.py`), so they cannot go stale. `runtime/driver.c` only supplies a *fallback*
pair (`A = [1,-2,3,-4,…,16]`, `B = 2 × identity`) for a kernel that has no line of its own,
e.g. the ad-hoc `my_kernel` in `setup.md`.

```
Demo     A (operand) printed         B (operand) printed         OUT (result) printed
 demo1   2 -3 4 -5 6 -7 8 -9         10 20 30 40 50 60 70 80     24 0 136 0 336 0 624 0
 demo2   1 2 3 4 5 6 7 8             5 0 0 0 0 -2 0 0            5 -4 12 4 25 -12 28 8
 demo3   1 2 3 4 5 6 7 8             3 0 0 0 0 -2 0 0            6 0 6 32 30 0 14 64
 demo4   -1 2 -3 4 -5 6 -7 8         10 20 30 40 50 60 70 80     0 44 0 176 0 396 0 704
 demo5   -11 12 -13 14 -15 16 -17 18 1 2 3 4 5 6 7 8             0 36 0 70 0 112 0 162
 demo6   1 -2 3 -4 5 6 -7 8          2 0 0 0 0 3 0 0             4 0 12 0 10 21 0 40
 demo7   1 2 3 4 5 6 7 8             1 0 2 0 3 0 4 0             30 0 70 0 0 0 0 0
 demo8   10 20 30 -40 -50 -60 70 80  2 0 0 0 0 2 0 0 (fallback)  120 400 900 1600 2500 3480 4900 6400
```

demo2/demo3/demo6 hold a 4×4 tile (16 lanes) in memory but the driver prints 8; demo8 reuses
demo1's kernel on different data. Full per-demo detail: `files.md` §4 and each file's header.

Run them with (see `setup.md` for the full command list):

```bash
make clean && make
make demo1 && make demo2 && make demo3
```

Each demo's `OUT` is the result of **several** operations chained together (e.g.
`demo1 = relu((A+B)*A)`). The default run only prints the final `OUT`. To see every
intermediate vector — the exact inputs and result of each AI instruction, in order —
add `RVSS_AI_TRACE=1`:

```bash
RVSS_AI_TRACE=1 ./rvss build/demo1.elf      # step-by-step add -> mul -> relu
bash tests/unit/show.sh demo1 hw trace      # same, with a labelled banner
```

### Changing any demo's input numbers on the fly

`tests/set-operands.sh` rewrites a demo's `; @operands:` line, rebuilds only that demo,
runs it and cross-checks the new output against the oracle — so the printed `OUT` always
follows the inputs you supply:

```bash
make set-demo1 OPERANDS="1 1 1 1 1 1 1 1 0 0 0 0 0 0 0 0 2 2 2 2 2 2 2 2 0 0 0 0 0 0 0 0"
bash tests/set-operands.sh demo2 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16  1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1
```

Slots 0..15 become `A`, slots 16..31 become `B`; anything you leave out keeps `driver.c`'s
stock value, so `make set-demo8 OPERANDS="10 20 30 -40 -50 -60 70 80"` is a legal partial
override (it replaces A's first 8 lanes only). Values may be negative or fractional
(`-2.5` prints as `-2.500`, exactly like `print_float()`). The tool rewrites the demo's own
header comments from the new effective vectors, so nothing in the `.aiir` or in the test
suite is left describing the old numbers.

`make test` does **not** hardcode the eight demos' numbers any more: the expected `A`, `B`
and `OUT` strings are recomputed from each `.aiir` by `tests/oracle.py --expect <demo>`, so
the suite stays green (and still exact) after an operand change, in both `-O1` and `-O0`
paths.

Editing by hand works exactly as well — the `; @operands:` line is the only one the compiler
reads; the rest is bookkeeping the tool automates:

```bash
# 1. change the numbers in demos/demo1.aiir (slots 0..15 = A, 16..31 = B)
#    ; @operands: 0x444F5031 1 1 1 1 1 1 1 1 ... 2 2 2 2 2 2 2 2 ...
# 2. update the two `A = [...]` / `B = [...]` comment lines next to it, or let the tool do it
# 3. rebuild + run + verify
make build/demo1.elf && make demo1
python3 tests/oracle.py demo1
```

```bash
python3 tests/oracle.py            # check every demo
python3 tests/oracle.py demo4      # check just one
python3 tests/oracle.py --expect demo4   # print what demo4 should output
```

Any header comment line that quotes the previous numbers in prose (for example
`(B = diag(2,3,4,5))` or `lane 5 is 3, not 2`) cannot be regenerated safely, so the tool
either drops a trailing note or lists the line under `review these header lines:` for a
manual edit — it never leaves one silently contradicting the new inputs.

### 5-stage AI pipeline diagram (cycle-accurate model)

`make pipeline-demoN` runs the demo's ELF under `rvss` with `RVSS_PIPELINE_LOG` set, then
`tools/pipeline_diagram.py` **runs a real in-order 5-stage pipeline (IF/ID/EX/MEM/WB)
cycle by cycle** and draws the stage occupancy it observes, to
`build/demoN_pipeline.png`. Every parameter that drives the pipeline is **measured** from
the actual execution (recorded in `build/demoN.pipeline.csv`):

* which AI macro-ops executed, in real order, with their pc + encoding;
* each op's **EX latency = its real datapath work** (element ops for a vector op,
  `M*N*K` MACs for matmul — exactly the scalar-loop iteration count `rvss` runs);
* the **front-end (IF) gap** between consecutive AI ops = the scalar instructions
  `rvss` retired in between.

Pipeline rules are textbook and deterministic: single-issue, in-order, one instruction
per stage per cycle; IF/ID/MEM/WB are 1 cycle, EX is the measured `work` cycles (so a
matmul draws a long EX bar). RAW hazards use **no forwarding across AI results** — an
op writes its tensor to memory and a consumer re-reads it, so a consumer cannot enter
EX until every producer has finished WB; the resulting hold in ID shows as a grey
`stall` bubble. Stalls therefore *emerge* from the dataflow rather than being drawn in.

```bash
make pipeline-demo1        # run under rvss, measure, simulate, render build/demo1_pipeline.png
make pipeline-all          # every demo at once
make demo1                 # trace + results, and writes build/demo1.pipeline.csv
```

Because `rvss` retires one instruction per step and runs an AI op as an atomic scalar
loop, this is a faithful **model** of a 5-stage AI pipeline, not a measurement of real
silicon — the figure is labelled `rvss cycle-accurate model` to say so. (A truly
hardware-measured pipeline would require running the AISS ops on real Rocket RTL, which
stock Rocket cannot do: it traps on the `custom-0` `0x0B` opcode. See the note in the
tool's docstring.) Rendering needs `python3` + `matplotlib`.

### Appendix: what is Chipyard? (the real-Rocket path we evaluated)

The diagram above is a *model*. The only way to get a genuinely **hardware-measured**
pipeline trace of this project's target core would be to run the demo ELF on real Rocket
RTL, and the standard tool for that is **Chipyard**.

**Chipyard** is an open-source, end-to-end framework for designing and evaluating custom
**RISC-V System-on-Chips (SoCs)**, maintained by UC Berkeley's research group (the same
people behind Rocket and BOOM). At its core it is a **generator + integration harness**,
not a single chip: it stitches together a family of open-source hardware IP as git
submodules.

| Component | What it is |
|---|---|
| **Rocket Chip** | An in-order 5-stage RISC-V core (the "reference" soft core) — RV32/RV64, IMAFDC |
| **BOOM** | An out-of-order, superscalar RISC-V core (the high-performance sibling) |
| **CVA6 / "Ariane"** | Another 6-stage in-order core (OpenHW group) |
| **Hwacha / Gemmini** | Vector + systolic-matrix accelerators |
| **FireSim** | Compile your design to an FPGA and run it at near-real speed in the cloud |
| **Chisel / FIRRTL / CIRCT (`firtool`)** | The Scala-based hardware-description language and its compiler down to Verilog |

You pick a config (e.g. `ExampleRocketConfig`), and Chipyard runs a build that:

1. uses **sbt** to compile the Scala/Chisel generator → emits **FIRRTL**,
2. calls **firtool** (CIRCT) to lower FIRRTL → **Verilog**,
3. builds a **Verilator** simulator (or an FPGA/Vivado flow) of that Verilog,
4. runs bare-metal RISC-V ELF binaries on it.

**Why it came up here.** This project targets **Rocket Chip RV64IMAFD** — Rocket *is* the
core Chipyard generates — so Chipyard was the natural tool for a real, cycle-by-cycle
IF/ID/EX/MEM/WB trace. A proof-of-concept was run on this machine and hit two known
rough edges:

* It is a **heavyweight, Linux-first ecosystem** — a large submodule tree plus a `conda`
  environment, and its `build.sbt` couples even a plain Rocket build to FireSim's
  libraries, so you cannot cleanly grab "just Rocket."
* **Stock Rocket only implements standard RISC-V** — it has no idea what this project's
  AISS `custom-0` (`0x0B`) instructions are, so it traps on them. Running the actual AI
  ops would require authoring a Rocket **accelerator** in Chisel and adding it to a
  Chipyard config.

For those reasons the diagrams in this repo use the `rvss` cycle-accurate model rather
than a live Rocket run; a real-hardware trace stays an option if Linux/RISC-V-server
access (and a Chisel accelerator) ever becomes available.

---

## 7. Repository layout

```
.
├── ai-compiler.c        # AI-dialect → RISC-V compiler (one file)
├── rvss.c               # RISC-V RV64IMAFD + AISS simulator (one file)
├── runtime/
│   ├── crt0.s           # startup code
│   ├── riscv64.ld       # linker script (RAM @ 0x80000000)
│   ├── runtime.c        # tohost semihosting (print/exit)
│   └── driver.c         # bare-metal main() for the demos
├── demos/
│   ├── demo1.aiir       # add -> mul -> relu
│   ├── demo2.aiir       # 4×4 matmul
│   ├── demo3.aiir       # tiny MLP layer (composition)
│   └── ... demo8.aiir   # non-square matmul, reversed chains, operand overrides
│                        # each .aiir carries its own `; @operands:` line
├── llvm-project/llvm/lib/Target/RISCV/
│   ├── RISCVInstrInfoAI.td  # XAi extension: AI_*_IMPLICIT (fixed regs) + generic ai.add/mul/relu/matmul
│   ├── RISCVInstrFormats.td # RVInstR base (OPC_CUSTOM_0=0x0B)
│   └── RISCV.td             # +include RISCVInstrInfoAI.td
├── llvm-project/llvm/include/llvm/IR/IntrinsicsRISCV.td # int_riscv_ai_add/relu/mul/matmul
├── llvm-build/bin/clang|llc|llvm-mc|llvm-objdump  # Release RISCV-only build (XAi)
├── Makefile
├── tests/run-tests.sh       # end-to-end demo test suite (make test)
├── tests/set-operands.sh    # change a demo's operands, rebuild, run, verify (make set-demoN)
├── tests/oracle.py          # independent Python model of every demo (--expect, per-demo args)
├── tests/unit/run-unit.sh   # Phase 1+2 per-instruction unit tests (also in make test)
├── tests/unit/unit_driver.c # bare-metal driver for the unit tests
├── tests/unit/ref.c         # independent host reference for the unit tests
├── tools/pipeline_diagram.py # cycle-accurate 5-stage AI pipeline diagram driven by rvss RVSS_PIPELINE_LOG (make pipeline-demoN / pipeline-all)
├── docs/riscv-aiss-spec.md  # AISS custom-0 ISA extension spec (now with XAi LLVM mapping)
├── architecture.md      # Block diagram & microarchitecture specification
├── README.md            # this file
└── setup.md             # exact terminal commands to build & test (now with LLVM build)
```

---

## 8. Notes & limitations

* The demos build with `-march=rv64imafd -mno-relax` and are linked static/bare-metal;
  the simulator executes the full RV64IMAFD set (including A atomics) but not
  compressed (RVC) instructions, which the kernels opt out of via `.option norvc`.
* `print_float` prints fixed-point `d.ddd` (no printf in the freestanding runtime).
* The AI unit is functional (bit-exact f32 add/mul/relu/matmul) but not pipelined —
  it models *what* the datapath computes, not its timing.
* The natural next step — wiring this same dialect through real MLIR/LLVM
  (`custom-0` intrinsic lowering) — is now **implemented** (`XAi` `llvm.riscv.ai.*` + `llc -mattr=+xai` emit byte-identical `.word` to `ai-compiler`; see `TEST_RESULTS.md` §3–4). The `.aiir` syntax was chosen to map 1:1 onto MLIR's `ai` dialect so migration is mechanical.
* Per-instruction correctness is verified by `tests/unit/run-unit.sh`: each custom op is tested **alone** (`ai.add/mul/relu` at N=4/8/16 and again on a 4×4 result type; `ai.matmul` at 1x1x1…4x4x4 and 2x4x2) and in chains, with hardware `-O1` == software `-O0` == an independent host reference, plus `llvm-mc`/`objdump` encoding checks. `make test` runs the demos (102 PASS) and this campaign (35 PASS). See `TEST_RESULTS.md` §9.
