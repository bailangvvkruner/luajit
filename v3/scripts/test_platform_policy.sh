#!/usr/bin/env bash
# Tests for the experimental v3 platform baseline policy (Stage B/C).
# Read-only wrt the source tree; negative make checks use an isolated copy.
set -u

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
POLICY="$ROOT/v3/scripts/platform_policy.sh"
MANIFEST="$ROOT/v3/platform_baseline.tsv"
CROSSBUILD="$ROOT/v3/scripts/crossbuild.sh"

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $*"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $*"; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/lj3policy.XXXXXX")" || { echo "FAIL mktemp"; exit 2; }
cleanup() { rm -rf -- "$TMP" 2>/dev/null || true; }
trap cleanup EXIT

echo "=== platform baseline policy tests ==="

# 1. Manifest shape: exactly three baseline ids, all implemented=0; obsolete rows
# are explicit and not baseline.
BASE_IDS="$(awk -F '\t' '$0 !~ /^#/ && $0 != "" && $3 ~ /^baseline_/ { print $1 }' "$MANIFEST" | sort | tr '\n' ' ')"
if [ "$BASE_IDS" = "arm64-crypto rv64-rva23 x64-v3 " ]; then
  pass "manifest has exactly the three baseline ids"
else
  fail "manifest baseline ids mismatch: '$BASE_IDS'"
fi
if awk -F '\t' '$0 !~ /^#/ && $0 != "" && $3 ~ /^baseline_/ && $4 != "0" { exit 1 }' "$MANIFEST"; then
  pass "all baseline entries declare implemented=0"
else
  fail "a baseline entry claims implemented!=0"
fi
for o in x86 arm ppc mips mips64; do
  if awk -F '\t' -v o="$o" '$0 !~ /^#/ && $0 != "" && $2 == o && $3 == "deprecated_by_policy" && $4 == "0" { found=1 } END { exit(found?0:1) }' "$MANIFEST"; then
    pass "manifest obsolete entry: $o"
  else
    fail "missing/malformed obsolete entry: $o"
  fi
done

# 2. Helper query behavior and exit codes.
for a in x64 arm64 rv64; do
  if "$POLICY" is-baseline "$a" >/dev/null 2>&1; then
    pass "is-baseline $a"
  else
    fail "is-baseline $a"
  fi
  if "$POLICY" is-obsolete "$a" >/dev/null 2>&1; then
    fail "is-obsolete $a unexpectedly true"
  else
    pass "is-obsolete $a false"
  fi
done
for o in x86 arm ppc mips mips64; do
  if "$POLICY" is-obsolete "$o" >/dev/null 2>&1; then
    pass "is-obsolete $o"
  else
    fail "is-obsolete $o"
  fi
  if "$POLICY" is-baseline "$o" >/dev/null 2>&1; then
    fail "is-baseline $o unexpectedly true"
  else
    pass "is-baseline $o false"
  fi
done
if "$POLICY" is-baseline unknown >/dev/null 2>&1; then
  fail "is-baseline unknown should fail"
else
  pass "is-baseline unknown rejected"
fi
if "$POLICY" describe rv64 >/dev/null 2>&1; then
  pass "describe rv64"
else
  fail "describe rv64"
fi
CAP="$("$POLICY" capabilities)"
case "$CAP" in
  *"baseline_targets: x64-v3 arm64-crypto rv64-rva23"*) pass "capabilities lists baseline targets from manifest" ;;
  *) fail "capabilities missing baseline target list" ;;
esac
case "$CAP" in
  *"implemented_baseline_targets: none"*) pass "capabilities reports no implemented baseline backend" ;;
  *) fail "capabilities missing honest implemented_baseline_targets: none" ;;
esac
case "$CAP" in
  *"capability_implemented_targets: none"*) pass "capabilities reports no implemented capability target" ;;
  *) fail "capabilities missing honest capability_implemented_targets: none" ;;
esac
case "$CAP" in
  *"obsolete_rejected_by_default: x86 arm ppc mips mips64"*) pass "capabilities lists obsolete targets" ;;
  *) fail "capabilities missing obsolete list" ;;
esac
if "$POLICY" list | grep -q '^x64-v3'; then pass "list shows x64-v3"; else fail "list missing x64-v3"; fi

