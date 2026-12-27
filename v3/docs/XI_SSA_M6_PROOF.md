# XI-SSA M6 independent verification proof (prep scaffold; PENDING candidate)

Status: **READY_FOR_FROZEN_CANDIDATE** — verifier-only preparation complete;
no frozen W2 candidate SHA has been supplied and no remote verification claim
is made yet. All result fields below remain placeholders until lead freezes the
W2 candidate and W3 runs the independent remote checks on that exact SHA.

- M6 slice: effect-safe raw table-store loops (`TSETV`/`TSETS`/`TSETB`) in the
  single natural loop, opt-in `xi.jit.compile(fn)` bridge (G2 slice from the
  C1 blocker ranking).
- Base integration commit: `44839d58d8d644355ab3d70155ec5b1a0aa6fd6a`
  (plan reference `v3-integ` `d8a7880a`; M5 frozen candidate `0768bdbf`;
  W1b C1 evidence `82174ad3`).
- Verifier worktree/branch: `/workspace/luajit3/wt_x64_m6_verify`,
  `v3/x64-m6-verify`.
- Frozen W2 candidate SHA: `<PENDING_FROZEN_W2_CANDIDATE_SHA>`
- Frozen candidate manifest: `v3/verify_m6/frozen_candidate.sha256`
  (currently `<PENDING_FREEZE>` placeholders; W3 fills exact hashes for the 9
  core implementation paths and required candidate test/doc from the
  lead-frozen W2 commit before remote verification; fail-closed until then.
  Shared count docs that W3 updates for the combined tree are audited from the
  frozen W2 commit diff and are not hashed against post-merge verifier edits).
- Lead approval of plan/contract: 2026-12-27 (`coord/x64/m6_plan.md` §Lead
  approval).

## 1. Pre-registered M6 gate (before any implementation)

Recorded from `v3/docs/X64_BENCH_BASELINE.md` / `v3/bench/results/x64_c1_*`
(M5 baseline `0768bdbf`, `bench_n = 200000`, expected checksum `9999864`):

- `table_store_loop`, `cur.xi_jit.jit`: `compile_attempts=1`,
  `compile_rejections=1`, `trace_built=0`, `trace_aborts=0`, SKIP with
  `XI IR is not eligible for M5 branch/PHI loop JIT`.
- `table_store_loop`, `cur.xi_jit.joff`: same compile rejection; M2
  `cur.xi_interp` accepts with zero fallbacks and exact checksum, but no XI
  trace.
- Existing accepted shapes (`numeric_loop`, `table_read_loop`,
  `branch_phi_loop`) build loop traces and match checksums. `fallback_coercion`
  remains accepted with its existing M2 fallback/deopt and XI trace-abort
  behavior (not promised to improve in M6). `table_alloc_loop`,
  `call_helper_loop`, `string_ops_loop`, and `mixed_workload` remain honest
  rejects for their non-store blockers.

**M6 gate (no threshold relaxation after results):**

1. `table_store_loop` at `n=200000` (and smoke `n=1000`, expected `49906`)
   must execute with exact checksum `9999864` in original/default bytecode,
   `-joff`, XI JIT, and (where applicable) M2 sides, with unchanged function
   bytecode/dump.
2. `cur.xi_jit.jit` row must move from compile reject to accepted XI JIT:
   `compile_attempts=1`, `compile_rejections=0`, `trace_built>=1`,
   `trace_aborts=0` for this deterministic shape, one loop-linked root trace,
   `BC_LOOP(85)->BC_JLOOP(87)` patch, and the existing raw/store IR/snapshot
   audit must prove guard-before-effect ordering. A documented clean no-trace
   alone is **not** sufficient for this deterministic benchmark shape; if the
   shape cannot build a sound trace, freeze the slice.
3. `cur.xi_jit.joff` row must move from compile reject to accepted compile
   (`compile_rejections=0`) with `trace_built=0`, no trace/side-trace, and
   exact checksum; default bytecode and default JIT semantics stay unchanged.
4. `numeric_loop`, `table_read_loop`, `branch_phi_loop`, and
   `fallback_coercion` keep exact differential checksums and no new
   abort/post-effect failures; `mixed_workload` must remain correctly rejected
   (it is lowerer-rejected at `CAT`/`LEN` before eligibility, so M6 does **not**
   claim a measured reason change for it); `table_alloc_loop`,
   `call_helper_loop`, and `string_ops_loop` remain rejected.
5. The implementation-owned M6 suite, existing M0–M5 implementation tests,
   M0–M2/preload diffs, full regression expectations, stress, and doc checks
   must pass as specified in §6. W3 independently re-runs the gate and probes
   the frozen SHA; no performance claim unless a later quiet-host C1/C4 run
   supports it.

If this gate cannot be demonstrated, follow the Freeze rule: stop and freeze
the slice rather than widening to calls/strings/allocations or adding another
closed template.

## Active M6 API and rejection contract

