# X64 W3 independent M8 revision-2 verification proof (PASS; revision-1 FAIL preserved)

STATUS=PASS

This is the W3 verifier-owned independent verification proof for the frozen
M8 revision-2 candidate `b9129a0827ade4ea739e86346712b29415dda8bf` (tree
`199e57c13aed952736165257273e165326fdb275`, branch `v3/x64-m8`, base
`c4134e233516f9267313c8d7840db7e321f98a54`). It records an independent PASS
on the exact frozen candidate blobs and exact expected binary, while preserving
the earlier revision-1 candidate `05562798a0c27671e576954a6d260939a44ad3d8`
FAIL history exactly as reported. The pre-registered gate below is copied
verbatim from plan rev 2.

## Pre-registered gate (verbatim from plan rev 2)

<!-- PRE_REGISTERED_GATE_BEGIN -->
### 4.1 Gate workload, points, and baseline target

- Workload: `v3/bench/call_helper_loop.lua` unmodified; exact points
  (`n=0/1/2/100/101/102/1000/500000` -> `0/94/182/4707/4710/4804/46686/
  23316951`), standalone `PASS` form, and driver rows.
- Baseline to improve: both M2 XI-interp modes have
  `fallbacks=1 midfallbacks=1 deopts=1 executed=0 xi_insns=18`; both M7 XI-JIT
  modes reject with `compile_rejections=1 trace_built=0`; default JIT already
  runs exact with a loop trace. M8 must materially remove both the runtime
  whole-call fallback blocker and the XI JIT call rejection for the approved
  strictly effect-free outer + strict pure-helper shape, not merely accept
  compilation or relabel a skip.

### 4.2 Required observable gate (all numbered items required for PASS)

1. **Exact semantics and accepted-shape purity.** `call_helper_loop` at all
   §4.1 points must match the fresh original unmodified bytecode oracle in
   default JIT on, default `-joff`, XI M2 interpreter (JIT on/off), and XI JIT
   (JIT on/off): exact result and `pcall` status, no hidden fallback/restart,
   bytecode unchanged, `string.dump`/XI dump stability. Accepted M8 outer and
   helper must be strictly effect-free/pure; any accepted effectful or
   side-effecting shape is **FAIL/scope violation**. Rejected shapes must
   either reject with exact active message or cleanly pre-effect fallback with
   original effects/errors exactly once and no replay.
2. **M2 zero whole-call fallback/deopt and no early abort on the gate.** Both
   `cur.xi_interp.jit` and `cur.xi_interp.joff` must record
   `compiled=1 rejected=0 fallbacks=0 midfallbacks=0 deopts=0 executed=1`,
   exact checksum, `xi_insns(n=1000) > 18`, and `xi_insns(n=500000) >
   xi_insns(n=1000)` (exact values recorded/documented), proving the strict
   pure-helper sidecar actually executes work rather than aborting/skipping.
   Lead-approved equivalent M2 contract for this effect-free/pure-helper slice
   is strict verified pure-helper sidecar execution; no general per-instruction
   deopt is required, but any `fallbacks/midfallbacks/deopts` non-zero,
   early-abort `xi_insns=18`, effectful accepted shape, or replay fails.
   An independent active effectful-helper negative fixture (helper with a
   saved side-effect counter) must reject or execute original fallback exactly
   `n` times with no duplicate/replay; pure helper has no observable counter,
   so scaling/no-abort plus mutation/oracle probes are required. Default-JIT
   attribution must be audited: with zero M2 fallback, original `fn` must not
   run/retrace/replay original bytecode to hide a restart; JIT counters
   (`jit_trace_aborts=jit_blacklisted=jit_penalties=0`, etc.) and helper-only
   activity must be explicitly declared and shown not to mask fallback.
   `cur.xi_interp.joff` has no JIT counters/traces.
3. **XI JIT default trace accepted with runtime dynamic guards.** `cur.xi_jit.jit`
   must move from M7 reject to an accepted trace:
   - `compile_attempts=1`, `compile_rejections=0`; `trace_built=1`,
     `trace_aborts=0`; `jit_blacklisted=0`, `jit_penalties=0`, `jit_aborted=0`,
     `jit_mcode_retry=0` (for gate), `jit_started=1`, `jit_compiled=1`,
     `jit_links_loop=1`, `jit_links_total=1`;
   - exactly one compiled loop-linked root trace (`trace_count=1`, linktype
     `loop`, non-empty mcode, valid loop offset), one
     `BC_LOOP(85)->BC_JLOOP(87)` patch at recorded loop PC, no side traces/new
     traces after guard exits;
   - independent raw trace/snapshot audit proves runtime function `SLOAD` +
     guarded `IR_UREFC` + guarded `IR_ULOAD` + closure equality `IR_EQ`
     (`kfunc` constant) with no constified/static upvalue cell (`IR_UREFO`/
     `rec_upvalue_constify` forbidden), exact GETUPVAL source-PC snapshot for
     guard exits and no snapshot at patched `BC_JLOOP`/loop PC, pure numeric
     helper arithmetic inlined through official emitter/folder, and **no**
     `IR_CALL*/CARG/RETF/ABC` call/frame IR or private call/mcode/snapshot
     bypass;
   - exact checksums at smoke/timing points.
