#!/usr/bin/env bash
# Cross-architecture build / static VM generation validation for LuaJIT v3.
#
# Usage: v3/scripts/crossbuild.sh [target ...]
# Targets: x64 arm64 rv64 arm x86 ppc mips mips64
# Default targets: V3_CROSS_TARGETS or "x64 arm64"
#
# Experimental v3 platform baseline policy (Stage A; not #1092 consensus):
#   * x64 and arm64 remain the provisional buildable bootstrap targets.
#   * rv64 is policy-only (EXPECTED-UNIMPLEMENTED, no build, never PASS).
#   * obsolete x86/arm/ppc/mips/mips64 are rejected by default and reported as
#     EXPECTED-REMOVED (no make/dasc/buildvm invocation, never PASS/SKIP).
#     Setting LUAJIT_ALLOW_OBSOLETE_TARGET=1 restores the old compatibility
#     path with a warning; that path is outside the baseline gate.
#
# Behavior (V3_CROSS_MODE=auto, default):
#   * target == host architecture: full native `make` build + smoke run.
#   * other target with a detected cross toolchain (V3_CROSS_PREFIX_<ARCH>,
#     CROSS for a single target, *-linux-gnu-gcc prefix, native gcc -m32
#     multilib for x86, or zig cc): full cross build via the upstream Makefile,
#     then `-v` + tiny Lua smoke under qemu-<arch>[-static] if available.
#   * toolchain unavailable: explicit SKIP of the full build, then static VM
#     generation validation using clang `-target <triplet>` (or a best-effort
#     host gcc forced `-DLUAJIT_TARGET=LUAJIT_ARCH_<arch>` fallback):
#       - vm_<arch>.dasc -> host/buildvm_arch.h (DynASM)
#       - buildvm + lj_vm.S + generated headers (when a pointer-size-compatible
#         host compiler is available, e.g. gcc -m32 for 32-bit targets)
#     A real dasc/buildvm failure is reported as FAIL (nonzero exit); a
#     missing toolchain/preprocessor/host compiler alone is SKIP.
# V3_CROSS_MODE=static forces static VM generation for every target (no full
# Makefile C build).
#
# Optional environment:
#   V3_CROSS_TARGETS="..."       targets when no positional args are given
#   V3_CROSS_MODE=auto|static    validation mode
#   V3_CROSS_PREFIX_<ARCH>=...   explicit cross prefix, e.g. V3_CROSS_PREFIX_ARM64=aarch64-linux-gnu-
#   CROSS=...                    explicit prefix when exactly one target is selected
#   V3_CROSS_HOST_CC=...         host C compiler for host tools/native build
#   V3_CROSS_HOST_CC_32=...      32-bit host compiler command (e.g. "gcc -m32")
#   V3_JOBS=2                    make jobs
#   V3_CROSS_BUILD_TIME=600      seconds timeout for one full build/static make
#   V3_CROSS_SMOKE_TIME=30       seconds timeout for -v / smoke run
#   V3_CROSS_KEEP_BUILD=1        keep copied build trees under the temp dir
#   V3_CROSS_LOG_DIR=path        keep copies of build logs in this directory
#
# Upstream Makefile facts: TARGET_LJARCH is derived from `TARGET_TESTARCH`
# (preprocessing lj_arch.h with TARGET_CC), not set directly; CROSS prefixes
# target tools; host buildvm must match target pointer size (use HOST_CC
# "gcc -m32" or a matching 32-bit cross compiler for 32-bit targets).
set -u

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
JOBS="${V3_JOBS:-2}"
BUILD_TIMEOUT="${V3_CROSS_BUILD_TIME:-600}"
SMOKE_TIMEOUT="${V3_CROSS_SMOKE_TIME:-30}"
MODE="${V3_CROSS_MODE:-auto}"
KEEP_BUILD="${V3_CROSS_KEEP_BUILD:-0}"
LOG_DIR="${V3_CROSS_LOG_DIR:-}"

usage() {
  sed -n '2,45p' "$0" | sed 's/^# \{0,1\}//'
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  usage
  exit 0
fi

case "$JOBS" in ''|*[!0-9]*) echo "FAIL invalid V3_JOBS=$JOBS" >&2; exit 2 ;; esac
if [ "$JOBS" -lt 1 ]; then echo "FAIL invalid V3_JOBS=$JOBS" >&2; exit 2; fi
case "$MODE" in auto|static) ;; *) echo "FAIL invalid V3_CROSS_MODE=$MODE (use auto or static)" >&2; exit 2 ;; esac
case "$KEEP_BUILD" in 0|1) ;; *) echo "FAIL invalid V3_CROSS_KEEP_BUILD=$KEEP_BUILD" >&2; exit 2 ;; esac

if ! command -v make >/dev/null 2>&1; then
  echo "FAIL make not found (build tool required even for static validation)" >&2
  exit 2
