# Vivado / XSim integration

This directory lets AMD Vivado's XSim run the AISS-modified Shakti-C RTL.
Vivado does **not** compile Bluespec directly: Bluespec first generates
Verilog from the Shakti-C overlay, then XSim compiles that Verilog together
with a small clock/reset testbench.

## Prerequisites

- A supported Linux or Windows installation of AMD Vivado (XSim is not
  available on macOS).
- Bluespec Compiler (`bsc`) and the Shakti-C build dependencies.
- `riscv64-unknown-elf-gcc` and `elf2hex` on `PATH`.
- `git`, `gmake`, `dtc`, and Bash.

The precise Shakti-C source revision is pinned in
[`hardware/aiss/shakti-c/README.md`](../hardware/aiss/shakti-c/README.md).

## One-time setup

From the repository root, clone the pinned upstream source and apply the AISS
overlay:

```bash
bash vivado/prepare-shakti.sh
```

Ensure `bsc` is on `PATH`, then generate the Verilog and boot ROM files:

```bash
cd shakti-c
gmake -j"$(nproc)" generate_verilog generate_boot_files
cd ..
```

The generated top-level module is `mkTbSoc`. Do not use the Verilator binary
for this flow; XSim compiles `shakti-c/build/hw/verilog/*.v` itself.

## Run the AISS smoke test in batch XSim

```bash
bash vivado/build-aiss-image.sh
vivado -mode batch -source vivado/run-xsim.tcl
```

The test program is `hardware/aiss/test/aiss_shakti_test.c`. Its expected UART
log contains `AISS PASS`.

Artifacts are confined to `vivado/xsim-work/` (ignored by Git): `code.mem`,
`xsim.log`, `app_log`, and the XSim snapshot/work libraries.

The driver has a cycle timeout. To override it when launching manually:

```bash
xsim aiss_xsim -runall -testplusarg MAX_CYCLES=20000000
```

## Open the waveform GUI

First create the snapshot, then launch XSim in GUI mode:

```bash
vivado -mode batch -source vivado/create-xsim.tcl
cd vivado/xsim-work
xsim aiss_xsim -gui
```

The testbench writes `aiss_xsim.vcd`, which can also be inspected with GTKWave.

## Scope

This validates the AISS Shakti-C overlay, generated Verilog, boot image, and
descriptor-based custom instructions in XSim. It does not synthesize an FPGA
bitstream or produce FPGA resource/timing/power reports.
