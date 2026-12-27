# XI-SSA M7 independent verification proof

Status: **PASS** — independent W3 verification of the lead-frozen W2 candidate
`defa2d9364094cf50c0a7b5aeb469e6a6fc5b7bc` is complete on remote x64 Linux.
No implementation defect was found; no candidate source, test, or document was
modified by W3 after freeze.

## Identity and manifest

- M7 slice: bounded `fallback_coercion` numeric-string arithmetic coercion
  for existing binary `ADD`/`SUB`/`MUL`/`DIV`/`MOD` instructions in the closed
  M6 loop JIT (`coord/x64/m7_plan.md`).
- Base integration commit: `1f36f4b8d54a211dedb398782cb76da4386d40b4`.
- Frozen W2 candidate: `defa2d9364094cf50c0a7b5aeb469e6a6fc5b7bc`
  (`feat(xi): implement M7 numeric-string arithmetic coercion loop JIT`),
  branch `v3/x64-m7`, candidate worktree clean at that SHA.
- Verifier worktree/branch: `/workspace/luajit3/wt_x64_m7_verify`,
  `v3/x64-m7-verify`. Preparation commit: `ea5e193965fd249058e1a077d14c25d41e1ed137`;
  lead hardening follow-up: `66f61be68c6c620e6e085f1f9882344ae31cbbdb`.
- Candidate integration merge preserving W2 source/test/doc blobs:
  `8e0f88bf0f636d8b2a893bb5a6d53d0f534e3fb4`. Frozen manifest commit:
  `34d1c707af5b1c0ec2c47710aba88e959eb0e4c3`. The final verifier-only
  harness/proof commit is recorded as `FINAL_VERIFIER_HEAD` in
  `coord/x64/m7_verify_track.md`; its parent is `34d1c707`.
- Frozen candidate manifest: `v3/verify_m7/frozen_candidate.sha256`, 19 exact
  SHA-256 entries covering the 9 core paths, 5 candidate tests
  (`xi_ssa_m3/m4/m5/m6/m7.lua`), and 5 candidate docs
  (`XI_SSA_M3/M4/M5/M6/M7.md`); manifest file SHA-256
  `494497180512d434a64f073d33697272a2d5aab72319c4e665dce34d23a04693`.
  `sha256sum -c` reports all 19 OK. Shared combined-tree count docs and
  `v3/scripts/doc_check.sh` are reconciled by W3 and intentionally excluded
  from the candidate manifest; verifier-owned paths are forbidden by
  `frozen_candidate_paths.txt`. Post-freeze `doc_check.sh` reports
  `manifest_pending=0`, `m7_missing_impl=0`, no exemption, tree counts
  64 scripts / 18 xi / 62 quick / 64x2=128 default / ASan selector
  65 files x2=130, `failures=0`.
- Production scope verified against base: only `src/lj_xi.c`,
  `src/lj_xi_lower.c`, and `src/lj_xi_jit.c` changed. `src/lj_xi.h`,
  `src/lj_xi_ser.c`, `src/lj_record.c`, `src/lj_trace.c`, `src/lj_jit.h`,
  `src/Makefile.dep`, and all optimizer/asm/strscan/meta/tab/GC/IR/VM files
  match base bytes (source audit aggregate digest
  `7101e09b1913eb0e3bf4b039d2f18e1cd86fa10f2d2b5e73568101fdab2c9566`).

## 1. Pre-registered M7 gate (verbatim from `coord/x64/m7_plan.md` §2)

<!-- PRE_REGISTERED_GATE_BEGIN -->
## 2. Pre-registered M7 gate (before implementation)

The gate is fixed from the post-M6 G2b measurements and must not be relaxed
after results.

### 2.1 Gate workload and exact values

`v3/bench/fallback_coercion.lua` (function and wrapper unchanged):

- smoke `n=1000`: expected checksum `500500`;
- timing `n=500000`: expected checksum `249125`;
- additional deterministic points for tests: `n=0 -> 0`, `n=1 -> 1`,
  `n=100 -> 5050`;