fi
if ! command -v timeout >/dev/null 2>&1; then
  echo "FAIL timeout command not found (coreutils timeout is required)" >&2
  exit 2
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/lj3cross.XXXXXX")" || {
  echo "FAIL cannot create temporary directory" >&2
  exit 2
}
cleanup() {
  if [ "$KEEP_BUILD" != 1 ] && [ -n "${TMP:-}" ]; then
    rm -rf -- "$TMP" 2>/dev/null || true
    TMP=""
  fi
}
on_signal() {
  cleanup
  trap - EXIT
  exit "$1"
}
trap cleanup EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

if [ -n "$LOG_DIR" ]; then
  mkdir -p "$LOG_DIR" || {
    echo "FAIL cannot create V3_CROSS_LOG_DIR: $LOG_DIR" >&2
    exit 2
  }
  LOG_DIR="$(CDPATH= cd -- "$LOG_DIR" && pwd)"
fi

PASS_COUNT=0
SKIP_COUNT=0
FAIL_COUNT=0
EXPECTED_REMOVED_COUNT=0
EXPECTED_UNIMPLEMENTED_COUNT=0
mark_pass() { echo "PASS $*"; PASS_COUNT=$((PASS_COUNT + 1)); }
mark_skip() { echo "SKIP $*"; SKIP_COUNT=$((SKIP_COUNT + 1)); }
mark_fail() { echo "FAIL $*"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
mark_expected_removed() { echo "EXPECTED-REMOVED $*"; EXPECTED_REMOVED_COUNT=$((EXPECTED_REMOVED_COUNT + 1)); }
mark_expected_unimplemented() { echo "EXPECTED-UNIMPLEMENTED $*"; EXPECTED_UNIMPLEMENTED_COUNT=$((EXPECTED_UNIMPLEMENTED_COUNT + 1)); }
obsolete_target() {
  case "$1" in x86|arm|ppc|mips|mips64) return 0 ;; *) return 1 ;; esac
}
allow_obsolete="${LUAJIT_ALLOW_OBSOLETE_TARGET:-0}"
if [ "$allow_obsolete" = 1 ]; then
  export LUAJIT_ALLOW_OBSOLETE_TARGET=1
fi
section() { echo; echo "=== $* ==="; }

save_log() { # source destination-basename
  if [ -n "$LOG_DIR" ] && [ -f "$1" ]; then
    cp -f -- "$1" "$LOG_DIR/$2.log" 2>/dev/null || true
  fi
}

show_log_failure() { # log [lines]
  local log="$1" lines="${2:-12}"
  [ -f "$log" ] || return 0
  echo "--- log excerpt ($log) ---"
  grep -E 'Error:|error:|undefined opcode|cannot use|not found|No such file' "$log" 2>/dev/null | tail -n 5 || true
  tail -n "$lines" "$log"
}

# ---------------------------------------------------------------------------
# Host and target properties.
# ---------------------------------------------------------------------------
MACHINE="$(uname -m 2>/dev/null || echo unknown)"
HOST_ARCH=unknown
HOST_BITS="$(getconf LONG_BIT 2>/dev/null || true)"
case "$MACHINE" in
  x86_64|amd64) HOST_ARCH=x64; HOST_BITS=64 ;;
  i386|i486|i586|i686|x86) HOST_ARCH=x86; HOST_BITS=32 ;;
  aarch64|arm64) HOST_ARCH=arm64; HOST_BITS=64 ;;
  arm|armv*) HOST_ARCH=arm; HOST_BITS=32 ;;
  ppc64*|powerpc64*) HOST_ARCH=ppc; HOST_BITS=64 ;;
  ppc*|powerpc*) HOST_ARCH=ppc; HOST_BITS=32 ;;
  mips64*) HOST_ARCH=mips64; HOST_BITS=64 ;;
  mips*) HOST_ARCH=mips; HOST_BITS=32 ;;
  *)
    case "$HOST_BITS" in ''|*[!0-9]*) HOST_BITS=64 ;; esac
    ;;
esac
case "$HOST_BITS" in ''|*[!0-9]*) HOST_BITS=64 ;; esac

