# X64 benchmark / fallback / deopt harness baseline

This document describes the reproducible x64 benchmark/fallback/deopt harness
used by the LuaJIT 3.0 x64-first track (W1). It covers the repo-owned workloads
under `v3/bench/`, the driver and shell runner, the stable metrics schema,
quiet-host timing discipline, and the remote x64 Docker validation workflow.

**Current status snapshot (post-M9/G2e, integration code head `a2b7c0db`, M9 merge `a2b7c0db` of frozen candidate `bddb91d5` + W3 PASS `d1ffb97d`; prior M8 merge `17008d55`, W3 cleanup-correction merge `2b186c5e`, G2d merge `9c0b8763`, G4 docs-cleanup merge `74d3e9a4`):** M9 verified candidate `bddb91d5` (W3 PASS `d1ffb97d`, `STATUS=PASS`, frozen tree `e605ab9b`) closes only the bounded #4 `table_alloc_loop` TNEW fixed-array loop JIT shape; W1 G2e (artifact commit `b0252858`, self-run bench/docs-only follow-up, W3 implementation verification not applicable) records clean candidate/ref builds (`LuaJIT 2.1.1798374001` SHA-256 `c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79` / reference `2.1.1795877850` SHA-256 `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`), `QUICK` `108/64/44/0`, timing `324/192/132/0`, `table_alloc_loop` checksums `1501500`/`299580`, M2 zero fallback/deopt `executed=1` `xi_insns=19016`/`3800016`, XI JIT single loop-linked trace `ir=32`/`nk=12`/`mcode=410`/`nexit=10`/`nsnap=10` with PC5 patch `BC_LOOP(85)->BC_JLOOP(87)` and `-joff` accepted no trace, exact M8/M7/M6/numeric/table-read/branch-PHI regressions, and honest rejects for #5/mixed; artifacts `v3/bench/results/x64_m9_*`, logs `coord/x64/bench_logs/m9_*`; low-load shared-host timing is **indicative only, no speedup/C4/default-promotion/full-LuaJIT-3.0/unified-IR claim**. M9 closes only bounded #4; general #2 helper-call/whole-call fallback-deopt, #5 string `CAT`/`LEN`, and #4-wide per-iteration allocation/GC escape remain open. M8 history remains candidate `b9129a08` (W3 PASS `5414d086`) for isolated pure-helper `call_helper_loop`; M8 historical tree counts are 66 scripts / xi 20 / quick 64 / default 132 / ASan 67x2=134, while current integration tree counts are 68 scripts / xi 22 / quick 66 / default 136 / ASan 69x2=138. Earlier C1/M5/M6/M7/M8 sections are chronological/historical snapshots; latest accepted evidence is in the M9/G2e sections at the bottom.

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
  lives outside the repository under `/workspace/luajit3/coord/x64/bench_logs/`
  (`bench_smoke.log` for the initial W1 smoke, `c1_*.log` for the W1b C1
  runs, `m6_*.log` for the post-M6 G2b follow-up, `m7_*.log` for the
  post-M7 G2c follow-up, `m8_*.log` for the post-M8 G2d follow-up, and
  `m9_*.log` for the post-M9 G2e follow-up); the low-load
  shared-builder timing runs and their raw TSV/meta/
  summary/digest files are recorded under `v3/bench/results/` and summarized
  below with explicit host/load caveats.

## Files

- `v3/bench/numeric_loop.lua` — pure numeric while-loop with loop-carried
  PHIs and arithmetic (`+`, `-`, `*`, `%`). Intended to be statically eligible
  for the XI-SSA M2 interpreter and the closed M4 numeric-loop XI JIT path.
- `v3/bench/table_read_loop.lua` — read-only raw numeric table loads
  (`TGETV` keyed by loop PHI, outside-loop table base) in a numeric loop.
  Intended for M2 and the M4 read-only table-load XI JIT path.
- `v3/bench/fallback_coercion.lua` — read-only table loads returning numeric
  strings consumed by arithmetic. Historically the M2 XI interpreter fell
  back/deopted on non-number loaded values (`fallbacks`/`midfallbacks`/
  `deopts`) and the M4/M5/M6 XI JIT trace builder aborted cleanly
  (`trace_aborts`); M7 accepts bounded numeric-string coercion in the closed
  loop JIT with exact Lua semantics while default bytecode preserves the
  oracle.
- `v3/bench/mixed_workload.lua` — general Lua loop with local table
  allocation and writes, a Lua helper call, and string concatenation. This
  deliberately lies outside the closed XI subset: XI modes should report an
  honest compile rejection/SKIP while default JIT and `-joff` run with trace
  and fallback telemetry.
- `v3/bench/branch_phi_loop.lua` — numeric loop with an acyclic branch diamond
  and a merged scalar PHI (loop-invariant `mode > 0` arm selection so the M5
  XI JIT path builds a stable root trace). Intended M5 XI JIT eligibility
  coverage workload.
- `v3/bench/table_store_loop.lua` — local table stores inside a numeric loop
  with immediate read-back; isolates the store blocker from per-iteration
  allocation, calls, and strings. M2 supports local table stores; M5 XI JIT
  rejected the shape; M6 effect-safe raw table-store loop JIT accepts it.
- `v3/bench/table_alloc_loop.lua` — per-iteration local table allocation,
  writes, and read-back; separates allocation from store-to-existing-table.
  M2 supports it; closed M5/M6/M7/M8 XI JIT reject this loop shape, while
  M9 accepts the bounded TNEW fixed-array loop shape (bounded #4; see
  M9/G2e below) and general allocation/GC escape remains open.
- `v3/bench/call_helper_loop.lua` — numeric loop calling a local Lua helper
  through an upvalue; isolates the helper-call blocker. M2 historically
  fell back/deopted and M5/M6/M7 XI JIT rejected calls inside the loop; M8
  accepts the bounded effect-free pure-helper slice (see M8/G2d below),
  while general/effectful call shapes remain outside the closed subset.
- `v3/bench/string_ops_loop.lua` — bounded string concatenation + length loop
  (`CAT` + `LEN`, no `string.format`/global/CALL confound); deterministic
  checksum depends on every generated length.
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
| `jit_compile_attempts`, `jit_compile_rejections`, `jit_trace_built`, `jit_trace_aborts` | `xi.jit.stats()` M4/M5/M6/M7 XI-JIT counters (`-1` when unavailable) |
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
| `branch_phi_loop` | 1000 | 1000000 | `3*sum(i) + n` mod `1000000007` (`mode=1` diamond arm) |
| `table_store_loop` | 1000 | 200000 | periodic `(i*7) mod 101` sum modulo `1000000007` |
| `table_alloc_loop` | 1000 | 200000 | `3*n*(n+1)/2` modulo `1000000007` |
| `call_helper_loop` | 1000 | 500000 | periodic `helper((i*13) mod 101)` sum modulo `1000000007` |
| `string_ops_loop` | 1000 | 100000 | `2*n + decimal_digits(1..n)` modulo `1000000007` |

Mode matrix per workload: current default JIT, current `-joff`, current XI
interpreter with JIT on/off, current XI JIT with JIT on/off, and the same
reference default/`-joff`/XI combinations when `LUAJIT_REF` is configured.
Official LuaJIT 2.1 has no `jit.xi`, so reference XI rows are expected to be
`SKIP` with `jit_xi_unavailable` rather than fabricated. `xi.compile` rows
report M2 sidecar acceptance/fallback/deopt; `xi_jit` rows report the current
M5-branch/PHI, M6 effect-safe table-store, and M7 numeric-string coercion
bridge's static eligibility acceptance/rejection and trace build/abort
counters.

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

- Nine small self-contained workloads only; no external arena/suite programs
  or I/O/file-system workloads are included.
