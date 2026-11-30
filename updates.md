# Project Update Report

**Project:** AISS — a set of extra AI instructions added to the RISC-V language
**Course context:** 102003/CS722T Seminar, S7 CSC (2023-2027 Batch)
**Seminar title:** *MLIR-Based Hardware Accelerator Description: Bridging Software Compilers and Custom RISC-V Accelerator Design*
**Hardware base:** Rocket Chip, an open-source processor that runs RV64IMAFD

This report covers what was read, what was presented, and what was built.

---

## 1. The Work in Stages

| Stage | What was done |
|-------|---------------|
| Reading and seminar | Read one main paper and four supporting papers. Wrote the abstract and gave the first presentation. |
| Building the basic tools | Wrote the compiler, the simulator, the small start-up code, the demo programs, and the build and test scripts. |
| Connecting to LLVM | Made the real LLVM compiler understand the new instructions too. Gave the intermediate presentation (30% mark). |
| Making it correct | Moved to the full Rocket instruction set. Added one-by-one tests for every instruction. Added a way to print each step of a run. |
| Writing it down | Wrote the long explanation files and the question-and-answer file for the viva. Added more demos. |
| Proving the results | Let each demo carry its own input numbers. Checked every answer with a separate Python program and with a program that reads the generated assembly. Found and fixed real bugs. |
| Hardware check and closing talk | Tried the real Rocket hardware flow. Built pipeline diagrams from actual run data. Gave the final presentation. |

---

## 2. Papers Read

Five papers were read. All are SCOPUS-indexed. Paper 1 is the main paper.

| Sl. | Paper | Authors | Where published | Main paper |
|-----|-------|---------|-----------------|------------|
| 1 | HIR: An MLIR-based Intermediate Representation for Hardware Accelerator Description | Majumder, Bondhugula | ASPLOS (ACM) | Yes |
| 2 | MLIR: Scaling Compiler Infrastructure for Domain Specific Computation | Lattner, Amini, Bondhugula, Cohen, et al. | IEEE/ACM CGO | No |
| 3 | SODA-OPT: An MLIR-based Compiler Flow for System-Level Design and Hardware Acceleration | Bohm Agostini, Curzel, Amatya, et al. | ICCAD (ACM/IEEE) | No |
| 4 | An Optimizing Framework on MLIR for Efficient FPGA-based Accelerator Generation (POM) | Zhang, Zhao, Shen, Chen, Chen, Guo | IEEE HPCA | No |
| 5 | Building a Domain-Specific Compiler for Emerging Processors with a Reconfigurable Architecture | — | Science China Information Sciences | No |

**What each paper gave us:**

- **HIR** describes a piece of hardware using normal programming ideas —
  loops and tables of numbers — inside MLIR. The programmer says *how* the
  work is scheduled, and the tool builds the control logic on its own. This
  is much faster than the old hand-written way, and the hardware it produces
  is still good.
- **MLIR** explains why one intermediate form is not enough. A compiler needs
  several levels: one that keeps the big idea, and one that is close to the
  machine.
- **SODA-OPT** does the same kind of thing at a larger scale. It decides which
  part of a program runs on the main processor and which part runs on the
  accelerator.
- **POM** tries to let the tool pick the loop schedule by itself. This is the
  opposite of HIR, where the person writes the schedule.
- **The fifth paper** shows what happens when the processor does not fit any
  existing compiler back end. That is exactly the problem we met when we added
  our own instructions.

Together these five papers answer one question: how do we join normal software
to a custom accelerator?

---

## 3. Presentations Given

- **Abstract presentation.** Laid out the problem: AI workloads need custom
  hardware, but building that hardware is still mostly hand work. Introduced
  HIR and the four supporting papers, and stated the aim — a compiler and
  runtime that can hand custom RISC-V AI instructions to real AI work.
- **Intermediate presentation (30% mark).** Showed the whole path working for
  the first time: a small input file → our compiler → processor instructions →
  our simulator running them and printing answers. Also showed that real LLVM
  produces the very same instruction bytes. The four instructions and their
  exact byte patterns are:
  `ai.add = 0x14730e0b`, `ai.mul = 0x14732e0b`, `ai.relu = 0x14031e0b`,
  `ai.matmul = 0x14733e0b`.
- **Final presentation.** Backed by `AI_Custom_Instructions_Report.pdf`.
  Showed eight demo programs, the full test setup, the two independent check
  programs and the bugs they caught, the pipeline diagrams, the hardware
  findings, and the viva question bank.