target_bits() {
  case "$1" in
    x64|arm64|mips64) echo 64 ;;
    x86|arm|ppc|mips) echo 32 ;;
    *) echo 0 ;;
  esac
}
target_triplet() {
  case "$1" in
    x64) echo x86_64-linux-gnu ;;
    arm64) echo aarch64-linux-gnu ;;
    arm) echo arm-linux-gnueabihf ;;
    x86) echo i686-linux-gnu ;;
    ppc) echo powerpc-linux-gnu ;;
    mips) echo mips-linux-gnu ;;
    mips64) echo mips64-linux-gnuabi64 ;;
    *) echo "" ;;
  esac
}
zig_triplet() {
  case "$1" in
    x64) echo x86_64-linux-musl ;;
    arm64) echo aarch64-linux-musl ;;
    arm) echo arm-linux-musleabihf ;;
    x86) echo x86-linux-musl ;;
    ppc) echo powerpc-linux-musl ;;
    mips) echo mips-linux-musl ;;
    mips64) echo mips64-linux-musl ;;
    *) echo "" ;;
  esac
}
cross_prefix_candidates() {
  case "$1" in
    x64) echo "x86_64-linux-gnu-" ;;
    arm64) echo "aarch64-linux-gnu- aarch64-linux-musl-" ;;
    arm) echo "arm-linux-gnueabihf- arm-linux-gnueabi- arm-linux-musleabihf-" ;;
    x86) echo "i686-linux-gnu- i686-linux-musl-" ;;
    ppc) echo "powerpc-linux-gnu- powerpc-linux-musl-" ;;
    mips) echo "mips-linux-gnu- mips-linux-musl-" ;;
    mips64) echo "mips64-linux-gnuabi64- mips64-linux-gnu- mips64-linux-musl-" ;;
    *) echo "" ;;
  esac
}
qemu_candidates() {
  case "$1" in
    x64) echo "qemu-x86_64-static qemu-x86_64" ;;
    arm64) echo "qemu-aarch64-static qemu-aarch64" ;;
    arm) echo "qemu-arm-static qemu-arm" ;;
    x86) echo "qemu-i386-static qemu-i386" ;;
    ppc) echo "qemu-ppc-static qemu-ppc" ;;
    mips) echo "qemu-mips-static qemu-mips" ;;
    mips64) echo "qemu-mips64-static qemu-mips64" ;;
    *) echo "" ;;
  esac
}

# Target list from positional args or environment.
if [ "$#" -gt 0 ]; then
  RAW_TARGETS="$*"
else
  RAW_TARGETS="${V3_CROSS_TARGETS:-x64 arm64}"
fi
TARGET_LIST=()
for t in $RAW_TARGETS; do
  case "$t" in
    x64|arm64|rv64|arm|x86|ppc|mips|mips64) TARGET_LIST+=("$t") ;;
    *) echo "FAIL unsupported target '$t' (supported: x64 arm64 rv64 arm x86 ppc mips mips64; obsolete targets are EXPECTED-REMOVED)" >&2; exit 2 ;;
  esac
done
if [ "${#TARGET_LIST[@]}" -eq 0 ]; then
  echo "FAIL no targets selected" >&2
  exit 2
fi
TARGET_COUNT="${#TARGET_LIST[@]}"

default_host_cc() {
  if [ -n "${V3_CROSS_HOST_CC:-}" ]; then
    printf '%s\n' "$V3_CROSS_HOST_CC"
  elif command -v gcc >/dev/null 2>&1; then
    printf 'gcc\n'
  elif command -v clang >/dev/null 2>&1; then
    printf 'clang\n'
  elif command -v cc >/dev/null 2>&1; then
    printf 'cc\n'
  else
    printf 'gcc\n'
  fi
}
HOST_CC_BASE="$(default_host_cc)"

# Detect a 32-bit host compiler for 32-bit targets on a 64-bit host.  It must
# both compile and run a host executable (LuaJIT needs pointer-size parity
# between host buildvm and target).
HOST_CC_32=""
HOST_CC_32_CHECKED=0
detect_host_cc_32() {
  if [ "$HOST_CC_32_CHECKED" != 1 ]; then
    HOST_CC_32_CHECKED=1
    local pc="$TMP/host32.c"
    local pb="$TMP/host32.bin"
    printf 'int main(void){return 0;}\n' > "$pc"
    local -a cmd=()
    local cand=""
    if [ -n "${V3_CROSS_HOST_CC_32:-}" ]; then
      cand="$V3_CROSS_HOST_CC_32"
      read -r -a cmd <<< "$cand"
      if "${cmd[@]}" "$pc" -o "$pb" >/dev/null 2>&1 && "$pb" >/dev/null 2>&1; then
        HOST_CC_32="$cand"
      fi
    fi
    if [ -z "$HOST_CC_32" ] && command -v gcc >/dev/null 2>&1; then
      if gcc -m32 "$pc" -o "$pb" >/dev/null 2>&1 && "$pb" >/dev/null 2>&1; then
        HOST_CC_32="gcc -m32"
      fi
    fi
    if [ -z "$HOST_CC_32" ] && command -v clang >/dev/null 2>&1; then
      if clang -m32 "$pc" -o "$pb" >/dev/null 2>&1 && "$pb" >/dev/null 2>&1; then
        HOST_CC_32="clang -m32"
      fi
    fi
  fi
  [ -n "$HOST_CC_32" ]
}

