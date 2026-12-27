# XI-SSA M4 independent verification proof

Candidate verification branch: `v3/core-xi-m4-verify` (local; no remote
publication), worktree `/workspace/luajit3/wt_xi_m4_verify`, exclusive remote
workspace `luajit3_verify_xi_m4`.
Integrated-tree verification branch: `v3/core-xi-m4-verify-integ` (local; no
remote publication), worktree `/workspace/luajit3/wt_xi_m4_verify_integ`,
exclusive remote workspace `luajit3_verify_xi_m4_integ`.
Logs: `/workspace/luajit3/coord/xi_m4_verify_logs/`.

## Verdict

**Candidate frozen commit `7b0264f5a353b1321419ce33bdad7dade90ac938`
(`v3/core-xi-m4`) PASS for the closed M4 read-only table-load JIT slice on
remote x64 Linux.**

- **Confirmed production defects: none** in the exercised M4 slice.
- **Verifier-side harness note:** an intermediate run of the independent M4
  harness (log `14_runsh_full.log`) had one failure because fresh-prototype
  abort probes assumed a warm loop would always trigger a trace attempt; the
  shared hashed hotcounter table can suppress attempts after address reuse.
  The verifier harness was made robust by using bounded warmups and large
  single-call warm loops (`40000` iterations) for initial abort probes. This is
  a harness assumption, not a candidate production defect. Final repeated
  default/`-joff` runs are deterministic and PASS.
- **Candidate-tree historical state:** on the untouched candidate tree, the
  verifier-owned historical `test/v3/xi_ssa_m3_diff.lua` retains old M3
  rejection-message expectations and fails 12 message checks in both modes
  (`05_probe_build.log`). This is expected from the M4 message lift, not a
  production defect. The verifier branch updated that harness truthfully to
  M4 messages while preserving all substantive M3 checks; it now passes both
  modes with identical stdout.
- **Integrated-tree rerun PASS:** integrated base commit
  `ce48013e1eaf53cce7438d8a7a67c4a3eb74ff50` (epoch `1798359117`) PASS on
  remote x64 for the closed M4 slice; see the integrated-tree section below.
  The lead's later `06c69c17` commit is docs-only on top of `ce48013e` and was
  not part of this worktree base.
- **Remaining limits:** remote x64 Linux only; arm64/rv64 runtime behavior is
  unverified. No performance, zero-warmup, zero-bytecode or full LuaJIT 3.0
  claim is verified or made. ASan/UBSan run had 0 ASan/LSan findings and
  tolerated pre-existing recover-mode UBSan diagnostics; strict zero-UB was
  not run. ASan selfhost was skipped by contract.

## Candidate identity and immutable boundaries

- Candidate commit: `7b0264f5a353b1321419ce33bdad7dade90ac938`
  (`docs(xi): record final committed M4 validation identity`)
- Candidate commit epoch / remote `.relver`: `1798349186`
- Base: `dab1c711` (`docs: point root README at final integration head`)
- Candidate commits: `7ff497de` (M4 JIT slice), `da35ede6` (M4 table-loop and
  differential tests), `de716a10` (M4 docs/gate), `7b0264f5` (validation
  identity).
- Candidate source changes are limited to `src/lj_xi.h` (eligibility comment
  only), `src/lj_xi_jit.c`, and `src/lj_xi_lower.c`.
- `LXIR_VERSION=4` and `XIB1` format 2 are unchanged. The independently checked
  unchanged core files match base hashes:
  - `src/lj_xi.c` `73db889a4d784c27532467dd54cdf50de7f3c067310b55333085d4c931d3cde6`
  - `src/lj_xi_ser.c` `72f0de945c23fc295fb712e25dd20b186e4dca70c54a1ce0ea08fbe0d1c5a43a`
  - `src/lj_record.c` `dedfd6900cee0f9d6c031665c31b594e7734252ace563bed1afe9aaf586db5e8`
  - `src/lj_trace.c` `6f63f9cb3ca6623df1df6eed558cfab880d0153337df1d41bc376659bbc9516f`
  - `src/lj_jit.h` `42c96ec298296ae0e71ccfa92ba06086629782122d95af4c98fa73d287c92881`
  - `src/Makefile.dep` `cd8eec10ef6d5c67a3f85d383ef043f7585c6c6d1c326eb6fb06e5f34e6f98e3`
