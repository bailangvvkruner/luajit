#!/usr/bin/env bash
# Verifier-only M9 remote ASan/UBSan driver: runs v3/scripts/asan.sh with
# SOURCE_DATE_EPOCH pinned to the frozen candidate relver. M9_RELVER must be
# pinned after freeze; placeholder fails closed.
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
printf '%s\n' "$RELVER" > "$ROOT/.relver"
timeout 3600 env SOURCE_DATE_EPOCH="$RELVER" bash v3/scripts/asan.sh
rc=$?
echo "M9_ASAN_REMOTE_RC=$rc"
exit "$rc"
