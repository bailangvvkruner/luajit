#!/usr/bin/env bash
# Independent verifier for LuaJIT v3 selfhost standalone seed M0b (H-T1..H-T8).
# Run INSIDE the remote builder container with the frozen candidate snapshot at
# ROOT (default: directory three levels above this script). Does not modify
# tracked implementation sources; builds host prerequisite + generic engine +
# custom guest data and runs independent genericity/repro/linkage/differential/
# call/multi-return/recursion/GC/ASan/negative/source audits.
set -u

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT="${SEED_VERIFY_ROOT:-$(CDPATH= cd -- "$SCRIPT_DIR/../../.." && pwd)}"
cd "$ROOT" || { echo "FATAL: cannot cd $ROOT" >&2; exit 2; }

LOGDIR="${SEED_VERIFY_LOG_DIR:-$ROOT/seed_m0b_logs}"
LUAJIT="${LUAJIT:-$ROOT/src/luajit}"
BIN="${SEED_BIN:-$ROOT/v3/seed/lj3_seed}"
GUEST_SRC="$ROOT/v3/seed/guest.lua"
GEN_SCRIPT="$ROOT/v3/seed/ssa2c.lua"
BUILD_SH="$ROOT/v3/scripts/seed_build.sh"
DEFAULT_GEN="$ROOT/v3/seed/generated_guest.c"
ORACLE="$ROOT/v3/seed/verify_m0b/oracle_ref.lua"
GUESTS="$ROOT/v3/seed/verify_m0b/guests"
AUDIT="$ROOT/v3/seed/verify_m0b/audit_linkage_m0b.sh"

FAILS=0
CHECKS=0
pass() { CHECKS=$((CHECKS + 1)); echo "PASS: $*"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL: $*"; }
note() { echo "NOTE: $*"; }

rm -rf "$LOGDIR"
mkdir -p "$LOGDIR/custom" "$LOGDIR/gen_neg" "$LOGDIR/asan"

for tool in timeout make cc file ldd readelf nm objdump strings sha256sum cmp grep sed awk wc mktemp tr head tail sort cut uniq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "FATAL: missing tool $tool" >&2; exit 2; }
done

echo "=== M0b independent verification ==="
echo "ROOT=$ROOT LOGDIR=$LOGDIR LUAJIT=$LUAJIT BIN=$BIN"
echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# ---------------------------------------------------------------------------
# 0. Snapshot hygiene / presence
# ---------------------------------------------------------------------------
for f in v3/seed/generated_guest.c v3/seed/generated_guest.c.tmp \
         v3/seed/generated_guest_meta.c v3/seed/generated_guest_meta.c.tmp \
         v3/seed/generated_guest.vmprog v3/seed/generated_guest.vmprog.tmp \
         v3/seed/generated_seed.c v3/seed/generated_seed.c.tmp \
         v3/seed/lj3_seed v3/seed/lj3_seed_asan; do
  if [ -e "$ROOT/$f" ]; then fail "prebuilt artifact present in candidate snapshot: $f"; else pass "no prebuilt $f in snapshot"; fi
done
for f in v3/docs/SELFHOST_SEED_M0B.md v3/seed/guest.lua v3/seed/guest_alt.lua \
         v3/seed/ssa2c.lua v3/seed/seed_main.c v3/seed/vm_engine.c \
         v3/seed/vm_engine.h v3/seed/vm_guest.h v3/seed/Makefile \
         v3/scripts/seed_build.sh v3/kernel/kfunc.c v3/kernel/kstate.c \
         v3/kernel/ktab.c v3/kernel/kstr.c v3/kernel/kops.c v3/kernel/kabi.h \
         v3/kernel/kinternal.h; do
  [ -f "$ROOT/$f" ] && pass "present $f" || fail "missing $f"
done
if [ -f "$ROOT/v3/docs/SELFHOST_SEED_M0B.md" ]; then
  echo "impl_doc_lines=$(wc -l < "$ROOT/v3/docs/SELFHOST_SEED_M0B.md")"
fi

# ---------------------------------------------------------------------------
# 1. Build stock host prerequisite (also oracle + build-time generator)
# ---------------------------------------------------------------------------
echo "--- section 1: host build ---"
HOST_BUILD_RC=1
timeout 300 bash -c 'cd "$1" && make clean && make -j8' _ "$ROOT" >"$LOGDIR/host_build.log" 2>&1
HOST_BUILD_RC=$?
if [ "$HOST_BUILD_RC" -eq 0 ] && [ -x "$LUAJIT" ]; then
  pass "stock host build succeeded (rc=0)"
else
  fail "stock host build failed (rc=$HOST_BUILD_RC); see $LOGDIR/host_build.log"
  tail -40 "$LOGDIR/host_build.log"
  echo "=== ABORT: host build prerequisite failed ==="
  exit 2
fi
WARN_COUNT=$(grep -Eic 'warning:|error:' "$LOGDIR/host_build.log" || true)
if [ "$WARN_COUNT" -eq 0 ]; then pass "stock host build log has 0 warning/error lines"; else note "stock host build log has $WARN_COUNT warning/error lines"; fi
"$LUAJIT" -v >"$LOGDIR/host_version.txt" 2>&1 || true
echo "host_version: $(head -1 "$LOGDIR/host_version.txt")"
HOST_SHA=$(sha256sum "$LUAJIT" | awk '{print $1}')
echo "host_binary_sha256=$HOST_SHA"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
gen() { # gen <guest> <out.c> [meta]
  local g="$1" o="$2" m="${3:-}"
  if [ -n "$m" ]; then
    timeout 60 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
      "$LUAJIT" "$GEN_SCRIPT" "$g" "$o" --meta "$m" >"$o.log" 2>"$o.err"
  else
    timeout 60 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
      "$LUAJIT" "$GEN_SCRIPT" "$g" "$o" >"$o.log" 2>"$o.err"
  fi
}

check_generated_is_data() { # check_generated_is_data <file> <label>
  local c="$1" label="$2"
  local ok=1
  if grep -Eq '(^|[[:space:]])goto[[:space:]]' "$c"; then
    fail "generated $label contains goto/CFG code"; ok=0
  fi
  if grep -Eq '^[[:space:]]*(static[[:space:]]+)?(void|int|KVal|double|float|uint(8|16|32|64)_t|size_t)[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]*\(' "$c"; then
    fail "generated $label defines C functions (per-guest body risk)"; ok=0
  fi
  if grep -Eq 'printf[[:space:]]*\(|puts[[:space:]]*\(|fwrite[[:space:]]*\(' "$c"; then
    fail "generated $label contains output/printf calls"; ok=0
  fi
  if grep -Eq '(^|[^A-Za-z0-9_])(k_(add|sub|mul|div|mod|concat|eq|ne|lt|le|gt|ge|table_new|table_get|table_set|str_new|cell_new|cell_get|cell_set|func_new|tuple_new))[[:space:]]*\(' "$c"; then
    fail "generated $label directly calls kernel guest ops"; ok=0
  fi
  if grep -Eq '#include[[:space:]]*["<](lua\.h|lauxlib\.h|lualib\.h|lj_[A-Za-z0-9_]*\.h)' "$c"; then
    fail "generated $label includes host LuaJIT headers"; ok=0
  fi
  if ! grep -q 'const VmProgram lj3_seed_program' "$c" || \
     ! grep -q 'static const VmInstr lj3_seed_instrs' "$c" || \
     ! grep -q 'VM_OP_' "$c"; then
    fail "generated $label lacks VmProgram/VmInstr serialized data"; ok=0
  fi
  if [ "$ok" -eq 1 ]; then pass "generated $label is immutable VM data (no guest C body/gotos/kernel calls)"; fi
}

stat_val() { # stat_val <file> <key>
  local f="$1" k="$2"
  grep -o "$k=[0-9][0-9]*" "$f" 2>/dev/null | head -1 | cut -d= -f2
}

# The linker may place generated rodata/string constants at different addresses
# across guest binaries; compiler-merged CLI string literals then shift the
# 32-bit RIP-relative displacements inside seed_main code.  Normalize those
# displacement operands and objdump symbol comments before hashing the full
# engine+CLI disassembly, and separately require identical .text section sizes.
# Any real per-guest codegen/specialization changes instruction text and fails.
disasm_sha() {
  LC_ALL=C objdump -d --no-show-raw-insn "$1" 2>/dev/null | \
    sed -E '1,3d; s/-?0x[0-9a-f]+\(%rip\)/RIPREL(%rip)/g; s/#.*$//; s/[[:space:]]+$//' | \
    sha256sum | awk '{print $1}'
}
text_size() {
  readelf -SW "$1" 2>/dev/null | awk '$2==".text" {print $6; exit}'
}
sanitizer_diag() { # sanitizer_diag <stderr_file>; returns 0 if sanitizer/UB diagnostic present
  local f="$1"
  if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer' "$f" 2>/dev/null; then
    return 0
  fi
  # UBSan prints "path:line: runtime error:"; do not confuse the CLI's own
  # documented "lj3_seed: runtime error: guest call depth exceeded ..." line.
  if grep -E 'runtime error:' "$f" 2>/dev/null | grep -qv '^lj3_seed: runtime error:'; then
    return 0
  fi
  return 1
}

check_zero_stats() { # check_zero_stats <label> <stats_file> [required_gc_stress=1]
  local label="$1" f="$2" req="${3:-1}"
  local lo lb rf tr gc ao fo gfo gs
  lo=$(stat_val "$f" live_objects); lb=$(stat_val "$f" live_bytes)
  rf=$(stat_val "$f" root_frames); tr=$(stat_val "$f" temp_roots)
  gc=$(stat_val "$f" gc_collections); ao=$(stat_val "$f" alloc_objects)
  fo=$(stat_val "$f" free_objects); gfo=$(stat_val "$f" gc_freed_objects)
  gs=$(stat_val "$f" gc_stress)
  if [ "$lo" = "0" ] && [ "$lb" = "0" ] && [ "$rf" = "0" ] && [ "$tr" = "0" ] && \
     [ "$gs" = "$req" ] && [ -n "$gc" ] && [ "$gc" -gt 0 ] && \
     [ -n "$ao" ] && [ "$ao" = "$fo" ] && [ "$ao" = "$gfo" ]; then
    pass "$label zero live/roots/stress=$gs counts (alloc=$ao gc=$gc)"
  else
    fail "$label stats unexpected: live=$lo bytes=$lb roots=$rf/$tr gc=$gc alloc/free/freed=$ao/$fo/$gfo stress=$gs (want stress=$req)"
  fi
}

# ---------------------------------------------------------------------------
# 2. Generator determinism, data content, custom guest data, negative inputs
# ---------------------------------------------------------------------------
echo "--- section 2: build-time generator/data ---"
DEFAULT_GEN_1="$LOGDIR/gen_default_1.c"
DEFAULT_GEN_2="$LOGDIR/gen_default_2.c"
DEFAULT_GEN_COPY="$LOGDIR/gen_default_copy.c"
DEFAULT_META_1="$LOGDIR/gen_default_1.meta"
DEFAULT_META_2="$LOGDIR/gen_default_2.meta"
cp "$GUEST_SRC" "$LOGDIR/guest_copy_path.lua"
if gen "$GUEST_SRC" "$DEFAULT_GEN_1" "$DEFAULT_META_1" && \
   gen "$GUEST_SRC" "$DEFAULT_GEN_2" "$DEFAULT_META_2" && \
   gen "$LOGDIR/guest_copy_path.lua" "$DEFAULT_GEN_COPY"; then
  if [ -s "$DEFAULT_GEN_1" ] && cmp -s "$DEFAULT_GEN_1" "$DEFAULT_GEN_2"; then
    pass "default generator byte-deterministic across repeated runs"
  else
    fail "default generator nondeterministic or empty"
  fi
  if cmp -s "$DEFAULT_GEN_1" "$DEFAULT_GEN_COPY"; then
    pass "default generated data independent of input/output path"
  else
    fail "default generated data differs across input/output paths"
  fi
  if [ -s "$DEFAULT_META_1" ] && cmp -s "$DEFAULT_META_1" "$DEFAULT_META_2"; then
    pass "default generator --meta byte-deterministic"
  else
    fail "default generator --meta missing/nondeterministic"
  fi
  if grep -Eq '/workspace|wt_seed|guest_copy_path|seed_m0b_logs' "$DEFAULT_GEN_1" "$DEFAULT_META_1"; then
    fail "generated data/meta embeds absolute repo/input path"
    grep -En '/workspace|wt_seed|guest_copy_path|seed_m0b_logs' "$DEFAULT_GEN_1" "$DEFAULT_META_1" | head -5 || true
  else
    pass "generated data/meta contains no repo/input path"
  fi
