#!/bin/bash
# Verifier-only M9 table allocation trace/shape probe + direct workload smoke
# and M5-M8 regression smoke. Aggregates every probe/smoke rc and validates
# expected terminal output; any failure makes the script exit nonzero.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
if ! timeout 120 bash v3/verify_m9/manifest_check.sh; then
  echo "FAIL M9 frozen manifest check failed before probe"
  exit 2
fi
if grep -v '^[[:space:]]*#' v3/verify_m9/gate_values.txt |
   grep -q '<PENDING_FREEZE>'; then
  echo "FAIL M9 gate_values.txt still has pending placeholders before probe"
  exit 2
fi

fail=0
run_checked() { # rc_label expected_regex command...
  local rc_label="$1" expected="$2"
  shift 2
  local out rc
  out="$(mktemp "${TMPDIR:-/tmp}/lj3_m9_probe.XXXXXX")" || {
    echo "FAIL cannot create probe output temp file"
    fail=1
    return 1
  }
  "$@" >"$out" 2>&1
  rc=$?
  cat "$out"
  echo "$rc_label=$rc"
  if [ "$rc" -ne 0 ]; then
    echo "FAIL $rc_label rc=$rc"
    fail=1
  fi
  if [ -n "$expected" ]; then
    if ! grep -Eq -- "$expected" "$out"; then
      echo "FAIL $rc_label expected output missing: $expected"
      fail=1
    fi
  fi
  rm -f "$out"
  return 0
}

echo "=== M9 table_alloc raw trace/GC/guard probe ==="
run_checked PROBE_TRACE_RC \
  '^M9_PROBE[[:space:]]+DONE[[:space:]]+built=true[[:space:]]+checksum1000=1501500[[:space:]]+checksum200000=299580$' \
  timeout 300 ./src/luajit v3/verify_m9/probe_trace.lua
echo "=== M9 pre-S2 runtime probe ==="
run_checked PROBE_PRE_S2_RC \
  '^PASS xi_m9_pre_s2_runtime_probe checks=[0-9]+ failures=0$' \
  timeout 300 ./src/luajit v3/verify_m9/pre_s2_evidence.lua
echo "=== M9 table_alloc workload/stat probe ==="
run_checked PROBE_TABLE_ALLOC_RC \
  '^PASS xi_m9_table_alloc_probe failures=0$' \
  timeout 300 ./src/luajit v3/verify_m9/probe_table_alloc.lua
echo "=== table_alloc_loop direct smoke ==="
run_checked BENCH_TABLE_ALLOC_SMOKE_RC \
  '^PASS table_alloc_loop n=1000 checksum=1501500$' \
  timeout 180 ./src/luajit v3/bench/table_alloc_loop.lua 1000
echo "=== table_alloc_loop -joff direct smoke ==="
run_checked BENCH_TABLE_ALLOC_JOFF_RC \
  '^PASS table_alloc_loop n=1000 checksum=1501500$' \
  timeout 180 ./src/luajit -joff v3/bench/table_alloc_loop.lua 1000
echo "=== call_helper_loop M8 regression smoke ==="
run_checked BENCH_CALL_SMOKE_RC \
  '^PASS call_helper_loop n=1000 checksum=46686$' \
  timeout 180 ./src/luajit v3/bench/call_helper_loop.lua 1000
echo "=== fallback_coercion M7 regression smoke ==="
run_checked BENCH_FALLBACK_SMOKE_RC \
  '^PASS fallback_coercion n=1000 checksum=500500$' \
  timeout 180 ./src/luajit v3/bench/fallback_coercion.lua 1000
echo "=== table_store_loop M6 regression smoke ==="
run_checked BENCH_TABLE_STORE_RC \
  '^PASS table_store_loop n=1000 checksum=49906$' \
  timeout 180 ./src/luajit v3/bench/table_store_loop.lua 1000

if [ "$fail" -eq 0 ]; then
  echo "PASS xi_m9_remote_probe failures=0"
  exit 0
else
  echo "FAIL xi_m9_remote_probe failures=1"
  exit 1
fi
