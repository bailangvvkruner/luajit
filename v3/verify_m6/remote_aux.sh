#!/bin/bash
# Verifier-only remote auxiliary validation: policy, doc checks, seed, full
# default/-joff test/v3 suite.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
printf '%s\n' 1798371001 > "$ROOT/.relver"
rc=0
echo "=== doc_check ==="
timeout 420 bash v3/scripts/doc_check.sh
r=$?; echo "DOC_CHECK_RC=$r"; [ "$r" -eq 0 ] || rc=1
echo "=== test_platform_policy ==="
timeout 420 bash v3/scripts/test_platform_policy.sh
r=$?; echo "PLATFORM_RC=$r"; [ "$r" -eq 0 ] || rc=1
echo "=== seed_check ==="
timeout 720 bash v3/scripts/seed_check.sh
r=$?; echo "SEED_CHECK_RC=$r"; [ "$r" -eq 0 ] || rc=1
echo "=== full run.sh ==="
timeout 1800 sh test/v3/run.sh
r=$?; echo "RUNSH_RC=$r"; [ "$r" -eq 0 ] || rc=1
exit "$rc"
