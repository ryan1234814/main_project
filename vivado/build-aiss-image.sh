#!/usr/bin/env bash
# Build the standalone AISS smoke test and create the Shakti-C memory image.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SHAKTI_DIR=${SHAKTI_DIR:-"$ROOT/shakti-c"}
WORK="$ROOT/vivado/xsim-work"
CROSS=${CROSS:-riscv64-unknown-elf-}

[[ -d "$SHAKTI_DIR" ]] || { echo "Missing $SHAKTI_DIR; run vivado/prepare-shakti.sh first." >&2; exit 1; }
command -v "${CROSS}gcc" >/dev/null || { echo "Missing ${CROSS}gcc on PATH." >&2; exit 1; }
command -v elf2hex >/dev/null || { echo "Missing elf2hex on PATH." >&2; exit 1; }

mkdir -p "$WORK"
"${CROSS}gcc" -std=gnu11 -DCUSTOM -fno-builtin \
  -march=rv64imafdc -mabi=lp64d -mcmodel=medany -mno-relax \
  -ffp-contract=off -O2 -nostdlib -static \
  -T "$SHAKTI_DIR/benchmarks/common/link.ld" \
  "$SHAKTI_DIR/benchmarks/common/crt.S" \
  "$SHAKTI_DIR/benchmarks/common/syscalls.c" \
  "$ROOT/hardware/aiss/test/aiss_shakti_test.c" \
  -o "$WORK/aiss_shakti_test.elf"

elf2hex 8 4194304 "$WORK/aiss_shakti_test.elf" 2147483648 > "$WORK/code.mem"
printf 'Created %s\n' "$WORK/code.mem"
