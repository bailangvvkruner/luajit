#!/usr/bin/env bash
# Differential + standalone validation for the selfhost seed M0a slice.
#
# Prerequisite: host repo LuaJIT built (default src/luajit).  It is used only
# at build time as the SSA generator driver and as the stock `-joff` oracle;
# the final seed ELF is built by the system C compiler and linked without
# LuaJIT/liblua.  All commands are wrapped in timeouts.
#
# Environment:
#   LUAJIT (host binary), SEED_BIN, SEED_ASAN_BIN
#   SEED_VECTORS (default list below), SEED_CHECK_ASAN=1 to build/run ASan+UBSan
#   SEED_RUN_TIMEOUT (default 15), SEED_BUILD_TIMEOUT (120), SEED_GEN_TIMEOUT (60)
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
cd "$ROOT"

LC_ALL=C
export LC_ALL

pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

for tool in timeout mktemp cmp sed grep tr wc file ldd readelf nm sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || fail "missing required tool: $tool"
done

TMP_BASE="${TMPDIR:-/tmp}"
WORK="$(mktemp -d "$TMP_BASE/lj3_seed_check.XXXXXX")" || fail "mktemp failed"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT HUP INT TERM

LUAJIT="${LUAJIT:-$ROOT/src/luajit}"
BIN="${SEED_BIN:-$ROOT/v3/seed/lj3_seed}"
ASAN_BIN="${SEED_ASAN_BIN:-$ROOT/v3/seed/lj3_seed_asan}"
RUN_TIMEOUT="${SEED_RUN_TIMEOUT:-15}"
BUILD_TIMEOUT="${SEED_BUILD_TIMEOUT:-120}"
GEN_TIMEOUT="${SEED_GEN_TIMEOUT:-60}"
VECTORS="${SEED_VECTORS:-0 1 2 3 5 10 17 50 100 257 -1 -7 1000 0.5 3.5}"

[ -x "$LUAJIT" ] || fail "host LuaJIT prerequisite missing/non-executable: $LUAJIT (build it first, e.g. make -j8)"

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

# ---------------------------------------------------------------------------
# 1. Generator determinism, subset rejection, no stale output on failure
# ---------------------------------------------------------------------------
GEN1="$WORK/gen1.c"
GEN2="$WORK/gen2.c"
run_cmd "$GEN_TIMEOUT" "$WORK/gen1.log" "$LUAJIT" \
  "$ROOT/v3/seed/ssa2c.lua" "$ROOT/v3/seed/guest.lua" "$GEN1" || fail "generator run 1"
run_cmd "$GEN_TIMEOUT" "$WORK/gen2.log" "$LUAJIT" \
  "$ROOT/v3/seed/ssa2c.lua" "$ROOT/v3/seed/guest.lua" "$GEN2" || fail "generator run 2"
[ -s "$GEN1" ] || fail "generator produced empty output"
cmp -s "$GEN1" "$GEN2" || fail "generator output is not byte-deterministic"
grep -q 'k_table_set' "$GEN1" || fail "generated C does not reference table stores"
grep -q 'k_table_get' "$GEN1" || fail "generated C does not reference table reads"
grep -q 'k_concat' "$GEN1" || fail "generated C does not reference string concat"
grep -q 'goto B' "$GEN1" || fail "generated C has no CFG dispatch"
pass "generator deterministic ($(wc -c < "$GEN1" | tr -d ' ') bytes, guest ops present)"

printf 'return function(n) return (' >"$WORK/bad_syntax.lua"
printf 'return function(n) local s=0 for i=1,n do s=s+i end return s end\n' >"$WORK/bad_subset.lua"

expect_gen_reject() {
  local label="$1" src="$2"
  local out="$WORK/rejected.c"
  printf 'sentinel\n' >"$out"
  if timeout "$GEN_TIMEOUT" "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" \
       "$src" "$out" >"$WORK/gen_rej.out" 2>"$WORK/gen_rej.err"; then
    fail "generator accepted invalid input: $label"
  fi
  [ ! -e "$out" ] || fail "generator left stale output on failure: $label"
  [ -s "$WORK/gen_rej.err" ] || fail "generator emitted no diagnostic: $label"
  grep -q '^ssa2c:' "$WORK/gen_rej.err" || fail "generator diagnostic malformed: $label"
  if grep -q 'stack traceback' "$WORK/gen_rej.err"; then
    fail "generator leaked a Lua traceback: $label"
  fi
}

