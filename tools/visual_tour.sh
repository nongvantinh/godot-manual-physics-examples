#!/usr/bin/env bash
# Graphical validation: launcher -> every demo -> launcher, twice, with screenshots.
# Usage: tools/visual_tour.sh [--rounds=2] [--no-shots]
set -euo pipefail
source "$(dirname "$0")/godot_env.sh"
cd "$ROOT"
"$GODOT_BIN" --headless --path "$ROOT" --import >/dev/null 2>&1 || true
ARGS=(--shots=docs/screenshots --previews=assets/previews)
for a in "$@"; do
  if [[ "$a" == "--no-shots" ]]; then ARGS=(); else ARGS+=("$a"); fi
done
mkdir -p docs/screenshots assets/previews
"$GODOT_BIN" --path "$ROOT" --resolution 1600x900 -s res://tools/visual_tour.gd -- "${ARGS[@]}"