- XI coverage is limited to the current M2/M4/M5/M6/M7/M8/M9 closed shapes
  (including the bounded #4 TNEW fixed-array loop); the harness intentionally
  reports rejects/skips instead of widening semantics.
- `string_ops_loop` uses `CAT` + `LEN` only (no `string.format`/global/CALL)
  so it isolates string-op rejection rather than the call/global blocker;
  `branch_phi_loop` uses a loop-invariant diamond selector so the root trace
  builds without alternation guard exits (dynamic branch transitions remain
  covered by M5 tests, not this microbenchmark).
- Trace/fallback/deopt telemetry comes from the existing process-local APIs;
  counters reset per driver process, and compile-time/mcode/memory fields are
  limited to what existing APIs expose (`jit.util.stats`, `jit.util.vmstats`,
  `collectgarbage`). Reference LuaJIT 2.1 lacks the v3 stats/vmstats
  extensions, so those columns are `-1` for reference rows.
- Timing mode is for a quiet host only; compare medians/minima across repeats
  and record host conditions. An initial low-load shared-builder run is
  recorded below; it is indicative and is not a dedicated quiet-host benchmark.
- The lead baseline raw copies moved to `/workspace/luajit3/coord/x64/bench_logs/`
  (`baseline.tsv`, `meta.txt`, `summary.txt`, `bench_lead_ref_smoke.log`,
  `bench_quiet_baseline*.log`); the committed baseline raw remains under
  `v3/bench/results/`. The W1b C1 evidence is in `v3/bench/results/x64_c1_*`
  and logs are in `/workspace/luajit3/coord/x64/bench_logs/c1_*`.
- Post-M6 timing follow-up (`x64_m6_*`), post-M7 follow-up (`x64_m7_*`),
  post-M8 G2d follow-up (`x64_m8_*`), and post-M9 G2e follow-up (`x64_m9_*`)
  are recorded below; repeat them on a quieter/dedicated x64 host before any
  C4 promotion, using `QUICK=0 REPEAT=3` (or more) and comparing against the
  earlier raw TSVs including compile rejections, fallback/midfallback/deopt,
  trace build/abort, and checksums.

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
  `v3/bench/results/x64_quiet_summary.txt`; lead copies/logs live in
  `/workspace/luajit3/coord/x64/bench_logs/` (`baseline.tsv`, `meta.txt`,
  `summary.txt`, `bench_lead_ref_smoke.log`, `bench_quiet_baseline*.log`).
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

## W1b C1 evidence extension (2026-12-27)

This section records the W1b C1 evidence run that extended the workload suite
from 4 to 9 workloads and measured the current tree against an isolated build
of the official LuaJIT 2.1 base tree. It is evidence for blocker ranking, not
a complete C1 exit or a dedicated-hardware performance claim.

### Identities, host conditions, and commands

- **Candidate tree**: worktree `/workspace/luajit3/wt_x64_bench_c1`, branch
  `v3/x64-bench-c1`, base `09d0dbee`. Clean remote x64 build with
  `LJ3_RELVER=1798379408` (base commit epoch materialized for the synced tree):
  `LuaJIT 2.1.1798379408`, binary SHA-256
  `4f7f503432fd4e6bc48a62fddda70ac3b3d4b8b75e4b099a8187cbf98b0d8274`.
- **Reference tree**: `/workspace/luajit3/base` commit `b82d612f`, built
  isolated in remote workspace `luajit3_x64_bench_c1_ref` with
  `LJ3_RELVER=1795877850` (base commit epoch): `LuaJIT 2.1.1795877850`,
  binary SHA-256
  `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`.
  The lead's pre-existing `/ref` was not reused; the isolated reference
  workspace was mounted read-only at `/ref` for the candidate runs.
- **Remote workflow**: all remote commands went through
  `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py` on the
  unique workspace `luajit3_x64_bench_c1` / `luajit3_x64_bench_c1_ref`, wrapped
  with shared `flock /workspace/luajit3/run.lock` and internal `timeout`.
  No CNB was used and no local compilation was performed.
- **Host conditions**: shared remote `owbuild-builder:bookworm` x64 Docker host
  (16 CPUs). Precheck observed no running containers and load average
  `0.66 0.73 2.08 1/312 3269`; timing ran with load before
  `0.56 0.70 2.06 1/336 9` and after `0.62 0.71 2.05 1/335 3692`. Timing is
  **low-load shared-host indicative**, not a dedicated-hardware benchmark.
- **Raw artifacts**:
  - Repo: `v3/bench/results/x64_c1_quick.tsv`,
    `v3/bench/results/x64_c1_quick_summary.txt`,
    `v3/bench/results/x64_c1_timing.tsv`,
    `v3/bench/results/x64_c1_timing_summary.txt`,
    `v3/bench/results/x64_c1_meta.txt`,
    `v3/bench/results/x64_c1_digests.txt`.
  - Logs: `/workspace/luajit3/coord/x64/bench_logs/c1_quick_clean.log`,
    `c1_quick_clean_meta.log`, `c1_timing.log`, `c1_timing_meta.log`,
    `c1_host_precheck.log`, `c1_ref_sync.log`, `c1_ref_build.log`,
    `c1_sync.log`, and `c1_quick.log`.
- **Functional smoke** (`BUILD=clean QUICK=1 ... bash v3/scripts/x64_perf.sh`):
  `runs=108 ok=58 skip=50 fail=0 scale=smoke repeat=1`, `RESULT=PASS`. All
  9 standalone runs printed `PASS` at smoke size (`numeric_loop 1498497`,
  `table_read_loop 1001000`, `fallback_coercion 500500`, `mixed_workload 10072`,
  `branch_phi_loop 1502500`, `table_store_loop 49906`,
  `table_alloc_loop 1501500`, `call_helper_loop 46686`,
  `string_ops_loop 4893`). All `ref.jit`/`ref.joff` rows verified; all
  `ref.xi_*` rows were honest `SKIP jit_xi_unavailable`.
- **Timing mode** (`BUILD=0 QUICK=0 REPEAT=3 ... bash v3/scripts/x64_perf.sh`):
  `runs=324 ok=174 skip=150 fail=0 scale=timing repeat=3`, `RESULT=PASS`.
  Every `OK` row verified its deterministic checksum (`verify=ok`); no `FAIL`
  rows. Reference XI rows (108) were `SKIP jit_xi_unavailable`; current XI
  rejects were 24 rows for `unsupported_bytecode_opcode` (`string_ops_loop`
  and `mixed_workload`, interp and XI JIT, JIT/joff) and 18 rows for
  `XI IR is not eligible for M5 branch/PHI loop JIT` (`table_store_loop`,
  `table_alloc_loop`, and `call_helper_loop`, XI JIT JIT/joff) — see
  per-workload telemetry below for exact counts.

### Indicative min `exec_wall_sec` across 3 repeats

All values are `min(exec_wall_sec)` in seconds from `x64_c1_timing.tsv`
(shared low-load host, indicative only). `xi_interp` and `xi_jit` columns are
`cur.xi_interp.jit` and `cur.xi_jit.jit`; `SKIP` means compile rejection or
unavailable reference API. Outer `wall_sec` includes process startup and
`make_args` setup; for `table_read_loop`/`fallback_coercion` the setup builds
large tables/string tables, so outer wall is much larger than execution time
(see raw TSV and `TIMING_MIN_EXEC_CPU_SEC` in summary).

| workload | ref.jit | cur.jit | cur/ref | ref.joff | cur.joff | xi_interp | xi_jit |
|---|---:|---:|---:|---:|---:|---:|---:|
| `numeric_loop` | 0.016343 | 0.016295 | 1.00x | 0.039832 | 0.039903 | 0.181611 (~11.1x) | 0.022620 (~1.39x) |
| `table_read_loop` | 0.001143 | 0.001569 | 1.37x* | 0.006471 | 0.006879 | 0.026681 | 0.001154 |
| `fallback_coercion` | 0.005014 | 0.004648 | 0.93x | 0.008926 | 0.008578 | 0.008659 (~1.86x) | 0.008600 (~1.85x) |
| `mixed_workload` | 0.012940 | 0.009964 | 0.77x | 0.014460 | 0.016009 | SKIP | SKIP |
| `branch_phi_loop` | 0.000785 | 0.001354 | 1.73x | 0.011025 | 0.010322 | 0.053975 (~39.9x) | 0.000740 (~0.55x) |
| `table_store_loop` | 0.001855 | 0.001875 | 1.01x | 0.005603 | 0.004963 | 0.009675 (~5.2x) | SKIP |
| `table_alloc_loop` | 0.000461 | 0.000465 | 1.01x | 0.010828 | 0.010664 | 0.014216 (~30.6x) | SKIP |
| `call_helper_loop` | 0.002098 | 0.001179 | 0.56x | 0.012662 | 0.009435 | 0.001198 (med 0.002207) | SKIP |
| `string_ops_loop` | 0.010374 | 0.011782 | 1.14x | 0.010199 | 0.010723 | SKIP | SKIP |

`*` For `table_read_loop` `cur.jit`, min `exec_wall_sec` was `0.001569` while
min `exec_cpu_sec` was `0.001122` (reference `exec_cpu_sec` `0.001142`):
this is shared-host scheduling/timer noise, so do not interpret the wall ratio
as a performance claim. Only indicative data is recorded here; ratios are not
C4 promotion evidence.

### Per-workload XI fallback/abort behavior (timing, repeat 1 representative)

Every row below had an exact checksum (`verify=ok`); `xi_interp` is
`cur.xi_interp.jit`, and `xi_jit` is `cur.xi_jit.jit` unless noted. The `-joff`
variants verified the same checksum; `xi_jit.joff` has `trace_built=0` and
`trace_aborts=0` (when accepted) and `ref.xi_*` is always `SKIP
jit_xi_unavailable`.

| workload | M2 `xi_interp` (`compiled/rejected/fallbacks/mid/deopts/executed/insns`) | M5 `xi_jit` acceptance / trace (`attempts/rejections/trace_built/trace_aborts`) | blocker observed |
|---|---|---|---|
| `numeric_loop` | `1/0/0/0/0/1/75000015` | accept `1/0/1/0` (JIT), `1/0/0/0` (joff) | baseline eligible |
| `table_read_loop` | `1/0/0/0/0/1/10000015` | accept `1/0/1/0` (JIT), `1/0/0/0` (joff) | baseline eligible |
| `fallback_coercion` | `1/0/1/1/1/0/14` | accept `1/0/0/11` (JIT), `1/0/0/0` (joff); JIT blacklisted=1 penalties=11 | M2 whole-call fallback/deopt; XI JIT clean trace aborts |
| `mixed_workload` | `0/1/0/0/0/0/0` (`xi_rejected_unsupported_bytecode_opcode`) | reject `1/1/0/0` (`xi_jit_rejected_unsupported_bytecode_opcode`) | store + call + concat; lowerer reject |
| `branch_phi_loop` | `1/0/0/0/0/1/21000016` | accept `1/0/1/0` (JIT), `1/0/0/0` (joff) | **M5 coverage measured**, no blocker |
| `table_store_loop` | `1/0/0/0/0/1/3200016` | reject `1/1/0/0` (`XI IR is not eligible for M5 branch/PHI loop JIT`) | table store blocker |
| `table_alloc_loop` | `1/0/0/0/0/1/3800016` | reject `1/1/0/0` (same M5 ineligible reason) | per-iteration allocation blocker |
| `call_helper_loop` | `1/0/1/1/1/0/18` | reject `1/1/0/0` (same M5 ineligible reason) | helper call blocker + whole-call fallback |
| `string_ops_loop` | `0/1/0/0/0/0/0` (`xi_rejected_unsupported_bytecode_opcode`) | reject `1/1/0/0` (`xi_jit_rejected_unsupported_bytecode_opcode`) | `CAT`/`LEN` lowerer reject |

Smoke counts are smaller (`fallback_coercion` `trace_aborts=5` at `n=1000`)
because the abort/penalty cycle count grows with the warm run at timing `n`;
the `-joff` variants report 0 trace aborts in both cases.

### M5 branch/PHI coverage assessment

M5 branch/PHI trace visibility is now measured: `branch_phi_loop` is accepted
by `xi.jit.compile` (`compile_attempts=1`, `compile_rejections=0`) and builds
a root loop trace in JIT mode (`trace_built=1`, `trace_aborts=0`,
`jit_compiled=1`; `trace_built=0` under `-joff`) with exact checksum. Its
`cur.xi_jit.jit` min execution time (`0.000740s`) is below `cur.jit`
(`0.001354s`) and near `ref.jit` (`0.000785s`) in this low-load run; that is
coverage evidence, not a performance claim.

M5 does **not** reduce the pre-existing measured blockers on this suite:
`table_store_loop`, `table_alloc_loop`, and `call_helper_loop` are still
rejected by `xi.jit.compile` (`compile_rejections=1`), `string_ops_loop` and
`mixed_workload` still fail the lowerer with `unsupported_bytecode_opcode` in
both M2 and XI JIT, and `fallback_coercion` still records M2
fallback/midfallback/deopt=1 and XI JIT `trace_built=0`/`trace_aborts=11`.
Thus M5 is a closed branch/PHI coverage prerequisite, not fallback/abort
reduction evidence; the freeze rule still applies to any further
template-only expansion.

### C1 blocker ranking and G2 recommendation

1. **Table stores / effect-safe writes (`table_store_loop`, also a component of
   `mixed_workload`)** — highest structural coverage impact. M5 `xi_jit` is
   rejected in both JIT and `-joff` (`compile_attempts=1`,
   `compile_rejections=1`, `trace_built=0`); M2 accepts and executes it with
   zero fallbacks (`3,200,016` XI insns) but its min exec time is `0.009675s`
   vs `0.001875s` cur.jit (~5.2x; median `0.014219s`, shared-host jitter)
   while default cur/ref is ~`1.01x`. `mixed_workload` also contains a table
   store and remains rejected. The write contract must be effect-safe:
   guard-before-effect or per-effect snapshot/deopt with no partial observable
   effects on abort, not whole-call restart.
2. **Helper Lua calls / whole-call fallback-deopt (`call_helper_loop`, also a
   component of `mixed_workload`)** — M2 compiles the call and then records
   `fallbacks=1 midfallbacks=1 deopts=1 executed=0` after only `18` XI insns,
   restarting the whole call; M5 `xi_jit` rejects with
   `compile_attempts=1 compile_rejections=1`. Default JIT handles the call
   (`cur.jit` `0.001179s` vs `ref.jit` `0.002098s`; `cur.joff` `0.009435s`,
   ~8.0x cur.jit), showing the default JIT path is not the bottleneck. This is
   the strongest **runtime fallback** blocker and the best alternate G2 slice
   if a store contract cannot be proved safe in the wave budget; it also
   requires a per-effect guard/deopt contract before invoking the helper.
3. **Coercion/type-guard fallback and trace aborts (`fallback_coercion`)** —
   M2 records `fallbacks=1 midfallbacks=1 deopts=1 executed=0` (`14` insns);
   M5 statically accepts (`compile_attempts=1`, `compile_rejections=0`) but
   the trace build cleanly aborts 11 times (`trace_built=0`, `trace_aborts=11`,
   `jit_blacklisted=1`, `penalties=11`; `-joff` aborts=0), with exact result
   under original bytecode. Timing is ~`1.85-1.86x` cur.jit
   (`0.00860s`/`0.00866s` vs `0.004648s`). This is real runtime abort evidence,
   but it is a single coercion-specific workload and fixing it needs
   string-to-number coercion semantics in the XI trace/interpreter, not just a
   structural guard; keep it behind stores/calls.
4. **Per-iteration local table allocation (`table_alloc_loop`)** — M2 accepts
   and executes with zero fallbacks (`3,800,016` XI insns) at `0.014216s`
   (~30.6x cur.jit `0.000465s`); M5 `xi_jit` rejects
   (`compile_attempts=1`, `compile_rejections=1`, `trace_built=0`); default
   cur/ref ~`1.01x`. Related to the effect-safe table family and likely the
   follow-on after local store support, but kept separate because per-iteration
   `TNEW`/GC/escape behavior is a distinct semantic surface.
5. **Generic string `CAT`/`LEN` ops (`string_ops_loop`, also `mixed_workload`)**
   — both M2 and M5 reject at lowering with
   `unsupported_bytecode_opcode` (`xi_rejected=1` / `compile_rejections=1`;
   no fallback/deopt/trace counters), because M2 has no `CAT`/`LEN` lowering.
   Default cur/ref min is ~`1.14x` (`0.011782s` vs `0.010374s`). This is a
   broad front-end string-semantics gap, not the next effect-safe slice.

**Recommendation for G2 (M6 plan)**: select **#1 table stores / effect-safe
writes** as the next measured semantic slice, scoped to local/non-escaping
table store loops with explicit guard-before-effect / snapshot-or-deopt
ordering. Pre-register the gate before implementation: `table_store_loop` must
move from M5 compile rejection to an accepted/measured XI JIT path (at least
`trace_built>=1` with exact checksum, or a sound documented deopt with lower
fallback/abort counts) while `numeric_loop`, `table_read_loop`,
`branch_phi_loop`, and `fallback_coercion` keep exact differential checksums
and no new observable-side-effect-on-abort failures; `mixed_workload` should
at least lose its store-specific blocker (remaining call/string blockers are
expected). If the contract cannot demonstrate that reduction on this benchmark,
freeze the slice rather than adding another closed template. If the lead
prefers to target the already-measured active runtime fallback first, choose
#2 helper-call effect/guard-deopt instead and apply the analogous gate to
`call_helper_loop`. Do not promote to default before C2-C4 gates; no default
behavior change is proposed here.

## M6 post-merge benchmark follow-up (G2b, 2026-12-27)

This section records the W1 post-M6 functional/timing follow-up on merged
`v3-integ` base `4d1b67b6` (M6 candidate `8d9f006a`, independent verify
`8c7693c0`, merge `17a87fff`). It augments the lead's quick gate result and is
W1 self-run evidence only; lead/W3 review remains required. It is not a
dedicated-hardware benchmark, default-promotion, full-3.0, or speedup claim.

### Identity, host, and artifacts

- **Worktree/branch**: `/workspace/luajit3/wt_x64_bench_m6` /
  `v3/x64-bench-m6`, base `4d1b67b6`.
- **Current binary**: clean remote build (`make clean && make -j2`, 0
  warnings/errors) with `LJ3_RELVER=1798371001`:
  `LuaJIT 2.1.1798371001 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/`,
  SHA-256
  `874eec82fd0ec8b3311115c69e13c0a27cc28e27e3d10fe946b4612fddcbbd71`
  (matches the lead merged-build identity).
- **Reference binary**: isolated clean build from `/workspace/luajit3/base`
  `b82d612f` with `.relver=1795877850`:
  `LuaJIT 2.1.1795877850 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/`,
  SHA-256
  `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`
  (same official 2.1 reference identity as C1). Built in isolated workspace
  `luajit3_x64_bench_m6_ref`, mounted read-only at `/ref`.
- **Remote workflow**: candidate workspace `luajit3_x64_bench_m6`; all commands
  via `owbuild.py` on the x64 Docker builder, strictly serial under
  `flock /workspace/luajit3/run.lock` with internal `timeout`; no local
  compilation, no CNB/tokens.
- **Host conditions**: shared 16-CPU Docker host with no concurrent container
  observed. Precheck load `0.04 0.16 0.55 1/305 7187`; timing load before
  `0.55 0.29 0.56 1/309 10126` and after `0.63 0.34 0.56 1/310 13927`
  (low residual load, shared-host **indicative** only).
- **Repo raw artifacts** (`v3/bench/results/`): `x64_m6_quick.tsv`,
  `x64_m6_quick_summary.txt`, `x64_m6_timing.tsv`,
  `x64_m6_timing_summary.txt`, `x64_m6_meta.txt`, `x64_m6_digests.txt`.
- **Logs** (outside repo, only under
  `/workspace/luajit3/coord/x64/bench_logs/`): `m6_host_precheck.log`,
  `m6_ref_sync.log`, `m6_ref_build.log`, `m6_sync.log`, `m6_build.log`,
  `m6_quick.log`, `m6_timing_host_before.log`, `m6_timing.log`,
  `m6_timing_host_after.log`, `m6_probe.log`, `m6_cleanup.log`.

### Functional and timing run results

- Lead quick gate (for context, no reference configured): merged tree quick
  `runs=108 ok=42 skip=66 fail=0`; `table_store_loop` moved from M5 reject to
  M6 accepted XI JIT. This W1 follow-up adds `LUAJIT_REF=/ref/src/luajit`.
- `QUICK=1` (smoke): `runs=108 ok=60 skip=48 fail=0 scale=smoke repeat=1`,
  `RESULT=PASS`. All 9 workloads verified exact checksums in driver rows and
  all reference default rows verified; all reference XI rows honest `SKIP
  jit_xi_unavailable`; no `FAIL` rows.
- `QUICK=0 REPEAT=3` (timing): `runs=324 ok=180 skip=144 fail=0
  scale=timing repeat=3`, `RESULT=PASS`; every OK row had `verify=ok` and no
  `FAIL` rows. Versus C1 (`ok=174 skip=150`), the 6 newly OK rows are
  `table_store_loop` `cur.xi_jit.jit`/`cur.xi_jit.joff` across 3 repeats
  (quick 2 rows: `ok=58 skip=50` to `ok=60 skip=48`). Remaining current XI
  rejects: 24 rows `unsupported_bytecode_opcode` (`mixed_workload`,
  `string_ops_loop`, interp and XI JIT, JIT/joff) and 12 rows
  `XI IR is not eligible for M6 table-store loop JIT` (`table_alloc_loop`,
  `call_helper_loop`, XI JIT JIT/joff).
- **M6 store gate**: `table_store_loop` `cur.xi_jit.jit` is now `OK` in quick
  and all 3 timing repeats with exact checksums `49906` (n=1000) and
  `9999864` (n=200000). Its timing repeat-1 M6 telemetry is
  `compile_attempts=1`, `compile_rejections=0`, `trace_built=1`,
  `trace_aborts=0`, `jit_links_loop=1`, `trace_count=1`,
  `ir_instructions=37`, `mcode_bytes=313`; `cur.xi_jit.joff` is also `OK`
  with `compile_attempts=1`, `compile_rejections=0`, `trace_built=0`,
  `trace_aborts=0`, exact checksum. By contrast, C1 M5 `cur.xi_jit` was
  `SKIP xi_jit_rejected_XI_IR_is_not_eligible_for_M5_branch/PHI_loop_JIT`
  (`attempts=1 rejections=1 trace_built=0`). `table_alloc_loop` and
  `call_helper_loop` remain honest M6 rejects (`attempts=1 rejections=1
  trace_built=0 trace_aborts=0`) with the new M6 rejection message;
  `string_ops_loop`/`mixed_workload` still reject in the lowerer with
  `unsupported_bytecode_opcode`.

### Indicative min `exec_wall_sec` across 3 repeats

All values are `min(exec_wall_sec)` in seconds from `x64_m6_timing.tsv`
(low-load shared host, **indicative only**; not a speedup claim). `xi_interp`
and `xi_jit` columns are `cur.xi_interp.jit` and `cur.xi_jit.jit`; `SKIP`
means reject/unavailable. Outer `wall_sec` includes process startup/setup;
use raw TSV for all repeats, `exec_cpu_sec`, and medians.

| workload | ref.jit | cur.jit | cur/ref | ref.joff | cur.joff | xi_interp | xi_jit |
|---|---:|---:|---:|---:|---:|---:|---:|
| `numeric_loop` | 0.016412 | 0.016290 | 0.99x | 0.039835 | 0.039982 | 0.174856 | 0.022628 |
| `table_read_loop` | 0.001161 | 0.001144 | 0.99x | 0.006405 | 0.006832 | 0.026674 | 0.001162 |
| `fallback_coercion` | 0.004935 | 0.004887 | 0.99x | 0.008635 | 0.008227 | 0.008652 | 0.008585 |
| `mixed_workload` | 0.012265 | 0.009661 | 0.79x | 0.014926 | 0.012383 | SKIP | SKIP |
| `branch_phi_loop` | 0.000958 | 0.001297 | 1.35x | 0.012169 | 0.012566 | 0.053963 | 0.000735 |
| `table_store_loop` | 0.001903 | 0.001856 | 0.98x | 0.005498 | 0.005469 | 0.011904 | 0.001078 |
| `table_alloc_loop` | 0.000436 | 0.000474 | 1.09x | 0.010015 | 0.010739 | 0.014940 | SKIP |
| `call_helper_loop` | 0.002099 | 0.002162 | 1.03x | 0.011915 | 0.011699 | 0.001725 | SKIP |
| `string_ops_loop` | 0.012613 | 0.008398 | 0.67x | 0.010215 | 0.011014 | SKIP | SKIP |

For `table_store_loop`, the 3 M6 XI-JIT repeats were 0.001078 / 0.001487 /
0.001908 s (median 0.001487 vs `cur.jit` median 0.001913 and `ref.jit` median
0.001928; `cur.xi_jit.joff` 0.005401/0.005496/0.005552 s; `xi_interp` min
0.011904/median 0.013927 s). The repeat spread and shared host mean these are
indicative timing evidence for the accepted store trace only, not a
dedicated-hardware or speedup claim. Other small wall-time differences (e.g.
`table_read_loop`, `mixed_workload`, `string_ops_loop`) are shared-host noise;
no C4 promotion evidence is claimed.

### Per-workload XI telemetry (timing repeat 1)

Every row below had exact differential checksum verification (`verify=ok`);
`xi_interp` is `cur.xi_interp.jit`, `xi_jit` is `cur.xi_jit.jit` unless noted.
`cur.xi_jit.joff` is accepted with `trace_built=0` for accepted workloads and
reports the same SKIP reason for rejected ones; `ref.xi_*` is always `SKIP
jit_xi_unavailable`.

| workload | M2 `xi_interp` (`compiled/rejected/fallbacks/mid/deopts/executed/insns`) | M6 `xi_jit` acceptance / trace (`attempts/rejections/trace_built/trace_aborts`) | G2b status |
|---|---|---|---|
| `numeric_loop` | `1/0/0/0/0/1/75000015` | accept `1/0/1/0` (JIT), `1/0/0/0` (joff) | unchanged M5 baseline |
| `table_read_loop` | `1/0/0/0/0/1/10000015` | accept `1/0/1/0` (JIT), `1/0/0/0` (joff) | unchanged M5 baseline |
| `fallback_coercion` | `1/0/1/1/1/0/14` | accept `1/0/0/11` (JIT), `1/0/0/0` (joff); JIT blacklisted=1 penalties=11; quick abort=5 | unchanged; #3 blocker |
| `mixed_workload` | `0/1/0/0/0/0/0` (`xi_rejected_unsupported_bytecode_opcode`) | reject `1/1/0/0` (`xi_jit_rejected_unsupported_bytecode_opcode`) | unchanged lowerer reject; #5 |
| `branch_phi_loop` | `1/0/0/0/0/1/21000016` | accept `1/0/1/0` (JIT), `1/0/0/0` (joff) | unchanged M5 coverage |
| `table_store_loop` | `1/0/0/0/0/1/3200016` | **accept `1/0/1/0` (JIT), `1/0/0/0` (joff); links=1 trace=1 ir=37 mcode=313** | **#1 isolated store shape accepted (M6)** |
| `table_alloc_loop` | `1/0/0/0/0/1/3800016` | reject `1/1/0/0` (`XI IR is not eligible for M6 table-store loop JIT`) | unchanged reject; #4 blocker |
| `call_helper_loop` | `1/0/1/1/1/0/18` | reject `1/1/0/0` (same M6 ineligible reason) | unchanged call/deopt blocker; #2 |
| `string_ops_loop` | `0/1/0/0/0/0/0` (`xi_rejected_unsupported_bytecode_opcode`) | reject `1/1/0/0` (`xi_jit_rejected_unsupported_bytecode_opcode`) | unchanged lowerer reject; #5 |

`cur.xi_interp.jit` for `fallback_coercion` continues to show JIT trace
aborts (11 at timing n; `-joff` 0) because its fallback re-runs original
bytecode under JIT; exact checksum is preserved.

### Updated blocker ranking after G2b

1. **Isolated table-store shape (resolved for this slice)**: M6 moves
   `table_store_loop` from M5 compile reject to accepted XI JIT
   (`compile_attempts=1`, `compile_rejections=0`, `trace_built=1`,
   `trace_aborts=0`, loop-linked trace, exact checksums) with indicative
   low-load timing evidence above. This resolves the C1 #1 *isolated* store
   shape only; it is not default promotion or evidence for calls,
   allocations, coercion, strings, or general table mutation. `mixed_workload`
   still rejects at the lowerer (`CAT`/`LEN`), so its store component is not
   separately benchmarked in M6.
2. **Helper Lua call / whole-call fallback-deopt (`call_helper_loop`)**: M2
   still records `fallbacks=1 midfallbacks=1 deopts=1 executed=0` after 18 XI
   insns (`0.001725s` min vs `cur.jit` `0.002162s`, exact checksum); M6
   `xi_jit` rejects `attempts=1 rejections=1 trace_built=0`. Strongest
   remaining active runtime fallback blocker.
3. **Coercion/type-guard fallback and trace abort (`fallback_coercion`)**: M2
   `fallbacks=1 midfallbacks=1 deopts=1 executed=0` (`14` insns); M6 accepted
   statically (`attempts=1 rejections=0`) but `trace_built=0`,
   `trace_aborts=11` (JIT; `-joff` 0), `jit_blacklisted=1 penalties=11`,
   exact checksum; indicative `0.008585s` vs `cur.jit` `0.004887s`. Requires
   coercion semantics in the XI path, not just a structural guard.
4. **Per-iteration local table allocation (`table_alloc_loop`)**: M2 accepts
   and executes `3,800,016` XI insns with zero fallback (`0.014940s` min vs
   `cur.jit` `0.000474s`); M6 `xi_jit` rejects `1/1/0/0` with the M6
   table-store loop eligibility message; default `cur/ref` ~`1.09x` in this
   run. Separate `TNEW`/GC/escape surface after isolated store support.
5. **String `CAT`/`LEN` ops (`string_ops_loop`, also `mixed_workload`)**:
   M2 and `xi_jit` reject at lowering with `unsupported_bytecode_opcode`
   (`xi_rejected=1` / `compile_rejections=1`) in both JIT and `-joff`; no
   fallback/deopt/trace counters. Broad front-end string-semantics gap.

C1 historical ranking and M5 evidence above are preserved as recorded;
G2b updates only the isolated `table_store_loop` gate status and rankings.
No default promotion or full-3.0 claim is made. W1 self-run evidence
reviewed and merged by lead (merge commit); W3 implementation verification is
not applicable to this bench/docs-only follow-up (M6 candidate itself was
independently verified by W3).


## M7 follow-up gate result

M7 (bounded #3 numeric-string arithmetic coercion in the closed M6 loop JIT;
frozen candidate `defa2d9364094cf50c0a7b5aeb469e6a6fc5b7bc`, independent W3
verifier PASS `86a39224bc5a6983e7cc91c1f171527fc5ed1506`, merged
`aaff9a1c`) moves the isolated `fallback_coercion` workload from M6 trace
aborts plus M2 whole-call fallback to M7 accepted execution. W3 independent
verification and lead merged-tree validation (binary `LuaJIT 2.1.1798372001`,
SHA-256 `d12030dcc904eeea09eb94a100d56248a6cbca4727c4187613618d436a070587`)
record exact checksums `0/1/5050/500500/249125`, M2 default/`-joff`
`compiled=1 rejected=0 fallbacks=0 midfallbacks=0 deopts=0 executed=1` with
`xi_insns>14` at n=1000 and zero default-JIT abort/blacklist/penalty counters,
XI JIT default `compile_attempts=1 rejections=0 trace_built=1 trace_aborts=0
blacklisted=0 penalties=0`, one loop-linked root trace/one
`BC_LOOP->BC_JLOOP` patch, official guarded `IR_STRTO` (`IRT_NUM`) after an
exact arithmetic source-PC snapshot before dependent arithmetic/effects,
`-joff` accepted compile with no trace, and M6 `table_store_loop`
regression exact `49906`/`9999864`. The lead quick gate did not include a
timing rerun; the W1 post-M7 G2c timing and per-workload telemetry follow-up
is recorded below. No speedup/performance/default-promotion/C4 claim is made;
`call_helper_loop` (#2), `table_alloc_loop` (#4), `string_ops_loop` (#5), and
`mixed_workload` (`CAT`/`LEN`) remain honest rejects. See
`XI_SSA_M7_PROOF.md`, `coord/x64/m7_verify_track.md`, and
`coord/x64/lead_logs/m7_*.log`.

### W1 post-M7 benchmark follow-up (G2c, 2026-12-27)

This subsection augments the pre-registered M7 gate facts above with W1's
post-M7 functional/timing run. W1 self-run evidence was reviewed and merged
by lead (merge `dc9a4966`); W3 verification is not applicable to this
bench/docs-only follow-up (the M7 candidate itself was independently verified
by W3). It is not a dedicated-hardware benchmark, speedup,
default-promotion, or full-3.0 claim.

#### Identity, host, and artifacts

- **Worktree/branch**: `/workspace/luajit3/wt_x64_bench_m7` /
  `v3/x64-bench-m7`, base `02efadcf` (M7 candidate `defa2d93`, independent W3
  PASS `86a39224`, merge `aaff9a1c`).
- **Current binary**: clean remote build (`make clean && make -j2`, 0
  warnings/errors) with `LJ3_RELVER=1798372001`:
  `LuaJIT 2.1.1798372001 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/`,
  SHA-256
  `d12030dcc904eeea09eb94a100d56248a6cbca4727c4187613618d436a070587`
  (matches the lead merged-build identity).
- **Reference binary**: isolated clean build from `/workspace/luajit3/base`
  `b82d612f` with `.relver=1795877850`:
  `LuaJIT 2.1.1795877850 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/`,
  SHA-256
  `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`
  (same official reference identity as C1/M6). Built in isolated workspace
  `luajit3_x64_bench_m7_ref`, mounted read-only at `/ref`.
- **Remote workflow**: candidate workspace `luajit3_x64_bench_m7`; all commands
  via `owbuild.py` on the x64 Docker builder, strictly serial under
  `flock /workspace/luajit3/run.lock` with internal `timeout`; no local
  compilation, no CNB/tokens.
- **Host conditions**: shared 16-CPU Docker host with no concurrent container
  observed. Precheck load `0.00 0.27 0.48 1/307 12449`; timing load before
  `0.64 0.42 0.52 1/310 15351` and after `0.53 0.41 0.51 1/310 19145`
  (low residual load, shared-host **indicative** only).
- **Repo raw artifacts** (`v3/bench/results/`): `x64_m7_quick.tsv`,
  `x64_m7_quick_summary.txt`, `x64_m7_timing.tsv`,
  `x64_m7_timing_summary.txt`, `x64_m7_meta.txt`, `x64_m7_digests.txt`.
- **Logs** (outside repo, only under
  `/workspace/luajit3/coord/x64/bench_logs/`): `m7_host_precheck.log`,
  `m7_ref_sync.log`, `m7_ref_build.log`, `m7_sync.log`, `m7_build.log`,
  `m7_quick.log`, `m7_timing_host_before.log`, `m7_timing.log`,
  `m7_timing_host_after.log`, `m7_probe.log`, `m7_cleanup.log`.

#### Functional and timing run results

- `QUICK=1` with `LUAJIT_CUR=./src/luajit LUAJIT_REF=/ref/src/luajit`:
  `runs=108 ok=60 skip=48 fail=0 scale=smoke repeat=1`, `RESULT=PASS`;
  all 9 workloads verified exact checksums in driver rows, all reference
  default rows OK, all reference XI rows honest `SKIP jit_xi_unavailable`, no
  `FAIL`.
- `QUICK=0 REPEAT=3`: `runs=324 ok=180 skip=144 fail=0 scale=timing
  repeat=3`, `RESULT=PASS`; every OK row `verify=ok`; no `FAIL`. Status counts
  are unchanged from M6 (the new M7 telemetry replaces the warning/fallback
  state without changing OK/SKIP counts): `cur.xi_jit.jit`/`joff` each 15 OK
  plus 6 skips with the M7 eligibility message (`table_alloc_loop`,
  `call_helper_loop`) and 6 skips with `unsupported_bytecode_opcode`
  (`string_ops_loop`, `mixed_workload`); `cur.xi_interp.*` each 21 OK + 6
  `unsupported_bytecode_opcode` skips; all `cur.jit`/`cur.joff` 27 OK each;
  all `ref.jit`/`ref.joff` 27 OK each; all `ref.xi_*` 27 SKIP each.
- **M7 coercion gate (`fallback_coercion`)**:
  - Exact checksums in quick `500500` (n=1000) and timing `249125`
    (n=500000), including default/`-joff` and reference default rows.
  - M2 `cur.xi_interp.jit` and `cur.xi_interp.joff` both record
    `compiled=1`, `rejected=0`, `fallbacks=0`, `midfallbacks=0`, `deopts=0`,
    `executed=1`, `xi_insns=10015` (quick n=1000) / `5000015` (timing
    n=500000; > M6's 14), with exact checksum; `cur.xi_interp.jit` has
    `jit_trace_aborts=0`, `jit_blacklisted=0`, `jit_penalties=0`.
  - M7 `cur.xi_jit.jit` records `compile_attempts=1`, `compile_rejections=0`,
    `trace_built=1`, `trace_aborts=0`, `jit_on=1`, `jit_compiled=1`,
    `jit_aborted=0`, `jit_blacklisted=0`, `jit_penalties=0`,
    `jit_links_loop=1`, `trace_count=1`, `ir_instructions=29`,
    `mcode_bytes=401` with exact checksum in quick and all 3 timing repeats;
    `cur.xi_jit.joff` records `compile_attempts=1`, `compile_rejections=0`,
    `trace_built=0`, `trace_aborts=0` and exact checksum. The official
    guarded `IR_STRTO` (`IRT_NUM`) and source-PC snapshot audit is recorded by
    W3 verification/lead gate in `XI_SSA_M7_PROOF.md`; the bench driver above
    confirms trace/stats/checksums and does not separately re-audit raw IR
    text.
  - **M6 -> M7 indicative timing for `fallback_coercion`** (min / median
    `exec_wall_sec`, 3 repeats, different low-load shared-host runs; no
    speedup claim):

    | mode | M6 (min / median) | M7 (min / median) | M7 repeats |
    |---|---:|---:|---|
    | `cur.jit` | 0.004887 / 0.005358 | 0.004723 / 0.005040 | 0.004723, 0.005045, 0.005040 |
    | `ref.jit` | 0.004935 / 0.004961 | 0.004996 / 0.005020 | 0.005046, 0.005020, 0.004996 |
    | `cur.joff` | 0.008227 / 0.008436 | 0.008582 / 0.008704 | 0.008976, 0.008704, 0.008582 |
    | `ref.joff` | 0.008635 / 0.008635 | 0.008733 / 0.008774 | 0.008733, 0.008774, 0.009140 |
    | `cur.xi_interp.jit` | 0.008652 / 0.008949 (fallbacks=1, deopts=1, executed=0, insns=14) | 0.018302 / 0.019017 (fallbacks=0, deopts=0, executed=1, insns=5000015) | 0.019017, 0.018302, 0.019256 |
    | `cur.xi_interp.joff` | 0.008121 / 0.008339 (fallbacks=1, deopts=1, executed=0) | 0.019046 / 0.019049 (zero fallback/deopt, executed=1) | 0.019046, 0.019049, 0.019171 |
    | `cur.xi_jit.jit` | 0.008585 / 0.008622 (trace_built=0, trace_aborts=11, blacklisted=1, penalties=11) | 0.004724 / 0.005276 (trace_built=1, trace_aborts=0, blacklisted=0, penalties=0) | 0.005276, 0.004724, 0.005276 |
    | `cur.xi_jit.joff` | 0.008402 / 0.008779 | 0.008577 / 0.008584 (accepted, no trace) | 0.008584, 0.009022, 0.008577 |

    In this run M7 `cur.xi_jit.jit` min `0.004724s` is close to `cur.jit`
    `0.004723s` and `ref.jit` `0.004996s` (medians `0.005276` vs `0.005040` /
    `0.005020`); these are shared-host indicative values only. M2 zero
    fallback/deopt comes at the cost of executing the full loop in the M2
    sidecar (`5,000,015` XI insns) rather than immediately restarting original
    bytecode after 14 insns, so its M7 min `0.018302s` is slower than M6's
    fallback path `0.008652s`; this is expected contract behavior, not hidden
    fallback or a speedup claim.
- **M6 `table_store_loop` regression**: quick checksum `49906` and timing
  checksum `9999864` exact; `cur.xi_jit.jit` retains
  `compile_attempts=1`, `compile_rejections=0`, `trace_built=1`,
  `trace_aborts=0`, `jit_links_loop=1`, `trace_count=1`,
  `ir_instructions=37`, `mcode_bytes=313` across all timing repeats;
  `cur.xi_jit.joff` accepted with `trace_built=0`. Indicative M7 XI-JIT
  timing repeats `0.001097 / 0.001295 / 0.001784s` (min/median `0.001097` /
  `0.001295`; M6 baseline `0.001078` / `0.001487`) show shared-host noise but
  no acceptance/counter/checksum regression; no speedup claim.

#### Indicative min `exec_wall_sec` across 3 repeats

All values are `min(exec_wall_sec)` in seconds from `x64_m7_timing.tsv`
(low-load shared host, **indicative only**; not a speedup claim). `xi_interp`
and `xi_jit` columns are `cur.xi_interp.jit` and `cur.xi_jit.jit`; `SKIP`
means reject/unavailable. Outer `wall_sec` includes process startup/setup;
use raw TSV for all repeats, `exec_cpu_sec`, and medians.

| workload | ref.jit | cur.jit | ref.joff | cur.joff | xi_interp | xi_jit |
|---|---:|---:|---:|---:|---:|---:|
| `numeric_loop` | 0.016390 | 0.016295 | 0.039821 | 0.039816 | 0.198621 | 0.022618 |
| `table_read_loop` | 0.001150 | 0.001610 | 0.006394 | 0.006462 | 0.026389 | 0.001133 |
| `fallback_coercion` | 0.004996 | 0.004723 | 0.008733 | 0.008582 | 0.018302 | 0.004724 |
| `mixed_workload` | 0.009150 | 0.009936 | 0.014457 | 0.013633 | SKIP | SKIP |
| `branch_phi_loop` | 0.000906 | 0.001380 | 0.009600 | 0.011718 | 0.054685 | 0.000738 |
| `table_store_loop` | 0.001835 | 0.001924 | 0.005463 | 0.003347 | 0.012765 | 0.001097 |
| `table_alloc_loop` | 0.000437 | 0.000464 | 0.011040 | 0.007343 | 0.016141 | SKIP |
| `call_helper_loop` | 0.002088 | 0.002116 | 0.009405 | 0.011833 | 0.001314 | SKIP |
| `string_ops_loop` | 0.011547 | 0.013495 | 0.012068 | 0.010368 | SKIP | SKIP |

These min values include shared-host noise (e.g. `table_store_loop`
`cur.joff` repeat spread and `table_read_loop` `cur.jit`); they are recorded
for run-to-run comparison only, not as performance evidence.

#### Per-workload XI telemetry (timing repeat 1)

Every row below had exact differential checksum verification (`verify=ok`);
`xi_interp` is `cur.xi_interp.jit`, `xi_jit` is `cur.xi_jit.jit` unless noted.
`cur.xi_jit.joff` is accepted with `trace_built=0` for accepted workloads and
reports the same SKIP reason for rejected ones; `ref.xi_*` is always `SKIP
jit_xi_unavailable`.

| workload | M2 `xi_interp` (`compiled/rejected/fallbacks/mid/deopts/executed/insns`) | M7 `xi_jit` acceptance / trace (`attempts/rejections/trace_built/trace_aborts`) | G2c status |
|---|---|---|---|
| `numeric_loop` | `1/0/0/0/0/1/75000015` | accept `1/0/1/0` (JIT), `1/0/0/0` (joff) | unchanged baseline |
| `table_read_loop` | `1/0/0/0/0/1/10000015` | accept `1/0/1/0` (JIT), `1/0/0/0` (joff) | unchanged baseline |
| `fallback_coercion` | `1/0/0/0/0/1/5000015` | **accept `1/0/1/0` (JIT), `1/0/0/0` (joff); links=1 trace=1 ir=29 mcode=401** | **#3 isolated coercion resolved (M7)** |
| `mixed_workload` | `0/1/0/0/0/0/0` (`xi_rejected_unsupported_bytecode_opcode`) | reject `1/1/0/0` (`xi_jit_rejected_unsupported_bytecode_opcode`) | unchanged lowerer reject; #5 |
| `branch_phi_loop` | `1/0/0/0/0/1/21000016` | accept `1/0/1/0` (JIT), `1/0/0/0` (joff) | unchanged baseline |
| `table_store_loop` | `1/0/0/0/0/1/3200016` | accept `1/0/1/0` (JIT), `1/0/0/0` (joff); links=1 trace=1 ir=37 mcode=313 | M6 regression retained |
| `table_alloc_loop` | `1/0/0/0/0/1/3800016` | reject `1/1/0/0` (`XI IR is not eligible for M7 coercion/table-store loop JIT`) | unchanged reject; #4 blocker |
| `call_helper_loop` | `1/0/1/1/1/0/18` | reject `1/1/0/0` (same M7 ineligible reason) | unchanged call/deopt blocker; #2 |
| `string_ops_loop` | `0/1/0/0/0/0/0` (`xi_rejected_unsupported_bytecode_opcode`) | reject `1/1/0/0` (`xi_jit_rejected_unsupported_bytecode_opcode`) | unchanged lowerer reject; #5 |

#### Updated blocker status after G2c

Resolved isolated slices: #1 `table_store_loop` (M6 accepted trace;
regression retained here) and #3 `fallback_coercion` (M7 accepted coercion
trace, M2 zero fallback/deopt, exact checksums, indicative timing above).
This resolves the isolated coercion workload only; it is not default
promotion or evidence for other string/coercion consumers.

Remaining ranked blockers:

2. **Helper Lua call / whole-call fallback-deopt (`call_helper_loop`)**:
   M2 records `fallbacks=1 midfallbacks=1 deopts=1 executed=0` after 18 XI
   insns (`0.001314s` min vs `cur.jit` `0.002116s`, exact checksum); M7
   `xi_jit` rejects `attempts=1 rejections=1 trace_built=0` with the M7
   eligibility message. Strongest remaining active runtime fallback blocker.
4. **Per-iteration local table allocation (`table_alloc_loop`)**: M2 accepts
   and executes `3,800,016` XI insns with zero fallback (`0.016141s` min vs
   `cur.jit` `0.000464s`); M7 `xi_jit` rejects `attempts=1 rejections=1
   trace_built=0` with the M7 coercion/table-store loop eligibility message;
   separate `TNEW`/GC/escape surface.
5. **String `CAT`/`LEN` ops (`string_ops_loop`, also `mixed_workload`)**:
   M2 and `xi_jit` reject at lowering with `unsupported_bytecode_opcode`
   (`xi_rejected=1` / `compile_rejections=1`) in both JIT and `-joff`; no
   fallback/deopt/trace counters. Broad front-end string-semantics gap.

C1, M5, and M6 historical sections/rankings above are preserved as recorded;
G2c updates the isolated coercion gate status and remaining blocker list. No
default promotion, full-3.0, speedup, or C4 claim is made. W1 self-run
evidence was reviewed and merged by lead; W3 review is not applicable to
this bench/docs-only follow-up.

## M8 gate result (pure-helper call slice; W1 post-M8 G2d follow-up recorded)

M8 (bounded #2 helper Lua call in an effect-free outer loop with a pure
numeric helper; frozen candidate `b9129a0827ade4ea739e86346712b29415dda8bf`,
W3 independent PASS `5414d086`, merged `17008d55`) moves the isolated
`call_helper_loop` workload from M2 whole-call fallback + M7 compile rejection
to accepted XI execution:

- Gate checksums remain unchanged: `0/94/182/46686/23316951` (smoke n=1000
  `46686`, timing n=500000 `23316951`).
- M2 default and `-joff`: `compiled=1 rejected=0 fallbacks=0 midfallbacks=0
  deopts=0 executed=1`, `xi_insns=26015` at n=1000 (scales above 18).
- XI JIT default: `compile_attempts=1 rejections=0 trace_built=1
  trace_aborts=0 blacklisted=0 penalties=0 links_loop=1 trace_count=1`, one
  loop-linked root trace (`ir=41`, `mcode=368`, one backedge patch, no side
  trace); `-joff` accepted compile with no trace.
- Runtime frame `SLOAD` + guarded `UREFC`/`ULOAD`/`EQ` dynamic helper closure
  checks at exact `GETUPVAL` source-PC snapshots; official arithmetic IR/folding;
  no calls/allocs/stores/tables/strings/barriers/side traces; unchanged
  `LXIR_VERSION=4`/XIB1 format 2/flags/serializer.
- Noneligible effectful/call wrappers fall back at entry before any XI
  instruction/effect (`fallbacks=1`, `midfallbacks/deopts/executed/xi_insns=0`)
  and do not replay completed table stores; this fixes the revision-1
  `05562798` W3 FAIL (reproducer `2,1,1,1,1` vs oracle `1,1,1,1,1`) while
  preserving its FAIL history.
- `table_alloc_loop` (#4), `string_ops_loop` / `mixed_workload` (#5), and
  call+store/alloc/string shapes remain honest rejects; general call-frame/
  whole-call fallback-deopt is not claimed.
- W3 exact-SHA PASS: M8 diff `425/0` dual-mode identical stdout SHA
  `76eba05b7c5f53ec177ff201ff4d874b736204304093a9e03b30980c88f1ce0e`,
  trace audit `153/0`, IR metadata `138/0`, source/docs `139/0`, pre-S2 probe
  `46/0`, full `run.sh` 66x2=132, stress `930/0`, ASan/UBSan 67x2=134 (0
  ASan/LSan, recover-mode UBSan tolerated), checkhook `32/0`; lead clean build
  binary `LuaJIT 2.1.1798373001` SHA-256
  `f954e87ef9f2e51847fc742d47aa3f8396deafd2b232ac8cb81065d17d70d283` (0
  warnings/errors) with core/probe/aux/gate PASS. Cleanup correction for a
  W3-launched random-named orphan container is recorded in
  `XI_SSA_M8_PROOF.md` and `coord/x64/lead_logs/m8_cleanup.log`.

Remaining ranked blockers after M8: #2 general helper-call / whole-call
fallback-deopt (only the isolated effect-free pure-helper shape is resolved),
#4 per-iteration local table allocation/GC escape, and #5 string `CAT`/`LEN`.
W1's post-M8 benchmark/timing follow-up (G2d, per
`coord/x64/m8_bench_gate.md`) is recorded below with unchanged
workload/driver/schema, new `x64_m8_*` artifacts and `m8_*` logs, host load
recording, and no speedup/C4/default-promotion claim. No default promotion,
full-3.0, or C4 claim is made.

### W1 G2d post-M8 benchmark/timing follow-up (2026-12-28)

- **Identity/scope**: worktree `/workspace/luajit3/wt_x64_bench_m8`, branch
  `v3/x64-bench-m8`, base `1693ccd5` (M8 candidate `b9129a08`, merge
  `17008d55`, W3 cleanup correction `2b186c5e`). Changed only
  `v3/bench/results/x64_m8_*` artifacts and this documentation; workload,
  driver, `x64_perf.sh`, schema, source, and tests are unchanged
  (`call_helper_loop.lua` SHA-256
  `5b76ca755c99db98b7b28359f940323f84e8886f21670a83dd62a45d9b794431`,
  identical to M7).
- **Build identity**: clean remote build with `LJ3_RELVER=1798373001` in
  workspace `luajit3_x64_bench_m8`, 0 warnings/errors:
  `LuaJIT 2.1.1798373001 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/`,
  SHA-256
  `f954e87ef9f2e51847fc742d47aa3f8396deafd2b232ac8cb81065d17d70d283`
  (matches lead/W3 merged-build identity). Isolated reference clean build
  from `/workspace/luajit3/base` `b82d612f` in workspace
  `luajit3_x64_bench_m8_ref` (`.relver=1795877850`), 0 warnings/errors:
  `LuaJIT 2.1.1795877850`, SHA-256
  `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`.
  All remote commands used `owbuild.py` on the x64 Docker builder under
  `flock /workspace/luajit3/run.lock` with internal `timeout`; no local
  compile/tests, no CNB/tokens/push.
- **Host conditions**: shared 16-CPU x64 Docker host; precheck load
  `0.04 0.19 0.75 1/307 28470`; timing before `0.45 0.29 0.73 1/312 31540`
  and after `0.46 0.31 0.73 1/311 2916`; no concurrent running container
  observed. Timing is **low-load shared-host indicative only**.
- **Repo artifacts**: `v3/bench/results/x64_m8_quick.tsv`,
  `x64_m8_quick_summary.txt`, `x64_m8_timing.tsv`,
  `x64_m8_timing_summary.txt`, `x64_m8_meta.txt`, `x64_m8_digests.txt`.
  Logs only under `/workspace/luajit3/coord/x64/bench_logs/`:
  `m8_host_precheck.log`, `m8_ref_sync.log`, `m8_ref_build.log`,
  `m8_sync.log`, `m8_build.log`, `m8_quick.log`, `m8_standalone.log`,
  `m8_timing_host_before.log`, `m8_timing.log`,
  `m8_timing_host_after.log`, `m8_probe.log`, `m8_cleanup.log`.
- **Run counts matched pre-registered predictions**:
  `QUICK=1` `runs=108 ok=62 skip=46 fail=0`, `RESULT=PASS`;
  `QUICK=0 REPEAT=3` `runs=324 ok=186 skip=138 fail=0`, `RESULT=PASS`;
  every OK row `verify=ok`, no `FAIL` rows; all reference XI rows honest
  `SKIP jit_xi_unavailable`.
- **M8 helper-call gate (`call_helper_loop`, unchanged workload)**:
  - standalone default and `-joff` `n=1000` PASS checksum `46686`,
    `n=500000` PASS checksum `23316951`; driver rows exact in all modes and
    repeats (smoke n=1000 `46686`, timing n=500000 `23316951`).
  - M2 `cur.xi_interp.jit` and `.joff`: `compiled=1 rejected=0 fallbacks=0
    midfallbacks=0 deopts=0 executed=1 reused=0`, `xi_insns=26015` (smoke) /
    `13000015` (timing), deterministic identical both modes and all repeats,
    strictly above the M7 fallback baseline 18; `.jit` default-JIT
    interaction `jit_trace_aborts=0 jit_blacklisted=0 jit_penalties=0` with
    no default trace started (`jit_started=0 jit_compiled=0 trace_count=0`).
  - XI JIT `cur.xi_jit.jit`: `compile_attempts=1 rejections=0 trace_built=1
    trace_aborts=0 jit_on=1 jit_started=1 jit_compiled=1 jit_aborted=0
    blacklisted=0 penalties=0 jit_links_loop=1 jit_links_total=1
    trace_count=1 ir_instructions=41 mcode_bytes=368`, stable across quick
    and all 3 timing repeats; `cur.xi_jit.joff`: accepted compile
    (`compile_attempts=1 rejections=0 trace_built=0 trace_aborts=0`) with
    all `jit_on/started/compiled/aborted/links/trace/ir/mcode=0`.
  - Default `cur.jit` retains `trace_count=2 ir_instructions=45
    mcode_bytes=414 jit_started=1 jit_compiled=1 jit_aborted=0
    blacklisted=0 penalties=0 jit_links_loop=1 jit_links_total=1`; `cur.joff`
    all JIT counters zero; reference default rows exact; raw IR/guard/
    snapshot audit remains W3/lead-owned (`v3/docs/XI_SSA_M8_PROOF.md`).
  - Indicative `call_helper_loop` `exec_wall_sec` min / median / repeats for
    `cur.jit` `0.002080 / 0.002123` (`0.002080,0.002123,0.002279`),
    `ref.jit` `0.001676 / 0.002125` (`0.001676,0.002213,0.002125`),
    `cur.xi_interp.jit` `0.068140 / 0.068217` (`0.068140,0.068217,0.074721`),
    `cur.xi_interp.joff` `0.068164 / 0.068171` (`0.068164,0.068171,0.068257`),
    `cur.xi_jit.jit` `0.001170 / 0.001183` (`0.001170,0.001183,0.001268`),
    `cur.xi_jit.joff` `0.010660 / 0.013664`
    (`0.010660,0.013664,0.013720`), `cur.joff` `0.011174 / 0.011282`,
    `ref.joff` `0.009365 / 0.010642`. M2 now runs the full 13,000,015-insn
    loop in the sidecar with zero fallback rather than restarting original
    bytecode after 18 insns; shared-host values are indicative only and not a
    speedup/C4/default-promotion claim.
- **Retained regressions**: `table_store_loop` exact `49906`/`9999864` with
  M2 zero fallback `xi_insns=16016/3200016` and XI JIT `trace_built=1
  links_loop=1 trace_count=1 ir=37 mcode=313`; `fallback_coercion` exact
  `500500`/`249125` with M2 zero fallback `xi_insns=10015/5000015` and XI JIT
  `trace_built=1 links_loop=1 trace_count=1 ir=29 mcode=401`; `numeric_loop`
  `1498497`/`992237507` (`xi_insns=15015/75000015`, XI JIT `ir=27 mcode=205`);
  `table_read_loop` `1001000`/`993000` (`10015/10000015`, `ir=27 mcode=260`);
  `branch_phi_loop` `1502500`/`2489500` (`21016/21000016`, `ir=21 mcode=180`);
  all accepted `-joff` rows compile with no trace and exact checksums.
- **Honest rejects retained**: `table_alloc_loop` (#4) default/ref/M2 exact
  `1501500`/`299580` with M2 zero fallback `xi_insns=19016/3800016`, XI
  JIT both modes `SKIP` with M8 literal
  `xi_jit_rejected_XI_IR_is_not_eligible_for_M8_helper-call/coercion/table-store_loop_JIT`
  (`attempts=1 rejections=1 trace_built=0 trace_aborts=0`, links/trace/ir/
  mcode zero); `string_ops_loop` (`4893`/`688895`) and `mixed_workload`
  (`10072`/`5252381`, `cur.jit` quick `trace_count=2 ir=74 mcode=878`,
  timing `trace_count=3 ir=116 mcode=1403`) remain `SKIP` lowerer
  `unsupported_bytecode_opcode` / `xi_jit_rejected_unsupported_bytecode_opcode`
  rejects (`attempts=1 rejections=1 trace_built=0 trace_aborts=0`). The
  `mixed_workload` quick XI-JIT `.jit` SKIP row `trace_count=1 ir=8
  mcode=103` is unchanged process-local residue with `trace_built=0`, not an
  XI trace; timing repeats are `0/0/0`. No reject was widened.
- **Default/reference unchanged vs M7**: 72 quick and 216 timing default/
  reference rows compare with 0 static drift after excluding timing/memory/
  engine-version fields; only `call_helper_loop` M2/XI-JIT acceptance rows and
  the `table_alloc_loop` active M8 reject literal differ as expected.
- **Indicative min `exec_wall_sec`** (3 repeats, low-load shared host; **not**
  a speedup claim; `xi_interp` = `cur.xi_interp.jit`, `xi_jit` =
  `cur.xi_jit.jit`):

  | workload | ref.jit | cur.jit | ref.joff | cur.joff | xi_interp | xi_jit |
  |---|---:|---:|---:|---:|---:|---:|
  | `numeric_loop` | 0.016280 | 0.016293 | 0.040065 | 0.039967 | 0.216319 | 0.022996 |
  | `table_read_loop` | 0.001123 | 0.001140 | 0.006389 | 0.006805 | 0.027122 | 0.001158 |
  | `fallback_coercion` | 0.005035 | 0.004693 | 0.009088 | 0.008720 | 0.018763 | 0.005250 |
  | `mixed_workload` | 0.009482 | 0.010192 | 0.013416 | 0.013335 | SKIP | SKIP |
  | `branch_phi_loop` | 0.000916 | 0.001350 | 0.012162 | 0.013055 | 0.055616 | 0.000741 |
  | `table_store_loop` | 0.001876 | 0.001862 | 0.004620 | 0.005569 | 0.010799 | 0.001236 |
  | `table_alloc_loop` | 0.000446 | 0.000491 | 0.009031 | 0.011389 | 0.016511 | SKIP |
  | `call_helper_loop` | 0.001676 | 0.002080 | 0.009365 | 0.011174 | 0.068140 | 0.001170 |
  | `string_ops_loop` | 0.012810 | 0.009174 | 0.011850 | 0.012465 | SKIP | SKIP |

  Use raw TSV/summary for all repeats, medians, CPU times, and host caveats;
  shared-host ratios are not performance evidence.
- **Cleanup/checks**: remote cleanup log `m8_cleanup.log` shows
  `NO_CONTAINERS_REMOVED`, `NO_RUNNING_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`,
  `NO_ALL_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`, `NO_MATCHING_PROCESSES`,
  `REMOTE_TMP_FILES=0`, `DOCKER_MATCHING=NONE`, `PS_MATCHING=NONE`,
  `CLEANUP_DONE`; no orphan container/process remains. Local checks after
  edits: `doc_check.sh` `failures=0` / `DOC CHECK PASSED`, `bash -n` shell
  scripts, `git diff --check`, clean worktree; no binary/object/temp residue.
  W1 self-run evidence is not independent W3 verification; it was reviewed and
  merged by lead (merge `9c0b8763`), and W3 verification is not applicable to
  this bench/docs-only follow-up. Raw IR/guard/snapshot audit remains with the
  W3 M8 proof (`XI_SSA_M8_PROOF.md`) and lead M8 gate, not this bench driver.

## M9 gate result (bounded #4 table-alloc TNEW fixed-array loop; W1 post-M9 G2e follow-up recorded)

M9 (bounded #4 loop-local `TNEW` fixed-array allocation/write/read-back shape;
frozen candidate `bddb91d5a8564d6f7a1a071219d33ab090d0a456`, tree
`e605ab9b9c1df94f765ccb109b88d6fd1d80e501`, base
`fc35335e1737dede025a9a77ef3993459f2ebd27`, W3 `STATUS=PASS` with proof
`d1ffb97d72ff9538197c6b265ab117b26a5a3bc5` and W3 merge `82036f62`, integrated
at code head `a2b7c0dbba48ceab6b6445d8817bd5484d700b33`) moves the bounded
`table_alloc_loop` shape from M8 honest XI-JIT reject to accepted XI execution:

- Gate checksums `0/3/9/15150/15453/15759/1501500/299580` exact (smoke
  n=1000 `1501500`, timing n=200000 `299580`).
- M2 default and `-joff`: `compiled=1 rejected=0 fallbacks=0 midfallbacks=0
  deopts=0 executed=1`, `xi_insns=19016` at n=1000 and `3800016` at n=200000.
- XI JIT default: `compile_attempts=1 rejections=0 trace_built=1
  trace_aborts=0 blacklisted=0 penalties=0 links_loop=1 trace_count=1`, one
  loop-linked root trace `ir=32 nk=12 mcode=410 nexit=10 nsnap=10`, patch PC5
  `BC_LOOP(85)->BC_JLOOP(87)`, no snapshot at PC5, no side trace/abort/
  blacklist/penalty; `-joff` accepted compile with no trace.
- Existing M8/M7/M6/M5/M4/M3 accepted shapes and #5/mixed honest rejects remain
  unchanged; general #2 helper-call/whole-call fallback-deopt, #5 string
  `CAT`/`LEN`, and #4-wide per-iteration allocation/GC escape remain open.
- M9 source boundary is limited to `src/lj_xi_lower.c` and `src/lj_xi_jit.c`;
  no new LXIR opcode/version/format. W3 proof `v3/docs/XI_SSA_M9_PROOF.md`
  SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962`,
  frozen manifest SHA-256
  `8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0`, gate
  values SHA-256
  `59ce73579e4c90c6e145192e5a470662137d197e59ce8c13b43e0e67561b7a51`.
- Current integration tree counts (shared docs unchanged by W1): 68 scripts /
  xi 22 / quick 66 / default 136 / ASan 69x2=138; M8 historical counts were
  66 scripts / xi 20 / quick 64 / default 132 / ASan 67x2=134. W1 G2e is a
  bench/docs-only follow-up; W3 implementation verification is not applicable
  to it.

### W1 G2e post-M9 benchmark/timing follow-up (2026-12-28)

- **Identity/scope**: worktree `/workspace/luajit3/wt_x64_bench_m9`, branch
  `v3/x64-bench-m9`, base/integration code head
  `a2b7c0dbba48ceab6b6445d8817bd5484d700b33` (M9 merged code head; tree
  `911e5f9e740872eeff29cbb9295c06831a22cd9b`), artifacts committed at
  `b02528589d3a7fb0d65059b0b509c4b12844041e`. Changed only
  `v3/bench/results/x64_m9_*` artifacts and this documentation; workload,
  driver, `x64_perf.sh`, schema, source, tests, verifier files, shared docs,
  and coord gate/status files are unchanged. `table_alloc_loop.lua` SHA-256
  `11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`.
- **Build identity**: clean remote build from base `a2b7c0db` in workspace
  `luajit3_x64_bench_m9` with `.relver=1798374001` pinned inside the container,
  0 warnings/errors:
  `LuaJIT 2.1.1798374001 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/`,
  SHA-256
  `c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79`
  (matches lead/W3 M9 identity). Isolated reference clean build from
  `/workspace/luajit3/base` `b82d612f` in workspace
  `luajit3_x64_bench_m9_ref` (`.relver=1795877850`), 0 warnings/errors:
  `LuaJIT 2.1.1795877850`, SHA-256
  `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`.
  All remote commands used `owbuild.py` on the x64 Docker builder under
  `flock /workspace/luajit3/run.lock` with `timeout` inside remote commands;
  no local compile/test/benchmark, no CNB/tokens/push.
- **Host conditions**: shared 16-CPU x64 Docker host (not dedicated hardware);
  precheck load `0.01 0.26 0.32 1/306 21996` (before build/quick); timing
  before `0.50 0.37 0.35 1/311 25077`; timing after
  `0.43 0.37 0.35 1/310 28872`; no concurrent running container observed;
  only pre-existing exited containers `vk74-build`, `vk74-pkgs`, `sbe-build`,
  and `xenodochial_gagarin` were present and untouched. Timing is
  **low-load shared-host indicative only**.
- **Repo artifacts**: `v3/bench/results/x64_m9_quick.tsv`,
  `x64_m9_quick_summary.txt`, `x64_m9_timing.tsv`,
  `x64_m9_timing_summary.txt`, `x64_m9_meta.txt`, `x64_m9_digests.txt`.
  Logs only under `/workspace/luajit3/coord/x64/bench_logs/`:
  `m9_host_precheck.log`, `m9_ref_sync.log`, `m9_ref_build.log`,
  `m9_sync.log`, `m9_build.log`, `m9_quick.log`, `m9_standalone.log`,
  `m9_timing_host_before.log`, `m9_timing.log`,
  `m9_timing_host_after.log`, `m9_gate_probe.log`, `m9_probe.log`,
  `m9_checksums.log`, `m9_cleanup.log`.
- **Run counts matched pre-registered predictions**:
  `QUICK=1` + reference `runs=108 ok=64 skip=44 fail=0 scale=smoke repeat=1`,
  `RESULT=PASS`; `QUICK=0 REPEAT=3` + reference `runs=324 ok=192 skip=132
  fail=0 scale=timing repeat=3`, `RESULT=PASS`; every OK row `verify=ok`, all
  rows `rc=0`, no `FAIL` rows. Row-status counts:
  - quick: `cur.jit`/`cur.joff`/`ref.jit`/`ref.joff` 9 OK each;
    `cur.xi_interp.jit`/`.joff` and `cur.xi_jit.jit`/`.joff` 7 OK + 2 SKIP
    `unsupported_bytecode_opcode` each (`string_ops_loop`, `mixed_workload`);
    each `ref.xi_*` 9 SKIP `jit_xi_unavailable`.
  - timing: default/ref four modes 27 OK each; each `cur.xi_interp.*` and
    `cur.xi_jit.*` 21 OK + 6 SKIP `unsupported_bytecode_opcode`
    (`string_ops_loop`, `mixed_workload` × 3 repeats); each `ref.xi_*` 27 SKIP
    `jit_xi_unavailable`.
  - M9 delta vs G2d: exactly `+2 OK/-2 SKIP` quick (`62/46 -> 64/44`) and
    `+6 OK/-6 SKIP` timing (`186/138 -> 192/132`), from the two accepted
    `table_alloc_loop` `cur.xi_jit.jit`/`.joff` rows × repeats; the M8
    `table_alloc_loop` eligibility-literal reject is gone; `string_ops_loop`
    and `mixed_workload` remain honest rejects with unchanged reasons/statuses.
- **M9 table-allocation gate (`table_alloc_loop`, unchanged workload)**:
  - standalone default and `-joff` (`m9_standalone.log`): `n=1000` PASS
    checksum `1501500`, `n=200000` PASS checksum `299580`
    (`STANDALONE_RC=0,0,0,0`); driver rows exact all modes/repeats.
  - M2 `cur.xi_interp.jit` and `.joff`: `compiled=1 rejected=0 fallbacks=0
    midfallbacks=0 deopts=0 executed=1 reused=0`,
    `xi_insns=19016` smoke / `3800016` timing, deterministic identical both
    modes and all repeats; `.jit` default-JIT interaction has
    `jit_trace_aborts=0 jit_blacklisted=0 jit_penalties=0` with no default
    trace started (`jit_started=0 jit_compiled=0 trace_count=0`).
  - XI JIT `cur.xi_jit.jit`: `compile_attempts=1 rejections=0 trace_built=1
    trace_aborts=0 jit_on=1 jit_started=1 jit_compiled=1 jit_aborted=0
    blacklisted=0 penalties=0 jit_links_loop=1 jit_links_total=1
    trace_count=1 ir_instructions=32 mcode_bytes=410` all quick/timing
    repeats, exact checksums. Fresh read-only existing probe
    (`m9_gate_probe.log`) verifies gate points
    `0/3/9/15150/15453/15759/1501500/299580`, one loop-linked root trace
    `nins=32 nk=12 link=1 linktype=loop nexit=10 nsnap=10`, snapshot positions
    `6,6,7,9,10,12,16,6,6,16` with no PC5 snapshot, PC5 patch old low byte
    `0x55=85` (`BC_LOOP`) -> new `0x57=87` (`BC_JLOOP`) at
    `0xffffffff800a0355`/`0x10357`, forced-GC `trace=1 aborts=0`, guard-exit
    parity `trace=2 aborts=0`, no side trace/abort/blacklist/penalty. Per-row
    driver resets show `xi_insns=19016`/`3800016`; the probe's same-process
    cumulative n=200000 line `3819032 = 19016 + 3800016` is expected. Raw
    IR/snapshot/patch audit remains W3/lead-owned (`XI_SSA_M9_PROOF.md`).
  - XI JIT `cur.xi_jit.joff`: accepted compile `compile_attempts=1
    rejections=0 trace_built=0 trace_aborts=0` with all
    `jit_on/started/compiled/aborted/links/trace/ir/mcode=0` and exact
    checksums (no trace).
  - Default `cur.jit` retains `trace_count=1 ir_instructions=29
    mcode_bytes=138 jit_started=1 jit_compiled=1 jit_aborted=0
    blacklisted=0 penalties=0 jit_links_loop=1 jit_links_total=1` quick and
    timing; `cur.joff` all JIT counters zero; reference default rows exact.
- **Retained regressions (all checksums and accepted/no-trace rows exact)**:
  - M8 `call_helper_loop`: quick `46686` / timing `23316951`; M2 both modes
    zero fallback/midfallback/deopt `executed=1 xi_insns=26015/13000015`; XI
    JIT `.jit` `compile_attempts=1 rejections=0 trace_built=1 trace_aborts=0
    blacklisted=0 penalties=0 jit_links_loop=1 jit_links_total=1
    trace_count=1 ir_instructions=41 mcode_bytes=368` all repeats (W3/M8
    proof retains single loop-linked trace `nk=19 nexit=5`); `.joff` accepted
    no trace; default `cur.jit` `trace_count=2 ir=45 mcode=414` unchanged;
    `cur.joff` all JIT counters zero.
  - M7 `fallback_coercion`: quick `500500` / timing `249125`; M2 both modes
    zero fallback/midfallback/deopt `executed=1 xi_insns=10015/5000015`;
    default-JIT `aborts/blacklisted/penalties=0`; XI JIT `.jit` `attempts=1
    rejections=0 trace_built=1 trace_aborts=0 blacklisted=0 penalties=0
    links_loop=1 links_total=1 trace_count=1 ir=29 mcode=401`; `.joff`
    accepted no trace.
  - M6 `table_store_loop`: quick `49906` / timing `9999864`; M2 both modes
    zero fallback/midfallback/deopt `executed=1 xi_insns=16016/3200016`; XI
    JIT `.jit` `attempts=1 rejections=0 trace_built=1 trace_aborts=0
    blacklisted=0 penalties=0 links_loop=1 links_total=1 trace_count=1
    ir=37 mcode=313`; `.joff` accepted no trace.
  - M5/M4/M3 baseline: `numeric_loop` `1498497`/`992237507`
    (`xi_insns=15015/75000015`, XI JIT `ir=27 mcode=205`); `table_read_loop`
    `1001000`/`993000` (`10015/10000015`, `ir=27 mcode=260`);
    `branch_phi_loop` `1502500`/`2489500` (`21016/21000016`, `ir=21
    mcode=180`); all zero fallback/midfallback/deopt `executed=1`, single
    loop-linked accepted trace, `.joff` accepted no trace.
- **Honest rejects retained (no scope widening)**:
  - #5 `string_ops_loop`: default/ref exact `4893`/`688895`; M2 both modes
    `SKIP xi_rejected_unsupported_bytecode_opcode` (`compiled=0 rejected=1`);
    XI JIT both modes `SKIP xi_jit_rejected_unsupported_bytecode_opcode`
    (`attempts=1 rejections=1 trace_built=0 trace_aborts=0`), all fallback/
    deopt/trace/link/ir/mcode counters zero all quick/timing repeats.
  - `mixed_workload`: actual workload/oracle metadata checksums
    `10072` (n=200) / `5252381` (n=100000); the prompt's `5248381` is a digit
    transposition and the workload was not edited, and every OK row verifies
    `5252381` timing / `10072` smoke. Default/ref OK exact; `cur.jit` quick
    `trace_count=2 ir=74 mcode=878`, timing `trace_count=3 ir=116
    mcode=1403`, aborts/penalties=0; M2 both modes `SKIP
    xi_rejected_unsupported_bytecode_opcode` (`compiled=0 rejected=1`); XI JIT
    both modes `SKIP xi_jit_rejected_unsupported_bytecode_opcode`
    (`attempts=1 rejections=1 trace_built=0 trace_aborts=0`). Quick
    `cur.xi_jit.jit` SKIP row `trace_count=1 ir=8 mcode=103` and quick
    `cur.xi_interp.jit` SKIP row `1/8/103` are unchanged process-local residue
    with `trace_built=0`/no XI trace; timing repeats are all `0/0/0`.
  - `table_alloc_loop` is now accepted bounded #4 (above), no longer an
    honest reject; each `ref.xi_*` row remains honest `SKIP
    jit_xi_unavailable` with `-1` unavailable fields.
- **Default/reference unchanged vs M8**: 72 quick and 216 timing rows across
  the 8 non-M9-changed modes compare static fields (excluding timing/memory/
  engine-version): 0 drift; default/ref four modes 36 quick/108 timing also
  0 drift. Only `table_alloc_loop` `cur.xi_jit.jit`/`.joff` rows change
  SKIP->OK; all other status/checksum/expected/reason/static fields are
  identical to G2d.
- **Indicative `exec_wall_sec` min / median** (3 repeats, low-load shared
  host, seconds; **not** a speedup claim; `xi_interp`=`cur.xi_interp.jit`,
  `xi_jit`=`cur.xi_jit.jit`, plus `xi_jit_joff`=`cur.xi_jit.joff`):

  | workload | ref.jit | cur.jit | ref.joff | cur.joff | xi_interp | xi_jit | xi_jit_joff |
  |---|---:|---:|---:|---:|---:|---:|---:|
  | `numeric_loop` | 0.016295 / 0.016562 | 0.016305 / 0.016313 | 0.039865 / 0.039969 | 0.040011 / 0.040044 | 0.217217 / 0.217642 | 0.022613 / 0.022807 | 0.040017 / 0.040187 |
  | `table_read_loop` | 0.001142 / 0.001247 | 0.001161 / 0.001569 | 0.006419 / 0.006461 | 0.006771 / 0.006797 | 0.027193 / 0.027194 | 0.001163 / 0.001175 | 0.006300 / 0.006372 |
  | `fallback_coercion` | 0.005495 / 0.005519 | 0.004835 / 0.005267 | 0.008731 / 0.009070 | 0.009097 / 0.009116 | 0.018792 / 0.018818 | 0.004780 / 0.004797 | 0.009375 / 0.009439 |
  | `mixed_workload` | 0.009990 / 0.013511 | 0.009591 / 0.009777 | 0.013496 / 0.013572 | 0.014728 / 0.014799 | SKIP | SKIP | SKIP |
  | `branch_phi_loop` | 0.000735 / 0.000884 | 0.001293 / 0.001295 | 0.011530 / 0.012293 | 0.009916 / 0.013157 | 0.055591 / 0.055715 | 0.000736 / 0.000743 | 0.011077 / 0.011728 |
  | `table_store_loop` | 0.001938 / 0.001956 | 0.001849 / 0.001939 | 0.005652 / 0.005737 | 0.003120 / 0.005722 | 0.010872 / 0.013403 | 0.001068 / 0.001260 | 0.004605 / 0.005439 |
  | `table_alloc_loop` | 0.000348 / 0.000440 | 0.000488 / 0.000494 | 0.009479 / 0.011804 | 0.007922 / 0.011333 | 0.017063 / 0.017455 | 0.004930 / 0.007983 | 0.011494 / 0.012112 |
  | `call_helper_loop` | 0.001702 / 0.002120 | 0.002133 / 0.002137 | 0.009971 / 0.011151 | 0.013470 / 0.013799 | 0.068436 / 0.068770 | 0.001166 / 0.001169 | 0.012308 / 0.013343 |
  | `string_ops_loop` | 0.012531 / 0.013013 | 0.009595 / 0.011232 | 0.012415 / 0.012955 | 0.011842 / 0.012670 | SKIP | SKIP | SKIP |

  Shared-host values are noisy/indicative only (for example
  `table_alloc_loop` `cur.jit` `0.000488/0.000494` vs `ref.jit`
  `0.000348/0.000440`, and `cur.xi_jit.jit` `0.004930/0.007983` vs
  `cur.xi_interp.jit` `0.017063/0.017455`); no ratio is a speedup or default-
  promotion claim. Raw TSV/summary carry all repeats and CPU times.
- **Cleanup/checks**: `m9_cleanup.log` inspects all containers by Docker mount
  source (not names only) and processes by `/proc` cmdline, removes none
  (`NO_CONTAINERS_REMOVED`), and records
  `NO_RUNNING_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`,
  `NO_ALL_CONTAINERS_MOUNTED_ON_OUR_WORKSPACES`, `NO_MATCHING_PROCESSES`,
  `REMOTE_TMP_FILES=0`, `DOCKER_RUNNING_MATCHING=NONE`,
  `DOCKER_ALL_MATCHING=NONE`, `PS_MATCHING=NONE`, `CLEANUP_DONE`; pre-existing
  exited containers `vk74-build`, `vk74-pkgs`, `sbe-build`,
  `xenodochial_gagarin` remain untouched, and remote workspaces retain the
  built binaries for provenance with no tmp residue. Local checks after edits:
  `bash v3/scripts/doc_check.sh` -> `failures=0`/`DOC CHECK PASSED`,
  `git diff --check` clean, `sha256sum -c v3/bench/results/x64_m9_digests.txt`
  all OK, worktree clean; verified changed paths limited to
  `v3/bench/results/x64_m9_*` and `v3/docs/X64_BENCH_BASELINE.md`, with no
  source/test/workload/driver/schema/scripts/shared-docs changes.
- **Limits/non-claims**: shared low-load host with residual load, 3 repeats,
  microbenchmarks only; timing is indicative only; no speedup/C4/default-
  promotion/full-LuaJIT-3.0/unified-IR claim; W3 implementation verification
  is not applicable for this bench/docs-only follow-up (W3 M9 implementation
  proof remains `XI_SSA_M9_PROOF.md`); M9 slice is bounded #4 only, with
  general #2 helper-call/whole-call fallback-deopt, #5 string `CAT`/`LEN`, and
  #4-wide per-iteration allocation/GC escape remaining open; the bench driver
  verifies checksums/stats/trace counters only, not raw IR/guard/snapshot
  semantics (those remain W3/lead proof-owned).
