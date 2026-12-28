#!/usr/bin/env bash
# CP3 consolidated checkhook gate for the current post-M9-fix candidate tree.
# Fail-closed CP3 manifest/driver + post-M9 frozen manifest/audit prechecks,
# independent static build with -DLUAJIT_ENABLE_CHECKHOOK, M0-M2/preload/post-M9
# candidate tests default + -joff, M3-M9 tests -joff, post-M9 differential
# default/-joff stdout parity plus default-vs-checkhook parity, CP3
# M6-M9/general-shape fuzzer parity, ordinary+XI hookmask IR audit, post-M9
# probe regressions, and CP3 runtime hook exit/store-no-replay/resume probe.
# Historical frozen M3-M9 default-mode exact IR-shape tests are not run under
# checkhook (same preserved-test rationale as v3/verify_postm9_fix); no
# claim of hook-aware XI mcode instrumentation or inlined XI frame line events.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
JOBS="${CP3_CH_JOBS:-2}"
TEST_TIMEOUT="${CP3_CH_TEST_TIMEOUT:-240}"
DIFF_TIMEOUT="${CP3_CH_DIFF_TIMEOUT:-900}"
FUZZ_TIMEOUT="${CP3_CH_FUZZ_TIMEOUT:-300}"
CC_BIN="${CP3_CH_CC:-gcc}"
PROBE_REL="v3/verify_cp3/checkhook_probe.lua"
command -v timeout >/dev/null 2>&1 || { echo "FAIL timeout not found"; exit 2; }
resolve_relver() {
  local rel=""
  if [ -n "${CP3_RELVER:-}" ]; then rel="$CP3_RELVER"
  elif [ -f "$ROOT/.relver" ]; then rel="$(tr -d '[:space:]' < "$ROOT/.relver" 2>/dev/null || true)"
  fi
  case "$rel" in ''|'<PENDING_FREEZE>'|*[!0-9]*) echo "FAIL cannot resolve numeric source relver" >&2; return 1 ;; esac
  printf '%s\n' "$rel"
}
SOURCE_RELVER="$(resolve_relver)" || exit 2
cd "$ROOT" || exit 1
for chk in "--manifest-only" "--required-only" "--checkhook-source-only"; do
  if ! timeout 120 bash v3/verify_cp3/driver.sh $chk; then
    echo "FAIL CP3 driver precheck failed: $chk"; exit 2
  fi
done
if ! timeout 120 bash v3/verify_postm9_fix/manifest_check.sh; then
  echo "FAIL post-M9 frozen manifest check failed before CP3 checkhook build"; exit 2
fi
if grep -v '^[[:space:]]*#' v3/verify_postm9_fix/gate_values.txt |
   grep -q '<PENDING_FREEZE>'; then
  echo "FAIL post-M9 gate_values.txt still has pending placeholders before CP3 checkhook build"; exit 2
fi
if ! timeout 120 bash v3/verify_postm9_fix/source_docs_audit.sh; then
  echo "FAIL post-M9 source_docs_audit failed before CP3 checkhook build"; exit 2