else
  fail "default generator run failed"
  cat "$DEFAULT_GEN_1.err" 2>/dev/null || true
fi
DEF_GEN_SHA=$(sha256sum "$DEFAULT_GEN_1" 2>/dev/null | awk '{print $1}')
DEF_GEN_BYTES=$(wc -c < "$DEFAULT_GEN_1" 2>/dev/null || echo 0)
echo "default_generated_c_sha256=$DEF_GEN_SHA bytes=$DEF_GEN_BYTES"
check_generated_is_data "$DEFAULT_GEN_1" "default guest"
if grep -q 'protos=6 blocks=29 instrs=85 phis=7 phiargs=15 terms=29 consts=21 params=9 callargs=14 retvals=12 srcs=3 strdata=30 childids=5 max_phis=2' "$DEFAULT_META_1"; then
  pass "default generated metadata matches documented primary guest counts"
else
  fail "default generated metadata differs from documented counts: $(head -1 "$DEFAULT_META_1" 2>/dev/null)"
fi
if [ -f "$ROOT/v3/docs/SELFHOST_SEED_M0B.md" ] && \
   grep -q "$DEF_GEN_SHA" "$ROOT/v3/docs/SELFHOST_SEED_M0B.md" && \
   grep -q '13046 bytes' "$ROOT/v3/docs/SELFHOST_SEED_M0B.md" && \
   [ "$DEF_GEN_BYTES" = "13046" ]; then
  pass "documented default generated data SHA/size (13046 bytes) match independent generator output"
else
  fail "documented default generated data SHA/size mismatch (observed bytes=$DEF_GEN_BYTES sha=$DEF_GEN_SHA)"
fi
if grep -q 'VM_OP_CALL1' "$DEFAULT_GEN_1" && grep -q 'VM_OP_CALLM' "$DEFAULT_GEN_1" && \
   grep -q 'VM_OP_TUPLEGET' "$DEFAULT_GEN_1" && grep -q 'VM_OP_CLOSURE' "$DEFAULT_GEN_1"; then
  pass "default generated data contains calls/multi-return/closure opcodes"
else
  fail "default generated data lacks expected guest opcodes"
fi

# Positive custom guests: deterministic, distinct data, verifier guests only.
CUSTOM_GUESTS="arith_phi calls_recursion calls_args multiret tables_gc recursion frames_gc deep_recursion toplevel_multi"
> "$LOGDIR/custom_gen_hashes.txt"
echo "default $DEF_GEN_SHA $(wc -c < "$DEFAULT_GEN_1")" >> "$LOGDIR/custom_gen_hashes.txt"
for gname in $CUSTOM_GUESTS; do
  gfile="$GUESTS/$gname.lua"
  if [ ! -f "$gfile" ]; then fail "missing verifier guest $gfile"; continue; fi
  g1="$LOGDIR/gen_${gname}_1.c"; g2="$LOGDIR/gen_${gname}_2.c"
  m1="$LOGDIR/gen_${gname}_1.meta"; m2="$LOGDIR/gen_${gname}_2.meta"
  if gen "$gfile" "$g1" "$m1" && gen "$gfile" "$g2" "$m2"; then
    if [ -s "$g1" ] && cmp -s "$g1" "$g2" && cmp -s "$m1" "$m2"; then
      pass "generator deterministic for custom guest $gname (data+meta)"
    else
      fail "generator nondeterministic for custom guest $gname"
    fi
    sha=$(sha256sum "$g1" | awk '{print $1}')
    echo "$gname $sha $(wc -c < "$g1")" >> "$LOGDIR/custom_gen_hashes.txt"
    echo "custom_${gname}_generated_c_sha256=$sha bytes=$(wc -c < "$g1")"
    if [ "$sha" = "$DEF_GEN_SHA" ]; then
      fail "custom guest $gname generated identical data to default (hardcoded generator?)"
    else
      pass "custom guest $gname produces distinct generated data"
    fi
    check_generated_is_data "$g1" "custom guest $gname"
    # Opcode presence per guest semantics (from independent compiler probe).
    gok=1
    case "$gname" in
      arith_phi) grep -q 'VM_OP_MOD' "$g1" && grep -q 'VM_OP_BR' "$g1" || gok=0 ;;
      calls_recursion) grep -q 'VM_OP_CALL1' "$g1" && grep -q 'VM_OP_GETUPVAL' "$g1" && grep -q 'VM_OP_CELLNEW' "$g1" || gok=0 ;;
      calls_args) grep -q 'VM_OP_CALLM' "$g1" && grep -q 'VM_OP_TUPLEGET' "$g1" || gok=0 ;;
      multiret) grep -q 'VM_OP_CALLM' "$g1" && grep -q 'VM_OP_TUPLEGET' "$g1" || gok=0 ;;
      tables_gc) grep -q 'VM_OP_NEWTABLE' "$g1" && grep -q 'VM_OP_CONCAT' "$g1" && grep -q 'VM_OP_GETTABLE' "$g1" || gok=0 ;;
      recursion) grep -q 'VM_OP_CALL1' "$g1" && grep -q 'VM_OP_CELLNEW' "$g1" || gok=0 ;;
      frames_gc) grep -q 'VM_OP_CALLM' "$g1" && grep -q 'VM_OP_CONCAT' "$g1" || gok=0 ;;
      deep_recursion) grep -q 'VM_OP_CALL1' "$g1" && grep -q 'VM_OP_GETUPVAL' "$g1" || gok=0 ;;
      toplevel_multi) grep -q 'VM_OP_RETURN' "$g1" && grep -q 'VM_OP_BR' "$g1" || gok=0 ;;
    esac
    if [ "$gok" -eq 1 ]; then
      pass "custom guest $gname generated data contains expected opcode kinds"
    else
      fail "custom guest $gname generated data lacks expected opcodes"
    fi
  else
    fail "generator failed on positive custom guest $gname: $(cat "$g1.err" 2>/dev/null || true)"
  fi
done
DISTINCT_SHA=$(awk '{print $2}' "$LOGDIR/custom_gen_hashes.txt" | sort -u | wc -l)
TOTAL_GUEST_DATA=$(wc -l < "$LOGDIR/custom_gen_hashes.txt")
if [ "$DISTINCT_SHA" -eq "$TOTAL_GUEST_DATA" ]; then
  pass "all $TOTAL_GUEST_DATA guest programs produce distinct serialized data"
else
  fail "guest data hashes collide ($DISTINCT_SHA unique of $TOTAL_GUEST_DATA)"
fi

# Negative generator inputs.
NEG="$LOGDIR/gen_neg"
printf 'return function(n) return ( n + \n' > "$NEG/bad_syntax.lua"
printf 'return function(n) return n + math.abs(n) end\n' > "$NEG/unsupported_global.lua"
printf 'return function(n) local s=0 for i=1,n do s=s+i end return s end\n' > "$NEG/unsupported_for.lua"
printf 'return function(...) return 1 end\n' > "$NEG/unsupported_vararg.lua"
printf 'return function(n) local function f(k) if k <= 0 then return 0 end return f(k - 1) end local v = f(n) return v + 0 end\n' > "$NEG/unsupported_tailcall.lua"
printf 'return function(n) return n ^ 2 end\n' > "$NEG/unsupported_pow.lua"
printf 'return function(n) return n // 2 end\n' > "$NEG/unsupported_idiv.lua"
printf 'return function(n) return n & 3 end\n' > "$NEG/unsupported_bitwise.lua"
printf 'return function(n) local function g() return 1, 2 end local t = {1, g()} return t[1] + t[2] end\n' > "$NEG/unsupported_tablelist.lua"
printf 'local x = 1 return function(n) return n + x end\n' > "$NEG/top_side_effect.lua"
printf 'return function(n) return n end, function(n) return n + 1 end\n' > "$NEG/two_entry_protos.lua"
printf 'return function(n, m) return n + m end\n' > "$NEG/wrong_arity.lua"
printf 'return 1\n' > "$NEG/nonfunction.lua"
: > "$NEG/empty.lua"

expect_gen_reject() {
  local label="$1" src="$2"
  local out="$NEG/rejected_$label.c" meta="$NEG/rejected_$label.meta"
  printf 'sentinel\n' > "$out"; printf 'sentinel\n' > "$meta"
  if timeout 30 "$LUAJIT" "$GEN_SCRIPT" "$src" "$out" --meta "$meta" >"$NEG/$label.out" 2>"$NEG/$label.err"; then
    fail "generator accepted invalid input: $label"
    return
  fi
  if [ -e "$out" ] || [ -e "$meta" ]; then
    fail "generator left stale output/meta on failure: $label"
  else
    pass "generator rejects $label and removes stale output/meta"
  fi
  if [ -s "$NEG/$label.err" ] && grep -q '^ssa2c:' "$NEG/$label.err"; then
    pass "generator diagnostic clean for $label"
  else
    fail "generator diagnostic missing/malformed for $label: $(head -3 "$NEG/$label.err" 2>/dev/null)"
  fi
  if grep -q 'stack traceback' "$NEG/$label.err"; then fail "generator leaked Lua traceback for $label"; else pass "no traceback for $label"; fi
  if find "$NEG" -maxdepth 1 -name '*.tmp' | grep -q .; then
    fail "generator left .tmp file on failure: $label"
  fi
}
for lab in bad_syntax unsupported_global unsupported_for unsupported_vararg \
           unsupported_tailcall unsupported_pow unsupported_idiv unsupported_bitwise \
           unsupported_tablelist top_side_effect two_entry_protos \
           wrong_arity nonfunction empty; do
  expect_gen_reject "$lab" "$NEG/$lab.lua"
done
# Missing input, wrong argc, missing outdir, --help.
printf 'sentinel\n' > "$NEG/rejected_missing.c"
if timeout 15 "$LUAJIT" "$GEN_SCRIPT" "$NEG/does_not_exist.lua" "$NEG/rejected_missing.c" >"$NEG/missing.out" 2>"$NEG/missing.err"; then
  fail "generator accepted missing source"
else
  [ -e "$NEG/rejected_missing.c" ] && fail "stale output left for missing source" || pass "missing source rejected with stale output removed"
  grep -q '^ssa2c:' "$NEG/missing.err" && pass "missing source diagnostic" || fail "missing source diagnostic malformed"
fi
if timeout 15 "$LUAJIT" "$GEN_SCRIPT" >"$NEG/argc0.out" 2>"$NEG/argc0.err"; then
  fail "generator accepted zero args"
else
  pass "generator rejects zero args"
fi
if timeout 15 "$LUAJIT" "$GEN_SCRIPT" "$GUEST_SRC" "$NEG/argc1.c" extra >"$NEG/argc3.out" 2>"$NEG/argc3.err"; then
  fail "generator accepted extra arg"
else
  [ -e "$NEG/argc1.c" ] && fail "generator left output on wrong argc" || pass "generator rejects wrong argc without output"
