#!/bin/bash
# Verifier-only independent audit of the W2 pre-S2 dynamic-guard feasibility
# probe required before S1 JIT inline (coord/x64/m8_plan.md section 9.2.1 and
# the revised M8 verification plan). This script does not build or mutate the
# candidate; it audits normalized evidence captured from W2's clean remote
# x64 probe plus W3's own probe_trace.lua/trace_audit.lua rerun.
#
# Usage:
#   bash v3/verify_m8/pre_s2_probe_audit.sh <normalized-evidence-file>
# or M8_PRE_S2_PROBE_EVIDENCE=/path/to/evidence.
#
# The normalized evidence must contain provenance plus exact key=value lines
# (one per line, no comments needed):
#   source=W2-PRE-S2-PROBE
#   clean_build=ok
#   build_rc=0
#   build_warnings=0
#   build_errors=0
#   build_rolling=0
#   binary_version=LuaJIT 2.1.<numeric-epoch>
#   binary_sha256=<64 lowercase hex>
#   runtime_sload_func=1
#   urefc_guarded_dynamic=1
#   uload_func_guard=1
#   closure_eq_guard=1
#   getupval_snapshot_pc=6
#   constified_static_cell=0
#   call_ir=0
#   frame_ir=0
#   alloc_ir=0
#   table_store_ir=0
#   setupvalue_exact=1
#   upvaluejoin_exact=1
#   effect_count_once=1
#   replay=0
#   trace_built=1
#   trace_aborts=0
# Any missing/duplicate/conflicting/placeholder/malformed field fails closed.
# Set M8_PRE_S2_PROBE_SOURCE to the exact W2 probe script/log artifact path to
# additionally check presence and forbidden custom emitter/patch patterns.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
EVIDENCE="${1:-${M8_PRE_S2_PROBE_EVIDENCE:-}}"
CHECKS=0
FAIL=0
ckeq() {
  CHECKS=$((CHECKS + 1))
  if [ "$2" != "$3" ]; then
    FAIL=$((FAIL + 1)); echo "FAIL: $1 got=$2 want=$3"
  fi
}
ck() {
  CHECKS=$((CHECKS + 1))
  if ! "$@"; then
    FAIL=$((FAIL + 1)); echo "FAIL: $*"
  fi
}

if [ -z "$EVIDENCE" ]; then
  echo "FAIL: missing pre-S2 probe evidence path"
  echo "FAIL xi_m8_pre_s2_probe_audit checks=1 failures=1"
  exit 1
fi
if [ ! -f "$EVIDENCE" ] || [ ! -s "$EVIDENCE" ]; then
  echo "FAIL: missing/empty pre-S2 probe evidence: $EVIDENCE"
  echo "FAIL xi_m8_pre_s2_probe_audit checks=1 failures=1"
  exit 1
fi

exact_field() { # key value
  local key="$1" want="$2" got count
  got=$(grep -E "^${key}=" "$EVIDENCE" | tail -n 1 | cut -d= -f2-)
  count=$(grep -cE "^${key}=" "$EVIDENCE" || true)
  ckeq "pre-S2 $key single field" "$count" "1"
  ckeq "pre-S2 $key" "$got" "$want"
}

echo "=== pre-S2 probe evidence: $EVIDENCE ==="
# Provenance accepts the W2 schema label or W3's independent exact-candidate
# rerun label; all observed evidence fields below remain exact/fail-closed.
src=$(grep -E '^source=' "$EVIDENCE" | tail -n 1 | cut -d= -f2-)
src_count=$(grep -cE '^source=' "$EVIDENCE" || true)
ckeq "pre-S2 source single field" "$src_count" "1"
CHECKS=$((CHECKS + 1))
if [ "$src" != "W2-PRE-S2-PROBE" ] && [ "$src" != "W3-PRE-S2-PROBE" ]; then
  FAIL=$((FAIL + 1)); echo "FAIL: pre-S2 source got=$src want=W2-PRE-S2-PROBE|W3-PRE-S2-PROBE"
fi
exact_field clean_build ok
exact_field build_rc 0
exact_field build_warnings 0
exact_field build_errors 0
exact_field build_rolling 0
exact_field runtime_sload_func 1
exact_field urefc_guarded_dynamic 1
exact_field uload_func_guard 1
exact_field closure_eq_guard 1
exact_field getupval_snapshot_pc 6
exact_field constified_static_cell 0
exact_field call_ir 0
exact_field frame_ir 0
exact_field alloc_ir 0
exact_field table_store_ir 0
exact_field setupvalue_exact 1
exact_field upvaluejoin_exact 1
exact_field effect_count_once 1
exact_field replay 0
exact_field trace_built 1
exact_field trace_aborts 0

version=$(grep -E '^binary_version=' "$EVIDENCE" | tail -n 1 | cut -d= -f2-)
CHECKS=$((CHECKS + 1))
if ! printf '%s' "$version" | grep -Eq '^LuaJIT 2\.1\.[0-9]+'; then
  FAIL=$((FAIL + 1)); echo "FAIL: pre-S2 binary_version numeric/not rolling: $version"
fi
sha=$(grep -E '^binary_sha256=' "$EVIDENCE" | tail -n 1 | cut -d= -f2-)
CHECKS=$((CHECKS + 1))
if ! printf '%s' "$sha" | grep -Eq '^[0-9a-f]{64}$'; then
  FAIL=$((FAIL + 1)); echo "FAIL: pre-S2 binary_sha256 malformed: $sha"
fi

if [ -n "${M8_PRE_S2_PROBE_SOURCE:-}" ]; then
  CHECKS=$((CHECKS + 1))
  if [ ! -f "$M8_PRE_S2_PROBE_SOURCE" ]; then
    FAIL=$((FAIL + 1)); echo "FAIL: missing W2 probe source artifact $M8_PRE_S2_PROBE_SOURCE"
  else
    if grep -Eq 'J->cur\.mcode|T->mcode|asm_[A-Za-z]|lj_asm_|setbc_|patch.*BC_LOOP|rec_upvalue_constify' "$M8_PRE_S2_PROBE_SOURCE"; then
      FAIL=$((FAIL + 1)); echo "FAIL: W2 probe source contains forbidden custom mcode/constify/patch pattern"
    fi
    if ! grep -Eq 'IR_UREFC|lj_ir_set|lj_opt_fold|lj_ir_emit' "$M8_PRE_S2_PROBE_SOURCE"; then
      FAIL=$((FAIL + 1)); echo "FAIL: W2 probe source does not show official IR guard emission"
    fi
  fi
fi

# W3 independently re-runs its own probe/audit against the exact frozen binary;
# require those artifacts to be supplied as a second evidence file when final
# verification runs. The prep scaffold itself fails closed unless W2 evidence
# proves every required field above.
if [ "$FAIL" -eq 0 ]; then
  echo "PASS xi_m8_pre_s2_probe_audit checks=$CHECKS failures=0"
  exit 0
else
  echo "FAIL xi_m8_pre_s2_probe_audit checks=$CHECKS failures=$FAIL"
  exit 1
fi