PROBE_C="$TMP/toolchain_probe.c"
PROBE_BIN="$TMP/toolchain_probe.bin"
PROBE_LOG="$TMP/toolchain_probe.log"
printf 'int main(void){return 0;}\n' > "$PROBE_C"

toolchain_probe_prefix() { # prefix
  local prefix="$1"
  local cmd="${prefix}gcc"
  command -v "$cmd" >/dev/null 2>&1 || return 1
  "$cmd" "$PROBE_C" -o "$PROBE_BIN" >"$PROBE_LOG" 2>&1 || return 1
  return 0
}
toolchain_probe_zig() { # zig triple
  local triple="$1"
  command -v zig >/dev/null 2>&1 || return 1
  zig cc -target "$triple" "$PROBE_C" -o "$PROBE_BIN" >"$PROBE_LOG" 2>&1 || return 1
  return 0
}

TC_KIND=""
TC_PREFIX=""
TC_CC=""
TC_HOST_CC=""
TC_TRIPLET=""
TC_DESC=""
TC_SKIP_REASON=""

detect_full_toolchain() { # arch
  local arch="$1"
  local bits host_bits prefix_override prefix p zig_trip
  bits="$(target_bits "$arch")"
  host_bits="$HOST_BITS"
  TC_KIND=""; TC_PREFIX=""; TC_CC=""; TC_HOST_CC=""; TC_TRIPLET=""; TC_DESC=""
  TC_SKIP_REASON=""

  if [ "$bits" = 64 ] && [ "$host_bits" != 64 ]; then
    TC_SKIP_REASON="64-bit target requires 64-bit host (host is ${host_bits}-bit)"
    return 1
  fi
  if [ "$bits" = 32 ] && [ "$host_bits" = 64 ]; then
    if ! detect_host_cc_32; then
      TC_SKIP_REASON="32-bit target requires a runnable 32-bit host compiler (e.g. gcc -m32 / gcc-multilib)"
      return 1
    fi
    TC_HOST_CC="$HOST_CC_32"
  else
    TC_HOST_CC="$HOST_CC_BASE"
  fi

  local var_name
  var_name="V3_CROSS_PREFIX_$(printf '%s' "$arch" | tr '[:lower:]' '[:upper:]')"
  prefix_override="$(printenv "$var_name" 2>/dev/null || true)"
  if [ -z "$prefix_override" ] && [ "$TARGET_COUNT" -eq 1 ] && [ -n "${CROSS:-}" ]; then
    prefix_override="$CROSS"
  fi
  if [ -n "$prefix_override" ]; then
    if toolchain_probe_prefix "$prefix_override"; then
      TC_KIND=prefix; TC_PREFIX="$prefix_override"; TC_CC="${prefix_override}gcc"
      TC_TRIPLET="${prefix_override%-}"; TC_DESC="cross prefix $prefix_override"
      return 0
    fi
    TC_SKIP_REASON="configured cross prefix '$prefix_override' failed simple target link probe"
    return 1
  fi

  for p in $(cross_prefix_candidates "$arch"); do
    if toolchain_probe_prefix "$p"; then
      TC_KIND=prefix; TC_PREFIX="$p"; TC_CC="${p}gcc"
      TC_TRIPLET="${p%-}"; TC_DESC="cross prefix $p"
      return 0
    fi
  done

  # Native multilib x86 cross build on an x64 host: make CC="gcc -m32" builds
  # both host tools and target in 32-bit mode (supported upstream example).
  if [ "$arch" = x86 ] && [ "$host_bits" = 64 ] && [ -n "$HOST_CC_32" ]; then
    TC_KIND=multilib
    TC_CC="$HOST_CC_32"
    TC_HOST_CC="$HOST_CC_32"
    TC_TRIPLET="i686-linux-gnu"
    TC_DESC="native multilib ($HOST_CC_32)"
    return 0
  fi

  if command -v zig >/dev/null 2>&1; then
    zig_trip="$(zig_triplet "$arch")"
    if [ -n "$zig_trip" ] && toolchain_probe_zig "$zig_trip"; then
      TC_KIND=zig; TC_CC="zig cc -target $zig_trip"; TC_TRIPLET="$zig_trip"
      TC_DESC="zig cc -target $zig_trip"
      return 0
    fi
  fi

  TC_SKIP_REASON="no cross compiler/QEMU toolchain found (tried prefixes: $(cross_prefix_candidates "$arch"); zig: $(zig_triplet "$arch"))"
  return 1
}

