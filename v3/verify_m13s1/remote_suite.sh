#!/usr/bin/env bash
# W3 independent diff/probe stability + full test/v3/run.sh both lanes (M13-S1).
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
BIN="$ROOT/src/luajit"
fail1() { echo "FAIL m13s1_verify_suite $*" >&2; exit 1; }
[ -x "$BIN" ] || fail1 "built candidate binary missing: $BIN"
echo "SUITE_ROOT=$ROOT"
echo "SUITE_LUA_SHA256=$(sha256sum "$BIN" | awk '{print $1}')"
echo "=== candidate hashes pre ==="
sha256sum -c v3/verify_m13s1/candidate_files.sha256 || fail1 "candidate file hashes pre mismatch"

suite_fail=0
run_diff() {
  local label="$1" mode="$2" mflag=""
  [ "$mode" = "joff" ] && mflag="-joff"
  local out="/tmp/lj3_m13s1_diff_${label}.out" err="/tmp/lj3_m13s1_diff_${label}.err" rc=0
  timeout 300 env LUA_PATH= LUA_INIT= "$BIN" $mflag test/v3/xi_ssa_m13s1_diff.lua >"$out" 2>"$err" || rc=$?
  echo "DIFF_${label}_RC=$rc"
  cat "$out" || true
  if [ -s "$err" ]; then echo "DIFF_${label}_STDERR:"; cat "$err"; fi
  if [ "$rc" -ne 0 ] || [ -s "$err" ] || grep -q '^FAIL ' "$out" || \
     ! grep -q '^M13S1_DIFF_PASS' "$out"; then
    echo "FAIL m13s1_verify_suite diff $label mode=$mode"
    suite_fail=$((suite_fail + 1))
  fi
  return 0
}
run_diff main_default default
run_diff main_joff joff
sha_main_d="$(sha256sum /tmp/lj3_m13s1_diff_main_default.out | awk '{print $1}')"
sha_main_j="$(sha256sum /tmp/lj3_m13s1_diff_main_joff.out | awk '{print $1}')"
echo "DIFF_MAIN_STDOUT_SHA default=$sha_main_d joff=$sha_main_j"
if [ "$sha_main_d" != "$sha_main_j" ]; then
  echo "FAIL m13s1_verify_suite diff default/-joff stdout parity"
  suite_fail=$((suite_fail + 1))
fi
echo "=== diff x30 both lanes ==="
for lane in default joff; do
  mflag=""; [ "$lane" = joff ] && mflag="-joff"
  ok=0; unique=1; sha_ref=""
  out="/tmp/lj3_m13s1_diffx30_${lane}.out"; err="/tmp/lj3_m13s1_diffx30_${lane}.err"
  for i in $(seq 1 30); do
    rc=0
    timeout 300 env LUA_PATH= LUA_INIT= "$BIN" $mflag test/v3/xi_ssa_m13s1_diff.lua >"$out" 2>"$err" || rc=$?
    if [ "$rc" -eq 0 ] && [ ! -s "$err" ] && grep -q '^M13S1_DIFF_PASS' "$out"; then
      ok=$((ok + 1))
      h="$(sha256sum "$out" | awk '{print $1}')"
      if [ -z "$sha_ref" ]; then sha_ref="$h"; elif [ "$h" != "$sha_ref" ]; then unique=2; fi
    fi
  done
  rm -f "$out" "$err"
  echo "DIFF_X30_LANE=$lane RUNS=30 OK=$ok UNIQUE=$unique SHA=$sha_ref"
  if [ "$ok" -ne 30 ] || [ "$unique" -ne 1 ] || [ -z "$sha_ref" ] || \
     [ "$sha_ref" != "$sha_main_d" ]; then
    echo "FAIL m13s1_verify_suite diff x30 lane=$lane ok=$ok unique=$unique sha=$sha_ref"
    suite_fail=$((suite_fail + 1))
  fi
done
rm -f /tmp/lj3_m13s1_diff_main_default.out /tmp/lj3_m13s1_diff_main_joff.out \
      /tmp/lj3_m13s1_diff_main_default.err /tmp/lj3_m13s1_diff_main_joff.err

echo "=== full test/v3/run.sh both lanes ==="
rm -f /tmp/lj3_m13s1_runsh.log
timeout 1800 env V3_CHECK_INTERNAL_BENCH=1 LUA_PATH= LUA_INIT= sh test/v3/run.sh \
  >/tmp/lj3_m13s1_runsh.log 2>&1
RUNSH_RC=$?
RUNSH_HEADERS=$(grep -c '^== ' /tmp/lj3_m13s1_runsh.log || true)
RUNSH_FAILS=$(grep -c '^FAIL ' /tmp/lj3_m13s1_runsh.log || true)
NEWTEST_HEADERS=$(grep -c '^== test/v3/xi_ssa_m13s1.lua ' /tmp/lj3_m13s1_runsh.log || true)
DIFF_HEADERS=$(grep -c '^== test/v3/xi_ssa_m13s1_diff.lua ' /tmp/lj3_m13s1_runsh.log || true)
TEST_LUA_COUNT=$(ls test/v3/*.lua | wc -l | tr -d ' ')
echo "RUN_SH_RC=$RUNSH_RC"
echo "RUN_SH_HEADERS=$RUNSH_HEADERS"
echo "RUN_SH_FAIL_LINES=$RUNSH_FAILS"
echo "RUN_SH_CANDIDATE_TEST_LANE_HEADERS=$NEWTEST_HEADERS"
echo "RUN_SH_DIFF_TEST_LANE_HEADERS=$DIFF_HEADERS"
echo "TEST_V3_LUA_COUNT=$TEST_LUA_COUNT"
echo "--- full run.sh output begin ---"
cat /tmp/lj3_m13s1_runsh.log || true
echo "--- full run.sh output end ---"
if [ "$RUNSH_RC" -ne 0 ] || [ "$RUNSH_FAILS" -ne 0 ] || \
   [ "$RUNSH_HEADERS" -ne $((TEST_LUA_COUNT * 2)) ] || \
   [ "$NEWTEST_HEADERS" -ne 2 ] || [ "$DIFF_HEADERS" -ne 2 ]; then
  echo "FAIL m13s1_verify_suite full run.sh rc=$RUNSH_RC fails=$RUNSH_FAILS headers=$RUNSH_HEADERS count=$TEST_LUA_COUNT new=$NEWTEST_HEADERS diff=$DIFF_HEADERS"
  suite_fail=$((suite_fail + 1))
fi
rm -f /tmp/lj3_m13s1_runsh.log

echo "=== candidate hashes post ==="
sha256sum -c v3/verify_m13s1/candidate_files.sha256 || fail1 "candidate file hashes post mismatch"
echo "M13S1_SUITE_FAILURES=$suite_fail"
if [ "$suite_fail" -ne 0 ]; then
  echo "M13S1_DIFF_RUNSH_GATE=FAIL"
  exit 1
fi
echo "M13S1_DIFF_RUNSH_GATE=PASS"
exit 0
