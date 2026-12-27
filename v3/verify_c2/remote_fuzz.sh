#!/usr/bin/env bash
# C2 remote fuzz/differential run on the clean built tree.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
LJ=./src/luajit
TMP=/tmp/lj3_c2_fuzz
rm -rf "$TMP"; mkdir -p "$TMP"
rc=0
SEED="${C2_FUZZ_SEED:-20261227}"
CASES="${C2_FUZZ_CASES:-300}"
EXTRA_SEED="${C2_FUZZ_EXTRA_SEED:-424242}"
EXTRA_CASES="${C2_FUZZ_EXTRA_CASES:-80}"

echo "=== selftest ==="
timeout 60 env LUA_PATH= LUA_INIT= "$LJ" -e \
  'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())'
r=$?; echo "SELFTEST_RC=$r"; [ "$r" -eq 0 ] || rc=1

echo "=== fuzz default seed=$SEED cases=$CASES ==="
timeout 300 env LUA_PATH= LUA_INIT= "$LJ" v3/verify_c2/fuzz_runner.lua \
  --seed "$SEED" --cases "$CASES" --stats-out "$TMP/stats_default.txt" \
  > "$TMP/fuzz_default.out" 2>&1
r=$?; echo "FUZZ_DEFAULT_RC=$r"; [ "$r" -eq 0 ] || rc=1
tail -4 "$TMP/fuzz_default.out"
grep -c '^CASE' "$TMP/fuzz_default.out" | sed 's/^/FUZZ_DEFAULT_CASE_LINES=/'
sha256sum "$TMP/fuzz_default.out"

echo "=== fuzz -joff seed=$SEED cases=$CASES ==="
timeout 300 env LUA_PATH= LUA_INIT= V3_JIT_MODE=off "$LJ" -joff \
  v3/verify_c2/fuzz_runner.lua \
  --seed "$SEED" --cases "$CASES" --stats-out "$TMP/stats_joff.txt" \
  > "$TMP/fuzz_joff.out" 2>&1
r=$?; echo "FUZZ_JOFF_RC=$r"; [ "$r" -eq 0 ] || rc=1
tail -4 "$TMP/fuzz_joff.out"
grep -c '^CASE' "$TMP/fuzz_joff.out" | sed 's/^/FUZZ_JOFF_CASE_LINES=/'
sha256sum "$TMP/fuzz_joff.out"

if cmp -s "$TMP/fuzz_default.out" "$TMP/fuzz_joff.out"; then
  echo "FUZZ_MODE_STDOUT_IDENTICAL=yes"
else
  echo "FUZZ_MODE_STDOUT_IDENTICAL=no"
  echo "--- default diff vs joff (head) ---"
  diff -u "$TMP/fuzz_default.out" "$TMP/fuzz_joff.out" | head -40 || true
  rc=1
fi
echo "=== fuzz mode stats (default) ==="
cat "$TMP/stats_default.txt" 2>/dev/null || true
echo "=== fuzz mode stats (-joff) ==="
cat "$TMP/stats_joff.txt" 2>/dev/null || true

echo "=== fuzz extra seed=$EXTRA_SEED cases=$EXTRA_CASES ==="
timeout 200 env LUA_PATH= LUA_INIT= "$LJ" v3/verify_c2/fuzz_runner.lua \
  --seed "$EXTRA_SEED" --cases "$EXTRA_CASES" \
  > "$TMP/fuzz_extra_default.out" 2>&1
r=$?; echo "FUZZ_EXTRA_DEFAULT_RC=$r"; [ "$r" -eq 0 ] || rc=1
tail -2 "$TMP/fuzz_extra_default.out"
timeout 200 env LUA_PATH= LUA_INIT= V3_JIT_MODE=off "$LJ" -joff \
  v3/verify_c2/fuzz_runner.lua --seed "$EXTRA_SEED" --cases "$EXTRA_CASES" \
  > "$TMP/fuzz_extra_joff.out" 2>&1
r=$?; echo "FUZZ_EXTRA_JOFF_RC=$r"; [ "$r" -eq 0 ] || rc=1
tail -2 "$TMP/fuzz_extra_joff.out"
sha256sum "$TMP/fuzz_extra_default.out" "$TMP/fuzz_extra_joff.out"
if cmp -s "$TMP/fuzz_extra_default.out" "$TMP/fuzz_extra_joff.out"; then
  echo "FUZZ_EXTRA_STDOUT_IDENTICAL=yes"
else
  echo "FUZZ_EXTRA_STDOUT_IDENTICAL=no"
  diff -u "$TMP/fuzz_extra_default.out" "$TMP/fuzz_extra_joff.out" | head -40 || true
  rc=1
fi

echo "=== mutation sensitivity check ==="
timeout 180 env LUA_PATH= LUA_INIT= LJ="$PWD/src/luajit" \
  bash v3/verify_c2/mutation_check.sh
r=$?; echo "MUTATION_CHECK_RC=$r"; [ "$r" -eq 0 ] || rc=1

echo "=== curated M5 diff sanity (default + -joff) ==="
if [ -f test/v3/xi_ssa_m5_diff.lua ]; then
  timeout 240 env LUA_PATH= LUA_INIT= "$LJ" test/v3/xi_ssa_m5_diff.lua \
    > "$TMP/m5d.out" 2>&1
  r=$?; echo "M5_DIFF_DEFAULT_RC=$r"; [ "$r" -eq 0 ] || rc=1
  timeout 240 env LUA_PATH= LUA_INIT= "$LJ" -joff test/v3/xi_ssa_m5_diff.lua \
    > "$TMP/m5j.out" 2>&1
  r=$?; echo "M5_DIFF_JOFF_RC=$r"; [ "$r" -eq 0 ] || rc=1
  tail -1 "$TMP/m5d.out"; tail -1 "$TMP/m5j.out"
  sha256sum "$TMP/m5d.out" "$TMP/m5j.out"
  if cmp -s "$TMP/m5d.out" "$TMP/m5j.out"; then
    echo "M5_DIFF_STDOUT_IDENTICAL=yes"
  else
    echo "M5_DIFF_STDOUT_IDENTICAL=no"
    rc=1
  fi
fi

rm -rf "$TMP"
echo "C2_FUZZ_RUN_RC=$rc"
if [ "$rc" -eq 0 ]; then
  echo "PASS c2_remote_fuzz"
else
  echo "FAIL c2_remote_fuzz"
fi
exit "$rc"
