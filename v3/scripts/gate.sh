#!/usr/bin/env bash
# Official LuaJIT v3 integration gate (portable).
# Usage: v3/scripts/gate.sh [path-to-luajit]
#
# Optional environment:
#   LUAJIT_ARENA=...       arena root (contains bench/ and bench/tests/)
#   V3_BENCH_DIR=...       explicit directory containing the six bench *.lua
#   V3_TESTS_DIR=...       explicit directory containing suite subdirs
#                          (luajit3_test/, luajit2_test/, lua5.1_test/)
#   V3_CHECK_LJ3=1         (default 1) arena luajit3 syntax suite
#   V3_CHECK_51=0          run lua5.1 official suite (slow)
#   V3_CHECK_LJ2=0         run luajit2 suite (slow)
#   V3_CHECK_SELFHOST=1    (default 1) selfhost SSA compiler/VM tests
#   V3_CHECK_BENCH=1       (default 1) six standard benches default + -joff
#   V3_CHECK_PERF=0        print serial timing for six benches
#   V3_CHECK_INTERNAL_BENCH=1  run test/v3 internal benchmarks
#                          (pattern_bench.lua, global_plus_microbench.lua);
#                          set 0 (or V3_QUICK=1) to skip them cleanly
#   V3_CHECK_DOCS=1        run v3/scripts/doc_check.sh documentation check
#   V3_STRICT_EXTERNAL=0   if 1, missing external suites/benches fail
#   V3_SELFHOST_TIMEOUT=300  per-process timeout for selfhost runner
#   V3_SELFHOST_WRAP_TIMEOUT=900  wall timeout around selfhost runner
#
# Missing external suites/benches are reported as SKIP by default (and fail
# with V3_STRICT_EXTERNAL=1).  All tests are strictly serial and every
# process is wrapped with timeout where applicable.  Existing gate semantics
# for V3_CHECK_* are preserved.
set -u

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
BIN="${1:-$ROOT/src/luajit}"

if ! command -v timeout >/dev/null 2>&1; then
  echo "FAIL timeout command not found (coreutils timeout is required)" >&2
  exit 2
fi

# Resolve the binary next to its directory when possible, preserving errors
# for a nonexistent path instead of failing inside a subshell.
if BIN_DIR="$(CDPATH= cd -- "$(dirname -- "$BIN")" 2>/dev/null && pwd)"; then
  BIN="$BIN_DIR/$(basename -- "$BIN")"
fi
if [ ! -x "$BIN" ]; then
  echo "FAIL luajit binary is not executable: $BIN (build with make -j2 or pass a path)" >&2
  exit 2
fi

INTERNAL_BENCH="${V3_CHECK_INTERNAL_BENCH:-1}"
case "$INTERNAL_BENCH" in 0|1) ;; *) echo "FAIL invalid V3_CHECK_INTERNAL_BENCH=$INTERNAL_BENCH (use 0 or 1)" >&2; exit 2 ;; esac
CHECK_DOCS="${V3_CHECK_DOCS:-1}"
case "$CHECK_DOCS" in 0|1) ;; *) echo "FAIL invalid V3_CHECK_DOCS=$CHECK_DOCS (use 0 or 1)" >&2; exit 2 ;; esac

