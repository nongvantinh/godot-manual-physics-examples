#!/usr/bin/env bash
# Usage: tools/capture.sh res://demos/<demo>/main.tscn out.png [frames] [method]
set -euo pipefail
source "$(dirname "$0")/godot_env.sh"
OUT="$(realpath -m "$2")"
ARGS=(--scene="$1" --out="$OUT" --frames="${3:-180}")
[[ -n "${4:-}" ]] && ARGS+=(--call="$4")
"$GODOT_BIN" --headless --path "$ROOT" --import >/dev/null 2>&1 || true
"$GODOT_BIN" --path "$ROOT" --resolution 1600x900 -s res://tools/capture.gd -- "${ARGS[@]}"
