# X64 W3 independent CP5 #2 (M10) verification proof (PASS)

STATUS=PASS

This is the W3 verifier-owned independent verification proof for the frozen
CP5 #2 (M10) candidate `35b660b6f4e58c6faa1c16bf004516400406c85e` (tree
`a745b4047ca8e1b561991c2b5b11283513b66ce8`, relver `1798539969`, branch
`v3/x64-cp5-impl`, parent `7f326529eff5264f627e4bf7a4552782d0d9a21d`, base
`a7dbb4cae7afc914797cf0b51b96f325f33d1493`). It records an independent PASS on
the exact frozen candidate source manifest and exact remote build/test run.
W3 reports verification evidence only; the lead retains final acceptance,
merge, and push decisions. This proof does not authorize S2 or default
promotion beyond CP5 #2 verification.

## Frozen identity and boundary

- Candidate commit `35b660b6f4e58c6faa1c16bf004516400406c85e`, tree
  `a745b4047ca8e1b561991c2b5b11283513b66ce8`, relver `1798539969`.
- Base commit `a7dbb4cae7afc914797cf0b51b96f325f33d1493`, tree
  `c080ad9cb3fbd5cd381919204eec5d463eff6435`, relver `1798490173`.
- Official 2.1 oracle commit `b82d612fe6d4d9901e63cb9fb9d7ddd201b03180`,
  tree `08b6b9343928584ba1e650c3b56d0187a258ed05`, relver `1795877850`.
- Verifier frozen candidate manifest `v3/verify_m10/candidate_manifest.sha256`:
  652 entries, SHA-256
  `42d075964a205ba720737d466c21f5b25a8c3422269c3827b3ce92ecdc304c5a`,
  `STATUS=FROZEN`, exact commit/tree/relver above, base pinned
  `a7dbb4ca`/`c080ad9c`.
- Verifier branch `v3/x64-cp5-verify`: harness commit
  `561b0c6afab18c788ee71818df8622433532915f`, candidate manifest refresh
  commit `06de5ce34b641a8091265bc1aec90b6a1791b15f`; no candidate source or
  test files were edited by W3.
- Candidate boundary vs base audited by `driver.sh --boundary-only`:
  `DRIVER_BOUNDARY_OK changed=8 added=1` (8 modified allowed core paths plus
  added `test/v3/xi_ssa_m10.lua`). Candidate relative to previous `7f326529`
  changed only `src/lj_xi_jit.c` and `test/v3/xi_ssa_m10.lua`.
- Source authority was the frozen candidate tree from exact commit
  `35b660b6`, not any dirty worktree file.

## Remote clean build and three-lane gate

All remote build/test commands ran via
`/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py` using
existing image `owbuild-builder:bookworm`, workspace
`luajit3_x64_cp5_verify`, under `flock /workspace/luajit3/run.lock` and
`timeout`. Logs are under
`/workspace/luajit3/coord/x64/cp5_verify_logs/`.

- Sync log `017_remote_candidate_sync_35b.log`: `OWBUILD_SYNC_OK`.
- Clean build log `018_remote_candidate_build_35b.log`:
  - candidate manifest check pre/post/final all PASS with entries=652, SHA-256
    `42d075...`, commit `35b660b6...`, tree `a745b404...`, relver `1798539969`;
  - `CLEAN_RC=0`, `BUILD_RC=0`, `BUILD_WARN_LINES=0`,
    `BUILD_ERR_LINES=0`, `BUILD_ROLLING_LINES=0`;
  - binary `LuaJIT 2.1.1798539969`, SHA-256
    `2148726d1be17c8341013ed99145b4c02d5ce354899d4e3e96d1f810f5d38bdd`;
  - core source hashes match the frozen manifest, including
    `src/lj_xi_jit.c` SHA-256
    `db737996fe6581add509651be193ace45a450b85c6974ab22d96bc6c84037c75`.
- Three-lane probe log `021_remote_candidate_probe_35b.log`:
  - candidate default, candidate `-joff`, and fresh official 2.1 oracle built
    from exact oracle source; oracle binary SHA-256
    `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`,
    version `LuaJIT 2.1.1795877850`;
  - all 18 probe runs (`default`/`joff`/`oracle` x 6 probes) `rc=0` with empty
    stderr and `harness_errors=0`;
  - `COMPARE_STATUS=PASS probes=6 phases=12`; `CP5_PROBE_GATE=PASS`.
