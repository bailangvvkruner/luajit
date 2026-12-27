#!/usr/bin/env bash
# Differential + standalone validation for the selfhost seed M0b/M0c slice.
#
# Builds/validates the generic VM engine + generated guest data/program files,
# determinism/negatives, standalone ELF/linkage/no-host audit, isolated run,
# vectors vs stock LuaJIT -joff/JIT, GC stress, alternate/custom guest data,
# recursion-depth error handling, CLI negatives and optional ASan+UBSan/LSan.
# Host LuaJIT is used only at build time as generator/oracle; the standalone
# seed ELF links only libc and runs without any host LuaJIT runtime/child.
#
# Environment:
#   LUAJIT (host binary), SEED_BIN, SEED_ASAN_BIN
#   SEED_GUEST (default v3/seed/guest.lua)
#   SEED_ALT_GUEST (default v3/seed/guest_alt.lua)
#   SEED_VECTORS, SEED_ALT_VECTORS
#   SEED_CHECK_ASAN=1 to build/run ASan+UBSan/LSan
#   SEED_RUN_TIMEOUT (15), SEED_BUILD_TIMEOUT (120), SEED_GEN_TIMEOUT (60)
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
cd "$ROOT"

LC_ALL=C
export LC_ALL

pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

for tool in timeout mktemp cp cmp sed grep tr wc file ldd readelf nm sha256sum \
            awk head tail cat rm mkdir od; do
  command -v "$tool" >/dev/null 2>&1 || fail "missing required tool: $tool"
done

TMP_BASE="${TMPDIR:-/tmp}"
WORK="$(mktemp -d "$TMP_BASE/lj3_seed_m0b_check.XXXXXX")" || fail "mktemp failed"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT HUP INT TERM

LUAJIT="${LUAJIT:-$ROOT/src/luajit}"
BIN="${SEED_BIN:-$ROOT/v3/seed/lj3_seed}"
ASAN_BIN="${SEED_ASAN_BIN:-$ROOT/v3/seed/lj3_seed_asan}"
DEFAULT_GUEST="${SEED_GUEST:-$ROOT/v3/seed/guest.lua}"
ALT_GUEST="${SEED_ALT_GUEST:-$ROOT/v3/seed/guest_alt.lua}"
RUN_TIMEOUT="${SEED_RUN_TIMEOUT:-15}"
BUILD_TIMEOUT="${SEED_BUILD_TIMEOUT:-120}"
GEN_TIMEOUT="${SEED_GEN_TIMEOUT:-60}"
VECTORS="${SEED_VECTORS:-0 1 2 3 5 10 17 50 100 257 -1 -7 1000 0.5 3.5}"
ALT_VECTORS="${SEED_ALT_VECTORS:--3 0 1 2 5 7.25 17 50 100}"

[ -x "$LUAJIT" ] || fail "host LuaJIT prerequisite missing/non-executable: $LUAJIT (build it first, e.g. make -j8)"
[ -f "$DEFAULT_GUEST" ] || fail "missing default guest: $DEFAULT_GUEST"
[ -f "$ALT_GUEST" ] || fail "missing alternate guest: $ALT_GUEST"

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

gen() { # gen <guest> <out.c> [meta]
  local g="$1" o="$2" m="${3:-}"
  if [ -n "$m" ]; then
    timeout "$GEN_TIMEOUT" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
      "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$g" "$o" --meta "$m"
  else
    timeout "$GEN_TIMEOUT" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
      "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$g" "$o"
  fi
}

# ---------------------------------------------------------------------------
# 1. Generator determinism/content/meta/negatives/cleanup
# ---------------------------------------------------------------------------
GEN1="$WORK/gen1.c"
GEN2="$WORK/gen2.c"
GENCOPY="$WORK/gencopy.c"
GENPATH="$WORK/copy_guest.lua"
cp "$DEFAULT_GUEST" "$GENPATH"
run_cmd "$GEN_TIMEOUT" "$WORK/gen1.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$DEFAULT_GUEST" "$GEN1" || fail "generator run 1"
run_cmd "$GEN_TIMEOUT" "$WORK/gen2.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$DEFAULT_GUEST" "$GEN2" || fail "generator run 2"
run_cmd "$GEN_TIMEOUT" "$WORK/gencopy.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$GENPATH" "$GENCOPY" || fail "generator copied-path run"
[ -s "$GEN1" ] || fail "generator produced empty output"
cmp -s "$GEN1" "$GEN2" || fail "generator output is not byte-deterministic"
cmp -s "$GEN1" "$GENCOPY" || fail "generator output depends on input path/name"
if grep -Fq "$WORK" "$GEN1" || grep -Fq "$DEFAULT_GUEST" "$GEN1"; then
  fail "generated C embeds an input/output path"
fi
grep -q '#include "vm_guest.h"' "$GEN1" || fail "generated C lacks vm_guest.h include"
grep -q 'const VmProgram lj3_seed_program' "$GEN1" || fail "generated C lacks VmProgram data descriptor"
for op in VM_OP_CALL0 VM_OP_CALL1 VM_OP_CALLM VM_OP_RETURN VM_OP_CLOSURE VM_OP_CELLNEW VM_OP_GETUPVAL VM_OP_NEWTABLE VM_OP_GETTABLE VM_OP_SETTABLE VM_OP_CONCAT VM_OP_TUPLEGET; do
  grep -q "$op" "$GEN1" || fail "generated C lacks expected opcode symbol $op"
done
if grep -q 'goto B' "$GEN1" || grep -q 'lj3_seed_guest' "$GEN1"; then
  fail "generated C still contains per-guest CFG/function body"
fi
if grep -Eq 'printf|puts|fwrite|lj3_seed_vm_|vm_engine\.c' "$GEN1"; then
  fail "generated C contains engine/output code instead of pure data"
fi
if grep -Eq '#include[[:space:]]*["<](lua\.h|lauxlib\.h|lualib\.h|lj_(obj|str|tab|gc|parse|vm|bc|func|dispatch|state|api|lex|load|prof|trace|ircall|asm)[A-Za-z0-9_]*\.h)' "$GEN1"; then
  fail "generated C includes host LuaJIT headers"
fi
if grep -Eq '(^|[^A-Za-z0-9_])(lua_|luaL_|luaJIT_|lj_vm_|lj_parse_|lj_dispatch_|system\(|popen\(|dlopen\()' "$GEN1"; then
  fail "generated C references host LuaJIT/spawn/dlopen APIs"
fi
META1="$WORK/meta1.txt"
META2="$WORK/meta2.txt"
run_cmd "$GEN_TIMEOUT" "$WORK/genm1.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$DEFAULT_GUEST" "$WORK/genm1.c" --meta "$META1" || fail "generator --meta run 1"
run_cmd "$GEN_TIMEOUT" "$WORK/genm2.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$DEFAULT_GUEST" "$WORK/genm2.c" --meta "$META2" || fail "generator --meta run 2"
cmp -s "$META1" "$META2" || fail "generator metadata not byte-deterministic"
cmp -s "$WORK/genm1.c" "$GEN1" || fail "generator C differs when --meta is used"
grep -q '^program version=1 entry=0 protos=' "$META1" || fail "generator metadata missing program summary"
grep -q '^proto 0 nparams=1 ' "$META1" || fail "generator metadata missing proto summary"
pass "generator deterministic ($(wc -c < "$GEN1" | tr -d ' ') bytes, data-only tables, metadata deterministic, path-independent)"

# Negative generator inputs: malformed/unsupported/out-of-subset sources.
NEG="$WORK/neg"
mkdir -p "$NEG"
printf 'return function(n) return ( n +\n' >"$NEG/bad_syntax.lua"
printf 'return function(n) local s=0 for i=1,n do s=s+i end return s end\n' >"$NEG/unsupported_for.lua"
printf 'return function(n) return n ^ 2 end\n' >"$NEG/unsupported_pow.lua"
printf 'return function(n) return n // 2 end\n' >"$NEG/unsupported_idiv.lua"
printf 'return function(n) return n + math_abs(n) end\n' >"$NEG/unsupported_global.lua"
printf 'return function(n)\n  local function p(x) return x, x + 1 end\n  local t = { p(n) }\n  return #t\nend\n' >"$NEG/unsupported_setlistm.lua"
printf 'return function(n)\n  local bias = 5\n  local function f(x) return x + bias end\n  return f(n)\nend\n' >"$NEG/unsupported_tailcall.lua"
printf 'return function(n, m) return n + m end\n' >"$NEG/wrong_arity.lua"
printf 'return function(...) return 1 end\n' >"$NEG/vararg_entry.lua"
printf 'local q = 3\nreturn function(n) return n + q end\n' >"$NEG/top_side_effect.lua"
printf 'local function a() return 1 end\nreturn function(n) return n end\n' >"$NEG/top_multi_proto.lua"
printf 'return 1\n' >"$NEG/nonfunction.lua"
: >"$NEG/empty.lua"

