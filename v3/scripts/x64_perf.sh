#!/usr/bin/env bash
# LuaJIT v3 x64 benchmark / fallback / deopt harness.
#
# Runs self-contained deterministic workloads under current-tree and reference
# LuaJIT modes:
#   cur.jit / cur.joff                         (default JIT, -joff)
#   cur.xi_interp.jit / cur.xi_interp.joff     (xi.compile M2 sidecar)
#   cur.xi_jit.jit / cur.xi_jit.joff           (xi.jit.compile M4/M5 trace path)
#   ref.jit / ref.joff                         (LUAJIT_REF, official 2.1)
#   ref.xi_*.{jit,joff}                        (only if reference has jit.xi;
#                                               otherwise SKIP honestly)
#
# Environment:
#   QUICK=1          smoke mode (small n, REPEAT=1, functional validation only)
#   QUICK=0          timing/repeat mode (default; prints quiet-host warning)
#   REPEAT=N         timed repeats per workload/mode (default 1 quick, 3 timing)
#   BUILD=auto|0|1|clean  build current tree (default auto: reuse executable,
#                    or incremental make when LUAJIT_CUR is the default path
#                    and missing). BUILD=1 runs make; BUILD=clean runs clean+make.
#   LUAJIT_CUR=path  current-tree binary (default $ROOT/src/luajit)
#   LUAJIT_REF=path  official LuaJIT 2.1 baseline binary (optional; skip if unset)
#   WORKLOAD_TIMEOUT=120, BUILD_TIMEOUT=600, V3_JOBS=2
#   WORKLOADS="numeric_loop table_read_loop fallback_coercion mixed_workload
#              branch_phi_loop table_store_loop table_alloc_loop
#              call_helper_loop string_ops_loop"
#
# Output: comment metadata (# key=value) plus fixed-schema TSV rows (45 columns;
# see v3/docs/X64_BENCH_BASELINE.md). Timing wall_sec is only meaningful on a
# quiet host; never treat busy/shared-builder timings as performance results.
set -u

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
cd "$ROOT" || exit 2

if ! command -v timeout >/dev/null 2>&1; then
  echo "FAIL timeout command not found (coreutils timeout is required)" >&2
  exit 2
fi
if ! command -v date >/dev/null 2>&1; then
  echo "FAIL date command not found (GNU date with %N is required)" >&2
  exit 2
fi
if ! command -v awk >/dev/null 2>&1; then
  echo "FAIL awk command not found" >&2
  exit 2
fi

QUICK="${QUICK:-0}"
case "$QUICK" in
  0|1) ;;
  *) echo "FAIL invalid QUICK=$QUICK (use 0 or 1)" >&2; exit 2 ;;
esac
if [ "$QUICK" = 1 ]; then
  SCALE=smoke
  DEFAULT_REPEAT=1
else
  SCALE=timing
  DEFAULT_REPEAT=3
fi
REPEAT="${REPEAT:-$DEFAULT_REPEAT}"
case "$REPEAT" in
  ''|*[!0-9]*) echo "FAIL invalid REPEAT=$REPEAT (positive integer required)" >&2; exit 2 ;;
esac
if [ "$REPEAT" -lt 1 ]; then
  echo "FAIL invalid REPEAT=$REPEAT (positive integer required)" >&2
  exit 2
fi

LUAJIT_CUR_SET="${LUAJIT_CUR+x}"
LUAJIT_CUR="${LUAJIT_CUR:-$ROOT/src/luajit}"
LUAJIT_REF="${LUAJIT_REF:-}"
BUILD="${BUILD:-auto}"
JOBS="${V3_JOBS:-2}"
BUILD_TIMEOUT="${BUILD_TIMEOUT:-600}"
WORKLOAD_TIMEOUT="${WORKLOAD_TIMEOUT:-120}"
WORKLOADS="${WORKLOADS:-numeric_loop table_read_loop fallback_coercion mixed_workload branch_phi_loop table_store_loop table_alloc_loop call_helper_loop string_ops_loop}"
TMP_ROOT="${TMPDIR:-/tmp}"

BACKUP_REL=""
RELVER_SAVED=0
RELVER_EXISTED=0
RELVER_MODIFIED=0
TMP_FILES=()

