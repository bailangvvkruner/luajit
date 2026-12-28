# X64 W3 independent M9 verification proof (PASS)

STATUS=PASS

This is the W3 verifier-owned independent verification proof for the frozen
M9 candidate `bddb91d5a8564d6f7a1a071219d33ab090d0a456` (tree
`e605ab9b9c1df94f765ccb109b88d6fd1d80e501`, branch `v3/x64-m9`, base
`fc35335e1737dede025a9a77ef3993459f2ebd27`, base tree
`053544a3b6b93d777b009a7dde1a08e3ab5617e3`). It records an independent PASS
on the exact frozen candidate blobs and exact expected remote binary. W3
reports verification evidence only; the lead retains final acceptance,
merge, and push decisions.

## Frozen identity and boundary

- W2 frozen candidate: commit `bddb91d5a8564d6f7a1a071219d33ab090d0a456`
  (tree `e605ab9b9c1df94f765ccb109b88d6fd1d80e501`), chain
  `ec36018c -> 3882332d -> bddb91d5`, base `fc35335e` is an ancestor.
- W3 merge commit on branch `v3/x64-m9-verify`:
  `82036f62e1ceaf75d693a9dc8f8a96e220cf6abd` (tree
  `b58166dbd55176e0c69671706c80ac986428558c`), two parents
  `c057cdfe55822751f747cf3ffc3eba713ce93626` (prep) and
  `bddb91d5a8564d6f7a1a071219d33ab090d0a456` (frozen candidate). Candidate
  core/test/doc blobs were preserved; shared W3 docs and verifier-owned files
  were reconciled without editing candidate source after freeze.
- Frozen production source boundary: `git diff --name-status fc35335e HEAD -- src`
  reports only `M src/lj_xi_jit.c` (+169/-11) and `M src/lj_xi_lower.c`
  (+325/-28). `src/lj_xi.h`, `src/lj_xi.c`, `src/lj_xi_ser.c`,
  serializer/recorder/trace/snap/optimizer/assembler/GC/VM/parser/core and
  `src/Makefile.dep` remain byte-identical to base. Base source aggregate
  `e4dc6a530c6853385986d0dd5a0f48269b29537155916583a8970e9274dcc060`
  (175 paths) and immutable bench `v3/bench/table_alloc_loop.lua` SHA-256
  `11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`
  were audited. `source_docs_audit.sh` passed `checks=148 failures=0`.
- Frozen serialized/API boundary unchanged: `LXIR_VERSION=4`, `XIB1` format 2,
  magic `0x31424958u`, only `XI_LOOP_SIMPLE=1u`/`XI_LOOP_BODY_CFG=2u`; no new
  opcode/field/flag/stat counter; retained active M8 literals
  `XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT`
  and `prototype has unsupported flags for M8 JIT` are unchanged.
- Frozen manifest `v3/verify_m9/frozen_candidate.sha256` has 23 exact entries
  (9 core + M3-M9 tests + M3-M9 docs; SHA-256
  `8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0`);
  W2 addendum 23/23 matched candidate worktree blobs; W3
  `manifest_check.sh` passed `mode=frozen checks=47 failures=0 entries=23/23`.
  W2/M9 manifest entries also match combined-tree worktree bytes exactly.
- Frozen pre-S2 gate values `v3/verify_m9/gate_values.txt` (`status=FROZEN`,
  SHA-256 `59ce73579e4c90c6e145192e5a470662137d197e59ce8c13b43e0e67561b7a51`)
  transcribe the verified W2 addendum: `loop_patch_pc=5`, `tnew_pc=6`,
  `store_pcs=7,9`, `read_pcs=10,12`, `loop_entry_pc=6`,
  `ir_instructions=32`, `ir_nk=12`, `mcode_bytes=410`, `exit_count=10`,
  `snapshot_count=10`, `ir_loop=1`, `ir_phi=5`, `ir_tnew=2`, `ir_aref=4`,
  `ir_aload=0`, `ir_astore=4`.

## Independent pre-S2 evidence and remote clean build

- W3 normalized evidence `v3/verify_m9/pre_s2_probe_evidence.txt`
  (`source=W3-PRE-S2-PROBE`, SHA-256
  `070be4716a77e3cfaf90574917d46b023eae55b28cd4114962184f80865f8c33`)
  passed `pre_s2_probe_audit.sh` with `checks=67 failures=0` on the exact
  frozen binary.
