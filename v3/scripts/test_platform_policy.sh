#!/usr/bin/env bash
# Tests for the experimental v3 platform baseline policy (Stage A).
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
  *"implemented_baseline_targets: none"*) pass "capabilities reports no implemented baseline backend" ;;
  *) fail "capabilities missing honest implemented_baseline_targets: none" ;;
esac
case "$CAP" in
  *"obsolete_rejected_by_default: x86 arm ppc mips mips64"*) pass "capabilities lists obsolete targets" ;;
  *) fail "capabilities missing obsolete list" ;;
esac
if "$POLICY" list | grep -q '^x64-v3'; then pass "list shows x64-v3"; else fail "list missing x64-v3"; fi

# 3. Build-time rejection and override behavior in an isolated copy.
mkdir -p "$TMP/copy"
cp -R "$ROOT/src" "$ROOT/dynasm" "$ROOT/Makefile" "$TMP/copy/" || { echo "FAIL copy tree"; exit 2; }
COPY="$TMP/copy"

neg_target() { # label ccflags
  local label="$1" ccflags="$2" log="$TMP/neg-$1.log" rc
  make -C "$COPY/src" -n "TARGET_CC=gcc $ccflags" >"$log" 2>&1
  rc=$?
  if [ "$rc" -ne 0 ] && grep -q 'experimental v3 platform baseline policy' "$log"; then
    pass "default make rejects $label with policy diagnostic"
  else
    fail "default make did not reject $label with policy diagnostic (rc=$rc)"
    tail -5 "$log" | sed 's/^/  /'
  fi
}
neg_target x86 '-DLUAJIT_TARGET=LUAJIT_ARCH_X86'
neg_target arm '-DLUAJIT_TARGET=LUAJIT_ARCH_ARM -D__ARM_ARCH=7 -D__ARM_EABI__=1 -D__ARM_PCS_VFP=1'
neg_target mips '-DLUAJIT_TARGET=LUAJIT_ARCH_MIPS -D_MIPS_SIM=1 -D_MIPS_SIM_ABI32=1'
neg_target legacy-x64 '-DLUAJIT_TARGET=LUAJIT_ARCH_X64 -DLUAJIT_DISABLE_GC64'

# Override path: parses and warns, without compiling.
OVRLOG="$TMP/override-x86.log"
make -C "$COPY/src" -n "TARGET_CC=gcc -DLUAJIT_TARGET=LUAJIT_ARCH_X86" \
  LUAJIT_ALLOW_OBSOLETE_TARGET=1 clean >"$OVRLOG" 2>&1
if [ $? -eq 0 ] && grep -q 'compatibility override' "$OVRLOG"; then
  pass "override allows obsolete target with warning"
else
  fail "override did not allow obsolete target with warning"
  tail -5 "$OVRLOG" | sed 's/^/  /'
fi

# x64 default remains accepted by the guard (make -n clean parses target block).
if make -C "$COPY/src" -n "TARGET_CC=gcc" clean >"$TMP/x64.log" 2>&1; then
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

# Default target list/help reflects the Stage A cutover.
if grep -q 'Default targets: V3_CROSS_TARGETS or "x64 arm64"' "$CROSSBUILD"; then
  pass "crossbuild default target list is x64 arm64"
else
  fail "crossbuild default target list not updated"
fi

echo
echo "platform policy tests: pass=$PASS fail=$FAIL"
if [ "$FAIL" -eq 0 ]; then
  echo "PLATFORM POLICY TESTS PASSED"
  exit 0
fi
echo "PLATFORM POLICY TESTS FAILED"
exit 1
