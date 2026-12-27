#!/usr/bin/env bash
# Verifier-only M7 remote checkhook build/test driver.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${M7_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL M7_RELVER not pinned to frozen numeric candidate relver: $RELVER"
  exit 2;;
esac
timeout 1800 env M7_RELVER="$RELVER" bash v3/verify_m7/checkhook_gate.sh
rc=$?
echo "M7_CHECKHOOK_REMOTE_RC=$rc"
exit "$rc"
