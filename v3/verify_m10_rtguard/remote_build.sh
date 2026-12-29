#!/usr/bin/env bash
# Verifier-owned CP5 #2 (M10) remote clean build driver (runs inside the
# owbuild-builder:bookworm container, workspace luajit3_x64_cp5_verify).
# Requires exact frozen candidate identity for candidate mode, or the pinned
# clean baseline identity for CP5_CONTROL_MODE=baseline controls.
# Manifest/driver checks run before AND after the build; any manifest failure
# exits 2 and is never masked by a successful build.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
MODE="${CP5_CONTROL_MODE:-candidate}"
JOBS="${CP5_BUILD_JOBS:-8}"
rc_manifest=0
build_fail=0

fail2() { echo "FAIL cp5_remote_build $*" >&2; exit 2; }
fail1() { echo "FAIL cp5_remote_build $*" >&2; exit 1; }

manifest_args() {
  # Prints the manifest path relative to workspace for driver/manifest_check.
  if [ -n "${CP5_CANDIDATE_MANIFEST:-}" ]; then
    echo "$CP5_CANDIDATE_MANIFEST"
  else
    echo "v3/verify_m10_rtguard/candidate_manifest.sha256"
  fi
}
MANIFEST="${CP5_MANIFEST:-$(manifest_args)}"

