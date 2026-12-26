#!/usr/bin/env bash
# Independent standalone/linkage audit for the M0a selfhost seed.
# Usage: audit_linkage.sh <seed-binary> [-- <seed args...>]
# Exits 0 only when all audit checks pass. Does not modify the binary.
# Runs inside the candidate container (or any Linux host with ELF binutils).
set -u

BIN=${1:-}
if [ -z "$BIN" ]; then
  echo "usage: $0 <seed-binary> [-- <seed args...>]" >&2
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

# 1. ELF file identity (not a script wrapper).
FILE_OUT=$(file -b "$BIN" 2>&1 || true)
echo "file: $FILE_OUT"
case "$FILE_OUT" in
  *ELF*executable*|*ELF*shared\ object*|*ELF*pie\ executable*)
    pass "ELF binary (file: $FILE_OUT)" ;;
  *)
    fail "not an ELF executable (file: $FILE_OUT)" ;;
esac
if head -c 2 "$BIN" 2>/dev/null | grep -q '^#!'; then
  fail "binary starts with shebang (script wrapper, not standalone ELF)"
fi

# 2. Dynamic dependencies: only libc/libm (+ optional libgcc_s/ld-linux for C runtime).
RAW_LDD=$(ldd "$BIN" 2>&1 || true)
echo "--- ldd ---"
echo "$RAW_LDD"
if echo "$RAW_LDD" | grep -qi "not a dynamic executable\|statically linked"; then
  pass "static ELF (no dynamic dependencies)"
else
  # Parse sonames from ldd output lines.
  DEPS=$(echo "$RAW_LDD" | sed -n 's/^[[:space:]]*\([^ ]*\) => .*/\1/p; s/^[[:space:]]*\(\/[^ ]*\) (.*/\1/p')
  [ -z "$DEPS" ] && DEPS=$(echo "$RAW_LDD" | awk '{print $1}')
  BAD_DEPS=$(echo "$DEPS" | grep -Ei 'luajit|lua|libdl\.so|libpthread\.so|libstdc\+\+|libLLVM|libclang' || true)
  if [ -n "$BAD_DEPS" ]; then
    fail "unexpected dynamic dependency(s): $BAD_DEPS"
  else
    pass "ldd dependencies contain no libluajit/libdl/other non-minimal runtime"
  fi
  # Allow standard glibc runtime sonames only as informational check.
  UNEXPECTED=$(echo "$DEPS" | grep -Ev '^(linux-vdso\.so|ld-linux.*\.so|libc\.so|libm\.so|libgcc_s\.so|libc\.so\.|libm\.so\.)' || true)
  if [ -n "$UNEXPECTED" ]; then
    note "non-minimal dynamic dependency names (inspect): $UNEXPECTED"
  fi
fi

# 3. readelf NEEDED.
NEEDED=$(readelf -d "$BIN" 2>/dev/null | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p' || true)
echo "--- NEEDED ---"
if [ -n "$NEEDED" ]; then echo "$NEEDED"; else echo "(none)"; fi
if echo "$NEEDED" | grep -Ei 'luajit|lua|libdl' >/dev/null; then
  fail "readelf NEEDED includes forbidden library"
else
  pass "readelf NEEDED has no libluajit/lua/libdl"
fi

# 4. Linkage symbol audit: host LuaJIT runtime symbols must not be defined/imported.
# Forbidden symbol prefixes/names from host LuaJIT core/runtime/libraries.
FORBIDDEN_RE='(^|[^A-Za-z0-9_])(lua_|luaL_|luaJIT_|lj_vm_|lj_parse_|lj_dispatch_|lj_bcread_|lj_bcwrite_|lj_load_|lj_lex_|lj_lib_|lj_str_|lj_tab_|lj_gc_|lj_alloc_|libluajit)[A-Za-z0-9_]*'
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
  pass "no host LuaJIT runtime symbols (lua_*/luaL_*/lj_vm_*/lj_parse_*/lj_dispatch_*/etc.) in readelf/nm"
fi

# 5. Dynamic import audit for process/dlopen APIs (runtime must not spawn or dlopen host VM).
IMPORTS=$(echo "$SYM_SOURCES" | grep -E ' UND ' || true)
SPAWN_DL=$(echo "$IMPORTS" | grep -E '\b(dlopen|dlsym|system|popen|execve|execl|execlp|execv|execvp|fork|vfork|posix_spawn)\b' || true)
if [ -n "$SPAWN_DL" ]; then
  note "dynamic import(s) of spawn/dlopen APIs (source audit required): $(echo "$SPAWN_DL" | awk '{print $NF}' | sort -u | tr '\n' ' ')"
else
  pass "no dynamic import of dlopen/system/popen/exec/fork/posix_spawn"
fi

# 6. Embedded strings audit: host VM library names / repo runtime paths.
STRINGS_ALL=$(strings -a "$BIN" 2>/dev/null || true)
HOST_STR=$(echo "$STRINGS_ALL" | grep -E 'libluajit|/luajit(/|$)|LUAJIT|lj_vm_|luaL_openlibs|luaL_newstate' | head -20 || true)
if [ -n "$HOST_STR" ]; then
  echo "--- suspicious embedded strings ---"
  echo "$HOST_STR"
  note "suspicious host-LuaJIT/repo strings present; classify in source audit"
fi
REPO_STR=$(echo "$STRINGS_ALL" | grep -E '/workspace/luajit3|wt_seed|src/luajit' | head -20 || true)
if [ -n "$REPO_STR" ]; then
  echo "--- embedded repo paths ---"
  echo "$REPO_STR"
  note "embedded build/repo paths present (not necessarily runtime dependency)"
fi

# 7. Isolated runtime execution: copy binary alone to /tmp clean dir, minimal env.
if [ "${SEED_AUDIT_SKIP_RUN:-0}" = "1" ]; then
  note "runtime isolation run skipped by SEED_AUDIT_SKIP_RUN=1"
else
  ISO=$(mktemp -d /tmp/seed_iso.XXXXXX)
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
  # Make sure no accidental repo/LuaJIT env gives it life.
  echo "isolated_stdout_sha256=$(sha256sum "$ISO/out" | awk '{print $1}')"
  echo "isolated_stdout_head:"
  head -20 "$ISO/out"
  if [ -s "$ISO/err" ]; then
    echo "isolated_stderr_head:"
    head -20 "$ISO/err"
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