fi
if timeout 15 "$LUAJIT" "$GEN_SCRIPT" "$GUEST_SRC" "$NEG/no_such_dir/out.c" >"$NEG/outdir.out" 2>"$NEG/outdir.err"; then
  fail "generator succeeded writing to missing output directory"
else
  if grep -q 'stack traceback' "$NEG/outdir.err"; then fail "generator leaked traceback for missing output dir"; else pass "generator rejects missing out dir without traceback"; fi
fi
if timeout 15 "$LUAJIT" "$GEN_SCRIPT" --help >"$NEG/help.out" 2>"$NEG/help.err" && grep -q 'usage:' "$NEG/help.out"; then
  pass "generator --help prints usage rc=0"
else
  fail "generator --help failed"
fi

# ---------------------------------------------------------------------------
# 3. Documented build reproducibility + C-only + direct Make + failure hygiene
# ---------------------------------------------------------------------------
echo "--- section 3: build/reproducibility ---"
rm -f "$DEFAULT_GEN" "$DEFAULT_GEN.tmp" "$BIN" "$ROOT/v3/seed/lj3_seed_asan" \
      "$ROOT/v3/seed/generated_seed.c" "$ROOT/v3/seed/generated_seed.c.tmp"
BUILD_META_1="$LOGDIR/build1.meta"
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 \
  LUAJIT="$LUAJIT" SEED_BIN="$BIN" SEED_META="$BUILD_META_1" \
  "$BUILD_SH" >"$LOGDIR/seed_build_1.log" 2>&1
RC1=$?
if [ "$RC1" -eq 0 ] && [ -x "$BIN" ]; then pass "documented seed_build.sh clean build rc=0"; else fail "seed_build.sh build failed rc=$RC1"; tail -30 "$LOGDIR/seed_build_1.log"; fi
GEN_SHA_1=$(sha256sum "$DEFAULT_GEN" 2>/dev/null | awk '{print $1}')
BIN_SHA_1=$(sha256sum "$BIN" 2>/dev/null | awk '{print $1}')
BIN_SIZE=$(wc -c < "$BIN" 2>/dev/null || echo 0)
TEXT_SHA_1=$(readelf -x .text "$BIN" 2>/dev/null | sha256sum | awk '{print $1}')
TEXT_SIZE_1=$(text_size "$BIN")
CODE_SHA_1=$(disasm_sha "$BIN")
echo "build1: generated_c_sha256=$GEN_SHA_1 binary_sha256=$BIN_SHA_1 size=$BIN_SIZE text_sha256=$TEXT_SHA_1 text_size=$TEXT_SIZE_1 normalized_code_sha256=$CODE_SHA_1"
if [ "$GEN_SHA_1" = "$DEF_GEN_SHA" ]; then pass "build script generated data equals direct generator output"; else fail "build script generated data differs from direct generator output"; fi
if [ -f "$BUILD_META_1" ] && cmp -s "$BUILD_META_1" "$DEFAULT_META_1"; then
  pass "build script SEED_META matches direct generator --meta"
else
  fail "build script SEED_META missing or differs"
fi
if [ -s "$LOGDIR/seed_build_1.log" ] && grep -Eqi 'warning:|error:' "$LOGDIR/seed_build_1.log"; then
  note "seed build log has warning/error lines (inspect)"
  grep -Ei 'warning:|error:' "$LOGDIR/seed_build_1.log" | head -5 || true
else
  pass "seed build log has no warning/error lines"
fi
cp "$BIN" "$LOGDIR/seed_bin_1" 2>/dev/null || true

# Rebuild with a different SOURCE_DATE_EPOCH.
rm -f "$DEFAULT_GEN" "$BIN"
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=1700000000 SEED_REGEN=1 \
  LUAJIT="$LUAJIT" SEED_BIN="$BIN" \
  "$BUILD_SH" >"$LOGDIR/seed_build_2.log" 2>&1
RC2=$?
GEN_SHA_2=$(sha256sum "$DEFAULT_GEN" 2>/dev/null | awk '{print $1}')
BIN_SHA_2=$(sha256sum "$BIN" 2>/dev/null | awk '{print $1}')
echo "build2: generated_c_sha256=$GEN_SHA_2 binary_sha256=$BIN_SHA_2"
if [ "$RC2" -eq 0 ] && [ "$GEN_SHA_1" = "$GEN_SHA_2" ] && [ "$BIN_SHA_1" = "$BIN_SHA_2" ]; then
  pass "clean rebuild with different SOURCE_DATE_EPOCH is byte-identical (data and ELF)"
else
  fail "rebuild not byte-identical (rc2=$RC2 data=$GEN_SHA_1/$GEN_SHA_2 bin=$BIN_SHA_1/$BIN_SHA_2)"
fi

# Temp-path build + C-only + direct Makefile route.
TMP_BUILD="$LOGDIR/custom/repro"
mkdir -p "$TMP_BUILD"
cp -a "$ROOT/v3" "$TMP_BUILD/v3"
rm -f "$TMP_BUILD/v3/seed/generated_guest.c" "$TMP_BUILD/v3/seed/generated_guest.c.tmp" \
      "$TMP_BUILD/v3/seed/lj3_seed" "$TMP_BUILD/v3/seed/lj3_seed_asan" \
      "$TMP_BUILD/v3/kernel/"*.o
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 \
  LUAJIT="$LUAJIT" SEED_BIN="$TMP_BUILD/lj3_seed" \
  "$TMP_BUILD/v3/scripts/seed_build.sh" >"$LOGDIR/seed_build_tmppath.log" 2>&1
RCT=$?
SHA_TMP=$(sha256sum "$TMP_BUILD/lj3_seed" 2>/dev/null | awk '{print $1}')
GEN_TMP=$(sha256sum "$TMP_BUILD/v3/seed/generated_guest.c" 2>/dev/null | awk '{print $1}')
if [ "$RCT" -eq 0 ] && [ "$SHA_TMP" = "$BIN_SHA_1" ] && [ "$GEN_TMP" = "$GEN_SHA_1" ]; then
  pass "temp-path clean build byte-identical (path-independent data and ELF)"
else
  fail "temp-path build differs or failed (rc=$RCT data=$GEN_TMP/$GEN_SHA_1 bin=$SHA_TMP/$BIN_SHA_1)"
fi

# C-only build with no host LuaJIT available.
rm -f "$TMP_BUILD/lj3_seed" "$TMP_BUILD/v3/seed/generated_guest.c"
cp "$DEFAULT_GEN" "$TMP_BUILD/v3/seed/generated_guest.c"
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=0 \
  LUAJIT=/nonexistent/luajit SEED_BIN="$TMP_BUILD/lj3_seed_c" \
  "$TMP_BUILD/v3/scripts/seed_build.sh" >"$LOGDIR/seed_build_conly.log" 2>&1
RCC=$?
SHA_C=$(sha256sum "$TMP_BUILD/lj3_seed_c" 2>/dev/null | awk '{print $1}')
if [ "$RCC" -eq 0 ] && [ -x "$TMP_BUILD/lj3_seed_c" ] && [ "$SHA_C" = "$BIN_SHA_1" ]; then
  pass "SEED_REGEN=0 C-only build succeeds without host LuaJIT and matches ELF"
else
  fail "SEED_REGEN=0 C-only build failed or differs (rc=$RCC sha=$SHA_C vs $BIN_SHA_1)"
fi

# Direct Makefile route in temp copy.
rm -f "$TMP_BUILD/v3/seed/generated_guest.c" "$TMP_BUILD/v3/seed/lj3_seed" "$TMP_BUILD/make_bin"
make -C "$TMP_BUILD/v3/seed" clean >"$LOGDIR/make_clean.log" 2>&1 || true
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  make -C "$TMP_BUILD/v3/seed" LUAJIT="$LUAJIT" BIN="$TMP_BUILD/make_bin" \
  >"$LOGDIR/seed_build_make.log" 2>&1
RCM=$?
SHA_M=$(sha256sum "$TMP_BUILD/make_bin" 2>/dev/null | awk '{print $1}')
GEN_M=$(sha256sum "$TMP_BUILD/v3/seed/generated_guest.c" 2>/dev/null | awk '{print $1}')
if [ "$RCM" -eq 0 ] && [ "$SHA_M" = "$BIN_SHA_1" ] && [ "$GEN_M" = "$GEN_SHA_1" ]; then
  pass "direct Makefile route produces identical data and ELF"
else
  fail "direct Makefile route differs/failed (rc=$RCM data=$GEN_M/$GEN_SHA_1 bin=$SHA_M/$BIN_SHA_1)"
fi

# Failure hygiene: C-only missing data removes stale BIN.
rm -f "$TMP_BUILD/v3/seed/generated_guest.c"
printf 'stale\n' > "$TMP_BUILD/lj3_seed_cmissing"
if timeout 60 env SEED_REGEN=0 LUAJIT=/nonexistent/luajit \
    SEED_GEN="$TMP_BUILD/v3/seed/generated_guest.c" \
    SEED_BIN="$TMP_BUILD/lj3_seed_cmissing" \
    "$TMP_BUILD/v3/scripts/seed_build.sh" >"$LOGDIR/seed_build_cmissing.log" 2>&1; then
  fail "SEED_REGEN=0 succeeded without generated data"
else
  [ -e "$TMP_BUILD/lj3_seed_cmissing" ] && fail "failed C-only build left stale BIN" || pass "failed C-only build removes stale BIN"
fi

# Missing host with REGEN=1 removes stale BIN/data/meta.
printf 'stale\n' > "$TMP_BUILD/v3/seed/generated_guest.c"
printf 'stale\n' > "$TMP_BUILD/lj3_seed_badhost"
printf 'stale\n' > "$TMP_BUILD/seed_badhost.meta"
if timeout 60 env SEED_REGEN=1 LUAJIT=/nonexistent/luajit \
    SEED_GEN="$TMP_BUILD/v3/seed/generated_guest.c" \
    SEED_META="$TMP_BUILD/seed_badhost.meta" \
    SEED_BIN="$TMP_BUILD/lj3_seed_badhost" \
    "$TMP_BUILD/v3/scripts/seed_build.sh" >"$LOGDIR/seed_build_nohost.log" 2>&1; then
  fail "build succeeded with missing host generator"
else
  if [ -e "$TMP_BUILD/lj3_seed_badhost" ] || [ -e "$TMP_BUILD/v3/seed/generated_guest.c" ] || \
     [ -e "$TMP_BUILD/seed_badhost.meta" ]; then
    fail "failed missing-host build left stale artifacts"
  else
    pass "failed missing-host build removes stale BIN/data/meta"
  fi
fi

# Bad guest through documented build script removes stale outputs.
cp "$NEG/bad_syntax.lua" "$TMP_BUILD/v3/seed/guest_bad.lua"
printf 'stale\n' > "$TMP_BUILD/lj3_seed_badguest"
printf 'stale\n' > "$TMP_BUILD/v3/seed/generated_guest.c"
printf 'stale\n' > "$TMP_BUILD/seed_badguest.meta"
if timeout 60 env SEED_REGEN=1 LUAJIT="$LUAJIT" \
    SEED_GUEST="$TMP_BUILD/v3/seed/guest_bad.lua" \
    SEED_GEN="$TMP_BUILD/v3/seed/generated_guest.c" \
    SEED_META="$TMP_BUILD/seed_badguest.meta" \
    SEED_BIN="$TMP_BUILD/lj3_seed_badguest" \
    "$TMP_BUILD/v3/scripts/seed_build.sh" >"$LOGDIR/seed_build_badguest.log" 2>&1; then
  fail "build script accepted malformed guest source"
else
  if [ -e "$TMP_BUILD/lj3_seed_badguest" ] || [ -e "$TMP_BUILD/v3/seed/generated_guest.c" ] || \
     [ -e "$TMP_BUILD/seed_badguest.meta" ]; then
    fail "failed bad-guest build left stale artifacts"
  else
    pass "failed bad-guest build removes stale BIN/data/meta"
  fi
