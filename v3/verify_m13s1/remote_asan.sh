#!/usr/bin/env bash
# W3 scoped ASan-only isolated static build gate (M13-S1); no UBSan.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER=1798652216
JOBS="${M13S1_JOBS:-4}"
fail1() { echo "FAIL m13s1_verify_asan $*" >&2; exit 1; }
DEFAULT_BIN="$ROOT/src/luajit"
[ -x "$DEFAULT_BIN" ] || fail1 "default candidate binary missing: $DEFAULT_BIN"
sha256sum -c v3/verify_m13s1/candidate_files.sha256 || fail1 "candidate hashes pre mismatch"
BUILD_DIR="$(mktemp -d /tmp/lj3_m13s1_asan.XXXXXX)" || fail1 "mktemp failed"
cleanup() { rm -rf -- "$BUILD_DIR" 2>/dev/null || true; }
trap cleanup EXIT
echo "ASAN_SCOPE=asan-only"
echo "ASAN_BUILD_DIR=$BUILD_DIR"
CC_BIN="${M13S1_ASAN_CC:-gcc}"
command -v "$CC_BIN" >/dev/null 2>&1 || fail1 "compiler not found: $CC_BIN"
SAN_CFLAGS="-fsanitize=address -fno-omit-frame-pointer"
SAN_LDFLAGS="-fsanitize=address"
SAN_BUILD_OPT="detect_leaks=0"
SAN_RUN_OPT="detect_leaks=0:halt_on_error=1"
ASAN_LUA_PATH="./src/?.lua;./src/?/init.lua;;"
echo "ASAN_BUILD_OPTIONS=$SAN_BUILD_OPT"
echo "ASAN_RUN_OPTIONS=$SAN_RUN_OPT"
printf 'int main(void){return 0;}\n' > "$BUILD_DIR/sanprobe.c"
if ! "$CC_BIN" $SAN_CFLAGS "$BUILD_DIR/sanprobe.c" -o "$BUILD_DIR/sanprobe" \
     >"$BUILD_DIR/sanprobe.log" 2>&1; then
  cat "$BUILD_DIR/sanprobe.log" >&2 || true
  fail1 "ASan toolchain unavailable"
fi
rm -f "$BUILD_DIR/sanprobe.c" "$BUILD_DIR/sanprobe" "$BUILD_DIR/sanprobe.log"
for item in Makefile src dynasm test; do
  [ -e "$ROOT/$item" ] || fail1 "missing $ROOT/$item"
  cp -R "$ROOT/$item" "$BUILD_DIR/" || fail1 "copy $item failed"
done
printf '%s\n' "$RELVER" > "$BUILD_DIR/.relver" || fail1 "write .relver failed"
(cd "$BUILD_DIR" && make -C src clean >/dev/null 2>&1) || true
HOST_LOG="$BUILD_DIR/build_host_tools.log"
timeout 600 make -C "$BUILD_DIR/src" -j"$JOBS" CC="$CC_BIN" \
  host/minilua host/buildvm host/buildvm_arch.h >"$HOST_LOG" 2>&1
HOST_RC=$?
HOST_WARN=$(grep -Eic 'warning:' "$HOST_LOG" || true)
HOST_ERR=$(grep -Eic 'error:' "$HOST_LOG" || true)
HOST_ROLL=$(grep -Eic 'rolling back' "$HOST_LOG" || true)
HOST_SAN=$(grep -Eic 'AddressSanitizer|LeakSanitizer' "$HOST_LOG" || true)
echo "ASAN_HOST_BUILD_RC=$HOST_RC WARN=$HOST_WARN ERR=$HOST_ERR ROLL=$HOST_ROLL DIAG=$HOST_SAN"
if [ "$HOST_RC" -ne 0 ] || [ "$HOST_ERR" -ne 0 ] || [ "$HOST_ROLL" -ne 0 ] || [ "$HOST_SAN" -ne 0 ]; then
  tail -50 "$HOST_LOG" >&2 || true
  fail1 "host tools build failed"
fi
AS_LOG="$BUILD_DIR/build_asan.log"
ASAN_OPTIONS="$SAN_BUILD_OPT" timeout 1200 make -C "$BUILD_DIR" -j"$JOBS" \
  BUILDMODE=static CC="$CC_BIN" XCFLAGS="$SAN_CFLAGS" LDFLAGS="$SAN_LDFLAGS" \
  >"$AS_LOG" 2>&1
