#!/usr/bin/env bash
# C2 remote strict-UBSan evidence driver: strict XI scope, strict whole-tree
# probe on the same build, and recover-mode XI baseline. Temporary build dirs
# are removed before exit.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
STRICT_DIR=/tmp/lj3_c2_ub_strict
RECOVER_DIR=/tmp/lj3_c2_ub_recover
rm -rf "$STRICT_DIR" "$RECOVER_DIR"

echo "=== strict UBSan: XI scope build+run ==="
C2_UB_BUILD_DIR="$STRICT_DIR" C2_UB_SCOPE=xi C2_UB_RECOVER=0 \
  timeout 900 bash v3/verify_c2/strict_ub_gate.sh
xi_rc=$?
echo "STRICT_XI_RC=$xi_rc"

echo "=== strict UBSan: whole-tree probe (reuse strict build) ==="
C2_UB_BUILD_DIR="$STRICT_DIR" C2_UB_SKIP_BUILD=1 C2_UB_SCOPE=all C2_UB_RECOVER=0 \
  timeout 1200 bash v3/verify_c2/strict_ub_gate.sh
all_rc=$?
echo "STRICT_ALL_PROBE_RC=$all_rc"

echo "=== recover UBSan: XI scope baseline ==="
C2_UB_BUILD_DIR="$RECOVER_DIR" C2_UB_SCOPE=xi C2_UB_RECOVER=1 \
  timeout 900 bash v3/verify_c2/strict_ub_gate.sh
rec_rc=$?
echo "RECOVER_XI_RC=$rec_rc"

echo "=== recover UBSan: whole-tree probe baseline (reuse recover build) ==="
C2_UB_BUILD_DIR="$RECOVER_DIR" C2_UB_SKIP_BUILD=1 C2_UB_SCOPE=all C2_UB_RECOVER=1 \
  timeout 1200 bash v3/verify_c2/strict_ub_gate.sh
rec_all_rc=$?
echo "RECOVER_ALL_PROBE_RC=$rec_all_rc"

rm -rf "$STRICT_DIR" "$RECOVER_DIR"
echo "C2_STRICT_UB_SUMMARY strict_xi_rc=$xi_rc strict_all_rc=$all_rc recover_xi_rc=$rec_rc recover_all_rc=$rec_all_rc"
if [ "$xi_rc" -eq 0 ] && [ "$all_rc" -eq 0 ] && [ "$rec_rc" -eq 0 ] && [ "$rec_all_rc" -eq 0 ]; then
  echo "C2_STRICT_UB_DONE"
  exit 0
fi
echo "C2_STRICT_UB_FAILED"
exit 1