# 2b. Manifest schema validation: malformed/tampered/duplicate manifests must
# fail closed in isolated copies (never mutate the real manifest).
BADROOT="$TMP/badmanifest"
mkdir -p "$BADROOT/v3/scripts" "$BADROOT/v3"
cp "$POLICY" "$BADROOT/v3/scripts/platform_policy.sh"
BADPOLICY="$BADROOT/v3/scripts/platform_policy.sh"
BADMAN="$BADROOT/v3/platform_baseline.tsv"

# Truncated row (7 fields instead of 11).
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{print $1,$2,$3,$4,$5,$6,$7; next} {print}' "$MANIFEST" > "$BADMAN"
CAPOUT="$("$BADPOLICY" capabilities 2>&1)"; CAPRC=$?
LISTOUT="$("$BADPOLICY" list 2>&1)"; LISTRC=$?
if [ "$CAPRC" -ne 0 ] && [ "$LISTRC" -ne 0 ] &&
   printf '%s\n' "$CAPOUT" | grep -q 'invalid manifest'; then
  pass "malformed/truncated manifest rejected by capabilities and list"
else
  fail "malformed/truncated manifest was not rejected (capabilities rc=$CAPRC list rc=$LISTRC)"
  printf '%s\n' "$CAPOUT" | tail -5 | sed 's/^/  /'
fi

# Comment-only/headerless manifest.
printf '# comment only\n' > "$BADMAN"
CAPOUT="$("$BADPOLICY" capabilities 2>&1)"; CAPRC=$?
if [ "$CAPRC" -ne 0 ] && printf '%s\n' "$CAPOUT" | grep -q 'invalid manifest'; then
  pass "comment-only manifest rejected by capabilities"
else
  fail "comment-only manifest was not rejected (rc=$CAPRC)"
  printf '%s\n' "$CAPOUT" | tail -5 | sed 's/^/  /'
fi

# Tampered baseline row: implemented=1 and capability_implemented=1 while
# capability_status remains planned_unimplemented.
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{$4=1; $10=1} {print}' "$MANIFEST" > "$BADMAN"
CAPOUT="$("$BADPOLICY" capabilities 2>&1)"; CAPRC=$?
C1OUT="$("$BADPOLICY" capability x64_v3 2>&1)"; C1RC=$?
if [ "$CAPRC" -ne 0 ] && [ "$C1RC" -ne 0 ] &&
   ! printf '%s\n%s\n' "$CAPOUT" "$C1OUT" | grep -Eq 'implemented=1|target_implemented=1'; then
  pass "tampered implemented=1/capability_implemented=1 manifest rejected"
else
  fail "tampered implemented=1 manifest was not rejected (rc=$CAPRC/$C1RC)"
  printf '%s\n' "$CAPOUT" | tail -5 | sed 's/^/  /'
fi

# Tampered target implemented=1 only.
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{$4=1} {print}' "$MANIFEST" > "$BADMAN"
C1OUT="$("$BADPOLICY" capability x64_v3 2>&1)"; C1RC=$?
if [ "$C1RC" -ne 0 ] && ! printf '%s\n' "$C1OUT" | grep -Eq 'implemented=1|target_implemented=1'; then
  pass "tampered target implemented=1 rejected"
else
  fail "tampered target implemented=1 was not rejected (rc=$C1RC)"
  printf '%s\n' "$C1OUT" | tail -5 | sed 's/^/  /'
fi

# Tampered capability_implemented=1 only.
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{$10=1} {print}' "$MANIFEST" > "$BADMAN"
C1OUT="$("$BADPOLICY" capability x64_v3 2>&1)"; C1RC=$?
if [ "$C1RC" -ne 0 ] && ! printf '%s\n' "$C1OUT" | grep -Eq 'implemented=1|target_implemented=1'; then
  pass "tampered capability_implemented=1 rejected"
else
  fail "tampered capability_implemented=1 was not rejected (rc=$C1RC)"
  printf '%s\n' "$C1OUT" | tail -5 | sed 's/^/  /'
fi

# Duplicate row (duplicate id/arch/capability_id).
{ cat "$MANIFEST"; awk -F '\t' '/^arm64-crypto/{print}' "$MANIFEST"; } > "$BADMAN"
CAPOUT="$("$BADPOLICY" capabilities 2>&1)"; CAPRC=$?
if [ "$CAPRC" -ne 0 ] && printf '%s\n' "$CAPOUT" | grep -q 'duplicate'; then
  pass "duplicate manifest row rejected"