expect_gen_reject() {
  local label="$1" src="$2"
  local out="$NEG/rejected.c"
  local meta="$NEG/rejected.meta"
  printf 'sentinel\n' >"$out"
  printf 'sentinel\n' >"$meta"
  if timeout "$GEN_TIMEOUT" "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" \
       "$src" "$out" --meta "$meta" >"$WORK/gen_rej.out" 2>"$WORK/gen_rej.err"; then
    fail "generator accepted invalid input: $label"
  fi
  [ ! -e "$out" ] || fail "generator left stale C output on failure: $label"
  [ ! -e "$meta" ] || fail "generator left stale meta output on failure: $label"
  [ ! -e "$out.tmp" ] || fail "generator left C temp file on failure: $label"
  [ ! -e "$meta.tmp" ] || fail "generator left meta temp file on failure: $label"
  [ -s "$WORK/gen_rej.err" ] || fail "generator emitted no diagnostic: $label"
  grep -q '^ssa2c:' "$WORK/gen_rej.err" || fail "generator diagnostic malformed: $label"
  if grep -q 'stack traceback' "$WORK/gen_rej.err"; then
    fail "generator leaked a Lua traceback: $label"
  fi
}

expect_gen_reject "syntax error" "$NEG/bad_syntax.lua"
expect_gen_reject "unsupported numeric for" "$NEG/unsupported_for.lua"
expect_gen_reject "unsupported pow" "$NEG/unsupported_pow.lua"
expect_gen_reject "unsupported idiv" "$NEG/unsupported_idiv.lua"
expect_gen_reject "unsupported global" "$NEG/unsupported_global.lua"
expect_gen_reject "unsupported table list expansion" "$NEG/unsupported_setlistm.lua"
expect_gen_reject "unsupported tailcall" "$NEG/unsupported_tailcall.lua"
expect_gen_reject "wrong entry arity" "$NEG/wrong_arity.lua"
expect_gen_reject "vararg entry" "$NEG/vararg_entry.lua"
expect_gen_reject "top-level side effect" "$NEG/top_side_effect.lua"
expect_gen_reject "multiple top-level protos" "$NEG/top_multi_proto.lua"
expect_gen_reject "non-function chunk result" "$NEG/nonfunction.lua"
expect_gen_reject "empty source" "$NEG/empty.lua"

# Missing source, wrong argc, missing output dir, help.
printf 'sentinel\n' >"$NEG/missing.c"
if timeout "$GEN_TIMEOUT" "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" \
     "$NEG/does_not_exist.lua" "$NEG/missing.c" >"$WORK/gen_missing.out" 2>"$WORK/gen_missing.err"; then
  fail "generator accepted missing source"
fi
[ ! -e "$NEG/missing.c" ] || fail "generator left stale output for missing source"
grep -q '^ssa2c:' "$WORK/gen_missing.err" || fail "missing-source diagnostic malformed"
if timeout "$GEN_TIMEOUT" "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" >"$WORK/gen_argc0.out" 2>"$WORK/gen_argc0.err"; then
  fail "generator accepted zero args"
fi
if timeout "$GEN_TIMEOUT" "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$DEFAULT_GUEST" "$NEG/argc1.c" extra >"$WORK/gen_argc3.out" 2>"$WORK/gen_argc3.err"; then
  fail "generator accepted extra arg"
fi
[ ! -e "$NEG/argc1.c" ] || fail "generator left output on wrong argc"
if timeout "$GEN_TIMEOUT" "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$DEFAULT_GUEST" "$NEG/no_such_dir/out.c" >"$WORK/gen_outdir.out" 2>"$WORK/gen_outdir.err"; then
  fail "generator accepted missing output directory"
fi
if grep -q 'stack traceback' "$WORK/gen_outdir.err"; then
  fail "generator leaked traceback for missing output directory"
fi
if timeout 10 "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" --help >"$WORK/gen_help.out" 2>"$WORK/gen_help.err" && grep -q 'usage:' "$WORK/gen_help.out"; then
  :
else
  fail "generator --help failed"
fi
pass "generator rejects malformed/unsupported/out-of-subset input cleanly (no stale C/meta, no traceback)"

# ---------------------------------------------------------------------------
# 2. Standalone build, deterministic rebuild, C-only, failure cleanup
# ---------------------------------------------------------------------------
rm -f "$BIN" "$ROOT/v3/seed/generated_guest.c"
rm -f "$ROOT/v3/seed/generated_guest.c.tmp"
DIRECT_PROG="$WORK/direct_default.vmprog"
run_cmd "$GEN_TIMEOUT" "$WORK/direct_prog.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$DEFAULT_GUEST" "$DIRECT_PROG" ||
  fail "direct default program generation"
run_cmd "$BUILD_TIMEOUT" "$WORK/build.log" env \
  SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_GUEST="$DEFAULT_GUEST" \
  SEED_GEN="$ROOT/v3/seed/generated_guest.c" SEED_BIN="$BIN" \
  SEED_PROG="$WORK/build_default.vmprog" \
  "$ROOT/v3/scripts/seed_build.sh" || fail "standalone seed build"
[ -x "$BIN" ] || fail "standalone binary not produced: $BIN"
[ -s "$WORK/build_default.vmprog" ] || fail "SEED_PROG program file not produced"
cmp -s "$DIRECT_PROG" "$WORK/build_default.vmprog" || fail "SEED_PROG output differs from direct generator program"
cmp -s "$GEN1" "$ROOT/v3/seed/generated_guest.c" || fail "build script generated C differs from direct generator output"
pass "standalone build (host generator -> deterministic generic guest data + LJ3VM program -> system C compiler, no LuaJIT link)"

cp "$BIN" "$WORK/bin1"
run_cmd "$BUILD_TIMEOUT" "$WORK/rebuild.log" env \
  SOURCE_DATE_EPOCH=1700000000 SEED_REGEN=1 LUAJIT="$LUAJIT" \
  SEED_GUEST="$DEFAULT_GUEST" SEED_GEN="$ROOT/v3/seed/generated_guest.c" \
  SEED_BIN="$BIN" SEED_PROG="$WORK/rebuild_default.vmprog" \
  "$ROOT/v3/scripts/seed_build.sh" || fail "standalone rebuild"
cmp -s "$WORK/bin1" "$BIN" || fail "standalone binary is not byte-deterministic across clean rebuilds/epochs"
cmp -s "$GEN1" "$ROOT/v3/seed/generated_guest.c" || fail "generated C changed across epochs/rebuild"
cmp -s "$DIRECT_PROG" "$WORK/rebuild_default.vmprog" || fail "program binary changed across epochs/rebuild"
BIN_SHA="$(sha256sum "$BIN" | awk '{print $1}')"
BIN_SIZE="$(wc -c < "$BIN" | tr -d ' ')"
pass "deterministic rebuild: sha256=$BIN_SHA size=$BIN_SIZE bytes"

# C-only build without any host LuaJIT binary.
run_cmd "$BUILD_TIMEOUT" "$WORK/conly.log" env \
  SEED_REGEN=0 LUAJIT=/nonexistent/luajit \
  SEED_GEN="$ROOT/v3/seed/generated_guest.c" SEED_BIN="$WORK/lj3_seed_conly" \
  "$ROOT/v3/scripts/seed_build.sh" || fail "C-only SEED_REGEN=0 build"
cmp -s "$BIN" "$WORK/lj3_seed_conly" || fail "C-only build binary differs from normal build"
pass "C-only build with nonexistent host LuaJIT matches ELF"

# Temp-path build + direct Makefile route in a copied tree.
REPRO="$WORK/repro"
mkdir -p "$REPRO"
cp -a "$ROOT/v3" "$REPRO/v3"
rm -f "$REPRO/v3/seed/generated_guest.c" "$REPRO/v3/seed/generated_guest.c.tmp" \
      "$REPRO/v3/seed/generated_guest.vmprog" "$REPRO/v3/seed/generated_guest.vmprog.tmp" \
      "$REPRO/v3/seed/lj3_seed" "$REPRO/v3/seed/lj3_seed_asan" \
      "$REPRO/v3/kernel/"*.o 2>/dev/null || true
run_cmd "$BUILD_TIMEOUT" "$WORK/repro_build.log" env \
  LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 LUAJIT="$LUAJIT" \
  SEED_BIN="$REPRO/lj3_seed" "$REPRO/v3/scripts/seed_build.sh" || fail "temp-path standalone build"
cmp -s "$BIN" "$REPRO/lj3_seed" || fail "temp-path build ELF differs (path-dependent output)"
if ! env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 make -C "$REPRO/v3/seed" clean >/dev/null 2>&1; then
  fail "direct Makefile clean failed in temp copy"