fi

# ---------------------------------------------------------------------------
# 4. Standalone/linkage/isolated audit
# ---------------------------------------------------------------------------
echo "--- section 4: standalone/linkage audit ---"
timeout 30 bash "$AUDIT" "$BIN" -- 17 >"$LOGDIR/audit_main.log" 2>&1
AUDIT_RC=$?
cat "$LOGDIR/audit_main.log"
if [ "$AUDIT_RC" -eq 0 ]; then pass "standalone linkage audit passed (ELF PIE/ldd/NEEDED/symbols/strings/isolated/strace)"; else fail "standalone linkage audit failed (rc=$AUDIT_RC)"; fi
ISO_LINE=$(grep -E 'isolated_rc=' "$LOGDIR/audit_main.log" | tail -1 || true)
echo "$ISO_LINE"

# ---------------------------------------------------------------------------
# 5. Independent differential semantics (default guest, unseen vectors)
# ---------------------------------------------------------------------------
echo "--- section 5: differential default guest ---"
VECTORS="-100 -7 -1 -0.5 -0 0 0.125 0.5 1 1.5 2 2.5 3 4 5 6 7 8 10 17 23 31 42 50 64 77 99 100 123 200 257 333 511 999 1000"
VEC_COUNT=0
VEC_OK=0
for n in $VECTORS; do
  VEC_COUNT=$((VEC_COUNT + 1))
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" "$n" >"$LOGDIR/vec_${VEC_COUNT}_stock.out" 2>"$LOGDIR/vec_${VEC_COUNT}_stock.err"
  RCS=$?
  timeout 20 "$BIN" "$n" >"$LOGDIR/vec_${VEC_COUNT}_seed.out" 2>"$LOGDIR/vec_${VEC_COUNT}_seed.err"
  RCE=$?
  if [ "$RCS" -ne 0 ] || [ "$RCE" -ne 0 ]; then
    fail "vector n=$n rc mismatch/failure stock=$RCS seed=$RCE"
    continue
  fi
  if ! cmp -s "$LOGDIR/vec_${VEC_COUNT}_stock.out" "$LOGDIR/vec_${VEC_COUNT}_seed.out"; then
    fail "differential mismatch n=$n: stock=$(tr -d '\n' < "$LOGDIR/vec_${VEC_COUNT}_stock.out") seed=$(tr -d '\n' < "$LOGDIR/vec_${VEC_COUNT}_seed.out")"
    continue
  fi
  if [ -s "$LOGDIR/vec_${VEC_COUNT}_seed.err" ]; then
    fail "seed wrote stderr on valid vector n=$n: $(head -2 "$LOGDIR/vec_${VEC_COUNT}_seed.err")"
    continue
  fi
  VEC_OK=$((VEC_OK + 1))
done
if [ "$VEC_OK" -eq "$VEC_COUNT" ]; then
  pass "all $VEC_COUNT default differential vectors match stock -joff (incl unseen/0/±/fractional)"
else
  fail "default differential vectors: only $VEC_OK/$VEC_COUNT matched"
fi
# Extra large n probes.
for n in 10000 100000; do
  timeout 60 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" "$n" >"$LOGDIR/large_stock_$n.out" 2>"$LOGDIR/large_stock_$n.err"
  RCS=$?
  timeout 60 "$BIN" "$n" >"$LOGDIR/large_seed_$n.out" 2>"$LOGDIR/large_seed_$n.err"
  RCE=$?
  if [ "$RCS" -eq 0 ] && [ "$RCE" -eq 0 ] && cmp -s "$LOGDIR/large_stock_$n.out" "$LOGDIR/large_seed_$n.out"; then
    pass "large n=$n matches stock -joff ($(tr -d '\n' < "$LOGDIR/large_seed_$n.out"))"
  else
    fail "large n=$n mismatch/failure stock_rc=$RCS seed_rc=$RCE"
  fi
done
# Repeats deterministic; stock JIT vs -joff vs engine.
for n in 2 17 123 999; do
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" "$n" >"$LOGDIR/re_stock_$n.out" 2>/dev/null
  timeout 20 "$LUAJIT" "$ORACLE" "$GUEST_SRC" "$n" >"$LOGDIR/re_jit_$n.out" 2>/dev/null
  timeout 20 "$BIN" "$n" >"$LOGDIR/re_seed1_$n.out" 2>/dev/null
  timeout 20 "$BIN" "$n" >"$LOGDIR/re_seed2_$n.out" 2>/dev/null
  if cmp -s "$LOGDIR/re_stock_$n.out" "$LOGDIR/re_seed1_$n.out" && \
     cmp -s "$LOGDIR/re_seed1_$n.out" "$LOGDIR/re_seed2_$n.out" && \
     cmp -s "$LOGDIR/re_stock_$n.out" "$LOGDIR/re_jit_$n.out"; then
    pass "default repeat/JIT agreement n=$n (stock JIT == -joff == engine)"
  else
    fail "default repeat/JIT mismatch n=$n"
  fi
done

# ---------------------------------------------------------------------------
# 6. Custom guests: builds, generic-engine equality, isolated differential
# ---------------------------------------------------------------------------
echo "--- section 6: custom guests + genericity ---"
guest_vectors() {
  case "$1" in
    arith_phi) echo "-3 0 0.5 1 2 3 5 7 10 17 23 50 100 7.25 1000" ;;
    calls_recursion) echo "-3 0 0.5 1 2 3 5 7 10 17 23 40 50 100 1000" ;;
    calls_args) echo "-3 0 0.5 1 2 3 5 7 10 17 23 50 100 7.25 1000" ;;
    multiret) echo "-3 0 0.5 1 2 3 5 7 10 17 23 50 100 7.25 1000" ;;
    tables_gc) echo "-3 0 0.5 1 2 3 5 7 10 17 23 50 100 257" ;;
    recursion) echo "-3 0 0.5 1 2 3 5 7 10 12 17 23 50 100 200" ;;
    frames_gc) echo "-3 0 0.5 1 2 3 5 7 10 17 23 50 100" ;;
    deep_recursion) echo "-3 0 1 2 10 50 100 200 254" ;;
    toplevel_multi) echo "-3 -2 -1 0 1 2 3 5 17 100" ;;
  esac
}
guest_rep_vec() {
  case "$1" in
    arith_phi) echo 17 ;; calls_recursion) echo 10 ;; calls_args) echo 17 ;;
    multiret) echo 17 ;; tables_gc) echo 17 ;; recursion) echo 17 ;;
    frames_gc) echo 10 ;; deep_recursion) echo 100 ;;
    toplevel_multi) echo 2 ;;
  esac
}

ENGINE_SRC_SHA_BEFORE=$(sha256sum "$ROOT/v3/seed/vm_engine.c" "$ROOT/v3/seed/vm_engine.h" "$ROOT/v3/seed/vm_guest.h" "$ROOT/v3/seed/seed_main.c" "$ROOT/v3/kernel/"*.c "$ROOT/v3/kernel/"*.h "$ROOT/v3/seed/Makefile" | sha256sum | awk '{print $1}')
echo "engine_sources_sha256_before=$ENGINE_SRC_SHA_BEFORE"
> "$LOGDIR/custom_bin_hashes.txt"
> "$LOGDIR/custom_code_evidence.txt"
echo "default raw_text_sha256=$TEXT_SHA_1 normalized_code_sha256=$CODE_SHA_1 text_size=$TEXT_SIZE_1" >> "$LOGDIR/custom_code_evidence.txt"
for gname in $CUSTOM_GUESTS; do
  CDIR="$LOGDIR/custom/$gname"
  mkdir -p "$CDIR/iso"
  timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 \
    LUAJIT="$LUAJIT" SEED_GUEST="$GUESTS/$gname.lua" \
    SEED_GEN="$CDIR/generated.c" SEED_META="$CDIR/meta.txt" \
    SEED_BIN="$CDIR/lj3_seed" \
    "$BUILD_SH" >"$CDIR/build.log" 2>&1
  RC_CD=$?
  if [ "$RC_CD" -eq 0 ] && [ -x "$CDIR/lj3_seed" ]; then
    pass "custom guest $gname builds standalone via documented script"
  else
    fail "custom guest $gname build failed rc=$RC_CD"
    tail -20 "$CDIR/build.log"
    continue
  fi
  CUST_GEN_SHA=$(sha256sum "$CDIR/generated.c" | awk '{print $1}')
  DIRECT_SHA=$(sha256sum "$LOGDIR/gen_${gname}_1.c" | awk '{print $1}')
  if [ "$CUST_GEN_SHA" = "$DIRECT_SHA" ]; then
    pass "custom $gname build generated data matches direct generator"
  else
    fail "custom $gname build generated data differs from direct generator"
  fi
  if cmp -s "$CDIR/meta.txt" "$LOGDIR/gen_${gname}_1.meta"; then
    pass "custom $gname build meta matches direct generator"
  else
    fail "custom $gname build meta differs from direct generator"
  fi
  check_generated_is_data "$CDIR/generated.c" "built custom $gname"
  CUST_BIN_SHA=$(sha256sum "$CDIR/lj3_seed" | awk '{print $1}')
  CUST_TEXT_SHA=$(readelf -x .text "$CDIR/lj3_seed" 2>/dev/null | sha256sum | awk '{print $1}')
  CUST_CODE_SHA=$(disasm_sha "$CDIR/lj3_seed")
  CUST_TEXT_SIZE=$(text_size "$CDIR/lj3_seed")
  echo "$gname $CUST_BIN_SHA $CUST_CODE_SHA $CUST_TEXT_SIZE" >> "$LOGDIR/custom_bin_hashes.txt"
  echo "custom_${gname}_raw_text_sha256=$CUST_TEXT_SHA normalized_code_sha256=$CUST_CODE_SHA text_size=$CUST_TEXT_SIZE" >> "$LOGDIR/custom_code_evidence.txt"
  if [ "$CUST_BIN_SHA" != "$BIN_SHA_1" ]; then
    pass "custom $gname binary differs from default (guest data drives binary)"
  else
    fail "custom $gname binary identical to default (stale/hardcoded)"
  fi
  if [ "$CUST_CODE_SHA" = "$CODE_SHA_1" ] && [ "$CUST_TEXT_SIZE" = "$TEXT_SIZE_1" ]; then
    pass "custom $gname normalized engine+CLI disassembly and .text size=$CUST_TEXT_SIZE identical to default (same generic engine code)"
  else
    fail "custom $gname normalized engine+CLI disassembly/.text size differs from default (per-guest specialization; code=$CUST_CODE_SHA size=$CUST_TEXT_SIZE vs $CODE_SHA_1/$TEXT_SIZE_1)"
  fi
  # Standalone linkage/isolated audit for each custom binary.
  first_n=$(guest_vectors "$gname" | awk '{print $1}')
  timeout 30 env SEED_AUDIT_SKIP_RUN=0 bash "$AUDIT" "$CDIR/lj3_seed" -- "$first_n" >"$CDIR/audit.log" 2>&1
  AUDRC=$?
  if [ "$AUDRC" -eq 0 ]; then
    pass "custom $gname standalone linkage/isolated audit passed"
  else
    fail "custom $gname standalone linkage audit failed rc=$AUDRC"
    tail -20 "$CDIR/audit.log"
  fi
  # --dump-ir content/determinism.
  timeout 10 "$CDIR/lj3_seed" --dump-ir >"$CDIR/dump1.txt" 2>"$CDIR/dump1.err"
  DRC=$?
  timeout 10 "$CDIR/lj3_seed" --dump-ir >"$CDIR/dump2.txt" 2>"$CDIR/dump2.err"
  if [ "$DRC" -eq 0 ] && [ -s "$CDIR/dump1.txt" ] && cmp -s "$CDIR/dump1.txt" "$CDIR/dump2.txt" && [ ! -s "$CDIR/dump1.err" ]; then
    pass "custom $gname --dump-ir succeeds/deterministic"
  else
    fail "custom $gname --dump-ir failed/nondeterministic (rc=$DRC)"
  fi
  if grep -Eq '/workspace|wt_seed|v3/seed/verify' "$CDIR/dump1.txt"; then
    fail "custom $gname --dump-ir embeds repo path"
  else
    pass "custom $gname --dump-ir has no repo path"
  fi
  D_ok=1
  case "$gname" in
    calls_recursion|recursion|deep_recursion) grep -q 'CALL1' "$CDIR/dump1.txt" || D_ok=0 ;;
    calls_args|multiret) grep -q 'CALLM' "$CDIR/dump1.txt" && grep -q 'TUPLEGET' "$CDIR/dump1.txt" || D_ok=0 ;;
    tables_gc|frames_gc) grep -q 'NEWTABLE' "$CDIR/dump1.txt" && grep -q 'CONCAT' "$CDIR/dump1.txt" || D_ok=0 ;;
    arith_phi) grep -q 'MOD' "$CDIR/dump1.txt" && grep -q 'phi' "$CDIR/dump1.txt" || D_ok=0 ;;
    toplevel_multi) grep -q 'RETURN' "$CDIR/dump1.txt" && grep -q 'BR' "$CDIR/dump1.txt" || D_ok=0 ;;
  esac
  if [ "$D_ok" -eq 1 ]; then
    pass "custom $gname --dump-ir contains expected IR ops"
  else
    fail "custom $gname --dump-ir lacks expected IR ops"
  fi
  # Isolated differential vectors.
  cp "$CDIR/lj3_seed" "$CDIR/iso/seed"
  CV_OK=0; CV_TOTAL=0
  for n in $(guest_vectors "$gname"); do
    CV_TOTAL=$((CV_TOTAL + 1))
    timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUESTS/$gname.lua" "$n" >"$CDIR/stock_$n.out" 2>"$CDIR/stock_$n.err"
    RCS=$?
    (cd "$CDIR/iso" && timeout 20 env -i PATH=/nonexistent HOME="$CDIR/iso" TMPDIR="$CDIR/iso" ./seed "$n") >"$CDIR/seed_$n.out" 2>"$CDIR/seed_$n.err"
    RCE=$?
    if [ "$RCS" -ne 0 ] || [ "$RCE" -ne 0 ]; then
      fail "custom $gname n=$n failed rc stock=$RCS seed=$RCE"
      continue
    fi
    if ! cmp -s "$CDIR/stock_$n.out" "$CDIR/seed_$n.out"; then
      fail "custom $gname mismatch n=$n: stock=$(tr -d '\n' <"$CDIR/stock_$n.out") seed=$(tr -d '\n' <"$CDIR/seed_$n.out")"
      continue
    fi
    if [ -s "$CDIR/seed_$n.err" ]; then
      fail "custom $gname wrote stderr on valid n=$n"
      continue
    fi
    CV_OK=$((CV_OK + 1))
  done
  if [ "$CV_OK" -eq "$CV_TOTAL" ] && [ "$CV_TOTAL" -gt 0 ]; then
    pass "custom $gname all $CV_TOTAL isolated vectors match stock -joff"
  else
    fail "custom $gname vectors: only $CV_OK/$CV_TOTAL matched"
  fi
  # Stock JIT agreement for representative vector.
  rep=$(guest_rep_vec "$gname")
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUESTS/$gname.lua" "$rep" >"$CDIR/rep_joff.out" 2>/dev/null
  timeout 20 "$LUAJIT" "$ORACLE" "$GUESTS/$gname.lua" "$rep" >"$CDIR/rep_jit.out" 2>/dev/null
  (cd "$CDIR/iso" && timeout 20 env -i PATH=/nonexistent HOME="$CDIR/iso" TMPDIR="$CDIR/iso" ./seed "$rep") >"$CDIR/rep_seed.out" 2>/dev/null
  if cmp -s "$CDIR/rep_joff.out" "$CDIR/rep_jit.out" && cmp -s "$CDIR/rep_joff.out" "$CDIR/rep_seed.out"; then
    pass "custom $gname stock JIT == -joff == engine at n=$rep"
  else
    fail "custom $gname stock JIT/-joff/engine mismatch at n=$rep"
  fi
