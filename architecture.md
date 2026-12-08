# System & Hardware Architecture: AISS (AI-Instruction Set Sub-extension)

This document specifies the architectural block diagrams, microarchitectural dataflow, compilation pipeline, and memory subsystem for the **AISS** RISC-V AI acceleration platform.

> **Current implementation (2026-12-09):** the active hardware target is **Shakti-C 6.2.0** in Bluespec/BSC (`shakti-c/src/aiss.bsv`, `shakti-c/test_soc/c64_c32/Soc.bsv`). The compiler writes a six-word descriptor `[A, B, OUT, N or M, K, N2]` at `sp-4096`, points `x29/t4` at it, and executes a descriptor-pointer `custom-0` word (`funct3=op`, `rs1=t4`, `rd=0`, `rs2=0`); the core decodes that as an AISS MMIO store at `0x30000 + op*8`. Current words are `ai.add=0x140e800b`, `ai.relu=0x140e900b`, `ai.mul=0x140ea00b`, `ai.matmul=0x140eb00b`.
>
> The root `rvss` test path models the same descriptor MMIO (and keeps the legacy custom-0 fixed-register decode for historical `.word` tests). **Sections 2–5 below describe the original rvss/Rocket-era microarchitecture and are retained as historical context**; the authoritative current hardware spec is `docs/riscv-aiss-spec.md`, and §6 has been updated to the descriptor ABI.

---

## Table of Contents

