#!/bin/sh
# v3/selfhost/run_tests.sh
# Differential test runner: official host LuaJIT (default JIT and -joff)
# direct execution vs self-hosted SSA compiler/VM stages 0..3, plus
# host-only verifier/compiler negative tests and bootstrap error handling.
# All runs are strictly serial with timeouts. Guest stdout is compared
# byte-for-byte; bootstrap diagnostics go to stderr logs.

set -eu
umask 077

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$HERE/../.." && pwd)
BASE="$HERE"

if [ -n "${LUAJIT+x}" ]; then
  :
else
  LUAJIT="$ROOT/src/luajit"
  if [ ! -x "$LUAJIT" ]; then
    for cand in "$ROOT/../base/src/luajit" "$ROOT/../integ/src/luajit"; do
      if [ -x "$cand" ]; then
        LUAJIT="$cand"
        break
      fi
    done
  fi
fi
TIMEOUT="${TIMEOUT:-300}"

if [ ! -x "$LUAJIT" ]; then
  echo "missing luajit binary: $LUAJIT (build with make -j2 first)" >&2
  exit 2
fi

TMP_ROOT="${TMPDIR:-/tmp}"
if command -v mktemp >/dev/null 2>&1; then
  TMPDIR_RUN=$(mktemp -d "$TMP_ROOT/lj3_selfhost_tests.XXXXXX") || {
    echo "cannot create temporary directory under $TMP_ROOT" >&2
    exit 2
  }
else
  TMPDIR_RUN="$TMP_ROOT/lj3_selfhost_tests.$$"
  if ! mkdir "$TMPDIR_RUN"; then
    echo "cannot create temporary directory $TMPDIR_RUN" >&2
    exit 2
  fi
fi

cleanup() {
  if [ -n "${TMPDIR_RUN:-}" ] && [ -d "$TMPDIR_RUN" ]; then
    rm -rf -- "$TMPDIR_RUN" || true
  fi
}
trap cleanup EXIT
trap 'cleanup; exit 129' HUP
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

# Separate guest differential tests from host-side harness tests.
GUEST_FILES="$TMPDIR_RUN/guest_files"
: > "$GUEST_FILES"
GUEST_COUNT=0
HOST_TESTS="$TMPDIR_RUN/host_tests"
: > "$HOST_TESTS"
for f in "$BASE"/tests/*.lua; do
  [ -f "$f" ] || continue
  case "${f##*/}" in
    14_*|15_*|17_*)
      # Host-only harness tests: verifier/compiler negative, IR codec,
      # fixed-point mutation checks. Never compiled as guest tests.
      printf '%s\n' "$f" >> "$HOST_TESTS"
      ;;
    *)
      # Guest differential corpus includes 16_v3_syntax, 18_phi_semantics,
      # and 19_stack_tco (TCO + host reentry budget).
      printf '%s\n' "$f" >> "$GUEST_FILES"
      GUEST_COUNT=$((GUEST_COUNT + 1))
      ;;
  esac
done
if [ "$GUEST_COUNT" -eq 0 ]; then
  echo "no guest tests found under $BASE/tests" >&2
  exit 2
fi

run_host_file() {
  runner="$1"
  shift
  out="$1"
  shift
  f="$1"
  if ! timeout "$TIMEOUT" "$runner" "$@" "$f" >> "$out"; then
    echo "FAIL: host runner failed/timed out for $f" >&2
    return 1
  fi
  return 0
}

echo "== host direct (default JIT) ==" >&2
: > "$TMPDIR_RUN/host_jit.out"
while IFS= read -r f; do
  run_host_file "$LUAJIT" "$TMPDIR_RUN/host_jit.out" "$f" || exit 1
done < "$GUEST_FILES"

echo "== host direct (-joff) ==" >&2
: > "$TMPDIR_RUN/host_off.out"
while IFS= read -r f; do
  run_host_file "$LUAJIT" "$TMPDIR_RUN/host_off.out" "-joff" "$f" || exit 1
