#!/usr/bin/env bash
# Fail-closed source-boundary, manifest, documentation and build-rule audit for
# the LuaJIT v3 XI-SSA post-M9 fix candidate. Approved base: 4b43a13d tree
# 7a088af5. Production changes are limited to CORE-01 (src/lj_record.c/.h,
# src/lj_xi_jit.c), CORE-03 (src/lj_xi_jit.c), CORE-08 (cleanup), and BLD-02
# (src/Makefile.dep). All other tracked src paths must equal base bytes.
# Verifier-owned files and immutable M8/M9 history are pinned and never in the
# candidate manifest. Fails closed while the new manifest is pending/partial.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
MANIFEST=v3/verify_postm9_fix/frozen_candidate.sha256
PATHS=v3/verify_postm9_fix/frozen_candidate_paths.txt
BASE_LIST=v3/verify_postm9_fix/base_source_paths.txt
REQUIRED=(
  src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c src/lj_xi_jit.c
  src/lj_record.c src/lj_record.h src/lj_trace.c src/lj_jit.h src/Makefile.dep
  test/v3/xi_ssa_m3.lua test/v3/xi_ssa_m4.lua test/v3/xi_ssa_m5.lua
  test/v3/xi_ssa_m6.lua test/v3/xi_ssa_m7.lua test/v3/xi_ssa_m8.lua
  test/v3/xi_ssa_m9.lua test/v3/xi_ssa_postm9_fix.lua
  v3/docs/XI_SSA_M3.md v3/docs/XI_SSA_M4.md v3/docs/XI_SSA_M5.md
  v3/docs/XI_SSA_M6.md v3/docs/XI_SSA_M7.md v3/docs/XI_SSA_M8.md
  v3/docs/XI_SSA_M9.md v3/docs/XI_SSA_POSTM9_FIX.md
)
BASE_AGG=176309aeb92c480e28af0a9207b64548d8281b8a5e77d46f4dbfd4308ba27b7f
M9_MANIFEST_SHA=8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0
M9_PROOF_SHA=046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962
M9_DOC_SHA=a3a53feca1e3ee90076a697c0b109fdce49b1dd10c3641012f13ea51786a509d
M9_DIFF_SHA=2749243ad9dec9c093211cae55013693b2d2896a35a335c5a182a65ed6abe208
M9_TRACE_SHA=dab9eff0d1d9126dc8940997e561e535a2371ddb0fad54d8f1bdb2f4742be372
M9_IRMETA_SHA=9492135b63bdfde8451dd2982ba053c0343dee85fe717d5effdcddc723720218
M9_PRE_S2_AUDIT_SHA=08ec4348c9059985c46cd26857d1a62c45e3c11e38f693ac9f3f46898112ccc3
M8_MANIFEST_SHA=aaaf2f736a5b2e3656dab98dbbaf3ea2c79bf9bf8474d9fd57379740e12e7da2
M8_PROOF_SHA=0142759b20b9bc88885d33280b67cf11b1b9ea1fcacb8ca818f0b2d3e9bd70aa
checks=0; fail=0; pending=0

ck() { checks=$((checks + 1)); if ! "$@"; then fail=$((fail + 1)); echo "FAIL: $*"; fi; }
okmsg() { checks=$((checks + 1)); echo "PASS $*"; }
badmsg() { checks=$((checks + 1)); fail=$((fail + 1)); echo "FAIL $*"; }
ckhash() {
  checks=$((checks + 1))
  if [ ! -f "$1" ]; then
    fail=$((fail + 1)); echo "FAIL: missing immutable historical file $1"; return
  fi
  local got; got=$(sha256sum "$1" | awk '{print $1}')
  if [ "$got" != "$2" ]; then
    fail=$((fail + 1)); echo "FAIL: immutable historical hash $1 got=$got want=$2"
  fi
}
ckgrep() { # label file regex
  checks=$((checks + 1))
  if ! grep -Eq -- "$3" "$2"; then
    fail=$((fail + 1)); echo "FAIL: $1 ($2 lacks /$3/)"
  fi
}
cknogrep() {
  checks=$((checks + 1))
  if grep -Eq -- "$3" "$2"; then
    fail=$((fail + 1)); echo "FAIL: $1 ($2 matches forbidden /$3/)"
  fi
}