TMP_BASE="${TMPDIR:-/tmp}"
TMP="$(mktemp -d "$TMP_BASE/lj3gate.XXXXXX")" || {
  echo "FAIL cannot create temporary directory under $TMP_BASE" >&2
  exit 2
}
cleanup() {
  if [ -n "${TMP:-}" ]; then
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

fail=0
skipped=0
internal_skipped=0
section() { echo; echo "=== $* ==="; }
norm() { sed -E 's/0x[0-9a-fA-F]+/0xADDR/g'; }

missing_external() {
  if [ "${V3_STRICT_EXTERNAL:-0}" = 1 ]; then
    echo "FAIL $* (missing external; V3_STRICT_EXTERNAL=1)"
    fail=1
  else
    echo "SKIP $*"
    skipped=$((skipped + 1))
    echo "     (set LUAJIT_ARENA, V3_BENCH_DIR or V3_TESTS_DIR, or V3_STRICT_EXTERNAL=1 to require it)"
  fi
}

# ---------------------------------------------------------------------------
# Resolve optional external arena/suites/benches.  Never assume a fixed
# /workspace path on a normal Linux machine.
# ---------------------------------------------------------------------------
ARENA=""
if [ -n "${LUAJIT_ARENA:-}" ]; then
  if [ -d "$LUAJIT_ARENA" ]; then
    ARENA="$(CDPATH= cd -- "$LUAJIT_ARENA" && pwd)"
  else
    echo "NOTE LUAJIT_ARENA=$LUAJIT_ARENA is not a directory; external arena disabled"
  fi
else
  for cand in \
    "$ROOT/../luajit-arena" \
    "$ROOT/../../luajit-arena" \
    "$ROOT/../../../luajit-arena" \
    "${HOME:-/nonexistent}/luajit-arena"
  do
    if [ -d "$cand" ]; then
      ARENA="$(CDPATH= cd -- "$cand" && pwd)"
      break
    fi
  done
fi

BENCH_DIR=""
if [ -n "${V3_BENCH_DIR:-}" ]; then
  if [ -d "$V3_BENCH_DIR" ]; then
    BENCH_DIR="$(CDPATH= cd -- "$V3_BENCH_DIR" && pwd)"
  else
    echo "NOTE V3_BENCH_DIR=$V3_BENCH_DIR is not a directory; benches disabled"
  fi
elif [ -n "$ARENA" ] && [ -d "$ARENA/bench" ]; then
  BENCH_DIR="$(CDPATH= cd -- "$ARENA/bench" && pwd)"
fi

TESTS_DIR=""
if [ -n "${V3_TESTS_DIR:-}" ]; then
  if [ -d "$V3_TESTS_DIR" ]; then
    TESTS_DIR="$(CDPATH= cd -- "$V3_TESTS_DIR" && pwd)"
  else
    echo "NOTE V3_TESTS_DIR=$V3_TESTS_DIR is not a directory; external suites disabled"
  fi
elif [ -n "$ARENA" ] && [ -d "$ARENA/bench/tests" ]; then
  TESTS_DIR="$(CDPATH= cd -- "$ARENA/bench/tests" && pwd)"
fi

echo "gate: root=$ROOT"
echo "gate: bin=$BIN"
if [ -n "$ARENA" ]; then echo "gate: arena=$ARENA"; else echo "gate: arena=<none>"; fi
if [ -n "$BENCH_DIR" ]; then echo "gate: bench_dir=$BENCH_DIR"; else echo "gate: bench_dir=<none>"; fi
if [ -n "$TESTS_DIR" ]; then echo "gate: tests_dir=$TESTS_DIR"; else echo "gate: tests_dir=<none>"; fi

run_bench() { # name expected [mode-args...]
  local name="$1" expected="$2"
  shift 2
  local bench="$BENCH_DIR/$name.lua"
  if [ -z "$BENCH_DIR" ] || [ ! -f "$bench" ]; then
    missing_external "bench $name: missing ${bench:-<bench dir unset>}"
    return 0
  fi
  local out rc t0 t1 ms
  t0=$(date +%s%N)
  if [ "$#" -gt 0 ]; then
    out="$(timeout 120 env LUA_PATH= LUA_INIT= "$BIN" "$@" "$bench" 2>"$TMP/err")"; rc=$?
  else
    out="$(timeout 120 env LUA_PATH= LUA_INIT= "$BIN" "$bench" 2>"$TMP/err")"; rc=$?
  fi
  t1=$(date +%s%N); ms=$(( (t1 - t0) / 1000000 ))
  if [ "$rc" -ne 0 ] || [ "$out" != "$expected" ]; then
    echo "FAIL bench $name ($*): rc=$rc out=[$out] expected=[$expected]"
    sed -n '1,5p' "$TMP/err"
    fail=1
  else
    echo "PASS bench $name ($*) ${ms}ms"
  fi
}

run_dual_file() { # relative-path base-label [compare-output=1]
  local rel="$1" base="$2" compare="${3:-1}" mode out rc
  local default_out="" joff_out="" default_rc=1 joff_rc=1
  for mode in "" "-joff"; do
    if [ -n "$mode" ]; then
      out="$(cd "$ROOT" && timeout 120 env LUA_PATH= LUA_INIT= \
        V3_LUAJIT_BIN="$BIN" V3_JIT_MODE=off "$BIN" "$mode" "$rel" 2>&1)"; rc=$?
      joff_out="$out"; joff_rc=$rc
    else
      out="$(cd "$ROOT" && timeout 120 env LUA_PATH= LUA_INIT= \
        V3_LUAJIT_BIN="$BIN" V3_JIT_MODE=on "$BIN" "$rel" 2>&1)"; rc=$?
      default_out="$out"; default_rc=$rc
    fi
    if [ "$rc" -eq 0 ]; then
      echo "PASS $base (${mode:-default})"
    else
      echo "FAIL $base (${mode:-default}) rc=$rc"
      printf '%s\n' "$out" | tail -5
      fail=1
    fi
  done
  if [ "$compare" = 1 ] && [ "$default_rc" -eq 0 ] && [ "$joff_rc" -eq 0 ] &&
     [ "$default_out" != "$joff_out" ]; then
    echo "FAIL $base (default vs -joff output differs)"
    printf '%s\n' "$default_out" >"$TMP/out-default"
    printf '%s\n' "$joff_out" >"$TMP/out-joff"
    diff -u "$TMP/out-default" "$TMP/out-joff" | sed -n '1,20p' || true
    fail=1
  fi
}

# ---------------------------------------------------------------------------
section "smoke/version ($BIN)"
if VER_OUT="$(timeout 10 "$BIN" -v 2>&1)"; then
  printf '%s\n' "$VER_OUT"
  if printf '%s\n' "$VER_OUT" | grep -q 'ROLLING'; then
    echo "FAIL -v reports ROLLING version (unexpanded .relver)"
    fail=1
  fi
else
  echo "FAIL -v"
  fail=1
fi

# ---------------------------------------------------------------------------
if [ "${V3_CHECK_LJ3:-1}" = 1 ]; then
  section "arena luajit3 syntax suite"
  LJ3_DIR=""
  if [ -n "$TESTS_DIR" ] && [ -d "$TESTS_DIR/luajit3_test" ]; then
    LJ3_DIR="$TESTS_DIR/luajit3_test"
  fi
  if [ -z "$LJ3_DIR" ] || [ ! -f "$LJ3_DIR/test.lua" ]; then
    missing_external "arena luajit3 syntax suite (expected V3_TESTS_DIR/luajit3_test/test.lua)"
  else
    out="$(cd "$LJ3_DIR" && timeout 90 env LUA_PATH= LUA_INIT= "$BIN" test.lua 2>&1)"; rc=$?
    printf '%s\n' "$out" | tail -3
    if [ "$rc" -ne 0 ] || ! printf '%s\n' "$out" | grep -q "11 passed, 0 failed"; then
      echo "FAIL luajit3 suite"; fail=1
    else
      echo "PASS luajit3 suite"
    fi
  fi
fi

# ---------------------------------------------------------------------------
if [ "${V3_CHECK_BENCH:-1}" = 1 ]; then
  section "standard 6 benches: default JIT"
  if [ -z "$BENCH_DIR" ]; then
    missing_external "six standard benches (default JIT): set LUAJIT_ARENA or V3_BENCH_DIR"
  else
    run_bench spectral-norm "0.361967397"
    run_bench n-body "-0.169075164 -0.169092782"
    run_bench mandelbrot "571628"
    run_bench fannkuch-redux "38 73196"
    run_bench binary-trees "32767 163830"
    run_bench nsieve "98610"
  fi

  section "standard 6 benches: -joff"
  if [ -z "$BENCH_DIR" ]; then
    missing_external "six standard benches (-joff): set LUAJIT_ARENA or V3_BENCH_DIR"
  else
    run_bench spectral-norm "0.361967397" -joff
    run_bench n-body "-0.169075164 -0.169092782" -joff
    run_bench mandelbrot "571628" -joff
    run_bench fannkuch-redux "38 73196" -joff
    run_bench binary-trees "32767 163830" -joff
    run_bench nsieve "98610" -joff
  fi
fi

# ---------------------------------------------------------------------------
if [ -d "$ROOT/v3/tests" ]; then
  section "v3 JIT tests (v3/tests/jit_*.lua, default + -joff)"
  for t in "$ROOT"/v3/tests/jit_*.lua; do
    [ -e "$t" ] || continue
    base="$(basename -- "$t")"
    compare=1
    case "$base" in
      jit_syntax_record.lua|jit_telemetry.lua)
        # Explicit mode-specific allowlist: these two print per-mode stats/output.
        compare=0
        ;;
    esac
    run_dual_file "v3/tests/$base" "$base" "$compare"
  done