# ---------------------------------------------------------------------------
# Build version materialization and source-tree copy helper.
# ---------------------------------------------------------------------------
resolve_source_relver() {
  local rel="" raw=""
  if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
    case "$SOURCE_DATE_EPOCH" in ''|*[!0-9]*)
      echo "FAIL invalid SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH (must be numeric)" >&2
      return 1 ;;
    esac
    rel="$SOURCE_DATE_EPOCH"
  fi
  if [ -z "$rel" ] && command -v git >/dev/null 2>&1; then
    rel="$(git -C "$ROOT" show -s --format=%ct 2>/dev/null || true)"
  fi
  if [ -z "$rel" ] && [ -f "$ROOT/.relver" ]; then
    raw="$(tr -d '[:space:]' < "$ROOT/.relver" 2>/dev/null || true)"
    case "$raw" in ''|*[!0-9]*) ;; *) rel="$raw" ;; esac
  fi
  case "$rel" in ''|*[!0-9]*)
    echo "FAIL cannot determine numeric source relver (git unavailable and .relver is not numeric)" >&2
    return 1 ;;
  esac
  printf '%s\n' "$rel"
}

check_version_log() { # log label
  local log="$1" label="$2"
  if grep -qE 'WARNING Cannot determine rolling release version|ERROR \.relver contains|LUAJIT 2\.1\.ROLLING|^ROLLING$' "$log" 2>/dev/null; then
    echo "FAIL $label build log indicates ROLLING/unexpanded version"
    grep -nE 'WARNING Cannot determine rolling release version|ERROR \.relver|ROLLING' "$log" | head -5
    return 1
  fi
  return 0
}

SOURCE_RELVER="$(resolve_source_relver)" || exit 2

# Build-tree copy helper (current worktree sources, without .git; clean src).
prepare_copy() { # destination
  local dest="$1" item
  mkdir -p "$dest" || return 1
  for item in Makefile .relver src dynasm v3 test; do
    if [ -e "$ROOT/$item" ]; then
      cp -R "$ROOT/$item" "$dest/" || return 1
    fi
  done
  printf '%s\n' "$SOURCE_RELVER" > "$dest/.relver" || return 1
  (cd "$dest" && make -C src clean >/dev/null 2>&1) || true
  return 0
}

make_smoke_file() { # copy
  printf 'assert(1+1==2); assert(type("x")=="string"); print("v3 smoke ok")\n' > "$1/smoke.lua"
}

# ---------------------------------------------------------------------------
# Run a built binary natively or under qemu.
# ---------------------------------------------------------------------------
run_target_smoke() { # arch bin copy kind triplet prefix
  local arch="$1" bin="$2" copy="$3" kind="$4" trip="$5" prefix="$6"
  local log="$copy/smoke.log"
  local direct=0
  if [ "$arch" = "$HOST_ARCH" ]; then direct=1; fi
  if [ "$arch" = x86 ] && { [ "$HOST_ARCH" = x64 ] || [ "$HOST_ARCH" = x86 ]; }; then direct=1; fi

  if [ "$direct" = 1 ]; then
    if timeout "$SMOKE_TIMEOUT" "$bin" -v >"$log" 2>&1 &&
       grep -Fq "2.1.$SOURCE_RELVER" "$log" &&
       ! grep -q "ROLLING" "$log" &&
       timeout "$SMOKE_TIMEOUT" "$bin" "$copy/smoke.lua" >>"$log" 2>&1 &&
       grep -q "v3 smoke ok" "$log"; then
      mark_pass "run $arch smoke (native)"
      return 0
    fi
    mark_fail "run $arch smoke (native) failed"
    show_log_failure "$log" 12
    return 1
  fi

  local qemu_cmd="" q
  for q in $(qemu_candidates "$arch"); do
    if command -v "$q" >/dev/null 2>&1; then qemu_cmd="$q"; break; fi
  done
  if [ -z "$qemu_cmd" ]; then
    mark_skip "run $arch smoke: qemu binary not found (tried: $(qemu_candidates "$arch"))"
    return 0
  fi

  local ld_prefix=""
  if [ "$kind" = prefix ] && [ -n "$trip" ]; then
    if [ -d "/usr/$trip" ]; then ld_prefix="/usr/$trip"; fi
    local sr=""
    sr="$("${prefix}gcc" -print-sysroot 2>/dev/null || true)"
    if [ -n "$sr" ] && [ "$sr" != "/" ] && [ -d "$sr" ]; then ld_prefix="$sr"; fi
  fi

  local -a qemu_args=("$qemu_cmd")
  if [ -n "$ld_prefix" ]; then qemu_args+=(-L "$ld_prefix"); fi
  if timeout "$SMOKE_TIMEOUT" "${qemu_args[@]}" "$bin" -v >"$log" 2>&1 &&
     grep -Fq "2.1.$SOURCE_RELVER" "$log" &&
     ! grep -q "ROLLING" "$log" &&
     timeout "$SMOKE_TIMEOUT" "${qemu_args[@]}" "$bin" "$copy/smoke.lua" >>"$log" 2>&1 &&
     grep -q "v3 smoke ok" "$log"; then
    if [ -n "$ld_prefix" ]; then
      mark_pass "run $arch smoke (qemu $qemu_cmd, ld_prefix=$ld_prefix)"
    else
      mark_pass "run $arch smoke (qemu $qemu_cmd)"
    fi
    return 0
  fi
  mark_fail "run $arch smoke (qemu $qemu_cmd) failed"
  show_log_failure "$log" 12
  return 1
}

