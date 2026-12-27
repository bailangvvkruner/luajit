# X64 benchmark / fallback / deopt harness baseline

This document describes the reproducible x64 benchmark/fallback/deopt harness
used by the LuaJIT 3.0 x64-first track (W1). It covers the repo-owned workloads
under `v3/bench/`, the driver and shell runner, the stable metrics schema,
quiet-host timing discipline, and the remote x64 Docker validation workflow.

## Non-claims and current scope

- This harness measures the current experimental integration tree against
  itself and, optionally, an official LuaJIT 2.1 reference binary. It is **not**
  a performance claim for XI-SSA or LuaJIT 3.0 and does not demonstrate a
  unified IR engine.
- XI-SSA remains an opt-in sidecar slice with closed eligibility shapes. Any
  workload rejected by `xi.compile` or `xi.jit.compile` is reported as
  `status=SKIP` with the truthful rejection reason; a skipped XI row means the
  XI path did not run that workload, not that it succeeded.
- Timing rows collected on a busy/shared builder are not performance results.
  Use `QUICK=1` for functional validation; run the repeat/timing mode only on a
  quiet host.
- No dedicated-hardware performance claim is made. Functional smoke evidence
  lives outside the repository in `/workspace/luajit3/coord/x64/bench_smoke.log`;
  the first low-load shared-builder timing run is recorded under
  `v3/bench/results/` and summarized below with explicit host/load caveats.

## Files

- `v3/bench/numeric_loop.lua` — pure numeric while-loop with loop-carried
  PHIs and arithmetic (`+`, `-`, `*`, `%`). Intended to be statically eligible
  for the XI-SSA M2 interpreter and the closed M4 numeric-loop XI JIT path.
- `v3/bench/table_read_loop.lua` — read-only raw numeric table loads
  (`TGETV` keyed by loop PHI, outside-loop table base) in a numeric loop.
  Intended for M2 and the M4 read-only table-load XI JIT path.
- `v3/bench/fallback_coercion.lua` — read-only table loads returning numeric
  strings consumed by arithmetic. The M2 XI interpreter must fall back safely
  on the non-number loaded values (`fallbacks`/`midfallbacks`/`deopts`), and
  the M4 XI JIT trace builder must abort cleanly (`trace_aborts`) while the
  original bytecode preserves exact Lua coercion semantics.
- `v3/bench/mixed_workload.lua` — general Lua loop with local table
  allocation and writes, a Lua helper call, and string concatenation. This
  deliberately lies outside the closed XI subset: XI modes should report an
  honest compile rejection/SKIP while default JIT and `-joff` run with trace
  and fallback telemetry.
- `v3/bench/driver.lua` — single-invocation Lua driver: loads a workload,
  optionally resets and queries `xi.stats`/`xi.jit.stats`/`jit.util.stats`/
  `jit.util.vmstats`, runs `base`, `xi_interp` (`xi.compile`), or `xi_jit`
  (`xi.jit.compile`), verifies the deterministic checksum, and prints one
  fixed-schema TSV row. Driver setup/oracle loops are `jit.off` to avoid
  contaminating workload trace counters.
- `v3/scripts/x64_perf.sh` — shell runner: optional current-tree build,
  current/reference binary configuration, mode matrix, repeats, external wall
  timing, and aggregate summary.

Every workload is self-contained and can also be run directly:
`luajit v3/bench/<name>.lua [n]`, printing `PASS <name> n=... checksum=...`
and exiting nonzero on mismatch.

## Commands

```sh
# Functional smoke (small n, REPEAT=1, no representative timing):
BUILD=1 QUICK=1 V3_JOBS=2 bash v3/scripts/x64_perf.sh

# Reuse already built binaries without make:
BUILD=0 LUAJIT_CUR=./src/luajit QUICK=1 bash v3/scripts/x64_perf.sh

# Repeat/timing mode (warns timing is only meaningful on a quiet host):
BUILD=0 LUAJIT_CUR=./src/luajit QUICK=0 REPEAT=3 \
  bash v3/scripts/x64_perf.sh

# Optional official LuaJIT 2.1 baseline:
BUILD=0 LUAJIT_CUR=./src/luajit LUAJIT_REF=/path/to/official-luajit \
  QUICK=1 bash v3/scripts/x64_perf.sh
```

