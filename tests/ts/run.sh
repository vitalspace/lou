#!/usr/bin/env bash
# TypeScript fixtures: valid programs must run with erased types; invalid
# annotations must exit non-zero with a file:line diagnostic.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BIN="$ROOT/zig-out/bin/lou"
PASS=0
FAIL=0

if [ ! -x "$BIN" ]; then
  echo "missing $BIN (run zig build)" >&2
  exit 1
fi

for src in "$ROOT"/tests/ts/valid/*.ts; do
  [ -e "$src" ] || continue
  name="$(basename "$src" .ts)"
  expected="${src%.ts}.expected"
  out="$(mktemp)"
  err="$(mktemp)"
  "$BIN" run "$src" >"$out" 2>"$err"
  code=$?
  if [ "$code" -ne 0 ]; then
    echo "FAIL valid/$name (exit $code)"
    sed -n '1,5p' "$err"
    FAIL=$((FAIL + 1))
  elif ! diff -u "$expected" "$out"; then
    echo "FAIL valid/$name (output mismatch)"
    FAIL=$((FAIL + 1))
  else
    PASS=$((PASS + 1))
  fi
  rm -f "$out" "$err"
done

for src in "$ROOT"/tests/ts/invalid/*.ts; do
  [ -e "$src" ] || continue
  name="$(basename "$src" .ts)"
  out="$(mktemp)"
  err="$(mktemp)"
  "$BIN" run "$src" >"$out" 2>"$err"
  code=$?
  if [ "$code" -eq 0 ]; then
    echo "FAIL invalid/$name (expected non-zero exit)"
    FAIL=$((FAIL + 1))
  elif ! grep -q 'error:' "$err"; then
    echo "FAIL invalid/$name (missing error diagnostic)"
    sed -n '1,5p' "$err"
    FAIL=$((FAIL + 1))
  else
    PASS=$((PASS + 1))
  fi
  rm -f "$out" "$err"
done

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
