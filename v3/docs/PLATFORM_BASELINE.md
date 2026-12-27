# Platform baseline policy (Stage B + C) — experimental v3 direction

> This is a proposed experimental integration direction following the #1092
> target-platform discussion, **not #1092 consensus** and not a claim that the
> new baseline backends exist. Stage A added the policy/build/CI accounting;
> Stage B removes the obsolete x86/arm/ppc/mips/mips64 VM/DynASM/emitter/
> disassembler backends and their host buildvm branches, leaving x64 (GC64) and
> arm64 as the only targets. Stage C adds capability placeholder records and
> read-only prerequisite probes; no x64-v3/ARM64+Crypto/RV64-RVA23 backend,
> feature detection, JIT or runtime support is implemented.

## 1. Policy manifest and capability records

`v3/platform_baseline.tsv` records the proposed baseline targets, obsolete
candidates, and explicit Stage C capability records (appended columns
`capability_id`, `capability_status`, `capability_implemented`, `probe`):

| id | arch token | capability id | status | target implemented | capability implemented | backend | probe |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `x64-v3` | `x64` | `x64_v3` | `baseline_planned` / `planned_unimplemented` | 0 | 0 | `vm_x64.dasc` (legacy x86-64 bootstrap) | `x64_v3_prereq` |
| `arm64-crypto` | `arm64` | `arm64_crypto` | `baseline_provisional` / `planned_unimplemented` | 0 | 0 | `vm_arm64.dasc` (provisional ARMv8 bootstrap) | `arm64_crypto_prereq` |
| `rv64-rva23` | `rv64` | `rv64_rva23` | `baseline_planned` / `planned_unimplemented` | 0 | 0 | none | `rv64_rva23_unimplemented` |
| `x86`, `arm`, `ppc`, `mips`, `mips64` | same | `-` | `deprecated_by_policy` | 0 | 0 | backend/DynASM/emitter/disassembler files removed in Stage B | none |

The `required_features` column lists the proposed probe check lists
(`x86-64-v3:avx,avx2,bmi1,bmi2,f16c,fma,movbe,lzcnt`,
`armv8-a+crypto:aes,sha1,sha2,pmull`,
`rv64-rva23:rv64gcv,zba,zbb,zbs,zicond`). They are provisional prerequisites
for review/probing, not enabled codegen or an agreed final feature list.

`v3/scripts/platform_policy.sh` is a read-only query/probe helper:

```sh
v3/scripts/platform_policy.sh list
v3/scripts/platform_policy.sh describe x64
v3/scripts/platform_policy.sh is-baseline arm64
v3/scripts/platform_policy.sh is-obsolete x86
v3/scripts/platform_policy.sh capabilities
v3/scripts/platform_policy.sh capability x64_v3
v3/scripts/platform_policy.sh expect-unimplemented rv64
v3/scripts/platform_policy.sh probe x64
v3/scripts/platform_policy.sh probe arm64-crypto
v3/scripts/platform_policy.sh probe rv64
```

`capabilities`/`capability`/`probe` output always reports
`status=planned/unimplemented`, `implemented=0`, `runtime_support=no`,
`jit_support=no` and `backend_support=no` for all three baseline capabilities
on the valid manifest. The helper never reports an implemented baseline target
and exits nonzero for unknown targets/capabilities. It does not change
`jit.arch`/`jit.version` or any object-format path; existing x64 runtime still
reports `jit.arch == "x64"`.

Before serving any command, `platform_policy.sh` validates the manifest schema
and fails closed with a nonzero exit/diagnostic on malformed or contradictory
data: missing/malformed 11-field header, empty/comment-only manifest, data rows
with a field count other than 11, unknown baseline/obsolete/capability statuses,
duplicate `id`/`arch_token`/`capability_id`, non-numeric implementation fields,
`implemented!=0` or `capability_implemented!=0` for `planned_unimplemented`, or
inconsistent `capability_id`/`capability_status`/`implemented`/
`capability_implemented` combinations. `capabilities` derives the baseline
targets, implemented baseline targets, capability implemented targets and
obsolete target list from the manifest rather than hardcoding them; output for
the valid manifest is preserved.

## 2. Stage B build/crossbuild behavior

