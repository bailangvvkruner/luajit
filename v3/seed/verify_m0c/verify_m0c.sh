#!/usr/bin/env bash
# Independent verifier-owned M0c external serialized VmProgram loader suite.
# Runs inside the remote Docker builder container against a clean synced
# candidate tree.  Does not modify candidate implementation files.
set -u

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT="${SEED_VERIFY_ROOT:-$(CDPATH= cd -- "$SCRIPT_DIR/../../.." && pwd)}"
cd "$ROOT" || { echo "FATAL: cannot cd $ROOT" >&2; exit 2; }

LOGDIR="${SEED_VERIFY_LOG_DIR:-$ROOT/seed_m0c_logs}"
LUAJIT="${LUAJIT:-$ROOT/src/luajit}"
BIN="${SEED_BIN:-$ROOT/v3/seed/lj3_seed}"
GUEST="$ROOT/v3/seed/guest.lua"
ALT_GUEST="$ROOT/v3/seed/guest_alt.lua"
GEN="$ROOT/v3/seed/ssa2c.lua"
BUILD="$ROOT/v3/scripts/seed_build.sh"
TOOL="$ROOT/v3/seed/verify_m0c/vmprog_tool.lua"
ORACLE="$ROOT/v3/seed/verify_m0c/oracle_ref.lua"
VGUESTS="$ROOT/v3/seed/verify_m0c/guests"
AUDIT="$ROOT/v3/seed/verify_m0c/audit_linkage_m0c.sh"
HARNESS_SRC="$ROOT/v3/seed/verify_m0c/loader_api_harness.c"
CANDIDATE_COMMIT="${CANDIDATE_COMMIT:-unknown}"
CANDIDATE_EPOCH="${CANDIDATE_EPOCH:-}"

CHECKS=0
FAILS=0
pass() { CHECKS=$((CHECKS + 1)); echo "PASS: $*"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL: $*"; }
note() { echo "NOTE: $*"; }

rm -rf "$LOGDIR"
mkdir -p "$LOGDIR/work" "$LOGDIR/custom" "$LOGDIR/mutations_default" \
         "$LOGDIR/mutations_toplevel" "$LOGDIR/mutations_phi_swap" \
         "$LOGDIR/valid_mutations"
WORK="$LOGDIR/work"

for tool in timeout make cc file ldd readelf nm objdump strings sha256sum cmp \
            grep sed awk wc mktemp tr head tail sort cut uniq od dirname; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "FATAL: missing tool $tool" >&2; exit 2;
  }
done

echo "=== M0c independent verification ==="
echo "ROOT=$ROOT LOGDIR=$LOGDIR LUAJIT=$LUAJIT BIN=$BIN"
echo "CANDIDATE_COMMIT=$CANDIDATE_COMMIT CANDIDATE_EPOCH=$CANDIDATE_EPOCH"
echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# ---------------------------------------------------------------------------
# 0. Snapshot hygiene / required files
# ---------------------------------------------------------------------------
for f in v3/seed/generated_guest.c v3/seed/generated_seed.c \
         v3/seed/lj3_seed v3/seed/lj3_seed_asan \
         v3/seed/generated_guest.c.tmp v3/seed/generated_guest.vmprog \
         v3/seed/generated_guest.vmprog.tmp; do
  if [ -e "$ROOT/$f" ]; then
    fail "prebuilt artifact present in synced snapshot: $f"
  else
    pass "no prebuilt $f in snapshot"
  fi
done
for f in v3/docs/SELFHOST_SEED_M0C.md v3/docs/SELFHOST_SEED_M0B.md \
         v3/seed/vm_loader.h v3/seed/vm_loader.c v3/seed/vm_engine.h \
         v3/seed/vm_engine.c v3/seed/vm_guest.h v3/seed/seed_main.c \
         v3/seed/ssa2c.lua v3/seed/Makefile v3/seed/guest.lua \
         v3/seed/guest_alt.lua v3/seed/guest_ref.lua \
         v3/scripts/seed_build.sh v3/scripts/seed_check.sh \
         v3/scripts/doc_check.sh v3/seed/test_m0c_loader.sh \
         v3/seed/vmprog_test_tool.lua \
         v3/seed/verify_m0c/oracle_ref.lua v3/seed/verify_m0c/vmprog_tool.lua \
         v3/seed/verify_m0c/loader_api_harness.c \
         v3/seed/verify_m0c/audit_linkage_m0c.sh; do
  if [ -f "$ROOT/$f" ]; then pass "present $f"; else fail "missing $f"; fi
done
for g in closures_cells phi_swap multiret tables_strings_gc recursion_depth \
         toplevel_returns; do
  if [ -f "$VGUESTS/$g.lua" ]; then
    pass "present verifier guest $g"
  else
    fail "missing verifier guest $g"
  fi
done

# ---------------------------------------------------------------------------
# 1. Materialize numeric .relver + build stock host prerequisite
# ---------------------------------------------------------------------------
echo "--- section 1: numeric .relver + host build ---"
if [ -n "$CANDIDATE_EPOCH" ]; then
  printf '%s\n' "$CANDIDATE_EPOCH" > "$ROOT/.relver"
fi
if [ -s "$ROOT/.relver" ] && grep -Eq '^[0-9]+$' "$ROOT/.relver"; then
  pass "numeric .relver present ($(cat "$ROOT/.relver"))"
else
  fail ".relver missing/non-numeric"
  echo "FATAL: cannot build host without numeric .relver" >&2
  exit 2
fi
timeout 300 bash -c 'cd "$1" && make clean >/dev/null 2>&1 && make -j8' _ "$ROOT" \
  >"$LOGDIR/host_build.log" 2>&1
HOST_RC=$?
if [ "$HOST_RC" -eq 0 ] && [ -x "$LUAJIT" ]; then
  pass "stock host LuaJIT build succeeded (rc=0)"
else
  fail "stock host LuaJIT build failed rc=$HOST_RC"
  tail -40 "$LOGDIR/host_build.log"
  echo "FATAL: host prerequisite failed" >&2
  exit 2
fi
HOST_WARN=$(grep -Eic 'warning:|error:' "$LOGDIR/host_build.log" || true)
if [ "$HOST_WARN" -eq 0 ]; then
  pass "host build log has 0 warning/error lines"
else
  fail "host build log has $HOST_WARN warning/error lines"
fi
"$LUAJIT" -v >"$LOGDIR/host_version.txt" 2>&1 || true
echo "host_version: $(head -1 "$LOGDIR/host_version.txt")"
if grep -q 'ROLLING' "$LOGDIR/host_version.txt"; then
  fail "host version contains ROLLING"
else
  pass "host version is non-ROLLING"
fi
HOST_SHA=$(sha256sum "$LUAJIT" | awk '{print $1}')
echo "host_binary_sha256=$HOST_SHA"

# Helpers.
gen() { # gen <guest> <out.c> [meta] [prog]
  local g="$1" o="$2" m="${3:-}" p="${4:-}"
  local args=("$GEN" "$g" "$o")
  [ -n "$m" ] && args+=(--meta "$m")
  [ -n "$p" ] && args+=(--prog "$p")
  timeout 60 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
    "$LUAJIT" "${args[@]}" >"$o.gen.log" 2>"$o.gen.err"
}
gen_prog() { # gen_prog <guest> <out.vmprog>
  timeout 60 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
    "$LUAJIT" "$GEN" "$1" "$2" >"$2.gen.log" 2>"$2.gen.err"
}
stat_val() { # stat_val <file> <key>
  local f="$1" k="$2"
  grep -o "$k=[0-9][0-9]*" "$f" 2>/dev/null | head -1 | cut -d= -f2
}
sanitizer_diag() {
  local f="$1"
  if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|Segmentation|assertion failed|Aborted' "$f" 2>/dev/null; then
    return 0
  fi
  if grep -E 'runtime error:' "$f" 2>/dev/null | grep -qv '^lj3_seed: runtime error:'; then
    return 0
  fi
  return 1
}
check_zero_stats() { # check_zero_stats <label> <stderr_file> <expected_stress>
  local label="$1" f="$2" req="${3:-0}"
  local lo lb rf tr ao fo gfo gs gc
  lo=$(stat_val "$f" live_objects); lb=$(stat_val "$f" live_bytes)
  rf=$(stat_val "$f" root_frames); tr=$(stat_val "$f" temp_roots)
  ao=$(stat_val "$f" alloc_objects); fo=$(stat_val "$f" free_objects)
  gfo=$(stat_val "$f" gc_freed_objects); gs=$(stat_val "$f" gc_stress)
  gc=$(stat_val "$f" gc_collections)
  if [ "$lo" = "0" ] && [ "$lb" = "0" ] && [ "$rf" = "0" ] && \
     [ "$tr" = "0" ] && [ "$gs" = "$req" ] && [ -n "$gc" ] && \
     [ "$gc" -gt 0 ] && [ -n "$ao" ] && [ "$ao" = "$fo" ] && \
     [ "$ao" = "$gfo" ]; then
    pass "$label zero live/roots stress=$gs counts (alloc=$ao gc=$gc)"
  else
    fail "$label stats unexpected: live=$lo/$lb roots=$rf/$tr alloc/free/freed=$ao/$fo/$gfo gc=$gc stress=$gs (want $req)"
  fi
}
check_data_c() { # check_data_c <file> <label>
  local c="$1" label="$2" ok=1
  if grep -Eq '(^|[[:space:]])goto[[:space:]]' "$c"; then
    fail "generated $label contains goto/CFG"; ok=0
  fi
  if grep -Eq '^[[:space:]]*(static[[:space:]]+)?(void|int|KVal|double|float|uint(8|16|32|64)_t|size_t)[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]*\(' "$c"; then
    fail "generated $label defines C functions"; ok=0
  fi
  if grep -Eq 'printf[[:space:]]*\(|puts[[:space:]]*\(|fwrite[[:space:]]*\(' "$c"; then
    fail "generated $label contains output calls"; ok=0
  fi
  if grep -Eq '#include[[:space:]]*["<](lua\.h|lauxlib\.h|lualib\.h|lj_[A-Za-z0-9_]*\.h)' "$c"; then
    fail "generated $label includes host LuaJIT headers"; ok=0
  fi
  if grep -Eq '(^|[^A-Za-z0-9_])(lua_|luaL_|luaJIT_|lj_vm_|lj_parse_|lj_dispatch_|system\(|popen\(|dlopen\()' "$c"; then
    fail "generated $label references host/spawn APIs"; ok=0
  fi
  if ! grep -q 'const VmProgram lj3_seed_program' "$c" || \
     ! grep -q 'static const VmInstr lj3_seed_instrs' "$c" || \
     ! grep -q 'VM_OP_' "$c"; then
    fail "generated $label lacks VmProgram data"; ok=0
  fi
  if [ "$ok" -eq 1 ]; then
    pass "generated $label is pure immutable VmProgram data"
  fi
}

# ---------------------------------------------------------------------------
# 2. Generator determinism, independent format parser, mutations
# ---------------------------------------------------------------------------
echo "--- section 2: generator + independent format parser + mutations ---"
DEF_C="$LOGDIR/gen_default_1.c"
DEF_C2="$LOGDIR/gen_default_2.c"
DEF_COPY="$LOGDIR/gen_default_copy.c"
DEF_META="$LOGDIR/gen_default_1.meta"
DEF_META2="$LOGDIR/gen_default_2.meta"
DEF_PROG="$LOGDIR/default.vmprog"
DEF_PROG2="$LOGDIR/default2.vmprog"
DEF_PROG3="$LOGDIR/default3.vmprog"
DEF_PROG4="$LOGDIR/default4.vmprog"
cp "$GUEST" "$LOGDIR/guest_copy_path.lua"
if gen "$GUEST" "$DEF_C" "$DEF_META" "$DEF_PROG" && \
   gen "$GUEST" "$DEF_C2" "$DEF_META2" "$DEF_PROG2" && \
   timeout 60 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=12345 \
     "$LUAJIT" "$GEN" "$LOGDIR/guest_copy_path.lua" "$DEF_COPY" \
     --prog "$DEF_PROG3" >"$LOGDIR/gen_copy.log" 2>&1 && \
   timeout 60 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=999 \
     "$LUAJIT" "$GEN" "$GUEST" "$LOGDIR/default4.c" --meta "$LOGDIR/default4.meta" \
     --prog "$DEF_PROG4" >"$LOGDIR/gen4.log" 2>&1; then
  if cmp -s "$DEF_C" "$DEF_C2" && cmp -s "$DEF_C" "$DEF_COPY" && \
     cmp -s "$DEF_C" "$LOGDIR/default4.c"; then
    pass "default generated C deterministic across runs/paths/epochs"
  else
    fail "default generated C nondeterministic"
  fi
  if cmp -s "$DEF_META" "$DEF_META2" && cmp -s "$DEF_META" "$LOGDIR/default4.meta"; then
    pass "default metadata deterministic"
  else
    fail "default metadata nondeterministic"
  fi
  if cmp -s "$DEF_PROG" "$DEF_PROG2" && cmp -s "$DEF_PROG" "$DEF_PROG3" && \
     cmp -s "$DEF_PROG" "$DEF_PROG4"; then
    pass "default LJ3VM program bytes deterministic across runs/paths/epochs/modes"
  else
    fail "default LJ3VM program bytes nondeterministic"
  fi
