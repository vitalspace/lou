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

for src in "$ROOT"/tests/ts/invalid/*.ts "$ROOT"/tests/ts/invalid/*.tsx; do
  [ -e "$src" ] || continue
  name="$(basename "$src")"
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

# tsconfig cases: each dir under tsconfig/ holds entry.ts/entry.js,
# expected.out, and optionally expect-fail / err-contains.txt.
# Discovery walks up from the entry file, so the dir's own
# tsconfig.json wins. The explicit/ dir is exercised separately below
# (its config is not named tsconfig.json, so discovery ignores it).
for dir in "$ROOT"/tests/ts/tsconfig/*/; do
  [ -d "$dir" ] || continue
  case_name="$(basename "$dir")"
  [ "$case_name" = "explicit" ] && continue
  entry=""
  for cand in "$dir"entry.ts "$dir"entry.js; do
    [ -e "$cand" ] && entry="$cand" && break
  done
  [ -n "$entry" ] || continue
  out="$(mktemp)"
  err="$(mktemp)"
  "$BIN" run "$entry" >"$out" 2>"$err"
  code=$?
  ok=1
  if [ -e "$dir/expect-fail" ]; then
    if [ "$code" -eq 0 ]; then
      echo "FAIL tsconfig/$case_name (expected non-zero exit)"
      ok=0
    elif ! grep -q 'error:' "$err"; then
      echo "FAIL tsconfig/$case_name (missing error diagnostic)"
      sed -n '1,5p' "$err"
      ok=0
    fi
  elif [ "$code" -ne 0 ]; then
    echo "FAIL tsconfig/$case_name (exit $code)"
    sed -n '1,5p' "$err"
    ok=0
  fi
  if [ "$ok" -eq 1 ] && ! diff -u "$dir/expected.out" "$out" >/dev/null; then
    echo "FAIL tsconfig/$case_name (output mismatch)"
    diff -u "$dir/expected.out" "$out" | sed -n '1,10p'
    ok=0
  fi
  if [ "$ok" -eq 1 ] && [ -e "$dir/err-contains.txt" ]; then
    needle="$(cat "$dir/err-contains.txt")"
    if ! grep -Fq -- "$needle" "$err"; then
      echo "FAIL tsconfig/$case_name (stderr missing: $needle)"
      sed -n '1,5p' "$err"
      ok=0
    fi
  fi
  if [ "$ok" -eq 1 ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
  fi
  rm -f "$out" "$err"
done

# --tsconfig forces a file; --no-tsconfig suppresses discovery warnings.
out="$(mktemp)"; err="$(mktemp)"
"$BIN" run --tsconfig "$ROOT/tests/ts/tsconfig/explicit/custom.json" \
  "$ROOT/tests/ts/tsconfig/explicit/entry.ts" >"$out" 2>"$err"
code=$?
if [ "$code" -ne 0 ] || ! grep -Fq "'jsx' is accepted" "$err" \
   || ! grep -Fxq "explicit-config-ok" "$out"; then
  echo "FAIL tsconfig/explicit (--tsconfig)"
  sed -n '1,5p' "$err"; cat "$out"
  FAIL=$((FAIL + 1))
else
  PASS=$((PASS + 1))
fi
rm -f "$out" "$err"

out="$(mktemp)"; err="$(mktemp)"
"$BIN" run --no-tsconfig "$ROOT/tests/ts/tsconfig/warnings-jsx/entry.ts" >"$out" 2>"$err"
code=$?
if [ "$code" -ne 0 ] || grep -Fq "warning:" "$err" \
   || ! grep -Fxq "jsx-warning-ok" "$out"; then
  echo "FAIL tsconfig/no-tsconfig"
  sed -n '1,5p' "$err"; cat "$out"
  FAIL=$((FAIL + 1))
else
  PASS=$((PASS + 1))
fi
rm -f "$out" "$err"

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
