#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
echo "PWD=$ROOT"
echo "RELVER=$(cat .relver 2>/dev/null || true)"
make clean >/tmp/xi_m3_clean.log 2>&1
make -j8 >/tmp/xi_m3_build.log 2>&1
rc=$?
echo "BUILD_RC=$rc"
echo "BUILD_WARN_ERROR_LINES=$(grep -Eic 'warning:|error:' /tmp/xi_m3_build.log || true)"
tail -5 /tmp/xi_m3_build.log
./src/luajit -v
sha256sum src/luajit
for f in src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c src/lj_xi_jit.c src/lj_record.c src/lj_trace.c src/lj_jit.h; do
  sha256sum "$f"
done
run_test() {
  local label="$1"; shift
  echo "=== $label ==="
  timeout 180 "$@"
  echo "RC=$?"
}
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
run_test "xi_ssa_diff default" ./src/luajit test/v3/xi_ssa_diff.lua
run_test "xi_ssa_diff joff" ./src/luajit -joff test/v3/xi_ssa_diff.lua
run_test "xi_ssa_m1_diff default" ./src/luajit test/v3/xi_ssa_m1_diff.lua
run_test "xi_ssa_m1_diff joff" ./src/luajit -joff test/v3/xi_ssa_m1_diff.lua
run_test "xi_ssa_m2_diff default" ./src/luajit test/v3/xi_ssa_m2_diff.lua
run_test "xi_ssa_m2_diff joff" ./src/luajit -joff test/v3/xi_ssa_m2_diff.lua
run_test "xi_ssa_m3_diff default" ./src/luajit test/v3/xi_ssa_m3_diff.lua
run_test "xi_ssa_m3_diff joff" ./src/luajit -joff test/v3/xi_ssa_m3_diff.lua
run_test "xi_ssa_preload_diff default" ./src/luajit test/v3/xi_ssa_preload_diff.lua
run_test "xi_ssa_preload_diff joff" ./src/luajit -joff test/v3/xi_ssa_preload_diff.lua
run_test "trace_audit default" ./src/luajit v3/verify_m3/trace_audit.lua
run_test "doc_check" bash v3/scripts/doc_check.sh
