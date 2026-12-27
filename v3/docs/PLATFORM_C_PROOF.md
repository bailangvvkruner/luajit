# Platform Baseline Stage C — Independent Verification Proof

**Verdict: RESOLVED — initial Stage C candidate `f935cd9` FAILED (146 PASS / 10 FAIL) with D1 manifest schema validation and D2 stale current-state docs; the fixed Stage C branch `v3/platform-baseline-probe-fix` (`4b8eaab`, code `baa09d3`) PASSES the updated independent harness: 156 PASS / 0 FAIL. Original findings are retained below; see §7.**

> **Historical scope note (added during Stage B independent verification).**
> This document is the preserved historical record for the pre-Stage-B Stage C
> candidates (`f935cd9` FAIL, `4b8eaab`/`baa09d3` fix PASS). Stage B later
> deleted obsolete backends and changed the manifest note, `src/Makefile` hash,
> policy count (70 -> 72) and docs. `v3/scripts/verify_platform_c.sh` remains a
> Stage C-era harness and now refuses to run on a Stage B tree instead of
> emitting false pre-Stage-B failures; use `v3/scripts/verify_platform_b.sh`
> for current Stage B verification. Original candidate/fix records and hashes
> above/below are retained as historical values.

The Stage C implementation is behaviorally non-invasive and preserves Stage A
build/runtime/crossbuild behavior in normal operation, but two required
verification areas fail:

1. **Manifest schema validation is absent**: malformed/truncated/empty manifests
   and contradictory `implemented=1` rows are silently accepted by
   `capabilities` (and, for tampered rows, echoed by `capability`/`probe`)
   instead of being rejected as malformed.
2. **Current-state documentation still contains stale Stage A / 36-check
   claims**: `README.md`, `v3/README.md`, `v3/docs/V3_DESIGN.md`, and
   `v3/docs/V3_STATUS.md` were not synced to Stage C / 55 checks and still
   present Stage A-only / 36-check counts as current.

No candidate implementation file was modified during verification. The
independent harness and this report are the only worktree additions.

## Candidate and baseline identity

| Item | Value |
|---|---|
| Worktree | `/workspace/luajit3/wt_platform_c_verify` |
| Branch | `v3/platform-baseline-probe-verify` |
| Candidate commit | `f935cd99a6daea90f8f84fba58e4938b453053b6` (`f935cd9`) |
| Candidate tree | `2f597abe93d905bfb6440d3272adbf509022aacd` |
| Candidate commit timestamp / `.relver` | `1798339842` |
| Stage A base commit | `b7f064a` |
| Remote workspace | `luajit3_verify_platform_c` on `192.168.10.183` Docker builder |
| Clean x64 binary SHA-256 | `d7dec93a4429121f488be792bd643c6537bea9dad849ae9198c4649d5f752d8f` |
| `src`/`dynasm` aggregate SHA-256 (all tracked files except `src/Makefile`) | `391cd9d5eae49cc13ace3db46e78c107541d5a599cf2812aa05285685e0f930e` |
| `src/Makefile` SHA-256 | `70fd54a9d8e1d4942271465f8551dafa990acbec4e293c70c5b76fe0112f942e` |
| `v3/platform_baseline.tsv` SHA-256 | `b14e179a13b252000350e48577a0a73236acfd0f70f4258311244c56c16fe292` |
| `v3/scripts/platform_policy.sh` SHA-256 | `bd4b57fda117ef94abb371db80f055fbd82d9a684edbcd9485fedd435d748df0` |
| `v3/scripts/test_platform_policy.sh` SHA-256 | `13da24139ea8bee77d2b816ee13caeb1efe94aa0759db3c27b48fe6e56c394b7` |
| `.github/workflows/v3.yml` SHA-256 | `4bd87b5704f7329fe3fe580dc1fa7d2ac4f3176e84943c7b2a8f78d4b97b1a35` |
| `v3/scripts/verify_platform_c.sh` SHA-256 | `dd009b8e45f6f4a4426e01914ea0e16dd045bcf0b7038f7756b9daa3cf9867ad` |
| Harness log SHA-256 | `8110c287b55f0982b5d37422b0162e40d4bf1ffcdf0ca421615018e93ea33ca8` |
| Malformed-manifest log SHA-256 | `485ebec00a8d517a1899364e6de5bc9567c887a2f209436b334bf4e17f625ab5` |

