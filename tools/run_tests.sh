#!/usr/bin/env bash
# Unified test command. Usage:
#   tools/run_tests.sh                       # all tests
#   tools/run_tests.sh --filter=determinism  # subset
#   tools/run_tests.sh --json=build/test-results.json
# Exit code is non-zero if any test fails.
set -euo pipefail
source "$(dirname "$0")/godot_env.sh"
cd "$ROOT"
# Import once so class_name scripts are registered on a fresh checkout.
"$GODOT_BIN" --headless --path "$ROOT" --import >/dev/null 2>&1 || true
"$GODOT_BIN" --headless --path "$ROOT" -s res://tests/run_tests.gd -- "$@"
