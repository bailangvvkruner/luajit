#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
echo "=== trace probe ==="
timeout 120 ./src/luajit v3/verify_m4/probe_trace.lua
echo "PROBE_RC=$?"
echo "=== stale m3_diff default ==="
timeout 120 ./src/luajit test/v3/xi_ssa_m3_diff.lua
echo "M3DIFF_DEF_RC=$?"
echo "=== stale m3_diff joff ==="
timeout 120 ./src/luajit -joff test/v3/xi_ssa_m3_diff.lua
echo "M3DIFF_JOFF_RC=$?"