fi

# ---------------------------------------------------------------------------
if [ "${V3_CHECK_SELFHOST:-1}" = 1 ]; then
  section "selfhost SSA compiler/VM tests"
  if [ ! -f "$ROOT/v3/selfhost/run_tests.sh" ]; then
    echo "FAIL selfhost runner missing: $ROOT/v3/selfhost/run_tests.sh"
    fail=1
  else
    out="$(LUAJIT="$BIN" TIMEOUT="${V3_SELFHOST_TIMEOUT:-300}" LUA_PATH= LUA_INIT= timeout "${V3_SELFHOST_WRAP_TIMEOUT:-900}" sh "$ROOT/v3/selfhost/run_tests.sh" 2>&1)"; rc=$?
    printf '%s\n' "$out" | tail -4
    if [ "$rc" -ne 0 ] || ! printf '%s\n' "$out" | grep -q "ALL SELFHOST TESTS PASSED"; then
      echo "FAIL selfhost tests"; fail=1
    else
      echo "PASS selfhost tests"
    fi
  fi
fi

# ---------------------------------------------------------------------------
if [ "${V3_CHECK_51:-0}" = 1 ]; then
  section "lua5.1 suite"
  L51_DIR=""
  if [ -n "$TESTS_DIR" ] && [ -f "$TESTS_DIR/lua5.1_test/all.lua" ]; then
    L51_DIR="$TESTS_DIR/lua5.1_test"
  fi
  if [ -z "$L51_DIR" ]; then
    missing_external "lua5.1 suite (expected V3_TESTS_DIR/lua5.1_test/all.lua)"
  else
    out="$(cd "$L51_DIR" && timeout 180 env LUA_PATH='./?.lua;;' LUA_INIT='package.path = "?;"..package.path' "$BIN" all.lua 2>&1)"; rc=$?
    printf '%s\n' "$out" | tail -4
    if [ "$rc" -ne 0 ] || ! printf '%s\n' "$out" | grep -q "final OK !!!"; then
      echo "NOTE lua5.1 suite failed (check baseline diff)"; fail=1
    else
      echo "PASS lua5.1 suite"
    fi
  fi