fi
run_cmd "$BUILD_TIMEOUT" "$WORK/make_direct.log" env \
  LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  timeout "$BUILD_TIMEOUT" make -C "$REPRO/v3/seed" \
    LUAJIT="$LUAJIT" BIN="$REPRO/mk_lj3_seed" REGEN=1 \
    PROG="$REPRO/mk_default.vmprog" all || fail "direct Makefile build"
cmp -s "$BIN" "$REPRO/mk_lj3_seed" || fail "direct Makefile ELF differs from script build"
cmp -s "$DIRECT_PROG" "$REPRO/mk_default.vmprog" || fail "direct Makefile PROG differs from generator output"
pass "temp-path and direct Makefile builds byte-identical (path-independent ELF/program)"

# Failure cleanup: missing host, missing generated data, malformed guest.
rm -f "$WORK/fail_gen.c" "$WORK/fail_gen.c.tmp" "$WORK/fail.meta" "$WORK/fail.meta.tmp" "$WORK/fail_bin" "$WORK/fail_bin.tmp" "$WORK/fail_prog.vmprog" "$WORK/fail_prog.vmprog.tmp"
printf 'sentinel\n' >"$WORK/fail_gen.c"
printf 'sentinel\n' >"$WORK/fail.meta"
printf 'sentinel\n' >"$WORK/fail_bin"
printf 'sentinel\n' >"$WORK/fail_prog.vmprog"
if timeout "$BUILD_TIMEOUT" env SEED_REGEN=1 LUAJIT=/nonexistent/luajit \
     SEED_GEN="$WORK/fail_gen.c" SEED_META="$WORK/fail.meta" SEED_BIN="$WORK/fail_bin" \
     SEED_PROG="$WORK/fail_prog.vmprog" \
     "$ROOT/v3/scripts/seed_build.sh" >"$WORK/fail_host.log" 2>&1; then
  fail "build succeeded with missing host generator"
fi
for f in "$WORK/fail_gen.c" "$WORK/fail.meta" "$WORK/fail_bin" "$WORK/fail_gen.c.tmp" "$WORK/fail.meta.tmp" "$WORK/fail_prog.vmprog" "$WORK/fail_prog.vmprog.tmp"; do
  [ ! -e "$f" ] || fail "missing-host failed build left artifact: $f"
done
printf 'sentinel\n' >"$WORK/missing_bin"
if timeout "$BUILD_TIMEOUT" env SEED_REGEN=0 LUAJIT=/nonexistent/luajit \
     SEED_GEN="$WORK/no_generated.c" SEED_BIN="$WORK/missing_bin" \
     "$ROOT/v3/scripts/seed_build.sh" >"$WORK/fail_cmissing.log" 2>&1; then
  fail "C-only build succeeded without generated data"
fi
[ ! -e "$WORK/missing_bin" ] || fail "failed C-only build left stale binary"
cp "$NEG/bad_syntax.lua" "$WORK/bad_guest.lua"
printf 'sentinel\n' >"$WORK/fail2_gen.c"
printf 'sentinel\n' >"$WORK/fail2.meta"
printf 'sentinel\n' >"$WORK/fail2_bin"
printf 'sentinel\n' >"$WORK/fail2_prog.vmprog"
if timeout "$BUILD_TIMEOUT" env SEED_REGEN=1 LUAJIT="$LUAJIT" \
     SEED_GUEST="$WORK/bad_guest.lua" SEED_GEN="$WORK/fail2_gen.c" \
     SEED_META="$WORK/fail2.meta" SEED_BIN="$WORK/fail2_bin" \
     SEED_PROG="$WORK/fail2_prog.vmprog" \
     "$ROOT/v3/scripts/seed_build.sh" >"$WORK/fail_bad.log" 2>&1; then
  fail "build succeeded with malformed guest"
fi
for f in "$WORK/fail2_gen.c" "$WORK/fail2.meta" "$WORK/fail2_bin" "$WORK/fail2_gen.c.tmp" "$WORK/fail2.meta.tmp" "$WORK/fail2_prog.vmprog" "$WORK/fail2_prog.vmprog.tmp"; do
  [ ! -e "$f" ] || fail "bad-guest failed build left artifact: $f"
done
pass "failed builds remove stale binaries/generated data/meta/program"

# ---------------------------------------------------------------------------
# 3. ELF/linkage/clean-env audit
# ---------------------------------------------------------------------------
file_out="$(file "$BIN" 2>&1 || true)"
case "$file_out" in *ELF*) ;; *) fail "binary is not ELF: $file_out" ;; esac
pass "file: $file_out"
ldd_out="$(ldd "$BIN" 2>&1 || true)"
if printf '%s\n' "$ldd_out" | grep -Eqi 'luajit|liblua|libdl'; then
  fail "ldd mentions forbidden Lua/LuaJIT/libdl: $ldd_out"
fi
printf '%s\n' "$ldd_out" | grep -q 'libc\.so\.6' || fail "ldd output missing libc.so.6"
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
pass "symbols: no host LuaJIT/lua_* / lj_* runtime symbols and no spawn/dlopen imports"
if command -v strings >/dev/null 2>&1; then
  strings -a "$BIN" >"$WORK/bin_strings.txt" 2>/dev/null || true
  if grep -Eqi 'libluajit|liblua|/workspace|luajit' "$WORK/bin_strings.txt"; then
    grep -Ei 'libluajit|liblua|/workspace|luajit' "$WORK/bin_strings.txt" | head -10 || true
    fail "binary strings mention host LuaJIT/repo path"
  fi
  pass "strings: no host LuaJIT/liblua/repo-path strings"
fi

mkdir -p "$WORK/clean"
run_cmd "$RUN_TIMEOUT" "$WORK/stock17.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" 17 || fail "stock reference n=17"
if ! (cd "$WORK/clean" && timeout "$RUN_TIMEOUT" env -i \
        PATH=/nonexistent HOME="$WORK/clean" TMPDIR="$WORK/clean" LD_LIBRARY_PATH= \
        "$BIN" 17 >"$WORK/iso.out" 2>"$WORK/iso.err"); then
  sed 's/^/  err| /' "$WORK/iso.err" >&2 2>/dev/null || true
  fail "isolated clean-env run failed"
fi
cmp -s "$WORK/stock17.out" "$WORK/iso.out" || fail "isolated clean-env output mismatch"
[ ! -s "$WORK/iso.err" ] || fail "isolated clean-env run wrote stderr"
pass "clean-env run from empty temp dir (env -i PATH=/nonexistent, LD_LIBRARY_PATH=) matches stock"

if command -v strace >/dev/null 2>&1; then
  mkdir -p "$WORK/iso_strace"
  cp "$BIN" "$WORK/iso_strace/seed"
  if (cd "$WORK/iso_strace" && timeout "$RUN_TIMEOUT" strace -f -qq \
        -e trace=execve,execveat,openat,connect -o "$WORK/strace.log" \
        env -i PATH=/nonexistent HOME="$WORK/iso_strace" TMPDIR="$WORK/iso_strace" \
        ./seed 17 >"$WORK/strace.out" 2>"$WORK/strace.err"); then
    cmp -s "$WORK/stock17.out" "$WORK/strace.out" || fail "strace isolated run output mismatch"
    BAD_EXEC="$(grep -E 'execve' "$WORK/strace.log" | grep -Ev 'execve\("(/usr/bin/)?env"|execve\("\./seed"' || true)"
    BAD_OPEN="$(grep -E 'openat' "$WORK/strace.log" | grep -Ei 'luajit|/workspace|v3/seed|v3/kernel' || true)"
    BAD_NET="$(grep -E 'connect\(' "$WORK/strace.log" || true)"
    if [ -n "$BAD_EXEC$BAD_OPEN$BAD_NET" ]; then
      fail "runtime strace shows suspicious exec/open/connect: $(printf '%s' "$BAD_EXEC$BAD_OPEN$BAD_NET" | head -c 300)"
    fi
    pass "runtime strace shows no external interpreter exec/network/repo file opens"
  else
    fail "strace isolated run failed"
  fi
  cp "$DIRECT_PROG" "$WORK/iso_strace/default.vmprog"
  if (cd "$WORK/iso_strace" && timeout "$RUN_TIMEOUT" strace -f -qq \
        -e trace=execve,execveat,openat,connect -o "$WORK/strace_loaded.log" \
        env -i PATH=/nonexistent HOME="$WORK/iso_strace" TMPDIR="$WORK/iso_strace" \
        ./seed --program default.vmprog 17 >"$WORK/strace_loaded.out" 2>"$WORK/strace_loaded.err"); then
    cmp -s "$WORK/stock17.out" "$WORK/strace_loaded.out" || fail "strace loaded run output mismatch"
    BAD_EXEC="$(grep -E 'execve' "$WORK/strace_loaded.log" | grep -Ev 'execve\("(/usr/bin/)?env"|execve\("\./seed"' || true)"
    BAD_OPEN="$(grep -E 'openat' "$WORK/strace_loaded.log" | grep -Ei 'luajit|/workspace|v3/seed|v3/kernel' || true)"
    BAD_NET="$(grep -E 'connect\(' "$WORK/strace_loaded.log" || true)"
    if [ -n "$BAD_EXEC$BAD_OPEN$BAD_NET" ]; then
      fail "loaded strace shows suspicious exec/open/connect: $(printf '%s' "$BAD_EXEC$BAD_OPEN$BAD_NET" | head -c 300)"
    fi
    pass "loaded --program strace shows only expected program-file open, no exec/network/repo opens"
  else
    fail "strace isolated loaded run failed"
  fi
