#!/bin/bash
# Verifier-only M6 table-store raw trace/snapshot/bytecode probe.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
echo "=== table-store loop trace probe ==="
timeout 180 ./src/luajit v3/verify_m6/probe_trace.lua
echo "PROBE_RC=$?"
echo "=== table_store_loop smoke direct ==="
timeout 120 ./src/luajit v3/bench/table_store_loop.lua 1000
echo "BENCH_SMOKE_RC=$?"