expect_gen_reject "syntax error" "$WORK/bad_syntax.lua"
expect_gen_reject "unsupported IR opcode (numeric for)" "$WORK/bad_subset.lua"
expect_gen_reject "missing source" "$WORK/does_not_exist.lua"
pass "generator rejects malformed/unsupported input cleanly without stale output"

# ---------------------------------------------------------------------------
# 2. Standalone build + deterministic rebuild + linkage/clean-env audit
# ---------------------------------------------------------------------------
rm -f "$BIN" "$ROOT/v3/seed/generated_seed.c"
run_cmd "$BUILD_TIMEOUT" "$WORK/build.log" env \
  SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_BIN="$BIN" \
  "$ROOT/v3/scripts/seed_build.sh" || fail "standalone seed build"
[ -x "$BIN" ] || fail "standalone binary not produced: $BIN"
cmp -s "$GEN1" "$ROOT/v3/seed/generated_seed.c" || fail "build script generated C differs from direct generator output"
pass "standalone build (host generator -> deterministic C -> system C compiler, no LuaJIT link)"

cp "$BIN" "$WORK/bin1"
run_cmd "$BUILD_TIMEOUT" "$WORK/rebuild.log" env \
  SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_BIN="$BIN" \
  "$ROOT/v3/scripts/seed_build.sh" || fail "standalone rebuild"
cmp -s "$WORK/bin1" "$BIN" || fail "standalone binary is not byte-deterministic across clean rebuilds"
BIN_SHA="$(sha256sum "$BIN" | awk '{print $1}')"
BIN_SIZE="$(wc -c < "$BIN" | tr -d ' ')"
pass "deterministic rebuild: sha256=$BIN_SHA size=$BIN_SIZE bytes"

file_out="$(file "$BIN" 2>&1 || true)"
case "$file_out" in
  *ELF*) ;;
  *) fail "binary is not ELF: $file_out" ;;
esac
pass "file: $file_out"

ldd_out="$(ldd "$BIN" 2>&1 || true)"
if printf '%s\n' "$ldd_out" | grep -Eqi 'luajit|liblua|libdl'; then
  fail "ldd mentions forbidden Lua/LuaJIT/libdl: $ldd_out"
fi
printf '%s\n' "$ldd_out" | grep -q 'libc\.so\.6' || fail "ldd output missing libc.so.6: $ldd_out"
if printf '%s\n' "$ldd_out" | grep -E '=>' | grep -Ev 'libc\.so\.6|ld-linux|linux-vdso|libm\.so\.6|libgcc_s'; then
  fail "unexpected shared library dependency: $ldd_out"
fi
pass "ldd: libc-only runtime, no libluajit/liblua"

readelf_d="$(readelf -d "$BIN" 2>&1 || true)"
if printf '%s\n' "$readelf_d" | grep -Eq 'RPATH|RUNPATH'; then
  fail "binary has unexpected RPATH/RUNPATH"
fi
if printf '%s\n' "$readelf_d" | grep 'NEEDED' | grep -Eqi 'lua|luajit|libdl'; then
  fail "readelf -d NEEDED mentions Lua/LuaJIT/libdl"
fi
needed_lines="$(printf '%s\n' "$readelf_d" | grep 'NEEDED' || true)"
[ -n "$needed_lines" ] || fail "readelf -d has no NEEDED entries"
while IFS= read -r line; do
  [ -z "$line" ] && continue
  lib="$(printf '%s\n' "$line" | sed -n 's/.*Shared library: \[\(.*\)\].*/\1/p')"
  case "$lib" in
    libc.so.6|libm.so.6|libgcc_s.so.1) ;;
    *) fail "unexpected NEEDED library: $lib" ;;
  esac
done <<< "$needed_lines"
pass "readelf -d: no forbidden NEEDED, no RPATH/RUNPATH"

SYM_PAT='(^|[^A-Za-z0-9_])(luaL?_[A-Za-z0-9_]*|luaJIT_[A-Za-z0-9_]*|lj_vm_[A-Za-z0-9_]*|lj_parse_[A-Za-z0-9_]*|lj_dispatch_[A-Za-z0-9_]*|lj_str_[A-Za-z0-9_]*|lj_gc_[A-Za-z0-9_]*|lj_tab_[A-Za-z0-9_]*|lj_state_[A-Za-z0-9_]*|lj_bc_[A-Za-z0-9_]*|lj_meta_[A-Za-z0-9_]*|lj_func_[A-Za-z0-9_]*|libluajit)'
sym_all="$(readelf -Ws "$BIN" 2>&1 || true)"
if printf '%s\n' "$sym_all" | grep -Eq "$SYM_PAT"; then
  fail "forbidden host LuaJIT symbol in readelf -Ws"
