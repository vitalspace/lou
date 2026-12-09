#!/usr/bin/env bash
# fetch/web fixtures: run the same program with Node and Lou against a local server.
set -u
cd "$(dirname "$0")/../.."

LOU=./zig-out/bin/lou
PORT_FILE="$(mktemp)"
SERVER_LOG="$(mktemp)"
python3 tests/web/server.py "$PORT_FILE" >"$SERVER_LOG" 2>&1 &
SERVER_PID=$!
WS_PORT_FILE="$(mktemp)"
WS_SERVER_LOG="$(mktemp)"
python3 tests/web/ws_server.py "$WS_PORT_FILE" >"$WS_SERVER_LOG" 2>&1 &
WS_SERVER_PID=$!
cleanup() {
  kill "$SERVER_PID" "$WS_SERVER_PID" 2>/dev/null || true
  wait "$SERVER_PID" "$WS_SERVER_PID" 2>/dev/null || true
  rm -f "$PORT_FILE" "$SERVER_LOG" "$WS_PORT_FILE" "$WS_SERVER_LOG"
}
trap cleanup EXIT

for _ in $(seq 1 100); do
  [ -s "$PORT_FILE" ] && break
  sleep 0.05
done
if [ ! -s "$PORT_FILE" ]; then
  echo "FAIL: local server did not start"
  cat "$SERVER_LOG"
  exit 1
fi
PORT="$(cat "$PORT_FILE")"
for _ in $(seq 1 100); do
  [ -s "$WS_PORT_FILE" ] && break
  sleep 0.05
done
WS_PORT="$(cat "$WS_PORT_FILE")"

pass=0
fail=0
for dir in tests/web/*/; do
  [ -f "$dir/main.js" ] || continue
  name=${dir#tests/web/}
  name=${name%/}
  node_out=$(PORT="$PORT" WS_PORT="$WS_PORT" node "$dir/main.js" 2>&1); node_code=$?
  lou_out=$(PORT="$PORT" WS_PORT="$WS_PORT" "$LOU" run "$dir/main.lou" 2>&1); lou_code=$?
  if [ "$lou_out" = "$node_out" ] && [ "$lou_code" = "$node_code" ]; then
    echo "PASS $name"
    pass=$((pass + 1))
  else
    echo "FAIL $name (lou=$lou_code node=$node_code)"
    diff -u <(printf '%s\n' "$node_out") <(printf '%s\n' "$lou_out") || true
    fail=$((fail + 1))
  fi
done
echo "WEB PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
