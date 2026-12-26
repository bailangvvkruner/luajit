#!/usr/bin/env bash
# ASan + UBSan build and key-test runner for LuaJIT v3.
#
# Usage: v3/scripts/asan.sh
# Optional environment:
#   V3_ASAN_BUILD_DIR=path   use this empty directory for the independent copy
#                            (kept on exit unless V3_ASAN_KEEP_BUILD=0)
#   V3_ASAN_KEEP_BUILD=1     keep the temporary independent build copy
#   V3_ASAN_CC=gcc           C compiler for host+target static build
#   V3_JOBS=2                make jobs
#   V3_ASAN_TIME=120         per-test timeout (seconds)
#   V3_ASAN_SELFHOST_TIME=600  per-process timeout inside selfhost runner
#   V3_ASAN_SELFHOST_WRAP_TIME=1800  wall timeout around selfhost runner
#   V3_ASAN_SKIP_SELFHOST=1  optional skip of the slow selfhost suite
#   V3_ASAN_STRICT_UB=1      fail if any recoverable UBSan runtime error appears
#   ASAN_DETECT_LEAKS=1      enable runtime LeakSanitizer (default 0: leak off)
#   ASAN_OPTIONS/UBSAN_OPTIONS runtime overrides (default detect_leaks=$ASAN_DETECT_LEAKS)
#
# Builds in an independent copy (never touches the worktree build):
#   BUILDMODE=static
#   XCFLAGS='-fsanitize=address,undefined -fno-omit-frame-pointer'
#   LDFLAGS='-fsanitize=address,undefined'
# Host tools (minilua/buildvm) are also compiled with the sanitizer flags;
# ASAN_OPTIONS=detect_leaks=0 is required while building because buildvm is a
# one-shot tool that intentionally does not free all allocations.
set -u

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
JOBS="${V3_JOBS:-2}"
DETECT_LEAKS="${ASAN_DETECT_LEAKS:-0}"
SAN_CFLAGS="-fsanitize=address,undefined -fno-omit-frame-pointer"
SAN_LDFLAGS="-fsanitize=address,undefined"
TEST_TIMEOUT="${V3_ASAN_TIME:-120}"
SELFHOST_TIMEOUT="${V3_ASAN_SELFHOST_TIME:-600}"
SELFHOST_WRAP_TIMEOUT="${V3_ASAN_SELFHOST_WRAP_TIME:-1800}"
STRICT_UB="${V3_ASAN_STRICT_UB:-0}"
SKIP_SELFHOST="${V3_ASAN_SKIP_SELFHOST:-0}"

case "$JOBS" in ''|*[!0-9]*) echo "FAIL invalid V3_JOBS=$JOBS" >&2; exit 2 ;; esac
if [ "$JOBS" -lt 1 ]; then echo "FAIL invalid V3_JOBS=$JOBS" >&2; exit 2; fi
case "$STRICT_UB" in 0|1) ;; *) echo "FAIL invalid V3_ASAN_STRICT_UB=$STRICT_UB" >&2; exit 2 ;; esac
case "$SKIP_SELFHOST" in 0|1) ;; *) echo "FAIL invalid V3_ASAN_SKIP_SELFHOST=$SKIP_SELFHOST" >&2; exit 2 ;; esac
case "$DETECT_LEAKS" in 0|1) ;; *) echo "FAIL invalid ASAN_DETECT_LEAKS=$DETECT_LEAKS (use 0 or 1)" >&2; exit 2 ;; esac

if ! command -v make >/dev/null 2>&1; then
  echo "FAIL sanitizer build/make not available: make not found" >&2
  exit 2
fi
if ! command -v timeout >/dev/null 2>&1; then
  echo "FAIL timeout command not found (coreutils timeout is required)" >&2
  exit 2
fi

CC_BIN="${V3_ASAN_CC:-}"
if [ -z "$CC_BIN" ]; then
  if command -v gcc >/dev/null 2>&1; then
    CC_BIN=gcc
  elif command -v clang >/dev/null 2>&1; then
    CC_BIN=clang
  else
    echo "FAIL sanitizer build/make unavailable: no gcc or clang found (set V3_ASAN_CC)" >&2
    exit 2
  fi
