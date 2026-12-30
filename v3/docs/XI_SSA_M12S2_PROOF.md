# X64 W3 independent M12-S2 verification proof (PASS)

STATUS=PASS

This is the W3 verifier-owned independent verification proof for the M12-S2
runtime-only bounded LEN/CAT + LXIR v6 / XIB1 format 4 candidate
`d5020fb9823fd21492bcc95c5b9535da729ea8e8` (tree
`0e5e4932e94a6cd879a792225a2141a4b1b7f43b`, numeric relver `1798603470`,
branch `v3/x64-m12s2`, worktree `/workspace/luajit3/wt_x64_m12s2`). W3 reports
independent verification evidence only; the lead retains final acceptance,
merge, and push decisions. No M12-S2 default/promotion beyond this runtime-only
scope, C4/C5, unified-IR/full-LuaJIT-3.0, performance, cross-arch/selfhost/
Platform, hook-aware mcode, combined ASan+UBSan, DOC_CHECK_PASS, or push/merge
claim is made.

## Verified identity and frozen boundary

- Base commit `488d3d75ad4269b62a004eb94e375c24d9a49725`, tree
  `3eedf901c9aee80657584bf18eb82dfa314449c6`, relver `1798603470`; baseline
  manifest `v3/verify_m12s2/baseline_manifest.sha256` SHA-256
  `cabb0b0d90b5d5f773face01edfc58c888f90e8922806e8b6e71b3b4a2df43a1`
  (`STATUS=FROZEN`, 808 entries). Checked on its correct base-tree root in
  `021_baseline_manifest_check_correct_root.log`; the earlier wrong-root raw
  failure in `020_local_boundary_driver_selftest.log` is preserved.
- Candidate commit/tree/relver/subject above; clean committed worktree
  (`git status --short` empty). Candidate diff vs base is exactly the seven
  allowed paths: modified `src/Makefile.dep`, `src/lj_xi.h`, `src/lj_xi.c`,
  `src/lj_xi_lower.c`, `src/lj_xi_ser.c`; added
  `test/v3/xi_ssa_m12s2.lua`, `v3/docs/XI_SSA_M12S2.md`. No VM/GC/recorder/
  parser/dispatch/legacy test/doc_check or verifier-owned path was changed by
  the candidate. Host/final boundary audit:
  `DRIVER_BOUNDARY_OK changed=5 added=2`, `DRIVER_REQUIRED_OK count=28`,
  `CHECKHOOK_SOURCE=PRESENT`, `DRIVER_ALL_OK` (`040_final_local_harness_checks_precommit.log`).
- Candidate manifest `v3/verify_m12s2/candidate_manifest.sha256`: SHA-256
  `e610ac1ebd003ad313569f02cb8cef8edac8bdae3c8f77e610462678d8b32c5f`,
  810 entries, `STATUS=FROZEN`, exact candidate commit/tree/relver above.
  Manifest checks PASS pre/post/final in every final remote gate; all
  fail-closed manifest mutation checks pass. Candidate allowed-path blob
  SHA-256 values:
  `src/Makefile.dep` `44c0450b5da12ae3e127dbd657f229af9c27b941d2e23cf337a450efd86d7a6b`,
  `src/lj_xi.h` `d89300f48be94313b2cb917badc819188d57529a56624084dc28b381f73880f5`,
  `src/lj_xi.c` `fe9d8c0a815d557975a1387c3e4650f21e12a5a9bfa992e0ba2fc33dbb560fba`,
  `src/lj_xi_lower.c` `c97e0876c883ae2c28d6fcedb106139b3a01d7d7d5d2cb42082a89c8db64f1b8`,
  `src/lj_xi_ser.c` `ffd0275c77610672fff9087d24d830d724fdde5bc555a977a67433e3d8169f70`,
  `test/v3/xi_ssa_m12s2.lua` `e07eb4d99991cc72cc53847a046368351e0a415e7858a2806badd1b18dcb4b0e`,
  `v3/docs/XI_SSA_M12S2.md` `dc873f13527647e4b4d42a272dc3f42e6db0c058f3139f41add173672f435ddc`.
