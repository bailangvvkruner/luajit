#!/bin/bash
# Verifier-only independent audit of the mandatory M9 pre-S2 probe required by
# lead decision 8.2 and coord/x64/m9_plan.md section 4.5/6.7. This script does
# not build or mutate the candidate. It audits normalized evidence captured
# from W2's clean remote x64 pre-S2 probe plus W3's independent probe_trace.lua
# / trace_audit.lua / pre_s2_evidence.lua rerun at the exact frozen binary.
#
# Usage:
#   bash v3/verify_m9/pre_s2_probe_audit.sh <normalized-evidence-file>
# or M9_PRE_S2_PROBE_EVIDENCE=/path/to/evidence.
#
# The normalized evidence must contain provenance plus exact key=value lines
# (one per line, no comments needed):
#   source=W2-PRE-S2-PROBE or source=W3-PRE-S2-PROBE
#   clean_build=ok
#   build_rc=0
#   build_warnings=0
#   build_errors=0
#   build_rolling=0
#   binary_version=LuaJIT 2.1.1798374001
#   binary_sha256=c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79
# Exact frozen M9 candidate binary version/SHA are required; any other value
# fails closed. (The script preserves checks=67 on the checked-in evidence.)
#   workload=table_alloc_loop
#   body_local_tnew=1
#   fixed_in_capacity_array_keys=1
#   no_tdup_body=1
#   no_dynamic_keys=1
#   no_hash_growth=1
#   no_calls_or_escape=1
#   official_ir_tnew=1
#   official_table_allocator=1
#   recording_shadow_rooted=1
#   live_stack_mutation=0
#   lua_observable_effect=0
#   weak_finalizer_effect=0
#   abort_cleanup_exact=1
#   stale_root_or_object=0
#   forced_gc_probe=1
#   abort_probe=1
#   guard_exit_materialize_once=1
#   replay=0
#   tnew_snapshot_pc_exact=1
#   store_snapshot_pcs_exact=1
#   read_snapshot_pcs_exact=1
#   loop_entry_snapshot_exact=1
#   no_snapshot_at_loop_pc=1
#   trace_built=1
#   trace_aborts=0
# Any missing/duplicate/conflicting/placeholder/malformed field fails closed.
# Set M9_PRE_S2_PROBE_SOURCE to the exact W2 probe script/log artifact path to
# additionally check presence and forbidden custom emitter/allocator patterns.
# Set M9_PRE_S2_EXPECTED_EVIDENCE_SHA256=<64 hex> to additionally bind the exact
# normalized-evidence file hash (optional provenance binding; default unset).
# This audit never proves shadow-table safety from fields alone: W3 also
# audits the frozen source paths and reruns probe_trace/trace_audit/forced-GC
# probes at the exact frozen candidate binary.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
EVIDENCE="${1:-${M9_PRE_S2_PROBE_EVIDENCE:-}}"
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
  echo "FAIL xi_m9_pre_s2_probe_audit checks=1 failures=1"
  exit 1
fi
if [ ! -f "$EVIDENCE" ] || [ ! -s "$EVIDENCE" ]; then
  echo "FAIL: missing/empty pre-S2 probe evidence: $EVIDENCE"
  echo "FAIL xi_m9_pre_s2_probe_audit checks=1 failures=1"
  exit 1
fi

exact_field() { # key value
  local key="$1" want="$2" got count
  got=$(grep -E "^${key}=" "$EVIDENCE" | tail -n 1 | cut -d= -f2-)
  count=$(grep -cE "^${key}=" "$EVIDENCE" || true)
  ckeq "pre-S2 $key single field" "$count" "1"
  ckeq "pre-S2 $key" "$got" "$want"
}

echo "=== M9 pre-S2 probe evidence: $EVIDENCE ==="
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
exact_field workload table_alloc_loop
exact_field body_local_tnew 1
exact_field fixed_in_capacity_array_keys 1
exact_field no_tdup_body 1
exact_field no_dynamic_keys 1
exact_field no_hash_growth 1
exact_field no_calls_or_escape 1
exact_field official_ir_tnew 1
exact_field official_table_allocator 1
exact_field recording_shadow_rooted 1
exact_field live_stack_mutation 0
exact_field lua_observable_effect 0
exact_field weak_finalizer_effect 0
exact_field abort_cleanup_exact 1
exact_field stale_root_or_object 0
exact_field forced_gc_probe 1
exact_field abort_probe 1
exact_field guard_exit_materialize_once 1
exact_field replay 0
exact_field tnew_snapshot_pc_exact 1
exact_field store_snapshot_pcs_exact 1
exact_field read_snapshot_pcs_exact 1
exact_field loop_entry_snapshot_exact 1
exact_field no_snapshot_at_loop_pc 1
exact_field trace_built 1
exact_field trace_aborts 0