- Stage B deleted the obsolete VM/DynASM/emitter/assembler/target/disassembler
  backends (`vm_x86.dasc`, `vm_arm.dasc`, `vm_ppc.dasc`, `vm_mips.dasc`,
  `vm_mips64.dasc`, related `lj_target_*`/`lj_emit_*`/`lj_asm_*` headers,
  `dynasm/dasm_{arm,ppc,mips,mips64}.*`, `src/jit/dis_{arm,ppc,mips*}.lua`,
  and console build scripts `xedkbuild.bat`/`psvitabuild.bat`), and trimmed
  shared core/buildvm conditionals to x64 and arm64. Shared x64/x86 helpers
  (`vm_x64.dasc`, `lj_target_x86.h`, `lj_emit_x86.h`, `lj_asm_x86.h`,
  `dasm_x86.*`, `dasm_x64.lua`, `dis_x86.lua`, `dis_x64.lua`) and the ARM64
  files (`vm_arm64.dasc`, `dasm_arm64.*`, `dis_arm64*.lua`) are kept.
- `src/Makefile` and `src/lj_arch.h` reject obsolete targets (`x86`, `arm`,
  `ppc`, `mips`, `mips64`) and the legacy non-GC64 x64 configuration
  (`LUAJIT_DISABLE_GC64` / no `LJ_FR2`) with explicit Stage B policy
  diagnostics. `LUAJIT_ALLOW_OBSOLETE_TARGET=1` no longer restores a removed
  backend: there is no compatibility override, and the old warning-only path is
  gone.
- Default x64 (GC64) and provisional arm64 remain buildable. Stage B's own
  validation covered x64 GC64 native runtime plus arm64 static
  DynASM/buildvm generation only; the later `v3/qemu-arm64-runtime` branch adds
  ARM64 QEMU user-mode runtime validation of the retained existing backend
  (see `ARM64_QEMU_VALIDATION.md`) without implementing the planned
  `arm64-crypto` baseline backend.
- `v3/scripts/crossbuild.sh` defaults to `x64 arm64`:
  - `rv64` is reported as `EXPECTED-UNIMPLEMENTED` (policy-only, no build, never
    PASS/SKIP);
  - obsolete targets explicitly requested are reported as `EXPECTED-REMOVED`
    with a separate summary count and no `make`/`dasc`/`buildvm` invocation;
    `LUAJIT_ALLOW_OBSOLETE_TARGET=1` has no effect;
  - the legacy non-GC64 x64 path is likewise rejected by the build policy.
- `.github/workflows/v3.yml` has a `platform-policy` job and trims the
  `cross-arch` matrix to `x64` and `arm64` (no obsolete toolchain installs and
  no fake `rv64` build job).

## 3. Stage C capability placeholders and probes

Stage C is deliberately read-only/non-behavioral:

- **C1 manifest/helper capability records.** `x64_v3`, `arm64_crypto` and
  `rv64_rva23` are explicit capability records with `implemented=0`; there is
  no fake backend selection, no new `jit.arch` name, and no VM/JIT codegen or
  object-format change.
- **C2 x64-v3 prerequisite probe.** `platform_policy.sh probe x64` reports
  host architecture, `/proc/cpuinfo` x86-64-v3 flags (`avx`, `avx2`, `bmi1`,
  `bmi2`, `f16c`, `fma`, `movbe`, `lzcnt`/`abm`) and whether the compiler
  preprocessor accepts `-march=x86-64-v3` with the expected target/feature
  macros. It lists missing prerequisites explicitly and keeps the capability
  `planned/unimplemented` (`implemented=0`); existing x64 builds/runtime remain
  the legacy x86-64 GC64 bootstrap, not an x64-v3 backend.
- **C3 ARM64+Crypto placeholder probe.** `platform_policy.sh probe arm64-crypto`
  reports aarch64 host/CPU Crypto features (`aes`, `sha1`, `sha2`, `pmull`) and
  cross-compiler `-march=armv8-a+crypto` macro availability, plus read-only
  backend/DynASM file presence. It always reports
  `crypto_feature_detection=absent`, `crypto_codegen=absent` and
  `implemented=0`; no ARM64 instruction selection or CPU feature detection is
  changed.