- Independent clean remote build in exclusive workspace
  `luajit3_x64_m12s2_verify` after final sync (`029` sync rc 0,
  `030_final_remote_clean_build_after_diff_path_fix.log`): `CLEAN_RC=0`,
  `BUILD_RC=0`, warnings/errors/rolling lines all `0`; built candidate binary
  SHA-256 `2d7904860a2cb0efe1c114440aa14210e375a65492a32e591dac8114a0d8414b`
  (matches W2 claim), version `LuaJIT 2.1.1798603470`; manifest pre/post/final
  PASS and boundary precheck OK. All final gates below were rerun after the
  last verifier harness change and this clean sync/build.
- Official 2.1 oracle commit `b82d612fe6d4d9901e63cb9fb9d7ddd201b03180`, tree
  `08b6b9343928584ba1e650c3b56d0187a258ed05`, relver `1795877850`; oracle
  manifest `v3/verify_m12s2/oracle_manifest.sha256` SHA-256
  `9f5e02d67e50c3c76d01799b214f15bb6fbb5e61931cccf81248c00bcc2941ec`
  (`STATUS=FROZEN`, 231 entries), checked pre/post in every final gate.
  Fresh clean oracle build in `031_final_remote_probes_three_lane_after_final_sync.log`:
  warnings/errors/rolling `0`, binary SHA-256
  `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`,
  version `LuaJIT 2.1.1795877850`.

## Verifier harness, diff test, and harness history

- Verifier harness commit
  `4bb531556feb05d9b1087b3eb21997a5931d94d4` (tree
  `3233587b978db727d64eb693dd049a6c7aa3e3f9`) adds only `v3/verify_m12s2/*`
  and `test/v3/xi_ssa_m12s2_diff.lua`. The committed
  `test/v3/xi_ssa_m12s2_diff.lua` and `v3/verify_m12s2/verifier_diff.lua` are
  byte-identical, SHA-256
  `136b957316733fd234484555e7064931cf9054a3ba5b168848cee82899978e4e`.
  Remote diff runs execute the identical copy; stdout SHA-256 on both lanes is
  `4153386ef4a35d36e6cd7dd6eddfa5a1b54e0463b817ab4510a98fd67179e50f`.
- Verifier worktree `/workspace/luajit3/wt_x64_m12s2_verify`, branch
  `v3/x64-m12s2-verify`, starts from base commit `488d3d75`; harness plus this
  proof are the only additions. No push/merge/CNB/credential access; no local
  LuaJIT build/test execution; no candidate source/test/doc edits.
- Harness fail-closed selftest (`040` final and `020`):
  `MUTATION_MANIFEST_OK mutations=13 harness_tests=2`,
  `MUTATION_COMPARATOR_OK mutations=17 harness_tests=18`,
  `MUTATION_DRIVER_OK mutations=15 harness_tests=4`,
  `MUTATION_SELFTEST_OK`; shell/Python syntax clean, no `__pycache__`/
  `.probes_tmp`/build artifacts in verifier worktree.
- Raw verifier-harness failures were preserved unchanged and triaged as
  verifier-owned harness defects only, never fixed by weakening tests or
  touching candidate files:
  - `006_remote_probes_three_lane.log`: initial probe failures (official 2.1
    lacks fork-only `collectgarbage` options; `xi.m12s2.optin` 3-value
    `(ok,res,err)` return shape; M12-S1 10-key stats vs legacy M11/M11S2
    7-key stats; post-call vs pre-call delta window; `mt_seen>=2` invalid on
    default x64 `LJ_52=0`; legitimate post-allocation guard/GC refusal fixed
    by GC settle/headroom plus explicit refusal-with-marker-retention proof;
    missing stats reset/headroom). Fixed probes classify fork-only values as
    candidate-only allowlisted keys while shared semantic keys match the
    independent oracle exactly.
  - `012_remote_legacy_full_diff_runner.log`: initial diff failures (table
    `__len` cannot be unconditionally required to call/return 42 under
    `LJ_52=0`; multi-result `L` call packing string was guessed instead of
    exact packed result). Fixed to canonical `LJ_52=0`/LUA52 outcomes with
    exact oracle equality and exact packed strings plus oracle equality; raw
    failure retained, final `032`/`033`/`034`/`035` PASS.
  - `017_remote_cfg_scoped_lanes.log`: initial cfg smoke failures (JIT status
    check was not `-joff` lane-aware; nummode1 expected `__len` call although
    `LJ_52=0` ignores it and candidate correctly pre-effect deopts). Fixed to
    lane-aware JIT assertion and exact oracle `__len` call-count equality plus
    strict pre-effect deopt stats (`executed=0`, `len/cat_commits=0`,
    `deopts=1`, `guard_failures=1`, no postcommit/replay); final `036` PASS.
  - `019_raw_doc_check_ruling_r2.log` and `037_final_raw_doc_check_ruling_r2_and_runsh_new_test.log`:
    raw `bash v3/scripts/doc_check.sh` rc 1 with `doc_check: failures=86`,
    stale pre-closeout M12-S1 pins and doc count mismatches; never claimed
    DOC_CHECK_PASS, and doc_check/historical docs were not edited.
  - `020` wrong-root baseline manifest check failure preserved; `021` correct
    root PASS.
  - `029` remote build missing host boundary precheck env failure preserved;
    `030` corrected PASS.
  - `023`/`025`/`026` cleanup transport failures (remote command length /
    TTY broken pipe and stdin drained by preauth) preserved; `027` intermediate
    cleanup and final `038`/`039` cleanup proofs PASS.