# 1. Immutable historical artifacts and verifier scaffolding.
ckhash v3/verify_m9/frozen_candidate.sha256 "$M9_MANIFEST_SHA"
ckhash v3/docs/XI_SSA_M9_PROOF.md "$M9_PROOF_SHA"
ckhash v3/verify_m9/gate_values.txt 59ce73579e4c90c6e145192e5a470662137d197e59ce8c13b43e0e67561b7a51
ckhash v3/verify_m9/pre_s2_probe_evidence.txt 070be4716a77e3cfaf90574917d46b023eae55b28cd4114962184f80865f8c33
ckhash v3/docs/XI_SSA_M9.md "$M9_DOC_SHA"
ckhash v3/docs/XI_SSA_M8_PROOF.md "$M8_PROOF_SHA"
ckhash v3/verify_m8/frozen_candidate.sha256 "$M8_MANIFEST_SHA"
ckhash test/v3/xi_ssa_m9_diff.lua "$M9_DIFF_SHA"
ckhash v3/verify_m9/trace_audit.lua "$M9_TRACE_SHA"
ckhash v3/verify_m9/ir_metadata_audit.lua "$M9_IRMETA_SHA"
ckhash v3/verify_m9/pre_s2_probe_audit.sh "$M9_PRE_S2_AUDIT_SHA"
for f in \
  v3/verify_postm9_fix/manifest_check.sh v3/verify_postm9_fix/source_docs_audit.sh \
  v3/verify_postm9_fix/remote_build.sh v3/verify_postm9_fix/remote_verify_core.sh \
  v3/verify_postm9_fix/remote_checkhook.sh v3/verify_postm9_fix/checkhook_gate.sh \
  v3/verify_postm9_fix/checkhook_probe.lua v3/verify_postm9_fix/checkhook_ir_audit.lua \
  v3/verify_postm9_fix/remote_probe.sh v3/verify_postm9_fix/remote_cleanup.sh \
  v3/verify_postm9_fix/m9_history_check.sh \
  v3/verify_postm9_fix/frozen_candidate_paths.txt \
  v3/verify_postm9_fix/base_source_paths.txt \
  v3/verify_postm9_fix/frozen_candidate.sha256 \
  v3/verify_postm9_fix/gate_values.txt \
  test/v3/xi_ssa_postm9_fix_diff.lua v3/docs/XI_SSA_POSTM9_FIX_PROOF.md \
  v3/scripts/doc_check.sh; do
  checks=$((checks + 1))
  if [ ! -s "$f" ]; then fail=$((fail + 1)); echo "FAIL: missing/empty verifier-owned file $f"; fi
done

# 2. New candidate manifest: fail-closed, pending rejected in this audit.
declare -A SEEN=() ALLOWED=()
for r in "${REQUIRED[@]}"; do ALLOWED["$r"]=1; done
entries=0
if [ ! -f "$MANIFEST" ] || [ ! -s "$MANIFEST" ]; then
  badmsg "new post-M9 fix manifest missing or empty: $MANIFEST"
else
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    if [[ "$line" =~ ^\<\PENDING_FREEZE\> ]]; then
      pending=$((pending + 1)); continue
    fi
    if [[ ! "$line" =~ ^([0-9a-f]{64})'  '([^[:space:]]+)$ ]]; then
      badmsg "malformed new manifest line: $line"; continue
    fi
    h="${BASH_REMATCH[1]}"; rel="${BASH_REMATCH[2]}"; entries=$((entries + 1))
    if [ -z "${ALLOWED[$rel]:-}" ]; then badmsg "unexpected/forbidden manifest path: $rel"; continue; fi
    if [ -n "${SEEN[$rel]:-}" ]; then badmsg "duplicate manifest path: $rel"; continue; fi
    SEEN["$rel"]=1
    if [ ! -f "$ROOT/$rel" ]; then badmsg "missing manifest file: $rel"; continue; fi
    actual=$(sha256sum "$ROOT/$rel" | awk '{print $1}')
    checks=$((checks + 1))
    if [ "$actual" != "$h" ]; then
      fail=$((fail + 1)); echo "FAIL: manifest hash mismatch $rel got=$actual want=$h"
    fi
  done < "$MANIFEST"
  checks=$((checks + 1))
  if [ "$pending" -ne 0 ]; then
    fail=$((fail + 1)); echo "FAIL: new manifest has $pending pending placeholder(s); frozen required"
  fi
  if [ "$entries" -ne 26 ]; then
    fail=$((checks + 1)); echo "FAIL: new manifest entries=$entries want=26"
  fi