1. [High-Level System Architecture](#1-high-level-system-architecture)
2. [Processor & AI Accelerator Microarchitecture](#2-processor--ai-accelerator-microarchitecture)
3. [AI Unit (AISS Datapath) Microarchitecture](#3-ai-unit-aiss-datapath-microarchitecture)
4. [Compiler Pipeline & Dual-Path Lowering Architecture](#4-compiler-pipeline--dual-path-lowering-architecture)
5. [Memory Subsystem & Stack Frame Layout](#5-memory-subsystem--stack-frame-layout)
6. [Instruction Encoding & Register ABI Interface](#6-instruction-encoding--register-abi-interface)
7. [Semihosting & Verification Architecture](#7-semihosting--verification-architecture)

---

## 1. High-Level System Architecture

The system consists of an end-to-end flow spanning a high-level MLIR-style `.aiir` representation, dual-mode lowering in `ai-compiler` (`-O1` AISS descriptor hardware, `-O0` scalar RV64IMAFD software), bare-metal runtime integration, the **Shakti-C** hardware implementation, and the `rvss` ISS used by the root test suite. The current `-O1` path emits a six-word descriptor plus a descriptor-pointer `custom-0` word (`0x140e800b` etc.); the LLVM `XAi` intrinsic path now uses the same descriptor ABI. The earlier Rocket/Chipyard fixed-register path (`0x14730e0b`) is retained only as historical context in §§2–5 and `TEST_RESULTS.md`.
>
> **Verification status (2026-12-09):** `make test` passes 99 demo checks plus 35/35 unit cases on `rvss`; `make test-shakti` passes 35/35 on the Shakti-C Verilator RTL (8 demo oracle checks + 8 `-O1==-O0` checks + 19 unit `-O1==-O0` checks). The RTL runner is `tests/shakti/run-shakti-tests.sh`; the shared drivers are linked against `runtime/runtime_shakti.c` + `shakti-c/benchmarks/common/{crt.S,syscalls.c,link.ld}`.

```
       +-------------------------------------------------------------+
       |                      USER APPLICATION                       |
       |                MLIR-Flavoured AI IR (.aiir)                 |
       |         e.g., demo1.aiir, demo2.aiir, demo3.aiir            |
       +------------------------------+------------------------------+
                                      |
                                      v
       +-------------------------------------------------------------+
       |                     ai-compiler                             |
       |  Lexer, Parser, Stack Allocator, Code Generation Engine     |
       |                                                             |
       |      [ -O1: Hardware Mode ]       [ -O0: Software Fallback ]|
       |     Raw custom-0 (.word) ops       Scalar RV64IMAFD FP loops |
       +------------------------------+------------------------------+
                                      | (Assembly: .kernel.s)
                                      v
       +-------------------------------------------------------------+
       |                   GNU TOOLCHAIN (Bare-Metal)                |
       |           riscv64-unknown-elf-gcc / as / ld                 |
       |  Links: crt0.s + kernel.o + runtime.c + driver.c + ldscript |
       +------------------------------+------------------------------+
                                      | (Bare-metal Static ELF)
                                      v
+===========================================================================+
|                     rvss — RISC-V CHIP SIMULATOR                          |
|                                                                           |
|  +--------------------+    +------------------+    +-------------------+  |
|  |     ELF LOADER     |--->|  RV64 CORE HART  |--->|    tohost HOST    |  |
|  |  Loads PT_LOAD to  |    |  RV64IMAFD Engine |    |    SEMIHOSTING    |  |
|  |   RAM 0x80000000   |    +--------+---------+    |  Stdout / Exit    |  |
|  +--------------------+             |              +---------^---------+  |
|                                     | custom-0               |            |
|                                     | (0x0B)                 |            |
|                            +--------v---------+              |            |
|                            |  SIMULATED AISS  |              |            |
|                            |  AI COPROCESSOR  |              |            |
|                            | add/mul/relu/gemm|              |            |
|                            +--------+---------+              |            |
|                                     |                        |            |
|                               +-----v------+                 |            |
|                               | 8 MB RAM   |-----------------+            |
|                               | 0x80000000 |                              |
|                               +------------+                              |
+===========================================================================+
```

### Mermaid Diagram: System Pipeline

```mermaid
flowchart TD
    subgraph Frontend["Frontend / Compiler Layer"]
        A[".aiir Source (MLIR Dialect)"] --> B["ai-compiler"]
        A2["LLVM IR (.ll) llvm.riscv.ai.*"] --> B2["LLVM llc -march=riscv64 -mattr=+xai<br/>RISCVInstrInfoAI.td XAi (descriptor)"]
        B -->|"-O1 Flag"| C["Custom-0 .word Instructions (AISS)"]
        B -->|"-O0 Flag"| D["Scalar RV64IMAFD Assembly (Fallback)"]
        B2 -.->|"historical fixed-register XAi<br/>x5/x6/x7/x28 (not current)"| C
    end

    subgraph BuildLayer["Toolchain & Packaging Layer"]
        C --> E["riscv64-unknown-elf-gcc"]
        D --> E
        RT["Bare-Metal Runtime<br/>(crt0.s, driver.c, runtime.c, riscv64.ld)"] --> E
        E --> F["Static RISC-V Bare-Metal ELF"]
    end

    subgraph SimLayer["Simulation & Execution Layer (rvss)"]
        F --> G["ELF Loader (PT_LOAD to 0x80000000)"]
        G --> H["Hart Instruction Fetch & PC Control"]
        H --> I["Instruction Decoder"]
        I -->|"Standard RV64IMAFD"| J["RV64 Core Execution Engine"]
        I -->|"custom-0 (0x0B, funct7=0x0A)"| K["AISS AI Coprocessor"]
        J <--> M["Unified RAM Bus (8 MB @ 0x80000000)"]
        K <--> M
        J --> N["tohost Mailbox Semihosting"]
        N --> O["Host stdout / exit_code"]
    end
```

---

## 2. Processor & AI Accelerator Microarchitecture

The execution core models an unprivileged single-hart **Rocket Chip RV64IMAFD** pipeline tightly integrated with an attached **AISS Coprocessor** sharing the unified memory controller.

```
                   +------------------------------------+
                   |          Program Counter (PC)      |
                   +-----------------+------------------+
                                     |
                                     v
                   +------------------------------------+
                   |     Instruction Fetch Unit (IF)    |
                   +-----------------+------------------+
                                     | 32-bit insn
                                     v
                   +------------------------------------+
                   |        Instruction Decoder         |
                   +--------+------------------+--------+
                            |                  |
             Standard RV64  |                  | custom-0 (opcode 0x0B)
             Opcode Path    |                  | funct7 = 0x0A
                            v                  v
    +-----------------------------+      +-------------------------------+
    |      RV64 EXECUTION UNIT    |      |     AISS AI ACCELERATOR       |
    |  - RV64I: ALU, Shift, Branch|      |  - Vector Add Engine (0)      |
    |  - RV64M: Mul / Div Engine  |      |  - Vector ReLU Unit (1)       |
    |  - RV64F/D: IEEE-754 FPU    |      |  - Vector Mul Engine (2)      |
    |    (FMA, NaN-boxing)        |      |  - Systolic/GEMM MatMul (3)   |
    +--------------+--------------+      +---------------+---------------+
                   |                                     |
                   | Read / Write                        | Read / Write
                   v                                     v
    +-----------------------------+      +-------------------------------+
    |       ARCHITECTURAL STATE   |      |      AI ACCELERATOR ABI MAP   |
    |  - Integer Regfile: x0 - x31|      |  - x5  (t0) : VLEN / Count    |
    |  - FP Regfile:      f0 - f31|=====>|  - x6  (t1) : srcA pointer    |
    |  - PC (Program Counter)     |      |  - x7  (t2) : srcB pointer    |
    |                             |      |  - x28 (t3) : dst pointer     |
    +--------------+--------------+      |  - x29 (t4) : MatMul M        |
                   |                     |  - x30 (t5) : MatMul K        |
                   |                     |  - x31 (t6) : MatMul N        |
                   |                     +---------------+---------------+
                   | Load / Store                        | Vector DMA /
                   | Requests                            | Burst Stream
                   v                                     v
    +--------------------------------------------------------------------+
    |                    UNIFIED MEMORY INTERFACE / BUS                  |
    +---------------------------------+----------------------------------+
                                      |
                                      v
    +--------------------------------------------------------------------+
    |                     PHYSICAL RAM (8 MB)                            |
    |                   0x80000000 - 0x807FFFFF                          |
    |  - .text (Code)                                                    |
    |  - .rodata (Constants)                                             |
    |  - .data / .bss (Global Data, tohost/fromhost)                     |
    |  - Program Stack (Grows down from 0x807FFFF0)                      |
    +--------------------------------------------------------------------+
```

### Microarchitecture Highlights:
* **Zero Context Switch Overhead**: The AI unit operates statelessly using standard caller-saved registers (`t0`–`t6`). No extra CSRs or architectural save/restore mechanisms are required across kernel boundaries.
* **Direct Tensor Addressing**: Pointer registers (`t1`, `t2`, `t3`) supply 64-bit absolute RAM addresses directly to the AI datapath, enabling zero-copy tensor compute.
* **IEEE-754 Binary32 Compliance**: All AI operations execute bit-exact single-precision floating point arithmetic adhering to standard rounding semantics.

---

## 3. AI Unit (AISS Datapath) Microarchitecture

The AISS coprocessor houses four functional execution units operating over packed single-precision (f32) vectors and matrices.

```
                              AISS Custom Instruction
                     (opcode=0x0B, funct7=0x0A, funct3=0..3)
                                        |
                 +----------------------+----------------------+
                 |                      |                      |
                 v                      v                      v
            srcA Ptr (x6)          srcB Ptr (x7)          dst Ptr (x28)
                 |                      |                      |
                 |                      |                      |
                 +----------+     +-----+                      |
                            |     |                            |
                            v     v                            |
                     +---------------+                         |
                     |  Memory Load  |                         |
                     | Burst Buffers |                         |
                     +-------+-------+                         |
                             |                                 |
           +-----------------+-----------------+               |
           |                 |                 |               |
           v                 v                 v               |
    +--------------+  +--------------+  +--------------+       |
    | Vector Add   |  | Vector Mul   |  | Vector ReLU  |       |
    | Unit         |  | Unit         |  | Unit         |       |
    | funct3 = 0   |  | funct3 = 2   |  | funct3 = 1   |       |
    | dst = A + B  |  | dst = A * B  |  | dst=max(0,A) |       |
    | (len in x5)  |  | (len in x5)  |  | (len in x5)  |       |
    +-------+------+  +-------+------+  +-------+------+       |
            |                 |                 |              |
            +-----------------+-----------------+              |
                              |                                |
                              v                                |
                     +-----------------+                       |
                     | GEMM / MatMul   |<--- Dims:             |
                     | Systolic Core   |     x29 = M           |
                     | funct3 = 3      |     x30 = K           |
                     | C = A @ B       |     x31 = N           |
                     +--------+--------+                       |
                              |                                |
                              v                                |
                     +-----------------+                       |
                     |  Memory Store   |<----------------------+
                     | Writeback Buffer|
                     +--------+--------+
                              |
                              v
                     RAM (Tightly-Packed f32)
```

### Operation Semantics:

| Instruction | funct3 | Operands / Configuration | Operation Mathematical Definition |
|:---|:---:|:---|:---|
| `ai.add` | `0x0` | `n = x5`, `A = x6`, `B = x7`, `dst = x28` | $\forall i \in [0, n): \text{dst}[i] = A[i] + B[i]$ |
| `ai.relu` | `0x1` | `n = x5`, `A = x6`, `dst = x28` | $\forall i \in [0, n): \text{dst}[i] = \max(0.0, A[i])$ |
| `ai.mul` | `0x2` | `n = x5`, `A = x6`, `B = x7`, `dst = x28` | $\forall i \in [0, n): \text{dst}[i] = A[i] \times B[i]$ |
| `ai.matmul` | `0x3` | $M = \text{x}29, K = \text{x}30, N = \text{x}31$, $A=\text{x}6, B=\text{x}7, \text{dst}=\text{x}28$ | $\forall m \in [0, M), n \in [0, N): \text{dst}[m, n] = \sum_{k=0}^{K-1} A[m, k] \cdot B[k, n]$ |

---

## 4. Compiler Pipeline & Dual-Path Lowering Architecture

The compiler (`ai-compiler.c`) provides a bridge between MLIR tensor dialects and RISC-V machine instructions.

```
                           Input Source File (.aiir)
                          (e.g., demos/demo3.aiir)
                                     |
                                     v
                        +---------------------------+
                        |  Lexer & Parser Frontend  |
                        | - Strips comments         |
                        | - Tracks SSA temps (%0..%t|
                        | - Parses tensor dimensions|
                        +-------------+-------------+
                                      |
                                      v
                        +---------------------------+
                        |  Stack Frame Slot Manager |
                        | - Tensor temps: sp - 16.. |
                        | - Scalar temps: sp - 1024.|
                        +-------------+-------------+
                                      |
                 +--------------------+--------------------+
                 |                                         |
     [-O1 Flag Passed]                         [-O0 Flag (Default)]
                 |                                         |
                 v                                         v
   +---------------------------+             +---------------------------+
   |  AISS Hardware Lowering   |             | Software Fallback Lowering|
   +---------------------------+             +---------------------------+
   | Setup registers:          |             | Emit scalar RV64 loops:   |
   | - li t0, VLEN             |             | - flw fa0, 0(t1)          |
   | - mv/addi t1, srcA        |             | - flw fa1, 0(t2)          |
   | - mv/addi t2, srcB        |             | - fadd.s / fmul.s         |
   | - addi t3, dst            |             | - fmadd.s / fmv.w.x       |
   | - li t4, M / t5, K / t6, N|             | - fsw fa2, 0(t3)          |
   | Emit raw R-type opcode:   |             | Loop branch back:         |
   |   .word 0x14730e0b        |             | - bnez t0, .Lsw_loop      |
   +-------------+-------------+             +-------------+-------------+
                 |                                         |
                 +--------------------+--------------------+
                                      |
                                      v
                        +---------------------------+
                        | Output Emission (.s)      |
                        | - Function signature:     |
                        |   void ai_kernel(A,B,OUT) |
                        | - epilogue & ret loop     |
                        +---------------------------+
```

### Dual-Path Comparison:
* **Hardware Mode (`-O1`)**: Reduces multi-cycle nested loops to single instruction dispatches (`.word`), delegating memory streaming and execution to the accelerator datapath.
* **Software Mode (`-O0`)**: Guarantees universal compatibility by lowering identical high-level semantics onto standard RISC-V scalar floating-point instructions (`RV64F`).

---

## 5. Memory Subsystem & Stack Frame Layout

### Physical Address Space Layout (8 MB RAM)

The machine defines an 8 MB contiguous RAM boundary starting at address `0x80000000`.

```
0x80800000 +---------------------------------------------------------+
           | RESERVED TOP                                            |
0x807FFFF0 +---------------------------------------------------------+ <--- STACK_TOP / sp (initial)
           |                                                         |
           | PROGRAM STACK (Grows downward)                          |
           |   - Local activation records                            |
           |   - Kernel intermediate tensor scratchpads              |
           |   - Kernel scalar temporary slots                       |
           |                                                         |
           |                         |                               |
           |                         v                               |
           |                                                         |
           | ....................................................... |
           |                    FREE RAM REGION                      |
           | ....................................................... |
           |                                                         |
           | BSS / COMMON DATA (NOLOAD)                              |
           |   - Zero-initialized variables                          |
           +---------------------------------------------------------+
           | DATA SEGMENT (.data, .sdata)                            |
           |   - tohost / fromhost semihosting mailbox (64B aligned) |
           |   - Global constants & initialized buffers              |
           +---------------------------------------------------------+
           | READ-ONLY DATA (.rodata)                                |
           |   - String literals, formatting strings                 |
           +---------------------------------------------------------+
           | TEXT SEGMENT (.text)                                    |
           |   - _start bootstrap (crt0.s)                           |
           |   - main() driver runtime (driver.c)                    |
           |   - ai_kernel compiled code (.kernel.s)                 |
           |   - semihosting utilities (runtime.c)                   |
0x80000000 +---------------------------------------------------------+ <--- RAM_BASE (Entry Point)
```

### Kernel Activation Stack Frame (during `ai_kernel`)

```
      sp ----> +----------------------------------------------------+  (sp + 0)
               | Reserved / Linkage Alignment Space                 |
 sp - 16 ----> +----------------------------------------------------+  (sp - 16)
               | Tensor Slot for Temp %2 (16 x f32 = 64 bytes)      |
 sp - 80 ----> +----------------------------------------------------+  (sp - 80)
               | Tensor Slot for Temp %3 (16 x f32 = 64 bytes)      |
 sp - 144 ---> +----------------------------------------------------+  (sp - 144)
               | Tensor Slot for Temp %4 (16 x f32 = 64 bytes)      |
               | ...                                                |
               | Tensor Slot for Temp %t : [sp - 16 - 64 * (t - 2)] |
               +----------------------------------------------------+
               | ...                                                |
 sp - 1024 --> +----------------------------------------------------+  (sp - 1024)
               | Scalar Slot for Temp %0 (4 bytes)                  |
 sp - 1028 --> +----------------------------------------------------+  (sp - 1028)
               | Scalar Slot for Temp %1 (4 bytes)                  |
               | ...                                                |
               | Scalar Slot for Temp %t : [sp - 1024 - 4 * t]      |
               +----------------------------------------------------+
```

---

## 6. Instruction Encoding & Register ABI Interface

### Current descriptor form (`custom-0`, opcode `0x0B`)

The AISS operation is a 32-bit R-type instruction in the RISC-V `custom-0`
opcode space. `funct3` selects the operation; `rs1` is the descriptor pointer;
`rd` and `rs2` are zero:

```
 31             25 24         20 19         15 14   12 11          7 6            0
+-----------------+-------------+-------------+-------+-------------+--------------+
|     funct7      |     rs2     |     rs1     |funct3 |     rd      |    opcode    |
|     7 bits      |    5 bits   |    5 bits   |3 bits |    5 bits   |    7 bits    |
+-----------------+-------------+-------------+-------+-------------+--------------+
|     0001010     |      0      |   t4 = 29   |  op   |      0      |   0001011    |
|      0x0A       |             |  descriptor | 0..3  |             | 0x0B (cust0) |
+-----------------+-------------+-------------+-------+-------------+--------------+
```

| Instruction | funct3 | Descriptor fields used | Operation |
|---|---|---|---|
| `ai.add` | `0` | `[A, B, OUT, N, 0, 0]` | `OUT[i] = A[i] + B[i]` for `i < N` |
| `ai.relu` | `1` | `[A, 0, OUT, N, 0, 0]` | `OUT[i] = max(0, A[i])` for `i < N` |
| `ai.mul` | `2` | `[A, B, OUT, N, 0, 0]` | `OUT[i] = A[i] * B[i]` for `i < N` |
| `ai.matmul` | `3` | `[A, B, OUT, M, K, N2]` | `OUT[i,j] = sum_k A[i,k] * B[k,j]` |

The descriptor is six little-endian 64-bit words at `sp-4096`:

```
sp-4096 + 0   : A pointer
sp-4096 + 8   : B pointer (0 for relu)
sp-4096 + 16  : OUT pointer
sp-4096 + 24  : N (elementwise) or M (matmul)
sp-4096 + 32  : 0 (elementwise) or K (matmul)
sp-4096 + 40  : 0 (elementwise) or N2 (matmul)
```

`ai-compiler` emits `li t4,-4096; add t4,sp,t4`, six `sd`, a `fence`, the
descriptor custom-0 word, and a second `fence`. The hardware maps the word to
`AISSBase + op*8` (`AISSBase = 0x0003_0000`), reads the descriptor over its AXI
master, and drives the AISS datapath. The MMIO slave holds the AXI `B` response
until DMA completes, so the scalar store retiring means the operation is done.

### Historical fixed-register ABI

Earlier Rocket/Chipyard work and the first LLVM `XAi` revision used `x5=t0=n`,
`x6=t1=A`, `x7=t2=B`, `x28=t3=OUT`, `x29/x30/x31=M/K/N` and the old words
`0x14730e0b`/`0x14031e0b`/`0x14732e0b`/`0x14733e0b`. That ABI is retained only
for historical tests and is not used by the current compiler, LLVM intrinsic
path, or Shakti-C hardware.

## 7. Semihosting & Verification Architecture

The `rvss` simulator and root runtime interface via an asynchronous bidirectional
mailbox structure (`tohost` / `fromhost`) mapped in the `.data` segment. The
Shakti-C RTL instead uses the UART-backed `putchar`/`printf` in
`shakti-c/benchmarks/common/syscalls.c`, with `runtime/runtime_shakti.c` providing
the same `print_*`/`exit_sim` API to the shared drivers.

```
       SIMULATED RISC-V BARE-METAL PROGRAM                 HOST SIMULATOR (rvss)
   +-----------------------------------------+       +--------------------------------+
   | runtime.c (print_str / exit_sim)        |       | rvss.c (step() execution loop) |
   |                                         |       |                                |
   | 1. Write buffer ptr to tohost[1]        |       | 1. Retired instruction counter |
   | 2. Write payload length to tohost[2]    |       |    increments                  |
   | 3. Write command (0x03) to tohost[0]    |       | 2. Polls load(tohost_addr, 8)  |
   |                                         |       |                                |
   |    tohost[0] = 0x03 (SYS_WRITE)         |====>  | 3. Detects command:            |
   |                                         |       |    - 0x01 / 0x02: exit code    |
   |                                         |       |    - 0x03: host write() syscall|
   | 4. Spin-wait: while (tohost[0]) { }     |       |                                |
   |                                         |<====  | 4. rvss clears tohost[0] = 0   |
   | 5. Program continues execution          |       +--------------------------------+
   +-----------------------------------------+
```

### Command Encodings:
* `tohost[0] == 1`: Successful termination (`exit(0)`).
* `tohost[0] == 2`: Terminate with specific error status (`exit(tohost[1])`).
* `tohost[0] == 3`: Semihosting console write (`write(stdout, tohost[1], tohost[2])`). Once processed by `rvss`, `tohost[0]` is cleared to acknowledge completion.
