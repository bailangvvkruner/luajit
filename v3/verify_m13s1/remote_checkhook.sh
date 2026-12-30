#!/usr/bin/env bash
# W3 scoped CHECKHOOK isolated static build gate (M13-S1).
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER=1798652216
JOBS="${M13S1_JOBS:-4}"
fail1() { echo "FAIL m13s1_verify_checkhook $*" >&2; exit 1; }
DEFAULT_BIN="$ROOT/src/luajit"
[ -x "$DEFAULT_BIN" ] || fail1 "default candidate binary missing: $DEFAULT_BIN"
sha256sum -c v3/verify_m13s1/candidate_files.sha256 || fail1 "candidate hashes pre mismatch"
BUILD_DIR="$(mktemp -d /tmp/lj3_m13s1_checkhook.XXXXXX)" || fail1 "mktemp failed"
cleanup() { rm -rf -- "$BUILD_DIR" 2>/dev/null || true; }
trap cleanup EXIT
echo "CHECKHOOK_BUILD_DIR=$BUILD_DIR"
for item in Makefile src dynasm test; do
  [ -e "$ROOT/$item" ] || fail1 "missing $ROOT/$item"
  cp -R "$ROOT/$item" "$BUILD_DIR/" || fail1 "copy $item failed"
done
printf '%s\n' "$RELVER" > "$BUILD_DIR/.relver" || fail1 "write .relver failed"
(cd "$BUILD_DIR" && make -C src clean >/dev/null 2>&1) || true
CH_LOG="$BUILD_DIR/build_checkhook.log"
timeout 1200 make -C "$BUILD_DIR" -j"$JOBS" BUILDMODE=static CC=gcc \
  XCFLAGS="-DLUAJIT_ENABLE_CHECKHOOK" >"$CH_LOG" 2>&1
CH_BUILD_RC=$?
CH_WARN=$(grep -Eic 'warning:' "$CH_LOG" || true)
CH_ERR=$(grep -Eic 'error:' "$CH_LOG" || true)
CH_ROLL=$(grep -Eic 'rolling back' "$CH_LOG" || true)
echo "CHECKHOOK_BUILD_RC=$CH_BUILD_RC"
echo "CHECKHOOK_WARN_LINES=$CH_WARN"
echo "CHECKHOOK_ERR_LINES=$CH_ERR"
echo "CHECKHOOK_ROLLING_LINES=$CH_ROLL"
if [ "$CH_BUILD_RC" -ne 0 ] || [ "$CH_WARN" -ne 0 ] || [ "$CH_ERR" -ne 0 ] || [ "$CH_ROLL" -ne 0 ]; then
  tail -50 "$CH_LOG" >&2 || true
  fail1 "checkhook build gate failed"
fi
CH_BIN="$BUILD_DIR/src/luajit"
[ -x "$CH_BIN" ] || fail1 "checkhook binary missing"
CH_VERSION="$(env ASAN_OPTIONS= "$CH_BIN" -v 2>&1 || true)"
echo "CHECKHOOK_LUA_VERSION=$CH_VERSION"
echo "CHECKHOOK_LUA_SHA256=$(sha256sum "$CH_BIN" | awk '{print $1}')"
case "$CH_VERSION" in
  *"LuaJIT 2.1.$RELVER"*) ;;
  *) fail1 "checkhook version/relver mismatch: $CH_VERSION" ;;
esac

CH_FAILS=0
run_ch_lua() {
  local label="$1" mode="$2" file="$3" kind="$4" mflag=""
  [ "$mode" = "joff" ] && mflag="-joff"
  local out="/tmp/lj3_m13s1_ch_${label}.out" err="/tmp/lj3_m13s1_ch_${label}.err" rc=0
  (cd "$BUILD_DIR" && timeout 360 env LUA_PATH= LUA_INIT= "$CH_BIN" $mflag "$file") \
    >"$out" 2>"$err" || rc=$?
  local diag=0
  grep -qE 'AddressSanitizer|LeakSanitizer|runtime error|PANIC' "$err" && diag=1
  echo "CHECKHOOK_RUN $label mode=$mode RC=$rc DIAG=$diag"
  if [ "$kind" = "candidate" ]; then
    cat "$out"
  else
    tail -3 "$out" || true
  fi
  [ -s "$err" ] && { echo "CHECKHOOK_RUN $label STDERR:"; cat "$err"; }
  local bad=0
  if [ "$rc" -ne 0 ] || [ "$diag" -ne 0 ] || [ -s "$err" ] || grep -q '^FAIL ' "$out"; then bad=1; fi
  if [ "$kind" = "candidate" ]; then
    grep -q '^M13S1_OK checks=22677 ' "$out" && grep -q ' keys=13$' "$out" || bad=1
  elif [ "$kind" = "diff" ]; then
    grep -q '^M13S1_DIFF_PASS' "$out" || bad=1
  fi
  if [ "$bad" -ne 0 ]; then
    CH_FAILS=$((CH_FAILS + 1))
    echo "FAIL m13s1_verify_checkhook label=$label mode=$mode rc=$rc"
  fi
  rm -f "$out" "$err"
  return 0
}