- `expected a Lua function` (unchanged for non-Lua/absent input)
- `JIT compiler not available` (when JIT is unavailable)
- `prototype has unsupported flags for M6 JIT`
- `XI IR is not eligible for M6 table-store loop JIT`
- Accepted shape: outside-loop raw table bases (parameter `XI_PREQ_TAB` or
  local `TNEW`/`TDUP` plus outside-loop `MOV`/aliases), raw stores in the body
  only (`TSETV` numeric key forms + numeric/boolean/nil scalar value; `TSETS`
  constant string key + scalar value; `TSETB` byte key + scalar value),
  sequential/conditional stores, M4 reads of the same outside table, no table
  PHIs/loop-carried tables, no table/GCV value stores, no dynamic key
  expressions, no alloc/call/upvalue/string ops in the loop.
- Unchanged `LXIR_VERSION=4`, `XIB1` format 2, loop flags only
  `XI_LOOP_SIMPLE=1u` / `XI_LOOP_BODY_CFG=2u`; eligibility remains transient
  `XI_F_JIT_ELIGIBLE`, recomputed on lower/preload and never serialized.
- Per-effect safety contract: trace build is effect-free; source-PC snapshot
  and all guards (entry typed `SLOAD`, metatable-null `FLOAD TAB_META` + `EQ`,
  base type, key/value/old-value/shape guards) are emitted before
  `ASTORE`/`HSTORE`/`NEWREF`/`TBAR`/nomm `FSTORE`; guard exits before a store
  resume at the store PC (effect not yet applied); guard exits after a
  completed store resume strictly after the store PC (or at the next-iteration
  entry PC for loop stop); no snapshot at patched `BC_JLOOP`; completed
  effects remain exactly once, no whole-call restart, no side traces; official
  recorder/GC barrier/growth paths only.

## Scope and honesty limitations

- Verification target is remote x64 Linux only; arm64 and rv64 are not
  independently runtime-verified by M6.
- M6 is an opt-in closed slice, not default promotion, not full LuaJIT 3.0,
  not a unified VM, and not a performance claim. No speedup, full-compat,
  zero-warmup, zero-bytecode, or strict zero-UB claim is made.
- M6 does not add calls, allocations, string operations, table values, or GCV
  value stores inside traced loops; `mixed_workload` remains lowerer-rejected.
- Verifier-owned historical M3/M4/M5 diff tests were lifted only for M6 active
  diagnostics and newly accepted store/table shapes, preserving exact
  differentials and `-joff` output consistency; historical M5 proof remains as
  recorded history.

## Verifier artifacts (prep ownership)

- `test/v3/xi_ssa_m6_diff.lua` — independent deterministic differential,
  effect-safety, mutation, lifecycle, GC/metatable/OOM, rejected-matrix and
  seeded fuzz harness (mode-balanced checks; stdout must match byte-for-byte in
  default and `-joff`).
- `v3/verify_m6/trace_audit.lua` — independent root-trace, IR allowlist,
  guard-before-effect, effect-chain, exact snapshot PC, growth/TBAR/FSTORE,
  metatable, guard-exit, GC, and lifecycle audit (strict traces for
  deterministic store fixtures).
- `v3/verify_m6/ir_metadata_audit.lua` — independent canonical XIB1 format
  2/LXIR v4 parser, metadata/store operands, round-trip/preload, CRC/length and
  negative metadata mutation audit.
- `v3/verify_m6/source_docs_audit.sh` — fail-closed manifest identity, unchanged
  core hashes, official hook/API/no-bypass source audit, M6 diagnostics/doc
  honesty, and verifier artifact presence.
- `v3/verify_m6/frozen_candidate.sha256` / `frozen_candidate_paths.txt` —
  fail-closed candidate manifest placeholders and allowed-path policy.
- Remote scripts: `remote_build.sh`, `remote_candidate.sh`, `remote_aux.sh`,
  `remote_probe.sh`, `remote_verify_core.sh`, `remote_repeat.sh`,
  `remote_determinism.sh`, `remote_stress.sh`, `probe_trace.lua`.
- Lifted verifier-owned historical diffs: `test/v3/xi_ssa_m3_diff.lua`,
  `test/v3/xi_ssa_m4_diff.lua`, `test/v3/xi_ssa_m5_diff.lua`.
- Shared current-tree doc count updates: `v3/README.md`,
  `v3/docs/CI_GATE.md`, `v3/scripts/README.md`, `v3/docs/V3_DESIGN.md`,
  `v3/docs/V3_STATUS.md`, `README.md` (final combined candidate+verifier tree
  counts: 62 scripts / xi 16 / quick 60 / default 124 invocations / ASan
  selector 63 files x2 = 126).

## Planned verification matrix and commands (after lead supplies frozen SHA)

