#!/usr/bin/env bash
# One-shot LuaJIT v3 CI entrypoint.
# Builds (optionally clean) and runs the portable gate strictly serially.
#
# Usage: v3/scripts/ci.sh
# Optional environment:
#   V3_BUILD=1        (default 1) build before running gate; 0 reuses binary
#   V3_CLEAN=1        clean before build (default: 1 full, 0 with V3_QUICK=1)
#   V3_JOBS=2         make parallelism for the build only
#   V3_QUICK=1        skip clean, internal/external benches and selfhost by
#                     default; override individual V3_CHECK_* variables if
#                     desired (also accepted as --quick)
#   V3_BIN=path       binary passed to gate (default $ROOT/src/luajit)
#   V3_BUILD_TIMEOUT=600
#   LUAJIT_ARENA / V3_BENCH_DIR / V3_TESTS_DIR / V3_CHECK_* / V3_STRICT_EXTERNAL
#                     are passed through to gate.sh
#
# Only the repository and an optional external arena are used; no container
# path is assumed.  Tests/benches are serial; only the compilation step uses
# make -j"$V3_JOBS".
set -u

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"

CLI_QUICK=0
case "${1:-}" in
  -h|--help)
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
    ;;
  --quick)
    if [ "$#" -gt 1 ]; then
      echo "usage: $0 [--quick] (remaining options via environment variables)" >&2
      exit 2
    fi
    CLI_QUICK=1
    ;;
  "") ;;
  *)
    echo "usage: $0 [--quick] (remaining options via environment variables)" >&2
    exit 2
    ;;
esac

QUICK="${V3_QUICK:-$CLI_QUICK}"
BUILD="${V3_BUILD:-1}"
JOBS="${V3_JOBS:-2}"
BIN="${V3_BIN:-$ROOT/src/luajit}"
BUILD_TIMEOUT="${V3_BUILD_TIMEOUT:-600}"

case "$QUICK" in 0|1) ;; *) echo "FAIL invalid V3_QUICK=$QUICK (use 0 or 1)" >&2; exit 2 ;; esac
case "$BUILD" in 0|1) ;; *) echo "FAIL invalid V3_BUILD=$BUILD (use 0 or 1)" >&2; exit 2 ;; esac
case "$JOBS" in ''|*[!0-9]*) echo "FAIL invalid V3_JOBS=$JOBS" >&2; exit 2 ;; esac
if [ "$JOBS" -lt 1 ]; then echo "FAIL invalid V3_JOBS=$JOBS" >&2; exit 2; fi

if [ -n "${V3_CLEAN+x}" ]; then
  CLEAN="${V3_CLEAN}"
  case "$CLEAN" in 0|1) ;; *) echo "FAIL invalid V3_CLEAN=$CLEAN (use 0 or 1)" >&2; exit 2 ;; esac
elif [ "$QUICK" = 1 ]; then
  CLEAN=0
else
  CLEAN=1
fi

if ! command -v timeout >/dev/null 2>&1; then
  echo "FAIL timeout command not found (coreutils timeout is required)" >&2
  exit 2
fi

echo "ci: root=$ROOT build=$BUILD clean=$CLEAN quick=$QUICK jobs=$JOBS"
if [ "$BUILD" = 1 ]; then
  if ! command -v make >/dev/null 2>&1; then
    echo "FAIL build requested but make not found (set V3_BUILD=0 to reuse a binary)" >&2
    exit 2
  fi
  if [ "$CLEAN" = 1 ]; then
    echo "=== clean build: make clean ==="
    if ! (cd "$ROOT" && timeout "$BUILD_TIMEOUT" make clean); then
      echo "FAIL make clean" >&2
      exit 1
    fi
  fi
  echo "=== build: make -j$JOBS ==="
  BUILD_T0=$(date +%s)
  if ! (cd "$ROOT" && timeout "$BUILD_TIMEOUT" make -j"$JOBS"); then
    echo "FAIL build (make -j$JOBS)" >&2
    exit 1
  fi
  BUILD_T1=$(date +%s)
  echo "ci: build ok ($((BUILD_T1 - BUILD_T0))s)"
else
  echo "ci: build skipped (V3_BUILD=0), reusing $BIN"
fi

if [ ! -x "$BIN" ]; then
  echo "FAIL luajit binary is not executable: $BIN (build first or set V3_BIN)" >&2
  exit 2
fi

if [ "$QUICK" = 1 ]; then
  # Quick mode keeps smoke, JIT tests, test/v3 and arena luajit3 if present.
  if [ -z "${V3_CHECK_SELFHOST+x}" ]; then export V3_CHECK_SELFHOST=0; fi
  if [ -z "${V3_CHECK_BENCH+x}" ]; then export V3_CHECK_BENCH=0; fi
  if [ -z "${V3_CHECK_PERF+x}" ]; then export V3_CHECK_PERF=0; fi
  if [ -z "${V3_CHECK_INTERNAL_BENCH+x}" ]; then export V3_CHECK_INTERNAL_BENCH=0; fi
  echo "ci: quick mode (selfhost/benches/internal benches/clean skipped by default; explicit overrides respected)"
fi

exec bash "$ROOT/v3/scripts/gate.sh" "$BIN"