cleanup() {
  local f
  if [ "${RELVER_MODIFIED:-0}" = 1 ]; then
    if [ "$RELVER_EXISTED" = 1 ] && [ -n "$BACKUP_REL" ] && [ -f "$BACKUP_REL" ]; then
      cp "$BACKUP_REL" "$ROOT/.relver" 2>/dev/null || true
    elif [ "$RELVER_EXISTED" = 0 ]; then
      rm -f "$ROOT/.relver" 2>/dev/null || true
    fi
    RELVER_MODIFIED=0
  fi
  if [ -n "$BACKUP_REL" ]; then rm -f "$BACKUP_REL" 2>/dev/null || true; fi
  for f in "${TMP_FILES[@]:-}"; do
    [ -n "$f" ] && rm -f "$f" 2>/dev/null || true
  done
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

materialize_relver() {
  # A synced tree without .git may carry the literal $Format:%ct$ template.
  # Materialize a numeric .relver temporarily for the build; restore on exit.
  if [ -e "$ROOT/.git" ]; then return 0; fi
  if [ -f "$ROOT/.relver" ] && grep -Eq '^[0-9]+$' "$ROOT/.relver"; then
    return 0
  fi
  local rel="${LJ3_RELVER:-${SOURCE_DATE_EPOCH:-}}"
  if ! [[ "$rel" =~ ^[0-9]+$ ]]; then rel="$(date +%s)"; fi
  if [ -f "$ROOT/.relver" ]; then
    BACKUP_REL="$(mktemp "$TMP_ROOT/x64perf.relver.XXXXXX")" || return 1
    cp "$ROOT/.relver" "$BACKUP_REL" || return 1
    RELVER_EXISTED=1
  else
    RELVER_EXISTED=0
  fi
  printf '%s\n' "$rel" > "$ROOT/.relver" || return 1
  RELVER_MODIFIED=1
  return 0
}

restore_relver() {
  if [ "${RELVER_MODIFIED:-0}" = 1 ]; then
    if [ "$RELVER_EXISTED" = 1 ] && [ -n "$BACKUP_REL" ] && [ -f "$BACKUP_REL" ]; then
      cp "$BACKUP_REL" "$ROOT/.relver" 2>/dev/null || true
    elif [ "$RELVER_EXISTED" = 0 ]; then
      rm -f "$ROOT/.relver" 2>/dev/null || true
    fi
    RELVER_MODIFIED=0
  fi
  if [ -n "$BACKUP_REL" ]; then rm -f "$BACKUP_REL" 2>/dev/null || true; BACKUP_REL=""; fi
}

fail_build() {
  echo "FAIL $*" >&2
  restore_relver
  exit 2
}

case "$BUILD" in
  auto|0|1|clean) ;;
  *) fail_build "invalid BUILD=$BUILD (use auto, 0, 1 or clean)" ;;
esac

echo "# x64_perf schema=v1 quick=$QUICK scale=$SCALE repeat=$REPEAT"
if [ "$SCALE" = timing ]; then
  echo "# WARNING timing mode: wall-time measurements are only meaningful on a quiet host; do not interpret values collected on a busy or shared builder as performance results."
else
  echo "# NOTE smoke mode: functional validation only; timing values are not representative."
fi

if [ "$BUILD" = 1 ] || [ "$BUILD" = clean ]; then
  materialize_relver || fail_build "cannot materialize numeric .relver for build"
  if [ "$BUILD" = clean ]; then
    echo "# build: make clean"
    timeout "$BUILD_TIMEOUT" make clean >&2 || fail_build "make clean failed or timed out (${BUILD_TIMEOUT}s)"
  fi
  echo "# build: make -j$JOBS"
  timeout "$BUILD_TIMEOUT" make -j"$JOBS" >&2 || fail_build "make failed or timed out (${BUILD_TIMEOUT}s)"
  restore_relver
elif [ "$BUILD" = auto ]; then
  if [ -x "$LUAJIT_CUR" ]; then
    echo "# build: skipped (existing binary $LUAJIT_CUR; BUILD=auto)"
  elif [ -n "$LUAJIT_CUR_SET" ]; then
    fail_build "LUAJIT_CUR=$LUAJIT_CUR is not executable (BUILD=auto; set BUILD=1 or BUILD=0 with a valid binary)"
  else
    materialize_relver || fail_build "cannot materialize numeric .relver for build"
    echo "# build: make -j$JOBS (default binary missing; BUILD=auto)"
    timeout "$BUILD_TIMEOUT" make -j"$JOBS" >&2 || fail_build "make failed or timed out (${BUILD_TIMEOUT}s)"
    restore_relver
  fi
