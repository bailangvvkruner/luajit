#!/usr/bin/env bash
# Verifier-only post-M9 remote checkhook driver. POSTM9_RELVER must be frozen
# numeric; fails closed on manifest/gate values.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${POSTM9_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL POSTM9_RELVER not pinned to frozen numeric candidate relver: $RELVER"
  exit 2;;
esac
if ! timeout 120 bash v3/verify_postm9_fix/manifest_check.sh; then
  echo "FAIL post-M9 frozen manifest check failed"; exit 2
fi
if grep -v '^[[:space:]]*#' v3/verify_postm9_fix/gate_values.txt |
   grep -q '<PENDING_FREEZE>'; then
  echo "FAIL post-M9 gate_values.txt still has pending placeholders"; exit 2
fi
timeout 3600 env POSTM9_RELVER="$RELVER" bash v3/verify_postm9_fix/checkhook_gate.sh
rc=$?
echo "POSTM9_CHECKHOOK_REMOTE_RC=$rc"
exit "$rc"
