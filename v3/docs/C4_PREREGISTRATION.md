# C4 Pre-Registration — x64-only M9 bounded table-alloc candidate (FILLED, NOT RUN)

STATUS=FILLED_PREREG_NOT_RUN
SCOPE=x64 GC64 Linux only; this preregistration freezes the named bounded M9 candidate evidence contract before any C4 measurement run. No C4/C5 evidence has been gathered by this document.
PREREG_ID=X64-CP4-M9-TABLE-ALLOC-v1
C4=0
C5=0
DEFAULT_PROMOTION=0

## 1. Identity and named goal
- PREREG_ID: `X64-CP4-M9-TABLE-ALLOC-v1`
- NAMED_BLOCKER_GOAL: `#4` bounded local table allocation / fresh-`TNEW` loop slice (`table_alloc_loop`); deterministic blocker coverage and oracle parity gate, not a timing gate.
- OWNER_W2: W2 candidate owner; OWNER_W3: W3 independent verifier; OWNER_W1: W1 benchmark evidence owner; OWNER_W0: W0 governance/docs owner.
- BASELINE_COMMIT_TREE: M8 revision-2 frozen candidate `b9129a0827ade4ea739e86346712b29415dda8bf` / tree `199e57c13aed952736165257273e165326fdb275`; baseline manifest `v3/verify_m8/frozen_candidate.sha256` SHA-256 `aaaf2f736a5b2e3656dab98dbbaf3ea2c79bf9bf8474d9fd57379740e12e7da2`.
- REF_COMMIT_TREE: official LuaJIT 2.1 reference `b82d612fe6d4d9901e63cb9fb9d7ddd201b03180` / tree `08b6b9343928584ba1e650c3b56d0187a258ed05`.
- CANDIDATE_COMMIT_TREE_MANIFEST: frozen M9 candidate `bddb91d5a8564d6f7a1a071219d33ab090d0a456` / tree `e605ab9b9c1df94f765ccb109b88d6fd1d80e501` / manifest `v3/verify_m9/frozen_candidate.sha256` SHA-256 `8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0`.
- BINARIES: baseline `LuaJIT 2.1.1798373001` SHA-256 `f954e87ef9f2e51847fc742d47aa3f8396deafd2b232ac8cb81065d17d70d283`; ref `LuaJIT 2.1.1795877850` SHA-256 `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`; candidate `LuaJIT 2.1.1798374001` SHA-256 `c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79`.
- BUILD_METHOD: remote Docker `owbuild-builder:bookworm` clean build per `v3/docs/XI_SSA_M9_PROOF.md` and `v3/verify_m9/` exact-SHA procedure; candidate `.relver` pinned numeric `1798374001`; expected warnings/errors `0` (historical clean-build log `coord/x64/bench_logs/m9_build.log` SHA-256 `5259fb82534f2b19866d5b3d889baf2723d6e0f08e3037041cf9f63298e7313a` reports BUILD_RC=0, BUILD_WARN_LINES=0, BUILD_ERR_LINES=0, BUILD_ROLLING_LINES=0). Any C4 run must rebuild from the exact frozen candidate and require zero build warnings/errors and exact expected binary SHA-256.
- ALLOWED_SOURCE_SCOPE: exact frozen M9 candidate tree blobs and `v3/verify_m9/frozen_candidate.sha256` entries only; no source, test, workload, harness, oracle, manifest, or binary edits. Post-M9 correctness fixes or later integration trees are outside this named candidate scope.