4. **`-joff` XI JIT accepted compile, no trace.** `cur.xi_jit.joff` must have
   `compile_attempts=1`, `compile_rejections=0`, `trace_built=0`,
   `trace_aborts=0`, `jit_on=0`, all JIT trace counters zero, no trace/side
   trace, no `BC_JLOOP` patch, exact checksums, unchanged original
   bytecode/dump.
5. **Effect/guard/snapshot/negative no-replay contract.** Accepted shape is
   strictly effect-free outer + pure helper; all effectful/side-effecting
   helper, table, allocation, string, global, upvalue-write, vararg/child/
   FFI/tailcall/multi-return, call+store, M6 store, and M7 coercion/string/
   table shapes must cleanly reject pre-effect or cleanly pre-effect fallback
   with exact original oracle semantics and effects/errors exactly once/no
   duplicate/no replay. Independent fixtures prove: guard exit before any
   mutation/mismatch has no effect; mutated pure helper/closure guard exit
   runs exact original path once and returns the new pure result; effectful
   mutated helper falls back/executes original helper exactly `n` times, never
   inlined; completed negative effects preserved exactly once when later
   error/metamethod/OOM/exit fires; exact source-PC resume/stack/result;
   no snapshot at patched `BC_JLOOP`/loop PC; exact `__call`/`__add`/`__index`/
   `__newindex`/error dispatch counts once.
6. **Runtime negative semantics and edge/frame safety (rejection/fallback,
   not accepted general frames).** Independent negative tests exercise fixed
   args 0..frame/register bounds, missing/extra args, nil/boolean/number/NaN/
   -0/inf/string/table/closure args, fixed 0/1-result call sites with callees
   returning 0/1/2..64 results/trailing nil, caller `RETN` multi-returns,
   open/closed/mutated upvalues, distinct closures same proto,
   `debug.setupvalue`/target swaps, C/fast/callable-table/non-callable targets,
   recursion/depth-cap/stack overflow, tailcalls/varargs/CALLM/unsupported
   shapes, error/levels/traceback policy, OOM, aggressive GC/weak tables,
   line/count/debug hooks and checkhook. These shapes must reject with exact
   message or cleanly fallback pre-effect/original once with exact
   results/errors/identities and no duplicate effects. No test requires or
   accepts a general call frame in the M8 accepted shape.
7. **No regressions.** M7 `fallback_coercion` retains exact checksums
   `500500/249125`, M2 zero fallback/deopt/executed=1/insns 10015/5000015 and
   accepted loop trace `29 IR/401 mcode`; M6 `table_store_loop` retains
   `49906/9999864` and accepted loop trace `37 IR/313 mcode`; `numeric_loop`,
   `table_read_loop`, `branch_phi_loop` retain exact checksums/traces;
   `mixed_workload`/`string_ops_loop` remain lowerer `CAT`/`LEN`
   `unsupported_bytecode_opcode` rejects; `table_alloc_loop` remains an honest
   eligibility reject with documented M8 message; default `cur.jit`/`cur.joff`
   rows remain exact; no new benchmark skip/reason mask.
8. **Validation suite, independent audits, and freeze contract.** W2
   candidate tests, existing M0–M7 tests/diffs/preload, verifier M8
   differential/effect/no-replay harness, independent trace audit, IR/keyword
   metadata/helper-sidecar audit, source/docs audit, independent W2 pre-S2
   dynamic-guard probe audit, pure-predicate/exact-sidecar provenance audit,
   default-JIT attribution audit, exact frozen-SHA manifest handshake
   (100% match; no verifier-owned paths in manifest), default/`-joff` identical
   stdout, seeded differential fuzz, repeat/determinism/fresh-process stress,
   ASan/UBSan, checkhook, full `run.sh`, gate selfhost/docs, `doc_check.sh`
   (failures=0, no pending M8 entries), and remote cleanup must all pass on
   exact frozen candidate bytes with no warnings/errors/rolling build lines.

### 4.3 Freeze rule, partial/prerequisite gates, and impossible-scope handling

- **Full M8 PASS requires both** (a) M2 zero fallback/deopt/no-replay on
  `call_helper_loop` under the approved pure-helper contract and (b) XI JIT
  accepted pure-helper trace with `trace_built=1/trace_aborts=0`, runtime
  dynamic guards/exact GETUPVAL snapshot audit, and all §4.2
  regressions/suite. A clean no-trace, static compile acceptance only,
  trace-only with M2 fallback non-zero, or M2-only zero fallback with XI JIT
  still rejecting is **partial/prerequisite only**, not M8 PASS, and must be
  frozen/reported rather than relabeled as a blocker-resolution gate pass.
  No whole-call restart after observable call/effect is permitted even in a
  partial scope.
- No general per-instruction deopt or general call-frame integration is
  required by the lead-approved Option A narrowing; W3 does not reject an
  implementation merely for lacking those, but W3 **does** fail any effectful
  accepted path or any unsound replay/duplicate/guard/snapshot behavior.