# ---------------------------------------------------------------------------
# Native full build.
# ---------------------------------------------------------------------------
build_native() { # arch copy
  local arch="$1" copy="$2" log="$2/build.log"
  local -a args=(-C "$copy" -j"$JOBS" CC="$HOST_CC_BASE" HOST_CC="$HOST_CC_BASE")
  echo "  full native build: $HOST_CC_BASE"
  if ! timeout "$BUILD_TIMEOUT" make "${args[@]}" >"$log" 2>&1; then
    mark_fail "full native build $arch"
    show_log_failure "$log" 15
    save_log "$log" "native-$arch-build"
    return 1
  fi
  if ! check_version_log "$log" "full native build $arch"; then
    mark_fail "full native build $arch version reproducibility"
    save_log "$log" "native-$arch-build"
    return 1
  fi
  local bin="$copy/src/luajit"
  if [ ! -x "$bin" ]; then
    mark_fail "full native build $arch produced no executable ($bin)"
    show_log_failure "$log" 12
    return 1
  fi
  mark_pass "full native build $arch"
  make_smoke_file "$copy"
  run_target_smoke "$arch" "$bin" "$copy" native "" ""
  return 0
}

# ---------------------------------------------------------------------------
# Full cross build + qemu smoke (when detected toolchain is available).
# ---------------------------------------------------------------------------
build_cross_full() { # arch copy
  local arch="$1" copy="$2" log="$2/build.log"
  local -a args=(-C "$copy" -j"$JOBS" BUILDMODE=static TARGET_SYS=Linux "HOST_CC=$TC_HOST_CC" TARGET_STRIP=:)
  case "$TC_KIND" in
    prefix)
      args+=("CROSS=$TC_PREFIX")
      ;;
    multilib)
      args+=("CC=$TC_CC")
      ;;
    zig)
      args+=("CC=$TC_CC" "TARGET_LDFLAGS=-static")
      ;;
  esac
  echo "  full cross build: $TC_DESC"
  if ! timeout "$BUILD_TIMEOUT" make "${args[@]}" >"$log" 2>&1; then
    mark_fail "full cross build $arch ($TC_DESC)"
    show_log_failure "$log" 15
    save_log "$log" "cross-$arch-build"
    return 1
  fi
  if ! check_version_log "$log" "full cross build $arch"; then
    mark_fail "full cross build $arch version reproducibility"
    save_log "$log" "cross-$arch-build"
    return 1
  fi
  local bin="$copy/src/luajit"
  if [ ! -x "$bin" ]; then
    mark_fail "full cross build $arch produced no executable ($bin)"
    show_log_failure "$log" 12
    save_log "$log" "cross-$arch-build"
    return 1
  fi
  mark_pass "full cross build $arch ($TC_DESC)"
  make_smoke_file "$copy"
  run_target_smoke "$arch" "$bin" "$copy" "$TC_KIND" "$TC_TRIPLET" "$TC_PREFIX"
  return 0
}

# ---------------------------------------------------------------------------
# Static VM generation validation (DynASM + buildvm + lj_vm.S + headers).
# ---------------------------------------------------------------------------
validate_static_macros() { # cc-command arch copy
  local cc="$1" arch="$2" copy="$3"
  local expected_name expected_bits expected_endian expected_gc64 expected_ffi
  case "$arch" in
    x64)    expected_name=x64;    expected_bits=64; expected_endian=LUAJIT_LE; expected_gc64=1; expected_ffi=1 ;;
    arm64)  expected_name=arm64;  expected_bits=64; expected_endian=LUAJIT_LE; expected_gc64=1; expected_ffi=1 ;;
    arm)    expected_name=arm;    expected_bits=32; expected_endian=LUAJIT_LE; expected_gc64=0; expected_ffi=1 ;;
    x86)    expected_name=x86;    expected_bits=32; expected_endian=LUAJIT_LE; expected_gc64=0; expected_ffi=1 ;;
    ppc)    expected_name=ppc;    expected_bits=32; expected_endian=LUAJIT_BE; expected_gc64=0; expected_ffi=1 ;;
    mips)   expected_name=mips;   expected_bits=32; expected_endian=LUAJIT_BE; expected_gc64=0; expected_ffi=1 ;;
    mips64) expected_name=mips64; expected_bits=64; expected_endian=LUAJIT_BE; expected_gc64=1; expected_ffi=1 ;;
    *) return 1 ;;
  esac
  local -a cmd=()
  read -r -a cmd <<< "$cc"
  local out="$copy/static-macros-$arch.log"
  if ! timeout "$SMOKE_TIMEOUT" "${cmd[@]}" -I "$copy/src" -E -dM \
       "$copy/src/lj_arch.h" >"$out" 2>"$out.err"; then
    return 1
  fi
  grep -Eq "^#define LJ_ARCH_NAME[[:space:]]+\"${expected_name}\"$" "$out" &&
  grep -Eq "^#define LJ_ARCH_BITS[[:space:]]+${expected_bits}$" "$out" &&
  grep -Eq "^#define LJ_ARCH_ENDIAN[[:space:]]+${expected_endian}$" "$out" &&
  grep -Eq "^#define LJ_GC64[[:space:]]+${expected_gc64}$" "$out" &&
  grep -Eq "^#define LJ_HASFFI[[:space:]]+${expected_ffi}$" "$out"
}