## 2. Workload, harness, oracle
- WORKLOAD: `v3/bench/table_alloc_loop.lua` SHA-256 `11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`; smoke `n=1000`; timing/coverage `n=200000`; deterministic argument list `n`; no edits permitted.
- HARNESS_VERSION: driver `v3/bench/driver.lua` SHA-256 `43f02a7c543150bc00e717a5a19b379d794819dd778c73ce42f6fb61b7ac1fb3`; runner `v3/scripts/x64_perf.sh` SHA-256 `8fb4de38b40f766dd8a95693c7b086df191d5b578df08c3e5aa9f9da5f410641`; mode matrix `cur.jit`, `cur.joff`, `cur.xi_interp.jit`, `cur.xi_interp.joff`, `cur.xi_jit.jit`, `cur.xi_jit.joff`, `ref.jit`, `ref.joff`; reference XI rows are expected honest `SKIP jit_xi_unavailable`; env isolation `env LUA_PATH= LUA_INIT=`.
- ORACLE_IDENTITY: default and `-joff` exact checksums `n=1000 -> 1501500`, `n=200000 -> 299580`; gate points `n=0/1/2/100/101/102/1000/200000 -> 0/3/9/15150/15453/15759/1501500/299580`; oracle function is `(3 * (n * (n + 1) / 2)) % 1000000007`; normal run has no expected error/stack frame; default and `-joff` stdout must be byte-identical and reference checksums must equal candidate/reference outputs; exact output/line/stack digest is recorded in C4 raw evidence and any difference halts.
- EFFECT_ORACLE: deterministic effect-once/no-replay counters and trace/snapshot audit; M2 wrapper requires `xi_compiled=1`, `xi_rejected=0`, `xi_fallbacks=0`, `xi_midfallbacks=0`, `xi_deopts=0`, `xi_executed=1`, `xi_reused=0`, with deterministic `xi_insns=19016` at `n=1000` and `xi_insns=3800016` at `n=200000`; XI JIT requires `jit_compile_attempts=1`, `jit_compile_rejections=0`, `jit_trace_built=1`, `jit_trace_aborts=0`, `trace_count=1`, `jit_links_loop=1`, `ir_instructions=32`, `mcode_bytes=410`; independent trace audit expects `nk=12`, `nexit=10`, `nsnap=10`, exactly one loop-linked root trace, one bytecode patch `BC_LOOP(85)->BC_JLOOP(87)`, no side trace/abort/blacklist/penalty, and guard-exit materialization once with no replay; the raw trace dump and effect-counter evidence digest is recorded only at the C4 run and no digest is fabricated here; the workload checksum oracle above and raw effect counters are the required gates.
- FREEZE_RULE: workload, `n`, oracle, harness, modes, expected counters, and thresholds freeze at this prereg commit; any change requires a new preregistration commit before measurement.

## 3. Coverage counters (per mode/repeat; fail closed)
- INTERP (`cur.xi_interp.jit` and `cur.xi_interp.joff`): `xi_compiled=1`, `xi_rejected=0`, `xi_fallbacks=0`, `xi_midfallbacks=0`, `xi_deopts=0`, `xi_executed=1`, `xi_insns=19016` at `n=1000` / `3800016` at `n=200000`, `xi_reused=0`.
- JIT_TRACE (`cur.xi_jit.jit`): `compile_attempts=1`, `compile_rejections=0`, `trace_built=1`, `trace_aborts=0`, `trace_count=1`, `links_loop=1`, `ir_instructions=32`, `mcode_bytes=410`; `nk=12`, `nexit=10`, `nsnap=10` from the mandatory trace audit. For `cur.xi_jit.joff`: `compile_attempts=1`, `compile_rejections=0`, `trace_built=0`, `trace_aborts=0`, trace/link/ir/mcode all `0`.
- EFFECT_CALL_COUNTERS: TSV names `xi_compiled`, `xi_rejected`, `xi_fallbacks`, `xi_midfallbacks`, `xi_deopts`, `xi_executed`, `xi_insns`, `xi_reused`, `jit_compile_attempts`, `jit_compile_rejections`, `jit_trace_built`, `jit_trace_aborts`, `jit_on`, `jit_started`, `jit_compiled`, `jit_aborted`, `jit_blacklisted`, `jit_penalties`, `jit_links_loop`, `jit_links_total`, `trace_count`, `ir_instructions`, `mcode_bytes`; required no-replay values are exact `xi_fallbacks=0`, `xi_midfallbacks=0`, `xi_deopts=0`, `jit_compile_rejections=0`, `jit_trace_aborts=0`, `jit_links_loop=1`, `trace_count=1`.
- REQUIRED_COVERAGE: primary blocker counters `xi_compiled=1` and `jit_trace_built=1` with all zero-reject/fallback/deopt/abort counters above; every gate point and all modes fail closed; no new rejection or abort is allowed on guardrail workloads. Historical shared-host observations are not used for timing thresholds.