else
  if [ ! -x "$LUAJIT_CUR" ]; then
    fail_build "LUAJIT_CUR=$LUAJIT_CUR is not executable (BUILD=0)"
  fi
  echo "# build: skipped (BUILD=0)"
fi

if [ ! -x "$LUAJIT_CUR" ]; then
  fail_build "current binary is not executable: $LUAJIT_CUR"
fi

REF_OK=0
if [ -n "$LUAJIT_REF" ]; then
  if [ -x "$LUAJIT_REF" ]; then
    REF_OK=1
  else
    echo "# WARN LUAJIT_REF=$LUAJIT_REF is not executable; ref.* modes will be SKIP"
  fi
else
  echo "# NOTE LUAJIT_REF unset; ref.* modes will be SKIP (official LuaJIT 2.1 baseline not configured)"
fi

echo "# current=$LUAJIT_CUR reference=${LUAJIT_REF:-unset} root=$ROOT"
printf 'workload\tmode\trepeat\trc\twall_sec\tstatus\treason\tn\tchecksum\texpected_checksum\tverify\txi_compiled\txi_rejected\txi_fallbacks\txi_midfallbacks\txi_deopts\txi_executed\txi_insns\txi_reused\tjit_compile_attempts\tjit_compile_rejections\tjit_trace_built\tjit_trace_aborts\tjit_on\tjit_started\tjit_compiled\tjit_aborted\tjit_mcode_retry\tjit_blacklisted\tjit_penalties\tjit_links_loop\tjit_links_total\txi_compile_wall_sec\texec_wall_sec\texec_cpu_sec\tclock_source\tmcode_bytes\ttrace_count\tir_instructions\tmem_kb\txi_api\tjit_stats_api\tvmstats_api\tengine_arch\tengine_version\n'

runs=0
ok_runs=0
skip_runs=0
fail_runs=0

# Build the 40 driver columns (status..engine_version) for crash/missing rows.
crash_fields() {
  local status="$1" reason="$2"
  local f=("$status" "$reason" -1 -1 -1 skip)
  local i
  # 8 XI M2 stats fields
  for i in 1 2 3 4 5 6 7 8; do f+=(-1); done
  # 13 XI JIT + jit.util.stats fields
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13; do f+=(-1); done
  # compile/exec clocks + clock source, vmstats fields, API flags, engine id
  f+=(-1.000000 -1.000000 -1.000000 os_clock -1 -1 -1 -1.0 no no no unknown unknown)
  local IFS=$'\t'
  printf '%s\n' "${f[*]}"
}

run_one() {
  local wl="$1" mode="$2" rpt="$3" bin="$4" flag="$5" drv="$6"
  local tmp errf rc line t0 t1 wall status_field err_txt
  tmp="$(mktemp "$TMP_ROOT/x64perf.out.XXXXXX")" || {
    echo "FAIL cannot create temp file under $TMP_ROOT" >&2
    fail_runs=$((fail_runs + 1)); runs=$((runs + 1))
    return
  }
  errf="$(mktemp "$TMP_ROOT/x64perf.err.XXXXXX")" || {
    rm -f "$tmp"
    echo "FAIL cannot create temp error file under $TMP_ROOT" >&2
    fail_runs=$((fail_runs + 1)); runs=$((runs + 1))
    return
  }
  TMP_FILES+=("$tmp" "$errf")

  t0="$(date +%s%N)"
  if [ -n "$flag" ]; then
    env LUA_PATH= LUA_INIT= timeout "$WORKLOAD_TIMEOUT" "$bin" "$flag" \
      "$ROOT/v3/bench/driver.lua" "v3/bench/$wl.lua" "$drv" "$SCALE" \
      >"$tmp" 2>"$errf"
  else
    env LUA_PATH= LUA_INIT= timeout "$WORKLOAD_TIMEOUT" "$bin" \
      "$ROOT/v3/bench/driver.lua" "v3/bench/$wl.lua" "$drv" "$SCALE" \
      >"$tmp" 2>"$errf"
  fi
  rc=$?
  t1="$(date +%s%N)"
  wall="$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.6f", (b - a) / 1000000000 }')"

  line=""
  if [ -s "$tmp" ]; then
    line="$(head -n 1 "$tmp")"
  fi
  if [ -z "$line" ]; then
    err_txt="no_output"
    if [ -s "$errf" ]; then
      err_txt="$(head -c 160 "$errf" | tr '\t\r\n' '___' | tr ' ' '_')"
      [ -n "$err_txt" ] || err_txt="no_output"
    fi
    line="$(crash_fields "FAIL" "driver_error_${err_txt}_rc${rc}")"
  fi

  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$wl" "$mode" "$rpt" "$rc" "$wall" "$line"
  status_field="${line%%$'\t'*}"
  runs=$((runs + 1))
  case "$status_field" in
    OK)
      if [ "$rc" -eq 0 ]; then ok_runs=$((ok_runs + 1)); else fail_runs=$((fail_runs + 1)); fi
      ;;
    SKIP)
      if [ "$rc" -eq 0 ]; then skip_runs=$((skip_runs + 1)); else fail_runs=$((fail_runs + 1)); fi
      ;;
    *)
      fail_runs=$((fail_runs + 1))
      ;;
  esac
  rm -f "$tmp" "$errf"
}