done < "$GUEST_FILES"

if ! diff -u "$TMPDIR_RUN/host_jit.out" "$TMPDIR_RUN/host_off.out" > "$TMPDIR_RUN/host_diff.txt"; then
  echo "FAIL: host default vs host -joff differ" >&2
  cat "$TMPDIR_RUN/host_diff.txt" >&2
  exit 1
fi
cp "$TMPDIR_RUN/host_jit.out" "$TMPDIR_RUN/expected.out"
echo "PASS host direct default == host -joff ($(wc -l < "$TMPDIR_RUN/expected.out") lines, $GUEST_COUNT tests)" >&2

# Host-only harness tests (verifier bad IR, compiler negative diagnostics).
while IFS= read -r f; do
  tag="${f##*/}"
  jit_out="$TMPDIR_RUN/${tag}.jit.out"
  off_out="$TMPDIR_RUN/${tag}.off.out"
  jit_err="$TMPDIR_RUN/${tag}.jit.err"
  off_err="$TMPDIR_RUN/${tag}.off.err"
  if ! timeout "$TIMEOUT" "$LUAJIT" "$f" > "$jit_out" 2> "$jit_err"; then
    echo "FAIL: host-only test $tag failed under default JIT" >&2
    cat "$jit_err" >&2
    exit 1
  fi
  if ! timeout "$TIMEOUT" "$LUAJIT" -joff "$f" > "$off_out" 2> "$off_err"; then
    echo "FAIL: host-only test $tag failed under -joff" >&2
    cat "$off_err" >&2
    exit 1
  fi
  if ! diff -u "$off_out" "$jit_out" > "$TMPDIR_RUN/${tag}.diff"; then
    echo "FAIL: host-only test $tag differs default vs -joff" >&2
    cat "$TMPDIR_RUN/${tag}.diff" >&2
    exit 1
  fi
  echo "PASS host-only $tag (default == -joff)" >&2
done < "$HOST_TESTS"