## 4. Quiet-host load protocol
- HOST: x64 GC64 Linux; dedicated host required or documented isolation proof (exclusive cpuset/cgroup and no concurrent build, test, container, benchmark, agent, or maintenance job); record arch, CPU model, cores, kernel, virtualization, and run ID.
- LOAD_EVIDENCE: raw host evidence before and after every warmup and every round: timestamp, run ID, loadavg (1/5/15), MemAvailable, CPU busy/residual noise, container/process inventory; raw paths/digests recorded under a C4 run-specific directory outside this prereg; no shared-host or indicative run satisfies C4.
- ADMISSIBILITY: max loadavg1 `<= 0.25`; min MemAvailable `>= 4 GiB`; no concurrent job; no missing raw evidence; any breach invalidates the whole round and forces a complete rerun; no post-hoc exclusion.
- RUN_PROTOCOL: warmups `2`; rounds `5`; repeats `3` per mode; interleaved/randomized mode order with fixed seed recorded in raw metadata; affinity/pinning `single CPU via taskset when permitted, otherwise documented no-pinning so timing remains descriptive only`; per-invocation timeout `60s`; clock source `CLOCK_MONOTONIC` (x64_perf `monotonic_ffi`).
- TIMING_DISCIPLINE: primary clock wall; no discard rule other than invalidating and rerunning a whole round on admissibility breach/timeout/crash; retain all valid runs including outliers; shared-host/indicative runs are not evidence.

## 5. Metrics, thresholds, reporting
- PRIMARY_METRIC: deterministic blocker coverage counters (exact values in section 3 and effect oracle in section 2), direction exact equality/reach required coverage, threshold pre-registered above, comparison baseline/ref/candidate. No timing threshold is set; timing is descriptive only and cannot promote C4 by itself.
- GUARDRAILS: oracle parity exact required (checksums, stdout byte identity, no unexpected error/line/stack); prior slices `numeric_loop 1498497/992237507`, `table_read_loop 1001000/993000`, `branch_phi_loop 1502500/2489500`, `table_store_loop 49906/9999864`, `fallback_coercion 500500/249125`, `call_helper_loop 46686/23316951`, `table_alloc_loop 1501500/299580`, honest rejects `string_ops_loop 4893/688895`, `mixed_workload 10072/5252381` (all mode rows unchanged for prior slices; `string_ops_loop`/`mixed_workload` keep honest `xi_rejected_unsupported_bytecode_opcode` disposition); fallback/abort no-regression `xi_rejected=0`, `xi_fallbacks=0`, `xi_midfallbacks=0`, `xi_deopts=0`, `jit_trace_aborts=0`; memory threshold peak RSS `<= 1.25x` baseline on the same host/round, with zero allocator/GC failure; mcode threshold `mcode_bytes=410`, `ir_instructions=32`, `nk=12`, `nexit=10`, `nsnap=10`; default/opt-out unchanged exact default and `-joff` rows vs historical baseline; C2/C3 gates required `doc_check.sh failures=0`, M9 manifest 23/23 (`checks=47/0`), source/docs audit `checks=148/0`, `xi_ssa_m9_diff` default/`-joff`, trace audit `checks=271/0`, IR metadata audit `checks=249/0`, pre-S2 `checks=67/0` and `261/0`, checkhook `runs=36 failures=0`/probe 8/8 exact, ASan/UBSan selected `138` invocations with zero failures and declared boundaries, repeat/stress/determinism gates, and remote cleanup proof.
- STATISTICAL_REPORTING: report all runs; per-mode count/min/median/max/spread and paired ratios descriptive only; raw TSV/log/meta/summary paths and SHA-256 digests; no selective deletion, no post-hoc threshold change, no claim beyond data.

## 6. Stop / halt criteria (any one halts promotion)
- oracle/checksum/error/line/stack mismatch or stdout default/`-joff` divergence.
- replay, duplicate effect, effect-order failure, or snapshot/guard materialization mismatch.
- manifest, candidate identity, source scope, binary SHA-256 mismatch, build warning/error, or rolling version marker.
- load threshold breach, missing host evidence, concurrent job, timeout, crash, or unsanitized crash.
- ASan/UBSan/checkhook/fuzz/regression failure or missing required C2/C3 gate.
- primary coverage threshold missed or any guardrail regression; timing-only improvement without primary/guardrail satisfaction does not promote.
On halt: keep feature opt-in; C4 stays 0; C5 stays 0; preserve raw evidence; return to plan; do not weaken the gate after seeing results.