fi

# Runtime source audit.
RUNTIME_FILES="$ROOT/v3/kernel/kabi.h $ROOT/v3/kernel/kinternal.h $ROOT/v3/kernel/kops.c $ROOT/v3/kernel/kstate.c $ROOT/v3/kernel/kstr.c $ROOT/v3/kernel/ktab.c $ROOT/v3/kernel/kfunc.c $ROOT/v3/seed/seed_main.c $ROOT/v3/seed/vm_engine.c $ROOT/v3/seed/vm_engine.h $ROOT/v3/seed/vm_guest.h $ROOT/v3/seed/vm_loader.c $ROOT/v3/seed/vm_loader.h $ROOT/v3/seed/generated_guest.c"
if grep -Eq '#include[[:space:]]*["<](lua\.h|lauxlib\.h|lualib\.h|lj_(obj|str|tab|gc|parse|vm|bc|func|dispatch|state|api|lex|load|prof|trace|ircall|asm)[A-Za-z0-9_]*\.h)' $RUNTIME_FILES; then
  fail "runtime kernel/seed/engine sources include host LuaJIT headers"
fi
if grep -Eq '(^|[^A-Za-z0-9_])(lua_|luaL_|luaJIT_|lj_vm_|lj_parse_|lj_dispatch_|lj_str_|lj_tab_|lj_gc_|lj_state_|lj_alloc_)[A-Za-z0-9_]*' $RUNTIME_FILES; then
  fail "runtime kernel/seed/engine sources reference host LuaJIT symbols"
fi
SPAWN_RE='(^|[^A-Za-z0-9_])(system|popen|execl|execle|execlp|execv|execve|execvp|execvpe|fork|vfork|posix_spawn|dlopen|dlsym)[[:space:]]*\('
if grep -En "$SPAWN_RE" $RUNTIME_FILES; then
  fail "runtime kernel/seed/engine sources call spawn/dlopen API"
fi
if grep -Eq 'printf|puts|fwrite' "$ROOT/v3/seed/generated_guest.c"; then
  fail "generated guest data C contains output/printf calls"
fi
if grep -q 'case VM_OP_CALLM' "$ROOT/v3/seed/vm_engine.c" && \
   grep -q 'case VM_OP_RETURN' "$ROOT/v3/seed/vm_engine.c" && \
   grep -q 'k_frame_enter' "$ROOT/v3/seed/vm_engine.c" && \
   grep -q 'k_frame_enter' "$ROOT/v3/kernel/kstate.c" && \
   grep -q 'k_gc_collect' "$ROOT/v3/kernel/kstate.c" && \
   grep -q 'k_roots_push' "$ROOT/v3/kernel/kstate.c"; then
  :
else
  fail "engine/kernel generic dispatch/root/GC markers missing"
fi
if grep -q 'lj3_seed_vm_program_load' "$ROOT/v3/seed/seed_main.c" && \
   grep -q 'lj3_seed_vm_program_parse' "$ROOT/v3/seed/vm_loader.c" && \
   grep -q 'validate_program' "$ROOT/v3/seed/vm_loader.c"; then
  :
else
  fail "M0c external program loader markers missing"
fi
pass "source audit: no host headers/symbols/spawn/dlopen; generic engine dispatch + kernel root/GC + loader markers present"

# ---------------------------------------------------------------------------
# 4. Differential vectors + deterministic CLI/stats/dump
# ---------------------------------------------------------------------------
for n in $VECTORS; do
  run_cmd "$RUN_TIMEOUT" "$WORK/stock.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" "$n" || fail "stock reference n=$n"
  run_cmd "$RUN_TIMEOUT" "$WORK/seed.out" "$BIN" "$n" || fail "standalone seed n=$n"
  [ ! -s "$WORK/seed.out.err" ] || fail "seed wrote stderr on valid vector n=$n"
  if ! cmp -s "$WORK/stock.out" "$WORK/seed.out"; then
    fail "differential mismatch n=$n: stock=$(tr -d '\n' < "$WORK/stock.out") seed=$(tr -d '\n' < "$WORK/seed.out")"
  fi
done
pass "differential vectors vs stock -joff: $VECTORS"
for n in 17 100; do
  run_cmd "$RUN_TIMEOUT" "$WORK/jit_$n.out" "$LUAJIT" \
    "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" "$n" || fail "stock JIT n=$n"
  run_cmd "$RUN_TIMEOUT" "$WORK/joff_$n.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" "$n" || fail "stock -joff n=$n"
  cmp -s "$WORK/jit_$n.out" "$WORK/joff_$n.out" || fail "stock JIT != -joff for n=$n"
done
pass "stock JIT == -joff on key vectors"
for n in 2 17 100; do
  run_cmd "$RUN_TIMEOUT" "$WORK/det1_$n.out" "$BIN" "$n" || fail "determinism run1 n=$n"
  run_cmd "$RUN_TIMEOUT" "$WORK/det2_$n.out" "$BIN" "$n" || fail "determinism run2 n=$n"
  cmp -s "$WORK/det1_$n.out" "$WORK/det2_$n.out" || fail "stdout nondeterministic n=$n"
done
pass "deterministic stdout across repeated runs"

run_cmd "$RUN_TIMEOUT" "$WORK/stats17.out" "$BIN" --gc-stats 17 || fail "stats run n=17"
cmp -s "$WORK/stock17.out" "$WORK/stats17.out" || fail "stats run output mismatch n=17"
ST="$(grep 'lj3_seed: stats ' "$WORK/stats17.out.err" || true)"
[ -n "$ST" ] || fail "stats line missing"
printf '%s\n' "$ST" | grep -q 'live_objects=0' || fail "stats run leaked objects"
printf '%s\n' "$ST" | grep -q 'live_bytes=0' || fail "stats run leaked bytes"
printf '%s\n' "$ST" | grep -q 'root_frames=0' || fail "stats run left root frame"
printf '%s\n' "$ST" | grep -q 'temp_roots=0' || fail "stats run left temp roots"
printf '%s\n' "$ST" | grep -Eq 'vm_calls=[1-9][0-9]*' || fail "stats missing guest calls"
printf '%s\n' "$ST" | grep -Eq 'vm_zero_returns=[1-9][0-9]*' || fail "stats missing zero-return calls"
printf '%s\n' "$ST" | grep -Eq 'vm_multi_returns=[1-9][0-9]*' || fail "stats missing multi-returns"
printf '%s\n' "$ST" | grep -Eq 'vm_max_return_values=[3-9][0-9]*' || fail "stats max return values < 3"
printf '%s\n' "$ST" | grep -Eq 'vm_max_depth=[2-9][0-9]*' || fail "stats missing recursive depth"
printf '%s\n' "$ST" | grep -Eq 'vm_phi_exec=[1-9][0-9]*' || fail "stats missing PHI execution"
pass "normal stats show calls/recursion/multi-returns/zero-returns and zero live/root state"

run_cmd "$RUN_TIMEOUT" "$WORK/dump1.out" "$BIN" --dump-ir || fail "--dump-ir run1"
run_cmd "$RUN_TIMEOUT" "$WORK/dump2.out" "$BIN" --dump-ir || fail "--dump-ir run2"
cmp -s "$WORK/dump1.out" "$WORK/dump2.out" || fail "--dump-ir output nondeterministic"
[ ! -s "$WORK/dump1.out.err" ] || fail "--dump-ir wrote stderr"
for pat in 'program version=1 entry=0' 'proto 0 ' 'block ' 'phi \[' '@[1-9][0-9]*' 'CALLM' 'CALL0' 'CLOSURE' 'RETURN'; do
  grep -Eq "$pat" "$WORK/dump1.out" || fail "--dump-ir output missing pattern: $pat"
done
pass "--dump-ir deterministic program dump includes protos/blocks/PHIs/lines/calls/returns/constants"

