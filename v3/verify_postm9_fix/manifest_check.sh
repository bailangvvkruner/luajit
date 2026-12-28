#!/usr/bin/env bash
# Verifier-owned fail-closed post-M9 fix candidate manifest parser.
# Usage:
#   bash v3/verify_postm9_fix/manifest_check.sh            # frozen mode (default)
#   bash v3/verify_postm9_fix/manifest_check.sh --pending  # validate prep pending state
# Frozen mode rejects pending placeholders, missing/extra/malformed/duplicate/
# forbidden/mismatched entries and missing files; all 26 entries are required.
# Pending mode succeeds only when every non-comment line is exactly one
# placeholder for every required path (all 26 entries) and no frozen hash/mixed
# line exists. Comment lines are never treated as pending. Verifier-owned diff
# and immutable historical M9 pins are checked in both modes.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
MODE="frozen"
case "${1:-}" in
  '') ;;
  --pending) MODE="pending" ;;
  *) echo "FAIL invalid manifest_check mode: $1" >&2; exit 2 ;;
esac
MANIFEST="$ROOT/v3/verify_postm9_fix/frozen_candidate.sha256"
REQUIRED=(
  src/lj_xi.h
  src/lj_xi.c
  src/lj_xi_lower.c
  src/lj_xi_ser.c
  src/lj_xi_jit.c
  src/lj_record.c
  src/lj_record.h
  src/lj_trace.c
  src/lj_jit.h
  src/Makefile.dep
  test/v3/xi_ssa_m3.lua
  test/v3/xi_ssa_m4.lua
  test/v3/xi_ssa_m5.lua
  test/v3/xi_ssa_m6.lua
  test/v3/xi_ssa_m7.lua
  test/v3/xi_ssa_m8.lua
  test/v3/xi_ssa_m9.lua
  test/v3/xi_ssa_postm9_fix.lua
  v3/docs/XI_SSA_M3.md
  v3/docs/XI_SSA_M4.md
  v3/docs/XI_SSA_M5.md
  v3/docs/XI_SSA_M6.md
  v3/docs/XI_SSA_M7.md
  v3/docs/XI_SSA_M8.md
  v3/docs/XI_SSA_M9.md
  v3/docs/XI_SSA_POSTM9_FIX.md
)
# Pinned immutable historical M9 SHA-256 identities. Never edit or relax.
M9_MANIFEST_SHA=8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0
M9_PROOF_SHA=046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962
M9_GATE_SHA=59ce73579e4c90c6e145192e5a470662137d197e59ce8c13b43e0e67561b7a51
M9_EVIDENCE_SHA=070be4716a77e3cfaf90574917d46b023eae55b28cd4114962184f80865f8c33
M9_DOC_SHA=a3a53feca1e3ee90076a697c0b109fdce49b1dd10c3641012f13ea51786a509d
M9_TEST_SHA=5b83d0598eb71c84a2e7fdae74c7edbd2267564616338fcf42e91b0155424027
M9_DIFF_SHA=2749243ad9dec9c093211cae55013693b2d2896a35a335c5a182a65ed6abe208
M8_MANIFEST_SHA=aaaf2f736a5b2e3656dab98dbbaf3ea2c79bf9bf8474d9fd57379740e12e7da2
M8_PROOF_SHA=0142759b20b9bc88885d33280b67cf11b1b9ea1fcacb8ca818f0b2d3e9bd70aa
declare -A ALLOWED=()
declare -A SEEN=()
for rel in "${REQUIRED[@]}"; do ALLOWED["$rel"]=1; done

checks=0; fail=0
ck() { checks=$((checks + 1)); if ! "$@"; then fail=$((fail + 1)); echo "FAIL: $*"; fi; }
ckeq() { checks=$((checks + 1)); if [ "$2" != "$3" ]; then fail=$((fail + 1)); echo "FAIL: $1 got=$2 want=$3"; fi; }
ckhash() {
  checks=$((checks + 1))
  if [ ! -f "$1" ]; then
    fail=$((fail + 1)); echo "FAIL: missing immutable historical file $1"
  else
    local got; got=$(sha256sum "$1" | awk '{print $1}')
    if [ "$got" != "$2" ]; then
      fail=$((fail + 1)); echo "FAIL: immutable historical hash $1 got=$got want=$2"
    fi
  fi
}

ckhash v3/verify_m9/frozen_candidate.sha256 "$M9_MANIFEST_SHA"
ckhash v3/docs/XI_SSA_M9_PROOF.md "$M9_PROOF_SHA"
ckhash v3/verify_m9/gate_values.txt "$M9_GATE_SHA"
ckhash v3/verify_m9/pre_s2_probe_evidence.txt "$M9_EVIDENCE_SHA"
ckhash v3/docs/XI_SSA_M9.md "$M9_DOC_SHA"
ckhash test/v3/xi_ssa_m9.lua "$M9_TEST_SHA"
ckhash test/v3/xi_ssa_m9_diff.lua "$M9_DIFF_SHA"
ckhash v3/verify_m8/frozen_candidate.sha256 "$M8_MANIFEST_SHA"
ckhash v3/docs/XI_SSA_M8_PROOF.md "$M8_PROOF_SHA"

