#!/usr/bin/env bash
# C2 remote checkhook build/test driver.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
timeout 900 bash v3/verify_c2/checkhook_gate.sh
rc=$?
echo "C2_CHECKHOOK_REMOTE_RC=$rc"
exit "$rc"
