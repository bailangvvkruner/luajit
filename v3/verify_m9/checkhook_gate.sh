#!/usr/bin/env bash
# M9 verifier checkhook build/test gate under LUAJIT_ENABLE_CHECKHOOK.
# Builds an independent static copy, runs selftest, M0-M9 tests and M3-M9
# diffs default/-joff plus M9 hook-line/count probe; fails closed on missing
# required files. No claim of hook-aware XI mcode instrumentation.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
JOBS="${M9_CH_JOBS:-2}"
TEST_TIMEOUT="${M9_CH_TEST_TIMEOUT:-240}"
DIFF_TIMEOUT="${M9_CH_DIFF_TIMEOUT:-900}"
CC_BIN="${M9_CH_CC:-gcc}"
command -v timeout >/dev/null 2>&1 || { echo "FAIL timeout not found"; exit 2; }
resolve_relver() {
  local rel=""
  if [ -n "${M9_RELVER:-}" ]; then rel="$M9_RELVER"
  elif [ -f "$ROOT/.relver" ]; then rel="$(tr -d '[:space:]' < "$ROOT/.relver" 2>/dev/null || true)"
  fi
  case "$rel" in ''|'<PENDING_FREEZE>'|*[!0-9]*) echo "FAIL cannot resolve numeric source relver" >&2; return 1 ;; esac
  printf '%s\n' "$rel"
}
SOURCE_RELVER="$(resolve_relver)" || exit 2
if ! timeout 120 bash v3/verify_m9/manifest_check.sh; then
  echo "FAIL M9 frozen manifest check failed before checkhook build"
  exit 2
fi
if grep -v '^[[:space:]]*#' v3/verify_m9/gate_values.txt |
   grep -q '<PENDING_FREEZE>'; then
  echo "FAIL M9 gate_values.txt still has pending placeholders before checkhook build"
  exit 2
fi
command -v "$CC_BIN" >/dev/null 2>&1 || { echo "FAIL compiler not found: $CC_BIN"; exit 2; }
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lj3_m9_checkhook.XXXXXX")" || exit 2
cleanup() { rm -rf -- "$BUILD_DIR" 2>/dev/null || true; }
trap cleanup EXIT
echo "=== M9 checkhook build ==="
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
run_test() { # label mode args...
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
echo "=== checkhook selftest ==="
if (cd "$BUILD_DIR" && timeout 60 env LUA_PATH= LUA_INIT= "$BIN" -e \
    'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())') \
    > "$BUILD_DIR/selftest.log" 2>&1 && \
   grep -q 'SELFTEST[[:space:]]*true' "$BUILD_DIR/selftest.log"; then
  echo "PASS selftest"
else
  echo "FAIL selftest"; tail -10 "$BUILD_DIR/selftest.log"; fail=1
fi
echo "=== checkhook M0-M9 tests (default + -joff) ==="
for name in xi_ssa_m0.lua xi_ssa_m1.lua xi_ssa_m2.lua xi_ssa_preload.lua \
            xi_ssa_m3.lua xi_ssa_m4.lua xi_ssa_m5.lua xi_ssa_m6.lua \
            xi_ssa_m7.lua xi_ssa_m8.lua xi_ssa_m9.lua; do
  if [ ! -f "$BUILD_DIR/test/v3/$name" ]; then
    echo "FAIL missing required checkhook test $name"; fail=1; continue
  fi
  run_test "$name" "" "test/v3/$name"
  run_test "$name" "-joff" "test/v3/$name"
done
echo "=== checkhook differentials (default + -joff) ==="
for name in xi_ssa_m3_diff.lua xi_ssa_m4_diff.lua xi_ssa_m5_diff.lua \
            xi_ssa_m6_diff.lua xi_ssa_m7_diff.lua xi_ssa_m8_diff.lua \
            xi_ssa_m9_diff.lua; do
  if [ ! -f "$BUILD_DIR/test/v3/$name" ]; then
    echo "FAIL missing required checkhook diff $name"; fail=1; continue
  fi
  for mode in "" "-joff"; do
    run_total=$((run_total + 1))
    local_log="$BUILD_DIR/ch-diff-$(printf '%s_%s' "$name" "${mode:-default}" | tr -c 'A-Za-z0-9_.-' '_').log"
    if [ -n "$mode" ]; then
      (cd "$BUILD_DIR" && timeout "$DIFF_TIMEOUT" env LUA_PATH= LUA_INIT= \
        "$BIN" -joff "test/v3/$name") >"$local_log" 2>&1
    else
      (cd "$BUILD_DIR" && timeout "$DIFF_TIMEOUT" env LUA_PATH= LUA_INIT= \
        "$BIN" "test/v3/$name") >"$local_log" 2>&1
    fi
    rc=$?
    if [ "$rc" -ne 0 ] || grep -q '^FAIL ' "$local_log"; then
      echo "FAIL $name (${mode:-default}) rc=$rc"
      grep -E '^FAIL ' "$local_log" | head -8 || true
      tail -8 "$local_log"
      fail=1
    else
      echo "PASS $name (${mode:-default}) rc=0 tail=$(tail -1 "$local_log")"
    fi
  done
done
echo "=== checkhook M9 probe ==="
(cd "$BUILD_DIR" && timeout 240 env LUA_PATH= LUA_INIT= \
  "$BIN" v3/verify_m9/checkhook_probe.lua) > "$BUILD_DIR/probe.log" 2>&1
probe_rc=$?
cat "$BUILD_DIR/probe.log"
if [ "$probe_rc" -ne 0 ]; then
  echo "FAIL checkhook probe rc=$probe_rc"; fail=1
else
  echo "PASS checkhook probe rc=0"
fi
echo "=== summary ==="
echo "M9_CHECKHOOK_SUMMARY runs=$run_total failures=$fail probe_rc=$probe_rc"
if [ "$fail" -eq 0 ]; then
  echo "PASS xi_m9_checkhook_gate runs=$run_total"
  exit 0
else
  echo "FAIL xi_m9_checkhook_gate runs=$run_total failures=$fail"
  exit 1
fi
