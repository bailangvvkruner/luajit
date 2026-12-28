#!/usr/bin/env bash
# CP3 remote checkhook driver. CP3_RELVER must be frozen numeric; fails closed
# on CP3 manifest/driver and post-M9 frozen manifest before running gate.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${CP3_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL CP3_RELVER not pinned to frozen numeric candidate relver: $RELVER"
  exit 2;;
esac
for chk in "--manifest-only" "--required-only" "--checkhook-source-only"; do
  if ! timeout 120 bash v3/verify_cp3/driver.sh $chk; then
    echo "FAIL cp3 driver precheck failed: $chk"; exit 2
  fi
done
if ! timeout 120 bash v3/verify_postm9_fix/manifest_check.sh; then
  echo "FAIL post-M9 frozen manifest check failed"; exit 2
fi
timeout 3600 env CP3_RELVER="$RELVER" bash v3/verify_cp3/checkhook_gate.sh
rc=$?
echo "CP3_CHECKHOOK_REMOTE_RC=$rc"
exit "$rc"
