#!/usr/bin/env bash
# Resolves the custom Godot binary used by every script in tools/.
# Priority: $GODOT_BIN environment variable, then tools/local.env (git-ignored).
# Create tools/local.env from tools/local.env.example on a new machine.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -z "${GODOT_BIN:-}" && -f "$ROOT/tools/local.env" ]]; then
  # shellcheck disable=SC1091
  source "$ROOT/tools/local.env"
fi
if [[ -z "${GODOT_BIN:-}" || ! -x "${GODOT_BIN}" ]]; then
  echo "error: set GODOT_BIN to the custom Godot binary (see tools/local.env.example)" >&2
  exit 2
fi
export GODOT_BIN ROOT