Logs are local copies at:

- `/workspace/luajit3/coord/platform_c_logs/platform_c_verify.log`
- `/workspace/luajit3/coord/platform_c_logs/platform_c_malformed.log`

## Method and hypotheses

Hypotheses tested adversarially:

- H1: The manifest/helper contract is truthful and schema-safe under normal and
  malformed manifests, unknown targets, and isolated temp copies, with no
  mutation side effects.
- H2: Stage C is strictly non-behavioral: every probe/capability output keeps
  `implemented=0` and `runtime_support=no` / `jit_support=no` /
  `backend_support=no`; no new `jit.arch`, version, VM, object-format, target ID,
  fake RV64 backend, or C/DynASM/VM/JIT codegen changes exist versus Stage A.
- H3: Probes behave honestly under controlled compiler/CPU/uname/PATH inputs,
  cannot execute shell injection via `V3_PROBE_CC`/`CC`, degrade cleanly when
  tools are missing, and bound hanging compilers.
- H4: Stage A behavior is preserved: 55/55 policy tests, clean x64 build with 0
  warnings, default crossbuild accounting, explicit obsolete/RV64 accounting,
  matrix `pass=60 skip=3 fail=0`, `doc_check` 0 failures, no Stage B deletion.
- H5: Workflow labels/jobs and candidate docs match actual files and Stage C
  counts, with no stale 36-only/current Stage A claims contradicting Stage C.

Rules followed: no local compile/build/test; all remote operations used
`owbuild.py` inside the Docker builder, globally serialized with
`flock /workspace/luajit3/run.lock timeout ...`; sync used `--clean --exclude
.git --exclude '*.o' --exclude src/luajit --exclude '*.a'`; numeric `.relver`
was written before builds; no `make -C src depend`; no CNB; no credentials
printed.

## Commands and results

### Remote sync and harness execution

```sh
flock /workspace/luajit3/run.lock timeout 300 \
  python3 /home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py \
  sync /workspace/luajit3/wt_platform_c_verify \
  --name luajit3_verify_platform_c --clean \
  --exclude .git --exclude '*.o' --exclude src/luajit --exclude '*.a'
# result: OWBUILD_SYNC_OK

flock /workspace/luajit3/run.lock timeout 1800 \
  python3 /home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py \
  run --name luajit3_verify_platform_c -- bash -lc \
  'bash v3/scripts/verify_platform_c.sh'
# result: OWBUILD_RC=1
# verify_platform_c: pass=146 fail=10
# PLATFORM C VERIFICATION FAILED
```

The harness is read-only with respect to the checked-out tree: builds, negative
Makefile checks, probe fixtures, and mutation snapshots run in isolated
temporary directories. Its final root-hash comparison passed.

### Targeted malformed-manifest experiment

An isolated temp copy of `platform_policy.sh` and `platform_baseline.tsv` was
exercised with (a) a truncated 7-field `x64-v3` row, (b) a comment-only manifest,
and (c) a tampered `x64-v3` row with `implemented=1` and
`capability_implemented=1`. Results are in
`platform_c_malformed.log`; key results:

| Manifest mutation | Command | rc | Observed behavior |
|---|---|---|---|
| Truncated `x64-v3` row (7 fields) | `capabilities` | 0 | Omits `x64_v3` capability line but still prints hardcoded `baseline_targets: x64-v3 arm64-crypto rv64-rva23`, `implemented_baseline_targets: none`, `capability_implemented_targets: none`; `capability x64_v3` and `probe x64` then fail rc=1 unknown. |
| Comment-only manifest | `list` | 0 | Prints header only, no error. |
| Comment-only manifest | `capabilities` | 0 | Prints hardcoded baseline/buildable/obsolete target lists and `implemented_baseline_targets: none` with zero capability rows. |
| Comment-only manifest | `capability x64_v3` / `probe x64` | 1 | `unknown capability/target`; `expect-unimplemented rv64` rc=2 unknown. |
| Tampered `x64-v3` (`implemented=1`, `capability_implemented=1`) | `capability x64_v3` | 0 | Echoes `implemented=1`, `target_implemented=1` while still printing `status=planned/unimplemented` and `support_claim=none`; no schema rejection. |
| Tampered `x64-v3` | `probe x64` | 0 | Same contradictory `implemented=1` / `target_implemented=1` echoed in probe header; no schema rejection. |
| Tampered `x64-v3` | `capabilities` | 0 | Summary line shows `implemented=1`, but hardcoded `implemented_baseline_targets: none` / `capability_implemented_targets: none` remain. |
| Tampered `x64-v3` | `expect-unimplemented x64_v3` | 1 | Correctly fails with `FAIL ... declares implemented=1 target_implemented=1`. |