EXPECTED_BINARY_VERSION="LuaJIT 2.1.1798374001"
EXPECTED_BINARY_SHA256="c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79"
version=$(grep -E '^binary_version=' "$EVIDENCE" | tail -n 1 | cut -d= -f2-)
version_count=$(grep -cE '^binary_version=' "$EVIDENCE" || true)
CHECKS=$((CHECKS + 1))
if [ "$version_count" != "1" ] || [ "$version" != "$EXPECTED_BINARY_VERSION" ]; then
  FAIL=$((FAIL + 1)); echo "FAIL: pre-S2 binary_version got=$version count=$version_count want=$EXPECTED_BINARY_VERSION"
fi
sha=$(grep -E '^binary_sha256=' "$EVIDENCE" | tail -n 1 | cut -d= -f2-)
sha_count=$(grep -cE '^binary_sha256=' "$EVIDENCE" || true)
CHECKS=$((CHECKS + 1))
if [ "$sha_count" != "1" ] || [ "$sha" != "$EXPECTED_BINARY_SHA256" ]; then
  FAIL=$((FAIL + 1)); echo "FAIL: pre-S2 binary_sha256 got=$sha count=$sha_count want=$EXPECTED_BINARY_SHA256"
fi
if [ -n "${M9_PRE_S2_EXPECTED_EVIDENCE_SHA256:-}" ]; then
  actual_evidence_sha=$(sha256sum "$EVIDENCE" | awk '{print $1}')
  ckeq "pre-S2 evidence sha256" "$actual_evidence_sha" "$M9_PRE_S2_EXPECTED_EVIDENCE_SHA256"
fi

# If a frozen gate-values file is present and frozen, its workload must match.
GATE="$ROOT/v3/verify_m9/gate_values.txt"
if [ -f "$GATE" ]; then
  wl=$(grep -E '^workload=' "$GATE" | tail -n 1 | cut -d= -f2-)
  ckeq "gate_values workload matches pre-S2 workload" "$wl" "table_alloc_loop"
fi

if [ -n "${M9_PRE_S2_PROBE_SOURCE:-}" ]; then
  CHECKS=$((CHECKS + 1))
  if [ ! -f "$M9_PRE_S2_PROBE_SOURCE" ]; then
    FAIL=$((FAIL + 1)); echo "FAIL: missing W2 probe source artifact $M9_PRE_S2_PROBE_SOURCE"
  else
    if grep -Eq 'J->cur\.mcode|T->mcode|asm_[A-Za-z]|lj_asm_|setbc_|patch.*BC_LOOP|lua_newtable|lua_createtable|rec_upvalue_constify|[^A-Za-z_]malloc[[:space:]]*\(|[^A-Za-z_]calloc[[:space:]]*\(|[^A-Za-z_]realloc[[:space:]]*\(' "$M9_PRE_S2_PROBE_SOURCE"; then
      FAIL=$((FAIL + 1)); echo "FAIL: W2 probe source contains forbidden custom mcode/allocator/patch pattern"
    fi
    if ! grep -Eq 'IR_TNEW|IRTG\(IR_TNEW|lj_ir_set|lj_opt_fold|lj_ir_emit' "$M9_PRE_S2_PROBE_SOURCE"; then
      FAIL=$((FAIL + 1)); echo "FAIL: W2 probe source does not show official IR_TNEW emitter path"
    fi
    if ! grep -Eq 'lj_tab_new|lj_record_idx|lj_snap_add' "$M9_PRE_S2_PROBE_SOURCE"; then
      FAIL=$((FAIL + 1)); echo "FAIL: W2 probe source does not show official allocator/recorder/snapshot path"
    fi
  fi
fi

# W3 independently re-runs its own probe_trace/table_alloc/trace_audit/
# pre_s2_evidence probes against the exact frozen binary; require those
# artifact results to be supplied when final verification runs. The prep
# scaffold itself fails closed unless normalized evidence proves every field.
if [ "$FAIL" -eq 0 ]; then
  echo "PASS xi_m9_pre_s2_probe_audit checks=$CHECKS failures=0"
  exit 0
else
  echo "FAIL xi_m9_pre_s2_probe_audit checks=$CHECKS failures=$FAIL"
  exit 1
fi
