#!/usr/bin/env bash
# Record one demo or the complete set as GitHub-friendly MP4 files.
set -euo pipefail
source "$(dirname "$0")/godot_env.sh"
cd "$ROOT"
command -v ffmpeg >/dev/null
command -v ffprobe >/dev/null
ids=(multiplayer_prediction fighting_game_rollback trajectory_prediction spacecraft_pid vehicle_benchmark time_manipulation determinism batch_simulation)
out="$ROOT/build/videos"
fps=24
seconds=""
if [[ ${1:-all} != all ]]; then ids=("$1"); fi
if [[ $# -gt 0 ]]; then shift; fi
for arg in "$@"; do
  case "$arg" in
    --out=*) out="${arg#*=}" ;;
    --seconds=*) seconds="${arg#*=}" ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done
mkdir -p "$out"
out="$(realpath "$out")"
"$GODOT_BIN" --headless --path "$ROOT" --import >"$out/import.log" 2>&1
for id in "${ids[@]}"; do
  [[ -f "$ROOT/demos/$id/main.tscn" ]] || { echo "Unknown demo: $id" >&2; exit 2; }
  tmp="$(mktemp -d "$out/.record.XXXXXX")"
  trap 'rm -rf "$tmp"' EXIT
  args=(--demo="$id" --fps="$fps")
  [[ -z "$seconds" ]] || args+=(--seconds="$seconds")
  "$GODOT_BIN" --path "$ROOT" --resolution 1600x900 --audio-driver Dummy --disable-vsync --fixed-fps "$fps" --write-movie "$tmp/demo.avi" -s res://tools/record_demo.gd -- "${args[@]}" >"$out/$id.log" 2>&1
  if grep -q 'SCRIPT ERROR:' "$out/$id.log"; then cat "$out/$id.log"; exit 1; fi
  duration="$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$tmp/demo.avi")"
  # Leave headroom for encoder rate-control variation and the MP4 container.
  # Retry from the same recording rather than losing a completed demo.
  budget=8200000
  for attempt in 1 2 3 4; do
    bitrate="$(awk -v d="$duration" -v b="$budget" 'BEGIN { printf "%d", (8*b/d < 4500000 ? 8*b/d : 4500000) }')"
    ffmpeg -nostdin -v error -y -i "$tmp/demo.avi" -an -c:v libx264 -preset fast -pix_fmt yuv420p -b:v "$bitrate" -pass 1 -passlogfile "$tmp/encode" -f null /dev/null
    ffmpeg -nostdin -v error -y -i "$tmp/demo.avi" -an -c:v libx264 -preset fast -pix_fmt yuv420p -b:v "$bitrate" -pass 2 -passlogfile "$tmp/encode" -movflags +faststart "$tmp/demo.mp4"
    size="$(stat -c %s "$tmp/demo.mp4")"
    if [[ "$size" -lt 10000000 ]]; then break; fi
    budget=$((budget * 8500000 / size))
  done
  [[ "$size" -lt 10000000 ]] || { echo "Video exceeds 10 MB: $id" >&2; exit 1; }
  ffmpeg -nostdin -v error -xerror -i "$tmp/demo.mp4" -f null -
  mv "$tmp/demo.mp4" "$out/$id.mp4"
  rm -rf "$tmp"
  trap - EXIT
  printf '%s: %s bytes, %s seconds\n' "$id" "$size" "$duration"
done
