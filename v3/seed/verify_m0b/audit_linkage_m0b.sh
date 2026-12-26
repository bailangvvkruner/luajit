#!/usr/bin/env bash
# Independent standalone/linkage audit for the M0b generic seed engine.
# Usage: audit_linkage_m0b.sh <engine-binary> [-- <engine args...>]
# Exits 0 only when all audit checks pass. Does not modify the binary.
# Runs inside the candidate container (or any Linux host with ELF binutils).
set -u

BIN=${1:-}
if [ -z "$BIN" ]; then
  echo "usage: $0 <engine-binary> [-- <engine args...>]" >&2
  exit 2
fi
shift || true
if [ "${1:-}" = "--" ]; then shift; fi
RUN_ARGS=("$@")

FAILS=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }
note() { echo "NOTE: $*"; }

if [ ! -f "$BIN" ]; then
  echo "FAIL: binary not found: $BIN" >&2
  exit 2
fi
if [ ! -x "$BIN" ]; then
  fail "binary is not executable: $BIN"
fi

# 1. ELF file identity (not a script wrapper) and PIE requirement.
FILE_OUT=$(file -b "$BIN" 2>&1 || true)
echo "file: $FILE_OUT"
case "$FILE_OUT" in
  *ELF*pie\ executable*|*ELF*PIE*)
    pass "ELF PIE executable (file: $FILE_OUT)" ;;
  *ELF*executable*)
    fail "ELF executable is not PIE (file: $FILE_OUT)" ;;
  *ELF*shared\ object*)
    # ET_DYN with interpreter can still be PIE; confirm via readelf below.
    note "file reports shared object; checking readelf PIE/interpreter below"
    ;;
  *)
    fail "not an ELF executable (file: $FILE_OUT)" ;;
esac
if head -c 2 "$BIN" 2>/dev/null | grep -q '^#!'; then
  fail "binary starts with shebang (script wrapper, not standalone ELF)"
fi
ELF_HDR=$(readelf -h "$BIN" 2>/dev/null || true)
ELF_TYPE=$(echo "$ELF_HDR" | sed -n 's/^[[:space:]]*Type:[[:space:]]*//p' | head -1)
ELF_MACH=$(echo "$ELF_HDR" | sed -n 's/^[[:space:]]*Machine:[[:space:]]*//p' | head -1)
echo "readelf_type: $ELF_TYPE ; machine: $ELF_MACH"
if echo "$ELF_TYPE" | grep -q 'DYN'; then
  pass "ELF header type ET_DYN (PIE)"
else
  fail "ELF header type is not PIE ET_DYN (got: $ELF_TYPE)"
fi
if readelf -l "$BIN" 2>/dev/null | grep -q 'INTERP'; then
  pass "ELF has PT_INTERP (dynamically linked executable)"
fi

# 2. Dynamic dependencies: only minimal C runtime allowed.
RAW_LDD=$(ldd "$BIN" 2>&1 || true)
echo "--- ldd ---"
echo "$RAW_LDD"
if echo "$RAW_LDD" | grep -qi "not a dynamic executable\|statically linked"; then
  note "static ELF (no dynamic dependencies)"
else
  DEPS=$(echo "$RAW_LDD" | sed -n 's/^[[:space:]]*\([^ ]*\) => .*/\1/p; s/^[[:space:]]*\(\/[^ ]*\) (.*/\1/p')
  [ -z "$DEPS" ] && DEPS=$(echo "$RAW_LDD" | awk '{print $1}')
  # Normalize path-qualified loader entry (e.g. /lib64/ld-linux-x86-64.so.2)
  # before checking dependency basenames; keep the raw ldd display above.
  DEPS_BASE=$(echo "$DEPS" | sed 's#^.*/##')
  BAD_DEPS=$(echo "$DEPS_BASE" | grep -Ei 'luajit|lua|libdl\.so|libpthread\.so|libstdc\+\+|libLLVM|libclang' || true)
  if [ -n "$BAD_DEPS" ]; then
    fail "unexpected dynamic dependency(s): $BAD_DEPS"
  else
    pass "ldd dependencies contain no libluajit/libdl/other forbidden runtime"
  fi
  UNEXPECTED=$(echo "$DEPS_BASE" | grep -Ev '^(linux-vdso\.so\..*|ld-linux.*\.so\..*|libc\.so\..*|libm\.so\..*|libgcc_s\.so\..*)$' || true)
  if [ -n "$UNEXPECTED" ]; then
    fail "non-minimal dynamic dependency names: $UNEXPECTED"
  else
    pass "ldd dependencies are minimal C runtime only (libc/loader/vdso)"
  fi
fi