else
  fail "default generator runs failed"
  tail -20 "$DEF_C.gen.err" 2>/dev/null || true
fi
DEF_C_SHA=$(sha256sum "$DEF_C" 2>/dev/null | awk '{print $1}')
DEF_C_SIZE=$(wc -c < "$DEF_C" 2>/dev/null || echo 0)
DEF_PROG_SHA=$(sha256sum "$DEF_PROG" 2>/dev/null | awk '{print $1}')
DEF_PROG_SIZE=$(wc -c < "$DEF_PROG" 2>/dev/null || echo 0)
echo "default_generated_c_sha256=$DEF_C_SHA bytes=$DEF_C_SIZE"
echo "default_program_sha256=$DEF_PROG_SHA bytes=$DEF_PROG_SIZE"
if [ "$DEF_C_SHA" = "6c301830daca998dfd68dda21c22548cf88a8b55a42ccdeec24de4c877aec2f5" ] && \
   [ "$DEF_C_SIZE" = "13046" ]; then
  pass "default generated C matches documented M0b unchanged hash/size (13046)"
else
  fail "default generated C hash/size mismatch docs: $DEF_C_SHA/$DEF_C_SIZE"
fi
if [ "$DEF_PROG_SHA" = "7c724c5a1df00f4766833d4b2be4a067afc65e9b819153358066f204802a1fef" ] && \
   [ "$DEF_PROG_SIZE" = "6598" ]; then
  pass "default program file matches documented hash/size (6598)"
else
  fail "default program file hash/size mismatch docs: $DEF_PROG_SHA/$DEF_PROG_SIZE"
fi
MAGIC_HEX=$(od -An -tx1 -N8 "$DEF_PROG" | tr -d ' \n')
if [ "$MAGIC_HEX" = "4c4a33564d000000" ]; then
  pass "program magic LJ3VM\\0\\0\\0"
else
  fail "bad program magic: $MAGIC_HEX"
fi
if grep -Fq "$WORK" "$DEF_PROG" || grep -Fq "$ROOT/v3/seed/guest.lua" "$DEF_PROG"; then
  fail "program binary embeds path"
else
  pass "program binary has no embedded path"
fi
check_data_c "$DEF_C" "default guest"

# Independent parse + canonical reserialization of base programs.
if timeout 30 "$LUAJIT" "$TOOL" verify "$DEF_PROG" >"$LOGDIR/verify_default_prog.txt" 2>&1 && \
   grep -q '^OK ' "$LOGDIR/verify_default_prog.txt"; then
  pass "independent parser validates+reserializes default program byte-identically"
else
  fail "independent parser rejected default program"
  cat "$LOGDIR/verify_default_prog.txt" 2>/dev/null || true
fi
cat "$LOGDIR/verify_default_prog.txt" 2>/dev/null || true
if grep -q 'max_phis=2 protos=6 consts=21 blocks=29 instrs=85 phis=7 phiargs=15 terms=29 params=9 callargs=14 retvals=12 closuresrcs=3 strdata=30 childids=5' "$LOGDIR/verify_default_prog.txt"; then
  pass "independent parser default counts match documented M0b/M0c metadata"
else
  fail "independent parser default counts mismatch docs"
fi

# M0c generator output-mode and failure-cleanup checks.
if timeout 60 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
     "$LUAJIT" "$GEN" "$GUEST" "$LOGDIR/only.lj3vm" \
     >"$LOGDIR/only.log" 2>&1 && \
   cmp -s "$LOGDIR/only.lj3vm" "$DEF_PROG"; then
  pass "ssa2c .lj3vm binary-only output matches canonical program"
else
  fail "ssa2c .lj3vm binary-only output mismatch/failure"
fi
printf 'sentinel\n' >"$LOGDIR/fail.c"
printf 'sentinel\n' >"$LOGDIR/fail.meta"
printf 'sentinel\n' >"$LOGDIR/fail.vmprog"
printf 'sentinel\n' >"$LOGDIR/fail.c.tmp"
printf 'sentinel\n' >"$LOGDIR/fail.meta.tmp"
printf 'sentinel\n' >"$LOGDIR/fail.vmprog.tmp"
printf 'return function(n) return ( n +\n' >"$LOGDIR/bad_guest.lua"
if timeout 60 "$LUAJIT" "$GEN" "$LOGDIR/bad_guest.lua" "$LOGDIR/fail.c" \
     --meta "$LOGDIR/fail.meta" --prog "$LOGDIR/fail.vmprog" \
     >"$LOGDIR/gen_bad.log" 2>&1; then
  fail "generator accepted malformed guest with --prog"
else
  if [ ! -e "$LOGDIR/fail.c" ] && [ ! -e "$LOGDIR/fail.meta" ] && \
     [ ! -e "$LOGDIR/fail.vmprog" ] && [ ! -e "$LOGDIR/fail.c.tmp" ] && \
     [ ! -e "$LOGDIR/fail.meta.tmp" ] && [ ! -e "$LOGDIR/fail.vmprog.tmp" ]; then
    pass "generator failure removes stale C/meta/prog/tmp outputs"
  else
    fail "generator failure left stale C/meta/prog/tmp outputs"
  fi
  if grep -q 'stack traceback' "$LOGDIR/gen_bad.log"; then
    fail "generator failure leaked Lua traceback"
  else
    pass "generator failure has no traceback"
  fi
fi
if timeout 60 "$LUAJIT" "$GEN" "$GUEST" "$LOGDIR/same.out" \
     --prog "$LOGDIR/same.out" >"$LOGDIR/gen_collide.log" 2>&1; then
  fail "generator accepted colliding C/prog output paths"
else
  [ ! -e "$LOGDIR/same.out" ] && [ ! -e "$LOGDIR/same.out.tmp" ] && \
    pass "generator rejects colliding output paths cleanly" || \
    fail "generator left colliding output/tmp"
fi
if timeout 30 "$LUAJIT" "$GEN" --help >"$LOGDIR/gen_help.txt" 2>&1 && \
   grep -q -- '--prog' "$LOGDIR/gen_help.txt" && \
   grep -q -- '.vmprog' "$LOGDIR/gen_help.txt"; then
  pass "ssa2c --help documents M0c --prog/.vmprog modes"
else
  fail "ssa2c --help missing M0c modes"
fi

# Alternate guest program/C/meta.
ALT_PROG="$LOGDIR/alt.vmprog"
ALT_C="$LOGDIR/gen_alt.c"
ALT_META="$LOGDIR/gen_alt.meta"
if gen_prog "$ALT_GUEST" "$ALT_PROG" && gen "$ALT_GUEST" "$ALT_C" "$ALT_META" && \
   timeout 30 "$LUAJIT" "$TOOL" verify "$ALT_PROG" >"$LOGDIR/verify_alt_prog.txt" 2>&1; then
  ALT_PROG_SHA=$(sha256sum "$ALT_PROG" | awk '{print $1}')
  ALT_PROG_SIZE=$(wc -c < "$ALT_PROG")
  echo "alt_program_sha256=$ALT_PROG_SHA bytes=$ALT_PROG_SIZE"
  if [ "$ALT_PROG_SHA" = "a1f428e75f1787ef77b48ecaa0a59c8d346369b4033a14ef97493ef7d6776b94" ] && \
     [ "$ALT_PROG_SIZE" = "3509" ]; then
    pass "alternate program matches documented hash/size (3509)"
  else
    fail "alternate program hash/size mismatch docs: $ALT_PROG_SHA/$ALT_PROG_SIZE"
  fi
  if ! cmp -s "$ALT_PROG" "$DEF_PROG"; then
    pass "alternate program differs from default program"
  else
    fail "alternate program identical to default"
  fi
  pass "independent parser validates alternate program"
  check_data_c "$ALT_C" "alternate guest"
else
  fail "alternate program generation/verification failed"
fi

# Custom verifier guests: generate C/meta/program deterministically and parse.
CUSTOM_GUESTS="closures_cells phi_swap multiret tables_strings_gc recursion_depth toplevel_returns"
: >"$LOGDIR/custom_hashes.txt"
for gname in $CUSTOM_GUESTS; do
  gfile="$VGUESTS/$gname.lua"
  gd="$LOGDIR/gen/$gname"
  mkdir -p "$gd"
  if gen "$gfile" "$gd/gen.c" "$gd/gen.meta" "$gd/gen.vmprog" && \
     gen "$gfile" "$gd/gen2.c" "$gd/gen2.meta" "$gd/gen2.vmprog" && \
     timeout 30 "$LUAJIT" "$TOOL" verify "$gd/gen.vmprog" >"$gd/verify.txt" 2>&1; then
    if cmp -s "$gd/gen.c" "$gd/gen2.c" && cmp -s "$gd/gen.meta" "$gd/gen2.meta" && \
       cmp -s "$gd/gen.vmprog" "$gd/gen2.vmprog"; then
      pass "custom guest $gname generator deterministic (C/meta/prog)"
    else
      fail "custom guest $gname generator nondeterministic"
    fi
    if grep -q '^OK ' "$gd/verify.txt"; then
      pass "custom guest $gname independent parser validates program"
    else
      fail "custom guest $gname independent parser rejected program"
      cat "$gd/verify.txt" 2>/dev/null || true
    fi
    check_data_c "$gd/gen.c" "custom guest $gname"
    sha=$(sha256sum "$gd/gen.vmprog" | awk '{print $1}')
    echo "$gname $sha $(wc -c < "$gd/gen.vmprog")" >>"$LOGDIR/custom_hashes.txt"
    gok=1
    case "$gname" in
      closures_cells)
        for op in VM_OP_CLOSURE VM_OP_CELLNEW VM_OP_GETUPVAL VM_OP_SETUPVAL VM_OP_CALLM VM_OP_TUPLEGET; do
          grep -q "$op" "$gd/gen.c" || gok=0
        done ;;
      phi_swap)
        for op in VM_OP_BR VM_OP_MOD VM_OP_UNM VM_OP_NOT; do
          grep -q "$op" "$gd/gen.c" || gok=0
        done
        grep -q 'phi \[' "$gd/verify.txt" || true ;;
      multiret)
        for op in VM_OP_CALL1 VM_OP_CALLM VM_OP_TUPLEGET; do
          grep -q "$op" "$gd/gen.c" || gok=0
        done ;;
      tables_strings_gc)
        for op in VM_OP_NEWTABLE VM_OP_GETTABLE VM_OP_SETTABLE VM_OP_CONCAT VM_OP_LEN; do
          grep -q "$op" "$gd/gen.c" || gok=0
        done ;;
      recursion_depth)
        for op in VM_OP_CALL1 VM_OP_CLOSURE VM_OP_GETUPVAL; do
          grep -q "$op" "$gd/gen.c" || gok=0
        done ;;
      toplevel_returns)
        for op in VM_OP_BR VM_OP_RETURN; do
          grep -q "$op" "$gd/gen.c" || gok=0
        done ;;
    esac
    if [ "$gok" -eq 1 ]; then
      pass "custom guest $gname program contains expected opcode kinds"
    else
      fail "custom guest $gname program lacks expected opcodes"
    fi
  else
    fail "custom guest $gname generation/verification failed"
    tail -20 "$gd/gen.c.gen.err" 2>/dev/null || true
    cat "$gd/verify.txt" 2>/dev/null || true
  fi
done
DISTINCT=$(awk '{print $2}' "$LOGDIR/custom_hashes.txt" | sort -u | wc -l)
TOTAL=$(wc -l <"$LOGDIR/custom_hashes.txt")
if [ "$DISTINCT" -eq "$TOTAL" ] && [ "$TOTAL" -eq 6 ]; then
  pass "all 6 custom guest programs have distinct bytes"
else
  fail "custom guest program hash collision ($DISTINCT/$TOTAL)"
fi

# Generate independent mutation corpus from default + toplevel_returns (the
# latter has real nil/false/true constants and top-level multi-return).
echo "--- generating independent mutation corpus ---"
MUT_TOTAL=0
MUT_OK=0
if timeout 120 "$LUAJIT" "$TOOL" gen_mutations "$DEF_PROG" \
     "$LOGDIR/mutations_default" >"$LOGDIR/mutgen_default.log" 2>&1; then
  N=$(grep -o 'count=[0-9]*' "$LOGDIR/mutgen_default.log" | head -1 | cut -d= -f2)
  echo "mutations_default_count=$N"
  pass "independent mutation generator produced $N default-program cases"
