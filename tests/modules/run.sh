#!/usr/bin/env bash
set -u
cd "$(dirname "$0")/../.."
LOU=./zig-out/bin/lou
pass=0
fail=0
for dir in tests/modules/*/; do
  [ -f "$dir/main.js" ] || continue
  name=${dir#tests/modules/}
  name=${name%/}
  lou_out=$($LOU run "$dir/main.js" 2>&1); lou_code=$?
  node_out=$(node "$dir/main.js" 2>&1); node_code=$?
  if [ "$lou_out" = "$node_out" ] && [ "$lou_code" = "$node_code" ]; then
    echo "PASS $name"
    pass=$((pass+1))
  else
    echo "FAIL $name (lou=$lou_code node=$node_code)"
    diff -u <(printf '%s\n' "$node_out") <(printf '%s\n' "$lou_out") || true
    fail=$((fail+1))
  fi
done
echo "MODULES PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
