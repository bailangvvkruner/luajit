#!/bin/bash
# Verifier-only repeated differential runs to check for flaky trace counts.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
LJ=./src/luajit
TMP=/tmp/xi_m4_verify_repeat
rm -rf "$TMP"; mkdir -p "$TMP"
fail=0
run_repeat() { # run_repeat label script n
  local label="$1" script="$2" n="$3" mode sha prev=""
  for mode in default joff; do
    for i in $(seq 1 "$n"); do
      if [ "$mode" = joff ]; then
        timeout 120 $LJ -joff "$script" > "$TMP/$label.$mode.$i.out" 2>&1
      else
        timeout 120 $LJ "$script" > "$TMP/$label.$mode.$i.out" 2>&1
      fi
      rc=$?
      sha=$(sha256sum "$TMP/$label.$mode.$i.out" | awk '{print $1}')
      echo "REPEAT $label $mode run=$i rc=$rc sha=$sha tail=$(tail -1 "$TMP/$label.$mode.$i.out")"
      if [ "$rc" != 0 ]; then fail=$((fail + 1)); fi
      if [ -n "$prev" ] && [ "$sha" != "$prev" ]; then
        echo "FAIL repeat sha drift $label $mode run=$i"
        fail=$((fail + 1))
      fi
      prev=$sha
    done
  done
}
run_repeat m4 test/v3/xi_ssa_m4_diff.lua 5
run_repeat m3 test/v3/xi_ssa_m3_diff.lua 3
if [ "$fail" -eq 0 ]; then
  echo "PASS xi_m4_repeat_runs failures=0"
  exit 0
else
  echo "FAIL xi_m4_repeat_runs failures=$fail"
  exit 1
fi