else
  fail "duplicate manifest row was not rejected (rc=$CAPRC)"
  printf '%s\n' "$CAPOUT" | tail -5 | sed 's/^/  /'
fi

# 3. Build-time rejection and ignored-override behavior in an isolated copy.
mkdir -p "$TMP/copy"
cp -R "$ROOT/src" "$ROOT/dynasm" "$ROOT/Makefile" "$TMP/copy/" || { echo "FAIL copy tree"; exit 2; }
COPY="$TMP/copy"

resolve_test_cc() {
  local cand first
  for cand in "${CC:-}" gcc clang cc; do
    [ -n "$cand" ] || continue
    first="${cand%% *}"
    if command -v "$first" >/dev/null 2>&1; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}
TEST_CC="$(resolve_test_cc || true)"
if [ -z "$TEST_CC" ]; then
  echo "FAIL no C compiler available for make policy checks (set CC or install gcc/clang)" >&2
  exit 2
fi

neg_target() { # label ccflags expected-diagnostic
  local label="$1" ccflags="$2" expected="$3" log="$TMP/neg-$1.log" rc
  make -C "$COPY/src" -n "TARGET_CC=$TEST_CC $ccflags" >"$log" 2>&1
  rc=$?
  if [ "$rc" -ne 0 ] &&
     grep -q 'experimental v3 platform baseline policy' "$log" &&
     grep -q "$expected" "$log"; then
    pass "default make rejects $label with policy diagnostic"
  else
    fail "default make did not reject $label with policy diagnostic (rc=$rc)"
    tail -5 "$log" | sed 's/^/  /'
  fi
}
neg_target x86 '-DLUAJIT_TARGET=LUAJIT_ARCH_X86' "Obsolete target 'x86'"
neg_target arm '-DLUAJIT_TARGET=LUAJIT_ARCH_ARM -D__ARM_ARCH=7 -D__ARM_EABI__=1 -D__ARM_PCS_VFP=1' "Obsolete target 'arm'"
neg_target ppc '-U_LP64 -DLUAJIT_TARGET=LUAJIT_ARCH_PPC -DLJ_ARCH_ENDIAN=LUAJIT_BE' "Obsolete target 'ppc'"
neg_target mips '-DLUAJIT_TARGET=LUAJIT_ARCH_MIPS -D_MIPS_SIM=1 -D_MIPS_SIM_ABI32=1' "Obsolete target 'mips'"
neg_target mips64 '-DLUAJIT_TARGET=LUAJIT_ARCH_MIPS64 -D_MIPS_SIM=3 -D_MIPS_SIM_ABI64=3' "Obsolete target 'mips64'"
neg_target legacy-x64 '-DLUAJIT_TARGET=LUAJIT_ARCH_X64 -DLUAJIT_DISABLE_GC64' "Legacy non-GC64 x64 target"

# Stage B: the compatibility override no longer resurrects removed targets.
override_rejected() { # label ccflags expected-diagnostic
  local label="$1" ccflags="$2" expected="$3" log="$TMP/override-$1.log" rc
  make -C "$COPY/src" -n "TARGET_CC=$TEST_CC $ccflags" \
    LUAJIT_ALLOW_OBSOLETE_TARGET=1 clean >"$log" 2>&1
  rc=$?
  if [ "$rc" -ne 0 ] &&
     grep -q 'experimental v3 platform baseline policy' "$log" &&
     grep -q "$expected" "$log" &&
     ! grep -q 'WARNING: building obsolete target' "$log"; then
    pass "override does not resurrect $label"
  else
    fail "override resurrected or misdiagnosed $label (rc=$rc)"
    tail -5 "$log" | sed 's/^/  /'
  fi
}
override_rejected x86 '-DLUAJIT_TARGET=LUAJIT_ARCH_X86' "Obsolete target 'x86'"
override_rejected arm '-DLUAJIT_TARGET=LUAJIT_ARCH_ARM -D__ARM_ARCH=7 -D__ARM_EABI__=1 -D__ARM_PCS_VFP=1' "Obsolete target 'arm'"
override_rejected ppc '-U_LP64 -DLUAJIT_TARGET=LUAJIT_ARCH_PPC -DLJ_ARCH_ENDIAN=LUAJIT_BE' "Obsolete target 'ppc'"
override_rejected mips '-DLUAJIT_TARGET=LUAJIT_ARCH_MIPS -D_MIPS_SIM=1 -D_MIPS_SIM_ABI32=1' "Obsolete target 'mips'"
override_rejected mips64 '-DLUAJIT_TARGET=LUAJIT_ARCH_MIPS64 -D_MIPS_SIM=3 -D_MIPS_SIM_ABI64=3' "Obsolete target 'mips64'"
override_rejected legacy-x64 '-DLUAJIT_TARGET=LUAJIT_ARCH_X64 -DLUAJIT_DISABLE_GC64' "Legacy non-GC64 x64 target"

