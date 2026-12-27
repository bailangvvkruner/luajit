# XI-SSA M6 independent verification proof

Status: **PASS** — independent W3 verification of the lead-frozen W2 candidate
is complete on remote x64 Linux. No implementation defect was found; the
candidate tree was not modified by W3.

## Identity and manifest

- M6 slice: effect-safe raw table-store loops (`TSETV`/`TSETS`/`TSETB`) in the
  single natural loop, opt-in `xi.jit.compile(fn)` bridge (G2 slice).
- Base integration commit: `44839d58d8d644355ab3d70155ec5b1a0aa6fd6a`
  (plan reference `v3-integ` `d8a7880a`; M5 frozen candidate `0768bdbf`;
  W1b C1 evidence `82174ad3`).
- Frozen W2 candidate commit: `8d9f006a4365eedaa07d0b7314f9560e1e7aafd1`
  (`feat(xi): implement M6 raw table-store loop JIT slice`), lead-frozen W2
  worktree clean at that SHA.
- Verifier worktree/branch: `/workspace/luajit3/wt_x64_m6_verify`,
  `v3/x64-m6-verify`.
- Verifier preparation commit: `2a50b8ccfcfee88f26929932a9e62a913ab35294`.
  Candidate integration merge (parents `2a50b8cc` and `8d9f006a`):
  `79788b3a`; follow-up verifier-only commits `02b10054`, `c22c425f`,
  `9ae2c391`, `e59a4318`.
- Verification code/audit/script commit used for final remote runs:
  `f62a126f73d2b159877fa93d458e171e7164cd50` (`test(v3): make M6 harness
  hotcount and trace audit deterministic`). The final branch commit records
  this proof/track update and has `f62a126f` as its parent.
- Frozen candidate manifest: `v3/verify_m6/frozen_candidate.sha256`, 18 exact
  SHA-256 entries covering the 9 core implementation paths, 4 candidate tests
  (`xi_ssa_m3/m4/m5/m6.lua`), 4 candidate docs (`XI_SSA_M3/M4/M5/M6.md`), and
  `v3/scripts/doc_check.sh`; manifest file SHA-256
  `074055cc031958d43ce07986ffd61c71ad04fc7a8727da15a64db399988aeff0`.
  `sha256sum -c` reports all 18 OK and the fail-closed source/docs audit
  passes 127/0. Shared count docs updated by W3 for the combined tree are
  audited from the frozen W2 diff and intentionally excluded from the
  post-merge manifest; verifier-owned paths are forbidden.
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
  Transient `XI_F_M6_PARAM_STORE=2u` is runtime-only, never serialized,
  rejected by M2 entry fallback before effect, and recomputed on preload.
- Per-effect safety contract: trace build is effect-free; source-PC snapshot
  and all guards (entry typed `SLOAD`, metatable-null `FLOAD TAB_META` + `EQ`,
  base type, key/value/old-value/shape guards) are emitted before
  `ASTORE`/`HSTORE`/`NEWREF`/`TBAR`/nomm `FSTORE`; guard exits before a store
  resume at the store PC (effect not yet applied); guard exits after a
  completed store resume strictly after the store PC (or at the next-iteration
  entry PC for loop stop); no snapshot at patched `BC_JLOOP`; completed
  effects remain exactly once, no whole-call restart, no side traces; official
  recorder/GC barrier/growth paths only.
