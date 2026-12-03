#!/usr/bin/env bash
# Runs a dedicated server and two clients as three separate processes talking
# UDP over localhost, using the same simulation core as the in-process demo.
#   demos/multiplayer_prediction/run_udp_demo.sh [preset] [seconds] [port]
# Requires GODOT_BIN (or tools/local.env). Prints each process's summary line.
set -euo pipefail
source "$(dirname "$0")/../../tools/godot_env.sh"
PRESET="${1:-Bad}"; SECS="${2:-20}"; PORT="${3:-47500}"
SCENE=res://demos/multiplayer_prediction/main.tscn
cd "$ROOT"
"$GODOT_BIN" --headless --path "$ROOT" --import >/dev/null 2>&1 || true
"$GODOT_BIN" --headless --path "$ROOT" "$SCENE" -- --server --preset="$PRESET" --seconds=$((SECS + 3)) --port="$PORT" > build/udp_server.log 2>&1 &
SERVER=$!
sleep 1.5
"$GODOT_BIN" --headless --path "$ROOT" "$SCENE" -- --client --player=0 --scripted --preset="$PRESET" --seconds="$SECS" --port="$PORT" > build/udp_client0.log 2>&1 &
C0=$!
"$GODOT_BIN" --headless --path "$ROOT" "$SCENE" -- --client --player=1 --preset="$PRESET" --seconds="$SECS" --port="$PORT" > build/udp_client1.log 2>&1 &
C1=$!
wait $C0 $C1 $SERVER
grep -h -E "SERVER_SUMMARY|CLIENT_SUMMARY|synced" build/udp_server.log build/udp_client0.log build/udp_client1.log