Build behavior:

- `BUILD=auto` (default) reuses `LUAJIT_CUR` when executable; if the default
  `$ROOT/src/luajit` is missing it runs an incremental `make -j$V3_JOBS`.
- `BUILD=1` runs `make -j$V3_JOBS`; `BUILD=clean` runs `make clean` first.
- `BUILD=0` requires an existing executable at `LUAJIT_CUR`.
- When building a synced tree without `.git` and with a nonnumeric `.relver`,
  the script temporarily materializes a numeric `.relver` (from `LJ3_RELVER`,
  `SOURCE_DATE_EPOCH`, or current epoch) and restores the original on exit, so
  the numeric version is reproducible without leaving a tracked edit behind.
- `WORKLOAD_TIMEOUT` bounds each driver invocation (`timeout`, default 120s);
  `BUILD_TIMEOUT` bounds each make invocation (default 600s).

## Metrics schema

Output starts with `# key=value` metadata comments (including a quiet-host
warning in timing mode) followed by a fixed 45-column TSV header and one row
per workload/mode/repeat. Missing optional APIs are reported as `-1` (never
fabricated as zero); `status=SKIP` is honest unsupported/rejected mode,
`status=FAIL` is a verification/runtime failure. Fields:

| Column | Meaning |
|---|---|
| `workload`, `mode`, `repeat`, `rc` | workload name, mode (`cur.jit`, `cur.joff`, `cur.xi_interp.{jit,joff}`, `cur.xi_jit.{jit,joff}`, `ref.*`), repeat index, process exit code |
| `wall_sec` | outer shell wall time for the driver process (includes startup/setup/compile/execution) |
| `status`, `reason`, `n`, `checksum`, `expected_checksum`, `verify` | `OK`/`SKIP`/`FAIL`, sanitized reason, selected workload `n`, actual/expected deterministic checksum, `ok`/`fail`/`skip` |
| `xi_compiled`, `xi_rejected`, `xi_fallbacks`, `xi_midfallbacks`, `xi_deopts`, `xi_executed`, `xi_insns`, `xi_reused` | `xi.stats()` M2 sidecar counters (`-1` when `jit.xi` is unavailable) |
| `jit_compile_attempts`, `jit_compile_rejections`, `jit_trace_built`, `jit_trace_aborts` | `xi.jit.stats()` M4 XI-JIT counters (`-1` when unavailable) |
| `jit_on`, `jit_started`, `jit_compiled`, `jit_aborted`, `jit_mcode_retry`, `jit_blacklisted`, `jit_penalties`, `jit_links_loop`, `jit_links_total` | `jit.status()` and `jit.util.stats()` trace/fallback telemetry (`-1` when absent) |
| `xi_compile_wall_sec`, `exec_wall_sec`, `exec_cpu_sec`, `clock_source` | compile wall around `xi.compile`/`xi.jit.compile`, execution wall/cpu around the workload call, and clock source (`monotonic_ffi` or `os_clock`) |
| `mcode_bytes`, `trace_count`, `ir_instructions`, `mem_kb` | optional `jit.util.vmstats({objects=false})` JIT totals and `collectgarbage("count")` (available where the API exists) |
| `xi_api`, `jit_stats_api`, `vmstats_api`, `engine_arch`, `engine_version` | API availability flags and engine identity |

The driver uses `clock_gettime(CLOCK_MONOTONIC)` through FFI when available;
otherwise `exec_wall_sec` falls back to `os.clock` (`clock_source=os_clock`,
CPU time, not wall time). `wall_sec` is always measured by the shell around
the process.

## Workload sizes and verification

Each workload defines `smoke_n` (used by `QUICK=1`) and `bench_n` (used by
timing mode) and a closed-form or small oracle `expected(n)` verified in the
driver and standalone. Current constants:

| workload | smoke_n | bench_n | expected checksum |
|---|---:|---:|---|
| `numeric_loop` | 1000 | 5000000 | `(3*sum(i) - sum(i%7)) % 1000000007` |
| `table_read_loop` | 1000 | 1000000 | `(n*(n+1)) % 1000000007` (table value `2*i`) |
| `fallback_coercion` | 1000 | 500000 | `(n*(n+1)/2) % 1000000007` (numeric-string values) |
| `mixed_workload` | 200 | 100000 | periodic helper + digit-length oracle modulo `1000000007` |

Mode matrix per workload: current default JIT, current `-joff`, current XI
interpreter with JIT on/off, current XI JIT with JIT on/off, and the same
reference default/`-joff`/XI combinations when `LUAJIT_REF` is configured.
Official LuaJIT 2.1 has no `jit.xi`, so reference XI rows are expected to be
`SKIP` with `jit_xi_unavailable` rather than fabricated.

## Environment requirements and remote workflow

- Target is x64 Linux with Bash, GNU make, a C compiler, coreutils `timeout`,
  GNU `date` (`%N`), and `awk`. Benchmark execution should be serial.
- For this track, builds and runs are performed only on the remote x64 Docker
  builder via `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py`
  (no local compilations and no CNB). Sync the worktree to a unique remote
  workspace name, for example `luajit3_x64_bench`.
- Wrap every remote command with the shared lock
  `flock /workspace/luajit3/run.lock`, and put `timeout` **inside** the remote
  command as well as around the local wrapper; clean up any container or
  process started for validation.
- Functional smoke validation uses `QUICK=1`; do not run timing benchmarks on
  the shared builder. The harness itself does not acquire a lock, so external
  serialization is required.

## Current limitations and next steps

- Four small self-contained workloads only; no external arena/suite programs
  or I/O/file-system workloads are included.
- XI coverage is limited to the current M2/M4 closed shapes; the harness
  intentionally reports rejects/skips instead of widening semantics.
- Trace/fallback/deopt telemetry comes from the existing process-local APIs;
  counters reset per driver process, and compile-time/mcode/memory fields are
  limited to what existing APIs expose (`jit.util.stats`, `jit.util.vmstats`,
  `collectgarbage`). Reference LuaJIT 2.1 lacks the v3 stats/vmstats
  extensions, so those columns are `-1` for reference rows.
- Timing mode is for a quiet host only; compare medians/minima across repeats
  and record host conditions. An initial low-load shared-builder run is
  recorded below; it is indicative and is not a dedicated quiet-host benchmark.
- Recommended next measurement: after a semantic slice lands, repeat
  `BUILD=0 LUAJIT_CUR=... LUAJIT_REF=... QUICK=0 REPEAT=5` on an idle x64 host
  under the shared lock, archive the raw TSV, and compare fallbacks/deopts/
  trace aborts alongside wall time.

## Initial recorded low-load baseline (lead follow-up, 2026-12-27)

This is the first recorded timing/fallback baseline on the x64-first track. It
validates both the current tree and the official LuaJIT 2.1 reference branch
of the harness; it is **not** a complete C1 exit and makes no dedicated-hardware
performance claim.

- **Tree/binaries**: current tree `v3-integ` `39fec331` (W0+W1 merged) built
  from the synced tree for this run: `LuaJIT 2.1.1798370775`, binary SHA-256
  `346bd65565f6852a9d4c905af138f3844f131b1e79c0065d966d8f24c9423728`;
  reference official LuaJIT 2.1 base tree (`v3-base` `b82d612`) built in a
  separate workspace: `LuaJIT 2.1.1798371000`, binary SHA-256
  `b617ccf8757926a4824c34803bff9f1be690da7509d32c1de29d4a355d407560`.