fi
dyn_syms="$(nm -D "$BIN" 2>&1 || true)"
if printf '%s\n' "$dyn_syms" | grep -Eq "$SYM_PAT"; then
  fail "forbidden host LuaJIT symbol in nm -D"
fi
undef_syms="$(nm -u "$BIN" 2>&1 || true)"
if printf '%s\n' "$undef_syms" | grep -Eq "$SYM_PAT"; then
  fail "forbidden undefined host LuaJIT symbol in nm -u"
fi
if printf '%s\n' "$undef_syms" | grep -Eq '(^|[[:space:]])(dlopen|dlsym|system|popen|execl|execle|execlp|execv|execve|execvp|execvpe|fork|vfork|posix_spawn)(@|$|[[:space:]])'; then
  fail "binary imports process-spawn/dlopen symbols"
fi
pass "symbols: no host LuaJIT/lua_* / lj_vm_* / lj_parse_* and no spawn/dlopen imports"

mkdir -p "$WORK/clean"
run_cmd "$RUN_TIMEOUT" "$WORK/stock17.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$ROOT/v3/seed/guest.lua" 17 || fail "stock reference n=17"
if ! (cd "$WORK/clean" && timeout "$RUN_TIMEOUT" env -i \
        PATH=/nonexistent HOME="$WORK/clean" LD_LIBRARY_PATH= \
        "$BIN" 17 >"$WORK/iso.out" 2>"$WORK/iso.err"); then
  sed 's/^/  err| /' "$WORK/iso.err" >&2 2>/dev/null || true
  fail "isolated clean-env run failed"
fi
cmp -s "$WORK/stock17.out" "$WORK/iso.out" || fail "isolated clean-env output mismatch"
pass "clean-env run from empty temp dir (env -i PATH=/nonexistent, LD_LIBRARY_PATH=) matches stock"

# ---------------------------------------------------------------------------
# 3. Differential vectors vs stock LuaJIT -joff
# ---------------------------------------------------------------------------
for n in $VECTORS; do
  run_cmd "$RUN_TIMEOUT" "$WORK/stock.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$ROOT/v3/seed/guest.lua" "$n" || fail "stock reference n=$n"
  run_cmd "$RUN_TIMEOUT" "$WORK/seed.out" "$BIN" "$n" || fail "standalone seed n=$n"
  if ! cmp -s "$WORK/stock.out" "$WORK/seed.out"; then
    fail "differential mismatch n=$n: stock=$(tr -d '\n' < "$WORK/stock.out") seed=$(tr -d '\n' < "$WORK/seed.out")"
  fi
done
pass "differential vectors vs stock -joff: $VECTORS"

# ---------------------------------------------------------------------------
# 4. GC stress (forced collection on each allocation, root/lifetime checks)
# ---------------------------------------------------------------------------
for sn in 17 50; do
  run_cmd "$RUN_TIMEOUT" "$WORK/stock_s.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$ROOT/v3/seed/guest.lua" "$sn" || fail "stock reference stress n=$sn"
  run_cmd "$RUN_TIMEOUT" "$WORK/stress.out" "$BIN" --stress --gc-stats "$sn" || fail "GC stress n=$sn"
  cmp -s "$WORK/stock_s.out" "$WORK/stress.out" || fail "GC stress output mismatch n=$sn"
  grep -q 'live_objects=0' "$WORK/stress.out.err" || fail "GC stress left live objects n=$sn"
  grep -q 'live_bytes=0' "$WORK/stress.out.err" || fail "GC stress left live bytes n=$sn"
  coll="$(sed -n 's/.*gc_collections=\([0-9][0-9]*\).*/\1/p' "$WORK/stress.out.err" | head -n 1)"
  [ -n "$coll" ] && [ "$coll" -gt 0 ] || fail "GC stress made no collections n=$sn"
done
pass "GC stress (--stress n=17,50): matches stock, forced collections, live_objects=0/live_bytes=0"

