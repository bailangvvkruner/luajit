#!/bin/bash
# Verifier-only frozen candidate own-test baseline (candidate tests unchanged).
# Runs selftest and M0-M9 implementation tests in default and -joff modes.
# Fails closed if any expected candidate test is missing.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
rc_all=0
run_test() {
  local label="$1"; shift
  echo "=== $label ==="
  timeout 660 "$@"
  local rc=$?
  echo "RC=$rc"
  [ "$rc" -eq 0 ] || rc_all=1
}
if ! timeout 120 bash v3/verify_m9/manifest_check.sh; then
  echo "FAIL M9 frozen manifest check failed"
  exit 2
fi
run_test "selftest" ./src/luajit -e 'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())'
for t in xi_ssa_m0 xi_ssa_m1 xi_ssa_m2 xi_ssa_preload xi_ssa_m3 xi_ssa_m4 xi_ssa_m5 xi_ssa_m6 xi_ssa_m7 xi_ssa_m8 xi_ssa_m9; do
  if [ -f "test/v3/$t.lua" ]; then
    run_test "$t default" ./src/luajit "test/v3/$t.lua"
    run_test "$t joff" ./src/luajit -joff "test/v3/$t.lua"
  else
    echo "MISSING test/v3/$t.lua"
    rc_all=1
  fi
done
exit "$rc_all"
