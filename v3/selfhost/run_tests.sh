#!/bin/sh
# v3/selfhost/run_tests.sh
# Differential test runner: official host LuaJIT (default JIT and -joff)
# direct execution vs self-hosted SSA compiler/VM stages 0..3.
# All runs are strictly serial with timeouts. Guest stdout is compared
# byte-for-byte; bootstrap diagnostics go to stderr logs.

set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$HERE/../.." && pwd)
BASE="$HERE"
LUAJIT="${LUAJIT:-$ROOT/src/luajit}"
TIMEOUT="${TIMEOUT:-120}"
TMPDIR_RUN="${TMPDIR:-/tmp}/lj3_selfhost_tests.$$"

if [ ! -x "$LUAJIT" ]; then
  echo "missing luajit binary: $LUAJIT (build with make -j2 first)" >&2
  exit 2
fi

mkdir -p "$TMPDIR_RUN"
cleanup() { rm -rf "$TMPDIR_RUN"; }
trap cleanup EXIT HUP INT TERM

FILES=""
for f in "$BASE"/tests/*.lua; do
  FILES="$FILES $f"
done
if [ -z "$FILES" ]; then
  echo "no tests found under $BASE/tests" >&2
  exit 2
fi

echo "== host direct (default JIT) ==" >&2
: > "$TMPDIR_RUN/host_jit.out"
for f in $FILES; do
  timeout "$TIMEOUT" "$LUAJIT" "$f" >> "$TMPDIR_RUN/host_jit.out"
done

echo "== host direct (-joff) ==" >&2
: > "$TMPDIR_RUN/host_off.out"
for f in $FILES; do
  timeout "$TIMEOUT" "$LUAJIT" -joff "$f" >> "$TMPDIR_RUN/host_off.out"
done

if ! diff -u "$TMPDIR_RUN/host_jit.out" "$TMPDIR_RUN/host_off.out" > "$TMPDIR_RUN/host_diff.txt"; then
  echo "FAIL: host default vs host -joff differ" >&2
  cat "$TMPDIR_RUN/host_diff.txt" >&2
  exit 1
fi
cp "$TMPDIR_RUN/host_jit.out" "$TMPDIR_RUN/expected.out"
echo "PASS host direct default == host -joff ($(wc -l < "$TMPDIR_RUN/expected.out") lines)" >&2

run_stage() {
  stage="$1"
  flag="$2"
  tag="$3"
  out="$TMPDIR_RUN/${tag}.out"
  err="$TMPDIR_RUN/${tag}.err"
  : > "$out"
  : > "$err"
  if ! timeout "$TIMEOUT" "$LUAJIT" $flag "$BASE/bootstrap.lua" --stage "$stage" $FILES > "$out" 2> "$err"; then
    echo "FAIL: bootstrap stage=$stage flag='$flag' exited non-zero" >&2
    cat "$err" >&2
    exit 1
  fi
  if ! diff -u "$TMPDIR_RUN/expected.out" "$out" > "$TMPDIR_RUN/${tag}.diff"; then
    echo "FAIL: stage=$stage flag='$flag' output differs from host" >&2
    cat "$TMPDIR_RUN/${tag}.diff" >&2
    cat "$err" >&2
    exit 1
  fi
  if [ "$stage" = "2" ] && ! grep -q "fixed point ok" "$err"; then
    echo "FAIL: stage=2 did not report compiler IR fixed point" >&2
    cat "$err" >&2
    exit 1
  fi
  if [ "$stage" = "3" ] && ! grep -q "nested VM2 built" "$err"; then
    echo "FAIL: stage=3 did not report nested VM2 construction" >&2
    cat "$err" >&2
    exit 1
  fi
  echo "PASS stage=$stage flag='${flag:-default}' output matches host" >&2
  tr '\n' ' ' < "$err" | sed 's/  */ /g' >&2
  echo >&2
}

# Strictly serial: one stage/flag at a time.
run_stage 0 ""     stage0_jit
run_stage 0 "-joff" stage0_off
run_stage 1 ""     stage1_jit
run_stage 1 "-joff" stage1_off
run_stage 2 ""     stage2_jit
run_stage 2 "-joff" stage2_off
run_stage 3 ""     stage3_jit
run_stage 3 "-joff" stage3_off

echo "ALL SELFHOST TESTS PASSED" >&2
