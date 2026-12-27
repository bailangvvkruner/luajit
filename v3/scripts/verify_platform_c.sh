#!/usr/bin/env bash
# Independent adversarial verification harness for Platform Baseline Stage C.
#
# Historical record: this harness was written for the Stage C candidates
# f935cd9 (initial FAIL) and 4b8eaab/baa09d3 (fix PASS), based on Stage A
# b7f064a, BEFORE Stage B deleted obsolete backends. Its source-freeze digest,
# old manifest note check, Stage A src/Makefile hash and 70-check policy-suite
# expectation intentionally describe that historical pre-Stage-B tree. It is
# retained for the Stage C FAIL -> fix PASS record and is NOT a current Stage B
# verifier. On a Stage B tree use v3/scripts/verify_platform_b.sh instead.
#
# Candidate worktree (historical): branch v3/platform-baseline-probe-verify at
# f935cd9. Base Stage A commit: b7f064a.
#
# Read-only wrt the checked-out tree: all builds, make -n checks, temp-copy
# tests and probe fixtures run in an isolated temporary directory. The harness
# prints PASS/FAIL per check and exits nonzero on any failed check.
set -u
export LC_ALL=C

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
POLICY="$ROOT/v3/scripts/platform_policy.sh"
MANIFEST="$ROOT/v3/platform_baseline.tsv"
CANDIDATE_TEST="$ROOT/v3/scripts/test_platform_policy.sh"
CROSSBUILD="$ROOT/v3/scripts/crossbuild.sh"
MATRIX="$ROOT/v3/scripts/matrix.sh"
DOC_CHECK="$ROOT/v3/scripts/doc_check.sh"
WORKFLOW="$ROOT/.github/workflows/v3.yml"
JOBS="${V3_VERIFY_JOBS:-${V3_JOBS:-2}}"

# Stage B historical guard (added during Stage B independent verification):
# do not run pre-Stage-B source-freeze/deletion assertions against a Stage B
# tree as if they were current evidence.
if [ ! -e "$ROOT/src/vm_arm.dasc" ] && [ -f "$MANIFEST" ] && \
   grep -q 'removed in experimental v3 Stage B' "$MANIFEST" 2>/dev/null; then
  echo "verify_platform_c: historical Stage C harness (f935cd9 FAIL / baa09d3 PASS); Stage B tree detected (obsolete backends removed). Not applicable to current tree; use v3/scripts/verify_platform_b.sh." >&2
  exit 2
fi

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $*"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $*"; }
section() { echo; echo "=== $* ==="; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/lj3verifyc.XXXXXX")" || { echo "FAIL mktemp"; exit 2; }
cleanup() {
  if [ "${V3_VERIFY_KEEP:-0}" = 1 ]; then
    echo "verify_platform_c: kept temp dir: $TMP"
  else
    rm -rf -- "$TMP" 2>/dev/null || true
  fi
}
trap cleanup EXIT

resolve_relver() {
  local rel="" raw=""
  if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
    case "$SOURCE_DATE_EPOCH" in ''|*[!0-9]*) return 1 ;; esac
    rel="$SOURCE_DATE_EPOCH"
  fi
  if [ -z "$rel" ] && command -v git >/dev/null 2>&1; then
    rel="$(git -C "$ROOT" show -s --format=%ct 2>/dev/null || true)"
  fi
  if [ -z "$rel" ] && [ -f "$ROOT/.relver" ]; then
    raw="$(tr -d '[:space:]' < "$ROOT/.relver" 2>/dev/null || true)"
    case "$raw" in ''|*[!0-9]*) ;; *) rel="$raw" ;; esac
  fi
  case "$rel" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s\n' "$rel"
}
SOURCE_RELVER="$(resolve_relver || true)"
if [ -z "$SOURCE_RELVER" ]; then
  echo "FAIL cannot determine numeric source relver (set SOURCE_DATE_EPOCH or numeric .relver)" >&2
  exit 2
fi
echo "verify_platform_c: root=$ROOT relver=$SOURCE_RELVER jobs=$JOBS"

root_hash() {
  (cd "$ROOT" && find . -path './.git' -prune -o -type f -print | sort | \
    while IFS= read -r f; do sha256sum "$f"; done) | sha256sum | awk '{print $1}'
}
ROOT_HASH_BEFORE="$(root_hash)"
echo "verify_platform_c: root_hash_before=$ROOT_HASH_BEFORE"

field_of() { # out key
  printf '%s\n' "$1" | grep -m1 "^$2=" | cut -d= -f2- || true
}
has_exact() { # out line
  printf '%s\n' "$1" | grep -qxF -- "$2"
}
nonclaim_ok() { # out (probe/capability full record)
  local out="$1"
  printf '%s\n' "$out" | grep -qx 'status=planned/unimplemented' || return 1
  printf '%s\n' "$out" | grep -qx 'implemented=0' || return 1
  printf '%s\n' "$out" | grep -qx 'runtime_support=no' || return 1
  printf '%s\n' "$out" | grep -qx 'jit_support=no' || return 1
  printf '%s\n' "$out" | grep -qx 'backend_support=no' || return 1
  if printf '%s\n' "$out" | grep -Eq '(^|[[:space:]])(implemented=[1-9][0-9]*|runtime_support=yes|jit_support=yes|backend_support=yes)([[:space:]]|$)'; then
    return 1
  fi
  return 0
}

# ---------------------------------------------------------------------------
section "1. manifest / schema"
# ---------------------------------------------------------------------------
if [ -f "$MANIFEST" ]; then
  pass "manifest exists"
else
  fail "manifest missing: $MANIFEST"
fi

HDR_LINE="$(grep -m1 '^#   id' "$MANIFEST" 2>/dev/null || true)"
EXPECTED_HDR=$'#   id\tarch_token\tpolicy_status\timplemented\tbackend\trequired_features\tnotes\tcapability_id\tcapability_status\tcapability_implemented\tprobe'
if [ "$HDR_LINE" = "$EXPECTED_HDR" ]; then
  pass "manifest header documents all 11 tab-separated fields"
else
  fail "manifest header schema mismatch"
fi

BAD_NF="$(awk -F '\t' '$0 !~ /^#/ && NF>0 && NF != 11 { printf "%s:%d ", $1, NF }' "$MANIFEST" 2>/dev/null)"
if [ -z "$BAD_NF" ]; then
  pass "all manifest data rows have 11 fields"
else
  fail "manifest rows with wrong field count: $BAD_NF"
fi

DUP_IDS="$(awk -F '\t' '!/^#/ && NF>0 {print $1}' "$MANIFEST" 2>/dev/null | sort | uniq -d | tr '\n' ' ')"
DUP_ARCH="$(awk -F '\t' '!/^#/ && NF>0 {print $2}' "$MANIFEST" 2>/dev/null | sort | uniq -d | tr '\n' ' ')"
if [ -z "$DUP_IDS" ] && [ -z "$DUP_ARCH" ]; then
  pass "manifest has no duplicate ids/arch tokens"
else
  fail "manifest duplicate ids='$DUP_IDS' arch='$DUP_ARCH'"
fi

ROW_COUNT="$(awk -F '\t' '!/^#/ && NF>0 {n++} END{print n+0}' "$MANIFEST" 2>/dev/null)"
BASE_COUNT="$(awk -F '\t' '!/^#/ && NF>0 && $3 ~ /^baseline_/ {n++} END{print n+0}' "$MANIFEST" 2>/dev/null)"
OBS_COUNT="$(awk -F '\t' '!/^#/ && NF>0 && $3 == "deprecated_by_policy" {n++} END{print n+0}' "$MANIFEST" 2>/dev/null)"
if [ "$ROW_COUNT" = 8 ] && [ "$BASE_COUNT" = 3 ] && [ "$OBS_COUNT" = 5 ]; then
  pass "manifest has 8 rows: 3 baseline + 5 obsolete"
else
  fail "manifest row accounting mismatch: rows=$ROW_COUNT baseline=$BASE_COUNT obsolete=$OBS_COUNT"
fi

check_base_row() { # id arch status backend reqprefix capid probe
  local id="$1" arch="$2" status="$3" backend="$4" reqpfx="$5" capid="$6" probe="$7"
  local row got
  row="$(awk -F '\t' -v id="$id" '$0 !~ /^#/ && $0 != "" && $1 == id {print; exit}' "$MANIFEST")"
  got="$(printf '%s\n' "$row" | awk -F '\t' -v arch="$arch" -v st="$status" -v be="$backend" -v rp="$reqpfx" -v cid="$capid" -v pr="$probe" '
    NF==11 && $2==arch && $3==st && $4=="0" && $5==be && index($6,rp)==1 && $8==cid && $9=="planned_unimplemented" && $10=="0" && $11==pr {print "ok"}')"
  if [ "$got" = ok ]; then
    pass "baseline capability row $id ($capid) implemented=0 planned_unimplemented"
  else
    fail "baseline capability row malformed: $id => $row"
  fi
}
check_base_row x64-v3 x64 baseline_planned vm_x64.dasc 'x86-64-v3:' x64_v3 x64_v3_prereq
check_base_row arm64-crypto arm64 baseline_provisional vm_arm64.dasc 'armv8-a+crypto:' arm64_crypto arm64_crypto_prereq
check_base_row rv64-rva23 rv64 baseline_planned none 'rv64-rva23:' rv64_rva23 rv64_rva23_unimplemented

BAD_IMPL="$(awk -F '\t' '!/^#/ && NF>0 && ($4 != "0" || $10 != "0") {printf "%s(impl=%s,capimpl=%s) ", $1, $4, $10}' "$MANIFEST" 2>/dev/null)"
if [ -z "$BAD_IMPL" ]; then
  pass "no manifest row declares implemented!=0 or capability_implemented!=0"
else
  fail "manifest row declares implementation: $BAD_IMPL"
fi

