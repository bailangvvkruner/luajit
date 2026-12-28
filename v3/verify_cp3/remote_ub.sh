#!/usr/bin/env bash
# CP3 remote UBSan driver for the current post-M9-fix candidate tree. Reuses
# the verifier-owned C2 strict/recover harness unchanged and records the
# honest scope: strict mode instruments src/lj_xi*.c (plus XI-scope tests
# including M6-M9/post-M9 and C2 fuzz), "strict all" is a probe under that same
# split build (not whole-tree strict-zero-UB), and recover mode instruments all
# objects, tolerates pre-existing core runtime diagnostics, and fails if any
# originate in src/lj_xi*.c.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${CP3_RELVER:-<PENDING_FREEZE>}"
case "$RELVER" in ''|'<PENDING_FREEZE>'|*[!0-9]*)
  echo "FAIL CP3_RELVER not pinned numeric candidate relver: $RELVER"; exit 2;;
esac
for chk in "--manifest-only" "--required-only" "--checkhook-source-only"; do
  if ! timeout 120 bash v3/verify_cp3/driver.sh $chk; then
    echo "FAIL cp3 driver precheck failed: $chk"; exit 2
  fi
done
if ! timeout 120 bash v3/verify_postm9_fix/manifest_check.sh; then
  echo "FAIL post-M9 frozen manifest check failed before CP3 UBSan"; exit 2
fi
timeout 7200 env C2_RELVER="$RELVER" C2_UB_JOBS="${CP3_UB_JOBS:-2}" \
  C2_UB_TEST_TIMEOUT="${CP3_UB_TEST_TIMEOUT:-240}" \
  C2_UB_FUZZ_CASES="${CP3_UB_FUZZ_CASES:-300}" \
  bash v3/verify_c2/remote_strict_ub.sh
rc=$?
echo "CP3_UB_REMOTE_RC=$rc"
exit "$rc"