- W3 independent runtime probe `v3/verify_m9/pre_s2_evidence.lua` against the
  exact frozen binary passed `PASS xi_m9_pre_s2_runtime_probe checks=261
  failures=0` (log `24_remote_m9_diff_fix_audits.log`, repeated in log 27):
  `M9_PRE_S2 main tnew=2 tdup=0 aref=4 fload=2 aload=0 astore=4 loop_pc=5
  nsnap=10`; guard status/error parity
  `v3/bench/table_alloc_loop.lua:26: attempt to compare number with string`;
  `gc_ok=true`, `abort_clean=true`. The probe confirms body-local TNEW, fixed
  in-capacity array keys, no body TDUP/string/hash/dynamic keys, recording
  shadow rooted through official table allocation, no live-stack mutation or
  Lua/weak/finalizer effect, clean abort cleanup, forced-GC probe, guard-exit
  materialization once, no replay, and exact snapshot PC roles.
- Remote build used only approved `owbuild.py`/Docker on host `192.168.10.183`,
  remote workspace `luajit3_x64_m9_verify`, serial lock
  `/workspace/luajit3/run.lock`, pinned numeric `M9_RELVER=1798374001`, and
  internal `timeout` on remote commands. Clean build (`26_remote_rebuild_core.log`)
  reported `BUILD_RC=0`, `BUILD_WARN_LINES=0`, `BUILD_ERR_LINES=0`,
  `BUILD_ROLLING_LINES=0`, version `LuaJIT 2.1.1798374001`, binary SHA-256
  `c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79`, and
  all nine core hashes equal to the frozen manifest. No local or CNB compile
  was performed and no credential output was logged.

## Independent remote verification results

- Independent pre-S2 evidence audit/rerun: PASS (`checks=67 failures=0` and
  `checks=261 failures=0`) on binary SHA `c767cb3a...`.
- Candidate M0-M9 tests, selftest, preload, default and `-joff`
  (`28_remote_candidate.log`): all PASS, `CAND_PIPE_RC=0`, including
  `xi_ssa_m9` default and `-joff`. Core M0-M9 and M3-M9 differential suites
  (`27_remote_verify_core.log`): all PASS, cross-mode stdout SHA equal per
  label, `CORE_PIPE_RC=0`. Executed counts: `xi_ssa_diff=13410`,
  `xi_ssa_m1_diff=8442`, `xi_ssa_m2_diff=5262`,
  `xi_ssa_preload_diff=1131`, `xi_ssa_m3_diff=926`, `xi_ssa_m4_diff=2045`,
  `xi_ssa_m5_diff=1928`, `xi_ssa_m6_diff=1359`, `xi_ssa_m7_diff=1439`,
  `xi_ssa_m8_diff=425`, `xi_ssa_m9_diff=PASS` (default stdout SHA
  `3b7f2cedb9ba57a63ce73807231613c3d8865d29a0635bc46694a21fa7ddd01f`,
  identical in `-joff`).
- Exact gate workload `table_alloc_loop` (`05_remote_probe_trace_raw.log`
  and independent harness): default/JIT samples `n=0/1/2/100/101/102/1000/
  200000` -> `0/3/9/15150/15453/15759/1501500/299580`; M2 both modes zero
  fallback/midfallback/deopt, `executed=1`, `xi_insns=19016` at `n=1000` and
  `3800016` at `n=200000`; XI JIT `compile_attempts=1 rejections=0`,
  `trace_built=1 trace_aborts=0`, one loop-linked root trace.
- Main trace/IR/snapshot audit: `nins=32`, `nk=12`, `nexit=10`, `nsnap=10`,
  `mcode_bytes=410`, `IR_LOOP` row 15, `IR_TNEW` rows 4 and 16, official
  `IR_FLOAD(69)` table-array loads rows 5 and 17, `IR_AREF(56)` rows
  6/9/18/21, `IR_ASTORE(74)` rows 7/10/19/22, loop table `IR_PHI` row 29
  merging refs 4 and 16; guard rows 1/2/3/4/14/15/16/26; snapshot refs
  `1,4,5,9,11,12,14,15,16,26`, positions
  `6,6,7,9,10,12,16,6,6,16`; no snapshot at patched loop PC 5; exactly one
  bytecode patch PC 5 `BC_LOOP(85)->BC_JLOOP(87)`; no side trace, abort,
  blacklist, or penalty; `fresh_ref_snapshots=6` post-allocation slot maps
  capture fresh TNEW; `TRACE_AUDIT tnew=2 tdup=0 aref=4 fload=2 aload=0
  astore=4 loop_pc=5 nsnap=10 nsload=3 nconv=0`; `PASS xi_m9_trace_audit
  checks=271 failures=0`.