# ---------------------------------------------------------------------------
# 5. GC stress primary + repeat
# ---------------------------------------------------------------------------
for sn in 0 1 17 50; do
  run_cmd "$RUN_TIMEOUT" "$WORK/stock_s.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" "$sn" || fail "stock reference stress n=$sn"
  run_cmd "$RUN_TIMEOUT" "$WORK/stress.out" "$BIN" --stress --gc-stats "$sn" || fail "GC stress n=$sn"
  cmp -s "$WORK/stock_s.out" "$WORK/stress.out" || fail "GC stress output mismatch n=$sn"
  grep -q 'live_objects=0' "$WORK/stress.out.err" || fail "GC stress left live objects n=$sn"
  grep -q 'live_bytes=0' "$WORK/stress.out.err" || fail "GC stress left live bytes n=$sn"
  grep -q 'root_frames=0' "$WORK/stress.out.err" || fail "GC stress left root frames n=$sn"
  grep -q 'gc_stress=1' "$WORK/stress.out.err" || fail "GC stress flag missing n=$sn"
  coll="$(sed -n 's/.*gc_collections=\([0-9][0-9]*\).*/\1/p' "$WORK/stress.out.err" | head -n 1)"
  [ -n "$coll" ] && [ "$coll" -gt 0 ] || fail "GC stress made no collections n=$sn"
  if [ "$sn" = "1" ] || [ "$sn" = "17" ] || [ "$sn" = "50" ]; then
    grep -Eq 'vm_calls=[1-9][0-9]*' "$WORK/stress.out.err" || fail "stress stats missing calls n=$sn"
    grep -Eq 'vm_max_depth=[2-9][0-9]*' "$WORK/stress.out.err" || fail "stress stats missing recursion n=$sn"
    grep -Eq 'vm_max_return_values=[3-9][0-9]*' "$WORK/stress.out.err" || fail "stress stats missing 3-return n=$sn"
  fi
done
pass "GC stress (--stress n=0,1,17,50): matches stock, forced collections, live=0/roots=0"

run_cmd "$RUN_TIMEOUT" "$WORK/stock_rep.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" 33 || fail "stock repeat n=33"
run_cmd "$RUN_TIMEOUT" "$WORK/rep.out" "$BIN" --repeat 4 --gc-stats 33 || fail "repeat 4 n=33"
cmp -s "$WORK/stock_rep.out" "$WORK/rep.out" || fail "repeat n=33 output mismatch"
grep -q 'live_objects=0' "$WORK/rep.out.err" || fail "repeat n=33 left live objects"
grep -q 'live_bytes=0' "$WORK/rep.out.err" || fail "repeat n=33 left live bytes"
run_cmd "$RUN_TIMEOUT" "$WORK/stock_rep1000.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" 1000 || fail "stock repeat n=1000"
run_cmd "$RUN_TIMEOUT" "$WORK/rep1000.out" "$BIN" --repeat 2 --gc-stats 1000 || fail "repeat 2 n=1000"
cmp -s "$WORK/stock_rep1000.out" "$WORK/rep1000.out" || fail "repeat n=1000 output mismatch"
grep -q 'live_objects=0' "$WORK/rep1000.out.err" || fail "repeat n=1000 left live objects"
pass "repeat (n=33 x4, n=1000 x2) matches stock and leaves live=0"

# ---------------------------------------------------------------------------
# 6. Alternate + custom guest data proves generic engine/data boundary
# ---------------------------------------------------------------------------
ENGINE_SHA1="$(sha256sum "$ROOT/v3/seed/vm_engine.c" | awk '{print $1}')"
ALT_GEN1="$WORK/alt_gen1.c"
ALT_GEN2="$WORK/alt_gen2.c"
ALT_GEN_BUILD="$WORK/alt_gen_build.c"
ALT_META="$WORK/alt_meta.txt"
run_cmd "$GEN_TIMEOUT" "$WORK/altgen1.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$ALT_GUEST" "$ALT_GEN1" --meta "$ALT_META" || fail "alt generator run1"
run_cmd "$GEN_TIMEOUT" "$WORK/altgen2.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$ALT_GUEST" "$ALT_GEN2" || fail "alt generator run2"
cmp -s "$ALT_GEN1" "$ALT_GEN2" || fail "alt generated data nondeterministic"
if cmp -s "$ALT_GEN1" "$GEN1"; then fail "alt guest generated identical data to default"; fi
grep -q 'VM_OP_CALLM' "$ALT_GEN1" || fail "alt generated data lacks CALLM"
grep -q 'VM_OP_CLOSURE' "$ALT_GEN1" || fail "alt generated data lacks CLOSURE"
run_cmd "$BUILD_TIMEOUT" "$WORK/alt_build.log" env \
  SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_GUEST="$ALT_GUEST" \
  SEED_GEN="$ALT_GEN_BUILD" SEED_BIN="$WORK/lj3_seed_alt" \
  "$ROOT/v3/scripts/seed_build.sh" || fail "alt guest standalone build"
[ -x "$WORK/lj3_seed_alt" ] || fail "alt binary missing"
cmp -s "$ALT_GEN1" "$ALT_GEN_BUILD" || fail "alt build generated data differs from direct generator output"
if cmp -s "$BIN" "$WORK/lj3_seed_alt"; then fail "alt binary identical to default despite different guest data"; fi
[ "$ENGINE_SHA1" = "$(sha256sum "$ROOT/v3/seed/vm_engine.c" | awk '{print $1}')" ] || fail "engine source changed during alt build"
mkdir -p "$WORK/alt_iso"
cp "$WORK/lj3_seed_alt" "$WORK/alt_iso/seed"
for n in $ALT_VECTORS; do
  run_cmd "$RUN_TIMEOUT" "$WORK/alt_stock.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$ALT_GUEST" "$n" || fail "alt stock n=$n"
  if ! (cd "$WORK/alt_iso" && timeout "$RUN_TIMEOUT" env -i \
          PATH=/nonexistent HOME="$WORK/alt_iso" TMPDIR="$WORK/alt_iso" \
          LD_LIBRARY_PATH= ./seed "$n" >"$WORK/alt_seed.out" 2>"$WORK/alt_seed.err"); then
    fail "alt isolated run n=$n"
  fi
  cmp -s "$WORK/alt_stock.out" "$WORK/alt_seed.out" || fail "alt mismatch n=$n"
  [ ! -s "$WORK/alt_seed.err" ] || fail "alt isolated run wrote stderr n=$n"
done
for sn in 17 50; do
  run_cmd "$RUN_TIMEOUT" "$WORK/alt_stock_s.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$ALT_GUEST" "$sn" || fail "alt stock stress n=$sn"
  run_cmd "$RUN_TIMEOUT" "$WORK/alt_stress.out" "$WORK/lj3_seed_alt" --stress --gc-stats "$sn" || fail "alt stress n=$sn"
  cmp -s "$WORK/alt_stock_s.out" "$WORK/alt_stress.out" || fail "alt stress output mismatch n=$sn"
  grep -q 'live_objects=0' "$WORK/alt_stress.out.err" || fail "alt stress live objects n=$sn"
  grep -q 'live_bytes=0' "$WORK/alt_stress.out.err" || fail "alt stress live bytes n=$sn"
  grep -Eq 'vm_calls=[1-9][0-9]*' "$WORK/alt_stress.out.err" || fail "alt stress missing calls n=$sn"
  grep -Eq 'vm_multi_returns=[1-9][0-9]*' "$WORK/alt_stress.out.err" || fail "alt stress missing multi-returns n=$sn"
  grep -Eq 'vm_max_depth=[2-9][0-9]*' "$WORK/alt_stress.out.err" || fail "alt stress missing recursion n=$sn"
done
pass "alternate guest builds standalone with same engine (distinct data/binary), matches stock vectors+stress live=0"

# Custom simple no-call guest (M0a-style data) through the same generic engine.
SIMPLE="$WORK/simple_guest.lua"
cat >"$SIMPLE" <<'GUESTEOF'
return function(n)
  local t = {}
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = i * 2
    local s = "s" .. "t"
    if s == "st" then
      acc = acc + #s + t[i]
    else
      acc = acc + 1
    end
    i = i + 1
  end
  return acc
end
GUESTEOF
SIMPLE_GEN="$WORK/simple_gen.c"
SIMPLE_GEN_BUILD="$WORK/simple_gen_build.c"
run_cmd "$GEN_TIMEOUT" "$WORK/simple_gen.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$SIMPLE" "$SIMPLE_GEN" || fail "simple guest generator"
if cmp -s "$SIMPLE_GEN" "$GEN1" || cmp -s "$SIMPLE_GEN" "$ALT_GEN1"; then
  fail "simple guest generated data identical to another guest"
fi
run_cmd "$BUILD_TIMEOUT" "$WORK/simple_build.log" env \
  SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_GUEST="$SIMPLE" \
  SEED_GEN="$SIMPLE_GEN_BUILD" SEED_BIN="$WORK/lj3_seed_simple" \
  "$ROOT/v3/scripts/seed_build.sh" || fail "simple guest standalone build"
