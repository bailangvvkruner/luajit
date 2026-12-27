#!/bin/bash
# Verifier-only frozen candidate own-test baseline (candidate tests unchanged).
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
run_test() {
  local label="$1"; shift
  echo "=== $label ==="
  timeout 300 "$@"
  echo "RC=$?"
}
run_test "selftest" ./src/luajit -e 'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())'
for t in xi_ssa_m0 xi_ssa_m1 xi_ssa_m2 xi_ssa_preload xi_ssa_m3 xi_ssa_m4 xi_ssa_m5; do
  if [ -f "test/v3/$t.lua" ]; then
    run_test "$t default" ./src/luajit "test/v3/$t.lua"
    run_test "$t joff" ./src/luajit -joff "test/v3/$t.lua"
  fi
done