- Candidate changed source hashes verified remotely:
  - `src/lj_xi.h` `80a6dcd6d7536457cb467f18c8fdb776279de98fcac193d56882d422d06e91f7`
  - `src/lj_xi_lower.c` `4fccef2dae3f707235ffd70afa84390efd07031afd4145e9cc2df23a23b7ab86`
  - `src/lj_xi_jit.c` `ecdcd4211b47972c0d5758a3d43fd0f3c85c7a26f4f0d7344f7ffd20ca0e538b`

Remote clean build (`.relver` injected inside the container from epoch
`1798349186`): RC=0, 0 warning lines, 0 error lines, 0 rollback lines;
`LuaJIT 2.1.1798349186`; `src/luajit` SHA-256
`e9804829b4d506bdb3b90db23d5af4b0c82f1e2738016de8f6b6eb33c939efd5`
(logs `06_verify_build.log`, `08_verify_rebuild.log`,
`10_verify_rebuild.log`, final rebuild `22_final_clean_build.log`).

## Verifier-owned artifacts

No production source was fixed or modified on this branch. Verifier artifacts:

- `test/v3/xi_ssa_m4_diff.lua`: replacement independent differential/edge
  harness, **2046 checks** in both default and `-joff` modes, identical stdout
  SHA-256 `0c76a3c71e04c975396921fca2bc1a182bc3c4f9b9b5a44837a38cfed141c0fc`.
- `test/v3/xi_ssa_m3_diff.lua`: updated for M4 rejection messages and extended
  with M4-lift numeric/table-loop checks while retaining substantive M3 shape
  coverage; **918 checks** in both modes, identical stdout SHA-256
  `d2d0fe56987a10b4991e59e8bdb5e89a0e178e702b0caaf98a669f0043203deb`.
- `v3/verify_m4/trace_audit.lua`: independent trace authenticity, root
  restriction, guard-exit, snapshot, lifecycle, deep-stack and wide-frame
  audit; **1343 checks**, 0 failures.
- `v3/verify_m4/source_docs_audit.sh`: independent source/serializer/docs
  honesty and count audit; **69 checks**, 0 failures.
- `v3/verify_m4/remote_*.sh` and `probe_trace.lua`: remote build/candidate/
  pointer/core/repeat/aux harness drivers and trace probe.
- `v3/docs/XI_SSA_M4_PROOF.md` (this file) and
  `/workspace/luajit3/coord/xi_m4_track.md`.

Candidate-owned `test/v3/xi_ssa_m4.lua` was left untouched and passes both
modes (final log `21_candidate_suite_final.log`). The verifier branch replaces
the implementation-owned M4 differential harness as planned; the candidate
log `02_candidate_build_tests.log` records the original candidate-owned
249-check M4 harness passing both modes before replacement.

## H36–H44 verification results

### H36 v4/verifier stability

- `_verify_selftest()` returned `true` (`06`/`10`/`15`/`21`).
- Candidate M0, M1, M2, preload, M3, M4 tests pass default and `-joff`
  (`21_candidate_suite_final.log`); M3/M4 differential harnesses pass both
  modes with identical stdout as above.
- `LXIR_VERSION=4` and `XIB1` format 2 unchanged; no serializer, M2 runtime,
  recorder, trace core or `Makefile.dep` changes; independent source audit
  (`source_docs_audit.sh`) passes 69 checks.
- Preload/forge/roundtrip/line-mutation coverage in the independent M4 harness
  passes both modes; candidate selftest negative table-loop mutations pass via
  `_verify_selftest()`.

### H37 eligibility/API isolation

- Independent M4 harness covers accepted `TGETS`/`TGETB`/numeric-key `TGETV`
  loops, header/latch/table reads, table aliases/multiple bases, dead/live
  numeric PHIs, multi-return/extra args, and negative eligibility/API matrix
  with exact M4 rejection messages. All 2046 checks pass both modes.