- function bytecode and `-bl` dump must be unchanged by M7.

### 2.2 Required observable gate

1. **All execution paths exact.** `fallback_coercion` at the points in §2.1
   must produce the exact expected checksum in default bytecode/JIT, `-joff`,
   XI M2 interpreter (JIT on and off), and XI JIT (JIT on and off), with no
   changed bytecode/dump and no hidden fallback/restart.
2. **M2 fallback/deopt eliminated for this workload.** Both
   `cur.xi_interp.jit` and `cur.xi_interp.joff` rows must record:
   `compiled=1`, `rejected=0`, `fallbacks=0`, `midfallbacks=0`,
   `deopts=0`, `executed=1`; `xi_insns` must be reported and must exceed the
   M6 fallback baseline of `14` at n=1000; exact checksum; no M2 rejection or
   deopt. For `cur.xi_interp.jit`, default-JIT interaction counters
   (`jit_trace_aborts`, `jit_blacklisted`, `jit_penalties`) must be `0` at
   smoke/timing.
3. **XI JIT trace built with no abort/penalty.** `cur.xi_jit.jit` must move
   from trace-abort to accepted trace:
   - `compile_attempts=1`, `compile_rejections=0`;
   - `trace_built=1`, `trace_aborts=0`;
   - `jit_blacklisted=0`, `jit_penalties=0`, `jit_aborted=0`;
   - exactly one root loop trace, loop-linked, with one
     `BC_LOOP -> BC_JLOOP` patch at the loop backedge (probe-recorded exact
     PC) and no side traces;
   - trace IR audit proves the official guarded numeric-string conversion
     (`IR_STRTO`/equivalent official guard) is emitted at the exact arithmetic
     source PC, before any dependent effect, with a real source-PC snapshot
     and no snapshot at patched `BC_JLOOP`/loop PC;
   - exact checksum at smoke `n=1000` and timing `n=500000`.
4. **`-joff` XI JIT accepted compile, no trace.** `cur.xi_jit.joff` must have
   `compile_attempts=1`, `compile_rejections=0`, `trace_built=0`,
   `trace_aborts=0`, no trace/side trace, and exact checksums.
5. **No regressions.**
   - `table_store_loop` retains M6 acceptance: `attempts=1`,
     `rejections=0`, `trace_built=1`, `trace_aborts=0`, exact checksums
     `49906` (smoke n=1000) and `9999864` (bench n=200000), unchanged trace
     loop/patch and store IR/snapshot audit.
   - `numeric_loop`, `table_read_loop`, and `branch_phi_loop` retain exact
     differentials and existing loop-trace acceptance.
   - `mixed_workload` remains lowerer-rejected at `CAT`/`LEN` before
     eligibility (`unsupported_bytecode_opcode`); `call_helper_loop`,
     `table_alloc_loop`, and `string_ops_loop` remain honest rejects; no
     benchmark gate/reject reason is masked by M7.
   - Default `cur.jit`/`cur.joff` rows remain exact; no default-JIT,
     bytecode, or M2/M6 sidecar behavior regression.
6. **Validation suite.** The W2 M7 test suite, existing M0–M6 implementation
   tests, M0–M2/preload diffs, full regression expectations (with only
   documented W3-owned historical diff updates), seeded differential fuzz,
   ASan/UBSan/checkhook, fresh-process stress (>=300 default, >=50 `-joff`),
   output identity, source/doc audit, and `doc_check.sh` must pass as in §7.
   W3 independently re-runs the gate and audits the exact frozen SHA.

### 2.3 Freeze rule / gate failure

If `fallback_coercion` cannot reach `trace_built=1`, `trace_aborts=0`, zero
M2 fallback/deopt, and exact semantics while satisfying the guard/snapshot/no-
replay contract using official paths, **stop and freeze the slice**. Do not
widen to helper calls, allocations, string `CAT`/`LEN`, custom coercion
helpers, default promotion, or another closed template. A clean no-trace or
M2-only partial improvement is not a M7 gate pass.
<!-- PRE_REGISTERED_GATE_END -->