static_gcc_candidate() { # arch -> echoes best-effort host gcc target command
  case "$1" in
    x64)    echo "gcc -DLUAJIT_TARGET=LUAJIT_ARCH_x64" ;;
    x86)    echo "gcc -DLUAJIT_TARGET=LUAJIT_ARCH_x86" ;;
    arm64)  echo "gcc -DLUAJIT_TARGET=LUAJIT_ARCH_arm64" ;;
    arm)    echo "gcc -DLUAJIT_TARGET=LUAJIT_ARCH_arm -D__ARM_PCS_VFP=1 -D__ARM_ARCH=7 -D__ARM_EABI__=1" ;;
    ppc)    echo "gcc -U_LP64 -DLUAJIT_TARGET=LUAJIT_ARCH_ppc -DLJ_ARCH_ENDIAN=LUAJIT_BE" ;;
    mips)   echo "gcc -DLUAJIT_TARGET=LUAJIT_ARCH_mips -D_MIPS_SIM=1 -D_MIPS_SIM_ABI32=1" ;;
    mips64) echo "gcc -DLUAJIT_TARGET=LUAJIT_ARCH_mips64 -D_MIPS_SIM=3 -D_MIPS_SIM_ABI64=3" ;;
    *)      return 1 ;;
  esac
}

find_static_preprocessor() { # arch copy -> echoes TARGET_CC command or empty
  local arch="$1" copy="$2"
  local trip cand
  trip="$(target_triplet "$arch")"
  if command -v clang >/dev/null 2>&1; then
    cand="clang -target $trip"
    if validate_static_macros "$cand" "$arch" "$copy"; then
      printf '%s\n' "$cand"
      return 0
    fi
  fi
  if command -v gcc >/dev/null 2>&1; then
    cand="$(static_gcc_candidate "$arch" || true)"
    if [ -n "$cand" ] && validate_static_macros "$cand" "$arch" "$copy"; then
      printf '%s\n' "$cand"
      return 0
    fi
  fi
  return 1
}