This contradicts the implementation report's claim that capability/probe
outputs always state `implemented=0`: the helper validates neither manifest
shape nor capability/implementation consistency.

## Verification area results

### 1. Manifest/schema and helper semantics — normal pass, malformed fail

PASS (normal manifest):

- Manifest exists; 11-field header matches schema; all 8 data rows have 11
  fields; no duplicate ids/arch tokens; 8 rows = 3 baseline + 5 obsolete.
- `x64-v3`, `arm64-crypto`, `rv64-rva23` rows all have `implemented=0`,
  `capability_implemented=0`, `capability_status=planned_unimplemented`, and
  expected capability/probe fields.
- Obsolete rows `x86`, `arm`, `ppc`, `mips`, `mips64` remain
  `deprecated_by_policy`, `implemented=0`, capability `not_applicable`;
  manifest states not #1092 consensus and Stage C `implemented=0` placeholders.
- `list`, `describe` (all 8 rows + unknown/missing-arg failures),
  `is-baseline`/`is-obsolete` (all targets + unknown/missing-arg failures),
  `capabilities`, `capability` aliases (`capability_id`, target id, arch token),
  `expect-unimplemented` aliases, `probe` aliases, `--help`, and unknown-command
  rejection all behave as specified.
- Temp-copy helper resolves its own manifest and matches repo helper output;
  missing manifest in a temp copy fails nonzero.

FAIL (malformed/tampered manifest):

- `FAIL malformed/truncated manifest silently accepted by capabilities (rc=0)`
- `FAIL tampered manifest implemented=1 accepted/echoed by capability without schema rejection (rc=0)`
- `FAIL empty/headerless manifest silently accepted by capabilities (rc=0)`

### 2. Stage C non-claims and source freeze — PASS

- Normal `capability` and `probe` outputs for all three baseline capabilities
  assert `status=planned/unimplemented`, `implemented=0`,
  `runtime_support=no`, `jit_support=no`, `backend_support=no`, and
  `support_claim=none`; no positive `implemented`/support values appear.
- Source freeze: all 213 tracked `src`/`dynasm` files other than `src/Makefile`
  have the identical Stage A aggregate SHA-256
  `391cd9d5...f930e`. `git diff b7f064a -- src dynasm` shows only
  `src/Makefile` with 8 added lines (policy-only). No C/DynASM/VM/JIT/object
  format changes.
- No `LUAJIT_ARCH_RISCV64`/`RV64` target ID, `vm_rv64.dasc`,
  `dasm_rv64.lua`, or baseline capability identifiers in C/H/DynASM/VM/JIT
  sources. `LUAJIT_ARCH_RISCV64`/`LUAJIT_ARCH_RV64` preprocessing fails
  honestly; no fake RV64 backend.
- No Stage B deletion: legacy `vm_*.dasc`, target/emitter/assembler headers,
  DynASM modules, and disassemblers remain present.
- Makefile policy: default `make -n` rejects all obsolete targets
  `x86/arm/ppc/mips/mips64` and legacy non-GC64 x64 with policy diagnostic and
  no build commands; `LUAJIT_ALLOW_OBSOLETE_TARGET=1` gives compatibility
  warning and allows obsolete path; default x64 accepted; explicit
  `TARGET_LJARCH=rv64` and `rv64-rva23` rejected honestly as unimplemented
  without build; obsolete override does not bypass RV64 rejection.

Observation (not separately failed): `capabilities` summary lines include
`runtime_support=no jit_support=no` but omit `backend_support=no`; full
`capability`/`probe` records include all three `*_support=no` fields and no
summary line claims support.

### 3. Controlled probes / injection / read-only behavior — PASS