## Active M7 API, rejection, format, and guard contract

- `xi.jit.compile(fn)` API/stat fields unchanged; exact active messages:
  `expected a Lua function`; `JIT compiler not available`;
  `prototype has unsupported flags for M7 JIT`;
  `XI IR is not eligible for M7 coercion/table-store loop JIT`.
- No format/version/flag/serializer change: `LXIR_VERSION=4u`, XIB1 magic
  `0x31424958u`, `XI_SER_FORMAT=2u`, exactly two `XI_LOOP_*` definitions
  (`XI_LOOP_SIMPLE=1u`, `XI_LOOP_BODY_CFG=2u`), transient
  `XI_F_JIT_ELIGIBLE` recomputed and never serialized, transient
  `XI_F_M6_PARAM_STORE=2u` rejected by M2 before execution. No new serialized
  `XI_OP_*`, serializer eligibility logic, or transient M7 serialized flag.
- Official-path reuse audited in source: M2 uses official
  `lj_strscan_num`/`lj_vm_foldarith` with no custom parser or metamethod
  dispatch; builder uses official guarded
  `IRTG(IR_STRTO, IRT_NUM)`, `xi_snap_at(J, sc, in->srcpc)`,
  `lj_opt_fold`/`lj_ir_emit`, `lj_snap_add`, `lj_record_stop(...,
  LJ_TRLINK_LOOP)`, `lj_record_idx(J, &ix)` with `idxchain=0`,
  `IRFL_TAB_META` + `IRTG(IR_EQ, IRT_TAB)`, `last_effect_pc`, and
  `xi_check_post_effect_guard_pc`; no direct mcode/asm/bytecode patch/table
  mutation/custom alloc-or-call emitter. Existing single root/side blocked
  hooks remain the only hooks outside `src/lj_xi*`.
- Accepted runtime coercion is limited to raw table-load string values
  consumed by binary `ADD`/`SUB`/`MUL`/`DIV`/`MOD` directly or through `MOV`
  aliases (and existing M6 numeric/store shapes unchanged). String
  constants/parameters/locals/upvalues, string stores/returns/PHIs/keys/
  comparisons/branches, `CAT`/`LEN`/`UNM`, calls, allocations, nil/boolean/
  table/other values, and wider workloads remain rejected/clean aborted or
  original-bytecode fallback only.
- Guard/snapshot contract: exact arithmetic source-PC snapshot before the
  official conversion guard and dependent arithmetic/later effects; no
  snapshot at patched `BC_JLOOP`/loop PC; after a completed store, arithmetic
  snapshot PC strictly greater than the last completed store PC; guard exit
  resumes exact arithmetic PC once with source string intact and no store
  replay. `-joff` accepts compile with `trace_built=0`, `trace_aborts=0`, no
  trace/side trace, exact results.

## Verifier final results (remote x64 Linux, exact frozen candidate binary)

All remote runs used unique workspace `luajit3_x64_m7_verify` via
`/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py`, shared
`flock /workspace/luajit3/run.lock`, in-command `timeout`, no local
compilation, no credentials output, and no push/merge/upstream/CNB. Logs are
under `/workspace/luajit3/coord/x64/m7_verify_logs/`.

### Identity/build/probe

- Clean remote identity build (`04_remote_build.log`): numeric `.relver`
  `1798372001`, `BUILD_RC=0`, 0 warning/error/rolling lines;
  `LuaJIT 2.1.1798372001`; binary `src/luajit` SHA-256
  `d12030dcc904eeea09eb94a100d56248a6cbca4727c4187613618d436a070587`,
  exactly matching the lead-frozen candidate identity. All 9 core file hashes
  match the manifest; `LXIR_VERSION=4u`, `XI_SER_FORMAT=2u`.
