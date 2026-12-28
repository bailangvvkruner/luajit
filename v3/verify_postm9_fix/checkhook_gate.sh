#!/usr/bin/env bash
# Verifier-only post-M9 checkhook gate. Builds an isolated static copy with
# -DLUAJIT_ENABLE_CHECKHOOK, runs selftest, M0-M2/preload/candidate default,
# M0-M9 -joff, candidate default/-joff, new diff stdout SHA parity, checkhook
# ordinary+XI IR audit and line/count/store no-replay+hook-off probe. Also
# checks the default build's new diff stdout is byte-identical to checkhook.
# Fails closed on missing files/pending manifest/gate values. No claim of
# hook-aware XI mcode; historical default-shape tests run on default build.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
JOBS="${POSTM9_CH_JOBS:-2}"
TEST_TIMEOUT="${POSTM9_CH_TEST_TIMEOUT:-240}"
DIFF_TIMEOUT="${POSTM9_CH_DIFF_TIMEOUT:-900}"
CC_BIN="${POSTM9_CH_CC:-gcc}"
command -v timeout >/dev/null 2>&1 || { echo "FAIL timeout not found"; exit 2; }
resolve_relver() {
  local rel=""
  if [ -n "${POSTM9_RELVER:-}" ]; then rel="$POSTM9_RELVER"
  elif [ -f "$ROOT/.relver" ]; then rel="$(tr -d '[:space:]' < "$ROOT/.relver" 2>/dev/null || true)"
  fi
  case "$rel" in ''|'<PENDING_FREEZE>'|*[!0-9]*) echo "FAIL cannot resolve numeric source relver" >&2; return 1 ;; esac
  printf '%s\n' "$rel"
}
SOURCE_RELVER="$(resolve_relver)" || exit 2
if ! timeout 120 bash v3/verify_postm9_fix/manifest_check.sh; then
  echo "FAIL post-M9 frozen manifest check failed before checkhook build"; exit 2
fi
if grep -v '^[[:space:]]*#' v3/verify_postm9_fix/gate_values.txt | grep -q '<PENDING_FREEZE>'; then
  echo "FAIL post-M9 gate_values.txt still has pending placeholders"; exit 2
fi
grep -q '^status=FROZEN$' v3/verify_postm9_fix/gate_values.txt || {
  echo "FAIL post-M9 gate_values.txt status is not FROZEN"; exit 2
}
command -v "$CC_BIN" >/dev/null 2>&1 || { echo "FAIL compiler not found: $CC_BIN"; exit 2; }
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lj3_postm9_checkhook.XXXXXX")" || exit 2
cleanup() { rm -rf -- "$BUILD_DIR" 2>/dev/null || true; }
trap cleanup EXIT
echo "=== post-M9 checkhook build ==="
echo "build_dir=$BUILD_DIR relver=$SOURCE_RELVER cc=$CC_BIN jobs=$JOBS"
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
  echo "FAIL checkhook build failed"; tail -60 "$BUILD_LOG"; exit 1
fi
BUILD_T1=$(date +%s)
BIN="$BUILD_DIR/src/luajit"
[ -x "$BIN" ] || { echo "FAIL checkhook binary missing"; tail -40 "$BUILD_LOG"; exit 1; }
echo "PASS checkhook build ($((BUILD_T1 - BUILD_T0))s)"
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
    (cd "$BUILD_DIR" && timeout "$TEST_TIMEOUT" env LUA_PATH= LUA_INIT= "$BIN" "$mode" "$@") >"$log" 2>&1
  else
    (cd "$BUILD_DIR" && timeout "$TEST_TIMEOUT" env LUA_PATH= LUA_INIT= "$BIN" "$@") >"$log" 2>&1
  fi
  rc=$?
  run_total=$((run_total + 1))
  if [ "$rc" -ne 0 ] || grep -q '^FAIL ' "$log"; then
    echo "FAIL $label (${mode:-default}) rc=$rc"
    grep -E '^FAIL |^ERROR|Segmentation|assert' "$log" | head -8 || true
    tail -10 "$log"; fail=1
  else
    echo "PASS $label (${mode:-default}) rc=0 tail=$(tail -1 "$log")"
  fi
}
echo "=== checkhook selftest ==="
if (cd "$BUILD_DIR" && timeout 60 env LUA_PATH= LUA_INIT= "$BIN" -e \
    'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())') \
    > "$BUILD_DIR/selftest.log" 2>&1 && \
   grep -q 'SELFTEST[[:space:]]*true' "$BUILD_DIR/selftest.log"; then
  echo "PASS selftest"
