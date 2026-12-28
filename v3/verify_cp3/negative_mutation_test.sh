#!/usr/bin/env bash
# Static self-tests proving CP3 driver fail-closed behavior on injected defects.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/cp3_neg_mut.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
CHECKS=0
FAILS=0
ok() { CHECKS=$((CHECKS+1)); echo "PASS $1"; }
bad() { CHECKS=$((CHECKS+1)); FAILS=$((FAILS+1)); echo "FAIL $1"; }

# Baseline pass.
bash "$SCRIPT_DIR/driver.sh" --manifest-only >/dev/null 2>&1 &&
  ok "baseline manifest" || bad "baseline manifest"
bash "$SCRIPT_DIR/driver.sh" --required-only >/dev/null 2>&1 &&
  ok "baseline required files" || bad "baseline required files"
bash "$SCRIPT_DIR/checkhook_source_check.sh" >/dev/null 2>&1 &&
  ok "baseline checkhook source" || bad "baseline checkhook source"

# Bad manifest hash must fail.
awk '/^[0-9a-f][0-9a-f]/ { if (!first) { c=substr($0,1,1); nc=(c=="a"?"b":"a"); $0=nc substr($0,2); first=1 } } {print}' \
  "$SCRIPT_DIR/candidate_manifest.sha256" > "$TMP/badhash.sha256"
if CP3_MANIFEST="$TMP/badhash.sha256" bash "$SCRIPT_DIR/driver.sh" --manifest-only >"$TMP/badhash.out" 2>&1; then
  bad "bad manifest hash not detected"
else
  grep -Fq 'manifest hash mismatch' "$TMP/badhash.out" && ok "bad manifest hash detected" ||
    bad "bad manifest hash wrong failure"
fi

# Missing manifest must fail.
if CP3_MANIFEST="$TMP/missing.sha256" bash "$SCRIPT_DIR/driver.sh" --manifest-only >"$TMP/miss.out" 2>&1; then
  bad "missing manifest not detected"
else
  grep -Fq 'missing manifest' "$TMP/miss.out" && ok "missing manifest detected" ||
    bad "missing manifest wrong failure"
fi

# Empty manifest must fail.
: > "$TMP/empty.sha256"
if CP3_MANIFEST="$TMP/empty.sha256" bash "$SCRIPT_DIR/driver.sh" --manifest-only >"$TMP/empty.out" 2>&1; then
  bad "empty manifest not detected"
else
  grep -Fq 'empty manifest' "$TMP/empty.out" && ok "empty manifest detected" ||
    bad "empty manifest wrong failure"
fi

# Malformed manifest must fail.
printf 'not-a-hash src/lj_xi.h\n' > "$TMP/malformed.sha256"
if CP3_MANIFEST="$TMP/malformed.sha256" bash "$SCRIPT_DIR/driver.sh" --manifest-only >"$TMP/malformed.out" 2>&1; then
  bad "malformed manifest not detected"
else
  grep -Fq 'malformed manifest entry' "$TMP/malformed.out" && ok "malformed manifest detected" ||
    bad "malformed manifest wrong failure"
fi

# plan-c2 must fail closed on missing manifest before planning/executing C2.
if CP3_MANIFEST="$TMP/missing.sha256" C2_RELVER=1798475003    bash "$SCRIPT_DIR/driver.sh" --plan-c2 >"$TMP/planmiss.out" 2>&1; then
  bad "plan-c2 missing manifest not detected"
else
  if grep -Fq 'missing manifest' "$TMP/planmiss.out" &&
     ! grep -Fq 'CMD bash v3/verify_c2/' "$TMP/planmiss.out"; then
    ok "plan-c2 missing manifest fails closed"
  else
    bad "plan-c2 missing manifest wrong fail-closed behavior"
  fi
fi

# Missing required audit/script must fail in temp root copies.
mkdir -p "$TMP/root_audit/v3" "$TMP/root_script/v3"
cp -R "$ROOT/v3/verify_c2" "$TMP/root_audit/v3/" 2>/dev/null || true
cp -R "$ROOT/v3/verify_cp3" "$TMP/root_audit/v3/" 2>/dev/null || true
cp -R "$ROOT/v3/verify_postm9_fix" "$TMP/root_audit/v3/" 2>/dev/null || true
mkdir -p "$TMP/root_audit/src" "$TMP/root_audit/v3/docs"
for f in lj_xi.h lj_xi.c lj_xi_lower.c lj_xi_ser.c lj_xi_jit.c lj_record.c lj_record.h lj_trace.c lj_jit.h Makefile.dep; do
  printf 'x\n' > "$TMP/root_audit/src/$f"
done
printf 'x\n' > "$TMP/root_audit/v3/docs/C2_VERIFICATION.md"
cp -R "$TMP/root_audit/." "$TMP/root_script/"
rm -f "$TMP/root_audit/v3/verify_postm9_fix/source_docs_audit.sh"
if CP3_ROOT="$TMP/root_audit" bash "$SCRIPT_DIR/driver.sh" --required-only >"$TMP/auditmiss.out" 2>&1; then
  bad "missing audit not detected"
else
  grep -Fq 'missing required audit/script: v3/verify_postm9_fix/source_docs_audit.sh' "$TMP/auditmiss.out" &&
    ok "missing audit detected" || bad "missing audit wrong failure"
fi
rm -f "$TMP/root_script/v3/verify_c2/remote_fuzz.sh"
if CP3_ROOT="$TMP/root_script" bash "$SCRIPT_DIR/driver.sh" --required-only >"$TMP/scriptmiss.out" 2>&1; then
  bad "missing script not detected"
else
  grep -Fq 'missing required audit/script: v3/verify_c2/remote_fuzz.sh' "$TMP/scriptmiss.out" &&
    ok "missing script detected" || bad "missing script wrong failure"
fi

# Injected checkhook guard omission in temp copy must be detected.
mkdir -p "$TMP/ch/src"
cp "$ROOT/src/lj_record.c" "$TMP/ch/src/lj_record.c"
grep -v 'lj_record_emit_checkhook_guard(J);' "$ROOT/src/lj_xi_jit.c" > "$TMP/ch/src/lj_xi_jit.c"
if CP3_SRC_ROOT="$TMP/ch" bash "$SCRIPT_DIR/checkhook_source_check.sh" >"$TMP/ch.out" 2>&1; then
  bad "checkhook guard omission not detected"
else
  grep -Fq 'missing XI loop guard call' "$TMP/ch.out" &&
    ok "checkhook guard omission detected" || bad "checkhook guard omission wrong failure"
fi

echo "CP3_NEG_MUTATION checks=$CHECKS failures=$FAILS"
[ "$FAILS" -eq 0 ]
