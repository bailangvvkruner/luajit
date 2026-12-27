#!/bin/bash
# Verifier-only deterministic gate on the exact combined candidate tree:
#  - fresh processes of candidate-owned test/v3/xi_ssa_m5.lua (default/-joff)
#  - repeated full test/v3/run.sh passes (120/120 invocations each)
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
LJ=./src/luajit
TMP=/tmp/xi_m5_verify_determinism
rm -rf "$TMP"; mkdir -p "$TMP"
IMPL_DEF="${IMPL_M5_DEF:-400}"
IMPL_JOFF="${IMPL_M5_JOFF:-100}"
RUNSH_RUNS="${RUNSH_RUNS:-5}"
total_fail=0

stress_impl() {
  local mode="$1" runs="$2"
  local pass=0 fail=0 expected="" out="$TMP/impl_m5.$mode.out"
  local sha last rc
  for i in $(seq 1 "$runs"); do
    if [ "$mode" = joff ]; then
      timeout 120 "$LJ" -joff test/v3/xi_ssa_m5.lua > "$out" 2>&1
    else
      timeout 120 "$LJ" test/v3/xi_ssa_m5.lua > "$out" 2>&1
    fi
    rc=$?
    sha=$(sha256sum "$out" | awk '{print $1}')
    last=$(tail -1 "$out")
    if [ "$rc" -ne 0 ] || [ "$last" != "PASS xi_ssa_m5" ]; then
      fail=$((fail + 1)); total_fail=$((total_fail + 1))
      echo "DET_IMPL_FAIL mode=$mode run=$i rc=$rc last=$last"
      grep -E '^FAIL' "$out" | head -8 || true
      cp "$out" "$TMP/fail.impl.$mode.$i.out" 2>/dev/null || true
    elif [ -z "$expected" ]; then
      expected="$sha"; pass=$((pass + 1))
    elif [ "$sha" != "$expected" ]; then
      fail=$((fail + 1)); total_fail=$((total_fail + 1))
      echo "DET_IMPL_SHA_DRIFT mode=$mode run=$i sha=$sha expected=$expected last=$last"
    else
      pass=$((pass + 1))
    fi
    if [ $((i % 100)) -eq 0 ]; then
      echo "DET_IMPL_PROGRESS mode=$mode run=$i/$runs pass=$pass fail=$fail"
    fi
  done
  echo "DET_IMPL_SUMMARY label=test/v3/xi_ssa_m5.lua mode=$mode runs=$runs pass=$pass fail=$fail sha=${expected:-none} last=$last"
}

stress_impl default "$IMPL_DEF"
stress_impl joff "$IMPL_JOFF"

run_passes=0; run_fail=0
for p in $(seq 1 "$RUNSH_RUNS"); do
  out="$TMP/runsh.$p.out"
  timeout 1200 sh test/v3/run.sh > "$out" 2>&1
  rc=$?
  headers=$(grep -c '^== test/v3/' "$out" || true)
  fails=$(grep -c '^FAIL ' "$out" || true)
  sha=$(sha256sum "$out" | awk '{print $1}')
  if [ "$rc" -ne 0 ] || [ "$headers" -ne 120 ] || [ "$fails" -ne 0 ]; then
    run_fail=$((run_fail + 1)); total_fail=$((total_fail + 1))
    echo "DET_RUNSH_FAIL pass=$p rc=$rc headers=$headers faillines=$fails sha=$sha"
    grep -E '^FAIL |^ERROR' "$out" | head -12 || true
    cp "$out" "$TMP/fail.runsh.$p.out" 2>/dev/null || true
  else
    run_passes=$((run_passes + 1))
    echo "DET_RUNSH_PASS pass=$p rc=$rc headers=$headers faillines=$fails sha=$sha"
  fi
done
echo "DET_RUNSH_SUMMARY passes=$run_passes failures=$run_fail runs=$RUNSH_RUNS"
echo "DET_TOTAL_TESTS_AND_PASSES impl_runs=$((IMPL_DEF + IMPL_JOFF)) runsh_runs=$RUNSH_RUNS failures=$total_fail"
if [ "$total_fail" -eq 0 ]; then
  echo "PASS xi_m5_determinism_gate failures=0"
  exit 0
else
  echo "FAIL xi_m5_determinism_gate failures=$total_fail"
  exit 1
fi
