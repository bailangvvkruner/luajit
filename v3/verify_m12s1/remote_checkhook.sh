#!/usr/bin/env bash
# Verifier-owned M12-S1 scoped checkhook gate. Runs inside
# owbuild-builder:bookworm container, workspace luajit3_x64_m12s1_verify.
# Builds an isolated static copy with -DLUAJIT_ENABLE_CHECKHOOK, runs the full
# M11 three-lane probe comparator against the official oracle binary, the
# verifier-owned diff in default/-joff with exact stdout parity, and key
# historical legacy smoke tests. Fails closed; no hook-aware mcode claim.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
JOBS="${M12S1_CHECKHOOK_JOBS:-4}"
OUT_DIR="$ROOT/v3/verify_m12s1/logs_checkhook"
mkdir -p "$OUT_DIR" || { echo "FAIL m12s1_checkhook cannot create $OUT_DIR" >&2; exit 2; }
rm -f "$OUT_DIR"/* 2>/dev/null || true

fail2() { echo "FAIL m12s1_checkhook $*" >&2; exit 2; }
fail1() { echo "FAIL m12s1_checkhook $*" >&2; exit 1; }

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
check_candidate_manifest pre || fail2 "candidate manifest check failed before checkhook build"
[ "$ORACLE_RELVER" = "1795877850" ] || fail2 "official oracle relver mismatch: $ORACLE_RELVER"
[ "${M12S1_ORACLE_COMMIT:-$ORACLE_COMMIT}" = "$ORACLE_COMMIT" ] || fail2 "official oracle commit mismatch"
[ "${M12S1_ORACLE_TREE:-$ORACLE_TREE}" = "$ORACLE_TREE" ] || fail2 "official oracle tree mismatch"
timeout 120 bash v3/verify_m12s1/manifest_check.sh oracle --root "$ORACLE_SRC" \
  --manifest "$ORACLE_MANIFEST" --expected-sha256 "$ORACLE_MANIFEST_SHA" \
  >"$OUT_DIR/check_oracle_pre.out" 2>"$OUT_DIR/check_oracle_pre.err" || {
  cat "$OUT_DIR/check_oracle_pre.err" >&2; fail2 "oracle manifest check failed before checkhook"; }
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
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lj3_m12s1_checkhook.XXXXXX")" || fail2 "mktemp failed"
cleanup() { rm -rf -- "$BUILD_DIR" 2>/dev/null || true; }
trap cleanup EXIT
echo "CHECKHOOK_BUILD_DIR=$BUILD_DIR"
for item in Makefile src dynasm v3 test; do
  [ -e "$ROOT/$item" ] || fail1 "missing $ROOT/$item"
  cp -R "$ROOT/$item" "$BUILD_DIR/" || fail1 "copy $item failed"
done
rm -rf "$BUILD_DIR/v3/verify_m12s1/logs" "$BUILD_DIR/v3/verify_m12s1/logs_legacy" \
       "$BUILD_DIR/v3/verify_m12s1/logs_checkhook" "$BUILD_DIR/v3/verify_m12s1/logs_asan" \
       "$BUILD_DIR/v3/verify_m12s1/oracle_src" 2>/dev/null || true
printf '%s\n' "$CANDIDATE_RELVER" > "$BUILD_DIR/.relver" || fail1 "write .relver failed"
(cd "$BUILD_DIR" && make -C src clean >/dev/null 2>&1) || true
CH_LOG="$BUILD_DIR/build_checkhook.log"
timeout 1200 make -C "$BUILD_DIR" -j"$JOBS" BUILDMODE=static \
  XCFLAGS="-DLUAJIT_ENABLE_CHECKHOOK" >"$CH_LOG" 2>&1
ch_build_rc=$?
ch_warn=$(grep -Eic 'warning:' "$CH_LOG" || true)
ch_err=$(grep -Eic 'error:' "$CH_LOG" || true)
ch_roll=$(grep -Eic 'rolling back' "$CH_LOG" || true)
echo "CHECKHOOK_BUILD_RC=$ch_build_rc"
echo "CHECKHOOK_BUILD_WARN_LINES=$ch_warn"
echo "CHECKHOOK_BUILD_ERR_LINES=$ch_err"
echo "CHECKHOOK_BUILD_ROLLING_LINES=$ch_roll"
if [ "$ch_build_rc" -ne 0 ] || [ "$ch_err" -ne 0 ] || [ "$ch_roll" -ne 0 ]; then
  tail -40 "$CH_LOG" >&2 || true
  fail1 "checkhook build failed"
fi
CH_BIN="$BUILD_DIR/src/luajit"
[ -x "$CH_BIN" ] || fail1 "checkhook binary missing"
CH_VERSION="$("$CH_BIN" -v 2>&1 || true)"
echo "CHECKHOOK_LUA_VERSION=$CH_VERSION"
echo "CHECKHOOK_LUA_SHA256=$(sha256sum "$CH_BIN" | awk '{print $1}')"
case "$CH_VERSION" in
  *"LuaJIT 2.1.$CANDIDATE_RELVER"*) ;;
  *) fail1 "checkhook binary version/relver mismatch: $CH_VERSION" ;;
esac

echo "=== checkhook selftest ==="
(cd "$BUILD_DIR" && timeout 60 env LUA_PATH= LUA_INIT= "$CH_BIN" -e \
  'local xi=require("jit.xi"); io.write("SELFTEST ", tostring(xi._verify_selftest()), "\n")') \
  >"$OUT_DIR/selftest.log" 2>&1
sel_rc=$?
cat "$OUT_DIR/selftest.log"
if [ "$sel_rc" -ne 0 ] || ! grep -q 'SELFTEST[[:space:]]*true' "$OUT_DIR/selftest.log"; then
  fail1 "checkhook selftest failed"
fi
echo "PASS m12s1_checkhook selftest"

PROBES="probe_alloc probe_raw probe_gcbarrier probe_aftereffect probe_predecline probe_cfg probe_gcdeleg probe_hooks_meta probe_negative probe_api_compat probe_serial probe_legacy probe_stats probe_random"
CH_OUT="$BUILD_DIR/v3/verify_m12s1/logs_checkhook"
mkdir -p "$CH_OUT"/default "$CH_OUT"/joff "$CH_OUT"/oracle "$CH_OUT"/compare
probe_fail=0
run_ch_probe() {
  local lane_label="$1" lane_env="$2" ctrl_env="$3" lua_bin="$4" joff="$5" probe="$6" chflag="$7"
  local dir="$CH_OUT/$lane_label" rc=0 mflag=""
  [ "$joff" = "1" ] && mflag="-joff"
  (cd "$BUILD_DIR" && timeout 660 env M12S1_LANE="$lane_env" M12S1_CONTROL="$ctrl_env" \
    M12S1_CHECKHOOK_BUILT="$chflag" M12S1_CHECKHOOK_COMPARE=0 \
    "$lua_bin" $mflag "v3/verify_m12s1/$probe.lua") \
    >"$dir/$probe.log" 2>"$dir/$probe.err" || rc=$?
  echo "$rc" > "$dir/$probe.rc"
  echo "CHECKHOOK_PROBE_RUN lane=$lane_label probe=$probe rc=$rc"
  if [ "$rc" -ne 0 ]; then
    probe_fail=$((probe_fail + 1))
    [ -s "$dir/$probe.err" ] && tail -20 "$dir/$probe.err" >&2
  fi
}
for p in $PROBES; do
  run_ch_probe default checkhook_default candidate "$CH_BIN" 0 "$p" 1
  run_ch_probe joff checkhook_joff candidate "$CH_BIN" 1 "$p" 1
  run_ch_probe oracle oracle oracle "$ORACLE_LUA" 0 "$p" 0
done
CMP_RC=0
timeout 120 python3 "$BUILD_DIR/v3/verify_m12s1/compare_lanes.py" \
  --dir-default "$CH_OUT/default" --dir-joff "$CH_OUT/joff" \
  --dir-oracle "$CH_OUT/oracle" \
  --lane-default checkhook_default --lane-joff checkhook_joff --lane-oracle oracle \
  --out-dir "$CH_OUT/compare" >"$CH_OUT/compare/stdout.log" 2>"$CH_OUT/compare/stderr.log" || CMP_RC=$?
echo "CHECKHOOK_COMPARE_RC=$CMP_RC"
cat "$CH_OUT/compare/stdout.log" || true
[ -s "$CH_OUT/compare/stderr.log" ] && cat "$CH_OUT/compare/stderr.log" >&2
[ -f "$CH_OUT/compare/compare_report.txt" ] && cat "$CH_OUT/compare/compare_report.txt"
for lane in default joff oracle; do
  for p in $PROBES; do
    f="$CH_OUT/$lane/$p.log"
    if [ -f "$f" ]; then
      cp_=$(grep -c $'^M12S1_CRIT\t[^\t]*\t[^\t]*\t[^\t]*\tPASS\t' "$f" || true)
      cf=$(grep -c $'^M12S1_CRIT\t[^\t]*\t[^\t]*\t[^\t]*\tFAIL\t' "$f" || true)
      echo "CHECKHOOK_PROBE_TOTALS lane=$lane probe=$p sem=$(grep -c '^M12S1_SEM' "$f" || true) crit_pass=$cp_ crit_fail=$cf"
    fi
  done
done

echo "=== checkhook verifier diff default/-joff and default-build stdout parity ==="
(cd "$BUILD_DIR" && timeout 300 env LUA_PATH= LUA_INIT= "$CH_BIN" v3/verify_m12s1/verifier_diff.lua) \
  >"$OUT_DIR/diff_ch_default.out" 2>"$OUT_DIR/diff_ch_default.err"
rc_cd=$?
(cd "$BUILD_DIR" && timeout 300 env LUA_PATH= LUA_INIT= "$CH_BIN" -joff v3/verify_m12s1/verifier_diff.lua) \
  >"$OUT_DIR/diff_ch_joff.out" 2>"$OUT_DIR/diff_ch_joff.err"
rc_cj=$?
(cd "$ROOT" && timeout 300 env LUA_PATH= LUA_INIT= "$DEFAULT_BIN" v3/verify_m12s1/verifier_diff.lua) \
  >"$OUT_DIR/diff_default.out" 2>"$OUT_DIR/diff_default.err"
rc_dd=$?
sha_cd=$(sha256sum "$OUT_DIR/diff_ch_default.out" | awk '{print $1}')
sha_cj=$(sha256sum "$OUT_DIR/diff_ch_joff.out" | awk '{print $1}')
sha_dd=$(sha256sum "$OUT_DIR/diff_default.out" | awk '{print $1}')
echo "CHECKHOOK_DIFF_RC ch_default=$rc_cd ch_joff=$rc_cj default=$rc_dd"
echo "CHECKHOOK_DIFF_SHA ch_default=$sha_cd ch_joff=$sha_cj default=$sha_dd"
cat "$OUT_DIR/diff_ch_default.out" || true
for e in "$OUT_DIR"/diff_*.err; do [ -s "$e" ] && cat "$e" >&2; done
diff_fail=0
if [ "$rc_cd" -ne 0 ] || [ "$rc_cj" -ne 0 ] || [ "$rc_dd" -ne 0 ] ||
   grep -q '^FAIL ' "$OUT_DIR/diff_ch_default.out" ||
   grep -q '^FAIL ' "$OUT_DIR/diff_ch_joff.out" ||
   grep -q '^FAIL ' "$OUT_DIR/diff_default.out"; then
  diff_fail=1
fi
if [ "$sha_cd" != "$sha_cj" ] || [ "$sha_cd" != "$sha_dd" ]; then diff_fail=1; fi
if [ "$diff_fail" -ne 0 ]; then
  fail1 "checkhook verifier diff default/-joff/stdout parity failed"
fi
echo "PASS m12s1_checkhook verifier diff default/-joff/stdout parity"

echo "=== checkhook legacy smoke ==="
smoke_fail=0
run_smoke() {
  local mode="$1" file="$2" mflag=""
  [ "$mode" = "joff" ] && mflag="-joff"
  local log="$OUT_DIR/smoke_$(basename "$file" .lua)_${mode}.log" rc=0
  (cd "$BUILD_DIR" && timeout 180 env LUA_PATH= LUA_INIT= "$CH_BIN" $mflag "$file") >"$log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] || grep -q '^FAIL ' "$log"; then
    smoke_fail=$((smoke_fail + 1))
    echo "CHECKHOOK_SMOKE_FAIL mode=$mode file=$file rc=$rc"
    tail -10 "$log" >&2
  else
    echo "CHECKHOOK_SMOKE_PASS mode=$mode file=$file rc=0"
  fi
}
for f in test/v3/xi_ssa_m0.lua test/v3/xi_ssa_m1.lua test/v3/xi_ssa_m2.lua test/v3/xi_ssa_preload.lua test/v3/xi_ssa_postm9_fix.lua; do
  [ -f "$BUILD_DIR/$f" ] || { echo "FAIL m12s1_checkhook missing $f"; smoke_fail=$((smoke_fail + 1)); continue; }
  run_smoke default "$f"
  run_smoke joff "$f"
done
for f in test/v3/xi_ssa_m3.lua test/v3/xi_ssa_m4.lua test/v3/xi_ssa_m5.lua test/v3/xi_ssa_m6.lua test/v3/xi_ssa_m7.lua test/v3/xi_ssa_m8.lua test/v3/xi_ssa_m9.lua test/v3/xi_ssa_m10.lua; do
  [ -f "$BUILD_DIR/$f" ] || { echo "FAIL m12s1_checkhook missing $f"; smoke_fail=$((smoke_fail + 1)); continue; }
  run_smoke joff "$f"
done
if [ -f "$BUILD_DIR/test/v3/xi_ssa_m11.lua" ]; then
  run_smoke default test/v3/xi_ssa_m11.lua
  run_smoke joff test/v3/xi_ssa_m11.lua
else
  echo "FAIL m12s1_checkhook missing immutable legacy m11 test"; smoke_fail=$((smoke_fail + 1))
fi
for f in test/v3/xi_ssa_m11s2.lua test/v3/xi_ssa_m12s1.lua; do
  if [ -f "$BUILD_DIR/$f" ]; then
    run_smoke default "$f"
    run_smoke joff "$f"
  else
    echo "FAIL m12s1_checkhook missing test $f"; smoke_fail=$((smoke_fail + 1))
  fi
done

check_candidate_manifest post || fail2 "candidate manifest check failed after checkhook"
if [ "$probe_fail" -ne 0 ] || [ "$CMP_RC" -ne 0 ] ||
   ! grep -q '^COMPARE_STATUS=PASS' "$CH_OUT/compare/stdout.log" 2>/dev/null; then
  fail1 "checkhook three-lane M11 probe gate failed (probe_fail=$probe_fail compare=$CMP_RC)"
fi
if [ "$smoke_fail" -ne 0 ]; then
  fail1 "checkhook legacy smoke failures=$smoke_fail"
fi
echo "M12S1_CHECKHOOK_GATE=PASS"
exit 0