done
ENGINE_SRC_SHA_AFTER=$(sha256sum "$ROOT/v3/seed/vm_engine.c" "$ROOT/v3/seed/vm_engine.h" "$ROOT/v3/seed/vm_guest.h" "$ROOT/v3/seed/seed_main.c" "$ROOT/v3/kernel/"*.c "$ROOT/v3/kernel/"*.h "$ROOT/v3/seed/Makefile" | sha256sum | awk '{print $1}')
if [ "$ENGINE_SRC_SHA_BEFORE" = "$ENGINE_SRC_SHA_AFTER" ]; then
  pass "generic engine/kernel sources unchanged across all custom guest builds"
else
  fail "engine/kernel sources changed across custom guest builds"
fi
CUSTOM_TEXT_UNIQ=$(awk '{print $3}' "$LOGDIR/custom_bin_hashes.txt" | sort -u | wc -l)
CUSTOM_SIZE_UNIQ=$(awk '{print $4}' "$LOGDIR/custom_bin_hashes.txt" | sort -u | wc -l)
CUSTOM_BIN_UNIQ=$(awk '{print $2}' "$LOGDIR/custom_bin_hashes.txt" | sort -u | wc -l)
CUSTOM_COUNT=$(wc -l < "$LOGDIR/custom_bin_hashes.txt")
if [ "$CUSTOM_TEXT_UNIQ" -eq 1 ] && [ "$CUSTOM_SIZE_UNIQ" -eq 1 ] && [ "$CUSTOM_BIN_UNIQ" -eq "$CUSTOM_COUNT" ]; then
  pass "all $CUSTOM_COUNT custom binaries share identical normalized engine disassembly/.text size and distinct full binaries"
else
  fail "custom binaries genericity mismatch (code unique=$CUSTOM_TEXT_UNIQ, size unique=$CUSTOM_SIZE_UNIQ, bin unique=$CUSTOM_BIN_UNIQ/$CUSTOM_COUNT)"
fi

# Guest mutation: changing one literal must change data + output, same engine code.
MUT_DIR="$LOGDIR/custom/mutation"
mkdir -p "$MUT_DIR"
cp "$GUESTS/calls_args.lua" "$MUT_DIR/mutated.lua"
MUT_COUNT=$(grep -c 'acc = acc + 2' "$MUT_DIR/mutated.lua" || true)
if [ "$MUT_COUNT" -ne 1 ]; then
  fail "verifier mutation setup error: expected one site, got $MUT_COUNT"
else
  sed -i 's/acc = acc + 2/acc = acc + 4/' "$MUT_DIR/mutated.lua"
  if gen "$MUT_DIR/mutated.lua" "$MUT_DIR/direct.c" "$MUT_DIR/direct.meta" && \
     timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 \
       LUAJIT="$LUAJIT" SEED_GUEST="$MUT_DIR/mutated.lua" \
       SEED_GEN="$MUT_DIR/generated.c" SEED_BIN="$MUT_DIR/lj3_seed" \
       "$BUILD_SH" >"$MUT_DIR/build.log" 2>&1; then
    MUT_SHA=$(sha256sum "$MUT_DIR/generated.c" | awk '{print $1}')
    ORIG_SHA=$(sha256sum "$LOGDIR/gen_calls_args_1.c" | awk '{print $1}')
    MUT_TEXT=$(disasm_sha "$MUT_DIR/lj3_seed")
    MUT_SIZE=$(text_size "$MUT_DIR/lj3_seed")
    timeout 20 "$LUAJIT" -joff "$ORACLE" "$MUT_DIR/mutated.lua" 17 >"$MUT_DIR/stock17.out" 2>/dev/null
    timeout 20 "$MUT_DIR/lj3_seed" 17 >"$MUT_DIR/seed17.out" 2>"$MUT_DIR/seed17.err"
    timeout 20 "$LOGDIR/custom/calls_args/lj3_seed" 17 >"$MUT_DIR/orig17.out" 2>/dev/null
    if [ "$MUT_SHA" != "$ORIG_SHA" ] && [ "$MUT_TEXT" = "$CODE_SHA_1" ] && [ "$MUT_SIZE" = "$TEXT_SIZE_1" ] && \
       cmp -s "$MUT_DIR/stock17.out" "$MUT_DIR/seed17.out" && \
       ! cmp -s "$MUT_DIR/orig17.out" "$MUT_DIR/seed17.out"; then
      pass "mutated guest changes data/output (oracle match) while normalized engine disassembly/.text size are unchanged"
    else
      fail "mutation genericity failed (data_changed=$([ "$MUT_SHA" != "$ORIG_SHA" ] && echo y || echo n) code_same=$([ "$MUT_TEXT" = "$CODE_SHA_1" ] && echo y || echo n) size_same=$([ "$MUT_SIZE" = "$TEXT_SIZE_1" ] && echo y || echo n) out_changed=$(! cmp -s "$MUT_DIR/orig17.out" "$MUT_DIR/seed17.out" && echo y || echo n))"
    fi
  else
    fail "mutated guest build failed"
    tail -20 "$MUT_DIR/build.log" 2>/dev/null || true
  fi
fi

# ---------------------------------------------------------------------------
# 7. GC stress/live-zero/roots/call/multi-return stats
# ---------------------------------------------------------------------------
echo "--- section 7: GC stress + VM call/multi-return stats ---"
# Normal (non-stress) --gc-stats path: zero live/roots after forced collect,
# and VM stats demonstrate primary guest calls/recursion/multi-returns ran.
timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" 17 >"$LOGDIR/normal_stock_17.out" 2>/dev/null
timeout 20 "$BIN" --gc-stats 17 >"$LOGDIR/normal_seed_17.out" 2>"$LOGDIR/normal_seed_17.err"
NR17=$?
NLO=$(stat_val "$LOGDIR/normal_seed_17.err" live_objects); NLB=$(stat_val "$LOGDIR/normal_seed_17.err" live_bytes)
NRF=$(stat_val "$LOGDIR/normal_seed_17.err" root_frames); NTR=$(stat_val "$LOGDIR/normal_seed_17.err" temp_roots)
NGS=$(stat_val "$LOGDIR/normal_seed_17.err" gc_stress); NMR=$(stat_val "$LOGDIR/normal_seed_17.err" vm_multi_returns)
NZR=$(stat_val "$LOGDIR/normal_seed_17.err" vm_zero_returns); NMV=$(stat_val "$LOGDIR/normal_seed_17.err" vm_max_return_values)
NMD=$(stat_val "$LOGDIR/normal_seed_17.err" vm_max_depth)
if [ "$NR17" -eq 0 ] && cmp -s "$LOGDIR/normal_stock_17.out" "$LOGDIR/normal_seed_17.out" && \
   [ "$NLO" = "0" ] && [ "$NLB" = "0" ] && [ "$NRF" = "0" ] && [ "$NTR" = "0" ] && \
   [ "$NGS" = "0" ] && [ -n "$NMR" ] && [ "$NMR" -gt 0 ] && \
   [ -n "$NZR" ] && [ "$NZR" -gt 0 ] && [ -n "$NMV" ] && [ "$NMV" -ge 3 ] && \
   [ -n "$NMD" ] && [ "$NMD" -ge 2 ]; then
  pass "normal --gc-stats 17 matches stock, live=0 roots=0 stress=0, multi/zero returns and depth observed"
else
  fail "normal --gc-stats 17 unexpected: rc=$NR17 live=$NLO/$NLB roots=$NRF/$NTR stress=$NGS multi=$NMR zero=$NZR maxret=$NMV maxdepth=$NMD"
