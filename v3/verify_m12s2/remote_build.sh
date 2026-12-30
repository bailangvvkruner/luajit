#!/usr/bin/env bash
# Verifier-owned M12-S2 remote clean build driver (runs inside
# owbuild-builder:bookworm container, workspace luajit3_x64_m12s2_verify).
# Requires exact frozen candidate identity. Manifest/driver checks run before
# and after the build; any manifest failure exits 2 and is never masked.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
JOBS="${M12S2_BUILD_JOBS:-8}"
MODE="${M12S2_CONTROL_MODE:-candidate}"

fail2() { echo "FAIL m12s2_remote_build $*" >&2; exit 2; }
fail1() { echo "FAIL m12s2_remote_build $*" >&2; exit 1; }

[ "$MODE" = "candidate" ] || fail2 "only candidate mode is supported: $MODE"
CCOMMIT="${M12S2_CANDIDATE_COMMIT:-}"
CTREE="${M12S2_CANDIDATE_TREE:-}"
RELVER="${M12S2_CANDIDATE_RELVER:-}"
MSHA="${M12S2_CANDIDATE_MANIFEST_SHA256:-}"
[ -n "$CCOMMIT" ] && [ -n "$CTREE" ] && [ -n "$RELVER" ] && [ -n "$MSHA" ] ||
  fail2 "explicit M12S2_CANDIDATE_COMMIT, M12S2_CANDIDATE_TREE, M12S2_CANDIDATE_RELVER and M12S2_CANDIDATE_MANIFEST_SHA256 are required"
[[ "$CCOMMIT" =~ ^[0-9a-f]{40}$ ]] || fail2 "malformed M12S2_CANDIDATE_COMMIT: $CCOMMIT"
[[ "$CTREE" =~ ^[0-9a-f]{40}$ ]] || fail2 "malformed M12S2_CANDIDATE_TREE: $CTREE"
[[ "$RELVER" =~ ^[0-9]+$ ]] || fail2 "M12S2_CANDIDATE_RELVER is not numeric: $RELVER"
[[ "$MSHA" =~ ^[0-9a-f]{64}$ ]] || fail2 "malformed M12S2_CANDIDATE_MANIFEST_SHA256: $MSHA"
export M12S2_LANE=candidate
export M12S2_CANDIDATE_COMMIT="$CCOMMIT" M12S2_CANDIDATE_TREE="$CTREE" \
       M12S2_CANDIDATE_RELVER="$RELVER" M12S2_CANDIDATE_MANIFEST_SHA256="$MSHA"
export M12S2_MANIFEST="v3/verify_m12s2/candidate_manifest.sha256"
MANIFEST="$M12S2_MANIFEST"
echo "BUILD_MODE=candidate"
echo "CANDIDATE_COMMIT=$CCOMMIT"
echo "CANDIDATE_TREE=$CTREE"
echo "CANDIDATE_RELVER=$RELVER"
echo "CANDIDATE_MANIFEST_SHA256=$MSHA"
echo "PWD=$ROOT"
echo "MANIFEST=$MANIFEST"

manifest_pre_post() {
  local phase="$1" rc=0
  local mf="$ROOT/$MANIFEST"
  if [ ! -s "$mf" ]; then
    echo "FAIL m12s2_remote_build manifest missing/empty during $phase: $mf" >&2
    return 2
  fi
  timeout 120 bash v3/verify_m12s2/manifest_check.sh candidate --root "$ROOT" \
    --manifest "$mf" --expected-sha256 "$MSHA" \
    >"/tmp/lj3_m12s2_manifest_${phase}.out" 2>"/tmp/lj3_m12s2_manifest_${phase}.err" || rc=$?
  echo "MANIFEST_CHECK_${phase}_RC=$rc"
  [ -s "/tmp/lj3_m12s2_manifest_${phase}.out" ] && cat "/tmp/lj3_m12s2_manifest_${phase}.out"
  [ -s "/tmp/lj3_m12s2_manifest_${phase}.err" ] && cat "/tmp/lj3_m12s2_manifest_${phase}.err" >&2
  rm -f "/tmp/lj3_m12s2_manifest_${phase}.out" "/tmp/lj3_m12s2_manifest_${phase}.err"
  return "$rc"
}

driver_check() {
  local phase="$1"; shift
  local rc=0
  timeout 120 bash v3/verify_m12s2/driver.sh "$@" >"/tmp/lj3_m12s2_driver_${phase}.out" 2>"/tmp/lj3_m12s2_driver_${phase}.err" || rc=$?
  echo "DRIVER_${phase}_RC=$rc"
  [ -s "/tmp/lj3_m12s2_driver_${phase}.out" ] && cat "/tmp/lj3_m12s2_driver_${phase}.out"
  [ -s "/tmp/lj3_m12s2_driver_${phase}.err" ] && cat "/tmp/lj3_m12s2_driver_${phase}.err" >&2
  rm -f "/tmp/lj3_m12s2_driver_${phase}.out" "/tmp/lj3_m12s2_driver_${phase}.err"
  return "$rc"
}

