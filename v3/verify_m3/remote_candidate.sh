#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
echo "PWD=$ROOT"
echo "RELVER=$(cat .relver 2>/dev/null || true)"
make clean >/tmp/xi_cand_clean.log 2>&1
make -j8 >/tmp/xi_cand_build.log 2>&1
rc=$?
echo "BUILD_RC=$rc"
echo "BUILD_WARN_ERROR_LINES=$(grep -Eic 'warning:|error:' /tmp/xi_cand_build.log || true)"
tail -5 /tmp/xi_cand_build.log
./src/luajit -v
sha256sum src/luajit
echo "=== probe ==="
./src/luajit v3/verify_m3/candidate_probe.lua
echo "PROBE_RC=$?"
echo "=== preload default ==="
./src/luajit test/v3/xi_ssa_preload.lua
echo "PRELOAD_DEFAULT_RC=$?"
echo "=== preload -joff ==="
./src/luajit -joff test/v3/xi_ssa_preload.lua
echo "PRELOAD_JOFF_RC=$?"
echo "=== m3 default ==="
./src/luajit test/v3/xi_ssa_m3.lua
echo "M3_DEFAULT_RC=$?"
echo "=== m3 -joff ==="
./src/luajit -joff test/v3/xi_ssa_m3.lua
echo "M3_JOFF_RC=$?"