run_stage() {
  stage="$1"
  flag="$2"
  tag="$3"
  selfcheck="$4"
  out="$TMPDIR_RUN/${tag}.out"
  err="$TMPDIR_RUN/${tag}.err"
  : > "$out"
  : > "$err"
  set -- "$BASE/bootstrap.lua" --stage "$stage"
  if [ "$selfcheck" = "1" ]; then
    set -- "$@" --selfcheck
  fi
  while IFS= read -r f; do
    set -- "$@" --run "$f"
  done < "$GUEST_FILES"
  if [ -n "$flag" ]; then
    if ! timeout "$TIMEOUT" "$LUAJIT" "$flag" "$@" > "$out" 2> "$err"; then
      echo "FAIL: bootstrap stage=$stage flag='$flag' exited non-zero" >&2
      cat "$err" >&2
      exit 1
    fi
  else
    if ! timeout "$TIMEOUT" "$LUAJIT" "$@" > "$out" 2> "$err"; then
      echo "FAIL: bootstrap stage=$stage exited non-zero" >&2
      cat "$err" >&2
      exit 1
    fi
  fi
  if ! diff -u "$TMPDIR_RUN/expected.out" "$out" > "$TMPDIR_RUN/${tag}.diff"; then
    echo "FAIL: stage=$stage flag='$flag' output differs from host" >&2
    cat "$TMPDIR_RUN/${tag}.diff" >&2
    cat "$err" >&2
    exit 1
  fi
  if [ "$stage" = "1" ] || [ "$stage" = "2" ]; then
    if ! grep -q "opcode map O1==O0 ok" "$err"; then
      echo "FAIL: stage=$stage did not report guest O1==O0 opcode map check" >&2
      cat "$err" >&2
      exit 1
    fi
  fi
  if [ "$stage" = "2" ] && ! grep -q "fixed point ok" "$err"; then
    echo "FAIL: stage=2 did not report compiler IR fixed point" >&2
    cat "$err" >&2
    exit 1
  fi
  if [ "$stage" = "2" ] && [ "$selfcheck" = "1" ] &&
     ! grep -q "selfcheck: C0==C1p==C2p fixed point ok" "$err"; then
    echo "FAIL: stage=2 --selfcheck did not report C0==C1p==C2p check" >&2
    cat "$err" >&2
    exit 1
  fi
  if [ "$stage" = "2" ] || [ "$stage" = "3" ]; then
    if ! grep -q "all-module fixed point ok" "$err"; then
      echo "FAIL: stage=$stage did not report all-module fixed point" >&2
      cat "$err" >&2
      exit 1
    fi
    for mod in opcodes.lua ir.lua lib.lua vm.lua compiler.lua; do
      if ! grep -q "fixedpoint $mod ok" "$err"; then
        echo "FAIL: stage=$stage missing per-module fixedpoint status for $mod" >&2
        cat "$err" >&2
        exit 1
      fi
    done
    if ! grep -q "opcode map O1==O0 ok" "$err"; then
      echo "FAIL: stage=$stage missing guest O1/names opcode map check" >&2
      cat "$err" >&2
      exit 1
    fi
  fi
  if [ "$stage" = "3" ]; then
    if ! grep -q "nested VM2 built" "$err"; then
      echo "FAIL: stage=3 did not report nested VM2 construction" >&2
      cat "$err" >&2
      exit 1
    fi
    if ! grep -q "C2-compiled lib.lua+vm.lua IR" "$err"; then
      echo "FAIL: stage=3 did not report C2-compiled nested VM inputs" >&2
      cat "$err" >&2
      exit 1
    fi
    if ! grep -q "guest C2/VM0 ir_codec smoke ok" "$err"; then
      echo "FAIL: stage=3 did not report guest C2/VM0 codec smoke" >&2
      cat "$err" >&2
      exit 1
    fi
    if ! grep -q "compiler=C2+nestedVM" "$err"; then
      echo "FAIL: stage=3 did not report C2+nestedVM compiler kind" >&2
      cat "$err" >&2
      exit 1
    fi
    if grep -q "compiler0" "$err"; then
      echo "FAIL: stage=3 log mentions host compiler0 path" >&2
      cat "$err" >&2
      exit 1
    fi
    if [ "$selfcheck" = "1" ] &&
       ! grep -q "selfcheck: C0==C1p==C2p fixed point ok" "$err"; then
      echo "FAIL: stage=3 --selfcheck did not report C0==C1p==C2p check" >&2
      cat "$err" >&2
      exit 1
    fi
  fi
  echo "PASS stage=$stage flag='${flag:-default}' output matches host" >&2
  tr '\n' ' ' < "$err" | sed 's/  */ /g' >&2
  echo >&2
}

# Strictly serial: one stage/flag at a time. Stage 2 exercises --selfcheck.
run_stage 0 ""     stage0_jit 0
run_stage 0 "-joff" stage0_off 0
run_stage 1 ""     stage1_jit 0
run_stage 1 "-joff" stage1_off 0
run_stage 2 ""     stage2_jit 1
run_stage 2 "-joff" stage2_off 1
run_stage 3 ""     stage3_jit 1
run_stage 3 "-joff" stage3_off 1

# Negative compiler cases must fail cleanly (non-zero, stderr diagnostic,
# no guest stdout, no host compiler path/stack traceback leakage).
NEG_VARARG="$TMPDIR_RUN/neg_vararg.lua"
cat > "$NEG_VARARG" <<'LUA'
local function f()
  return ...
end
LUA
NEG_TRAIL="$TMPDIR_RUN/neg_trailing.lua"
cat > "$NEG_TRAIL" <<'LUA'
return 1 print(2)
LUA
NEG_BREAK="$TMPDIR_RUN/neg_break.lua"
cat > "$NEG_BREAK" <<'LUA'
break
LUA