# 3. readelf NEEDED / RPATH / RUNPATH.
NEEDED=$(readelf -d "$BIN" 2>/dev/null | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p' || true)
echo "--- NEEDED ---"
if [ -n "$NEEDED" ]; then echo "$NEEDED"; else echo "(none)"; fi
if echo "$NEEDED" | grep -Ei 'luajit|lua|libdl' >/dev/null; then
  fail "readelf NEEDED includes forbidden library"
else
  pass "readelf NEEDED has no libluajit/lua/libdl"
fi
BAD_NEEDED=$(echo "$NEEDED" | grep -Ev '^(libc\.so\.6|libm\.so\.6|libgcc_s\.so\.1)$' || true)
if echo "$NEEDED" | grep -q . && [ -n "$BAD_NEEDED" ]; then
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

# 4. Linkage symbol audit: host LuaJIT runtime symbols must not be defined/imported.
# Reject host lj_* and lua_* symbols; verifier/seed-local lj3_* / k_* names are fine.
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
  fail "host LuaJIT runtime symbol(s) present in symbol tables"
else
  pass "no host LuaJIT runtime symbols (lua_*/luaL_*/luaJIT_*/lj_*/libluajit) in readelf/nm"
fi

# 5. Dynamic import audit for process/dlopen APIs.
IMPORTS=$(echo "$SYM_SOURCES" | grep -E ' UND ' || true)
SPAWN_DL=$(echo "$IMPORTS" | grep -E '\b(dlopen|dlsym|system|popen|execve|execveat|execl|execlp|execle|execv|execvp|execvpe|fork|vfork|posix_spawn|posix_spawnp|clone)\b' || true)
if [ -n "$SPAWN_DL" ]; then
  echo "--- spawn/dlopen imports ---"
  echo "$SPAWN_DL"
  fail "dynamic import(s) of spawn/dlopen APIs present"
else
  pass "no dynamic import of dlopen/system/popen/exec*/fork/posix_spawn"
fi

# 6. Embedded strings audit: host VM library names / repo runtime paths.
STRINGS_ALL=$(strings -a "$BIN" 2>/dev/null || true)
HOST_STR=$(echo "$STRINGS_ALL" | grep -Ei 'libluajit|liblua|/luajit(/|$)|LUAJIT|lj_vm_|luaL_openlibs|luaL_newstate' | head -20 || true)
if [ -n "$HOST_STR" ]; then
  echo "--- suspicious embedded strings ---"
  echo "$HOST_STR"
  fail "host-LuaJIT/library strings present in binary"
else
  pass "no libluajit/liblua/host VM strings in binary"
fi
REPO_STR=$(echo "$STRINGS_ALL" | grep -E '/workspace/luajit3|wt_seed|src/luajit|v3/seed|v3/kernel' | head -20 || true)
if [ -n "$REPO_STR" ]; then
  echo "--- embedded repo/build paths ---"
  echo "$REPO_STR"
  fail "embedded repo/build path strings present in binary"
else
  pass "no embedded repo/build path strings in binary"
fi

# 7. Isolated runtime execution: copy binary alone to /tmp clean dir, minimal env.
if [ "${SEED_AUDIT_SKIP_RUN:-0}" = "1" ]; then
  note "runtime isolation run skipped by SEED_AUDIT_SKIP_RUN=1"
else
  ISO=$(mktemp -d /tmp/seed_m0b_iso.XXXXXX)
  trap 'rm -rf "$ISO"' EXIT
  cp "$BIN" "$ISO/seed"
  chmod +x "$ISO/seed"
  echo "--- isolated run (cwd=$ISO, env -i PATH=/nonexistent) ---"
  (cd "$ISO" && env -i PATH=/nonexistent HOME="$ISO" TMPDIR="$ISO" ./seed "${RUN_ARGS[@]}") > "$ISO/out" 2> "$ISO/err"
  RC=$?
  echo "isolated_rc=$RC stdout_bytes=$(wc -c < "$ISO/out") stderr_bytes=$(wc -c < "$ISO/err")"
  if [ "$RC" -ne 0 ]; then
    echo "--- isolated stderr (head) ---"
    head -20 "$ISO/err"
    fail "isolated execution returned nonzero rc=$RC"
  else
    pass "isolated execution succeeded with minimal environment"
  fi
  echo "isolated_stdout_sha256=$(sha256sum "$ISO/out" | awk '{print $1}')"
  echo "isolated_stdout_head:"
  head -20 "$ISO/out"
  if [ -s "$ISO/err" ]; then
    echo "isolated_stderr_head:"
    head -20 "$ISO/err"
  fi

  # Optional strace runtime audit: no child/interpreter exec, network connect,
  # or repo/LuaJIT file opens.
  if command -v strace >/dev/null 2>&1; then
    echo "--- strace audit ---"
    (cd "$ISO" && timeout 15 strace -f -qq -e trace=execve,execveat,openat,connect \
        -o "$ISO/strace.log" env -i PATH=/nonexistent HOME="$ISO" TMPDIR="$ISO" \
        ./seed "${RUN_ARGS[@]}") > "$ISO/strace_out" 2> "$ISO/strace_err"
    SRC=$?
    if [ "$SRC" -ne 0 ]; then
      note "strace isolated run rc=$SRC (inspect)"
    fi
    BAD_EXEC=$(grep -E 'execve' "$ISO/strace.log" | grep -Ev 'execve\("(/usr/bin/)?env"|execve\("\./seed"' || true)
    BAD_OPEN=$(grep -E 'openat' "$ISO/strace.log" | grep -Ei 'luajit|/workspace|v3/seed|v3/kernel' || true)
    BAD_NET=$(grep -E 'connect\(' "$ISO/strace.log" || true)
    if [ -z "$BAD_EXEC" ] && [ -z "$BAD_OPEN" ] && [ -z "$BAD_NET" ]; then
      pass "strace shows no child/interpreter exec, network connect, or repo file opens"
    else
      echo "BAD_EXEC=$BAD_EXEC"; echo "BAD_OPEN=$BAD_OPEN"; echo "BAD_NET=$BAD_NET"
      fail "strace shows suspicious exec/open/connect"
    fi
    echo "strace_execve_lines=$(grep -c 'execve' "$ISO/strace.log" || true) openat_lines=$(grep -c 'openat' "$ISO/strace.log" || true)"
  else
    note "strace not available; spawning audit relies on symbol/source checks"
  fi
fi

echo "AUDIT_FAILS=$FAILS"
if [ "$FAILS" -eq 0 ]; then
  echo "LINKAGE AUDIT PASSED"
  exit 0
else
  echo "LINKAGE AUDIT FAILED"
  exit 1
fi