fi
echo "normal17_stats: $(grep 'lj3_seed: stats' "$LOGDIR/normal_seed_17.err" | tail -1)" >> "$LOGDIR/stress_stats.txt"
for sn in 0 1 2 17 50 100; do
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" "$sn" >"$LOGDIR/stress_stock_$sn.out" 2>/dev/null
  timeout 60 "$BIN" --stress --gc-stats "$sn" >"$LOGDIR/stress_seed_$sn.out" 2>"$LOGDIR/stress_seed_$sn.err"
  RCE=$?
  if [ "$RCE" -ne 0 ]; then fail "default GC stress n=$sn failed rc=$RCE"; continue; fi
  if cmp -s "$LOGDIR/stress_stock_$sn.out" "$LOGDIR/stress_seed_$sn.out"; then
    pass "default GC stress n=$sn matches stock"
  else
    fail "default GC stress n=$sn output mismatch"
  fi
  if grep -q 'lj3_seed: stats' "$LOGDIR/stress_seed_$sn.err"; then
    pass "default GC stress n=$sn emits stats line"
  else
    fail "default GC stress n=$sn missing stats line"
  fi
  check_zero_stats "default stress n=$sn" "$LOGDIR/stress_seed_$sn.err"
  echo "stress_n=$sn $(grep 'lj3_seed: stats' "$LOGDIR/stress_seed_$sn.err" | tail -1)" >> "$LOGDIR/stress_stats.txt"
done
# Repeats: n=33 x4 and n=1000 x2.
timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" 33 >"$LOGDIR/repeat_stock.out" 2>/dev/null
timeout 60 "$BIN" --repeat 4 --gc-stats 33 >"$LOGDIR/repeat_seed.out" 2>"$LOGDIR/repeat_seed.err"
RCREP=$?
if [ "$RCREP" -eq 0 ] && cmp -s "$LOGDIR/repeat_stock.out" "$LOGDIR/repeat_seed.out"; then
  pass "default repeat n=33 x4 matches stock"
else
  fail "default repeat n=33 x4 failed/mismatch rc=$RCREP"
fi
check_zero_stats "default repeat n=33 x4" "$LOGDIR/repeat_seed.err" 0
timeout 30 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" 1000 >"$LOGDIR/repeat1000_stock.out" 2>/dev/null
timeout 90 "$BIN" --repeat 2 --gc-stats 1000 >"$LOGDIR/repeat1000_seed.out" 2>"$LOGDIR/repeat1000_seed.err"
RCR2=$?
if [ "$RCR2" -eq 0 ] && cmp -s "$LOGDIR/repeat1000_stock.out" "$LOGDIR/repeat1000_seed.out"; then
  pass "default large n=1000 x2 matches stock"
else
  fail "default large n=1000 x2 failed/mismatch rc=$RCR2"
fi
check_zero_stats "default repeat n=1000 x2" "$LOGDIR/repeat1000_seed.err" 0
echo "repeat1000_stats: $(grep 'lj3_seed: stats' "$LOGDIR/repeat1000_seed.err" | tail -1)" >> "$LOGDIR/stress_stats.txt"

# Custom stress on call/frame/multi-return/tables/strings/GC guests.
stress_custom() { # stress_custom <gname> <n> <repeat>
  local gname="$1" sn="$2" rep="$3"
  local CDIR="$LOGDIR/custom/$gname"
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUESTS/$gname.lua" "$sn" >"$CDIR/stress_stock_$sn.out" 2>/dev/null
  timeout 90 "$CDIR/lj3_seed" --stress --repeat "$rep" --gc-stats "$sn" >"$CDIR/stress_seed_$sn.out" 2>"$CDIR/stress_seed_$sn.err"
  local rc=$?
  if [ "$rc" -eq 0 ] && cmp -s "$CDIR/stress_stock_$sn.out" "$CDIR/stress_seed_$sn.out"; then
    pass "custom $gname GC stress n=$sn x$rep matches stock"
  else
    fail "custom $gname GC stress n=$sn x$rep failed/mismatch rc=$rc"
  fi
  check_zero_stats "custom $gname stress n=$sn" "$CDIR/stress_seed_$sn.err"
  echo "custom_${gname}_stress_n=${sn} $(grep 'lj3_seed: stats' "$CDIR/stress_seed_$sn.err" | tail -1)" >> "$LOGDIR/stress_stats.txt"
}
stress_custom frames_gc 17 4
stress_custom frames_gc 50 2
stress_custom tables_gc 17 4
stress_custom tables_gc 50 2
stress_custom multiret 17 4
stress_custom calls_recursion 17 4
stress_custom calls_args 17 4
stress_custom recursion 17 4
stress_custom toplevel_multi -2 2
stress_custom toplevel_multi 2 4
TM_NEG_STATS="$LOGDIR/custom/toplevel_multi/stress_seed_-2.err"
TM_POS_STATS="$LOGDIR/custom/toplevel_multi/stress_seed_2.err"
TM_ZR=$(stat_val "$TM_NEG_STATS" vm_zero_returns); TM_MV=$(stat_val "$TM_POS_STATS" vm_max_return_values)
TM_MR=$(stat_val "$TM_POS_STATS" vm_multi_returns)
if [ -n "$TM_ZR" ] && [ "$TM_ZR" -gt 0 ] && [ -n "$TM_MR" ] && [ "$TM_MR" -gt 0 ] && \
   [ -n "$TM_MV" ] && [ "$TM_MV" -eq 4 ]; then
  pass "toplevel_multi VM stats show zero-return and 4-value top-level multi-return"
else
  fail "toplevel_multi VM stats missing zero/4-return activity: zero=$TM_ZR multi=$TM_MR maxret=$TM_MV"
fi
# Verify VM stats prove calls/multi-returns/frames actually executed.
MR_STATS="$LOGDIR/custom/multiret/stress_seed_17.err"
MR_ZR=$(stat_val "$MR_STATS" vm_zero_returns); MR_MR=$(stat_val "$MR_STATS" vm_multi_returns)
MR_MV=$(stat_val "$MR_STATS" vm_max_return_values); MR_C=$(stat_val "$MR_STATS" vm_calls)
MR_D=$(stat_val "$MR_STATS" vm_max_depth)
if [ -n "$MR_ZR" ] && [ "$MR_ZR" -gt 0 ] && [ -n "$MR_MR" ] && [ "$MR_MR" -gt 0 ] && \
   [ -n "$MR_MV" ] && [ "$MR_MV" -ge 3 ] && [ -n "$MR_C" ] && [ "$MR_C" -gt 0 ] && \
   [ -n "$MR_D" ] && [ "$MR_D" -ge 2 ]; then
  pass "multiret VM stats show calls, 0/multi returns, max_return_values>=3, depth>=2"
else
  fail "multiret VM stats missing expected call/multi-return activity: $(grep 'lj3_seed: stats' "$MR_STATS" | tail -1)"
fi
FG_STATS="$LOGDIR/custom/frames_gc/stress_seed_17.err"
FG_C=$(stat_val "$FG_STATS" vm_calls); FG_D=$(stat_val "$FG_STATS" vm_max_depth)
FG_R=$(stat_val "$FG_STATS" vm_returns); FG_M=$(stat_val "$FG_STATS" vm_multi_returns)
if [ -n "$FG_C" ] && [ "$FG_C" -gt 0 ] && [ -n "$FG_D" ] && [ "$FG_D" -ge 2 ] && \
   [ -n "$FG_R" ] && [ "$FG_R" -ge 2 ] && [ -n "$FG_M" ] && [ "$FG_M" -gt 0 ]; then
  pass "frames_gc VM stats show recursive calls, depth>=2, multi-returns"
else
  fail "frames_gc VM stats missing call-frame/return activity"
fi

# ---------------------------------------------------------------------------
# 8. Recursion/call-depth limit behavior (documented 256-frame limit)
# ---------------------------------------------------------------------------
echo "--- section 8: recursion/call-depth limit ---"
REC_BIN="$LOGDIR/custom/recursion/lj3_seed"
DEEP_BIN="$LOGDIR/custom/deep_recursion/lj3_seed"
# Within limit edge n=254 should match stock (entry frame + 255 down frames = 256).
timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUESTS/deep_recursion.lua" 254 >"$LOGDIR/deep_stock_254.out" 2>/dev/null
timeout 60 "$DEEP_BIN" --stress --repeat 1 --gc-stats 254 >"$LOGDIR/deep_seed_254.out" 2>"$LOGDIR/deep_seed_254.err"
DR254=$?
if [ "$DR254" -eq 0 ] && cmp -s "$LOGDIR/deep_stock_254.out" "$LOGDIR/deep_seed_254.out"; then
  pass "deep recursion at documented max-frame boundary n=254 matches stock"
else
  fail "deep recursion n=254 failed/mismatch rc=$DR254"
fi
check_zero_stats "deep recursion n=254" "$LOGDIR/deep_seed_254.err"
D254_MAX=$(stat_val "$LOGDIR/deep_seed_254.err" vm_max_depth)
D254_FP=$(stat_val "$LOGDIR/deep_seed_254.err" vm_frames_pushed)
if [ "$D254_MAX" = "256" ] && [ "$D254_FP" = "256" ]; then
  pass "deep recursion n=254 reaches documented 256 guest-frame boundary (max_depth=256 frames_pushed=256)"
else
  fail "deep recursion n=254 boundary stats unexpected: max_depth=$D254_MAX frames_pushed=$D254_FP (want 256/256)"
fi
# Over limit n=255 must fail cleanly with documented max-frame runtime error.
for dn in 255 1000 20000; do
  timeout 30 "$DEEP_BIN" "$dn" >"$LOGDIR/deep_over_$dn.out" 2>"$LOGDIR/deep_over_$dn.err"
  DR=$?
  if [ "$DR" -eq 2 ] && [ ! -s "$LOGDIR/deep_over_$dn.out" ] && \
     grep -q 'lj3_seed: runtime error: guest call depth exceeded' "$LOGDIR/deep_over_$dn.err" && \
     ! grep -Eqi 'AddressSanitizer|Segmentation|assert' "$LOGDIR/deep_over_$dn.err"; then
    pass "deep recursion n=$dn cleanly hits documented frame limit (rc=2, exact runtime error, no stdout/crash)"
  else
    fail "deep recursion n=$dn bad limit behavior rc=$DR: $(head -2 "$LOGDIR/deep_over_$dn.err" 2>/dev/null)"
  fi
done
# recursion guest over limit n=255 also clean runtime error.
timeout 30 "$REC_BIN" 255 >"$LOGDIR/rec_over_255.out" 2>"$LOGDIR/rec_over_255.err"
ROR=$?
if [ "$ROR" -eq 2 ] && [ ! -s "$LOGDIR/rec_over_255.out" ] && \
   grep -q 'lj3_seed: runtime error: guest call depth exceeded' "$LOGDIR/rec_over_255.err"; then
  pass "custom recursion n=255 cleanly errors at exact frame limit (rc=2, no stdout)"
else
  fail "custom recursion n=255 bad limit behavior rc=$ROR: $(head -2 "$LOGDIR/rec_over_255.err" 2>/dev/null)"
fi
# Stock deep recursion succeeds at 255/1000 (documented divergence due fixed frame limit).
timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUESTS/deep_recursion.lua" 1000 >"$LOGDIR/deep_stock_1000.out" 2>"$LOGDIR/deep_stock_1000.err"
echo "stock_deep_1000_rc=$? out=$(tr -d '\n' < "$LOGDIR/deep_stock_1000.out" 2>/dev/null)"
echo "engine_deep_255_err=$(head -1 "$LOGDIR/deep_over_255.err" 2>/dev/null)"
echo "engine_deep_254_stats=$(grep 'lj3_seed: stats' "$LOGDIR/deep_seed_254.err" | tail -1)"

