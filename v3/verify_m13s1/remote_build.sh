#!/usr/bin/env bash
# W3 independent clean build + main candidate test/x30 gate (M13-S1).
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER=1798652216
W2_LUA_SHA256=edd4cf884a384ac54bb39c9d8a0b1c323dff6da65604cceb0daee6908e4bd3b4
fail1() { echo "FAIL m13s1_verify_build $*" >&2; exit 1; }
echo "BUILD_ROOT=$ROOT"
echo "RELVER_PRE=$(cat .relver 2>/dev/null || true)"
echo "=== candidate file hashes pre ==="
sha256sum -c v3/verify_m13s1/candidate_files.sha256 || fail1 "candidate file hashes pre mismatch"
printf '%s\n' "$RELVER" > .relver || fail1 "write .relver failed"
echo "RELVER=$(cat .relver)"
rm -f /tmp/lj3_m13s1_clean.log /tmp/lj3_m13s1_build.log
timeout 600 make -C src clean >/tmp/lj3_m13s1_clean.log 2>&1
CLEAN_RC=$?
timeout 1200 make -C src -j"$(nproc)" >/tmp/lj3_m13s1_build.log 2>&1
BUILD_RC=$?
WARN_LINES=$(grep -Eic 'warning:' /tmp/lj3_m13s1_build.log || true)
ERR_LINES=$(grep -Eic 'error:' /tmp/lj3_m13s1_build.log || true)
ROLLING_LINES=$(grep -Eic 'rolling back' /tmp/lj3_m13s1_build.log || true)
echo "CLEAN_RC=$CLEAN_RC"
echo "BUILD_RC=$BUILD_RC"
echo "WARN_LINES=$WARN_LINES"
echo "ERR_LINES=$ERR_LINES"
echo "ROLLING_LINES=$ROLLING_LINES"
tail -20 /tmp/lj3_m13s1_build.log || true
if [ "$CLEAN_RC" -ne 0 ] || [ "$BUILD_RC" -ne 0 ] || [ "$WARN_LINES" -ne 0 ] || \
   [ "$ERR_LINES" -ne 0 ] || [ "$ROLLING_LINES" -ne 0 ]; then
  tail -40 /tmp/lj3_m13s1_build.log >&2 || true
  tail -20 /tmp/lj3_m13s1_clean.log >&2 || true
  fail1 "clean build gate failed clean=$CLEAN_RC build=$BUILD_RC warn=$WARN_LINES err=$ERR_LINES rolling=$ROLLING_LINES"
fi
[ -x ./src/luajit ] || fail1 "src/luajit missing"
BIN_VERSION="$(./src/luajit -v 2>&1 || true)"
echo "BUILD_LUA_VERSION=$BIN_VERSION"
case "$BIN_VERSION" in
  *"LuaJIT 2.1.$RELVER"*) ;;
  *) fail1 "binary version/relver mismatch: $BIN_VERSION" ;;
esac
BUILD_SHA="$(sha256sum ./src/luajit | awk '{print $1}')"
echo "BUILD_LUA_SHA256=$BUILD_SHA"
echo "W2_BINARY_SHA256=$W2_LUA_SHA256"
if [ "$BUILD_SHA" = "$W2_LUA_SHA256" ]; then echo "BUILD_SHA_MATCH_W2=1"; else echo "BUILD_SHA_MATCH_W2=0"; fi
echo "=== candidate file hashes post-build ==="
sha256sum -c v3/verify_m13s1/candidate_files.sha256 || fail1 "candidate file hashes post-build mismatch"
rm -f /tmp/lj3_m13s1_clean.log /tmp/lj3_m13s1_build.log

echo "=== main candidate test default + -joff ==="
main_fail=0
run_test() {
  local label="$1" mode="$2" file="$3" mflag=""
  [ "$mode" = "joff" ] && mflag="-joff"
  local out="/tmp/lj3_m13s1_${label}.out" err="/tmp/lj3_m13s1_${label}.err" rc=0
  timeout 300 env LUA_PATH= LUA_INIT= ./src/luajit $mflag "$file" >"$out" 2>"$err" || rc=$?
  echo "TEST_${label}_RC=$rc"
  cat "$out" || true
  if [ -s "$err" ]; then echo "TEST_${label}_STDERR:"; cat "$err"; fi
  if [ "$rc" -ne 0 ] || [ -s "$err" ] || \
     ! grep -q '^M13S1_OK checks=22677 ' "$out" || \
     ! grep -q ' keys=13$' "$out"; then
    echo "FAIL m13s1_verify_build main test $label mode=$mode"
    main_fail=$((main_fail + 1))
  fi
  rm -f "$out" "$err"
  return 0
}
run_test candidate_default default test/v3/xi_ssa_m13s1.lua
run_test candidate_joff joff test/v3/xi_ssa_m13s1.lua

echo "=== main candidate test x30 both lanes ==="
x30_fail=0
W2_X30_SHA=
for lane in default joff; do
  mflag=""; [ "$lane" = joff ] && mflag="-joff"
  ok=0; unique=1; sha_ref=""
  out="/tmp/lj3_m13s1_x30_${lane}.out"; err="/tmp/lj3_m13s1_x30_${lane}.err"
  for i in $(seq 1 30); do
    rc=0
    timeout 300 env LUA_PATH= LUA_INIT= ./src/luajit $mflag test/v3/xi_ssa_m13s1.lua >"$out" 2>"$err" || rc=$?
    if [ "$rc" -eq 0 ] && [ ! -s "$err" ] && grep -q '^M13S1_OK checks=22677 ' "$out"; then
      ok=$((ok + 1))
      h="$(sha256sum "$out" | awk '{print $1}')"
      if [ -z "$sha_ref" ]; then sha_ref="$h"; elif [ "$h" != "$sha_ref" ]; then unique=2; fi
    fi
  done
  rm -f "$out" "$err"
  echo "X30_LANE=$lane RUNS=30 OK=$ok UNIQUE=$unique SHA=$sha_ref"
  if [ "$sha_ref" = "$W2_X30_SHA" ]; then echo "X30_${lane}_SHA_MATCH_W2=1"; else echo "X30_${lane}_SHA_MATCH_W2=0"; fi
  if [ "$ok" -ne 30 ] || [ "$unique" -ne 1 ] || [ -z "$sha_ref" ]; then
    echo "FAIL m13s1_verify_build x30 lane=$lane ok=$ok unique=$unique sha=$sha_ref"
    x30_fail=$((x30_fail + 1))
  fi
done
echo "M13S1_BUILD_COMMON_FAILURES=$((main_fail + x30_fail))"
if [ "$main_fail" -ne 0 ] || [ "$x30_fail" -ne 0 ]; then
  echo "M13S1_BUILD_GATE=FAIL"
  exit 1
fi
echo "M13S1_BUILD_GATE=PASS"
exit 0
