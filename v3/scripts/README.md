# LuaJIT v3 verification scripts

Portable local/Docker/CI entrypoints for the `v3/*` branches. They use the
repository plus an optional external arena; no script requires a particular
container path, and correctness/benchmark runs are strictly serial with
`timeout` guards. Platform target is Linux with Bash, GNU make, a C compiler,
coreutils `timeout`, and GNU `date`/`sed` as used by the existing scripts.

Files:

- `gate.sh` — integration gate (smoke/version, arena luajit3, six benches,
  v3 JIT tests, selfhost, optional lua5.1/luajit2, `test/v3` dual mode with
  deterministic output equality, perf, docs check).
- `ci.sh` — one-shot serial CI entrypoint: build + `gate.sh`; `--quick` or
  `V3_QUICK=1` skips internal/external benches, selfhost and clean by default.
- `crossbuild.sh` — Stage B default `x64 arm64` native/cross builds and
  static DynASM/buildvm VM generation validation; explicit obsolete targets are
  `EXPECTED-REMOVED`, `rv64` is `EXPECTED-UNIMPLEMENTED`, and
  `LUAJIT_ALLOW_OBSOLETE_TARGET=1` has no effect (obsolete backend files were
  removed in Stage B).
- `platform_policy.sh` / `test_platform_policy.sh` — read-only manifest query
  and capability-probe helper (`list`, `describe`, `is-baseline`, `is-obsolete`,
  `capabilities`, `capability`, `expect-unimplemented`, `probe`) with fail-closed
  manifest schema validation, plus 72-check Stage B deletion/override-rejection/
  capability-probe/crossbuild-accounting/manifest-negative tests (Stage C
  historical 70 checks; initial Stage C candidate 55 checks).
- `../docs/PLATFORM_BASELINE.md` — Stage B backend removal and policy, Stage C
  capability placeholders/probes, manifest and honest limits.
- `matrix.sh` — native x64 build-variant matrix (`default`, `noffi`, `gc64`)
  with focused v3/arena smoke in separate cleaned copies.
- `asan.sh` — independent `BUILDMODE=static` ASan+UBSan build and expanded key
  tests (pattern/gc/ffi/global+/instr/serializer/ctfe/xi/syntax/v3 jit tests),
  plus selfhost.
- `doc_check.sh` — checks required V3 docs (including XI M0/M1/M2/preload and seed M0/M0B/M0C/proofs) and known stale documentation
  claims; wired into `gate.sh` via `V3_CHECK_DOCS=1` and passing (0 failures).
- `xi_metadata_check.sh` / `test_xi_metadata_check.sh` — bash/awk fail-closed
  static checks for the CP3 B1 metadata contract TSV
  (`../metadata/x64_contract.tsv`: schema, enum 1:1, rule references,
  dispositions, exceptions, verifier literals) and its negative self-test;
  invoked by `doc_check.sh` and documented in `../docs/X64_METADATA_CONTRACT.md`.
- `x64_perf.sh` — reproducible x64 benchmark/fallback/deopt harness for the
  current tree default JIT/`-joff`/XI paths (`xi.compile`, `xi.jit.compile`)
  and optional `LUAJIT_REF` official 2.1 baseline; `QUICK=1` smoke versus a
  quiet-host repeat/timing mode with a fixed TSV metrics schema. Workloads are
  self-contained under `../bench/`; see `../docs/X64_BENCH_BASELINE.md`.
- `seed_build.sh` / `seed_check.sh` — standalone selfhost seed M0b/M0c build
  (generic VM engine + build-time host LuaJIT `ssa2c.lua` data/program
  generator + system C compiler; standalone binary links libc only) and
  implementation/GC/ASan checks. `seed_build.sh` supports optional
  `SEED_PROG=<path>` to emit a canonical `LJ3VM` external program file;
  `seed_check.sh` covers the unchanged default compiled-in M0b route, M0c
  `--program` loaded vectors/custom guests/dump/stats/stress/repeat,
  malformed/corrupt/out-of-range rejection, loaded strace/clean-env audit and
  ASan/UBSan/LSan loader checks.
- `../seed/test_m0c_loader.sh` + `../seed/vmprog_test_tool.lua` — standalone
  M0c external `VmProgram` loader test entrypoint and build-time mutation
  helper (host LuaJIT generator/oracle only); tests deterministic program
  bytes, default/alternate/custom loaded execution vs compiled-in/stock,
  malformed/truncated/corrupt/unknown/out-of-range rejection, isolated
  clean-env runs and optional ASan/UBSan/LSan.
- `../seed/verify_m0b/verify_m0b.sh` — independent H-T1–H-T8 M0b verifier
  (366 checks: reproducible/standalone ELF, linkage/symbol audit, genericity
  with 9 custom guests, differential oracle, call frames/multi-return/GC
  stress, ASan/UBSan, negatives). Historical M0a verifier `../seed/verify/
  verify_seed.sh` (144 checks) targets the base `e6e9477` archived snapshot only.
- `../docs/CI_GATE.md` — detailed gate/CI behavior, matrix and limitations.
- `../../.github/workflows/v3.yml` — GitHub Actions template.

## Quick start

Prerequisites: `bash`, GNU `make`, a C compiler (`gcc` or `clang`), and
coreutils `timeout`. Benchmarks/suites additionally need the optional arena
(see below).