OBS_OK=1
for o in x86 arm ppc mips mips64; do
  row="$(awk -F '\t' -v o="$o" '$0 !~ /^#/ && $0 != "" && $1 == o {print; exit}' "$MANIFEST")"
  got="$(printf '%s\n' "$row" | awk -F '\t' -v o="$o" -v be="vm_${o}.dasc" '
    NF==11 && $2==o && $3=="deprecated_by_policy" && $4=="0" && $5==be && $6=="" && $7 ~ /^obsolete candidate; backend files still present until Stage B; rejected by default build$/ && $8=="-" && $9=="not_applicable" && $10=="0" && $11=="none" {print "ok"}')"
  if [ "$got" != ok ]; then OBS_OK=0; fail "obsolete row changed/malformed: $o => $row"; fi
done
if [ "$OBS_OK" = 1 ]; then pass "obsolete rows unchanged and capability fields not_applicable"; fi

if grep -q 'not #1092 consensus' "$MANIFEST" && grep -q 'Stage C' "$MANIFEST" && grep -q 'implemented=0' "$MANIFEST"; then
  pass "manifest states not #1092 consensus and Stage C implemented=0 placeholders"
else
  fail "manifest missing consensus/Stage C non-claim wording"
fi

# ---------------------------------------------------------------------------
section "2. policy helper semantics"
# ---------------------------------------------------------------------------
if [ ! -x "$POLICY" ]; then
  fail "platform_policy.sh not executable: $POLICY"
fi

OUT="$("$POLICY" list 2>&1)"; RC=$?
LIST_OK=0
if [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -q '^id	arch_token	policy_status	implemented	backend	required_features$'; then
  LIST_OK=1
  for id in x64-v3 arm64-crypto rv64-rva23 x86 arm ppc mips mips64; do
    printf '%s\n' "$OUT" | grep -q "^${id}	" || LIST_OK=0
  done
  [ "$(printf '%s\n' "$OUT" | grep -c '^')" -eq 9 ] || LIST_OK=0
fi
if [ "$LIST_OK" = 1 ]; then pass "list prints header + all 8 manifest rows"; else fail "list output/exit mismatch (rc=$RC)"; fi

for pair in "x64-v3 x64" "arm64-crypto arm64" "rv64-rva23 rv64" "x86 x86" "arm arm" "ppc ppc" "mips mips" "mips64 mips64"; do
  set -- $pair; id="$1"; arch="$2"
  OUT="$("$POLICY" describe "$arch" 2>&1)"; RC=$?
  ROW="$(awk -F '\t' -v id="$id" '$0 !~ /^#/ && $0 != "" && $1 == id {print; exit}' "$MANIFEST")"
  if [ "$RC" -eq 0 ] && [ "$OUT" = "$ROW" ]; then
    pass "describe $arch returns manifest row $id"
  else
    fail "describe $arch mismatch (rc=$RC)"
  fi
done
if "$POLICY" describe unknown >/dev/null 2>&1; then fail "describe unknown should fail nonzero"; else pass "describe unknown rejected nonzero"; fi
if "$POLICY" describe >/dev/null 2>&1; then fail "describe missing arg should fail nonzero"; else pass "describe missing arg rejected nonzero"; fi

for a in x64 arm64 rv64; do
  if "$POLICY" is-baseline "$a" >/dev/null 2>&1; then pass "is-baseline $a"; else fail "is-baseline $a failed"; fi
  if "$POLICY" is-obsolete "$a" >/dev/null 2>&1; then fail "is-obsolete $a unexpectedly true"; else pass "is-obsolete $a false"; fi
done
for o in x86 arm ppc mips mips64; do
  if "$POLICY" is-obsolete "$o" >/dev/null 2>&1; then pass "is-obsolete $o"; else fail "is-obsolete $o failed"; fi
  if "$POLICY" is-baseline "$o" >/dev/null 2>&1; then fail "is-baseline $o unexpectedly true"; else pass "is-baseline $o false"; fi
done
for c in is-baseline is-obsolete; do
  if "$POLICY" "$c" unknown >/dev/null 2>&1; then fail "$c unknown should fail nonzero"; else pass "$c unknown rejected nonzero"; fi
  if "$POLICY" "$c" >/dev/null 2>&1; then fail "$c missing arg should fail nonzero"; else pass "$c missing arg rejected nonzero"; fi
done

OUT="$("$POLICY" capabilities 2>&1)"; RC=$?
CAP_OK=1
[ "$RC" -eq 0 ] || CAP_OK=0
printf '%s\n' "$OUT" | grep -qx 'baseline_targets: x64-v3 arm64-crypto rv64-rva23' || CAP_OK=0
printf '%s\n' "$OUT" | grep -qx 'implemented_baseline_targets: none' || CAP_OK=0
printf '%s\n' "$OUT" | grep -qx 'capability_implemented_targets: none' || CAP_OK=0
printf '%s\n' "$OUT" | grep -qx 'buildable_bootstrap_targets: x64 arm64' || CAP_OK=0
printf '%s\n' "$OUT" | grep -qx 'obsolete_rejected_by_default: x86 arm ppc mips mips64' || CAP_OK=0
[ "$(printf '%s\n' "$OUT" | grep -c '^capability: ')" -eq 3 ] || CAP_OK=0
for line in $(printf '%s\n' "$OUT" | grep '^capability: '); do :; done
while IFS= read -r line; do
  case "$line" in 'capability: '*) : ;; *) continue ;; esac
  printf '%s\n' "$line" | grep -q 'status=planned/unimplemented' || CAP_OK=0
  printf '%s\n' "$line" | grep -q 'implemented=0' || CAP_OK=0
  printf '%s\n' "$line" | grep -q 'runtime_support=no' || CAP_OK=0
  printf '%s\n' "$line" | grep -q 'jit_support=no' || CAP_OK=0
  if printf '%s\n' "$line" | grep -Eq 'implemented=[1-9][0-9]*|runtime_support=yes|jit_support=yes|backend_support=yes'; then CAP_OK=0; fi
done <<EOF
$OUT
EOF
if [ "$CAP_OK" = 1 ]; then pass "capabilities lists 3 placeholders implemented=0 without support claims"; else fail "capabilities summary mismatch (rc=$RC)"; fi

for trio in "x64_v3 x64-v3 x64" "arm64_crypto arm64-crypto arm64" "rv64_rva23 rv64-rva23 rv64"; do
  set -- $trio; cid="$1"; tid="$2"; arch="$3"
  for alias in "$cid" "$tid" "$arch"; do
    OUT="$("$POLICY" capability "$alias" 2>&1)"; RC=$?
    if [ "$RC" -eq 0 ] && [ "$(field_of "$OUT" capability_id)" = "$cid" ] && \
       [ "$(field_of "$OUT" target_id)" = "$tid" ] && [ "$(field_of "$OUT" arch_token)" = "$arch" ] && \
       [ "$(field_of "$OUT" capability_status)" = planned_unimplemented ] && \
       [ "$(field_of "$OUT" target_implemented)" = 0 ] && nonclaim_ok "$OUT" && \
       printf '%s\n' "$OUT" | grep -q '^support_claim=none'; then
      pass "capability alias $alias -> $cid planned/unimplemented no support claim"
    else
      fail "capability alias $alias misreported (rc=$RC)"
    fi
  done
done
for bad in unknown x86 arm64-crypto-bogus ''; do
  if [ -z "$bad" ]; then
    if "$POLICY" capability >/dev/null 2>&1; then fail "capability missing arg should fail"; else pass "capability missing arg rejected nonzero"; fi
  else
    if "$POLICY" capability "$bad" >/dev/null 2>&1; then fail "capability $bad should fail nonzero"; else pass "capability $bad rejected nonzero"; fi
  fi
done