else
  fail "independent mutation generator failed for default program"
  cat "$LOGDIR/mutgen_default.log" 2>/dev/null || true
fi
TOP_PROG="$LOGDIR/gen/toplevel_returns/gen.vmprog"
if timeout 120 "$LUAJIT" "$TOOL" gen_mutations "$TOP_PROG" \
     "$LOGDIR/mutations_toplevel" >"$LOGDIR/mutgen_toplevel.log" 2>&1; then
  N=$(grep -o 'count=[0-9]*' "$LOGDIR/mutgen_toplevel.log" | head -1 | cut -d= -f2)
  echo "mutations_toplevel_count=$N"
  pass "independent mutation generator produced $N toplevel-program cases"
else
  fail "independent mutation generator failed for toplevel program"
  cat "$LOGDIR/mutgen_toplevel.log" 2>/dev/null || true
fi
PHI_PROG="$LOGDIR/gen/phi_swap/gen.vmprog"
if timeout 120 "$LUAJIT" "$TOOL" gen_mutations "$PHI_PROG" \
     "$LOGDIR/mutations_phi_swap" >"$LOGDIR/mutgen_phi_swap.log" 2>&1; then
  N=$(grep -o 'count=[0-9]*' "$LOGDIR/mutgen_phi_swap.log" | head -1 | cut -d= -f2)
  echo "mutations_phi_swap_count=$N"
  pass "independent mutation generator produced $N phi_swap-program cases"
else
  fail "independent mutation generator failed for phi_swap program"
  cat "$LOGDIR/mutgen_phi_swap.log" 2>/dev/null || true
fi
if timeout 60 "$LUAJIT" "$TOOL" gen_valid_mutations "$DEF_PROG" \
     "$LOGDIR/valid_mutations" >"$LOGDIR/mutgen_valid.log" 2>&1 && \
   grep -Eq '^VALID_MUTATIONS_OK count=[2-9][0-9]*$' "$LOGDIR/mutgen_valid.log"; then
  VN=$(grep -o 'count=[0-9]*' "$LOGDIR/mutgen_valid.log" | head -1 | cut -d= -f2)
  pass "generated $VN schema-valid acceptance mutations"
else
  fail "valid mutation generation failed"
  cat "$LOGDIR/mutgen_valid.log" 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# 3. Builds: standalone, deterministic rebuild, C-only, Makefile, custom, ASan
# ---------------------------------------------------------------------------
echo "--- section 3: builds / reproducibility / custom binaries / ASan ---"
GEN_C_ROOT="$ROOT/v3/seed/generated_guest.c"
rm -f "$BIN" "$GEN_C_ROOT" "$GEN_C_ROOT.tmp"
timeout 180 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 \
  LUAJIT="$LUAJIT" SEED_GUEST="$GUEST" SEED_GEN="$GEN_C_ROOT" \
  SEED_BIN="$BIN" SEED_PROG="$LOGDIR/build_default.vmprog" \
  SEED_META="$LOGDIR/build_default.meta" \
  "$BUILD" >"$LOGDIR/build_default.log" 2>&1
BRC=$?
if [ "$BRC" -eq 0 ] && [ -x "$BIN" ]; then
  pass "documented seed_build.sh default build succeeded"
else
  fail "default seed_build.sh failed rc=$BRC"
  tail -30 "$LOGDIR/build_default.log"
fi
if [ -s "$LOGDIR/build_default.log" ] && grep -Eqi 'warning:|error:' "$LOGDIR/build_default.log"; then
  fail "default build log has warning/error lines"
else
  pass "default build log has no warning/error lines"
fi
if cmp -s "$DEF_C" "$GEN_C_ROOT"; then
  pass "build script generated C matches direct generator output"
else
  fail "build script generated C differs from direct output"
fi
if cmp -s "$DEF_PROG" "$LOGDIR/build_default.vmprog"; then
  pass "SEED_PROG matches direct canonical program"
else
  fail "SEED_PROG differs from direct canonical program"
fi
if cmp -s "$DEF_META" "$LOGDIR/build_default.meta"; then
  pass "SEED_META matches direct metadata"
else
  fail "SEED_META differs from direct metadata"
fi
BIN_SHA=$(sha256sum "$BIN" 2>/dev/null | awk '{print $1}')
BIN_SIZE=$(wc -c < "$BIN" 2>/dev/null || echo 0)
echo "default_elf_sha256=$BIN_SHA bytes=$BIN_SIZE"
if [ "$BIN_SHA" = "b52745c0284e449cdb4ac1fde03d3ca7c8a919a20d050650fc77db297c15a95e" ] && \
   [ "$BIN_SIZE" = "78560" ]; then
  pass "default ELF matches documented M0c hash/size (78560)"
else
  fail "default ELF hash/size mismatch docs: $BIN_SHA/$BIN_SIZE"
fi
cp "$BIN" "$LOGDIR/lj3_seed_build1"

# Deterministic rebuild with different epoch.
timeout 180 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=1700000000 SEED_REGEN=1 \
  LUAJIT="$LUAJIT" SEED_GUEST="$GUEST" SEED_GEN="$GEN_C_ROOT" \
  SEED_BIN="$BIN" SEED_PROG="$LOGDIR/build2.vmprog" \
  "$BUILD" >"$LOGDIR/build_rebuild.log" 2>&1
RRC=$?
if [ "$RRC" -eq 0 ] && cmp -s "$LOGDIR/lj3_seed_build1" "$BIN" && \
   cmp -s "$DEF_C" "$GEN_C_ROOT" && cmp -s "$DEF_PROG" "$LOGDIR/build2.vmprog"; then
  pass "clean rebuild with different epoch is byte-identical (ELF/C/program)"
else
  fail "rebuild differs/failed rc=$RRC"
fi

# Temp-path build.
REPRO="$LOGDIR/work/repro"
mkdir -p "$REPRO"
cp -a "$ROOT/v3" "$REPRO/v3"
rm -f "$REPRO/v3/seed/generated_guest.c" "$REPRO/v3/seed/generated_guest.c.tmp" \
      "$REPRO/v3/seed/generated_guest.vmprog" "$REPRO/v3/seed/generated_guest.vmprog.tmp" \
      "$REPRO/v3/seed/lj3_seed" "$REPRO/v3/seed/lj3_seed_asan" \
      "$REPRO/v3/kernel/"*.o 2>/dev/null || true
timeout 180 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 \
  LUAJIT="$LUAJIT" SEED_BIN="$REPRO/lj3_seed" \
  SEED_PROG="$REPRO/prog.vmprog" \
  "$REPRO/v3/scripts/seed_build.sh" >"$LOGDIR/build_repro.log" 2>&1
RPRC=$?
if [ "$RPRC" -eq 0 ] && cmp -s "$LOGDIR/lj3_seed_build1" "$REPRO/lj3_seed" && \
   cmp -s "$DEF_PROG" "$REPRO/prog.vmprog" && cmp -s "$DEF_C" "$REPRO/v3/seed/generated_guest.c"; then
  pass "temp-path build byte-identical (ELF/C/program)"
else
  fail "temp-path build differs/failed rc=$RPRC"
fi

# C-only build without host LuaJIT.
timeout 180 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=0 \
  LUAJIT=/nonexistent/luajit SEED_GEN="$GEN_C_ROOT" \
  SEED_BIN="$LOGDIR/lj3_seed_conly" \
  "$BUILD" >"$LOGDIR/build_conly.log" 2>&1
CRC=$?
if [ "$CRC" -eq 0 ] && cmp -s "$LOGDIR/lj3_seed_build1" "$LOGDIR/lj3_seed_conly"; then
  pass "SEED_REGEN=0 C-only build without host LuaJIT matches ELF"
else
  fail "C-only build failed/differs rc=$CRC"
fi

# Direct Makefile route with PROG.
make -C "$REPRO/v3/seed" clean >"$LOGDIR/make_clean.log" 2>&1 || true
timeout 180 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
  make -C "$REPRO/v3/seed" LUAJIT="$LUAJIT" BIN="$REPRO/mk_lj3_seed" \
  REGEN=1 PROG="$REPRO/mk.vmprog" all >"$LOGDIR/build_make.log" 2>&1
MRC=$?
if [ "$MRC" -eq 0 ] && cmp -s "$LOGDIR/lj3_seed_build1" "$REPRO/mk_lj3_seed" && \
   cmp -s "$DEF_PROG" "$REPRO/mk.vmprog" && \
   cmp -s "$DEF_C" "$REPRO/v3/seed/generated_guest.c"; then
  pass "direct Makefile PROG= route produces identical ELF/C/program"
else
  fail "direct Makefile route failed/differs rc=$MRC"
fi

# Failure cleanup with SEED_PROG.
printf 'sentinel\n' >"$WORK/fail_gen.c"
printf 'sentinel\n' >"$WORK/fail.meta"
printf 'sentinel\n' >"$WORK/fail_bin"
printf 'sentinel\n' >"$WORK/fail_prog.vmprog"
if timeout 120 env SEED_REGEN=1 LUAJIT=/nonexistent/luajit \
     SEED_GEN="$WORK/fail_gen.c" SEED_META="$WORK/fail.meta" \
     SEED_BIN="$WORK/fail_bin" SEED_PROG="$WORK/fail_prog.vmprog" \
     "$BUILD" >"$LOGDIR/build_fail_host.log" 2>&1; then
  fail "build succeeded with missing host"
else
  missing=0
  for f in "$WORK/fail_gen.c" "$WORK/fail.meta" "$WORK/fail_bin" \
           "$WORK/fail_gen.c.tmp" "$WORK/fail.meta.tmp" \
           "$WORK/fail_prog.vmprog" "$WORK/fail_prog.vmprog.tmp"; do
    [ -e "$f" ] && missing=1
  done
  [ "$missing" -eq 0 ] && pass "missing-host failed build removes stale bin/C/meta/prog/tmp" || \
    fail "missing-host failed build left stale artifacts"
fi
printf 'sentinel\n' >"$WORK/fail2_gen.c"
printf 'sentinel\n' >"$WORK/fail2.meta"
printf 'sentinel\n' >"$WORK/fail2_bin"
printf 'sentinel\n' >"$WORK/fail2_prog.vmprog"
if timeout 120 env SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_GUEST="$LOGDIR/bad_guest.lua" \
     SEED_GEN="$WORK/fail2_gen.c" SEED_META="$WORK/fail2.meta" \
     SEED_BIN="$WORK/fail2_bin" SEED_PROG="$WORK/fail2_prog.vmprog" \
     "$BUILD" >"$LOGDIR/build_fail_guest.log" 2>&1; then
  fail "build succeeded with malformed guest"
else
  missing=0
  for f in "$WORK/fail2_gen.c" "$WORK/fail2.meta" "$WORK/fail2_bin" \
           "$WORK/fail2_prog.vmprog" "$WORK/fail2_gen.c.tmp" \
           "$WORK/fail2.meta.tmp" "$WORK/fail2_prog.vmprog.tmp"; do
    [ -e "$f" ] && missing=1
  done
  [ "$missing" -eq 0 ] && pass "bad-guest failed build removes stale bin/C/meta/prog/tmp" || \
    fail "bad-guest failed build left stale artifacts"
fi
printf 'sentinel\n' >"$WORK/fail_cmissing_bin"
if timeout 120 env SEED_REGEN=0 LUAJIT=/nonexistent/luajit \
     SEED_GEN="$WORK/no_such_generated.c" SEED_BIN="$WORK/fail_cmissing_bin" \
     "$BUILD" >"$LOGDIR/build_fail_cmissing.log" 2>&1; then
  fail "C-only build succeeded without generated C"
else
  [ ! -e "$WORK/fail_cmissing_bin" ] && \
    pass "C-only missing-data failed build removes stale binary" || \
    fail "C-only missing-data build left stale binary"
fi

# Build alternate compiled-in binary.
ALT_BIN="$LOGDIR/lj3_seed_alt"
timeout 180 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 \
  LUAJIT="$LUAJIT" SEED_GUEST="$ALT_GUEST" \
  SEED_GEN="$LOGDIR/alt_build.c" SEED_BIN="$ALT_BIN" \
  SEED_PROG="$LOGDIR/alt_build.vmprog" \
  "$BUILD" >"$LOGDIR/build_alt.log" 2>&1
ABRC=$?
if [ "$ABRC" -eq 0 ] && [ -x "$ALT_BIN" ] && \
   cmp -s "$ALT_C" "$LOGDIR/alt_build.c" && \
   cmp -s "$ALT_PROG" "$LOGDIR/alt_build.vmprog" && \
   ! cmp -s "$LOGDIR/lj3_seed_build1" "$ALT_BIN"; then
  pass "alternate guest compiled-in binary builds with distinct ELF/data"
else
  fail "alternate guest build failed/differs rc=$ABRC"
fi

