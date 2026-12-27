#!/usr/bin/env bash
# Fetch the exact Shakti-C revision used by the AISS overlay and apply it.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SHAKTI_DIR=${SHAKTI_DIR:-"$ROOT/shakti-c"}
REMOTE=https://gitlab.com/shaktiproject/cores/c-class.git
REV=355f2b523cce9bde780e6cba87ac134097e7d037
OVERLAY="$ROOT/hardware/aiss/shakti-c/overlay"

if [[ ! -d "$SHAKTI_DIR/.git" ]]; then
  git clone "$REMOTE" "$SHAKTI_DIR"
fi

git -C "$SHAKTI_DIR" fetch --quiet origin "$REV"
git -C "$SHAKTI_DIR" checkout --detach "$REV"
cp -a "$OVERLAY/." "$SHAKTI_DIR/"

printf 'Prepared Shakti-C at %s\n' "$SHAKTI_DIR"
printf 'Next: cd %s && gmake -j"$(nproc)" generate_verilog generate_boot_files\n' "$SHAKTI_DIR"