Current code tree for this README is `v3-integ` at
`f18b0b604d1930033c60c212a06daf1becb198dd` (tree
`ceacce28b58619f1d79d009d467165510738c043`), after lead accepted W3 M12-S2
PASS (`v3/x64-m12s2-verify` `243e98a7`, proof `v3/docs/XI_SSA_M12S2_PROOF.md`
`STATUS=PASS` SHA `651c559a...`, manifest 810 entries SHA `e610ac1e...`) +
tracker exact-SHA `GATE_VERDICT=PASS` (freeze `d31b336f`), and `--no-ff` merged
candidate `d5020fb9823fd21492bcc95c5b9535da729ea8e8` (tree
`0e5e4932e94a6cd879a792225a2141a4b1b7f43b`, relver `1798603470`, base
`488d3d75`) plus the verifier branch (candidate merge `cb2059fa` +
verifier merge `f18b0b60`), preserving candidate/verifier blobs; historical M12-S1
`68c54a6c`/W3 `986bb9c3`/tracker `7c330efd` merge `7d31b706`/tree `afca580b`,
historical M11-S2 `2ac65243`/W3 `ce4f826e`/tracker `450651f5` merge
`ded145a1`/tree `893647c6` and M11-S1 `bde798f1`/tree `35564f52` (candidate
`dcf692a2`, W3 `a5e1d005`) retained; docs closeout on top; org refs in
`coord/lsremote_org.txt` (no push-state/count claim). Historical post-M9
correctness fix merge head is `dc189f47...` (tree `d5c1ba4a`, W2 `75deb7cc` +
W3 PASS `25aad098`; 4 core files + new test/doc). Historical Post-M9 correctness fix:
CORE-01 shared `lj_record_emit_checkhook_guard` under
`LUAJIT_ENABLE_CHECKHOOK` after snapshot #0 before PHIs/body (default build
compiled out/unchanged), CORE-03 NaN GT/GE unordered via `lj_ir_numcmp`,
CORE-08 only redundant `lj_xi_jit.c:1125-1126` condition, BLD-02 manual
`Makefile.dep` deps; 4 core files + new `test/v3/xi_ssa_postm9_fix.lua` + new
`v3/docs/XI_SSA_POSTM9_FIX.md`; verifier namespace `v3/verify_postm9_fix/*` and
verifier diff `test/v3/xi_ssa_postm9_fix_diff.lua`; M9 historical
proof/manifest/verifier bytes immutable. W3 proof
`v3/docs/XI_SSA_POSTM9_FIX_PROOF.md` `STATUS=PASS` SHA-256
`fade0e97940feacabf46b2e8123b4c33d9783b8495736e374ec648137380cd4a`; manifest
26/26 SHA `2678eeaf8302c18eb1950c5258cd1a80120bf41a78826cba446843e2fa4ad70b`
checks 62/0; gate_values SHA `bb09e900...`; diff SHA `a4a1ed30...` checks 168
digest `d2959585` stdout SHA `3bc4e465...`; source/docs audit 173/0; C2
snapshot 39 OK + manifest test 5/0; remote default clean build
`LuaJIT 2.1.1798471361` binary SHA
`09fc3c7326db59ec648b68df7e9513809ac74a74abb916f9ad409f3e36a0e84e` (0 warnings/
errors/rolling; matches lead integration), checkhook build SHA
`1a4305a0d89b17adb2e879ed7d91b64376465a70de5e523754aa1f88715588`; M0–M9/new
tests and diffs default/`-joff` PASS; M9 historical audits trace 271/0, IR
249/0, pre-S2 261/0 & 67/0, M8/M7/M6/M5 153/138, 208/470, 1739/429, 904/163;
checkhook gate 18/0, IR audit 35/0 (two hookmask guard chains rows 1-3/19-21
before first effect; ordinary/XI nins 35/38), probe 10/0 parity `4004/12005`,
store no-replay `210/21` table_c=20 hits 84/166; strict UBSan XI 54 ub0/
all-probe 133 ub0, recover non-XI tolerated 1161/2428
`RECOVER_XI_SOURCE_UB_LOCATIONS=0`; optional ASan/repeat/stress/full `run.sh`
deferred. Lead remote integration (existing Docker, workspace
`luajit3_x64_postm9_fix_integ`, logs `coord/x64/postm9_fix_integ_logs/001..007`):
doc_check rc0, manifest 62/0, source 173/0, m9_history 38 local/36 remote, C2
39 OK+5/0, quick gate `ALL GATE CHECKS PASSED` (2 internal benchmarks skipped),
remote_probe checksums table_alloc `1501500` (default/`-joff`), call_helper
`46686`, fallback `500500`, table_store `49906`, checkhook 18/0+probe 10/0,
cleanup remote/local PASS. **M10** general #2 call-frame/whole-call
fallback-deopt pre-S2 probe FAILED on base `4b43a13d`
(`coord/x64/m10_pre_s2_probe.md`, baseline binary `646f4ccd...`; no general
call frame, whole-call restart, traceback extra wrapper frame, hooks parity
fail, no positive GC/frame evidence); lead `DEFER_RTE02_IMPLEMENTATION` (no
S1/S2 under `lj_xi*`-only boundary, no narrow-template substitute, M8/M9
frozen; future #2 needs new explicit core-boundary or separately reviewed
Option A virtual-frame design + stronger probe; next CP3 verifier
consolidation/B1 metadata/C4 preregistration, template unfilled). Historical
M9 code/merge head `a2b7c0db` tree `911e5f9e`, proof
`XI_SSA_M9_PROOF.md` SHA `046c8d56...5f7962` `STATUS=PASS`, W2 candidate
`bddb91d5`/W3 PASS `d1ffb97d`/merge candidate `82036f62`, and M8/G4 historical
head `74d3e9a4` remain historical baselines. It includes the
Preload fix/harness, selfhost seed M0c, platform baseline Stage A+C merges
(with Stage C schema/capability fix `v3/platform-baseline-probe-fix`), Stage B
obsolete backend removal (`v3/platform-baseline-remove`, merged; x64 GC64 +
provisional arm64 only; experimental, not #1092 consensus), the XI-SSA M3
merge (integration fixes + independent verification PASS: 909-check differential
+ 674-check trace audit), the XI-SSA M4 read-only table-load loop JIT + verifier
merges (`v3/core-xi-m4` `7b0264f5`, `v3/core-xi-m4-verify` `9ccbe1e3`, merge
`e536eae3`: 2046-check differential, updated M3 diff 918 checks, 1343-check
trace audit, 69-check source/docs audit, `XI_SSA_M4_PROOF.md`), the XI-SSA
M5/M6/M7/M8/M9 verified slices (M5 `0768bdbf`/`a66eb404`, M6 `8d9f006a`/`8c7693c0`,
M7 `defa2d93`/`86a39224`, M7 merge `aaff9a1c`; M8 `b9129a08`/`5414d086`, M8 merge
`17008d55`; M9 W2 `bddb91d5` + W3 PASS `d1ffb97d`, merge `a2b7c0db`;
proofs `XI_SSA_M7_PROOF.md`/`XI_SSA_M8_PROOF.md`/`XI_SSA_M9_PROOF.md`), and audit
fixes `ce48013e`:
`test/v3/` at the current M13-S1 merged integration tree (`v3-integ` `8f024f46`
tree `9440042d`; candidate `dd33297a` tree `c83ca846`, W3 exact-SHA PASS `032fd7e1`, tracker independent `GATE_VERDICT=PASS`, base `c21ffb26`; historical M12-S2 merge `f18b0b60`, candidate `d5020fb9` tree `0e5e4932`, W3 `243e98a7`; historical M12-S1 merge `7d31b706`, candidate `68c54a6c` tree `4d1c7258`, W3 `986bb9c3`; historical M11-S2 merge `ded145a1`, candidate `2ac65243` tree `0d84510d`, W3 `ce4f826e`; historical M11-S1 merge `bde798f1`, candidate `dcf692a2` tree `e00cf014`, W3 `a5e1d005`; historical CP5 #2 M10 S1 + rtguard `b64647e5`/`cbff66ee`; historical M9 `a2b7c0db`) are **81 scripts** (79 correctness/wrapper scripts + 2
internal benchmarks, including `xi_ssa_m0`/`xi_ssa_m1`/`xi_ssa_m2`/`xi_ssa_preload`/`xi_ssa_diff`/
`xi_ssa_m1_diff`/`xi_ssa_m2_diff`/`xi_ssa_preload_diff`/`xi_ssa_m3`/`xi_ssa_m3_diff`/`xi_ssa_m4`/`xi_ssa_m4_diff`/`xi_ssa_m5`/`xi_ssa_m5_diff`/`xi_ssa_m6`/`xi_ssa_m6_diff`/`xi_ssa_m7`/`xi_ssa_m7_diff`/`xi_ssa_m8`/`xi_ssa_m8_diff`/`xi_ssa_m9`/`xi_ssa_m9_diff`/`xi_ssa_postm9_fix` (verified)/`xi_ssa_postm9_fix_diff` (verifier-owned independent harness)/`xi_ssa_m10` (M10 candidate)/`xi_ssa_m11`/`xi_ssa_m11_diff` (M11-S1)/`xi_ssa_m11s2`/`xi_ssa_m11s2_diff` (M11-S2)/`xi_ssa_m12s1`/`xi_ssa_m12s1_diff` (M12-S1)/`xi_ssa_m12s2`/`xi_ssa_m12s2_diff` (M12-S2)/`xi_ssa_m13s1`/`xi_ssa_m13s1_diff` (M13-S1)); verified merged counts 81 scripts / xi 35 / quick 79 / default 162 / ASan 82x2=164; historical M12-S2 79 scripts / xi 33 / quick 77 / default 158 / ASan 80x2=160; historical M12-S1 77 scripts / xi 31 / quick 75 / default 154 / ASan 78x2=156; historical M11-S2 75 scripts / xi 29 / quick 73 / default 150 / ASan 76x2=152; historical M11-S1 73 scripts / xi 27 / quick 71 / default 146 / ASan 74x2=148; historical M10/rtguard 71 scripts / xi 25 / quick 69 / default 142 / ASan 72x2=144; historical post-M9 fix 70/24/68/140/ASan 71x2=142; historical M9 merged integration tree 68/22/66/136/ASan 69x2=138, historical W2 M9 candidate-alone 67/21/65/134/68x2=136, historical M8 combined tree was 66/20/64/132/67x2=134, historical candidate-only 65/19/63/130/66x2=132; historical verified M7 tree was 64/18/62/128/65x2=130 and M6 tree was 62
`v3/tests/jit_*.lua` has 9 JIT tests, and
`v3/selfhost/tests/` has 19 files (16 guest + 3 host-only, including
`19_stack_tco.lua`; full suite ~469s). Default gate runs all 81 scripts in both modes (162 invocations; historical M12-S2 79 / 158, historical M12-S1 77 / 154, historical M11-S2 75 / 150, historical M11-S1 73 / 146, historical M10/rtguard 71 / 142, historical post-M9 fix tree 70 / 140, historical M9 tree 68 / 136) plus
9 JIT tests in both modes; quick mode skips the two benchmarks (79 x 2 = 158), historical M12-S2 (77 x 2 = 154), historical M12-S1 (75 x 2 = 150), historical M11-S2 (73 x 2 = 146), historical M11-S1 (71 x 2 = 142), historical M10/rtguard (69 x 2 = 138), historical post-M9 fix tree (68 x 2 = 136), historical M9 tree (66 x 2 = 132), and
selfhost by default; ASan selector is 82 files x2 = 164 (historical M12-S2 80 files x2 = 160; historical M12-S1 78 files x2 = 156; historical M11-S2 76 files x2 = 152; historical M11-S1 74 files x2 = 148; historical M10/rtguard 72 files x2 = 144; historical post-M9 fix tree 71 files x2 = 142; historical M9 tree 69 files x2 = 138).
`xi_ssa_m3_diff.lua`, `xi_ssa_m4_diff.lua`, `xi_ssa_m5_diff.lua`, `xi_ssa_m6_diff.lua`,
`xi_ssa_m7_diff.lua`, `xi_ssa_m8_diff.lua` and `xi_ssa_m9_diff.lua` are verifier-owned historical/active harnesses;
`xi_ssa_m9.lua` is the frozen W2 M9 candidate (W3 PASS `d1ffb97d` tree `911e5f9e`, lead merge `a2b7c0db`, candidate blobs preserved; candidate-only historical count 67/21/65/134/68x2=136); `xi_ssa_m8.lua` (verified candidate `b9129a08`, merge `17008d55`) and synchronized M3/M4/M5/M6/M7 implementation tests are W2-owned; unused non-claims remain no general #2/#4-general/#5/default-promotion/C4/C5/speedup/unified IR/full-3.0/ARM64/RV64/hook-aware/selfhost-ASan/strict-zero-UB.
The independent verifier branch owns the diffs and adds independent proof/audit
on verification.
Arena `luajit3_test` is 11 tests and `luajit2_test` is
reported as 508 passed when enabled.

Concurrency/lock/timeout expectations: all scripts execute tests/benchmarks
serially and do not take a lock themselves. On a shared builder/host, wrap
invocations in an external lock (e.g. `flock /path/to/run.lock ...`) and an
outer timeout; only `make` uses `-j$V3_JOBS`. Built-in per-process/wall
timeouts are configurable (`V3_BUILD_TIMEOUT`, `V3_SELFHOST_TIMEOUT`,
`V3_SELFHOST_WRAP_TIMEOUT`, `V3_ASAN_TIME*`, `V3_CROSS_*_TIME`,
`V3_MATRIX_*_TIME`).

Build/reproducibility notes: isolated copies used by `asan.sh`,
`crossbuild.sh` and `matrix.sh` materialize a numeric `.relver` (from
`SOURCE_DATE_EPOCH`, `git show -s --format=%ct`, or an already-numeric
`.relver`) and reject `ROLLING`/unexpanded `$Format` warnings. `Makefile.dep`
is still manually maintained: the missing ff/gc/ir/trace direct includes were
patched by hand and `make depend` is not run by these scripts.

```sh
# Full build + gate (missing external arena/benches are reported as SKIP)
./v3/scripts/ci.sh

# Quick smoke (incremental build, deterministic test/v3 + v3 JIT tests;
# internal/external benches, selfhost and clean skipped by default)
./v3/scripts/ci.sh --quick
# or: V3_QUICK=1 ./v3/scripts/ci.sh

# Reuse an already built binary without invoking make
V3_BUILD=0 ./v3/scripts/gate.sh ./src/luajit

# Gate with external suites/benches
LUAJIT_ARENA=/path/to/luajit-arena ./v3/scripts/gate.sh ./src/luajit
# or explicit directories:
V3_BENCH_DIR=/path/bench V3_TESTS_DIR=/path/bench/tests \
  ./v3/scripts/gate.sh ./src/luajit

# ASan/UBSan build + expanded key tests + selfhost (leak check off by default)
./v3/scripts/asan.sh
ASAN_DETECT_LEAKS=1 ./v3/scripts/asan.sh  # enable LeakSanitizer explicitly

# Build-variant matrix (default/no-FFI/GC64)
./v3/scripts/matrix.sh
V3_MATRIX_VARIANTS="default noffi" ./v3/scripts/matrix.sh

# Cross-architecture validation (local equivalent of CI matrix)
V3_CROSS_TARGETS=x64 ./v3/scripts/crossbuild.sh
V3_CROSS_TARGETS=arm64 ./v3/scripts/crossbuild.sh
./v3/scripts/crossbuild.sh    # Stage B default x64 arm64; obsolete EXPECTED-REMOVED; missing toolchains SKIP static checks
./v3/scripts/test_platform_policy.sh  # Stage B deletion/override-rejected + manifest/helper/capability/crossbuild tests
./v3/scripts/platform_policy.sh capabilities  # capability records (all implemented=0)
./v3/scripts/platform_policy.sh probe x64     # read-only x64-v3 prerequisite facts
./v3/scripts/platform_policy.sh probe arm64-crypto  # ARM64+Crypto placeholder facts
./v3/scripts/platform_policy.sh probe rv64    # RV64 RVA23 missing-prereq/unimplemented facts
./v3/scripts/platform_policy.sh expect-unimplemented rv64  # explicit negative check

# Documentation consistency check
SEED_CHECK_ASAN=1 ./v3/scripts/seed_check.sh  # standalone seed M0b/M0c checks
./v3/seed/test_m0c_loader.sh                  # M0c external program loader tests
./v3/seed/verify_m0b/verify_m0b.sh            # independent H-T1..H-T8 verifier
# historical M0a (base e6e9477 snapshot only): ./v3/seed/verify/verify_seed.sh
./v3/scripts/doc_check.sh
```

Shell syntax self-check:

```sh
for f in v3/scripts/gate.sh v3/scripts/ci.sh v3/scripts/asan.sh \
         v3/scripts/crossbuild.sh v3/scripts/matrix.sh v3/scripts/doc_check.sh \
         v3/scripts/platform_policy.sh v3/scripts/test_platform_policy.sh; do
  bash -n "$f"
done
sh -n v3/selfhost/run_tests.sh
sh -n test/v3/run.sh
```

## Docker usage

If the host has no compiler, run the same scripts inside a Linux builder
container with the checkout mounted. Use any container wrapper available to
you; there is no required workspace path. For example with plain Docker:

```sh
docker run --rm -v "$PWD:/work" -w /work owbuild-builder:bookworm -- \
  bash -c 'make clean && make -j2 && ./v3/scripts/gate.sh ./src/luajit'
```

Inside containers `/tmp` is normally ephemeral; scripts create and clean their
own temporary copies within one invocation (override with `TMPDIR` if needed).
Useful builder packages: `gcc`, `make`, `clang`, cross compilers
(`gcc-aarch64-linux-gnu`, etc.) and `qemu-user-static`. The Stage B tree
requires a 64-bit host; obsolete 32-bit host/target paths were removed.

## Environment variables

### Arena / external suites

Resolution order:

1. `V3_BENCH_DIR` for benchmarks and `V3_TESTS_DIR` for suite subdirectories
   (explicit directories win over arena inference).
2. `LUAJIT_ARENA` root; benches are `$LUAJIT_ARENA/bench`, suites are
   `$LUAJIT_ARENA/bench/tests`.
3. Auto-probe: `$ROOT/../luajit-arena`, `$ROOT/../../luajit-arena`,
   `$ROOT/../../../luajit-arena`, `$HOME/luajit-arena`.

`V3_TESTS_DIR` must contain `luajit3_test/`, `luajit2_test/`, and/or
`lua5.1_test/` (not an individual suite directory). If an explicit path is set
but not a directory, the gate prints `NOTE` and disables that source. Missing
suites/benches are `SKIP` by default; set `V3_STRICT_EXTERNAL=1` to make them
fail.

### `gate.sh`

| Variable | Default | Meaning |
|---|---|---|
| `V3_CHECK_LJ3` | `1` | arena `luajit3_test/test.lua` (`11 passed, 0 failed`) |
| `V3_CHECK_BENCH` | `1` | six standard benches, default and `-joff`, exact stdout |
| `V3_CHECK_SELFHOST` | `1` | `v3/selfhost/run_tests.sh` |
| `V3_CHECK_51` | `0` | lua5.1 suite (`final OK !!!`; known baseline failure in this env) |
| `V3_CHECK_LJ2` | `0` | luajit2 suite (rc=0) |
| `V3_CHECK_PERF` | `0` | print one serial rough ms timing per bench/mode |
| `V3_CHECK_INTERNAL_BENCH` | `1` | run repo `pattern_bench.lua` + `global_plus_microbench.lua`; `0` skips them with reported `SKIP` lines |
| `V3_CHECK_DOCS` | `1` | run `v3/scripts/doc_check.sh` (set `0` for focused local runs) |
| `V3_STRICT_EXTERNAL` | `0` | missing external suites/benches become failures |
| `V3_SELFHOST_TIMEOUT` | `300` | per-process timeout passed to selfhost runner |
| `V3_SELFHOST_WRAP_TIMEOUT` | `900` | outer wall timeout around selfhost runner |

Bench expected outputs: spectral-norm `0.361967397`, n-body
`-0.169075164 -0.169092782`, mandelbrot `571628`, fannkuch-redux
`38 73196`, binary-trees `32767 163830`, nsieve `98610`. The binary path is
the first positional argument (default `$ROOT/src/luajit`). On missing/not
executable binary the gate exits 2; test failures exit 1.

`test/v3/*.lua` runs in default and `-joff` modes; deterministic tests require
identical output across modes. Timing-based `pattern_redos.lua` and the two
internal benchmarks are excluded from stdio equality (benchmarks are also
skipped when `V3_CHECK_INTERNAL_BENCH=0`; the 81-script breakdown (M13-S1 merged; historical M12-S2 79-script; historical M12-S1 77-script; historical M11-S2 75-script; historical M11-S1 73-script; historical M10/rtguard 71-script; historical post-M9 fix tree 70-script, historical M9 tree 68-script) is:
syntax/dump 7, pattern 6, gc 8, global+ 9, instr 4, ffi 7, serializer 3,
ctfe 2, xi 35, including verified `xi_ssa_m13s1`, `xi_ssa_m13s1_diff`, verified `xi_ssa_m12s2`, `xi_ssa_m12s2_diff`, verified `xi_ssa_m12s1`, `xi_ssa_m12s1_diff`, verified `xi_ssa_m11s2`, `xi_ssa_m11s2_diff`, `xi_ssa_m11`, `xi_ssa_m11_diff`, `xi_ssa_m10`, `xi_ssa_postm9_fix` and verifier `xi_ssa_postm9_fix_diff`; historical M12-S2 xi 33, historical M12-S1 xi 31, historical M11-S2 xi 29, historical M11-S1 xi 27, historical M10/rtguard xi 25, historical post-M9 fix tree xi 24, historical M9 tree xi 22). `v3/tests/jit_*.lua` (9 files) run default and `-joff` and
compare output byte-for-byte, except the explicit mode-specific allowlist
`jit_syntax_record.lua` and `jit_telemetry.lua` (per-mode stats/output), which
are checked for rc only. `jit_hotpaths.lua` uses deterministic workload bodies
and real expected-value assertions, not rc-only smoke checking. Perf/bench
invocations and the luajit2 suite use cleared `LUA_PATH=`/`LUA_INIT=`; the
lua5.1 suite intentionally sets its own controlled `LUA_PATH`/`LUA_INIT`.
Wrappers/children launched by `global_plus_*`, `fix_global_plus.lua`, and
`instr_assertdump.lua` propagate `V3_JIT_MODE`/`-joff`, use
`V3_LUAJIT_BIN`/`arg[-1]` rather than matching the executable name, and assert
the child's `jit.status()` matches. Selfhost has 19 test files (16 guest +
3 host-only; full suite ~469s, gate defaults 300/900s).