# Build custom compiled-in binaries.
for gname in $CUSTOM_GUESTS; do
  cd_dir="$LOGDIR/custom/$gname"
  mkdir -p "$cd_dir"
  timeout 180 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 \
    LUAJIT="$LUAJIT" SEED_GUEST="$VGUESTS/$gname.lua" \
    SEED_GEN="$cd_dir/generated.c" SEED_META="$cd_dir/meta.txt" \
    SEED_BIN="$cd_dir/lj3_seed" SEED_PROG="$cd_dir/prog.vmprog" \
    "$BUILD" >"$cd_dir/build.log" 2>&1
  crc=$?
  if [ "$crc" -eq 0 ] && [ -x "$cd_dir/lj3_seed" ] && \
     cmp -s "$LOGDIR/gen/$gname/gen.c" "$cd_dir/generated.c" && \
     cmp -s "$LOGDIR/gen/$gname/gen.meta" "$cd_dir/meta.txt" && \
     cmp -s "$LOGDIR/gen/$gname/gen.vmprog" "$cd_dir/prog.vmprog" && \
     ! cmp -s "$LOGDIR/lj3_seed_build1" "$cd_dir/lj3_seed"; then
    pass "custom guest $gname compiled-in binary builds and matches direct generator"
  else
    fail "custom guest $gname build failed/differs rc=$crc"
    tail -20 "$cd_dir/build.log" 2>/dev/null || true
  fi
done

# Build ASan/UBSan/LSan default binary.
ASAN_BIN="$LOGDIR/lj3_seed_asan"
timeout 180 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=0 SEED_ASAN=1 \
  LUAJIT=/nonexistent/luajit SEED_GEN="$GEN_C_ROOT" SEED_BIN="$ASAN_BIN" \
  "$BUILD" >"$LOGDIR/build_asan.log" 2>&1
ASRC=$?
if [ "$ASRC" -eq 0 ] && [ -x "$ASAN_BIN" ]; then
  pass "ASan/UBSan/LSan standalone build succeeded"
else
  fail "ASan build failed rc=$ASRC"
  tail -30 "$LOGDIR/build_asan.log"
fi
ASAN_SHA=$(sha256sum "$ASAN_BIN" 2>/dev/null | awk '{print $1}')
ASAN_SIZE=$(wc -c < "$ASAN_BIN" 2>/dev/null || echo 0)
echo "asan_elf_sha256=$ASAN_SHA bytes=$ASAN_SIZE"
if [ "$ASAN_SHA" = "4300d901be71ba03ab4a3836cf23fce2c9b375dedd98677c1c3407dd13e5da9c" ] && \
   [ "$ASAN_SIZE" = "1157544" ]; then
  pass "ASan ELF matches documented hash/size (1157544)"
else
  note "ASan ELF hash/size differs from docs (may be compiler/toolchain sensitive): $ASAN_SHA/$ASAN_SIZE"
fi

# Build verifier-owned loader API harness (ASan + plain, no generated C/kernel).
timeout 120 cc -std=c99 -Wall -Wextra -Werror -pedantic -O1 -g \
  -fsanitize=address,undefined -fno-omit-frame-pointer \
  -I"$ROOT/v3/seed" "$HARNESS_SRC" "$ROOT/v3/seed/vm_loader.c" \
  -o "$LOGDIR/loader_harness_asan" >"$LOGDIR/harness_build_asan.log" 2>&1
HARC=$?
if [ "$HARC" -eq 0 ] && [ -x "$LOGDIR/loader_harness_asan" ]; then
  pass "verifier loader API harness ASan/UBSan build succeeded (no generated C/kernel)"
else
  fail "loader API harness ASan build failed rc=$HARC"
  cat "$LOGDIR/harness_build_asan.log" 2>/dev/null || true
fi
timeout 120 cc -std=c99 -Wall -Wextra -Werror -pedantic -O2 -fno-ident \
  -I"$ROOT/v3/seed" "$HARNESS_SRC" "$ROOT/v3/seed/vm_loader.c" \
  -o "$LOGDIR/loader_only" >"$LOGDIR/harness_build_plain.log" 2>&1
HPRC=$?
if [ "$HPRC" -eq 0 ] && [ -x "$LOGDIR/loader_only" ]; then
  pass "verifier loader-only ELF built without generated C/kernel"
else
  fail "loader-only plain build failed rc=$HPRC"
  cat "$LOGDIR/harness_build_plain.log" 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# 4. Independent differential semantics + default/custom/loaded parity
# ---------------------------------------------------------------------------
echo "--- section 4: differential semantics (stock -joff/JIT, builtin, loaded) ---"
VEC_TOTAL=0
VEC_OK=0
check_vector() { # check_vector <label> <guest> <builtin_bin> <prog> <n>
  local label="$1" guest="$2" builtin="$3" prog="$4" n="$5"
  VEC_TOTAL=$((VEC_TOTAL + 1))
  local o="$WORK/v_stock.out" e="$WORK/v_stock.err"
  timeout 30 "$LUAJIT" -joff "$ORACLE" "$guest" "$n" >"$o" 2>"$e"; local rcs=$?
  timeout 30 "$LUAJIT" "$ORACLE" "$guest" "$n" >"$WORK/v_jit.out" 2>"$WORK/v_jit.err"; local rcj=$?
  timeout 30 "$builtin" "$n" >"$WORK/v_builtin.out" 2>"$WORK/v_builtin.err"; local rcb=$?
  timeout 30 "$builtin" --program "$prog" "$n" >"$WORK/v_loaded_same.out" 2>"$WORK/v_loaded_same.err"; local rcls=$?
  timeout 30 "$BIN" --program "$prog" "$n" >"$WORK/v_loaded_def.out" 2>"$WORK/v_loaded_def.err"; local rcld=$?
  local ok=1 why=""
  if [ "$rcs" -ne 0 ] || [ "$rcj" -ne 0 ] || [ "$rcb" -ne 0 ] || \
     [ "$rcls" -ne 0 ] || [ "$rcld" -ne 0 ]; then
    ok=0; why="rc stock/jit/builtin/loaded_same/loaded_def=$rcs/$rcj/$rcb/$rcls/$rcld"
  elif ! cmp -s "$o" "$WORK/v_jit.out"; then
    ok=0; why="stock JIT != -joff"
  elif ! cmp -s "$o" "$WORK/v_builtin.out"; then
    ok=0; why="builtin != stock"
  elif ! cmp -s "$o" "$WORK/v_loaded_same.out"; then
    ok=0; why="loaded(same) != stock"
  elif ! cmp -s "$o" "$WORK/v_loaded_def.out"; then
    ok=0; why="loaded(default) != stock"
  elif [ -s "$WORK/v_builtin.err" ] || [ -s "$WORK/v_loaded_same.err" ] || \
       [ -s "$WORK/v_loaded_def.err" ] || [ -s "$e" ] || [ -s "$WORK/v_jit.err" ]; then
    ok=0; why="unexpected stderr"
  fi
  if [ "$ok" -eq 1 ]; then
    VEC_OK=$((VEC_OK + 1))
  else
    fail "vector $label n=$n: $why (stock=$(tr -d '\n' <"$o" 2>/dev/null) builtin=$(tr -d '\n' <"$WORK/v_builtin.out" 2>/dev/null))"
  fi
}
for n in -100 -7 -1 -0.5 -0 0 0.125 0.5 1 1.5 2 3 5 10 17 23 50 100 123 257 333 999 1000 3.5; do
  check_vector default "$GUEST" "$BIN" "$DEF_PROG" "$n"
done
if [ "$VEC_TOTAL" -eq "$VEC_OK" ]; then
  pass "default guest all $VEC_TOTAL vectors match stock -joff/JIT/builtin/loaded"
else
  fail "default guest vectors: $VEC_OK/$VEC_TOTAL matched"
fi
# Large default vectors separately (longer timeout).
for n in 10000 100000; do
  VEC_TOTAL=$((VEC_TOTAL + 1))
  timeout 90 "$LUAJIT" -joff "$ORACLE" "$GUEST" "$n" >"$WORK/large_stock.out" 2>"$WORK/large_stock.err"; rcs=$?
  timeout 90 "$BIN" "$n" >"$WORK/large_builtin.out" 2>"$WORK/large_builtin.err"; rcb=$?
  timeout 90 "$BIN" --program "$DEF_PROG" "$n" >"$WORK/large_loaded.out" 2>"$WORK/large_loaded.err"; rcl=$?
  if [ "$rcs" -eq 0 ] && [ "$rcb" -eq 0 ] && [ "$rcl" -eq 0 ] && \
     cmp -s "$WORK/large_stock.out" "$WORK/large_builtin.out" && \
     cmp -s "$WORK/large_stock.out" "$WORK/large_loaded.out"; then
    VEC_OK=$((VEC_OK + 1))
    pass "large default n=$n matches stock/builtin/loaded ($(tr -d '\n' <"$WORK/large_loaded.out"))"
  else
    fail "large default n=$n mismatch/failure rc=$rcs/$rcb/$rcl"
  fi
done
for n in -3 0 1 2 5 7.25 17 50 100; do
  check_vector alt "$ALT_GUEST" "$ALT_BIN" "$ALT_PROG" "$n"
done
if [ "$VEC_TOTAL" -eq "$VEC_OK" ]; then
  pass "all vectors so far match stock -joff/JIT/builtin/loaded"
else
  fail "vectors mismatch: $VEC_OK/$VEC_TOTAL"
fi

guest_vectors() {
  case "$1" in
    closures_cells) echo "-2 0 0.5 1 2 3 5 17 50" ;;
    phi_swap) echo "-3 0 0.5 1 2 3 5 7 17 50 100" ;;
    multiret) echo "-2 0 0.5 1 2 3 5 17 50" ;;
    tables_strings_gc) echo "-2 0 0.5 1 2 3 5 17 50 100 257" ;;
    recursion_depth) echo "-2 0 0.5 1 2 5 10 50 100 200 254" ;;
    toplevel_returns) echo "-2 0 1 2 3 3.5 17" ;;
  esac
}
guest_rep_vec() {
  case "$1" in
    closures_cells) echo 17 ;; phi_swap) echo 17 ;; multiret) echo 17 ;;
    tables_strings_gc) echo 17 ;; recursion_depth) echo 100 ;;
    toplevel_returns) echo 2 ;;
  esac
}
for gname in $CUSTOM_GUESTS; do
  cd_dir="$LOGDIR/custom/$gname"
  gfile="$VGUESTS/$gname.lua"
  prog="$cd_dir/prog.vmprog"
  start_total=$VEC_TOTAL; start_ok=$VEC_OK
  for n in $(guest_vectors "$gname"); do
    check_vector "$gname" "$gfile" "$cd_dir/lj3_seed" "$prog" "$n"
  done
  if [ "$((VEC_TOTAL - start_total))" -eq "$((VEC_OK - start_ok))" ]; then
    pass "custom $gname all $((VEC_TOTAL - start_total)) vectors match stock/JIT/builtin/loaded"
  else
    fail "custom $gname vectors mismatch"
  fi
  # --dump-ir parity and content.
  timeout 20 "$cd_dir/lj3_seed" --dump-ir >"$WORK/d1.out" 2>"$WORK/d1.err"
  timeout 20 "$cd_dir/lj3_seed" --program "$prog" --dump-ir >"$WORK/d2.out" 2>"$WORK/d2.err"
  timeout 20 "$BIN" --program "$prog" --dump-ir >"$WORK/d3.out" 2>"$WORK/d3.err"
  if cmp -s "$WORK/d1.out" "$WORK/d2.out" && cmp -s "$WORK/d1.out" "$WORK/d3.out" && \
     [ -s "$WORK/d1.out" ] && [ ! -s "$WORK/d1.err" ] && \
     [ ! -s "$WORK/d2.err" ] && [ ! -s "$WORK/d3.err" ]; then
    pass "custom $gname --dump-ir identical builtin/same-loaded/default-loaded"
  else
    fail "custom $gname --dump-ir mismatch/failure"
  fi
  if grep -Eq '/workspace|wt_seed|verify_m0c|v3/seed' "$WORK/d1.out"; then
    fail "custom $gname --dump-ir embeds repo path"
  else
    pass "custom $gname --dump-ir has no repo path"
  fi
  # --gc-stats parity (normal + stress) and repeat.
  rep=$(guest_rep_vec "$gname")
  timeout 30 "$LUAJIT" -joff "$ORACLE" "$gfile" "$rep" >"$WORK/rep_stock.out" 2>"$WORK/rep_stock.err"
  timeout 30 "$cd_dir/lj3_seed" --gc-stats "$rep" >"$WORK/norm_b.out" 2>"$WORK/norm_b.err"
  timeout 30 "$cd_dir/lj3_seed" --program "$prog" --gc-stats "$rep" >"$WORK/norm_l.out" 2>"$WORK/norm_l.err"
  timeout 30 "$BIN" --program "$prog" --gc-stats "$rep" >"$WORK/norm_d.out" 2>"$WORK/norm_d.err"
  if cmp -s "$WORK/norm_b.out" "$WORK/norm_l.out" && \
     cmp -s "$WORK/norm_b.out" "$WORK/norm_d.out" && \
     cmp -s "$WORK/norm_b.err" "$WORK/norm_l.err" && \
     cmp -s "$WORK/norm_b.err" "$WORK/norm_d.err" && \
     cmp -s "$WORK/rep_stock.out" "$WORK/norm_b.out"; then
    pass "custom $gname normal --gc-stats builtin/loaded/default-loaded identical+oracle"
  else
    fail "custom $gname normal --gc-stats mismatch"
  fi
  check_zero_stats "custom $gname normal stats" "$WORK/norm_b.err" 0
  timeout 60 "$cd_dir/lj3_seed" --stress --gc-stats "$rep" >"$WORK/st_b.out" 2>"$WORK/st_b.err"
  timeout 60 "$cd_dir/lj3_seed" --program "$prog" --stress --gc-stats "$rep" >"$WORK/st_l.out" 2>"$WORK/st_l.err"
  timeout 60 "$BIN" --program "$prog" --stress --gc-stats "$rep" >"$WORK/st_d.out" 2>"$WORK/st_d.err"
  if cmp -s "$WORK/st_b.out" "$WORK/st_l.out" && \
     cmp -s "$WORK/st_b.out" "$WORK/st_d.out" && \
     cmp -s "$WORK/st_b.err" "$WORK/st_l.err" && \
     cmp -s "$WORK/st_b.err" "$WORK/st_d.err" && \
     cmp -s "$WORK/rep_stock.out" "$WORK/st_b.out"; then
    pass "custom $gname --stress --gc-stats builtin/loaded/default-loaded identical+oracle"
  else
    fail "custom $gname --stress --gc-stats mismatch"
  fi
  check_zero_stats "custom $gname stress stats" "$WORK/st_b.err" 1