fi
case "$PROBE_REL" in
  /*) PROBE_ABS="$PROBE_REL" ;;
  *) PROBE_ABS="$ROOT/$PROBE_REL" ;;
esac
[ -f "$PROBE_ABS" ] || { echo "FAIL missing CP3 probe $PROBE_REL"; exit 2; }
command -v "$CC_BIN" >/dev/null 2>&1 || { echo "FAIL compiler not found: $CC_BIN"; exit 2; }
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lj3_cp3_checkhook.XXXXXX")" || exit 2
cleanup() { rm -rf -- "$BUILD_DIR" 2>/dev/null || true; }
trap cleanup EXIT
echo "=== CP3 checkhook build ==="
echo "build_dir=$BUILD_DIR root=$ROOT relver=$SOURCE_RELVER cc=$CC_BIN jobs=$JOBS"
mkdir -p "$BUILD_DIR" || exit 2
for item in Makefile src dynasm v3 test; do
  [ -e "$ROOT/$item" ] || { echo "FAIL missing $ROOT/$item"; exit 2; }
  cp -R "$ROOT/$item" "$BUILD_DIR/" || { echo "FAIL copy $item"; exit 2; }
done
printf '%s\n' "$SOURCE_RELVER" > "$BUILD_DIR/.relver" || exit 2
(cd "$BUILD_DIR" && make -C src clean >/dev/null 2>&1) || true
BUILD_LOG="$BUILD_DIR/build.log"
BUILD_T0=$(date +%s)
if ! timeout 900 make -C "$BUILD_DIR" -j"$JOBS" BUILDMODE=static CC="$CC_BIN" \
     XCFLAGS="-DLUAJIT_ENABLE_CHECKHOOK" >"$BUILD_LOG" 2>&1; then
  echo "FAIL CP3 checkhook build failed"; tail -60 "$BUILD_LOG"; exit 1
fi
BUILD_T1=$(date +%s)
BIN="$BUILD_DIR/src/luajit"
[ -x "$BIN" ] || { echo "FAIL CP3 checkhook binary missing"; tail -40 "$BUILD_LOG"; exit 1; }
echo "PASS CP3 checkhook build ($((BUILD_T1 - BUILD_T0))s)"
echo "BUILD_WARN_LINES=$(grep -Eic 'warning:' "$BUILD_LOG" || true)"
echo "BUILD_ERR_LINES=$(grep -Eic 'error:' "$BUILD_LOG" || true)"
echo "BINARY_SHA256=$(sha256sum "$BIN" | awk '{print $1}')"
echo "BINARY_VERSION=$(timeout 20 "$BIN" -v 2>&1 || true)"
fail=0
run_total=0
run_test() {
  local label="$1" mode="$2"
  shift 2
  local log="$BUILD_DIR/ch-$(printf '%s_%s' "$label" "${mode:-default}" | tr -c 'A-Za-z0-9_.-' '_').log"
  local rc
  if [ -n "$mode" ]; then
    (cd "$BUILD_DIR" && timeout "$TEST_TIMEOUT" env LUA_PATH= LUA_INIT= \
      "$BIN" "$mode" "$@") >"$log" 2>&1
    rc=$?
  else
    (cd "$BUILD_DIR" && timeout "$TEST_TIMEOUT" env LUA_PATH= LUA_INIT= \
      "$BIN" "$@") >"$log" 2>&1
    rc=$?
  fi
  run_total=$((run_total + 1))
  if [ "$rc" -ne 0 ] || grep -q '^FAIL ' "$log"; then
    echo "FAIL $label (${mode:-default}) rc=$rc"
    grep -E '^FAIL |^ERROR|Segmentation|assert' "$log" | head -8 || true
    tail -10 "$log"
    fail=1
  else
    echo "PASS $label (${mode:-default}) rc=0 tail=$(tail -1 "$log")"
  fi
}
echo "=== CP3 checkhook selftest ==="
if (cd "$BUILD_DIR" && timeout 60 env LUA_PATH= LUA_INIT= "$BIN" -e \
    'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())') \
    > "$BUILD_DIR/selftest.log" 2>&1 && \
   grep -q 'SELFTEST[[:space:]]*true' "$BUILD_DIR/selftest.log"; then
  echo "PASS selftest"
else
  echo "FAIL selftest"; tail -10 "$BUILD_DIR/selftest.log"; fail=1
fi
echo "=== CP3 runtime checkhook probe ==="
(cd "$BUILD_DIR" && timeout 240 env LUA_PATH= LUA_INIT= \
  "$BIN" "$PROBE_REL") > "$BUILD_DIR/cp3-probe.log" 2>&1
probe_rc=$?
cat "$BUILD_DIR/cp3-probe.log"
if [ "$probe_rc" -ne 0 ]; then
  echo "FAIL CP3 checkhook probe rc=$probe_rc"; fail=1
else
  echo "PASS CP3 checkhook probe rc=0"
fi
run_total=$((run_total + 1))
echo "=== post-M9 hookmask IR audit ==="
(cd "$BUILD_DIR" && timeout 240 env LUA_PATH= LUA_INIT= \
  "$BIN" v3/verify_postm9_fix/checkhook_ir_audit.lua) \
  > "$BUILD_DIR/postm9-ir-audit.log" 2>&1
ir_rc=$?
cat "$BUILD_DIR/postm9-ir-audit.log"
if [ "$ir_rc" -ne 0 ] || grep -q '^FAIL ' "$BUILD_DIR/postm9-ir-audit.log"; then
  echo "FAIL post-M9 hookmask IR audit rc=$ir_rc"; fail=1
else
  echo "PASS post-M9 hookmask IR audit rc=$ir_rc"
fi
run_total=$((run_total + 1))
echo "=== post-M9 checkhook probe regression ==="
(cd "$BUILD_DIR" && timeout 240 env LUA_PATH= LUA_INIT= \
  "$BIN" v3/verify_postm9_fix/checkhook_probe.lua) \
  > "$BUILD_DIR/postm9-probe.log" 2>&1
postm9_probe_rc=$?
if [ "$postm9_probe_rc" -ne 0 ] || grep -q '^FAIL ' "$BUILD_DIR/postm9-probe.log"; then
  echo "FAIL post-M9 checkhook probe rc=$postm9_probe_rc"
  tail -20 "$BUILD_DIR/postm9-probe.log"; fail=1
else
  echo "PASS post-M9 checkhook probe rc=$postm9_probe_rc tail=$(tail -1 "$BUILD_DIR/postm9-probe.log")"
fi
run_total=$((run_total + 1))
echo "=== CP3 checkhook fuzzer M6-M9/general-shape parity ==="
(cd "$BUILD_DIR" && timeout "$FUZZ_TIMEOUT" env LUA_PATH= LUA_INIT= \
  "$BIN" v3/verify_cp3/fuzz_runner.lua --seed 20261227 --cases 120 \
  --stats-out "$BUILD_DIR/fuzz-ch-default.stats") > "$BUILD_DIR/fuzz-ch-d.out" 2>&1
fuzz_rc_d=$?
(cd "$BUILD_DIR" && timeout "$FUZZ_TIMEOUT" env LUA_PATH= LUA_INIT= \
  "$BIN" -joff v3/verify_cp3/fuzz_runner.lua --seed 20261227 --cases 120 \
  --stats-out "$BUILD_DIR/fuzz-ch-joff.stats") > "$BUILD_DIR/fuzz-ch-j.out" 2>&1
fuzz_rc_j=$?
fuzz_rc=0
if [ "$fuzz_rc_d" -ne 0 ] || [ "$fuzz_rc_j" -ne 0 ]; then
  echo "FAIL CP3 checkhook fuzzer rc default=$fuzz_rc_d joff=$fuzz_rc_j"; fuzz_rc=1
fi
if ! cmp -s "$BUILD_DIR/fuzz-ch-d.out" "$BUILD_DIR/fuzz-ch-j.out"; then
  echo "FAIL CP3 checkhook fuzzer stdout differs default vs -joff"; fuzz_rc=1
  diff -u "$BUILD_DIR/fuzz-ch-d.out" "$BUILD_DIR/fuzz-ch-j.out" | head -40 || true
fi
if ! grep -q '^PASS cp3_fuzz ' "$BUILD_DIR/fuzz-ch-d.out"; then
  echo "FAIL CP3 checkhook fuzzer missing PASS summary"; fuzz_rc=1
  tail -20 "$BUILD_DIR/fuzz-ch-d.out"
fi
echo "CP3_FUZZ_DEFAULT_RC=$fuzz_rc_d CP3_FUZZ_JOFF_RC=$fuzz_rc_j parity_rc=$fuzz_rc"
tail -1 "$BUILD_DIR/fuzz-ch-d.out"
if [ "$fuzz_rc" -ne 0 ]; then fail=1; else echo "PASS CP3 checkhook fuzzer parity"; fi
run_total=$((run_total + 1))
echo "=== CP3 checkhook M0-M2/preload/post-M9 tests default + -joff, M3-M9 -joff ==="
# Same preserved-test rationale as v3/verify_postm9_fix/checkhook_gate.sh:
# historical frozen M3-M9 default-mode tests assert exact pre-CORE-01 XI trace
# shapes (no XLOAD/BAND/EQ hook guard), while M0-M2/preload/post-M9 candidate
# tests remain valid under checkhook. M3-M9 -joff mode exercises no trace/JIT
# path. CP3 probe + post-M9 IR audit + fuzzer cover the default checkhook path.
for name in xi_ssa_m0.lua xi_ssa_m1.lua xi_ssa_m2.lua xi_ssa_preload.lua \
            xi_ssa_postm9_fix.lua; do
  if [ ! -f "$BUILD_DIR/test/v3/$name" ]; then
    echo "FAIL missing required checkhook test $name"; fail=1; continue
  fi
  run_test "$name" "" "test/v3/$name"
  run_test "$name" "-joff" "test/v3/$name"
done
for name in xi_ssa_m3.lua xi_ssa_m4.lua xi_ssa_m5.lua xi_ssa_m6.lua \
            xi_ssa_m7.lua xi_ssa_m8.lua xi_ssa_m9.lua; do
  if [ ! -f "$BUILD_DIR/test/v3/$name" ]; then
    echo "FAIL missing required checkhook test $name"; fail=1; continue
  fi
  run_test "$name" "-joff" "test/v3/$name"
done
echo "=== CP3 checkhook post-M9 differential (default + -joff, stdout SHA exact) ==="
name=xi_ssa_postm9_fix_diff.lua
out_d="$BUILD_DIR/ch-diff-${name}_default.out"
out_j="$BUILD_DIR/ch-diff-${name}_joff.out"
(cd "$BUILD_DIR" && timeout "$DIFF_TIMEOUT" env LUA_PATH= LUA_INIT= "$BIN" "test/v3/$name") >"$out_d" 2>&1
rc_d=$?
(cd "$BUILD_DIR" && timeout "$DIFF_TIMEOUT" env LUA_PATH= LUA_INIT= "$BIN" -joff "test/v3/$name") >"$out_j" 2>&1
rc_j=$?
run_total=$((run_total + 1))
sha_d=$(sha256sum "$out_d" | awk '{print $1}')
sha_j=$(sha256sum "$out_j" | awk '{print $1}')
echo "CP3_CHECKHOOK_DIFF_SHA $name default=$sha_d joff=$sha_j"
if [ "$rc_d" -ne 0 ] || [ "$rc_j" -ne 0 ] || grep -q '^FAIL ' "$out_d" || grep -q '^FAIL ' "$out_j"; then
  echo "FAIL $name default/-joff rc=$rc_d/$rc_j"; tail -8 "$out_d"; tail -8 "$out_j"; fail=1
elif [ "$sha_d" != "$sha_j" ]; then
  echo "FAIL $name default/-joff stdout SHA mismatch"; fail=1
else
  echo "PASS $name (default+-joff) rc=0 tail=$(tail -1 "$out_d")"
fi
echo "=== default vs checkhook post-M9 differential stdout parity ==="
if [ ! -x "$ROOT/src/luajit" ]; then
  echo "FAIL default build binary missing at $ROOT/src/luajit"; fail=1
else
  for mode in "" "-joff"; do
    dlog="$BUILD_DIR/default_diff_${mode:-default}.out"
    clog="$BUILD_DIR/checkhook_diff_${mode:-default}.out"
    (cd "$ROOT" && timeout "$DIFF_TIMEOUT" env LUA_PATH= LUA_INIT= ./src/luajit $mode test/v3/xi_ssa_postm9_fix_diff.lua) >"$dlog" 2>&1
    rd=$?
    (cd "$BUILD_DIR" && timeout "$DIFF_TIMEOUT" env LUA_PATH= LUA_INIT= "$BIN" $mode test/v3/xi_ssa_postm9_fix_diff.lua) >"$clog" 2>&1
    rc=$?
    ds=$(sha256sum "$dlog" | awk '{print $1}'); cs=$(sha256sum "$clog" | awk '{print $1}')
    echo "DEFAULT_CHECKHOOK_DIFF ${mode:-default} default=$ds checkhook=$cs"
    if [ "$rd" -ne 0 ] || [ "$rc" -ne 0 ] || [ "$ds" != "$cs" ]; then
      echo "FAIL default/checkhook post-M9 diff parity mode=${mode:-default} rc=$rd/$rc"; fail=1
    else
      echo "PASS default/checkhook post-M9 diff parity mode=${mode:-default}"
    fi
  done
fi
echo "=== summary ==="
echo "CP3_CHECKHOOK_SUMMARY runs=$run_total failures=$fail probe_rc=$probe_rc ir_rc=$ir_rc postm9_probe_rc=$postm9_probe_rc fuzz_rc=$fuzz_rc"
if [ "$fail" -eq 0 ]; then
  echo "PASS xi_cp3_checkhook_gate runs=$run_total"
  exit 0
else
  echo "FAIL xi_cp3_checkhook_gate runs=$run_total failures=$fail"
  exit 1
fi