manifest_pre_post() {
  local phase="$1"
  local rc=0
  local m="$MANIFEST"
  case "$m" in
    /*) ;;
    *) m="$ROOT/$m" ;;
  esac
  if [ ! -s "$m" ]; then
    echo "FAIL cp5_remote_build manifest missing/empty during $phase: $m" >&2
    return 2
  fi
  if [ "$MODE" = "baseline" ]; then
    timeout 120 bash v3/verify_m10_rtguard/manifest_check.sh baseline --root "$ROOT" >/tmp/lj3_cp5_manifest_"$phase".out 2>/tmp/lj3_cp5_manifest_"$phase".err || rc=$?
  else
    timeout 120 bash v3/verify_m10_rtguard/manifest_check.sh candidate \
      --root "$ROOT" --manifest "$m" \
      --expected-sha256 "${CP5_CANDIDATE_MANIFEST_SHA256:-}" \
      >/tmp/lj3_cp5_manifest_"$phase".out 2>/tmp/lj3_cp5_manifest_"$phase".err || rc=$?
  fi
  echo "MANIFEST_CHECK_${phase}_RC=$rc"
  if [ -s /tmp/lj3_cp5_manifest_"$phase".out ]; then
    cat /tmp/lj3_cp5_manifest_"$phase".out
  fi
  if [ -s /tmp/lj3_cp5_manifest_"$phase".err ]; then
    cat /tmp/lj3_cp5_manifest_"$phase".err >&2
  fi
  rm -f /tmp/lj3_cp5_manifest_"$phase".out /tmp/lj3_cp5_manifest_"$phase".err
  return "$rc"
}

driver_check() {
  local phase="$1"; shift
  local rc=0
  timeout 120 bash v3/verify_m10_rtguard/driver.sh "$@" >/tmp/lj3_cp5_driver_"$phase".out 2>/tmp/lj3_cp5_driver_"$phase".err || rc=$?
  echo "DRIVER_${phase}_RC=$rc"
  [ -s /tmp/lj3_cp5_driver_"$phase".out ] && cat /tmp/lj3_cp5_driver_"$phase".out
  [ -s /tmp/lj3_cp5_driver_"$phase".err ] && cat /tmp/lj3_cp5_driver_"$phase".err >&2
  rm -f /tmp/lj3_cp5_driver_"$phase".out /tmp/lj3_cp5_driver_"$phase".err
  return "$rc"
}

if [ "$MODE" = "baseline" ]; then
  export CP5_LANE=baseline
  export CP5_CONTROL_MODE=baseline
  if [ -n "${CP5_MANIFEST:-}" ]; then
    fail2 "baseline manifest override is not accepted"
  fi
  unset CP5_MANIFEST
  MANIFEST="v3/verify_m10_rtguard/baseline_manifest.sha256"
  BCOMMIT="${CP5_BASELINE_COMMIT:-a7dbb4cae7afc914797cf0b51b96f325f33d1493}"
  BTREE="${CP5_BASELINE_TREE:-c080ad9cb3fbd5cd381919204eec5d463eff6435}"
  RELVER="${CP5_BASELINE_RELVER:-1798490173}"
  [ "$BCOMMIT" = "a7dbb4cae7afc914797cf0b51b96f325f33d1493" ] ||
    fail2 "baseline commit is not pinned a7dbb4ca: $BCOMMIT"
  [ "$BTREE" = "c080ad9cb3fbd5cd381919204eec5d463eff6435" ] ||
    fail2 "baseline tree is not pinned c080ad9c: $BTREE"
  echo "BUILD_MODE=baseline"
  echo "BASELINE_COMMIT=$BCOMMIT"
  echo "BASELINE_TREE=$BTREE"
  echo "BASELINE_RELVER=$RELVER"
elif [ "$MODE" = "candidate" ]; then
  export CP5_LANE=candidate
  CCOMMIT="${CP5_CANDIDATE_COMMIT:-}"
  CTREE="${CP5_CANDIDATE_TREE:-}"
  RELVER="${CP5_CANDIDATE_RELVER:-}"
  MSHA="${CP5_CANDIDATE_MANIFEST_SHA256:-}"
  [ -n "$CCOMMIT" ] && [ -n "$CTREE" ] && [ -n "$RELVER" ] && [ -n "$MSHA" ] ||
    fail2 "explicit CP5_CANDIDATE_COMMIT, CP5_CANDIDATE_TREE, CP5_CANDIDATE_RELVER and CP5_CANDIDATE_MANIFEST_SHA256 are required"
  [[ "$CCOMMIT" =~ ^[0-9a-f]{40}$ ]] || fail2 "malformed CP5_CANDIDATE_COMMIT: $CCOMMIT"
  [[ "$CTREE" =~ ^[0-9a-f]{40}$ ]] || fail2 "malformed CP5_CANDIDATE_TREE: $CTREE"
  [[ "$RELVER" =~ ^[0-9]+$ ]] || fail2 "CP5_CANDIDATE_RELVER is not numeric: $RELVER"
  [[ "$MSHA" =~ ^[0-9a-f]{64}$ ]] || fail2 "malformed CP5_CANDIDATE_MANIFEST_SHA256: $MSHA"
  export CP5_CANDIDATE_COMMIT="$CCOMMIT" CP5_CANDIDATE_TREE="$CTREE" \
         CP5_CANDIDATE_RELVER="$RELVER" CP5_CANDIDATE_MANIFEST_SHA256="$MSHA"
  export CP5_MANIFEST="$MANIFEST"
  echo "BUILD_MODE=candidate"
  echo "CANDIDATE_COMMIT=$CCOMMIT"
  echo "CANDIDATE_TREE=$CTREE"
  echo "CANDIDATE_RELVER=$RELVER"
  echo "CANDIDATE_MANIFEST_SHA256=$MSHA"
else
  fail2 "invalid CP5_CONTROL_MODE: $MODE"
fi

echo "PWD=$ROOT"
echo "MANIFEST=$MANIFEST"

# Clean-only build logs must not mask manifest failures.
rm -f /tmp/lj3_cp5_build_clean.log /tmp/lj3_cp5_build.log

# Pre-build manifest checks.
if ! manifest_pre_post pre; then
  echo "FAIL cp5_remote_build manifest check failed before build (BUILD_RC=not_run)"
  exit 2
fi
if [ "$MODE" = "baseline" ]; then
  driver_check required --required-only || fail2 "required verifier checks failed before build"
  driver_check checkhook --checkhook-source-only || fail2 "checkhook source check failed before build"
else
  # Boundary audit requires real git objects; in a synced remote snapshot the
  # host preflight must have run driver --boundary-only and passed.
  if [ -d "$ROOT/.git" ] || [ -f "$ROOT/.git" ]; then
    driver_check boundary_pre --boundary-only || fail2 "candidate boundary audit failed before build"
  else
    [ "${CP5_BOUNDARY_PRECHECK_OK:-0}" = "1" ] ||
      fail2 "candidate boundary audit requires git objects or host preflight CP5_BOUNDARY_PRECHECK_OK=1"
    echo "BOUNDARY_AUDIT=HOST_PRECHECK_OK"
  fi
  driver_check manifest_pre --manifest-only || fail2 "candidate driver manifest check failed before build"
  driver_check required --required-only || fail2 "required verifier checks failed before build"
  driver_check checkhook --checkhook-source-only || fail2 "checkhook source check failed before build"
fi
if ! manifest_pre_post post_manifest_pre; then
  echo "FAIL cp5_remote_build manifest changed during precheck (BUILD_RC=not_run)"
  exit 2
fi

# Write the explicitly proven numeric RELVER into .relver (excluded from the
# verifier manifest); .git may be absent in synced snapshots.
printf '%s\n' "$RELVER" > "$ROOT/.relver" || fail2 "cannot write .relver"
echo "RELVER=$(cat "$ROOT/.relver" 2>/dev/null || true)"

timeout 600 make clean >/tmp/lj3_cp5_build_clean.log 2>&1
clean_rc=$?
echo "CLEAN_RC=$clean_rc"
if [ "$clean_rc" -ne 0 ]; then
  tail -30 /tmp/lj3_cp5_build_clean.log >&2 || true
  build_fail=1
fi
timeout 1200 make -j"$JOBS" >/tmp/lj3_cp5_build.log 2>&1
build_rc=$?
echo "BUILD_RC=$build_rc"
warn_lines=$(grep -Eic 'warning:' /tmp/lj3_cp5_build.log || true)
err_lines=$(grep -Eic 'error:' /tmp/lj3_cp5_build.log || true)
rolling_lines=$(grep -Eic 'rolling back' /tmp/lj3_cp5_build.log || true)
echo "BUILD_WARN_LINES=$warn_lines"
echo "BUILD_ERR_LINES=$err_lines"
echo "BUILD_ROLLING_LINES=$rolling_lines"
tail -12 /tmp/lj3_cp5_build.log || true
if [ "$build_rc" -ne 0 ] || [ "$warn_lines" -ne 0 ] || [ "$err_lines" -ne 0 ] || [ "$rolling_lines" -ne 0 ]; then
  echo "FAIL cp5_remote_build clean/warning/error/rolling gate failed rc=$build_rc clean=$clean_rc warn=$warn_lines err=$err_lines rolling=$rolling_lines"
  build_fail=1
fi
if [ ! -x ./src/luajit ]; then
  echo "FAIL cp5_remote_build binary missing at ./src/luajit"
  build_fail=1
else
  ./src/luajit -v || true
  echo "CANDIDATE_LUA_SHA256=$(sha256sum ./src/luajit | awk '{print $1}')"
  for f in src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c \
           src/lj_xi_jit.c src/lj_record.c src/lj_record.h src/lj_trace.c \
           src/lj_trace.h src/lj_snap.c src/lj_snap.h src/lj_jit.h src/lj_ir.h \
           src/vm_x64.dasc src/Makefile.dep; do
    [ -f "$f" ] && sha256sum "$f"
  done
fi

# Post-build manifest checks always override build success/failure.
if ! manifest_pre_post post; then
  echo "FAIL cp5_remote_build manifest check failed after build (BUILD_RC=$build_rc; overriding rc with 2)"
  rm -f /tmp/lj3_cp5_build_clean.log /tmp/lj3_cp5_build.log
  exit 2
fi
if [ "$MODE" = "baseline" ]; then
  driver_check manifest_post --manifest-only || fail2 "baseline driver manifest check failed after build"
else
  driver_check manifest_post --manifest-only || fail2 "candidate driver manifest check failed after build"
fi
if ! manifest_pre_post post_final; then
  echo "FAIL cp5_remote_build manifest check failed after driver postcheck (BUILD_RC=$build_rc)"
  exit 2
fi

rm -f /tmp/lj3_cp5_build_clean.log /tmp/lj3_cp5_build.log
if [ "$build_fail" -ne 0 ]; then
  echo "FAIL cp5_remote_build build_gate=FAIL"
  exit 1
fi
echo "PASS cp5_remote_build mode=$MODE relver=$RELVER"
exit 0