All remote build/test commands must use the unique remote x64 workspace
`luajit3_x64_m6_verify` via `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py`,
under shared `flock /workspace/luajit3/run.lock`, with `timeout` inside remote
commands; cleanup and verify no matching containers; no credentials output.
Exact sync/build orchestration logs go to
`/workspace/luajit3/coord/x64/m6_verify_logs/`.

| Stage | Planned check | Command (inside remote workspace) | Result placeholder |
|---|---|---|---|
| 0 | Frozen identity/manifest hashes | `sha256sum -c` against `v3/verify_m6/frozen_candidate.sha256` (after W3 fills exact hashes) | `<PENDING>` |
| 1 | Clean x64 build + binary/hash identity | `bash v3/verify_m6/remote_build.sh` | `<PENDING>` |
| 2 | Candidate selftest + M0–M6 implementation tests default/`-joff` | `bash v3/verify_m6/remote_candidate.sh` | `<PENDING>` |
| 3 | Raw trace/snapshot probe + smoke | `bash v3/verify_m6/remote_probe.sh` | `<PENDING>` |
| 4 | Independent diffs M0–M6 default/`-joff` with cross-mode stdout SHA equality, M6 trace/IR/source audits, M5 audit regression | `bash v3/verify_m6/remote_verify_core.sh` | `<PENDING>` |
| 5 | Auxiliary doc_check/platform/seed/full `run.sh` | `bash v3/verify_m6/remote_aux.sh` | `<PENDING>` |
| 6 | Repeat stability (M6 diff 5x, M5 diff 3x, trace 5x, IR 3x, per-mode SHA) | `bash v3/verify_m6/remote_repeat.sh` | `<PENDING>` |
| 7 | Fresh-process determinism: M6 impl suite 300 default/50 `-joff`, 5 full `run.sh` passes (62 scripts, 124 headers each) | `bash v3/verify_m6/remote_determinism.sh` | `<PENDING>` |
| 8 | Fresh-process verifier stress (M3/M4/M5/M6 diffs, trace, IR) | `bash v3/verify_m6/remote_stress.sh` | `<PENDING>` |
| 9 | ASan/UBSan selector expected 63 files x2 = 126, tolerate recoverable UBSan lines, 0 ASan/LSan | `bash v3/scripts/asan.sh` (remote selector configured as in prior M5 run) | `<PENDING>` |
| 10 | Cleanup/container check | remote cleanup + `NO_MATCHING_CONTAINERS` | `<PENDING>` |

## Required evidence placeholders (to be filled after remote run)

| Evidence | Placeholder |
|---|---|
| Frozen W2 candidate commit / tree clean | `<PENDING>` |
| Binary SHA-256 / `LuaJIT` version | `<PENDING>` |
| Candidate test default/`-joff` checks/SHAs | `<PENDING>` |
| `test/v3/xi_ssa_m6_diff.lua` default and `-joff` checks/lines/SHAs | `<PENDING>` |
| M6 trace audit checks/failures | `<PENDING>` |
| M6 IR metadata audit checks/failures | `<PENDING>` |
| M6 source/docs audit checks/failures | `<PENDING>` |
| M3/M4/M5 lifted diff checks/SHAs default/`-joff` | `<PENDING>` |
| M0/M1/M2/preload diff checks/failures | `<PENDING>` |
| `table_store_loop` gate checksums/stats/patch/trace | `<PENDING>` |
| `doc_check.sh` / platform policy / seed check | `<PENDING>` |
| Full `run.sh` invocations/headers | `<PENDING>` |
| Repeat, determinism (300/50 + 5 `run.sh`), stress totals | `<PENDING>` |
| ASan/UBSan selector result | `<PENDING>` |
| Final verdict | `<PENDING_FROZEN_CANDIDATE_VERIFICATION>` |

## Contract gaps / ambiguities tracked before freeze

1. Exact frozen candidate manifest paths beyond the required 9 source files,
   `test/v3/xi_ssa_m6.lua`, and `v3/docs/XI_SSA_M6.md` (for example
   synchronized candidate-only M0–M5 tests) will be filled from the actual
   frozen W2 commit; shared count docs updated by W3 for the combined tree are
   audited from the frozen candidate diff and excluded from the post-merge hash
   manifest so frozen hashes stay exact. `frozen_candidate_paths.txt` accepts
   only candidate-owned paths.
2. W2 eligibility/provenance rejection category for each rejected store shape
   must be either the exact M6 eligibility message or the documented lowerer
   error; M6 diff asserts exact M6 wording for verified-IR rejection shapes
   and exact lowerer wording for bytecode/lowerer rejects (`unsupported
   bytecode opcode`, prototype flags, etc.).
3. Public behavior of outside-local table reads (`TNEW`/`TDUP` + reads without
   stores) is widened by M6 and lifted in the historical M3 diff; all non-store
   table-read and branch coverage is retained.
4. Remote x64 run and final lead gate remain pending until the lead supplies
   the frozen W2 SHA and explicitly authorizes verification; no default
   promotion, performance, arm64/rv64, or full-3.0 claim is made here.