- Rejections include stores (`TSET*` local and parameter-table variants),
  allocations, table PHIs, TGET-result bases/carried/equality values, dynamic/
  nonnumeric keys, string/CAT/LEN, calls/upvalues/NOT/boolean PHI/branches/
  nested/two-loop/return-in-loop/short-circuit, vararg/child/global/`for`;
  bytecode/dump/M2 stats remain untouched.
- Candidate M2 wrapper survives JIT rejection; M2 stats are unchanged by M4
  compile, rejection, warmup and guard exits (harness assertions pass).
- Independent source audit checks the closed-builder guards, official root/side
  hooks, raw `lj_record_idx` with `idxchain=0`, metatable-null guard, typed
  SLOADs, and absence of direct mcode/bytecode-patching writes.

### H38 genuine XI-built table trace

- Independent `trace_audit.lua` passes 1343 checks on a real table-loop root
  trace: typed `IR_SLOAD` `IRT_NUM`/`IRT_TAB` with guard, `FLOAD IRFL_TAB_META`
  plus null `EQ` metatable guard, raw `AREF/ALOAD` and `HREFK/HREF/HLOAD`,
  `ABC`/type guards, numeric arithmetic/comparison guards, `IR_LOOP`/PHIs,
  non-empty mcode with non-zero address/loop offset, exactly one
  `BC_LOOP→BC_JLOOP` patch, snapshots at loop entry and all table source PCs
  plus exit, and no store/allocation/call/upvalue ops or side traces.
- Root restrictions are checked: zero-trip calls cannot build non-loop/root
  traces; side traces are blocked on guard exits; stats `trace_built` and
  `trace_aborts` behave as documented.

### H39 table differential semantics

- Independent deterministic M4 harness (2046 checks) covers array/hash/
  missing-key tables, string/byte/numeric/negative/fractional/`-0`/large/NaN
  keys and values (int/num/string/nil/bool/table), metatable `__index`/
  `__newindex`/weak-table behavior and exact invocation counts, shape/value/
  type mutations and restore, all numeric arithmetic/comparisons with
  NaN/inf/`-0`/div/mod edges, coercion and exact `pcall` errors, and
  default/`-joff` stdout identity.
- Candidate M4 and M3 tests and independent M3 harness also pass default and
  `-joff`; M2 isolation checks pass.

### H40 guard/deopt exactness and progress

- Independent harness forces exits on metatable added after build, missing
  field/array reads, shape/resize/rehash changes, nonnumeric values,
  parameter-key string/bool/nil/NaN keys, header table comparisons, zero-trip
  exits and line hooks. Results match oracle captures, metamethod counts are
  exact once per read where applicable, repeated exits terminate without side
  traces, and root trace attachment remains intact.
- `trace_audit.lua` additionally verifies guard-exit repeated progress, line
  hook resume, param-key guard exits, header table guard exits and no side
  trace compilation on those paths.

### H41 lifecycle/preload/GC

- `trace_audit.lua` verifies `jit.flush` detach/rebuild, `jit.off`/`jit.on`
  disable/rebuild, GC retention, weak-table metatable guard behavior,
  `string.dump`/`loadstring` trace rebuild and dump stability, deep stack
  (70 levels) and near-limit wide frame (180 locals) table loop, all PASS.
- Independent harness verifies `XIB1` format 2 / LXIR v4 deterministic blob,
  preload/M2 wrapper/JIT trace/rebuild dump stability, forged CRC/magic/version/
  flags/paramreq/defslot/TGETS key/TGETB range/TGETV key-def/CONST rejection,
  line-only mutation acceptance, and target recoverability after failed
  preload. All pass both modes.

### H42 `-joff`/disabled behavior

- Full `sh test/v3/run.sh` passed **58×2=116** invocations: 58 JIT lines and
  58 `-joff` lines, RC=0, no failures (`16_runsh_full.log`).
- M4 independent differential stdout SHA is identical default/`-joff`
  (`0c76a3...`), M3 updated harness identical (`d2d0...`), and repeated runs are
  stable: M4 5× each mode, M3 3× each mode (`20_repeat_diff_final.log`).
- Under `-joff`, trace checks observe zero attached trace and unchanged abort
  stats; candidate M0–M4 tests pass both modes. ASan/UBSan selector passes both
  modes (below).