# ---------------------------------------------------------------------------
# 9. ASan/UBSan/LSan builds and stress/custom/error-path tests
# ---------------------------------------------------------------------------
echo "--- section 9: ASan/UBSan/LSan ---"
ASAN_DIR="$LOGDIR/asan"
mkdir -p "$ASAN_DIR"
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 SEED_ASAN=1 \
  LUAJIT="$LUAJIT" SEED_GEN="$ASAN_DIR/generated.c" \
  SEED_BIN="$ASAN_DIR/lj3_seed_asan" \
  "$BUILD_SH" >"$ASAN_DIR/build.log" 2>&1
RCAS=$?
if [ "$RCAS" -eq 0 ] && [ -x "$ASAN_DIR/lj3_seed_asan" ]; then
  pass "ASan+UBSan default seed build succeeded"
else
  fail "ASan+UBSan default seed build failed rc=$RCAS"
  tail -30 "$ASAN_DIR/build.log"
fi
if [ -x "$ASAN_DIR/lj3_seed_asan" ]; then
  if sha256sum "$ASAN_DIR/generated.c" | awk '{print $1}' | grep -qx "$GEN_SHA_1"; then
    pass "ASan build generated data equals normal generated data"
  else
    fail "ASan build generated data differs"
  fi
  if ldd "$ASAN_DIR/lj3_seed_asan" 2>&1 | grep -Eqi 'luajit|liblua'; then
    fail "ASan seed links libluajit/liblua"
  else
    pass "ASan seed has no libluajit/liblua linkage"
  fi
  SAN_ENV="ASAN_OPTIONS=detect_leaks=1:abort_on_error=1:detect_stack_use_after_return=1 UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1"
  for an in 0 1 17 50 100; do
    timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" "$an" >"$ASAN_DIR/stock_$an.out" 2>/dev/null
    timeout 60 env $SAN_ENV "$ASAN_DIR/lj3_seed_asan" "$an" >"$ASAN_DIR/seed_$an.out" 2>"$ASAN_DIR/seed_$an.err"
    RCA=$?
    if [ "$RCA" -ne 0 ] || ! cmp -s "$ASAN_DIR/stock_$an.out" "$ASAN_DIR/seed_$an.out"; then
      fail "ASan/UBSan vector n=$an failed rc=$RCA or mismatch"
      head -10 "$ASAN_DIR/seed_$an.err"
    elif sanitizer_diag "$ASAN_DIR/seed_$an.err"; then
      fail "ASan/UBSan diagnostic n=$an: $(head -3 "$ASAN_DIR/seed_$an.err")"
    else
      pass "ASan/UBSan vector n=$an clean and matches stock"
    fi
  done
  for sn in 17 50; do
    timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" "$sn" >"$ASAN_DIR/stress_stock_$sn.out" 2>/dev/null
    timeout 150 env $SAN_ENV "$ASAN_DIR/lj3_seed_asan" --stress --repeat 4 --gc-stats "$sn" \
      >"$ASAN_DIR/stress_$sn.out" 2>"$ASAN_DIR/stress_$sn.err"
    RCA=$?
    if [ "$RCA" -eq 0 ] && cmp -s "$ASAN_DIR/stress_stock_$sn.out" "$ASAN_DIR/stress_$sn.out" && \
       grep -q 'live_objects=0' "$ASAN_DIR/stress_$sn.err" && \
       grep -q 'live_bytes=0' "$ASAN_DIR/stress_$sn.err" && \
       ! sanitizer_diag "$ASAN_DIR/stress_$sn.err"; then
      pass "ASan/UBSan default GC stress n=$sn clean matches stock live=0"
    else
      fail "ASan/UBSan default GC stress n=$sn failed rc=$RCA mismatch/leak/sanitizer"
      head -10 "$ASAN_DIR/stress_$sn.err"
    fi
  done
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" 33 >"$ASAN_DIR/repeat_stock.out" 2>/dev/null
  timeout 150 env $SAN_ENV "$ASAN_DIR/lj3_seed_asan" --repeat 3 --gc-stats 33 \
    >"$ASAN_DIR/repeat_seed.out" 2>"$ASAN_DIR/repeat_seed.err"
  RCA=$?
  if [ "$RCA" -eq 0 ] && cmp -s "$ASAN_DIR/repeat_stock.out" "$ASAN_DIR/repeat_seed.out" && \
     grep -q 'live_objects=0' "$ASAN_DIR/repeat_seed.err" && \
     ! sanitizer_diag "$ASAN_DIR/repeat_seed.err"; then
    pass "ASan/UBSan default repeat n=33 x3 clean"
  else
    fail "ASan/UBSan default repeat n=33 failed rc=$RCA"
    head -10 "$ASAN_DIR/repeat_seed.err"
  fi
fi

asan_custom() { # asan_custom <gname> <n>
  local gname="$1" sn="$2"
  local AD="$ASAN_DIR/$gname"
  mkdir -p "$AD"
  timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 SEED_ASAN=1 \
    LUAJIT="$LUAJIT" SEED_GUEST="$GUESTS/$gname.lua" \
    SEED_GEN="$AD/generated.c" SEED_BIN="$AD/lj3_seed_asan" \
    "$BUILD_SH" >"$AD/build.log" 2>&1
  local rc=$?
  if [ "$rc" -ne 0 ] || [ ! -x "$AD/lj3_seed_asan" ]; then
    fail "ASan custom $gname build failed rc=$rc"
    tail -20 "$AD/build.log"
    return
  fi
  pass "ASan custom $gname build succeeded"
  if ldd "$AD/lj3_seed_asan" 2>&1 | grep -Eqi 'luajit|liblua'; then
    fail "ASan custom $gname links libluajit/liblua"
  fi
  local SAN_ENV="ASAN_OPTIONS=detect_leaks=1:abort_on_error=1:detect_stack_use_after_return=1 UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1"
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUESTS/$gname.lua" "$sn" >"$AD/stock.out" 2>/dev/null
  timeout 150 env $SAN_ENV "$AD/lj3_seed_asan" --stress --repeat 4 --gc-stats "$sn" \
    >"$AD/seed.out" 2>"$AD/seed.err"
  rc=$?
  if [ "$rc" -eq 0 ] && cmp -s "$AD/stock.out" "$AD/seed.out" && \
     grep -q 'live_objects=0' "$AD/seed.err" && grep -q 'live_bytes=0' "$AD/seed.err" && \
     grep -q 'root_frames=0' "$AD/seed.err" && \
     ! sanitizer_diag "$AD/seed.err"; then
    pass "ASan/UBSan/LSan custom $gname stress n=$sn clean matches stock live=0"
  else
    fail "ASan/UBSan/LSan custom $gname stress n=$sn failed rc=$rc"
    head -15 "$AD/seed.err"
  fi
}
asan_custom frames_gc 17
asan_custom multiret 17
asan_custom tables_gc 17
asan_custom calls_args 17
asan_custom deep_recursion 17
# ASan error-path cleanup at frame limit (should not leak frames/const pool).
if [ -x "$ASAN_DIR/deep_recursion/lj3_seed_asan" ]; then
  SAN_ENV="ASAN_OPTIONS=detect_leaks=1:abort_on_error=1:detect_stack_use_after_return=1 UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1"
  timeout 60 env $SAN_ENV "$ASAN_DIR/deep_recursion/lj3_seed_asan" 255 >"$ASAN_DIR/deep_over.out" 2>"$ASAN_DIR/deep_over.err"
  DOR=$?
  if [ "$DOR" -eq 2 ] && [ ! -s "$ASAN_DIR/deep_over.out" ] && \
     ! sanitizer_diag "$ASAN_DIR/deep_over.err" && \
     grep -q 'lj3_seed: runtime error: guest call depth exceeded' "$ASAN_DIR/deep_over.err"; then
    pass "ASan/LSan deep recursion error path n=255 clean (no leak/UB; exact engine error preserved)"
  else
    fail "ASan/LSan deep recursion error path bad rc=$DOR: $(head -5 "$ASAN_DIR/deep_over.err")"
  fi
else
  fail "ASan deep_recursion build missing for error-path test"
fi

# ---------------------------------------------------------------------------
# 10. Negative CLI/runtime, source/scope/docs audit
# ---------------------------------------------------------------------------
echo "--- section 10: CLI/runtime negative + source/docs audit ---"
expect_cli_reject() {
  local label="$1"; shift
  timeout 5 "$BIN" "$@" >"$LOGDIR/cli_${label}.out" 2>"$LOGDIR/cli_${label}.err"
  local rc=$?
  if [ "$rc" -eq 0 ]; then fail "CLI accepted invalid input: $label args=$*"; return; fi
  if [ -s "$LOGDIR/cli_${label}.out" ]; then fail "CLI rejection wrote stdout: $label"; return; fi
  if [ ! -s "$LOGDIR/cli_${label}.err" ]; then fail "CLI rejection emitted no diagnostic: $label"; return; fi
  if grep -Eqi 'AddressSanitizer|Segmentation|assert' "$LOGDIR/cli_${label}.err"; then fail "CLI rejection crashed/asserted: $label"; return; fi
  pass "CLI rejects $label cleanly (rc=$rc, stderr diagnostic, no stdout)"
}
expect_cli_reject noargs
expect_cli_reject nonnumeric notanumber
expect_cli_reject nan nan
expect_cli_reject inf inf
expect_cli_reject neginf -inf
expect_cli_reject overflow 1e999
expect_cli_reject hex 0x10
expect_cli_reject extra 1 2
expect_cli_reject unknownopt --bogus 1
expect_cli_reject repeat_missing --repeat
expect_cli_reject repeat_zero --repeat 0 1
expect_cli_reject repeat_neg --repeat -1 1
expect_cli_reject repeat_big --repeat 1000001 1
expect_cli_reject repeat_alpha --repeat abc 1
expect_cli_reject stress_no_n --stress
expect_cli_reject gcstats_no_n --gc-stats
expect_cli_reject dump_with_n --dump-ir 1
expect_cli_reject dump_with_stress --dump-ir --stress
if timeout 5 "$BIN" --help >"$LOGDIR/cli_help.out" 2>"$LOGDIR/cli_help.err" && grep -q 'usage:' "$LOGDIR/cli_help.out"; then
  pass "CLI --help prints usage rc=0"
else
  fail "CLI --help failed"
fi
if timeout 5 "$BIN" -h >"$LOGDIR/cli_h.out" 2>"$LOGDIR/cli_h.err" && grep -q 'usage:' "$LOGDIR/cli_h.out"; then
  pass "CLI -h prints usage rc=0"
else
  fail "CLI -h failed"
fi
for form in "+5" ".5" "1e2" "-0" "2."; do
  timeout 10 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" "$form" >"$LOGDIR/cli_v_stock.out" 2>"$LOGDIR/cli_v_stock.err"
  RCS=$?
  timeout 10 "$BIN" "$form" >"$LOGDIR/cli_v_seed.out" 2>"$LOGDIR/cli_v_seed.err"
  RCE=$?
  if [ "$RCS" -eq 0 ] && [ "$RCE" -eq 0 ] && cmp -s "$LOGDIR/cli_v_stock.out" "$LOGDIR/cli_v_seed.out"; then
    pass "CLI decimal form $form matches stock oracle"
  else
    fail "CLI decimal form $form: stock_rc=$RCS seed_rc=$RCE stock=$(cat "$LOGDIR/cli_v_stock.out" 2>/dev/null) seed=$(cat "$LOGDIR/cli_v_seed.out" 2>/dev/null)"
  fi
done
if timeout 20 "$BIN" 17 --stress --gc-stats >"$LOGDIR/cli_flags.out" 2>"$LOGDIR/cli_flags.err" && \
   cmp -s "$LOGDIR/cli_flags.out" "$LOGDIR/re_stock_17.out"; then
  pass "CLI option ordering after n works and matches stock"