expect_compile_fail() {
  stage="$1"
  flag="$2"
  tag="$3"
  file="$4"
  needle="$5"
  out="$TMPDIR_RUN/${tag}.out"
  err="$TMPDIR_RUN/${tag}.err"
  : > "$out"
  : > "$err"
  set -- "$BASE/bootstrap.lua" --stage "$stage" --quiet --run "$file"
  if [ -n "$flag" ]; then
    if timeout "$TIMEOUT" "$LUAJIT" "$flag" "$@" > "$out" 2> "$err"; then
      echo "FAIL: expected compile failure stage=$stage $tag" >&2
      cat "$err" >&2
      exit 1
    fi
  else
    if timeout "$TIMEOUT" "$LUAJIT" "$@" > "$out" 2> "$err"; then
      echo "FAIL: expected compile failure stage=$stage $tag" >&2
      cat "$err" >&2
      exit 1
    fi
  fi
  if [ -s "$out" ]; then
    echo "FAIL: failed compile produced guest stdout for $tag" >&2
    cat "$out" >&2
    exit 1
  fi
  if ! grep -Fq "$needle" "$err"; then
    echo "FAIL: $tag missing diagnostic '$needle'" >&2
    cat "$err" >&2
    exit 1
  fi
  if grep -q "stack traceback" "$err"; then
    echo "FAIL: $tag leaked host stack traceback" >&2
    cat "$err" >&2
    exit 1
  fi
  if grep -q "v3/selfhost/compiler.lua" "$err" || grep -q "compiler.lua:" "$err"; then
    echo "FAIL: $tag leaked compiler source path" >&2
    cat "$err" >&2
    exit 1
  fi
  echo "PASS negative $tag stage=$stage flag='${flag:-default}'" >&2
}

expect_compile_fail 0 ""     neg_stage0_vararg_jit "$NEG_VARARG" ":2: cannot use '...' outside a vararg function"
expect_compile_fail 0 "-joff" neg_stage0_vararg_off "$NEG_VARARG" ":2: cannot use '...' outside a vararg function"
expect_compile_fail 0 ""     neg_stage0_trail "$NEG_TRAIL" ":1: '<eof>' expected near 'print'"
expect_compile_fail 0 ""     neg_stage0_break "$NEG_BREAK" ":1: no loop to break"
expect_compile_fail 1 ""     neg_stage1_vararg_jit "$NEG_VARARG" ":2: cannot use '...' outside a vararg function"
expect_compile_fail 1 "-joff" neg_stage1_vararg_off "$NEG_VARARG" ":2: cannot use '...' outside a vararg function"
expect_compile_fail 1 ""     neg_stage1_trail "$NEG_TRAIL" ":1: '<eof>' expected near 'print'"
expect_compile_fail 2 ""     neg_stage2_vararg_jit "$NEG_VARARG" ":2: cannot use '...' outside a vararg function"
expect_compile_fail 2 "-joff" neg_stage2_trail_off "$NEG_TRAIL" ":1: '<eof>' expected near 'print'"
expect_compile_fail 3 ""     neg_stage3_vararg_jit "$NEG_VARARG" ":2: cannot use '...' outside a vararg function"
expect_compile_fail 3 "-joff" neg_stage3_vararg_off "$NEG_VARARG" ":2: cannot use '...' outside a vararg function"

# Bootstrap argument/error-path validation.
expect_bootstrap_error() {
  tag="$1"
  shift
  out="$TMPDIR_RUN/${tag}.out"
  err="$TMPDIR_RUN/${tag}.err"
  : > "$out"
  : > "$err"
  if timeout "$TIMEOUT" "$@" > "$out" 2> "$err"; then
    echo "FAIL: bootstrap argument test '$tag' unexpectedly succeeded" >&2
    exit 1
  fi
  if [ -s "$out" ]; then
    echo "FAIL: bootstrap argument test '$tag' wrote stdout" >&2
    cat "$out" >&2
    exit 1
  fi
  if [ ! -s "$err" ]; then
    echo "FAIL: bootstrap argument test '$tag' wrote no diagnostic" >&2
    exit 1
  fi
  echo "PASS bootstrap error $tag" >&2
}

