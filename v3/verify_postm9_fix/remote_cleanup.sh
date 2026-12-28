#!/usr/bin/env bash
# Verifier-only post-M9 cleanup proof: no leftover checkhook build dirs or
# probe temp files. Does not touch source/worktree, containers, or processes.
# Optionally removes only lj3_postm9_* and xi_postm9_fix_verify_* temp paths
# when POSTM9_CLEANUP_REMOVE=1; otherwise reports leftovers and fails closed.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMPD="${TMPDIR:-/tmp}"
left=0
for pat in "$TMPD"/lj3_postm9_checkhook.* "$TMPD"/lj3_postm9_probe.* \
           "$TMPD"/lj3_postm9_probe_diff.*; do
  for p in $pat; do
    [ -e "$p" ] || continue
    if [ "${POSTM9_CLEANUP_REMOVE:-0}" = "1" ]; then
      rm -rf -- "$p" 2>/dev/null || true
    fi
    if [ -e "$p" ]; then left=$((left + 1)); echo "LEFTOVER_TMP=$p"; fi
  done
done
# Core temp dir is intentionally owned by remote_verify_core; remove only if
# explicitly requested, otherwise it is reported as a verifier artifact.
if [ -d "$TMPD/xi_postm9_fix_verify_core" ]; then
  if [ "${POSTM9_CLEANUP_REMOVE:-0}" = "1" ]; then
    rm -rf -- "$TMPD/xi_postm9_fix_verify_core" 2>/dev/null || true
  fi
  if [ -d "$TMPD/xi_postm9_fix_verify_core" ]; then
    left=$((left + 1)); echo "LEFTOVER_TMP=$TMPD/xi_postm9_fix_verify_core"
  fi
fi
echo "POSTM9_REMOTE_CLEANUP_LEFTOVERS=$left"
echo "POSTM9_REMOTE_CLEANUP_ROOT=$ROOT"
if [ "$left" -eq 0 ]; then
  echo "PASS xi_postm9_fix_remote_cleanup failures=0"
  echo "POSTM9_REMOTE_CLEANUP_PROOF=PASS"
  exit 0
else
  echo "FAIL xi_postm9_fix_remote_cleanup failures=1"
  echo "POSTM9_REMOTE_CLEANUP_PROOF=FAIL"
  exit 1
fi