echo "=== checkhook selftest ==="
CH_SEL_OUT=/tmp/lj3_m13s1_ch_selftest.out
CH_SEL_ERR=/tmp/lj3_m13s1_ch_selftest.err
(cd "$BUILD_DIR" && timeout 60 env LUA_PATH= LUA_INIT= "$CH_BIN" -e \
  'local xi=require("jit.xi"); io.write("SELFTEST ", tostring(xi._verify_selftest()), "\n")') \
  >"$CH_SEL_OUT" 2>"$CH_SEL_ERR"
CH_SEL_RC=$?
echo "CHECKHOOK_SELFTEST_RC=$CH_SEL_RC OUT=$(cat "$CH_SEL_OUT")"
[ -s "$CH_SEL_ERR" ] && cat "$CH_SEL_ERR" >&2
if [ "$CH_SEL_RC" -ne 0 ] || [ -s "$CH_SEL_ERR" ] || ! grep -q 'SELFTEST[[:space:]]*true' "$CH_SEL_OUT"; then
  CH_FAILS=$((CH_FAILS + 1))
  echo "FAIL m13s1_verify_checkhook selftest"
fi
rm -f "$CH_SEL_OUT" "$CH_SEL_ERR"

echo "=== checkhook candidate test + diff + legacy smoke both lanes ==="
run_ch_lua candidate_default default test/v3/xi_ssa_m13s1.lua candidate
run_ch_lua candidate_joff joff test/v3/xi_ssa_m13s1.lua candidate
run_ch_lua diff_default default test/v3/xi_ssa_m13s1_diff.lua diff
run_ch_lua diff_joff joff test/v3/xi_ssa_m13s1_diff.lua diff
for f in xi_ssa_m11.lua xi_ssa_m11s2.lua xi_ssa_m12s1.lua xi_ssa_m12s2.lua; do
  [ -f "$BUILD_DIR/test/v3/$f" ] || { echo "FAIL m13s1_verify_checkhook missing test $f"; CH_FAILS=$((CH_FAILS + 1)); continue; }
  run_ch_lua "legacy_${f%.lua}_default" default "test/v3/$f" legacy
  run_ch_lua "legacy_${f%.lua}_joff" joff "test/v3/$f" legacy
done

echo "=== checkhook diff stdout parity with main default binary ==="
CH_D_OUT=/tmp/lj3_m13s1_ch_d.out; CH_D_ERR=/tmp/lj3_m13s1_ch_d.err
(cd "$BUILD_DIR" && timeout 360 env LUA_PATH= LUA_INIT= "$CH_BIN" test/v3/xi_ssa_m13s1_diff.lua) \
  >"$CH_D_OUT" 2>"$CH_D_ERR"
RC_CH_D=$?
MAIN_D_OUT=/tmp/lj3_m13s1_main_d.out; MAIN_D_ERR=/tmp/lj3_m13s1_main_d.err
(cd "$ROOT" && timeout 360 env LUA_PATH= LUA_INIT= "$DEFAULT_BIN" test/v3/xi_ssa_m13s1_diff.lua) \
  >"$MAIN_D_OUT" 2>"$MAIN_D_ERR"
RC_MAIN_D=$?
CHA="$(sha256sum "$CH_D_OUT" | awk '{print $1}')"
MA="$(sha256sum "$MAIN_D_OUT" | awk '{print $1}')"
echo "CHECKHOOK_DIFF_PARITY_RC ch=$RC_CH_D main=$RC_MAIN_D SHA ch=$CHA main=$MA"
if [ "$RC_CH_D" -ne 0 ] || [ "$RC_MAIN_D" -ne 0 ] || \
   [ -s "$CH_D_ERR" ] || [ -s "$MAIN_D_ERR" ] || \
   grep -q '^FAIL ' "$CH_D_OUT" || grep -q '^FAIL ' "$MAIN_D_OUT" || \
   [ "$CHA" != "$MA" ]; then
  CH_FAILS=$((CH_FAILS + 1))
  echo "FAIL m13s1_verify_checkhook diff stdout parity"
fi
rm -f "$CH_D_OUT" "$CH_D_ERR" "$MAIN_D_OUT" "$MAIN_D_ERR"

sha256sum -c v3/verify_m13s1/candidate_files.sha256 || fail1 "candidate hashes post mismatch"
cleanup
trap - EXIT
echo "CHECKHOOK_TMP_REMOVED=$([ ! -e "$BUILD_DIR" ] && echo true || echo false)"
echo "CHECKHOOK_SCOPED_FAILURES=$CH_FAILS"
if [ "$CH_FAILS" -ne 0 ]; then
  echo "M13S1_CHECKHOOK_GATE=FAIL"
  exit 1
fi
echo "M13S1_CHECKHOOK_GATE=PASS"
exit 0