elif ! command -v "$CC_BIN" >/dev/null 2>&1; then
  echo "FAIL sanitizer compiler not found: $CC_BIN (check V3_ASAN_CC)" >&2
  exit 2
fi

if [ -n "${V3_ASAN_BUILD_DIR:-}" ]; then
  BUILD_DIR="$V3_ASAN_BUILD_DIR"
  case "$BUILD_DIR" in
    /*) ;;
    *) BUILD_DIR="$PWD/$BUILD_DIR" ;;
  esac
  if [ -e "$BUILD_DIR" ]; then
    if [ ! -d "$BUILD_DIR" ] || [ -n "$(ls -A "$BUILD_DIR" 2>/dev/null)" ]; then
      echo "FAIL V3_ASAN_BUILD_DIR must be absent or an empty directory: $BUILD_DIR" >&2
      exit 2
    fi
  else
    mkdir -p "$BUILD_DIR" || {
      echo "FAIL cannot create V3_ASAN_BUILD_DIR: $BUILD_DIR" >&2
      exit 2
    }
  fi
  KEEP_BUILD="${V3_ASAN_KEEP_BUILD:-1}"
else
  BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lj3-asan.XXXXXX")" || {
    echo "FAIL cannot create temporary ASan build directory" >&2
    exit 2
  }
  KEEP_BUILD="${V3_ASAN_KEEP_BUILD:-0}"
fi

cleanup() {
  if [ "$KEEP_BUILD" != 1 ] && [ -n "${BUILD_DIR:-}" ]; then
    rm -rf -- "$BUILD_DIR" 2>/dev/null || true
    BUILD_DIR=""
  fi
}
on_signal() {
  cleanup
  trap - EXIT
  exit "$1"
}
trap cleanup EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

fail=0
ub_total=0
section() { echo; echo "=== $* ==="; }
report_build_failure() {
  local log="$1"
  echo "FAIL ASan/UBSan build failed"
  if [ -f "$log" ]; then
    if grep -q "LeakSanitizer" "$log"; then
      echo "reason: host buildvm leaked at exit; ASAN_OPTIONS=detect_leaks=0 must be set during build"
    elif grep -qE "cannot find -lasan|cannot find -lubsan|unrecognized argument|not supported" "$log"; then
      echo "reason: compiler/sanitizer runtime does not support -fsanitize=address,undefined"
    fi
    echo "--- last 40 lines of build log ---"
    tail -40 "$log"
  else
    echo "reason: build log missing: $log"
  fi
  if [ "$KEEP_BUILD" = 1 ]; then echo "asan: kept build dir: $BUILD_DIR"; fi
}

resolve_source_relver() {
  local rel="" raw=""
  if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
    case "$SOURCE_DATE_EPOCH" in ''|*[!0-9]*)
      echo "FAIL invalid SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH (must be numeric)" >&2
      return 1 ;;
    esac
    rel="$SOURCE_DATE_EPOCH"
  fi
  if [ -z "$rel" ] && command -v git >/dev/null 2>&1; then
    rel="$(git -C "$ROOT" show -s --format=%ct 2>/dev/null || true)"
  fi
  if [ -z "$rel" ] && [ -f "$ROOT/.relver" ]; then
    raw="$(tr -d '[:space:]' < "$ROOT/.relver" 2>/dev/null || true)"
    case "$raw" in ''|*[!0-9]*) ;; *) rel="$raw" ;; esac
  fi
  case "$rel" in ''|*[!0-9]*)
    echo "FAIL cannot determine numeric source relver (git unavailable and .relver is not numeric)" >&2
    return 1 ;;
  esac
  printf '%s\n' "$rel"
}

check_version_log() { # log label
  local log="$1" label="$2"
  if grep -qE 'WARNING Cannot determine rolling release version|ERROR \.relver contains|LUAJIT 2\.1\.ROLLING|^ROLLING$' "$log" 2>/dev/null; then
    echo "FAIL $label build log indicates ROLLING/unexpanded version"
    grep -nE 'WARNING Cannot determine rolling release version|ERROR \.relver|ROLLING' "$log" | head -5
    return 1
  fi
  return 0
}

SOURCE_RELVER="$(resolve_source_relver)" || exit 2

# Probe sanitizer support before copying/building so unsupported toolchains get
# an accurate reason instead of a partially built tree.
PROBE_C="$BUILD_DIR/sanprobe.c"
PROBE_BIN="$BUILD_DIR/sanprobe"
PROBE_LOG="$BUILD_DIR/probe.log"
printf 'int main(void){return 0;}\n' > "$PROBE_C"
if ! "$CC_BIN" $SAN_CFLAGS "$PROBE_C" -o "$PROBE_BIN" >"$PROBE_LOG" 2>&1; then
  echo "FAIL sanitizer toolchain unavailable: $CC_BIN cannot compile/link with '$SAN_CFLAGS'"
  sed -n '1,20p' "$PROBE_LOG"
  if [ "$KEEP_BUILD" = 0 ]; then rm -f "$PROBE_C" "$PROBE_BIN" "$PROBE_LOG"; fi
  exit 1
fi
rm -f "$PROBE_C" "$PROBE_BIN" "$PROBE_LOG"

# Independent source copy: current worktree sources, without .git or prior
# build outputs (src clean below removes stale objects/generated files).
for item in Makefile .relver src dynasm v3 test; do
  if [ -e "$ROOT/$item" ]; then
    if ! cp -R "$ROOT/$item" "$BUILD_DIR/"; then
      echo "FAIL cannot copy $item into ASan build directory: $BUILD_DIR" >&2
      exit 2
    fi
  fi
done
printf '%s\n' "$SOURCE_RELVER" > "$BUILD_DIR/.relver" || {
  echo "FAIL cannot write $BUILD_DIR/.relver" >&2
  exit 2
}
if [ ! -f "$BUILD_DIR/test/v3/pattern_semantics.lua" ]; then
  echo "FAIL test/v3 is missing in worktree or copy; cannot run sanitizer tests" >&2
  exit 2
fi
(cd "$BUILD_DIR" && make -C src clean >/dev/null 2>&1) || true

# ---------------------------------------------------------------------------
section "ASan/UBSan build (static, independent copy)"
echo "asan: compiler=$CC_BIN flags=$SAN_CFLAGS"
echo "asan: build_dir=$BUILD_DIR"
BUILD_LOG="$BUILD_DIR/build.log"
BUILD_T0=$(date +%s)
if ! ASAN_OPTIONS=detect_leaks=0 timeout "${V3_ASAN_BUILD_TIME:-600}" \
     make -C "$BUILD_DIR" -j"$JOBS" BUILDMODE=static CC="$CC_BIN" \
     XCFLAGS="$SAN_CFLAGS" LDFLAGS="$SAN_LDFLAGS" >"$BUILD_LOG" 2>&1; then
  report_build_failure "$BUILD_LOG"
  exit 1
fi
BUILD_T1=$(date +%s)
BIN="$BUILD_DIR/src/luajit"
if [ ! -x "$BIN" ]; then
  echo "FAIL ASan/UBSan build completed but binary missing: $BIN"
  tail -20 "$BUILD_LOG"
  exit 1
fi
if ! check_version_log "$BUILD_LOG" "ASan/UBSan"; then
  exit 1
fi
VER_OUT="$(timeout 10 "$BIN" -v 2>&1 || true)"
case "$VER_OUT" in
  *ROLLING*|*'$Format'*)
    echo "FAIL ASan/UBSan binary reports ROLLING/unexpanded version: $VER_OUT"
    exit 1 ;;
esac
if ! printf '%s\n' "$VER_OUT" | grep -Fq "2.1.$SOURCE_RELVER"; then
  echo "FAIL ASan/UBSan binary version does not contain commit epoch 2.1.$SOURCE_RELVER: $VER_OUT"
  exit 1
fi
echo "PASS ASan/UBSan build ($((BUILD_T1 - BUILD_T0))s; version=$SOURCE_RELVER)"

if [ -n "${ASAN_OPTIONS:-}" ]; then
  RUN_ASAN_OPTIONS="$ASAN_OPTIONS"
else
  RUN_ASAN_OPTIONS="detect_leaks=$DETECT_LEAKS"
fi
RUN_UBSAN_OPTIONS="${UBSAN_OPTIONS:-print_stacktrace=0}"
LEAK_STATE=off
if printf '%s' "$RUN_ASAN_OPTIONS" | grep -q 'detect_leaks=1'; then LEAK_STATE=on; fi
echo "asan: runtime ASAN_OPTIONS=$RUN_ASAN_OPTIONS UBSAN_OPTIONS=$RUN_UBSAN_OPTIONS leak_check=$LEAK_STATE (ASAN_DETECT_LEAKS=$DETECT_LEAKS)"

# ---------------------------------------------------------------------------
section "key test/v3 tests (pattern/gc/ffi/global+/instr/serializer/ctfe/syntax, default + -joff)"
FILES=()
add_glob() {
  local f existing seen
  for f in "$@"; do
    [ -f "$f" ] || continue
    case "$(basename -- "$f")" in
      pattern_bench.lua|global_plus_microbench.lua) continue ;;  # benchmarks
      # These assert exact captured child stdout/stderr; recover-mode UBSan
      # diagnostics from existing core LuaJIT would contaminate the capture.
      global_plus_cli.lua|global_plus_linter.lua) continue ;;
    esac
    seen=0
    for existing in "${FILES[@]}"; do
      if [ "$existing" = "$f" ]; then seen=1; break; fi
    done
    [ "$seen" = 0 ] && FILES+=("$f")
  done
}
add_glob "$BUILD_DIR"/test/v3/pattern_*.lua
add_glob "$BUILD_DIR"/test/v3/fix_pattern_*.lua
add_glob "$BUILD_DIR"/test/v3/gc_*.lua
add_glob "$BUILD_DIR"/test/v3/fix_gc_*.lua
add_glob "$BUILD_DIR"/test/v3/ffi_*.lua
add_glob "$BUILD_DIR"/test/v3/fix_ffi_*.lua
add_glob "$BUILD_DIR"/test/v3/global_plus_*.lua
add_glob "$BUILD_DIR"/test/v3/fix_global_plus.lua
add_glob "$BUILD_DIR"/test/v3/instr_*.lua
add_glob "$BUILD_DIR"/test/v3/fix_instr_*.lua
add_glob "$BUILD_DIR"/test/v3/serializer_*.lua
add_glob "$BUILD_DIR"/test/v3/xi_ssa_*.lua
for name in test_audit_subset.lua test_compound3.lua test_idiv_bitmm.lua \
            test_namedvararg.lua test_syntax_edges.lua ctfe_core.lua \
            run_gc_tests.lua; do
  [ -f "$BUILD_DIR/test/v3/$name" ] && FILES+=("$BUILD_DIR/test/v3/$name")
done
add_glob "$BUILD_DIR"/v3/tests/jit_*.lua
if [ "${#FILES[@]}" -eq 0 ]; then
  echo "FAIL no key test/v3 files selected"
  exit 1
fi
echo "asan: selected ${#FILES[@]} test files x 2 modes"
for f in "${FILES[@]}"; do echo "asan: selected $(basename -- "$f")"; done

idx=0
for f in "${FILES[@]}"; do
  idx=$((idx + 1))
  base="$(basename -- "$f")"
  for mode in "" "-joff"; do
    label="${mode:-default}"
    tag="$(printf '%s_%s_%d' "$base" "${mode#-}" "$idx" | tr -c 'A-Za-z0-9_.-' '_')"
    log="$BUILD_DIR/test-${tag}.log"
    if [ -n "$mode" ]; then
      (cd "$BUILD_DIR" && timeout "$TEST_TIMEOUT" env \
        ASAN_OPTIONS="$RUN_ASAN_OPTIONS" UBSAN_OPTIONS="$RUN_UBSAN_OPTIONS" \
        LUA_PATH= LUA_INIT= V3_LUAJIT_BIN="$BIN" V3_JIT_MODE=off \
        V3_TEST_CC="$CC_BIN" V3_TEST_CFLAGS="$SAN_CFLAGS" \
        "$BIN" "$mode" "$f") >"$log" 2>&1
      rc=$?
    else
      (cd "$BUILD_DIR" && timeout "$TEST_TIMEOUT" env \
        ASAN_OPTIONS="$RUN_ASAN_OPTIONS" UBSAN_OPTIONS="$RUN_UBSAN_OPTIONS" \
        LUA_PATH= LUA_INIT= V3_LUAJIT_BIN="$BIN" V3_JIT_MODE=on \
        V3_TEST_CC="$CC_BIN" V3_TEST_CFLAGS="$SAN_CFLAGS" \
        "$BIN" "$f") >"$log" 2>&1
      rc=$?
    fi
    asan_hits=$(grep -cE 'AddressSanitizer|LeakSanitizer' "$log" || true)
    ub_hits=$(grep -c "runtime error:" "$log" || true)
    ub_total=$((ub_total + ub_hits))
    if [ "$rc" -ne 0 ] || [ "$asan_hits" -gt 0 ] || { [ "$STRICT_UB" = 1 ] && [ "$ub_hits" -gt 0 ]; }; then
      echo "FAIL $base (${label}) rc=$rc asan=$asan_hits ub=$ub_hits"
      tail -12 "$log"
      fail=1
    else
      if [ "$ub_hits" -gt 0 ]; then
        echo "PASS $base (${label}) ub=$ub_hits (recoverable)"
      else
        echo "PASS $base (${label})"
      fi
    fi
  done
done

# ---------------------------------------------------------------------------
if [ "$SKIP_SELFHOST" != 1 ]; then
  section "selfhost SSA compiler/VM tests (ASan/UBSan)"
  SH_LOG="$BUILD_DIR/selfhost.log"
  timeout "$SELFHOST_WRAP_TIMEOUT" env \
    LUAJIT="$BIN" TIMEOUT="$SELFHOST_TIMEOUT" LUA_PATH= LUA_INIT= \
    ASAN_OPTIONS="$RUN_ASAN_OPTIONS" UBSAN_OPTIONS="$RUN_UBSAN_OPTIONS" \
    sh "$BUILD_DIR/v3/selfhost/run_tests.sh" >"$SH_LOG" 2>&1
  SH_RC=$?
  tail -4 "$SH_LOG"
  sh_asan_hits=$(grep -cE 'AddressSanitizer|LeakSanitizer' "$SH_LOG" || true)
  sh_ub_hits=$(grep -c "runtime error:" "$SH_LOG" || true)
  ub_total=$((ub_total + sh_ub_hits))
  if [ "$SH_RC" -ne 0 ] || ! grep -q "ALL SELFHOST TESTS PASSED" "$SH_LOG" ||
     [ "$sh_asan_hits" -gt 0 ] || { [ "$STRICT_UB" = 1 ] && [ "$sh_ub_hits" -gt 0 ]; }; then
    echo "FAIL selfhost ASan/UBSan rc=$SH_RC asan=$sh_asan_hits ub=$sh_ub_hits"
    tail -20 "$SH_LOG"
    fail=1
  else
    echo "PASS selfhost ASan/UBSan (ub=$sh_ub_hits recoverable)"
  fi
else
  echo "SKIP selfhost ASan/UBSan (V3_ASAN_SKIP_SELFHOST=1)"
fi

# ---------------------------------------------------------------------------
section "summary"
if [ "$ub_total" -gt 0 ]; then
  echo "NOTE: $ub_total UBSan runtime diagnostic line(s) observed in recover mode."
  echo "      Known pre-existing core LuaJIT diagnostics (e.g. lj_buf.c left shift,"
  echo "      lib_jit.c misaligned load, lj_parse.c member access) are tolerated by"
  echo "      default; set V3_ASAN_STRICT_UB=1 to require zero UBSan diagnostics."
fi
if [ "$fail" -eq 0 ]; then
  echo "ASAN/UBSAN CHECKS PASSED"
else
  echo "ASAN/UBSAN CHECKS FAILED"
fi
if [ "$KEEP_BUILD" = 1 ]; then echo "asan: kept build dir: $BUILD_DIR"; fi
exit "$fail"
