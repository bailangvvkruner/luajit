# X64 W3 independent CP5 S1 runtime-target-guard proof (PASS)

STATUS=PASS

This is the W3 verifier-owned independent verification proof for the frozen
CP5 S1 runtime-target-guard candidate
`f2e433f64534d1d32aca66c25096043310347f22` (tree
`2346012fb8ba473fc02f576aefd8159937dd13d9`, relver `1798554282`, branch
`v3/x64-cp5-rtguard`, base `5d6701c33ca38d6f28eff6f60314d27b717f1ed6`). It
supersedes the W3 FAIL recorded for `291ac9a1b57c4a27fb87d106b1381326673f14ea`
in `coord/x64/cp5_verify_rtguard.md` and logs `041/044/049`: that candidate ran
the entry guard under `-joff`, while `f2e433f6` adds the runtime JIT-off skip
in `src/lj_xi_jit.c` and `src/vm_x64.dasc` and passes the retained exact
P1–P12 plus new P13 gates in both default and `-joff`. W3 reports verification
evidence only; the lead retains final acceptance, merge, and push decisions.
No S2/default promotion, C4/C5, unified IR/full 3.0, performance claim, or new
authorization is made.

## Frozen identity, manifest, and boundary

- Candidate commit `f2e433f64534d1d32aca66c25096043310347f22`, tree
  `2346012fb8ba473fc02f576aefd8159937dd13d9`, relver `1798554282`.
- Base commit `5d6701c33ca38d6f28eff6f60314d27b717f1ed6` (parent
  `291ac9a1b57c4a27fb87d106b1381326673f14ea`), pinned base for verifier
  boundary audit `a7dbb4cae7afc914797cf0b51b96f325f33d1493`, tree
  `c080ad9cb3fbd5cd381919204eec5d463eff6435`, relver `1798490173`.
- Official 2.1 oracle commit `b82d612fe6d4d9901e63cb9fb9d7ddd201b03180`,
  tree `08b6b9343928584ba1e650c3b56d0187a258ed05`, relver `1795877850`.
- Verifier frozen candidate manifest
  `v3/verify_m10_rtguard/candidate_manifest.sha256`: 652 entries, SHA-256
  `fe4caa80665b243cd1287d526d007e02aecf55f447c5fe061dade76271458251`,
  `STATUS=FROZEN`, exact commit/tree/relver above, base pinned
  `a7dbb4ca`/`c080ad9c`.
- Verifier harness branch `v3/x64-cp5-verify`, worktree
  `/workspace/luajit3/wt_x64_cp5_verify`; harness namespace
  `v3/verify_m10_rtguard/` adds fail-closed P13 criteria with
  `REQUIRED_P` P1..P13, mutation/manifest/driver fail-closed checks, and
  preserves historical `v3/verify_m10/` and `v3/docs/XI_SSA_M10_PROOF.md`
  unchanged.
- Candidate changed files vs base `5d6701c3` (allowed paths):
  `src/lj_xi.h`, `src/lj_xi_jit.c`, `src/vm_x64.dasc`,
  `test/v3/xi_ssa_m10.lua`. `f2e433f6` changes vs `291ac9a1`:
  `src/lj_xi_jit.c` (entry guard early return when runtime
  `!(G2J(G(L))->flags & JIT_F_ON)`), `src/vm_x64.dasc` (cold sidecar guard
  skips C guard when runtime JIT off), and lane-aware `test/v3/xi_ssa_m10.lua`.
- Boundary audit: `DRIVER_BOUNDARY_OK changed=9 added=1`; W3 did not edit
  candidate source/tests, impl, integ, or tracker files.

## Remote clean build and three-lane P1–P13 gate

All remote commands ran via
`/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py` on
`192.168.10.183`, existing image `owbuild-builder:bookworm`, workspace
`luajit3_x64_cp5_verify`, under
`flock /workspace/luajit3/run.lock timeout ...` with inner timeout. Logs are
under `/workspace/luajit3/coord/x64/cp5_verify_logs/` (`050`–`059`).

- `050_freeze_candidate_f2e433f6.log`: candidate manifest re-frozen from exact
  clean candidate commit/tree/relver (`entries=652`, SHA-256 `fe4caa80...`).
- `051_local_manifest_driver_checks_f2e433f6.log`: candidate manifest
  `FROZEN/PASS`; baseline `PASS entries=651 sha256=44bfff7d...`; oracle `PASS
  entries=231 sha256=df8fcfa3...`; `MUTATION_SELFTEST_OK mutations=14
  manifest_driver_tests=3`; `DRIVER_REQUIRED_OK count=20`;
  `DRIVER_ALL_OK lane=candidate`.
- `052_remote_candidate_sync_f2e433f6.log`: exact candidate commit archive +
  fresh official oracle source archive + committed verifier harness synced to
  remote workspace; `.git` absent in snapshot; candidate manifest SHA-256
  `fe4caa80665b243cd1287d526d007e02aecf55f447c5fe061dade76271458251`.
- `053_remote_candidate_build_f2e433f6.log`: clean static build
  (`CLEAN_RC=0`, `BUILD_RC=0`, `BUILD_WARN_LINES=0`, `BUILD_ERR_LINES=0`,
  `BUILD_ROLLING_LINES=0`), manifest pre/post/final PASS exact SHA,
  `RELVER=1798554282`, binary version
  `LuaJIT 2.1.1798554282`, independently verified binary SHA-256
  `fb90fc0e6fda6bffb011a99930e0e3bf71ddddff61ef139458f9e66815bf246e`
  (matches W2 candidate identity), `PASS cp5_remote_build mode=candidate`.
