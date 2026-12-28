#!/usr/bin/env bash
# Verifier-owned immutable M9 historical identity checker for both git and
# non-git remote workspaces. Fails closed on any M9 manifest identity drift,
# except an explicitly enumerated post-M9-fix supersession path whose current
# actual SHA-256 exactly matches a valid frozen new candidate manifest entry.
# M9 proof/manifest/gate/evidence/test/doc/diff pins are never relaxed.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
M9_MANIFEST=v3/verify_m9/frozen_candidate.sha256
M9_MERGED_COMMIT=d1ffb97d72ff9538197c6b265ab117b26a5a3bc5
M9_CAND_COMMIT=bddb91d5a8564d6f7a1a071219d33ab090d0a456
M9_MANIFEST_SHA=8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0
M9_PROOF_SHA=046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962
M9_GATE_SHA=59ce73579e4c90c6e145192e5a470662137d197e59ce8c13b43e0e67561b7a51
M9_EVIDENCE_SHA=070be4716a77e3cfaf90574917d46b023eae55b28cd4114962184f80865f8c33
M9_TRACE_SHA=dab9eff0d1d9126dc8940997e561e535a2371ddb0fad54d8f1bdb2f4742be372
M9_IRMETA_SHA=9492135b63bdfde8451dd2982ba053c0343dee85fe717d5effdcddc723720218
M9_PRE_S2_SHA=df9f583f66a7eeed0115c846a5c9f441a7c6f0365c2d6a1ad1b078527d09fc7b
M9_PRE_S2_AUDIT_SHA=08ec4348c9059985c46cd26857d1a62c45e3c11e38f693ac9f3f46898112ccc3
M9_DOC_SHA=a3a53feca1e3ee90076a697c0b109fdce49b1dd10c3641012f13ea51786a509d
M9_TEST_SHA=5b83d0598eb71c84a2e7fdae74c7edbd2267564616338fcf42e91b0155424027
M9_DIFF_SHA=2749243ad9dec9c093211cae55013693b2d2896a35a335c5a182a65ed6abe208
M8_MANIFEST_SHA=aaaf2f736a5b2e3656dab98dbbaf3ea2c79bf9bf8474d9fd57379740e12e7da2
M8_PROOF_SHA=0142759b20b9bc88885d33280b67cf11b1b9ea1fcacb8ca818f0b2d3e9bd70aa
NEW_MANIFEST=v3/verify_postm9_fix/frozen_candidate.sha256
# Explicitly enumerated M9 paths that the post-M9 fix candidate may update.
SUPERSEDES=" src/lj_xi_jit.c src/lj_record.c src/Makefile.dep "

checks=0; fail=0
ckhash() {
  checks=$((checks + 1))
  if [ ! -f "$1" ]; then
    fail=$((fail + 1)); echo "FAIL: missing historical file $1"
  else
    local got; got=$(sha256sum "$1" | awk '{print $1}')
    if [ "$got" != "$2" ]; then
      fail=$((fail + 1)); echo "FAIL: historical pin $1 got=$got want=$2"
    fi
  fi
}
ckhash "$M9_MANIFEST" "$M9_MANIFEST_SHA"
ckhash v3/docs/XI_SSA_M9_PROOF.md "$M9_PROOF_SHA"
ckhash v3/verify_m9/gate_values.txt "$M9_GATE_SHA"
ckhash v3/verify_m9/pre_s2_probe_evidence.txt "$M9_EVIDENCE_SHA"
ckhash v3/verify_m9/trace_audit.lua "$M9_TRACE_SHA"
ckhash v3/verify_m9/ir_metadata_audit.lua "$M9_IRMETA_SHA"
ckhash v3/verify_m9/pre_s2_evidence.lua "$M9_PRE_S2_SHA"
ckhash v3/verify_m9/pre_s2_probe_audit.sh "$M9_PRE_S2_AUDIT_SHA"
ckhash v3/docs/XI_SSA_M9.md "$M9_DOC_SHA"
ckhash test/v3/xi_ssa_m9.lua "$M9_TEST_SHA"
ckhash test/v3/xi_ssa_m9_diff.lua "$M9_DIFF_SHA"
ckhash v3/verify_m8/frozen_candidate.sha256 "$M8_MANIFEST_SHA"
ckhash v3/docs/XI_SSA_M8_PROOF.md "$M8_PROOF_SHA"

IS_GIT=0
if [ -e "$ROOT/.git" ] && git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  IS_GIT=1
fi
if [ "$IS_GIT" -eq 1 ]; then
  for ref in "$M9_MERGED_COMMIT" "$M9_CAND_COMMIT"; do
    checks=$((checks + 1))
    if ! git -C "$ROOT" cat-file -e "$ref^{commit}" 2>/dev/null; then
      fail=$((fail + 1)); echo "FAIL: missing historical M9 git commit object $ref"
    fi
  done
fi

# Load exact new candidate manifest hashes only if the frozen manifest is valid.
declare -A NEWHASH=()
NEW_READY=0
if [ -f "$ROOT/$NEW_MANIFEST" ] &&
   bash "$ROOT/v3/verify_postm9_fix/manifest_check.sh" >/dev/null 2>&1; then
  NEW_READY=1
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    if [[ "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      NEWHASH["${BASH_REMATCH[2]}"]="${BASH_REMATCH[1]}"
    fi
  done < "$ROOT/$NEW_MANIFEST"
fi

while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    ''|'#'*) continue ;;
  esac
  checks=$((checks + 1))
  if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
    fail=$((fail + 1)); echo "FAIL: malformed M9 history manifest line: $line"; continue
  fi
  h="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"
  # Historical git blob identity check when git objects are available.
  if [ "$IS_GIT" -eq 1 ] && git -C "$ROOT" cat-file -e "$M9_CAND_COMMIT:$rel" 2>/dev/null; then
    bh=$(git -C "$ROOT" cat-file blob "$M9_CAND_COMMIT:$rel" | sha256sum | awk '{print $1}')
    if [ "$bh" != "$h" ]; then
      fail=$((fail + 1)); echo "FAIL: M9 candidate blob hash drift $rel got=$bh want=$h"
    fi
  fi
  actual=""
  if [ -f "$ROOT/$rel" ]; then
    actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
  fi
  if [ "$actual" = "$h" ]; then
    continue
  fi
  if [ -n "$actual" ] && [ "$NEW_READY" -eq 1 ] &&
     [ -n "${NEWHASH[$rel]:-}" ] && [ "${NEWHASH[$rel]}" = "$actual" ] &&
     case "$SUPERSEDES" in *" $rel "*) true ;; *) false ;; esac; then
    echo "PASS M9 historical path superseded by exact frozen new manifest hash: $rel"
  else
    fail=$((fail + 1))
    echo "FAIL: M9 historical mismatch or unapproved supersession $rel actual=${actual:-missing} want=$h"
  fi
done < "$M9_MANIFEST"

if [ "$fail" -eq 0 ]; then
  echo "PASS xi_postm9_fix_m9_history_check checks=$checks failures=0"
  exit 0
else
  echo "FAIL xi_postm9_fix_m9_history_check checks=$checks failures=$fail"
  exit 1
fi