---

## 4. Coding and Building

- **The compiler (`ai-compiler.c`, about 600 lines).** It reads `.aiir` files,
  a simple input language that looks like MLIR. Each line asks for one AI
  operation on a list of numbers. The compiler can output in two ways. With
  `-O1` it writes one custom AI instruction. With `-O0` it writes an ordinary
  loop using plain floating-point instructions. Both must give the same answer.
- **The simulator (`rvss.c`).** A program that pretends to be the processor.
  It reads and runs normal Rocket instructions — integer, multiply, atomics,
  single and double floating point — and also the four new AI instructions.
  The new ones sit in a spare corner of the instruction space called
  `custom-0`, so they can never clash with real Rocket instructions.
- **Support files.** Small start-up code, a memory layout file, a simple way
  to print results, and a `Makefile` that builds and runs everything.
- **LLVM support.** The real LLVM compiler was extended with a small
  TableGen file and four intrinsics. Turning on `-mattr=+xai` lets `clang`,
  `llc` and `llvm-mc` produce the same AI instructions. The bytes from LLVM
  and from our own compiler match exactly.
- **Full instruction set.** The build was moved to `-march=rv64imafd`, which
  matches Rocket. Atomic instructions were then actually implemented in the
  simulator, so the claim is true and not just a label.
- **Testing.** A separate test suite checks each instruction on its own at
  several sizes, then checks chains of instructions together. Every test
  compares three things: the custom path, the plain-loop path, and an
  independent reference program. All three must match bit for bit. This
  found two genuine bugs in the compiler, both about how many numbers an
  operation should process. A trace switch prints the inputs and outputs of
  every AI step, so a long chain can be followed one stage at a time.
- **Demos and proof of honest results.** There are now eight demos: adding,
  multiplying, ReLU, small matrix multiplies, a non-square multiply, and a
  tiny neural-network layer. Each demo file carries its own input numbers, so
  no answer is written into the input. A Python program recomputes every
  result from scratch and compares it with the simulator. Another program
  reads the generated assembly and checks each instruction byte against LLVM.
  Deliberately breaking the compiler makes both checkers fail, which proves
  the checkers really work.
- **Trying real hardware.** The Chipyard flow was set up and each tool was
  made to run. Two things stopped it from being useful here: the flow is very
  heavy on a Mac, and a plain Rocket core rejects our custom instructions
  because no real AI unit is attached to it. Running them on silicon needs a
  hardware block written in Chisel, which is the next piece of work.
- **Pipeline diagrams.** The simulator now writes down what it did: which AI
  operation, how much real work it took, and how many plain instructions ran
  in between. A Python tool feeds those numbers into a simple five-stage
  pipeline model (fetch, decode, execute, memory, write-back) and draws the
  picture. Nothing in the diagram is guessed. Long jobs like matrix multiply
  show a long execute bar, and waiting shows up as a gap on its own.

---

## 5. Where the Project Stands

- A clean build has no errors. `make test` runs the demo checks and the
  35-check test suite, and everything passes.
- The four AI instructions come out identical from our compiler, from LLVM,
  and when the simulator runs them.
- Both output paths match the independent Python reference on every number of
  every demo and every test case.

---

## 6. How the Papers Connect to the Code

| Idea from the papers | How it appears here |
|---|---|
| Describe hardware with loops, tables and a written schedule (HIR) | `.aiir` lines work on typed lists of numbers, and the size is passed in fixed registers |
| Keep several levels of intermediate form (MLIR) | Two paths from the same input: one custom instruction, one plain loop, both checked against each other |
| Let the tool build the control logic, not a hand-written state machine | The simulator and the pipeline model work out the steps from the instructions themselves |
| Split work between the main processor and the accelerator (SODA-OPT) | `-O0` runs the work on the host, `-O1` runs it on the AI unit |
| Automatic versus human-written scheduling (POM) | The compiler works out how many items to process from the declared type, while the programmer still picks the shapes |
| Supporting a processor no back end knows (fifth paper) | The LLVM `XAi` extension, checked against `llvm-mc` |
| AI work on small edge hardware | The demos are the basic building blocks of such work |

**Next step:** build the actual hardware block in Chisel so the AI
instructions run on a real core instead of a simulator. That would copy what
HIR does — turn a written description into working hardware.
