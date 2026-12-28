#!/usr/bin/env bash
# CP3 audit-scope matrix: historical M7/M8/M9 frozen source_docs_audit scripts
# remain byte-identical and must fail on the post-M9-fix tree because their
# frozen candidate hashes/source boundaries are historical; the current
# post-M9-fix manifest_check and source_docs_audit must pass. This script does
# not alter or weaken any historical audit.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
TMP="${TMPDIR:-/tmp}/lj3_cp3_audit_matrix.$$"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT HUP INT TERM
mkdir -p "$TMP" || exit 2
fail=0
for m in 7 8 9; do
  log="$TMP/m${m}.log"
  timeout 180 bash "v3/verify_m${m}/source_docs_audit.sh" >"$log" 2>&1
  rc=$?
  fail_lines=$(grep -c '^FAIL:' "$log" || true)
  pass_lines=$(grep -c '^PASS xi_m' "$log" || true)
  echo "HISTORICAL_M${m}_AUDIT rc=$rc fail_lines=$fail_lines pass_lines=$pass_lines"
  head -8 "$log"
  if [ "$rc" -eq 0 ]; then
    echo "FAIL cp3_audit_matrix historical M${m} audit unexpectedly passed on post-M9-fix tree"
    fail=1
  fi
  if [ "$fail_lines" -eq 0 ]; then
    echo "FAIL cp3_audit_matrix historical M${m} audit failed without FAIL detail"
    fail=1
  fi
done
if ! timeout 180 bash v3/verify_postm9_fix/manifest_check.sh \
     > "$TMP/postm9_manifest.log" 2>&1; then
  echo "FAIL cp3_audit_matrix current post-M9 manifest_check failed"
  cat "$TMP/postm9_manifest.log"; fail=1
else
  echo "CURRENT_POSTM9_MANIFEST $(tail -1 "$TMP/postm9_manifest.log")"
fi
if ! timeout 180 bash v3/verify_postm9_fix/source_docs_audit.sh \
     > "$TMP/postm9_audit.log" 2>&1; then
  echo "FAIL cp3_audit_matrix current post-M9 source_docs_audit failed"
  cat "$TMP/postm9_audit.log"; fail=1
else
  echo "CURRENT_POSTM9_AUDIT $(tail -1 "$TMP/postm9_audit.log")"
fi
if [ "$fail" -eq 0 ]; then
  echo "PASS cp3_source_docs_audit_matrix historical_expected_failures=3 current_pass=2"
  exit 0
else
  echo "FAIL cp3_source_docs_audit_matrix failures=$fail"; exit 1
fi
