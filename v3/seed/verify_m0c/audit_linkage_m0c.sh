#!/usr/bin/env bash
# Independent verifier-owned standalone/linkage/isolation audit for M0c.
# Usage:
#   audit_linkage_m0c.sh <binary> default
#   audit_linkage_m0c.sh <binary> loaded <program-file>
#   audit_linkage_m0c.sh <binary> auditonly
# Environment: SEED_AUDIT_N (default 17), SEED_AUDIT_EXPECT_STDOUT (optional)
# Exits 0 only if every audit check passes.  Never modifies the binary.
set -u

BIN=${1:-}
MODE=${2:-default}
PROG=${3:-}
N=${SEED_AUDIT_N:-17}
FAILS=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }
note() { echo "NOTE: $*"; }

if [ -z "$BIN" ] || [ ! -f "$BIN" ]; then
  echo "usage: $0 <binary> default|loaded|auditonly [program-file]" >&2
  exit 2
fi
if [ "$MODE" = "loaded" ] && [ -z "$PROG" ]; then
  echo "FAIL: loaded mode requires program file" >&2
  exit 2
fi
if [ "$MODE" = "loaded" ] && [ ! -f "$PROG" ]; then
  echo "FAIL: program file not found: $PROG" >&2
  exit 2
fi

echo "=== audit binary=$BIN mode=$MODE n=$N ==="
FILE_OUT=$(file -b "$BIN" 2>&1 || true)
echo "file: $FILE_OUT"
case "$FILE_OUT" in
  *ELF*pie\ executable*|*ELF*PIE*|*ELF*shared\ object*)
    pass "ELF executable/PIE (file: $FILE_OUT)" ;;
  *ELF*executable*)
    fail "ELF executable is not PIE: $FILE_OUT" ;;
  *)
    fail "not an ELF executable: $FILE_OUT" ;;
esac
if head -c 2 "$BIN" 2>/dev/null | grep -q '^#!'; then
  fail "binary has shebang wrapper"
else
  pass "no shebang wrapper"
fi
ELF_HDR=$(readelf -h "$BIN" 2>/dev/null || true)
ELF_TYPE=$(echo "$ELF_HDR" | sed -n 's/^[[:space:]]*Type:[[:space:]]*//p' | head -1)
ELF_MACH=$(echo "$ELF_HDR" | sed -n 's/^[[:space:]]*Machine:[[:space:]]*//p' | head -1)
echo "readelf_type: $ELF_TYPE ; machine: $ELF_MACH"
if echo "$ELF_TYPE" | grep -q 'DYN'; then
  pass "ELF type ET_DYN (PIE)"
else
  fail "ELF type is not PIE ET_DYN: $ELF_TYPE"
fi
if readelf -l "$BIN" 2>/dev/null | grep -q 'INTERP'; then
  pass "ELF has PT_INTERP"
else
  fail "ELF lacks PT_INTERP"
fi

RAW_LDD=$(ldd "$BIN" 2>&1 || true)
echo "--- ldd ---"
echo "$RAW_LDD"
if echo "$RAW_LDD" | grep -Eqi 'not a dynamic executable|statically linked'; then
  note "static ELF (no dynamic deps)"
else
  DEPS=$(echo "$RAW_LDD" | sed -n 's/^[[:space:]]*\([^ ]*\) => .*/\1/p; s/^[[:space:]]*\(\/[^ ]*\) (.*/\1/p')
  [ -z "$DEPS" ] && DEPS=$(echo "$RAW_LDD" | awk '{print $1}')
  DEPS_BASE=$(echo "$DEPS" | sed 's#^.*/##')
  BAD_DEPS=$(echo "$DEPS_BASE" | grep -Ei 'luajit|lua|libdl\.so|libpthread\.so|libstdc\+\+|libLLVM|libclang' || true)
  if [ -n "$BAD_DEPS" ]; then
    fail "forbidden dynamic dependency: $BAD_DEPS"
  else
    pass "ldd has no libluajit/liblua/libdl/other forbidden dependency"
  fi
  UNEXPECTED=$(echo "$DEPS_BASE" | grep -Ev '^(linux-vdso\.so\..*|ld-linux.*\.so\..*|libc\.so\..*|libm\.so\..*|libgcc_s\.so\..*)$' || true)
  if [ -n "$UNEXPECTED" ]; then
    fail "non-minimal dynamic dependencies: $UNEXPECTED"
  else
    pass "ldd dependencies are minimal C runtime only"
  fi
fi