for key in rv64 rv64-rva23 rv64_rva23; do
  OUT="$("$POLICY" expect-unimplemented "$key" 2>&1)"; RC=$?
  if [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -q '^EXPECTED-UNIMPLEMENTED target=rv64-rva23 capability=rv64_rva23 arch=rv64 status=planned/unimplemented implemented=0' && \
     ! printf '%s\n' "$OUT" | grep -Eq 'implemented=[1-9]|_support=yes|PASS'; then
    pass "expect-unimplemented $key honest negative check"
  else
    fail "expect-unimplemented $key failed/misreported (rc=$RC)"
  fi
done
for bad in unknown x86 mips64 ''; do
  if [ -z "$bad" ]; then
    if "$POLICY" expect-unimplemented >/dev/null 2>&1; then fail "expect-unimplemented missing arg should fail"; else pass "expect-unimplemented missing arg rejected nonzero"; fi
  else
    if "$POLICY" expect-unimplemented "$bad" >/dev/null 2>&1; then fail "expect-unimplemented $bad should fail nonzero"; else pass "expect-unimplemented $bad rejected nonzero"; fi
  fi
done

for probe_case in "x64 x64_v3 x64-v3 x64 x64_v3_prerequisite" \
                  "arm64-crypto arm64_crypto arm64-crypto arm64 arm64_crypto_placeholder" \
                  "rv64 rv64_rva23 rv64-rva23 rv64 rv64_rva23_unimplemented"; do
  set -- $probe_case
  key="$1"; cid="$2"; tid="$3"; arch="$4"; kind="$5"
  for alias in "$key" "$tid" "$cid"; do
    OUT="$("$POLICY" probe "$alias" 2>&1)"; RC=$?
    if [ "$RC" -eq 0 ] && [ "$(field_of "$OUT" capability_id)" = "$cid" ] && \
       [ "$(field_of "$OUT" target_id)" = "$tid" ] && [ "$(field_of "$OUT" arch_token)" = "$arch" ] && \
       [ "$(field_of "$OUT" probe_kind)" = "$kind" ] && [ "$(field_of "$OUT" target_implemented)" = 0 ] && \
       nonclaim_ok "$OUT" && printf '%s\n' "$OUT" | grep -q '^support_claim=none' && \
       ! printf '%s\n' "$OUT" | grep -Eq 'implemented=[1-9]|_support=yes'; then
      pass "probe alias $alias ($cid) non-claim header ok"
    else
      fail "probe alias $alias misreported (rc=$RC)"
    fi
  done
done
for bad in unknown x86 arm64-crypto-bogus ''; do
  if [ -z "$bad" ]; then
    if "$POLICY" probe >/dev/null 2>&1; then fail "probe missing arg should fail"; else pass "probe missing arg rejected nonzero"; fi
  else
    if "$POLICY" probe "$bad" >/dev/null 2>&1; then fail "probe $bad should fail nonzero"; else pass "probe $bad rejected nonzero"; fi
  fi
done
if "$POLICY" --help >/dev/null 2>&1; then pass "--help exits 0"; else fail "--help failed"; fi
if "$POLICY" bogus-command >/dev/null 2>&1; then fail "unknown command should fail nonzero"; else pass "unknown command rejected nonzero"; fi

# Temp-copy behavior: helper must resolve its own manifest, not the original.
mkdir -p "$TMP/tree/v3/scripts" "$TMP/tree/v3" "$TMP/tree/src" "$TMP/tree/dynasm"
cp "$POLICY" "$TMP/tree/v3/scripts/platform_policy.sh"
cp "$MANIFEST" "$TMP/tree/v3/platform_baseline.tsv"
cp "$ROOT/src/lj_arch.h" "$TMP/tree/src/lj_arch.h"
cp "$ROOT/src/vm_arm64.dasc" "$TMP/tree/src/vm_arm64.dasc"
cp "$ROOT/dynasm/dasm_arm64.lua" "$TMP/tree/dynasm/dasm_arm64.lua"
OUT="$("$TMP/tree/v3/scripts/platform_policy.sh" capability x64_v3 2>&1)"; RC=$?
OUT2="$("$POLICY" capability x64_v3 2>&1)"; RC2=$?
if [ "$RC" -eq 0 ] && [ "$RC2" -eq 0 ] && [ "$OUT" = "$OUT2" ]; then
  pass "temp copy resolves its own manifest and matches repo helper output"
else
  fail "temp copy helper mismatch (rc=$RC/$RC2)"
fi
mkdir -p "$TMP/tree-no-manifest/v3/scripts"
cp "$POLICY" "$TMP/tree-no-manifest/v3/scripts/platform_policy.sh"
if "$TMP/tree-no-manifest/v3/scripts/platform_policy.sh" list >/dev/null 2>&1; then
  fail "missing manifest in temp copy should fail nonzero"
else
  pass "missing manifest in temp copy fails nonzero"
fi

# Adversarial malformed-manifest behavior: schema corruption/contradictory
# implementation claims must be rejected, never silently reported as support.
mkdir -p "$TMP/tree-mal/v3/scripts" "$TMP/tree-mal/v3"
cp "$POLICY" "$TMP/tree-mal/v3/scripts/platform_policy.sh"
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{print $1,$2,$3,$4,$5,$6,$7; next} {print}' "$MANIFEST" > "$TMP/tree-mal/v3/platform_baseline.tsv"
OUT="$("$TMP/tree-mal/v3/scripts/platform_policy.sh" capabilities 2>&1)"; RC=$?
if [ "$RC" -ne 0 ]; then
  pass "malformed/truncated manifest rejected nonzero"
else
  fail "malformed/truncated manifest silently accepted by capabilities (rc=0)"
fi
awk -F '\t' 'BEGIN{OFS="\t"} /^x64-v3/{$4=1; $10=1} {print}' "$MANIFEST" > "$TMP/tree-mal/v3/platform_baseline.tsv"
OUT="$("$TMP/tree-mal/v3/scripts/platform_policy.sh" capability x64_v3 2>&1)"; RC=$?
if [ "$RC" -ne 0 ] || ! printf '%s\n' "$OUT" | grep -Eq 'implemented=1|target_implemented=1|_support=yes'; then
  pass "tampered baseline implemented=1 never reported as implemented support"
else
  fail "tampered manifest implemented=1 accepted/echoed by capability without schema rejection (rc=$RC)"
fi
printf '# comment only\n' > "$TMP/tree-mal/v3/platform_baseline.tsv"
OUT="$("$TMP/tree-mal/v3/scripts/platform_policy.sh" capabilities 2>&1)"; RC=$?
if [ "$RC" -ne 0 ]; then
  pass "empty/headerless manifest rejected nonzero"
else
  fail "empty/headerless manifest silently accepted by capabilities (rc=0)"
fi

# ---------------------------------------------------------------------------
section "3. controlled probe environments / injection / read-only behavior"
# ---------------------------------------------------------------------------
PB="$TMP/probe"
mkdir -p "$PB/bin" "$PB/awk-x64" "$PB/awk-arm" "$PB/awk-partial" "$PB/awk-fail" \
         "$PB/uname-aarch64" "$PB/uname-riscv64" "$PB/uname-unknown" "$PB/hookbin" "$PB/minbin"

cat > "$PB/bin/fake-x64-present" <<'EOF'
#!/bin/sh
printf '%s\n' \
 '#define __x86_64__ 1' '#define __AVX__ 1' '#define __AVX2__ 1' \
 '#define __BMI__ 1' '#define __BMI2__ 1' '#define __F16C__ 1' \
 '#define __FMA__ 1' '#define __MOVBE__ 1' '#define __LZCNT__ 1'
EOF
cat > "$PB/bin/fake-x64-partial" <<'EOF'
#!/bin/sh
printf '%s\n' '#define __x86_64__ 1' '#define __AVX__ 1'
EOF
cat > "$PB/bin/fake-arm-present" <<'EOF'
#!/bin/sh
printf '%s\n' '#define __aarch64__ 1' '#define __ARM_FEATURE_CRYPTO 1' \
 '#define __ARM_FEATURE_AES 1' '#define __ARM_FEATURE_SHA2 1' '#define __ARM_FEATURE_PMULL 1'
EOF
cat > "$PB/bin/fake-arm-partial" <<'EOF'
#!/bin/sh
printf '%s\n' '#define __aarch64__ 1' '#define __ARM_FEATURE_CRYPTO 1'
EOF
cat > "$PB/bin/fake-rv-present" <<'EOF'
#!/bin/sh
printf '%s\n' '#define __riscv 1' '#define __riscv_xlen 64'
EOF
cat > "$PB/bin/fake-none" <<'EOF'
#!/bin/sh
exit 1
EOF
cat > "$PB/bin/fake-hang" <<'EOF'
#!/bin/sh
sleep 30
EOF
chmod +x "$PB/bin/"*

cat > "$PB/awk-x64/awk" <<'EOF'
#!/bin/sh
printf '%s\n' 'avx avx2 bmi1 bmi2 f16c fma movbe abm'
EOF
cat > "$PB/awk-arm/awk" <<'EOF'
#!/bin/sh
printf '%s\n' 'fp asimd aes sha1 sha2 pmull crc32'
EOF
cat > "$PB/awk-partial/awk" <<'EOF'
#!/bin/sh
printf '%s\n' 'avx avx2'
EOF
cat > "$PB/awk-fail/awk" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$PB"/awk-*/awk
printf '#!/bin/sh\necho aarch64\n' > "$PB/uname-aarch64/uname"
printf '#!/bin/sh\necho riscv64\n' > "$PB/uname-riscv64/uname"
printf '#!/bin/sh\necho mystery\n' > "$PB/uname-unknown/uname"
chmod +x "$PB"/uname-*/uname

OUT="$(env -u V3_PROBE_CC -u V3_PROBE_ARM64_CC -u V3_PROBE_RV64_CC -u CC /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && \
   [ -n "$(field_of "$OUT" compiler_prereq)" ] && [ -n "$(field_of "$OUT" cpu_prereq)" ] && \
   [ -n "$(field_of "$OUT" prereq_status)" ] && [ -n "$(field_of "$OUT" missing)" ]; then
  pass "probe x64 real environment reports prerequisites with non-claim header"
else
  fail "probe x64 real environment malformed (rc=$RC)"
fi

OUT="$(env PATH="$PB/awk-x64:$PATH" V3_PROBE_CC="$PB/bin/fake-x64-present" /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && \
   [ "$(field_of "$OUT" compiler_prereq)" = present ] && [ "$(field_of "$OUT" cpu_prereq)" = present ] && \
   [ "$(field_of "$OUT" prereq_status)" = present ] && [ "$(field_of "$OUT" missing)" = none ]; then
  pass "probe x64 fake compiler+CPU present => prereq present but implemented=0/no support"
else
  fail "probe x64 fake present path wrong (rc=$RC)"
fi

OUT="$(env PATH="$PB/awk-x64:$PATH" V3_PROBE_CC="$PB/bin/fake-x64-partial" /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && \
   [ "$(field_of "$OUT" compiler_prereq)" = partial ] && \
   printf '%s\n' "$(field_of "$OUT" compiler_missing)" | grep -q '__AVX2__' && \
   [ "$(field_of "$OUT" prereq_status)" = missing ]; then
  pass "probe x64 fake partial compiler reports missing macros honestly"
else
  fail "probe x64 fake partial compiler path wrong (rc=$RC)"
fi

OUT="$(env PATH="$PB/awk-x64:$PATH" V3_PROBE_CC="$PB/bin/fake-none" /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && \
   [ "$(field_of "$OUT" compiler_prereq)" = missing ] && \
   [ "$(field_of "$OUT" prereq_status)" = missing ]; then
  pass "probe x64 fake compiler failure reports compiler missing without crash"
else
  fail "probe x64 fake compiler failure path wrong (rc=$RC)"
fi

OUT="$(env PATH="$PB/awk-partial:$PATH" V3_PROBE_CC="$PB/bin/fake-x64-present" /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && \
   [ "$(field_of "$OUT" cpu_prereq)" = missing ] && \
   printf '%s\n' "$(field_of "$OUT" cpu_features_missing)" | grep -q 'bmi1' && \
   [ "$(field_of "$OUT" prereq_status)" = missing ]; then
  pass "probe x64 fake CPU flags missing reports explicit cpu_features_missing"
else
  fail "probe x64 fake CPU missing path wrong (rc=$RC)"
fi

OUT="$(env PATH="$PB/awk-fail:$PATH" V3_PROBE_CC="$PB/bin/fake-x64-present" /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && \
   [ "$(field_of "$OUT" cpu_prereq)" = unknown ] && \
   [ "$(field_of "$OUT" cpu_features_missing)" = cpu_flags_unavailable ]; then
  pass "probe x64 unavailable /proc flags reports cpu_flags_unavailable"
else
  fail "probe x64 unavailable CPU flags path wrong (rc=$RC)"
fi

OUT="$(env PATH="$PB/uname-aarch64:$PATH" V3_PROBE_CC="$PB/bin/fake-x64-present" /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && \
   [ "$(field_of "$OUT" host_arch)" = aarch64 ] && [ "$(field_of "$OUT" host_arch_ok)" = no ] && \
   [ "$(field_of "$OUT" cpu_prereq)" = unavailable_non_x86_64_host ] && \
   printf '%s\n' "$(field_of "$OUT" missing)" | grep -q 'x86_64_host'; then
  pass "probe x64 fake non-x86 uname reports host prerequisite missing"
else
  fail "probe x64 fake uname path wrong (rc=$RC)"
fi

OUT="$(env V3_PROBE_CC=/nonexistent/compiler /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_prereq)" = missing ]; then
  pass "probe x64 missing V3_PROBE_CC tool degrades cleanly (rc=0, missing)"
