#!/usr/bin/env bash
# Build the standalone selfhost seed M0b/M0c binary (generic VM engine + guest data).
#
# Build-time vs runtime boundary:
#   * host repo LuaJIT (default src/luajit) runs v3/seed/ssa2c.lua to turn
#     the guest source into deterministic immutable guest data C
#     (default v3/seed/generated_guest.c; v3/seed/.gitignore covers all
#     default generated/build outputs, while explicit env overrides win);
#   * the generated guest data + generic v3/seed/vm_engine.c +
#     v3/seed/seed_main.c + owned v3/kernel/*.c are compiled and linked only
#     with the system C compiler; no host LuaJIT object, library or source
#     header participates in the final ELF.
#
# Environment overrides:
#   CC, MAKE, LUAJIT (host generator path), SEED_BIN (output path; default
#     v3/seed/lj3_seed, ignored by v3/seed/.gitignore)
#   SEED_GUEST (default v3/seed/guest.lua), SEED_GEN (default
#     v3/seed/generated_guest.c; ignored by v3/seed/.gitignore),
#     SEED_GEN_SCRIPT (default v3/seed/ssa2c.lua)
#   SEED_META (optional metadata output path passed to generator --meta)
#   SEED_PROG (optional M0c serialized program binary output path; generator
#     --prog; emitted in SEED_REGEN=1 mode and cleaned on failure)
#   SEED_REGEN=1 default; 0 compiles existing generated guest data C-only
#   SEED_ASAN=1 builds lj3_seed_asan with -fsanitize=address,undefined
#   SEED_GEN_TIMEOUT (default 60), SEED_BUILD_TIMEOUT (default 120)
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
cd "$ROOT"

CC="${CC:-cc}"
MAKE="${MAKE:-make}"
LUAJIT="${LUAJIT:-$ROOT/src/luajit}"
SEED_REGEN="${SEED_REGEN:-1}"
SEED_ASAN="${SEED_ASAN:-0}"
SEED_GUEST="${SEED_GUEST:-$ROOT/v3/seed/guest.lua}"
SEED_GEN="${SEED_GEN:-$ROOT/v3/seed/generated_guest.c}"
SEED_GEN_SCRIPT="${SEED_GEN_SCRIPT:-$ROOT/v3/seed/ssa2c.lua}"
SEED_META="${SEED_META:-}"
SEED_PROG="${SEED_PROG:-}"
GEN_TIMEOUT="${SEED_GEN_TIMEOUT:-60}"
BUILD_TIMEOUT="${SEED_BUILD_TIMEOUT:-120}"

case "$SEED_REGEN" in
  0|1) ;;
  *) echo "seed_build: SEED_REGEN must be 0 or 1" >&2; exit 2 ;;
esac
case "$SEED_ASAN" in
  0|1) ;;
  *) echo "seed_build: SEED_ASAN must be 0 or 1" >&2; exit 2 ;;
esac

if [ "$SEED_ASAN" = "1" ]; then
  DEFAULT_BIN="$ROOT/v3/seed/lj3_seed_asan"
  CFLAGS_OPT="-O1 -g -std=c99 -Wall -Wextra -Werror -pedantic -fno-ident -fsanitize=address,undefined -fno-omit-frame-pointer"
  LDFLAGS_OPT="-fsanitize=address,undefined"
else
  DEFAULT_BIN="$ROOT/v3/seed/lj3_seed"
  CFLAGS_OPT="-O2 -std=c99 -Wall -Wextra -Werror -pedantic -fno-ident"
  LDFLAGS_OPT=""
fi
BIN="${SEED_BIN:-$DEFAULT_BIN}"

mkdir -p "$ROOT/v3/seed"
cleanup_fail() {
  rm -f "$BIN" "$SEED_GEN" "$SEED_GEN.tmp"
  if [ -n "$SEED_META" ]; then
    rm -f "$SEED_META" "$SEED_META.tmp"
  fi
  if [ -n "$SEED_PROG" ]; then
    rm -f "$SEED_PROG" "$SEED_PROG.tmp"
  fi
}

# Remove the target binary first so a failed rebuild never leaves a stale
# executable.  In regenerate mode also drop old generated data (and temp)
# before invoking the generator.
rm -f "$BIN"

if [ "$SEED_REGEN" = "1" ]; then
  rm -f "$SEED_GEN" "$SEED_GEN.tmp"
  if [ -n "$SEED_META" ]; then
    rm -f "$SEED_META" "$SEED_META.tmp"
  fi
  if [ -n "$SEED_PROG" ]; then
    rm -f "$SEED_PROG" "$SEED_PROG.tmp"
  fi
  if [ ! -x "$LUAJIT" ]; then
    echo "seed_build: host LuaJIT generator prerequisite is missing or not executable: $LUAJIT" >&2
    echo "seed_build: build host LuaJIT first (e.g. make -j8) or set LUAJIT=/path/to/luajit;" >&2
    echo "seed_build: SEED_REGEN=0 compiles existing guest data C with C only." >&2
    cleanup_fail
    exit 2
  fi
  GEN_ARGS=("$SEED_GEN_SCRIPT" "$SEED_GUEST" "$SEED_GEN")
  if [ -n "$SEED_META" ]; then
    GEN_ARGS+=(--meta "$SEED_META")
  fi
  if [ -n "$SEED_PROG" ]; then
    GEN_ARGS+=(--prog "$SEED_PROG")
  fi
  if ! env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}" \
      timeout "$GEN_TIMEOUT" "$LUAJIT" "${GEN_ARGS[@]}"; then
    cleanup_fail
    exit 2
  fi
else
  if [ ! -f "$SEED_GEN" ]; then
    echo "seed_build: SEED_REGEN=0 requires existing $SEED_GEN" >&2
    cleanup_fail
    exit 2
  fi
fi

if ! env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}" \
    timeout "$BUILD_TIMEOUT" "$MAKE" -C "$ROOT/v3/seed" \
      "CC=$CC" "REGEN=0" "BIN=$BIN" "GEN=$SEED_GEN" \
      "CPPFLAGS=-I../kernel -I." "CFLAGS=$CFLAGS_OPT" "LDFLAGS=$LDFLAGS_OPT" \
      all; then
  cleanup_fail
  exit 2
fi
