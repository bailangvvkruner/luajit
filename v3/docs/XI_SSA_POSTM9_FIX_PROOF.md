# X64 W3 independent post-M9 fix verification proof (PASS)

STATUS=PASS

This is the W3 verifier-owned independent verification proof for the frozen
W2 post-M9 fix candidate `75deb7cc8eb7eac5dc1368228e997169b2dffa4b` (tree
`930f9a3a35340f996d211f051eff7772ad354a10`, branch `v3/x64-postm9-fix`,
relver `1798471361`, base `4b43a13daf3bbce36b248efdcf53fc4a5cf9a930`, base
tree `7a088af5c5139ae582fd9be3d94345d4a1870e4a`). It records an independent
PASS on the exact frozen candidate blobs and exact remote default/checkhook
binaries. W3 reports verification evidence only; the lead retains final
acceptance, merge, and push decisions. No integration merge or remote push was
performed by W3.

## Frozen identity and boundary

- Approved candidate scope: exactly six changed paths from base ---
  `src/lj_xi_jit.c`, `src/lj_record.c`, `src/lj_record.h`,
  `src/Makefile.dep`, `test/v3/xi_ssa_postm9_fix.lua`, and
  `v3/docs/XI_SSA_POSTM9_FIX.md` --- implementing lead-approved CORE-01
  (shared volatile hookmask guard), CORE-03 (unordered NaN known-comparison
  semantics), CORE-08 (behavior-neutral dead-check cleanup), and BLD-02
  (direct-include Makefile.dep dependencies).
- Verifier merge commit on branch `v3/x64-postm9-fix-verify`:
  `986077d03d8a1d9c2470f99cd0694c9bdb992ced` (tree
  `7a275029fe5fad93d2cdb0eab2a8907a504445a1`), two parents
  `b39752ea815be1fa140dc684d429df638bf17a85` (prep) and
  `75deb7cc8eb7eac5dc1368228e997169b2dffa4b` (frozen candidate). Candidate
  core/test/doc blobs were preserved byte-identically; `git diff 75deb7cc HEAD
  -- <six candidate paths>` is empty.
- Frozen manifest `v3/verify_postm9_fix/frozen_candidate.sha256` has 26 exact
  entries (10 core, M3-M9 plus new post-M9 test, M3-M9 plus new post-M9 doc;
  SHA-256 `2678eeaf8302c18eb1950c5258cd1a80120bf41a78826cba446843e2fa4ad70b`);
  `manifest_check.sh` passed `mode=frozen checks=62 failures=0 entries=26/26`
  locally and remotely. Verifier-owned paths (including `v3/verify_postm9_fix/`,
  `test/v3/xi_ssa_postm9_fix_diff.lua`, proof, and historical M8/M9 verifier
  trees) are forbidden in the candidate manifest.
- Frozen gate values `v3/verify_postm9_fix/gate_values.txt` (`status=FROZEN`,
  SHA-256 `bb09e900ce8d2b694cbaf7ffd65c7df1a31e7b33f103c1644f6b6c5321c54c56`)
  preserve the full 25-field `postm9-fix-gate-values-v1` schema. Default gate
  values equal the unchanged frozen M9 `table_alloc_loop` defaults:
  `loop_patch_pc=5`, `loop_entry_pc=6`, `default_ir_instructions=32`,
  `default_ir_nk=12`, `default_mcode_bytes=410`, `default_exit_count=10`,
  `default_snapshot_count=10`, `default_ir_loop=1`, `default_ir_phi=5`,
  `default_ir_tnew=2`, `default_ir_aref=4`, `default_ir_aload=0`,
  `default_ir_astore=4`. Measured checkhook gate values are
  `checkhook_binary_version=LuaJIT 2.1.1798471361`,
  `checkhook_binary_sha256=1a4305a0d89b17adb2e879ed7d91bce64376465a70de5e523754aa1f88715588`,
  `checkhook_xload_count=2`, `checkhook_band_mask=12`,
  `checkhook_eq_guard_count=2`, `checkhook_snapshot_pos=6`,
  `checkhook_snapshot_nslots=8`, `checkhook_hook_probe_checks=10`,
  `core03_nan_known_branches=12`, `make_dep_lj_xi_o=lj_strscan.h`,
  `make_dep_lj_xi_jit_o=lj_state.h,lj_tab.h,lj_strscan.h`.