fi
for r in "${REQUIRED[@]}"; do
  checks=$((checks + 1))
  if [ -z "${SEEN[$r]:-}" ]; then fail=$((fail + 1)); echo "FAIL: new manifest missing required path $r"; fi
done
# Verifier-owned paths must never appear in manifest.
if [ -f "$MANIFEST" ]; then
  for forbidden in test/v3/xi_ssa_postm9_fix_diff.lua v3/docs/XI_SSA_POSTM9_FIX_PROOF.md v3/verify_postm9_fix v3/verify_m9 v3/verify_m8; do
    checks=$((checks + 1))
    if grep -Eq "  ${forbidden}(\$|/)" "$MANIFEST"; then
      fail=$((fail + 1)); echo "FAIL: verifier-owned path in candidate manifest: $forbidden"
    fi
  done
fi

# 3. Source boundary vs base: every tracked src file outside the four approved
# changed paths is byte-identical to base 4b43a13d.
agg="$(grep -v '^#' "$BASE_LIST" | while IFS= read -r p; do
  if [ -f "$p" ]; then sha256sum "$p"; else echo "MISSING $p"; fi
done | sha256sum | awk '{print $1}')"
checks=$((checks + 1))
if [ "$agg" != "$BASE_AGG" ]; then
  fail=$((fail + 1)); echo "FAIL: base source aggregate drift got=$agg want=$BASE_AGG"
fi
chk_pin() { local p="$1" want="$2"; checks=$((checks + 1)); local got; got=$(sha256sum "$p" 2>/dev/null | awk '{print $1}'); if [ "$got" != "$want" ]; then fail=$((fail + 1)); echo "FAIL: pinned source hash $p got=$got want=$want"; fi; }
chk_pin src/lj_xi.h 1a6ce40be51c695b64a2449ac97bfab9097ddecdb635396c70d89355f8488bfa
chk_pin src/lj_xi.c 5d7dbf9b585610f78ac5893544d83ba753c47eb256a69f4bea5c309dc32af646
chk_pin src/lj_xi_lower.c 381e219109abdab2a550fc6c79ba04a753c093f85da5f30d9e38994b0b613408
chk_pin src/lj_xi_ser.c 72f0de945c23fc295fb712e25dd20b186e4dca70c54a1ce0ea08fbe0d1c5a43a
chk_pin src/lj_trace.c 6115ce9e1c686db6aa6d30024274200b4e3d54a3c7b4d719ac405d5b4eab5530
chk_pin src/lj_jit.h 9194b66b1c2ab3abaf1b851d96c033c76233778853212acde44b063568f18200
chk_pin v3/bench/table_alloc_loop.lua 11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e
chk_pin v3/bench/table_store_loop.lua f39827725787226f46206b56acbffdcaa1688f47bf2f012c0fae4fe6dd39280f

# 4. CORE-01 shared checkhook guard wiring.
ckgrep "CORE-01 shared guard declaration" src/lj_record.h 'lj_record_emit_checkhook_guard'
ckgrep "CORE-01 guard helper definition" src/lj_record.c 'lj_record_emit_checkhook_guard[[:space:]]*\(jit_State'
ckgrep "CORE-01 XLOAD volatile hookmask" src/lj_record.c 'IR_XLOAD.*hookmask|hookmask.*IRXLOAD_VOLATILE'
ckgrep "CORE-01 volatile flag" src/lj_record.c 'IRXLOAD_VOLATILE'
ckgrep "CORE-01 guard mask line/count" src/lj_record.c 'IR_BAND.*LUA_MASKLINE.*LUA_MASKCOUNT|LUA_MASKLINE[[:space:]]*\|[[:space:]]*LUA_MASKCOUNT'
ckgrep "CORE-01 guard compare zero" src/lj_record.c 'IR_EQ'
ckgrep "CORE-01 legacy path calls shared guard" src/lj_record.c 'lj_record_emit_checkhook_guard\(J\)'
ckgrep "CORE-01 XI path calls shared guard" src/lj_xi_jit.c 'lj_record_emit_checkhook_guard\(J\)'
ckgrep "CORE-01 XI checkhook conditional" src/lj_xi_jit.c 'LUAJIT_ENABLE_CHECKHOOK'
if [ -f src/lj_xi_jit.c ]; then
  checks=$((checks + 1))
  hj=$(grep -n 'lj_record_emit_checkhook_guard(J)' src/lj_xi_jit.c | head -1 | cut -d: -f1)
  pj=$(grep -n 'XI_LOAD_INIT_PHIS(header)' src/lj_xi_jit.c | head -1 | cut -d: -f1)
  if [ -z "$hj" ] || [ -z "$pj" ] || [ "$hj" -ge "$pj" ]; then
    fail=$((fail + 1)); echo "FAIL: CORE-01 guard call line=${hj:-none} must precede snapshot init line=${pj:-none}"
  fi
