#!/usr/bin/env bash
# CP3 reusable candidate verifier driver (fail-closed).
# Modes: default/--all, --manifest-only, --required-only, --checkhook-source-only,
#        --plan-c2. Optional CP3_EXECUTE_C2=1 executes C2 remote gates in place.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${CP3_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
MANIFEST="${CP3_MANIFEST:-$SCRIPT_DIR/candidate_manifest.sha256}"
MODE="all"
case "${1:-}" in
  --all) MODE="all"; shift ;;
  --manifest-only) MODE="manifest"; shift ;;
  --required-only) MODE="required"; shift ;;
  --checkhook-source-only) MODE="checkhook"; shift ;;
  --plan-c2) MODE="plan-c2"; shift ;;
  "") ;;
  *) echo "FAIL cp3_verifier unknown argument: $1"; exit 2 ;;
esac
if [ "$#" -gt 0 ]; then
  echo "FAIL cp3_verifier unexpected extra arguments: $*"; exit 2
fi

fail() { echo "FAIL cp3_verifier $*"; exit 1; }

check_required() {
  [ -d "$ROOT" ] || fail "missing root directory: $ROOT"
  local rel path
  local required=(
    src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c src/lj_xi_jit.c
    src/lj_record.c src/lj_record.h src/lj_trace.c src/lj_jit.h src/Makefile.dep
    v3/docs/C2_VERIFICATION.md
    v3/verify_c2/fuzz_gen.lua v3/verify_c2/fuzz_runner.lua
    v3/verify_c2/remote_build.sh v3/verify_c2/remote_fuzz.sh
    v3/verify_c2/checkhook_gate.sh v3/verify_c2/remote_checkhook.sh
    v3/verify_c2/strict_ub_gate.sh v3/verify_c2/remote_strict_ub.sh
    v3/verify_c2/manifest_failclosed_test.sh v3/verify_c2/mutation_check.sh
    v3/verify_postm9_fix/manifest_check.sh
    v3/verify_postm9_fix/source_docs_audit.sh
    v3/verify_postm9_fix/remote_verify_core.sh
    v3/verify_cp3/candidate_manifest.sha256
    v3/verify_cp3/driver.sh
    v3/verify_cp3/checkhook_source_check.sh
    v3/verify_cp3/negative_mutation_test.sh
    v3/verify_cp3/fuzz_gen.lua v3/verify_cp3/fuzz_runner.lua
    v3/verify_cp3/remote_build.sh
    v3/verify_cp3/remote_fuzz.sh v3/verify_cp3/fuzz_mutation_check.sh
    v3/verify_cp3/checkhook_probe.lua v3/verify_cp3/checkhook_gate.sh
    v3/verify_cp3/remote_checkhook.sh
    v3/verify_cp3/checkhook_mutation_test.sh
    v3/verify_cp3/remote_mutation.sh
    v3/verify_cp3/remote_ub.sh
    v3/verify_cp3/source_docs_audit_matrix.sh
    v3/verify_postm9_fix/checkhook_ir_audit.lua
    v3/verify_postm9_fix/checkhook_probe.lua
    v3/verify_postm9_fix/gate_values.txt
    v3/verify_postm9_fix/frozen_candidate.sha256
  )
  for rel in "${required[@]}"; do
    path="$ROOT/$rel"
    [ -f "$path" ] || fail "missing required audit/script: $rel"
    [ -s "$path" ] || fail "empty required audit/script: $rel"
  done
  echo "PASS cp3_required_files count=${#required[@]} root=$ROOT"
}

check_manifest() {
  [ -f "$MANIFEST" ] || fail "missing manifest: $MANIFEST"
  [ -s "$MANIFEST" ] || fail "empty manifest: $MANIFEST"
  local line hash path sum count=0
  local -A seen=""
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ""|\#*) continue ;;
    esac
    if ! [[ "$line" =~ ^([0-9a-f]{64})\ \ ([^[:space:]].*)$ ]]; then
      fail "malformed manifest entry: $line"
    fi
    hash="${BASH_REMATCH[1]}"
    path="${BASH_REMATCH[2]}"
    case "$path" in
      /*|*..*) fail "forbidden manifest path: $path" ;;
    esac
    if [ -n "${seen[$path]+x}" ]; then
      fail "duplicate manifest path: $path"
    fi
    seen[$path]=1
    [ -f "$ROOT/$path" ] || fail "manifest file missing: $path"
    sum="$(sha256sum "$ROOT/$path" | awk '{print $1}')" ||
      fail "sha256sum failed: $path"
    [ "$sum" = "$hash" ] ||
      fail "manifest hash mismatch: $path got=$sum want=$hash"
    count=$((count + 1))
  done < "$MANIFEST"
  [ "$count" -gt 0 ] || fail "manifest has no entries: $MANIFEST"
  echo "PASS cp3_manifest_check entries=$count manifest=$MANIFEST"
}

check_checkhook_source() {
  CP3_SRC_ROOT="$ROOT" bash "$SCRIPT_DIR/checkhook_source_check.sh" ||
    fail "checkhook guard source check failed"
}

plan_c2() {
  check_required
  check_manifest
  [ -n "${C2_RELVER:-}" ] && [[ "${C2_RELVER}" =~ ^[0-9]+$ ]] ||
    fail "C2_RELVER must be numeric for C2 plan/run"
  echo "C2_RELVER=$C2_RELVER"
  echo "CMD bash v3/verify_c2/remote_build.sh"
  echo "CMD bash v3/verify_c2/remote_fuzz.sh"
  echo "CMD bash v3/verify_c2/remote_checkhook.sh"
  echo "CMD bash v3/verify_c2/remote_strict_ub.sh"
  if [ "${CP3_EXECUTE_C2:-0}" = "1" ]; then
    cd "$ROOT" || fail "cannot cd root"
    C2_RELVER="$C2_RELVER" bash v3/verify_c2/remote_build.sh ||
      fail "c2 remote_build failed"
    C2_RELVER="$C2_RELVER" bash v3/verify_c2/remote_fuzz.sh ||
      fail "c2 remote_fuzz failed"
    C2_RELVER="$C2_RELVER" bash v3/verify_c2/remote_checkhook.sh ||
      fail "c2 remote_checkhook failed"
    C2_RELVER="$C2_RELVER" bash v3/verify_c2/remote_strict_ub.sh ||
      fail "c2 remote_strict_ub failed"
  fi
}

case "$MODE" in
  manifest) check_manifest ;;
  required) check_required ;;
  checkhook) check_checkhook_source ;;
  plan-c2) plan_c2 ;;
  all)
    check_required
    check_manifest
    check_checkhook_source
    echo "PASS cp3_verifier_driver mode=all manifest=$MANIFEST"
    ;;
esac