## Final gate results

- Final three-lane probes (`031_final_remote_probes_three_lane_after_final_sync.log`):
  all 30 candidate default/genuine `-joff`/oracle probe runs rc 0; no
  `COMPARE_FAIL`, no harness errors, no stderr; `COMPARE_STATUS=PASS probes=10
  P=13`; `P_TOTALS` identical default and `-joff`; all candidate criteria pass
  (ship gate `M12S2_PROBE_GATE=PASS`, verdict
  `CANDIDATE_PROBES_PASS_PENDING_HOST_REVIEW`). Covers API/namespace/stats
  isolation, LEN string/raw table/error/predecline exact semantics, CAT
  numbers/strings/overlap/metamethod/buffer/error once-only semantics,
  guard/GC pressure/headroom/accept-or-refusal with active-marker retention,
  delegate predecline/error/hook/coroutine exactness, serialization v6/format
  4 roundtrip/active-marker clear/reoptin/mutation rejection, modes/legacy
  coexistence, historical key sets, random deterministic cases, and exact
  replay/deopt/commit counters.
- Final differential test x30 both lanes (`032_final_diff_and_test_x30_both_lanes.log`):
  `verifier_diff.lua` default 30/30 and genuine `-joff` 30/30, output SHA
  `4153386ef4a35d36e6cd7dd6eddfa5a1b54e0463b817ab4510a98fd67179e50f`, lane parity PASS;
  byte-identical committed `test/v3/xi_ssa_m12s2_diff.lua` default 30/30 and
  `-joff` 30/30, same output SHA, lane parity PASS; manifest pre/post PASS;
  binary SHA unchanged. Earlier `013_verifier_diff_fix_x30_gate.log` also
  recorded candidate `xi_ssa_m12s2`, `xi_ssa_m12s1`, and `xi_ssa_m10` tests
  x30 both lanes (30/30 each) with cross-lane SHA parity.
- Final full legacy and `test/v3/run.sh` both lanes
  (`033_final_remote_legacy_full_runsh_diff.log`, confirmation in `037`):
  `RUN_SH_RC=0`, 158 headers (`==` lines), 0 `FAIL ` lines; committed
  `test/v3/xi_ssa_m12s2_diff.lua` actually executed at run_sh.log lines 351
  (JIT) and 368 (`-joff`). Explicit historical M0-M10, preload, post-M9,
  M11/M11-S2, M11-S2 diff, M12-S1 and candidate M12-S2 test all pass default
  and `-joff`; verifier diff default/joff rc 0 with identical stdout SHA;
  M10 repeat stability 10/10 both lanes; manifest pre/post PASS;
  `M12S2_LEGACY_GATE=PASS`.
- Final scoped checkhook (`034_final_checkhook_scoped_after_final_sync.log`):
  isolated `-DLUAJIT_ENABLE_CHECKHOOK` static build rc 0 with warnings/errors/
  rolling 0; binary SHA-256
  `cfc3aee4f22e9ea4a86cf716cc76a4f0e811bc87f0e7076361972020638569d5`;
  checkhook selftest PASS; three-lane probe comparator
  `COMPARE_STATUS=PASS probes=10 P=13`; verifier diff checker/default/-joff
  rc 0 with parity SHA `4153386e...`; all listed checkhook legacy smoke tests
  pass default/`-joff`; manifest post PASS; `M12S2_CHECKHOOK_GATE=PASS`
  (scoped only; no hook-aware mcode claim).