- **C4 RV64 RVA23 explicit unimplemented negative check.**
  `platform_policy.sh expect-unimplemented rv64` (also accepts
  `rv64-rva23`/`rv64_rva23`) prints `EXPECTED-UNIMPLEMENTED ... implemented=0`
  and succeeds only while the capability remains unimplemented. `probe rv64`
  reports missing target ID/backend/DynASM/emitter/JIT feature detection and
  available compiler prerequisites if any. `src/Makefile` explicitly rejects
  `TARGET_LJARCH=rv64`/`rv64-rva23`, and `LUAJIT_TARGET=LUAJIT_ARCH_RISCV64`
  preprocessing fails honestly as no target architecture. There is no
  `LUAJIT_ARCH_RISCV64`, `vm_rv64.dasc` or `dasm_rv64.lua`, and `crossbuild.sh`
  keeps reporting `rv64` as `EXPECTED-UNIMPLEMENTED`, never PASS/SKIP.
- **C5 non-claims.** Probes only report compiler/CPU/prerequisite facts and
  missing items. A `prereq_status=present` report (for example x64 Docker with
  a v3-capable compiler/CPU) does **not** mean x64-v3 runtime/JIT/backend
  support exists; all three capabilities remain `implemented=0`.

`v3/scripts/test_platform_policy.sh` covers Stage B rejection (including the
ignored compatibility override), the obsolete/shared backend deletion and
retention audits, crossbuild accounting, and the Stage C capability records,
probes, RV64 negative checks, source non-leak checks and `implemented=0`
non-claims (72 checks total). Default make rejection and `override_rejected`
checks cover all five obsolete targets (`x86`, `arm`, `ppc`, `mips`, `mips64`)
and legacy non-GC64 x64, using `CC`/detected `gcc`/`clang`/`cc` rather than a
hardcoded compiler. Obsolete targets/legacy x64 must fail with the Stage B
policy diagnostic even when `LUAJIT_ALLOW_OBSOLETE_TARGET=1`; the obsolete
backend/DynASM/disassembler files must be absent and the shared x64/x86 and
ARM64 files must remain present. Isolated negative manifest tests cover
truncated, comment-only, tampered `implemented=1`/`capability_implemented=1`
and duplicate rows without mutating the real manifest.

## 4. Validation record

### 4.1 Initial Stage C candidate (historical)

Remote x64 Docker builder (`luajit3_platform_c`, serialized with
`flock`/`timeout`, clean build after sync; branch
`v3/platform-baseline-probe`, candidate `f935cd9`):

- `bash v3/scripts/test_platform_policy.sh`: `pass=55 fail=0`,
  `PLATFORM POLICY TESTS PASSED` (historical initial Stage C suite; extended
  to 70 checks on the fix branch below).
- `make clean && make -j8`: rc 0, x64 GC64 bootstrap built as
  `LuaJIT 2.1.<commit-epoch>`; runtime check `jit.arch == "x64"`.
- Capability probe/check evidence (`platform_c_capability.log`):
  - `capabilities` lists all three capabilities with
    `status=planned/unimplemented implemented=0 ... runtime_support=no
    jit_support=no`.
  - `probe x64` on the x64 Docker host reports `compiler_prereq=present`,
    `cpu_prereq=present`, `prereq_status=present`, `missing=none`, while still
    reporting `status=planned/unimplemented implemented=0
    runtime_support=no jit_support=no`.
  - `probe arm64-crypto` on x64 Docker reports `prereq_status=missing`
    (no aarch64 host/cross compiler), `backend_file=present`,
    `dynasm_arm64=present`, `crypto_feature_detection=absent`,
    `crypto_codegen=absent`, `implemented=0`.
  - `probe rv64` on x64 Docker reports `prereq_status=missing`
    (no riscv64 host/compiler), `target_id_defined=absent`,
    `backend_file=absent`, `dynasm_rv64=absent`,
    `selection_result=EXPECTED-UNIMPLEMENTED`, `implemented=0`.
  - `expect-unimplemented rv64` prints
    `EXPECTED-UNIMPLEMENTED target=rv64-rva23 capability=rv64_rva23
    arch=rv64 status=planned/unimplemented implemented=0 ...`.