### H43 independent proof/remote gates

All commands used the remote Docker builder via `owbuild.py` with exclusive
workspace `luajit3_verify_xi_m4`, serialized through
`timeout N flock /workspace/luajit3/run.lock -c "..."`; sync excluded `.git`,
`*.o`, `src/luajit`, `*.a`; numeric `.relver=1798349186` was materialized
inside the container.

| Check | Result | Log |
|---|---|---|
| Clean sync/build | RC=0, 0 warning/error/rollback, `LuaJIT 2.1.1798349186`, binary SHA `e9804829...efd5` | `06`, `08`, `10`, `22_final_clean_build.log` |
| Candidate selftest/tests | `_verify_selftest() true`; M0–M4/preload/M4 diff PASS default & `-joff` | `21_candidate_suite_final.log` |
| Independent M3 diff | 918 checks PASS both modes; stdout SHA `d2d0...` identical | `15_verify_core_robust.log` |
| Independent M4 diff | 2046 checks PASS both modes; stdout SHA `0c76a3...` identical | `15_verify_core_robust.log` |
| Repeat stability | M4 5× default + 5× `-joff`, M3 3× each; identical SHAs, 0 failures | `20_repeat_diff_final.log` |
| Independent trace audit | 1343 checks, 0 failures | `15_verify_core_robust.log` |
| Independent source/docs audit | 69 checks, 0 failures | `15_verify_core_robust.log`, `23_final_doc_check.log` |
| Full `test/v3/run.sh` | 58 JIT + 58 `-joff` = 116 invocations, RC=0, no failures | `16_runsh_full.log` |
| `matrix.sh` | `pass=60 skip=3 fail=0`, `MATRIX CHECKS PASSED` | `17_matrix.log` |
| `test_platform_policy.sh` | `pass=70 fail=0` | `18_aux_platform_doc_seed.log` |
| `doc_check.sh` | `failures=0`, `DOC CHECK PASSED`; 58 scripts, xi 12, quick 56, ASan 59×2=118 | `18_aux_platform_doc_seed.log`, `23_final_doc_check.log` |
| `seed_check.sh` | all seed checks passed, RC=0 | `18_aux_platform_doc_seed.log` |
| ASan/UBSan selector | 59 files×2=118, `ASAN/UBSAN CHECKS PASSED`, 0 ASan/LSan, 2143 pre-existing recoverable UBSan lines; selfhost skipped by contract | `19_asan_ubsan.log` |
| Integrated-tree (`v3-integ`) rerun | **PASS** at base `ce48013e`; see integrated-tree section (build 0 warnings, M4 2046, M3 918, trace 1343, source/docs 69, run.sh 116/0, doc_check 0) | `24`, `25`, `26`, `27`, `28` |

### H44 honest limits audit

- Independent `source_docs_audit.sh` (69 checks) passes; `doc_check.sh`
  failures=0 after adding this proof (final log `23_final_doc_check.log`).
- M4 doc and status counts match the actual tree (58 scripts, 12 xi, 56 quick,
  116 default invocations, ASan selector 59 files×2=118).
- Docs explicitly state non-support for stores, allocations, calls, upvalues,
  globals, varargs, `for`, CAT/LEN, FFI/child, metatables/metamethod execution
  in traces, table PHIs, table loads as bases, dynamic keys, body branches,
  nested/multiple loops, loop returns, side traces, LXIR v5/format change,
  arm64/rv64 runtime validation, performance, zero-warmup/zero-bytecode and
  full LuaJIT 3.0.
- M4 doc notes historical candidate-tree state (verifier-owned M3 diff stale
  messages); verifier branch proof records the truthful M3 harness update.

## Confirmed defects, observations, and suggestions

- **Confirmed production defects:** none observed within the closed M4 scope.
- **Non-defect observations:**
  - Candidate historical M3 verifier harness fails 12 old-message checks on
    the candidate tree; resolved on verifier branch by truthful M4-message
    update, preserving all substantive M3 checks (918 checks pass both modes).
  - Independent M4 harness needed hotcounter-collision-robust warmups and abort
    probes; fixed verifier-side, no production change requested.
  - Recover-mode UBSan diagnostics increased from candidate harness count to
    2143 lines under the larger independent harness; all tolerated pre-existing
    core diagnostics, 0 ASan/LSan, strict zero-UB not claimed.