- x64 probe: real environment non-claim header; fake compiler + full CPU flags
  -> `compiler_prereq=present`, `cpu_prereq=present`, `prereq_status=present`,
  `missing=none`, still `implemented=0`/no support; partial compiler ->
  `compiler_prereq=partial` with explicit missing macros; failing compiler ->
  `compiler_prereq=missing`; missing CPU flags -> `cpu_prereq=missing` with
  explicit `cpu_features_missing`; unavailable CPU flags ->
  `cpu_prereq=unknown`, `cpu_features_missing=cpu_flags_unavailable`; fake
  non-x86 `uname` -> host prerequisite missing; missing `V3_PROBE_CC` degrades
  cleanly rc=0; `CC` honored when present and missing `CC` falls back without
  breaking.
- ARM64+Crypto probe: real x64 environment reports placeholder/no Crypto
  codegen; fake ARM64 compiler present and even fake aarch64 host + fake CPU
  Crypto flags + fake compiler still report `crypto_feature_detection=absent`,
  `crypto_codegen=absent`, `implemented=0`, `status=planned/unimplemented`;
  partial/missing compiler handled cleanly.
- RV64 probe: real environment reports target ID/backend/DynASM/JIT feature
  detection absent, `selection_result=EXPECTED-UNIMPLEMENTED`,
  `prereq_status=missing`; fake RV64 compiler and fake riscv64 host + compiler
  still report missing backend and `EXPECTED-UNIMPLEMENTED`; missing compiler
  handled cleanly.
- Shell-injection battery in `V3_PROBE_CC`/`CC` (command separators, command
  substitution, backticks, `sh -c`, `touch`, newline) produced no marker files
  and exited cleanly.
- Minimal PATH without compiler/`timeout`/`uname` still exits 0 with
  `host_arch=unknown` and non-claim outputs; fake compiler preprocessing works
  without `timeout`/`uname`.
- Hanging `V3_PROBE_CC` is bounded by the 10s timeout and degrades to
  `compiler_prereq=missing` (measured ~10s, rc=0).
- Helper/probe commands did not invoke any hook for `make`, `dasc`, `buildvm`,
  `gcc`, `cc`, or `clang`; temp-tree file hash unchanged before/after all helper
  commands and probes.

### 4. Stage A preservation — PASS

| Check | Result |
|---|---|
| `bash v3/scripts/test_platform_policy.sh` | rc=0, `platform policy tests: pass=55 fail=0`, `PLATFORM POLICY TESTS PASSED` (55 PASS lines, 0 FAIL) |
| Isolated clean default x64 build | rc=0, 0 warnings/errors, no ROLLING/version warning |
| Built binary version | `LuaJIT 2.1.1798339842` (numeric relver, not ROLLING) |
| Runtime smoke | `jit.arch == "x64"`, version prefix `LuaJIT 2.1.`, GC64/FFI true, bytecode dump roundtrip, no baseline identifiers |
| Default `crossbuild.sh` | targets `x64 arm64`; x64 full/smoke PASS; arm64 full SKIP (no cross toolchain), static dasc/buildvm PASS; `pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0`; `CROSSBUILD CHECKS PASSED` |
| Explicit `V3_CROSS_TARGETS='x86 mips rv64'` | x86/mips `EXPECTED-REMOVED`, rv64 `EXPECTED-UNIMPLEMENTED`; `pass=0 skip=0 fail=0 expected_removed=2 expected_unimplemented=1`; no PASS/SKIP and no make/dasc/buildvm hooks |
| Explicit `V3_CROSS_TARGETS='rv64'` | `EXPECTED-UNIMPLEMENTED`; `pass=0 skip=0 fail=0 expected_removed=0 expected_unimplemented=1`; no PASS/SKIP/build hooks |
| `matrix.sh` | `matrix: pass=60 skip=3 fail=0`, `MATRIX CHECKS PASSED`; default/noffi/gc64 builds and runtime flag checks PASS |
| `doc_check.sh` | rc=0, `doc_check: failures=0`, `DOC CHECK PASSED` (does not catch the stale Stage A counts above) |

### 5. Workflow and documentation consistency — workflow/candidate docs pass; stale docs fail

PASS:

- `.github/workflows/v3.yml` has exactly 6 jobs:
  `arena-bench`, `build-matrix`, `cross-arch`, `platform-policy`, `sanitizer`,
  `x86_64-gate`.
- `platform-policy` job label is `Experimental platform baseline policy (Stage
  A/C)` and runs `bash v3/scripts/test_platform_policy.sh`.