### `ci.sh`

| Variable | Default | Meaning |
|---|---|---|
| `V3_BUILD` | `1` | `0` skips make and reuses `V3_BIN` |
| `V3_CLEAN` | `1` full, `0` quick | `1` runs `make clean` before build |
| `V3_JOBS` | `2` | make parallelism (tests remain serial) |
| `V3_QUICK` | `0` | quick defaults: no clean, selfhost/benches/perf/internal bench off; explicit `V3_CHECK_*` overrides respected. `--quick` sets the same |
| `V3_BIN` | `$ROOT/src/luajit` | binary passed to gate |
| `V3_BUILD_TIMEOUT` | `600` | clean/build timeout seconds |

`ci.sh` does not override `LUAJIT_ARENA`, `V3_BENCH_DIR`, `V3_TESTS_DIR`,
`V3_CHECK_LJ3/LJ2/51/PERF/DOCS` or `V3_STRICT_EXTERNAL`; they are inherited
by `gate.sh`.

### `crossbuild.sh`

Targets: `x64 arm64 rv64 arm x86 ppc mips mips64` (positional args or
`V3_CROSS_TARGETS`; default **`x64 arm64`**). Stage B policy: only x64 and
arm64 are buildable; `rv64` is `EXPECTED-UNIMPLEMENTED` (policy-only, no
build); explicit obsolete targets (`arm x86 ppc mips mips64`) are
`EXPECTED-REMOVED` with a separate summary count and no build/dasc invocation
because their backend files were deleted; `LUAJIT_ALLOW_OBSOLETE_TARGET=1` is
ignored and cannot restore overrides. `V3_CROSS_MODE=auto` (default) does a
full native build for the host target, a full cross build + qemu smoke when a
cross toolchain is detected, and otherwise explicitly `SKIP`s the full build and
runs static VM generation validation. `V3_CROSS_MODE=static` runs only static
validation. A 64-bit host compiler/toolchain is required. With an ARM64 cross
toolchain and `qemu-aarch64-static` installed (remote Docker QEMU validation
container), `crossbuild.sh` reports `pass=4 skip=0 fail=0` and runs the ARM64
full build + QEMU smoke; without them it keeps `pass=4 skip=1 fail=0` (static
ARM64 generation only). See `docs/ARM64_QEMU_VALIDATION.md` for the recorded
remote validation, `timeout`/cleanup protocol and limits.