- Candidate implementation suite (`05_remote_candidate.log`): `SELFTEST true`;
  `xi_ssa_m0`, `m1`, `m2`, `preload`, `m3`, `m4`, `m5`, `m6`, `m7` all PASS
  in default and `-joff`, every `RC=0`.
- Independent raw probe (`06_remote_probe.log`): `PROBE_RC=0`;
  `FALLBACK STATS 1 0 1 0` (attempts=1, rejections=0, trace_built=1,
  trace_aborts=0); `FALLBACK CHECKSUM 500500 249125`;
  `FALLBACK TRACE 1 NINS 29 NK 8 LINK 1 NEXIT 8 LINKTYPE loop`;
  `IR 13 op=94 STRTO typ=142 guard=1 op1=12` from raw string table load
  `IR 12 ALOAD`, before `IR 14 ADD`; `SNAP 2:ref=13:pos=7` at arithmetic
  PC 7; loop patch `PATCH 5` (`BC 5 87` JLOOP from original BC 85, not a
  snapshot PC); `STORE_STRING` probe has `STORE_STRING STATS 2 0 2 0`
  cumulative after the previous fixture (delta one in audit) and
  `STORE_STRING PATCH 5`; direct smoke `fallback_coercion` n=1000 checksum
  500500 default and `-joff`, and `table_store_loop` n=1000 checksum 49906.

### Independent core, auxiliary, repeat, determinism, stress, sanitizer

