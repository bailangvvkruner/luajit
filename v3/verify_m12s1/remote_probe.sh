#!/usr/bin/env bash
# Verifier-owned M12-S1 remote three-lane probe gate. Runs inside
# owbuild-builder:bookworm container, workspace luajit3_x64_m12s1_verify.
# Candidate default / -joff / official 2.1 oracle differential with exact
# frozen manifests before and after, fresh oracle build from pinned source,
# and fail-closed comparator. Never reports baseline/control as candidate PASS.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
OUT_DIR="${M12S1_OUT_DIR:-v3/verify_m12s1/logs}"
case "$OUT_DIR" in
  /*) ;;
  *) OUT_DIR="$ROOT/$OUT_DIR" ;;
esac
case "$OUT_DIR" in
  ""|"/"|"$ROOT")
    echo "FAIL m12s1_remote_probe invalid M12S1_OUT_DIR: $OUT_DIR" >&2; exit 2 ;;
esac
mkdir -p "$OUT_DIR"/default "$OUT_DIR"/joff "$OUT_DIR"/oracle "$OUT_DIR"/compare || {
  echo "FAIL m12s1_remote_probe cannot create out dir: $OUT_DIR" >&2; exit 2;
}
rm -f "$OUT_DIR"/default/* "$OUT_DIR"/joff/* "$OUT_DIR"/oracle/* "$OUT_DIR"/compare/*

PROBES="probe_alloc probe_raw probe_gcbarrier probe_aftereffect probe_predecline probe_cfg probe_gcdeleg probe_hooks_meta probe_negative probe_api_compat probe_serial probe_legacy probe_stats probe_random"
CANDIDATE_MANIFEST="${M12S1_CANDIDATE_MANIFEST:-v3/verify_m12s1/candidate_manifest.sha256}"
ORACLE_SRC="${M12S1_ORACLE_SRC:-$ROOT/v3/verify_m12s1/oracle_src}"
ORACLE_MANIFEST="$ROOT/v3/verify_m12s1/oracle_manifest.sha256"
ORACLE_MANIFEST_SHA="9f5e02d67e50c3c76d01799b214f15bb6fbb5e61931cccf81248c00bcc2941ec"
ORACLE_COMMIT="b82d612fe6d4d9901e63cb9fb9d7ddd201b03180"
ORACLE_TREE="08b6b9343928584ba1e650c3b56d0187a258ed05"
ORACLE_RELVER_PIN="1795877850"
probe_run_fail=0

fail2() { echo "FAIL m12s1_remote_probe $*" >&2; exit 2; }
fail1() { echo "FAIL m12s1_remote_probe $*" >&2; exit 1; }

CCOMMIT="${M12S1_CANDIDATE_COMMIT:-}"
CTREE="${M12S1_CANDIDATE_TREE:-}"
CANDIDATE_RELVER="${M12S1_CANDIDATE_RELVER:-}"
CANDIDATE_MANIFEST_SHA256="${M12S1_CANDIDATE_MANIFEST_SHA256:-}"
CANDIDATE_LUA_SHA256="${M12S1_CANDIDATE_LUA_SHA256:-}"
[ -n "$CCOMMIT" ] && [ -n "$CTREE" ] && [ -n "$CANDIDATE_RELVER" ] &&
  [ -n "$CANDIDATE_MANIFEST_SHA256" ] && [ -n "$CANDIDATE_LUA_SHA256" ] ||
  fail2 "explicit M12S1_CANDIDATE_COMMIT, M12S1_CANDIDATE_TREE, M12S1_CANDIDATE_RELVER, M12S1_CANDIDATE_MANIFEST_SHA256 and M12S1_CANDIDATE_LUA_SHA256 are required"
[[ "$CCOMMIT" =~ ^[0-9a-f]{40}$ ]] || fail2 "malformed M12S1_CANDIDATE_COMMIT: $CCOMMIT"
[[ "$CTREE" =~ ^[0-9a-f]{40}$ ]] || fail2 "malformed M12S1_CANDIDATE_TREE: $CTREE"
[[ "$CANDIDATE_RELVER" =~ ^[0-9]+$ ]] || fail2 "malformed M12S1_CANDIDATE_RELVER: $CANDIDATE_RELVER"
[[ "$CANDIDATE_MANIFEST_SHA256" =~ ^[0-9a-f]{64}$ ]] || fail2 "malformed M12S1_CANDIDATE_MANIFEST_SHA256"
[[ "$CANDIDATE_LUA_SHA256" =~ ^[0-9a-f]{64}$ ]] || fail2 "malformed M12S1_CANDIDATE_LUA_SHA256"
export M12S1_CANDIDATE_COMMIT="$CCOMMIT" M12S1_CANDIDATE_TREE="$CTREE" \
       M12S1_CANDIDATE_RELVER="$CANDIDATE_RELVER" \
       M12S1_CANDIDATE_MANIFEST_SHA256="$CANDIDATE_MANIFEST_SHA256"
export M12S1_CANDIDATE_COMMIT
echo "PROBE_MODE=candidate"
echo "PROBE_OUT_DIR=$OUT_DIR"
echo "CANDIDATE_COMMIT=$CCOMMIT"
echo "CANDIDATE_TREE=$CTREE"
echo "CANDIDATE_RELVER=$CANDIDATE_RELVER"
echo "CANDIDATE_MANIFEST_SHA256=$CANDIDATE_MANIFEST_SHA256"
echo "CANDIDATE_LUA_SHA256=$CANDIDATE_LUA_SHA256"

check_candidate_manifest() {
  local phase="$1" rc=0
  local mf="$CANDIDATE_MANIFEST"
  case "$mf" in /*) ;; *) mf="$ROOT/$mf" ;; esac
  if [ ! -s "$mf" ]; then
    echo "FAIL m12s1_remote_probe candidate manifest missing/empty during $phase: $mf" >&2
    return 2
  fi
  timeout 120 bash v3/verify_m12s1/manifest_check.sh candidate --root "$ROOT" \
    --manifest "$mf" --expected-sha256 "$CANDIDATE_MANIFEST_SHA256" \
    >"$OUT_DIR/check_candidate_${phase}.out" 2>"$OUT_DIR/check_candidate_${phase}.err" || rc=$?
  echo "MANIFEST_CANDIDATE_${phase}_RC=$rc"
  cat "$OUT_DIR/check_candidate_${phase}.out"
  [ -s "$OUT_DIR/check_candidate_${phase}.err" ] && cat "$OUT_DIR/check_candidate_${phase}.err" >&2
  return "$rc"
}

check_oracle_manifest() {
  local phase="$1" rc=0
  if [ ! -d "$ORACLE_SRC/src" ]; then
    echo "FAIL m12s1_remote_probe oracle source missing: $ORACLE_SRC" >&2
    return 2
  fi
  timeout 120 bash v3/verify_m12s1/manifest_check.sh oracle --root "$ORACLE_SRC" \
    --manifest "$ORACLE_MANIFEST" --expected-sha256 "$ORACLE_MANIFEST_SHA" \
    >"$OUT_DIR/check_oracle_${phase}.out" 2>"$OUT_DIR/check_oracle_${phase}.err" || rc=$?
  echo "MANIFEST_ORACLE_${phase}_RC=$rc"
  cat "$OUT_DIR/check_oracle_${phase}.out"
  [ -s "$OUT_DIR/check_oracle_${phase}.err" ] && cat "$OUT_DIR/check_oracle_${phase}.err" >&2
  return "$rc"
}

check_candidate_manifest pre || fail2 "candidate manifest check failed before probes"
ORACLE_RELVER="${M12S1_ORACLE_RELVER:-}"
[ -n "$ORACLE_RELVER" ] || fail2 "explicit M12S1_ORACLE_RELVER is required to materialize official oracle"
[[ "$ORACLE_RELVER" =~ ^[0-9]+$ ]] || fail2 "malformed M12S1_ORACLE_RELVER: $ORACLE_RELVER"
[ "$ORACLE_RELVER" = "$ORACLE_RELVER_PIN" ] ||
  fail2 "official oracle relver is not proven base epoch $ORACLE_RELVER_PIN: $ORACLE_RELVER"
[ "${M12S1_ORACLE_COMMIT:-$ORACLE_COMMIT}" = "$ORACLE_COMMIT" ] || fail2 "official oracle commit mismatch"
[ "${M12S1_ORACLE_TREE:-$ORACLE_TREE}" = "$ORACLE_TREE" ] || fail2 "official oracle tree mismatch"
check_oracle_manifest pre || fail2 "official oracle source manifest check failed before build"

LUA_ROOT="$ROOT/src/luajit"
[ -x "$LUA_ROOT" ] || fail2 "built candidate binary missing at $LUA_ROOT"
ROOT_LUA_SHA="$(sha256sum "$LUA_ROOT" | awk '{print $1}')"
ROOT_LUA_VERSION="$("$LUA_ROOT" -v 2>&1 || true)"
echo "ROOT_LUA_SHA256=$ROOT_LUA_SHA"
echo "ROOT_LUA_VERSION=$ROOT_LUA_VERSION"
if [ "$ROOT_LUA_SHA" != "$CANDIDATE_LUA_SHA256" ]; then
  fail2 "candidate binary sha mismatch got=$ROOT_LUA_SHA want=$CANDIDATE_LUA_SHA256"
fi
case "$ROOT_LUA_VERSION" in
  *"LuaJIT 2.1.$CANDIDATE_RELVER"*) ;;
  *) fail2 "candidate binary version/relver mismatch: got '$ROOT_LUA_VERSION' want LuaJIT 2.1.$CANDIDATE_RELVER" ;;
esac

printf '%s\n' "$ORACLE_RELVER" > "$ORACLE_SRC/.relver" || fail2 "cannot write oracle .relver"
rm -f /tmp/lj3_m12s1_oracle_clean.log /tmp/lj3_m12s1_oracle_build.log
(
  cd "$ORACLE_SRC" || exit 2
  timeout 600 make clean >/tmp/lj3_m12s1_oracle_clean.log 2>&1 || exit 3
  timeout 1200 make -j"${M12S1_BUILD_JOBS:-8}" >/tmp/lj3_m12s1_oracle_build.log 2>&1 || exit 4
)
orc_rc=$?
echo "ORACLE_CLEAN_BUILD_RC=$orc_rc"
if [ "$orc_rc" -ne 0 ]; then
  tail -40 /tmp/lj3_m12s1_oracle_build.log >&2 2>/dev/null || true
  tail -20 /tmp/lj3_m12s1_oracle_clean.log >&2 2>/dev/null || true
  fail1 "official oracle fresh build failed rc=$orc_rc"
fi
orc_warn=$(grep -Eic 'warning:' /tmp/lj3_m12s1_oracle_build.log || true)
orc_err=$(grep -Eic 'error:' /tmp/lj3_m12s1_oracle_build.log || true)
orc_rolling=$(grep -Eic 'rolling back' /tmp/lj3_m12s1_oracle_build.log || true)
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
for lane in default joff; do
  ll="candidate_${lane}"
  cat > "$OUT_DIR/$lane/meta.txt" <<EOF
LANE=$ll
CONTROL_MODE=candidate
COMMIT=$CCOMMIT
TREE=$CTREE
RELVER=$CANDIDATE_RELVER
MANIFEST_SHA256=$CANDIDATE_MANIFEST_SHA256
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
  timeout 660 env M12S1_LANE="$lane_env" M12S1_CONTROL="$ctrl_env" \
    M12S1_CHECKHOOK_BUILT="${M12S1_CHECKHOOK_BUILT:-0}" \
    M12S1_CHECKHOOK_COMPARE="${M12S1_CHECKHOOK_COMPARE:-0}" \
    "$lua_path" $joff_arg "v3/verify_m12s1/$probe.lua" \
    >"$dir/$probe.log" 2>"$dir/$probe.err" || rc=$?
  echo "$rc" > "$dir/$probe.rc"
  echo "PROBE_RUN lane=$lane_label probe=$probe rc=$rc"
  if [ "$rc" -ne 0 ]; then
    probe_run_fail=1
    echo "FAIL m12s1_remote_probe probe rc=$rc lane=$lane_label probe=$probe" >&2
    [ -s "$dir/$probe.err" ] && tail -20 "$dir/$probe.err" >&2
  fi
}

for p in $PROBES; do
  run_probe default candidate_default candidate "$LUA_ROOT" 0 "$p"
  run_probe joff candidate_joff candidate "$LUA_ROOT" 1 "$p"
  run_probe oracle oracle oracle "$ORACLE_LUA" 0 "$p"
done

check_candidate_manifest post || fail2 "candidate manifest check failed after probes"
check_oracle_manifest post_probe || fail1 "official oracle manifest check failed after probes"

CMP_RC=0
timeout 120 python3 v3/verify_m12s1/compare_lanes.py \
  --dir-default "$OUT_DIR/default" \
  --dir-joff "$OUT_DIR/joff" \
  --dir-oracle "$OUT_DIR/oracle" \
  --lane-default candidate_default \
  --lane-joff candidate_joff \
  --lane-oracle oracle \
  --out-dir "$OUT_DIR/compare" \
  >"$OUT_DIR/compare/stdout.log" 2>"$OUT_DIR/compare/stderr.log" || CMP_RC=$?
echo "$CMP_RC" > "$OUT_DIR/compare/rc.txt"
echo "COMPARE_RC=$CMP_RC"
cat "$OUT_DIR/compare/stdout.log" || true
[ -s "$OUT_DIR/compare/stderr.log" ] && cat "$OUT_DIR/compare/stderr.log" >&2
if [ -f "$OUT_DIR/compare/compare_report.txt" ]; then
  cat "$OUT_DIR/compare/compare_report.txt"
fi

for lane in default joff oracle; do
  for p in $PROBES; do
    f="$OUT_DIR/$lane/$p.log"
    if [ -f "$f" ]; then
      ni=$(grep -c '^M12S1_INFO' "$f" || true)
      ns=$(grep -c '^M12S1_SEM' "$f" || true)
      nh=$(grep -c '^M12S1_HOOK' "$f" || true)
      cp_=$(grep -c $'^M12S1_CRIT\t[^\t]*\t[^\t]*\t[^\t]*\tPASS\t' "$f" || true)
      cf=$(grep -c $'^M12S1_CRIT\t[^\t]*\t[^\t]*\t[^\t]*\tFAIL\t' "$f" || true)
      rcv="missing"; [ -f "$OUT_DIR/$lane/$p.rc" ] && rcv=$(cat "$OUT_DIR/$lane/$p.rc")
      echo "PROBE_TOTALS lane=$lane probe=$p rc=$rcv info=$ni sem=$ns hook=$nh crit_pass=$cp_ crit_fail=$cf"
    else
      echo "PROBE_TOTALS lane=$lane probe=$p rc=missing info=0 sem=0 hook=0 crit_pass=0 crit_fail=0"
    fi
  done
done
for lane in default joff; do
  line="P_TOTALS lane=$lane"
  for i in $(seq 1 13); do
    ptag=$(printf 'P%02d' "$i")
    n=$(grep -h $'^M12S1_CRIT\t[^\t]*\t'"$ptag"$'\t[^\t]*\tPASS\t' \
      "$OUT_DIR/$lane"/*.log 2>/dev/null | wc -l | tr -d ' ')
    line="$line $ptag=$n"
  done
  echo "$line"
done

if [ "$probe_run_fail" -ne 0 ]; then
  rm -f /tmp/lj3_m12s1_oracle_clean.log /tmp/lj3_m12s1_oracle_build.log
  fail1 "candidate probe process failure; M12S1_PROBE_GATE=FAIL"
fi
if [ "$CMP_RC" -ne 0 ] || ! grep -q '^COMPARE_STATUS=PASS' "$OUT_DIR/compare/stdout.log" 2>/dev/null; then
  rm -f /tmp/lj3_m12s1_oracle_clean.log /tmp/lj3_m12s1_oracle_build.log
  fail1 "candidate three-lane differential gate failed (compare rc=$CMP_RC); M12S1_PROBE_GATE=FAIL"
fi
rm -f /tmp/lj3_m12s1_oracle_clean.log /tmp/lj3_m12s1_oracle_build.log
echo "M12S1_PROBE_GATE=PASS"
echo "M12S1_CANDIDATE_PROBES_VERDICT=CANDIDATE_PROBES_PASS_PENDING_HOST_REVIEW"
exit 0
