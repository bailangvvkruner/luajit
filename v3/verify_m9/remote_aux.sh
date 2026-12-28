#!/bin/bash
# Verifier-only remote auxiliary validation: policy, doc checks, seed, full
# default/-joff test/v3 suite. M9_RELVER must be pinned after candidate freeze.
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
rc=0
echo "=== doc_check ==="
timeout 600 bash v3/scripts/doc_check.sh
r=$?; echo "DOC_CHECK_RC=$r"; [ "$r" -eq 0 ] || rc=1
echo "=== test_platform_policy ==="
timeout 600 bash v3/scripts/test_platform_policy.sh
r=$?; echo "PLATFORM_RC=$r"; [ "$r" -eq 0 ] || rc=1
echo "=== seed_check ==="
timeout 1200 bash v3/scripts/seed_check.sh
r=$?; echo "SEED_CHECK_RC=$r"; [ "$r" -eq 0 ] || rc=1
echo "=== full run.sh ==="
timeout 3600 sh test/v3/run.sh
r=$?; echo "RUNSH_RC=$r"; [ "$r" -eq 0 ] || rc=1
exit "$rc"