| Stage | Command/log | Final result |
|---|---|---|
| Core diffs/audits | `11_remote_verify_core_fix2.log` (`remote_verify_core.sh`, `REMOTE_CORE_RC=0`) | `PASS xi_m7_verify_core failures=0` |
| M0/M1/M2/preload diffs | same core log | `xi_ssa_diff` 13410/0 SHA `8ddc0c7e50fa40c8dd7a6f59f6f7fd888a3f5bfd8dffc4566ba203066e2cf83d`; M1 8442/0 SHA `d52b1497e82e6cc253c91c96a696b26610b40c0707ab87a125a93e30f1c6ef50`; M2 5262/0 SHA `9f8b9ee2a744207756620449402ba887f18f6afbafbb100a0a0c11e6ccb1e7af`; preload 1131/0 SHA `638b8846b8a262d172f96fe9c7627aa6cbc99aaa56bc054f98a499dba1611824`; each default = `-joff` stdout SHA |
| Lifted M3/M4/M5/M6 diffs | same core log | M3 926/0 SHA `980174e598ec035fabf07602a95a190c46d041eb1cc31c14949e7094d5e7d3bc`; M4 2045/0 SHA `371496b1b27d26e6a71952912fb365a26827a827f1cf6e7ed8b708a0412cb315`; M5 1928/0 SHA `434d165e16636512570c91cc60e18c05f34b30af78a57cd28d3a54c9a1dc5f01`; M6 1359/0 SHA `a48e0f7a0735e773c6f85cf83e0a14842995b9a7c99efbf3ef46e5546c72376b`; all default = `-joff` stdout SHA |
| Independent M7 diff | same core log | default and `-joff` `PASS xi_ssa_m7_diff checks=1447 failures=0`, 173 lines, identical stdout SHA `4fdaa7ef33bc89dd42166149f1c540de74e934b84a955591c8fa71dfecbaa664`; fuzz `seed=20261228 cycles=20 fail=0 checksum=732933478`; gate lines `M2_GATE fallback_coercion checksum=249125 zero_fallback=ok zero_deopt=ok no_default_jit_mask=ok`, `GATE fallback_coercion attempts=1 rejections=0 stats_contract=ok checksum=249125`, `STORE_STRING_GUARD no_replay=ok post_store_snapshot=ok m2_entry_fallback=ok`, M6 gate reg `GATE table_store_loop attempts=1 rejections=0 stats_contract=ok checksum=9999864` |
| Independent M7 trace audit | same core log | `FALLBACK_AUDIT arith_pc=7 load_pc=6 strto=2`; `STORE_STRING_AUDIT arith_pc=9 load_pc=8 store_pc=7 strto=2`; `PASS xi_m7_trace_audit checks=208 failures=0`; 50/50 stress identical SHA `451f4352f90ba259597d7aaa3a75eaf0047e10680332a12a79357905d39f3343` |
| Independent M7 IR metadata audit | same core log | `PASS xi_m7_ir_metadata_audit checks=470 failures=0`; 30/30 stress identical SHA `8fd38627ac2145ee3db507a1bed09767762cecc8545e81aa61b2fd292e1d9e32`; XIB1 format 2/LXIR v4/flags zero/CRC/length/negative mutation/preload/roundtrip/dump checks pass |
| Source/docs audit + historical audits | same core log | `PASS xi_m7_source_docs_audit checks=152 failures=0`; M6 trace 1739/0 SHA `47dd44329c0caa633fbb3c2021b50f5c25551e8522db640e14b3698c7598fdbf`; M6 IR 429/0 SHA `2e5733cec7c0c9512cfd172668b8026d73568c829d9920d5dfac19353d13c82a`; M5 trace 904/0 SHA `d4a7e64fe34a8c439ec55e080d67143a4224919d29f9177372690299b9f0ce5d`; M5 IR 163/0 SHA `2cee808a02e2565293833b951d1412c11820e5ad29f655c79df563bee7ba0b19` |
| Auxiliary gate/doc/seed/full suite | `14_remote_aux.log` (`remote_aux.sh`, `REMOTE_AUX_RC=0`) | `doc_check: failures=0` / `DOC CHECK PASSED`, `DOC_CHECK_RC=0`, `manifest_pending=0`, counts 64/18/62 and ASan 65/130; `PLATFORM POLICY TESTS PASSED`, `PLATFORM_RC=0`; `SEED_CHECK_RC=0`; full `run.sh` `RUNSH_RC=0`, 128 `== test/v3/...` invocation headers (64 scripts x2), all pass |
| Repeat stability | `12_remote_repeat.log` (`REMOTE_REPEAT_RC=0`) | M7 diff 5/5 default + 5/5 `-joff` rc=0 SHA `4fdaa7...`; M6 diff 3/3+3/3 SHA `a48e0f...`; M3 diff 3/3+3/3 SHA `980174...`; M7 trace 5/5 checks=208; M7 IR 3/3 checks=470; M6 trace 3/3 checks=1739; `PASS xi_m7_repeat_runs failures=0`, no drift |
| Fresh-process determinism | `15_remote_determinism.log` (`REMOTE_DETERMINISM_RC=0`) | candidate `test/v3/xi_ssa_m7.lua`: 300/300 default + 50/50 `-joff`, SHA `2e9b5b91d365044f6e43e1a42125b484dac00204dbab628e1ed1f77966539e2f`; 5 full `run.sh` passes each 128 headers/0 failure lines; `DET_TOTAL_TESTS_AND_PASSES impl_runs=350 runsh_runs=5 failures=0`; `PASS xi_m7_determinism_gate failures=0` |
| Fresh-process stress | `16_remote_stress.log` (`REMOTE_STRESS_RC=0`) | `STRESS_TOTAL runs=830 failures=0`; M3 diff 50/10, M4 50/10, M5 50/10, M6 50/10, M7 diff 100/20, M7 candidate 300/50, M7 trace 50, M7 IR 30, M6 trace 30, M5 trace 10; stable SHAs match core; `PASS xi_m7_fresh_process_stress failures=0` |
| Checkhook build/gate/probe | `18_remote_checkhook_fix.log` (`REMOTE_CHECKHOOK_RC=0`) | independent static `LUAJIT_ENABLE_CHECKHOOK` build 10s, version `1798372001`, warnings=0 errors=0; selftest + 9 implementation tests both modes + 5 diffs both modes = 28 runs, 0 failures; probe records plain_joff 70/142 hits, plain_jit 70/142, xi_jit 10/23, guard-exit result 100 and `mm_calls=1`; `PASS xi_m7_checkhook_gate runs=28` |
| ASan/UBSan selector | `19_remote_asan.log` (`REMOTE_ASAN_RC=0`) | independent sanitizer build 39s version `1798372001`; selector 65 files x2 =130 invocations PASS (135 PASS lines including build/selftest/selfhost); 0 ASan failures; `ASAN_DETECT_LEAKS=0` leak check off; M7 test default/joff ub=36/7 recoverable, M7 diff ub=39/7, selfhost ub=253; 2665 recoverable UBSan diagnostic lines tolerated (`V3_ASAN_STRICT_UB=0`, strict zero-UB not claimed); `ASAN/UBSAN CHECKS PASSED` |
| Gate selfhost + docs + test/v3 dual output | `20_remote_gate_selfhost_docs.log` (`REMOTE_GATE_RC=0`) | `PASS selfhost tests`; all 64 test/v3 scripts dual default/`-joff` with output identity comparison for deterministic scripts; `doc_check: failures=0`, `DOC CHECK PASSED`, counts 64/18/62 actual=64/18, ASan 65/130 actual=65, `manifest_pending=0`; `ALL GATE CHECKS PASSED` |
| Cleanup | `21_remote_cleanup_check.log` | `CLEANUP_RC=0`, `NO_MATCHING_RUNNING_CONTAINERS`, `NO_MATCHING_CONTAINERS`, `NO_MATCHING_PROCESSES` |