- Immutable historical M8/M9 artifacts remain byte-identical and pinned by
  `manifest_check.sh`, `source_docs_audit.sh`, `m9_history_check.sh`, and
  `doc_check.sh` (M9 manifest `8e10206b...d92eb0`, M9 proof
  `046c8d56...f7962`, M9 gate `59ce7357...61b7a51`, M9 pre-S2 evidence
  `070be471...f8c33`, M9 test `5b83d059...4027`, M9 diff
  `2749243a...be208`, M8 manifest `aaaf2f73...e7da2`, M8 proof `0142759b...70aa`).
  Historical M9 manifest supersession is exact and conditional only for
  `src/lj_xi_jit.c`, `src/lj_record.c`, and `src/Makefile.dep` when the frozen
  new manifest contains the exact actual hash (`m9_history_check` 36 checks,
  0 failures). Base source aggregate over the other 173 tracked `src` paths is
  `176309aeb92c480e28af0a9207b64548d8281b8a5e77d46f4dbfd4308ba27b7f`.
- Verifier C2 current-tree snapshot `v3/verify_c2/frozen_tree.sha256` was
  refreshed explicitly as a current-tree snapshot (NOT a historical M0-M5
  freeze; SHA-256 `9cd505d28bddffc6d69873d32edba96a9a023ba4bca7835506019d02837c403c`).
  `sha256sum -c` passed all 39 entries locally and remotely;
  `v3/verify_c2/manifest_failclosed_test.sh` passed `checks=5 failures=0`
  (positive fresh manifest plus three negative tamper/missing-entry/missing-file
  cases plus current-tree snapshot check) locally and remotely.

## Remote clean builds and default verification

All remote operations used the existing Docker image
`owbuild-builder:bookworm` via `owbuild.py` (`--network host`, remote workspace
`luajit3_x64_postm9_fix_verify`), every remote command under
`flock /workspace/luajit3/run.lock` with outer and inner timeouts, no image
rebuild, and no local compile. The synced tree excludes generated/build files;
numeric relver `1798471361` was materialized in both `.relver` and
`src/luajit_relver.txt` inside the remote container.

