#!/usr/bin/env bash
# C2 remote clean build and frozen-tree identity capture.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
RELVER="${C2_RELVER:-1798370002}"
printf '%s\n' "$RELVER" > "$ROOT/.relver"
echo "PWD=$ROOT"
echo "RELVER=$(cat .relver 2>/dev/null || true)"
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
if [ -f v3/verify_c2/frozen_tree.sha256 ]; then
  echo "=== frozen manifest check ==="
  sha256sum -c v3/verify_c2/frozen_tree.sha256
  echo "FROZEN_MANIFEST_RC=$?"
fi
rm -f /tmp/lj3_c2_build_clean.log /tmp/lj3_c2_build.log
exit "$rc"
