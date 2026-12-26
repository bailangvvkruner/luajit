#!/usr/bin/env bash
# Independent verifier for LuaJIT v3 selfhost standalone seed M0a (H-S1..H-S8).
# Run INSIDE the remote builder container with the candidate snapshot at ROOT
# (default: directory two levels above this script). Does not modify tracked
# implementation sources; builds host prerequisite + standalone seed and runs
# independent generator/repro/linkage/differential/GC/ASan/negative audits.
set -u

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT="${SEED_VERIFY_ROOT:-$(CDPATH= cd -- "$SCRIPT_DIR/../../.." && pwd)}"
cd "$ROOT" || { echo "FATAL: cannot cd $ROOT" >&2; exit 2; }

LOGDIR="${SEED_VERIFY_LOG_DIR:-$ROOT/seed_verify_logs}"
LUAJIT="${LUAJIT:-$ROOT/src/luajit}"
BIN="${SEED_BIN:-$ROOT/v3/seed/lj3_seed}"
GUESTS="$ROOT/v3/seed/verify/guests"
ORACLE="$ROOT/v3/seed/verify/oracle_ref.lua"
AUDIT="$ROOT/v3/seed/verify/audit_linkage.sh"
BUILD_SH="$ROOT/v3/scripts/seed_build.sh"