- `003_remote_build.log`: clean default static build `BUILD_RC=0`,
  `BUILD_WARN_LINES=0`, `BUILD_ERR_LINES=0`, `BUILD_ROLLING_LINES=0`, version
  `LuaJIT 2.1.1798471361`, binary SHA-256
  `09fc3c7326db59ec648b68df7e9513809ac74a74abb916f9ad409f3e36a0e84e`
  (matching W2's frozen default candidate build claim). All 10 core source
  hashes matched the frozen manifest, including `src/lj_xi_jit.c`
  `bef6d358...32bc`, `src/lj_record.c` `8c1311e1...96b4`,
  `src/lj_record.h` `39aa2793...623d`, `src/Makefile.dep`
  `a7737b83...30f0`; manifest 26/26 passed before and after build.
- `005_remote_verify_core.log`: `PASS xi_postm9_fix_verify_core failures=0`
  (`CORE_RC=0`). Manifest 62/0 entries 26/26; `m9_history_check` checks=36/0;
  selftest `SELFTEST true`; post-M9 `source_docs_audit.sh` checks=173 failures=0
  (base boundary, CORE-01/03/08, BLD-02, serializer/flags, candidate docs/test
  and proof PASS status); M0-M9 plus preload and post-M9 candidate tests all
  PASS in default and `-joff` (including `xi_ssa_m9.lua` and
  `xi_ssa_postm9_fix.lua`); all differentials default/`-joff` rc=0 with
  identical stdout SHA-256 per label:
  `xi_ssa_diff` 13410 checks `8ddc0c7e...f83d`, `xi_ssa_m1_diff` 8442
  `d52b1497...6ef50`, `xi_ssa_m2_diff` 5262 `9f8b9ee2...e7af`,
  `xi_ssa_preload_diff` 1131 `638b8846...1824`, `xi_ssa_m3_diff` 926
  `980174e5...3bc`, `xi_ssa_m4_diff` 2045 `371496b1...b315`,
  `xi_ssa_m5_diff` 1928 `434d165e...5f01`, `xi_ssa_m6_diff` 1359
  `1da68e55...cb542`, `xi_ssa_m7_diff` 1439 `654fe4c5...0888`,
  `xi_ssa_m8_diff` 425 `76eba05b...1ce0e`, `xi_ssa_m9_diff` PASS
  `3b7f2ced...d01f`, and new `xi_ssa_postm9_fix_diff` checks=168
  digest=d2959585 `3bc4e465...2aa3d5`. M9 historical regression:
  `xi_m9_trace_audit` 271/0, `xi_m9_ir_metadata_audit` 249/0,
  `xi_m9_pre_s2_runtime_probe` 261/0, `xi_m9_pre_s2_probe_audit` 67/0; M8/M7/
  M6/M5 historical trace+IR audits all PASS (153/138, 208/470, 1739/429,
  904/163). Default M9 gate values and trace/IR shape are unchanged.
- `011_remote_probe.log`: `PASS xi_postm9_fix_remote_probe failures=0`;
  new diff default/`-joff` checks=168 digest=d2959585 identical SHA
  `3bc4e465...2aa3d5`; direct bench smokes `table_alloc_loop` n=1000
  checksum=1501500 (default and `-joff`), `call_helper_loop` 46686,
  `fallback_coercion` 500500, `table_store_loop` 49906 all rc=0.

## Checkhook verification (`010_remote_checkhook.log`)

- Isolated checkhook static build from copied pristine tree with
  `XCFLAGS="-DLUAJIT_ENABLE_CHECKHOOK"`: 7s, `BUILD_WARN_LINES=0`,
  `BUILD_ERR_LINES=0`, binary SHA-256
  `1a4305a0d89b17adb2e879ed7d91bce64376465a70de5e523754aa1f88715588`
  (matching W2's frozen checkhook claim), version `LuaJIT 2.1.1798471361`;
  checkhook `xi._verify_selftest()` true; manifest 26/26.
- Checkhook test coverage: M0-M2/preload/candidate tests default and `-joff`
  PASS; M6/M7/M8/M9 and M3-M9 tests `-joff` PASS; candidate
  `xi_ssa_postm9_fix.lua` PASS default and `-joff`; new diff checks=168
  default/`-joff`/default-vs-checkhook stdout SHA identical
  `3bc4e465...2aa3d5`.
- IR audit `checks=35 failures=0` on ordinary and XI `table_alloc_loop` traces:
  ordinary `nins=35 nk=15 nexit=5`, XI `nins=38 nk=16 nexit=10`; both contain
  two complete volatile hookmask guard chains (`XLOAD op70 op2=2`, `BAND`
  mask=12, guarded `EQ 0`) at rows 1-3 and loop-body copy 19-21 after
  `IR_LOOP`; entry guard `EQ@3` precedes first body effect row 4; snapshot #0
  of the XI trace is at `pos=6` with `nslots=8`. Measured values are frozen in
  `gate_values.txt` (`xload_count=2`, `eq_guard_count=2`, `band_mask=12`,
  `snapshot_pos=6`, `nslots=8`); no exact default `32 nins/410 mcode` values
  are reused for the checkhook build.
- Hook probe `records=10 resume_failures=0 failures=0`: line/count hooks on
  `table_alloc_loop` `plain_joff=plain_jit=xi_jit` exact result 1501500 with
  exact hits parity line 4004 / count 12005 in all three modes; non-idempotent
  `t.c` store loop line/count exact result `210/21`, `table_c=20`, hits 84/166
  in plain_joff and xi_jit with no replay; hook-off resume on the same XI trace
  yields `210/21`, `table_c=20`, `built=1 aborts=0`.
- Checkhook claim boundary: this verifies guard service, IR guard shape,
  hook-exit parity/no-replay and resume for the accepted XI loop trace; it does
  not claim hook-aware XI mcode instrumentation or inlined XI frame line events.
- Frozen historical M3-M8 default-mode tests reject the newly added guard IR
  ops (70/33/8) under exact pre-CORE-01 allowed/forbidden lists, and M9 asserts
  exact default `32 nins/410 mcode`; those exact default-shape checks are run
  on the default build in `005_remote_verify_core.log` and are not reused under
  the checkhook build. No frozen test was edited or weakened. Intermediate
  checkhook logs `006`/`007` preserve that observed expected shape mismatch;
  final checkhook log `010` passes all applicable checkhook checks.

## Strict UBSan, C2 snapshot and cleanup

- `012_remote_strict_ub.log` (`v3/verify_c2/remote_strict_ub.sh`): strict XI
  scope build (UBSan symbols `lj_xi.o=5`, `lj_xi_lower.o=5`; binary SHA
  `a47cce50c5287942f82dee37c88df47ee3696f1bcd5050769a6585a80bd70d21`; 13s;
  `BUILD_WARN_LINES=1`, `BUILD_ERR_LINES=0`) passed `C2_UBSAN_SUMMARY
  mode=strict scope=xi runs=54 ub_lines=0 failures=0` and strict whole-tree
  probe `mode=strict scope=all runs=133 ub_lines=0 failures=0` (strict zero UB
  for `lj_xi*` and whole-tree probe); recover-mode XI baseline `runs=54
  ub_lines=1161 failures=0`, recover whole-tree `runs=133 ub_lines=2428
  failures=0`, `RECOVER_XI_SOURCE_UB_LOCATIONS=0`, `C2_STRICT_UB_SUMMARY
  strict_xi_rc=0 strict_all_rc=0 recover_xi_rc=0 recover_all_rc=0`;
  recoverable diagnostics are in non-XI parser/emit/asm files and tolerated.
- `013_local_c2_frozen_check.log` and `014_remote_c2_and_cleanup.log`:
  local and remote `sha256sum -c v3/verify_c2/frozen_tree.sha256` all OK,
  `manifest_failclosed_test.sh` checks=5 failures=0; remote cleanup script
  `POSTM9_REMOTE_CLEANUP_LEFTOVERS=0`,
  `POSTM9_REMOTE_CLEANUP_PROOF=PASS`.
- `015_remote_host_cleanup_proof.log`: `RUNNING_CONTAINERS=0`,
  `NO_MATCHING_CONTAINERS`, `NO_MATCHING_PROCESSES`,
  `NO_MATCHING_MOUNTINFO`, `REMOTE_TMP_MATCH_COUNT=0`, `WS_EXISTS=1`,
  `WS_TOP_PROBES=0`, `WS_CHBUILD=0`, `WS_BUILT_BIN=1`, built binary SHA
  `09fc3c73...e84e`; no orphan container/process/mount/temp residue.

## Verifier-side reconciliation notes (no candidate edits)

Candidate core/test/doc files and frozen historical M8/M9 files were never
edited. All intermediate failures were verifier-side harness/workspace issues
and remain preserved in the log directory: initial sync excluded `src/host`
(`002_remote_build_initial_sync_exclude_host.log`); new diff harness fixes
(trace `nins` field, accepted store shape, M8 literal fixture) in commits
`6c8f7e57`/`610c8335`/`06965567`; checkhook probe packed returns/filtered hits/
stats reset; checkhook gate scope for frozen default-shape tests; measured
checkhook gate schema restored to all 25 fields (`gate_values.txt`); C2
current-tree snapshot refreshed in commit `ae3363fe`. Final evidence is log
`010`, `011`, `012`, `014`, `015` and core log `005`; intermediate diagnostics
`006`-`009` are retained honestly. `v3/scripts/doc_check.sh` and
`source_docs_audit.sh` expected final proof `STATUS=PASS` and are rerun locally
and remotely after this proof update.

## Deferred / non-claims

- Optional wrappers `remote_asan.sh`, `remote_repeat.sh`,
  `remote_determinism.sh`, `remote_stress.sh`, and dedicated post-M9
  `pre_s2_probe_audit.sh` were not present in the frozen verifier scaffold and
  were not run; no ASan, stress, repeat, determinism, or full `test/v3/run.sh`
  claim is made. Required core/checkhook/probe/strict-UBSan/C2/cleanup gates
  passed as logged.
- No hook-aware XI mcode instrumentation, no inlined XI frame line events, no
  general XI-SSA/VM replacement, no performance/speedup claim, no non-x64
  runtime validation, no selfhost ASan claim; strict UBSan zero-UB claim is
  limited to the logged `lj_xi*` strict scope and strict whole-tree probe, with
  recover-mode baseline tolerated only outside XI sources.
- Evidence logs: `/workspace/luajit3/coord/x64/postm9_fix_verify_logs/001..015`
  plus intermediate `001b`-`001f`, `002_remote_build_initial_sync_exclude_host`,
  `008`/`009` diagnostics. Final report:
  `/workspace/luajit3/coord/x64/postm9_fix_verify.md`.
