#!/usr/bin/env bash
# Build-configuration matrix smoke for LuaJIT v3 (native x64).
#
# Variants (V3_MATRIX_VARIANTS, default "default noffi gc64"):
#   default  no extra XCFLAGS (x64 defaults to GC64=1)
#   noffi    XCFLAGS=-DLUAJIT_DISABLE_FFI
#   gc64     XCFLAGS=-DLUAJIT_ENABLE_GC64 (verify GC64 enabled)
#
# Each variant builds in its own cleaned temporary source copy (never touches
# the worktree build), materializes a numeric .relver from git/SOURCE_DATE_EPOCH,
# fails on ROLLING/unexpanded version warnings, validates build flags at runtime
# (FFI/GC64), and runs a focused v3 correctness smoke in default and -joff modes.
# Optional arena luajit3 syntax suite runs when LUAJIT_ARENA/V3_TESTS_DIR is set.
#
# Optional environment:
#   V3_MATRIX_VARIANTS="..."       space-separated subset of the variants above
#   V3_JOBS=2                     make jobs
#   V3_MATRIX_BUILD_TIME=600      seconds timeout per build
#   V3_MATRIX_TEST_TIME=120       seconds timeout per smoke test
#   V3_MATRIX_KEEP_BUILD=1        keep copied build trees
#   LUAJIT_ARENA / V3_TESTS_DIR   optional arena root / tests root
#
# All builds/tests are strictly serial per variant and wrapped with timeout.
set -u

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
JOBS="${V3_JOBS:-2}"
BUILD_TIMEOUT="${V3_MATRIX_BUILD_TIME:-600}"
TEST_TIMEOUT="${V3_MATRIX_TEST_TIME:-120}"
KEEP_BUILD="${V3_MATRIX_KEEP_BUILD:-0}"
VARIANTS_RAW="${V3_MATRIX_VARIANTS:-default noffi gc64}"

case "$JOBS" in ''|*[!0-9]*) echo "FAIL invalid V3_JOBS=$JOBS" >&2; exit 2 ;; esac
if [ "$JOBS" -lt 1 ]; then echo "FAIL invalid V3_JOBS=$JOBS" >&2; exit 2; fi
case "$KEEP_BUILD" in 0|1) ;; *) echo "FAIL invalid V3_MATRIX_KEEP_BUILD=$KEEP_BUILD" >&2; exit 2 ;; esac
case "$BUILD_TIMEOUT" in ''|*[!0-9]*) echo "FAIL invalid V3_MATRIX_BUILD_TIME=$BUILD_TIMEOUT" >&2; exit 2 ;; esac
case "$TEST_TIMEOUT" in ''|*[!0-9]*) echo "FAIL invalid V3_MATRIX_TEST_TIME=$TEST_TIMEOUT" >&2; exit 2 ;; esac

if ! command -v make >/dev/null 2>&1; then
  echo "FAIL make not found (required for matrix builds)" >&2
  exit 2
fi
if ! command -v timeout >/dev/null 2>&1; then
  echo "FAIL timeout command not found (coreutils timeout is required)" >&2
  exit 2
fi

MACHINE="$(uname -m 2>/dev/null || echo unknown)"
case "$MACHINE" in
  x86_64|amd64) HOST_ARCH=x64 ;;
  *) HOST_ARCH="$MACHINE" ;;
esac
if [ "$HOST_ARCH" != x64 ]; then
  echo "SKIP matrix.sh: default target x64 requires an x86_64 host (host=$HOST_ARCH)"
  exit 0
fi

VARIANT_LIST=()
for v in $VARIANTS_RAW; do
  case "$v" in
    default|noffi|gc64) VARIANT_LIST+=("$v") ;;
    *) echo "FAIL unsupported matrix variant '$v' (supported: default noffi gc64)" >&2; exit 2 ;;
  esac