fi

# ---------------------------------------------------------------------------
if [ "${V3_CHECK_LJ2:-0}" = 1 ]; then
  section "luajit2 suite"
  LJ2_DIR=""
  if [ -n "$TESTS_DIR" ] && [ -f "$TESTS_DIR/luajit2_test/test.lua" ]; then
    LJ2_DIR="$TESTS_DIR/luajit2_test"
  fi
  if [ -z "$LJ2_DIR" ]; then
    missing_external "luajit2 suite (expected V3_TESTS_DIR/luajit2_test/test.lua)"
  else
    out="$(cd "$LJ2_DIR" && timeout 180 env LUA_PATH= LUA_INIT= "$BIN" test.lua 2>&1)"; rc=$?
    printf '%s\n' "$out" | tail -4
    if [ "$rc" -ne 0 ]; then
      echo "NOTE luajit2 suite failed"; fail=1
    else
      echo "PASS luajit2 suite"
    fi
  fi
fi

# ---------------------------------------------------------------------------
if [ -d "$ROOT/test/v3" ]; then
  section "v3 tests (test/v3/*.lua, default + -joff)"
  for t in "$ROOT"/test/v3/*.lua; do
    [ -e "$t" ] || continue
    base="$(basename -- "$t")"
    case "$base" in
      pattern_bench.lua|global_plus_microbench.lua)
        if [ "$INTERNAL_BENCH" != 1 ]; then
          echo "SKIP test/v3/$base (internal benchmark; V3_CHECK_INTERNAL_BENCH=0)"
          internal_skipped=$((internal_skipped + 1))
          continue
        fi
        ;;
    esac
    compare=1
    case "$base" in
      pattern_bench.lua|global_plus_microbench.lua|pattern_redos.lua)
        # These print elapsed times, so default and -joff stdout legitimately differ.
        compare=0
        ;;
    esac
    run_dual_file "test/v3/$base" "$base" "$compare"
  done
fi

# ---------------------------------------------------------------------------
if [ "${V3_CHECK_PERF:-0}" = 1 ]; then
  section "perf (serial, single-run rough numbers)"
  if [ -z "$BENCH_DIR" ]; then
    missing_external "perf benches: set LUAJIT_ARENA or V3_BENCH_DIR"
  else
    for b in spectral-norm n-body mandelbrot fannkuch-redux binary-trees nsieve; do
      bench="$BENCH_DIR/$b.lua"
      if [ ! -f "$bench" ]; then
        missing_external "perf bench $b: missing $bench"
        continue
      fi
      for mode in jit joff; do
        t0=$(date +%s%N)
        if [ "$mode" = jit ]; then
          timeout 120 env LUA_PATH= LUA_INIT= "$BIN" "$bench" >/dev/null; rc=$?
        else
          timeout 120 env LUA_PATH= LUA_INIT= "$BIN" -joff "$bench" >/dev/null; rc=$?
        fi
        t1=$(date +%s%N)
        echo "$b $mode $(( (t1-t0)/1000000 ))ms (rc=$rc)"
      done
    done
  fi
fi

# ---------------------------------------------------------------------------
if [ "$CHECK_DOCS" = 1 ]; then
  section "documentation consistency (v3/scripts/doc_check.sh)"
  if bash "$ROOT/v3/scripts/doc_check.sh"; then
    echo "PASS doc_check"
  else
    echo "FAIL doc_check (stale/inconsistent documentation; see above)"
    fail=1
  fi
else
  echo "SKIP doc_check (V3_CHECK_DOCS=0)"
fi

# ---------------------------------------------------------------------------
section "summary"
if [ "$skipped" -gt 0 ]; then
  echo "NOTE: $skipped external check(s) skipped"
fi
if [ "$internal_skipped" -gt 0 ]; then
  echo "NOTE: $internal_skipped internal benchmark(s) skipped (V3_CHECK_INTERNAL_BENCH=0)"
fi
if [ "$fail" -eq 0 ]; then
  echo "ALL GATE CHECKS PASSED"
else
  echo "GATE FAILURES PRESENT"
fi
exit "$fail"
