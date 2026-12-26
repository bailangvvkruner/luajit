#!/bin/sh
# Run all v3 correctness tests (test/v3/*.lua) with JIT enabled and disabled.
# Internal benchmarks are included by default; set V3_CHECK_INTERNAL_BENCH=0
# or V3_QUICK=1 to skip pattern_bench.lua and global_plus_microbench.lua.
set -eu
cd "$(dirname "$0")/../.."
if ! command -v timeout >/dev/null 2>&1; then
  echo "FAIL timeout command not found (coreutils timeout is required)" >&2
  exit 2
fi
bin=${LUAJIT:-${V3_BIN:-./src/luajit}}
internal=${V3_CHECK_INTERNAL_BENCH:-1}
if [ -z "${V3_CHECK_INTERNAL_BENCH+x}" ] && [ "${V3_QUICK:-0}" = 1 ]; then
  internal=0
fi
case "$internal" in
  0|1) ;;
  *) echo "FAIL invalid V3_CHECK_INTERNAL_BENCH=$internal (use 0 or 1)" >&2; exit 2 ;;
esac
for f in test/v3/*.lua; do
  base="$(basename -- "$f")"
  case "$base" in
    pattern_bench.lua|global_plus_microbench.lua)
      if [ "$internal" != 1 ]; then
        echo "SKIP $f (internal benchmark; V3_CHECK_INTERNAL_BENCH=0)"
        continue
      fi
      ;;
  esac
  echo "== $f (JIT)"
  timeout 60 env LUA_PATH= LUA_INIT= V3_LUAJIT_BIN="$bin" V3_JIT_MODE=on \
    "$bin" "$f"
  echo "== $f (-joff)"
  timeout 60 env LUA_PATH= LUA_INIT= V3_LUAJIT_BIN="$bin" V3_JIT_MODE=off \
    "$bin" -joff "$f"
done