done

# Default guest dump/stats/stress/repeat parity + M0b documented stats.
timeout 20 "$BIN" --dump-ir >"$WORK/def_d1.out" 2>"$WORK/def_d1.err"
timeout 20 "$BIN" --program "$DEF_PROG" --dump-ir >"$WORK/def_d2.out" 2>"$WORK/def_d2.err"
if cmp -s "$WORK/def_d1.out" "$WORK/def_d2.out" && [ ! -s "$WORK/def_d1.err" ] && \
   [ ! -s "$WORK/def_d2.err" ]; then
  pass "default --dump-ir matches loaded default program dump"
else
  fail "default --dump-ir builtin/loaded mismatch"
fi
timeout 30 "$LUAJIT" -joff "$ORACLE" "$GUEST" 17 >"$WORK/def17_stock.out" 2>/dev/null
timeout 30 "$BIN" --gc-stats 17 >"$WORK/def17_b.out" 2>"$WORK/def17_b.err"
timeout 30 "$BIN" --program "$DEF_PROG" --gc-stats 17 >"$WORK/def17_l.out" 2>"$WORK/def17_l.err"
if cmp -s "$WORK/def17_b.out" "$WORK/def17_l.out" && \
   cmp -s "$WORK/def17_b.err" "$WORK/def17_l.err" && \
   cmp -s "$WORK/def17_stock.out" "$WORK/def17_b.out"; then
  pass "default normal --gc-stats builtin/loaded identical+oracle"
else
  fail "default normal --gc-stats mismatch"
fi
check_zero_stats "default normal stats" "$WORK/def17_b.err" 0
# Documented M0b normal stats key counts (default route regression).
DEF_STATS=$(grep 'lj3_seed: stats' "$WORK/def17_b.err" | tail -1)
DEF_STATS_OK=1
for kv in alloc_objects=175 free_objects=175 live_objects=0 live_bytes=0 root_frames=0 temp_roots=0 vm_frames_pushed=170 vm_calls=169 vm_returns=170 vm_instrs=1495 vm_phi_exec=123 vm_return_values=271 vm_zero_returns=34 vm_multi_returns=118 vm_max_return_values=3 vm_max_depth=7; do
  if printf '%s\n' "$DEF_STATS" | grep -q " $kv " || \
     printf '%s\n' "$DEF_STATS" | grep -q " $kv\$"; then
    :
  else
    DEF_STATS_OK=0
    fail "default --gc-stats 17 regression: missing documented $kv (got: $DEF_STATS)"
  fi
done
if [ "$DEF_STATS_OK" -eq 1 ]; then
  pass "default --gc-stats 17 matches documented M0b key counts"
fi
timeout 60 "$BIN" --stress --gc-stats 17 >"$WORK/def17_sb.out" 2>"$WORK/def17_sb.err"
timeout 60 "$BIN" --program "$DEF_PROG" --stress --gc-stats 17 >"$WORK/def17_sl.out" 2>"$WORK/def17_sl.err"
if cmp -s "$WORK/def17_sb.out" "$WORK/def17_sl.out" && \
   cmp -s "$WORK/def17_sb.err" "$WORK/def17_sl.err" && \
   cmp -s "$WORK/def17_stock.out" "$WORK/def17_sb.out"; then
  pass "default --stress --gc-stats builtin/loaded identical+oracle"
else
  fail "default --stress --gc-stats mismatch"
fi
check_zero_stats "default stress stats" "$WORK/def17_sb.err" 1
timeout 30 "$LUAJIT" -joff "$ORACLE" "$GUEST" 33 >"$WORK/def33_stock.out" 2>/dev/null
timeout 60 "$BIN" --repeat 4 --gc-stats 33 >"$WORK/def33_b.out" 2>"$WORK/def33_b.err"
timeout 60 "$BIN" --program "$DEF_PROG" --repeat 4 --gc-stats 33 >"$WORK/def33_l.out" 2>"$WORK/def33_l.err"
if cmp -s "$WORK/def33_b.out" "$WORK/def33_l.out" && \
   cmp -s "$WORK/def33_b.err" "$WORK/def33_l.err" && \
   cmp -s "$WORK/def33_stock.out" "$WORK/def33_b.out"; then
  pass "default --repeat 4 --gc-stats builtin/loaded identical+oracle"
else
  fail "default --repeat 4 --gc-stats mismatch"
fi
check_zero_stats "default repeat stats" "$WORK/def33_b.err" 0

# Program-specific stats assertions.
grep -q 'vm_calls=169' "$WORK/def17_b.err" && grep -q 'vm_max_return_values=3' "$WORK/def17_b.err" && \
  grep -q 'vm_phi_exec=123' "$WORK/def17_b.err" && pass "default VM stats show calls/PHI/multi-return activity" || \
  fail "default VM stats missing expected activity"
# closures stats/dump checks.
timeout 30 "$BIN" --program "$LOGDIR/custom/closures_cells/prog.vmprog" --stress --gc-stats 17 \
  >"$WORK/clos_st.out" 2>"$WORK/clos_st.err"
if grep -q 'vm_calls=[1-9]' "$WORK/clos_st.err" && \
   grep -Eq 'vm_max_depth=([4-9]|[1-9][0-9]+)' "$WORK/clos_st.err" && \
   grep -Eq 'vm_multi_returns=[1-9]' "$WORK/clos_st.err"; then
  pass "closures guest VM stats show nested call depth/multi-returns"
else
  fail "closures guest VM stats missing depth/multi-return: $(grep 'lj3_seed: stats' "$WORK/clos_st.err" | tail -1)"
fi
timeout 30 "$BIN" --program "$LOGDIR/custom/phi_swap/prog.vmprog" --stress --gc-stats 17 \
  >"$WORK/phi_st.out" 2>"$WORK/phi_st.err"
if grep -Eq 'vm_phi_exec=[1-9]' "$WORK/phi_st.err"; then
  pass "phi_swap guest VM stats show PHI execution"
else
  fail "phi_swap guest VM stats missing PHI execution"
fi
timeout 30 "$BIN" --program "$LOGDIR/custom/multiret/prog.vmprog" --stress --gc-stats 17 \
  >"$WORK/mr_st.out" 2>"$WORK/mr_st.err"
if grep -Eq 'vm_zero_returns=[1-9]' "$WORK/mr_st.err" && \
   grep -Eq 'vm_multi_returns=[1-9]' "$WORK/mr_st.err" && \
   grep -Eq 'vm_max_return_values=([4-9]|[1-9][0-9]+)' "$WORK/mr_st.err"; then
  pass "multiret guest VM stats show zero/multi/4-value returns"
else
  fail "multiret guest VM stats missing zero/multi/max-return: $(grep 'lj3_seed: stats' "$WORK/mr_st.err" | tail -1)"
fi
# toplevel_returns stats and formatting.
timeout 30 "$LUAJIT" -joff "$ORACLE" "$VGUESTS/toplevel_returns.lua" 2 >"$WORK/top2_stock.out" 2>/dev/null
timeout 30 "$BIN" --program "$TOP_PROG" --stress --gc-stats 2 >"$WORK/top2.out" 2>"$WORK/top2.err"
if cmp -s "$WORK/top2_stock.out" "$WORK/top2.out" && \
   grep -Eq 'vm_max_return_values=4' "$WORK/top2.err" && \
   grep -Eq 'vm_multi_returns=[1-9]' "$WORK/top2.err"; then
  pass "toplevel_returns 4-value CLI print matches stock and stats max_return_values=4"
else
  fail "toplevel_returns 4-value output/stats mismatch"
fi
timeout 30 "$BIN" --program "$TOP_PROG" --stress --gc-stats -2 >"$WORK/topneg.out" 2>"$WORK/topneg.err"
timeout 30 "$LUAJIT" -joff "$ORACLE" "$VGUESTS/toplevel_returns.lua" -2 >"$WORK/topneg_stock.out" 2>/dev/null
if cmp -s "$WORK/topneg_stock.out" "$WORK/topneg.out" && \
   grep -Eq 'vm_zero_returns=[1-9]' "$WORK/topneg.err"; then
  pass "toplevel_returns zero-return output matches stock and stats zero_returns>0"
else
  fail "toplevel_returns zero-return mismatch"
fi

# Recursion exact 256-frame boundary + over-limit clean errors (builtin+loaded).
REC_BIN="$LOGDIR/custom/recursion_depth/lj3_seed"
REC_PROG="$LOGDIR/custom/recursion_depth/prog.vmprog"
timeout 30 "$LUAJIT" -joff "$ORACLE" "$VGUESTS/recursion_depth.lua" 254 >"$WORK/rec254_stock.out" 2>/dev/null
timeout 60 "$REC_BIN" --stress --gc-stats 254 >"$WORK/rec254_b.out" 2>"$WORK/rec254_b.err"
timeout 60 "$REC_BIN" --program "$REC_PROG" --stress --gc-stats 254 >"$WORK/rec254_l.out" 2>"$WORK/rec254_l.err"
timeout 60 "$BIN" --program "$REC_PROG" --stress --gc-stats 254 >"$WORK/rec254_d.out" 2>"$WORK/rec254_d.err"
if cmp -s "$WORK/rec254_stock.out" "$WORK/rec254_b.out" && \
   cmp -s "$WORK/rec254_b.out" "$WORK/rec254_l.out" && \
   cmp -s "$WORK/rec254_b.out" "$WORK/rec254_d.out" && \
   cmp -s "$WORK/rec254_b.err" "$WORK/rec254_l.err" && \
   cmp -s "$WORK/rec254_b.err" "$WORK/rec254_d.err"; then
  pass "recursion n=254 matches stock/builtin/loaded at frame boundary"
else
  fail "recursion n=254 mismatch"
fi
check_zero_stats "recursion n=254" "$WORK/rec254_b.err" 1
timeout 30 "$REC_BIN" --gc-stats 254 >"$WORK/rec254_ns.out" 2>"$WORK/rec254_ns.err"
timeout 30 "$BIN" --program "$REC_PROG" --gc-stats 254 >"$WORK/rec254_ns_l.out" 2>"$WORK/rec254_ns_l.err"
if cmp -s "$WORK/rec254_ns.out" "$WORK/rec254_stock.out" && \
   cmp -s "$WORK/rec254_ns.out" "$WORK/rec254_ns_l.out" && \
   cmp -s "$WORK/rec254_ns.err" "$WORK/rec254_ns_l.err"; then
  pass "recursion n=254 no-stress --gc-stats matches stock/builtin/loaded"
else
  fail "recursion n=254 no-stress --gc-stats mismatch"
fi
check_zero_stats "recursion n=254 no-stress" "$WORK/rec254_ns.err" 0
R254_MAX=$(stat_val "$WORK/rec254_ns.err" vm_max_depth)
R254_FP=$(stat_val "$WORK/rec254_ns.err" vm_frames_pushed)
if [ "$R254_MAX" = "256" ] && [ "$R254_FP" = "256" ]; then
  pass "recursion n=254 reaches documented 256-frame cap (max_depth=256 frames_pushed=256)"