done
if [ "${#VARIANT_LIST[@]}" -eq 0 ]; then
  echo "FAIL no matrix variants selected" >&2
  exit 2
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/lj3matrix.XXXXXX")" || {
  echo "FAIL cannot create temporary directory" >&2
  exit 2
}
cleanup() {
  if [ "$KEEP_BUILD" != 1 ] && [ -n "${TMP:-}" ]; then
    rm -rf -- "$TMP" 2>/dev/null || true
    TMP=""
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

PASS_COUNT=0
SKIP_COUNT=0
FAIL_COUNT=0
mark_pass() { echo "PASS $*"; PASS_COUNT=$((PASS_COUNT + 1)); }
mark_skip() { echo "SKIP $*"; SKIP_COUNT=$((SKIP_COUNT + 1)); }
mark_fail() { echo "FAIL $*"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
section() { echo; echo "=== $* ==="; }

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
SOURCE_RELVER="$(resolve_source_relver)" || exit 2

check_version_log() { # log label
  local log="$1" label="$2"
  if grep -qE 'WARNING Cannot determine rolling release version|ERROR \.relver contains|LUAJIT 2\.1\.ROLLING|^ROLLING$' "$log" 2>/dev/null; then
    echo "FAIL $label build log indicates ROLLING/unexpanded version"
    grep -nE 'WARNING Cannot determine rolling release version|ERROR \.relver|ROLLING' "$log" | head -5
    return 1
  fi
  return 0
}

variant_config() { # variant -> sets VARIANT_XCFLAGS, expected ffi/gc64
  local v="$1"
  VARIANT_XCFLAGS=""
  EXPECT_FFI=1
  EXPECT_GC64=1
  case "$v" in
    default) ;;
    noffi)   VARIANT_XCFLAGS="-DLUAJIT_DISABLE_FFI"; EXPECT_FFI=0 ;;
    gc64)    VARIANT_XCFLAGS="-DLUAJIT_ENABLE_GC64" ;;
    *) return 1 ;;
  esac
}

prepare_copy() { # dest
  local dest="$1" item
  mkdir -p "$dest" || return 1
  for item in Makefile .relver src dynasm v3 test; do
    if [ -e "$ROOT/$item" ]; then
      cp -R "$ROOT/$item" "$dest/" || return 1
    fi
  done
  printf '%s\n' "$SOURCE_RELVER" > "$dest/.relver" || return 1
  (cd "$dest" && make -C src clean >/dev/null 2>&1) || true
  return 0
}

ARENA=""
if [ -n "${LUAJIT_ARENA:-}" ] && [ -d "$LUAJIT_ARENA" ]; then
  ARENA="$(CDPATH= cd -- "$LUAJIT_ARENA" && pwd)"
fi
LJ3_SUITE=""
if [ -n "${V3_TESTS_DIR:-}" ] && [ -f "$V3_TESTS_DIR/luajit3_test/test.lua" ]; then
  LJ3_SUITE="$V3_TESTS_DIR/luajit3_test"
elif [ -n "$ARENA" ] && [ -f "$ARENA/bench/tests/luajit3_test/test.lua" ]; then
  LJ3_SUITE="$ARENA/bench/tests/luajit3_test"
fi

SMOKE_TESTS="test/v3/test_idiv_bitmm.lua test/v3/test_compound3.lua
test/v3/test_syntax_edges.lua test/v3/pattern_semantics.lua
test/v3/gc_limit.lua test/v3/global_plus_core.lua test/v3/instr_vmstats.lua
test/v3/serializer_json.lua test/v3/ctfe_core.lua"

echo "matrix: root=$ROOT host=$HOST_ARCH jobs=$JOBS variants=${VARIANT_LIST[*]}"
echo "matrix: source_relver=$SOURCE_RELVER"

idx=0
for variant in "${VARIANT_LIST[@]}"; do
  idx=$((idx + 1))
  section "variant $variant"
  variant_config "$variant"
  work="$TMP/$variant-$idx"
  if ! prepare_copy "$work"; then
    mark_fail "prepare source copy ($variant)"
    continue
  fi

  build_log="$work/build.log"
  echo "  build: XCFLAGS='${VARIANT_XCFLAGS}' BUILDMODE=static"
  if ! timeout "$BUILD_TIMEOUT" make -C "$work" -j"$JOBS" BUILDMODE=static \
       XCFLAGS="$VARIANT_XCFLAGS" >"$build_log" 2>&1; then
    mark_fail "build $variant"
    tail -20 "$build_log"
    continue
  fi
  if ! check_version_log "$build_log" "matrix build $variant"; then
    mark_fail "build $variant version reproducibility"
    continue
  fi
  bin="$work/src/luajit"
  if [ ! -x "$bin" ]; then
    mark_fail "build $variant produced no executable ($bin)"
    continue
  fi
  ver_out="$(timeout 10 "$bin" -v 2>&1 || true)"
  case "$ver_out" in
    *ROLLING*|*'$Format'*)
      mark_fail "version $variant reports ROLLING: $ver_out"
      continue ;;
  esac
  if ! printf '%s\n' "$ver_out" | grep -Fq "2.1.$SOURCE_RELVER"; then
    mark_fail "version $variant missing commit epoch 2.1.$SOURCE_RELVER: $ver_out"
    continue
  fi
  mark_pass "build $variant (version=$SOURCE_RELVER)"

  # Runtime build-configuration smoke (flags + FFI availability).
  smoke_lua="$work/matrix_smoke.lua"
  cat > "$smoke_lua" <<EOF