# Stage B deletion audit: obsolete backends/DynASM/emitters/disassemblers are gone.
obsolete_files="src/vm_x86.dasc src/vm_arm.dasc src/vm_ppc.dasc src/vm_mips.dasc src/vm_mips64.dasc
src/lj_target_arm.h src/lj_target_ppc.h src/lj_target_mips.h
src/lj_emit_arm.h src/lj_emit_ppc.h src/lj_emit_mips.h
src/lj_asm_arm.h src/lj_asm_ppc.h src/lj_asm_mips.h
dynasm/dasm_arm.h dynasm/dasm_arm.lua dynasm/dasm_ppc.h dynasm/dasm_ppc.lua
dynasm/dasm_mips.h dynasm/dasm_mips.lua dynasm/dasm_mips64.lua
src/jit/dis_arm.lua src/jit/dis_ppc.lua src/jit/dis_mips.lua src/jit/dis_mipsel.lua
src/jit/dis_mips64.lua src/jit/dis_mips64el.lua src/jit/dis_mips64r6.lua src/jit/dis_mips64r6el.lua
src/xedkbuild.bat src/psvitabuild.bat"
removed_missing=""
for f in $obsolete_files; do
  [ ! -e "$ROOT/$f" ] || removed_missing="$removed_missing $f"
done
if [ -z "$removed_missing" ]; then
  pass "obsolete backend/DynASM/emitter/disassembler files removed"
else
  fail "obsolete files still present:$removed_missing"
fi
shared_missing=""
for f in src/vm_x64.dasc src/vm_arm64.dasc src/lj_target_x86.h src/lj_emit_x86.h src/lj_asm_x86.h \
  dynasm/dasm_x86.lua dynasm/dasm_x86.h dynasm/dasm_x64.lua src/jit/dis_x86.lua src/jit/dis_x64.lua \
  dynasm/dasm_arm64.h dynasm/dasm_arm64.lua src/jit/dis_arm64.lua; do
  [ -e "$ROOT/$f" ] || shared_missing="$shared_missing $f"
done
if [ -z "$shared_missing" ]; then
  pass "shared x64/x86 and arm64 backend files retained"
else
  fail "required shared/arm64 files missing:$shared_missing"
fi

# x64 default remains accepted by the guard (make -n clean parses target block).
if make -C "$COPY/src" -n "TARGET_CC=$TEST_CC" clean >"$TMP/x64.log" 2>&1; then
  pass "default x64 target accepted by policy guard"
else
  fail "default x64 target unexpectedly rejected"
  tail -5 "$TMP/x64.log" | sed 's/^/  /'
fi

# 4. crossbuild accounting: obsolete/removed and unimplemented are not PASS/SKIP.
CBLOG="$TMP/crossbuild-policy.log"
V3_CROSS_TARGETS='x86 mips rv64' SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1}" bash "$CROSSBUILD" >"$CBLOG" 2>&1
CB_RC=$?
if [ "$CB_RC" -eq 0 ] &&
   grep -q '^EXPECTED-REMOVED obsolete target x86' "$CBLOG" &&
   grep -q '^EXPECTED-REMOVED obsolete target mips' "$CBLOG" &&
   grep -q '^EXPECTED-UNIMPLEMENTED policy-only target rv64' "$CBLOG" &&
   grep -q 'crossbuild: pass=0 skip=0 fail=0 expected_removed=2 expected_unimplemented=1' "$CBLOG" &&
   ! grep -q '^PASS .*x86' "$CBLOG"; then
  pass "crossbuild reports obsolete/unimplemented honestly without PASS"