- `cross-arch` matrix targets are only `x64` and `arm64` with matching
  `gcc-aarch64-linux-gnu`/`qemu-user-static` packages; no obsolete target
  packages, no fake RV64 job.
- Workflow shell syntax checks include `platform_policy.sh` and
  `test_platform_policy.sh`.
- Candidate-owned updated docs `v3/docs/PLATFORM_BASELINE.md`,
  `v3/docs/CI_GATE.md`, and `v3/scripts/README.md` document Stage C, 55 checks,
  `implemented=0`/`planned/unimplemented`, and not #1092 consensus.

FAIL — stale current-state Stage A / 36-only documentation:

| File | Stale evidence |
|---|---|
| `README.md` | Line 38 feature summary says Stage A `36 checks PASS`; lines 86-90 current platform section is Stage A only and line 90 says `test_platform_policy.sh 36/36 PASS`; lines 150-153 Stage A remote validation `36 PASS/0 FAIL`; lines 174-175 `36/36 PASS`; lines 254/287 describe Stage A only; no Stage C/55 mention. |
| `v3/README.md` | Line 47 branch table is Stage A only; line 74 feature matrix says `Current Stage A default: ... policy tests 36/36`; lines 195/237+ describe Stage A only; no Stage C/55 mention. |
| `v3/docs/V3_DESIGN.md` | Line 52 says `当前 Stage A 实测：policy tests **36 PASS**`; line 83 describes Stage A only; no Stage C/55 mention. |
| `v3/docs/V3_STATUS.md` | Line 58 branch table says `36 checks PASS`; line 60 current integration head is Stage A; section 2.16 lines 345-366 Stage A `36 PASS/0 FAIL`; lines 396/517/526 retain 36-check results; lines 613+ gap summary is Stage A only; no Stage C/55 mention. |

Harness failure lines:

- `FAIL README.md current platform section still reports Stage A 36-check count`
- `FAIL README.md not synced with Stage C capability placeholders/55 checks`
- `FAIL v3/README.md feature matrix still says Current Stage A ... policy tests 36/36`
- `FAIL v3/README.md not synced with Stage C capability placeholders/55 checks`
- `FAIL v3/docs/V3_DESIGN.md still says current Stage A policy tests 36 PASS`
- `FAIL v3/docs/V3_DESIGN.md not synced with Stage C capability placeholders/55 checks`
- `FAIL v3/docs/V3_STATUS.md lacks Stage C/55 status (stale Stage A-only status)`

Minor residual wording: `v3/docs/CI_GATE.md:16` and `v3/scripts/README.md:50`
still describe the document's "current code base" as `v3-integ` at `a21c347`
(Stage A merged) while later sections document Stage C branch validation;
this was not separately scored beyond the stale-count failures above.

## Honest gaps and non-claims

- No candidate implementation fixes were made after finding defects; the
  candidate files remain untouched at `f935cd9`.
- No ARM64 or RV64 runtime/QEMU validation was possible or claimed; ARM64 had
  only static dasc/buildvm generation and read-only placeholder probes on x64
  Docker; RV64 has no target ID/backend/DynASM/emitter/assembler/JIT support.
- No Stage B deletion occurred; legacy backend files remain. x64-v3,
  ARM64+Crypto, and RV64 RVA23 remain `implemented=0`; x64 runtime remains the
  legacy GC64 bootstrap (`jit.arch == "x64"`). This work is experimental and
  not #1092 consensus.
- `doc_check.sh` reports 0 failures but does not detect the stale Stage A
  counts in `README.md`/`v3/README.md`/`V3_DESIGN.md`/`V3_STATUS.md`; the
  independent harness adds explicit checks for those.
- No CNB trigger, no push, no `make -C src depend`, and no credentials were
  printed.


## 7. Re-verification after Stage C fixes

The Stage C candidate defects D1/D2 and audit Low #7 were fixed on branch
`v3/platform-baseline-probe-fix` (final HEAD `4b8eaab`; validated code commit
`baa09d3`; base `f935cd9`). The independent harness was copied unchanged except
for updating the hardcoded current policy-test expectation from 55 to 70 and
matching current-doc checks from Stage C/55 to Stage C/70; its historical
source-freeze digest remains scoped to the Stage C branch base (`b7f064a`), so
later slices that change C files must not be used to claim Stage C codegen
freeze.

