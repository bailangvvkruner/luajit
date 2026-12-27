#!/usr/bin/env bash
# Standalone M0c external VmProgram loader tests (run with host LuaJIT present
# for build-time generator/oracle only).  Exercises deterministic program
# emission, default/alternate/custom loaded execution vs compiled-in/stock,
# --dump-ir/stats/stress/repeat, malformed/corrupt/out-of-range rejection, and
# optional ASan/UBSan/LSan loader coverage.
#
# Environment:
#   LUAJIT (host binary), SEED_BIN (default v3/seed/lj3_seed),
#   SEED_ASAN_BIN (optional), SEED_ALT_BIN (optional compiled-in alt binary),
#   SEED_GUEST, SEED_ALT_GUEST, SEED_VECTORS, SEED_ALT_VECTORS,
#   SEED_RUN_TIMEOUT (15), SEED_GEN_TIMEOUT (60).
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
cd "$ROOT"

LC_ALL=C
export LC_ALL

pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

for tool in timeout mktemp cp cmp sed grep tr wc head cat rm mkdir od; do
  command -v "$tool" >/dev/null 2>&1 || fail "missing required tool: $tool"
done

TMP_BASE="${TMPDIR:-/tmp}"
WORK="$(mktemp -d "$TMP_BASE/lj3_seed_m0c_test.XXXXXX")" || fail "mktemp failed"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT HUP INT TERM

LUAJIT="${LUAJIT:-$ROOT/src/luajit}"
BIN="${SEED_BIN:-$ROOT/v3/seed/lj3_seed}"
ASAN_BIN="${SEED_ASAN_BIN:-}"
ALT_BIN="${SEED_ALT_BIN:-}"
DEFAULT_GUEST="${SEED_GUEST:-$ROOT/v3/seed/guest.lua}"
ALT_GUEST="${SEED_ALT_GUEST:-$ROOT/v3/seed/guest_alt.lua}"
RUN_TIMEOUT="${SEED_RUN_TIMEOUT:-15}"
GEN_TIMEOUT="${SEED_GEN_TIMEOUT:-60}"
VECTORS="${SEED_VECTORS:-0 1 2 3 5 10 17 50 100 257 -1 -7 1000 0.5 3.5}"
ALT_VECTORS="${SEED_ALT_VECTORS:--3 0 1 2 5 7.25 17 50 100}"
TOOL="$ROOT/v3/seed/vmprog_test_tool.lua"

[ -x "$LUAJIT" ] || fail "host LuaJIT missing/non-executable: $LUAJIT"
[ -x "$BIN" ] || fail "standalone binary missing/non-executable: $BIN"
[ -f "$DEFAULT_GUEST" ] || fail "missing default guest: $DEFAULT_GUEST"
[ -f "$ALT_GUEST" ] || fail "missing alternate guest: $ALT_GUEST"
[ -f "$TOOL" ] || fail "missing program mutation helper: $TOOL"

run_cmd() {
  local cap="$1" out="$2"
  shift 2
  if ! timeout "$cap" "$@" >"$out" 2>"$out.err"; then
    printf 'FAIL: command failed or timed out:' >&2
    printf ' %s' "$@" >&2
    printf '\n' >&2
    sed 's/^/  out| /' "$out" >&2 2>/dev/null || true
    sed 's/^/  err| /' "$out.err" >&2 2>/dev/null || true
    return 1
  fi
  return 0
}

gen_prog() { # gen_prog <guest> <out.vmprog>
  timeout "$GEN_TIMEOUT" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
    "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$1" "$2"
}

expect_prog_reject() { # expect_prog_reject <label> <progfile> [extra args...]
  local label="$1" pf="$2"
  shift 2
  local out="$WORK/reject.out" err="$WORK/reject.err" rc=0
  set +e
  timeout "$RUN_TIMEOUT" "$BIN" --program "$pf" "$@" >"$out" 2>"$err"
  rc=$?
  set -e
  [ "$rc" -eq 2 ] || fail "loader rejection expected exit 2, got $rc: $label"
  [ ! -s "$out" ] || fail "loader rejection wrote stdout: $label"
  [ -s "$err" ] || fail "loader rejection emitted no stderr diagnostic: $label"
  grep -q '^lj3_seed: program error: ' "$err" ||
    fail "loader rejection diagnostic malformed: $label ($(head -1 "$err"))"
  if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|Segmentation|assert' "$err"; then
    fail "loader rejection crashed/asserted/sanitized: $label"
  fi
}