AS_RC=$?
AS_WARN=$(grep -Eic 'warning:' "$AS_LOG" || true)
AS_ERR=$(grep -Eic 'error:' "$AS_LOG" || true)
AS_ROLL=$(grep -Eic 'rolling back' "$AS_LOG" || true)
AS_SAN=$(grep -Eic 'AddressSanitizer|LeakSanitizer' "$AS_LOG" || true)
echo "ASAN_BUILD_RC=$AS_RC WARN=$AS_WARN ERR=$AS_ERR ROLL=$AS_ROLL DIAG=$AS_SAN"
if [ "$AS_RC" -ne 0 ] || [ "$AS_ERR" -ne 0 ] || [ "$AS_ROLL" -ne 0 ] || [ "$AS_SAN" -ne 0 ]; then
  tail -50 "$AS_LOG" >&2 || true
  fail1 "ASan-only build failed"
fi
AS_BIN="$BUILD_DIR/src/luajit"
[ -x "$AS_BIN" ] || fail1 "ASan binary missing"
AS_VERSION="$(ASAN_OPTIONS="$SAN_RUN_OPT" "$AS_BIN" -v 2>&1 || true)"
echo "ASAN_LUA_VERSION=$AS_VERSION"
echo "ASAN_LUA_SHA256=$(sha256sum "$AS_BIN" | awk '{print $1}')"
case "$AS_VERSION" in
  *"LuaJIT 2.1.$RELVER"*) ;;
  *) fail1 "ASan version/relver mismatch: $AS_VERSION" ;;
esac

AS_FAILS=0
check_no_diag() {
  local err="$1" label="$2"
  if [ -s "$err" ] || grep -qE 'AddressSanitizer|LeakSanitizer' "$err"; then
    echo "FAIL m13s1_verify_asan stderr/diagnostic in $label"
    head -20 "$err" >&2 || true
    AS_FAILS=$((AS_FAILS + 1))
    return 1
  fi
  return 0
}
run_as_lua() {
  local label="$1" mode="$2" file="$3" kind="$4" mflag=""
  [ "$mode" = "joff" ] && mflag="-joff"
  local out="/tmp/lj3_m13s1_as_${label}.out" err="/tmp/lj3_m13s1_as_${label}.err" rc=0
  (cd "$BUILD_DIR" && timeout 660 env LUA_PATH="$ASAN_LUA_PATH" LUA_INIT= \
    ASAN_OPTIONS="$SAN_RUN_OPT" "$AS_BIN" $mflag "$file") >"$out" 2>"$err" || rc=$?
  local diag=0
  grep -qE 'AddressSanitizer|LeakSanitizer' "$err" && diag=1
  echo "ASAN_RUN $label mode=$mode RC=$rc DIAG=$diag"
  if [ "$kind" = "candidate" ]; then
    cat "$out"
  else
    tail -3 "$out" || true
  fi
  [ -s "$err" ] && { echo "ASAN_RUN $label STDERR:"; cat "$err"; }
  local bad=0
  if [ "$rc" -ne 0 ] || [ "$diag" -ne 0 ] || [ -s "$err" ] || grep -q '^FAIL ' "$out"; then bad=1; fi
  if [ "$kind" = "candidate" ]; then
    grep -q '^M13S1_OK checks=22677 ' "$out" && grep -q ' keys=13$' "$out" || bad=1
  elif [ "$kind" = "diff" ]; then
    grep -q '^M13S1_DIFF_PASS' "$out" || bad=1
  fi
  if [ "$bad" -ne 0 ]; then
    AS_FAILS=$((AS_FAILS + 1))
    echo "FAIL m13s1_verify_asan label=$label mode=$mode rc=$rc"
  fi
  rm -f "$out" "$err"
  return 0
}

echo "=== ASan-only selftest ==="
AS_SEL_OUT=/tmp/lj3_m13s1_as_selftest.out
AS_SEL_ERR=/tmp/lj3_m13s1_as_selftest.err
(cd "$BUILD_DIR" && timeout 60 env LUA_PATH="$ASAN_LUA_PATH" LUA_INIT= \
  ASAN_OPTIONS="$SAN_RUN_OPT" "$AS_BIN" -e \
  'local xi=require("jit.xi"); io.write("SELFTEST ", tostring(xi._verify_selftest()), "\n")') \
  >"$AS_SEL_OUT" 2>"$AS_SEL_ERR"
