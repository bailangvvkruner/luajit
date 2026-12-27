#!/bin/bash
# Verifier-only candidate own-test baseline (candidate tests unchanged).
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
run_test() {
  local label="$1"; shift
  echo "=== $label ==="
  timeout 240 "$@"
  echo "RC=$?"
}
run_test "selftest" ./src/luajit -e 'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())'
run_test "xi_ssa_m0 default" ./src/luajit test/v3/xi_ssa_m0.lua
run_test "xi_ssa_m0 joff" ./src/luajit -joff test/v3/xi_ssa_m0.lua
run_test "xi_ssa_m1 default" ./src/luajit test/v3/xi_ssa_m1.lua
run_test "xi_ssa_m1 joff" ./src/luajit -joff test/v3/xi_ssa_m1.lua
run_test "xi_ssa_m2 default" ./src/luajit test/v3/xi_ssa_m2.lua
run_test "xi_ssa_m2 joff" ./src/luajit -joff test/v3/xi_ssa_m2.lua
run_test "xi_ssa_preload default" ./src/luajit test/v3/xi_ssa_preload.lua
run_test "xi_ssa_preload joff" ./src/luajit -joff test/v3/xi_ssa_preload.lua
run_test "xi_ssa_m3 default" ./src/luajit test/v3/xi_ssa_m3.lua
run_test "xi_ssa_m3 joff" ./src/luajit -joff test/v3/xi_ssa_m3.lua
run_test "xi_ssa_m4 default" ./src/luajit test/v3/xi_ssa_m4.lua
run_test "xi_ssa_m4 joff" ./src/luajit -joff test/v3/xi_ssa_m4.lua
run_test "xi_ssa_m4_diff default" ./src/luajit test/v3/xi_ssa_m4_diff.lua
run_test "xi_ssa_m4_diff joff" ./src/luajit -joff test/v3/xi_ssa_m4_diff.lua