- If the pre-S2 dynamic-guard probe cannot show official runtime
  `SLOAD`/guarded `UREFC`/`ULOAD`/closure `EQ`/exact GETUPVAL snapshot inside
  approved source boundaries, or if a sound effect-free zero-fallback contract
  cannot be verified, **stop/freeze the experiment** (`BLOCKED`/`FAIL`
  as applicable). Do not widen to effectful whole-call heuristics, #4
  allocations/#5 strings, custom emitter/frame/snapshot, or statistical
  checksum proof of no replay.
- For any real implementation defect after freeze: STOP, isolate a minimal
  independent reproducer, preserve logs/output, do not edit implementation
  files, report `STATUS=FAIL` to lead/W2, and require a new freeze/reverify.
<!-- PRE_REGISTERED_GATE_END -->

## Revision-1 FAIL history (preserved; not overwritten)

- Revision-1 candidate `05562798a0c27671e576954a6d260939a44ad3d8` (tree
  `fb5f40fa3635eb12bd27883e85412084c9cd63ed`, branch `v3/x64-m8`) was merged
  into verifier branch `v3/x64-m8-verify` at
  `2264c7282edd155985eced0b4d6988b54d5e3560` (tree
  `e7be716c0d1cbb74b55bd9161c8afef072c6cb04`), with 21/21 candidate blobs
  identical, frozen manifest SHA-256
  `a7464b67bc1f82717a6c4ee4ebad66bbea77a9556b18d244b2aacf28a698b597`, and
  proof/track committed at FAIL HEAD
  `499df87c5b8497d728786cba444f8505f21f4904` (tree
  `66654b0280a2f25de8b79000c576dc1f3ab468f1`; proof SHA-256
  `7c9581c60d8e9292bd93dbc4abb42fb055aa22eb2db009c6357b364d0613b420`;
  track SHA-256
  `545a6ec9be6e2d3d6b5c1ea51a367df647e303bda3e2c9d12b6da5b63b485b17`).
- Exact-SHA build identity then was `LuaJIT 2.1.1798373001` binary SHA-256
  `38d51efd5d84989901bc37e6baeb0be0a70ac7d9e58273daf0fe0c2df328971c`.
- Revision-1 defect found by W3's independent reproducer
  `coord/x64/m8_verify_logs/repro_call_store_replay.lua` (logs
  `05_probe_call_store_replay.log`, `06_defect_probe_modes.log`): the
  effectful call+store shape
  `t[i] = t[i] + 1; acc = acc + helper(...)` was accepted by `xi.compile`
  even though `xi.jit.compile` rejected it with the exact M8 message. The M2
  wrapper executed the first raw table store, then hit whole-call fallback at
  `CALL` and replayed the completed store. Fresh oracle for `t={0,0,0,0,0},
  n=5` gave result `410` and table `1,1,1,1,1`; the XI wrapper returned
  coincidentally `410` but table `2,1,1,1,1`, with stats delta
  `fallbacks=1 midfallbacks=1 deopts=1 executed=0 xi_insns=23` in both default
  and `-joff`. This violated pre-registered §4.2 items 1/5 and §4.3. W2's
  `call_store_param` test used idempotent `t[i] = i + 1`, masking the replay.
  W3 stopped fail-fast without editing candidate files; all revision-1 logs
  `00`–`08` and that FAIL report remain preserved in
  `/workspace/luajit3/coord/x64/m8_verify_logs/`.

## Revision-2 frozen candidate identity, merge, and manifest

- Candidate SHA/tree/branch/base:
  `b9129a0827ade4ea739e86346712b29415dda8bf` /
  `199e57c13aed952736165257273e165326fdb275` / `v3/x64-m8` /
  `c4134e233516f9267313c8d7840db7e321f98a54`.
- Candidate fix chain audited independently (W2 worktree
  `/workspace/luajit3/wt_x64_m8_impl` clean at exact frozen HEAD):
  `35af2d56d3e65a5f4352cbbd52de2bd36ebea524` (`fix(xi): block noneligible
  effect replay before M2 fallback`, changes only `src/lj_xi.c` and
  `test/v3/xi_ssa_m8.lua`), `d828ed467367717344428bb10bfbce94ec406a48`
  (test-only hotcount isolation: two `if jit_on then reset_hotcounts() end`
  lines in `test/v3/xi_ssa_m8.lua`), and
  `b9129a0827ade4ea739e86346712b29415dda8bf` (docs only: `README.md`,
  `v3/docs/V3_STATUS.md`, `v3/docs/XI_SSA_M8.md`).
- Production diff from base `c4134e23` through `b9129a08` is confined to
  `src/lj_xi.c` (298 added lines), `src/lj_xi_jit.c` (355 added) and
  `src/lj_xi_lower.c` (402 added); all other core hashes match base/manifest.
  `src/lj_xi.h`, `src/lj_xi_ser.c`, `src/lj_record.c`, `src/lj_trace.c`,
  `src/lj_jit.h`, `src/Makefile.dep`, the six candidate tests and six candidate
  docs are frozen at manifest hashes. Source/docs audit verifies no serialized
  format/opcode/flag/version change (`LXIR_VERSION=4u`, `XI_SER_FORMAT=2u`,
  unchanged opcodes) and active M8 messages only.