| Variable | Meaning |
|---|---|
| `V3_CROSS_TARGETS` | whitespace-separated target list |
| `V3_CROSS_MODE` | `auto` (default) or `static` |
| `V3_CROSS_PREFIX_<ARCH>` | explicit cross prefix, e.g. `V3_CROSS_PREFIX_ARM64=aarch64-linux-gnu-` |
| `CROSS` | explicit prefix honored when exactly one target is selected |
| `V3_CROSS_HOST_CC` | host C compiler for host tools/native build (must be 64-bit) |
| `V3_JOBS` | make jobs |
| `V3_CROSS_BUILD_TIME` | timeout seconds for one make invocation (default 600) |
| `V3_CROSS_SMOKE_TIME` | timeout seconds for target `-v`/smoke (default 30) |
| `V3_CROSS_KEEP_BUILD` | `1` keeps copied build trees/temp logs |
| `V3_CROSS_LOG_DIR` | copy per-target build logs here |

Behavior and build facts:

- Current integrated-tree validation (remote x64 Docker, `v3-integ`
  `ce48013e`): default `x64 arm64` gives `pass=4 skip=1 fail=0
  expected_removed=0 expected_unimplemented=0` (x64 native full+smoke; arm64
  full cross SKIP with no cross toolchain, static dasc/buildvm PASS); explicit
  obsolete/rv64 targets are accounted as `EXPECTED-REMOVED`/
  `EXPECTED-UNIMPLEMENTED` with no build. Independent Stage B integrated
  harness on `06c69c17` passed 167/0 (commit `9424ecf2`, `PLATFORM_B_PROOF.md`
  §8). Historical enhancement-tooling
  all-target `pass=14 skip=5 fail=0` predates the policy cutover. Actual
  results still depend on available toolchains/QEMU.