else
  fail "probe x64 missing V3_PROBE_CC tool broke (rc=$RC)"
fi

OUT="$(env -u V3_PROBE_CC PATH="$PB/bin:$PB/awk-x64:$PATH" CC=fake-x64-present /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_prereq)" = present ] && \
   [ "$(field_of "$OUT" compiler_command)" = fake-x64-present ]; then
  pass "probe x64 honors CC environment when command exists"
else
  fail "probe x64 CC handling mismatch (rc=$RC)"
fi
OUT="$(env -u V3_PROBE_CC CC=/nonexistent/cc /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_command)" != /nonexistent/cc ]; then
  pass "probe x64 missing CC falls back without breaking"
else
  fail "probe x64 missing CC handling broke (rc=$RC)"
fi

OUT="$(env -u V3_PROBE_ARM64_CC -u CC /bin/bash "$POLICY" probe arm64-crypto 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && \
   [ "$(field_of "$OUT" crypto_feature_detection)" = absent ] && \
   [ "$(field_of "$OUT" crypto_codegen)" = absent ] && \
   [ "$(field_of "$OUT" backend_file)" = present ] && [ "$(field_of "$OUT" dynasm_arm64)" = present ]; then
  pass "probe arm64-crypto real x64 env reports placeholder/no crypto codegen"
else
  fail "probe arm64-crypto real env wrong (rc=$RC)"
fi

OUT="$(env V3_PROBE_ARM64_CC="$PB/bin/fake-arm-present" /bin/bash "$POLICY" probe arm64-crypto 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && \
   [ "$(field_of "$OUT" compiler_prereq)" = present ] && \
   [ "$(field_of "$OUT" host_arch_ok)" = no ] && [ "$(field_of "$OUT" prereq_status)" = missing ] && \
   [ "$(field_of "$OUT" crypto_feature_detection)" = absent ] && \
   [ "$(field_of "$OUT" crypto_codegen)" = absent ]; then
  pass "probe arm64-crypto fake compiler present still implemented=0/no codegen"
else
  fail "probe arm64-crypto fake compiler path wrong (rc=$RC)"
fi

OUT="$(env PATH="$PB/uname-aarch64:$PB/awk-arm:$PATH" V3_PROBE_ARM64_CC="$PB/bin/fake-arm-present" /bin/bash "$POLICY" probe arm64-crypto 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && \
   [ "$(field_of "$OUT" host_arch_ok)" = yes ] && [ "$(field_of "$OUT" cpu_prereq)" = present ] && \
   [ "$(field_of "$OUT" compiler_prereq)" = present ] && [ "$(field_of "$OUT" prereq_status)" = present ] && \
   [ "$(field_of "$OUT" crypto_feature_detection)" = absent ] && \
   [ "$(field_of "$OUT" crypto_codegen)" = absent ]; then
  pass "probe arm64-crypto fake full prerequisites still no crypto feature detection/codegen"
else
  fail "probe arm64-crypto full-prereq non-claim path wrong (rc=$RC)"
fi

OUT="$(env V3_PROBE_ARM64_CC="$PB/bin/fake-arm-partial" /bin/bash "$POLICY" probe arm64-crypto 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_prereq)" = partial ] && \
   printf '%s\n' "$(field_of "$OUT" compiler_missing)" | grep -q '__ARM_FEATURE_SHA2'; then
  pass "probe arm64-crypto partial compiler reports missing crypto macros"
else
  fail "probe arm64-crypto partial compiler path wrong (rc=$RC)"
fi
OUT="$(env V3_PROBE_ARM64_CC=/nonexistent/compiler /bin/bash "$POLICY" probe arm64-crypto 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_prereq)" = missing ]; then
  pass "probe arm64-crypto missing compiler tool degrades cleanly"
else
  fail "probe arm64-crypto missing compiler broke (rc=$RC)"
fi

OUT="$(env -u V3_PROBE_RV64_CC -u CC /bin/bash "$POLICY" probe rv64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && \
   [ "$(field_of "$OUT" target_id_defined)" = absent ] && [ "$(field_of "$OUT" backend_file)" = absent ] && \
   [ "$(field_of "$OUT" dynasm_rv64)" = absent ] && [ "$(field_of "$OUT" jit_feature_detection)" = absent ] && \
   [ "$(field_of "$OUT" selection_result)" = EXPECTED-UNIMPLEMENTED ] && [ "$(field_of "$OUT" prereq_status)" = missing ]; then
  pass "probe rv64 real env reports all absent/EXPECTED-UNIMPLEMENTED"
else
  fail "probe rv64 real env wrong (rc=$RC)"
fi

OUT="$(env V3_PROBE_RV64_CC="$PB/bin/fake-rv-present" /bin/bash "$POLICY" probe rv64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_prereq)" = present ] && \
   [ "$(field_of "$OUT" prereq_status)" = missing ] && \
   printf '%s\n' "$(field_of "$OUT" missing)" | grep -q 'rv64_target_id' && \
   printf '%s\n' "$(field_of "$OUT" missing)" | grep -q 'rv64_vm_backend' && \
   printf '%s\n' "$(field_of "$OUT" missing)" | grep -q 'rv64_dynasm' && \
   [ "$(field_of "$OUT" selection_result)" = EXPECTED-UNIMPLEMENTED ]; then
  pass "probe rv64 fake compiler present still unimplemented/missing backend"
else
  fail "probe rv64 fake compiler path wrong (rc=$RC)"
fi

OUT="$(env PATH="$PB/uname-riscv64:$PATH" V3_PROBE_RV64_CC="$PB/bin/fake-rv-present" /bin/bash "$POLICY" probe rv64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" host_arch_ok)" = yes ] && \
   [ "$(field_of "$OUT" cpu_prereq)" = not_evaluated_placeholder ] && \
   [ "$(field_of "$OUT" compiler_prereq)" = present ] && [ "$(field_of "$OUT" prereq_status)" = missing ] && \
   [ "$(field_of "$OUT" selection_result)" = EXPECTED-UNIMPLEMENTED ]; then
  pass "probe rv64 fake riscv64 host+compiler still missing backend/EXPECTED-UNIMPLEMENTED"
else
  fail "probe rv64 fake riscv64 host path wrong (rc=$RC)"
fi
OUT="$(env V3_PROBE_RV64_CC=/nonexistent/compiler /bin/bash "$POLICY" probe rv64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_prereq)" = missing ]; then
  pass "probe rv64 missing compiler tool degrades cleanly"
else
  fail "probe rv64 missing compiler broke (rc=$RC)"
fi

# Shell-injection attempts in V3_PROBE_CC / CC must never execute shell code.
MARK="$PB/markers"
INJECT_OK=1
for inj in \
  "gcc; touch $MARK/a" \
  "gcc && touch $MARK/b" \
  "\$(touch $MARK/c)" \
  "\`touch $MARK/d\`" \
  "sh -c 'touch $MARK/e'" \
  "touch $MARK/f" \
  "gcc"$'\n'"touch $MARK/g"; do
  rm -rf "$MARK"; mkdir -p "$MARK"
  env -u CC V3_PROBE_CC="$inj" /bin/bash "$POLICY" probe x64 >/dev/null 2>&1 || INJECT_OK=0
  if [ -n "$(find "$MARK" -mindepth 1 -print -quit 2>/dev/null)" ]; then INJECT_OK=0; fi
done
rm -rf "$MARK"; mkdir -p "$MARK"
env -u V3_PROBE_CC CC="gcc; touch $MARK/cc" /bin/bash "$POLICY" probe x64 >/dev/null 2>&1 || INJECT_OK=0
if [ -n "$(find "$MARK" -mindepth 1 -print -quit 2>/dev/null)" ]; then INJECT_OK=0; fi
if [ "$INJECT_OK" = 1 ]; then
  pass "V3_PROBE_CC/CC shell-injection battery creates no marker and exits cleanly"
else
  fail "V3_PROBE_CC/CC injection attempt executed or broke"
fi

