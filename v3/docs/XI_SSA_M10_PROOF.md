# X64 W3 independent CP5 #2 (M10) verification proof (PASS)

STATUS=PASS

This is the W3 verifier-owned independent verification proof for the frozen
CP5 #2 (M10) candidate `5d6701c33ca38d6f28eff6f60314d27b717f1ed6` (tree
`bf838f5471fce5c4c1fffedf026f4ab080c5800f`, relver `1798541828`, branch
`v3/x64-cp5-impl`, parent `35b660b6f4e58c6faa1c16bf004516400406c85e`, base
`a7dbb4cae7afc914797cf0b51b96f325f33d1493`). It supersedes the previous W3
35b660b6 proof and records an independent PASS on this exact frozen candidate
manifest, exact remote clean build, three-lane P1–P12 gate, and legacy
regression tests. W3 reports verification evidence only; the lead retains
final acceptance, merge, and push decisions. No S2/default promotion beyond
CP5 #2 verification is authorized.

## Frozen identity and boundary

- Candidate commit `5d6701c33ca38d6f28eff6f60314d27b717f1ed6`, tree
  `bf838f5471fce5c4c1fffedf026f4ab080c5800f`, relver `1798541828`.
- Base commit `a7dbb4cae7afc914797cf0b51b96f325f33d1493`, tree
  `c080ad9cb3fbd5cd381919204eec5d463eff6435`, relver `1798490173`.
- Official 2.1 oracle commit `b82d612fe6d4d9901e63cb9fb9d7ddd201b03180`,
  tree `08b6b9343928584ba1e650c3b56d0187a258ed05`, relver `1795877850`.
- Verifier frozen candidate manifest `v3/verify_m10/candidate_manifest.sha256`:
  652 entries, SHA-256
  `56f5c6e673557e036f30acfaad8e9514ed7c176658559fd0f46d54b0638e4a49`,
  `STATUS=FROZEN`, exact commit/tree/relver above, base pinned
  `a7dbb4ca`/`c080ad9c`.
- Candidate change relative to parent `35b660b6` is one file:
  `src/lj_xi_ser.c` (SHA-256
  `07027e0e1b83b13af85aae36fee5c8a65a631813c15f02a246c5e744e69bf590`),
  restoring historical exact legacy serialization diagnostics while retaining
  format-3/version-5 v5 serialization. Boundary audit vs base:
  `DRIVER_BOUNDARY_OK changed=8 added=1` (8 allowed core paths plus added
  `test/v3/xi_ssa_m10.lua`).
- Source authority was the frozen candidate commit tree for `5d6701c3`, not
  any dirty worktree file. W3 did not edit candidate source/tests, impl, or
  integ.

## Remote clean build and three-lane gate

All remote build/test commands ran via
`/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py` using
existing image `owbuild-builder:bookworm`, workspace
`luajit3_x64_cp5_verify`, under `flock /workspace/luajit3/run.lock` and
`timeout`. Logs are under
`/workspace/luajit3/coord/x64/cp5_verify_logs/`.

- Sync log `027_remote_candidate_sync_5d67.log`: `OWBUILD_SYNC_OK`.
- Clean build log `028_remote_candidate_build_5d67.log`:
  - candidate manifest pre/post/final PASS (`entries=652`, SHA-256 `56f5...`,
    exact commit/tree/relver);
  - `CLEAN_RC=0`, `BUILD_RC=0`, `BUILD_WARN_LINES=0`,
    `BUILD_ERR_LINES=0`, `BUILD_ROLLING_LINES=0`;
  - binary `LuaJIT 2.1.1798541828`, SHA-256
    `1c1ae89b708adb4358d0bd437456e0f54831256b7071f9a8515ca706ce12ba53`;
  - core source hashes match the manifest, including `src/lj_xi_ser.c`
    `07027e0e1b83b13af85aae36fee5c8a65a631813c15f02a246c5e744e69bf590`.
- Three-lane probe log `029_remote_candidate_probe_5d67.log`:
  - candidate default, candidate `-joff`, and fresh official 2.1 oracle built
    from exact oracle source; oracle binary SHA-256
    `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`,
    version `LuaJIT 2.1.1795877850`;
  - all 18 probe runs `rc=0`, empty stderr, `harness_errors=0`;
  - `COMPARE_STATUS=PASS probes=6 phases=12`; `CP5_PROBE_GATE=PASS`.
- Fetched lane logs/compare report:
  `coord/x64/cp5_verify_logs/candidate_run4_logs_candidate/logs_candidate/`
  (`compare/rc.txt=0`, `compare/stderr.log` empty).
- Local fail-closed checks: `025_local_manifest_driver_checks_5d67.log`
  (baseline/oracle/candidate exact-SHA manifests, required 19/19, boundary
  audit, checkhook source present); `026_local_mutation_syntax_5d67.log`
  (`MUTATION_SELFTEST_OK mutations=13 manifest_driver_tests=3`; all probe Lua
  files load cleanly).

