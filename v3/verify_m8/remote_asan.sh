#!/usr/bin/env bash
# Verifier-only M8 remote ASan/UBSan driver: runs v3/scripts/asan.sh with
# SOURCE_DATE_EPOCH pinned to the frozen candidate relver. M8_RELVER must be
# pinned after freeze; placeholder fails closed.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${M8_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL M8_RELVER not pinned to frozen numeric candidate relver: $RELVER"
  exit 2;;
esac
printf '%s\n' "$RELVER" > "$ROOT/.relver"
timeout 3600 env SOURCE_DATE_EPOCH="$RELVER" bash v3/scripts/asan.sh
rc=$?
echo "M8_ASAN_REMOTE_RC=$rc"
exit "$rc"