- The M2 revision-2 entry-safety audit confirms the fix in `35af2d56`:
  `xi_m2_entry_safe` runs a static allocation-free scan before any XI
  instruction and returns entry fallback when a non-JIT-eligible sidecar has
  call+effect with upvalue/loop shapes or parameter-table stores; it preserves
  the legacy straight-line generic `CALL` + local-table exception. The tested
  effectful loop call+store and all probed entry shapes now fall back once
  before any effect with exact original oracle semantics/effects; no effect
  replay occurs.
- Verifier worktree/branch: `/workspace/luajit3/wt_x64_m8_verify` /
  `v3/x64-m8-verify`. Revision-2 candidate merged with `--no-ff --no-commit`
  into verifier branch at merge commit
  `fdbcfa050acb09b6405cb192b2930e6d31989394` (tree
  `6455c289b34d0fe039192b0b8454afbf53cb8718`; parents prior revision-1 FAIL
  HEAD `499df87c5b8497d728786cba444f8505f21f4904` and frozen candidate
  `b9129a0827ade4ea739e86346712b29415dda8bf`; message `v3: merge revision-2
  frozen M8 candidate b9129a08 and refresh manifest`). Shared count docs were
  reconciled to combined counts while all candidate production/test/doc blobs
  stayed byte-identical.
- All 21 candidate manifest paths are byte-identical to frozen candidate
  `b9129a08` (`CANDIDATE_BLOBS_IDENTICAL=21/21`); `sha256sum -c` reports
  21/21 OK. `v3/verify_m8/frozen_candidate.sha256` has 21 finalized entries,
  SHA-256 `aaaf2f736a5b2e3656dab98dbbaf3ea2c79bf9bf8474d9fd57379740e12e7da2`.
  Manifest entries: 9 core files (`src/lj_xi.h`, `lj_xi.c`, `lj_xi_lower.c`,
  `lj_xi_ser.c`, `lj_xi_jit.c`, `lj_record.c`, `lj_trace.c`, `lj_jit.h`,
  `Makefile.dep`), 6 candidate tests (`test/v3/xi_ssa_m3..m8.lua`), 6
  candidate docs (`v3/docs/XI_SSA_M3..M8.md`). Verifier-owned paths
  (`test/v3/xi_ssa_m8_diff.lua`, `v3/verify_m8/`, `v3/docs/XI_SSA_M8_PROOF.md`)
  are forbidden by `v3/verify_m8/frozen_candidate_paths.txt`.
- Combined `doc_check.sh` fail-closed PASS at final tree: manifest 21/21,
  `failures=0`, combined counts 66 scripts / 20 XI / 64 quick / 132 default /
  67×2=134 ASan, `manifest_pending=0`, `m8_missing_impl=0`. Candidate-owned
  `test/v3/xi_ssa_m8.lua` and `v3/docs/XI_SSA_M8.md` are unconditionally
  required; `test/v3/xi_ssa_m8_diff.lua` is always required.
- Pre-registered gate preserved verbatim from plan rev 2 between markers:
  9654 bytes, exact match.
- Verification code/evidence commit on verifier branch:
  `53db53b1f3bdce2f81eb9cd1aebc62619c38cdad` (tree
  `59f420f1b5455a5eef36e3f04761bcc75e2c9b6b`; parent `fdbcfa05...`),
  message `v3: complete M8 revision-2 independent verification harness and
  evidence`. Final proof commit is recorded in the track after commit.

## Remote exact-candidate build and identity

- Unique workspace `luajit3_x64_m8_verify` via
  `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py`,
  serialized by shared `flock /workspace/luajit3/run.lock` with internal
  timeouts; no local compilation, no credentials printed, no
  push/merge/upstream/CNB action.
- Clean sync log `10_rev2_remote_sync_clean.log`: `OWBUILD_SYNC_OK`,
  `SYNC_RC=0` (2026-12-28T04:06Z).
- Clean build log `11_rev2_remote_build.log`: `.relver` pinned to
  `1798373001`; `BUILD_RC=0`; `BUILD_WARN_LINES=0`, `BUILD_ERR_LINES=0`,
  `BUILD_ROLLING_LINES=0`; binary version `LuaJIT 2.1.1798373001`; binary
  SHA-256 `f954e87ef9f2e51847fc742d47aa3f8396deafd2b232ac8cb81065d17d70d283`
  (exact expected identity).
- 9 core hashes in build log match the 21-entry manifest, including
  `src/lj_xi.h 1a6ce40b...`, `src/lj_xi.c 5d7dbf9b585610f78ac5893544d83ba753c47eb256a69f4bea5c309dc32af646`,
  `src/lj_xi_lower.c bded9725...`, `src/lj_xi_ser.c 72f0de94...`,
  `src/lj_xi_jit.c f747dade...`, `src/lj_record.c dedfd690...`,
  `src/lj_trace.c 6115ce9e...`, `src/lj_jit.h 9194b66b...`,
  `src/Makefile.dep f530bd75...`.
