#!/usr/bin/env bash
# CP3 verifier-owned fuzz mutation sensitivity check. Operates only on a
# temporary copy of runner/gen; never mutates repository files.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LJ="${LJ:-$ROOT/src/luajit}"
TMP="${TMPDIR:-/tmp}/lj3_cp3_fuzz_mut.$$"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT HUP INT TERM

if [ ! -x "$LJ" ]; then
  echo "FAIL cp3_fuzz_mutation missing executable LJ=$LJ"; exit 2
fi
command -v timeout >/dev/null 2>&1 || {
  echo "FAIL cp3_fuzz_mutation timeout missing"; exit 2
}
mkdir -p "$TMP" || exit 2
cp "$ROOT/v3/verify_cp3/fuzz_gen.lua" "$TMP/fuzz_gen.lua" || exit 2
cp "$ROOT/v3/verify_cp3/fuzz_runner.lua" "$TMP/fuzz_runner.lua" || exit 2

timeout 120 env LUA_PATH= LUA_INIT= "$LJ" \
  "$ROOT/v3/verify_cp3/fuzz_runner.lua" --seed 20261227 --cases 0 \
  > "$TMP/base.log" 2>&1
base_rc=$?
if [ "$base_rc" -ne 0 ] || ! grep -q '^PASS cp3_fuzz ' "$TMP/base.log"; then
  echo "FAIL cp3_fuzz_mutation baseline expected PASS rc=$base_rc"
  tail -20 "$TMP/base.log"
  exit 1
fi

sed 's/local HARNESS_FAULT_MARKER = false -- CP3_FUZZ_MUTATION_ANCHOR/local HARNESS_FAULT_MARKER = true -- CP3_FUZZ_MUTATION_ANCHOR/' \
  "$ROOT/v3/verify_cp3/fuzz_runner.lua" > "$TMP/fuzz_runner_mut.lua" || exit 2
if ! grep -q 'HARNESS_FAULT_MARKER = true -- CP3_FUZZ_MUTATION_ANCHOR' \
     "$TMP/fuzz_runner_mut.lua"; then
  echo "FAIL cp3_fuzz_mutation could not apply marker flip"; exit 1
fi
cp "$TMP/fuzz_runner_mut.lua" "$TMP/fuzz_runner.lua" || exit 2

timeout 120 env LUA_PATH= LUA_INIT= "$LJ" \
  "$TMP/fuzz_runner.lua" --seed 20261227 --cases 0 \
  > "$TMP/mut.log" 2>&1
mut_rc=$?
if [ "$mut_rc" -eq 0 ]; then
  echo "FAIL cp3_fuzz_mutation mutated runner unexpectedly exited 0"
  tail -20 "$TMP/mut.log"
  exit 1
fi
if ! grep -q '^FAIL .*HARNESS_FAULT_MARKER active' "$TMP/mut.log"; then
  echo "FAIL cp3_fuzz_mutation missing expected fault FAIL line"
  tail -20 "$TMP/mut.log"
  exit 1
fi
if ! grep -q '^FAIL cp3_fuzz .*failures=' "$TMP/mut.log"; then
  echo "FAIL cp3_fuzz_mutation missing expected summary failure"
  tail -20 "$TMP/mut.log"
  exit 1
fi
# Copy back the unmutated runner is unnecessary; prove the source tree anchor
# remains false via grep on the repository runner (read-only).
grep -q 'local HARNESS_FAULT_MARKER = false -- CP3_FUZZ_MUTATION_ANCHOR' \
  "$ROOT/v3/verify_cp3/fuzz_runner.lua" || {
  echo "FAIL cp3_fuzz_mutation repository anchor unexpectedly changed"; exit 1; }
echo "PASS cp3_fuzz_mutation baseline_rc=$base_rc mutated_rc=$mut_rc"
exit 0