# Missing tools: minimal PATH with no compiler/timeout/uname must not break.
for t in dirname cut sed awk grep tr; do
  p="$(command -v "$t" 2>/dev/null || true)"
  [ -n "$p" ] && ln -s "$p" "$PB/minbin/$t" 2>/dev/null || true
done
MIN_OK=1
for pr in x64 arm64-crypto rv64; do
  OUT="$(env -i PATH="$PB/minbin" HOME=/tmp /bin/bash "$POLICY" probe "$pr" 2>&1)"; RC=$?
  if [ "$RC" -ne 0 ] || ! nonclaim_ok "$OUT" || [ "$(field_of "$OUT" host_arch)" != unknown ]; then MIN_OK=0; fi
done
if [ "$MIN_OK" = 1 ]; then
  pass "probes tolerate minimal PATH without compiler/timeout/uname"
else
  fail "probes break on missing tools/minimal PATH"
fi
cat > "$PB/minbin/fakegcc" <<'EOF'
#!/bin/sh
printf '%s\n' '#define __x86_64__ 1' '#define __AVX__ 1' '#define __AVX2__ 1' \
 '#define __BMI__ 1' '#define __BMI2__ 1' '#define __F16C__ 1' \
 '#define __FMA__ 1' '#define __MOVBE__ 1' '#define __LZCNT__ 1'
EOF
chmod +x "$PB/minbin/fakegcc"
OUT="$(env -i PATH="$PB/minbin" HOME=/tmp V3_PROBE_CC="$PB/minbin/fakegcc" /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_prereq)" = present ] && \
   [ "$(field_of "$OUT" host_arch)" = unknown ]; then
  pass "probe preprocess works without timeout/uname when fake compiler exists"
else
  fail "probe preprocess without timeout/uname broke (rc=$RC)"
fi

START="$(date +%s)"
OUT="$(env V3_PROBE_CC="$PB/bin/fake-hang" /bin/bash "$POLICY" probe x64 2>&1)"; RC=$?
END="$(date +%s)"; ELAPSED=$((END - START))
if [ "$RC" -eq 0 ] && nonclaim_ok "$OUT" && [ "$(field_of "$OUT" compiler_prereq)" = missing ] && [ "$ELAPSED" -le 15 ]; then
  pass "hanging V3_PROBE_CC is bounded by timeout (${ELAPSED}s) and degrades cleanly"
else
  fail "hanging V3_PROBE_CC not bounded/clean (rc=$RC elapsed=${ELAPSED}s)"
fi

# Helper/probes must never invoke build/dasc/buildvm tools.
for h in make dasc buildvm gcc cc clang; do
  printf '#!/bin/sh\ntouch %s/hook-%s\nexit 0\n' "$PB/hookbin" "$h" > "$PB/hookbin/$h"
  chmod +x "$PB/hookbin/$h"
done
rm -f "$PB"/hookbin/hook-*
HOOK_ENV="PATH=$PB/hookbin:/usr/bin:/bin V3_PROBE_CC=$PB/bin/fake-x64-present V3_PROBE_ARM64_CC=$PB/bin/fake-arm-present V3_PROBE_RV64_CC=$PB/bin/fake-rv-present"
for args in "list" "describe x64" "is-baseline x64" "is-obsolete x86" "capabilities" \
            "capability x64_v3" "expect-unimplemented rv64" "probe x64" \
            "probe arm64-crypto" "probe rv64"; do
  # shellcheck disable=SC2086
  env $HOOK_ENV /bin/bash "$POLICY" $args >/dev/null 2>&1 || true
done
if [ -z "$(find "$PB/hookbin" -name 'hook-*' -print -quit 2>/dev/null)" ]; then
  pass "helper/probes invoke no make/dasc/buildvm/compiler build hooks"
else
  fail "helper/probes invoked build/compiler hooks"
fi

# Read-only check in an isolated temp tree: helper/probes must not mutate files.
tree_hash() { (cd "$1" && find . -type f -print | sort | while IFS= read -r f; do sha256sum "$f"; done) | sha256sum | awk '{print $1}'; }
TREE_BEFORE="$(tree_hash "$TMP/tree")"
for args in "list" "describe x64" "is-baseline x64" "is-obsolete x86" "capabilities" \
            "capability x64_v3" "expect-unimplemented rv64" "probe x64" \
            "probe arm64-crypto" "probe rv64"; do
  # shellcheck disable=SC2086
  env PATH="$PB/awk-x64:$PATH" V3_PROBE_CC="$PB/bin/fake-x64-present" \
      V3_PROBE_ARM64_CC="$PB/bin/fake-arm-present" V3_PROBE_RV64_CC="$PB/bin/fake-rv-present" \
      "$TMP/tree/v3/scripts/platform_policy.sh" $args >/dev/null 2>&1 || true
done
TREE_AFTER="$(tree_hash "$TMP/tree")"
if [ "$TREE_BEFORE" = "$TREE_AFTER" ]; then
  pass "helper/probes cause no file mutations in isolated temp tree"
else
  fail "helper/probes mutated isolated temp tree"
fi

# ---------------------------------------------------------------------------
section "4. Stage C non-claims / source freeze vs Stage A base"
# ---------------------------------------------------------------------------
cat > "$TMP/source_files.txt" <<'EOF'
dynasm/dasm_arm.h
dynasm/dasm_arm.lua
dynasm/dasm_arm64.h
dynasm/dasm_arm64.lua
dynasm/dasm_mips.h
dynasm/dasm_mips.lua
dynasm/dasm_mips64.lua
dynasm/dasm_ppc.h
dynasm/dasm_ppc.lua
dynasm/dasm_proto.h
dynasm/dasm_x64.lua
dynasm/dasm_x86.h
dynasm/dasm_x86.lua
dynasm/dynasm.lua
src/.gitignore
src/Makefile.dep
src/host/.gitignore
src/host/README
src/host/buildvm.c
src/host/buildvm.h
src/host/buildvm_asm.c
src/host/buildvm_fold.c
src/host/buildvm_lib.c
src/host/buildvm_libbc.h
src/host/buildvm_peobj.c
src/host/genlibbc.lua
src/host/genminilua.lua
src/host/genversion.lua
src/host/minilua.c
src/jit/.gitignore
src/jit/bc.lua
src/jit/bcsave.lua
src/jit/dis_arm.lua
src/jit/dis_arm64.lua
src/jit/dis_arm64be.lua
src/jit/dis_mips.lua
src/jit/dis_mips64.lua
src/jit/dis_mips64el.lua
src/jit/dis_mips64r6.lua
src/jit/dis_mips64r6el.lua
src/jit/dis_mipsel.lua
src/jit/dis_ppc.lua
src/jit/dis_x64.lua
src/jit/dis_x86.lua
src/jit/dump.lua
src/jit/p.lua
src/jit/v.lua
src/jit/zone.lua
src/lauxlib.h
src/lib_aux.c
src/lib_base.c
src/lib_bit.c
src/lib_buffer.c
src/lib_debug.c
src/lib_ffi.c
src/lib_init.c
src/lib_io.c
src/lib_jit.c
src/lib_math.c
src/lib_os.c
src/lib_package.c
src/lib_string.c
src/lib_table.c
src/lj_alloc.c
src/lj_alloc.h
src/lj_api.c
src/lj_arch.h
src/lj_asm.c
src/lj_asm.h
src/lj_asm_arm.h
src/lj_asm_arm64.h
src/lj_asm_mips.h
src/lj_asm_ppc.h
src/lj_asm_x86.h
src/lj_assert.c
src/lj_bc.c
src/lj_bc.h
src/lj_bcdump.h
src/lj_bcread.c
src/lj_bcwrite.c
src/lj_buf.c
src/lj_buf.h
src/lj_carith.c
src/lj_carith.h
src/lj_ccall.c
src/lj_ccall.h
src/lj_ccallback.c
src/lj_ccallback.h
src/lj_cconv.c
src/lj_cconv.h
src/lj_cdata.c
src/lj_cdata.h
src/lj_char.c
src/lj_char.h
src/lj_clib.c
src/lj_clib.h
src/lj_cparse.c
src/lj_cparse.h
src/lj_crecord.c
src/lj_crecord.h
src/lj_ctype.c
src/lj_ctype.h
src/lj_debug.c
src/lj_debug.h
src/lj_def.h
src/lj_dispatch.c
src/lj_dispatch.h
src/lj_emit_arm.h
src/lj_emit_arm64.h
src/lj_emit_mips.h
src/lj_emit_ppc.h
src/lj_emit_x86.h
src/lj_err.c
src/lj_err.h
src/lj_errmsg.h
src/lj_ff.h
src/lj_ffrecord.c
src/lj_ffrecord.h
src/lj_frame.h
src/lj_func.c
src/lj_func.h
src/lj_gc.c
src/lj_gc.h
src/lj_gdbjit.c
src/lj_gdbjit.h
src/lj_introspect.c
src/lj_introspect.h
src/lj_ir.c
src/lj_ir.h
src/lj_ircall.h
src/lj_iropt.h
src/lj_jit.h
src/lj_lex.c
src/lj_lex.h
src/lj_lib.c
src/lj_lib.h
src/lj_load.c
src/lj_mcode.c
src/lj_mcode.h
src/lj_meta.c
src/lj_meta.h
src/lj_obj.c
src/lj_obj.h
src/lj_opt_dce.c
src/lj_opt_fold.c
src/lj_opt_loop.c
src/lj_opt_mem.c
src/lj_opt_narrow.c
src/lj_opt_sink.c
src/lj_opt_split.c
src/lj_parse.c
src/lj_parse.h
src/lj_prng.c
src/lj_prng.h
src/lj_profile.c
src/lj_profile.h
src/lj_record.c
src/lj_record.h
src/lj_serialize.c
src/lj_serialize.h
src/lj_snap.c
src/lj_snap.h
src/lj_state.c
src/lj_state.h
src/lj_str.c
src/lj_str.h
src/lj_strfmt.c
src/lj_strfmt.h
src/lj_strfmt_num.c
src/lj_strscan.c
src/lj_strscan.h
src/lj_tab.c
src/lj_tab.h
src/lj_target.h
src/lj_target_arm.h
src/lj_target_arm64.h
src/lj_target_mips.h
src/lj_target_ppc.h
src/lj_target_x86.h
src/lj_trace.c
src/lj_trace.h
src/lj_traceerr.h
src/lj_udata.c
src/lj_udata.h
src/lj_vm.h
src/lj_vmevent.c
src/lj_vmevent.h
src/lj_vmmath.c
src/lj_xi.c
src/lj_xi.h
src/lj_xi_lower.c
src/lj_xi_ser.c
src/ljamalg.c
src/lua.h
src/lua.hpp
src/luaconf.h
src/luajit.c
src/luajit_rolling.h
src/lualib.h
src/msvcbuild.bat
src/nxbuild.bat
src/ps4build.bat
src/ps5build.bat
src/psvitabuild.bat
src/vm_arm.dasc
src/vm_arm64.dasc
src/vm_mips.dasc
src/vm_mips64.dasc
src/vm_ppc.dasc
src/vm_x64.dasc
src/vm_x86.dasc
src/xb1build.bat
src/xedkbuild.bat
EOF
MISSING_SRC=0
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  if [ ! -f "$ROOT/$rel" ]; then echo "  missing source file: $rel"; MISSING_SRC=1; fi
done < "$TMP/source_files.txt"
if [ "$MISSING_SRC" = 0 ]; then
  SRC_AGG="$( { cd "$ROOT"; while IFS= read -r rel; do [ -n "$rel" ] || continue; printf '%s\0' "$rel"; cat "$rel"; done < "$TMP/source_files.txt"; } | sha256sum | awk '{print $1}' )"
  # Stage C source-freeze digest is scoped to the Stage C candidate branch (base