- Final scoped ASan-only (`035_final_asan_only_scoped_after_final_sync.log`):
  scope `address-only`, `ASAN_OPTIONS=detect_leaks=0` (build) /
  `detect_leaks=0:halt_on_error=1` (run); host-tool and ASan builds rc 0,
  warnings/errors/rolling/diagnostics 0; ASan binary SHA-256
  `91c2a24e3b141345f9ce5e43f84068bbe69a9f478dd3aea94ef78ab0509f9aed`;
  selftest PASS; three-lane probes `COMPARE_STATUS=PASS probes=10 P=13`;
  verifier diff ASan default/`-joff`/default-build rc 0 and parity SHA
  `4153386e...`; key legacy/new smoke tests pass default/`-joff` with zero
  ASan stderr diagnostics; manifest post PASS; `M12S2_ASAN_GATE=PASS`.
  Combined ASan+UBSan was not built, run, or claimed in this verification.
- Final scoped cfg lanes (`036_final_cfg_scoped_after_final_sync.log`):
  isolated `LUA52COMPAT` and `NUMMODE=1` static builds rc 0 with warnings/
  errors/rolling 0; binaries SHA-256
  `a856a499fda14a99a2bb57b9a64abf434c7c705dc7ab64efab505d6b8c0cf9e2`
  and `2d7904860a2cb0efe1c114440aa14210e375a65492a32e591dac8114a0d8414b`;
  each default and `-joff` cfg smoke rc 0 with byte-identical stdout SHA;
  temp dirs removed; manifest post/final PASS; `M12S2_CFG_GATE=PASS` (scoped
  same-build-oracle smoke only, not default/full legacy parity).
- Final raw `doc_check` per RULING_R2 (`037`): `bash v3/scripts/doc_check.sh`
  exited rc 1 with `doc_check: failures=86` and full raw output preserved;
  expected pre-closeout M12-S1 pin/count mismatches (including ASan selector
  now 80 files / 160 invocations). This is not a candidate defect under the
  ruling, is never reported as DOC_CHECK_PASS, and no doc_check/historical doc
  was edited. Candidate manifest post-check PASS.
- Final remote cleanup proof (`022` broad pre-scan preserved; final
  `038_final_remote_cleanup_remove_recheck_proof.log`,
  `039_final_remote_cleanup_broad_post_scan_recheck.log`): exclusive workspace
  `/data/openwrt-build/workspaces/luajit3_x64_m12s2_verify` removed
  (`REMOVE=1`, after presence 0); recheck and broad post scan show 0 matching
  containers/mounts/names, 0 matching `/proc` cmdlines, 0 `/tmp/lj3_m12s2_*`
  leftovers, 0 host mounts, and no remaining `*m12s2*` workspaces; all six
  pre-existing unrelated containers (1 running, 5 stopped) were preserved
  untouched. `REMOTE_CLEANUP_PROOF=PASS`.
- Local boundary/driver/mutation checks (`020`, `021`, `040`): baseline and
  oracle manifests PASS on correct roots, candidate git boundary audit PASS,
  required verifier file/executable checks PASS, mutation selftests PASS,
  artifact count 0, candidate worktree clean. Independent logs are under
  `/workspace/luajit3/coord/x64/m12s2_verify_logs/` (`000`..`040`), with the
  summary report at `/workspace/luajit3/coord/x64/m12s2_verify.md`.

## Scope and nonclaims

- Verified only the runtime-only M12-S2 bounded LEN/CAT + LXIR v6 / XIB1
  format 4 behavior of the exact candidate identity above using independent
  probes/differential tests and the documented default, genuine `-joff`,
  official oracle, scoped checkhook, scoped ASan-only, and scoped cfg lanes.
- No claim of default promotion beyond runtime opt-in, C4/C5, unified IR/full
  LuaJIT-3.0, performance, cross-arch/ARM64/selfhost/Platform, hook-aware mcode,
  combined ASan+UBSan PASS, or DOC_CHECK_PASS.
- No candidate source/test/doc or legacy verifier/doc_check/historical file
  was edited by W3; no push/merge/CNB operation or credential access occurred.