- `LXIR_VERSION=4u`, `XI_SER_FORMAT=2u`; only `XI_LOOP_SIMPLE=1u` and
  `XI_LOOP_BODY_CFG=2u`; no format/version/opcode change.

## Revision-2 exact reproducer, entry-safety, and pre-S2 evidence

- Exact revision-1 reproducer rerun on revision-2 exact binary, default and
  `-joff` (`12_rev2_exact_repro.log`): fresh original-bytecode oracle
  `410` / table `1,1,1,1,1`; `xi.jit.compile(f)` still rejects with exact
  message `XI IR is not eligible for M8 helper-call/coercion/table-store loop
  JIT`; `xi.compile(f)` returns wrapper; wrapper result `410` and table
  `1,1,1,1,1`; stats delta `1/0/0/0/0` (`fallbacks/midfallbacks/deopts/
  executed/xi_insns`), no replay, both modes.
- Independent verifier revision-2 entry-safety/no-replay probe
  (`v3/verify_m8/probe_entry_safety_rev2.lua`, log
  `13_rev2_entry_safety_probe.log`; `PROBE_SUMMARY checks=109 failures=0` in
  both modes):
  - Entry cases `param_increment`, `call_before_store`, `param_alias_mov`,
    `local_escape_into_param`, `alloc_local_call`, `call_then_alloc`,
    `meta_newindex`, `meta_index`, `string_coercion_call` all match fresh
    original oracle/effects and have stats `1/0/0/0/0` (entry fallback once,
    zero midfallback/deopt/execution/XI instructions), no duplicate effect.
  - `effectful_helper`: result `410`, original helper counter `5` (once per
    iteration), stats `1/1/1/0/18` (no whole-call replay; helper calls exactly
    `n`). `straight_generic`: plain effectful callee called once, result `24`,
    stats `1/1/1/0/9`. `straight_mut`: result `8,8`, mutation once, stats
    `2/1/1/0/9`; no external duplicate callee effect. The legacy straight-line
    generic `CALL` + local-table exception is exercised without widening the
    Option A effect-free contract.
- Independent verifier pre-S2 dynamic-guard evidence generated by
  `v3/verify_m8/pre_s2_evidence.lua` on exact clean build
  (`17b_rev2_pre_s2_evidence_fix.log` and committed
  `v3/verify_m8/pre_s2_probe_evidence.txt`):
  `source=W3-PRE-S2-PROBE`, `clean_build=ok`, `build_rc=0`,
  `build_warnings=0`, `build_errors=0`, `build_rolling=0`,
  `binary_version=LuaJIT 2.1.1798373001`,
  `binary_sha256=f954e87e...d283`, `runtime_sload_func=1`,
  `urefc_guarded_dynamic=1`, `uload_func_guard=1`, `closure_eq_guard=1`,
  `getupval_snapshot_pc=6`, `constified_static_cell=0`, `call_ir=0`,
  `frame_ir=0`, `alloc_ir=0`, `table_store_ir=0`, `setupvalue_exact=1`,
  `upvaluejoin_exact=1`, `effect_count_once=1`, `replay=0`,
  `trace_built=1`, `trace_aborts=0`.
  `pre_s2_probe_audit.sh` passes fail-closed with `checks=46 failures=0`.
- Diagnostic trace probe (`14_rev2_probe_trace.log`): `STAT 1 0 1 0 BUILT
  true`, checksums `0/94/182/4707/4710/4804/46686/23316951`, `TRACE 1 NINS 41
  NK 19 LINK 1 NEXIT 5 LINKTYPE loop`, raw IR shows guarded runtime
  `SLOAD`, guarded `UREFC`, guarded `ULOAD`, guarded `EQ` against kfunc
  constant, exact snapshot PCs, one `BC_LOOP(5)->BC_JLOOP` patch; setupvalue/
  upvaluejoin/effect-once probes exact; `PROBE_RC=0`; standalone smoke
  `46686` default/`-joff`; M7 `fallback_coercion` `500500`; M6
  `table_store_loop` `49906`.

## Independent verification results (all on exact frozen candidate binary)

- **Candidate M0–M8 tests** (`20_rev2_candidate_tests.log`,
  `REMOTE_CANDIDATE_RC=0`): selftest `true`; `xi_ssa_m0`, `m1`, `m2`,
  `preload`, `m3`, `m4`, `m5`, `m6`, `m7`, `m8` all PASS in default and
  `-joff` (20 test invocations plus selftest).
