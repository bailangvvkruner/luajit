#!/bin/bash
# Verifier-only deterministic gate on the exact combined M9 candidate tree:
#  - fresh processes of candidate test/v3/xi_ssa_m9.lua (300 default / 50 joff)
#  - repeated full test/v3/run.sh passes (136/136 invocations each)
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
LJ=./src/luajit
TMP=/tmp/xi_m9_verify_determinism
rm -rf "$TMP"; mkdir -p "$TMP"
IMPL_DEF="${IMPL_M9_DEF:-300}"
IMPL_JOFF="${IMPL_M9_JOFF:-50}"
RUNSH_RUNS="${RUNSH_RUNS:-5}"
RUNSH_EXPECT_HEADERS="${RUNSH_EXPECT_HEADERS:-136}"
total_fail=0
if ! timeout 120 bash v3/verify_m9/manifest_check.sh; then
  echo "FAIL M9 frozen manifest check failed"
  exit 2
fi

stress_impl() {
  local mode="$1" runs="$2"
  local pass=0 fail=0 expected="" out="$TMP/impl_m9.$mode.out"
  local sha last rc
  for i in $(seq 1 "$runs"); do
    if [ "$mode" = joff ]; then
      timeout 300 "$LJ" -joff test/v3/xi_ssa_m9.lua > "$out" 2>&1
    else
      timeout 300 "$LJ" test/v3/xi_ssa_m9.lua > "$out" 2>&1
    fi
    rc=$?
    sha=$(sha256sum "$out" | awk '{print $1}')
    last=$(tail -1 "$out")
    if [ "$rc" -ne 0 ] || ! printf '%s\n' "$last" | grep -q '^PASS'; then
      fail=$((fail + 1)); total_fail=$((total_fail + 1))
      echo "DET_IMPL_FAIL mode=$mode run=$i rc=$rc last=$last"
      grep -E '^FAIL' "$out" | head -8 || true
      cp "$out" "$TMP/fail.impl.$mode.$i.out" 2>/dev/null || true
    elif [ -z "$expected" ]; then
      expected="$sha"; pass=$((pass + 1))
    elif [ "$sha" != "$expected" ]; then
      fail=$((fail + 1)); total_fail=$((total_fail + 1))
      echo "DET_IMPL_SHA_DRIFT mode=$mode run=$i sha=$sha expected=$expected last=$last"
      cp "$out" "$TMP/drift.impl.$mode.$i.out" 2>/dev/null || true
    else
      pass=$((pass + 1))
    fi
    if [ $((i % 50)) -eq 0 ]; then
      echo "DET_IMPL_PROGRESS mode=$mode run=$i/$runs pass=$pass fail=$fail"
    fi
  done
  echo "DET_IMPL_SUMMARY label=test/v3/xi_ssa_m9.lua mode=$mode runs=$runs pass=$pass fail=$fail sha=${expected:-none} last=$last"
}

stress_impl default "$IMPL_DEF"
stress_impl joff "$IMPL_JOFF"

run_passes=0; run_fail=0
for p in $(seq 1 "$RUNSH_RUNS"); do
  out="$TMP/runsh.$p.out"
  timeout 3600 sh test/v3/run.sh > "$out" 2>&1
  rc=$?
  headers=$(grep -c '^== test/v3/' "$out" || true)
  fails=$(grep -c '^FAIL ' "$out" || true)
  sha=$(sha256sum "$out" | awk '{print $1}')
  if [ "$rc" -ne 0 ] || [ "$headers" -ne "$RUNSH_EXPECT_HEADERS" ] || [ "$fails" -ne 0 ]; then
    run_fail=$((run_fail + 1)); total_fail=$((total_fail + 1))
    echo "DET_RUNSH_FAIL pass=$p rc=$rc headers=$headers faillines=$fails sha=$sha"
    grep -E '^FAIL |^ERROR' "$out" | head -12 || true
    cp "$out" "$TMP/fail.runsh.$p.out" 2>/dev/null || true
  else
    run_passes=$((run_passes + 1))
    echo "DET_RUNSH_PASS pass=$p rc=$rc headers=$headers faillines=$fails sha=$sha"
  fi
done
echo "DET_RUNSH_SUMMARY passes=$run_passes failures=$run_fail runs=$RUNSH_RUNS headers_expected=$RUNSH_EXPECT_HEADERS"
echo "DET_TOTAL_TESTS_AND_PASSES impl_runs=$((IMPL_DEF + IMPL_JOFF)) runsh_runs=$RUNSH_RUNS failures=$total_fail"
if [ "$total_fail" -eq 0 ]; then
  echo "PASS xi_m9_determinism_gate failures=0"
  exit 0
else
  echo "FAIL xi_m9_determinism_gate failures=$total_fail"
  exit 1
fi
