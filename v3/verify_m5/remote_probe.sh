#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
echo "=== branch/PHI trace probe ==="
timeout 180 ./src/luajit v3/verify_m5/probe_trace.lua
echo "PROBE_RC=$?"
