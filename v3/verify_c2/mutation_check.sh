#!/usr/bin/env bash
# C2 verifier mutation/sensitivity check: mutate a copied fuzz runner (never
# the tree) to corrupt the first observed plain result, then verify the fuzz
# harness turns that known bad semantics into a nonzero FAIL; the unmutated
# harness must PASS the same targeted case.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LJ="${LJ:-$ROOT/src/luajit}"
TMP="${TMPDIR:-/tmp}/lj3_c2_mut.$$"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT HUP INT TERM

if [ ! -x "$LJ" ]; then
  echo "FAIL mutation_check missing executable LJ=$LJ"
  exit 2
fi
command -v timeout >/dev/null 2>&1 || { echo "FAIL timeout missing"; exit 2; }
mkdir -p "$TMP" || exit 2
cp "$ROOT/v3/verify_c2/fuzz_gen.lua" "$TMP/fuzz_gen.lua" || exit 2
cp "$ROOT/v3/verify_c2/fuzz_runner.lua" "$TMP/fuzz_runner.lua" || exit 2

timeout 120 env LUA_PATH= LUA_INIT= "$LJ" \
  "$ROOT/v3/verify_c2/fuzz_runner.lua" --seed 20261227 --cases 0 \
  --only fixed_001_numeric_loop > "$TMP/base.log" 2>&1
base_rc=$?
if [ "$base_rc" -ne 0 ] || ! grep -q '^PASS c2_fuzz ' "$TMP/base.log" ||
   ! grep -q '^CASE[[:space:]]fixed_001_numeric_loop[[:space:]].*[[:space:]]pass[[:space:]]' "$TMP/base.log"; then
  echo "FAIL mutation_check baseline expected PASS rc=$base_rc"
  tail -20 "$TMP/base.log"
  exit 1
fi

sed 's/local HARNESS_FAULT_MARKER = false -- C2_MUTATION_ANCHOR/local HARNESS_FAULT_MARKER = true -- C2_MUTATION_ANCHOR/' \
  "$ROOT/v3/verify_c2/fuzz_runner.lua" > "$TMP/fuzz_runner_mut.lua" || exit 2
if ! grep -q 'HARNESS_FAULT_MARKER = true -- C2_MUTATION_ANCHOR' \
     "$TMP/fuzz_runner_mut.lua"; then
  echo "FAIL mutation_check could not apply harness mutation"
  exit 1
fi

timeout 120 env LUA_PATH= LUA_INIT= "$LJ" \
  "$TMP/fuzz_runner_mut.lua" --seed 20261227 --cases 0 \
  --only fixed_001_numeric_loop --max-fail 3 > "$TMP/mut.log" 2>&1
mut_rc=$?
if [ "$mut_rc" -eq 0 ]; then
  echo "FAIL mutation_check mutated harness unexpectedly exited 0"
  tail -20 "$TMP/mut.log"
  exit 1
fi
if ! grep -q '^FAIL fixed_001_numeric_loop plain\[1\]' "$TMP/mut.log"; then
  echo "FAIL mutation_check missing expected differential FAIL line"
  tail -20 "$TMP/mut.log"
  exit 1
fi
if ! grep -q '^FAIL c2_fuzz .*fail_cases=1' "$TMP/mut.log"; then
  echo "FAIL mutation_check missing expected summary fail_cases=1"
  tail -20 "$TMP/mut.log"
  exit 1
fi
echo "PASS c2_mutation_sensitivity baseline_rc=$base_rc mutated_rc=$mut_rc"
exit 0