- Observed exact rejection/verifier messages on the frozen candidate:
  `header_short_circuit_store` -> exact M6 eligibility error;
  `mixed_workload` -> lowerer `unsupported bytecode opcode` (before
  eligibility, matching the plan's no-reason-change note);
  `store_base_tget_result` -> `XI verify failed: table store base is not a
  local table`. Independent reject matrix also covers call/alloc/string/
  length/dynamic-key/table-PHI/nested-loop/return/upvalue/global/vararg/child
  protos with exact M6 or prototype-flag errors. Post-loop field-return
  fixtures (`return s,t.x`) were observed to clean-reject with the M6 error;
  verifier fixtures use accepted `return s,t` shapes and this boundary is
  recorded as observed behavior, not a defect or weakened check.

## Verifier final results (remote x64 Linux, exact frozen candidate binary)

Remote build/test commands used unique workspace `luajit3_x64_m6_verify` via
`/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py`, shared
`flock /workspace/luajit3/run.lock`, and in-command `timeout`; no credentials
were printed; no push/merge/upstream/CNB was performed. All logs are under
`/workspace/luajit3/coord/x64/m6_verify_logs/`.

### Identity/build/probe

- Final clean remote identity build (`04_remote_sync_clean_relver.log`,
  `05_remote_build_relver.log`): `RELVER=1798371001`, `BUILD_RC=0`,
  0 warning/error/rolling lines; `LuaJIT 2.1.1798371001`; binary
  `src/luajit` SHA-256
  `874eec82fd0ec8b3311115c69e13c0a27cc28e27e3d10fe946b4612fddcbbd71`,
  exactly matching the candidate's claimed identity; all 9 core file hashes
  match the frozen manifest; `LXIR_VERSION=4u`, `XI_SER_FORMAT=2u`.
  (Earlier prep-relver build log `03_remote_build.log` is history only and
  superseded by `05_remote_build_relver.log`.)
- Candidate baseline suite (`06_remote_candidate.log`): `SELFTEST true`; M0,
  M1, M2, preload (`XI SSA PRELOAD TESTS PASSED`), M3, M4, M5, M6 candidate
  tests all PASS in default and `-joff` modes, every `RC=0`.
- Independent raw probe (`07_remote_probe.log`): `PROBE_RC=0`,
  `TRACE 1 STATS 1 0 1 0`, `CHECKSUM 49906 9999864`, `TI nexit 7`,
  `TI nk 15`, `TI link 1`, `TI nins 43`, `TI linktype loop`,
  `NINS 43 NEXIT 7`, `PATCH 6 ...`, `BC 9 60 / BC 10 56`,
  `SNAPS 0:7 1:9 2:10 3:14 4:7 5:9 6:14`, and direct n=1000 checksum 49906.

### Independent core, auxiliary, repeat, determinism, stress, sanitizer

| Stage | Command/log | Final result |
|---|---|---|
| Core diffs/audits | `40_remote_verify_core_final.log` (`remote_verify_core.sh`, `CORE_RC=0`) | `PASS xi_m6_verify_core failures=0` |
| M0/M1/M2/preload diffs | same core log | `xi_ssa_diff` 13410 checks/0 failures, SHA `8ddc0c7e50fa40c8dd7a6f59f6f7fd888a3f5bfd8dffc4566ba203066e2cf83d`; M1 8442/0 SHA `d52b1497e82e6cc253c91c96a696b26610b40c0707ab87a125a93e30f1c6ef50`; M2 5262/0 SHA `9f8b9ee2a744207756620449402ba887f18f6afbafbb100a0a0c11e6ccb1e7af`; preload 1131/0 SHA `638b8846b8a262d172f96fe9c7627aa6cbc99aaa56bc054f98a499dba1611824` (default = `-joff` stdout SHA) |
| Lifted M3/M4/M5 diffs | same core log | M3 926/0 SHA `980174e598ec035fabf07602a95a190c46d041eb1cc31c14949e7094d5e7d3bc`; M4 2045/0 SHA `371496b1b27d26e6a71952912fb365a26827a827f1cf6e7ed8b708a0412cb315`; M5 1928/0 SHA `434d165e16636512570c91cc60e18c05f34b30af78a57cd28d3a54c9a1dc5f01`; each default = `-joff` SHA |
| Independent M6 diff | same core log (and status `39`) | default and `-joff` `PASS xi_ssa_m6_diff checks=1359 failures=0`, 209 lines, identical stdout SHA `12df8a6798d0455209593d48f3711b1569c6f565c55d9d32f4ed55c53ce22901`; fuzz `seed=20261227 cycles=36 fail=0 checksum=726394553`; gate line `GATE table_store_loop attempts=1 rejections=0 stats_contract=ok checksum=9999864` |
| Independent M6 trace audit | core log/status `39` | `PASS xi_m6_trace_audit checks=1739 failures=0`, stdout SHA `47dd44329c0caa633fbb3c2021b50f5c25551e8522db640e14b3698c7598fdbf`; 100/100 fresh-process stress runs identical |
| Independent M6 IR metadata audit | core log | `PASS xi_m6_ir_metadata_audit checks=429 failures=0`; 20/20 stress SHA `2e5733cec7c0c9512cfd172668b8026d73568c829d9920d5dfac19353d13c82a` |
| Source/docs audit + M5 regressions | core log | M6 `PASS xi_m6_source_docs_audit checks=127 failures=0`; M5 trace 904/0 SHA `d4a7e64fe34a8c439ec55e080d67143a4224919d29f9177372690299b9f0ce5d`; M5 IR 163/0 SHA `2cee808a02e2565293833b951d1412c11820e5ad29f655c79df563bee7ba0b19` |
| Auxiliary gate/doc/seed/full suite | `41_remote_aux_final.log` (`remote_aux.sh`, `AUX_RC=0`) | `doc_check: failures=0` / `DOC CHECK PASSED`, `DOC_CHECK_RC=0`, tree counts 62 scripts/16 xi/60 quick and ASan selector 63 files/126 invocations; `platform policy tests: pass=72 fail=0`, `PLATFORM_RC=0`; `SEED_CHECK_RC=0`; full `run.sh` `RUNSH_RC=0`, 124 `== test/v3/...` invocation headers (62 scripts x2), all pass |
| Repeat stability | `42_remote_repeat_final.log` (`REPEAT_RC=0`) | M6 diff 5/5 default + 5/5 `-joff` rc=0 SHA `12df8a...`; M5 diff 3/3 default + 3/3 `-joff` rc=0 SHA `434d165...`; M6 trace 5/5 rc=0 checks=1739; M6 IR 3/3 rc=0 checks=429; `PASS xi_m6_repeat_runs failures=0`; no drift |
| Fresh-process determinism | `43_remote_determinism_final.log` (`DET_RC=0`) | candidate `test/v3/xi_ssa_m6.lua`: 300/300 default + 50/50 `-joff`, SHA `140aeba2e726a7909abb9e9b48ca5f02e162e9031061ba844217cf036f3eda95`; 5 full `run.sh` passes each 124 headers/0 failure lines; `DET_TOTAL_TESTS_AND_PASSES impl_runs=350 runsh_runs=5 failures=0`; `PASS xi_m6_determinism_gate failures=0` |
| Fresh-process stress | `39_remote_stress_final_pass.log` (`STRESS_RC=0`) | `M3_DEF=200 JOFF=20; M4=200/20; M5=100/20; M6=100/20; TR=100; IR=20`: all 0 failures, stable SHAs matching core; `STRESS_TOTAL runs=840 failures=0`; `PASS xi_m6_fresh_process_stress failures=0` |
| ASan/UBSan selector | `44_remote_asan_ubsan_final.log` (`ASAN_RC=0`) | independent sanitizer build (38s, version `1798371001`); selector 63 test files x 2 modes = 126 invocations, 126 PASS, 0 ASan/LSan failures; M6 implementation and diff both PASS default/`-joff` with recoverable UBSan counts (39/7 and 38/7); selfhost ASan/UBSan PASS; 2575 recoverable UBSan diagnostic lines tolerated (`V3_ASAN_STRICT_UB=0`); `ASAN/UBSAN CHECKS PASSED`. Strict zero-UB is not claimed. |

### M6 gate evidence

- `table_store_loop` exact results: n=0 -> 0, n=1 -> 7, n=2 -> 21, n=100
  -> 5050, n=1000 -> 49906, n=200000 -> 9999864. Default strict `run_shape`
  accepts compile and builds exactly one root loop trace with
  `trace_built=1`, `trace_aborts=0`, one `BC_LOOP(85)->BC_JLOOP(87)` patch,
  one compiled root trace, linktype `loop`, unchanged string.dump/XI dump;
  `-joff` accepts compile with `trace_built=0`, no trace, unchanged bytecode/
  dump, exact checksums. Trace audit independently verifies allowed IR, meta
  and guard ordering, snapshot PCs, loop link, and zero side traces. This
  satisfies the pre-registered gate: a clean no-trace alone was not accepted.
- Existing workloads under independent M6 diff `reg_*`: `numeric_loop`,
  `table_read_loop`, `branch_phi_loop` exact formula differentials and strict
  root loop traces; `fallback_coercion` exact formula differentials with
  trace-or-clean preservation (M2 fallback/deopt behavior preserved). Candidate
  suite also runs all four bench shapes. `mixed_workload` rejected with
  lowerer `unsupported bytecode opcode` before eligibility; call/alloc/string
  shapes remain rejected (independent reject matrix and candidate M6 suite).
- Metatable/`__newindex` call-count fixtures: `missing_fn_rawset` 1 call,
  `existing_key_bypass` 0, `missing_fn_error` 1 with exact error,
  `missing_fn_noop` 3, `chain_newindex` 1; non-table base errors match oracle;
  GC weak-key live/dead checks pass; allocator-limit OOM yields catchable
  `not enough memory`, completed writes form exact 1..256 prefix, limit
  restored, no whole-call replay; line hook/flush/rebuild/global flush/
  serialization/preload/negative CRC/flag/fingerprint rejects pass.

### Verifier harness corrections during final verification

Several verifier-owned harness issues were found and fixed without touching
any candidate file or weakening a contract:

1. M3 lifted diff local `jit_on` was nil; gate/reg compiled deltas included
   JIT compilation of helper functions. Fixed by defining `jit_on` from
   `jit.mod.status()` and marking helpers `jit.off` before measurements.
2. M6 diff callback/warm hot counters shared the global 64-slot hashed hot
   count with fresh helper closures/loops, occasionally delaying/preventing
   trace attachment or compiling a helper return trace. Fixed in verifier
   files only with wrapper-only fresh-argument trigger windows, JIT-off helper
   closures, and exact helper isolation; all 100/100 default and 20/20 `-joff`
   stress runs then passed with stable output.
3. Trace audit adjusted to real official IR shapes: allowed `IR_RENAME` and
   `FREF`, scanned effect chains per linear region around `IR_LOOP`, included
   `FREF` in effect ops, handled preheader+loop occurrences of the same store,
   and aggregated IR/snapshot check counts so stdout check count is independent
   of valid array-vs-hash trace shape; inline sort comparator/nested helper
   prototypes isolated from standard JIT. Final audit is deterministic
   1739/0 over 150 runs and stress 100/100.
4. Fixtures adjusted to accepted shapes (`return s,t` rather than post-loop
   field returns; `n=1` warm calls where missing-key/NEWREF growth shape was
   intended; exact metamethod call counts). No candidate implementation defect
   was found; candidate source/tests/docs were never edited by W3 after freeze.

## Scope and honesty limitations

- Verification target is remote x64 Linux only; arm64 and rv64 are not
  independently runtime-verified by M6.
- M6 is an opt-in closed slice, not default promotion, not full LuaJIT 3.0,
  not a unified VM, and not a performance claim. No speedup, full-compat,
  zero-warmup, zero-bytecode, or strict zero-UB claim is made.
- M6 does not add calls, allocations, string operations, table values, or GCV
  value stores inside traced loops; `mixed_workload` remains lowerer-rejected
  before eligibility.
- Verifier-owned historical M3/M4/M5 diff tests were lifted only for M6 active
  diagnostics and newly accepted store/table shapes, preserving exact
  differentials and `-joff` output consistency; historical M5 proof remains as
  recorded history.
- Only verifier-owned files were changed after the frozen candidate merge:
  `test/v3/xi_ssa_m6_diff.lua`, `v3/verify_m6/*`,
  `v3/docs/XI_SSA_M6_PROOF.md`, lifted `test/v3/xi_ssa_m3/m4/m5_diff.lua`,
  verifier-side doc counts, and `coord/x64/m6_verify_track.md`/logs.

## Verifier artifacts and final logs

- `test/v3/xi_ssa_m6_diff.lua` — independent deterministic differential,
  effect-safety, mutation, lifecycle, GC/metatable/OOM, rejected-matrix and
  seeded fuzz harness.
- `v3/verify_m6/trace_audit.lua` — independent root-trace, IR allowlist,
  guard-before-effect, effect-chain, exact snapshot PC, growth/TBAR/FSTORE,
  metatable, guard-exit, GC, and lifecycle audit.
- `v3/verify_m6/ir_metadata_audit.lua` — independent XIB1 format 2/LXIR v4
  parser, metadata/operand/store-PC, round-trip/preload, CRC/length and
  negative mutation audit.
- `v3/verify_m6/source_docs_audit.sh` — fail-closed manifest identity,
  unchanged core hashes, official hook/API/no-bypass source audit, M6
  diagnostics/doc honesty and verifier artifact presence.
- `v3/verify_m6/frozen_candidate.sha256` / `frozen_candidate_paths.txt` —
  18-entry frozen manifest and allowed/forbidden path policy.
- Remote scripts: `remote_build.sh`, `remote_candidate.sh`, `remote_aux.sh`,
  `remote_probe.sh`, `remote_verify_core.sh`, `remote_repeat.sh`,
  `remote_determinism.sh`, `remote_stress.sh`, `probe_trace.lua`.
- Lifted verifier-owned historical diffs: `test/v3/xi_ssa_m3_diff.lua`,
  `test/v3/xi_ssa_m4_diff.lua`, `test/v3/xi_ssa_m5_diff.lua`.
- Shared combined-tree doc count updates: `v3/README.md`,
  `v3/docs/CI_GATE.md`, `v3/scripts/README.md`, `v3/docs/V3_DESIGN.md`,
  `v3/docs/V3_STATUS.md`, `README.md` (62 scripts / 16 xi / 60 quick / 124
  default invocations / ASan selector 63 files x2 = 126).
- Final logs in `/workspace/luajit3/coord/x64/m6_verify_logs/`:
  `04_remote_sync_clean_relver.log`, `05_remote_build_relver.log`,
  `06_remote_candidate.log`, `07_remote_probe.log`,
  `39_remote_stress_final_pass.log`, `40_remote_verify_core_final.log`,
  `41_remote_aux_final.log`, `42_remote_repeat_final.log`,
  `43_remote_determinism_final.log`, `44_remote_asan_ubsan_final.log`,
  `46_remote_cleanup_check.log` (`NO_MATCHING_CONTAINERS`,
  `NO_MATCHING_PROCESSES`).
  Earlier numbered logs are preserved as honest diagnostic history of
  verifier harness fixes; they do not contain candidate implementation
  failures.

## Final verdict

**STATUS=PASS** for frozen W2 candidate
`8d9f006a4365eedaa07d0b7314f9560e1e7aafd1` on remote x64 Linux, with all
pre-registered gate, independent differential/audit, stress, determinism,
sanitizer, and auxiliary checks passing on the exact frozen candidate bytes.
No implementation defect was found and no candidate files were edited.