- **Suggestions (non-blocking):** when integrating M4, carry the verifier-owned
  M3 diff update and independent M4 harness forward, and update candidate
  validation-record prose to describe the verifier branch's 116/0 run rather
  than the candidate-tree stale-M3-diff caveat. No production fix is requested.
- **Remaining risks:** integrated-tree behavior is re-verified PASS at base
  `ce48013e` in the section below; arm64/rv64 runtime unverified;
  performance/warmup/bytecode-execution properties unclaimed; recover-mode
  UBSan tolerated by existing policy.


---

## Integrated-tree (`v3-integ`) re-verification

**Verification base used:**
`ce48013e1eaf53cce7438d8a7a67c4a3eb74ff50` (`fix(v3): close audit
dependency/parse findings and add Stage B stale-doc guards`), commit epoch
`1798359117`. Branch `v3/core-xi-m4-verify-integ`, worktree
`/workspace/luajit3/wt_xi_m4_verify_integ`, exclusive remote workspace
`luajit3_verify_xi_m4_integ`. Numeric `.relver=1798359117` was materialized
inside the container. All remote build/test commands used `owbuild.py` under
`timeout N flock /workspace/luajit3/run.lock -c ...`, serially; sync excluded
`.git`, `*.o`, `src/luajit`, `*.a`.

The lead announced `06c69c17` as a docs-only commit on top of `ce48013e` after
this worktree had been created; this integrated verification snapshot remains
based on `ce48013e` and did not verify `06c69c17`.

### Integrated-tree verdict

**Integrated tree `ce48013e` PASS on remote x64 Linux for the closed M4
read-only table-load JIT slice; confirmed production defects: none.**

### Integrated clean build and source identity

- Clean remote sync/build: RC=0, 0 warning lines, 0 error lines, 0 rollback
  lines; `LuaJIT 2.1.1798359117`; `src/luajit` SHA-256
  `77b9f53e3fc8074dff78aa89316a14f30cfd5141840a38e20f4b67b4214b10b3`
  (`24_integ_sync_build.log`, `25_integ_core.log`).
- M4/M2 frozen files remain at their candidate hashes: `src/lj_xi.h`
  `80a6dcd6d7536457cb467f18c8fdb776279de98fcac193d56882d422d06e91f7`,
  `src/lj_xi.c`
  `73db889a4d784c27532467dd54cdf50de7f3c067310b55333085d4c931d3cde6`,
  `src/lj_xi_lower.c`
  `4fccef2dae3f707235ffd70afa84390efd07031afd4145e9cc2df23a23b7ab86`,
  `src/lj_xi_ser.c`
  `72f0de945c23fc295fb712e25dd20b186e4dca70c54a1ce0ea08fbe0d1c5a43a`,
  `src/lj_record.c`
  `dedfd6900cee0f9d6c031665c31b594e7734252ace563bed1afe9aaf586db5e8`;
  `LXIR_VERSION=4` unchanged.
- Integrated changed files: `src/lj_xi_jit.c`
  `8f8c3ce1db22097165f8c05943806636d73cfe7e5bc629c650c8637cc37c4a66` (diff
  from candidate `7b0264f5` is only the no-JIT `UNUSED(pt);` line),
  `src/lj_trace.c`
  `6115ce9e1c686db6aa6d30024274200b4e3d54a3c7b4d719ac405d5b4eab5530`,
  `src/lj_jit.h`
  `9194b66b1c2ab3abaf1b851d96c033c76233778853212acde44b063568f18200`,
  `src/Makefile.dep`
  `f530bd75a36351809a906866ac10982fddcef80cd7488fd1cf4a43cb4ec62454`.

### Integrated M4 scope and audit-fix integrity

- M4 scope intact: `lj_xi.h`/`lj_xi_lower.c`/`lj_record.c` match candidate
  hashes; `lj_xi_jit.c` has only the no-JIT `UNUSED(pt);` addition; M4
  record/trace hooks (`lj_xi_jit_record_loop(J)`, `lj_xi_jit_root_blocked(J)`,
  `lj_xi_jit_side_blocked(J)`, `lj_xi_jit_trace_stopped(J)`,
  `lj_xi_jit_trace_aborted(J)`) are present after Stage B removal
  (`M4_HOOKS_OK` in `27_integ_doc_audit.log`).
