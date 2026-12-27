#!/usr/bin/env bash
# Build the standalone AISS smoke test and create the Shakti-C memory image.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SHAKTI_DIR=${SHAKTI_DIR:-"$ROOT/shakti-c"}
WORK="$ROOT/vivado/xsim-work"
CROSS=${CROSS:-riscv64-unknown-elf-}
PICO_SPECS=${PICO_SPECS:-}

[[ -d "$SHAKTI_DIR" ]] || { echo "Missing $SHAKTI_DIR; run vivado/prepare-shakti.sh first." >&2; exit 1; }
command -v "${CROSS}gcc" >/dev/null || { echo "Missing ${CROSS}gcc on PATH." >&2; exit 1; }
command -v elf2hex >/dev/null || { echo "Missing elf2hex on PATH." >&2; exit 1; }

mkdir -p "$WORK"
LIBC_FLAGS=()
# Ubuntu/Debian split the RISC-V bare-metal C library into Picolibc. Its
# specs file supplies the matching headers and libraries; other toolchains
# (for example, a SiFive/Newlib toolchain) keep their existing defaults.
if [[ -z "$PICO_SPECS" && -d /usr/lib/picolibc/riscv64-unknown-elf ]]; then
  PICO_SPECS=$(find /usr/lib/picolibc/riscv64-unknown-elf -type f \
    -path '*/rv64imafdc/lp64d/picolibc.specs' -print -quit)
  if [[ -z "$PICO_SPECS" ]]; then
    PICO_SPECS=$(find /usr/lib/picolibc/riscv64-unknown-elf -type f \
      -name picolibc.specs -print -quit)
  fi
fi
if [[ -f "$PICO_SPECS" ]]; then
  LIBC_FLAGS=("--specs=$PICO_SPECS")
elif [[ -d /usr/lib/picolibc/riscv64-unknown-elf ]]; then
  echo "Picolibc is installed but picolibc.specs was not found; set PICO_SPECS explicitly." >&2
  exit 1
fi
"${CROSS}gcc" -std=gnu11 -DCUSTOM -fno-builtin \
  -march=rv64imafdc -mabi=lp64d -mcmodel=medany -mno-relax \
  -ffp-contract=off -O2 -nostdlib -static \
  "${LIBC_FLAGS[@]}" \
  -T "$SHAKTI_DIR/benchmarks/common/link.ld" \
  "$SHAKTI_DIR/benchmarks/common/crt.S" \
  "$SHAKTI_DIR/benchmarks/common/syscalls.c" \
  "$ROOT/hardware/aiss/test/aiss_shakti_test.c" \
  -o "$WORK/aiss_shakti_test.elf"

# The original riscv-tools elf2hex uses positional arguments. SiFive's current
# standalone elf2hex instead accepts named options and bit-width (not bytes).
if elf2hex --help 2>&1 | grep -q -- '--bit-width'; then
  elf2hex --bit-width 64 --input "$WORK/aiss_shakti_test.elf" \
    --output "$WORK/code.mem"
else
  elf2hex 8 4194304 "$WORK/aiss_shakti_test.elf" 2147483648 > "$WORK/code.mem"
fi
printf 'Created %s\n' "$WORK/code.mem"