else
  fail "recursion n=254 boundary stats unexpected: max_depth=$R254_MAX frames_pushed=$R254_FP"
fi
R254_SFP=$(stat_val "$WORK/rec254_b.err" vm_frames_pushed)
if [ "$R254_SFP" = "4096" ]; then
  pass "recursion n=254 --stress (16 repeats) frames_pushed=4096 (16*256)"
else
  fail "recursion n=254 --stress frames_pushed unexpected: $R254_SFP"
fi
for over in 255 1000 20000; do
  ok=1
  for mode in builtin loaded_def; do
    if [ "$mode" = "builtin" ]; then
      timeout 30 "$REC_BIN" "$over" >"$WORK/over.out" 2>"$WORK/over.err"
    else
      timeout 30 "$BIN" --program "$REC_PROG" "$over" >"$WORK/over.out" 2>"$WORK/over.err"
    fi
    rc=$?
    [ "$rc" -eq 2 ] || ok=0
    [ ! -s "$WORK/over.out" ] || ok=0
    grep -q '^lj3_seed: runtime error: guest call depth exceeded (limit 256)$' "$WORK/over.err" || ok=0
    grep -Eqi 'AddressSanitizer|Segmentation|assert' "$WORK/over.err" && ok=0
  done
  if [ "$ok" -eq 1 ]; then
    pass "recursion n=$over cleanly hits exact 256-frame limit (builtin+loaded)"
  else
    fail "recursion n=$over over-limit behavior wrong"
    head -2 "$WORK/over.err" 2>/dev/null || true
  fi
done

# CLI behavior / opt-in and malformed file path checks.
echo "--- section 4b: CLI + --program opt-in behavior ---"
if timeout 10 "$BIN" --help >"$WORK/help.out" 2>"$WORK/help.err" && \
   grep -q 'usage:' "$WORK/help.out" && grep -q -- '--program FILE' "$WORK/help.out" && \
   grep -q -- '--load-program' "$WORK/help.out" && [ ! -s "$WORK/help.err" ]; then
  pass "--help documents usage and --program/--load-program"
else
  fail "--help missing expected usage"
fi
timeout 10 "$BIN" -h >"$WORK/h.out" 2>"$WORK/h.err"
[ $? -eq 0 ] && grep -q 'usage:' "$WORK/h.out" && pass "-h works" || fail "-h failed"
expect_cli_reject() {
  local label="$1"; shift
  timeout 10 "$BIN" "$@" >"$WORK/cli.out" 2>"$WORK/cli.err"; local rc=$?
  if [ "$rc" -ne 2 ] || [ -s "$WORK/cli.out" ] || [ ! -s "$WORK/cli.err" ] || \
     grep -Eqi 'AddressSanitizer|Segmentation|assert' "$WORK/cli.err"; then
    fail "CLI reject bad: $label rc=$rc"
  else
    pass "CLI rejects $label cleanly (rc=2, no stdout)"
  fi
}
expect_cli_reject "no arguments"
expect_cli_reject "non-numeric" notanumber
expect_cli_reject "nan" nan
expect_cli_reject "inf" inf
expect_cli_reject "overflow" 1e999
expect_cli_reject "hex" 0x10
expect_cli_reject "extra arg" 1 2
expect_cli_reject "unknown option" --bogus 1
expect_cli_reject "repeat missing" --repeat
expect_cli_reject "repeat zero" --repeat 0 1
expect_cli_reject "repeat too big" --repeat 1000001 1
expect_cli_reject "stress no n" --stress
expect_cli_reject "dump-ir with n" --dump-ir 5
expect_cli_reject "dump-ir with stress" --dump-ir --stress
expect_cli_reject "program missing arg" --program
expect_cli_reject "program empty path" --program "" 17
expect_cli_reject "program only no n" --program "$DEF_PROG"
if timeout 10 "$BIN" --program "$WORK/no-such.vmprog" 17 >"$WORK/miss.out" 2>"$WORK/miss.err"; then
  fail "missing program file accepted"
else
  rc=$?
  if [ "$rc" -eq 2 ] && [ ! -s "$WORK/miss.out" ] && \
     grep -q '^lj3_seed: program error: ' "$WORK/miss.err" && \
     [ "$(wc -l <"$WORK/miss.err")" -eq 1 ]; then
    pass "missing program file rejected cleanly (rc=2, single program-error line)"
  else
    fail "missing program file rejection malformed rc=$rc"
  fi
fi
timeout 10 "$BIN" --dump-ir --program "$WORK/no-such.vmprog" \
  >"$WORK/missd.out" 2>"$WORK/missd.err"; rc=$?
if [ "$rc" -eq 2 ] && [ ! -s "$WORK/missd.out" ] && \
   grep -q '^lj3_seed: program error: ' "$WORK/missd.err"; then
  pass "--dump-ir --program missing file rejected cleanly (no stdout)"
else
  fail "--dump-ir --program missing rejection malformed rc=$rc"
fi
timeout 10 "$BIN" --program /dev/null 17 >"$WORK/devnull.out" 2>"$WORK/devnull.err"; rc=$?
if [ "$rc" -eq 2 ] && [ ! -s "$WORK/devnull.out" ] && \
   grep -q '^lj3_seed: program error: ' "$WORK/devnull.err"; then
  pass "/dev/null (empty) program rejected cleanly"
else
  fail "/dev/null program rejection malformed rc=$rc"
fi
timeout 10 "$BIN" --program "$LOGDIR" 17 >"$WORK/dir.out" 2>"$WORK/dir.err"; rc=$?
if [ "$rc" -eq 2 ] && [ ! -s "$WORK/dir.out" ] && \
   grep -q '^lj3_seed: program error: ' "$WORK/dir.err"; then
  pass "directory path as program rejected cleanly"
else
  fail "directory program rejection malformed rc=$rc"
fi
timeout 10 "$BIN" --load-program "$DEF_PROG" 17 >"$WORK/alias.out" 2>"$WORK/alias.err"
if cmp -s "$WORK/def17_stock.out" "$WORK/alias.out" && [ ! -s "$WORK/alias.err" ]; then
  pass "--load-program alias matches stock"
else
  fail "--load-program alias mismatch"
fi
timeout 10 "$BIN" 17 --program "$DEF_PROG" --gc-stats >"$WORK/order.out" 2>"$WORK/order.err"
if cmp -s "$WORK/def17_stock.out" "$WORK/order.out" && \
   grep -q 'live_objects=0' "$WORK/order.err"; then
  pass "option ordering after n with --program works"
else
  fail "option ordering after n with --program failed"
fi
# Schema-valid acceptance mutations (no over-rejection).
for vf in "$LOGDIR"/valid_mutations/valid_*.vmprog; do
  [ -f "$vf" ] || continue
  timeout 10 "$BIN" --dump-ir --program "$vf" >"$WORK/valid.out" 2>"$WORK/valid.err"
  rc=$?
  if [ "$rc" -eq 0 ] && [ -s "$WORK/valid.out" ] && [ ! -s "$WORK/valid.err" ]; then
    pass "schema-valid mutation accepted by loader: $(basename "$vf")"
    case "$vf" in
      *valid_num_bits_nan*)
        if grep -q 'num\[0x7ff8000000000000\]' "$WORK/valid.out"; then
          pass "schema-valid numeric NaN bit pattern decoded faithfully in dump"
        else
          fail "schema-valid numeric NaN bit pattern not reflected in dump"
        fi ;;
    esac
  else
    fail "loader rejected schema-valid mutation $(basename "$vf") rc=$rc"
  fi
done

# ---------------------------------------------------------------------------
# 5. Malformed program rejection corpus (valid CRC where applicable)
# ---------------------------------------------------------------------------
echo "--- section 5: malformed program rejection corpus ---"
MUT_TOTAL=0
MUT_OK=0
MUT_LOG="$LOGDIR/mutation_results.tsv"
: >"$MUT_LOG"
check_reject_case() { # check_reject_case <label> <file> <bin> <extra_prefix>
  local label="$1" file="$2" bin="$3"
  timeout 5 "$bin" --program "$file" 17 >"$WORK/rej.out" 2>"$WORK/rej.err"
  local rc=$?
  local ok=1 why=""
  if [ "$rc" -ne 2 ]; then ok=0; why="rc=$rc (want 2)"; fi
  if [ -s "$WORK/rej.out" ]; then ok=0; why="$why stdout_nonempty"; fi
  local lines
  lines=$(wc -l <"$WORK/rej.err" 2>/dev/null || echo 0)
  if [ "$lines" -ne 1 ]; then ok=0; why="$why stderr_lines=$lines"; fi
  if ! grep -q '^lj3_seed: program error: ' "$WORK/rej.err" 2>/dev/null; then
    ok=0; why="$why bad_prefix"
  fi
  if grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|Segmentation|assert|Aborted|core dumped' "$WORK/rej.err" 2>/dev/null; then
    ok=0; why="$why crash_diag"
  fi
  if [ "$ok" -eq 1 ]; then
    return 0
  fi
  printf 'FAIL\t%s\t%s\trc=%s\t%s\n' "$label" "$why" "$rc" "$(head -1 "$WORK/rej.err" 2>/dev/null)" >>"$MUT_LOG"
  echo "FAIL: rejection case $label: $why (stderr: $(head -1 "$WORK/rej.err" 2>/dev/null))" >&2
  return 1
}
for mdir in "$LOGDIR/mutations_default" "$LOGDIR/mutations_toplevel" \
            "$LOGDIR/mutations_phi_swap"; do
  manifest="$mdir/manifest.tsv"
  [ -f "$manifest" ] || { fail "missing mutation manifest $manifest"; continue; }
  while IFS=$'\t' read -r fname name desc; do
    [ -n "$fname" ] || continue
    MUT_TOTAL=$((MUT_TOTAL + 1))
    if check_reject_case "${mdir##*/}:$name" "$mdir/$fname" "$BIN"; then
      MUT_OK=$((MUT_OK + 1))
      printf 'OK\t%s:%s\n' "${mdir##*/}" "$name" >>"$MUT_LOG"
    fi
    # Also test --dump-ir on representative deep/header/section/limit cases.
    case "$name" in
      hdr_checksum_bad|hdr_format_version_2|hdr_header_size_273|hdr_flags_1|\
      hdr_section_count_12|hdr_reserved2_hi1|hdr_entry_proto_oob|\
      hdr_max_phis_limit|sec_00_protos_reserved1|sec_11_strdata_count_limit|\
      sec_12_childids_off_plus1|const0_kind_5|const1_str_off_oob|\
      block0_entry_nphis1|phi0_dst_zero|phiarg0_val_zero|\
      instr0_op_unknown|term0_op_zero|trailing_consts|synth_protos_limit|\
      synth_strdata_limit|synth_file_over_16m)
        timeout 5 "$BIN" --dump-ir --program "$mdir/$fname" \
          >"$WORK/rejd.out" 2>"$WORK/rejd.err"; rc=$?
        if [ "$rc" -eq 2 ] && [ ! -s "$WORK/rejd.out" ] && \
           [ "$(wc -l <"$WORK/rejd.err")" -eq 1 ] && \
           grep -q '^lj3_seed: program error: ' "$WORK/rejd.err"; then
          :
        else
          fail "dump-ir rejection failed for $name rc=$rc"
        fi ;;
    esac
  done <"$manifest"
done
if [ "$MUT_TOTAL" -gt 0 ] && [ "$MUT_OK" -eq "$MUT_TOTAL" ]; then
  pass "all $MUT_TOTAL independent malformed/truncated/corrupt/out-of-range/limit program mutations rejected cleanly (rc=2, no stdout, single diagnostic)"
else
  fail "malformed rejection: $MUT_OK/$MUT_TOTAL passed"
fi
# No-execution proof: malformed checksum program with huge n must reject immediately.
BAD_CRC_FILE=$(awk -F'\t' '$2=="hdr_checksum_bad"{print $1; exit}' \
  "$LOGDIR/mutations_default/manifest.tsv")
if [ -n "$BAD_CRC_FILE" ]; then
  timeout 5 "$BIN" --program "$LOGDIR/mutations_default/$BAD_CRC_FILE" 100000000 \
    >"$WORK/noexec.out" 2>"$WORK/noexec.err"; rc=$?
  if [ "$rc" -eq 2 ] && [ ! -s "$WORK/noexec.out" ] && \
     grep -q '^lj3_seed: program error: ' "$WORK/noexec.err"; then
    pass "malformed program rejected before guest execution (huge n returns rc2 immediately)"
  else
    fail "malformed program no-execution probe failed rc=$rc"
  fi
