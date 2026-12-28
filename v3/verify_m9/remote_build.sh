#!/bin/bash
# Verifier-only remote clean build + identity capture for M9 frozen candidate.
# Run inside unique remote x64 workspace luajit3_x64_m9_verify under shared
# flock /workspace/luajit3/run.lock with timeout on the remote command.
# M9_RELVER must be pinned to the W2-frozen candidate numeric version after
# freeze; the pending placeholder fails closed before freeze. Frozen manifest
# and gate_values must contain no pending placeholders.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${M9_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL M9_RELVER not pinned to frozen numeric candidate relver: $RELVER"
  exit 2;;
esac
echo "PWD=$ROOT"
if ! timeout 120 bash v3/verify_m9/manifest_check.sh; then
  echo "FAIL M9 frozen manifest check failed before build"
  exit 2
fi
if grep -v '^[[:space:]]*#' v3/verify_m9/gate_values.txt |
   grep -q '<PENDING_FREEZE>'; then
  echo "FAIL M9 gate_values.txt still has pending placeholders before build"
  exit 2
fi
printf '%s\n' "$RELVER" > "$ROOT/.relver"
echo "RELVER=$(cat .relver 2>/dev/null || true)"
timeout 600 make clean >/tmp/xi_m9_verify_clean.log 2>&1
timeout 1200 make -j8 >/tmp/xi_m9_verify_build.log 2>&1
rc=$?
echo "BUILD_RC=$rc"
echo "BUILD_WARN_LINES=$(grep -Eic 'warning:' /tmp/xi_m9_verify_build.log || true)"
echo "BUILD_ERR_LINES=$(grep -Eic 'error:' /tmp/xi_m9_verify_build.log || true)"
echo "BUILD_ROLLING_LINES=$(grep -Eic 'rolling back' /tmp/xi_m9_verify_build.log || true)"
tail -12 /tmp/xi_m9_verify_build.log
./src/luajit -v
sha256sum src/luajit
for f in src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c src/lj_xi_jit.c src/lj_record.c src/lj_trace.c src/lj_jit.h src/Makefile.dep; do
  sha256sum "$f"
done
grep -n 'LXIR_VERSION\|XI_SER_FORMAT\|XI_LOOP_' src/lj_xi.h src/lj_xi_ser.c | head -20
exit "$rc"