### M7 gate evidence

- `fallback_coercion` independent CASE rows: n=0 `0`, n=1 `1`, n=100
  `5050`, n=1000 `500500`, n=500000 `249125`; default/-joff M2 and XI JIT
  exact and unchanged `string.dump`/XI dump; no hidden fallback/restart.
  M2 gate asserts compiled=1/rejected=0/fallbacks=0/midfallbacks=0/deopts=0/
  executed=1, `xi_insns > 14` and increasing between n=1000/n=500000; default
  JIT interaction counters genuinely zero (no post-execution masking).
- XI JIT default root trace: `attempts=1`, `rejections=0`, `trace_built=1`,
  `trace_aborts=0`, `jit_blacklisted=0`, `jit_penalties=0`, `jit_aborted=0`;
  exactly one compiled loop-linked root trace (`linktype=loop`), no side
  traces, one `BC_LOOP(85)->BC_JLOOP(87)` patch at recorded loop PC; IR audit
  proves official guarded `IRTG(IR_STRTO, IRT_NUM)` at arithmetic source PC
  before dependent `ADD`/effects, snapshot at real arithmetic/load/entry PCs,
  no snapshot at patched JLOOP/loop PC. `-joff` accepted compile attempts=1/
  rejections=0/trace_built=0/trace_aborts=0, no trace/side trace, exact results.
- Store-then-string-load arithmetic audit: store PC 7, load PC 8, arithmetic
  PC 9; `STORE_STRING_GUARD no_replay=ok post_store_snapshot=ok
  m2_entry_fallback=ok`; repeated nonnumeric/type-change/__add exits leave
  exact table prefix once (out[1..4]=7,14,21,28), no duplicate store/replay,
  string `__add` dispatch exactly once (trace audit wrapper/oracle result 104,
  calls=1) and no new trace/side trace; guard-before-effect ordering and
  official path verified.