# ---------------------------------------------------------------------------
# 1. Deterministic program emission (binary-only, C+--prog, path-independent)
# ---------------------------------------------------------------------------
DEF_PROG="$WORK/default.vmprog"
DEF_PROG2="$WORK/default2.vmprog"
DEF_PROG3="$WORK/default3.vmprog"
run_cmd "$GEN_TIMEOUT" "$WORK/gen_def.log" \
  env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$DEFAULT_GUEST" "$DEF_PROG" ||
  fail "default program binary generation"
run_cmd "$GEN_TIMEOUT" "$WORK/gen_def2.log" \
  env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$DEFAULT_GUEST" "$WORK/default2.c" \
    --meta "$WORK/default2.meta" --prog "$DEF_PROG2" ||
  fail "default C+program generation"
cmp -s "$DEF_PROG" "$DEF_PROG2" || fail "C+--prog binary differs from binary-only output"
[ -s "$WORK/default2.c" ] || fail "C output missing with --prog"
[ -s "$WORK/default2.meta" ] || fail "meta output missing with --prog"
cp "$DEFAULT_GUEST" "$WORK/copy_guest.lua"
run_cmd "$GEN_TIMEOUT" "$WORK/gen_def3.log" \
  env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$WORK/copy_guest.lua" "$DEF_PROG3" ||
  fail "path-copy program generation"
cmp -s "$DEF_PROG" "$DEF_PROG3" || fail "program bytes depend on input path"
MAGIC_HEX="$(od -An -tx1 -N8 "$DEF_PROG" | tr -d ' \n')"
[ "$MAGIC_HEX" = "4c4a33564d000000" ] ||
  fail "program magic/header prefix wrong: $MAGIC_HEX"
if grep -Fq "$WORK" "$DEF_PROG" || grep -Fq "$DEFAULT_GUEST" "$DEF_PROG"; then
  fail "program binary embeds an input/output path"
fi
pass "program binary deterministic across runs/paths and C+--prog (magic LJ3VM, $(wc -c < "$DEF_PROG" | tr -d ' ') bytes)"

# ---------------------------------------------------------------------------
# 2. Default guest: loaded matches compiled-in and stock; dump/stats/stress/repeat
# ---------------------------------------------------------------------------
run_cmd "$RUN_TIMEOUT" "$WORK/dump_builtin.out" "$BIN" --dump-ir ||
  fail "compiled-in --dump-ir"
run_cmd "$RUN_TIMEOUT" "$WORK/dump_loaded.out" "$BIN" --dump-ir --program "$DEF_PROG" ||
  fail "loaded --dump-ir"
cmp -s "$WORK/dump_builtin.out" "$WORK/dump_loaded.out" ||
  fail "--dump-ir differs between compiled-in and loaded program"
[ ! -s "$WORK/dump_loaded.out.err" ] || fail "loaded --dump-ir wrote stderr"

for n in $VECTORS; do
  run_cmd "$RUN_TIMEOUT" "$WORK/stock.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" "$n" ||
    fail "stock reference n=$n"
  run_cmd "$RUN_TIMEOUT" "$WORK/builtin.out" "$BIN" "$n" ||
    fail "compiled-in seed n=$n"
  run_cmd "$RUN_TIMEOUT" "$WORK/loaded.out" "$BIN" --program "$DEF_PROG" "$n" ||
    fail "loaded seed n=$n"
  cmp -s "$WORK/stock.out" "$WORK/builtin.out" || fail "compiled-in mismatch n=$n"
  cmp -s "$WORK/stock.out" "$WORK/loaded.out" || fail "loaded mismatch n=$n"
  [ ! -s "$WORK/loaded.out.err" ] || fail "loaded run wrote stderr n=$n"
done
run_cmd "$RUN_TIMEOUT" "$WORK/alias_stock.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" 17 || fail "stock alias n=17"
run_cmd "$RUN_TIMEOUT" "$WORK/alias.out" "$BIN" --load-program "$DEF_PROG" 17 ||
  fail "loaded --load-program alias"