FAILS=0
CHECKS=0
pass() { CHECKS=$((CHECKS + 1)); echo "PASS: $*"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL: $*"; }
note() { echo "NOTE: $*"; }

rm -rf "$LOGDIR"
mkdir -p "$LOGDIR/custom" "$LOGDIR/gen_neg" "$LOGDIR/iso"

for tool in timeout make cc file ldd readelf nm strings sha256sum cmp grep sed awk wc mktemp tr; do
  command -v "$tool" >/dev/null 2>&1 || { echo "FATAL: missing tool $tool" >&2; exit 2; }
done

echo "=== M0a independent verification ==="
echo "ROOT=$ROOT LOGDIR=$LOGDIR LUAJIT=$LUAJIT BIN=$BIN"
echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# ---------------------------------------------------------------------------
# 0. Snapshot hygiene before build
# ---------------------------------------------------------------------------
for f in v3/seed/generated_seed.c v3/seed/lj3_seed v3/seed/lj3_seed_asan; do
  if [ -e "$ROOT/$f" ]; then fail "prebuilt artifact present in candidate snapshot: $f"; else pass "no prebuilt $f in snapshot"; fi
done
if [ -f "$ROOT/v3/docs/SELFHOST_SEED_M0.md" ]; then
  pass "implementation doc present: v3/docs/SELFHOST_SEED_M0.md ($(wc -l < "$ROOT/v3/docs/SELFHOST_SEED_M0.md") lines)"
else
  fail "missing implementation doc v3/docs/SELFHOST_SEED_M0.md"
fi
for f in v3/seed/ssa2c.lua v3/seed/guest.lua v3/seed/seed_main.c v3/seed/Makefile v3/scripts/seed_build.sh; do
  [ -f "$ROOT/$f" ] && pass "present $f" || fail "missing $f"
done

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
# 2. Generator determinism, content, negative inputs
# ---------------------------------------------------------------------------
echo "--- section 2: build-time generator ---"
gen() { # gen <guest> <out.c> ; captures stdout/err in $out.log/.err
  local g="$1" o="$2"
  timeout 60 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 \
    "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$g" "$o" >"$o.log" 2>"$o.err"
}

DEFAULT_GEN_1="$LOGDIR/gen_default_1.c"
DEFAULT_GEN_2="$LOGDIR/gen_default_2.c"
DEFAULT_GEN_COPY="$LOGDIR/gen_default_copy.c"
cp "$ROOT/v3/seed/guest.lua" "$LOGDIR/guest_copy.lua"
if gen "$ROOT/v3/seed/guest.lua" "$DEFAULT_GEN_1" && gen "$ROOT/v3/seed/guest.lua" "$DEFAULT_GEN_2" && gen "$LOGDIR/guest_copy.lua" "$DEFAULT_GEN_COPY"; then
  if [ -s "$DEFAULT_GEN_1" ] && cmp -s "$DEFAULT_GEN_1" "$DEFAULT_GEN_2"; then
    pass "default generator byte-deterministic across repeated runs"
  else
    fail "default generator nondeterministic or empty"
  fi
  if cmp -s "$DEFAULT_GEN_1" "$DEFAULT_GEN_COPY"; then
    pass "default generated C independent of input/output path"
  else
    note "generated C differs when input path/name changes (investigate path embedding)"
  fi
else
  fail "default generator run failed"
  cat "$DEFAULT_GEN_1.err" 2>/dev/null || true
fi
DEF_GEN_SHA=$(sha256sum "$DEFAULT_GEN_1" 2>/dev/null | awk '{print $1}')
echo "default_generated_c_sha256=$DEF_GEN_SHA bytes=$(wc -c < "$DEFAULT_GEN_1" 2>/dev/null || echo 0)"
if grep -q 'goto B' "$DEFAULT_GEN_1" && grep -q 'k_table_set' "$DEFAULT_GEN_1" &&
   grep -q 'k_table_get' "$DEFAULT_GEN_1" && grep -q 'k_concat' "$DEFAULT_GEN_1" &&
   grep -q 'lj3_seed_guest' "$DEFAULT_GEN_1" && grep -q 'k_frame_enter' "$DEFAULT_GEN_1"; then
  pass "default generated C has CFG labels/gotos and guest kernel operations"
else
  fail "default generated C lacks expected CFG/guest kernel operations"
fi
if grep -Eq '#include[[:space:]]*["<](lua\.h|lauxlib\.h|lualib\.h|lj_(obj|str|tab|gc|parse|vm|bc|func|dispatch|state|api|lex|load|prof|trace|ircall|asm)[A-Za-z0-9_]*\.h)' "$DEFAULT_GEN_1"; then
  fail "default generated C includes host LuaJIT headers"
else
  pass "default generated C includes no host LuaJIT headers"
fi
if grep -Eq '(^|[^A-Za-z0-9_])(lua_|luaL_|luaJIT_|lj_vm_|lj_parse_|lj_dispatch_|system\(|popen\(|dlopen\()' "$DEFAULT_GEN_1"; then
  fail "default generated C references host LuaJIT or spawn/dlopen APIs"
else
  pass "default generated C references no host LuaJIT/spawn/dlopen APIs"
fi
echo "default_gen_head:"; head -12 "$DEFAULT_GEN_1" | sed 's/^/  /'

# Positive custom guests: deterministic, distinct generated C, expected ops.
for gname in arith control tables; do
  gfile="$GUESTS/$gname.lua"
  g1="$LOGDIR/gen_${gname}_1.c"; g2="$LOGDIR/gen_${gname}_2.c"
  if [ ! -f "$gfile" ]; then fail "missing verifier guest $gfile"; continue; fi
  if gen "$gfile" "$g1" && gen "$gfile" "$g2"; then
    if [ -s "$g1" ] && cmp -s "$g1" "$g2"; then
      pass "generator deterministic for custom guest $gname"
    else
      fail "generator nondeterministic for custom guest $gname"
    fi
    sha=$(sha256sum "$g1" | awk '{print $1}')
    echo "custom_${gname}_generated_c_sha256=$sha bytes=$(wc -c < "$g1")"
    if [ "$sha" = "$DEF_GEN_SHA" ]; then
      fail "custom guest $gname generated identical C to default guest (hardcoded generator?)"
    else
      pass "custom guest $gname produces distinct generated C"
    fi
    if grep -q 'lj3_seed_guest' "$g1" && grep -q 'goto B' "$g1"; then
      pass "custom guest $gname generated C has guest body/CFG"
    else
      fail "custom guest $gname generated C lacks guest body/CFG"
    fi
  else
    fail "generator failed on positive custom guest $gname: $(cat "$g1.err" 2>/dev/null || true)"
  fi
done

# Negative generator inputs (malformed/unsupported/wrong cli/out).
NEG="$LOGDIR/gen_neg"
printf 'return function(n) return ( n + \n' > "$NEG/bad_syntax.lua"
printf 'return function(n) local s=0 for i=1,n do s=s+i end return s end\n' > "$NEG/unsupported_for.lua"
printf 'return function(n) return n + math_abs(n) end\n' > "$NEG/unsupported_call.lua"
printf 'return function(n, m) return n + m end\n' > "$NEG/wrong_arity.lua"
printf 'return function(...) return 1 end\n' > "$NEG/vararg.lua"
printf 'return function(n) local function f(x) return x + 1 end return f(n) end\n' > "$NEG/nested.lua"
printf 'return function(n) return n, n end\n' > "$NEG/multiret.lua"
: > "$NEG/empty.lua"
printf 'return 1\n' > "$NEG/nonfunction.lua"

expect_gen_reject() {
  local label="$1" src="$2"
  local out="$NEG/rejected_$label.c"
  printf 'sentinel\n' > "$out"
  if timeout 30 "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$src" "$out" >"$NEG/$label.out" 2>"$NEG/$label.err"; then
    fail "generator accepted invalid input: $label"
    return
  fi
  if [ -e "$out" ]; then fail "generator left stale output on failure: $label"; else pass "generator rejects $label and removes stale output"; fi
  if [ -s "$NEG/$label.err" ] && grep -q '^ssa2c:' "$NEG/$label.err"; then
    pass "generator diagnostic clean for $label"
  else
    fail "generator diagnostic missing/malformed for $label: $(head -3 "$NEG/$label.err" 2>/dev/null)"
  fi
  if grep -q 'stack traceback' "$NEG/$label.err"; then fail "generator leaked Lua traceback for $label"; else pass "no traceback for $label"; fi
  if ls "$NEG" >/dev/null 2>&1 && find "$NEG" -maxdepth 1 -name '*.tmp' | grep -q .; then
    fail "generator left .tmp file on failure: $label"
  fi
}
for lab in bad_syntax unsupported_for unsupported_call wrong_arity vararg nested multiret empty nonfunction; do
  expect_gen_reject "$lab" "$NEG/$lab.lua"
done
# Missing input, wrong argc, help.
printf 'sentinel\n' > "$NEG/rejected_missing.c"
if timeout 15 "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$NEG/does_not_exist.lua" "$NEG/rejected_missing.c" >"$NEG/missing.out" 2>"$NEG/missing.err"; then
  fail "generator accepted missing source"
else
  [ -e "$NEG/rejected_missing.c" ] && fail "stale output left for missing source" || pass "missing source rejected with stale output removed"
  grep -q '^ssa2c:' "$NEG/missing.err" && pass "missing source diagnostic" || fail "missing source diagnostic malformed"
fi
if timeout 15 "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" >"$NEG/argc0.out" 2>"$NEG/argc0.err"; then
  fail "generator accepted zero args"
else
  pass "generator rejects zero args"
fi
if timeout 15 "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$ROOT/v3/seed/guest.lua" "$NEG/argc1.c" extra >"$NEG/argc3.out" 2>"$NEG/argc3.err"; then
  fail "generator accepted extra arg"
else
  [ -e "$NEG/argc1.c" ] && fail "generator left output on wrong argc" || pass "generator rejects wrong argc without output"
fi
if timeout 15 "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" --help >"$NEG/help.out" 2>"$NEG/help.err" && grep -q 'usage:' "$NEG/help.out"; then
  pass "generator --help prints usage rc=0"
else
  fail "generator --help failed"
fi
# Output directory missing: must fail cleanly, no crash/traceback.
if timeout 15 "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" "$ROOT/v3/seed/guest.lua" "$NEG/no_such_dir/out.c" >"$NEG/outdir.out" 2>"$NEG/outdir.err"; then
  fail "generator succeeded writing to missing output directory"
else
  if grep -q 'stack traceback' "$NEG/outdir.err"; then fail "generator leaked traceback for missing output dir"; else pass "generator rejects missing output dir without traceback"; fi
fi

# ---------------------------------------------------------------------------
# 3. Documented build reproducibility + C-only mode + failure hygiene
# ---------------------------------------------------------------------------
echo "--- section 3: build/reproducibility ---"
rm -f "$ROOT/v3/seed/generated_seed.c" "$ROOT/v3/seed/generated_seed.c.tmp" "$ROOT/v3/seed/lj3_seed" "$ROOT/v3/seed/lj3_seed_asan"
BUILD1_LOG="$LOGDIR/seed_build_1.log"
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_BIN="$BIN" \
  "$BUILD_SH" >"$BUILD1_LOG" 2>&1
RC1=$?
if [ "$RC1" -eq 0 ] && [ -x "$BIN" ]; then pass "documented seed_build.sh clean build rc=0"; else fail "seed_build.sh build failed rc=$RC1"; fi
GEN_SHA_1=$(sha256sum "$ROOT/v3/seed/generated_seed.c" 2>/dev/null | awk '{print $1}')
BIN_SHA_1=$(sha256sum "$BIN" 2>/dev/null | awk '{print $1}')
BIN_SIZE=$(wc -c < "$BIN" 2>/dev/null || echo 0)
echo "build1: generated_c_sha256=$GEN_SHA_1 binary_sha256=$BIN_SHA_1 size=$BIN_SIZE"
if [ "$GEN_SHA_1" = "$DEF_GEN_SHA" ]; then pass "build script generated C equals direct generator output"; else fail "build script generated C differs from direct generator output"; fi
if [ -s "$BUILD1_LOG" ] && ! grep -Eqi 'error:|warning:' "$BUILD1_LOG"; then pass "seed build log has no error/warning lines"; else note "seed build log has diagnostic lines (inspect)"; fi
cp "$BIN" "$LOGDIR/seed_bin_1" 2>/dev/null || true

# Rebuild with different SOURCE_DATE_EPOCH.
rm -f "$ROOT/v3/seed/generated_seed.c" "$ROOT/v3/seed/lj3_seed"
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=1700000000 SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_BIN="$BIN" \
  "$BUILD_SH" >"$LOGDIR/seed_build_2.log" 2>&1
RC2=$?
GEN_SHA_2=$(sha256sum "$ROOT/v3/seed/generated_seed.c" 2>/dev/null | awk '{print $1}')
BIN_SHA_2=$(sha256sum "$BIN" 2>/dev/null | awk '{print $1}')
echo "build2: generated_c_sha256=$GEN_SHA_2 binary_sha256=$BIN_SHA_2"
if [ "$RC2" -eq 0 ] && [ "$GEN_SHA_1" = "$GEN_SHA_2" ] && [ "$BIN_SHA_1" = "$BIN_SHA_2" ]; then
  pass "clean rebuild with different SOURCE_DATE_EPOCH is byte-identical (C and ELF)"
else
  fail "rebuild not byte-identical (rc2=$RC2 gen=$GEN_SHA_1/$GEN_SHA_2 bin=$BIN_SHA_1/$BIN_SHA_2)"
fi

# Temp-copy build (different path) + SEED_REGEN=0 C-only with nonexistent host.
TMP_BUILD="$LOGDIR/custom/repro"
mkdir -p "$TMP_BUILD"
cp -a "$ROOT/v3" "$TMP_BUILD/v3"
rm -f "$TMP_BUILD/v3/seed/generated_seed.c" "$TMP_BUILD/v3/seed/lj3_seed" "$TMP_BUILD/v3/seed/lj3_seed_asan" "$TMP_BUILD/v3/kernel/"*.o
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_BIN="$TMP_BUILD/lj3_seed" \
  "$TMP_BUILD/v3/scripts/seed_build.sh" >"$LOGDIR/seed_build_tmppath.log" 2>&1
RCT=$?
SHA_TMP=$(sha256sum "$TMP_BUILD/lj3_seed" 2>/dev/null | awk '{print $1}')
if [ "$RCT" -eq 0 ] && [ "$SHA_TMP" = "$BIN_SHA_1" ]; then
  pass "temp-path clean build byte-identical (path-independent ELF)"
else
  note "temp-path build differs or failed (rc=$RCT sha=$SHA_TMP vs $BIN_SHA_1)"
fi

# C-only build in temp copy with no host LuaJIT available.
rm -f "$TMP_BUILD/lj3_seed" "$TMP_BUILD/v3/seed/generated_seed.c"
cp "$ROOT/v3/seed/generated_seed.c" "$TMP_BUILD/v3/seed/generated_seed.c"
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=0 LUAJIT=/nonexistent/luajit SEED_BIN="$TMP_BUILD/lj3_seed_c" \
  "$TMP_BUILD/v3/scripts/seed_build.sh" >"$LOGDIR/seed_build_conly.log" 2>&1
RCC=$?
SHA_C=$(sha256sum "$TMP_BUILD/lj3_seed_c" 2>/dev/null | awk '{print $1}')
if [ "$RCC" -eq 0 ] && [ -x "$TMP_BUILD/lj3_seed_c" ] && [ "$SHA_C" = "$BIN_SHA_1" ]; then
  pass "SEED_REGEN=0 C-only build succeeds without host LuaJIT and matches ELF"
else
  fail "SEED_REGEN=0 C-only build failed or differs (rc=$RCC sha=$SHA_C vs $BIN_SHA_1)"
fi

# REGEN=0 missing generated C must fail and remove stale BIN.
rm -f "$TMP_BUILD/v3/seed/generated_seed.c"
printf 'stale\n' > "$TMP_BUILD/lj3_seed_c"
if timeout 60 env SEED_REGEN=0 LUAJIT=/nonexistent/luajit SEED_BIN="$TMP_BUILD/lj3_seed_c" \
    "$TMP_BUILD/v3/scripts/seed_build.sh" >"$LOGDIR/seed_build_cmissing.log" 2>&1; then
  fail "SEED_REGEN=0 succeeded without generated C"
else
  [ -e "$TMP_BUILD/lj3_seed_c" ] && fail "failed C-only build left stale BIN" || pass "failed C-only build removes stale BIN"
fi

# Missing host with REGEN=1 must fail and remove stale BIN/generated C.
rm -f "$TMP_BUILD/v3/seed/generated_seed.c"
printf 'stale\n' > "$TMP_BUILD/lj3_seed_badhost"
printf 'stale\n' > "$TMP_BUILD/v3/seed/generated_seed.c"
if timeout 60 env SEED_REGEN=1 LUAJIT=/nonexistent/luajit SEED_BIN="$TMP_BUILD/lj3_seed_badhost" \
    "$TMP_BUILD/v3/scripts/seed_build.sh" >"$LOGDIR/seed_build_nohost.log" 2>&1; then
  fail "build succeeded with missing host generator"
else
  if [ -e "$TMP_BUILD/lj3_seed_badhost" ] || [ -e "$TMP_BUILD/v3/seed/generated_seed.c" ]; then
    fail "failed missing-host build left stale artifacts"
  else
    pass "failed missing-host build removes stale BIN/generated C"
  fi
fi

# Bad guest through documented build script removes stale outputs.
cp "$NEG/bad_syntax.lua" "$TMP_BUILD/v3/seed/guest.lua"
printf 'stale\n' > "$TMP_BUILD/lj3_seed_badguest"
printf 'stale\n' > "$TMP_BUILD/v3/seed/generated_seed.c"
if timeout 60 env SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_BIN="$TMP_BUILD/lj3_seed_badguest" \
    "$TMP_BUILD/v3/scripts/seed_build.sh" >"$LOGDIR/seed_build_badguest.log" 2>&1; then
  fail "build script accepted malformed guest source"
else
  if [ -e "$TMP_BUILD/lj3_seed_badguest" ] || [ -e "$TMP_BUILD/v3/seed/generated_seed.c" ]; then
    fail "failed bad-guest build left stale artifacts"
  else
    pass "failed bad-guest build removes stale BIN/generated C"
  fi
fi
# restore temp guest for later custom builds? this dir only for repro; fine.

# ---------------------------------------------------------------------------
# 4. Standalone/linkage/isolated audit
# ---------------------------------------------------------------------------
echo "--- section 4: standalone/linkage audit ---"
timeout 30 bash "$AUDIT" "$BIN" -- 17 >"$LOGDIR/audit_main.log" 2>&1
AUDIT_RC=$?
cat "$LOGDIR/audit_main.log"
if [ "$AUDIT_RC" -eq 0 ]; then pass "standalone linkage audit passed (file/ldd/readelf/nm/strings/isolated run)"; else fail "standalone linkage audit failed (rc=$AUDIT_RC)"; fi
ISO_LINE=$(grep -E 'isolated_rc=' "$LOGDIR/audit_main.log" | tail -1 || true)
echo "$ISO_LINE"
strings -a "$BIN" > "$LOGDIR/bin_strings.txt" 2>/dev/null || true
if grep -Eqi 'libluajit|liblua|/workspace|luajit' "$LOGDIR/bin_strings.txt"; then
  fail "binary strings mention host LuaJIT or repo path"
  grep -Ei 'libluajit|liblua|/workspace|luajit' "$LOGDIR/bin_strings.txt" | head -10 || true
else
  pass "binary strings contain no host LuaJIT/repo path"
fi

# ---------------------------------------------------------------------------
# 5. Independent differential semantics (default guest, unseen vectors)
# ---------------------------------------------------------------------------
echo "--- section 5: differential default guest ---"
VECTORS="-100 -7 -1 0 0.125 0.5 1 1.5 2 2.5 3 4 5 6 7 8 10 17 23 31 42 50 64 77 99 100 123 200 257 333 511 999 1000"
VEC_COUNT=0
VEC_OK=0
VEC_FAIL_START=$FAILS
for n in $VECTORS; do
  VEC_COUNT=$((VEC_COUNT + 1))
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$ROOT/v3/seed/guest.lua" "$n" >"$LOGDIR/vec_${VEC_COUNT}_stock.out" 2>"$LOGDIR/vec_${VEC_COUNT}_stock.err"
  RCS=$?
  timeout 20 "$BIN" "$n" >"$LOGDIR/vec_${VEC_COUNT}_seed.out" 2>"$LOGDIR/vec_${VEC_COUNT}_seed.err"
  RCE=$?
  if [ "$RCS" -ne 0 ] || [ "$RCE" -ne 0 ]; then
    fail "vector n=$n rc mismatch/failure stock=$RCS seed=$RCE"
    continue
  fi
  okvec=1
  if ! cmp -s "$LOGDIR/vec_${VEC_COUNT}_stock.out" "$LOGDIR/vec_${VEC_COUNT}_seed.out"; then
    fail "differential mismatch n=$n: stock=$(tr -d '\n' < "$LOGDIR/vec_${VEC_COUNT}_stock.out") seed=$(tr -d '\n' < "$LOGDIR/vec_${VEC_COUNT}_seed.out")"
    okvec=0
  fi
  if [ -s "$LOGDIR/vec_${VEC_COUNT}_seed.err" ]; then
    fail "seed wrote stderr on valid vector n=$n: $(head -2 "$LOGDIR/vec_${VEC_COUNT}_seed.err")"
    okvec=0
  fi
  [ "$okvec" -eq 1 ] && VEC_OK=$((VEC_OK + 1))
done
if [ "$VEC_OK" -eq "$VEC_COUNT" ] && [ "$FAILS" -eq "$VEC_FAIL_START" ]; then
  pass "all $VEC_COUNT independent differential vectors match stock -joff (incl unseen n/fractional/negative)"
else
  fail "differential vectors: only $VEC_OK/$VEC_COUNT matched"
fi
# Verify via fresh deterministic check on a few key unseen values and repeated runs.
for n in 2 17 123 999; do
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$ROOT/v3/seed/guest.lua" "$n" >"$LOGDIR/re_stock_$n.out"
  timeout 20 "$BIN" "$n" >"$LOGDIR/re_seed1_$n.out"
  timeout 20 "$BIN" "$n" >"$LOGDIR/re_seed2_$n.out"
  if cmp -s "$LOGDIR/re_stock_$n.out" "$LOGDIR/re_seed1_$n.out" && cmp -s "$LOGDIR/re_seed1_$n.out" "$LOGDIR/re_seed2_$n.out"; then
    pass "differential+repeat n=$n matches stock -joff"
  else
    fail "differential/repeat mismatch n=$n"
  fi
done
# Stock default JIT vs -joff sanity on key vectors.
for n in 17 123; do
  timeout 20 "$LUAJIT" "$ORACLE" "$ROOT/v3/seed/guest.lua" "$n" >"$LOGDIR/jit_$n.out"
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$ROOT/v3/seed/guest.lua" "$n" >"$LOGDIR/joff_$n.out"
  cmp -s "$LOGDIR/jit_$n.out" "$LOGDIR/joff_$n.out" && pass "stock JIT==-joff n=$n" || fail "stock JIT!=-joff n=$n"
done
# Report vector loop failure count (all mismatches already failed); pass if no vector failures recorded?
# We rely on FAILS count relative snapshot to report section verdict.
VEC_FAIL_END=$FAILS
echo "vector_checks=$VEC_COUNT"

# ---------------------------------------------------------------------------
# 6. Custom guest standalone builds and differential vectors
# ---------------------------------------------------------------------------
echo "--- section 6: custom guest builds/semantics ---"
CUSTOM_VECTORS="-3 0 0.5 1 2 3 5 7 10 17 23 50 100 7.25"
for gname in arith control tables; do
  CDIR="$LOGDIR/custom/$gname"
  mkdir -p "$CDIR"
  cp -a "$ROOT/v3" "$CDIR/v3"
  rm -f "$CDIR/v3/seed/generated_seed.c" "$CDIR/v3/seed/lj3_seed" "$CDIR/v3/seed/lj3_seed_asan" "$CDIR/v3/kernel/"*.o
  cp "$GUESTS/$gname.lua" "$CDIR/v3/seed/guest.lua"
  timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 LUAJIT="$LUAJIT" SEED_BIN="$CDIR/lj3_seed" \
    "$CDIR/v3/scripts/seed_build.sh" >"$CDIR/build.log" 2>&1
  RC_CD=$?
  if [ "$RC_CD" -eq 0 ] && [ -x "$CDIR/lj3_seed" ]; then
    pass "custom guest $gname builds standalone via documented script"
  else
    fail "custom guest $gname build failed rc=$RC_CD"
    tail -20 "$CDIR/build.log"
    continue
  fi
  CUST_GEN_SHA=$(sha256sum "$CDIR/v3/seed/generated_seed.c" | awk '{print $1}')
  DIRECT_SHA=$(sha256sum "$LOGDIR/gen_${gname}_1.c" | awk '{print $1}')
  if [ "$CUST_GEN_SHA" = "$DIRECT_SHA" ]; then
    pass "custom $gname build generated C matches direct generator output"
  else
    note "custom $gname build generated C differs from direct generator ($CUST_GEN_SHA vs $DIRECT_SHA)"
  fi
  # Linkage quick check for every custom binary.
  if ldd "$CDIR/lj3_seed" 2>&1 | grep -Eqi 'luajit|liblua|libdl'; then
    fail "custom $gname binary links forbidden Lua/LuaJIT/libdl"
  else
    pass "custom $gname binary ldd clean"
  fi
  if nm -D "$CDIR/lj3_seed" 2>/dev/null | grep -Eq '(^|[^A-Za-z0-9_])(lua_?L?_|luaJIT_|lj_vm_|lj_parse_|lj_dispatch_|libluajit)'; then
    fail "custom $gname binary dynamic symbols include host LuaJIT"
  else
    pass "custom $gname binary dynamic symbols clean"
  fi
  # Isolated run and differential vectors.
  mkdir -p "$CDIR/iso"
  cp "$CDIR/lj3_seed" "$CDIR/iso/seed"
  for n in $CUSTOM_VECTORS; do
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
    fi
  done
  # Per-guest differential pass if no new failures? record separately via compare count.
  # GC stress custom tables (and arith for completeness).
  if [ "$gname" = "tables" ] || [ "$gname" = "control" ]; then
    for sn in 17 50; do
      timeout 30 "$LUAJIT" -joff "$ORACLE" "$GUESTS/$gname.lua" "$sn" >"$CDIR/stress_stock_$sn.out"
      (cd "$CDIR/iso" && timeout 30 env -i PATH=/nonexistent HOME="$CDIR/iso" TMPDIR="$CDIR/iso" ./seed --stress --gc-stats "$sn") >"$CDIR/stress_seed_$sn.out" 2>"$CDIR/stress_seed_$sn.err"
      RCE=$?
      if [ "$RCE" -eq 0 ] && cmp -s "$CDIR/stress_stock_$sn.out" "$CDIR/stress_seed_$sn.out" &&
         grep -q 'live_objects=0' "$CDIR/stress_seed_$sn.err" && grep -q 'live_bytes=0' "$CDIR/stress_seed_$sn.err"; then
        pass "custom $gname GC stress n=$sn matches oracle and leaves 0 live bytes/objects"
      else
        fail "custom $gname GC stress n=$sn failed rc=$RCE or mismatch/leak"
        head -5 "$CDIR/stress_seed_$sn.err"
      fi
    done
  fi
done

# ---------------------------------------------------------------------------
# 7. GC stress/leak checks default guest
# ---------------------------------------------------------------------------
echo "--- section 7: GC stress default ---"
for sn in 0 1 2 17 50 100; do
  timeout 30 "$LUAJIT" -joff "$ORACLE" "$ROOT/v3/seed/guest.lua" "$sn" >"$LOGDIR/stress_stock_$sn.out"
  timeout 30 "$BIN" --stress --gc-stats "$sn" >"$LOGDIR/stress_seed_$sn.out" 2>"$LOGDIR/stress_seed_$sn.err"
  RCE=$?
  if [ "$RCE" -ne 0 ]; then fail "GC stress n=$sn failed rc=$RCE"; continue; fi
  if ! cmp -s "$LOGDIR/stress_stock_$sn.out" "$LOGDIR/stress_seed_$sn.out"; then
    fail "GC stress n=$sn output mismatch"
  fi
  STATS=$(grep 'lj3_seed: stats' "$LOGDIR/stress_seed_$sn.err" || true)
  if [ -z "$STATS" ]; then
    fail "GC stress n=$sn missing stats line"
  elif echo "$STATS" | grep -q 'live_objects=0' && echo "$STATS" | grep -q 'live_bytes=0' && echo "$STATS" | grep -q 'gc_stress=1' && echo "$STATS" | grep -Eq 'gc_collections=[1-9][0-9]*'; then
    pass "GC stress n=$sn matches stock, forced collections, live_objects=0/live_bytes=0/stress=1"
  else
    fail "GC stress n=$sn stats unexpected: $STATS"
  fi
  echo "stress_n=$sn $STATS"
done

timeout 30 "$LUAJIT" -joff "$ORACLE" "$ROOT/v3/seed/guest.lua" 33 >"$LOGDIR/repeat_stock.out"
timeout 30 "$BIN" --repeat 4 --gc-stats 33 >"$LOGDIR/repeat_seed.out" 2>"$LOGDIR/repeat_seed.err"
RCREP=$?
if [ "$RCREP" -eq 0 ] && cmp -s "$LOGDIR/repeat_stock.out" "$LOGDIR/repeat_seed.out" &&
   grep -q 'live_objects=0' "$LOGDIR/repeat_seed.err" && grep -q 'live_bytes=0' "$LOGDIR/repeat_seed.err"; then
  pass "repeat n=33 x4 matches stock and leaves 0 live objects/bytes"
else
  fail "repeat n=33 x4 failed/mismatch/leak rc=$RCREP"
fi
timeout 30 "$LUAJIT" -joff "$ORACLE" "$ROOT/v3/seed/guest.lua" 1000 >"$LOGDIR/repeat1000_stock.out"
timeout 60 "$BIN" --repeat 2 --gc-stats 1000 >"$LOGDIR/repeat1000_seed.out" 2>"$LOGDIR/repeat1000_seed.err"
RCR2=$?
if [ "$RCR2" -eq 0 ] && cmp -s "$LOGDIR/repeat1000_stock.out" "$LOGDIR/repeat1000_seed.out" &&
   grep -q 'live_objects=0' "$LOGDIR/repeat1000_seed.err" && grep -q 'live_bytes=0' "$LOGDIR/repeat1000_seed.err"; then
  pass "large n=1000 x2 matches stock and leaves 0 live objects/bytes"
else
  fail "large n=1000 x2 failed/mismatch/leak rc=$RCR2"
fi
echo "repeat1000_stats: $(grep 'lj3_seed: stats' "$LOGDIR/repeat1000_seed.err" || true)"

# ---------------------------------------------------------------------------
# 8. ASan/UBSan build and stress
# ---------------------------------------------------------------------------
echo "--- section 8: ASan/UBSan ---"
ASAN_DIR="$LOGDIR/asan"
mkdir -p "$ASAN_DIR"
cp -a "$ROOT/v3" "$ASAN_DIR/v3"
rm -f "$ASAN_DIR/v3/seed/generated_seed.c" "$ASAN_DIR/v3/seed/lj3_seed" "$ASAN_DIR/v3/seed/lj3_seed_asan" "$ASAN_DIR/v3/kernel/"*.o
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 SEED_ASAN=1 LUAJIT="$LUAJIT" SEED_BIN="$ASAN_DIR/lj3_seed_asan" \
  "$ASAN_DIR/v3/scripts/seed_build.sh" >"$ASAN_DIR/build.log" 2>&1
RCAS=$?
if [ "$RCAS" -eq 0 ] && [ -x "$ASAN_DIR/lj3_seed_asan" ]; then
  pass "ASan+UBSan seed build succeeded"
else
  fail "ASan+UBSan seed build failed rc=$RCAS"
  tail -30 "$ASAN_DIR/build.log"
fi
if [ -x "$ASAN_DIR/lj3_seed_asan" ]; then
  if ldd "$ASAN_DIR/lj3_seed_asan" 2>&1 | grep -Eqi 'luajit|liblua'; then
    fail "ASan seed links libluajit/liblua"
  else
    pass "ASan seed has no libluajit/liblua linkage"
  fi
  SAN_ENV="ASAN_OPTIONS=detect_leaks=1:abort_on_error=1:detect_stack_use_after_return=1 UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1"
  for an in 0 1 17 50 100; do
    timeout 20 "$LUAJIT" -joff "$ORACLE" "$ROOT/v3/seed/guest.lua" "$an" >"$ASAN_DIR/stock_$an.out"
    timeout 40 env $SAN_ENV "$ASAN_DIR/lj3_seed_asan" "$an" >"$ASAN_DIR/seed_$an.out" 2>"$ASAN_DIR/seed_$an.err"
    RCA=$?
    if [ "$RCA" -ne 0 ] || ! cmp -s "$ASAN_DIR/stock_$an.out" "$ASAN_DIR/seed_$an.out"; then
      fail "ASan/UBSan vector n=$an failed rc=$RCA or mismatch"
      head -10 "$ASAN_DIR/seed_$an.err"
    elif grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$ASAN_DIR/seed_$an.err"; then
      fail "ASan/UBSan diagnostic n=$an: $(head -3 "$ASAN_DIR/seed_$an.err")"
    else
      pass "ASan/UBSan vector n=$an clean and matches stock"
    fi
  done
  for sn in 17 50; do
    timeout 20 "$LUAJIT" -joff "$ORACLE" "$ROOT/v3/seed/guest.lua" "$sn" >"$ASAN_DIR/stress_stock_$sn.out"
    timeout 90 env $SAN_ENV "$ASAN_DIR/lj3_seed_asan" --stress --gc-stats "$sn" >"$ASAN_DIR/stress_$sn.out" 2>"$ASAN_DIR/stress_$sn.err"
    RCA=$?
    if [ "$RCA" -eq 0 ] && cmp -s "$ASAN_DIR/stress_stock_$sn.out" "$ASAN_DIR/stress_$sn.out" &&
       grep -q 'live_objects=0' "$ASAN_DIR/stress_$sn.err" && grep -q 'live_bytes=0' "$ASAN_DIR/stress_$sn.err" &&
       ! grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$ASAN_DIR/stress_$sn.err"; then
      pass "ASan/UBSan GC stress n=$sn clean matches stock live=0"
    else
      fail "ASan/UBSan GC stress n=$sn failed rc=$RCA mismatch/leak/sanitizer"
      head -10 "$ASAN_DIR/stress_$sn.err"
    fi
  done
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$ROOT/v3/seed/guest.lua" 33 >"$ASAN_DIR/repeat_stock.out"
  timeout 90 env $SAN_ENV "$ASAN_DIR/lj3_seed_asan" --repeat 3 --gc-stats 33 >"$ASAN_DIR/repeat_seed.out" 2>"$ASAN_DIR/repeat_seed.err"
  RCA=$?
  if [ "$RCA" -eq 0 ] && cmp -s "$ASAN_DIR/repeat_stock.out" "$ASAN_DIR/repeat_seed.out" &&
     grep -q 'live_objects=0' "$ASAN_DIR/repeat_seed.err" &&
     ! grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$ASAN_DIR/repeat_seed.err"; then
    pass "ASan/UBSan repeat n=33 clean"
  else
    fail "ASan/UBSan repeat n=33 failed rc=$RCA"
    head -10 "$ASAN_DIR/repeat_seed.err"
  fi
fi

# ASan on custom tables guest (nested tables, hash/string concat paths).
ASANC="$LOGDIR/asan_tables"
mkdir -p "$ASANC"
cp -a "$ROOT/v3" "$ASANC/v3"
rm -f "$ASANC/v3/seed/generated_seed.c" "$ASANC/v3/seed/lj3_seed" "$ASANC/v3/seed/lj3_seed_asan" "$ASANC/v3/kernel/"*.o
cp "$GUESTS/tables.lua" "$ASANC/v3/seed/guest.lua"
timeout 120 env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=0 SEED_REGEN=1 SEED_ASAN=1 LUAJIT="$LUAJIT" SEED_BIN="$ASANC/lj3_seed_asan" \
  "$ASANC/v3/scripts/seed_build.sh" >"$ASANC/build.log" 2>&1
RCAC=$?
if [ "$RCAC" -eq 0 ] && [ -x "$ASANC/lj3_seed_asan" ]; then
  timeout 20 "$LUAJIT" -joff "$ORACLE" "$GUESTS/tables.lua" 17 >"$ASANC/stock.out"
  timeout 90 env ASAN_OPTIONS=detect_leaks=1:abort_on_error=1:detect_stack_use_after_return=1 \
    UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 \
    "$ASANC/lj3_seed_asan" --stress --gc-stats 17 >"$ASANC/seed.out" 2>"$ASANC/seed.err"
  RCAR=$?
  if [ "$RCAR" -eq 0 ] && cmp -s "$ASANC/stock.out" "$ASANC/seed.out" &&
     grep -q 'live_objects=0' "$ASANC/seed.err" &&
     ! grep -Eqi 'AddressSanitizer|LeakSanitizer|UndefinedBehaviorSanitizer|runtime error:' "$ASANC/seed.err"; then
    pass "ASan/UBSan custom tables guest stress n=17 clean"
  else
    fail "ASan/UBSan custom tables guest stress failed rc=$RCAR"
    head -15 "$ASANC/seed.err"
  fi
else
  fail "ASan/UBSan custom tables build failed rc=$RCAC"
  tail -20 "$ASANC/build.log"
fi

# ---------------------------------------------------------------------------
# 9. Negative CLI / valid forms / no process spawn
# ---------------------------------------------------------------------------
echo "--- section 9: CLI/negative/no-spawn ---"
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
# Valid accepted decimal forms compared with stock oracle.
for form in "+5" ".5" "1e2" "-0" "2."; do
  timeout 10 "$LUAJIT" -joff "$ORACLE" "$ROOT/v3/seed/guest.lua" "$form" >"$LOGDIR/cli_v_stock.out" 2>"$LOGDIR/cli_v_stock.err"
  RCS=$?
  timeout 10 "$BIN" "$form" >"$LOGDIR/cli_v_seed.out" 2>"$LOGDIR/cli_v_seed.err"
  RCE=$?
  if [ "$RCS" -eq 0 ] && [ "$RCE" -eq 0 ] && cmp -s "$LOGDIR/cli_v_stock.out" "$LOGDIR/cli_v_seed.out"; then
    pass "CLI decimal form $form matches stock oracle"
  else
    note "CLI decimal form $form: stock_rc=$RCS seed_rc=$RCE stock=$(cat "$LOGDIR/cli_v_stock.out" 2>/dev/null) seed=$(cat "$LOGDIR/cli_v_seed.out" 2>/dev/null)"
  fi
done
# Flag order/repeat forms.
if timeout 10 "$BIN" 17 --stress --gc-stats >"$LOGDIR/cli_flags.out" 2>"$LOGDIR/cli_flags.err" &&
   cmp -s "$LOGDIR/cli_flags.out" "$LOGDIR/re_stock_17.out"; then
  pass "CLI option ordering after n works and matches stock"
else
  fail "CLI option ordering after n failed"
fi
if timeout 10 "$BIN" --repeat 2 5 >"$LOGDIR/cli_rep.out" 2>"$LOGDIR/cli_rep.err" &&
   timeout 10 "$LUAJIT" -joff "$ORACLE" "$ROOT/v3/seed/guest.lua" 5 >"$LOGDIR/cli_rep_stock.out" &&
   cmp -s "$LOGDIR/cli_rep.out" "$LOGDIR/cli_rep_stock.out"; then
  pass "CLI --repeat 2 n=5 matches stock"
else
  fail "CLI --repeat 2 n=5 failed"
fi

# No external process spawn/dlopen at runtime: strace if available + source audit.
if command -v strace >/dev/null 2>&1; then
  mkdir -p "$LOGDIR/iso_strace"
  cp "$BIN" "$LOGDIR/iso_strace/seed"
  (cd "$LOGDIR/iso_strace" && timeout 10 strace -f -qq -e trace=execve,execveat,openat,connect -o "$LOGDIR/strace.log" \
      env -i PATH=/nonexistent HOME="$LOGDIR/iso_strace" TMPDIR="$LOGDIR/iso_strace" ./seed 17 \
      >"$LOGDIR/strace_stdout.out" 2>"$LOGDIR/strace_stderr.out")
  RCS=$?
  if [ "$RCS" -eq 0 ] && cmp -s "$LOGDIR/strace_stdout.out" "$LOGDIR/re_stock_17.out"; then
    BAD_EXEC=$(grep -E 'execve' "$LOGDIR/strace.log" | grep -Ev 'execve\("(/usr/bin/)?env"|execve\("\./seed"' || true)
    BAD_OPEN=$(grep -E 'openat' "$LOGDIR/strace.log" | grep -Ei 'luajit|/workspace|v3/seed|v3/kernel' || true)
    BAD_NET=$(grep -E 'connect\(' "$LOGDIR/strace.log" || true)
    if [ -z "$BAD_EXEC" ] && [ -z "$BAD_OPEN" ] && [ -z "$BAD_NET" ]; then
      pass "runtime strace shows no external interpreter exec/network/repo file opens"
    else
      fail "runtime strace shows suspicious exec/open/connect: $(echo "$BAD_EXEC $BAD_OPEN $BAD_NET" | head -c 300)"
    fi
    echo "strace_execve_lines=$(grep -c 'execve' "$LOGDIR/strace.log" || true) openat_lines=$(grep -c 'openat' "$LOGDIR/strace.log" || true)"
  else
    fail "strace isolated run failed rc=$RCS"
  fi
else
  note "strace not available; spawning audit relies on symbol/source checks"
fi

# Runtime source audit for spawn/dlopen/host headers/calls.
echo "--- section 10: source audit ---"
RUNTIME_FILES="$ROOT/v3/kernel/kabi.h $ROOT/v3/kernel/kinternal.h $ROOT/v3/kernel/kops.c $ROOT/v3/kernel/kstate.c $ROOT/v3/kernel/kstr.c $ROOT/v3/kernel/ktab.c $ROOT/v3/seed/seed_main.c $ROOT/v3/seed/generated_seed.c"
if grep -Eq '#include[[:space:]]*["<](lua\.h|lauxlib\.h|lualib\.h|lj_(obj|str|tab|gc|parse|vm|bc|func|dispatch|state|api|lex|load|prof|trace|ircall|asm)[A-Za-z0-9_]*\.h)' $RUNTIME_FILES; then
  fail "runtime kernel/seed sources include host LuaJIT headers"
  grep -Eq '#include' $RUNTIME_FILES | grep -Ei 'lua|lj_' | head -10 || true
else
  pass "runtime kernel/seed/generated sources include no host LuaJIT headers"
fi
if grep -Eq '(^|[^A-Za-z0-9_])(lua_|luaL_|luaJIT_|lj_vm_|lj_parse_|lj_dispatch_|lj_str_|lj_tab_|lj_gc_|lj_state_|lj_alloc_)[A-Za-z0-9_]*' $RUNTIME_FILES; then
  fail "runtime kernel/seed sources reference host LuaJIT symbols"
  grep -En '(lua_|luaL_|luaJIT_|lj_vm_|lj_parse_|lj_dispatch_|lj_str_|lj_tab_|lj_gc_|lj_state_|lj_alloc_)' $RUNTIME_FILES | head -10 || true
else
  pass "runtime kernel/seed/generated sources reference no host LuaJIT symbols"
fi
SPAWN_RE='(^|[^A-Za-z0-9_])(system|popen|execl|execle|execlp|execv|execve|execvp|execvpe|fork|vfork|posix_spawn|dlopen|dlsym)[[:space:]]*\('
if grep -En "$SPAWN_RE" $RUNTIME_FILES; then
  fail "runtime kernel/seed sources call spawn/dlopen API"
else
  pass "runtime kernel/seed sources call no spawn/dlopen APIs"
fi
# Generated guest code must contain real operations/CFG, not a lookup/printf.
if grep -q 'printf\|puts\|fwrite' "$ROOT/v3/seed/generated_seed.c"; then
  fail "generated guest C contains output/printf calls (hardcoded-output risk)"
else
  pass "generated guest C contains no printf/output calls"
fi
KGC_COUNT=$(grep -Eoc 'k_(table_new|table_get|table_set|add|sub|mul|div|mod|concat|len|eq|ne|lt|le|gt|ge|str_new)' "$ROOT/v3/seed/generated_seed.c" || true)
echo "generated_c_kernel_op_lines=$KGC_COUNT"
if [ "$KGC_COUNT" -ge 5 ] && grep -q 'goto B' "$ROOT/v3/seed/generated_seed.c"; then
  pass "generated guest C embeds concrete kernel ops and CFG dispatch"
else
  fail "generated guest C lacks concrete guest ops/CFG"
fi
# Kernel GC/root implementation presence/self-audit markers.
if grep -q 'k_frame_enter' "$ROOT/v3/kernel/kstate.c" && grep -q 'k_gc_collect' "$ROOT/v3/kernel/kstate.c" &&
   grep -q 'k_roots_push' "$ROOT/v3/kernel/kstate.c" && grep -q 'k_gc_maybe' "$ROOT/v3/kernel/kstate.c"; then
  pass "kernel source contains root frame/temp roots/mark-sweep GC hooks"
else
  fail "kernel GC/root implementation markers missing"
fi
# Docs honesty checks: presence of key scope/gap terms.
DOC="$ROOT/v3/docs/SELFHOST_SEED_M0.md"
if [ -f "$DOC" ]; then
  if grep -Eqi 'standalone|no host|LuaJIT' "$DOC" && grep -Eqi 'gap|limit|non-goal|unsupported|not ' "$DOC"; then
    pass "implementation doc mentions standalone boundary and limitations/gaps"
  else
    note "implementation doc scope/gap wording not detected automatically; manual audit required"
  fi
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo "=== SUMMARY ==="
echo "root=$ROOT"
echo "host_binary_sha256=$HOST_SHA"
echo "default_generated_c_sha256=$DEF_GEN_SHA"
echo "seed_binary_sha256=$BIN_SHA_1 size=$BIN_SIZE"
echo "vector_count=$VEC_COUNT"
echo "checks=$CHECKS failures=$FAILS"
echo "logdir=$LOGDIR"
if [ "$FAILS" -eq 0 ]; then
  echo "SEED M0a INDEPENDENT VERIFICATION PASSED"
  exit 0
else
  echo "SEED M0a INDEPENDENT VERIFICATION FAILED"
  exit 1
fi