- **Core differential/audits** (`21_rev2_verify_core_final.log`,
  `PASS xi_m8_verify_core failures=0`): all checks failures=0 in both modes
  and stdout byte-identical default/`-joff` for every differential:
  `xi_ssa_diff` 13410 (SHA `8ddc0c7e...`), `xi_ssa_m1_diff` 8442
  (`d52b1497...`), `xi_ssa_m2_diff` 5262 (`9f8b9ee2...`),
  `xi_ssa_preload_diff` 1131 (`638b8846...`), `xi_ssa_m3_diff` 926
  (`980174e5...`), `xi_ssa_m4_diff` 2045 (`371496b1...`), `xi_ssa_m5_diff`
  1928 (`434d165e...`), `xi_ssa_m6_diff` 1359 (`1da68e55...`),
  `xi_ssa_m7_diff` 1443 (`57e7515d...`), `xi_ssa_m8_diff` 425
  (`76eba05b...`, 24 lines, same SHA both modes).
  - M8 trace audit: `PASS xi_m8_trace_audit checks=153 failures=0`
    (`getupval_pc=6 call_pc=9 loop_pc=5 sload_func=1 urefc=1 uload=1 eq=1
    nsnap=5`; allowed effect-free IR only, guarded dynamic chain, kfunc
    constant, exact GETUPVAL-PC snapshot, one loop-linked root trace/patch,
    no forbidden call/frame/alloc/store/string/coercion IR).
  - M8 IR metadata audit: `PASS xi_m8_ir_metadata_audit checks=138
    failures=0` (canonical XIB1 format 2, unchanged LXIR v4, outer GETUPVAL
    srcpc 6/CALL srcpc 9 metadata, helper pure sidecar 593 bytes/deterministic,
    outer dump payload-free, preload mutations rejected; mutated effectful
    helper preload `compile=rejected`; M7 fallback_coercion regression exact).
  - Source/docs audit: `PASS xi_m8_source_docs_audit checks=139 failures=0`.
  - Pre-S2 evidence audit: `PASS xi_m8_pre_s2_probe_audit checks=46
    failures=0`.
  - Historical regression audits: M7 trace 208/0, M7 IR 470/0, M6 trace
    1739/0, M6 IR 429/0, M5 trace 904/0, M5 IR 163/0.
- **Repeat stability** (`23_rev2_repeat_final.log`,
  `REMOTE_REPEAT_RC=0`): M8 diff 5 default + 5 `-joff` all SHA
  `76eba05b7c5f53ec177ff201ff4d874b736204304093a9e03b30980c88f1ce0e`;
  M7 diff 3/3 each mode SHA `57e7515d...`; M6 diff 3/3 SHA `1da68e55...`;
  M3 diff 3/3 SHA `980174e5...`; M8 trace 5/5 pass; M8 IR metadata 3/3
  pass; M7 trace 3/3; M6 trace 3/3; `PASS xi_m8_repeat_runs failures=0`.
- **Fresh-process stress** (`24_rev2_stress.log`,
  `REMOTE_STRESS_RC=0`): `STRESS_TOTAL runs=930 failures=0`;
  `PASS xi_m8_fresh_process_stress failures=0`. Included M8 diff 100 default
  + 20 `-joff` (all SHA `76eba05b...`), M8 candidate 300 default + 50
  `-joff` (all SHA
  `c4b3168d2c1a72827c5fdc7ed4d4dbbdb636c3eefbb877b425a84707586e3da6`),
  M8 trace 50/50, M8 IR 30/30, M7/M6/M5 trace/IR regressions, and M3–M7 diff
  stress; no drift/failure.
- **Determinism** (`25_rev2_determinism.log`,
  `REMOTE_DET_RC=0`): candidate `xi_ssa_m8.lua` 300 default + 50 `-joff`
  fresh processes all PASS with identical stdout SHA
  `c4b3168d...e3da6`; 5 full `test/v3/run.sh` passes each `rc=0`,
  `headers=132`, `faillines=0`; `DET_TOTAL_TESTS_AND_PASSES impl_runs=350
  runsh_runs=5 failures=0`; `PASS xi_m8_determinism_gate failures=0`.
- **Aux/policy/seed/full suite** (`26_rev2_aux.log`,
  `REMOTE_AUX_RC=0`): `DOC_CHECK_RC=0` (`failures=0`, manifest 21/21,
  counts 66/20/64/132/67×2=134), `PLATFORM_RC=0`, `SEED_CHECK_RC=0`,
  `RUNSH_RC=0`; full `run.sh` produced 132 test headers and all PASS lines
  with 0 failure lines.
- **Gate selfhost/docs** (`27_rev2_gate_selfhost_docs.log`,
  `REMOTE_GATE_RC=0`): smoke version exact; v3 JIT tests default/`-joff`
  pass; `PASS selfhost tests`; v3 test/v3 dual-output deterministic passes;
  doc_check failures=0 counts 66/20/64/132/67×2=134 manifest 21/21; `ALL GATE
  CHECKS PASSED`.
- **Checkhook** (`28_rev2_checkhook.log`, `REMOTE_CHECKHOOK_RC=0`):
  independent static checkhook copy build 10s, warnings/errors=0, binary SHA
  `4e83a08f6df68bd540113984178bda482dc12d5933ec705414de5d78c111cebc`,
  version `1798373001`; selftest, M0–M8 tests default/`-joff`, lifted M3–M8
  diffs default/`-joff` all pass; 8-probe `M8_CHECKHOOK_SUMMARY
  checks=8 failures=0` (plain_joff line 5007/count 13012 hits, plain_jit
  5007/13012, xi_m2 3/7, xi_jit 7/13; all result `46686` exact);
  `PASS xi_m8_checkhook_gate runs=32`.