- Independent IR metadata/preload/mutation audit: `M9_IR_META table_alloc
  TNEW_op=3 asize=3 hbits=0 maxkey=2 store=2 read=2 access=4`;
  `PASS xi_m9_ir_metadata_audit checks=249 failures=0`. The canonical LXIR v4
  dump has `LEN=1381`, magic `826427736`, format 2, version 4, 23
  instructions, 5 PHIs, 21 defs, 1 loop, 6 frame slots, 1 param; the single
  TNEW `def=12 srcpc=6` and one dead header frame-slot PHI merging `CONST nil`
  with TNEW are exact unchanged lowerer output. Preload/verify/preload
  mutations for payload length, CRC, body TDUP, `hbits` hash growth, key
  beyond capacity, and TNEW escape are rejected without altering target
  blob/`string.dump`, and the baseline target still compiles exact
  `n=1000 -> 1501500` with `compile_attempts=1 rejections=0`.
- Independent `test/v3/xi_ssa_m9_diff.lua` (1514 lines, SHA-256
  `2749243ad9dec9c093211cae55013693b2d2896a35a335c5a182a65ed6abe208`)
  replaces the prep stub with a fail-closed harness covering #4 metadata,
  M2 gate points, canonical blob accessors, positive preload roundtrip,
  malformed/mutated preload negatives, accepted fixed-array variants and seeded
  differential properties, exact trace/IR/snapshot/guard/no-replay audit,
  guard exits including invalid type and line hook, forced GC, weak/finalizer,
  flush/rebuild, allocator-limit abort cleanup, negative M9 shapes with oracle
  parity, M8 revision-1/2 exact-once effect safety, M5-M8 regressions, and
  honest M8/proto rejects. It passes default and `-joff` with identical
  one-line stdout `PASS xi_ssa_m9_diff`.
- M5-M8 regression audits and lifted diffs: `xi_ssa_m9_diff` contains exact
  M5-M8 workload checks and trace/mcode expectations; `xi_ssa_m7_diff` lifts
  historical `table_alloc_loop` reject to
  `ACCEPT table_alloc_loop M9_BODY_LOCAL_TNEW_RAW_LOOP` while preserving
  M5-M8 regressions, exact M8 reject literals, stale-message checks, and
  `checks=1439 failures=0`; M8 rev-1 oracle `410/1,1,1,1,1` and rev-2 helper
  calls exactly 5 are verified. Historical trace/IR audits all pass: M8
  trace=153/IR=138, M7 trace=208/IR=470, M6 trace=1739/IR=429, M5
  trace=904/IR=163.
- Repeat (`30_remote_repeat.log`): M9 diff 5 default+5 `-joff`, M8/M7/M6/M3
  diffs 3 each mode, M9 trace 5, M9 IR 3, M8/M7/M6 trace 3 all `rc=0` with
  identical stdout SHA; `PASS xi_m9_repeat_runs failures=0`.
- Fresh-process stress (`31_remote_stress.log`): total `1020` runs,
  `failures=0`, `PASS xi_m9_fresh_process_stress failures=0`; M9 candidate
  `300` default + `50 -joff` all pass with identical stdout SHA
  `adc97be672e7ea6554951e15efbe51564a45db597ad007f127aa9b6368d31965`;
  M9 diff `100` default + `20 -joff` same SHA; M3-M8 diffs `50` default + `10
  -joff` each; M9 trace `50`, M9 IR `30`, historical audits as scripted, all
  zero failures and zero SHA drift.
- Determinism (`32_remote_determinism.log`): M9 candidate 300 default + 50
  `-joff` all pass with identical stdout SHA; five full `test/v3/run.sh`
  passes each `rc=0 headers=136 faillines=0`; `DET_TOTAL_TESTS_AND_PASSES
  impl_runs=350 runsh_runs=5 failures=0`; `PASS xi_m9_determinism_gate
  failures=0`.
- Auxiliary gates (`29_remote_aux.log`): combined tree counts actual
  `scripts=68 xi=22 quick=66 default=136 ASan=69 files x 2=138`;
  `doc_check: failures=0`, `DOC CHECK PASSED`, M9 manifest frozen
  `entries=23/23` with no pending/missing entries, exact-hash M8
  supersession for five frozen paths and all other M8 entries unchanged,
  `DOC_CHECK_RC=0`; `PLATFORM POLICY TESTS PASSED`, `PLATFORM_RC=0`;
  `SEED_CHECK_RC=0` (deterministic seed SHA
  `b52745c0284e449cdb4ac1fde03d3ca7c8a919a20d050650fc77db297c15a95e`);
  full `sh test/v3/run.sh` all `68 x 2 = 136` invocations PASS,
  `RUNSH_RC=0`, `AUX_PIPE_RC=0`.