run_cmd "$RUN_TIMEOUT" "$WORK/det1.out" "$BIN" 257 || fail "determinism run 1"
run_cmd "$RUN_TIMEOUT" "$WORK/det2.out" "$BIN" 257 || fail "determinism run 2"
cmp -s "$WORK/det1.out" "$WORK/det2.out" || fail "standalone stdout nondeterministic"
pass "deterministic stdout across repeated runs"

# ---------------------------------------------------------------------------
# 5. CLI invalid-input handling
# ---------------------------------------------------------------------------
expect_cli_reject() {
  local label="$1"
  shift
  if timeout 5 "$BIN" "$@" >"$WORK/cli_rej.out" 2>"$WORK/cli_rej.err"; then
    fail "CLI accepted invalid input: $label"
  fi
  [ ! -s "$WORK/cli_rej.out" ] || fail "CLI rejection wrote stdout: $label"
  [ -s "$WORK/cli_rej.err" ] || fail "CLI rejection emitted no diagnostic: $label"
}

expect_cli_reject "no arguments"
expect_cli_reject "non-numeric" notanumber
expect_cli_reject "nan" nan
expect_cli_reject "inf" inf
expect_cli_reject "unknown option" --bogus 1
expect_cli_reject "extra argument" 1 2
expect_cli_reject "bad repeat" --repeat 0 1
pass "CLI invalid inputs rejected cleanly (non-zero, stderr diagnostic, no stdout)"

# ---------------------------------------------------------------------------
# 6. Optional ASan+UBSan build of the standalone seed (no host LuaJIT link)
# ---------------------------------------------------------------------------
if [ "${SEED_CHECK_ASAN:-0}" = "1" ]; then
  rm -f "$ASAN_BIN"
  run_cmd "$BUILD_TIMEOUT" "$WORK/asan_build.log" env \
    SEED_REGEN=0 SEED_ASAN=1 LUAJIT="$LUAJIT" SEED_BIN="$ASAN_BIN" \
    "$ROOT/v3/scripts/seed_build.sh" || fail "ASan/UBSan build"
  [ -x "$ASAN_BIN" ] || fail "ASan/UBSan binary not produced"
  for an in 0 1 17 50 257; do
    run_cmd "$RUN_TIMEOUT" "$WORK/stock_asan.out" "$LUAJIT" -joff \
      "$ROOT/v3/seed/guest_ref.lua" "$ROOT/v3/seed/guest.lua" "$an" || fail "stock reference asan n=$an"
    if ! env ASAN_OPTIONS=detect_leaks=1:abort_on_error=1 \
      UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 \
      timeout "$RUN_TIMEOUT" "$ASAN_BIN" "$an" >"$WORK/asan.out" 2>"$WORK/asan.err"; then
      sed 's/^/  err| /' "$WORK/asan.err" >&2 2>/dev/null || true
      fail "ASan/UBSan vector failed n=$an"
    fi
    cmp -s "$WORK/stock_asan.out" "$WORK/asan.out" || fail "ASan vector mismatch n=$an"
    if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$WORK/asan.err"; then
      sed 's/^/  err| /' "$WORK/asan.err" >&2 2>/dev/null || true
      fail "sanitizer diagnostic n=$an"
    fi
  done

  run_cmd "$RUN_TIMEOUT" "$WORK/stock_asan.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$ROOT/v3/seed/guest.lua" 17 || fail "stock reference asan stress"
  if ! env ASAN_OPTIONS=detect_leaks=1:abort_on_error=1 \
    UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 \
    timeout "$RUN_TIMEOUT" "$ASAN_BIN" --stress --gc-stats 17 \
    >"$WORK/asan_stress.out" 2>"$WORK/asan_stress.err"; then
    sed 's/^/  err| /' "$WORK/asan_stress.err" >&2 2>/dev/null || true
    fail "ASan/UBSan stress failed"
  fi
  cmp -s "$WORK/stock_asan.out" "$WORK/asan_stress.out" || fail "ASan stress output mismatch"
  grep -q 'live_objects=0' "$WORK/asan_stress.err" || fail "ASan stress left live objects"
  if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$WORK/asan_stress.err"; then
    sed 's/^/  err| /' "$WORK/asan_stress.err" >&2 2>/dev/null || true
    fail "sanitizer diagnostic during stress"
  fi
  pass "ASan/UBSan standalone seed vectors+stress clean (LeakSanitizer enabled)"
fi

pass "all seed M0a checks passed"