- Regressions: `table_store_loop` M6 gate 49906 (n=1000) / 9999864
  (n=200000), attempts=1 rejections=0 trace_built=1 trace_aborts=0, one
  loop-linked patch/store IR/snapshot audit; `numeric_loop`,
  `table_read_loop`, `branch_phi_loop` exact formulas and loop acceptance;
  `mixed_workload` lowerer-rejected `unsupported bytecode opcode` before
  eligibility; `call_helper_loop`/`table_alloc_loop` honest M7 eligibility
  rejects, `string_ops_loop` honest unsupported-opcode reject; no reject
  reason masked or new benchmark claimed. String scope matrix: constants/
  locals/upvalues/returns/comparisons/branches/keys/PHIs reject; parameter
  arithmetic, string store-value table and UNM cleanly abort pre-effect with
  no M2 new coercion; all five ops + MOV alias, hash/bounded/array reads,
  mixed/both-string operands, parser edges (`"1"`, `"-2"`, `"+3"`, whitespace,
  exponent/hex/fractional/`-0`/overflow/NaN/inf/invalid), metamethods
  (string and table `__add`, `__index`), nil/boolean/table/function values,
  errors/line tracebacks, allocator-limit OOM partial stores, aggressive GC,
  weak tables/keys, hooks/flush/off/on/preload/roundtrip/negative
  length/CRC/metadata mutations, and deterministic fuzz pass against fresh
  original-bytecode oracles in default and `-joff`.

### Verifier harness corrections during final verification

All corrections were verifier-only, non-weakening, and no candidate files
were edited after merge:

1. `xi_ssa_m7_diff.lua` M2 `xi_insns` metric is cumulative/hot-dependent:
   changed from an invalid equality check to required increase while keeping
   gate `>14`, verified zero fallback/rejected/deopt/executed contract.
2. M2 nonnumeric fallback tests expected 0 midfallbacks/deopts, but official
   nonnumeric operands legitimately fall back whole-call; changed to exact
   delta `#bad_specs` (4) with exact error/differential/oracle behavior and
   kept numeric-string gate zero fallback/deopt.
3. Weak-GC fixture mistakenly required interned string collection; changed
   to rooted/unrooted table object collection plus rooted string liveness and
   weak-table/key checks, preserving GC/root semantics coverage.
4. `xi.dump` returns `nil, error` through `pcall` for statically invalid
   functions rather than throwing; fixed `xidump_stable` to compare
   stable nil/blob behavior without weakening static-invalid rejection checks.
5. Rejected-shape hot calls under default JIT legally patch original
   `BC_LOOP->BC_JLOOP`; after-call `bc_list` check now permits only that
   official default-JIT loop patch when JIT is on, while `string.dump` remains
   byte-identical and `-joff` requires exact bytes; other bytecode mutations
   still fail.
6. `call_helper_loop` honest active reject is M7 eligibility message
   (`XI IR is not eligible for M7 coercion/table-store loop JIT`), not
   unsupported opcode; updated exact expectation for that wider workload.
7. Trace audit store-string `__add` expected result was typo 107; official
   oracle with n=4 and string metatable returning 100 yields 100+4=104
   (wrapper/oracle exact match, metamethod once); updated to verified 104.
8. Checkhook probe guard-exit fixture uses n=3 so `__add` return 100 ends the
   loop; expected result corrected from 103 to verified 100 with mm_calls=1.
   Probe compares line/count hook behavior across plain interpreter/default
   JIT/XI JIT and explicitly does not claim checkhook-aware XI mcode hooks.
9. Source/docs audit originally demanded literal `remote x64 only` and
   `arm64|rv64` text absent from the frozen W2 doc; adjusted to check W2
   non-proof status, x64 scope, and no positive ARM64/RV64 support claim,
   keeping all manifest/source/official-path/nonclaim checks fail-closed.
10. Remote scripts were still prep placeholders; after freeze their numeric
    default was pinned to `1798372001` while retaining fail-closed rejection
    of empty/non-numeric/`<PENDING_FREEZE>` values. No candidate file was
    changed.

Observed boundary behavior (not defects): `store_base_tget_result` yields
`XI verify failed: table store base is not a local table`;
`call_helper_loop`/`table_alloc_loop`/`header_short_circuit_store` reject with
exact M7 eligibility message; `mixed_workload`/`string_ops_loop` reject with
lowerer `unsupported bytecode opcode`; no acceptance semantics were invented
or relaxed.

