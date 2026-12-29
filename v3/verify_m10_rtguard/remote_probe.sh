#!/usr/bin/env bash
# Verifier-owned CP5 #2 (M10) remote probe/gate driver (runs inside the
# owbuild-builder:bookworm container, workspace luajit3_x64_cp5_verify).
# Candidate mode: exact frozen candidate manifest check before and after the
# three-lane probes, fresh official 2.1 oracle materialized from staged base
# source, fail-closed compare_lanes gate.
# Baseline control mode (CP5_CONTROL_MODE=baseline): runs the pinned clean
# baseline a7dbb4ca for default/-joff/oracle and records expected criterion
# failures; never reports a baseline run as a candidate PASS.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
MODE="${CP5_CONTROL_MODE:-candidate}"
OUT_DIR="${CP5_OUT_DIR:-v3/verify_m10_rtguard/logs}"
case "$OUT_DIR" in
  /*) ;;
  *) OUT_DIR="$ROOT/$OUT_DIR" ;;
esac
case "$OUT_DIR" in
  ""|"/"|"$ROOT") echo "FAIL cp5_remote_probe invalid CP5_OUT_DIR: $OUT_DIR" >&2; exit 2 ;;
esac
mkdir -p "$OUT_DIR"/default "$OUT_DIR"/joff "$OUT_DIR"/oracle "$OUT_DIR"/compare || {
  echo "FAIL cp5_remote_probe cannot create out dir: $OUT_DIR" >&2; exit 2;
}
rm -f "$OUT_DIR"/default/* "$OUT_DIR"/joff/* "$OUT_DIR"/oracle/* "$OUT_DIR"/compare/*
echo "PROBE_MODE=$MODE"
echo "PROBE_OUT_DIR=$OUT_DIR"

PROBES="probe_api probe_resume probe_gc probe_hooks probe_serial probe_reject probe_rtguard"
ORACLE_SRC="${CP5_ORACLE_SRC:-$ROOT/v3/verify_m10_rtguard/oracle_src}"
ORACLE_MANIFEST_SHA="df8fcfa38249fb55210b135038819399912ff630f62170223dabe7a51714f3d4"
ORACLE_COMMIT="b82d612fe6d4d9901e63cb9fb9d7ddd201b03180"
ORACLE_TREE="08b6b9343928584ba1e650c3b56d0187a258ed05"
ORACLE_RELVER="${CP5_ORACLE_RELVER:-}"
CANDIDATE_RELVER="${CP5_CANDIDATE_RELVER:-}"
BASELINE_RELVER="${CP5_BASELINE_RELVER:-1798490173}"
CANDIDATE_MANIFEST="${CP5_CANDIDATE_MANIFEST:-v3/verify_m10_rtguard/candidate_manifest.sha256}"
probe_run_fail=0

fail2() { echo "FAIL cp5_remote_probe $*" >&2; exit 2; }
fail1() { echo "FAIL cp5_remote_probe $*" >&2; exit 1; }

check_candidate_manifest() {
  local phase="$1" rc=0
  local mf="$CANDIDATE_MANIFEST"
  case "$mf" in /*) ;; *) mf="$ROOT/$mf" ;; esac
  if [ ! -s "$mf" ]; then
    echo "FAIL cp5_remote_probe candidate manifest missing/empty during $phase: $mf" >&2
    return 2
  fi
  timeout 120 bash v3/verify_m10_rtguard/manifest_check.sh candidate --root "$ROOT" \
    --manifest "$mf" --expected-sha256 "${CP5_CANDIDATE_MANIFEST_SHA256:-}" \
    >"$OUT_DIR/check_candidate_${phase}.out" 2>"$OUT_DIR/check_candidate_${phase}.err" || rc=$?
  echo "MANIFEST_CANDIDATE_${phase}_RC=$rc"
  cat "$OUT_DIR/check_candidate_${phase}.out"
  if [ -s "$OUT_DIR/check_candidate_${phase}.err" ]; then
    cat "$OUT_DIR/check_candidate_${phase}.err" >&2
  fi
  return "$rc"
}

check_baseline_manifest() {
  local phase="$1" rc=0
  timeout 120 bash v3/verify_m10_rtguard/manifest_check.sh baseline --root "$ROOT" \
    >"$OUT_DIR/check_baseline_${phase}.out" 2>"$OUT_DIR/check_baseline_${phase}.err" || rc=$?
  echo "MANIFEST_BASELINE_${phase}_RC=$rc"
  cat "$OUT_DIR/check_baseline_${phase}.out"
  if [ -s "$OUT_DIR/check_baseline_${phase}.err" ]; then
    cat "$OUT_DIR/check_baseline_${phase}.err" >&2
  fi
  return "$rc"
}

check_oracle_manifest() {
  local phase="$1" rc=0
  if [ ! -d "$ORACLE_SRC/src" ]; then
    echo "FAIL cp5_remote_probe oracle source missing: $ORACLE_SRC" >&2
    return 2
  fi
  timeout 120 bash v3/verify_m10_rtguard/manifest_check.sh oracle --root "$ORACLE_SRC" \
    --manifest "$ROOT/v3/verify_m10_rtguard/oracle_manifest.sha256" \
    --expected-sha256 "$ORACLE_MANIFEST_SHA" \
    >"$OUT_DIR/check_oracle_${phase}.out" 2>"$OUT_DIR/check_oracle_${phase}.err" || rc=$?
  echo "MANIFEST_ORACLE_${phase}_RC=$rc"
  cat "$OUT_DIR/check_oracle_${phase}.out"
  if [ -s "$OUT_DIR/check_oracle_${phase}.err" ]; then
    cat "$OUT_DIR/check_oracle_${phase}.err" >&2
  fi
  return "$rc"
}

# Identity/manifest pins and prechecks.
if [ "$MODE" = "baseline" ]; then
  if [ -n "${CP5_MANIFEST:-}" ]; then
    fail2 "baseline manifest override is not accepted"
  fi
  unset CP5_MANIFEST
  BCOMMIT="${CP5_BASELINE_COMMIT:-a7dbb4cae7afc914797cf0b51b96f325f33d1493}"
  BTREE="${CP5_BASELINE_TREE:-c080ad9cb3fbd5cd381919204eec5d463eff6435}"
  [ "$BCOMMIT" = "a7dbb4cae7afc914797cf0b51b96f325f33d1493" ] || fail2 "baseline commit not pinned a7dbb4ca: $BCOMMIT"
  [ "$BTREE" = "c080ad9cb3fbd5cd381919204eec5d463eff6435" ] || fail2 "baseline tree not pinned c080ad9c: $BTREE"
  [[ "$BASELINE_RELVER" =~ ^[0-9]+$ ]] || fail2 "malformed CP5_BASELINE_RELVER"
  check_baseline_manifest pre || fail2 "baseline manifest check failed before probes"
elif [ "$MODE" = "candidate" ]; then
  CCOMMIT="${CP5_CANDIDATE_COMMIT:-}"
  CTREE="${CP5_CANDIDATE_TREE:-}"
  CANDIDATE_RELVER="${CP5_CANDIDATE_RELVER:-}"
  [ -n "$CCOMMIT" ] && [ -n "$CTREE" ] && [ -n "$CANDIDATE_RELVER" ] &&
    [ -n "${CP5_CANDIDATE_MANIFEST_SHA256:-}" ] ||
    fail2 "explicit CP5_CANDIDATE_COMMIT, CP5_CANDIDATE_TREE, CP5_CANDIDATE_RELVER and CP5_CANDIDATE_MANIFEST_SHA256 are required"
  [[ "$CCOMMIT" =~ ^[0-9a-f]{40}$ ]] || fail2 "malformed CP5_CANDIDATE_COMMIT: $CCOMMIT"
  [[ "$CTREE" =~ ^[0-9a-f]{40}$ ]] || fail2 "malformed CP5_CANDIDATE_TREE: $CTREE"
  [[ "$CANDIDATE_RELVER" =~ ^[0-9]+$ ]] || fail2 "malformed CP5_CANDIDATE_RELVER: $CANDIDATE_RELVER"
  [[ "${CP5_CANDIDATE_MANIFEST_SHA256:-}" =~ ^[0-9a-f]{64}$ ]] || fail2 "malformed CP5_CANDIDATE_MANIFEST_SHA256"
  export CP5_MANIFEST="$CANDIDATE_MANIFEST"
  check_candidate_manifest pre || fail2 "candidate manifest check failed before probes"
else
  fail2 "invalid CP5_CONTROL_MODE: $MODE"
fi

# Candidate or baseline binary must exist and be explicitly identified.
LUA_ROOT="$ROOT/src/luajit"
[ -x "$LUA_ROOT" ] || fail2 "built binary missing at $LUA_ROOT"
if [ "$MODE" = "candidate" ]; then
  EXPECT_RELVER="$CANDIDATE_RELVER"
  EXPECT_COMMIT="$CCOMMIT"
  EXPECT_TREE="$CTREE"
  EXPECT_MANIFEST_SHA="${CP5_CANDIDATE_MANIFEST_SHA256:-}"
else
  EXPECT_RELVER="$BASELINE_RELVER"
  EXPECT_COMMIT="$BCOMMIT"
  EXPECT_TREE="$BTREE"
  EXPECT_MANIFEST_SHA="44bfff7dbe41bbb5f0f2d2579ea5ae320ada2ebf76fd45c19eca24a35ed46930"
fi
ROOT_LUA_SHA="$(sha256sum "$LUA_ROOT" | awk '{print $1}')"
ROOT_LUA_VERSION="$("$LUA_ROOT" -v 2>&1 || true)"
echo "ROOT_LUA_SHA256=$ROOT_LUA_SHA"
echo "ROOT_LUA_VERSION=$ROOT_LUA_VERSION"
echo "EXPECTED_RELVER=$EXPECT_RELVER"
echo "EXPECTED_COMMIT=$EXPECT_COMMIT"
echo "EXPECTED_TREE=$EXPECT_TREE"
case "$ROOT_LUA_VERSION" in
  *"LuaJIT 2.1.$EXPECT_RELVER"*) ;;
  *) fail2 "built binary version/relver mismatch: got '$ROOT_LUA_VERSION' want LuaJIT 2.1.$EXPECT_RELVER" ;;
esac

# Fresh official 2.1 oracle materialized from the exact staged base source.
[ -n "$ORACLE_RELVER" ] || fail2 "explicit CP5_ORACLE_RELVER is required to materialize official oracle"
[[ "$ORACLE_RELVER" =~ ^[0-9]+$ ]] || fail2 "malformed CP5_ORACLE_RELVER: $ORACLE_RELVER"
[ "$ORACLE_RELVER" = "1795877850" ] || fail2 "official oracle relver is not proven base epoch 1795877850: $ORACLE_RELVER"
[ "${CP5_ORACLE_COMMIT:-$ORACLE_COMMIT}" = "$ORACLE_COMMIT" ] || fail2 "official oracle commit mismatch"
[ "${CP5_ORACLE_TREE:-$ORACLE_TREE}" = "$ORACLE_TREE" ] || fail2 "official oracle tree mismatch"
check_oracle_manifest pre || fail2 "official oracle source manifest check failed before build"
printf '%s\n' "$ORACLE_RELVER" > "$ORACLE_SRC/.relver" || fail2 "cannot write oracle .relver"
rm -f /tmp/lj3_cp5_oracle_clean.log /tmp/lj3_cp5_oracle_build.log
(
  cd "$ORACLE_SRC" || exit 2
  timeout 600 make clean >/tmp/lj3_cp5_oracle_clean.log 2>&1 || exit 3
  timeout 1200 make -j"${CP5_BUILD_JOBS:-8}" >/tmp/lj3_cp5_oracle_build.log 2>&1 || exit 4
)
orc_clean=$?
echo "ORACLE_CLEAN_BUILD_RC=$orc_clean"
if [ "$orc_clean" -ne 0 ]; then
  tail -40 /tmp/lj3_cp5_oracle_build.log >&2 2>/dev/null || true
  tail -20 /tmp/lj3_cp5_oracle_clean.log >&2 2>/dev/null || true
  fail1 "official oracle fresh build failed rc=$orc_clean"
fi
orc_warn=$(grep -Eic 'warning:' /tmp/lj3_cp5_oracle_build.log || true)
orc_err=$(grep -Eic 'error:' /tmp/lj3_cp5_oracle_build.log || true)
orc_rolling=$(grep -Eic 'rolling back' /tmp/lj3_cp5_oracle_build.log || true)
echo "ORACLE_BUILD_WARN_LINES=$orc_warn"
echo "ORACLE_BUILD_ERR_LINES=$orc_err"
echo "ORACLE_BUILD_ROLLING_LINES=$orc_rolling"
if [ "$orc_warn" -ne 0 ] || [ "$orc_err" -ne 0 ] || [ "$orc_rolling" -ne 0 ]; then
  fail1 "official oracle build had warning/error/rolling lines"
fi
ORACLE_LUA="$ORACLE_SRC/src/luajit"
[ -x "$ORACLE_LUA" ] || fail1 "official oracle binary missing at $ORACLE_LUA"
ORACLE_LUA_SHA="$(sha256sum "$ORACLE_LUA" | awk '{print $1}')"
ORACLE_LUA_VERSION="$("$ORACLE_LUA" -v 2>&1 || true)"
echo "ORACLE_LUA_SHA256=$ORACLE_LUA_SHA"
echo "ORACLE_PREBUILT_REF_SHA256=36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998"
echo "ORACLE_LUA_VERSION=$ORACLE_LUA_VERSION"
case "$ORACLE_LUA_VERSION" in
  *"LuaJIT 2.1.$ORACLE_RELVER"*) ;;
  *) fail1 "official oracle version/relver mismatch: got '$ORACLE_LUA_VERSION' want LuaJIT 2.1.$ORACLE_RELVER" ;;
esac
check_oracle_manifest post || fail1 "official oracle source manifest check failed after build"
cat > "$OUT_DIR/oracle/meta.txt" <<EOF
LANE=oracle
ORACLE_COMMIT=$ORACLE_COMMIT
ORACLE_TREE=$ORACLE_TREE
ORACLE_RELVER=$ORACLE_RELVER
ORACLE_MANIFEST_SHA256=$ORACLE_MANIFEST_SHA
ORACLE_LUA_SHA256=$ORACLE_LUA_SHA
ORACLE_LUA_VERSION=$ORACLE_LUA_VERSION
ORACLE_LUA_PATH=$ORACLE_LUA
EOF

# Lane metadata for candidate or baseline default/-joff.
LANE_LABEL="$MODE"
if [ "$MODE" = "candidate" ]; then
  META_COMMIT="$CCOMMIT"; META_TREE="$CTREE"; META_RELVER="$CANDIDATE_RELVER"
else
  META_COMMIT="$BCOMMIT"; META_TREE="$BTREE"; META_RELVER="$BASELINE_RELVER"
fi
for lane in default joff; do
  if [ "$MODE" = "candidate" ]; then ll="candidate_${lane}"; else ll="baseline_${lane}"; fi
  cat > "$OUT_DIR/$lane/meta.txt" <<EOF
LANE=$ll
CONTROL_MODE=$MODE
COMMIT=$META_COMMIT
TREE=$META_TREE
RELVER=$META_RELVER
MANIFEST_SHA256=$EXPECT_MANIFEST_SHA
LUA_SHA256=$ROOT_LUA_SHA
LUA_VERSION=$ROOT_LUA_VERSION
LUA_PATH=$LUA_ROOT
EOF
done

run_probe() {
  local lane_label="$1" lane_env="$2" ctrl_env="$3" lua_path="$4" joff="$5" probe="$6"
  local dir="$OUT_DIR/$lane_label"
  local rc=0
  local joff_arg=""
  [ "$joff" = "1" ] && joff_arg="-joff"
  timeout 660 env CP5_LANE="$lane_env" CP5_CONTROL="$ctrl_env" \
    CP5_CHECKHOOK_BUILT="${CP5_CHECKHOOK_BUILT:-0}" CP5_CHECKHOOK_COMPARE="${CP5_CHECKHOOK_COMPARE:-0}" \
    "$lua_path" $joff_arg "v3/verify_m10_rtguard/$probe.lua" \
    >"$dir/$probe.log" 2>"$dir/$probe.err" || rc=$?
  echo "$rc" > "$dir/$probe.rc"
  echo "PROBE_RUN lane=$lane_label probe=$probe rc=$rc"
  if [ "$rc" -ne 0 ]; then
    probe_run_fail=1
    echo "FAIL cp5_remote_probe probe rc=$rc lane=$lane_label probe=$probe" >&2
    [ -s "$dir/$probe.err" ] && tail -20 "$dir/$probe.err" >&2
  fi
}

for p in $PROBES; do
  if [ "$MODE" = "candidate" ]; then
    run_probe default candidate_default candidate "$LUA_ROOT" 0 "$p"
    run_probe joff candidate_joff candidate "$LUA_ROOT" 1 "$p"
  else
    run_probe default baseline_default baseline "$LUA_ROOT" 0 "$p"
    run_probe joff baseline_joff baseline "$LUA_ROOT" 1 "$p"
  fi
  run_probe oracle oracle oracle "$ORACLE_LUA" 0 "$p"
done

# Post-probe manifest checks (fail closed; never masked by probe/compare).
if [ "$MODE" = "candidate" ]; then
  check_candidate_manifest post || fail2 "candidate manifest check failed after probes"
else
  check_baseline_manifest post || fail2 "baseline manifest check failed after probes"
fi
check_oracle_manifest post_probe || fail1 "official oracle manifest check failed after probes"

if [ "$MODE" = "candidate" ]; then
  CMP_LANE_DEFAULT=candidate_default
  CMP_LANE_JOFF=candidate_joff
else
  CMP_LANE_DEFAULT=baseline_default
  CMP_LANE_JOFF=baseline_joff
fi
CMP_RC=0
timeout 120 python3 v3/verify_m10_rtguard/compare_lanes.py \
  --dir-default "$OUT_DIR/default" \
  --dir-joff "$OUT_DIR/joff" \
  --dir-oracle "$OUT_DIR/oracle" \
  --lane-default "$CMP_LANE_DEFAULT" \
  --lane-joff "$CMP_LANE_JOFF" \
  --out-dir "$OUT_DIR/compare" \
  >"$OUT_DIR/compare/stdout.log" 2>"$OUT_DIR/compare/stderr.log"
CMP_RC=$?
echo "$CMP_RC" > "$OUT_DIR/compare/rc.txt"
echo "COMPARE_RC=$CMP_RC"
cat "$OUT_DIR/compare/stdout.log" || true
[ -s "$OUT_DIR/compare/stderr.log" ] && cat "$OUT_DIR/compare/stderr.log" >&2
[ -f "$OUT_DIR/compare/compare_report.txt" ] && cat "$OUT_DIR/compare/compare_report.txt" || true

if [ "$MODE" = "candidate" ]; then
  if [ "$probe_run_fail" -ne 0 ]; then
    fail1 "candidate probe process failure; CP5_PROBE_GATE=FAIL"
  fi
  if [ "$CMP_RC" -ne 0 ] || ! grep -q '^COMPARE_STATUS=PASS' "$OUT_DIR/compare/stdout.log" 2>/dev/null; then
    fail1 "candidate three-lane differential gate failed (compare rc=$CMP_RC); CP5_PROBE_GATE=FAIL"
  fi
  echo "CP5_PROBE_GATE=PASS"
  echo "CP5_CANDIDATE_P1_P13_VERDICT=CANDIDATE_PROBES_PASS_PENDING_HOST_REVIEW"
  rm -f /tmp/lj3_cp5_oracle_clean.log /tmp/lj3_cp5_oracle_build.log
  exit 0
fi

# Baseline control: expected criterion failures are evidence, never a PASS.
if [ "$probe_run_fail" -ne 0 ]; then
  fail1 "baseline probe process failure; baseline control evidence incomplete"
fi
if [ "$CMP_RC" -eq 0 ] || ! grep -q '^COMPARE_STATUS=FAIL' "$OUT_DIR/compare/compare_report.txt" 2>/dev/null; then
  fail1 "baseline control unexpectedly passed differential gate (rc=$CMP_RC); refusing to record baseline as pass"
fi
p4_fail=$(grep -h $'^CP5_CRITERION\tP4\tFAIL' "$OUT_DIR"/default/*.log "$OUT_DIR"/joff/*.log 2>/dev/null | wc -l | tr -d ' ')
p7_fail=$(grep -h $'^CP5_CRITERION\tP7\tFAIL' "$OUT_DIR"/default/*.log "$OUT_DIR"/joff/*.log 2>/dev/null | wc -l | tr -d ' ')
p9_fail=$(grep -h $'^CP5_CRITERION\tP9\tFAIL' "$OUT_DIR"/default/*.log "$OUT_DIR"/joff/*.log 2>/dev/null | wc -l | tr -d ' ')
p13_fail=$(grep -h $'^CP5_CRITERION\tP13\tFAIL' "$OUT_DIR"/default/*.log "$OUT_DIR"/joff/*.log 2>/dev/null | wc -l | tr -d ' ')
echo "BASELINE_EXPECTED_P4_FAILURES=$p4_fail"
echo "BASELINE_EXPECTED_P7_FAILURES=$p7_fail"
echo "BASELINE_EXPECTED_P9_FAILURES=$p9_fail"
echo "BASELINE_EXPECTED_P13_FAILURES=$p13_fail"
if [ "$p4_fail" -eq 0 ] || [ "$p7_fail" -eq 0 ] || [ "$p9_fail" -eq 0 ] || [ "$p13_fail" -eq 0 ]; then
  fail1 "baseline expected failure categories missing p4=$p4_fail p7=$p7_fail p9=$p9_fail p13=$p13_fail"
fi
echo "BASELINE_CONTROL=EVIDENCE_RECORDED_NOT_CANDIDATE_PASS"
echo "CP5_PROBE_GATE=BASELINE_FAIL_EXPECTED_NOT_CANDIDATE_PASS"
rm -f /tmp/lj3_cp5_oracle_clean.log /tmp/lj3_cp5_oracle_build.log
exit 0