cmp -s "$SIMPLE_GEN" "$SIMPLE_GEN_BUILD" || fail "simple build generated data differs from direct generator output"
for n in -2 0 1 5 17; do
  run_cmd "$RUN_TIMEOUT" "$WORK/simple_stock.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$SIMPLE" "$n" || fail "simple stock n=$n"
  run_cmd "$RUN_TIMEOUT" "$WORK/simple_seed.out" "$WORK/lj3_seed_simple" "$n" || fail "simple seed n=$n"
  cmp -s "$WORK/simple_stock.out" "$WORK/simple_seed.out" || fail "simple guest mismatch n=$n"
done
run_cmd "$RUN_TIMEOUT" "$WORK/simple_stress.out" "$WORK/lj3_seed_simple" --stress --gc-stats 17 || fail "simple stress"
run_cmd "$RUN_TIMEOUT" "$WORK/simple_stock17.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$SIMPLE" 17 || fail "simple stock17"
cmp -s "$WORK/simple_stock17.out" "$WORK/simple_stress.out" || fail "simple stress output mismatch"
grep -q 'live_objects=0' "$WORK/simple_stress.out.err" || fail "simple stress live objects"
grep -q 'live_bytes=0' "$WORK/simple_stress.out.err" || fail "simple stress live bytes"
pass "custom simple guest through same engine/data path matches stock and leaves live=0"

# Custom return-count guest: 0, 2 and 3 scalar results, bool/nil/string/numbers.
MULTI="$WORK/multi_guest.lua"
cat >"$MULTI" <<'GUESTEOF'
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
MULTI_GEN="$WORK/multi_gen.c"
MULTI_GEN_BUILD="$WORK/multi_gen_build.c"
run_cmd "$GEN_TIMEOUT" "$WORK/multi_gen.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$MULTI" "$MULTI_GEN" || fail "multi-return guest generator"
run_cmd "$BUILD_TIMEOUT" "$WORK/multi_build.log" env \
  SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_GUEST="$MULTI" \
  SEED_GEN="$MULTI_GEN_BUILD" SEED_BIN="$WORK/lj3_seed_multi" \
  "$ROOT/v3/scripts/seed_build.sh" || fail "multi-return guest standalone build"
cmp -s "$MULTI_GEN" "$MULTI_GEN_BUILD" || fail "multi build generated data differs from direct generator output"
for mn in -2 0 1 2 3.5; do
  run_cmd "$RUN_TIMEOUT" "$WORK/multi_stock.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$MULTI" "$mn" || fail "multi stock n=$mn"
  run_cmd "$RUN_TIMEOUT" "$WORK/multi_seed.out" "$WORK/lj3_seed_multi" "$mn" || fail "multi seed n=$mn"
  cmp -s "$WORK/multi_stock.out" "$WORK/multi_seed.out" || fail "multi-return output mismatch n=$mn: stock=$(od -An -tx1 "$WORK/multi_stock.out" | tr -d '\n') seed=$(od -An -tx1 "$WORK/multi_seed.out" | tr -d '\n')"
  [ ! -s "$WORK/multi_seed.out.err" ] || fail "multi seed wrote stderr n=$mn"
done
run_cmd "$RUN_TIMEOUT" "$WORK/multi_stock1.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$MULTI" 1 || fail "multi stock stress n=1"
run_cmd "$RUN_TIMEOUT" "$WORK/multi_stress1.out" "$WORK/lj3_seed_multi" --stress --gc-stats 1 || fail "multi stress n=1"
cmp -s "$WORK/multi_stock1.out" "$WORK/multi_stress1.out" || fail "multi stress n=1 mismatch"
grep -q 'live_objects=0' "$WORK/multi_stress1.out.err" || fail "multi stress n=1 leak objects"
grep -q 'live_bytes=0' "$WORK/multi_stress1.out.err" || fail "multi stress n=1 leak bytes"
grep -q 'vm_max_return_values=3' "$WORK/multi_stress1.out.err" || fail "multi stress n=1 max return values != 3"
grep -Eq 'vm_multi_returns=[1-9][0-9]*' "$WORK/multi_stress1.out.err" || fail "multi stress n=1 missing multi-return"
run_cmd "$RUN_TIMEOUT" "$WORK/multi_stock_neg.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$MULTI" -2 || fail "multi stock stress n=-2"
run_cmd "$RUN_TIMEOUT" "$WORK/multi_stress_neg.out" "$WORK/lj3_seed_multi" --stress --gc-stats -2 || fail "multi stress n=-2"
cmp -s "$WORK/multi_stock_neg.out" "$WORK/multi_stress_neg.out" || fail "multi stress n=-2 mismatch"
grep -Eq 'vm_zero_returns=[1-9][0-9]*' "$WORK/multi_stress_neg.out.err" || fail "multi stress n=-2 missing zero-return"
pass "custom multi-return guest CLI prints 0/2/3 scalar results matching stock print; stress live=0"

# Custom nested-closure guest: grandparent upvalue forwarding (CLOSURE kind 1),
# mutable captured locals (CELLSET/GETUPVAL/SETUPVAL), captured parameters.
CLOS="$WORK/closures_guest.lua"
cat >"$CLOS" <<'GUESTEOF'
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
    local a = outer(i)
    acc = acc + a
    i = i + 1
  end
  return acc
end
GUESTEOF
CLOS_GEN="$WORK/closures_gen.c"
CLOS_GEN_BUILD="$WORK/closures_gen_build.c"
run_cmd "$GEN_TIMEOUT" "$WORK/closures_gen.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$CLOS" "$CLOS_GEN" || fail "closure guest generator"
grep -q 'VM_OP_SETUPVAL' "$CLOS_GEN" || fail "closure guest generated data lacks SETUPVAL"
grep -q 'VM_OP_GETUPVAL' "$CLOS_GEN" || fail "closure guest generated data lacks GETUPVAL"
run_cmd "$BUILD_TIMEOUT" "$WORK/closures_build.log" env \
  SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_GUEST="$CLOS" \
  SEED_GEN="$CLOS_GEN_BUILD" SEED_BIN="$WORK/lj3_seed_closures" \
  "$ROOT/v3/scripts/seed_build.sh" || fail "closure guest standalone build"
cmp -s "$CLOS_GEN" "$CLOS_GEN_BUILD" || fail "closure build generated data differs from direct generator output"
for cn in -1 0 1 2 5 17 50; do
  run_cmd "$RUN_TIMEOUT" "$WORK/clos_stock.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$CLOS" "$cn" || fail "closure stock n=$cn"
  run_cmd "$RUN_TIMEOUT" "$WORK/clos_seed.out" "$WORK/lj3_seed_closures" "$cn" || fail "closure seed n=$cn"
  cmp -s "$WORK/clos_stock.out" "$WORK/clos_seed.out" || fail "closure guest mismatch n=$cn"
  [ ! -s "$WORK/clos_seed.out.err" ] || fail "closure seed wrote stderr n=$cn"
done
run_cmd "$RUN_TIMEOUT" "$WORK/clos_stock17.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$CLOS" 17 || fail "closure stock stress n=17"
run_cmd "$RUN_TIMEOUT" "$WORK/clos_stress17.out" "$WORK/lj3_seed_closures" --stress --gc-stats 17 || fail "closure stress n=17"
cmp -s "$WORK/clos_stock17.out" "$WORK/clos_stress17.out" || fail "closure stress output mismatch"
grep -q 'live_objects=0' "$WORK/clos_stress17.out.err" || fail "closure stress leak objects"
grep -q 'live_bytes=0' "$WORK/clos_stress17.out.err" || fail "closure stress leak bytes"
pass "custom nested-closure/mutable-upvalue guest matches stock vectors+stress live=0"

# Recursion depth limit: valid small recursion matches stock; deep recursion
# fails cleanly with diagnostic/no stdout instead of crashing.
DEPTH="$WORK/depth_guest.lua"
cat >"$DEPTH" <<'GUESTEOF'
return function(n)
  local function f(k)
    if k <= 0 then
      return 0
    end
    local r = f(k - 1)
    return r + 1
  end
  local r = f(n)
  return r
end
GUESTEOF
DEPTH_GEN="$WORK/depth_gen.c"
run_cmd "$GEN_TIMEOUT" "$WORK/depth_gen.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$DEPTH" "$DEPTH_GEN" || fail "depth guest generator"
run_cmd "$BUILD_TIMEOUT" "$WORK/depth_build.log" env \
  SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_GUEST="$DEPTH" \
  SEED_GEN="$DEPTH_GEN" SEED_BIN="$WORK/lj3_seed_depth" \
  "$ROOT/v3/scripts/seed_build.sh" || fail "depth guest standalone build"
