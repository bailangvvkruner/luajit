#!/usr/bin/env bash
# C2 strict UBSan gate for LuaJIT v3 XI scope.
#
# Builds an independent sanitizer copy (never touches the worktree build) and
# runs either:
#   C2_UB_SCOPE=xi    XI tests/harnesses + fuzz corpus (default)
#   C2_UB_SCOPE=all   bounded whole-tree test/v3 probe (default & -joff)
# Modes:
#   C2_UB_RECOVER=0   strict XI-source scope: compile src/lj_xi*.c with
#                     -fsanitize=undefined -fno-sanitize-recover=undefined
#                     and UBSAN_OPTIONS=halt_on_error=1 (default); other core
#                     LuaJIT objects stay uninstrumented so pre-existing core
#                     recover-mode diagnostics (tagged sentinel pointers,
#                     signed shifts, deliberate unaligned probe) cannot abort
#                     the XI-scope run. Any UB in XI code aborts strictly.
#   C2_UB_RECOVER=1   recover-mode baseline: full target build with
#                     -fsanitize=undefined; counts and classifies all
#                     "runtime error:" locations (pre-existing core vs XI
#                     sources, failing if any originate in src/lj_xi*.c).
# Optional env:
#   C2_UB_BUILD_DIR=dir   independent empty build dir (kept on exit)
#   C2_UB_SKIP_BUILD=1    reuse binary already built in C2_UB_BUILD_DIR
#   C2_UB_KEEP_BUILD=1    keep temporary build dir
#   C2_UB_JOBS=2          make jobs
#   C2_UB_TEST_TIMEOUT=180 per-test timeout (seconds)
#   C2_UB_FUZZ_CASES=300  generated fuzz count
#   C2_RELVER=number      override source relver (else .relver/git)
set -u

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
JOBS="${C2_UB_JOBS:-2}"
SCOPE="${C2_UB_SCOPE:-xi}"
RECOVER="${C2_UB_RECOVER:-0}"
SKIP_BUILD="${C2_UB_SKIP_BUILD:-0}"
TEST_TIMEOUT="${C2_UB_TEST_TIMEOUT:-180}"
FUZZ_CASES="${C2_UB_FUZZ_CASES:-300}"

case "$SCOPE" in xi|all) ;; *) echo "FAIL invalid C2_UB_SCOPE=$SCOPE"; exit 2 ;; esac
case "$RECOVER" in 0|1) ;; *) echo "FAIL invalid C2_UB_RECOVER=$RECOVER"; exit 2 ;; esac
case "$SKIP_BUILD" in 0|1) ;; *) echo "FAIL invalid C2_UB_SKIP_BUILD=$SKIP_BUILD"; exit 2 ;; esac
command -v timeout >/dev/null 2>&1 || { echo "FAIL timeout not found"; exit 2; }
CC_BIN="${C2_UB_CC:-gcc}"
command -v "$CC_BIN" >/dev/null 2>&1 || { echo "FAIL compiler not found: $CC_BIN"; exit 2; }

resolve_relver() {
  local rel=""
  if [ -n "${C2_RELVER:-}" ]; then
    rel="$C2_RELVER"
  elif [ -f "$ROOT/.relver" ]; then
    rel="$(tr -d '[:space:]' < "$ROOT/.relver" 2>/dev/null || true)"
  elif command -v git >/dev/null 2>&1; then
    rel="$(git -C "$ROOT" show -s --format=%ct 2>/dev/null || true)"
  fi
  case "$rel" in ''|*[!0-9]*) echo "FAIL cannot resolve numeric source relver (set C2_RELVER or .relver)" >&2; return 1 ;; esac
  printf '%s\n' "$rel"
}
SOURCE_RELVER="$(resolve_relver)" || exit 2