cmp -s "$WORK/alias_stock.out" "$WORK/alias.out" ||
  fail "loaded --load-program alias mismatch"
pass "default loaded program matches compiled-in and stock vectors: $VECTORS"

run_cmd "$RUN_TIMEOUT" "$WORK/stats_builtin.out" "$BIN" --gc-stats 17 ||
  fail "compiled-in stats 17"
run_cmd "$RUN_TIMEOUT" "$WORK/stats_loaded.out" \
  "$BIN" --program "$DEF_PROG" --gc-stats 17 || fail "loaded stats 17"
cmp -s "$WORK/stats_builtin.out" "$WORK/stats_loaded.out" ||
  fail "loaded stats stdout differs"
cmp -s "$WORK/stats_builtin.out.err" "$WORK/stats_loaded.out.err" ||
  fail "loaded stats stderr differs from compiled-in"
grep -q 'live_objects=0' "$WORK/stats_loaded.out.err" ||
  fail "loaded stats leaked objects"
grep -q 'live_bytes=0' "$WORK/stats_loaded.out.err" ||
  fail "loaded stats leaked bytes"
grep -q 'root_frames=0' "$WORK/stats_loaded.out.err" ||
  fail "loaded stats left root frames"

run_cmd "$RUN_TIMEOUT" "$WORK/stress_builtin.out" "$BIN" --stress --gc-stats 17 ||
  fail "compiled-in stress 17"
run_cmd "$RUN_TIMEOUT" "$WORK/stress_loaded.out" \
  "$BIN" --program "$DEF_PROG" --stress --gc-stats 17 ||
  fail "loaded stress 17"
cmp -s "$WORK/stress_builtin.out" "$WORK/stress_loaded.out" ||
  fail "loaded stress stdout differs"
cmp -s "$WORK/stress_builtin.out.err" "$WORK/stress_loaded.out.err" ||
  fail "loaded stress stderr differs"
grep -q 'live_objects=0' "$WORK/stress_loaded.out.err" ||
  fail "loaded stress leaked objects"
grep -q 'live_bytes=0' "$WORK/stress_loaded.out.err" ||
  fail "loaded stress leaked bytes"
grep -q 'root_frames=0' "$WORK/stress_loaded.out.err" ||
  fail "loaded stress left root frames"

run_cmd "$RUN_TIMEOUT" "$WORK/rep_builtin.out" "$BIN" --repeat 3 --gc-stats 33 ||
  fail "compiled-in repeat 33"
run_cmd "$RUN_TIMEOUT" "$WORK/rep_loaded.out" \
  "$BIN" --program "$DEF_PROG" --repeat 3 --gc-stats 33 ||
  fail "loaded repeat 33"
cmp -s "$WORK/rep_builtin.out" "$WORK/rep_loaded.out" ||
  fail "loaded repeat stdout differs"
cmp -s "$WORK/rep_builtin.out.err" "$WORK/rep_loaded.out.err" ||
  fail "loaded repeat stderr differs"
grep -q 'live_objects=0' "$WORK/rep_loaded.out.err" ||
  fail "loaded repeat leaked objects"
pass "loaded --dump-ir/--gc-stats/--stress/--repeat match compiled-in with live=0/roots=0"

# ---------------------------------------------------------------------------
# 3. Alternate + custom guest program files on the same generic binary
# ---------------------------------------------------------------------------
ALT_PROG="$WORK/alt.vmprog"
run_cmd "$GEN_TIMEOUT" "$WORK/gen_alt.log" \
  env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$ALT_GUEST" "$ALT_PROG" ||
  fail "alt program generation"
if cmp -s "$DEF_PROG" "$ALT_PROG"; then fail "alt program bytes identical to default"; fi
for n in $ALT_VECTORS; do
  run_cmd "$RUN_TIMEOUT" "$WORK/alt_stock.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$ALT_GUEST" "$n" || fail "alt stock n=$n"
  run_cmd "$RUN_TIMEOUT" "$WORK/alt_loaded.out" \
    "$BIN" --program "$ALT_PROG" "$n" || fail "alt loaded n=$n"
  cmp -s "$WORK/alt_stock.out" "$WORK/alt_loaded.out" ||
    fail "alt loaded mismatch n=$n"
  if [ -n "$ALT_BIN" ] && [ -x "$ALT_BIN" ]; then
    run_cmd "$RUN_TIMEOUT" "$WORK/alt_builtin.out" "$ALT_BIN" "$n" ||
      fail "alt compiled-in n=$n"
    cmp -s "$WORK/alt_builtin.out" "$WORK/alt_loaded.out" ||
      fail "alt loaded differs from compiled-in n=$n"
  fi