- `bash v3/scripts/crossbuild.sh` (default `x64 arm64`):
  `pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0`,
  `CROSSBUILD CHECKS PASSED` (x64 native full+smoke; arm64 full cross SKIP with
  no cross toolchain, static dasc/buildvm generation PASS; static generation is
  not runtime validation). Later, on the ARM64 QEMU validation container with a
  cross toolchain and `qemu-aarch64-static`, `crossbuild.sh` reported
  `pass=4 skip=0 fail=0` (ARM64 full cross + QEMU smoke PASS); the default
  no-toolchain environment still honestly skips ARM64 runtime.
- `bash v3/scripts/matrix.sh`: `pass=60 skip=3 fail=0`,
  `MATRIX CHECKS PASSED` (default/noffi/gc64).
- `bash v3/scripts/doc_check.sh`: `failures=0`, `DOC CHECK PASSED`.
- Logs: remote workspace `luajit3_platform_c` under `logs/platform_c_*.log`
  (build, policy, capability, crossbuild, matrix, doc), fetched locally to
  `/workspace/luajit3/coord/platform_c_logs/`.
- Stage A historical validation (branch `v3/platform-baseline-policy`) remains:
  policy tests `pass=36 fail=0`; default crossbuild
  `pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0`; matrix
  `pass=60 skip=3 fail=0`; explicit `x86 mips rv64` accounting
  `expected_removed=2 expected_unimplemented=1`.

### 4.2 Fix branch validation (`v3/platform-baseline-probe-fix`) — historical

Remote x64 Docker builder workspace `luajit3_platform_c_fix` (serialized with
`flock`/`timeout`, clean build after sync; logs under
`/workspace/luajit3/coord/platform_c_fix_logs/`):

- `bash v3/scripts/test_platform_policy.sh`: `pass=70 fail=0`,
  `PLATFORM POLICY TESTS PASSED` (includes malformed/truncated/comment-only/
  tampered/duplicate manifest negative tests and all obsolete-target rejection/
  override checks).
- `make clean && make -j8`: rc 0, 0 warning/error lines; runtime check reports
  `x64` / `LuaJIT 2.1.1798344039` (not `ROLLING`).
- `bash v3/scripts/doc_check.sh`: `failures=0`, `DOC CHECK PASSED`.
- Default `V3_JOBS=2 bash v3/scripts/crossbuild.sh`:
  `pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0`,
  `CROSSBUILD CHECKS PASSED` (x64 native full+smoke; arm64 full cross SKIP with
  no cross toolchain, static dasc/buildvm generation PASS).
- Independent verifier harness copied from verifier commit `daf1d852` with only
  the hardcoded expected policy-test count updated `55 -> 70`:
  `verify_platform_c: pass=156 fail=0`, `PLATFORM C VERIFICATION PASSED` (all
  original 10 FAIL checks now PASS, including manifest schema/tampered-manifest
  rejection, controlled probes, source freeze, build/crossbuild/matrix/doc
  preservation and docs sync).
- Logs: `/workspace/luajit3/coord/platform_c_fix_logs/` —
  `platform_c_fix_build_final.log`, `platform_c_fix_policy_final2.log`,
  `platform_c_fix_doc_final.log`, `platform_c_fix_crossbuild_final.log`,
  `platform_c_fix_verify_final2.log`.

### 4.3 Stage B branch validation (`v3/platform-baseline-remove`)

Remote x64 Docker builder workspace `luajit3_platform_b` (serialized with
`flock`/`timeout`, clean sync after commit; branch based on `v3-integ`
`dab1c711`; logs under `/workspace/luajit3/coord/platform_b_logs/`):

- `make clean && make -j8` with `.relver` materialized from the validated HEAD
  epoch: rc 0, 0 warning/error lines, x64 GC64 default build
  (`LuaJIT 2.1.<validated-commit-epoch>`; exact epoch is recorded in
  `coord/platform_b_impl.md`).
- `sh test/v3/run.sh`: rc 0, all 56 scripts × JIT/-joff (112 calls) pass.
- `bash v3/scripts/test_platform_policy.sh`: `pass=72 fail=0`,
  `PLATFORM POLICY TESTS PASSED` (includes `override_rejected` for all five
  obsolete targets plus legacy non-GC64 x64, obsolete-file deletion audit,
  shared x64/x86+ARM64 retention audit, and isolated malformed/tampered
  manifest negatives).
- `bash v3/scripts/matrix.sh`: `pass=60 skip=3 fail=0`,
  `MATRIX CHECKS PASSED` (default/noffi/gc64).
