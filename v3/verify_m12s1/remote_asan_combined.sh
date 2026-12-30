#!/usr/bin/env bash
# Verifier-owned PRESERVED combined ASan+UBSan wide diagnostic script (NOT the
# official M12-S1 ASan gate). Runs inside owbuild-builder:bookworm container,
# workspace luajit3_x64_m12s1_verify. The official gate is remote_asan.sh
# (AddressSanitizer-only per lead decision 004). This wide combined run is
# expected to FAIL due pre-existing unchanged baseline UBSan diagnostics in
# src/lj_parse.c and src/lj_func.c; it must be reported honestly and never
# claimed as combined ASan+UBSan PASS. Do not use this script as M12S1_ASAN_GATE.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
JOBS="${M12S1_ASAN_JOBS:-4}"
OUT_DIR="$ROOT/v3/verify_m12s1/logs_asan_combined"
mkdir -p "$OUT_DIR" || { echo "FAIL m12s1_asan cannot create $OUT_DIR" >&2; exit 2; }
rm -f "$OUT_DIR"/* 2>/dev/null || true

fail2() { echo "FAIL m12s1_asan $*" >&2; exit 2; }
fail1() { echo "FAIL m12s1_asan $*" >&2; exit 1; }

CCOMMIT="${M12S1_CANDIDATE_COMMIT:-}"
CTREE="${M12S1_CANDIDATE_TREE:-}"
CANDIDATE_RELVER="${M12S1_CANDIDATE_RELVER:-}"
CANDIDATE_MANIFEST_SHA256="${M12S1_CANDIDATE_MANIFEST_SHA256:-}"
CANDIDATE_LUA_SHA256="${M12S1_CANDIDATE_LUA_SHA256:-}"
[ -n "$CCOMMIT" ] && [ -n "$CTREE" ] && [ -n "$CANDIDATE_RELVER" ] &&
  [ -n "$CANDIDATE_MANIFEST_SHA256" ] && [ -n "$CANDIDATE_LUA_SHA256" ] ||
  fail2 "explicit candidate commit/tree/relver/manifest_sha/lua_sha are required"
export M12S1_CANDIDATE_COMMIT="$CCOMMIT" M12S1_CANDIDATE_TREE="$CTREE" \
       M12S1_CANDIDATE_RELVER="$CANDIDATE_RELVER" \
       M12S1_CANDIDATE_MANIFEST_SHA256="$CANDIDATE_MANIFEST_SHA256"
MANIFEST="${M12S1_CANDIDATE_MANIFEST:-v3/verify_m12s1/candidate_manifest.sha256}"

check_candidate_manifest() {
  local phase="$1" rc=0
  local mf="$MANIFEST"
  case "$mf" in /*) ;; *) mf="$ROOT/$mf" ;; esac
  timeout 120 bash v3/verify_m12s1/manifest_check.sh candidate --root "$ROOT" \
    --manifest "$mf" --expected-sha256 "$CANDIDATE_MANIFEST_SHA256" \
    >"$OUT_DIR/check_candidate_${phase}.out" 2>"$OUT_DIR/check_candidate_${phase}.err" || rc=$?
  echo "MANIFEST_CANDIDATE_${phase}_RC=$rc"
  cat "$OUT_DIR/check_candidate_${phase}.out"
  [ -s "$OUT_DIR/check_candidate_${phase}.err" ] && cat "$OUT_DIR/check_candidate_${phase}.err" >&2
  return "$rc"
}

ORACLE_SRC="${M12S1_ORACLE_SRC:-$ROOT/v3/verify_m12s1/oracle_src}"
ORACLE_MANIFEST="$ROOT/v3/verify_m12s1/oracle_manifest.sha256"
ORACLE_MANIFEST_SHA="9f5e02d67e50c3c76d01799b214f15bb6fbb5e61931cccf81248c00bcc2941ec"
ORACLE_COMMIT="b82d612fe6d4d9901e63cb9fb9d7ddd201b03180"
ORACLE_TREE="08b6b9343928584ba1e650c3b56d0187a258ed05"
ORACLE_RELVER="${M12S1_ORACLE_RELVER:-}"
check_candidate_manifest pre || fail2 "candidate manifest check failed before ASan build"
[ "$ORACLE_RELVER" = "1795877850" ] || fail2 "official oracle relver mismatch: $ORACLE_RELVER"
[ "${M12S1_ORACLE_COMMIT:-$ORACLE_COMMIT}" = "$ORACLE_COMMIT" ] || fail2 "official oracle commit mismatch"
[ "${M12S1_ORACLE_TREE:-$ORACLE_TREE}" = "$ORACLE_TREE" ] || fail2 "official oracle tree mismatch"
timeout 120 bash v3/verify_m12s1/manifest_check.sh oracle --root "$ORACLE_SRC" \
  --manifest "$ORACLE_MANIFEST" --expected-sha256 "$ORACLE_MANIFEST_SHA" \
  >"$OUT_DIR/check_oracle_pre.out" 2>"$OUT_DIR/check_oracle_pre.err" || {
  cat "$OUT_DIR/check_oracle_pre.err" >&2; fail2 "oracle manifest check failed before ASan"; }
echo "MANIFEST_ORACLE_pre_RC=0"
cat "$OUT_DIR/check_oracle_pre.out"
ORACLE_LUA="$ORACLE_SRC/src/luajit"
[ -x "$ORACLE_LUA" ] || fail1 "official oracle binary missing; run remote_probe first: $ORACLE_LUA"
ORACLE_LUA_VERSION="$("$ORACLE_LUA" -v 2>&1 || true)"
echo "ORACLE_LUA_SHA256=$(sha256sum "$ORACLE_LUA" | awk '{print $1}')"
echo "ORACLE_LUA_VERSION=$ORACLE_LUA_VERSION"
case "$ORACLE_LUA_VERSION" in
  *"LuaJIT 2.1.$ORACLE_RELVER"*) ;;
  *) fail1 "official oracle version mismatch: $ORACLE_LUA_VERSION" ;;
esac
DEFAULT_BIN="$ROOT/src/luajit"
[ -x "$DEFAULT_BIN" ] || fail2 "default candidate binary missing: $DEFAULT_BIN"
[ "$(sha256sum "$DEFAULT_BIN" | awk '{print $1}')" = "$CANDIDATE_LUA_SHA256" ] ||
  fail2 "default candidate binary sha mismatch"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lj3_m12s1_asan_combined.XXXXXX")" || fail2 "mktemp failed"
cleanup() { rm -rf -- "$BUILD_DIR" 2>/dev/null || true; }
trap cleanup EXIT
echo "ASAN_COMBINED_SCOPE=address+undefined"
echo "ASAN_BUILD_DIR=$BUILD_DIR"
CC_BIN="${M12S1_ASAN_CC:-gcc}"
command -v "$CC_BIN" >/dev/null 2>&1 || fail1 "sanitizer compiler not found: $CC_BIN"
SAN_CFLAGS="-fsanitize=address,undefined -fno-omit-frame-pointer -fno-sanitize=alignment"
SAN_LDFLAGS="-fsanitize=address,undefined"
SAN_PROBE_C="$BUILD_DIR/sanprobe.c"
SAN_PROBE_BIN="$BUILD_DIR/sanprobe"
printf 'int main(void){return 0;}\n' > "$SAN_PROBE_C"
if ! "$CC_BIN" $SAN_CFLAGS "$SAN_PROBE_C" -o "$SAN_PROBE_BIN" >"$BUILD_DIR/sanprobe.log" 2>&1; then
  sed -n '1,20p' "$BUILD_DIR/sanprobe.log" >&2
  fail1 "sanitizer toolchain unavailable"
fi
rm -f "$SAN_PROBE_C" "$SAN_PROBE_BIN" "$BUILD_DIR/sanprobe.log"
for item in Makefile src dynasm v3 test; do
  [ -e "$ROOT/$item" ] || fail1 "missing $ROOT/$item"
  cp -R "$ROOT/$item" "$BUILD_DIR/" || fail1 "copy $item failed"
done
rm -rf "$BUILD_DIR/v3/verify_m12s1/logs" "$BUILD_DIR/v3/verify_m12s1/logs_legacy" \
       "$BUILD_DIR/v3/verify_m12s1/logs_checkhook" "$BUILD_DIR/v3/verify_m12s1/logs_asan" \
       "$BUILD_DIR/v3/verify_m12s1/logs_asan_combined" "$BUILD_DIR/v3/verify_m12s1/oracle_src" 2>/dev/null || true
printf '%s\n' "$CANDIDATE_RELVER" > "$BUILD_DIR/.relver" || fail1 "write .relver failed"
(cd "$BUILD_DIR" && make -C src clean >/dev/null 2>&1) || true
HOST_LOG="$BUILD_DIR/build_host_tools.log"
# Build host generators clean (uninstrumented). The baseline DynASM host
# generator has pointer-offset UB diagnostics under UBSan; host tools are
# build-time-only and must not be sanitizer-instrumented. Target code is still
# fully instrumented below; any target sanitizer diagnostic fails closed.
timeout 600 make -C "$BUILD_DIR/src" -j"$JOBS" CC="$CC_BIN" \
  host/minilua host/buildvm host/buildvm_arch.h >"$HOST_LOG" 2>&1
host_build_rc=$?
host_warn=$(grep -Eic 'warning:' "$HOST_LOG" || true)
host_err=$(grep -Eic 'error:' "$HOST_LOG" || true)
host_roll=$(grep -Eic 'rolling back' "$HOST_LOG" || true)
host_san=$(grep -Eic 'runtime error:|AddressSanitizer|UndefinedBehaviorSanitizer|LeakSanitizer' "$HOST_LOG" || true)
echo "ASAN_HOST_BUILD_RC=$host_build_rc"
echo "ASAN_HOST_BUILD_WARN_LINES=$host_warn"
echo "ASAN_HOST_BUILD_ERR_LINES=$host_err"
echo "ASAN_HOST_BUILD_ROLLING_LINES=$host_roll"
echo "ASAN_HOST_BUILD_DIAGNOSTICS=$host_san"
if [ "$host_build_rc" -ne 0 ] || [ "$host_err" -ne 0 ] || [ "$host_roll" -ne 0 ] || [ "$host_san" -ne 0 ]; then
  tail -50 "$HOST_LOG" >&2 || true
  fail1 "clean host-tool build failed"
fi
ASAN_LOG="$BUILD_DIR/build_asan.log"
ASAN_BUILD_OPTIONS="detect_leaks=0"
ASAN_RUN_OPTIONS="detect_leaks=0:halt_on_error=1"
UBSAN_RUN_OPTIONS="print_stacktrace=1:halt_on_error=1"
echo "ASAN_BUILD_OPTIONS=$ASAN_BUILD_OPTIONS"
echo "ASAN_RUN_OPTIONS=$ASAN_RUN_OPTIONS UBSAN_RUN_OPTIONS=$UBSAN_RUN_OPTIONS"
ASAN_OPTIONS="$ASAN_BUILD_OPTIONS" UBSAN_OPTIONS="$UBSAN_RUN_OPTIONS" timeout 1200 \
  make -C "$BUILD_DIR" -j"$JOBS" \
  BUILDMODE=static CC="$CC_BIN" XCFLAGS="$SAN_CFLAGS" LDFLAGS="$SAN_LDFLAGS" \
  >"$ASAN_LOG" 2>&1
as_build_rc=$?
as_warn=$(grep -Eic 'warning:' "$ASAN_LOG" || true)
as_err=$(grep -Eic 'error:' "$ASAN_LOG" || true)
as_roll=$(grep -Eic 'rolling back' "$ASAN_LOG" || true)
as_diag=$(grep -Eic 'runtime error:|AddressSanitizer|UndefinedBehaviorSanitizer|LeakSanitizer' "$ASAN_LOG" || true)
echo "ASAN_BUILD_RC=$as_build_rc"
echo "ASAN_BUILD_WARN_LINES=$as_warn"
echo "ASAN_BUILD_ERR_LINES=$as_err"
echo "ASAN_BUILD_ROLLING_LINES=$as_roll"
echo "ASAN_BUILD_DIAGNOSTICS=$as_diag"
if [ "$as_build_rc" -ne 0 ] || [ "$as_err" -ne 0 ] || [ "$as_roll" -ne 0 ] || [ "$as_diag" -ne 0 ]; then
  tail -50 "$ASAN_LOG" >&2 || true
  fail1 "ASan/UBSan build failed"
fi
ASAN_BIN="$BUILD_DIR/src/luajit"
[ -x "$ASAN_BIN" ] || fail1 "ASan binary missing"
ASAN_VERSION="$(ASAN_OPTIONS="$ASAN_RUN_OPTIONS" UBSAN_OPTIONS="$UBSAN_RUN_OPTIONS" "$ASAN_BIN" -v 2>&1 || true)"
echo "ASAN_LUA_VERSION=$ASAN_VERSION"
echo "ASAN_LUA_SHA256=$(sha256sum "$ASAN_BIN" | awk '{print $1}')"
case "$ASAN_VERSION" in
  *"LuaJIT 2.1.$CANDIDATE_RELVER"*) ;;
  *) fail1 "ASan binary version/relver mismatch: $ASAN_VERSION" ;;
esac

san_fail=0
check_san_log() {
  local log="$1" label="$2"
  if grep -qE 'ERROR: AddressSanitizer|runtime error:|SUMMARY: (AddressSanitizer|UndefinedBehaviorSanitizer)|LeakSanitizer' "$log"; then
    echo "FAIL m12s1_asan sanitizer diagnostic in $label" >&2
    grep -nE 'ERROR: AddressSanitizer|runtime error:|SUMMARY:|LeakSanitizer' "$log" | head -10 >&2
    san_fail=$((san_fail + 1))
    return 1
  fi
  return 0
}

echo "=== ASan/UBSan selftest ==="
(cd "$BUILD_DIR" && timeout 60 env LUA_PATH= LUA_INIT= \
  ASAN_OPTIONS="$ASAN_RUN_OPTIONS" UBSAN_OPTIONS="$UBSAN_RUN_OPTIONS" \
  "$ASAN_BIN" -e 'local xi=require("jit.xi"); io.write("SELFTEST ", tostring(xi._verify_selftest()), "\n")') \
  >"$OUT_DIR/selftest.log" 2>"$OUT_DIR/selftest.err"
sel_rc=$?
cat "$OUT_DIR/selftest.log"
[ -s "$OUT_DIR/selftest.err" ] && cat "$OUT_DIR/selftest.err" >&2
if [ "$sel_rc" -ne 0 ] || ! grep -q 'SELFTEST[[:space:]]*true' "$OUT_DIR/selftest.log"; then
  fail1 "ASan/UBSan selftest failed rc=$sel_rc"
fi
check_san_log "$OUT_DIR/selftest.err" "selftest" || fail1 "ASan selftest diagnostic"

PROBES="probe_alloc probe_raw probe_gcbarrier probe_aftereffect probe_predecline probe_cfg probe_gcdeleg probe_hooks_meta probe_negative probe_api_compat probe_serial probe_legacy probe_stats probe_random"
AS_OUT="$BUILD_DIR/v3/verify_m12s1/logs_asan_combined"
mkdir -p "$AS_OUT"/default "$AS_OUT"/joff "$AS_OUT"/oracle "$AS_OUT"/compare
probe_fail=0
run_as_probe() {
  local lane_label="$1" lane_env="$2" ctrl_env="$3" lua_bin="$4" joff="$5" probe="$6"
  local dir="$AS_OUT/$lane_label" rc=0 mflag=""
  [ "$joff" = "1" ] && mflag="-joff"
  (cd "$BUILD_DIR" && timeout 660 env LUA_PATH= LUA_INIT= \
    ASAN_OPTIONS="$ASAN_RUN_OPTIONS" UBSAN_OPTIONS="$UBSAN_RUN_OPTIONS" \
    M12S1_LANE="$lane_env" M12S1_CONTROL="$ctrl_env" \
    M12S1_CHECKHOOK_BUILT=0 M12S1_CHECKHOOK_COMPARE=0 \
    "$lua_bin" $mflag "v3/verify_m12s1/$probe.lua") \
    >"$dir/$probe.log" 2>"$dir/$probe.err" || rc=$?
  echo "$rc" > "$dir/$probe.rc"
  echo "ASAN_PROBE_RUN lane=$lane_label probe=$probe rc=$rc"
  check_san_log "$dir/$probe.err" "$lane_label/$probe" || true
  if [ "$rc" -ne 0 ]; then
    probe_fail=$((probe_fail + 1))
    [ -s "$dir/$probe.err" ] && tail -20 "$dir/$probe.err" >&2
  fi
}
for p in $PROBES; do
  run_as_probe default asan_default candidate "$ASAN_BIN" 0 "$p"
  run_as_probe joff asan_joff candidate "$ASAN_BIN" 1 "$p"
  run_as_probe oracle oracle oracle "$ORACLE_LUA" 0 "$p"
done
CMP_RC=0
timeout 120 python3 "$BUILD_DIR/v3/verify_m12s1/compare_lanes.py" \
  --dir-default "$AS_OUT/default" --dir-joff "$AS_OUT/joff" \
  --dir-oracle "$AS_OUT/oracle" \
  --lane-default asan_default --lane-joff asan_joff --lane-oracle oracle \
  --out-dir "$AS_OUT/compare" >"$AS_OUT/compare/stdout.log" 2>"$AS_OUT/compare/stderr.log" || CMP_RC=$?
echo "ASAN_COMPARE_RC=$CMP_RC"
cat "$AS_OUT/compare/stdout.log" || true
[ -s "$AS_OUT/compare/stderr.log" ] && cat "$AS_OUT/compare/stderr.log" >&2
[ -f "$AS_OUT/compare/compare_report.txt" ] && cat "$AS_OUT/compare/compare_report.txt"
for lane in default joff oracle; do
  for p in $PROBES; do
    f="$AS_OUT/$lane/$p.log"
    if [ -f "$f" ]; then
      cp_=$(grep -c $'^M12S1_CRIT\t[^\t]*\t[^\t]*\t[^\t]*\tPASS\t' "$f" || true)
      cf=$(grep -c $'^M12S1_CRIT\t[^\t]*\t[^\t]*\t[^\t]*\tFAIL\t' "$f" || true)
      echo "ASAN_PROBE_TOTALS lane=$lane probe=$p sem=$(grep -c '^M12S1_SEM' "$f" || true) crit_pass=$cp_ crit_fail=$cf"
    fi
  done
done

echo "=== ASan/UBSan verifier diff default/-joff/timeout parity ==="
(cd "$BUILD_DIR" && timeout 300 env LUA_PATH= LUA_INIT= \
  ASAN_OPTIONS="$ASAN_RUN_OPTIONS" UBSAN_OPTIONS="$UBSAN_RUN_OPTIONS" \
  "$ASAN_BIN" v3/verify_m12s1/verifier_diff.lua) \
  >"$OUT_DIR/diff_as_default.out" 2>"$OUT_DIR/diff_as_default.err"
rc_ad=$?
(cd "$BUILD_DIR" && timeout 300 env LUA_PATH= LUA_INIT= \
  ASAN_OPTIONS="$ASAN_RUN_OPTIONS" UBSAN_OPTIONS="$UBSAN_RUN_OPTIONS" \
  "$ASAN_BIN" -joff v3/verify_m12s1/verifier_diff.lua) \
  >"$OUT_DIR/diff_as_joff.out" 2>"$OUT_DIR/diff_as_joff.err"
rc_aj=$?
(cd "$ROOT" && timeout 300 env LUA_PATH= LUA_INIT= \
  ASAN_OPTIONS="$ASAN_RUN_OPTIONS" UBSAN_OPTIONS="$UBSAN_RUN_OPTIONS" \
  "$DEFAULT_BIN" v3/verify_m12s1/verifier_diff.lua) \
  >"$OUT_DIR/diff_default.out" 2>"$OUT_DIR/diff_default.err"
rc_dd=$?
sha_ad=$(sha256sum "$OUT_DIR/diff_as_default.out" | awk '{print $1}')
sha_aj=$(sha256sum "$OUT_DIR/diff_as_joff.out" | awk '{print $1}')
sha_dd=$(sha256sum "$OUT_DIR/diff_default.out" | awk '{print $1}')
echo "ASAN_DIFF_RC as_default=$rc_ad as_joff=$rc_aj default=$rc_dd"
echo "ASAN_DIFF_SHA as_default=$sha_ad as_joff=$sha_aj default=$sha_dd"
cat "$OUT_DIR/diff_as_default.out" || true
check_san_log "$OUT_DIR/diff_as_default.err" "diff_default" || true
check_san_log "$OUT_DIR/diff_as_joff.err" "diff_joff" || true
for e in "$OUT_DIR"/diff_as_*.err "$OUT_DIR/diff_default.err"; do
  [ -s "$e" ] && cat "$e" >&2
done
diff_fail=0
if [ "$rc_ad" -ne 0 ] || [ "$rc_aj" -ne 0 ] || [ "$rc_dd" -ne 0 ] ||
   grep -q '^FAIL ' "$OUT_DIR/diff_as_default.out" ||
   grep -q '^FAIL ' "$OUT_DIR/diff_as_joff.out" ||
   grep -q '^FAIL ' "$OUT_DIR/diff_default.out"; then
  diff_fail=1
fi
if [ "$sha_ad" != "$sha_aj" ] || [ "$sha_ad" != "$sha_dd" ]; then diff_fail=1; fi
if [ "$diff_fail" -ne 0 ]; then fail1 "ASan verifier diff/parity failed"; fi
echo "PASS m12s1_asan verifier diff default/-joff/parity"

echo "=== ASan/UBSan key legacy smoke ==="
legacy_fail=0
run_as_smoke() {
  local mode="$1" file="$2" mflag=""
  [ "$mode" = "joff" ] && mflag="-joff"
  local base label log rc=0
  base=$(basename "$file" .lua)
  label="${base}_${mode}"
  log="$OUT_DIR/smoke_${label}.log"
  (cd "$BUILD_DIR" && timeout 240 env LUA_PATH= LUA_INIT= \
    ASAN_OPTIONS="$ASAN_RUN_OPTIONS" UBSAN_OPTIONS="$UBSAN_RUN_OPTIONS" \
    "$ASAN_BIN" $mflag "$file") >"$log" 2>"$OUT_DIR/smoke_${label}.err" || rc=$?
  if [ "$rc" -ne 0 ] || grep -q '^FAIL ' "$log"; then
    legacy_fail=$((legacy_fail + 1))
    echo "ASAN_SMOKE_FAIL mode=$mode file=$file rc=$rc"
    tail -10 "$log" >&2
  else
    echo "ASAN_SMOKE_PASS mode=$mode file=$file rc=0"
  fi
  check_san_log "$OUT_DIR/smoke_${label}.err" "$label" || legacy_fail=$((legacy_fail + 1))
}
for f in test/v3/xi_ssa_m0.lua test/v3/xi_ssa_m1.lua test/v3/xi_ssa_m2.lua \
         test/v3/xi_ssa_preload.lua; do
  [ -f "$BUILD_DIR/$f" ] || { echo "FAIL m12s1_asan missing $f"; legacy_fail=$((legacy_fail + 1)); continue; }
  run_as_smoke default "$f"
  run_as_smoke joff "$f"
done
for f in test/v3/xi_ssa_m10.lua test/v3/xi_ssa_m11.lua test/v3/xi_ssa_m11s2.lua test/v3/xi_ssa_m12s1.lua; do
  [ -f "$BUILD_DIR/$f" ] || { echo "FAIL m12s1_asan missing $f"; legacy_fail=$((legacy_fail + 1)); continue; }
  run_as_smoke default "$f"
  run_as_smoke joff "$f"
done

check_candidate_manifest post || fail2 "candidate manifest check failed after ASan"
if [ "$probe_fail" -ne 0 ] || [ "$CMP_RC" -ne 0 ] ||
   ! grep -q '^COMPARE_STATUS=PASS' "$AS_OUT/compare/stdout.log" 2>/dev/null; then
  fail1 "ASan+UBSan combined wide three-lane probe gate failed (probe_fail=$probe_fail compare=$CMP_RC)"
fi
if [ "$san_fail" -ne 0 ] || [ "$legacy_fail" -ne 0 ]; then
  fail1 "ASan diagnostics/legacy failures san=$san_fail legacy=$legacy_fail"
fi
echo "M12S1_ASAN_COMBINED_GATE=PASS"
exit 0
