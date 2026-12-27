#!/bin/bash
# Verifier-only fresh-process stress for M3/M4/M5/M6 harnesses and audits.
# Run inside remote x64 Docker workspace under shared flock.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
LJ=./src/luajit
TMP=/tmp/xi_m6_verify_stress
rm -rf "$TMP"; mkdir -p "$TMP"
M3_DEF="${M3_DEF:-200}"; M3_JOFF="${M3_JOFF:-20}"
M4_DEF="${M4_DEF:-200}"; M4_JOFF="${M4_JOFF:-20}"
M5_DEF="${M5_DEF:-100}"; M5_JOFF="${M5_JOFF:-20}"
M6_DEF="${M6_DEF:-100}"; M6_JOFF="${M6_JOFF:-20}"
TR_DEF="${TR_DEF:-100}"; IR_DEF="${IR_DEF:-20}"
total_runs=0; total_fail=0
stress() { # stress label mode runs script
  local label="$1" mode="$2" runs="$3" script="$4"
  local pass=0 fail=0 expected="" out="$TMP/$label.$mode.out"
  local sha last
  for i in $(seq 1 "$runs"); do
    if [ "$mode" = joff ]; then
      timeout 240 "$LJ" -joff "$script" > "$out" 2>&1
    else
      timeout 240 "$LJ" "$script" > "$out" 2>&1
    fi
    local rc=$?
    total_runs=$((total_runs + 1))
    sha=$(sha256sum "$out" | awk '{print $1}')
    last=$(tail -1 "$out")
    local run_fail=0
    if [ "$rc" -ne 0 ]; then
      run_fail=1
      echo "STRESS_FAIL $label mode=$mode run=$i rc=$rc last=$last"
      grep -E '^FAIL' "$out" | head -8 || true
      cp "$out" "$TMP/fail.$label.$mode.$i.out" 2>/dev/null || true
    elif [ -z "$expected" ]; then
      expected="$sha"
    elif [ "$sha" != "$expected" ]; then
      run_fail=1
      echo "STRESS_SHA_DRIFT $label mode=$mode run=$i sha=$sha expected=$expected last=$last"
      cp "$out" "$TMP/drift.$label.$mode.$i.out" 2>/dev/null || true
    fi
    if [ "$run_fail" -ne 0 ]; then
      fail=$((fail + 1)); total_fail=$((total_fail + 1))
    else
      pass=$((pass + 1))
    fi
    if [ $((i % 50)) -eq 0 ]; then
      echo "STRESS_PROGRESS $label mode=$mode run=$i/$runs pass=$pass fail=$fail"
    fi
  done
  echo "STRESS_SUMMARY label=$label mode=$mode runs=$runs pass=$pass fail=$fail sha=${expected:-none} last=$last"
}
stress m3_diff default "$M3_DEF" test/v3/xi_ssa_m3_diff.lua
stress m3_diff joff "$M3_JOFF" test/v3/xi_ssa_m3_diff.lua
stress m4_diff default "$M4_DEF" test/v3/xi_ssa_m4_diff.lua
stress m4_diff joff "$M4_JOFF" test/v3/xi_ssa_m4_diff.lua
stress m5_diff default "$M5_DEF" test/v3/xi_ssa_m5_diff.lua
stress m5_diff joff "$M5_JOFF" test/v3/xi_ssa_m5_diff.lua
stress m6_diff default "$M6_DEF" test/v3/xi_ssa_m6_diff.lua
stress m6_diff joff "$M6_JOFF" test/v3/xi_ssa_m6_diff.lua
stress m6_trace_audit default "$TR_DEF" v3/verify_m6/trace_audit.lua
stress m6_ir_metadata default "$IR_DEF" v3/verify_m6/ir_metadata_audit.lua
stress m5_trace_audit default "$IR_DEF" v3/verify_m5/trace_audit.lua
stress m5_ir_metadata default "$IR_DEF" v3/verify_m5/ir_metadata_audit.lua
echo "STRESS_TOTAL runs=$total_runs failures=$total_fail"
if [ "$total_fail" -eq 0 ]; then
  echo "PASS xi_m6_fresh_process_stress failures=0"
  exit 0
else
  echo "FAIL xi_m6_fresh_process_stress failures=$total_fail"
  exit 1
fi
