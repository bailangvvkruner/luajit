#!/bin/bash
# Verifier-only M5 independent core: differential default/-joff with stdout
# SHA identity, trace audit, IR metadata audit, source/docs audit, plus
# M3/M4 verifier-harness regression.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
LJ=./src/luajit
TMP=/tmp/xi_m5_verify_core
rm -rf "$TMP"; mkdir -p "$TMP"
run() {
  local label="$1"; shift
  echo "=== $label ==="
  timeout 420 "$@"
  echo "RC=$?"
}
cap() { # cap label outfile tailn command...
  local label="$1" out="$2" tailn="$3"; shift 3
  echo "=== $label ==="
  timeout 420 "$@" > "$out" 2>&1
  local rc=$?
  echo "CAPTURE_RC=$rc"
  if [ "$tailn" = "all" ]; then cat "$out"; else tail -n "$tailn" "$out"; fi
  grep -E '^(FAIL|ERROR)' "$out" || true
  return $rc
}
run "selftest" $LJ -e 'local xi=require("jit.xi"); print("SELFTEST", xi._verify_selftest())'
cap "m5_diff default" "$TMP/m5d.out" all $LJ test/v3/xi_ssa_m5_diff.lua
cap "m5_diff joff" "$TMP/m5j.out" all $LJ -joff test/v3/xi_ssa_m5_diff.lua
echo "M5_DIFF_STDOUT_SHA default=$(sha256sum "$TMP/m5d.out" | awk '{print $1}') joff=$(sha256sum "$TMP/m5j.out" | awk '{print $1}')"
echo "M5_DIFF_LINES default=$(wc -l < "$TMP/m5d.out") joff=$(wc -l < "$TMP/m5j.out")"
run "trace_audit" $LJ v3/verify_m5/trace_audit.lua
run "ir_metadata_audit" $LJ v3/verify_m5/ir_metadata_audit.lua
run "source_docs_audit" bash v3/verify_m5/source_docs_audit.sh
if [ -f test/v3/xi_ssa_m4_diff.lua ]; then
  cap "m4_diff default" "$TMP/m4d.out" all $LJ test/v3/xi_ssa_m4_diff.lua
  cap "m4_diff joff" "$TMP/m4j.out" all $LJ -joff test/v3/xi_ssa_m4_diff.lua
  echo "M4_DIFF_STDOUT_SHA default=$(sha256sum "$TMP/m4d.out" | awk '{print $1}') joff=$(sha256sum "$TMP/m4j.out" | awk '{print $1}')"
fi
if [ -f test/v3/xi_ssa_m3_diff.lua ]; then
  cap "m3_diff default" "$TMP/m3d.out" all $LJ test/v3/xi_ssa_m3_diff.lua
  cap "m3_diff joff" "$TMP/m3j.out" all $LJ -joff test/v3/xi_ssa_m3_diff.lua
  echo "M3_DIFF_STDOUT_SHA default=$(sha256sum "$TMP/m3d.out" | awk '{print $1}') joff=$(sha256sum "$TMP/m3j.out" | awk '{print $1}')"
fi