- `054_remote_three_lane_probes_f2e433f6.log`: fresh official 2.1 oracle
  materialized and rebuilt from exact pinned oracle source (`b82d612f`/`08b6b934`,
  relver `1795877850`), oracle binary SHA-256
  `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`,
  manifest checks pre/post PASS. All 21 probe processes (7 probes x candidate
  default, candidate `-joff`, oracle) exited `rc=0`.
  `COMPARE_STATUS=PASS probes=7 phases=13`, `CP5_PROBE_GATE=PASS`.
- `059_three_lane_evidence_summary_f2e433f6.log`: exact criteria/counters and
  compare report copy. Candidate default **97/97 criteria PASS** (`P1–P12`
  73/73 plus P13 24/24); candidate `-joff` **97/97 criteria PASS** (`P1–P12`
  73/73 plus P13 24/24); phases include P1–P13 on both candidate lanes;
  oracle lane supplies official observables; no mismatch/missing/malformed/
  duplicated record.

## P1–P13 runtime-target-guard evidence

- Retained historical `probe_resume/P6/nonprimitive_param_runtime_token13`
  now passes both lanes:
  - default `param_str_js_run=0/0/0/0/0/1/0/0/13` (cf_rejects=1, token=13)
    with `param_str_sem=a=5050%7Ck=b`;
  - `-joff` `param_str_js_run=0/0/0/0/0/0/0/0/0` (cf_rejects=0, token=0)
    with identical semantics and no trace.
- Default P13 24/24 PASS, including:
  - p30/p33-case1 entry-target string/table mutation overwritten before call:
    pre-effect `cf_rejects=1`, `tok=13`, `callframe_compiled=0`,
    `callframe_built=0`, `trace=0`, clean VM stats
    (`abort=0/black=0/penalty=0`) and default/`-joff`/oracle semantics parity;
  - p30/p33-case2/3 persistent-target controls: token 13 rejection, no trace,
    clean stats, parity;
  - p34 after-warm target mutation in both loop orders (`uset_before_call`,
    `call_before_uset`): warmed trace existed (`warm_tr=1`,
    `warmjs.callframe_built=1`) then mutation run showed `cf_rejects=1`,
    `tok=13`, `cf_built=0`, `trace=0`, run-delta clean VM stats, parity;
  - caller/callee nonprimitive string/table parameter runtime rejects: token
    13, pre-effect, clean stats, parity;
  - numeric/primitive accepted controls (entry number/boolean/nil, after-warm
    mutation number/boolean, parameter number/boolean/nil): accepted with
    trace build (`trace=1`, `cf_built>=1` in default) and exact semantics;
  - static loop-carried table target control and preloaded v5 sidecar entry
    string control: token 13 rejection, no trace, clean stats, parity.
- `-joff` P13 24/24 PASS: every rejection case observed no guard/trace state
  (`run=0/0/0/0/0/0/0/0/0`, `vm=0/0/0/0/0/0`, `tr=0`) with exact semantics
  parity, and accepted controls remain clean with no trace/counters, matching
  historical no-JIT P6 contract. The `f2e433f6` runtime `JIT_F_ON` checks in
  `src/vm_x64.dasc` and `src/lj_xi_jit.c` close the W3 `291ac9a1` FAIL exactly.

## Legacy/full regression tests on exact candidate binary

- `055_remote_legacy_v3_run_f2e433f6.log`:
  `V3_CHECK_INTERNAL_BENCH=1 sh test/v3/run.sh` (default and `-joff`) passed
  all 142 test headers with `V3_RUN_SH_RC=0`, `OUTER_RC=0`; includes
  `xi_ssa_m5_diff checks=1928 failures=0` in both modes,
  `xi_ssa_preload`/`xi_ssa_preload_diff`, all `m4..m9*`,
  `xi_ssa_postm9_fix*`, and `xi_ssa_m10` in both modes.
- `056_remote_m10_x30_default_joff_f2e433f6.log`:
  `M10_X30 mode=default pass=30 fail=0`,
  `M10_X30 mode=joff pass=30 fail=0`, `M10_X30_RC=0`.

## Cleanup proof and final state

- First cleanup scan `057_remote_cleanup_f2e433f6.log`: workspace present
  before cleanup, `REMOTE_CLEANUP_RUNNING_CONTAINERS=0`,
  `REMOTE_CLEANUP_BAD_MOUNT_COUNT=0`,
  `REMOTE_CLEANUP_PROC_MATCH_COUNT=0`,
  `REMOTE_CLEANUP_TMP_BEFORE=0`, `REMOTE_CLEANUP_TMP_AFTER=0`,
  `REMOTE_CLEANUP_REMOVED=1`,
  `REMOTE_CLEANUP_WORKSPACE_AFTER_PRESENT=0`,
  `REMOTE_CLEANUP_PROOF=PASS`.
- Immediate recheck `058_remote_cleanup_recheck_f2e433f6.log`:
  `WORKSPACE_PRESENT=0`, `REMOTE_TMP_LEFT_OVER=0`,
  `RUNNING_CONTAINERS=0`, `CONTAINER_MATCH_COUNT=0`,
  `CONTAINER_MOUNT_MATCH_DETAIL=NONE`, `PROC_CMD_MATCH_COUNT=0`,
  `PROC_COMM_MATCH_COUNT=0`, `RECHECK_RESULT=PASS`;
  local verifier `.probes_tmp` absent; verifier and candidate worktrees clean.
- Local `/tmp/lj3_cp5_*` staging/fetch temporary files removed. Verifier
  proof commit does not modify candidate or historical artifacts; no proof
  was written for the failed prior candidate `291ac9a1`. No push/merge.
