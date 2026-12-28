#!/usr/bin/env bash
# CP3 remote runtime negative mutation driver for the checkhook gate.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${CP3_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL CP3_RELVER not pinned numeric candidate relver: $RELVER"; exit 2;;
esac
for chk in "--manifest-only" "--required-only" "--checkhook-source-only"; do
  if ! timeout 120 bash v3/verify_cp3/driver.sh $chk; then
    echo "FAIL cp3 driver precheck failed: $chk"; exit 2
  fi
done
timeout 3600 env CP3_RELVER="$RELVER" bash v3/verify_cp3/checkhook_mutation_test.sh
rc=$?
echo "CP3_CHECKHOOK_MUTATION_REMOTE_RC=$rc"
exit "$rc"
