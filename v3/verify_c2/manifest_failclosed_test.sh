#!/usr/bin/env bash
# Verifier-owned negative/positive test for C2 remote_build.sh manifest gate.
# Uses temporary copies, a stub make, and a fake src/luajit executable; never
# compiles or touches repository build outputs or manifests.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/v3/verify_c2/remote_build.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/lj3_c2_manifest_test.XXXXXX")" || exit 2
trap 'rm -rf -- "$TMP"' EXIT
fail=0
pass=0
ck() { pass=$((pass + 1)); }
bad() { echo "FAIL $*"; fail=$((fail + 1)); }
setup_case() { # name
  local c="$TMP/$1"
  rm -rf "$c"
  mkdir -p "$c/v3/verify_c2" "$c/src" "$c/bin"
  cp "$SCRIPT" "$c/v3/verify_c2/remote_build.sh"
  printf '#!/bin/sh\nexit 0\n' > "$c/bin/make"
  printf '#!/bin/sh\necho "LuaJIT 2.1.1798370002"\n' > "$c/src/luajit"
  chmod +x "$c/bin/make" "$c/src/luajit"
  printf 'manifest target payload\n' > "$c/src/target.txt"
  echo "$c"
}
run_case() { # case_dir manifest_path out_file
  (cd "$c" 2>/dev/null || true)
  PATH="$1/bin:$PATH" C2_RELVER=1798370002 C2_MANIFEST="$2" \
    timeout 30 bash "$1/v3/verify_c2/remote_build.sh" >"$3" 2>&1
}

# Positive: current fresh manifest matches and stub build succeeds -> rc 0.
c="$(setup_case positive)"
h=$(sha256sum "$c/src/target.txt" | awk '{print $1}')
printf '# temp positive manifest\n%s  src/target.txt\n' "$h" > "$c/manifest.sha256"
PATH="$c/bin:$PATH" C2_RELVER=1798370002 C2_MANIFEST="$c/manifest.sha256" \
  timeout 30 bash "$c/v3/verify_c2/remote_build.sh" > "$TMP/positive.log" 2>&1
r=$?
if [ "$r" -eq 0 ] && grep -q '^FROZEN_MANIFEST_RC=0$' "$TMP/positive.log" && \
   grep -q '^PASS c2_remote_build' "$TMP/positive.log"; then
  ck; echo "PASS positive fresh manifest rc=0"
else
  bad "positive fresh manifest expected rc=0 got rc=$r"
fi

# Tampered entry: build stub succeeds (BUILD_RC=0) but manifest rc must fail.
c="$(setup_case tampered)"
h=$(sha256sum "$c/src/target.txt" | awk '{print $1}')
printf '%s  src/target.txt\n' "$h" > "$c/manifest.sha256"
printf 'tampered payload\n' > "$c/src/target.txt"
PATH="$c/bin:$PATH" C2_RELVER=1798370002 C2_MANIFEST="$c/manifest.sha256" \
  timeout 30 bash "$c/v3/verify_c2/remote_build.sh" > "$TMP/tampered.log" 2>&1
r=$?
if [ "$r" -ne 0 ] && grep -q '^BUILD_RC=0$' "$TMP/tampered.log" && \
   grep -q '^FROZEN_MANIFEST_RC=1$' "$TMP/tampered.log"; then
  ck; echo "PASS negative tampered manifest rc=$r"
else
  bad "tampered manifest expected nonzero with BUILD_RC=0 got rc=$r"
fi

# Missing manifest entry target: listed path absent -> nonzero.
c="$(setup_case missing_entry)"
printf '%064d  src/absent.txt\n' 0 > "$c/manifest.sha256"
PATH="$c/bin:$PATH" C2_RELVER=1798370002 C2_MANIFEST="$c/manifest.sha256" \
  timeout 30 bash "$c/v3/verify_c2/remote_build.sh" > "$TMP/missing_entry.log" 2>&1
r=$?
if [ "$r" -ne 0 ] && grep -q '^FROZEN_MANIFEST_RC=1$' "$TMP/missing_entry.log"; then
  ck; echo "PASS negative missing manifest entry rc=$r"
else
  bad "missing manifest entry expected nonzero got rc=$r"
fi

# Missing manifest file: must fail closed (no silent skip).
c="$(setup_case missing_file)"
PATH="$c/bin:$PATH" C2_RELVER=1798370002 C2_MANIFEST="$c/no-such.sha256" \
  timeout 30 bash "$c/v3/verify_c2/remote_build.sh" > "$TMP/missing_file.log" 2>&1
r=$?
if [ "$r" -ne 0 ] && grep -q 'FAIL frozen manifest missing' "$TMP/missing_file.log" && \
   grep -q '^FROZEN_MANIFEST_RC=1$' "$TMP/missing_file.log"; then
  ck; echo "PASS negative missing manifest file rc=$r"
else
  bad "missing manifest file expected nonzero got rc=$r"
fi

# Current repo default manifest positive check (static, no build).
if (cd "$ROOT" && sha256sum -c v3/verify_c2/frozen_tree.sha256 > "$TMP/repo_manifest.log" 2>&1); then
  ck; echo "PASS current-tree frozen_tree.sha256 check rc=0"
else
  bad "current-tree frozen_tree.sha256 check failed"
fi

if [ "$fail" -eq 0 ]; then
  echo "PASS c2_manifest_failclosed_test checks=$pass failures=0"
  exit 0
fi
echo "FAIL c2_manifest_failclosed_test checks=$pass failures=$fail"
exit 1