NEEDED=$(readelf -d "$BIN" 2>/dev/null | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p' || true)
echo "--- NEEDED ---"
if [ -n "$NEEDED" ]; then echo "$NEEDED"; else echo "(none)"; fi
if echo "$NEEDED" | grep -Ei 'luajit|lua|libdl' >/dev/null; then
  fail "readelf NEEDED includes forbidden Lua/LuaJIT/libdl"
else
  pass "readelf NEEDED has no libluajit/lua/libdl"
fi
BAD_NEEDED=$(echo "$NEEDED" | grep -Ev '^(libc\.so\.6|libm\.so\.6|libgcc_s\.so\.1)$' || true)
if [ -n "$NEEDED" ] && [ -n "$BAD_NEEDED" ]; then
  fail "readelf NEEDED contains non-minimal library: $BAD_NEEDED"
else
  pass "readelf NEEDED is minimal (libc/libm/libgcc_s only)"
fi
RPATH=$(readelf -d "$BIN" 2>/dev/null | grep -E '\((RPATH|RUNPATH)\)' || true)
if [ -n "$RPATH" ]; then
  fail "readelf -d contains RPATH/RUNPATH: $RPATH"
else
  pass "readelf -d has no RPATH/RUNPATH"
fi

FORBIDDEN_RE='(^|[^A-Za-z0-9_])(lua_|luaL_|luaJIT_|lj_|libluajit)[A-Za-z0-9_]*'
SYM_SOURCES=""
for cmd in "readelf -Ws" "nm -D" "nm"; do
  OUT=$(eval "$cmd \"$BIN\"" 2>/dev/null || true)
  if [ -n "$OUT" ]; then
    SYM_SOURCES="$SYM_SOURCES
$OUT"
  fi
done
MATCHES=$(echo "$SYM_SOURCES" | grep -E "$FORBIDDEN_RE" | sort -u | head -50 || true)
if [ -n "$MATCHES" ]; then
  echo "--- forbidden symbol matches ---"
  echo "$MATCHES"
  fail "host LuaJIT runtime symbol(s) present"
else
  pass "no host LuaJIT symbols (lua_*/luaL_*/luaJIT_*/lj_*/libluajit) in readelf/nm"
fi
IMPORTS=$(echo "$SYM_SOURCES" | grep -E ' UND ' || true)
SPAWN_DL=$(echo "$IMPORTS" | grep -E '\b(dlopen|dlsym|system|popen|execve|execveat|execl|execlp|execle|execv|execvp|execvpe|fork|vfork|posix_spawn|posix_spawnp|clone)\b' || true)
if [ -n "$SPAWN_DL" ]; then
  echo "--- spawn/dlopen imports ---"
  echo "$SPAWN_DL"
  fail "dynamic import of spawn/dlopen API present"
else
  pass "no dynamic import of dlopen/system/popen/exec*/fork/posix_spawn/clone"
fi

STRINGS_ALL=$(strings -a "$BIN" 2>/dev/null || true)
HOST_STR=$(echo "$STRINGS_ALL" | grep -Ei 'libluajit|liblua|/luajit(/|$)|LUAJIT|lj_vm_|luaL_openlibs|luaL_newstate' | head -20 || true)
if [ -n "$HOST_STR" ]; then
  echo "--- suspicious host strings ---"
  echo "$HOST_STR"
  fail "host-LuaJIT/library strings present"
else
  pass "no libluajit/liblua/host VM strings"
fi
REPO_STR=$(echo "$STRINGS_ALL" | grep -E '/workspace/luajit3|wt_seed|src/luajit|v3/seed|v3/kernel|verify_m0c' | head -20 || true)
if [ -n "$REPO_STR" ]; then
  echo "--- embedded repo/build paths ---"
  echo "$REPO_STR"
  fail "embedded repo/build path strings present"
else
  pass "no embedded repo/build path strings"
fi

if [ "$MODE" = "auditonly" ]; then
  echo "AUDIT_FAILS=$FAILS"
  if [ "$FAILS" -eq 0 ]; then echo "LINKAGE AUDIT PASSED"; exit 0; else echo "LINKAGE AUDIT FAILED"; exit 1; fi
fi

ISO=$(mktemp -d /tmp/seed_m0c_iso.XXXXXX) || exit 2
trap 'rm -rf "$ISO"' EXIT
cp "$BIN" "$ISO/seed"
chmod +x "$ISO/seed"
if [ "$MODE" = "loaded" ]; then
  cp "$PROG" "$ISO/input.vmprog"
  RUN_ARGS=(--program input.vmprog "$N")
else
  RUN_ARGS=("$N")
fi
echo "--- isolated run mode=$MODE args=${RUN_ARGS[*]} ---"
(cd "$ISO" && timeout 20 env -i PATH=/nonexistent HOME="$ISO" TMPDIR="$ISO" \
  LD_LIBRARY_PATH= ./seed "${RUN_ARGS[@]}") >"$ISO/out" 2>"$ISO/err"
RC=$?
echo "isolated_rc=$RC stdout_bytes=$(wc -c < "$ISO/out") stderr_bytes=$(wc -c < "$ISO/err")"
if [ "$RC" -ne 0 ]; then
  head -20 "$ISO/err"
  fail "isolated run returned nonzero rc=$RC"
else
  pass "isolated clean-env run rc=0"
fi
if [ -s "$ISO/err" ]; then
  head -20 "$ISO/err"
  fail "isolated run wrote stderr"
else
  pass "isolated run wrote no stderr"
fi
ISO_SHA=$(sha256sum "$ISO/out" | awk '{print $1}')
echo "isolated_stdout_sha256=$ISO_SHA"
if [ -n "${SEED_AUDIT_EXPECT_STDOUT:-}" ] && [ -f "${SEED_AUDIT_EXPECT_STDOUT}" ]; then
  if cmp -s "${SEED_AUDIT_EXPECT_STDOUT}" "$ISO/out"; then
    pass "isolated stdout matches expected oracle output"
  else
    fail "isolated stdout differs from expected oracle output"
  fi
fi

if command -v strace >/dev/null 2>&1; then
  echo "--- strace audit ---"
  (cd "$ISO" && timeout 20 strace -f -qq -e trace=execve,execveat,openat,connect \
      -o "$ISO/strace.log" env -i PATH=/nonexistent HOME="$ISO" TMPDIR="$ISO" \
      ./seed "${RUN_ARGS[@]}") >"$ISO/strace_out" 2>"$ISO/strace_err"
  SRC=$?
  if [ "$SRC" -ne 0 ]; then
    fail "strace isolated run rc=$SRC"
  else
    pass "strace isolated run rc=0"
  fi
  BAD_EXEC=$(grep -E 'execve' "$ISO/strace.log" | grep -Ev 'execve\("(/usr/bin/)?env"|execve\("\./seed"' || true)
  if [ -n "$BAD_EXEC" ]; then
    echo "$BAD_EXEC"
    fail "strace shows unexpected child/interpreter exec"
  else
    pass "strace shows no child/interpreter exec"
  fi
  BAD_NET=$(grep -E 'connect\(' "$ISO/strace.log" || true)
  if [ -n "$BAD_NET" ]; then
    fail "strace shows network connect"
  else
    pass "strace shows no network connect"
  fi
  if [ "$MODE" = "loaded" ]; then
    if grep -q 'openat(.*"input.vmprog"' "$ISO/strace.log"; then
      pass "strace loaded run opens explicit input.vmprog"
    else
      fail "strace loaded run did not open explicit input.vmprog"
    fi
    BAD_OPEN=$(grep -E 'openat' "$ISO/strace.log" | \
      grep -Ev '"input\.vmprog"' | \
      grep -Ei 'luajit|/workspace|v3/seed|v3/kernel|verify_m0c|\.vmprog' || true)
    if [ -n "$BAD_OPEN" ]; then
      echo "$BAD_OPEN"
      fail "loaded strace shows unexpected repo/LuaJIT/program opens"
    else
      pass "loaded strace shows no repo/LuaJIT/other program opens"
    fi
  else
    BAD_OPEN=$(grep -E 'openat' "$ISO/strace.log" | \
      grep -Ei 'luajit|/workspace|v3/seed|v3/kernel|verify_m0c|\.vmprog' || true)
    if [ -n "$BAD_OPEN" ]; then
      echo "$BAD_OPEN"
      fail "default strace shows unexpected repo/LuaJIT/program opens"
    else
      pass "default strace shows no repo/LuaJIT/program opens"
    fi
  fi
  echo "strace_execve_lines=$(grep -c 'execve' "$ISO/strace.log" || true) openat_lines=$(grep -c 'openat' "$ISO/strace.log" || true)"
else
  note "strace unavailable; runtime spawn/open audit relies on symbols/source"
fi

echo "AUDIT_FAILS=$FAILS"
if [ "$FAILS" -eq 0 ]; then
  echo "LINKAGE AUDIT PASSED"
  exit 0
else
  echo "LINKAGE AUDIT FAILED"
  exit 1
fi
