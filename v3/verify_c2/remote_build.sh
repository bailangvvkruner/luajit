#!/usr/bin/env bash
# C2 remote clean build and frozen-tree/manifest identity capture.
# Manifest check is fail-closed: missing/empty manifest files and any
# sha256sum -c mismatch (tampered/missing manifest entries) make this script
# exit nonzero even when the build succeeds. Never mask manifest failure with
# BUILD_RC. A per-candidate manifest may be supplied as the first argument or
# via C2_MANIFEST=/path/to/manifest; default is the current-tree snapshot
# v3/verify_c2/frozen_tree.sha256.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
MANIFEST="${1:-${C2_MANIFEST:-v3/verify_c2/frozen_tree.sha256}}"
RELVER="${C2_RELVER:-1798370002}"
printf '%s\n' "$RELVER" > "$ROOT/.relver"
echo "PWD=$ROOT"
echo "RELVER=$(cat .relver 2>/dev/null || true)"
echo "FROZEN_MANIFEST=$MANIFEST"
make clean >/tmp/lj3_c2_build_clean.log 2>&1
make -j2 >/tmp/lj3_c2_build.log 2>&1
rc=$?
echo "BUILD_RC=$rc"
echo "BUILD_WARN_LINES=$(grep -Eic 'warning:' /tmp/lj3_c2_build.log || true)"
echo "BUILD_ERR_LINES=$(grep -Eic 'error:' /tmp/lj3_c2_build.log || true)"
echo "BUILD_ROLLING_LINES=$(grep -Eic 'rolling back' /tmp/lj3_c2_build.log || true)"
tail -10 /tmp/lj3_c2_build.log
if [ "$rc" -eq 0 ]; then
  ./src/luajit -v
  sha256sum src/luajit
fi
for f in src/lj_xi.h src/lj_xi.c src/lj_xi_lower.c src/lj_xi_ser.c \
         src/lj_xi_jit.c src/lj_record.c src/lj_trace.c src/lj_jit.h \
         src/Makefile; do
  [ -f "$f" ] && sha256sum "$f"
done

manifest_rc=1
echo "=== frozen manifest check ==="
if [ ! -f "$MANIFEST" ]; then
  echo "FAIL frozen manifest missing: $MANIFEST"
elif [ ! -s "$MANIFEST" ]; then
  echo "FAIL frozen manifest empty: $MANIFEST"
else
  sha256sum -c "$MANIFEST"
  manifest_rc=$?
fi
echo "FROZEN_MANIFEST_RC=$manifest_rc"
rm -f /tmp/lj3_c2_build_clean.log /tmp/lj3_c2_build.log
if [ "$rc" -ne 0 ]; then
  echo "FAIL C2 remote build rc=$rc manifest_rc=$manifest_rc"
  exit "$rc"
fi
if [ "$manifest_rc" -ne 0 ]; then
  echo "FAIL C2 frozen manifest rc=$manifest_rc build_rc=$rc"
  exit 1
fi
echo "PASS c2_remote_build build_rc=0 manifest_rc=0"
exit 0
