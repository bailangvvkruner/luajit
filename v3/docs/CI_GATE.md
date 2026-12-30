# LuaJIT v3 Gate / CI / Cross-architecture Guide

当前状态：M13-S1 Option-A boundary handoff LXIR v7 已由 W3 exact-SHA PASS `032fd7e1` 与 tracker PASS 验证并 `--no-ff` 合并（`v3-integ` `8f024f46` tree `9440042d`，candidate `dd33297a` tree `c83ca846`，relver `1798652216`，proof `XI_SSA_M13S1_PROOF.md` `STATUS=PASS` SHA `1cc10a74...`，candidate manifest 9 entries SHA `123dc265...`；仅 scoped x64 Option-A，combination ASan+UBSan 未声称）。
This document describes the tooling scripts in `v3/scripts/`: gate
(`gate.sh`), CI entrypoint (`ci.sh`), sanitizer runner (`asan.sh`),
cross-architecture validation (`crossbuild.sh`), build-variant matrix
(`matrix.sh`), documentation checker (`doc_check.sh`), platform baseline policy
helper/probes/tests (`platform_policy.sh`/`test_platform_policy.sh`), standalone seed builders
(`seed_build.sh`/`seed_check.sh` + `seed/test_m0c_loader.sh` + independent
`seed/verify_m0b/verify_m0b.sh` + `seed/verify_m0c/verify_m0c.sh`; historical
`seed/verify/verify_seed.sh`),
and the GitHub Actions template (`.github/workflows/v3.yml`).

All scripts are portable shell entrypoints that use the repository plus an
optional external arena. Tests/benchmarks are strictly serial and wrapped with
coreutils `timeout`; only compilation may use `make -j`. The scripts target
Linux with Bash/GNU make/coreutils (`timeout`, `date +%s%N`, `sed -E`).