local expected_ffi = $EXPECT_FFI
local expected_gc64 = $EXPECT_GC64
local util = require("jit.util")
local st = assert(util.vmstats())
assert(st.build and type(st.build.ffi) == "boolean", "vmstats build.ffi missing")
assert(st.build.ffi == (expected_ffi == 1), "build.ffi mismatch: " .. tostring(st.build.ffi))
assert(st.build.gc64 == (expected_gc64 == 1), "build.gc64 mismatch: " .. tostring(st.build.gc64))
local ok_ffi, ffi = pcall(require, "ffi")
if expected_ffi == 1 then
  assert(ok_ffi and type(ffi) == "table", "ffi module unexpectedly unavailable")
else
  assert(not ok_ffi, "ffi module unexpectedly available in no-FFI build")
end
print("matrix_smoke ok ffi=" .. tostring(st.build.ffi) .. " gc64=" .. tostring(st.build.gc64))
EOF
  smoke_out=""
  if smoke_out="$(cd "$work" && timeout "$TEST_TIMEOUT" env LUA_PATH= LUA_INIT= \
       V3_LUAJIT_BIN="$bin" V3_JIT_MODE=on "$bin" "$smoke_lua" 2>&1)"; then
    printf '  %s\n' "$smoke_out"
    mark_pass "runtime flags $variant (ffi=$EXPECT_FFI gc64=$EXPECT_GC64)"
  else
    mark_fail "runtime flags $variant"
    printf '%s\n' "$smoke_out" | tail -8
  fi

  # Focused v3 correctness smoke in default and -joff modes.
  smoke_fail=0
  for rel in $SMOKE_TESTS; do
    if [ ! -f "$work/$rel" ]; then
      mark_skip "v3 smoke $variant/$rel (missing)"
      continue
    fi
    base="$(basename -- "$rel")"
    for mode in "" "-joff"; do
      label="${mode:-default}"
      if [ -n "$mode" ]; then
        jit_mode_env=off
        out="$(cd "$work" && timeout "$TEST_TIMEOUT" env LUA_PATH= LUA_INIT= \
          V3_LUAJIT_BIN="$bin" V3_JIT_MODE="$jit_mode_env" \
          "$bin" "$mode" "$rel" 2>&1)"; rc=$?
      else
        jit_mode_env=on
        out="$(cd "$work" && timeout "$TEST_TIMEOUT" env LUA_PATH= LUA_INIT= \
          V3_LUAJIT_BIN="$bin" V3_JIT_MODE="$jit_mode_env" \
          "$bin" "$rel" 2>&1)"; rc=$?
      fi
      if [ "$rc" -eq 0 ]; then
        mark_pass "v3 smoke $variant/$base ($label)"
      else
        mark_fail "v3 smoke $variant/$base ($label) rc=$rc"
        printf '%s\n' "$out" | tail -6
        smoke_fail=1
      fi
    done
  done

  # Optional arena luajit3 suite smoke (external; skip cleanly when absent).
  if [ -n "$LJ3_SUITE" ]; then
    suite_out=""
    if suite_out="$(cd "$LJ3_SUITE" && timeout "$TEST_TIMEOUT" env LUA_PATH= LUA_INIT= \
         "$bin" test.lua 2>&1)" && printf '%s\n' "$suite_out" | grep -q "11 passed, 0 failed"; then
      mark_pass "arena luajit3 smoke $variant"
    else
      mark_fail "arena luajit3 smoke $variant"
      printf '%s\n' "$suite_out" | tail -5
    fi
  else
    mark_skip "arena luajit3 smoke $variant (no LUAJIT_ARENA/V3_TESTS_DIR)"
  fi
done

section "summary"
echo "matrix: pass=$PASS_COUNT skip=$SKIP_COUNT fail=$FAIL_COUNT"
if [ "$KEEP_BUILD" = 1 ]; then echo "matrix: kept temp root: $TMP"; fi
if [ "$FAIL_COUNT" -eq 0 ]; then
  echo "MATRIX CHECKS PASSED"
  exit 0
else
  echo "MATRIX FAILURES PRESENT"
  exit 1
fi
