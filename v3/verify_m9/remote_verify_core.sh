#!/bin/bash
# Verifier-only M9 independent core: differential default/-joff with stdout
# SHA identity, M0-M9 diffs, M9 trace/IR/source/docs audits, pre-S2 probe
# evidence audit, and M8/M7/M6/M5 trace/IR regression audits. Cross-mode stdout
# byte-identical gate enforced for every differential script.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
LJ=./src/luajit
TMP=/tmp/xi_m9_verify_core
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
cap_diff() { # cap_diff label script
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
    fail=1
    echo "FAIL diff rc label=$label default=$rc_d joff=$rc_j"
  fi
  if [ "$sha_d" != "$sha_j" ]; then
    fail=1
    echo "FAIL cross-mode stdout SHA mismatch label=$label"
  fi
}
if ! timeout 120 bash v3/verify_m9/manifest_check.sh; then
  echo "FAIL M9 frozen manifest check failed"
  exit 2
fi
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
  "xi_ssa_m9_diff:test/v3/xi_ssa_m9_diff.lua"; do
  label=${pair%%:*}; script=${pair#*:}
  if [ -f "$script" ]; then
    cap_diff "$label" "$script"
  else
    echo "MISSING $script"
    fail=1
  fi
done
run "m9 trace_audit" "$LJ" v3/verify_m9/trace_audit.lua
run "m9 ir_metadata_audit" "$LJ" v3/verify_m9/ir_metadata_audit.lua
run "m9 source_docs_audit" bash v3/verify_m9/source_docs_audit.sh
run "m9 pre_s2_runtime_probe" "$LJ" v3/verify_m9/pre_s2_evidence.lua
PRE_S2_EVIDENCE="${M9_PRE_S2_PROBE_EVIDENCE:-$ROOT/v3/verify_m9/pre_s2_probe_evidence.txt}"
if [ -f "$PRE_S2_EVIDENCE" ]; then
  run "m9 pre_s2_probe_audit" bash v3/verify_m9/pre_s2_probe_audit.sh "$PRE_S2_EVIDENCE"
else
  echo "FAIL missing required pre-S2 probe evidence $PRE_S2_EVIDENCE"
  fail=1
fi
if [ -f v3/verify_m8/trace_audit.lua ]; then
  run "m8 historical trace_audit regression" "$LJ" v3/verify_m8/trace_audit.lua
else
  echo "FAIL missing required historical audit v3/verify_m8/trace_audit.lua"
  fail=1
fi
if [ -f v3/verify_m8/ir_metadata_audit.lua ]; then
  run "m8 historical ir_metadata_audit regression" \
    "$LJ" v3/verify_m8/ir_metadata_audit.lua
else
  echo "FAIL missing required historical audit v3/verify_m8/ir_metadata_audit.lua"
  fail=1
fi
if [ -f v3/verify_m7/trace_audit.lua ]; then
  run "m7 historical trace_audit regression" "$LJ" v3/verify_m7/trace_audit.lua
else
  echo "FAIL missing required historical audit v3/verify_m7/trace_audit.lua"
  fail=1
fi
if [ -f v3/verify_m7/ir_metadata_audit.lua ]; then
  run "m7 historical ir_metadata_audit regression" \
    "$LJ" v3/verify_m7/ir_metadata_audit.lua
else
  echo "FAIL missing required historical audit v3/verify_m7/ir_metadata_audit.lua"
  fail=1
fi
if [ -f v3/verify_m6/trace_audit.lua ]; then
  run "m6 historical trace_audit regression" "$LJ" v3/verify_m6/trace_audit.lua
else
  echo "FAIL missing required historical audit v3/verify_m6/trace_audit.lua"
  fail=1
fi
if [ -f v3/verify_m6/ir_metadata_audit.lua ]; then
  run "m6 historical ir_metadata_audit regression" \
    "$LJ" v3/verify_m6/ir_metadata_audit.lua
else
  echo "FAIL missing required historical audit v3/verify_m6/ir_metadata_audit.lua"
  fail=1
fi
if [ -f v3/verify_m5/trace_audit.lua ]; then
  run "m5 historical trace_audit regression" "$LJ" v3/verify_m5/trace_audit.lua
else
  echo "FAIL missing required historical audit v3/verify_m5/trace_audit.lua"
  fail=1
fi
if [ -f v3/verify_m5/ir_metadata_audit.lua ]; then
  run "m5 historical ir_metadata_audit regression" \
    "$LJ" v3/verify_m5/ir_metadata_audit.lua
else
  echo "FAIL missing required historical audit v3/verify_m5/ir_metadata_audit.lua"
  fail=1
fi
if [ "$fail" -eq 0 ]; then
  echo "PASS xi_m9_verify_core failures=0"
  exit 0
else
  echo "FAIL xi_m9_verify_core failures=$fail"
  exit 1
fi