else
  fail "crossbuild policy accounting failed (rc=$CB_RC)"
  tail -20 "$CBLOG" | sed 's/^/  /'
fi

# Default target list/help reflects the Stage B baseline.
if grep -q 'Default targets: V3_CROSS_TARGETS or "x64 arm64"' "$CROSSBUILD"; then
  pass "crossbuild default target list is x64 arm64"
else
  fail "crossbuild default target list not updated"
fi

# 5. Stage C capability records and read-only probes (implemented=0 non-claims).
for pair in "x64_v3 x64-v3" "arm64_crypto arm64-crypto" "rv64_rva23 rv64-rva23"; do
  set -- $pair
  cid="$1"; tid="$2"
  if awk -F '\t' -v c="$cid" -v t="$tid"       '$0 !~ /^#/ && $0 != "" && $8 == c && $1 == t && $4 == "0" && $9 == "planned_unimplemented" && $10 == "0" { found=1 } END { exit(found?0:1) }'       "$MANIFEST"; then
    pass "manifest capability record $cid implemented=0"
  else
    fail "missing/malformed manifest capability record: $cid"
  fi
  CAPOUT="$("$POLICY" capability "$cid" 2>&1)"; CAPRC=$?
  if [ "$CAPRC" -eq 0 ] &&
     printf '%s\n' "$CAPOUT" | grep -q '^capability_id='"$cid"'$' &&
     printf '%s\n' "$CAPOUT" | grep -q '^status=planned/unimplemented$' &&
     printf '%s\n' "$CAPOUT" | grep -q '^implemented=0$' &&
     printf '%s\n' "$CAPOUT" | grep -q '^runtime_support=no$' &&
     printf '%s\n' "$CAPOUT" | grep -q '^jit_support=no$' &&
     ! printf '%s\n' "$CAPOUT" | grep -qE 'implemented=[^0]|runtime_support=yes|jit_support=yes'; then
    pass "capability $cid reports planned/unimplemented with no support claim"
  else
    fail "capability $cid misreported (rc=$CAPRC)"
    printf '%s\n' "$CAPOUT" | tail -5 | sed 's/^/  /'
  fi
done

CAPALL="$("$POLICY" capabilities)"
if [ "$(printf '%s\n' "$CAPALL" | grep -c '^capability: ')" -eq 3 ] &&
   printf '%s\n' "$CAPALL" | grep -q '^capability: x64_v3 ' &&
   printf '%s\n' "$CAPALL" | grep -q '^capability: arm64_crypto ' &&
   printf '%s\n' "$CAPALL" | grep -q '^capability: rv64_rva23 ' &&
   ! printf '%s\n' "$CAPALL" | grep -qE '^capability: .*implemented=[^0]|^capability: .*runtime_support=yes|^capability: .*jit_support=yes'; then
  pass "capabilities lists all three capability placeholders implemented=0"
else
  fail "capabilities summary missing/misreported capability placeholders"
fi

for key in x64 arm64-crypto rv64; do
  PROBEOUT="$("$POLICY" probe "$key" 2>&1)"; PRC=$?
  if [ "$PRC" -eq 0 ] &&
     printf '%s\n' "$PROBEOUT" | grep -q '^status=planned/unimplemented$' &&
     printf '%s\n' "$PROBEOUT" | grep -q '^implemented=0$' &&
     printf '%s\n' "$PROBEOUT" | grep -q '^runtime_support=no$' &&
     printf '%s\n' "$PROBEOUT" | grep -q '^jit_support=no$' &&
     printf '%s\n' "$PROBEOUT" | grep -q '^compiler_prereq=' &&
     printf '%s\n' "$PROBEOUT" | grep -q '^cpu_prereq=' &&
     printf '%s\n' "$PROBEOUT" | grep -q '^prereq_status=' &&
     printf '%s\n' "$PROBEOUT" | grep -q '^missing=' &&
     ! printf '%s\n' "$PROBEOUT" | grep -qE 'implemented=[^0]|runtime_support=yes|jit_support=yes|backend_support=yes'; then
    pass "probe $key reports prerequisites without support claim"
  else
    fail "probe $key misreported/failed (rc=$PRC)"
    printf '%s\n' "$PROBEOUT" | tail -8 | sed 's/^/  /'
  fi