AS_SEL_RC=$?
echo "ASAN_SELFTEST_RC=$AS_SEL_RC OUT=$(cat "$AS_SEL_OUT")"
[ -s "$AS_SEL_ERR" ] && cat "$AS_SEL_ERR" >&2
if [ "$AS_SEL_RC" -ne 0 ] || [ -s "$AS_SEL_ERR" ] || ! grep -q 'SELFTEST[[:space:]]*true' "$AS_SEL_OUT"; then
  AS_FAILS=$((AS_FAILS + 1))
  echo "FAIL m13s1_verify_asan selftest"
fi
rm -f "$AS_SEL_OUT" "$AS_SEL_ERR"

echo "=== ASan-only candidate test + diff + legacy smoke both lanes ==="
run_as_lua candidate_default default test/v3/xi_ssa_m13s1.lua candidate
run_as_lua candidate_joff joff test/v3/xi_ssa_m13s1.lua candidate
run_as_lua diff_default default test/v3/xi_ssa_m13s1_diff.lua diff
run_as_lua diff_joff joff test/v3/xi_ssa_m13s1_diff.lua diff
for f in xi_ssa_m11.lua xi_ssa_m11s2.lua xi_ssa_m12s1.lua xi_ssa_m12s2.lua; do
  [ -f "$BUILD_DIR/test/v3/$f" ] || { echo "FAIL m13s1_verify_asan missing test $f"; AS_FAILS=$((AS_FAILS + 1)); continue; }
  run_as_lua "legacy_${f%.lua}_default" default "test/v3/$f" legacy
  run_as_lua "legacy_${f%.lua}_joff" joff "test/v3/$f" legacy
done

echo "=== ASan-only diff stdout parity with main default binary ==="
AS_D_OUT=/tmp/lj3_m13s1_as_d.out; AS_D_ERR=/tmp/lj3_m13s1_as_d.err
(cd "$BUILD_DIR" && timeout 660 env LUA_PATH="$ASAN_LUA_PATH" LUA_INIT= \
  ASAN_OPTIONS="$SAN_RUN_OPT" "$AS_BIN" -joff test/v3/xi_ssa_m13s1_diff.lua) \
  >"$AS_D_OUT" 2>"$AS_D_ERR"
RC_AS_D=$?
MAIN_D_OUT=/tmp/lj3_m13s1_main_as_d.out; MAIN_D_ERR=/tmp/lj3_m13s1_main_as_d.err
(cd "$ROOT" && timeout 360 env LUA_PATH="$ASAN_LUA_PATH" LUA_INIT= "$DEFAULT_BIN" test/v3/xi_ssa_m13s1_diff.lua) \
  >"$MAIN_D_OUT" 2>"$MAIN_D_ERR"
RC_MAIN_D=$?
ASA="$(sha256sum "$AS_D_OUT" | awk '{print $1}')"
MA="$(sha256sum "$MAIN_D_OUT" | awk '{print $1}')"
echo "ASAN_DIFF_PARITY_RC as=$RC_AS_D main=$RC_MAIN_D SHA as=$ASA main=$MA"
check_no_diag "$AS_D_ERR" "diff_parity_as" || true
if [ "$RC_AS_D" -ne 0 ] || [ "$RC_MAIN_D" -ne 0 ] || \
   [ -s "$MAIN_D_ERR" ] || grep -q '^FAIL ' "$AS_D_OUT" || \
   grep -q '^FAIL ' "$MAIN_D_OUT" || [ "$ASA" != "$MA" ]; then
  AS_FAILS=$((AS_FAILS + 1))
  echo "FAIL m13s1_verify_asan diff stdout parity"
fi
rm -f "$AS_D_OUT" "$AS_D_ERR" "$MAIN_D_OUT" "$MAIN_D_ERR"

sha256sum -c v3/verify_m13s1/candidate_files.sha256 || fail1 "candidate hashes post mismatch"
cleanup
trap - EXIT
echo "ASAN_TMP_REMOVED=$([ ! -e "$BUILD_DIR" ] && echo true || echo false)"
echo "ASAN_SCOPED_FAILURES=$AS_FAILS"
if [ "$AS_FAILS" -ne 0 ]; then
  echo "M13S1_ASAN_ONLY_GATE=FAIL"
  exit 1
fi
echo "M13S1_ASAN_ONLY_GATE=PASS (scope=address-only; combined ASan+UBSan not built/run/claimed)"
exit 0