- default `bash v3/scripts/crossbuild.sh`: `pass=4 skip=1 fail=0
  expected_removed=0 expected_unimplemented=0`, `CROSSBUILD CHECKS PASSED`
  (x64 native full+smoke PASS; arm64 full cross SKIP with no cross toolchain;
  arm64 static preprocessor and dasc/buildvm generation PASS; static
  generation is not runtime validation). Follow-up `v3/qemu-arm64-runtime` adds
  ARM64 QEMU runtime validation (clean cross build, run.sh 116/116, M0–M4/preload
  differentials, same-tree x64 regression 116/116; `ARM64_QEMU_VALIDATION.md`).
- `bash v3/scripts/doc_check.sh`: `failures=0`, `DOC CHECK PASSED`.
- `V3_CHECK_LJ2=0 V3_CHECK_LJ3=0 V3_CHECK_51=0 V3_CHECK_BENCH=0
  V3_CHECK_SELFHOST=1 V3_CHECK_DOCS=1 ./v3/scripts/gate.sh ./src/luajit`:
  selfhost tests, v3 JIT tests, test/v3 and documentation consistency pass.
- ASan/UBSan selector (`ASAN_OPTIONS=detect_leaks=0
  V3_ASAN_SKIP_SELFHOST=1 bash v3/scripts/asan.sh`) is **not claimed as clean
  green** for Stage B: a run hit an intermittent `xi_ssa_m3.lua` default-mode
  trace-build assertion (`descending_gt`/`eq_loop` trace built/linked; 2
  checks) together with recoverable core x86 emitter UBSan diagnostics. The
  same intermittent assertion was reproduced on the untouched `dab1c711` base
  (1/50 runs), so it is not attributed to Stage B; all other selected
  ASan/UBSan tests passed in that run, selfhost was skipped. See
  `16_asan.log`, `19_asan_debug_loop.log`, `22_base_asan_loop.log`.
- The verifier-owned Stage C-era `v3/scripts/verify_platform_c.sh` is not
  edited here and fails on stale pre-Stage-B expectations (old manifest note,
  hardcoded old `src/Makefile` SHA-256, checks that obsolete backend files are
  still present, old compatibility-override log check). Exact failures are
  recorded in `coord/platform_b_impl.md`; they are not passing evidence.

## 5. Honest boundaries / non-claims

- Not #1092 consensus; Stage B is an experimental v3 tree cleanup, not an
  upstream LuaJIT removal or an agreed platform baseline. The obsolete backend
  files and their host buildvm branches are removed in this Stage B tree; no
  fake replacement backend was added.
- x64-v3, ARM64+Crypto and RV64 RVA23 feature detection/codegen/new backends are
  **not implemented** (`implemented=0`). Existing x64/arm64 are legacy
  bootstrap backends, not new baseline backends. Stage C changes no VM/JIT/C/
  DynASM backend source; the only build-policy change is the explicit Makefile
  rejection of fake `rv64` selection. Stage B itself removes obsolete backends
  and does not implement any new baseline feature.
- Stage B itself performed no ARM64/RV64 runtime or QEMU validation; its own
  checks covered x64 native runtime, static arm64 DynASM/buildvm generation, and
  read-only prerequisite probes. Static generation and probe facts are not
  runtime proof. A later follow-up branch (`v3/qemu-arm64-runtime`, based on
  `v3-integ` `9990ca23`) separately validated the retained provisional arm64
  backend under QEMU user-mode on the remote Docker builder: clean cross build
  0 warnings/errors, `test/v3/run.sh` 58×2=116 RC=0, M0–M4/preload
  differentials, and same-tree x64 regression 116/116; details/limits are in
  `ARM64_QEMU_VALIDATION.md`. That validation does not implement
  `arm64-crypto`, is not physical-hardware validation, and did not validate
  RV64; RV64 remains unbuilt/unvalidated and `EXPECTED-UNIMPLEMENTED`.
  `PLATFORM_B_PROOF.md`/`PLATFORM_C_PROOF.md` preserve their historical Stage B/C
  scope statements about the earlier x64/static-arm64 validation.
- No XI-SSA, seed or runtime feature semantics were changed by this slice;
  Stage B only removes dead target backends/conditionals and updates the
  platform policy/tests/docs.