- `TARGET_LJARCH` is derived from `TARGET_TESTARCH` (preprocessing `lj_arch.h`
  with `TARGET_CC`); passing `TARGET_LJARCH=...` alone is not complete.
- `CROSS=<prefix>` prefixes target tools (`$(CROSS)gcc`, `ar`, `strip`).
  `HOST_CC` builds host `minilua`/`buildvm` and must be a 64-bit host compiler;
  32-bit host targeting and obsolete 32-bit targets are not supported in
  Stage B.
- Every isolated copy gets a numeric `.relver` materialized from
  `SOURCE_DATE_EPOCH`, `git show -s --format=%ct`, or an already-numeric
  `.relver`; build logs and smoke `-v` are required to contain `2.1.<epoch>`
  and must not contain `ROLLING`/`$Format` warnings.
- Static validation uses clang `-target <triplet>` when validated, otherwise a
  best-effort host gcc forced-target fallback (`-DLUAJIT_TARGET=LUAJIT_ARCH_arm64`
  etc. for the retained x64/arm64 targets) and verifies `LJ_ARCH_NAME`,
  `LJ_ARCH_BITS`, `LJ_ARCH_ENDIAN`, `LJ_GC64`, and `LJ_HASFFI` rather than just
  `LJ_ARCH_NAME`. If no validated preprocessor is available the target `SKIP`s
  honestly.
