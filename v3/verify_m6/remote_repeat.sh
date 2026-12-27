#!/bin/bash
# Verifier-only repeated differential/audit runs to check for flaky trace counts.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
LJ=./src/luajit
TMP=/tmp/xi_m6_verify_repeat
rm -rf "$TMP"; mkdir -p "$TMP"
fail=0
run_repeat() { # run_repeat label script n
  local label="$1" script="$2" n="$3" mode sha prev rc
  for mode in default joff; do
    prev=""
    for i in $(seq 1 "$n"); do
      if [ "$mode" = joff ]; then
        timeout 360 "$LJ" -joff "$script" > "$TMP/$label.$mode.$i.out" 2>&1
      else
        timeout 360 "$LJ" "$script" > "$TMP/$label.$mode.$i.out" 2>&1
      fi
      rc=$?
      sha=$(sha256sum "$TMP/$label.$mode.$i.out" | awk '{print $1}')
      echo "REPEAT $label $mode run=$i rc=$rc sha=$sha tail=$(tail -1 "$TMP/$label.$mode.$i.out")"
      if [ "$rc" -ne 0 ]; then fail=$((fail + 1)); fi
      if [ -n "$prev" ] && [ "$sha" != "$prev" ]; then
        echo "FAIL repeat sha drift $label $mode run=$i"
        fail=$((fail + 1))
      fi
      prev=$sha
    done
  done
}
run_repeat m6 test/v3/xi_ssa_m6_diff.lua 5
run_repeat m5 test/v3/xi_ssa_m5_diff.lua 3
for i in 1 2 3 4 5; do
  timeout 360 "$LJ" v3/verify_m6/trace_audit.lua > "$TMP/trace.$i.out" 2>&1
  rc=$?
  echo "REPEAT m6_trace run=$i rc=$rc tail=$(tail -1 "$TMP/trace.$i.out")"
  [ "$rc" -eq 0 ] || fail=$((fail + 1))
done
for i in 1 2 3; do
  timeout 360 "$LJ" v3/verify_m6/ir_metadata_audit.lua > "$TMP/ir.$i.out" 2>&1
  rc=$?
  echo "REPEAT m6_ir_metadata run=$i rc=$rc tail=$(tail -1 "$TMP/ir.$i.out")"
  [ "$rc" -eq 0 ] || fail=$((fail + 1))
done
if [ "$fail" -eq 0 ]; then
  echo "PASS xi_m6_repeat_runs failures=0"
  exit 0
else
  echo "FAIL xi_m6_repeat_runs failures=$fail"
  exit 1
fi
