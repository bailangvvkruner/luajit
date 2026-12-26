#!/usr/bin/env bash
# Build the standalone selfhost seed M0a binary (v3/seed/lj3_seed).
#
# Build-time vs runtime boundary:
#   * host repo LuaJIT (default src/luajit) runs v3/seed/ssa2c.lua to turn
#     v3/seed/guest.lua into v3/seed/generated_seed.c;
#   * the generated C + owned v3/kernel/*.c + v3/seed/seed_main.c are compiled
#     and linked only with the system C compiler; no host LuaJIT object,
#     library or source header participates in the final ELF.
#
# Environment overrides:
#   CC, MAKE, LUAJIT (host generator path), SEED_BIN (output path)
#   SEED_REGEN=1 default; 0 compiles existing generated_seed.c (C-only)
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
# Remove the target binary first so a failed rebuild never leaves a stale
# executable.  In regenerate mode also drop any old generated C (and temp)
# before invoking the generator.
rm -f "$BIN"

if [ "$SEED_REGEN" = "1" ]; then
  rm -f "$ROOT/v3/seed/generated_seed.c" "$ROOT/v3/seed/generated_seed.c.tmp"
  if [ ! -x "$LUAJIT" ]; then
    echo "seed_build: host LuaJIT generator prerequisite is missing or not executable: $LUAJIT" >&2
    echo "seed_build: build host LuaJIT first (e.g. make -j8) or set LUAJIT=/path/to/luajit;" >&2
    echo "seed_build: SEED_REGEN=0 compiles an existing generated_seed.c with C only." >&2
    exit 2
  fi
  env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}" \
    timeout "$GEN_TIMEOUT" "$LUAJIT" "$ROOT/v3/seed/ssa2c.lua" \
      "$ROOT/v3/seed/guest.lua" "$ROOT/v3/seed/generated_seed.c"
else
  if [ ! -f "$ROOT/v3/seed/generated_seed.c" ]; then
    echo "seed_build: SEED_REGEN=0 requires existing $ROOT/v3/seed/generated_seed.c" >&2
    exit 2
  fi
fi

env LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}" \
  timeout "$BUILD_TIMEOUT" "$MAKE" -C "$ROOT/v3/seed" \
    "CC=$CC" "REGEN=0" "BIN=$BIN" \
    "CPPFLAGS=-I../kernel -I." "CFLAGS=$CFLAGS_OPT" "LDFLAGS=$LDFLAGS_OPT" \
    all