fi

# 5. CORE-03 xi_cmp_known unordered LuaJIT NaN semantics.
if [ -f src/lj_xi_jit.c ]; then
  block=$(awk '/^static int xi_cmp_known/{f=1} f{print} f&&/^}/{exit}' src/lj_xi_jit.c)
  checks=$((checks + 1))
  if printf '%s\n' "$block" | grep -Eq '(a > b)|(a >= b)'; then
    fail=$((fail + 1)); echo "FAIL: CORE-03 xi_cmp_known still uses ordered C GT/GE comparisons"
  fi
  checks=$((checks + 1))
  if ! printf '%s\n' "$block" | grep -Eq 'lj_ir_numcmp|!\(a <= b\)|!\(a < b\)|!le\b|!lt\b'; then
    fail=$((fail + 1)); echo "FAIL: CORE-03 xi_cmp_known lacks unordered NaN GT/GE semantics"
  fi
  block=$(awk '/^static IROp xi_cmp_neg_irop/{f=1} f{print} f&&/^}/{exit}' src/lj_xi_jit.c)
  checks=$((checks + 1))
  if printf '%s\n' "$block" | grep -Eq 'case IR_UGT:.*IR_LE|case IR_UGE:.*IR_LT|case IR_LT:.*IR_UGE|case IR_LE:.*IR_UGT|IR_GT|IR_GE'; then
    fail=$((fail + 1)); echo "FAIL: CORE-03 negative comparison map uses ordered GT/GE"
  fi
fi
cknogrep "CORE-08 dead non-helper check removed" src/lj_xi_jit.c '!sc->m8hfn[[:space:]]*&&[[:space:]]*in->def[[:space:]]*>=[[:space:]]*sc->ndefs'

# 6. BLD-02 direct-include dependencies in src/Makefile.dep.
if [ -f src/Makefile.dep ]; then
  dep_line() {
    local o="$1"
    awk -v o="$o" '
      /^[^ \t].*:/ { if (keep) print buf; keep = ($0 ~ ("^" o ":")); buf = $0; next }
      { buf = buf " " $0 }
      END { if (keep) print buf }
    ' src/Makefile.dep | tr '\n' ' '
  }
  check_dep_src() {
    local target="$1" source="$2" deps
    deps=" $(dep_line "$target") "
    checks=$((checks + 1))
    if ! printf '%s\n' "$deps" | grep -Eq "[[:space:]]${target}:"; then
      fail=$((fail + 1)); echo "FAIL: BLD-02 no Makefile.dep target ${target}:"; return
    fi
    local incs h
    incs=$(grep -E '^#include[[:space:]]*"' "$source" | sed -E 's/.*"([^"]+)".*/\1/' | sort -u)
    for h in $incs; do
      checks=$((checks + 1))
      if ! printf '%s\n' "$deps" | grep -Eq "[[:space:]]${h}([[:space:]]|$)"; then
        fail=$((fail + 1)); echo "FAIL: BLD-02 $target missing direct include dependency $h"
      fi
    done
  }
  check_dep_src lj_xi.o src/lj_xi.c
  check_dep_src lj_xi_jit.o src/lj_xi_jit.c
  for h in lj_strscan.h lj_state.h lj_tab.h; do
    checks=$((checks + 1))
    if ! dep_line lj_xi_jit.o | grep -q "$h"; then
      fail=$((fail + 1)); echo "FAIL: BLD-02 lj_xi_jit.o missing required dependency $h"
    fi
  done
  for h in lj_strscan.h; do
    checks=$((checks + 1))
    if ! dep_line lj_xi.o | grep -q "$h"; then
      fail=$((fail + 1)); echo "FAIL: BLD-02 lj_xi.o missing required dependency $h"
    fi
  done