- Static validation checks both `vm_<arch>.dasc -> host/buildvm_arch.h`
  (DynASM) and `buildvm -> lj_vm.S` + generated headers; a real dasc/buildvm
  error is `FAIL`, never faked as pass. Missing qemu only `SKIP`s the smoke.
- `zig cc` is probed when present (`-target ...-linux-musl`,
  `BUILDMODE=static`, `TARGET_LDFLAGS=-static`); it is untested where zig is
  absent. QEMU user mode runs only `-v` + a tiny Lua smoke, not the full gate.

### `platform_policy.sh` / Stage C probes

`platform_policy.sh` reads `v3/platform_baseline.tsv` only (no builds or
mutations). It validates the manifest schema before every command and fails
closed (nonzero + diagnostic) on a missing/malformed header, empty/comment-only
manifest, wrong field count, invalid statuses, duplicate id/arch/capability id,
non-numeric implementation fields, `implemented!=0`/`capability_implemented!=0`
for `planned_unimplemented`, or inconsistent capability fields. `capabilities`
derives baseline/implemented/obsolete/capability-implemented lists from the
manifest. Besides the manifest `list`/`describe`/`is-baseline`/`is-obsolete`/
`capabilities` queries it provides:

- `capability x64_v3|arm64_crypto|rv64_rva23` (also target/arch aliases) —
  deterministic capability record output with `status=planned/unimplemented`,
  `implemented=0`, `runtime_support=no`, `jit_support=no`, `backend_support=no`.
- `probe x64|arm64-crypto|rv64` — read-only prerequisite report:
  - `x64` checks host x86-64 `/proc/cpuinfo` flags (`avx`, `avx2`, `bmi1`,
    `bmi2`, `f16c`, `fma`, `movbe`, `lzcnt`/`abm`) and compiler
    `-march=x86-64-v3` preprocessing macros, listing missing items explicitly;
    `prereq_status=present` still means capability `implemented=0`, not
    x64-v3 runtime/JIT support (existing x64 remains legacy GC64 bootstrap).
  - `arm64-crypto` checks aarch64 host/CPU Crypto features
    (`aes`, `sha1`, `sha2`, `pmull`) and cross-compiler
    `-march=armv8-a+crypto` macro availability, plus backend/DynASM file
    presence; it always reports `crypto_feature_detection=absent`,
    `crypto_codegen=absent`, `implemented=0`.
  - `rv64` reports absent target ID/backend/DynASM/emitter/JIT detection,
    optional compiler prerequisites and `selection_result=EXPECTED-UNIMPLEMENTED`.
- `expect-unimplemented rv64` (or `rv64-rva23`/`rv64_rva23`) — explicit
  negative check returning success only while `implemented=0`; it prints
  `EXPECTED-UNIMPLEMENTED ... implemented=0`. Unknown targets fail nonzero.
- All probes are read-only facts/non-claims: they never report `implemented=1`
  or `runtime_support=yes`/`jit_support=yes`, and never change `jit.arch`,
  `jit.version`, VM/JIT codegen or object-format selection. `src/Makefile`
  rejects explicit `TARGET_LJARCH=rv64` selection with an unimplemented
  diagnostic; there is no `LUAJIT_ARCH_RISCV64`/`vm_rv64.dasc`/`dasm_rv64.lua`.
- `test_platform_policy.sh` (72 checks) exercises Stage B rejection and
  `override_rejected` for all five obsolete targets plus legacy non-GC64 x64,
  audits deletion of obsolete backends and retention of shared x64/x86+ARM64
  files, detects `CC`/`gcc`/`clang`/`cc`, and runs isolated negative manifest
  tests (truncated, comment-only, tampered `implemented=1`/
  `capability_implemented=1`, duplicate rows) without mutating the real
  manifest.

### `matrix.sh`

| Variable | Default | Meaning |
|---|---|---|
| `V3_MATRIX_VARIANTS` | `default noffi gc64` | space-separated subset of variants |
| `V3_JOBS` | `2` | make jobs |
| `V3_MATRIX_BUILD_TIME` | `600` | per-build timeout seconds |
| `V3_MATRIX_TEST_TIME` | `120` | per-smoke-test timeout seconds |
| `V3_MATRIX_KEEP_BUILD` | `0` | `1` keeps copied build trees/logs |
| `LUAJIT_ARENA` / `V3_TESTS_DIR` | unset | optional arena luajit3 suite smoke |

Each variant uses its own cleaned copy (never touches the worktree build):
`default` (no extra `XCFLAGS`), `noffi` (`-DLUAJIT_DISABLE_FFI`), and `gc64`
(`-DLUAJIT_ENABLE_GC64`; asserts `build.gc64=1`). Every build checks numeric
version materialization and no `ROLLING`, runs a runtime
`jit.util.vmstats().build`/FFI smoke, runs focused `test/v3` tests in default
and `-joff` (including no-FFI-guarded idiv/compound/syntax tests), and runs
the arena luajit3 suite if present. Default target is native x64; other hosts
print a clear `SKIP`. The enhancement report recorded `matrix: pass=60
skip=3 fail=0` (arena smoke SKIP); this docs pass did not re-run it.

### `asan.sh`

| Variable | Default | Meaning |
|---|---|---|
| `V3_ASAN_BUILD_DIR` | temp dir | empty directory for the independent copy; kept by default when explicitly set |
| `V3_ASAN_KEEP_BUILD` | `0` (temp), `1` (explicit dir) | keep copied source/build/logs |
| `V3_ASAN_CC` | auto: `gcc`, else `clang` | compile/link driver |
| `V3_ASAN_TIME` | `120` | per-test timeout seconds |
| `V3_ASAN_SELFHOST_TIME` | `600` | per-process timeout inside selfhost runner |
| `V3_ASAN_SELFHOST_WRAP_TIME` | `1800` | wall timeout around selfhost runner |
| `V3_ASAN_SKIP_SELFHOST` | `0` | `1` skips selfhost under ASan |
| `V3_ASAN_STRICT_UB` | `0` | `1` fails on any recoverable UBSan diagnostic |
| `V3_ASAN_BUILD_TIME` | `600` | build timeout seconds |
| `ASAN_DETECT_LEAKS` | `0` | `1` enables runtime `detect_leaks=1` (LeakSanitizer) |
| `ASAN_OPTIONS` / `UBSAN_OPTIONS` | `detect_leaks=$ASAN_DETECT_LEAKS` / `print_stacktrace=0` | runtime overrides |