- **ASan/UBSan** (`29_rev2_asan.log`, `REMOTE_ASAN_RC=0`): independent static
  sanitizer build 39s, version `1798373001`; selected 67 test files ×2=134
  invocations all PASS, 0 ASan failures; `ASAN_DETECT_LEAKS=0` leak check off;
  M8 test ub=34/7, M8 diff ub=23/5, selfhost ub=253; 2739 recoverable UBSan
  diagnostic lines total tolerated (`V3_ASAN_STRICT_UB=0`; strict zero-UB
  not claimed); `ASAN/UBSAN CHECKS PASSED`.
- **Cleanup** (`30_rev2_cleanup_verify.log`, `REMOTE_CLEANUP_RC=0`):
  non-self-matching `/proc` scan and remote container checks via owbuild ssh:
  `NO_MATCHING_RUNNING_CONTAINERS`, `NO_MATCHING_CONTAINERS`,
  `NO_MATCHING_PROCESSES`, `REMOTE_TMP=0`, `CLEANUP_RC=0`; worktree/integ/
  candidate worktrees clean/untouched; no push/merge/upstream/CNB actions.

## Verifier-owned non-weakening harness corrections (documented)

All post-freeze fixes touched only W3-owned verifier/test/doc files; candidate
blobs remained byte-identical at manifest hashes. No candidate test/source/doc
was edited and no gate check was weakened.

1. **`v3/verify_m8/source_docs_audit.sh`:** the raw `lua_call` count matched a
   new explanatory comment in `src/lj_xi.c` in addition to the single actual
   fallback call. Changed to count actual calls
   `lua_call[[:space:]]*\(`; strict count `1` retained; final `checks=139
   failures=0`. (The same false positive was noted in revision-1 history and
   was not a candidate defect.)
2. **`v3/verify_m8/pre_s2_probe_audit.sh` + `pre_s2_evidence.lua`:** added an
   independent verifier-owned `source=W3-PRE-S2-PROBE` evidence path alongside
   W2's schema; every required field remains single-occurrence, exact and
   fail-closed. The new generator initially misclassified the guarded closure
   `EQ` because its constant operand is a negative trace ref (`op2=-9`);
   corrected by resolving negative constant refs through official
   `ju.tracek` (same fix in trace audit). After correction all exact fields
   are 1/0 as listed above and the audit passes `checks=46 failures=0`.
3. **`v3/verify_m8/trace_audit.lua`:** added negative constant operand
   resolution through `ju.tracek` (strict `kfunc` constant still required);
   converted two `ck` comparisons to `expect` so failures report got/want;
   added `jitmod.off(ck); jitmod.off(expect)` because repeated verifier
   `expect` calls could themselves compile an unrelated default-JIT return
   trace (nins=30/nk=26 with `TOSTR`/`BUFS`/`USTORE`), causing the audit's
   "exactly one compiled trace/no side/new traces" checks to flake. Disabling
   verifier helper tracing is non-weakening: strict trace count, abort,
   snapshot, guard, and patch assertions were preserved; 100/100 fresh trace
   audit runs passed after the fix.
4. **`v3/verify_m8/ir_metadata_audit.lua`:** allowed the helper sidecar's
   unconditional `XI_OP_BR` (`op 27`) block terminator in the allowlist and
   added an explicit `hop[28]+hop[29]==0` no-conditional-branch check; helper
   still rejects CALL/GETUPVAL/table/alloc/store/string ops. Added verbose bad
   instruction diagnostics only on failure. Final `checks=138 failures=0`.
5. **Lifted M3–M7 verifier diffs:** updated active rejection literals to the
   exact M8 messages (`XI IR is not eligible for M8 helper-call/coercion/
   table-store loop JIT`, `prototype has unsupported flags for M8 JIT`);
   preserved historical stale-message checks by adding M7 stale strings in
   M6/M7 `STALE_ERRS`; lifted M7 `call_helper_loop` to accepted M8 pure helper
   with added attempts/rejections/blob/bytecode/dump/stale-message checks;
   all checks default=`-joff` SHA identical (M3 926, M4 2045, M5 1928, M6
   1359, M7 1443).
6. **Verifier `test/v3/xi_ssa_m8_diff.lua`:** replaced fail-closed stub with
   full 425-check independent harness (gate M2/XI, pure/edge values,
   setupvalue/upvaluejoin/effect once, revision-2 entry cases, pre-existing
   partial-effect error, effectful helper, straight generic/local-table
   exception, pure-predicate upvalue/vararg/loop helpers, unsupported outer
   upvalue/global stores, malformed preload, preload/format/GC/weak/OOM,
   seeded differential fuzz). Added nojit on verifier helpers and made
   `reset_hotcounts()` no-op in `-joff`; this fixed verifier-harness flakes
   (unrelated harness default traces/bytecode patches and `-joff` being
   re-enabled by harness reset) without weakening any semantic assertion.
   Final 100/100 fresh runs and stress 100/20 passed both modes with identical
   stdout.