fi

# 7. Serialization / flag / honest-claim invariants and candidate docs/tests.
ckgrep "LXIR_VERSION 4" src/lj_xi.h 'LXIR_VERSION[[:space:]]+4'
ckgrep "XI_SER_FORMAT 2" src/lj_xi_ser.c 'XI_SER_FORMAT[[:space:]]+2'
ckgrep "XI_SER_MAGIC" src/lj_xi_ser.c 'XI_SER_MAGIC[[:space:]]+0x31424958u'
cknogrep "serializer no checkhook/NaN eligibility logic" src/lj_xi_ser.c 'hookmask|checkhook|LUA_MASKLINE|LUA_MASKCOUNT|isnan|CORE-03'
cknogrep "no stale transient serialized flags" src/lj_xi.h 'XI_F_M6_PARAM_STORE|XI_F_M7|XI_F_COERCE|XI_F_M8|XI_F_M9'
ckgrep "M8 reject literal retained" src/lj_xi_jit.c 'XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT'
cknogrep "no direct custom JIT emission bypass" src/lj_xi_jit.c 'lj_emit_.*|mcode|lj_vm_asm'
cknogrep "no direct mcode writes in XI lower" src/lj_xi_lower.c 'mcode|lj_emit_.*|lj_vm_asm'
for p in src/lj_xi_jit.c src/lj_record.c src/lj_record.h src/Makefile.dep; do
  checks=$((checks + 1))
  if [ ! -f "$p" ]; then fail=$((fail + 1)); echo "FAIL: missing approved changed path $p"; fi
done
if [ -f v3/docs/XI_SSA_POSTM9_FIX.md ]; then
  ckgrep "candidate doc covers CORE-01 checkhook" v3/docs/XI_SSA_POSTM9_FIX.md 'CORE-01|checkhook'
  ckgrep "candidate doc covers CORE-03 NaN" v3/docs/XI_SSA_POSTM9_FIX.md 'CORE-03|NaN'
  ckgrep "candidate doc covers CORE-08 cleanup" v3/docs/XI_SSA_POSTM9_FIX.md 'CORE-08'
  ckgrep "candidate doc covers BLD-02 Makefile.dep" v3/docs/XI_SSA_POSTM9_FIX.md 'BLD-02|Makefile\.dep'
  ckgrep "candidate doc records snapshots/no-replay" v3/docs/XI_SSA_POSTM9_FIX.md 'snapshot|no-replay|replay'
else
  badmsg "candidate doc v3/docs/XI_SSA_POSTM9_FIX.md missing"
fi
if [ -f test/v3/xi_ssa_postm9_fix.lua ]; then
  ckgrep "candidate test covers NaN unordered" test/v3/xi_ssa_postm9_fix.lua '0 / 0|0/0|NaN|nan'
  ckgrep "candidate test covers checkhook/no-replay" test/v3/xi_ssa_postm9_fix.lua 'hook|replay|snapshot'
else
  badmsg "candidate test test/v3/xi_ssa_postm9_fix.lua missing"
fi
if [ -f v3/docs/XI_SSA_POSTM9_FIX_PROOF.md ]; then
  ckgrep "proof scaffold records PREP_PENDING" v3/docs/XI_SSA_POSTM9_FIX_PROOF.md '^STATUS=PREP_PENDING[[:space:]]*$'
  checks=$((checks + 1))
  if grep -Eq '^STATUS=PASS([[:space:]]|$)' v3/docs/XI_SSA_POSTM9_FIX_PROOF.md; then
    fail=$((fail + 1)); echo "FAIL: prep proof scaffold claims STATUS=PASS"
  fi
fi
ckgrep "verifier diff has CORE-03 oracle" test/v3/xi_ssa_postm9_fix_diff.lua 'unordered|0 / 0|0/0'
ckgrep "verifier diff has no-replay smoke" test/v3/xi_ssa_postm9_fix_diff.lua 'no-replay|replay'

if [ "$fail" -eq 0 ]; then
  echo "PASS xi_postm9_fix_source_docs_audit checks=$checks failures=0"
  exit 0
else
  echo "FAIL xi_postm9_fix_source_docs_audit checks=$checks failures=$fail"
  exit 1
fi