static_validate() { # arch copy
  local arch="$1" copy="$2"
  local static_cc bits shost
  static_cc="$(find_static_preprocessor "$arch" "$copy" || true)"
  if [ -z "$static_cc" ]; then
    mark_skip "static VM generation $arch: no target preprocessor (clang -target or gcc fallback) available"
    return 0
  fi
  if [ "$static_cc" = "clang -target $(target_triplet "$arch")" ]; then
    echo "  static preprocessor: $static_cc"
  else
    echo "  static preprocessor: $static_cc (host gcc forced target, best-effort)"
  fi

  local dasc_log="$copy/dasc.log"
  if timeout "$BUILD_TIMEOUT" make -C "$copy/src" \
       "HOST_CC=$HOST_CC_BASE" "TARGET_CC=$static_cc" TARGET_SYS=Linux \
       host/buildvm_arch.h >"$dasc_log" 2>&1; then
    if ! check_version_log "$dasc_log" "static dasc/dynasm $arch"; then
      mark_fail "static dasc/dynasm $arch version reproducibility"
      save_log "$dasc_log" "static-$arch-dasc"
      return 0
    fi
    if [ -s "$copy/src/host/buildvm_arch.h" ]; then
      mark_pass "static dasc/dynasm $arch (vm_${arch}.dasc -> host/buildvm_arch.h)"
    else
      mark_fail "static dasc/dynasm $arch produced empty host/buildvm_arch.h"
      save_log "$dasc_log" "static-$arch-dasc"
      return 0
    fi
  else
    mark_fail "static dasc/dynasm $arch (vm_${arch}.dasc)"
    show_log_failure "$dasc_log" 12
    save_log "$dasc_log" "static-$arch-dasc"
    return 0
  fi

  bits="$(target_bits "$arch")"
  shost=""
  if [ "$bits" = "$HOST_BITS" ]; then
    shost="$HOST_CC_BASE"
  elif [ "$bits" = 32 ] && [ "$HOST_BITS" = 64 ]; then
    detect_host_cc_32 || true
    if [ -n "$HOST_CC_32" ]; then shost="$HOST_CC_32"; fi
  fi
  if [ -z "$shost" ]; then
    mark_skip "static buildvm/lj_vm generation $arch: need ${bits}-bit host compiler (e.g. gcc -m32); dasc generation already checked"
    return 0
  fi

  local vm_log="$copy/buildvm.log"
  local -a targets=(host/minilua host/buildvm host/buildvm_arch.h lj_vm.S \
                    lj_bcdef.h lj_ffdef.h lj_libdef.h lj_recdef.h lj_folddef.h jit/vmdef.lua)
  echo "  static buildvm host compiler: $shost"
  if timeout "$BUILD_TIMEOUT" make -C "$copy/src" \
       "HOST_CC=$shost" "TARGET_CC=$static_cc" TARGET_SYS=Linux \
       "${targets[@]}" >"$vm_log" 2>&1; then
    if ! check_version_log "$vm_log" "static VM generation $arch"; then
      mark_fail "static VM generation $arch version reproducibility"
      save_log "$vm_log" "static-$arch-buildvm"
    elif [ -s "$copy/src/host/buildvm_arch.h" ] && [ -s "$copy/src/lj_vm.S" ] &&
       [ -s "$copy/src/lj_bcdef.h" ] && [ -x "$copy/src/host/buildvm" ]; then
      mark_pass "static VM generation $arch (buildvm + lj_vm.S + headers)"
    else
      mark_fail "static VM generation $arch produced missing/empty artifacts"
      save_log "$vm_log" "static-$arch-buildvm"
    fi
  else
    mark_fail "static VM generation $arch (buildvm/dasc -> lj_vm.S + headers)"
    show_log_failure "$vm_log" 12
    save_log "$vm_log" "static-$arch-buildvm"
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Main target loop (strictly serial).
# ---------------------------------------------------------------------------
echo "crossbuild: root=$ROOT"
echo "crossbuild: host=$HOST_ARCH (${HOST_BITS}-bit, $MACHINE) mode=$MODE jobs=$JOBS"
echo "crossbuild: targets=${TARGET_LIST[*]}"
echo "crossbuild: tools: clang=$(command -v clang 2>/dev/null || echo none) zig=$(command -v zig 2>/dev/null || echo none) gcc=$(command -v gcc 2>/dev/null || echo none)"
if detect_host_cc_32; then
  echo "crossbuild: 32-bit host compiler=$HOST_CC_32"
else
  echo "crossbuild: 32-bit host compiler=<unavailable>"
fi

idx=0
for arch in "${TARGET_LIST[@]}"; do
  idx=$((idx + 1))
  section "target $arch"
  if [ "$arch" = rv64 ]; then
    mark_expected_unimplemented "policy-only target rv64 (rv64-rva23 is not implemented; no backend/build attempted)"
    continue
  fi
  if obsolete_target "$arch" && [ "$allow_obsolete" != 1 ]; then
    mark_expected_removed "obsolete target $arch rejected by experimental v3 platform baseline policy (Stage A; backend files still present; set LUAJIT_ALLOW_OBSOLETE_TARGET=1 only for explicit compatibility checks)"
    continue
  fi
  if obsolete_target "$arch"; then
    echo "WARNING: obsolete target $arch enabled via LUAJIT_ALLOW_OBSOLETE_TARGET=1 compatibility override (outside baseline gate)"
  fi
  work="$TMP/$arch-$idx"
  mkdir -p "$work" || {
    mark_fail "create work dir for $arch"
    continue
  }
  if ! prepare_copy "$work"; then
    mark_fail "prepare source copy for $arch"
    continue
  fi

  if [ "$MODE" = auto ] && [ "$arch" = "$HOST_ARCH" ]; then
    build_native "$arch" "$work"
    continue
  fi

  if [ "$MODE" = auto ]; then
    if detect_full_toolchain "$arch"; then
      build_cross_full "$arch" "$work"
    else
      mark_skip "full cross build $arch: $TC_SKIP_REASON"
      static_validate "$arch" "$work"
    fi
  else
    static_validate "$arch" "$work"
  fi
done

section "summary"
echo "crossbuild: pass=$PASS_COUNT skip=$SKIP_COUNT fail=$FAIL_COUNT expected_removed=$EXPECTED_REMOVED_COUNT expected_unimplemented=$EXPECTED_UNIMPLEMENTED_COUNT"
if [ "$KEEP_BUILD" = 1 ]; then echo "crossbuild: kept temp root: $TMP"; fi
if [ -n "$LOG_DIR" ]; then echo "crossbuild: logs copied to: $LOG_DIR"; fi
if [ "$FAIL_COUNT" -eq 0 ]; then
  echo "CROSSBUILD CHECKS PASSED"
  exit 0
else
  echo "CROSSBUILD FAILURES PRESENT"
  exit 1
fi