run_cmd "$RUN_TIMEOUT" "$WORK/depth_stock10.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$DEPTH" 10 || fail "depth stock n=10"
run_cmd "$RUN_TIMEOUT" "$WORK/depth10.out" "$WORK/lj3_seed_depth" 10 || fail "depth seed n=10"
cmp -s "$WORK/depth_stock10.out" "$WORK/depth10.out" || fail "depth n=10 mismatch"
if timeout "$RUN_TIMEOUT" "$WORK/lj3_seed_depth" 300 >"$WORK/depth300.out" 2>"$WORK/depth300.err"; then
  fail "depth guest accepted recursion beyond limit"
fi
[ ! -s "$WORK/depth300.out" ] || fail "depth-limit error wrote stdout"
grep -q 'guest call depth exceeded' "$WORK/depth300.err" || fail "depth-limit diagnostic missing: $(head -1 "$WORK/depth300.err")"
pass "recursion depth limit enforced cleanly (n=10 matches stock; n=300 fails with diagnostic/no stdout)"

# ---------------------------------------------------------------------------
# 6b. M0c external serialized VmProgram loader + program-file build path
# ---------------------------------------------------------------------------
# Compare compiled-in custom binaries against the same binary loading its
# generated program file, then run the dedicated loader test script covering
# deterministic program emission, default/alternate/custom loaded vectors,
# dump/stats/stress/repeat, malformed/truncated/corrupt/out-of-range rejection
# and clean-env isolated execution.
SIMPLE_PROG="$WORK/simple.vmprog"
run_cmd "$GEN_TIMEOUT" "$WORK/simple_prog.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$SIMPLE" "$SIMPLE_PROG" || fail "simple program generation"
run_cmd "$RUN_TIMEOUT" "$WORK/simple_builtin17.out" "$WORK/lj3_seed_simple" 17 || fail "simple builtin n=17"
run_cmd "$RUN_TIMEOUT" "$WORK/simple_loaded17.out" \
  "$WORK/lj3_seed_simple" --program "$SIMPLE_PROG" 17 || fail "simple loaded n=17"
cmp -s "$WORK/simple_builtin17.out" "$WORK/simple_loaded17.out" || fail "simple builtin/loaded mismatch"

MULTI_PROG="$WORK/multi.vmprog"
run_cmd "$GEN_TIMEOUT" "$WORK/multi_prog.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$MULTI" "$MULTI_PROG" || fail "multi program generation"
for mn in -2 0 1 2 3.5; do
  run_cmd "$RUN_TIMEOUT" "$WORK/multi_builtin.out" "$WORK/lj3_seed_multi" "$mn" || fail "multi builtin n=$mn"
  run_cmd "$RUN_TIMEOUT" "$WORK/multi_loaded.out" \
    "$WORK/lj3_seed_multi" --program "$MULTI_PROG" "$mn" || fail "multi loaded n=$mn"
  cmp -s "$WORK/multi_builtin.out" "$WORK/multi_loaded.out" || fail "multi builtin/loaded mismatch n=$mn"
done
run_cmd "$RUN_TIMEOUT" "$WORK/multi_loaded_stress.out" \
  "$WORK/lj3_seed_multi" --program "$MULTI_PROG" --stress --gc-stats 1 ||
  fail "multi loaded stress"
grep -q 'live_objects=0' "$WORK/multi_loaded_stress.out.err" || fail "multi loaded stress leaked objects"
grep -q 'vm_max_return_values=3' "$WORK/multi_loaded_stress.out.err" || fail "multi loaded stress missing 3-return"

CLOS_PROG="$WORK/closures.vmprog"
run_cmd "$GEN_TIMEOUT" "$WORK/closures_prog.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$CLOS" "$CLOS_PROG" || fail "closure program generation"
for cn in 0 5 17; do
  run_cmd "$RUN_TIMEOUT" "$WORK/clos_builtin.out" "$WORK/lj3_seed_closures" "$cn" || fail "closure builtin n=$cn"
  run_cmd "$RUN_TIMEOUT" "$WORK/clos_loaded.out" \
    "$WORK/lj3_seed_closures" --program "$CLOS_PROG" "$cn" || fail "closure loaded n=$cn"
  cmp -s "$WORK/clos_builtin.out" "$WORK/clos_loaded.out" || fail "closure builtin/loaded mismatch n=$cn"
done
run_cmd "$RUN_TIMEOUT" "$WORK/clos_dump_builtin.out" "$WORK/lj3_seed_closures" --dump-ir ||
  fail "closure builtin dump"
run_cmd "$RUN_TIMEOUT" "$WORK/clos_dump_loaded.out" \
  "$WORK/lj3_seed_closures" --program "$CLOS_PROG" --dump-ir || fail "closure loaded dump"
cmp -s "$WORK/clos_dump_builtin.out" "$WORK/clos_dump_loaded.out" || fail "closure builtin/loaded dump mismatch"

DEPTH_PROG="$WORK/depth.vmprog"
run_cmd "$GEN_TIMEOUT" "$WORK/depth_prog.log" env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$DEPTH" "$DEPTH_PROG" || fail "depth program generation"
run_cmd "$RUN_TIMEOUT" "$WORK/depth_loaded10.out" \
  "$WORK/lj3_seed_depth" --program "$DEPTH_PROG" 10 || fail "depth loaded n=10"
cmp -s "$WORK/depth_stock10.out" "$WORK/depth_loaded10.out" || fail "depth loaded n=10 mismatch"
if timeout "$RUN_TIMEOUT" "$WORK/lj3_seed_depth" --program "$DEPTH_PROG" 300 \
     >"$WORK/depth_loaded300.out" 2>"$WORK/depth_loaded300.err"; then
  fail "depth loaded accepted recursion beyond limit"
fi
[ ! -s "$WORK/depth_loaded300.out" ] || fail "depth loaded limit error wrote stdout"
grep -q 'guest call depth exceeded' "$WORK/depth_loaded300.err" ||
  fail "depth loaded limit diagnostic missing"
pass "compiled-in custom guests match same-binary loaded program files (simple/multi/closure/depth, dump/stress)"

if ! env LUAJIT="$LUAJIT" SEED_BIN="$BIN" SEED_ALT_BIN="$WORK/lj3_seed_alt" \
     SEED_GUEST="$DEFAULT_GUEST" SEED_ALT_GUEST="$ALT_GUEST" \
     SEED_RUN_TIMEOUT="$RUN_TIMEOUT" SEED_GEN_TIMEOUT="$GEN_TIMEOUT" \
     timeout "${SEED_M0C_TIMEOUT:-240}" bash "$ROOT/v3/seed/test_m0c_loader.sh" \
     >"$WORK/m0c_loader.log" 2>&1; then
  tail -60 "$WORK/m0c_loader.log" >&2 || true
  fail "M0c loader test script failed"
fi
tail -1 "$WORK/m0c_loader.log" | grep -q 'all seed M0c loader tests passed' ||
  fail "M0c loader test script did not complete"
pass "M0c loader script: deterministic program bytes, default/alt/custom loaded vectors/stress/repeat, malformed rejection, clean-env"

# ---------------------------------------------------------------------------
# 7. CLI invalid/valid forms
# ---------------------------------------------------------------------------
expect_cli_reject() {
  local label="$1"
  shift
  if timeout 5 "$BIN" "$@" >"$WORK/cli_rej.out" 2>"$WORK/cli_rej.err"; then
    fail "CLI accepted invalid input: $label"
  fi
  [ ! -s "$WORK/cli_rej.out" ] || fail "CLI rejection wrote stdout: $label"
  [ -s "$WORK/cli_rej.err" ] || fail "CLI rejection emitted no diagnostic: $label"
  if grep -Eqi 'AddressSanitizer|Segmentation|assert' "$WORK/cli_rej.err"; then
    fail "CLI rejection crashed/asserted: $label"
  fi
}
expect_cli_reject "no arguments"
expect_cli_reject "non-numeric" notanumber
expect_cli_reject "nan" nan
expect_cli_reject "inf" inf
expect_cli_reject "neginf" -inf
expect_cli_reject "overflow" 1e999
expect_cli_reject "hex" 0x10
expect_cli_reject "extra argument" 1 2
expect_cli_reject "unknown option" --bogus 1
expect_cli_reject "repeat missing" --repeat
expect_cli_reject "repeat zero" --repeat 0 1
expect_cli_reject "repeat negative" --repeat -1 1
expect_cli_reject "repeat too big" --repeat 1000001 1
expect_cli_reject "repeat alpha" --repeat abc 1
expect_cli_reject "stress no n" --stress
expect_cli_reject "gcstats no n" --gc-stats
expect_cli_reject "dump-ir with n" --dump-ir 5
expect_cli_reject "dump-ir with option" --dump-ir --stress
if timeout 5 "$BIN" --help >"$WORK/cli_help.out" 2>"$WORK/cli_help.err" && grep -q 'usage:' "$WORK/cli_help.out"; then :; else fail "CLI --help failed"; fi
if timeout 5 "$BIN" -h >"$WORK/cli_h.out" 2>"$WORK/cli_h.err" && grep -q 'usage:' "$WORK/cli_h.out"; then :; else fail "CLI -h failed"; fi
pass "CLI invalid inputs rejected cleanly (non-zero, stderr diagnostic, no stdout); --help/-h work"