Current code base for this document is the x64-first `v3-integ` tree at
current code/merge head **`f18b0b604d1930033c60c212a06daf1becb198dd`**
(tree `ceacce28b58619f1d79d009d467165510738c043`; M12-S2 bounded
LEN/CAT whole-function LXIR v6 entry candidate
`d5020fb9823fd21492bcc95c5b9535da729ea8e8` tree
`0e5e4932e94a6cd879a792225a2141a4b1b7f43b` (relver `1798603470`, base
`488d3d75ad4269b62a004eb94e375c24d9a49725`), W3 exact-SHA PASS `v3/x64-m12s2-verify`
`243e98a7`, proof `v3/docs/XI_SSA_M12S2_PROOF.md` `STATUS=PASS` SHA-256
`651c559a267e296c84d18beab9272da162e3a6cadffda06d84cd5b8c2d4eb747`,
manifest `v3/verify_m12s2/candidate_manifest.sha256` 810 entries SHA-256
`e610ac1ebd003ad313569f02cb8cef8edac8bdae3c8f77e610462678d8b32c5f`; tracker
independent `GATE_VERDICT=PASS` freeze `d31b336f`; lead `--no-ff` merged
candidate merge `cb2059fa` and verifier merge `f18b0b60` preserving blobs;
scope distinct runtime-only `xi.m12s2.optin/stats/statsreset`, LXIR v6/format 4
`XI_OP_LEN=33`/`XI_OP_CAT=34`, bounded raw string/no-metatable-table LEN and
guarded strings/numbers CAT through official helpers under strict pre-effect
guards, exact CFrame PC rooting/slot sync/deopt no-replay, Plan 4.4 preload
clearing; legacy v4/v5/XIB1 2/3 unchanged; scoped ASan-only PASS, combined
ASan+UBSan wide FAIL on unchanged baseline `src/lj_parse.c:1493:12`/
`src/lj_func.c:153:46` not claimed PASS; historical M12-S1
(`68c54a6c` tree `4d1c7258` relver `1798594139`, W3 `986bb9c3`, tracker
`7c330efd`, proof `XI_SSA_M12S1_PROOF.md` SHA `995cc74d...`, merge
`7d31b706` tree `afca580b`), historical M11-S2 (`2ac65243` tree `0d84510d`,
W3 `ce4f826e`, tracker `450651f5`, merge `ded145a1` tree `893647c6`), and
historical M11-S1 (`dcf692a2`, W3 `a5e1d005`, merge `bde798f1`) retained as
history; docs closeout on top; org refs in `coord/lsremote_org.txt`, no
push-state/count claim). Historical M10-era baseline snapshot for this document
was the x64-first `v3-integ` tree at merge head
**`dc189f47d7340bf5aa8f89f91df15afed0b82e92`** (tree `d5c1ba4a577fc8dbcedbccf73a8dcdf7b505c1ee`; lead merged `v3/x64-postm9-fix-verify` final `25aad09805dc5504fb8ae23daba8ceaa8a473f8e` tree `d5c1ba4a` `--no-ff`, preserving W2 candidate `75deb7cc8eb7eac5dc1368228e997169b2dffa4b` tree `930f9a3a` six blobs byte-identical; W3 merge candidate `986077d0` tree `7a275029`; base `4b43a13d` tree `7a088af5`; docs closeout on top; org refs in `coord/lsremote_org.txt`, no push-state/count claim), historical audit2/lead docs merge head `7e19cc44` (tree `be2caf4d`) and historical code/merge head **`a2b7c0dbba48ceab6b6445d8817bd5484d700b33`** (tree `911e5f9e740872eeff29cbb9295c06831a22cd9b`; lead accepted W3 exact-SHA M9 PASS and merged `v3/x64-m9-verify` HEAD `d1ffb97d` tree `911e5f9e` `--no-ff`; W2 frozen M9 candidate `bddb91d5` tree `e605ab9b` branch `v3/x64-m9` base `fc35335e`; W3 merge candidate `82036f62` preserved candidate blobs; historical integration head `74d3e9a4` = M8 merge `17008d55` + W3 cleanup-correction merge `2b186c5e` + lead docs `1693ccd5` + G2d merge `9c0b8763` + G4 docs-cleanup merge `74d3e9a4` + lead docs; M8 frozen candidate `b9129a08`, independent W3 PASS `5414d086`, G2d W1 `58c4d6a1`). It includes verified/merged M0–M9 opt-in slices (M0–M2 executable IR/verifier/interpreter foundation + canonical preload; M3 closed numeric-loop; M4 read-only table-load loop; M5 closed acyclic branch/PHI prerequisite, not a measured fallback-gain proof; M6 effect-safe raw table-store loop; M7 bounded numeric-string arithmetic coercion; M8 effect-free outer + pure numeric helper call; M9 bounded #4 body-local fresh `TNEW` plain fixed-array loop with `hbits==0`, fixed in-capacity keys, straight-line numeric loop, preceding-store forwarding; no escape/TDUP/dynamic keys/hash growth/calls/branches/PHIs with allocation/barriers/metamethods/strings/FFI/coroutines/varargs/child/nojit/ILOOP), C1 9-workload evidence, C2 restricted fuzz/strict-`lj_xi*` UBSan/checkhook, G2b/G2c/G2d/G2e low-load shared-host indicative timings (G2d/G2e W1 self-run evidence reviewed/merged by lead; W3 verification not applicable to bench/docs-only follow-up), Stage B obsolete-backend removal (`x86/arm/ppc/mips/mips64` VM/DynASM/emitter/disassembler deleted; x64 GC64 + provisional arm64 only; experimental, not #1092 consensus), and standalone seed M0a–M0c/preload tooling. Active work is **x64-only**; ARM64/RV64/selfhost-seed/Platform Stage B–C extension remain frozen. Remaining blockers: #2 general call-frame/whole-call fallback-deopt (M8 resolves only the isolated effect-free pure-helper shape), #4 general allocations/GC escape (M9 resolves only the bounded body-local fresh `TNEW` fixed-array slice; `table_alloc_loop.lua` unchanged SHA-256 `11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`, W2/W3 source boundary `fc35335e..a2b7c0db` only `src/lj_xi_jit.c` +169/-11 and `src/lj_xi_lower.c` +325/-28, unchanged `LXIR_VERSION=4`/`XIB1` format 2/flags/serializer and M8 reject literals), #5 string `CAT`/`LEN`; C4/C5=0 and all M5–M9 paths remain opt-in (no default promotion/performance/C4/full-3.0/unified-IR/ARM64/RV64/hook-aware XI mcode/selfhost-ASan/strict-zero-UB claim). Current M9 evidence pointers: W3 proof `v3/docs/XI_SSA_M9_PROOF.md` SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962` `STATUS=PASS`, track `coord/x64/m9_verify_track.md`, W3 logs `coord/x64/m9_verify_logs/`, lead remote integration logs `coord/x64/lead_logs/m9_*.log` and `m9_integ_merge_review.log`; M8 evidence: `v3/docs/XI_SSA_M8_PROOF.md`, `coord/x64/lead_logs/m8_*.log`; G2d evidence: `v3/bench/results/x64_m8_*`, `coord/x64/bench_logs/m8_*`, `X64_BENCH_BASELINE.md`; G2e evidence: `v3/bench/results/x64_m9_*`, `coord/x64/bench_logs/m9_*`, `X64_BENCH_BASELINE.md` (W1 `b0252858`/`d849ce53`, merge `8a00ebcd`); G4 ledger: `coord/x64/g4_convergence_ledger.md`. The separate `v3/qemu-arm64-runtime` branch (based on `9990ca23`, code/test fix `f6fbcfe1`) is a **historical/frozen** remote Docker/QEMU validation of the retained provisional ARM64 backend (clean cross build 0 warnings/errors, QEMU `test/v3/run.sh` 58×2=116 RC=0, M0–M4/preload differentials PASS, same-tree x64 regression 116/116; `ARM64_QEMU_VALIDATION.md`); it is not current x64 capability, not a new baseline backend, and RV64 remains untested. Post-M9 follow-ups: W0 M9 docs merge `69b7b62c`, W1 G2e bench/docs merge `8a00ebcd` (artifacts `b0252858`, docs `d849ce53`; W1 self-run evidence reviewed/merged by lead; W3 verification N/A for bench/docs-only follow-up; artifacts `v3/bench/results/x64_m9_*`, logs `coord/x64/bench_logs/m9_*`, report `coord/x64/bench.md`; indicative timing only, no speedup/C4/default/full-3.0 claim). Post-M9 correctness fix merged at `dc189f47`: CORE-01 shared `lj_record_emit_checkhook_guard` (checkhook build only, after snapshot #0 before PHIs/body; default build compiled out), CORE-03 NaN GT/GE unordered via `lj_ir_numcmp`, CORE-08 only redundant `lj_xi_jit.c:1125-1126` condition, BLD-02 manual `Makefile.dep` deps; 4 core files + new `test/v3/xi_ssa_postm9_fix.lua` + new `v3/docs/XI_SSA_POSTM9_FIX.md`; verifier namespace `v3/verify_postm9_fix/*` + verifier diff `test/v3/xi_ssa_postm9_fix_diff.lua`; proof `XI_SSA_POSTM9_FIX_PROOF.md` `STATUS=PASS` SHA-256 `fade0e97940feacabf46b2e8123b4c33d9783b8495736e374ec648137380cd4a`, manifest 26/26 SHA `2678eeaf8302c18eb1950c5258cd1a80120bf41a78826cba446843e2fa4ad70b` checks 62/0, gate_values SHA `bb09e900...`, diff checks 168 digest `d2959585` stdout SHA `3bc4e465...`, source/docs audit 173/0, C2 snapshot 39 OK + manifest test 5/0; default clean build `LuaJIT 2.1.1798471361` binary SHA `09fc3c7326db59ec648b68df7e9513809ac74a74abb916f9ad409f3e36a0e84e` (matches lead integration), checkhook build SHA `1a4305a0...15588`; M0–M9/new tests and diffs PASS default/`-joff`; M9 historical audits preserved; checkhook gate 18/0, IR audit 35/0 (ordinary nins35/nk15/nexit5 and XI nins38/nk16/nexit10 both have two volatile `XLOAD/BAND+12/EQ0` hookmask guard chains rows 1-3/19-21, before first effect, snapshot #0 pos6 nslots8), probe 10/0 parity `4004/12005` plain_joff=plain_jit=xi_jit, store no-replay `210/21` table_c=20 hits 84/166; strict UBSan XI 54 ub0/all-probe 133 ub0, recover non-XI tolerated 1161/2428 `RECOVER_XI_SOURCE_UB_LOCATIONS=0`; optional ASan/repeat/determinism/stress/full run.sh deferred; no default/speedup/C4/C5/unified/full-3.0/hook-aware/strict-zero-UB claim. M10 pre-S2 probe for general #2 call-frame/whole-call fallback-deopt FAILED on `4b43a13d` (`coord/x64/m10_pre_s2_probe.md`, baseline binary `646f4ccd...`; no general call frame, whole-call restart, traceback extra wrapper frame, hooks parity fail, no positive GC/frame evidence); lead `DEFER_RTE02_IMPLEMENTATION` (no S1/S2 under `lj_xi*`-only boundary, no narrow-template substitute, M8/M9 frozen; future #2 needs new explicit core-boundary or separately reviewed Option A virtual-frame design + stronger probe; next CP3 verifier consolidation/B1 metadata/C4 preregistration, C4 template unfilled).

Counts below are the current merged integration-tree counts
(`v3-integ` merge head `8f024f46` tree `9440042d`, M13-S1 verified/merged: 81 scripts / 35 xi / quick 79 (79x2=158) / default 162 invocations (81x2) / ASan 82 files x2 = 164; historical M12-S2 verified/merged 79 scripts / 33 xi / quick 77 (77x2=154) / default 158 invocations (79x2) / ASan 80 files x2 = 160; historical M12-S1 verified/merged 77 scripts / 31 xi / quick 75 / default 154 invocations / ASan 78 files x2 = 156; historical M11-S2 merged counts 75 scripts / 29 xi / quick 73 / default 150 invocations / ASan 76 files x2 = 152; historical M11-S1 merged counts 73 scripts / 27 xi / quick 71 / default 146 invocations / ASan 74 files x2 = 148; historical M10/rtguard 71 scripts / 25 xi / quick 69 / default 142 invocations / ASan 72 files x2 = 144; historical post-M9 correctness fix verified/merged at `dc189f47`: 70 scripts / 24 xi / quick 68 / default 140 invocations / ASan 71 files x2 = 142; historical M9 merged counts 68 scripts / 22 xi / quick 66 / default 136 invocations / ASan 69 files x2 = 138; historical base `fc35335e` + frozen W2 `xi_ssa_m9.lua` / `XI_SSA_M9.md` + verifier `xi_ssa_m9_diff.lua`;
W3 independent verification `STATUS=PASS` recorded in `XI_SSA_M9_PROOF.md` SHA-256 `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962` and `coord/x64/m9_verify_track.md` SHA-256 `7a729a7ba3505c889b473fceb51b353fd1ce70a69a016d4a5faf6f58f6e671d1`; W2 frozen candidate `bddb91d5` tree `e605ab9b` branch `v3/x64-m9` base `fc35335e`; W3 branch `v3/x64-m9-verify` final HEAD `d1ffb97d` tree `911e5f9e`, W3 merge candidate `82036f62e1ceaf75d693a9dc8f8a96e220cf6abd` preserved candidate blobs; frozen manifest `v3/verify_m9/frozen_candidate.sha256` SHA `8e10206bc659a30269e0c9e7c8124b82b9e73d6cc9f90a1fea980d5c88d92eb0` entries 23/23, `gate_values.txt` SHA `59ce73579e4c90c6e145192e5a470662137d197e59ce8c13b43e0e67561b7a51`, pre-S2 evidence SHA `070be4716a77e3cfaf90574917d46b023eae55b28cd4114962184f80865f8c33`, independent diff SHA `2749243ad9dec9c093211cae55013693b2d2896a35a335c5a182a65ed6abe208`; M9 W3 remote build `LuaJIT 2.1.1798374001` binary SHA `c767cb3a7fc7bea51fc3447b175791fbb694f8b9230dd506e0332e886c12bc79`, gate points `0/1/2/100/101/102/1000/200000 -> 0/3/9/15150/15453/15759/1501500/299580`, M2 zero fallback/deopt `executed=1`/`xi_insns=19016/3800016`, XI JIT single loop trace `nins=32/nk=12/nexit=10/nsnap=10/mcode=410` PC5 `BC_LOOP(85)->BC_JLOOP(87)`, audits pre-S2 67/0/runtime 261/0/trace 271/0/IR 249/0/source-docs 148/0/manifest 47/0, M8/M7/M6/M5 153/138, 208/470, 1739/429, 904/163, diffs M0–M9/preload PASS default/`-joff` (M9 stdout SHA `3b7f2cedb9ba57a63ce73807231613c3d8865d29a0635bc46694a21fa7ddd01f`), stress 1020/0, determinism 300+50 + five full `run.sh`, full `run.sh` 68x2=136, doc_check 0, platform/seed PASS, checkhook 36/0 probe 8/8, ASan/UBSan 69x2=138 PASS (0 ASan/LSan, 2555 recoverable UBSan lines tolerated, leak off, selfhost skipped), cleanup PASS; lead accepted PASS, merged into `v3-integ` at `a2b7c0db` tree `911e5f9e`, remote workspace `luajit3_m9_integ` core `PASS xi_m9_verify_core failures=0`, aux full `run.sh` 68x2=136 `RUNSH_RC=0`, doc_check 0 `DOC_CHECK_RC=0`, platform/seed PASS, gate selfhost+docs `ALL GATE CHECKS PASSED`, cleanup `REMOTE_CLEANUP_PROOF=PASS` + `LOCAL_CLEANUP_PROOF=PASS`, logs `coord/x64/lead_logs/m9_*`; self-match diagnostic logs preserved/corrected; historical M8 combined tree counts were 66/20/64/132/67x2=134, verified candidate `b9129a08`
`xi_ssa_m8.lua` / `XI_SSA_M8.md` merged with verifier `xi_ssa_m8_diff.lua`; W3 independent proof PASS `XI_SSA_M8_PROOF.md`, merge `17008d55`;
historical candidate-only count was 65/19/63/130/66x2=132; M8 W3 PASS: M8 diff `425/0` dual-mode stdout SHA `76eba05b...ce0e`, trace 153/0, IR 138/0, source/docs 139/0, pre-S2 46/0, full `run.sh` 66x2=132, stress 930/0, ASan/UBSan 67x2=134 PASS (0 ASan/LSan, recover-mode UBSan tolerated), checkhook 32/0; lead M8 clean build binary SHA-256 `f954e87ef9f2e51847fc742d47aa3f8396deafd2b232ac8cb81065d17d70d283` 0 warnings/errors, core/probe/aux/gate ALL PASS, cleanup correction recorded; historical W2 M9 candidate-alone count 67/21/65/134/68x2=136).
Historical validation/count snapshots (kept for provenance, not current-tree claims): historical verified M7 tree counts were 64 scripts / 18 xi / quick 62 / default 128 invocations / ASan 65 files x2 = 130;
M7 candidate `defa2d93` independently PASS by verifier `86a39224` and merged `aaff9a1c`; lead integration
validation: clean build `LuaJIT 2.1.1798372001` binary SHA-256
`d12030dcc904eeea09eb94a100d56248a6cbca4727c4187613618d436a070587` 0 warnings/errors,
M7 diff 1447/0 both modes identical stdout SHA `4fdaa7ef...a664`, trace 208/0, IR 470/0,
source/docs 152/0, full `run.sh` 64x2=128 PASS, gate ALL PASS, policy 72/0, seed PASS,
W3 stress 830/0, ASan/UBSan 65x2=130 PASS (0 ASan/LSan, recover-mode UBSan tolerated);
historical verified M6 tree was 62 scripts / 16 xi / quick 60 / default 124 / ASan 63 files x2 = 126. M6 frozen candidate `8d9f006a` independently PASS by verifier `8c7693c0` and merged as
`17a87fff`; lead integrated validation on the merged tree: clean build `LuaJIT 2.1.1798371001`
(binary SHA-256 `874eec82fd0ec8b3311115c69e13c0a27cc28e27e3d10fe946b4612fddcbbd71`, 0 warnings/errors),
M6 diff `1359/0` both modes identical stdout SHA, trace audit `1739/0`, IR metadata `429/0`,
source/docs `127/0`, full `run.sh` 62x2=124 PASS, gate (selfhost+docs) ALL PASS, policy `72/0`,
seed PASS, `x64_perf.sh QUICK=1` `runs=108 ok=42 skip=66 fail=0`, ASan/UBSan verifier scope
63x2=126 PASS (0 ASan/LSan; recover-mode UBSan tolerated). Historical lead integrated
tree validation at `ce48013e` (`LuaJIT 2.1.1798359117`, binary SHA-256
`77b9f53e…10b3`): clean build 0 warnings/errors, `run.sh` 116/116 RC=0,
trace audit 1343/0, doc_check 0, policy 72/0, matrix 60/3/0, crossbuild 4/1/0,
seed/M0c PASS, gate (selfhost+docs) PASS, ASan/UBSan 59×2 PASS (0 ASan/LSan,
2151 recover-mode UBSan tolerated, skip selfhost). Runtime pass results are
marked as reported by implementation/independent verification runs or the lead
remote validation (historical snapshots are labeled with their commits).

Concurrency/lock/timeout expectations: the scripts are strictly serial
internally and do not acquire a lock themselves. On a shared builder or CI
host, wrap each invocation in your own external lock (for example
`flock /path/to/run.lock ...`) and an outer timeout; per-process/wall timeouts
are built in and configurable (`V3_CHECK_*`, `V3_SELFHOST_TIMEOUT`,
`V3_SELFHOST_WRAP_TIMEOUT`, `V3_ASAN_TIME*`, `V3_CROSS_*_TIME`,
`V3_MATRIX_*_TIME`, `V3_BUILD_TIMEOUT`). Only `make` uses `-j$V3_JOBS`; test
runs stay single-process.

## 1. Build/version reproducibility

`.relver` in a plain checkout is the git-archive template `$Format:%ct$`;
`src/Makefile` normally derives the numeric commit epoch from `.git` via
`git show -s --format=%ct`. The tracked repository-root `.relver` is
intentionally this archive template (`/.relver export-subst` in
`.gitattributes`), not a generated numeric artifact; only numeric/materialized
`.relver` is forbidden to commit. Isolated source copies that exclude `.git`
used to leave the template in place and silently produce `ROLLING`.

- `asan.sh`, `crossbuild.sh`, and `matrix.sh` now materialize `.relver` in
  every isolated copy from (in order): numeric `SOURCE_DATE_EPOCH`, `git show
  -s --format=%ct` in the original checkout, or an already-numeric `.relver`
  (e.g. from `git archive`). If none is available they fail clearly.
- Seed verification scripts are separate from `gate.sh`/`asan.sh`:
  `v3/scripts/seed_check.sh` (current M0b/M0c implementation checks incl.
  optional M0c external program loader and ASan/UBSan),
  `v3/seed/test_m0c_loader.sh` (M0c loader determinism/vectors/negatives/
  clean-env/sanitizer), `v3/seed/verify_m0b/verify_m0b.sh` (independent
  366-check H-T1–H-T8 M0b run), and historical
  `v3/seed/verify/verify_seed.sh` (144-check H-S1–H-S8 M0a run, base
  `e6e9477` snapshot only). They require a built host `src/luajit` only as
  build-time generator/verifier/oracle; the standalone ELF links libc only and
  is checked with `ldd`/`readelf`/`nm`.
- Build logs are checked for the `ROLLING`/`$Format`/genversion warnings, and
  built binaries are checked for `2.1.<commit-epoch>` (not `ROLLING`).
- `src/host/genversion.lua` now rejects a literal unexpanded `.relver`
  template (or a previous `ROLLING` marker) unless `LUAJIT_ALLOW_ROLLING=1`
  is explicitly set; fallback remains available for legacy non-reproducible
  builds.
- `src/Makefile` also lists `host/genversion.lua` as a dependency of
  `luajit.h`, and `dynasm/dynasm.lua` plus `dynasm/dasm_*.h` as dependencies of
  `host/buildvm_arch.h`. `src/Makefile.dep` was manually updated with the
  missing direct includes (`lib_jit.o`: `lj_ff.h`/`lj_ffdef.h`, `lj_gc.o`:
  `lj_ccallback.h`, `lj_ir.o`: `lj_func.h`, `lj_trace.o`: `lj_ffdef.h`);
  `make depend` is still not run by these scripts.
- Historical Stage A/C-era ARM32 dispatch-padding compile-time assertions were
  removed together with obsolete backends in Stage B; current
  `src/lj_dispatch.h` retains only the x64/ARM64 shared dispatch layout
  (covered by the matrix/crossbuild/native tests).

## 2. `gate.sh`

`v3/scripts/gate.sh [path-to-luajit]` runs the checks below serially:

| Order | Check | Default | Pass criterion | Missing external behavior |
|---|---|---|---|---|
| 1 | smoke/version | always | `luajit -v` rc 0 within 10s and not `ROLLING` | binary required (exit 2 if missing) |
| 2 | arena `luajit3_test/test.lua` | `V3_CHECK_LJ3=1` | rc 0 and `11 passed, 0 failed` | `SKIP` |
| 3 | six benches default JIT | `V3_CHECK_BENCH=1` | exact stdout per bench, timeout 120s | `SKIP` |
| 4 | six benches `-joff` | `V3_CHECK_BENCH=1` | exact stdout per bench, timeout 120s | `SKIP` |
| 5 | `v3/tests/jit_*.lua` | always if present | rc 0 in default and `-joff`; output must match except explicit mode-specific allowlist (`jit_syntax_record.lua`, `jit_telemetry.lua`), timeout 120s | internal (repo) |
| 6 | selfhost SSA/VM tests | `V3_CHECK_SELFHOST=1` | rc 0 and `ALL SELFHOST TESTS PASSED` | internal (repo) |
| 7 | lua5.1 official suite | `V3_CHECK_51=0` | rc 0 and `final OK !!!`, timeout 180s | `SKIP` |
| 8 | luajit2 suite | `V3_CHECK_LJ2=0` | rc 0, timeout 180s | `SKIP` |
| 9 | `test/v3/*.lua` | always if present | rc 0 in default and `-joff`; deterministic stdout must match byte-for-byte except timing-based `pattern_redos.lua` and the two internal benchmarks; timeout 120s | internal (repo) |
| 10 | perf rough timings | `V3_CHECK_PERF=0` | prints serial ms per bench/mode | `SKIP` |
| 11 | docs consistency | `V3_CHECK_DOCS=1` | `v3/scripts/doc_check.sh` exits 0 | internal (repo) |

Benchmark expected stdout: spectral-norm `0.361967397`, n-body
`-0.169075164 -0.169092782`, mandelbrot `571628`, fannkuch-redux
`38 73196`, binary-trees `32767 163830`, nsieve `98610`.

### Gate environment variables

| Variable | Default | Meaning |
|---|---|---|
| `V3_CHECK_LJ3` | `1` | arena `luajit3_test/test.lua` |
| `V3_CHECK_BENCH` | `1` | six standard external benches, default and `-joff` |
| `V3_CHECK_SELFHOST` | `1` | `v3/selfhost/run_tests.sh` |
| `V3_CHECK_51` | `0` | lua5.1 suite (`final OK !!!`; known baseline failure in this env) |
| `V3_CHECK_LJ2` | `0` | luajit2 suite (rc=0) |
| `V3_CHECK_PERF` | `0` | print one serial rough ms timing per bench/mode |
| `V3_CHECK_INTERNAL_BENCH` | `1` | run repo `test/v3/pattern_bench.lua` and `global_plus_microbench.lua`; `0` skips them with `SKIP` lines |
| `V3_CHECK_DOCS` | `1` | run `v3/scripts/doc_check.sh` |
| `V3_STRICT_EXTERNAL` | `0` | missing external suites/benches become failures |
| `V3_SELFHOST_TIMEOUT` | `300` | per-process timeout passed to selfhost runner (stage3 now ~105–178s) |
| `V3_SELFHOST_WRAP_TIMEOUT` | `900` | outer wall timeout around selfhost runner (full suite ~469s) |

`V3_CHECK_INTERNAL_BENCH=0` is the separation between correctness tests and
the two internal microbenchmarks (they print timing-dependent output, so they
are excluded from default-vs-`-joff` stdout equality together with
`pattern_redos.lua`). The current M13-S1 Option-A boundary-handoff
entry test set (merged at `8f024f46` tree `9440042d`; candidate `dd33297a` tree
`c83ca846`, W3 exact-SHA PASS `032fd7e1`, tracker exact-SHA
`GATE_VERDICT=PASS`; historical M12-S2 `f18b0b60` 79 scripts; historical
M12-S1 `7d31b706` 77 scripts; historical M11-S2 `ded145a1` 75 scripts;
historical M11-S1 `bde798f1` 73 scripts; historical CP5 #2 M10 S1 + rtguard
`b64647e5`/`cbff66ee` 71 scripts) has **81 scripts**:
syntax/dump 7 (`test_audit_subset`, `test_bitop_metamethods`, `test_compound3`,
`test_idiv_bitmm`, `test_namedvararg`, `test_syntax_edges`, `dump_compat`),
pattern 6 (5 correctness + `pattern_bench`), gc 8 (6 `gc_*` + `fix_gc_limits`
+ `run_gc_tests` wrapper), global+ 9 (8 `global_plus_*` including
`global_plus_microbench` + `fix_global_plus`), instr 4, ffi 7 (including
`test_ffi128_ops`), serializer 3, ctfe 2 (`ctfe_core`, `ctfe_memory`), xi 35
(`xi_ssa_m0`, `xi_ssa_m1`, `xi_ssa_m2`, `xi_ssa_preload`, `xi_ssa_diff`,
`xi_ssa_m1_diff`, `xi_ssa_m2_diff`, `xi_ssa_preload_diff`, `xi_ssa_m3`,
`xi_ssa_m3_diff`, `xi_ssa_m4`, `xi_ssa_m4_diff`, `xi_ssa_m5`, `xi_ssa_m5_diff`,
`xi_ssa_m6`, `xi_ssa_m6_diff`, `xi_ssa_m7`, `xi_ssa_m7_diff`, `xi_ssa_m8`,
`xi_ssa_m8_diff`, frozen `xi_ssa_m9`, verifier-owned `xi_ssa_m9_diff`,
verified candidate `xi_ssa_postm9_fix`, verifier-owned
`xi_ssa_postm9_fix_diff`, candidate `xi_ssa_m10`, candidate `xi_ssa_m11`,
verifier-owned `xi_ssa_m11_diff`, candidate `xi_ssa_m11s2`, verifier-owned
`xi_ssa_m11s2_diff`, candidate `xi_ssa_m12s1`, verifier-owned
`xi_ssa_m12s1_diff`, candidate `xi_ssa_m12s2`, verifier-owned
`xi_ssa_m12s2_diff`, candidate `xi_ssa_m13s1`, verifier-owned
`xi_ssa_m13s1_diff`; historical M12-S2 tree 79/33, historical M12-S1 tree
77 scripts/xi 31, historical M11-S2 tree 75/29, historical M11-S1 73/27,
historical M10/rtguard 71/25,
historical verified M8 tree 66/20, M7 tree 64 and M6 tree 62). The two
internal benchmarks are `pattern_bench.lua` and `global_plus_microbench.lua`;
default gate runs all 81 in both modes (162 invocations; historical M12-S2
79/158, historical M12-S1 77/154, historical M11-S2 75/150, historical
M11-S1 73/146, historical M10/rtguard 71/142, historical post-M9 fix tree
70/140, historical M9 tree 68/136), while `V3_CHECK_INTERNAL_BENCH=0`/quick
mode runs 79 in both modes (158 invocations; historical M12-S2 77/154,
historical M12-S1 75/150, historical M11-S2 73/146,
historical M11-S1 71/142, historical M10/rtguard 69/138, historical post-M9 fix
tree 68/136, historical M9 tree 66/132) and prints `SKIP` lines for the two
benchmarks.

All deterministic `test/v3/*.lua` tests must produce identical stdout/stderr in
default and `-joff` modes; mismatches fail the gate. `v3/tests/jit_*.lua` has
**9 tests** at base (see section 2 order 5): they run in default and `-joff`
and compare output byte-for-byte, except the explicit mode-specific allowlist
`jit_syntax_record.lua` and `jit_telemetry.lua`, which print per-mode stats/
output and are checked for rc only. `jit_hotpaths.lua` uses deterministic
workload bodies and real expected-value assertions (not rc-only), with
`OK jit_hotpaths` as its final line.

Every repo test, perf/bench invocation, and the luajit2 suite is launched with
cleared `LUA_PATH=`/`LUA_INIT=`; the lua5.1 suite intentionally supplies its
own controlled `LUA_PATH`/`LUA_INIT`. Repo tests additionally receive
`V3_LUAJIT_BIN=<tested binary>`, and `V3_JIT_MODE=on|off`. Tests that re-exec
or spawn children (`global_plus_*`, `fix_global_plus.lua`, `instr_assertdump.lua`)
propagate `-joff`/`V3_JIT_MODE` and assert the spawned child actually observes
the expected JIT state. `find_exe` uses `V3_LUAJIT_BIN` / `arg[-1]` instead of
requiring the executable name to contain `luajit`.

Benchmarks and suites use external data when available:

```
$LUAJIT_ARENA/
  bench/
    spectral-norm.lua n-body.lua mandelbrot.lua fannkuch-redux.lua
    binary-trees.lua nsieve.lua
    tests/
      luajit3_test/test.lua            # 11 passed, 0 failed
      luajit2_test/test.lua            # V3_CHECK_LJ2=1
      lua5.1_test/all.lua              # V3_CHECK_51=1
```

Resolution order: explicit `V3_BENCH_DIR` / `V3_TESTS_DIR`, then
`LUAJIT_ARENA` (`<arena>/bench`, `<arena>/bench/tests`), then auto-probe
`$ROOT/../luajit-arena`, `$ROOT/../../luajit-arena`, `$ROOT/../../../luajit-arena`,
`$HOME/luajit-arena`. Nonexistent explicit paths print `NOTE` and disable that
source. With `V3_STRICT_EXTERNAL=0` missing external items are `SKIP`; with
`V3_STRICT_EXTERNAL=1` they fail.

## 3. `ci.sh`

`v3/scripts/ci.sh [--quick]`:

1. Optionally cleans and builds (`make clean && make -j2` by default;
   `V3_CLEAN` controls clean, `V3_JOBS` controls jobs, `V3_BUILD=0` reuses
   `V3_BIN`, `V3_BUILD_TIMEOUT` bounds build/clean).
2. Invokes `gate.sh` with `./src/luajit` (or `V3_BIN`) and inherited
   `V3_CHECK_*`, `LUAJIT_ARENA`, `V3_BENCH_DIR`, `V3_TESTS_DIR`,
   `V3_STRICT_EXTERNAL`.

Modes:

- Full (default): clean build; gate runs smoke, six external benches,
  `v3/tests/jit_*.lua`, selfhost, `test/v3/*.lua` including internal
  benchmarks, and docs check. Missing external items are `SKIP`.
- Quick (`V3_QUICK=1` or `--quick`): skips clean by default and exports
  `V3_CHECK_SELFHOST=0`, `V3_CHECK_BENCH=0`, `V3_CHECK_PERF=0`,
  `V3_CHECK_INTERNAL_BENCH=0` unless explicitly set. Still runs smoke,
  `v3/tests/jit_*.lua`, arena luajit3 (if available), and the 79 non-benchmark
  `test/v3/*.lua` scripts in default + `-joff` (internal benchmarks print
  `SKIP`).

## 4. `asan.sh`

`v3/scripts/asan.sh` copies sources to an independent temporary (or
`V3_ASAN_BUILD_DIR`) directory, materializes `.relver`, cleans `src`, and
builds static with:

```sh
make BUILDMODE=static \
  XCFLAGS='-fsanitize=address,undefined -fno-omit-frame-pointer' \
  LDFLAGS='-fsanitize=address,undefined'
```

Notes:

- `LDFLAGS` carries the sanitizer runtime to link (`XCFLAGS` alone is not in
  `TARGET_ALDFLAGS`). Host `minilua`/`buildvm` are sanitized too; the build
  uses `ASAN_OPTIONS=detect_leaks=0` because one-shot `buildvm` intentionally
  does not free everything.
- Build log version warnings and the built binary version are checked before
  tests; isolated copies report numeric `2.1.<commit-epoch>`.
- Selected coverage runs from the copied build root and includes:
  `pattern_*.lua` / `fix_pattern_*.lua` (excluding `pattern_bench.lua`),
  `gc_*.lua` / `fix_gc_*.lua` (including `gc_matrix.lua` and `pattern_memory`
  via the pattern glob), `ffi_*.lua` / `fix_ffi_*.lua`,
  `global_plus_*.lua` / `fix_global_plus.lua` (excluding
  `global_plus_microbench.lua`, and excluding `global_plus_cli.lua` /
  `global_plus_linter.lua` whose exact captured child stdio would be
  contaminated by recover-mode UBSan stderr), `instr_*.lua` /
  `fix_instr_*.lua`,
  `serializer_*.lua`, `xi_ssa_*.lua`, explicit syntax list (`test_audit_subset.lua`,
  `test_compound3.lua`, `test_idiv_bitmm.lua`, `test_namedvararg.lua`,
  `test_syntax_edges.lua`), `ctfe_core.lua`, `run_gc_tests.lua`, and
  `v3/tests/jit_*.lua`, each in default JIT and `-joff`; then
  `v3/selfhost/run_tests.sh` (including host-only tests; the supplied CI
  workflow sets `V3_ASAN_SKIP_SELFHOST=1` because the native gate already runs
  the slow ~469s suite). This resolves to 82 files x 2 modes (164 invocations/
  static selector count for the M12-S2 W3-PASS/merged tree `f18b0b60` tree `ceacce28`;
  candidate `d5020fb9` tree `0e5e4932`, W3 `243e98a7` + tracker PASS; historical
  M12-S1 tree `7d31b706` resolved to 78 files x2=156; historical
  M11-S2 tree `ded145a1` resolved to 76 files x2=152; historical
  M11-S1 tree `bde798f1` resolved to 74 files x2=148;
  historical M10/rtguard tree `b64647e5`/`cbff66ee` resolved to 72 files x2=144;
  historical post-M9 fix tree `dc189f47`/`d5c1ba4a` resolved to
  71 files x 2 modes = 142; historical M9 merged integration tree `v3-integ`
  `a2b7c0db` tree `911e5f9e`, base `fc35335e` + frozen W2 `xi_ssa_m9.lua` +
  verifier `xi_ssa_m9_diff.lua`, W3 PASS `d1ffb97d` + lead merge/remote validation
  PASS remains 69 files x2=138; historical M8 combined tree was
  67 files x2=134, candidate-only historical count 66x2=132; historical W2 M9 candidate-alone 68x2=136; including the twenty-nine `xi_ssa_*.lua` files;
  historical verified M7 tree was 65x2=130
  and M6 tree was 63x2=126; verifier-owned
  `xi_ssa_m3_diff.lua`/`xi_ssa_m4_diff.lua`/`xi_ssa_m5_diff.lua`/`xi_ssa_m6_diff.lua`/`xi_ssa_m7_diff.lua`/`xi_ssa_m8_diff.lua`/`xi_ssa_m9_diff.lua`/`xi_ssa_m11_diff.lua`
  remain separate from the W2-owned M6/M7/M8/M9/M10/M11 tests).
  `ctfe_memory.lua`, `test_bitop_metamethods.lua`, `test_ffi128_ops.lua` and
  `dump_compat.lua` are covered by the normal gate only and are not selected by
  `asan.sh`.
- Any nonzero test rc or `AddressSanitizer`/`LeakSanitizer` diagnostic fails
  the script. Runtime `ASAN_OPTIONS` defaults to `detect_leaks=0`;
  `ASAN_DETECT_LEAKS=1` enables LeakSanitizer (default `0` because existing
  one-shot/prototype paths intentionally retain allocations, avoiding false
  leak failures). The script prints `leak_check=on|off`.
- UBSan runs in recover mode by default and diagnostics are counted; existing
  core LuaJIT diagnostics are tolerated unless `V3_ASAN_STRICT_UB=1`.

## 5. `matrix.sh`

`v3/scripts/matrix.sh` builds and smokes separate source copies for native
x64 configurations:

| Variant | `XCFLAGS` | Runtime assertion |
|---|---|---|
| `default` | (none) | ffi available, gc64=1 |
| `noffi` | `-DLUAJIT_DISABLE_FFI` | `require("ffi")` fails, build.ffi=0 |
| `gc64` | `-DLUAJIT_ENABLE_GC64` | build.gc64=1 |

For this source tree x64 defaults to GC64 enabled; `LUAJIT_DISABLE_GC64`
selects the removed legacy non-GC64 x64 path and is rejected by Stage B policy
(`src/Makefile`/`src/lj_arch.h`), while `LUAJIT_ENABLE_GC64` is accepted as an
explicit request and verified through
`jit.util.vmstats().build.gc64`. `V3_MATRIX_VARIANTS` selects a
subset (`default noffi gc64` by default). Each variant checks the build
log/binary version, runs a runtime build-flags + FFI smoke, runs focused
`test/v3` tests (including FFI-guarded `test_idiv_bitmm.lua`,
`test_compound3.lua`, `test_syntax_edges.lua`, pattern/gc/global+/instr/
serializer/ctfe) in default and `-joff`, and runs the arena luajit3 suite when
available (otherwise reports `SKIP`). `V3_MATRIX_KEEP_BUILD=1` keeps copies;
`V3_MATRIX_BUILD_TIME`/`V3_MATRIX_TEST_TIME` bound commands. The enhancement
report recorded `matrix: pass=60 skip=3 fail=0` for default/no-FFI/GC64
(arena smoke SKIP); this docs pass did not re-run it.

no-FFI-safe tests: `test_idiv_bitmm.lua`, `test_compound3.lua`, and
`test_syntax_edges.lua` load their FFI `LL`/`ULL` cases via `loadstring` only
when `pcall(require, "ffi")` succeeds, print a clear `SKIP ... FFI disabled`
message otherwise, and retain full FFI semantics when FFI is enabled.

## 6. `crossbuild.sh`

Stage B platform policy (experimental, not #1092 consensus): only `x64` and
`arm64` are buildable; target names `x64 arm64 rv64 arm x86 ppc mips mips64`
remain accepted for accounting, with default **`x64 arm64`**. `rv64` is
policy-only (`EXPECTED-UNIMPLEMENTED`, no build, never PASS/SKIP). Explicit
obsolete targets (`arm x86 ppc mips mips64`) are reported as `EXPECTED-REMOVED`
with a separate summary count and no make/dasc/buildvm invocation because their
backend files were deleted in Stage B; `LUAJIT_ALLOW_OBSOLETE_TARGET=1` is
ignored and no compatibility override exists. `V3_CROSS_MODE=auto` does a full
native build for the host target, a full cross build + qemu smoke when a cross
toolchain is detected, and otherwise explicitly `SKIP`s the full build and runs
static VM generation validation. `V3_CROSS_MODE=static` runs only static
validation. A 64-bit host compiler/toolchain is required.

Key facts:

- `CROSS=<prefix>` prefixes target tools; `HOST_CC` builds host
  `minilua`/`buildvm` and must be a 64-bit host compiler; 32-bit host targeting
  and obsolete 32-bit targets are unsupported in Stage B.
- Every copy has numeric `.relver` materialized; build logs and smoke `-v`
  outputs are checked for the expected commit epoch and absence of `ROLLING`.
- Static target preprocessing accepts clang `-target <triplet>` or a validated
  host-gcc fallback using explicit `LUAJIT_TARGET` for the retained x64/arm64
  targets. Each candidate is accepted only after verifying exact
  `LJ_ARCH_NAME`, `LJ_ARCH_BITS`, `LJ_ARCH_ENDIAN`, `LJ_GC64`, and `LJ_HASFFI`
  macro values. If neither clang nor a validated gcc fallback is available, the
  target prints `SKIP` honestly.
- Static validation generates `vm_<arch>.dasc -> host/buildvm_arch.h` and then
  buildvm + `lj_vm.S` + `lj_*def.h`/`jit/vmdef.lua` with a pointer-size-
  compatible host compiler; real dasc/buildvm errors are `FAIL`, missing
  toolchain/host compiler/QEMU are `SKIP`.
- **Historical integrated-tree validation snapshots** (superseded by the current post-M9 fix `dc189f47` tree/evidence above; preserved for provenance. Current post-M9 proof/evidence is `XI_SSA_POSTM9_FIX_PROOF.md` and `coord/x64/postm9_fix_{verify,integ_logs}/`; historical M9 W3/lead evidence is in `XI_SSA_M9_PROOF.md`, `coord/x64/m9_verify_track.md`, `coord/x64/m9_verify_logs/`, and `coord/x64/lead_logs/m9_*.log`/`m9_integ_merge_review.log`; historical M8 W3/lead evidence is in `XI_SSA_M8_PROOF.md` and `coord/x64/lead_logs/m8_*.log`; G2d bench evidence is in `X64_BENCH_BASELINE.md`, `v3/bench/results/x64_m8_*`, and `coord/x64/bench_logs/m8_*`). Historical snapshot: remote x64 Docker workspace
  `luajit3_core`, `v3-integ` `ce48013e` = Stage B + M4 + audit fixes: clean
  x64 build 0 warnings/errors (`LuaJIT 2.1.1798359117`, binary SHA-256
  `77b9f53e…10b3`); `sh test/v3/run.sh` RC=0 (58×2=116 calls); default
  `crossbuild.sh` (`x64 arm64`) gives `pass=4 skip=1 fail=0
  expected_removed=0 expected_unimplemented=0` (x64 native full+smoke; arm64
  full cross SKIP due to no toolchain, static dasc/buildvm PASS); explicit
  obsolete/rv64 targets are accounted as `EXPECTED-REMOVED`/
  `EXPECTED-UNIMPLEMENTED` with no build; `test_platform_policy.sh`
  `pass=72 fail=0`; `matrix.sh` `pass=60 skip=3 fail=0`; `doc_check.sh`
  `failures=0`; `gate.sh` (selfhost + v3 JIT + test/v3 + docs) passes; ASan/
  UBSan selector 59 files x2 = 118 PASS (0 ASan/LSan, 2151 recover-mode UBSan
  tolerated, `V3_ASAN_SKIP_SELFHOST=1`). Historical Stage B candidate
  `a0032a3f` independent harness passed 164/0 (`PLATFORM_B_PROOF.md`);
  historical intermittent `xi_ssa_m3.lua` trace-built assertion (also
  reproduced 1/50 on base `dab1c711`) was fixed by M4 test helper `jit.off` +
  local assertions and stable on final tree. Independent Stage B integrated
  verification on `06c69c17` (commit `9424ecf2`) passed **167/0**: clean build
  `LuaJIT 2.1.1798360141` binary SHA-256
  `5495a9675e73dc22198210f6e52cb9810c55e0bca981a0316e0ce0dfb28b038d`, run.sh
  116 calls, policy 72/0, matrix 60/3/0, crossbuild 4/1/0, gate PASS, source
  integrity PASS, doc_check 0 (ASan not rerun by verifier; lead ce48013e
  ASan 59×2 PASS recorded as context; historical candidate a0032a3f 164/0
  preserved). Stage A historical validation
  (`v3/platform-baseline-policy`) gave the same default counts and
  `x86 mips rv64` accounting `expected_removed=2 expected_unimplemented=1`;
  historical enhancement-tooling all-target `pass=14 skip=5 fail=0` predates
  the policy cutover and is not a live support claim.
- **Historical/frozen ARM64 QEMU follow-up validation** (`v3/qemu-arm64-runtime`, base
  `9990ca23`, code/test fix `f6fbcfe1`): remote Docker container
  `lj3-qemu-arm64` (`owbuild-builder:bookworm` + `qemu-user-static` +
  `gcc-aarch64-linux-gnu`/`libc6-dev-arm64-cross`), clean synced tree with
  `.relver=1798360813`, serial build `make BUILDMODE=static TARGET_SYS=Linux
  HOST_CC=gcc CROSS=aarch64-linux-gnu- TARGET_STRIP=:` → 0 warnings/errors,
  `LuaJIT 2.1.1798360813`, ELF SHA-256
  `058dc859edcf4edee2d8080d12363335666a9fb0d42dd86dd356435ff4cda5dd`.
  With `/tmp/qemu-luajit` wrapper
  (`exec qemu-aarch64-static -L /usr/aarch64-linux-gnu /workspace/src/luajit
  "$@"`) and `LUAJIT=/tmp/qemu-luajit`, `test/v3/run.sh` gives **58×2=116
  RC=0**; M0/M1/M2/preload/M3/M4 differentials 13410/8442/5262/1131/918/2046
  PASS both modes; `crossbuild.sh` with cross toolchain
  **pass=4 skip=0 fail=0**; same-tree x64 clean build regression (separate copy
  in the container, same `.relver`) 0 warnings/errors, SHA-256
  `c60c2d1c4b587f4943f285be1efef0b8fd77d47c8f863559fd90ed583f856331`,
  `run.sh` 116/116 RC=0. Fixes: appended normal-opcode dispatch ranges,
  `vm_arm64.dasc` trace-exit hook `TMP1` dispatch, dual-number `numberVnum`
  FFI bitop operands, `#if LJ_DUALNUM` XI integer ops/UNM, dual-number
  serializer/preload test expectations. ARM64 QEMU did not run ASan/UBSan;
  health/limits and logs are in `ARM64_QEMU_VALIDATION.md`; the container is
  removed and remote processes checked after validation; all commands used
  remote-internal `timeout` + external serial `flock`.
- Full cross/QEMU execution remains environment-dependent; historical/frozen ARM64 QEMU was
  manually validated on the remote builder (not current x64 capability), but there is no automated
  per-commit RV64/ARM64 baseline runtime CI matrix, and build success/tiny
  smoke alone would not replace a runtime test matrix.

## 7. Platform policy and Stage C capability probes

`v3/scripts/platform_policy.sh` is read-only (reads
`v3/platform_baseline.tsv`; no builds or mutations). Stage A queries remain
`list`, `describe ARCH`, `is-baseline ARCH`, `is-obsolete ARCH` and
`capabilities`; Stage C adds explicit capability records and probes:

| Capability | Target/arch | Manifest status | implemented | Probe |
|---|---|---|---|---|
| `x64_v3` | `x64-v3` / `x64` | `planned_unimplemented` | 0 | `probe x64` |
| `arm64_crypto` | `arm64-crypto` / `arm64` | `planned_unimplemented` | 0 | `probe arm64-crypto` |
| `rv64_rva23` | `rv64-rva23` / `rv64` | `planned_unimplemented` | 0 | `probe rv64` / `expect-unimplemented rv64` |

Commands and semantics:

- `capabilities` prints one `capability: ...` line per baseline capability
  with `status=planned/unimplemented implemented=0 ... runtime_support=no
  jit_support=no`; `capability CAPABILITY_OR_TARGET` prints the deterministic
  capability record (`capability_id`, `target_id`, `arch_token`,
  `capability_status`, `status=planned/unimplemented`, `implemented=0`,
  `target_implemented=0`, `backend`, `required_features`, `probe`,
  `runtime_support=no`, `jit_support=no`, `backend_support=no`). Unknown
  capabilities/targets exit nonzero; nothing reports `implemented=1`.
- `probe x64` (C2 x64-v3 prerequisite probe) reports host architecture,
  `/proc/cpuinfo` flags (`avx`, `avx2`, `bmi1`, `bmi2`, `f16c`, `fma`, `movbe`,
  `lzcnt`/`abm`) and compiler `-march=x86-64-v3` preprocessor macros, with
  explicit `missing=`/`compiler_missing=`/`cpu_features_missing=` fields. It is
  informational only: even `prereq_status=present` leaves `implemented=0` and
  does not enable x64-v3 codegen or change `jit.arch` (existing x64 remains the
  legacy GC64 bootstrap).
- `probe arm64-crypto` (C3 placeholder probe) reports aarch64 host/CPU Crypto
  features (`aes`, `sha1`, `sha2`, `pmull`), cross-compiler
  `-march=armv8-a+crypto` macro availability, and backend/DynASM file presence;
  it always reports `crypto_feature_detection=absent`,
  `crypto_codegen=absent`, `implemented=0`. No ARM64 Crypto instruction
  selection/CPU detection is changed; static arm64 generation still works where
  a preprocessor is available.
- `probe rv64` (C4 placeholder) reports missing target ID/backend/DynASM/
  emitter/JIT feature detection and optional compiler prerequisites;
  `expect-unimplemented rv64` (also `rv64-rva23`/`rv64_rva23`) is an explicit
  negative check that prints `EXPECTED-UNIMPLEMENTED ... implemented=0` and
  succeeds only while unimplemented. `src/Makefile` rejects explicit
  `TARGET_LJARCH=rv64`/`rv64-rva23`, and
  `LUAJIT_TARGET=LUAJIT_ARCH_RISCV64` preprocessing fails honestly as no target
  architecture. There is no `LUAJIT_ARCH_RISCV64`, `vm_rv64.dasc` or
  `dasm_rv64.lua`; `crossbuild.sh` keeps `rv64` as `EXPECTED-UNIMPLEMENTED`,
  never PASS/SKIP.
- C5 non-claims: probes/checks report compiler/CPU/prerequisite facts only and
  never convert static generation, compile probes or manifest flags into
  runtime/JIT/backend support claims.
- Manifest schema validation (fail closed): `platform_policy.sh` validates the
  11-field header, non-empty data rows, exact 11 tab fields, valid policy/
  capability statuses, unique ids/arch/capability ids, numeric implementation
  fields, `implemented=0`/`capability_implemented=0` for
  `planned_unimplemented` and capability/target consistency before every
  command. Malformed, truncated, comment-only, duplicate or tampered manifests
  fail nonzero with a diagnostic instead of emitting capability summaries.

`v3/scripts/test_platform_policy.sh` exercises Stage B checks (manifest,
obsolete/legacy-x64 rejection, `override_rejected` for all five obsolete
targets plus legacy non-GC64 x64, default x64 acceptance, obsolete/shared file
deletion and retention audits, crossbuild accounting) and Stage C checks for
capability `implemented=0`, probe non-claims, RV64 selection rejection/
no-fake-source checks, source non-leak checks and isolated malformed/tampered/
duplicate manifest negatives (72 checks total; Stage C historical 70 checks;
initial Stage C candidate 55 checks). Stage B remote validation records are in
`v3/docs/PLATFORM_BASELINE.md` / `coord/platform_b_impl.md`. Stage C remote x64
Docker validation (historical, before Stage B deletion)
(`v3/platform-baseline-probe`, initial historical candidate `f935cd9`): policy
tests `pass=55 fail=0`; clean x64 build rc 0 with runtime `jit.arch == "x64"`;
`probe x64` `prereq_status=present` still `implemented=0`, `probe arm64-crypto`/
`probe rv64` `prereq_status=missing` on x64 Docker (no aarch64/riscv64 host/
cross compiler), `expect-unimplemented rv64` prints
`EXPECTED-UNIMPLEMENTED ... implemented=0`; default crossbuild `pass=4 skip=1
fail=0 expected_removed=0 expected_unimplemented=0`; matrix `pass=60 skip=3
fail=0`; `doc_check` 0 failures. Fix branch
`v3/platform-baseline-probe-fix` remote validation in workspace
`luajit3_platform_c_fix`: policy tests `pass=70 fail=0`; clean x64 build 0
warnings/errors (`LuaJIT 2.1.1798344039`); `doc_check.sh` 0 failures; default
crossbuild `pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0`;
independent verifier harness (copied with only the hardcoded policy-test count
expectation updated `55 -> 70`) `pass=156 fail=0`, `PLATFORM C VERIFICATION
PASSED`. Logs are under `/workspace/luajit3/coord/platform_c_fix_logs/` (see
`v3/docs/PLATFORM_BASELINE.md`).

## 8. `doc_check.sh`

`v3/scripts/doc_check.sh` verifies required V3 docs exist and greps V3 markdown
for known stale claims: obsolete base commit references, unpushed/no-push
wording, obsolete selfhost size/test/line counts, unmerged/before-merge
wording, obsolete error-location prefix claims, nonexistent audit-report
references, obsolete prototype/JIT-fallback flag claims (removal/historical
notes are allowed), stale preload-merge counts/quick-mode counts/ASan-selector
claims, unqualified sidecar-serialization claims, and unqualified legacy
GC64 fallback claims. It also cross-checks current `test/v3` and ASan-selector
counts against the tree. It requires `v3/README.md`,
`v3/docs/SERIALIZER_ENVELOPE.md`, and the XI preload proof doc.
It prints `PASS`/`FAIL` per category with `file:line:content` for matches and
exits nonzero on any failure. It is wired into `gate.sh` with
`V3_CHECK_DOCS=1` (set `0` to skip during local focused runs). It requires the
XI M0/M1/M2/preload (including proof) and seed M0/M0B + proof docs and reports
0 failures on the current tree; the checker is not weakened to hide stale
claims.

## 9. GitHub Actions workflow

`.github/workflows/v3.yml`:

- `x86_64-gate`: shell syntax checks (including new scripts), full `ci.sh`,
  plus quick-mode and strict-external self-tests.
- `arena-bench`: optional external arena/benches via repository variable
  `LUAJIT_ARENA`.
- `platform-policy`: runs `v3/scripts/test_platform_policy.sh` (Stage B
  deletion/override rejection, Stage C manifest, helper, capability probes/
  non-claims, RV64 negative checks, build rejection and crossbuild accounting).
- `cross-arch`: matrix `x64 arm64` with matching cross/QEMU packages and
  `crossbuild.sh` (no obsolete toolchain installs, no fake rv64 job).
- `build-matrix`: runs `v3/scripts/matrix.sh` (default/no-FFI/GC64).
- `sanitizer`: runs `v3/scripts/asan.sh` (ASan/UBSan, default leak off; workflow
  sets `V3_ASAN_SKIP_SELFHOST=1`, override to `0` to include selfhost).

Permissions are `contents: read`; checkout uses `persist-credentials: false`;
no secrets/caches are used. CI relies on apt/network access for toolchains,
so offline use requires a prebuilt image containing the same packages.

## 10. Known limitations

- External arena is not vendored; clean CI runners `SKIP` external suites and
  benches unless configured. The arena `luajit3_test` suite count is 11 tests
  and `luajit2_test` report is 508 passed when enabled; the selfhost runner now
  has 19 files (16 guest + 3 host-only, including `19_stack_tco.lua`) and
  ~469s full runtime; gate timeouts are 300/900s.
- Full cross/QEMU runs and `zig cc` remain environment-dependent; local checks
  can only validate static preprocessing/DynASM/buildvm generation without the
  corresponding toolchains. Stage B deleted obsolete x86/arm/ppc/mips/mips64
  backends, so only x64 and arm64 can be built or statically generated. Historical/frozen ARM64
  QEMU user-mode runtime validation is recorded on `v3/qemu-arm64-runtime`
  (`ARM64_QEMU_VALIDATION.md`) including full `test/v3` and M0–M4/preload;
  physical ARM64 hardware, ARM64 ASan/UBSan, ARM64 Crypto backend and RV64
  runtime remain unvalidated/unimplemented.
- Seed M0a/M0b/M0c are vertical slices, not official-bytecode guest VMs or
  bootstrap fixed points; build-time generator/verifier/oracle still requires
  host LuaJIT. Current default remains M0b compiled-in generated data
  (`generated_guest.c`/`generated_guest_meta.c`); M0c adds an opt-in validated
  external `VmProgram` loader (`--program FILE`, deterministic `LJ3VM` program
  files, same narrow IR subset/x86-64/STW GC limits), not official bytecode
  VM/bootstrap or `dasc` removal. M0a is archived under `v3/seed/m0a_legacy/`.
  Default seed generated/build outputs are covered by `v3/seed/.gitignore`
  (`seed_check.sh` builds under `$WORK` by default, preserving explicit env
  overrides); `make -C v3/seed clean` removes leftovers. Verifier scripts still
  expect a clean snapshot with no prebuilt
  `v3/seed/generated_*.c`/`v3/seed/lj3_seed` artifacts.
- `x64-v3`/`arm64-crypto`/`rv64-rva23` baseline backends are not implemented
  (`v3/platform_baseline.tsv` marks all `implemented=0`); Stage C probes are
  read-only prerequisite reports and never claim runtime/JIT/backend support.
  Stage B deleted the obsolete x86/arm/ppc/mips/mips64 backends and their
  host buildvm branches; this experimental v3 policy is not #1092 consensus.
  Stage B's own validation was x64 runtime + static ARM64; a later historical/frozen follow-up
  `v3/qemu-arm64-runtime` validated the retained provisional ARM64 backend under
  QEMU user-mode (`ARM64_QEMU_VALIDATION.md`), without implementing
  `arm64-crypto` or validating RV64. `PLATFORM_B_PROOF.md` etc. retain their
  historical scope.
- The native x64 build matrix covers GC64 variants (`default`/`noffi`/`gc64`)
  only; `LUAJIT_DISABLE_GC64` selected legacy non-GC64 x64 (`vm_x86.dasc`),
  which was deleted in Stage B and is rejected by `src/Makefile`/`src/lj_arch.h`;
  `LUAJIT_ALLOW_OBSOLETE_TARGET=1` no longer restores it, and it remains outside
  the supported matrix.
- ASan/UBSan: LeakSanitizer is disabled for one-shot buildvm and off by default
  at runtime (`ASAN_DETECT_LEAKS=1` enables it); UBSan recover-mode diagnostics
  from existing core LuaJIT are counted/tolerated unless
  `V3_ASAN_STRICT_UB=1`; `global_plus_cli.lua`/`global_plus_linter.lua` are
  excluded because their exact child-stdio assertions would be contaminated;
  JIT-generated machine code is not instrumented by ASan.
- lua5.1 `all.lua` has an existing baseline `gc.lua` failure in this
  environment; `V3_CHECK_51=1` reports it honestly.
- `Makefile.dep` remains manually maintained (the missing direct includes
  were patched explicitly; `make depend` is not run by these scripts).