skip_one() {
  local wl="$1" mode="$2" reason="$3" rpt="${4:-1}"
  local line
  line="$(crash_fields "SKIP" "$reason")"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$wl" "$mode" "$rpt" 0 "-1.000000" "$line"
  runs=$((runs + 1))
  skip_runs=$((skip_runs + 1))
}

current_modes=(
  "cur.jit|$LUAJIT_CUR||base"
  "cur.joff|$LUAJIT_CUR|-joff|base"
  "cur.xi_interp.jit|$LUAJIT_CUR||xi_interp"
  "cur.xi_interp.joff|$LUAJIT_CUR|-joff|xi_interp"
  "cur.xi_jit.jit|$LUAJIT_CUR||xi_jit"
  "cur.xi_jit.joff|$LUAJIT_CUR|-joff|xi_jit"
)
ref_modes=(
  "ref.jit|$LUAJIT_REF||base"
  "ref.joff|$LUAJIT_REF|-joff|base"
  "ref.xi_interp.jit|$LUAJIT_REF||xi_interp"
  "ref.xi_interp.joff|$LUAJIT_REF|-joff|xi_interp"
  "ref.xi_jit.jit|$LUAJIT_REF||xi_jit"
  "ref.xi_jit.joff|$LUAJIT_REF|-joff|xi_jit"
)

for wl in $WORKLOADS; do
  if [ ! -f "$ROOT/v3/bench/$wl.lua" ]; then
    for rpt in $(seq 1 "$REPEAT"); do
      skip_one "$wl" "missing_workload" "missing_workload_file" "$rpt"
    done
    continue
  fi

  for spec in "${current_modes[@]}"; do
    IFS='|' read -r mode bin flag drv <<< "$spec"
    for rpt in $(seq 1 "$REPEAT"); do
      run_one "$wl" "$mode" "$rpt" "$bin" "$flag" "$drv"
    done
  done

  if [ "$REF_OK" = 1 ]; then
    for spec in "${ref_modes[@]}"; do
      IFS='|' read -r mode bin flag drv <<< "$spec"
      for rpt in $(seq 1 "$REPEAT"); do
        run_one "$wl" "$mode" "$rpt" "$bin" "$flag" "$drv"
      done
    done
  else
    reason="LUAJIT_REF_unset_or_not_executable"
    for spec in "${ref_modes[@]}"; do
      IFS='|' read -r mode _ _ _ <<< "$spec"
      for rpt in $(seq 1 "$REPEAT"); do
        skip_one "$wl" "$mode" "$reason" "$rpt"
      done
    done
  fi
done

echo "# SUMMARY runs=$runs ok=$ok_runs skip=$skip_runs fail=$fail_runs scale=$SCALE repeat=$REPEAT"
if [ "$fail_runs" -eq 0 ]; then
  echo "# RESULT=PASS"
  exit 0
else
  echo "# RESULT=FAIL"
  exit 1
fi