# b7f064a); later slices (preload fixes, XI M3, etc.) legitimately change C files.
if [ "$SRC_AGG" = 391cd9d5eae49cc13ace3db46e78c107541d5a599cf2812aa05285685e0f930e ]; then
    pass "all non-Makefile src/dynasm files match Stage A base aggregate digest"
  else
    fail "src/dynasm aggregate changed vs Stage A base: $SRC_AGG"
  fi
else
  fail "source file set missing files vs Stage A base"
fi
MF_SHA="$(sha256sum "$ROOT/src/Makefile" | awk '{print $1}')"
if [ "$MF_SHA" = 70fd54a9d8e1d4942271465f8551dafa990acbec4e293c70c5b76fe0112f942e ]; then
  pass "src/Makefile matches expected Stage A+C policy-only candidate hash"
else
  fail "src/Makefile hash unexpected: $MF_SHA"
fi
if [ -e "$ROOT/.git" ] && command -v git >/dev/null 2>&1 && git -C "$ROOT" cat-file -e b7f064a^{commit} 2>/dev/null; then
  CHANGED="$(git -C "$ROOT" diff --name-only b7f064a -- src dynasm | tr '\n' ' ')"
  NUMSTAT="$(git -C "$ROOT" diff --numstat b7f064a -- src dynasm | tr '\t' ' ')"
  if [ "$CHANGED" = "src/Makefile " ] && [ "$NUMSTAT" = "8 0 src/Makefile" ]; then
    pass "git diff base..HEAD for src/dynasm is only 8 added policy lines in src/Makefile"
  else
    fail "unexpected src/dynasm diff vs base: changed='$CHANGED' numstat='$NUMSTAT'"
  fi
else
  pass "git metadata unavailable; embedded digests enforce Stage A codegen freeze"
fi

if ! grep -RInE 'LUAJIT_ARCH_(RISCV64|RV64)|vm_rv64\.dasc|dasm_rv64' "$ROOT/src" "$ROOT/dynasm" >/dev/null 2>&1 && \
   [ ! -e "$ROOT/src/vm_rv64.dasc" ] && [ ! -e "$ROOT/dynasm/dasm_rv64.lua" ]; then
  pass "no LUAJIT_ARCH_RISCV64/RV64 target ID or fake RV64 backend/DynASM files"
else
  fail "unexpected RV64 target ID/backend/DynASM placeholder"
fi
if ! grep -RInE --include='*.c' --include='*.h' --include='*.dasc' --include='*.lua' \
     'x64-v3|arm64-crypto|rv64-rva23|x64_v3|arm64_crypto|rv64_rva23|RISCV64|RV64' \
     "$ROOT/src" "$ROOT/dynasm" >/dev/null 2>&1; then
  pass "no baseline jit.arch/backend identifiers in C/H/DynASM/VM/JIT sources"
else
  fail "baseline capability identifiers leaked into C/H/DynASM/VM/JIT sources"
fi

LEGACY_MISSING=""
for f in src/vm_x86.dasc src/vm_arm.dasc src/vm_ppc.dasc src/vm_mips.dasc src/vm_mips64.dasc \
         src/vm_x64.dasc src/vm_arm64.dasc src/lj_target_arm.h src/lj_target_ppc.h \
         src/lj_target_mips.h dynasm/dasm_x86.lua dynasm/dasm_arm.lua dynasm/dasm_ppc.lua \
         dynasm/dasm_mips.lua dynasm/dasm_mips64.lua src/jit/dis_arm.lua src/jit/dis_ppc.lua \
         src/jit/dis_mips.lua src/jit/dis_mips64.lua; do
  [ -f "$ROOT/$f" ] || LEGACY_MISSING="$LEGACY_MISSING $f"
done
if [ -z "$LEGACY_MISSING" ]; then
  pass "no Stage B deletion: legacy backend/DynASM/disassembler files still present"
else
  fail "Stage B files missing:$LEGACY_MISSING"
fi

# Makefile Stage A/C policy rejection and override checks in isolated copy.
mkdir -p "$TMP/negcopy"
cp -R "$ROOT/src" "$ROOT/dynasm" "$ROOT/Makefile" "$TMP/negcopy/"
NEG="$TMP/negcopy/src"
neg_obsolete() { # label ccflags
  local label="$1" ccflags="$2" log="$TMP/neg-$1.log" rc
  env -u LUAJIT_ALLOW_OBSOLETE_TARGET make -C "$NEG" -n "TARGET_CC=gcc $ccflags" clean >"$log" 2>&1
  rc=$?
  if [ "$rc" -ne 0 ] && grep -q 'experimental v3 platform baseline policy' "$log" && \
     ! grep -Eq 'dynasm\.lua|buildvm|vm_rv64|gcc .*-c ' "$log"; then
    pass "default make rejects obsolete $label with policy diagnostic and no build"
  else
    fail "default make did not reject obsolete $label cleanly (rc=$rc)"
  fi
}
neg_obsolete x86 '-DLUAJIT_TARGET=LUAJIT_ARCH_X86'
neg_obsolete arm '-DLUAJIT_TARGET=LUAJIT_ARCH_ARM -D__ARM_ARCH=7 -D__ARM_EABI__=1 -D__ARM_PCS_VFP=1'
neg_obsolete ppc '-U_LP64 -DLUAJIT_TARGET=LUAJIT_ARCH_PPC -DLJ_ARCH_ENDIAN=LUAJIT_BE'
neg_obsolete mips '-DLUAJIT_TARGET=LUAJIT_ARCH_MIPS -D_MIPS_SIM=1 -D_MIPS_SIM_ABI32=1'
neg_obsolete mips64 '-DLUAJIT_TARGET=LUAJIT_ARCH_MIPS64 -D_MIPS_SIM=3 -D_MIPS_SIM_ABI64=3'
neg_obsolete legacy-x64 '-DLUAJIT_TARGET=LUAJIT_ARCH_X64 -DLUAJIT_DISABLE_GC64'

OVRLOG="$TMP/override-x86.log"
make -C "$NEG" -n "TARGET_CC=gcc -DLUAJIT_TARGET=LUAJIT_ARCH_X86" LUAJIT_ALLOW_OBSOLETE_TARGET=1 clean >"$OVRLOG" 2>&1
if [ $? -eq 0 ] && grep -q 'compatibility override' "$OVRLOG"; then
  pass "LUAJIT_ALLOW_OBSOLETE_TARGET=1 allows obsolete with warning"
else
  fail "obsolete override path missing warning/success"
fi
if env -u LUAJIT_ALLOW_OBSOLETE_TARGET make -C "$NEG" -n "TARGET_CC=gcc" clean >"$TMP/neg-x64.log" 2>&1; then
  pass "default x64 target accepted by policy guard"
else
  fail "default x64 target unexpectedly rejected"
fi

for spec in "rv64:rv64" "rv64-rva23:rv64-rva23"; do
  lab="${spec%%:*}"; val="${spec#*:}"
  log="$TMP/neg-$lab.log"
  make -C "$NEG" -n TARGET_LJARCH="$val" TARGET_CC=gcc clean >"$log" 2>&1; rc=$?
  if [ "$rc" -ne 0 ] && grep -q 'rv64-rva23 capability' "$log" && grep -q 'not implemented' "$log" && \
     ! grep -Eq 'dynasm\.lua|buildvm|vm_rv64' "$log"; then
    pass "explicit TARGET_LJARCH=$val rejected honestly as unimplemented without build"
  else
    fail "explicit TARGET_LJARCH=$val not rejected honestly (rc=$rc)"
  fi
done
log="$TMP/neg-rv64-override.log"
make -C "$NEG" -n TARGET_LJARCH=rv64 TARGET_CC=gcc LUAJIT_ALLOW_OBSOLETE_TARGET=1 clean >"$log" 2>&1; rc=$?
if [ "$rc" -ne 0 ] && grep -q 'rv64-rva23 capability' "$log"; then
  pass "obsolete override does not bypass RV64 unimplemented rejection"