done
run_cmd "$RUN_TIMEOUT" "$WORK/alt_stress.out" \
  "$BIN" --program "$ALT_PROG" --stress --gc-stats 17 || fail "alt loaded stress"
run_cmd "$RUN_TIMEOUT" "$WORK/alt_stock17.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$ALT_GUEST" 17 || fail "alt stock stress 17"
cmp -s "$WORK/alt_stock17.out" "$WORK/alt_stress.out" ||
  fail "alt loaded stress mismatch"
grep -q 'live_objects=0' "$WORK/alt_stress.out.err" ||
  fail "alt loaded stress leaked objects"
if [ -n "$ALT_BIN" ] && [ -x "$ALT_BIN" ]; then
  run_cmd "$RUN_TIMEOUT" "$WORK/alt_dump_builtin.out" "$ALT_BIN" --dump-ir ||
    fail "alt compiled-in --dump-ir"
  run_cmd "$RUN_TIMEOUT" "$WORK/alt_dump_loaded.out" \
    "$BIN" --program "$ALT_PROG" --dump-ir || fail "alt loaded --dump-ir"
  cmp -s "$WORK/alt_dump_builtin.out" "$WORK/alt_dump_loaded.out" ||
    fail "alt loaded --dump-ir differs from compiled-in"
fi
pass "alternate program loaded by default binary matches stock vectors+stress live=0"

CUSTOM1="$WORK/custom_multi.lua"
cat >"$CUSTOM1" <<'GUESTEOF'
return function(n)
  if n < 0 then
    return
  end
  if n == 0 then
    return "z", true
  end
  if n == 1 then
    return nil, false, "x"
  end
  return n, n + 1
end
GUESTEOF
CUSTOM1_PROG="$WORK/custom_multi.vmprog"
run_cmd "$GEN_TIMEOUT" "$WORK/gen_c1.log" \
  env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$CUSTOM1" "$CUSTOM1_PROG" ||
  fail "custom multi program generation"
for n in -2 0 1 2 3.5; do
  run_cmd "$RUN_TIMEOUT" "$WORK/c1_stock.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$CUSTOM1" "$n" || fail "custom multi stock n=$n"
  run_cmd "$RUN_TIMEOUT" "$WORK/c1_loaded.out" \
    "$BIN" --program "$CUSTOM1_PROG" "$n" || fail "custom multi loaded n=$n"
  cmp -s "$WORK/c1_stock.out" "$WORK/c1_loaded.out" ||
    fail "custom multi loaded mismatch n=$n"
done
run_cmd "$RUN_TIMEOUT" "$WORK/c1_stress.out" \
  "$BIN" --program "$CUSTOM1_PROG" --stress --gc-stats 1 ||
  fail "custom multi loaded stress"
grep -q 'vm_max_return_values=3' "$WORK/c1_stress.out.err" ||
  fail "custom multi loaded stress missing 3-return"
grep -q 'live_objects=0' "$WORK/c1_stress.out.err" ||
  fail "custom multi loaded stress leaked objects"

CUSTOM2="$WORK/custom_closure.lua"
cat >"$CUSTOM2" <<'GUESTEOF'
return function(n)
  local count = 0
  local bias = 2
  local function bump(x)
    count = count + 1
    return x + bias + count
  end
  local function outer(k)
    local function inner(y)
      local r = bump(y + k)
      return r
    end
    local r = inner(k)
    return r
  end
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + outer(i)
    i = i + 1
  end
  return acc
end
GUESTEOF
CUSTOM2_PROG="$WORK/custom_closure.vmprog"
run_cmd "$GEN_TIMEOUT" "$WORK/gen_c2.log" \
  env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$CUSTOM2" "$CUSTOM2_PROG" ||
  fail "custom closure program generation"
