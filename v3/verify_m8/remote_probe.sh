#!/bin/bash
# Verifier-only M8 pure-helper call trace/dynamic-guard probe + direct smoke.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
echo "=== M8 call_helper trace/dynamic-guard probe ==="
timeout 300 ./src/luajit v3/verify_m8/probe_trace.lua
echo "PROBE_RC=$?"
echo "=== call_helper_loop direct smoke ==="
timeout 180 ./src/luajit v3/bench/call_helper_loop.lua 1000
echo "BENCH_CALL_SMOKE_RC=$?"
echo "=== call_helper_loop -joff direct smoke ==="
timeout 180 ./src/luajit -joff v3/bench/call_helper_loop.lua 1000
echo "BENCH_CALL_JOFF_RC=$?"
echo "=== fallback_coercion M7 regression smoke ==="
timeout 180 ./src/luajit v3/bench/fallback_coercion.lua 1000
echo "BENCH_FALLBACK_SMOKE_RC=$?"
echo "=== table_store_loop M6 regression smoke ==="
timeout 180 ./src/luajit v3/bench/table_store_loop.lua 1000
echo "BENCH_TABLE_STORE_RC=$?"
