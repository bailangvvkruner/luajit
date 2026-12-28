#!/bin/bash
# Verifier-only remote clean build + identity capture for the post-M9 fix
# candidate. Fail-closed on pending/missing/empty/mismatched manifest
# independently of BUILD_RC: manifest failures always exit 2 and override the
# build result. POSTM9_RELVER must be the frozen numeric candidate relver.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${POSTM9_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL POSTM9_RELVER not pinned to frozen numeric candidate relver: $RELVER"
  exit 2;;
esac
echo "PWD=$ROOT"
manifest_check() {
  local rc=0
  timeout 120 bash v3/verify_postm9_fix/manifest_check.sh || rc=$?
  echo "MANIFEST_CHECK_RC=$rc"
  return "$rc"
}
if ! manifest_check; then
  echo "FAIL post-M9 frozen manifest check failed before build (BUILD_RC=not_run)"
  exit 2
fi
if [ ! -s v3/verify_postm9_fix/frozen_candidate.sha256 ]; then
  echo "FAIL post-M9 manifest missing or empty (BUILD_RC=not_run)"
  exit 2
fi
if grep -v '^[[:space:]]*#' v3/verify_postm9_fix/gate_values.txt |
   grep -q '<PENDING_FREEZE>'; then
  echo "FAIL post-M9 gate_values.txt still has pending placeholders before build"
  exit 2
fi
grep -q '^status=FROZEN$' v3/verify_postm9_fix/gate_values.txt || {
  echo "FAIL post-M9 gate_values.txt status is not FROZEN"; exit 2
}
printf '%s\n' "$RELVER" > "$ROOT/.relver"
echo "RELVER=$(cat .relver 2>/dev/null || true)"
timeout 600 make clean >/tmp/xi_postm9_fix_verify_clean.log 2>&1
timeout 1200 make -j8 >/tmp/xi_postm9_fix_verify_build.log 2>&1
rc=$?
echo "BUILD_RC=$rc"
echo "BUILD_WARN_LINES=$(grep -Eic 'warning:' /tmp/xi_postm9_fix_verify_build.log || true)"
echo "BUILD_ERR_LINES=$(grep -Eic 'error:' /tmp/xi_postm9_fix_verify_build.log || true)"
echo "BUILD_ROLLING_LINES=$(grep -Eic 'rolling back' /tmp/xi_postm9_fix_verify_build.log || true)"
tail -12 /tmp/xi_postm9_fix_verify_build.log
./src/luajit -v || true
sha256sum src/luajit 2>/dev/null || true
for f in src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c src/lj_xi_jit.c src/lj_record.c src/lj_record.h src/lj_trace.c src/lj_jit.h src/Makefile.dep; do
  sha256sum "$f"
done
grep -n 'LXIR_VERSION\|XI_SER_FORMAT\|XI_LOOP_' src/lj_xi.h src/lj_xi_ser.c | head -20
# Re-check manifest identity after the build even if BUILD_RC is nonzero.
if ! manifest_check; then
  echo "FAIL post-M9 manifest check failed after build (BUILD_RC=$rc; overriding rc with 2)"
  exit 2
fi
if [ ! -s v3/verify_postm9_fix/frozen_candidate.sha256 ]; then
  echo "FAIL post-M9 manifest missing/empty after build (BUILD_RC=$rc)"
  exit 2
fi
exit "$rc"
