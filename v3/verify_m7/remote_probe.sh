#!/bin/bash
# Verifier-only M7 fallback-coercion + store-string raw trace snapshot probe.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
echo "=== M7 fallback_coercion trace probe ==="
timeout 240 ./src/luajit v3/verify_m7/probe_trace.lua
echo "PROBE_RC=$?"
echo "=== fallback_coercion direct smoke ==="
timeout 180 ./src/luajit v3/bench/fallback_coercion.lua 1000
echo "BENCH_FALLBACK_SMOKE_RC=$?"
echo "=== fallback_coercion -joff direct smoke ==="
timeout 180 ./src/luajit -joff v3/bench/fallback_coercion.lua 1000
echo "BENCH_FALLBACK_JOFF_RC=$?"
echo "=== table_store_loop M6 regression smoke ==="
timeout 180 ./src/luajit v3/bench/table_store_loop.lua 1000
echo "BENCH_TABLE_STORE_RC=$?"