done
if "$POLICY" probe unknown >/dev/null 2>&1; then
  fail "probe unknown should fail"
else
  pass "probe unknown rejected"
fi

for key in rv64 rv64-rva23 rv64_rva23; do
  EUOUT="$("$POLICY" expect-unimplemented "$key" 2>&1)"; EURC=$?
  if [ "$EURC" -eq 0 ] &&
     printf '%s\n' "$EUOUT" | grep -q '^EXPECTED-UNIMPLEMENTED ' &&
     printf '%s\n' "$EUOUT" | grep -q 'implemented=0' &&
     printf '%s\n' "$EUOUT" | grep -q 'status=planned/unimplemented' &&
     ! printf '%s\n' "$EUOUT" | grep -q 'PASS'; then
    pass "expect-unimplemented $key"
  else
    fail "expect-unimplemented $key failed (rc=$EURC)"
    printf '%s\n' "$EUOUT" | tail -5 | sed 's/^/  /'
  fi
done
if "$POLICY" expect-unimplemented unknown >/dev/null 2>&1; then
  fail "expect-unimplemented unknown should fail"
else
  pass "expect-unimplemented unknown rejected"
fi

RVLOG="$TMP/neg-rv64-selection.log"
make -C "$COPY/src" -n TARGET_LJARCH=rv64 "TARGET_CC=$TEST_CC" clean >"$RVLOG" 2>&1
RVRC=$?
if [ "$RVRC" -ne 0 ] &&
   grep -q 'rv64-rva23 capability' "$RVLOG" &&
   grep -q 'not implemented' "$RVLOG" &&
   ! grep -q 'vm_rv64.dasc' "$RVLOG"; then
  pass "explicit TARGET_LJARCH=rv64 make selection fails honestly as unimplemented"
else
  fail "explicit TARGET_LJARCH=rv64 make selection did not fail honestly (rc=$RVRC)"
  tail -5 "$RVLOG" | sed 's/^/  /'
fi

RVCCLOG="$TMP/neg-rv64-cc.log"
make -C "$COPY/src" -n "TARGET_CC=$TEST_CC -DLUAJIT_TARGET=LUAJIT_ARCH_RISCV64" clean >"$RVCCLOG" 2>&1
RVCCRC=$?
if [ "$RVCCRC" -ne 0 ] &&
   grep -qE 'No target architecture defined|Unsupported target architecture' "$RVCCLOG" &&
   ! grep -q 'vm_rv64.dasc' "$RVCCLOG"; then
  pass "LUAJIT_TARGET=LUAJIT_ARCH_RISCV64 preprocessing fails honestly"
else
  fail "LUAJIT_TARGET=LUAJIT_ARCH_RISCV64 did not fail honestly (rc=$RVCCRC)"
  tail -5 "$RVCCLOG" | sed 's/^/  /'
fi

if ! grep -RInE 'LUAJIT_ARCH_(RISCV64|RV64)|vm_rv64\.dasc' "$ROOT/src" "$ROOT/dynasm" >/dev/null 2>&1 &&
   [ ! -e "$ROOT/src/vm_rv64.dasc" ] &&
   [ ! -e "$ROOT/dynasm/dasm_rv64.lua" ]; then
  pass "no fake RV64 target ID/backend/DynASM files"
else
  fail "unexpected RV64 target ID/backend/DynASM placeholder found"
fi

if ! grep -RInE --include='*.c' --include='*.h' --include='*.dasc' --include='*.lua'       'x64-v3|arm64-crypto|rv64-rva23|x64_v3|arm64_crypto|rv64_rva23'       "$ROOT/src" "$ROOT/dynasm" >/dev/null 2>&1; then
  pass "no new baseline jit.arch/backend identifiers in VM/JIT/DynASM sources"
else
  fail "baseline capability identifiers leaked into VM/JIT/DynASM sources"
fi

echo
echo "platform policy tests: pass=$PASS fail=$FAIL"
if [ "$FAIL" -eq 0 ]; then
  echo "PLATFORM POLICY TESTS PASSED"
  exit 0
fi
echo "PLATFORM POLICY TESTS FAILED"
exit 1