- Fetched final line logs and compare report:
  `coord/x64/cp5_verify_logs/candidate_run3_logs_candidate/logs_candidate/`
  (`compare/compare_report.txt`, `compare/compare_report.json`,
  `compare/rc.txt == 0`).
- Local fail-closed checks: `014_local_manifest_driver_checks_35b.log`,
  `015_local_mutation_selftest_35b.log` (`MUTATION_SELFTEST_OK mutations=13
  manifest_driver_tests=3`), `016_probe_syntax_35b.log` (all probe Lua files
  load cleanly). Checkhook build/compare was skipped as optional
  (`CP5_CHECKHOOK_BUILT=0`, `CP5_CHECKHOOK_COMPARE=0`); checkhook source present.

## P1–P12 results (exact candidate test run)

Candidate default: **73/73 criteria PASS**; candidate `-joff`: **73/73
criteria PASS**. Oracle lane supplies official observables/semantics; compare
gate PASS with no missing/duplicated/malformed records.

- **P1 PASS** — clean identity/quiescence, plain default control and candidate
  callframe API identity semantics; default trace built (`tr=1`), oracle
  semantics equal `47965`.
- **P2 PASS** — effect-once/no-replay invariants and two-call effect order exact
  with `tr=1`.
- **P3 PASS** — post-effect source-PC resume and effect-then-error unwind once.
- **P4 PASS** — `simple_error` and `upvalue_error` explicit pre-effect rejects
  with exact parity, clean M2/VM state, no trace; no wrapper traceback frame.
- **P5 PASS** — GC roots/weak table keep/clear exact, runtime weak/finalizer
  token 9 pre-effect guards, compile-time weak/finalizer rejects.
- **P6 PASS** — primitive caller/callee USETV/USETN/USETP accepted with trace
  and `IR_USTORE` audit (callee USTORE=4, caller USTORE=3, closure-swap probe
  USTORE=2), string USETS rejects token 13 pre-effect, non-primitive parameter
  runtime rejects token 13 pre-effect, closure swap pre-effect once exact.
- **P7 PASS** — hook line/count/error parity with pre-effect guard exit.
- **P8 PASS** — mid-trace hook install/clear/error/policy continuation exact.
- **P9 PASS** — v5 native serialization, preload/attach namespace roundtrip,
  malformed blobs rejected pre-effect, legacy APIs reject v5 before effect,
  legacy v4 roundtrip unchanged; legacy baseline M2 shapes recorded as expected
  non-pass controls without aborting.
- **P10 PASS** — plain inline frame snapshots
  `tr=1,nexit=8,snaps_valid=8,entries=17,frames=2,links=0,snaps=2`; candidate
  callframe snapshots
  `tr=1,nexit=42,snaps_valid=42,entries=100,frames=12,links=0,snaps=12`;
  accepted traceback no-wrapper-frame check exact.
- **P11 PASS** — accepted trace barrier audit (`base=true`) and pre-effect
  rejects for allocation, metamethod, C call, coroutine, vararg, FFI.
- **P12 PASS** — all 29 reject/guard shapes pass on both candidate lanes. The
  two previously failing default-lane shapes now match oracle/joff:
  - `shape_closure_swap`: default/oracle/joff `47965:285`, trace before/after
    `1/1`, token 0, callframe built=1.
  - `shape_upvaluejoin_swap`: default/oracle/joff `501500:1055`, trace
    before/after `1/1`, token 0, callframe built=1.

## Remote cleanup proof

- `023_remote_cleanup_35b.log`: workspace
  `/data/openwrt-build/workspaces/luajit3_x64_cp5_verify` present before
  cleanup, `RUNNING_CONTAINERS=0`, `BAD_MOUNT_COUNT=0`, `PROC_MATCH_COUNT=0`,
  `TMP_BEFORE=0`, `TMP_AFTER=0`, `REMOVED=1`, `WORKSPACE_AFTER_PRESENT=0`,
  `REMOTE_CLEANUP_PROOF=PASS`.
- `024_remote_cleanup_after_35b.log`: `WORKSPACE_ABSENT=1`,
  `RUNNING_CONTAINERS=0`, `MOUNT_SOURCE_MATCHES=0`,
  `PROC_CMDLINE_MATCHES=0`, `CLEANUP_PROOF_AFTER=PASS`.
- Local `/tmp/lj3_cp5_*` temporary files were removed after verification.