else
  echo "FAIL selftest"; tail -10 "$BUILD_DIR/selftest.log"; fail=1
fi
echo "=== checkhook M0-M2/preload/candidate default + all M0-M9 -joff ==="
# Historical frozen M3-M8 default-mode tests forbid/allow-list the pre-CORE-01
# XI trace shape (no XLOAD/BAND/EQ hook guard) and M9 asserts exact default
# 32 nins/410 mcode; the CORE-01 guard legitimately adds those IR rows under
# checkhook, so those exact default-shape assertions run only on the default
# build in remote_verify_core. Under checkhook we run M0-M2/preload/candidate
# default mode and every M0-M9 test in -joff (no trace/JIT guard path), plus
# candidate test default/-joff below; M9 checkhook guard behavior is covered by
# checkhook_ir_audit and checkhook_probe. No frozen test is weakened or edited.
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
echo "=== checkhook new differential (default + -joff, stdout SHA exact) ==="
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
echo "CHECKHOOK_DIFF_SHA $name default=$sha_d joff=$sha_j"
if [ "$rc_d" -ne 0 ] || [ "$rc_j" -ne 0 ] || grep -q '^FAIL ' "$out_d" || grep -q '^FAIL ' "$out_j"; then
  echo "FAIL $name default/-joff rc=$rc_d/$rc_j"
  tail -8 "$out_d"; tail -8 "$out_j"; fail=1
elif [ "$sha_d" != "$sha_j" ]; then
  echo "FAIL $name default/-joff stdout SHA mismatch"; fail=1
else
  echo "PASS $name (default+-joff) rc=0 tail=$(tail -1 "$out_d")"
fi
echo "=== default vs checkhook new-diff stdout parity ==="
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
      echo "FAIL default/checkhook new-diff parity mode=${mode:-default} rc=$rd/$rc"; fail=1
    else
      echo "PASS default/checkhook new-diff parity mode=${mode:-default}"
    fi
  done
fi
echo "=== checkhook IR audit ==="
(cd "$BUILD_DIR" && timeout 300 env LUA_PATH= LUA_INIT= "$BIN" v3/verify_postm9_fix/checkhook_ir_audit.lua) > "$BUILD_DIR/ir_audit.log" 2>&1
ir_rc=$?
cat "$BUILD_DIR/ir_audit.log"
if [ "$ir_rc" -ne 0 ]; then echo "FAIL checkhook IR audit rc=$ir_rc"; fail=1
else echo "PASS checkhook IR audit rc=0"; fi
echo "=== checkhook line/count/store no-replay probe ==="
(cd "$BUILD_DIR" && timeout 300 env LUA_PATH= LUA_INIT= "$BIN" v3/verify_postm9_fix/checkhook_probe.lua) > "$BUILD_DIR/probe.log" 2>&1
probe_rc=$?
cat "$BUILD_DIR/probe.log"
if [ "$probe_rc" -ne 0 ]; then echo "FAIL checkhook probe rc=$probe_rc"; fail=1
else echo "PASS checkhook probe rc=0"; fi
echo "=== summary ==="
echo "POSTM9_CHECKHOOK_SUMMARY runs=$run_total failures=$fail ir_rc=$ir_rc probe_rc=$probe_rc"
if [ "$fail" -eq 0 ]; then
  echo "PASS xi_postm9_fix_checkhook_gate runs=$run_total"; exit 0
else
  echo "FAIL xi_postm9_fix_checkhook_gate runs=$run_total failures=$fail"; exit 1
fi