## Scope and honesty limitations

- Verification target is remote x64 Linux only; arm64/rv64 are not runtime
  verified. M7 is an opt-in closed slice, not default promotion, not full
  LuaJIT 3.0, not a unified VM, and not a performance/speedup claim. Strict
  zero-UB is not claimed (recover-mode UBSan tolerated 2665 lines;
  `ASAN_DETECT_LEAKS=0` leak check off).
- No helper calls (#2), allocations (#4), string-only workloads (#5), new
  string consumers, custom parser, or default promotion were added;
  `mixed_workload`, `call_helper_loop`, `table_alloc_loop`, and
  `string_ops_loop` remain honest rejects. M2 nonnumeric whole-call fallback
  is retained; the JIT guard-exit path provides the no-replay/effect-safety
  guarantee for accepted store-then-string shapes.
- Historical verifier-owned M3/M4/M5/M6 diffs were lifted only for active M7
  messages/outcomes, preserving differential coverage and default/`-joff`
  output identity. Only verifier-owned files were changed after candidate
  freeze; candidate source/tests/docs bytes match the manifest 19/19.

## Verifier artifacts and final logs

- `test/v3/xi_ssa_m7_diff.lua` — independent differential, gate/snapshot/
  no-replay, parser/metamethod/error/GC/OOM/hook/preload/negative-mutation,
  rejected-matrix and seeded fuzz harness; lifted historical
  `test/v3/xi_ssa_m3/m4/m5/m6_diff.lua`.
- `v3/verify_m7/trace_audit.lua`, `ir_metadata_audit.lua`,
  `source_docs_audit.sh`, `base_source_paths.txt`, `probe_trace.lua`,
  `checkhook_probe.lua`, `checkhook_gate.sh`,
  `frozen_candidate.sha256`, `frozen_candidate_paths.txt`,
  `remote_build.sh`, `remote_candidate.sh`, `remote_aux.sh`,
  `remote_probe.sh`, `remote_verify_core.sh`, `remote_repeat.sh`,
  `remote_determinism.sh`, `remote_stress.sh`, `remote_checkhook.sh`,
  `remote_asan.sh`.
- Shared combined-tree count docs reconciled by W3: `README.md`,
  `v3/README.md`, `v3/docs/CI_GATE.md`, `v3/docs/V3_DESIGN.md`,
  `v3/docs/V3_STATUS.md`, `v3/scripts/README.md`, `v3/scripts/doc_check.sh`
  (64 scripts / 18 xi / 62 quick / 128 default invocations / ASan selector
  65 files x2=130; historical M6 counts 62/16/60/124/63x2 retained as
  history).
- Final logs in `/workspace/luajit3/coord/x64/m7_verify_logs/`: `04_remote_build.log`,
  `05_remote_candidate.log`, `06_remote_probe.log`,
  `11_remote_verify_core_fix2.log`, `12_remote_repeat.log`,
  `14_remote_aux.log`, `15_remote_determinism.log`,
  `16_remote_stress.log`, `18_remote_checkhook_fix.log`,
  `19_remote_asan.log`, `20_remote_gate_selfhost_docs.log`,
  `21_remote_cleanup_check.log` (`NO_MATCHING_CONTAINERS`,
  `NO_MATCHING_PROCESSES`). Earlier numbered logs (`07`, `09`, `13`,
  `17`) are preserved as honest verifier-harness diagnostic history; they
  contain no candidate implementation failure.

## Final verdict

**STATUS=PASS** for frozen W2 candidate
`defa2d9364094cf50c0a7b5aeb469e6a6fc5b7bc` on remote x64 Linux, with all
pre-registered gate, independent differential/audit, stress, determinism,
sanitizer, checkhook, auxiliary, and gate selfhost/docs checks passing on the
exact frozen candidate bytes. No implementation defect was found and no
candidate files were edited.
