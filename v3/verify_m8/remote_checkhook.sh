#!/usr/bin/env bash
# Verifier-only M8 remote checkhook build/test driver. M8_RELVER must be
# pinned to the frozen numeric candidate relver after freeze; placeholder
# fails closed.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${M8_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL M8_RELVER not pinned to frozen numeric candidate relver: $RELVER"
  exit 2;;
esac
timeout 3600 env M8_RELVER="$RELVER" bash v3/verify_m8/checkhook_gate.sh
rc=$?
echo "M8_CHECKHOOK_REMOTE_RC=$rc"
exit "$rc"