- Checkhook independent static build (`34_remote_checkhook.log`): build 10s,
  `BUILD_WARN_LINES=0`, `BUILD_ERR_LINES=0`, binary SHA-256
  `f90e85341ad6474397569217681e462c0c08bd7d3f1cf06a9af4960a57ab8557`,
  version `LuaJIT 2.1.1798374001`; selftest PASS; M0-M9 tests and M3-M9 diffs
  default/`-joff` all PASS; `M9_CHECKHOOK_SUMMARY runs=36 failures=0
  probe_rc=0`; probe 8/8 exact, including `table_alloc_loop` result
  `1501500` in all four modes (hits: plain joff line=4007/count=12012,
  plain jit line=4007/count=12012, XI M2 line=3/count=7, XI JIT
  line=11/count=25). No claim of hook-aware XI mcode instrumentation.
- ASan/UBSan selector (`33_remote_asan.log`): independent static copy, GCC
  `-fsanitize=address,undefined -fno-omit-frame-pointer`, version
  `1798374001`, `selected 69 test files x 2 modes`; all 138 invocations pass
  with zero `AddressSanitizer`/`LeakSanitizer` diagnostics and zero failures;
  `ASAN_DETECT_LEAKS=0` (`leak_check=off`), recover-mode UBSan reported
  transparently as `2555` runtime diagnostic lines; `ASAN/UBSAN CHECKS
  PASSED`, `M9_ASAN_REMOTE_RC=0`, `ASAN_PIPE_RC=0`. Selfhost ASan suite was
  explicitly skipped (`V3_ASAN_SKIP_SELFHOST=1`, matching W2 and the
  selector-only plan scope); no strict-zero-UB claim is made.

## Verifier-only non-weakening reconciliations

All failures encountered during W3 verification were verifier-side
reconciliation/parser issues, not candidate source defects; candidate source,
candidate tests, candidate docs, and frozen candidate blobs were never
modified after freeze. Historical diagnostics remain preserved in the log
directory.

1. `v3/verify_m9/trace_audit.lua` and `pre_s2_evidence.lua`: accepted the two
   official `IR_FLOAD(69)` table-array loads and optimizer-duplicated
   loop-entry snapshots only through exact measured op/base/guard/TNEW/FLOAD/
   AREF/ASTORE/PHI/snapshot-row/PC/role assertions, exact sentinel/slot-map
   validation, and no blanket op exemption; fixes to `jitmod.off(..., true)`
   prevented verifier helpers from creating unrelated default traces. The
   audit passes `checks=271 failures=0`.
2. `v3/verify_m9/source_docs_audit.sh`: replaced a blanket `lua_createtable`
   grep that falsely matched the two pre-existing Lua-binding API calls with
   an exact function-context check requiring exactly `xi_jit_stats_lua`
   `lua_createtable(L, 0, 4);` and `lj_xi_jit_reg` `lua_createtable(L, 0, 3);`
   (`2:0`, also `2:0` in base); any other call/context fails. Pass
   `checks=148 failures=0`.
3. `v3/verify_m9/ir_metadata_audit.lua`: resolved canonical LXIR v4 PHI
   definitions coinductively for numeric store-value provenance and allowed
   exactly one dead header frame-slot PHI with matching TNEW defslot,
   `nargs==npreds==2`, exact latch argument index, and other argument
   `CONST nil` (still failing any other TNEW PHI escape); fixed the preload
   negative pcall capture from two returns to `pcall(...)` triple
   (`ok, res, err`) and expected baseline target compile success after a
   rejected preload; corrected independent regression parameter counts
   (`fallback_coercion=2`). Pass `checks=249 failures=0`.
4. `test/v3/xi_ssa_m9_diff.lua`: replaced the fail-closed prep stub with the
   full independent harness listed above; verifier-side fixes were limited to
   recursive nojit of harness helpers, exact snapshot sentinel handling,
   pre-run stats reset in seeded properties, M8 rev-2 top-level helper
   closure, saved rev-1 dump stability fixture, and slot-map acceptance of
   either official TNEW ref; all semantic assertions remained strict. Passes
   default/`-joff` and stress/repeat.
5. `test/v3/xi_ssa_m7_diff.lua`: lifted the verifier-owned historical
   `table_alloc_loop` reject assertion to M9 acceptance with added
   compile-attempt/rejection/trace/blob/bytecode/dump/stale-message checks;
   M5-M8 checks were not weakened (`checks=1439 failures=0`).
6. `v3/scripts/doc_check.sh`: M8 frozen manifest mismatches are accepted only
   for the five paths intentionally superseded by M9 and only when actual
   SHA-256 equals the exact frozen M9 manifest entry; M9 parser is
   unconditionally fail-closed with no pending exemption; combined doc counts
   match actual tree and `failures=0`.