if [ -n "${C2_UB_BUILD_DIR:-}" ]; then
  BUILD_DIR="$C2_UB_BUILD_DIR"
  case "$BUILD_DIR" in /*) ;; *) BUILD_DIR="$PWD/$BUILD_DIR" ;; esac
  if [ "$SKIP_BUILD" = 1 ]; then
    [ -x "$BUILD_DIR/src/luajit" ] || { echo "FAIL C2_UB_SKIP_BUILD=1 but binary missing in $BUILD_DIR"; exit 2; }
  else
    if [ -e "$BUILD_DIR" ] && [ -n "$(ls -A "$BUILD_DIR" 2>/dev/null)" ]; then
      echo "FAIL C2_UB_BUILD_DIR must be absent or empty: $BUILD_DIR"
      exit 2
    fi
  fi
  KEEP_BUILD=1
else
  if [ "$SKIP_BUILD" = 1 ]; then echo "FAIL C2_UB_SKIP_BUILD=1 requires C2_UB_BUILD_DIR"; exit 2; fi
  BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lj3_c2_ubsan.XXXXXX")" || exit 2
  KEEP_BUILD="${C2_UB_KEEP_BUILD:-0}"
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

fail=0
ub_total=0
run_total=0
if [ "$RECOVER" = 1 ]; then
  UBSAN_CFLAGS="-fsanitize=undefined -fno-omit-frame-pointer"
  UBSAN_OPTIONS_RUN="print_stacktrace=0:halt_on_error=0"
  MODE_LABEL="recover"
else
  UBSAN_CFLAGS="-fsanitize=undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer"
  UBSAN_OPTIONS_RUN="halt_on_error=1:print_stacktrace=1:abort_on_error=0"
  MODE_LABEL="strict"
fi

if [ "$SKIP_BUILD" != 1 ]; then
  echo "=== C2 UBSan build scope=$SCOPE mode=$MODE_LABEL ==="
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
  # Host tools are never instrumented. In strict mode only the XI source
  # objects receive strict UBSan flags; core LuaJIT keeps its uninstrumented
  # baseline. Recover mode instruments all target objects to collect the
  # pre-existing core diagnostic baseline separately.
  build_ok=0
  if [ "$RECOVER" = 0 ]; then
    printf '\n# C2 strict XI-scope target-only UBSan instrumentation\n' >> "$BUILD_DIR/src/Makefile"
    printf 'lj_xi.o lj_xi_lower.o lj_xi_ser.o lj_xi_jit.o: TARGET_CFLAGS += %s\n' \
      "$UBSAN_CFLAGS" >> "$BUILD_DIR/src/Makefile"
    if timeout "${C2_UB_BUILD_TIME:-600}" \
       make -C "$BUILD_DIR" -j"$JOBS" BUILDMODE=static CC="$CC_BIN" \
       TARGET_LDFLAGS="-fsanitize=undefined" >"$BUILD_LOG" 2>&1; then
      build_ok=1
    fi
  else
    if timeout "${C2_UB_BUILD_TIME:-600}" \
       make -C "$BUILD_DIR" -j"$JOBS" BUILDMODE=static CC="$CC_BIN" \
       TARGET_CFLAGS="$UBSAN_CFLAGS" \
       TARGET_LDFLAGS="-fsanitize=undefined" >"$BUILD_LOG" 2>&1; then
      build_ok=1
    fi
  fi
  if [ "$build_ok" != 1 ]; then
    echo "FAIL UBSan build failed"
    tail -60 "$BUILD_LOG"
    exit 1
  fi
  BUILD_T1=$(date +%s)
  BIN="$BUILD_DIR/src/luajit"
  [ -x "$BIN" ] || { echo "FAIL UBSan binary missing"; tail -40 "$BUILD_LOG"; exit 1; }
  echo "PASS UBSan build ($((BUILD_T1 - BUILD_T0))s)"
  if command -v nm >/dev/null 2>&1; then
    xi_ub_syms=$(nm "$BUILD_DIR/src/lj_xi.o" 2>/dev/null | grep -c '__ubsan_' || true)
    xi_lower_ub_syms=$(nm "$BUILD_DIR/src/lj_xi_lower.o" 2>/dev/null | grep -c '__ubsan_' || true)
    echo "XI_UBSAN_SYMBOLS lj_xi.o=$xi_ub_syms lj_xi_lower.o=$xi_lower_ub_syms"
    if [ "$RECOVER" = 0 ]; then
      if [ "$xi_ub_syms" -eq 0 ] || [ "$xi_lower_ub_syms" -eq 0 ]; then
        echo "FAIL strict XI build does not contain UBSan instrumentation symbols"
        exit 1
      fi
    fi
  fi
  echo "BUILD_WARN_LINES=$(grep -Eic 'warning:' "$BUILD_LOG" || true)"
  echo "BUILD_ERR_LINES=$(grep -Eic 'error:' "$BUILD_LOG" || true)"
  echo "BINARY_SHA256=$(sha256sum "$BIN" | awk '{print $1}')"
  echo "BINARY_VERSION=$(timeout 20 "$BIN" -v 2>&1 || true)"
else
  BIN="$BUILD_DIR/src/luajit"
  echo "=== C2 UBSan reuse build scope=$SCOPE mode=$MODE_LABEL ==="
  echo "build_dir=$BUILD_DIR"
  echo "BINARY_SHA256=$(sha256sum "$BIN" | awk '{print $1}')"
  echo "BINARY_VERSION=$(timeout 20 "$BIN" -v 2>&1 || true)"
fi

run_case() { # label mode_arg extra_cmd...
  local label="$1" mode="$2"
  shift 2
  local tag
  tag="$(printf '%s_%s' "$label" "${mode:-default}" | tr -c 'A-Za-z0-9_.-' '_')"
  local log="$BUILD_DIR/ub-${tag}.log"
  local rc ub
  if [ -n "$mode" ]; then
    (cd "$BUILD_DIR" && timeout "$TEST_TIMEOUT" env \
      LUA_PATH= LUA_INIT= UBSAN_OPTIONS="$UBSAN_OPTIONS_RUN" \
      "$BIN" "$mode" "$@") >"$log" 2>&1
    rc=$?
  else
    (cd "$BUILD_DIR" && timeout "$TEST_TIMEOUT" env \
      LUA_PATH= LUA_INIT= UBSAN_OPTIONS="$UBSAN_OPTIONS_RUN" \
      "$BIN" "$@") >"$log" 2>&1
    rc=$?
  fi
  ub="$(grep -c 'runtime error:' "$log" || true)"
  ub_total=$((ub_total + ub))
  run_total=$((run_total + 1))
  if [ "$rc" -ne 0 ] || [ "$ub" -gt 0 ]; then
    if [ "$RECOVER" = 0 ] || [ "$rc" -ne 0 ]; then
      echo "FAIL $label (${mode:-default}) rc=$rc ub=$ub"
      grep -E 'runtime error:|AddressSanitizer|LeakSanitizer|assertion|ERROR' "$log" | head -8 || true
      tail -12 "$log"
      fail=1
    else
      echo "RECOVER_UB $label (${mode:-default}) rc=$rc ub=$ub"
      grep -E 'runtime error:' "$log" | head -4 || true
    fi
  else
    echo "PASS $label (${mode:-default}) rc=0 ub=0"
  fi
}

echo "=== selftest ==="
selftest_rc=0
(cd "$BUILD_DIR" && timeout 60 env LUA_PATH= LUA_INIT= \
  UBSAN_OPTIONS="$UBSAN_OPTIONS_RUN" "$BIN" -e \
  'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())') \
  > "$BUILD_DIR/selftest.log" 2>&1 || selftest_rc=$?
selftest_ub="$(grep -c 'runtime error:' "$BUILD_DIR/selftest.log" || true)"
ub_total=$((ub_total + selftest_ub))
run_total=$((run_total + 1))
if [ "$selftest_rc" -ne 0 ] || ! grep -q 'SELFTEST[[:space:]]*true' "$BUILD_DIR/selftest.log" ||
   { [ "$RECOVER" = 0 ] && [ "$selftest_ub" -gt 0 ]; }; then
  echo "FAIL selftest rc=$selftest_rc ub=$selftest_ub"
  tail -10 "$BUILD_DIR/selftest.log"
  fail=1
else
  echo "PASS selftest rc=0 ub=$selftest_ub"
fi

if [ "$SCOPE" = xi ]; then
  echo "=== XI scope tests (default + -joff) ==="
  for f in "$BUILD_DIR"/test/v3/xi_ssa_*.lua; do
    [ -f "$f" ] || continue
    base="$(basename -- "$f")"
    run_case "$base" "" "test/v3/$base"
    run_case "$base" "-joff" "test/v3/$base"
  done
  if [ -f "$BUILD_DIR/v3/verify_m5/trace_audit.lua" ]; then
    # trace_audit requires JIT enabled; only the default mode is meaningful.
    run_case "trace_audit.lua" "" "v3/verify_m5/trace_audit.lua"
  fi
  if [ -f "$BUILD_DIR/v3/verify_m5/ir_metadata_audit.lua" ]; then
    run_case "ir_metadata_audit.lua" "" "v3/verify_m5/ir_metadata_audit.lua"
    run_case "ir_metadata_audit.lua" "-joff" "v3/verify_m5/ir_metadata_audit.lua"
  fi
  echo "=== XI fuzz corpus (default + -joff) ==="
  run_case "c2_fuzz_${FUZZ_CASES}" "" \
    v3/verify_c2/fuzz_runner.lua --seed 20261227 --cases "$FUZZ_CASES"
  run_case "c2_fuzz_${FUZZ_CASES}" "-joff" \
    v3/verify_c2/fuzz_runner.lua --seed 20261227 --cases "$FUZZ_CASES"
else
  echo "=== whole-tree probe test/v3 (default + -joff, benchmarks skipped) ==="
  for f in "$BUILD_DIR"/test/v3/*.lua; do
    [ -f "$f" ] || continue
    base="$(basename -- "$f")"
    case "$base" in
      pattern_bench.lua|global_plus_microbench.lua) continue ;;
      global_plus_cli.lua|global_plus_linter.lua) continue ;;
    esac
    run_case "$base" "" "test/v3/$base"
    run_case "$base" "-joff" "test/v3/$base"
  done
fi

if [ "$RECOVER" = 1 ]; then
  echo "=== recover diagnostic locations (unique file:line, counts) ==="
  { grep -h 'runtime error:' "$BUILD_DIR"/ub-*.log "$BUILD_DIR/selftest.log" 2>/dev/null || true; } \
    | sed -E 's/^([^:]+:[0-9]+:[0-9]+): runtime error:.*/\1/' \
    | sort | uniq -c | sort -nr > "$BUILD_DIR/recover_locations.txt"
  echo "RECOVER_UNIQUE_LOCATIONS=$(wc -l < "$BUILD_DIR/recover_locations.txt" | tr -d ' ')"
  head -40 "$BUILD_DIR/recover_locations.txt"
  recover_xi_ub=$(grep -cE '^[[:space:]]*[0-9]+[[:space:]]+(.*/)?lj_xi[^:/]*\.c:[0-9]+:[0-9]+' \
    "$BUILD_DIR/recover_locations.txt" || true)
  echo "RECOVER_XI_SOURCE_UB_LOCATIONS=$recover_xi_ub"
  if [ "$recover_xi_ub" -gt 0 ]; then
    echo "FAIL recover-mode diagnostics originate in XI sources"
    fail=1
  fi
fi

echo "=== summary ==="
echo "C2_UBSAN_SUMMARY mode=$MODE_LABEL scope=$SCOPE runs=$run_total ub_lines=$ub_total failures=$fail"
if [ "$fail" -eq 0 ]; then
  echo "PASS c2_ubsan_gate mode=$MODE_LABEL scope=$SCOPE ub_lines=$ub_total"
  exit 0
else
  echo "FAIL c2_ubsan_gate mode=$MODE_LABEL scope=$SCOPE ub_lines=$ub_total"
  exit 1
fi