| Item | Fixed Stage C candidate |
| --- | --- |
| Fix branch / HEAD | `v3/platform-baseline-probe-fix`, `4b8eaab` (code `baa09d3`) |
| Remote workspace | `luajit3_platform_c_fix` (Docker builder via `owbuild.py`) |
| Clean x64 build | rc 0, 0 warnings/errors, `LuaJIT 2.1.1798344039`, `jit.arch=x64` |
| Policy tests | `pass=70 fail=0` (`PLATFORM POLICY TESTS PASSED`) |
| Independent harness | `verify_platform_c: pass=156 fail=0`, `PLATFORM C VERIFICATION PASSED` |
| Default crossbuild | `pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0` |
| Matrix | `pass=60 skip=3 fail=0` |
| doc_check | `failures=0`, `DOC CHECK PASSED` |

Fixes confirmed:

- **D1**: `platform_policy.sh` now validates the 11-field manifest schema
  fail-closed before every command: exact header, non-empty data rows, field
  count, valid statuses, unique ids/arches/capability ids, numeric
  implementation fields, and consistency (`planned_unimplemented` requires both
  implementation fields 0; tampered `implemented=1`/`capability_implemented=1`
  is rejected rather than echoed). `capabilities` lists are derived from the
  manifest. Validation/query paths use bash builtins (no external `awk`/`cut`/
  `sed` dependency), so controlled probe environments with failing/missing
  `awk` still degrade to `cpu_flags_unavailable` cleanly (the initial fix run
  exposed this one failure at 155/1; fixed in `baa09d3` and re-run to 156/0).
- **D2**: current-state docs in `README.md`, `v3/README.md`,
  `v3/docs/V3_DESIGN.md`, `v3/docs/V3_STATUS.md`, `v3/docs/PLATFORM_BASELINE.md`,
  `v3/docs/CI_GATE.md`, and `v3/scripts/README.md` were synchronized to Stage C
  and the current 70-check policy suite; Stage A 36-check and initial Stage C
  55-check records remain historical.
- **Low #7**: default rejection and override-warning checks now cover all
  obsolete targets (`x86 arm ppc mips mips64`) and legacy non-GC64 x64;
  compiler detection uses `${CC:-gcc}` fallback/available compiler rather than
  hardcoding gcc; capabilities output is manifest-derived; malformed/tampered
  manifest negative tests are isolated in temp copies.

Re-verification logs: `/workspace/luajit3/coord/platform_c_fix_logs/`
(`platform_c_fix_verify_final3.log`, `platform_c_fix_policy_final2.log`,
`platform_c_fix_build_final.log`, `platform_c_fix_crossbuild_final.log`,
`platform_c_fix_doc_final2.log`); fix report
`/workspace/luajit3/coord/platform_c_fix.md`.

Remaining honest limits: Stage C remains capability placeholders/probes only
(`x64-v3`/`arm64-crypto`/`rv64-rva23` all `implemented=0`), no backend deletion,
no ARM64/RV64 runtime/QEMU validation, and the harness source-freeze check is
Stage-C-branch-specific (later preload/M3 slices change C files legitimately).

## Stage B post-removal historical annotation (verifier-owned change record)

During independent Stage B verification on candidate
`760fba53946489f50e942a986b14be64e6950a39` (epoch `1798353162`), the Stage C
harness was assessed as expectedly stale for the current tree (it asserts the
pre-Stage-B manifest note "backend files still present until Stage B", the
Stage A+Stage C `src/Makefile` hash, the Stage A source-freeze aggregate, and a
70-check policy-suite count). The historical Stage C candidate FAIL -> fix PASS
record above is unchanged.

Changes made (verifier-owned only):

- `v3/scripts/verify_platform_c.sh`: added a historical-scope header and an
  early Stage B-tree guard (`verify_platform_c: historical Stage C harness ...
  Stage B tree detected ... use v3/scripts/verify_platform_b.sh`, exit 2). The
  historical assertions remain in the file for the Stage C branches; they are
  not presented as current Stage B evidence.
- `v3/docs/PLATFORM_C_PROOF.md`: added this historical-scope note and change
  record; all original Stage C findings, verdicts, counts and artifact hashes
  are preserved verbatim as historical records.

No implementation-owned file was changed. Current Stage B verification
evidence, exact commands, binary hashes, defects and verdict are in
`v3/docs/PLATFORM_B_PROOF.md` and `coord/platform_b_track.md`.