Build flags are `BUILDMODE=static XCFLAGS='-fsanitize=address,undefined
-fno-omit-frame-pointer' LDFLAGS='-fsanitize=address,undefined'`. `LDFLAGS`
carries the sanitizer runtime (XCFLAGS alone is not in `TARGET_ALDFLAGS`).
Host `minilua`/`buildvm` are sanitized too, with `ASAN_OPTIONS=detect_leaks=0`
during build because one-shot `buildvm` intentionally leaks allocations.

Isolated copies get a numeric `.relver` and are version-checked. Tests run
from the copied build root with cleaned `LUA_PATH`/`LUA_INIT`; coverage
includes pattern (`pattern_*.lua`/`fix_pattern_*.lua`, excluding
`pattern_bench.lua`; includes `pattern_memory.lua`), GC
(`gc_*.lua`/`fix_gc_*.lua`, including `gc_matrix.lua`), FFI
(`ffi_*.lua`/`fix_ffi_*.lua`), Global+ (`global_plus_*.lua` plus
`fix_global_plus.lua`; excludes `global_plus_microbench.lua` and the
child-stdio-asserting `global_plus_cli.lua`/`global_plus_linter.lua` whose
captures recover-mode UBSan stderr would contaminate), instrumentation
(`instr_*.lua`/`fix_instr_*.lua`), `serializer_*.lua`, `xi_ssa_*.lua`, explicit
syntax `test_audit_subset.lua`, `test_compound3.lua`, `test_idiv_bitmm.lua`,
`test_namedvararg.lua`, `test_syntax_edges.lua`, `ctfe_core.lua`,
`run_gc_tests.lua`, and `v3/tests/jit_*.lua`, then selfhost (including
host-only tests). On the M13-S1 W3+tracker-PASS/merged tree (merge `8f024f46` tree `9440042d`; candidate `dd33297a` tree `c83ca846`, W3 exact-SHA PASS `032fd7e1`, tracker PASS, base `c21ffb26`) the selector resolves to 82 files x 2 modes
(164 invocations / static selector count; historical M12-S2 tree `f18b0b60` resolved to 80 files x 2 modes = 160; historical M12-S1 tree `7d31b706` resolved to 78 files x 2 modes = 156; historical M11-S2 tree `ded145a1` resolved to 76 files x 2 modes = 152; historical M11-S1 tree `bde798f1` resolved to 74 files x 2 modes = 148; historical M10/rtguard tree `b64647e5`/`cbff66ee` resolved to 72 files x 2 modes = 144; historical post-M9 fix tree `dc189f47`/`d5c1ba4a` resolved to 71 files x 2 modes = 142; historical M9 merged integration tree `v3-integ` `a2b7c0db` tree `911e5f9e`, base `fc35335e` + frozen W2 `xi_ssa_m9.lua` + verifier `xi_ssa_m9_diff.lua`, W3 PASS `d1ffb97d` + lead merge/remote integration validation PASS remains 69 files x2=138; historical W2 M9 candidate-alone was 68 files x2=136; historical M8 combined tree was 67 files x2=134, candidate-only 66 files x2=132,
historical verified M7 tree was 65x2=130 and M6 tree was 63x2=126; seed M0b/M0c have
separate H-T1–H-T8 and M0c loader checks). `ctfe_memory.lua`,
`test_bitop_metamethods.lua`, `test_ffi128_ops.lua`, and `dump_compat.lua` are
covered by the normal gate only and are not selected by `asan.sh`; the thirty-three
`xi_ssa_*.lua` files (including `xi_ssa_preload_diff.lua`, M3, M4, M5, M6, M7, M8,
frozen `xi_ssa_m9.lua`, verified `xi_ssa_postm9_fix.lua`, candidate `xi_ssa_m10.lua`, `xi_ssa_m11.lua`/`xi_ssa_m11_diff.lua`, `xi_ssa_m11s2.lua`/`xi_ssa_m11s2_diff.lua`, `xi_ssa_m12s1.lua`/`xi_ssa_m12s1_diff.lua`, and verifier-owned `xi_ssa_m3_diff.lua`/`xi_ssa_m4_diff.lua`/`xi_ssa_m5_diff.lua`/`xi_ssa_m6_diff.lua`/`xi_ssa_m7_diff.lua`/`xi_ssa_m8_diff.lua`/`xi_ssa_m9_diff.lua`/`xi_ssa_postm9_fix_diff.lua`) are selected and included in the 78; historical M11-S2 tree selected 76; historical M11-S1 tree selected 74; historical post-M9 fix tree selected 71; historical M9 merged tree selected 69;
historical integrated M6 ASan/UBSan run recorded 63x2=126; historical at
`ce48013e` passed 59×2=118 (0 ASan/LSan, 2151 recover-mode UBSan tolerated,
`V3_ASAN_SKIP_SELFHOST=1`); M4
integrated-tree independent verification PASS recorded in `XI_SSA_M4_PROOF.md`
(commit `e706203e`). Any
`AddressSanitizer`/`LeakSanitizer` output or nonzero rc fails;
`ASAN_DETECT_LEAKS=1` makes leak findings fail. UBSan recover-mode
diagnostics are counted and tolerated unless `V3_ASAN_STRICT_UB=1`.

### `doc_check.sh`

No environment variables; verifies required V3 docs and scans V3 markdown for
stale claims (obsolete base commit references, unpushed/no-push wording, old
selfhost sizes/counts, unmerged wording, obsolete error-location prefix claims,
nonexistent audit-report references, old prototype/JIT-fallback flag claims,
stale quick-mode/ASan-selector/sidecar-serialization/legacy-GC64 claims) and
cross-checks current `test/v3` and ASan-selector counts against the tree.
It is wired into the `gate` with `V3_CHECK_DOCS=1`; failures list exact
`file:line:content`. It requires XI M0/M1/M2/preload (including proofs) and
seed M0/M0B/M0C/proof docs and passes with 0 failures on the current tree
(checks are not weakened). The same gate runs `xi_metadata_check.sh` (static
schema/enum/rule/disposition/verifier-literal validation of
`../metadata/x64_contract.tsv` against `src/lj_xi.h` and
`src/lj_xi_lower.c`) and `test_xi_metadata_check.sh` (negative self-test);
both use bash/awk only and require no Lua or build step. See
[`../docs/X64_METADATA_CONTRACT.md`](../docs/X64_METADATA_CONTRACT.md).