for n in -1 0 1 2 5 17; do
  run_cmd "$RUN_TIMEOUT" "$WORK/c2_stock.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$CUSTOM2" "$n" || fail "custom closure stock n=$n"
  run_cmd "$RUN_TIMEOUT" "$WORK/c2_loaded.out" \
    "$BIN" --program "$CUSTOM2_PROG" "$n" || fail "custom closure loaded n=$n"
  cmp -s "$WORK/c2_stock.out" "$WORK/c2_loaded.out" ||
    fail "custom closure loaded mismatch n=$n"
done
run_cmd "$RUN_TIMEOUT" "$WORK/c2_stress.out" \
  "$BIN" --program "$CUSTOM2_PROG" --stress --gc-stats 17 ||
  fail "custom closure loaded stress"
grep -q 'live_objects=0' "$WORK/c2_stress.out.err" ||
  fail "custom closure loaded stress leaked objects"
pass "custom multi-return and closure program files match stock vectors+stress live=0"

# ---------------------------------------------------------------------------
# 4. Malformed/truncated/corrupt/unknown/out-of-range rejection (exit 2)
# ---------------------------------------------------------------------------
REJECT_CASES="empty short_header truncated_header truncated_payload trailing_byte bad_magic bad_format_version bad_program_version bad_header_size bad_flags bad_total_size bad_checksum bad_section_count bad_reserved_header bad_reserved_section bad_section_offset bad_section_length bad_section_count_field bad_entry_proto bad_max_phis bad_const_kind bad_string_slice bad_entry_nupvals bad_proto_const_off bad_block_term bad_instr_op bad_instr_value bad_instr_unsupported bad_phiarg_val bad_phiarg_pred bad_term_op bad_term_target bad_closure_child bad_closure_src_kind"
BAD_PROG="$WORK/bad.vmprog"
for c in $REJECT_CASES; do
  timeout "$GEN_TIMEOUT" "$LUAJIT" "$TOOL" mutate "$DEF_PROG" "$BAD_PROG" "$c" ||
    fail "test tool mutation $c"
  expect_prog_reject "$c" "$BAD_PROG" 17
done
# Also reject malformed program under --dump-ir before emitting anything.
timeout "$GEN_TIMEOUT" "$LUAJIT" "$TOOL" mutate "$DEF_PROG" "$BAD_PROG" bad_checksum ||
  fail "test tool mutation dump-ir"
expect_prog_reject "bad_checksum dump-ir" "$BAD_PROG" --dump-ir
# Missing/unreadable file and missing --program argument.
if timeout "$RUN_TIMEOUT" "$BIN" --program "$WORK/does-not-exist.vmprog" 17 \
     >"$WORK/missing.out" 2>"$WORK/missing.err"; then
  fail "loader accepted missing program file"
fi
[ ! -s "$WORK/missing.out" ] || fail "missing program file wrote stdout"
grep -q '^lj3_seed: program error: ' "$WORK/missing.err" ||
  fail "missing program file diagnostic malformed"
if timeout "$RUN_TIMEOUT" "$BIN" --program >"$WORK/noarg.out" 2>"$WORK/noarg.err"; then
  fail "CLI accepted --program without path"
fi
[ ! -s "$WORK/noarg.out" ] || fail "--program missing path wrote stdout"
[ -s "$WORK/noarg.err" ] || fail "--program missing path emitted no diagnostic"
pass "malformed/truncated/corrupt/unknown-version/out-of-range program files rejected cleanly (exit 2, no stdout/crash)"

# ---------------------------------------------------------------------------
# 5. Clean-env isolated loaded run
# ---------------------------------------------------------------------------
mkdir -p "$WORK/iso"
cp "$BIN" "$WORK/iso/seed"
cp "$DEF_PROG" "$WORK/iso/default.vmprog"
run_cmd "$RUN_TIMEOUT" "$WORK/iso_stock.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" 17 || fail "isolated stock n=17"
if ! (cd "$WORK/iso" && timeout "$RUN_TIMEOUT" env -i \
        PATH=/nonexistent HOME="$WORK/iso" TMPDIR="$WORK/iso" \
        LD_LIBRARY_PATH= ./seed --program default.vmprog 17 \
        >"$WORK/iso.out" 2>"$WORK/iso.err"); then
  sed 's/^/  err| /' "$WORK/iso.err" >&2 2>/dev/null || true
  fail "isolated loaded program run failed"
