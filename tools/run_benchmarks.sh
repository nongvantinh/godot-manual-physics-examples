#!/usr/bin/env bash
# Engine-level benchmarks. Usage: tools/run_benchmarks.sh [--quick] [--out=build/benchmarks.json]
set -euo pipefail
source "$(dirname "$0")/godot_env.sh"
cd "$ROOT"
mkdir -p build
"$GODOT_BIN" --headless --path "$ROOT" --import >/dev/null 2>&1 || true
ARGS=("$@")
[[ " $* " == *" --out="* ]] || ARGS+=("--out=$ROOT/build/benchmarks.json")
"$GODOT_BIN" --headless --path "$ROOT" -s res://benchmarks/run_benchmarks.gd -- "${ARGS[@]}"