echo "RELVER_PRE=$(cat "$ROOT/.relver" 2>/dev/null || true)"
rm -f /tmp/lj3_m12s2_build_clean.log /tmp/lj3_m12s2_build.log
if ! manifest_pre_post pre; then
  echo "FAIL m12s2_remote_build manifest check failed before build (BUILD_RC=not_run)"
  exit 2
fi
if [ -d "$ROOT/.git" ] || [ -f "$ROOT/.git" ]; then
  driver_check boundary_pre --boundary-only || fail2 "candidate boundary audit failed before build"
else
  [ "${M12S2_BOUNDARY_PRECHECK_OK:-0}" = "1" ] ||
    fail2 "candidate boundary audit requires git objects or host preflight M12S2_BOUNDARY_PRECHECK_OK=1"
  echo "BOUNDARY_AUDIT=HOST_PRECHECK_OK"
fi
driver_check manifest_pre --manifest-only || fail2 "candidate driver manifest check failed before build"
driver_check required --required-only || fail2 "required verifier checks failed before build"
driver_check checkhook --checkhook-source-only || fail2 "checkhook source check failed before build"
if ! manifest_pre_post post_manifest_pre; then
  echo "FAIL m12s2_remote_build manifest changed during precheck (BUILD_RC=not_run)"
  exit 2
fi

printf '%s\n' "$RELVER" > "$ROOT/.relver" || fail2 "cannot write .relver"
echo "RELVER=$(cat "$ROOT/.relver" 2>/dev/null || true)"
if [ "$(tr -d '[:space:]' < "$ROOT/.relver")" != "$RELVER" ]; then
  fail2 "written .relver mismatch"
fi

timeout 600 make clean >/tmp/lj3_m12s2_build_clean.log 2>&1
clean_rc=$?
echo "CLEAN_RC=$clean_rc"
[ "$clean_rc" -eq 0 ] || { tail -30 /tmp/lj3_m12s2_build_clean.log >&2 || true; }
timeout 1200 make -j"$JOBS" >/tmp/lj3_m12s2_build.log 2>&1
build_rc=$?
echo "BUILD_RC=$build_rc"
warn_lines=$(grep -Eic 'warning:' /tmp/lj3_m12s2_build.log || true)
err_lines=$(grep -Eic 'error:' /tmp/lj3_m12s2_build.log || true)
rolling_lines=$(grep -Eic 'rolling back' /tmp/lj3_m12s2_build.log || true)
echo "BUILD_WARN_LINES=$warn_lines"
echo "BUILD_ERR_LINES=$err_lines"
echo "BUILD_ROLLING_LINES=$rolling_lines"
tail -12 /tmp/lj3_m12s2_build.log || true
if [ "$clean_rc" -ne 0 ] || [ "$build_rc" -ne 0 ] || [ "$warn_lines" -ne 0 ] || \
   [ "$err_lines" -ne 0 ] || [ "$rolling_lines" -ne 0 ]; then
  echo "FAIL m12s2_remote_build clean/warning/error/rolling gate failed rc=$build_rc clean=$clean_rc warn=$warn_lines err=$err_lines rolling=$rolling_lines"
  rm -f /tmp/lj3_m12s2_build_clean.log /tmp/lj3_m12s2_build.log
  exit 1
fi
[ -x ./src/luajit ] || fail1 "binary missing at ./src/luajit"
./src/luajit -v || true
BIN_VERSION="$(./src/luajit -v 2>&1 || true)"
case "$BIN_VERSION" in
  *"LuaJIT 2.1.$RELVER"*) ;;
  *) fail1 "built binary version mismatch: got '$BIN_VERSION' want LuaJIT 2.1.$RELVER" ;;
esac
echo "CANDIDATE_LUA_SHA256=$(sha256sum ./src/luajit | awk '{print $1}')"
for f in src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/vm_x64.dasc \
         src/Makefile.dep; do
  [ -f "$f" ] && sha256sum "$f"
done
for f in src/lj_xi_ser.c src/lj_xi_jit.c src/lj_record.c src/lj_record.h \
         src/lj_trace.c src/lj_trace.h src/lj_snap.c src/lj_snap.h \
         src/lj_jit.h src/lj_ir.h; do
  [ -f "$f" ] && sha256sum "$f"
done

if ! manifest_pre_post post; then
  echo "FAIL m12s2_remote_build manifest check failed after build (overriding rc with 2)"
  rm -f /tmp/lj3_m12s2_build_clean.log /tmp/lj3_m12s2_build.log
  exit 2
fi
driver_check manifest_post --manifest-only || fail2 "candidate driver manifest check failed after build"
if ! manifest_pre_post post_final; then
  echo "FAIL m12s2_remote_build manifest check failed after driver postcheck"
  exit 2
fi
rm -f /tmp/lj3_m12s2_build_clean.log /tmp/lj3_m12s2_build.log
echo "PASS m12s2_remote_build mode=$MODE relver=$RELVER"
exit 0