else
  fail "obsolete override bypassed/misreported RV64 rejection (rc=$rc)"
fi
for mac in LUAJIT_ARCH_RISCV64 LUAJIT_ARCH_RV64; do
  log="$TMP/neg-$mac.log"
  make -C "$NEG" -n "TARGET_CC=gcc -DLUAJIT_TARGET=$mac" clean >"$log" 2>&1; rc=$?
  if [ "$rc" -ne 0 ] && grep -Eq 'No target architecture defined|Unsupported target architecture' "$log" && \
     ! grep -Eq 'dynasm\.lua|buildvm|vm_rv64' "$log"; then
    pass "$mac preprocessing fails honestly without fake backend/build"
  else
    fail "$mac preprocessing did not fail honestly (rc=$rc)"
  fi
done

# ---------------------------------------------------------------------------
section "5. Stage A preservation (build / crossbuild / matrix / docs)"
# ---------------------------------------------------------------------------
CB_TEST_LOG="$TMP/candidate_policy.log"
env -u LUAJIT_ALLOW_OBSOLETE_TARGET timeout 300 bash "$CANDIDATE_TEST" >"$CB_TEST_LOG" 2>&1; RC=$?
CPASS="$(grep -c '^PASS ' "$CB_TEST_LOG" 2>/dev/null || true)"
CFAIL="$(grep -c '^FAIL ' "$CB_TEST_LOG" 2>/dev/null || true)"
if [ "$RC" -eq 0 ] && grep -q '^platform policy tests: pass=70 fail=0$' "$CB_TEST_LOG" && \
   grep -q '^PLATFORM POLICY TESTS PASSED$' "$CB_TEST_LOG" && [ "$CPASS" = 70 ] && [ "$CFAIL" = 0 ]; then
  pass "candidate test_platform_policy.sh: 70/70 PASS"
else
  fail "candidate test_platform_policy.sh mismatch (rc=$RC pass=$CPASS fail=$CFAIL)"
fi

# Clean x64 build in isolated copy (no worktree mutation).
mkdir -p "$TMP/buildcopy"
cp -R "$ROOT/src" "$ROOT/dynasm" "$ROOT/Makefile" "$TMP/buildcopy/"
printf '%s\n' "$SOURCE_RELVER" > "$TMP/buildcopy/.relver"
make -C "$TMP/buildcopy/src" clean >/dev/null 2>&1 || true
BUILD_LOG="$TMP/clean_build.log"
timeout 600 make -C "$TMP/buildcopy" -j"$JOBS" >"$BUILD_LOG" 2>&1; RC=$?
BIN="$TMP/buildcopy/src/luajit"
if [ "$RC" -eq 0 ] && [ -x "$BIN" ]; then
  pass "isolated clean default x64 build succeeds"
else
  fail "isolated clean default x64 build failed (rc=$RC)"
fi
if [ "$RC" -eq 0 ] && ! grep -qiE 'warning:|error:' "$BUILD_LOG" && \
   ! grep -qE 'ROLLING|\$Format|Cannot determine rolling' "$BUILD_LOG"; then
  pass "clean x64 build log has 0 warnings/errors and no ROLLING/version warning"
else
  fail "clean x64 build log has warnings/errors or version warning"
fi
if [ -x "$BIN" ]; then
  VER_OUT="$(timeout 10 "$BIN" -v 2>&1 || true)"
  if printf '%s\n' "$VER_OUT" | grep -Fq "LuaJIT 2.1.$SOURCE_RELVER" && ! printf '%s\n' "$VER_OUT" | grep -q ROLLING; then
    pass "built binary version is LuaJIT 2.1.$SOURCE_RELVER (not ROLLING)"
  else
    fail "built binary version mismatch: $VER_OUT"
  fi
  cat > "$TMP/runtime_check.lua" <<'EOF'
local util = require("jit.util")
local st = assert(util.vmstats())
assert(jit.arch == "x64", "jit.arch=" .. tostring(jit.arch))
assert(type(jit.version) == "string" and jit.version:match("^LuaJIT 2%.1%."), "version=" .. tostring(jit.version))
assert(st.build and st.build.gc64 == true, "gc64 flag")
assert(st.build and st.build.ffi == true, "ffi flag")
local f = assert(loadstring("return function(x) return x+1 end"))()
local d = assert(string.dump(f))
local g = assert(loadstring(d))
assert(g(41) == 42, "dump roundtrip")
print("runtime_ok arch=" .. jit.arch .. " version=" .. jit.version)
EOF
  RT_OUT="$(cd "$TMP/buildcopy" && env LUA_PATH= LUA_INIT= timeout 10 "$BIN" "$TMP/runtime_check.lua" 2>&1)"; RC=$?
  if [ "$RC" -eq 0 ] && printf '%s\n' "$RT_OUT" | grep -q "runtime_ok arch=x64 version=LuaJIT 2.1.$SOURCE_RELVER" && \
     ! printf '%s\n' "$RT_OUT" | grep -Eq 'x64-v3|arm64-crypto|rv64-rva23|RISCV64'; then
    pass "runtime reports legacy jit.arch=x64/2.1 epoch with dump roundtrip, no baseline support"
  else
    fail "runtime non-claim/version check failed (rc=$RC): $RT_OUT"
  fi
  if ! grep -aEq 'x64-v3|arm64-crypto|rv64-rva23|rv64_rva23|RISCV64' "$BIN"; then
    pass "built binary contains no baseline capability identifiers"
  else
    fail "built binary contains baseline capability identifiers"
  fi
  echo "INFO clean_build_binary_sha256=$(sha256sum "$BIN" | awk '{print $1}')"
else
  fail "built binary missing for runtime checks"
fi

# Default crossbuild accounting (x64 + arm64 only).
CB_LOG="$TMP/crossbuild_default.log"
timeout 900 env -u LUAJIT_ALLOW_OBSOLETE_TARGET -u V3_CROSS_TARGETS -u V3_CROSS_MODE \
  -u CROSS -u V3_CROSS_PREFIX_ARM64 V3_JOBS="$JOBS" SOURCE_DATE_EPOCH="$SOURCE_RELVER" \
  bash "$CROSSBUILD" >"$CB_LOG" 2>&1; RC=$?
if [ "$RC" -eq 0 ] && grep -q '^CROSSBUILD CHECKS PASSED$' "$CB_LOG" && \
   grep -q '^crossbuild: targets=x64 arm64$' "$CB_LOG" && \
   grep -q '^PASS full native build x64$' "$CB_LOG" && \
   grep -q '^PASS run x64 smoke (native)$' "$CB_LOG" && \
   grep -q '^PASS static dasc/dynasm arm64' "$CB_LOG" && \
   grep -q '^PASS static VM generation arm64' "$CB_LOG" && \
   ! grep -Eq '^EXPECTED-(REMOVED|UNIMPLEMENTED)' "$CB_LOG"; then
  pass "default crossbuild targets x64+arm64 with expected PASS/static accounting"
else
  fail "default crossbuild output/rc mismatch (rc=$RC)"
fi
if grep -q '^SKIP full cross build arm64' "$CB_LOG"; then
  if grep -qx 'crossbuild: pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0' "$CB_LOG"; then
    pass "default crossbuild summary pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0"
  else
    fail "default crossbuild summary mismatch (expected pass=4 skip=1)"
  fi
else
  if grep -q '^crossbuild: pass=.* skip=0 fail=0 expected_removed=0 expected_unimplemented=0$' "$CB_LOG"; then
    pass "default crossbuild summary fail=0 expected_removed=0 expected_unimplemented=0 (cross toolchain present)"
  else
    fail "default crossbuild summary mismatch (toolchain-present branch)"
  fi
fi

# Explicit x86 mips rv64 must be policy-only, never invoking make/dasc/buildvm.
rm -f "$PB"/hookbin/hook-*
CB_POLICY_LOG="$TMP/crossbuild_policy.log"
timeout 60 env -u LUAJIT_ALLOW_OBSOLETE_TARGET V3_CROSS_TARGETS='x86 mips rv64' \
  SOURCE_DATE_EPOCH="$SOURCE_RELVER" PATH="$PB/hookbin:/usr/bin:/bin" \
  bash "$CROSSBUILD" >"$CB_POLICY_LOG" 2>&1; RC=$?
if [ "$RC" -eq 0 ] && \
   grep -q '^EXPECTED-REMOVED obsolete target x86' "$CB_POLICY_LOG" && \
   grep -q '^EXPECTED-REMOVED obsolete target mips' "$CB_POLICY_LOG" && \
   grep -q '^EXPECTED-UNIMPLEMENTED policy-only target rv64' "$CB_POLICY_LOG" && \
   grep -qx 'crossbuild: pass=0 skip=0 fail=0 expected_removed=2 expected_unimplemented=1' "$CB_POLICY_LOG" && \
   ! grep -Eq '^(PASS|SKIP) ' "$CB_POLICY_LOG" && \
   [ -z "$(find "$PB/hookbin" \( -name 'hook-make' -o -name 'hook-dasc' -o -name 'hook-buildvm' \) -print -quit 2>/dev/null)" ]; then
  pass "explicit x86 mips rv64 => expected_removed=2 expected_unimplemented=1, no build/PASS/SKIP"
else
  fail "explicit x86 mips rv64 accounting failed (rc=$RC)"
fi

CB_RV_LOG="$TMP/crossbuild_rv64.log"
timeout 60 env -u LUAJIT_ALLOW_OBSOLETE_TARGET V3_CROSS_TARGETS='rv64' \
  SOURCE_DATE_EPOCH="$SOURCE_RELVER" PATH="$PB/hookbin:/usr/bin:/bin" \
  bash "$CROSSBUILD" >"$CB_RV_LOG" 2>&1; RC=$?
