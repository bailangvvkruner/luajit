#!/bin/bash
# Verifier-only remote clean build + identity capture for M5 candidate.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
echo "PWD=$ROOT"
printf '%s\n' 1798370001 > "$ROOT/.relver"
echo "RELVER=$(cat .relver 2>/dev/null || true)"
make clean >/tmp/xi_m5_verify_clean.log 2>&1
make -j8 >/tmp/xi_m5_verify_build.log 2>&1
rc=$?
echo "BUILD_RC=$rc"
echo "BUILD_WARN_LINES=$(grep -Eic 'warning:' /tmp/xi_m5_verify_build.log || true)"
echo "BUILD_ERR_LINES=$(grep -Eic 'error:' /tmp/xi_m5_verify_build.log || true)"
echo "BUILD_ROLLING_LINES=$(grep -Eic 'rolling back' /tmp/xi_m5_verify_build.log || true)"
tail -8 /tmp/xi_m5_verify_build.log
./src/luajit -v
sha256sum src/luajit
for f in src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c src/lj_xi_jit.c src/lj_record.c src/lj_trace.c src/lj_jit.h src/Makefile.dep; do
  sha256sum "$f"
done
grep -n 'LXIR_VERSION\|XI_SER_FORMAT\|XI_LOOP_' src/lj_xi.h src/lj_xi_ser.c | head -20