## 7. Verifier sign-off (all required; no self-certification)
- W2_CANDIDATE_SIGN: `PENDING`
- W3_INDEPENDENT_SIGN: `PENDING`
- W1_EVIDENCE_SIGN: `PENDING`
- W0_GOVERNANCE_SIGN: `PENDING`
- LEAD_APPROVAL: `PENDING`

## 8. Explicit anti-claims
- Not C4/C5/default promotion unless every gate is satisfied and later lead-approved; this preregistration is not evidence and has not been run.
- No performance/speedup claim from shared-host, prior, or incomplete data; no unified IR/VM, full LuaJIT 3.0, DynASM/recorder retirement, zero-warmup, or "far less fallback" claim.
- No general #2 call-frame/deopt, general #4 allocation/GC-escape, or #5 CAT/LEN completion claim.
- No strict-zero-UB, hook-aware XI mcode, selfhost ASan, or ARM64/RV64/selfhost/Platform extension claim.
- C4 and C5 remain 0 until this prereg is fully satisfied and lead-approved. `STATUS=FILLED_PREREG_NOT_RUN`.

## 9. Prior-Evidence Disclosure
Before this preregistration, W1 ran shared-host x64 benchmark/timing observations on 2026-12-28T12:34:28Z on OWRT shared x64 Docker host (16 CPUs, not dedicated hardware). Those runs are recorded in `v3/bench/results/x64_m9_*` and `coord/x64/bench_logs/m9_*` (SHA-256 list below) and include historical functional/coverage observations for the frozen M9 candidate. They are indicative/non-evidence for C4: not made on a dedicated quiet host, not run under this preregistration's quiet-host protocol, and **none were used to set any timing threshold** or C4/C5 claim. The primary thresholds above are deterministic coverage, oracle, and prior-slice gates from the frozen candidate proof/workload contract, not shared-host timing. The template rule requires preregistration before a C4 run; no C4 run has occurred, and C4=0/C5=0 remain.