if [ ! -f "$MANIFEST" ]; then
  echo "FAIL missing required post-M9 fix manifest: $MANIFEST"
  echo "FAIL xi_postm9_fix_manifest_check mode=$MODE checks=$((checks + 1)) failures=1"
  exit 1
fi
if [ ! -s "$MANIFEST" ]; then
  fail=$((fail + 1)); echo "FAIL empty post-M9 fix manifest: $MANIFEST"
fi
if [ ! -f "$ROOT/test/v3/xi_ssa_postm9_fix_diff.lua" ]; then
  echo "FAIL missing required verifier-owned test/v3/xi_ssa_postm9_fix_diff.lua"
  fail=$((fail + 1))
fi
if [ -f "$ROOT/v3/verify_postm9_fix/frozen_candidate.sha256" ] &&
   grep -Eq '  test/v3/xi_ssa_postm9_fix_diff\.lua$' "$MANIFEST"; then
  echo "FAIL forbidden verifier-owned diff path present in candidate manifest"
  fail=$((fail + 1))
fi

pending_lines=0; frozen_lines=0
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    '') continue ;;
    '#'*) continue ;;
    ' '*|$'\t'*)
      echo "FAIL malformed post-M9 fix manifest line (leading whitespace): $line"
      fail=$((fail + 1)); continue ;;
  esac
  case "$line" in
    *'<PENDING_FREEZE>'*)
      pending_lines=$((pending_lines + 1))
      if [[ ! "$line" =~ ^'<PENDING_FREEZE>  '([^[:space:]]+)$ ]]; then
        echo "FAIL malformed pending post-M9 fix manifest line: $line"
        fail=$((fail + 1)); continue
      fi
      rel="${BASH_REMATCH[1]}"
      if [ -z "${ALLOWED[$rel]:-}" ]; then
        echo "FAIL unexpected/forbidden post-M9 fix manifest path: $rel"
        fail=$((fail + 1)); continue
      fi
      if [ -n "${SEEN[$rel]:-}" ]; then
        echo "FAIL duplicate post-M9 fix manifest path: $rel"
        fail=$((fail + 1)); continue
      fi
      SEEN["$rel"]=1
      continue ;;
  esac
  frozen_lines=$((frozen_lines + 1))
  if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
    echo "FAIL malformed frozen post-M9 fix manifest line: $line"
    fail=$((fail + 1)); continue
  fi
  hash="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"
  if [ -z "${ALLOWED[$rel]:-}" ]; then
    echo "FAIL unexpected/forbidden post-M9 fix manifest path: $rel"
    fail=$((fail + 1)); continue
  fi
  if [ -n "${SEEN[$rel]:-}" ]; then
    echo "FAIL duplicate post-M9 fix manifest path: $rel"
    fail=$((fail + 1)); continue
  fi
  SEEN["$rel"]=1
  if [ ! -f "$ROOT/$rel" ]; then
    echo "FAIL missing post-M9 fix manifest file: $rel"
    fail=$((fail + 1))
  else
    actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
    ckeq "post-M9 fix manifest hash $rel" "$actual" "$hash"
  fi
done < "$MANIFEST"

if [ "$MODE" = pending ]; then
  ckeq "pending post-M9 fix manifest has no frozen hash lines" "$frozen_lines" "0"
  ckeq "pending post-M9 fix manifest placeholder lines == required count" "$pending_lines" "${#REQUIRED[@]}"
else
  if [ "$pending_lines" -ne 0 ]; then
    echo "FAIL frozen post-M9 fix manifest still has $pending_lines pending placeholder(s)"
    fail=$((fail + 1))
  fi
  ckeq "frozen post-M9 fix manifest hash lines == required count" "$frozen_lines" "${#REQUIRED[@]}"
fi
for rel in "${REQUIRED[@]}"; do
  checks=$((checks + 1))
  if [ -z "${SEEN[$rel]:-}" ]; then
    fail=$((fail + 1)); echo "FAIL: post-M9 fix manifest missing required path $rel"
  fi
done

if [ "$fail" -eq 0 ]; then
  if [ "$MODE" = pending ]; then
    echo "PASS xi_postm9_fix_manifest_check mode=pending checks=$checks failures=0 entries=$pending_lines/${#REQUIRED[@]}"
  else
    echo "PASS xi_postm9_fix_manifest_check mode=frozen checks=$checks failures=0 entries=$frozen_lines/${#REQUIRED[@]}"
  fi
  exit 0
else
  echo "FAIL xi_postm9_fix_manifest_check mode=$MODE checks=$checks failures=$fail"
  exit 1
fi
