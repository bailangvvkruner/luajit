# Platform baseline policy (Stage A) — experimental v3 direction

> This is a proposed experimental integration direction following the #1092
> target-platform discussion, **not #1092 consensus** and not a claim that the
> new baseline backends exist. Stage A changes policy/build/CI accounting only.

## 1. Policy manifest

`v3/platform_baseline.tsv` records the proposed baseline and obsolete
candidates:

| id | arch token | status | implemented | backend |
| --- | --- | --- | --- | --- |
| `x64-v3` | `x64` | `baseline_planned` | 0 | `vm_x64.dasc` (legacy x86-64 bootstrap) |
| `arm64-crypto` | `arm64` | `baseline_provisional` | 0 | `vm_arm64.dasc` |
| `rv64-rva23` | `rv64` | `baseline_planned` | 0 | none |
| `x86`, `arm`, `ppc`, `mips`, `mips64` | same | `deprecated_by_policy` | 0 | legacy files still present until a later removal stage |

`v3/scripts/platform_policy.sh` is a read-only query helper:

```sh
v3/scripts/platform_policy.sh list
v3/scripts/platform_policy.sh describe x64
v3/scripts/platform_policy.sh is-baseline arm64
v3/scripts/platform_policy.sh is-obsolete x86
v3/scripts/platform_policy.sh capabilities
```

It never reports an implemented baseline target and exits nonzero for unknown
targets.

## 2. Stage A build/crossbuild behavior

- `src/Makefile` rejects obsolete `TARGET_LJARCH` values (`x86`, `arm`, `ppc`,
  `mips`, `mips64`) and the legacy non-GC64 x64 configuration
  (`LUAJIT_DISABLE_GC64` / no `LJ_FR2`) by default with an explicit policy
  diagnostic.
- `LUAJIT_ALLOW_OBSOLETE_TARGET=1` is an explicit compatibility override: it
  warns and restores the old path for manual verification only. It is not used
  by normal CI or baseline accounting.
- Default x64 (GC64) and provisional arm64 remain buildable unchanged; backend
  source files are **not** deleted or renamed in Stage A.
- `v3/scripts/crossbuild.sh` defaults to `x64 arm64`:
  - `rv64` is reported as `EXPECTED-UNIMPLEMENTED` (policy-only, no build, never
    PASS/SKIP);
  - obsolete targets explicitly requested are reported as `EXPECTED-REMOVED`
    with a separate summary count and no `make`/`dasc`/`buildvm` invocation;
  - with `LUAJIT_ALLOW_OBSOLETE_TARGET=1`, the old compatibility path remains
    available with a warning and is outside the baseline gate.
- `.github/workflows/v3.yml` has a `platform-policy` job and trims the
  `cross-arch` matrix to `x64` and `arm64` (no obsolete toolchain installs and
  no fake `rv64` build job).
- `v3/scripts/test_platform_policy.sh` checks manifest/helper semantics,
  default build rejection, the override warning, default x64 acceptance, and
  crossbuild expected-removed/unimplemented accounting (36 checks).

## 3. Validation record

Remote x64 Docker builder (`luajit3_core`, serialized with `flock`/`timeout`,
clean build after sync; candidate branch `v3/platform-baseline-policy`):

- `bash v3/scripts/test_platform_policy.sh`: `pass=36 fail=0`,
  `PLATFORM POLICY TESTS PASSED`.
- `make clean && make -j8`: rc 0, 0 warnings/errors; x64 GC64 bootstrap runs.
- `bash v3/scripts/crossbuild.sh` (default `x64 arm64`):
  `pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0`,
  `CROSSBUILD CHECKS PASSED` (x64 native full+smoke; arm64 full cross SKIP with
  no cross toolchain, static dasc/buildvm generation PASS; static generation is
  not runtime validation).
- `bash v3/scripts/matrix.sh`: `pass=60 skip=3 fail=0`,
  `MATRIX CHECKS PASSED` (default/noffi/gc64).
- `V3_CROSS_TARGETS='x86 mips rv64' bash v3/scripts/crossbuild.sh`:
  `pass=0 skip=0 fail=0 expected_removed=2 expected_unimplemented=1` with
  `EXPECTED-REMOVED`/`EXPECTED-UNIMPLEMENTED` markers and no PASS for legacy or
  rv64 (covered inside the policy test).

## 4. Honest boundaries / non-claims

- Not #1092 consensus; not a completed platform cleanup. Legacy backend files
  (`vm_x86.dasc`, `vm_arm.dasc`, `vm_ppc.dasc`, `vm_mips.dasc`,
  `vm_mips64.dasc`) and host buildvm emitters remain until a later removal
  stage (Stage B) is reviewed and merged.
- x64-v3, ARM64+Crypto and RV64 RVA23 feature detection/codegen/new backends are
  **not implemented** (`implemented=0`). Existing x64/arm64 are legacy
  bootstrap backends, not new baseline backends.
- No ARM64/RV64 runtime or QEMU validation was performed here; only x64 native
  runtime and static arm64 DynASM/buildvm generation were checked.
- No C/DynASM/backend source, XI-SSA, seed or runtime behavior was changed by
  this slice.