## Scope, limitations, and non-claims

- Accepted M8 slice is strictly effect-free outer logic plus a strict pure
  numeric helper (`call_helper_loop` fixed gate). No general Lua call/frame,
  per-instruction deopt, whole-call fallback-deopt, effectful accepted shape,
  allocation/string expansion, globals/varargs/child protos/FFI/coroutines/
  tailcall/multi-result widening, M6/M7 store/coercion expansion, or
  production-path/format/opcode/version/serializer change is claimed.
- The legacy straight-line generic `CALL` + local-table exception is exercised
  and verified as an existing bounded shape; it is not a general effectful
  accepted-path claim.
- Remote x64 Linux only. No ARM64/RV64 runtime support, performance/speedup,
  default-promotion, full LuaJIT 3.0, unified VM/IR, zero-warmup,
  zero-bytecode, selfhost/Platform extension, checkhook-aware XI mcode
  instrumentation, or strict zero-UB claim. Checkhook probe verifies hook
  behavior/reentrancy only. `ASAN_DETECT_LEAKS=0`; recover-mode UBSan
  diagnostics (2739 lines total) are reported honestly, not hidden.
- Candidate source/tests/docs were immutable after freeze; W3 reports PASS but
  only the lead accepts/returns decisions. No push, merge upstream, or CNB
  actions were performed by W3.
- Residual limits: remote runs used `1798373001` pinned numeric relver and
  exact expected binary `f954e87e...d283`; checkhook/ASan builds are
  independent static copies; no timing/speedup measurement was performed;
  revision-1 FAIL evidence is retained and not retroactively altered.

## Evidence log inventory (`/workspace/luajit3/coord/x64/m8_verify_logs/`)

Revision-2 final evidence: `10_rev2_remote_sync_clean.log`,
`11_rev2_remote_build.log`, `12_rev2_exact_repro.log`,
`13_rev2_entry_safety_probe.log`, `14_rev2_probe_trace.log`,
`17b_rev2_pre_s2_evidence_fix.log`, `20_rev2_candidate_tests.log`,
`21_rev2_verify_core_final.log`, `22_rev2_probe.log`,
`23_rev2_repeat_final.log`, `24_rev2_stress.log`,
`25_rev2_determinism.log`, `26_rev2_aux.log`,
`27_rev2_gate_selfhost_docs.log`, `28_rev2_checkhook.log`,
`29_rev2_asan.log`, `30_rev2_cleanup_verify.log`, plus committed
`v3/verify_m8/pre_s2_probe_evidence.txt`. Intermediate/diagnostic history
preserved honestly: `15_rev2_m8_diff_initial.log`,
`16_rev2_lifted_diffs_initial.log`, `17_rev2_pre_s2_evidence.log`
(initial verifier EQ-const-ref diagnostic), `18*` IR/metadata diagnostic
logs, `23_rev2_repeat_initial_flake.log`, `24_rev2_stress_initial_harness_flakes.log`,
`24_rev2_stress_joff_reset_flake.log`, plus harness-sync logs. Revision-1 FAIL
history remains in `00`–`08`, `05_probe_call_store_replay.log`,
`06_defect_probe_modes.log`, and `repro_call_store_replay.lua`.

## Post-verification cleanup correction (appended; historical PASS unchanged)

This correction is appended after independent verification; it does not
invalidate the candidate PASS, change candidate identity, or claim any new
candidate failure. Existing historical facts and logs remain intact.

- The original 05:04 UTC cleanup check (`30_rev2_cleanup_verify.log`) was
  name-filter based: it matched container/workspace names only, so its
  `NO_MATCHING_*` results did not cover randomly named containers. It missed
  orphan container `nervous_pascal` (init pid `29097`), which was still
  running at 100% CPU on `./src/luajit test/v3/xi_ssa_m8_diff.lua` and whose
  mount source was `/data/openwrt-build/workspaces/luajit3_x64_m8_verify`
  (the M8 verify workspace).
- The orphan was from the initial revision-2 diff iteration launched around
  04:13 UTC (`15a`/`15b` sync logs), before the final
  `test/v3/xi_ssa_m8_diff.lua` fix (`15c`/`15d`); its unbounded later
  invocation kept running the old in-memory broken diff script. It was not
  from the final PASS verification runs/logs, whose results (including final
  diff 425/0, gate, ASan, and the 05:04 cleanup) are unaffected.
- The lead killed and removed `nervous_pascal` at ~2026-12-28 05:15–05:17 UTC
  and verified by mount/process inspection:
  `NO_RUNNING_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`,
  `NO_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`,
  `NO_M8_DIFF_PROCESSES`; lead temp scripts removed (`0` remaining). Evidence:
  `/workspace/luajit3/coord/x64/lead_logs/m8_cleanup.log`.
- Future cleanup checks must inspect container mounts and process command
  lines, not rely on container/workspace names alone.
- Outside-repo verifier note:
  `/workspace/luajit3/coord/x64/m8_verify_logs/32_rev2_cleanup_correction.md`.