## P1–P12 results

Candidate default: **73/73 criteria PASS**; candidate `-joff`: **73/73
criteria PASS**. Oracle lane supplies official observables; compare gate PASS
with no mismatch/missing/malformed/duplicated record.

- **P1 PASS** — clean identity/quiescence, plain default control and callframe
  API identity; default trace built (`tr=1`), oracle semantics `47965`.
- **P2 PASS** — effect-once/no-replay invariants and two-call effect order.
- **P3 PASS** — post-effect source-PC resume and effect-then-error unwind once.
- **P4 PASS** — `simple_error`/`upvalue_error` explicit pre-effect rejects with
  exact parity, clean M2/VM, no trace or extra wrapper frame.
- **P5 PASS** — GC weak roots exact, runtime weak/finalizer token 9 guards,
  compile-time weak/finalizer rejects.
- **P6 PASS** — primitive caller/callee USET acceptance with trace/`IR_USTORE`
  audit, string USETS token 13 pre-effect rejects, non-primitive parameter
  runtime token 13, pre-effect closure swap once exact.
- **P7 PASS** — hook line/count/error parity with pre-effect guard exit.
- **P8 PASS** — mid-trace hook install/clear/error/policy continuation exact.
- **P9 PASS** — v5 native serialization, preload/attach roundtrip, malformed
  blob pre-effect rejects, legacy APIs reject v5 before effect, legacy v4
  roundtrip unchanged; legacy baseline M2 shapes recorded as non-pass controls.
- **P10 PASS** — plain inline frame snapshots
  `tr=1,nexit=8,snaps_valid=8,entries=17,frames=2,links=0,snaps=2`;
  candidate callframe snapshots
  `tr=1,nexit=42,snaps_valid=42,entries=100,frames=12,links=0,snaps=12`;
  accepted traceback wrapper-frame check exact.
- **P11 PASS** — accepted trace barrier audit (`base=true`); pre-effect rejects
  for allocation, metamethod, C call, coroutine, vararg, FFI.
- **P12 PASS** — all 29 reject/guard shapes pass both candidate lanes.
  Previously failing shapes now match oracle/joff:
  `shape_closure_swap` `47965:285` and `shape_upvaluejoin_swap` `501500:1055`,
  both trace before/after `1/1`, token 0, callframe built=1.

## Legacy regression tests on exact built 5d6701c3 binary

Log `030_remote_legacy_tests_5d67.log`, run from `/workspace` with binary
SHA-256 `1c1ae89b708adb4358d0bd437456e0f54831256b7071f9a8515ca706ce12ba53`,
version `LuaJIT 2.1.1798541828`. Every case `rc=0` with empty stderr:

- `test/v3/xi_ssa_m5_diff.lua` default: `PASS xi_ssa_m5_diff checks=1928
  failures=0` (stdout 25,704 bytes, SHA-256 `434d165e...1dc5f01`).
- `test/v3/xi_ssa_m5_diff.lua` `-joff`: `PASS xi_ssa_m5_diff checks=1928
  failures=0` (identical stdout SHA-256 `434d165e...1dc5f01`).
- `test/v3/xi_ssa_preload.lua` default: `XI SSA PRELOAD TESTS PASSED`
  (stdout SHA-256 `8bf7bf93...ebb6062`).
- `test/v3/xi_ssa_preload.lua` `-joff`: `XI SSA PRELOAD TESTS PASSED`
  (identical stdout SHA-256 `8bf7bf93...ebb6062`).
- `test/v3/xi_ssa_m10.lua` default: `PASS xi_ssa_m10` (stdout SHA-256
  `d774d623...91ad36f`).
- `test/v3/xi_ssa_m10.lua` `-joff`: `PASS xi_ssa_m10` (identical stdout
  SHA-256 `d774d623...91ad36f`).

Remote manifest post-check after legacy tests passed
(`031_remote_manifest_post_legacy_5d67.log`: entries=652, sha256 `56f5...`).

## Remote cleanup proof

- `033_remote_cleanup_5d67.log`: workspace
  `/data/openwrt-build/workspaces/luajit3_x64_cp5_verify` present before
  cleanup, `RUNNING_CONTAINERS=0`, `BAD_MOUNT_COUNT=0`, `PROC_MATCH_COUNT=0`,
  `TMP_BEFORE=0`, `TMP_AFTER=0`, `REMOVED=1`, `WORKSPACE_AFTER_PRESENT=0`,
  `REMOTE_CLEANUP_PROOF=PASS`.
- `034_remote_cleanup_after_5d67.log`: `WORKSPACE_ABSENT=1`,
  `RUNNING_CONTAINERS=0`, `MOUNT_SOURCE_MATCHES=0`,
  `PROC_CMDLINE_MATCHES=0`, `CLEANUP_PROOF_AFTER=PASS`.
- Local `/tmp/lj3_cp5_*` temporary files and staging directory were removed.
