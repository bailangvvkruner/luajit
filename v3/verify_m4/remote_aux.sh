#!/bin/bash
# Verifier-only remote auxiliary validation: platform policy, doc checks, seed.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
printf '%s\n' 1798349186 > "$ROOT/.relver"
rc=0
echo "=== test_platform_policy ==="
timeout 300 bash v3/scripts/test_platform_policy.sh
r=$?; echo "PLATFORM_RC=$r"; [ "$r" -eq 0 ] || rc=1
echo "=== doc_check ==="
timeout 300 bash v3/scripts/doc_check.sh
r=$?; echo "DOC_CHECK_RC=$r"; [ "$r" -eq 0 ] || rc=1
echo "=== seed_check ==="
timeout 600 bash v3/scripts/seed_check.sh
r=$?; echo "SEED_CHECK_RC=$r"; [ "$r" -eq 0 ] || rc=1
exit "$rc"