fi
# Loader API harness ASan over ALL mutations + prefixes + repeated load/free.
if [ -x "$LOGDIR/loader_harness_asan" ]; then
  SAN_ENV="ASAN_OPTIONS=detect_leaks=1:abort_on_error=1:detect_stack_use_after_return=1 UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1"
  env $SAN_ENV timeout 300 "$LOGDIR/loader_harness_asan" \
    "$DEF_PROG" "$LOGDIR/mutations_default" "$LOGDIR/valid_mutations" \
    >"$LOGDIR/harness_asan_default.out" 2>"$LOGDIR/harness_asan_default.err"
  hrc=$?
  if [ "$hrc" -eq 0 ] && grep -q '^LOADER_HARNESS_OK ' "$LOGDIR/harness_asan_default.out" && \
     ! grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$LOGDIR/harness_asan_default.err"; then
    pass "ASan/UBSan/LSan loader API harness clean over prefixes/repeated load-free/all default mutations: $(head -1 "$LOGDIR/harness_asan_default.out")"
  else
    fail "ASan loader API harness failed rc=$hrc"
    tail -30 "$LOGDIR/harness_asan_default.err" 2>/dev/null || true
  fi
  env $SAN_ENV timeout 300 "$LOGDIR/loader_harness_asan" \
    "$TOP_PROG" "$LOGDIR/mutations_toplevel" "$LOGDIR/valid_mutations" \
    >"$LOGDIR/harness_asan_toplevel.out" 2>"$LOGDIR/harness_asan_toplevel.err"
  hrc=$?
  if [ "$hrc" -eq 0 ] && grep -q '^LOADER_HARNESS_OK ' "$LOGDIR/harness_asan_toplevel.out" && \
     ! grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$LOGDIR/harness_asan_toplevel.err"; then
    pass "ASan/UBSan/LSan loader API harness clean over toplevel mutations: $(head -1 "$LOGDIR/harness_asan_toplevel.out")"
  else
    fail "ASan loader API harness (toplevel) failed rc=$hrc"
    tail -30 "$LOGDIR/harness_asan_toplevel.err" 2>/dev/null || true
  fi
  env $SAN_ENV timeout 300 "$LOGDIR/loader_harness_asan" \
    "$PHI_PROG" "$LOGDIR/mutations_phi_swap" "$LOGDIR/valid_mutations" \
    >"$LOGDIR/harness_asan_phi_swap.out" 2>"$LOGDIR/harness_asan_phi_swap.err"
  hrc=$?
  if [ "$hrc" -eq 0 ] && grep -q '^LOADER_HARNESS_OK ' "$LOGDIR/harness_asan_phi_swap.out" && \
     ! grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$LOGDIR/harness_asan_phi_swap.err"; then
    pass "ASan/UBSan/LSan loader API harness clean over phi_swap mutations: $(head -1 "$LOGDIR/harness_asan_phi_swap.out")"
  else
    fail "ASan loader API harness (phi_swap) failed rc=$hrc"
    tail -30 "$LOGDIR/harness_asan_phi_swap.err" 2>/dev/null || true
  fi
fi
if [ -x "$LOGDIR/loader_only" ]; then
  timeout 60 "$LOGDIR/loader_only" "$DEF_PROG" "$LOGDIR/mutations_default" \
    "$LOGDIR/valid_mutations" >"$LOGDIR/harness_plain.out" 2>"$LOGDIR/harness_plain.err"
  hrc=$?
  if [ "$hrc" -eq 0 ] && grep -q '^LOADER_HARNESS_OK ' "$LOGDIR/harness_plain.out"; then
    pass "plain loader-only harness clean (no generated C/kernel linked): $(head -1 "$LOGDIR/harness_plain.out")"
  else
    fail "plain loader-only harness failed rc=$hrc"
    tail -20 "$LOGDIR/harness_plain.err" 2>/dev/null || true
  fi
  timeout 60 "$LOGDIR/loader_only" "$PHI_PROG" "$LOGDIR/mutations_phi_swap" \
    "$LOGDIR/valid_mutations" >"$LOGDIR/harness_plain_phi.out" 2>"$LOGDIR/harness_plain_phi.err"
  hrc=$?
  if [ "$hrc" -eq 0 ] && grep -q '^LOADER_HARNESS_OK ' "$LOGDIR/harness_plain_phi.out"; then
    pass "plain loader-only harness clean over phi_swap mutations: $(head -1 "$LOGDIR/harness_plain_phi.out")"
  else
    fail "plain loader-only harness (phi_swap) failed rc=$hrc"
    tail -20 "$LOGDIR/harness_plain_phi.err" 2>/dev/null || true
  fi
fi

# ---------------------------------------------------------------------------
# 6. ASan/UBSan/LSan standalone loaded execution + malformed error paths
# ---------------------------------------------------------------------------
echo "--- section 6: ASan/UBSan/LSan standalone seed loaded paths ---"
if [ -x "$ASAN_BIN" ]; then
  SAN_ENV="ASAN_OPTIONS=detect_leaks=1:abort_on_error=1:detect_stack_use_after_return=1 UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1"
  if ldd "$ASAN_BIN" 2>&1 | grep -Eqi 'luajit|liblua'; then
    fail "ASan binary links libluajit/liblua"
  else
    pass "ASan binary does not link libluajit/liblua"
  fi
  for an in 0 17 50 257; do
    timeout 30 "$LUAJIT" -joff "$ORACLE" "$GUEST" "$an" >"$WORK/asan_stock.out" 2>/dev/null
    env $SAN_ENV timeout 30 "$ASAN_BIN" --program "$DEF_PROG" "$an" \
      >"$WORK/asan.out" 2>"$WORK/asan.err"; rc=$?
    if [ "$rc" -eq 0 ] && cmp -s "$WORK/asan_stock.out" "$WORK/asan.out" && \
       ! sanitizer_diag "$WORK/asan.err" && [ ! -s "$WORK/asan.err" ]; then
      pass "ASan loaded default vector n=$an matches stock, no sanitizer/leak diag"
    else
      fail "ASan loaded vector n=$an failed/mismatch/sanitizer rc=$rc"
      tail -20 "$WORK/asan.err" 2>/dev/null || true
    fi
  done
  timeout 30 "$LUAJIT" -joff "$ORACLE" "$GUEST" 17 >"$WORK/asan_stock17.out" 2>/dev/null
  env $SAN_ENV timeout 60 "$ASAN_BIN" --program "$DEF_PROG" --stress --gc-stats 17 \
    >"$WORK/asan_stress.out" 2>"$WORK/asan_stress.err"; rc=$?
  if [ "$rc" -eq 0 ] && cmp -s "$WORK/asan_stock17.out" "$WORK/asan_stress.out" && \
     grep -q 'live_objects=0' "$WORK/asan_stress.err" && \
     grep -q 'live_bytes=0' "$WORK/asan_stress.err" && \
     grep -q 'root_frames=0' "$WORK/asan_stress.err" && \
     grep -q 'temp_roots=0' "$WORK/asan_stress.err" && \
     ! sanitizer_diag "$WORK/asan_stress.err"; then
    pass "ASan loaded --stress --gc-stats 17 matches stock, live=0/roots=0, no sanitizer diag"
  else
    fail "ASan loaded stress failed/mismatch/leak rc=$rc"
    tail -20 "$WORK/asan_stress.err" 2>/dev/null || true
  fi
  env $SAN_ENV timeout 60 "$ASAN_BIN" --program "$ALT_PROG" --stress --gc-stats 17 \
    >"$WORK/asan_alt.out" 2>"$WORK/asan_alt.err"; rc=$?
  timeout 30 "$LUAJIT" -joff "$ORACLE" "$ALT_GUEST" 17 >"$WORK/asan_alt_stock.out" 2>/dev/null
  if [ "$rc" -eq 0 ] && cmp -s "$WORK/asan_alt_stock.out" "$WORK/asan_alt.out" && \
     grep -q 'live_objects=0' "$WORK/asan_alt.err" && \
     ! sanitizer_diag "$WORK/asan_alt.err"; then
    pass "ASan loaded alternate guest stress matches stock, no leak/sanitizer diag"
  else
    fail "ASan loaded alt stress failed/mismatch/leak rc=$rc"
  fi
  timeout 30 "$LUAJIT" -joff "$ORACLE" "$GUEST" 33 >"$WORK/asan_rep_stock.out" 2>/dev/null
  env $SAN_ENV timeout 60 "$ASAN_BIN" --program "$DEF_PROG" --repeat 4 --gc-stats 33 \
    >"$WORK/asan_rep.out" 2>"$WORK/asan_rep.err"; rc=$?
  if [ "$rc" -eq 0 ] && cmp -s "$WORK/asan_rep_stock.out" "$WORK/asan_rep.out" && \
     grep -q 'live_objects=0' "$WORK/asan_rep.err" && \
     grep -q 'root_frames=0' "$WORK/asan_rep.err" && \
     ! sanitizer_diag "$WORK/asan_rep.err"; then
    pass "ASan loaded --repeat 4 --gc-stats 33 matches stock, live=0/roots=0, no sanitizer diag"
  else
    fail "ASan loaded repeat failed/mismatch/leak rc=$rc"
    tail -20 "$WORK/asan_rep.err" 2>/dev/null || true
  fi
  # Representative malformed error paths under ASan (all categories).
  ASAN_REJ_OK=0; ASAN_REJ_TOTAL=0
  for mdir in "$LOGDIR/mutations_default" "$LOGDIR/mutations_toplevel" \
              "$LOGDIR/mutations_phi_swap"; do
    manifest="$mdir/manifest.tsv"
    while IFS=$'\t' read -r fname name desc; do
      case "$name" in
        hdr_magic_byte0|hdr_checksum_bad|hdr_format_version_2|\
        hdr_header_size_273|hdr_flags_1|hdr_total_size_max64|\
        hdr_section_count_12|hdr_reserved2_hi1|hdr_entry_proto_oob|\
        hdr_max_phis_limit|sec_00_protos_reserved1|sec_01_consts_count_limit|\
        sec_11_strdata_count_limit|sec_12_childids_off_plus1|\
        const0_kind_5|block0_entry_nphis1|phi0_dst_zero|phiarg0_val_zero|\
        instr0_op_unknown|term0_op_zero|trailing_consts|trailing_childids|\
        synth_protos_limit|synth_strdata_limit|synth_file_over_16m|trunc_272)
          ASAN_REJ_TOTAL=$((ASAN_REJ_TOTAL + 1))
          env $SAN_ENV timeout 10 "$ASAN_BIN" --program "$mdir/$fname" 17 \
            >"$WORK/arej.out" 2>"$WORK/arej.err"; arc=$?
          if [ "$arc" -eq 2 ] && [ ! -s "$WORK/arej.out" ] && \
             [ "$(wc -l <"$WORK/arej.err")" -eq 1 ] && \
             grep -q '^lj3_seed: program error: ' "$WORK/arej.err" && \
             ! sanitizer_diag "$WORK/arej.err"; then
            ASAN_REJ_OK=$((ASAN_REJ_OK + 1))
          else
            fail "ASan malformed rejection failed: $name rc=$arc"
            tail -10 "$WORK/arej.err" 2>/dev/null || true
          fi ;;
      esac
    done <"$manifest"
  done
  if [ "$ASAN_REJ_TOTAL" -gt 0 ] && [ "$ASAN_REJ_OK" -eq "$ASAN_REJ_TOTAL" ]; then
    pass "ASan/UBSan/LSan malformed --program error paths clean ($ASAN_REJ_OK/$ASAN_REJ_TOTAL)"
  else
    fail "ASan malformed error paths: $ASAN_REJ_OK/$ASAN_REJ_TOTAL"
  fi
  env $SAN_ENV timeout 10 "$ASAN_BIN" --program "$WORK/no-such.vmprog" 17 \
    >"$WORK/amiss.out" 2>"$WORK/amiss.err"; arc=$?
  if [ "$arc" -eq 2 ] && [ ! -s "$WORK/amiss.out" ] && \
     grep -q '^lj3_seed: program error: ' "$WORK/amiss.err" && \
     ! sanitizer_diag "$WORK/amiss.err"; then
    pass "ASan missing program file path clean (rc=2, no leak/sanitizer)"
  else
    fail "ASan missing program path failed rc=$arc"
  fi
else
  fail "ASan binary missing; skipped loaded sanitizer checks"
fi

# ---------------------------------------------------------------------------
# 7. Linkage/isolation/source audit
# ---------------------------------------------------------------------------
echo "--- section 7: linkage/isolation/source audit ---"
timeout 30 "$LUAJIT" -joff "$ORACLE" "$GUEST" 17 >"$LOGDIR/stock17.out" 2>/dev/null
SEED_AUDIT_EXPECT_STDOUT="$LOGDIR/stock17.out" \
  timeout 60 bash "$AUDIT" "$LOGDIR/lj3_seed_build1" default >"$LOGDIR/audit_default.log" 2>&1