- Audit dependency fix verified: `lj_xi.o` now depends on `lj_trace.h`,
  `lj_jit.h`, `lj_dispatch.h`, `lj_traceerr.h`; `ljamalg.o` includes
  `lj_xi_ser.c` (`MAKEFILE_DEP_XI_OK`, `MAKEFILE_DEP_AMALG_OK`).
- Audit no-JIT fix verified: exactly one `UNUSED(pt);` at line 93 inside the
  `#if !LJ_HASJIT` block (`UNUSED_PT_LINES=1`).
- Audit doc guards verified: fail-closed `awk` requirement and Stage B stale
  removed-backend scan strings are present (`DOC_CHECK_GUARDS_OK`), and
  `doc_check.sh` passes with `failures=0` on the integrated tree.

### Integrated-tree check results

| Check | Result | Log |
|---|---|---|
| Clean sync/build | RC=0; 0 warning/error/rollback; `LuaJIT 2.1.1798359117`; binary SHA `77b9f53e...b10b3` | `24_integ_sync_build.log`, `25_integ_core.log` |
| `_verify_selftest()` | `true`, RC=0 | `25_integ_core.log` |
| Updated M3 differential | 918 checks, 0 failures both modes; identical stdout SHA `d2d0fe56987a10b4991e59e8bdb5e89a0e178e702b0caaf98a669f0043203deb` | `25_integ_core.log` |
| Independent M4 differential | 2046 checks, 0 failures both modes; identical stdout SHA `0c76a3c71e04c975396921fca2bc1a182bc3c4f9b9b5a44837a38cfed141c0fc`; 350 lines each | `25_integ_core.log` |
| Independent trace audit | 1343 checks, 0 failures | `25_integ_core.log` |
| Independent source/docs audit | 69 checks, 0 failures | `27_integ_doc_audit.log`, `28_integ_final_doc_check.log` |
| Full `sh test/v3/run.sh` | 58 JIT + 58 `-joff` = 116 invocations, RC=0, 0 failures | `26_integ_runsh.log` |
| `bash v3/scripts/doc_check.sh` | `failures=0`, `DOC CHECK PASSED`; tree counts 58 scripts / xi 12 / ASan 59×2=118 | `27_integ_doc_audit.log`, `28_integ_final_doc_check.log` |
| Integrated scope/audit-fix checks | M4 hooks, dependency entries, `UNUSED(pt)`, doc guards all PASS | `27_integ_doc_audit.log` |

The committed `v3/verify_m4/source_docs_audit.sh` still contains candidate
hash pins; because this integrated phase permits only verifier proof/track/log
edits, the 69-check audit was run on the integrated tree with those four
changed-file hash expectations supplied to a temporary remote copy (the
committed script was not modified). All other 65 checks and the same 69-check
count remained unchanged.

Not rerun on the integrated tree (minimal integrated scope requested; historical
candidate logs remain unchanged): 50-cycle repeat loops, ASan/UBSan selector,
`matrix.sh`, `test_platform_policy.sh`, and `seed_check.sh`. No new arm64/rv64
runtime, strict zero-UBSan, performance, zero-warmup, zero-bytecode or full
LuaJIT 3.0 claim is made.

### Integrated defects and limits

- **Confirmed production defects:** none in the exercised integrated M4 slice.
- **Non-blocking observation:** if the team wants the committed source/docs
  audit script to pass directly on `v3-integ`, refresh its four candidate hash
  pins to the integrated hashes recorded above; the verifier did not commit
  that change because this phase restricted edits to proof/track/logs.
- **Limits:** remote x64 Linux only; arm64/rv64 runtime untested; repeat,
  matrix, platform-policy, seed and ASan/UBSan checks were not rerun on the
  integrated tree; strict zero-UBSan, performance, zero-warmup, zero-bytecode
  and full LuaJIT 3.0 are unclaimed. The later docs-only `06c69c17` commit was
  not part of this worktree base.
