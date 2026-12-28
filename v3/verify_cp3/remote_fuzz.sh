#!/usr/bin/env bash
# CP3 remote fuzzer/differential driver. Requires frozen numeric CP3_RELVER
# and fail-closed manifest/driver checks; records default vs -joff byte-exact
# stdout, deterministic seed/count coverage, stats isolation, and mutation
# sensitivity. Does not modify historical C2 evidence.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${CP3_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL CP3_RELVER not pinned numeric candidate relver: $RELVER"; exit 2;;
esac
for args in "--manifest-only" "--required-only" "--checkhook-source-only"; do
  if ! timeout 120 bash v3/verify_cp3/driver.sh $args; then
    echo "FAIL cp3 driver precheck $args failed"; exit 2
  fi
done
LJ=./src/luajit
TMP="${TMPDIR:-/tmp}/lj3_cp3_fuzz"
rm -rf "$TMP"; mkdir -p "$TMP"
rc=0
SEED="${CP3_FUZZ_SEED:-20261227}"
CASES="${CP3_FUZZ_CASES:-120}"
EXTRA_SEED="${CP3_FUZZ_EXTRA_SEED:-424242}"
EXTRA_CASES="${CP3_FUZZ_EXTRA_CASES:-48}"
DET_SEED="${CP3_FUZZ_DETERMINISM_SEED:-777}"
DET_CASES="${CP3_FUZZ_DETERMINISM_CASES:-8}"

echo "CP3_RELVER=$RELVER"
echo "=== selftest ==="
timeout 60 env LUA_PATH= LUA_INIT= "$LJ" -e \
  'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())'
r=$?; echo "SELFTEST_RC=$r"; [ "$r" -eq 0 ] || rc=1

echo "=== cp3 fuzz default seed=$SEED cases=$CASES ==="
timeout 300 env LUA_PATH= LUA_INIT= "$LJ" v3/verify_cp3/fuzz_runner.lua \
  --seed "$SEED" --cases "$CASES" --stats-out "$TMP/stats_default.txt" \
  > "$TMP/fuzz_default.out" 2>&1
r=$?; echo "FUZZ_DEFAULT_RC=$r"; [ "$r" -eq 0 ] || rc=1
tail -4 "$TMP/fuzz_default.out"
grep -c '^CASE' "$TMP/fuzz_default.out" | sed 's/^/FUZZ_DEFAULT_CASE_LINES=/'
grep -c 'expect=accept' "$TMP/fuzz_default.out" | sed 's/^/FUZZ_DEFAULT_ACCEPT_CASES=/'
grep -c 'expect=reject_jit' "$TMP/fuzz_default.out" | sed 's/^/FUZZ_DEFAULT_REJECT_JIT_CASES=/'
grep -c 'expect=reject_m2' "$TMP/fuzz_default.out" | sed 's/^/FUZZ_DEFAULT_REJECT_M2_CASES=/'
sha256sum "$TMP/fuzz_default.out"

echo "=== cp3 fuzz -joff seed=$SEED cases=$CASES ==="
timeout 300 env LUA_PATH= LUA_INIT= "$LJ" -joff \
  v3/verify_cp3/fuzz_runner.lua \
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
  diff -u "$TMP/fuzz_default.out" "$TMP/fuzz_joff.out" | head -60 || true
  rc=1
fi
echo "=== cp3 fuzz mode stats (default) ==="
cat "$TMP/stats_default.txt" 2>/dev/null || true
echo "=== cp3 fuzz mode stats (-joff) ==="
cat "$TMP/stats_joff.txt" 2>/dev/null || true

echo "=== cp3 fuzz extra seed=$EXTRA_SEED cases=$EXTRA_CASES ==="
timeout 200 env LUA_PATH= LUA_INIT= "$LJ" v3/verify_cp3/fuzz_runner.lua \
  --seed "$EXTRA_SEED" --cases "$EXTRA_CASES" \
  --stats-out "$TMP/stats_extra_default.txt" > "$TMP/fuzz_extra_default.out" 2>&1
r=$?; echo "FUZZ_EXTRA_DEFAULT_RC=$r"; [ "$r" -eq 0 ] || rc=1
tail -2 "$TMP/fuzz_extra_default.out"
timeout 200 env LUA_PATH= LUA_INIT= "$LJ" -joff \
  v3/verify_cp3/fuzz_runner.lua --seed "$EXTRA_SEED" --cases "$EXTRA_CASES" \
  --stats-out "$TMP/stats_extra_joff.txt" > "$TMP/fuzz_extra_joff.out" 2>&1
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

echo "=== cp3 fuzz deterministic repeat seed=$DET_SEED cases=$DET_CASES ==="
timeout 120 env LUA_PATH= LUA_INIT= "$LJ" v3/verify_cp3/fuzz_runner.lua \
  --seed "$DET_SEED" --cases "$DET_CASES" > "$TMP/det_a.out" 2>&1
r=$?; echo "DET_A_RC=$r"; [ "$r" -eq 0 ] || rc=1
timeout 120 env LUA_PATH= LUA_INIT= "$LJ" -joff v3/verify_cp3/fuzz_runner.lua \
  --seed "$DET_SEED" --cases "$DET_CASES" > "$TMP/det_b.out" 2>&1
r=$?; echo "DET_B_RC=$r"; [ "$r" -eq 0 ] || rc=1
sha256sum "$TMP/det_a.out" "$TMP/det_b.out"
if cmp -s "$TMP/det_a.out" "$TMP/det_b.out"; then
  echo "DET_REPEAT_STDOUT_IDENTICAL=yes"
else
  echo "DET_REPEAT_STDOUT_IDENTICAL=no"; rc=1
fi

echo "=== cp3 fuzz mutation sensitivity ==="
timeout 180 env LUA_PATH= LUA_INIT= LJ="$PWD/src/luajit" \
  bash v3/verify_cp3/fuzz_mutation_check.sh
r=$?; echo "FUZZ_MUTATION_CHECK_RC=$r"; [ "$r" -eq 0 ] || rc=1

rm -rf "$TMP"
echo "CP3_FUZZ_REMOTE_RC=$rc"
if [ "$rc" -eq 0 ]; then echo "PASS cp3_remote_fuzz"; else echo "FAIL cp3_remote_fuzz"; fi
exit "$rc"