if [ "$RC" -eq 0 ] && grep -q '^EXPECTED-UNIMPLEMENTED policy-only target rv64' "$CB_RV_LOG" && \
   grep -qx 'crossbuild: pass=0 skip=0 fail=0 expected_removed=0 expected_unimplemented=1' "$CB_RV_LOG" && \
   ! grep -Eq '^(PASS|SKIP) ' "$CB_RV_LOG" && \
   [ -z "$(find "$PB/hookbin" \( -name 'hook-make' -o -name 'hook-dasc' -o -name 'hook-buildvm' \) -print -quit 2>/dev/null)" ]; then
  pass "explicit rv64 => expected_unimplemented=1, no build/PASS/SKIP"
else
  fail "explicit rv64 accounting failed (rc=$RC)"
fi

# Native x64 matrix (default/noffi/gc64).
MAT_LOG="$TMP/matrix.log"
timeout 900 env -u V3_TESTS_DIR LUAJIT_ARENA=/nonexistent/luajit-arena \
  V3_JOBS="$JOBS" SOURCE_DATE_EPOCH="$SOURCE_RELVER" \
  bash "$MATRIX" >"$MAT_LOG" 2>&1; RC=$?
if [ "$RC" -eq 0 ] && grep -qx 'matrix: pass=60 skip=3 fail=0' "$MAT_LOG" && \
   grep -q '^MATRIX CHECKS PASSED$' "$MAT_LOG" && \
   [ "$(grep -c '^FAIL ' "$MAT_LOG" 2>/dev/null || true)" -eq 0 ] && \
   grep -q '^PASS build default ' "$MAT_LOG" && grep -q '^PASS build noffi ' "$MAT_LOG" && \
   grep -q '^PASS build gc64 ' "$MAT_LOG" && \
   grep -q '^PASS runtime flags default ' "$MAT_LOG" && \
   grep -q '^PASS runtime flags noffi ' "$MAT_LOG" && \
   grep -q '^PASS runtime flags gc64 ' "$MAT_LOG"; then
  pass "matrix.sh default/noffi/gc64: pass=60 skip=3 fail=0"
else
  fail "matrix.sh accounting/runtime mismatch (rc=$RC)"
fi

# Documentation consistency checker.
DOC_LOG="$TMP/doc_check.log"
timeout 120 bash "$DOC_CHECK" >"$DOC_LOG" 2>&1; RC=$?
if [ "$RC" -eq 0 ] && grep -qx 'doc_check: failures=0' "$DOC_LOG" && \
   grep -q '^DOC CHECK PASSED$' "$DOC_LOG" && ! grep -q '^FAIL ' "$DOC_LOG"; then
  pass "doc_check.sh: 0 failures"
else
  fail "doc_check.sh failed (rc=$RC)"
fi

# ---------------------------------------------------------------------------
section "6. workflow / docs consistency vs actual files"
# ---------------------------------------------------------------------------
WF_JOBS="$(awk 'BEGIN{j=0} /^jobs:/{j=1;next} j && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ {line=$0; sub(/^  /,"",line); sub(/:[[:space:]]*$/,"",line); print line}' "$WORKFLOW" | sort | tr '\n' ' ')"
if [ "$WF_JOBS" = "arena-bench build-matrix cross-arch platform-policy sanitizer x86_64-gate " ]; then
  pass "workflow has exactly 6 jobs including platform-policy"
else
  fail "workflow jobs mismatch: '$WF_JOBS'"
fi
awk '/^  platform-policy:/{f=1} f && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ && !/^  platform-policy:/{exit} f{print}' "$WORKFLOW" > "$TMP/wf_policy.txt"
if grep -q 'bash v3/scripts/test_platform_policy.sh' "$TMP/wf_policy.txt" && \
   grep -q 'Stage A/C' "$TMP/wf_policy.txt"; then
  pass "platform-policy job runs test_platform_policy.sh with Stage A/C label"
else
  fail "platform-policy job content/label mismatch"
fi
awk '/^  cross-arch:/{f=1} f && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ && !/^  cross-arch:/{exit} f{print}' "$WORKFLOW" > "$TMP/wf_cross.txt"
WF_TARGETS="$(grep -E '^[[:space:]]*- target:' "$TMP/wf_cross.txt" | awk '{print $3}' | sort | tr '\n' ' ')"
if [ "$WF_TARGETS" = "arm64 x64 " ] && \
   ! grep -Eq 'target: *(x86|arm|ppc|mips|mips64|rv64)([[:space:]]|$)' "$TMP/wf_cross.txt" && \
   grep -q 'gcc-aarch64-linux-gnu' "$TMP/wf_cross.txt" && grep -q 'qemu-user-static' "$TMP/wf_cross.txt" && \
   ! grep -Eq 'gcc-multilib|gcc-arm-linux|gcc-powerpc|gcc-mips' "$TMP/wf_cross.txt"; then
  pass "cross-arch matrix is x64+arm64 only with matching toolchains, no obsolete targets"
else
  fail "cross-arch matrix mismatch: targets='$WF_TARGETS'"
fi
if ! grep -q 'rv64' "$WORKFLOW"; then
  pass "workflow contains no fake rv64 build/job"
else
  fail "workflow mentions rv64 (possible fake job)"
fi
if grep -q 'platform_policy.sh' "$WORKFLOW" && grep -q 'test_platform_policy.sh' "$WORKFLOW"; then
  pass "workflow shell syntax checks include policy scripts"
else
  fail "workflow shell syntax checks missing policy scripts"
fi

for f in v3/docs/PLATFORM_BASELINE.md v3/docs/CI_GATE.md v3/scripts/README.md; do
  if grep -q 'Stage C' "$ROOT/$f" && grep -q '70' "$ROOT/$f" && \
     grep -q 'implemented=0' "$ROOT/$f" && grep -q 'planned/unimplemented' "$ROOT/$f"; then
    pass "candidate doc $f documents Stage C / 70 checks / implemented=0 non-claims"
  else
    fail "candidate doc $f missing Stage C/70/implemented=0 consistency"
  fi
done
if grep -q 'not #1092 consensus' "$ROOT/v3/docs/PLATFORM_BASELINE.md" && \
   grep -q 'not #1092 consensus' "$ROOT/v3/docs/CI_GATE.md" && \
   ! grep -Eq 'x64-v3.*implemented=1|arm64-crypto.*implemented=1|rv64-rva23.*implemented=1' \
     "$ROOT/v3/docs/PLATFORM_BASELINE.md" "$ROOT/v3/docs/CI_GATE.md" "$ROOT/v3/scripts/README.md"; then
  pass "candidate docs state not #1092 consensus and no baseline implemented=1 claim"
else
  fail "candidate docs consensus/implemented non-claim mismatch"
fi

# Stale current-state Stage A / 36-only doc claims that contradict Stage C.
README_SECTION="$(awk '/^### 平台基线政策 Stage A/{f=1} f && /^### / && !/^### 平台基线政策 Stage A/{exit} f{print}' "$ROOT/README.md")"
if printf '%s\n' "$README_SECTION" | grep -Eq '36/36|36 PASS|36 checks'; then
  fail "README.md current platform section still reports Stage A 36-check count"
else
  pass "README.md current platform section has no stale 36-only policy test count"
fi
if grep -q 'Stage C' "$ROOT/README.md" && grep -qE '70|pass=70' "$ROOT/README.md"; then
  pass "README.md current tree synced with Stage C/70"
else
  fail "README.md not synced with Stage C capability placeholders/70 checks"
fi
if grep -Eq 'Current Stage A default:.*policy tests 36/36' "$ROOT/v3/README.md"; then
  fail "v3/README.md feature matrix still says Current Stage A ... policy tests 36/36"
else
  pass "v3/README.md has no stale current 36/36 policy count"
fi
if grep -q 'Stage C' "$ROOT/v3/README.md" && grep -qE '70|pass=70' "$ROOT/v3/README.md"; then
  pass "v3/README.md current tree synced with Stage C/70"
else
  fail "v3/README.md not synced with Stage C capability placeholders/70 checks"
fi
if grep -Eq '当前 Stage A 实测.*36' "$ROOT/v3/docs/V3_DESIGN.md"; then
  fail "v3/docs/V3_DESIGN.md still says current Stage A policy tests 36 PASS"
else
  pass "v3/docs/V3_DESIGN.md has no stale current 36-only policy count"
fi
if grep -q 'Stage C' "$ROOT/v3/docs/V3_DESIGN.md" && grep -qE '70|pass=70' "$ROOT/v3/docs/V3_DESIGN.md"; then
  pass "v3/docs/V3_DESIGN.md synced with Stage C/70"
else
  fail "v3/docs/V3_DESIGN.md not synced with Stage C capability placeholders/70 checks"
fi
if grep -qE 'Stage C|70 checks|pass=70' "$ROOT/v3/docs/V3_STATUS.md"; then
  pass "v3/docs/V3_STATUS.md mentions Stage C/70 current status"
else
  fail "v3/docs/V3_STATUS.md lacks Stage C/70 status (stale Stage A-only status)"
fi

# ---------------------------------------------------------------------------
section "7. read-only guarantee and summary"
# ---------------------------------------------------------------------------
ROOT_HASH_AFTER="$(root_hash)"
if [ "$ROOT_HASH_BEFORE" = "$ROOT_HASH_AFTER" ]; then
  pass "worktree unchanged by verification harness (root hash stable)"
else
  fail "worktree mutated during verification: $ROOT_HASH_BEFORE -> $ROOT_HASH_AFTER"
fi

echo
echo "verify_platform_c: pass=$PASS fail=$FAIL"
if [ "$FAIL" -eq 0 ]; then
  echo "PLATFORM C VERIFICATION PASSED"
  exit 0
fi
echo "PLATFORM C VERIFICATION FAILED"
exit 1

