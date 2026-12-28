#!/usr/bin/env bash
# CP3 remote clean build for the current post-M9-fix candidate tree.
# Requires numeric CP3_RELVER. Fail-closed: CP3 manifest/driver precheck and
# post-M9 frozen manifest check run before and after the build; any manifest
# failure overrides BUILD_RC (build success never masks manifest failure).
# Does not edit or weaken historical frozen manifests/verifiers.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${CP3_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL CP3_RELVER not pinned numeric candidate relver: $RELVER"; exit 2;;
esac
for chk in "--manifest-only" "--required-only" "--checkhook-source-only"; do
  if ! timeout 120 bash v3/verify_cp3/driver.sh $chk; then
    echo "FAIL cp3 driver precheck failed before build: $chk (BUILD_RC=not_run)"; exit 2
  fi
done
if ! timeout 120 bash v3/verify_postm9_fix/manifest_check.sh; then
  echo "FAIL post-M9 frozen manifest check failed before CP3 build (BUILD_RC=not_run)"; exit 2
fi
JOBS="${CP3_BUILD_JOBS:-8}"
echo "PWD=$ROOT"
printf '%s\n' "$RELVER" > "$ROOT/.relver" || exit 2
echo "RELVER=$(cat .relver 2>/dev/null || true)"
timeout 600 make clean >/tmp/lj3_cp3_build_clean.log 2>&1
timeout 1200 make -j"$JOBS" >/tmp/lj3_cp3_build.log 2>&1
rc=$?
echo "BUILD_RC=$rc"
echo "BUILD_WARN_LINES=$(grep -Eic 'warning:' /tmp/lj3_cp3_build.log || true)"
echo "BUILD_ERR_LINES=$(grep -Eic 'error:' /tmp/lj3_cp3_build.log || true)"
echo "BUILD_ROLLING_LINES=$(grep -Eic 'rolling back' /tmp/lj3_cp3_build.log || true)"
tail -12 /tmp/lj3_cp3_build.log
if [ -x ./src/luajit ]; then
  ./src/luajit -v || true
  sha256sum src/luajit
  for f in src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c \
           src/lj_xi_jit.c src/lj_record.c src/lj_record.h src/lj_trace.c \
           src/lj_jit.h src/Makefile.dep src/Makefile; do
    [ -f "$f" ] && sha256sum "$f"
  done
else
  echo "FAIL CP3 build binary missing at ./src/luajit"
fi
if [ ! -s v3/verify_cp3/candidate_manifest.sha256 ]; then
  echo "FAIL CP3 manifest missing or empty after build (BUILD_RC=$rc)"; exit 2
fi
if ! timeout 120 bash v3/verify_cp3/driver.sh --manifest-only; then
  echo "FAIL CP3 manifest check failed after build (BUILD_RC=$rc; overriding rc with 2)"; exit 2
fi
if ! timeout 120 bash v3/verify_postm9_fix/manifest_check.sh; then
  echo "FAIL post-M9 frozen manifest check failed after CP3 build (BUILD_RC=$rc; overriding rc with 2)"; exit 2
fi
rm -f /tmp/lj3_cp3_build_clean.log /tmp/lj3_cp3_build.log
if [ "$rc" -ne 0 ]; then
  echo "FAIL cp3_remote_build build_rc=$rc manifest_rc=0"; exit "$rc"
fi
[ -x ./src/luajit ] || { echo "FAIL cp3_remote_build binary missing"; exit 1; }
echo "PASS cp3_remote_build build_rc=0 manifest_rc=0"
exit 0