## 10. Provenance and evidence digests
- FILL_BASE: commit `19843606212218317049265e9df2b5173f847103` / tree `b23f17357bef7adbcdc4243f4b3303121a5aaa9f`; branch `v3/x64-cp4-prereg`; coord deliverable copy `/workspace/luajit3/coord/x64/cp4_preregistration.md`; fill date `2026-12-28`; commit SHA recorded in coord report and git log.
- PRIOR_TEMPLATE: `/workspace/luajit3/coord/x64/c4_preregistration_template.md` SHA-256 `9cf1c307c1f7d81b72679c0642c293a946b4265ad5d9bcb9340b7b19f802bd0b`.
- EVIDENCE_DIGESTS (all files referenced above):
  - `v3/docs/XI_SSA_M8_PROOF.md`: `0142759b20b9bc88885d33280b67cf11b1b9ea1fcacb8ca818f0b2d3e9bd70aa`
  - `v3/verify_m8/frozen_candidate.sha256`: `aaaf2f736a5b2e3656dab98dbbaf3ea2c79bf9bf8474d9fd57379740e12e7da2`
  - `v3/docs/XI_SSA_M9_PROOF.md`: `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962`
  - `v3/verify_m9/frozen_candidate.sha256`: `8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0`
  - `v3/verify_m9/gate_values.txt`: `59ce73579e4c90c6e145192e5a470662137d197e59ce8c13b43e0e67561b7a51`
  - `v3/bench/table_alloc_loop.lua`: `11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`
  - `v3/bench/driver.lua`: `43f02a7c543150bc00e717a5a19b379d794819dd778c73ce42f6fb61b7ac1fb3`
  - `v3/scripts/x64_perf.sh`: `8fb4de38b40f766dd8a95693c7b086df191d5b578df08c3e5aa9f9da5f410641`
  - `v3/bench/results/x64_m9_meta.txt`: `ee45370cdefe41648bb454f446f4b22aec40d09fd87b370dc77ab618a178d75b`
  - `v3/bench/results/x64_m9_quick.tsv`: `6cbeb1a49a88f788a217928d39f52e4b5c8ce8a7c5709084dd06aa9fb0dcde64`
  - `v3/bench/results/x64_m9_timing.tsv`: `079a53ddbda23e31e7ff343a266939ea462030a37aca081ae0bf7383219f085f`
  - `v3/bench/results/x64_m9_quick_summary.txt`: `df2d83e5f4c075f35db5f458b1c85b5acc9040d636a66793df201933f9fbc44d`
  - `v3/bench/results/x64_m9_timing_summary.txt`: `3bb498b145f2d453fc06276920d25331f94255d4f9306b857141f0e139725313`
  - `v3/bench/results/x64_m9_digests.txt`: `b6b7757949314a6f2584390c1174d7572cffc0a1b35fc4e8d2c0d9190aa20585`
  - `coord/x64/bench_logs/m9_build.log`: `5259fb82534f2b19866d5b3d889baf2723d6e0f08e3037041cf9f63298e7313a`
  - `coord/x64/bench_logs/m9_ref_build.log`: `e88143589ef0d4053de5e96f409b70708efc304e37e1d9c89aa8076b90148fe1`
  - `coord/x64/bench_logs/m9_standalone.log`: `eafbb73f5288b3ccc8d46152da924855a79b80d85e3ae8330eef1d7d21bc1ff7`
  - `coord/x64/bench_logs/m9_probe.log`: `b3a8498f122d848f0db7db351f7e821af541b4b5daf22f8b8f8315da44e260b0`
  - `coord/x64/bench_logs/m9_gate_probe.log`: `6bde1cd2f526558f5bfcea185733e29b3e8420f22428e242ec7f1d7d5fea1766`
  - `coord/x64/bench_logs/m9_host_precheck.log`: `37806ac9f20a9197dfde7730b799776b97a04e2c88519f56c2e2501c8c7c6060`
  - `coord/x64/bench_logs/m9_timing_host_before.log`: `2a5d27a2801a1a3c289bea2155a6823fc70d2673cb6ed6f6155e1b377e4fb1bc`
  - `coord/x64/bench_logs/m9_timing_host_after.log`: `8e261d7b6f7311ae3a2da397da8c547a7fd562890e097eb5e53948788fbe8592`
  - `coord/x64/bench_logs/m9_cleanup.log`: `648822524daebdc766294a50a47f5a66af01671e63342c3ec82fcf0298b220b5`
  - `coord/x64/m9_verify_logs/26_remote_rebuild_core.log`: `d125c5ed9dd25a450552901b3abc614bcc0aefcc0c89a865c4817f3789cc22a8`
  - `coord/x64/m9_verify_logs/27_remote_verify_core.log`: `f0eaa6a446c004f43c5c1726843f73a722a85c5a89b77e9c7e47ea465cedcaaf`
  - `coord/x64/m9_verify_logs/33_remote_asan.log`: `aa1230ce9d483997923c772260a7c56b86b51196654d6db300a5f7e3978c002b`
  - `coord/x64/m9_verify_logs/34_remote_checkhook.log`: `ec8de44da8214c0f4ba7412947e99dda4f9bc52f25bf13123522e8dda86637e6`
  - `coord/x64/m9_verify_logs/35_remote_cleanup_proof.log`: `677557ce7435896e8ffab554f5aecda2078737fc4392a836efbb5b0e8e468a7a`
- DOC_CHECK_RC=0 (verified by running `bash v3/scripts/doc_check.sh` on the prereg branch after filling; output ended `doc_check: failures=0` / `DOC CHECK PASSED`; doc_check does not verify this new doc and is left unmodified)
- DOC_CHECK_NOTE=doc_check.sh was not modified; it passes existing checks only and does not yet include `C4_PREREGISTRATION.md` in REQUIRED_DOCS (recorded as a governance/doc-coverage gap for follow-up, not weakened here).
- TIMESTAMP_UTC=2026-12-28 (fill turn; raw run timestamps listed in prior evidence files above)
END_STATUS=FILLED_PREREG_NOT_RUN
STATUS=FILLED_PREREG_NOT_RUN