## Remote cleanup proof

`35_remote_cleanup_proof.log` records a mount/container/process inspection at
`2026-12-28T12:04:53Z` (not a name filter): `RUNNING_CONTAINERS=0`,
`BAD_MOUNT_COUNT=0`, `NO_RUNNING_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`,
`NO_CONTAINERS_MOUNTED_ON_LUAJIT3_WORKSPACES`, remote `/proc` cmdline
`REMOTE_MATCH_PROC_COUNT=0`, remote `/proc` mountinfo
`PROC_MOUNTINFO_LUAJIT3_COUNT=0`, remote temp residue
`REMOTE_TMP_COUNT=0`, workspace temp residue `REMOTE_WS_TMP_COUNT=0`, local
cmdline `LOCAL_MATCH_PROC_COUNT=0`, `REMOTE_CLEANUP_PROOF=PASS`, and unrelated
exited containers (`vk74-build`, `vk74-pkgs`, `sbe-build`,
`xenodochial_gagarin`) remain untouched. No M9 verification
container/process/temp residue remains.

## Scope, limitations, and non-claims

- Accepted M9 slice is only the frozen bounded body-local fresh `TNEW` plain
  array (`hbits==0`, fixed in-capacity keys, straight-line numeric body,
  preceding-store forwarding, no escape/TDUP/dynamic keys/hash growth/calls/
  branches/PHIs with allocation/barriers/metamethods/strings/FFI/coroutines/
  varargs/child/nojit/ILOOP); general tables, `CAT`/`LEN`, and wider shapes
  remain honest rejects.
- Remote x64 GC64 Linux only. No ARM64/RV64 runtime support, no performance/
  speedup or LuaJIT 3.0 claim, no general VM/IR unification, no default
  promotion, no hook-aware XI mcode instrumentation, no selfhost ASan claim,
  no strict-zero-UB claim, and no claim that W3 accepts or merges the
  candidate. W3 performed no push, no upstream merge, and no CNB action; the
  lead owns final acceptance/merge/push.
- Checked/reported limits: `ASAN_DETECT_LEAKS=0` with LeakSanitizer off;
  recoverable UBSan lines reported transparently; checkhook probe exercises
  hook behavior/reentrancy only; W2 pre-S2 material was audited and
  independently rerun on the exact binary but no timing benchmark was run.

## Evidence log inventory (`/workspace/luajit3/coord/x64/m9_verify_logs/`)

Final evidence: `25_remote_sync_pre_s2_evidence.log`,
`26_remote_rebuild_core.log`, `27_remote_verify_core.log`,
`28_remote_candidate.log`, `29_remote_aux.log`,
`30_remote_repeat.log`, `31_remote_stress.log`,
`32_remote_determinism.log`, `33_remote_asan.log`,
`34_remote_checkhook.log`, `35_remote_cleanup_proof.log`, plus
`03_remote_sync_clean.log`, `04_remote_build.log`,
`05_remote_probe_trace_raw.log`, `17_remote_rebuild_audit_fix2.log`,
`18_remote_source_ir_meta_audit_fix2.log`,
`20_remote_rebuild_m9_diff.log`, `23_remote_rebuild_m9_diff_fix.log`,
`24_remote_m9_diff_fix_audits.log`. Intermediate diagnostics and historical
verifier-side failures are preserved honestly: `07_remote_probe_audit_reconciled.log`
(failed because `sync --clean` removed the built binary before the rerun),
`14_remote_source_ir_meta_audit.log` (initial verifier audit false positives),
`15_lxir_diag.log` (canonical LXIR dump diagnostics),
`21_remote_m9_diff_and_ir.log` (initial verifier harness failures),
and sync logs `06`, `10`, `12`, `16`, `19`, `22`. Remote workspace
`luajit3_x64_m9_verify` contains the synced test tree and built binary; local
verifier worktree has no generated binaries or objects.

## W3 identity

- Verifier worktree: `/workspace/luajit3/wt_x64_m9_verify`; branch
  `v3/x64-m9-verify`; merge baseline `82036f62e1ceaf75d693a9dc8f8a96e220cf6abd`
  (tree `b58166dbd55176e0c69671706c80ac986428558c`).
- Final proof commit/tree and proof file SHA-256 are recorded in
  `/workspace/luajit3/coord/x64/m9_verify_track.md` and the final W3 report
  after the clean final commit. W2 worktree `/workspace/luajit3/wt_x64_m9_impl`
  and `src/*` were not edited by W3.
