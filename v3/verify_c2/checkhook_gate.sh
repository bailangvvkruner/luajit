#!/usr/bin/env bash
# C2 checkhook build/test gate for LuaJIT v3 XI scope.
# Builds an independent static copy with -DLUAJIT_ENABLE_CHECKHOOK and runs a
# bounded functional/differential subset (XI tests + fuzz corpus) plus a
# hook-file probe comparing plain JIT/interpreter vs XI-built loop trace.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
JOBS="${C2_CH_JOBS:-2}"
TEST_TIMEOUT="${C2_CH_TEST_TIMEOUT:-180}"
FUZZ_CASES="${C2_CH_FUZZ_CASES:-300}"
CC_BIN="${C2_CH_CC:-gcc}"
command -v timeout >/dev/null 2>&1 || { echo "FAIL timeout not found"; exit 2; }
command -v "$CC_BIN" >/dev/null 2>&1 || { echo "FAIL compiler not found: $CC_BIN"; exit 2; }

resolve_relver() {
  local rel=""
  if [ -n "${C2_RELVER:-}" ]; then rel="$C2_RELVER"
  elif [ -f "$ROOT/.relver" ]; then rel="$(tr -d '[:space:]' < "$ROOT/.relver" 2>/dev/null || true)"
  elif command -v git >/dev/null 2>&1; then rel="$(git -C "$ROOT" show -s --format=%ct 2>/dev/null || true)"
  fi
  case "$rel" in ''|*[!0-9]*) echo "FAIL cannot resolve numeric source relver" >&2; return 1 ;; esac
  printf '%s\n' "$rel"
}
SOURCE_RELVER="$(resolve_relver)" || exit 2

if [ -n "${C2_CH_BUILD_DIR:-}" ]; then
  BUILD_DIR="$C2_CH_BUILD_DIR"
  case "$BUILD_DIR" in /*) ;; *) BUILD_DIR="$PWD/$BUILD_DIR" ;; esac
  if [ -e "$BUILD_DIR" ] && [ -n "$(ls -A "$BUILD_DIR" 2>/dev/null)" ]; then
    echo "FAIL C2_CH_BUILD_DIR must be absent or empty: $BUILD_DIR"
    exit 2
  fi
  KEEP_BUILD=1
else
  BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lj3_c2_checkhook.XXXXXX")" || exit 2
  KEEP_BUILD="${C2_CH_KEEP_BUILD:-0}"
fi
cleanup() {
  if [ "$KEEP_BUILD" != 1 ] && [ -n "${BUILD_DIR:-}" ]; then
    rm -rf -- "$BUILD_DIR" 2>/dev/null || true
  fi
}
on_signal() { cleanup; trap - EXIT; exit "$1"; }
trap cleanup EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

echo "=== C2 checkhook build ==="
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
if ! timeout "${C2_CH_BUILD_TIME:-600}" \
     make -C "$BUILD_DIR" -j"$JOBS" BUILDMODE=static CC="$CC_BIN" \
     XCFLAGS="-DLUAJIT_ENABLE_CHECKHOOK" >"$BUILD_LOG" 2>&1; then
  echo "FAIL checkhook build failed"
  tail -60 "$BUILD_LOG"
  exit 1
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
    echo "PASS $label (${mode:-default}) rc=0 checks=$(grep -c '^CASE\|^PASS ' "$log" || true)"
  fi
}

echo "=== checkhook selftest ==="
if (cd "$BUILD_DIR" && timeout 60 env LUA_PATH= LUA_INIT= "$BIN" -e \
    'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())') \
    > "$BUILD_DIR/selftest.log" 2>&1 && \
   grep -q 'SELFTEST[[:space:]]*true' "$BUILD_DIR/selftest.log"; then
  echo "PASS selftest"
else
  echo "FAIL selftest"
  tail -10 "$BUILD_DIR/selftest.log"
  fail=1
fi

echo "=== checkhook XI tests (default + -joff) ==="
for name in xi_ssa_m0.lua xi_ssa_m1.lua xi_ssa_m2.lua xi_ssa_preload.lua \
            xi_ssa_m3.lua xi_ssa_m4.lua xi_ssa_m5.lua \
            xi_ssa_m3_diff.lua xi_ssa_m4_diff.lua xi_ssa_m5_diff.lua; do
  [ -f "$BUILD_DIR/test/v3/$name" ] || continue
  run_test "$name" "" "test/v3/$name"
  run_test "$name" "-joff" "test/v3/$name"
done

echo "=== checkhook fuzz corpus (default + -joff) ==="
run_test "c2_fuzz_${FUZZ_CASES}" "" \
  v3/verify_c2/fuzz_runner.lua --seed 20261227 --cases "$FUZZ_CASES"
run_test "c2_fuzz_${FUZZ_CASES}" "-joff" \
  v3/verify_c2/fuzz_runner.lua --seed 20261227 --cases "$FUZZ_CASES"

echo "=== checkhook probe (line/count hook evidence) ==="
(cd "$BUILD_DIR" && timeout 120 env LUA_PATH= LUA_INIT= \
  "$BIN" v3/verify_c2/checkhook_probe.lua) > "$BUILD_DIR/probe.log" 2>&1
probe_rc=$?
cat "$BUILD_DIR/probe.log"
if [ "$probe_rc" -ne 0 ]; then
  echo "FAIL checkhook probe rc=$probe_rc"
  fail=1
else
  echo "PASS checkhook probe rc=0"
fi
echo "=== summary ==="
echo "C2_CHECKHOOK_SUMMARY runs=$run_total failures=$fail probe_rc=$probe_rc"
if [ "$fail" -eq 0 ]; then
  echo "PASS c2_checkhook_gate runs=$run_total"
  exit 0
else
  echo "FAIL c2_checkhook_gate runs=$run_total failures=$fail"
  exit 1
fi
