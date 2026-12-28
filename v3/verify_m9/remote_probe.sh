#!/bin/bash
# Verifier-only M9 table allocation trace/shape probe + direct workload smoke
# and M5-M8 regression smoke.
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
echo "=== M9 table_alloc raw trace/GC/guard probe ==="
timeout 300 ./src/luajit v3/verify_m9/probe_trace.lua
echo "PROBE_TRACE_RC=$?"
echo "=== M9 pre-S2 runtime probe ==="
timeout 300 ./src/luajit v3/verify_m9/pre_s2_evidence.lua
echo "PROBE_PRE_S2_RC=$?"
echo "=== M9 table_alloc workload/stat probe ==="
timeout 300 ./src/luajit v3/verify_m9/probe_table_alloc.lua
echo "PROBE_TABLE_ALLOC_RC=$?"
echo "=== table_alloc_loop direct smoke ==="
timeout 180 ./src/luajit v3/bench/table_alloc_loop.lua 1000
echo "BENCH_TABLE_ALLOC_SMOKE_RC=$?"
echo "=== table_alloc_loop -joff direct smoke ==="
timeout 180 ./src/luajit -joff v3/bench/table_alloc_loop.lua 1000
echo "BENCH_TABLE_ALLOC_JOFF_RC=$?"
echo "=== call_helper_loop M8 regression smoke ==="
timeout 180 ./src/luajit v3/bench/call_helper_loop.lua 1000
echo "BENCH_CALL_SMOKE_RC=$?"
echo "=== fallback_coercion M7 regression smoke ==="
timeout 180 ./src/luajit v3/bench/fallback_coercion.lua 1000
echo "BENCH_FALLBACK_SMOKE_RC=$?"
echo "=== table_store_loop M6 regression smoke ==="
timeout 180 ./src/luajit v3/bench/table_store_loop.lua 1000
echo "BENCH_TABLE_STORE_RC=$?"