for form in "+5" ".5" "1e2" "-0" "2."; do
  run_cmd "$RUN_TIMEOUT" "$WORK/form_stock.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" "$form" || fail "stock decimal form $form"
  run_cmd "$RUN_TIMEOUT" "$WORK/form_seed.out" "$BIN" "$form" || fail "seed decimal form $form"
  cmp -s "$WORK/form_stock.out" "$WORK/form_seed.out" || fail "CLI decimal form $form output mismatch"
done
if timeout "$RUN_TIMEOUT" "$BIN" 17 --stress --gc-stats >"$WORK/cli_flags.out" 2>"$WORK/cli_flags.err" &&
   cmp -s "$WORK/cli_flags.out" "$WORK/stock17.out" &&
   grep -q 'live_objects=0' "$WORK/cli_flags.err"; then
  :
else
  fail "CLI option ordering after n failed"
fi
run_cmd "$RUN_TIMEOUT" "$WORK/cli_rep.out" "$BIN" --repeat 2 5 || fail "CLI --repeat 2 n=5"
run_cmd "$RUN_TIMEOUT" "$WORK/cli_rep_stock.out" "$LUAJIT" -joff \
  "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" 5 || fail "stock n=5"
cmp -s "$WORK/cli_rep.out" "$WORK/cli_rep_stock.out" || fail "CLI --repeat 2 n=5 mismatch"
pass "CLI accepts valid decimal forms/option ordering/repeat and matches stock"

# ---------------------------------------------------------------------------
# 8. Optional ASan+UBSan/LSan standalone seed
# ---------------------------------------------------------------------------
if [ "${SEED_CHECK_ASAN:-0}" = "1" ]; then
  rm -f "$ASAN_BIN"
  run_cmd "$BUILD_TIMEOUT" "$WORK/asan_build.log" env \
    SEED_REGEN=0 SEED_ASAN=1 LUAJIT=/nonexistent/luajit \
    SEED_GEN="$ROOT/v3/seed/generated_guest.c" SEED_BIN="$ASAN_BIN" \
    "$ROOT/v3/scripts/seed_build.sh" || fail "ASan/UBSan build"
  [ -x "$ASAN_BIN" ] || fail "ASan/UBSan binary not produced"
  if ldd "$ASAN_BIN" 2>&1 | grep -Eqi 'luajit|liblua'; then
    fail "ASan seed links libluajit/liblua"
  fi
  SAN_ENV="ASAN_OPTIONS=detect_leaks=1:abort_on_error=1:detect_stack_use_after_return=1 UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1"
  for an in 0 1 17 50 257; do
    run_cmd "$RUN_TIMEOUT" "$WORK/stock_asan.out" "$LUAJIT" -joff \
      "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" "$an" || fail "stock reference asan n=$an"
    if ! env $SAN_ENV timeout "$RUN_TIMEOUT" "$ASAN_BIN" "$an" \
         >"$WORK/asan.out" 2>"$WORK/asan.err"; then
      sed 's/^/  err| /' "$WORK/asan.err" >&2 2>/dev/null || true
      fail "ASan/UBSan vector failed n=$an"
    fi
    cmp -s "$WORK/stock_asan.out" "$WORK/asan.out" || fail "ASan vector mismatch n=$an"
    if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$WORK/asan.err"; then
      sed 's/^/  err| /' "$WORK/asan.err" >&2 2>/dev/null || true
      fail "sanitizer diagnostic n=$an"
    fi
  done
  for sn in 17 50; do
    run_cmd "$RUN_TIMEOUT" "$WORK/stock_asan_s.out" "$LUAJIT" -joff \
      "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" "$sn" || fail "stock reference asan stress n=$sn"
    if ! env $SAN_ENV timeout "$RUN_TIMEOUT" "$ASAN_BIN" --stress --gc-stats "$sn" \
         >"$WORK/asan_stress.out" 2>"$WORK/asan_stress.err"; then
      sed 's/^/  err| /' "$WORK/asan_stress.err" >&2 2>/dev/null || true
      fail "ASan/UBSan stress failed n=$sn"
    fi
    cmp -s "$WORK/stock_asan_s.out" "$WORK/asan_stress.out" || fail "ASan stress output mismatch n=$sn"
    grep -q 'live_objects=0' "$WORK/asan_stress.err" || fail "ASan stress left live objects n=$sn"
    grep -q 'live_bytes=0' "$WORK/asan_stress.err" || fail "ASan stress left live bytes n=$sn"
    if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$WORK/asan_stress.err"; then
      sed 's/^/  err| /' "$WORK/asan_stress.err" >&2 2>/dev/null || true
      fail "sanitizer diagnostic during stress n=$sn"
    fi
  done
  run_cmd "$RUN_TIMEOUT" "$WORK/stock_asan_rep.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$DEFAULT_GUEST" 33 || fail "stock reference asan repeat"
  if ! env $SAN_ENV timeout "$RUN_TIMEOUT" "$ASAN_BIN" --repeat 3 --gc-stats 33 \
       >"$WORK/asan_rep.out" 2>"$WORK/asan_rep.err"; then
    sed 's/^/  err| /' "$WORK/asan_rep.err" >&2 2>/dev/null || true
    fail "ASan/UBSan repeat failed"
  fi
  cmp -s "$WORK/stock_asan_rep.out" "$WORK/asan_rep.out" || fail "ASan repeat output mismatch"
  grep -q 'live_objects=0' "$WORK/asan_rep.err" || fail "ASan repeat left live objects"
  if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$WORK/asan_rep.err"; then
    fail "sanitizer diagnostic during repeat"
  fi
  # Alternate guest under ASan/UBSan stress, reusing generated alt data.
  ASAN_ALT="$WORK/lj3_seed_alt_asan"
  run_cmd "$BUILD_TIMEOUT" "$WORK/asan_alt_build.log" env \
    SEED_REGEN=0 SEED_ASAN=1 LUAJIT=/nonexistent/luajit \
    SEED_GEN="$ALT_GEN1" SEED_BIN="$ASAN_ALT" \
    "$ROOT/v3/scripts/seed_build.sh" || fail "ASan alt build"
  run_cmd "$RUN_TIMEOUT" "$WORK/stock_alt_asan.out" "$LUAJIT" -joff \
    "$ROOT/v3/seed/guest_ref.lua" "$ALT_GUEST" 17 || fail "stock alt asan n=17"
  if ! env $SAN_ENV timeout "$RUN_TIMEOUT" "$ASAN_ALT" --stress --gc-stats 17 \
       >"$WORK/asan_alt.out" 2>"$WORK/asan_alt.err"; then
    sed 's/^/  err| /' "$WORK/asan_alt.err" >&2 2>/dev/null || true
    fail "ASan alt stress failed"
  fi
  cmp -s "$WORK/stock_alt_asan.out" "$WORK/asan_alt.out" || fail "ASan alt stress output mismatch"
  grep -q 'live_objects=0' "$WORK/asan_alt.err" || fail "ASan alt stress left live objects"
  if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$WORK/asan_alt.err"; then
    fail "sanitizer diagnostic during alt stress"
  fi
  pass "ASan/UBSan/LSan standalone seed vectors+stress+repeat+alt clean"
  if ! env LUAJIT="$LUAJIT" SEED_BIN="$BIN" SEED_ASAN_BIN="$ASAN_BIN" \
       SEED_ALT_BIN="$WORK/lj3_seed_alt" SEED_GUEST="$DEFAULT_GUEST" \
       SEED_ALT_GUEST="$ALT_GUEST" SEED_RUN_TIMEOUT="$RUN_TIMEOUT" \
       SEED_GEN_TIMEOUT="$GEN_TIMEOUT" \
       timeout "${SEED_M0C_TIMEOUT:-240}" bash "$ROOT/v3/seed/test_m0c_loader.sh" \
       >"$WORK/m0c_loader_asan.log" 2>&1; then
    tail -60 "$WORK/m0c_loader_asan.log" >&2 || true
    fail "M0c loader ASan test script failed"
  fi
  tail -1 "$WORK/m0c_loader_asan.log" | grep -q 'all seed M0c loader tests passed' ||
    fail "M0c loader ASan test script did not complete"
  grep -q 'ASan/UBSan/LSan loaded vectors+stress and malformed rejection clean' \
    "$WORK/m0c_loader_asan.log" || fail "M0c loader ASan coverage missing"
  pass "M0c loader ASan/UBSan/LSan loaded vectors+stress+malformed rejection clean"
fi

pass "all seed M0b/M0c checks passed"