else
  fail "CLI option ordering after n failed"
fi
if timeout 30 "$BIN" --stress --repeat 2 --gc-stats 17 >"$LOGDIR/cli_flags_before.out" 2>"$LOGDIR/cli_flags_before.err" && \
   cmp -s "$LOGDIR/cli_flags_before.out" "$LOGDIR/re_stock_17.out"; then
  pass "CLI options before n (--stress --repeat 2 --gc-stats 17) match stock"
else
  fail "CLI options before n failed"
fi
check_zero_stats "CLI options before n stress" "$LOGDIR/cli_flags_before.err" 1
if timeout 20 "$BIN" --repeat 2 5 >"$LOGDIR/cli_rep.out" 2>"$LOGDIR/cli_rep.err" && \
   timeout 10 "$LUAJIT" -joff "$ORACLE" "$GUEST_SRC" 5 >"$LOGDIR/cli_rep_stock.out" && \
   cmp -s "$LOGDIR/cli_rep.out" "$LOGDIR/cli_rep_stock.out"; then
  pass "CLI --repeat 2 n=5 matches stock"
else
  fail "CLI --repeat 2 n=5 failed"
fi
# --dump-ir alone deterministic and non-empty.
timeout 10 "$BIN" --dump-ir >"$LOGDIR/default_dump1.txt" 2>"$LOGDIR/default_dump1.err"
DDRC=$?
timeout 10 "$BIN" --dump-ir >"$LOGDIR/default_dump2.txt" 2>"$LOGDIR/default_dump2.err"
if [ "$DDRC" -eq 0 ] && [ -s "$LOGDIR/default_dump1.txt" ] && \
   cmp -s "$LOGDIR/default_dump1.txt" "$LOGDIR/default_dump2.txt" && \
   [ ! -s "$LOGDIR/default_dump1.err" ] && grep -q 'VM_OP\|CALL\|CLOSURE\|program version' "$LOGDIR/default_dump1.txt"; then
  pass "CLI --dump-ir alone deterministic and shows program IR"
else
  fail "CLI --dump-ir alone failed/empty/nondeterministic"
fi
# Runtime contract: multi-return entry prints tab-separated scalars matching
# stock Lua print (docs section 5); non-scalar table result rejected cleanly.
TWO_DIR="$LOGDIR/custom/two_return"
mkdir -p "$TWO_DIR"
printf 'return function(n) return n, n + 1 end\n' > "$TWO_DIR/two.lua"
if gen "$TWO_DIR/two.lua" "$TWO_DIR/direct.c" && \
   timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 \
     LUAJIT="$LUAJIT" SEED_GUEST="$TWO_DIR/two.lua" \
     SEED_GEN="$TWO_DIR/generated.c" SEED_BIN="$TWO_DIR/lj3_seed" \
     "$BUILD_SH" >"$TWO_DIR/build.log" 2>&1; then
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$TWO_DIR/two.lua" 5 >"$TWO_DIR/stock.out" 2>"$TWO_DIR/stock.err"
  timeout 20 "$TWO_DIR/lj3_seed" 5 >"$TWO_DIR/out" 2>"$TWO_DIR/err"
  TRC=$?
  if [ "$TRC" -eq 0 ] && cmp -s "$TWO_DIR/stock.out" "$TWO_DIR/out" && \
     [ ! -s "$TWO_DIR/err" ] && grep -q $'\t' "$TWO_DIR/out"; then
    pass "entry returning 2 values prints tab-separated scalars matching stock print (rc=0)"
  else
    fail "entry returning 2 values unexpected behavior rc=$TRC stock/seed mismatch or bad stderr: $(head -1 "$TWO_DIR/err")"
  fi
else
  fail "entry returning 2 values build failed (documented supported contract)"
fi
RET_TABLE_DIR="$LOGDIR/custom/ret_table"
mkdir -p "$RET_TABLE_DIR"
printf 'return function(n) return {n} end\n' > "$RET_TABLE_DIR/ret_table.lua"
if gen "$RET_TABLE_DIR/ret_table.lua" "$RET_TABLE_DIR/direct.c" && \
   timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 \
     LUAJIT="$LUAJIT" SEED_GUEST="$RET_TABLE_DIR/ret_table.lua" \
     SEED_GEN="$RET_TABLE_DIR/generated.c" SEED_BIN="$RET_TABLE_DIR/lj3_seed" \
     "$BUILD_SH" >"$RET_TABLE_DIR/build.log" 2>&1; then
  timeout 10 "$RET_TABLE_DIR/lj3_seed" 5 >"$RET_TABLE_DIR/out" 2>"$RET_TABLE_DIR/err"
  RTRC=$?
  if [ "$RTRC" -eq 3 ] && [ ! -s "$RET_TABLE_DIR/out" ] && \
     grep -q 'not a printable scalar' "$RET_TABLE_DIR/err"; then
    pass "entry returning table rejected cleanly by CLI (rc=3, diagnostic, no stdout)"
  else
    fail "entry returning table unexpected behavior rc=$RTRC err=$(head -1 "$RET_TABLE_DIR/err")"
  fi
else
  fail "entry returning table build failed"
fi

# Source audit: runtime files include no host LuaJIT headers/symbols/spawn.
RUNTIME_FILES="$ROOT/v3/kernel/kabi.h $ROOT/v3/kernel/kinternal.h $ROOT/v3/kernel/kops.c $ROOT/v3/kernel/kstate.c $ROOT/v3/kernel/kstr.c $ROOT/v3/kernel/ktab.c $ROOT/v3/kernel/kfunc.c $ROOT/v3/seed/vm_guest.h $ROOT/v3/seed/vm_engine.h $ROOT/v3/seed/vm_engine.c $ROOT/v3/seed/seed_main.c"
if grep -Eq '#include[[:space:]]*["<](lua\.h|lauxlib\.h|lualib\.h|lj_[A-Za-z0-9_]*\.h)' $RUNTIME_FILES; then
  fail "runtime kernel/engine sources include host LuaJIT headers"
else
  pass "runtime kernel/engine sources include no host LuaJIT headers"
fi
if grep -Eq '(^|[^A-Za-z0-9_])(lua_|luaL_|luaJIT_|lj_[A-Za-z0-9_]*)' $RUNTIME_FILES; then
  fail "runtime kernel/engine sources reference host LuaJIT symbols"
  grep -En '(lua_|luaL_|luaJIT_|lj_)' $RUNTIME_FILES | head -10 || true
else
  pass "runtime kernel/engine sources reference no host LuaJIT symbols"
fi
SPAWN_RE='(^|[^A-Za-z0-9_])(system|popen|execl|execle|execlp|execv|execve|execvp|execvpe|fork|vfork|posix_spawn|dlopen|dlsym)[[:space:]]*\('
if grep -En "$SPAWN_RE" $RUNTIME_FILES; then
  fail "runtime kernel/engine sources call spawn/dlopen API"
else
  pass "runtime kernel/engine sources call no spawn/dlopen APIs"
fi
# Check generated data is data only.
if grep -q 'goto \|printf(\|puts(\|k_add(\|k_table_set(' "$DEFAULT_GEN"; then
  fail "built generated data contains C code/kernel calls"
else
  pass "built generated data contains no C body/kernel calls/output"
fi
if grep -q 'const VmProgram lj3_seed_program' "$DEFAULT_GEN" && grep -q 'VM_OP_' "$DEFAULT_GEN"; then
  pass "built generated data has VmProgram tables/opcode data"
else
  fail "built generated data lacks VmProgram/opcode data"
fi
# Generic engine dispatch markers and kernel GC/root markers.
if grep -Eq 'switch[[:space:]]*\([[:space:]]*op[[:space:]]*\)' "$ROOT/v3/seed/vm_engine.c" && \
   grep -q 'VM_OP_CALL1' "$ROOT/v3/seed/vm_engine.c" && \
   grep -q 'VM_OP_CALLM' "$ROOT/v3/seed/vm_engine.c" && \
   grep -q 'VM_OP_RETURN' "$ROOT/v3/seed/vm_engine.c" && \
   grep -q 'VM_OP_TUPLEGET' "$ROOT/v3/seed/vm_engine.c"; then
  pass "generic engine source has opcode switch dispatch for calls/returns/tuples"
else
  fail "generic engine dispatch markers missing"
fi
if grep -q 'goto B' "$ROOT/v3/seed/vm_engine.c" || grep -q 'lj3_seed_guest' "$ROOT/v3/seed/vm_engine.c"; then
  fail "engine source contains per-guest CFG/function markers"
else
  pass "engine source has no per-guest CFG/function markers"
fi
if grep -q 'k_frame_enter' "$ROOT/v3/seed/vm_engine.c" && \
   grep -q 'k_gc_collect' "$ROOT/v3/kernel/kstate.c" && \
   grep -q 'k_gc_maybe' "$ROOT/v3/kernel/kstate.c" && \
   grep -q 'k_roots_push' "$ROOT/v3/kernel/kstate.c" && \
   grep -q 'K_OBJ_FUNC' "$ROOT/v3/kernel/kstate.c" && \
   grep -q 'K_OBJ_CELL' "$ROOT/v3/kernel/kstate.c" && \
   grep -q 'K_OBJ_TUPLE' "$ROOT/v3/kernel/kstate.c"; then
  pass "kernel/engine have root frames, mark-sweep GC, and cell/closure/tuple tracing"
else
  fail "kernel/engine GC/root implementation markers missing"
fi
# Docs honesty keyword audit (manual review recorded in proof).
DOC="$ROOT/v3/docs/SELFHOST_SEED_M0B.md"
if [ -f "$DOC" ]; then
  if grep -Eqi 'generic|data' "$DOC" && grep -Eqi 'build-time|build time|LuaJIT' "$DOC" && \
     grep -Eqi 'limit|frame|256|gap|non-goal|unsupported|not ' "$DOC" && \
     grep -Eqi 'multi|multiple return|recurs' "$DOC"; then
    pass "implementation doc mentions generic/data boundary, build-time host prerequisite, limits/gaps and calls/multi-return"
  else
    fail "implementation doc keyword audit incomplete"
  fi
  if grep -q 'Honest limits and non-goals' "$DOC" && \
     grep -Eqi 'not the official|not a full selfhost pure-Lua|non-goals' "$DOC" && \
     grep -Eqi 'build time only|build-time only|host LuaJIT' "$DOC" && \
     grep -q 'LJ3_VM_MAX_FRAMES = 256' "$DOC" && \
     grep -q 'guest call depth exceeded' "$DOC"; then
    pass "implementation doc honestly states non-goals/host build-time role and matching 256-frame/error contract"
  else
    fail "implementation doc missing required scope/limit honesty statements"
  fi
  if grep -q "$DEF_GEN_SHA" "$DOC" && grep -q "$BIN_SHA_1" "$DOC"; then
    pass "implementation doc validation-record data hash and binary hash match independent measurements"
  else
    fail "implementation doc measured data/binary hash mismatch (data=$DEF_GEN_SHA bin=$BIN_SHA_1)"
  fi
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo "=== SUMMARY ==="
echo "root=$ROOT"
echo "host_binary_sha256=$HOST_SHA"
echo "default_generated_c_sha256=$DEF_GEN_SHA"
echo "seed_binary_sha256=$BIN_SHA_1 size=$BIN_SIZE text_sha256=$TEXT_SHA_1 text_size=$TEXT_SIZE_1 normalized_code_sha256=$CODE_SHA_1"
echo "checks=$CHECKS failures=$FAILS"
echo "logdir=$LOGDIR"
if [ "$FAILS" -eq 0 ]; then
  echo "SEED M0b INDEPENDENT VERIFICATION PASSED"
  exit 0
else
  echo "SEED M0b INDEPENDENT VERIFICATION FAILED"
  exit 1
fi