arc=$?
if [ "$arc" -eq 0 ]; then pass "linkage/isolation audit default ELF passed"; else fail "default linkage audit failed rc=$arc"; tail -30 "$LOGDIR/audit_default.log"; fi
SEED_AUDIT_EXPECT_STDOUT="$LOGDIR/stock17.out" \
  timeout 60 bash "$AUDIT" "$LOGDIR/lj3_seed_build1" loaded "$DEF_PROG" >"$LOGDIR/audit_loaded.log" 2>&1
arc=$?
if [ "$arc" -eq 0 ]; then pass "linkage/isolation audit loaded-program ELF passed"; else fail "loaded linkage audit failed rc=$arc"; tail -30 "$LOGDIR/audit_loaded.log"; fi
timeout 30 "$LUAJIT" -joff "$ORACLE" "$ALT_GUEST" 17 >"$LOGDIR/alt17.out" 2>/dev/null
SEED_AUDIT_EXPECT_STDOUT="$LOGDIR/alt17.out" \
  timeout 60 bash "$AUDIT" "$LOGDIR/lj3_seed_build1" loaded "$ALT_PROG" >"$LOGDIR/audit_loaded_alt.log" 2>&1
arc=$?
if [ "$arc" -eq 0 ]; then pass "linkage/isolation audit default ELF loading unrelated alt program passed"; else fail "loaded alt linkage audit failed rc=$arc"; tail -30 "$LOGDIR/audit_loaded_alt.log"; fi
SEED_AUDIT_EXPECT_STDOUT="$LOGDIR/stock17.out" \
  timeout 60 bash "$AUDIT" "$LOGDIR/lj3_seed_conly" default >"$LOGDIR/audit_conly.log" 2>&1
arc=$?
if [ "$arc" -eq 0 ]; then pass "linkage/isolation audit SEED_REGEN=0 C-only ELF passed"; else fail "C-only linkage audit failed rc=$arc"; tail -30 "$LOGDIR/audit_conly.log"; fi
SEED_AUDIT_EXPECT_STDOUT="$LOGDIR/stock17.out" \
  timeout 60 bash "$AUDIT" "$LOGDIR/lj3_seed_conly" loaded "$DEF_PROG" >"$LOGDIR/audit_conly_loaded.log" 2>&1
arc=$?
if [ "$arc" -eq 0 ]; then pass "linkage/isolation audit C-only ELF loading external program passed"; else fail "C-only loaded audit failed rc=$arc"; tail -30 "$LOGDIR/audit_conly_loaded.log"; fi
timeout 60 bash "$AUDIT" "$LOGDIR/loader_only" auditonly >"$LOGDIR/audit_loader_only.log" 2>&1
arc=$?
if [ "$arc" -eq 0 ]; then pass "linkage audit loader-only ELF (no generated C/kernel) libc-only passed"; else fail "loader-only linkage audit failed rc=$arc"; tail -30 "$LOGDIR/audit_loader_only.log"; fi

RUNTIME_FILES="$ROOT/v3/kernel/kabi.h $ROOT/v3/kernel/kinternal.h $ROOT/v3/kernel/kops.c $ROOT/v3/kernel/kstate.c $ROOT/v3/kernel/kstr.c $ROOT/v3/kernel/ktab.c $ROOT/v3/kernel/kfunc.c $ROOT/v3/seed/seed_main.c $ROOT/v3/seed/vm_engine.c $ROOT/v3/seed/vm_engine.h $ROOT/v3/seed/vm_guest.h $ROOT/v3/seed/vm_loader.c $ROOT/v3/seed/vm_loader.h $ROOT/v3/seed/generated_guest.c"
if grep -Eq '#include[[:space:]]*["<](lua\.h|lauxlib\.h|lualib\.h|lj_(obj|str|tab|gc|parse|vm|bc|func|dispatch|state|api|lex|load|prof|trace|ircall|asm)[A-Za-z0-9_]*\.h)' $RUNTIME_FILES; then
  fail "runtime source includes host LuaJIT header"
else
  pass "runtime source includes no host LuaJIT headers"
fi
if grep -Eq '(^|[^A-Za-z0-9_])(lua_|luaL_|luaJIT_|lj_vm_|lj_parse_|lj_dispatch_|lj_str_|lj_tab_|lj_gc_|lj_state_|lj_alloc_)[A-Za-z0-9_]*' $RUNTIME_FILES; then
  fail "runtime source references host LuaJIT symbols"
else
  pass "runtime source references no host LuaJIT symbols"
fi
SPAWN_RE='(^|[^A-Za-z0-9_])(system|popen|execl|execle|execlp|execv|execve|execvp|execvpe|fork|vfork|posix_spawn|dlopen|dlsym)[[:space:]]*\('
if grep -En "$SPAWN_RE" $RUNTIME_FILES; then
  fail "runtime source calls spawn/dlopen API"
else
  pass "runtime source calls no spawn/dlopen API"
fi
if grep -q 'lj3_seed_vm_program_load' "$ROOT/v3/seed/seed_main.c" && \
   grep -q 'lj3_seed_vm_program_parse' "$ROOT/v3/seed/vm_loader.c" && \
   grep -q 'lj3_seed_vm_program_free' "$ROOT/v3/seed/vm_loader.c" && \
   grep -q 'malloc\|calloc' "$ROOT/v3/seed/vm_loader.c" && \
   grep -q 'free(' "$ROOT/v3/seed/vm_loader.c" && \
   grep -q 'case VM_OP_CALLM' "$ROOT/v3/seed/vm_engine.c" && \
   grep -q 'k_gc_collect' "$ROOT/v3/kernel/kstate.c"; then
  pass "runtime source audit finds loader API/alloc/free + generic engine + GC markers"
else
  fail "runtime source audit markers missing"
fi
if grep -q 'lj3_seed_vm_program_load(program_path' "$ROOT/v3/seed/seed_main.c" && \
   grep -q 'const VmProgram \*prog = &lj3_seed_program' "$ROOT/v3/seed/seed_main.c"; then
  pass "seed_main keeps compiled-in default route and opt-in --program load path"
else
  fail "seed_main default/opt-in route markers missing"
fi

# ---------------------------------------------------------------------------
# 8. Default regression: implementation scripts + doc_check + docs honesty
# ---------------------------------------------------------------------------
echo "--- section 8: implementation scripts + doc_check + docs honesty ---"
# Restore root default binary built in section 3 (currently present unless overwritten).
if [ -x "$ROOT/v3/seed/lj3_seed" ]; then
  timeout 300 env LUAJIT="$LUAJIT" SEED_BIN="$ROOT/v3/seed/lj3_seed" \
    SEED_ALT_BIN="$ALT_BIN" SEED_GUEST="$GUEST" SEED_ALT_GUEST="$ALT_GUEST" \
    SEED_RUN_TIMEOUT=15 SEED_GEN_TIMEOUT=60 \
    timeout 240 bash "$ROOT/v3/seed/test_m0c_loader.sh" \
    >"$LOGDIR/impl_test_m0c_loader.log" 2>&1
  trc=$?
  if [ "$trc" -eq 0 ] && tail -1 "$LOGDIR/impl_test_m0c_loader.log" | \
       grep -q 'all seed M0c loader tests passed'; then
    PASS_LINES=$(grep -c '^PASS: ' "$LOGDIR/impl_test_m0c_loader.log" || true)
    FAIL_LINES=$(grep -c '^FAIL: ' "$LOGDIR/impl_test_m0c_loader.log" || true)
    pass "implementation test_m0c_loader.sh passed (PASS=$PASS_LINES FAIL=$FAIL_LINES)"
  else
    fail "implementation test_m0c_loader.sh failed rc=$trc"
    tail -40 "$LOGDIR/impl_test_m0c_loader.log"
  fi
else
  fail "root v3/seed/lj3_seed missing before implementation test_m0c_loader.sh"
fi
timeout 900 env SEED_CHECK_ASAN=1 LUAJIT="$LUAJIT" \
  bash "$ROOT/v3/scripts/seed_check.sh" >"$LOGDIR/impl_seed_check_asan.log" 2>&1
 irc=$?
if [ "$irc" -eq 0 ] && tail -1 "$LOGDIR/impl_seed_check_asan.log" | \
     grep -q 'all seed M0b/M0c checks passed'; then
  IPASS=$(grep -c '^PASS: ' "$LOGDIR/impl_seed_check_asan.log" || true)
  IFAIL=$(grep -c '^FAIL: ' "$LOGDIR/impl_seed_check_asan.log" || true)
  pass "SEED_CHECK_ASAN=1 seed_check.sh passed (PASS=$IPASS FAIL=$IFAIL)"
else
  fail "SEED_CHECK_ASAN=1 seed_check.sh failed rc=$irc"
  tail -50 "$LOGDIR/impl_seed_check_asan.log"
fi
timeout 60 bash "$ROOT/v3/scripts/doc_check.sh" >"$LOGDIR/doc_check.log" 2>&1
drc=$?
if [ "$drc" -eq 0 ] && grep -q 'doc_check: failures=0' "$LOGDIR/doc_check.log"; then
  pass "doc_check.sh passed (failures=0)"
else
  fail "doc_check.sh failed rc=$drc"
  tail -30 "$LOGDIR/doc_check.log"
fi

# Docs honesty/limits and documented hash/count consistency.
DOC="$ROOT/v3/docs/SELFHOST_SEED_M0C.md"
if [ -f "$DOC" ]; then
  DOC_FLAT=$(tr '\n' ' ' < "$DOC" | tr -s ' ')
  doc_ok=1
  check_doc() {
    local pat="$1" label="$2"
    if printf '%s\n' "$DOC_FLAT" | grep -Eqi -- "$pat"; then :; else
      fail "M0c doc missing required honest claim: $label"
      doc_ok=0
    fi
  }
  check_doc 'not the official LuaJIT bytecode VM|not an official LuaJIT bytecode' "not official bytecode VM"
  check_doc 'not a host-independent bootstrap fixed point|no host-independent bootstrap' "not bootstrap fixed point"
  check_doc 'dasc' "dasc non-removal statement"
  check_doc 'x86-64' "x86-64 scope"
  check_doc 'stop-the-world' "STW GC"
  check_doc 'CRC-32' "CRC-32"
  check_doc 'not a cryptographic authentication|not authentication|detects accidental corruption' "CRC not auth"
  check_doc 'opt-in' "opt-in loader"
  check_doc 'trusted|untrusted|not a general untrusted-code sandbox' "trusted/untrusted boundary"
  check_doc '256' "256-frame cap"
  check_doc 'narrow' "narrow IR subset"
  check_doc 'host LuaJIT|host-independent' "host generator/oracle requirement"
  if [ "$doc_ok" -eq 1 ]; then
    pass "M0c doc explicitly states non-claims and limits"
  fi
  if printf '%s\n' "$DOC_FLAT" | grep -Eqi 'is the official LuaJIT bytecode VM|is a host-independent bootstrap fixed point|removes host LuaJIT|dasc (has been |is )?removed'; then
    fail "M0c doc contains overclaim wording"
  else
    pass "M0c doc has no overclaim wording detected"
  fi
  # Documented hashes/sizes must match measured independent builds.
  for val in "$DEF_C_SHA" "$DEF_PROG_SHA" "$BIN_SHA" "$ASAN_SHA"; do
    if [ -n "$val" ] && grep -q "$val" "$DOC"; then
      :
    else
      fail "M0c doc missing measured hash value: $val"
    fi
  done
  for pair in "13046:13,046" "6598:6,598" "78560:78,560" "1157544:1,157,544" "3509:3,509"; do
    bare=${pair%%:*}; comma=${pair##*:}
    if grep -q "$bare" "$DOC" || grep -q "$comma" "$DOC"; then :; else
      fail "M0c doc missing measured size value: $bare/$comma"
    fi
  done
  if grep -q "$ALT_PROG_SHA" "$DOC"; then
    pass "M0c doc hashes/sizes match measured default/alt/ELF/ASan values"
  else
    fail "M0c doc alt program hash mismatch (measured $ALT_PROG_SHA)"
  fi
  if grep -q '16 MiB' "$DOC" && grep -q '8 MiB' "$DOC" && \
     grep -q '4096' "$DOC" && grep -q '1,048,576' "$DOC" && \
     grep -q '65,536' "$DOC" && grep -q '272' "$DOC" && \
     grep -q '13' "$DOC"; then
    pass "M0c doc explicit loader limits/header sizes present"
  else
    fail "M0c doc missing explicit limits/header sizes"
  fi
else
  fail "missing M0c doc"
fi

echo "=== SUMMARY: CHECKS=$CHECKS FAILS=$FAILS ==="
if [ "$FAILS" -eq 0 ]; then
  echo "SEED M0c INDEPENDENT VERIFICATION PASSED"
  exit 0
else
  echo "SEED M0c INDEPENDENT VERIFICATION FAILED"
  exit 1
fi