fi
cmp -s "$WORK/iso_stock.out" "$WORK/iso.out" ||
  fail "isolated loaded program output mismatch"
[ ! -s "$WORK/iso.err" ] || fail "isolated loaded program wrote stderr"
pass "isolated clean-env --program run from temp dir matches stock"

# ---------------------------------------------------------------------------
# 6. Optional ASan/UBSan/LSan loaded execution + malformed rejection
# ---------------------------------------------------------------------------
if [ -n "$ASAN_BIN" ] && [ -x "$ASAN_BIN" ]; then
  SAN_ENV="ASAN_OPTIONS=detect_leaks=1:abort_on_error=1:detect_stack_use_after_return=1 UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1"
  for an in 0 17 50; do
    run_cmd "$RUN_TIMEOUT" "$WORK/asan_stock.out" "$LUAJIT" -joff \
      "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" "$an" ||
      fail "stock asan loaded n=$an"
    if ! env $SAN_ENV timeout "$RUN_TIMEOUT" "$ASAN_BIN" \
         --program "$DEF_PROG" "$an" >"$WORK/asan.out" 2>"$WORK/asan.err"; then
      sed 's/^/  err| /' "$WORK/asan.err" >&2 2>/dev/null || true
      fail "ASan loaded vector failed n=$an"
    fi
    cmp -s "$WORK/asan_stock.out" "$WORK/asan.out" ||
      fail "ASan loaded vector mismatch n=$an"
    if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$WORK/asan.err"; then
      sed 's/^/  err| /' "$WORK/asan.err" >&2 2>/dev/null || true
      fail "ASan loaded vector sanitizer diagnostic n=$an"
    fi
  done
  run_cmd "$RUN_TIMEOUT" "$WORK/asan_stock_s.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" 17 ||
    fail "stock asan loaded stress n=17"
  if ! env $SAN_ENV timeout "$RUN_TIMEOUT" "$ASAN_BIN" \
       --program "$DEF_PROG" --stress --gc-stats 17 \
       >"$WORK/asan_stress.out" 2>"$WORK/asan_stress.err"; then
    sed 's/^/  err| /' "$WORK/asan_stress.err" >&2 2>/dev/null || true
    fail "ASan loaded stress failed"
  fi
  cmp -s "$WORK/asan_stock_s.out" "$WORK/asan_stress.out" ||
    fail "ASan loaded stress mismatch"
  grep -q 'live_objects=0' "$WORK/asan_stress.err" ||
    fail "ASan loaded stress leaked objects"
  if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$WORK/asan_stress.err"; then
    fail "ASan loaded stress sanitizer diagnostic"
  fi
  for c in bad_checksum bad_instr_value truncated_payload bad_string_slice; do
    timeout "$GEN_TIMEOUT" "$LUAJIT" "$TOOL" mutate "$DEF_PROG" "$BAD_PROG" "$c" ||
      fail "asan mutation $c"
    set +e
    env $SAN_ENV timeout "$RUN_TIMEOUT" "$ASAN_BIN" --program "$BAD_PROG" 17 \
      >"$WORK/asan_rej.out" 2>"$WORK/asan_rej.err"
    rc=$?
    set -e
    [ "$rc" -eq 2 ] || fail "ASan malformed rejection expected rc2 got $rc: $c"
    [ ! -s "$WORK/asan_rej.out" ] || fail "ASan malformed rejection wrote stdout: $c"
    grep -q '^lj3_seed: program error: ' "$WORK/asan_rej.err" ||
      fail "ASan malformed rejection diagnostic missing: $c"
    if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|Segmentation' "$WORK/asan_rej.err"; then
      sed 's/^/  err| /' "$WORK/asan_rej.err" >&2 2>/dev/null || true
      fail "ASan malformed rejection sanitizer diagnostic: $c"
    fi
  done
  pass "ASan/UBSan/LSan loaded vectors+stress and malformed rejection clean"
fi

pass "all seed M0c loader tests passed"
