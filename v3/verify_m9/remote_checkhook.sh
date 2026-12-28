#!/usr/bin/env bash
# Verifier-only M9 remote checkhook build/test driver. M9_RELVER must be
# pinned to the frozen numeric candidate relver after freeze; placeholder
# fails closed.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${M9_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL M9_RELVER not pinned to frozen numeric candidate relver: $RELVER"
  exit 2;;
esac
if ! timeout 120 bash v3/verify_m9/manifest_check.sh; then
  echo "FAIL M9 frozen manifest check failed"
  exit 2
fi
timeout 3600 env M9_RELVER="$RELVER" bash v3/verify_m9/checkhook_gate.sh
rc=$?
echo "M9_CHECKHOOK_REMOTE_RC=$rc"
exit "$rc"