### `x64_perf.sh`

Reproducible x64 benchmark/fallback/deopt harness (see
[`../docs/X64_BENCH_BASELINE.md`](../docs/X64_BENCH_BASELINE.md)). Runs the
self-contained `v3/bench/` workloads through current default JIT, `-joff`,
`xi.compile` and `xi.jit.compile` wrappers plus an optional `LUAJIT_REF`
official LuaJIT 2.1 baseline, emitting fixed-schema TSV metrics (wall/exec
time, checksum verification, XI stats, XI-JIT compile/trace counters,
`jit.util.stats` trace/fallback counters, optional mcode/IR/memory) with
honest `SKIP` rows for unset reference binaries or rejected XI shapes.

| Variable | Default | Meaning |
|---|---|---|
| `QUICK` | `0` | `1` = smoke mode (small `n`, `REPEAT=1`, functional validation only); `0` = repeat/timing mode with quiet-host warning |
| `REPEAT` | `1` quick / `3` timing | fresh driver repeats per workload/mode at `QUICK=0` |
| `BUILD` | `auto` | `auto` reuses `LUAJIT_CUR` or incrementally builds missing default binary; `0` reuse only; `1` make; `clean` make clean + make |
| `LUAJIT_CUR` | `$ROOT/src/luajit` | current-tree binary |
| `LUAJIT_REF` | unset | official LuaJIT 2.1 baseline binary; unset/unusable makes `ref.*` rows `SKIP` |
| `V3_JOBS` / `BUILD_TIMEOUT` / `WORKLOAD_TIMEOUT` | `2` / `600` / `120` | make jobs and per-command timeout seconds |
| `WORKLOADS` | nine repo workloads (`numeric_loop table_read_loop fallback_coercion mixed_workload branch_phi_loop table_store_loop table_alloc_loop call_helper_loop string_ops_loop`) | optional space-separated workload basename override |

Timing output is only meaningful on a quiet host; `QUICK=1` is for functional
validation and never a performance claim. The script does not acquire a lock;
remote validation uses the shared `flock /workspace/luajit3/run.lock` with
`timeout` inside the remote command.

## GitHub Actions

`.github/workflows/v3.yml` has six jobs:

1. `x86_64-gate` — shell syntax checks, full `ci.sh` (clean build + gate +
  test/v3 + selfhost), plus quick-mode and strict-external self-tests with
  `LUAJIT_ARENA=/nonexistent/luajit-arena`.
2. `arena-bench` — optional benches/LJ3 when repository variable
  `LUAJIT_ARENA` points to an existing arena; otherwise clear SKIP.
3. `platform-policy` — `v3/scripts/test_platform_policy.sh` (Stage B deletion/
   override rejection and Stage C manifest/capability probes, RV64 negative
   checks, build rejection, crossbuild accounting).
4. `cross-arch` — matrix `x64 arm64` with matching apt cross/QEMU packages and
  `crossbuild.sh`.
5. `build-matrix` — `v3/scripts/matrix.sh` (default/no-FFI/GC64).
6. `sanitizer` — `asan.sh` (ASan/UBSan, default leak off).

Permissions are `contents: read`; checkout uses `persist-credentials: false`;
no secrets/caches are used. CI relies on apt/network access for toolchains.

## Known limitations

- External arena is not part of this repository; on a clean CI runner arena
  suites/benches `SKIP` unless configured.
- Full cross builds/QEMU and `zig cc` are environment-dependent; the host-gcc
  fallback is validated macro-checked but still best-effort target
  preprocessing, not a target C compiler. PPC64 is unsupported by this source.
  Static VM generation does not replace architecture runtime semantics tests.
  Stage C capability probes report compiler/CPU prerequisites only; all three
  baseline capabilities remain `implemented=0` (no x64-v3/ARM64+Crypto/RV64
  runtime, JIT or backend support claimed).
- ASan/UBSan runtime tests run both `-joff` and default JIT; UBSan recover mode
  reports pre-existing core diagnostics unless `V3_ASAN_STRICT_UB=1`;
  `global_plus_cli.lua`/`global_plus_linter.lua` are excluded for that reason.
  LeakSanitizer is off by default (`ASAN_DETECT_LEAKS=1` enables it). Sanitized
  JIT mcode is not instrumented by ASan. `jit_stats_multistate.lua` compiles a
  C harness against the copied build's `src/libluajit.a`, honoring
  `V3_TEST_CC`/`V3_TEST_CFLAGS` (set by `asan.sh`) and `TMPDIR`.
- `gate.sh` runs `test/v3` and `v3/tests` whenever present; on the verified full current M13-S1
  merged integration tree (`v3-integ` `8f024f46` tree `9440042d`, W3 PASS `032fd7e1` + tracker PASS + lead merged) full gate keeps all 81 `test/v3` scripts including the 2 internal
  benchmarks and `run_gc_tests` wrapper, plus 9 `v3/tests/jit_*.lua` and 19
  selfhost test files (16 guest + 3 host-only; full suite ~469s, gate defaults
  300/900s; historical M12-S1 tree 77 scripts, historical M11-S1 tree 73 scripts, M10/rtguard tree 71 scripts, historical M8 merged tree was 66 scripts, M7 tree was 64 scripts and M6 tree was 62 scripts; historical W2 M9 candidate-alone 67 scripts). Quick mode
  (`ci.sh --quick`/`V3_QUICK=1` or `V3_CHECK_INTERNAL_BENCH=0`) skips the two
  internal benchmarks with clear SKIP lines (79 scripts x 2 modes = 158); historical M12-S2 (77 scripts x 2 modes = 154), historical M12-S1 (75 scripts x 2 modes = 150), historical M11-S2 (73 scripts x 2 modes = 146), historical M11-S1 (71 scripts x 2 modes = 142), historical M10/rtguard (69 scripts x 2 modes = 138), historical post-M9 fix tree (68 scripts x 2 modes = 136), historical M9 tree (66 scripts x 2 modes = 132).
- `doc_check.sh` passes on the final tree after `v3/docs-final-sync`; keep it enabled in
  the gate. Use `V3_CHECK_DOCS=0` only for focused local code runs.
- `Makefile.dep` is manually maintained; `make depend` is not run by these
  scripts. Isolated build copies materialize `.relver` and reject `ROLLING`,
  but full cross-architecture runtime tests remain environment-dependent/outside
  this tooling pass. Stage B removed legacy non-GC64 x64 (`vm_x86.dasc`), so
  `LUAJIT_DISABLE_GC64` is rejected by policy and `LUAJIT_ALLOW_OBSOLETE_TARGET`
  no longer restores it or any obsolete target.