expect_bootstrap_error missing_stage "$LUAJIT" "$BASE/bootstrap.lua" --stage
expect_bootstrap_error bad_stage_hi "$LUAJIT" "$BASE/bootstrap.lua" --stage 9
expect_bootstrap_error bad_stage_str "$LUAJIT" "$BASE/bootstrap.lua" --stage abc
expect_bootstrap_error missing_base "$LUAJIT" "$BASE/bootstrap.lua" --base
expect_bootstrap_error missing_run "$LUAJIT" "$BASE/bootstrap.lua" --run
expect_bootstrap_error missing_dump "$LUAJIT" "$BASE/bootstrap.lua" --dump
expect_bootstrap_error unknown_flag "$LUAJIT" "$BASE/bootstrap.lua" --bogus
expect_bootstrap_error selfcheck_stage0 "$LUAJIT" "$BASE/bootstrap.lua" --selfcheck --stage 0
expect_bootstrap_error missing_file "$LUAJIT" "$BASE/bootstrap.lua" --stage 0 --quiet --run "$TMPDIR_RUN/no_such_file.lua"

# Fixed-point negative/injection self-test: deliberate module-source and
# instruction-line mutations must be detected by the fixed-point comparison.
run_fixedpoint_selftest() {
  flag="$1"
  tag="$2"
  out="$TMPDIR_RUN/${tag}.out"
  err="$TMPDIR_RUN/${tag}.err"
  : > "$out"
  : > "$err"
  if [ -n "$flag" ]; then
    if ! timeout "$TIMEOUT" "$LUAJIT" "$flag" "$BASE/bootstrap.lua" \
         --fixedpoint-selftest --quiet > "$out" 2> "$err"; then
      echo "FAIL: fixedpoint selftest $tag exited non-zero" >&2
      cat "$err" >&2
      exit 1
    fi
  else
    if ! timeout "$TIMEOUT" "$LUAJIT" "$BASE/bootstrap.lua" \
         --fixedpoint-selftest --quiet > "$out" 2> "$err"; then
      echo "FAIL: fixedpoint selftest $tag exited non-zero" >&2
      cat "$err" >&2
      exit 1
    fi
  fi
  if [ -s "$out" ]; then
    echo "FAIL: fixedpoint selftest $tag wrote stdout" >&2
    cat "$out" >&2
    exit 1
  fi
  if ! grep -q "fixedpoint negative module mutation detected ok" "$err" ||
     ! grep -q "fixedpoint negative line mutation detected ok" "$err" ||
     ! grep -q "fixedpoint negative selftest ok" "$err"; then
    echo "FAIL: fixedpoint selftest $tag missing detection diagnostics" >&2
    cat "$err" >&2
    exit 1
  fi
  echo "PASS fixedpoint negative selftest $tag (module+line mutation rejected)" >&2
}
run_fixedpoint_selftest "" selftest_jit
run_fixedpoint_selftest "-joff" selftest_off

# Standalone --selfcheck default stage (fixed point + opmap checks).
if ! timeout "$TIMEOUT" "$LUAJIT" "$BASE/bootstrap.lua" --selfcheck --quiet \
     > "$TMPDIR_RUN/selfcheck.out" 2> "$TMPDIR_RUN/selfcheck.err"; then
  echo "FAIL: standalone --selfcheck exited non-zero" >&2
  cat "$TMPDIR_RUN/selfcheck.err" >&2
  exit 1
fi
if [ -s "$TMPDIR_RUN/selfcheck.out" ]; then
  echo "FAIL: standalone --selfcheck wrote stdout" >&2
  cat "$TMPDIR_RUN/selfcheck.out" >&2
  exit 1
fi
echo "PASS standalone --selfcheck (quiet)" >&2

echo "ALL SELFHOST TESTS PASSED" >&2
