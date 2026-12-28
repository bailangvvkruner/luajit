#!/bin/bash
# Verifier-only post-M9 independent core: fail-closed frozen manifest,
# default/-joff differential stdout SHA identity for M0-M9 + new post-M9 diff,
# post-M9 source/docs audit, M9 frozen trace/IR/pre-S2 regressions, M8-M5
# historical regressions, M9 history identity check, and new probe smoke.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
LJ=./src/luajit
TMP=/tmp/xi_postm9_fix_verify_core
rm -rf "$TMP"; mkdir -p "$TMP"
fail=0
run() {
  local label="$1"; shift
  echo "=== $label ==="
  timeout 900 "$@"
  local r=$?
  echo "RC=$r"
  [ "$r" -eq 0 ] || fail=1
}
cap_diff() {
  local label="$1" script="$2" out_d="$TMP/$1.d.out" out_j="$TMP/$1.j.out"
  local rc_d rc_j sha_d sha_j lines_d lines_j
  echo "=== $label default ==="
  timeout 1200 "$LJ" "$script" > "$out_d" 2>&1
  rc_d=$?
  cat "$out_d"
  echo "CAPTURE_RC=$rc_d"
  echo "=== $label joff ==="
  timeout 1200 "$LJ" -joff "$script" > "$out_j" 2>&1
  rc_j=$?
  cat "$out_j"
  echo "CAPTURE_RC=$rc_j"
  sha_d=$(sha256sum "$out_d" | awk '{print $1}')
  sha_j=$(sha256sum "$out_j" | awk '{print $1}')
  lines_d=$(wc -l < "$out_d")
  lines_j=$(wc -l < "$out_j")
  echo "DIFF_STDOUT_SHA label=$label default=$sha_d joff=$sha_j"
  echo "DIFF_STDOUT_LINES label=$label default=$lines_d joff=$lines_j"
  if [ "$rc_d" -ne 0 ] || [ "$rc_j" -ne 0 ]; then
    fail=1; echo "FAIL diff rc label=$label default=$rc_d joff=$rc_j"
  fi
  if [ "$sha_d" != "$sha_j" ]; then
    fail=1; echo "FAIL cross-mode stdout SHA mismatch label=$label"
  fi
}
if ! timeout 120 bash v3/verify_postm9_fix/manifest_check.sh; then
  echo "FAIL post-M9 frozen manifest check failed"; exit 2
fi
if grep -v '^[[:space:]]*#' v3/verify_postm9_fix/gate_values.txt |
   grep -q '<PENDING_FREEZE>'; then
  echo "FAIL post-M9 gate_values.txt still has pending placeholders"; exit 2
fi
grep -q '^status=FROZEN$' v3/verify_postm9_fix/gate_values.txt || {
  echo "FAIL post-M9 gate_values.txt status is not FROZEN"; exit 2
}
run "post-M9 m9_history_check" bash v3/verify_postm9_fix/m9_history_check.sh
run "selftest" "$LJ" -e 'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())'
for pair in \
  "xi_ssa_diff:test/v3/xi_ssa_diff.lua" \
  "xi_ssa_m1_diff:test/v3/xi_ssa_m1_diff.lua" \
  "xi_ssa_m2_diff:test/v3/xi_ssa_m2_diff.lua" \
  "xi_ssa_preload_diff:test/v3/xi_ssa_preload_diff.lua" \
  "xi_ssa_m3_diff:test/v3/xi_ssa_m3_diff.lua" \
  "xi_ssa_m4_diff:test/v3/xi_ssa_m4_diff.lua" \
  "xi_ssa_m5_diff:test/v3/xi_ssa_m5_diff.lua" \
  "xi_ssa_m6_diff:test/v3/xi_ssa_m6_diff.lua" \
  "xi_ssa_m7_diff:test/v3/xi_ssa_m7_diff.lua" \
  "xi_ssa_m8_diff:test/v3/xi_ssa_m8_diff.lua" \
  "xi_ssa_m9_diff:test/v3/xi_ssa_m9_diff.lua" \
  "xi_ssa_postm9_fix_diff:test/v3/xi_ssa_postm9_fix_diff.lua"; do
  label=${pair%%:*}; script=${pair#*:}
  if [ -f "$script" ]; then cap_diff "$label" "$script"
  else echo "FAIL MISSING $script"; fail=1; fi
done
echo "=== M0-M9 + post-M9 candidate tests default/-joff ==="
for name in xi_ssa_m0.lua xi_ssa_m1.lua xi_ssa_m2.lua xi_ssa_preload.lua \
            xi_ssa_m3.lua xi_ssa_m4.lua xi_ssa_m5.lua xi_ssa_m6.lua \
            xi_ssa_m7.lua xi_ssa_m8.lua xi_ssa_m9.lua xi_ssa_postm9_fix.lua; do
  if [ ! -f "test/v3/$name" ]; then echo "FAIL missing test/v3/$name"; fail=1; continue; fi
  for mode in "" "-joff"; do
    tlog="$TMP/test_$(printf '%s_%s' "$name" "${mode:-default}" | tr -c 'A-Za-z0-9_.-' '_').log"
    timeout 300 ./src/luajit $mode "test/v3/$name" >"$tlog" 2>&1
    trc=$?
    if [ "$trc" -ne 0 ] || grep -q '^FAIL ' "$tlog"; then
      echo "FAIL test $name (${mode:-default}) rc=$trc"
      grep -E '^FAIL ' "$tlog" | head -6 || true
      tail -8 "$tlog"; fail=1
    else
      echo "PASS test $name (${mode:-default}) rc=0 tail=$(tail -1 "$tlog")"
    fi
  done
done
run "post-M9 source_docs_audit" bash v3/verify_postm9_fix/source_docs_audit.sh
run "m9 historical trace_audit regression" "$LJ" v3/verify_m9/trace_audit.lua
run "m9 historical ir_metadata_audit regression" "$LJ" v3/verify_m9/ir_metadata_audit.lua
run "m9 historical pre_s2_runtime_probe" "$LJ" v3/verify_m9/pre_s2_evidence.lua
PRE_S2_EVIDENCE="${M9_PRE_S2_PROBE_EVIDENCE:-$ROOT/v3/verify_m9/pre_s2_probe_evidence.txt}"
if [ -f "$PRE_S2_EVIDENCE" ]; then
  run "m9 historical pre_s2_probe_audit" bash v3/verify_m9/pre_s2_probe_audit.sh "$PRE_S2_EVIDENCE"
else
  echo "FAIL missing pinned M9 pre-S2 evidence $PRE_S2_EVIDENCE"; fail=1
fi
for m in 8 7 6 5; do
  for kind in trace_audit ir_metadata_audit; do
    if [ -f "v3/verify_m$m/$kind.lua" ]; then
      run "m$m historical $kind regression" "$LJ" "v3/verify_m$m/$kind.lua"
    else
      echo "FAIL missing historical audit v3/verify_m$m/$kind.lua"; fail=1
    fi
  done
done
if [ "$fail" -eq 0 ]; then
  echo "PASS xi_postm9_fix_verify_core failures=0"; exit 0
else
  echo "FAIL xi_postm9_fix_verify_core failures=$fail"; exit 1
fi
