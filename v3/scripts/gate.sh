#!/bin/bash
# Official LuaJIT v3 integration gate.
# Usage: v3/scripts/gate.sh [path-to-luajit]
# Optional env:
#   V3_CHECK_LJ3=1     (default 1) arena luajit3 syntax suite
#   V3_CHECK_51=1      run lua5.1 official suite (slow)
#   V3_CHECK_LJ2=1     run luajit2 suite (slow)
#   V3_CHECK_PERF=1    print serial timing for 6 benches (default vs -joff)
# All runs are strictly serial; every process wrapped with timeout.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BIN="${1:-$ROOT/src/luajit}"
BIN="$(cd "$(dirname "$BIN")" && pwd)/$(basename "$BIN")"
ARENA="/workspace/luajit-arena"
LJ3_DIR="$ARENA/bench/tests/luajit3_test"
TMP="$(mktemp -d /tmp/lj3gate.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
fail=0
section() { echo; echo "=== $* ==="; }
norm() { sed -E 's/0x[0-9a-fA-F]+/0xADDR/g'; }

run_bench() { # name expected mode-arg...
  local name="$1" expected="$2"; shift 2
  local out rc t0 t1 ms
  t0=$(date +%s%N)
  out="$(timeout 120 "$BIN" "$@" "$ARENA/bench/$name.lua" 2>"$TMP/err")"; rc=$?
  t1=$(date +%s%N); ms=$(( (t1 - t0) / 1000000 ))
  if [ "$rc" -ne 0 ] || [ "$out" != "$expected" ]; then
    echo "FAIL bench $name ($*): rc=$rc out=[$out] expected=[$expected]"
    sed -n '1,5p' "$TMP/err"
    fail=1
  else
    echo "PASS bench $name ($*) ${ms}ms"
  fi
}

section "smoke/version ($BIN)"
timeout 10 "$BIN" -v || { echo "FAIL -v"; fail=1; }

if [ "${V3_CHECK_LJ3:-1}" = 1 ]; then
  section "arena luajit3 syntax suite"
  out="$(cd "$LJ3_DIR" && timeout 90 env LUA_PATH= LUA_INIT= "$BIN" test.lua 2>&1)"; rc=$?
  echo "$out" | tail -3
  if [ "$rc" -ne 0 ] || ! echo "$out" | grep -q "11 passed, 0 failed"; then
    echo "FAIL luajit3 suite"; fail=1
  else
    echo "PASS luajit3 suite"
  fi
fi

section "standard 6 benches: default JIT"
run_bench spectral-norm "0.361967397"
run_bench n-body "-0.169075164 -0.169092782"
run_bench mandelbrot "571628"
run_bench fannkuch-redux "38 73196"
run_bench binary-trees "32767 163830"
run_bench nsieve "98610"

section "standard 6 benches: -joff"
run_bench spectral-norm "0.361967397" -joff
run_bench n-body "-0.169075164 -0.169092782" -joff
run_bench mandelbrot "571628" -joff
run_bench fannkuch-redux "38 73196" -joff
run_bench binary-trees "32767 163830" -joff
run_bench nsieve "98610" -joff

if [ -d "$ROOT/v3/tests" ]; then
  section "v3 JIT tests (v3/tests/jit_*.lua, default + -joff)"
  for t in "$ROOT"/v3/tests/jit_*.lua; do
    [ -e "$t" ] || continue
    base="$(basename "$t")"
    for mode in "" "-joff"; do
      out="$(cd "$ROOT" && timeout 120 "$BIN" $mode "v3/tests/$base" 2>&1)"; rc=$?
      if [ "$rc" -eq 0 ]; then echo "PASS $base (${mode:-default})"; else echo "FAIL $base (${mode:-default}) rc=$rc"; echo "$out" | tail -5; fail=1; fi
    done
  done
fi

if [ "${V3_CHECK_SELFHOST:-1}" = 1 ]; then
  section "selfhost SSA compiler/VM tests"
  out="$(LUAJIT="$BIN" TIMEOUT="${V3_SELFHOST_TIMEOUT:-120}" timeout 240 sh "$ROOT/v3/selfhost/run_tests.sh" 2>&1)"; rc=$?
  echo "$out" | tail -4
  if [ "$rc" -ne 0 ] || ! echo "$out" | grep -q "ALL SELFHOST TESTS PASSED"; then
    echo "FAIL selfhost tests"; fail=1
  else
    echo "PASS selfhost tests"
  fi
fi

if [ "${V3_CHECK_51:-0}" = 1 ]; then
  section "lua5.1 suite"
  out="$(cd "$ARENA/bench/tests/lua5.1_test" && timeout 180 env LUA_PATH='./?.lua;;' LUA_INIT='package.path = "?;"..package.path' "$BIN" all.lua 2>&1)"; rc=$?
  echo "$out" | tail -4
  if [ "$rc" -ne 0 ] || ! echo "$out" | grep -q "final OK !!!"; then
    echo "NOTE lua5.1 suite failed (check baseline diff)"; fail=1
  else
    echo "PASS lua5.1 suite"
  fi
fi

if [ "${V3_CHECK_LJ2:-0}" = 1 ]; then
  section "luajit2 suite"
  out="$(cd "$ARENA/bench/tests/luajit2_test" && timeout 180 "$BIN" test.lua 2>&1)"; rc=$?
  echo "$out" | tail -4
  if [ "$rc" -ne 0 ]; then echo "NOTE luajit2 suite failed"; fail=1; else echo "PASS luajit2 suite"; fi
fi

# New v3 tests (each agent adds under test/v3); run all *.lua default and -joff.
if [ -d "$ROOT/test/v3" ]; then
  section "v3 tests (test/v3/*.lua, default + -joff)"
  for t in "$ROOT"/test/v3/*.lua; do
    [ -e "$t" ] || continue
    base="$(basename "$t")"
    for mode in "" "-joff"; do
      out="$(cd "$ROOT" && timeout 120 "$BIN" $mode "test/v3/$base" 2>&1)"; rc=$?
      if [ "$rc" -eq 0 ]; then echo "PASS $base (${mode:-default})"; else echo "FAIL $base (${mode:-default}) rc=$rc"; echo "$out" | tail -5; fail=1; fi
    done
  done
fi

if [ "${V3_CHECK_PERF:-0}" = 1 ]; then
  section "perf (serial, single-run rough numbers)"
  for b in spectral-norm n-body mandelbrot fannkuch-redux binary-trees nsieve; do
    for mode in jit joff; do
      t0=$(date +%s%N)
      if [ "$mode" = jit ]; then timeout 120 "$BIN" "$ARENA/bench/$b.lua" >/dev/null; else timeout 120 "$BIN" -joff "$ARENA/bench/$b.lua" >/dev/null; fi
      t1=$(date +%s%N); echo "$b $mode $(( (t1-t0)/1000000 ))ms"
    done
  done
fi

section "summary"
if [ "$fail" -eq 0 ]; then echo "ALL GATE CHECKS PASSED"; else echo "GATE FAILURES PRESENT"; fi
exit "$fail"