- **Host conditions**: remote `owbuild-builder:bookworm` Docker host (16 CPUs),
  no concurrent container observed; load average recorded as `1.26 2.31 4.68`
  before and `1.40 2.32 4.67` after (residual shared-host load; not a dedicated
  benchmark host). All commands were serialized with the shared `flock` and
  had internal `timeout`; no local compilation.
- **Command**:
  ```sh
  BUILD=0 LUAJIT_CUR=./src/luajit LUAJIT_REF=/ref/src/luajit     QUICK=0 REPEAT=3 V3_JOBS=2 WORKLOAD_TIMEOUT=120     bash v3/scripts/x64_perf.sh > x64_quiet_baseline.tsv
  ```
- **Raw artifacts** (committed):
  `v3/bench/results/x64_quiet_baseline.tsv`,
  `v3/bench/results/x64_quiet_meta.txt`,
  `v3/bench/results/x64_quiet_summary.txt`.
- **Run result**: `runs=144 ok=84 skip=60 fail=0 scale=timing repeat=3`,
  `RESULT=PASS`; checksum verification succeeded for every OK row. All current
  default/`-joff` rows (24) and all reference `ref.jit`/`ref.joff` rows (24)
  were OK; reference `ref.xi_*` rows (48) were honest `SKIP
  jit_xi_unavailable`; current XI modes ran the three eligible workloads
  (36 OK) and reported `SKIP xi_rejected_unsupported_bytecode_opcode` /
  `xi_jit_rejected_unsupported_bytecode_opcode` for `mixed_workload` (12 SKIP).
- **Indicative min `exec_wall_sec` across 3 repeats** (shared host, not a
  performance claim; see raw TSV for all rows):

  | workload | ref.jit | cur.jit | cur/ref | ref.joff | cur.joff | xi_interp | xi_jit (JIT) |
  |---|---:|---:|---:|---:|---:|---:|---:|
  | `numeric_loop` | 0.01629 | 0.01629 | 1.00x | 0.03979 | 0.03979 | 0.17968 (~11.0x cur.jit) | 0.02263 (~1.39x cur.jit) |
  | `table_read_loop` | 0.00113 | 0.00113 | 1.00x | 0.00635 | 0.00646 | 0.02665 (~23.6x cur.jit) | 0.00116 (~1.02x cur.jit) |
  | `fallback_coercion` | 0.00492 | 0.00495 | 1.01x | 0.00858 | 0.00897 | 0.00868 (~1.75x cur.jit) | 0.00870 (~1.76x cur.jit) |
  | `mixed_workload` | 0.00935 | 0.00976 | 1.04x | 0.01362 | 0.01253 | SKIP (rejected) | SKIP (rejected) |

- **Telemetry observations**:
  - `numeric_loop`: `xi_interp` executed `75000015` XI insns with
    `fallbacks=0`; `xi_jit.jit` built 1 trace (`trace_built=1`) and executed at
    ~1.39x current JIT wall time; `xi_jit.joff` matched `-joff` timing (~0.0398s).
  - `table_read_loop`: `xi_jit.jit` built 1 trace and was near-parity
    (~1.02x current JIT).
  - `fallback_coercion`: `xi_interp` recorded `compiled=1, fallbacks=1,
    midfallbacks=1, deopts=1, executed=0` and exact checksum; `xi_jit.jit`
    recorded `compile_attempts=1, trace_built=0` with trace-abort/penalty
    counters and exact checksum under original bytecode; with `-joff` trace
    aborts/penalties are 0.
  - `mixed_workload`: XI rejected (`unsupported_bytecode_opcode`), confirming
    table writes/allocations/Lua call/string concat are outside the current
    M2/M4 sidecar subset; default JIT and `-joff` stayed within ~4% of the
    official baseline in this small run.
- **Interpretation limits**: small self-contained workloads, 3 repeats, shared
  host residual load, and closed M2/M4 shapes only. The ratio between XI
  interpreter slowdown (~11x/24x) and XI JIT current overhead/latency is the
  first quantitative evidence for the C1 fallback/performance workstream, not
  proof of net benefit; larger real workloads and quieter/isolated host runs
  are still required before any C2-C5 promotion.
