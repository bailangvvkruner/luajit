# Platform Baseline Stage B — Independent Verification Proof

> **Integrated-tree addendum (base `06c69c17`, docs commit of `ce48013e`):**
> Independent full Stage B re-verification PASS — harness `pass=167 fail=0`,
> `doc_check.sh failures=0`. The historical candidate `a0032a3f` proof
> (`pass=164 fail=0`) is preserved below and in §8.

**Historical candidate verdict: PASS — docs-fix re-verification on candidate
`a0032a3fcaffc4582f6de8d8d2bb32e2e31fd1fb` (`a0032a3f`), independent harness
`pass=164 fail=0`.**

Initial Stage B removal candidate
`760fba53946489f50e942a986b14be64e6950a39` (`760fba53`) FAILED documentation
honesty only (`pass=163 fail=6`, defects B-DOC-1..3); all functional, build,
policy, runtime and sanitizer checks passed then. The implementation owner
fixed the four affected documentation files in docs-only commit `a0032a3f`
(parent `760fba53`), and independent re-verification passed all checks with no
new defects. The initial FAIL record is preserved below.

## 1. Candidate and verification identity

| Item | Value |
|---|---|
| Initial Stage B removal candidate | `760fba53946489f50e942a986b14be64e6950a39` (`760fba53`) |
| Initial candidate branch / subject | `v3/platform-baseline-remove` / `v3: remove obsolete platform backends (Stage B baseline)` |
| Initial candidate author / epoch / base | `bailangvvkg` / `1798353162` / `dab1c711` |
| Docs-fix candidate | `a0032a3fcaffc4582f6de8d8d2bb32e2e31fd1fb` (`a0032a3f`) |
| Docs-fix parent / subject | `760fba53946489f50e942a986b14be64e6950a39` / `docs: qualify historical removed-backend claims after Stage B` |
| Docs-fix author / epoch | `bailangvvkg` / `1798356386` |
| Docs-fix delta | 4 files only: `README.md`, `v3/docs/CI_GATE.md`, `v3/docs/V3_DESIGN.md`, `v3/docs/V3_STATUS.md` (14 insertions, 9 deletions) |
| Verification worktree | `/workspace/luajit3/wt_platform_b_verify` |
| Verification branch | `v3/platform-baseline-remove-verify` (local commits only; verifier artifacts sit on top of `a0032a3f`) |
| Remote builder/workspace | `owbuild.py` → `192.168.10.183`, exclusive workspace `luajit3_verify_platform_b` |
| Remote container root | `/workspace` (clean sync; `.relver` materialized numerically per run) |

Initial run materialized `.relver` to `1798353162`; docs-fix full
re-verification materialized `.relver` to `1798356386`. Both match the commit
epoch passed via `SOURCE_DATE_EPOCH` and `V3_VERIFY_EXPECT_EPOCH`; the tracked
worktree `.relver` remains its source value `$Format:%ct$`. Sync excludes
`.git`, `*.o`, `src/luajit` and `*.a`. No build, link, make or test was run
locally; every remote `sync`/`run` was strictly serial and wrapped in
`timeout N flock /workspace/luajit3/run.lock -c ...`.

Implementation logs under `/workspace/luajit3/coord/` and `platform_b_logs/`
were context only, never proof. All results below came from the verifier's
independent remote runs.

## 2. Protocol and logs

### Initial candidate `760fba53` (FAIL docs-only)

Official remote command (log `06_verify_platform_b.log`):

```sh
timeout 2400 flock /workspace/luajit3/run.lock -c \
 'python3 /home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py run \
    --name luajit3_verify_platform_b -- bash -lc \
    "printf \"%s\\n\" 1798353162 > .relver && cd /workspace && \
     SOURCE_DATE_EPOCH=1798353162 V3_JOBS=8 bash v3/scripts/verify_platform_b.sh"'
```

### Docs-fix candidate `a0032a3f` (PASS)

Worktree brought to candidate docs commit by rebasing the verifier commit onto
`a0032a3f` (`git rebase --onto a0032a3f 760fba53`); no implementation file was
modified by the verifier. Remote full re-verification command (log
`12_verify_a0032a3f_full.log`):

```sh
timeout 2400 flock /workspace/luajit3/run.lock -c \
 'python3 /home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py run \
    --name luajit3_verify_platform_b -- bash -lc \
    "cd /workspace && printf \"%s\\n\" 1798356386 > .relver && \
     SOURCE_DATE_EPOCH=1798356386 V3_VERIFY_EXPECT_EPOCH=1798356386 V3_JOBS=8 \
     bash v3/scripts/verify_platform_b.sh; echo HARNESS_RC=\$?; \
     bash v3/scripts/doc_check.sh; echo DOC_RC=\$?"'
```

The independent harness defaults were updated to docs-fix epoch `1798356386`
(override `V3_VERIFY_EXPECT_EPOCH=1798353162` still reproduces the initial
removal candidate). Logs under `/workspace/luajit3/coord/platform_b_verify_logs/`:

| Log | Scope / result |
|---|---|
| `01_sync.log` | initial clean sync after lock contention cleared: `OWBUILD_SYNC_OK` |
| `02_debug_quick.log`, `04_debug_quick2.log` | harness development quick runs (not acceptance evidence; fixed three harness bugs) |
| `05_sync_official.log` | clean sync before initial official run: `OWBUILD_SYNC_OK` |
| `06_verify_platform_b.log` | initial official full run on `760fba53`: `pass=163 fail=6`, `HARNESS_RC=1`, `PLATFORM B VERIFICATION FAILED` |
| `07_stagec_guard_asan.log` | Stage C historical guard `VERIFY_C_RC=2`; initial ASan/UBSan run: build PASS (24s), 114 test invocations PASS, 2058 recoverable UBSan lines, `ASAN_RC=0` |
| `08_remote_file_inventory.log` | initial post-run inventory: 172 new files, all standard `src/` build outputs; 0 source files missing |
| `09_sync_final.log`, `10_final_doc_quick.log` | initial-tree final proof sync and doc/quick check: `doc_check failures=0`; quick `pass=151 fail=6` (same documentation failures) |
| `11_sync_a0032a3f.log` | clean sync of docs-fix candidate worktree for re-verification: `OWBUILD_SYNC_OK` |
| `12_verify_a0032a3f_full.log` | **docs-fix official full independent re-verification**: `pass=164 fail=0`, `HARNESS_RC=0`, `PLATFORM B VERIFICATION PASSED`; explicit `doc_check.sh`: `failures=0`, `DOC_RC=0` |
| `13_binary_old_epoch_repro.log` | rebuild of docs-fix tree at original epoch `1798353162`: rc=0, 0 warning/error lines, binary SHA-256 `a1be367a8a5000022cc85a4fdad40987d2a53c2026291f6a9002bc9222772050`, version `LuaJIT 2.1.1798353162` |
| `14_sync_final_a0032a3f.log` | final clean sync of the updated proof/harness tree: `OWBUILD_SYNC_OK` |
| `15_final_doc_quick_a0032a3f.log` | final-tree remote `verify_platform_c.sh` guard, `doc_check.sh`, and quick harness after proof update: guard rc=2 historical notice; `doc_check failures=0`; quick harness `pass=152 fail=0`, `QUICK_RC=0` |
| `16_final_verify_tree_a0032a3f.log` | post-commit exact-tree clean sync + guard + `doc_check.sh` + quick harness on this committed proof: guard rc=2 historical notice; `doc_check failures=0`; quick harness `pass=152 fail=0`, `QUICK_RC=0` |

## 3. Initial candidate `760fba53` — functional PASS, docs FAIL (preserved)

The independent harness performs its own 31-file deletion list/family
inventory, digest checks, obsolete-token/identifier scans, manifest schema
negative tests, capability/probe non-claim tests, isolated `make -n` and
preprocessor negative tests, clean build/warning scan, binary hash/version
and runtime smoke, test/v3 invocation accounting, matrix/crossbuild/doc_check/
gate runs, workflow audit, documentation honesty scan and pre/post source-hash
integrity check. It invokes candidate `test_platform_policy.sh` only as one
additional check and asserts exact `pass=72 fail=0`.

Initial results (`06_verify_platform_b.log`):

- Deletion/retention: exactly 31 obsolete files absent; remaining families
  exact (`vm_x64.dasc vm_arm64.dasc`; `lj_target_x86.h lj_target_arm64.h`;
  `lj_emit_x86.h lj_emit_arm64.h`; `lj_asm_x86.h lj_asm_arm64.h`;
  DynASM `dasm_x86.lua dasm_x64.lua dasm_arm64.lua` and
  `dasm_x86.h dasm_proto.h dasm_arm64.h`; disassemblers
  `dis_x86.lua dis_x64.lua dis_arm64.lua dis_arm64be.lua`; console `.bat`
  `msvcbuild.bat nxbuild.bat ps4build.bat ps5build.bat xb1build.bat`).
  Shared x64/x86 + ARM64 files retained and non-empty.
- Digests: `src/Makefile.dep` SHA-256
  `cd8eec10ef6d5c67a3f85d383ef043f7585c6c6d1c326eb6fb06e5f34e6f98e3`
  (`make depend` not run); `src/Makefile` SHA-256
  `f436433c11e59e95d199d27a86f5f594074da11170a96f75894f1fe8395887ac`.
- Obsolete references: no obsolete `LJ_TARGET_*`/SOFTFP macros in
  `src/dynasm/Makefile`; `LUAJIT_ARCH_*` obsolete IDs only in the 5
  `src/Makefile` rejection diagnostics; deleted filenames only in 4 explicit
  diagnostic/comment lines; `buildvm.c` includes only
  `dasm_proto.h`/`dasm_x86.h`/`dasm_arm64.h`; no fake RV64/backend/capability
  identifiers leaked into sources or binary.
- Manifest/policy: 8 rows × 11 fields (3 baseline rows all `implemented=0`,
  `capability_implemented=0`, `planned_unimplemented`; 5 obsolete
  `deprecated_by_policy` rows with Stage B removal wording). Fail-closed
  schema negatives all rejected: truncated 7-field row, comment-only/headerless,
  missing/malformed header, 12-field row, duplicate row, tampered baseline
  `implemented=1`, tampered `capability_implemented=1`, tampered both, tampered
  obsolete `implemented=1`, nonnumeric `implemented`, inconsistent
  `capability_status=implemented`, missing manifest; consistent temp
  `implemented=1` is manifest-derived but rejected by `expect-unimplemented`;
  real manifest unchanged. Helper/probe non-claims and fake/missing compiler
  tests passed. Candidate `test_platform_policy.sh`: `pass=72 fail=0`.
- Target-policy fail-closed: `make -n` and preprocessing reject obsolete
  `x86`, `arm`, `ppc`, `mips`, `mips64`; `LUAJIT_ALLOW_OBSOLETE_TARGET=1`
  (env and make-variable forms) cannot resurrect them; explicit
  `TARGET_LJARCH=<obsolete>` rejected and override cannot bypass; legacy
  non-GC64 x64 rejected via `TARGET_CC=... -DLUAJIT_DISABLE_GC64`,
  `XCFLAGS=-DLUAJIT_DISABLE_GC64` and `TARGET_CFLAGS=-DLUAJIT_DISABLE_GC64`
  with and without override; `TARGET_LJARCH=rv64`/`rv64-rva23` rejected as
  unimplemented capability; `LUAJIT_ARCH_RISCV64`/`RV64` preprocessing fails
  without fake backend; unknown `TARGET_LJARCH`/`LUAJIT_TARGET=99` fail;
  default x64 accepted; direct `lj_arch.h` preprocessing yields `LJ_TARGET_X64`,
  `LJ_TARGET_GC64=1`, `LJ_TARGET_FR2=1`; removed `LUAJIT_ARCH_X86/ARM/PPC`
  selections fail.
- Clean native build `make clean && make -j8`: rc=0, build log 0 warning/error
  lines and no `ROLLING`/version warning; version
  `LuaJIT 2.1.1798353162 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/`;
  binary SHA-256
  `a1be367a8a5000022cc85a4fdad40987d2a53c2026291f6a9002bc9222772050`,
  size `851008` bytes; runtime smoke
  `runtime_smoke_ok version=LuaJIT 2.1.1798353162 arch=x64 gc64=true ffi_64bit=true ffi_gc64=true`.
- `sh test/v3/run.sh`: 56 scripts × 2 = 112 invocations, RC=0, no failures, no
  flakes; the intentional `gc_matrix` finalizer probe output is non-fatal; the
  known intermittent `xi_ssa_m3` trace-build flake was not observed.
- `matrix.sh`: `pass=60 skip=3 fail=0`; `crossbuild.sh` default x64+arm64:
  `pass=4 skip=1 fail=0` (x64 native build+smoke; ARM64 static preprocessor/
  dasc/DynASM/VM generation only via host gcc forced target; full cross-build
  SKIP with no cross compiler/QEMU); explicit obsolete+RV64 accounting with
  and without override: `expected_removed=5 expected_unimplemented=1`, no
  make/gcc/buildvm/PASS/SKIP hooks; `doc_check.sh`: `failures=0`;
  `gate.sh`: `ALL GATE CHECKS PASSED`.
- ASan/UBSan (`07_stagec_guard_asan.log`): static build PASS (24s), 57 files ×
  2 = 114 test invocations PASS, 2058 recoverable UBSan lines, `ASAN_RC=0`;
  selfhost ASan skipped via `V3_ASAN_SKIP_SELFHOST=1`; leak detection off;
  sanitized JIT mcode uninstrumented; `xi_ssa_m3` PASS both modes
  (`ub=47`/`7`) and `xi_ssa_m3_diff` PASS both modes (`ub=32`/`7`).
- Source integrity/residue: all pre-existing candidate files hash-unchanged;
  post-run 172 new files all standard `src/` build outputs (157 `.o`,
  `libluajit.a`, `libluajit.so`, `lj_vm.S`, 12 generated headers/scripts/
  binaries including `host/buildvm`, `host/minilua`, `src/luajit`,
  `src/luajit.h`, `src/jit/vmdef.lua`); 0 missing source files; local worktree
  has no generated binaries/objects.
- Failure was documentation honesty only: six independent assertions across
  four implementation-owned docs (B-DOC-1..3), while `doc_check.sh` still
  reported `failures=0` because its regex set lacks those stale-claim patterns.

### Original B-DOC findings (all now resolved)

1. **B-DOC-1 (2 failed checks) — `v3/docs/CI_GATE.md:73-75`**: claimed an ARM32
   compile-time assertion in `src/lj_dispatch.h` under `LJ_TARGET_ARM`
   verifying `DISPATCH_GL(strempty/tmpbuf/tmptv)` rotated 8-bit offsets, but
   `760fba53` deleted 95 MIPS/ARM lines from `src/lj_dispatch.h` (alignment
   padding and assertion gone).
2. **B-DOC-2 (1 failed check) — `v3/docs/V3_DESIGN.md:54`**: current Tooling
   row still listed `ARM dispatch padding 静态断言` after Stage B removed it.
3. **B-DOC-3 (3 failed checks)** — unqualified removed-backend/x86-32 claims:
   - `README.md:138-139`: `x86-32 multilib 运行验证` and non-x64 backend fix
     stated as current;
   - `v3/docs/V3_STATUS.md:82-83`: `x86-32 多库运行期验证通过` and coverage of
     `x86/ARM/ARM64/MIPS/MIPS64/PPC` unqualified;
   - `v3/docs/V3_STATUS.md:97-98`: `BC_IDIV`/`BC_COMPOUND`/`BC_VARGT`
     implemented for `x86/ARM/ARM64/MIPS/MIPS64/PPC` DynASM backends
     unqualified.

## 4. Docs-fix candidate `a0032a3f` — re-verification PASS

### 4.1 Docs-only delta and code identity

Independent local git checks:

```text
git diff --name-status 760fba53 a0032a3f
M  README.md
M  v3/docs/CI_GATE.md
M  v3/docs/V3_DESIGN.md
M  v3/docs/V3_STATUS.md

git diff --quiet 760fba53 a0032a3f -- . \
  ':(exclude)README.md' ':(exclude)v3/docs/CI_GATE.md' \
  ':(exclude)v3/docs/V3_DESIGN.md' ':(exclude)v3/docs/V3_STATUS.md'
# NON_DOC_DIFF_RC=0 (no non-doc difference)
```

Key code/policy hashes are identical at `760fba53` and `a0032a3f`:
`src/Makefile` `f436433c...`, `src/Makefile.dep` `cd8eec10...`,
`v3/platform_baseline.tsv` `0c125cd8...`, `v3/scripts/platform_policy.sh`
`37b646ed...`, `v3/scripts/test_platform_policy.sh` `148b0f84...`.

The docs-fix full harness build at docs epoch `1798356386` produced version
`LuaJIT 2.1.1798356386` and binary SHA-256
`6f4c2dc9227c58d1d54c9b500b6ac39d37666a61f8aa9337d32d4c580dcf015e`;
the binary hash differs from the initial `a1be367a...` only because the
embedded release-version epoch changed. Rebuilding the docs-fix tree at the
original epoch `1798353162` (`13_binary_old_epoch_repro.log`) produced rc=0,
0 warning/error lines, version `LuaJIT 2.1.1798353162` and binary SHA-256
`a1be367a8a5000022cc85a4fdad40987d2a53c2026291f6a9002bc9222772050`,
byte-identical to the initial candidate's verified binary.

### 4.2 B-DOC-1..3 resolution and no doc regressions

- B-DOC-1: `v3/docs/CI_GATE.md` now says historical Stage A/C-era ARM32
  dispatch-padding compile-time assertions were removed with obsolete backends
  in Stage B, and current `src/lj_dispatch.h` retains only the x64/ARM64 shared
  dispatch layout (covered by matrix/crossbuild/native tests).
- B-DOC-2: `v3/docs/V3_DESIGN.md:54` now records the historical ARM32 dispatch
  padding assertion as removed with obsolete backends in Stage B.
- B-DOC-3: `README.md:139` and `v3/docs/V3_STATUS.md` now explicitly mark the
  pre-Stage-B removed-backend/x86-32 work as historical and state the current
  Stage B tree retains only x64 GC64 + arm64 source/static generation and
  rejects obsolete targets. No unqualified stale old-support claims remain.
- Independent stale-pattern check on the four docs returned absent for all six
  previously failing patterns; harness section 4 passed
  `PASS no stale ARM32 assertion / x86-32 multilib / removed-backend support claims found`.
- `doc_check.sh` passed in the full run and explicitly afterward:
  `doc_check: failures=0`, `DOC CHECK PASSED`, `DOC_RC=0`.
- Boundary non-claims, doc/install page and workflow checks passed again in
  full harness: exactly 6 workflow jobs including `platform-policy`/sanitizer,
  cross-arch matrix x64/arm64 only, no fake RV64 job, install page notes Stage B
  removal and x64/arm64 only, and key docs maintain not #1092/not upstream/
  `implemented=0`/no ARM64/RV64 runtime validation wording.

### 4.3 Full independent re-verification evidence (`12_verify_a0032a3f_full.log`)

- Harness summary: `verify_platform_b: pass=164 fail=0`,
  `PLATFORM B VERIFICATION PASSED`, `HARNESS_RC=0`.
- Explicit post-harness `bash v3/scripts/doc_check.sh`: `DOC_RC=0`.
- `.relver` materialized numeric `1798356386`; source epoch matches
  `EXPECTED_EPOCH`; `source_relver=1798356386 relver_file=1798356386
  expected_epoch=1798356386`.
- Deletion/retention/digest/obsolete-reference checks all repeated PASS
  (`src/Makefile.dep` and `src/Makefile` hashes unchanged; 31 obsolete files
  absent; retained families exact; no fake RV64/capability leaks).
- Manifest schema/probe/helper checks and target policy negatives all repeated
  PASS: candidate `test_platform_policy.sh` reproduced `pass=72 fail=0`; all
  obsolete/legacy/RV64/unknown/override make and preprocessing negatives passed;
  real manifest unchanged.
- Clean remote build `make clean && make -j8`: rc=0, 0 warning/error lines,
  no `ROLLING`/version warning; version output
  `LuaJIT 2.1.1798356386 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/`;
  binary SHA-256 `6f4c2dc9227c58d1d54c9b500b6ac39d37666a61f8aa9337d32d4c580dcf015e`;
  runtime smoke
  `runtime_smoke_ok version=LuaJIT 2.1.1798356386 arch=x64 gc64=true ffi_64bit=true ffi_gc64=true`
  plus `jit.arch=x64`/dump roundtrip pass.
- `sh test/v3/run.sh`: 56 scripts × 2 = 112 invocations, RC=0, no failures, no
  flakes. `matrix.sh`: `pass=60 skip=3 fail=0`. `crossbuild.sh` default
  x64+arm64: `pass=4 skip=1 fail=0` (ARM64 static only, no runtime claim);
  explicit obsolete+RV64 with and without override: `expected_removed=5
  expected_unimplemented=1`, no make/gcc/buildvm/PASS/SKIP. `doc_check.sh`:
  `failures=0`. `gate.sh`: `ALL GATE CHECKS PASSED`.
- Source integrity: `PASS all pre-existing candidate files unchanged by
  verification harness`; local worktree has no generated binaries/objects.
- Stage C historical guard/proof checks in harness passed
  (`PASS Stage C harness/proof marked historical Stage B-aware while preserving
  FAIL->fix PASS record`); final-tree log 15 also independently observed
  `VERIFY_C_RC=2` historical notice from `verify_platform_c.sh` on the updated
  tree. Original Stage C candidate FAIL→fix PASS record preserved verbatim.
- Final-tree log 15 quick harness after proof update: `pass=152 fail=0`,
  `doc_check failures=0`, guard `VERIFY_C_RC=2`.

## 5. Defects and disposition

- B-DOC-1..3: **RESOLVED** by docs-only commit `a0032a3f`; independently
  re-verified with full harness `pass=164 fail=0` and explicit
  `doc_check.sh failures=0`.
- New defects: **none**.
- Residual functional/build/policy defects: **none found**.
- Final verdict: **PASS on `a0032a3f`**; initial `760fba53` doc-only FAIL is
  retained as history. No implementation-owned files were modified by the
  verifier.

## 6. Verifier-owned edits and ownership

Repository (verifier-owned only, committed on local verify branch on top of
`a0032a3f`):

- `v3/scripts/verify_platform_b.sh` (independent harness; docs-fix candidate
  identity/default epoch `1798356386`, initial epoch override supported);
- `v3/docs/PLATFORM_B_PROOF.md` (this proof, updated with initial FAIL and
  docs-fix PASS re-verification);
- `v3/scripts/verify_platform_c.sh` (historical header + Stage B guard, kept
  intact across rebase);
- `v3/docs/PLATFORM_C_PROOF.md` (historical scope note/change record, kept
  intact; original Stage C FAIL→fix PASS record preserved verbatim).

Outside candidate tree: `/workspace/luajit3/coord/platform_b_track.md` and
`/workspace/luajit3/coord/platform_b_verify_logs/*`.

Edits NOT made: `v3/platform_baseline.tsv`, `v3/scripts/platform_policy.sh`,
`v3/scripts/test_platform_policy.sh`, production `src/` C/H/DynASM/VM/JIT
files, `src/Makefile.dep`, build/test scripts/workflow, and all
implementation-owned docs (the four docs are modified only by candidate commit
`a0032a3f`, not by the verifier).

No remote publication was performed; local branch commits only.

## 7. Honest limits

- Remote host is native x86-64 Linux; ARM64 was validated only by static
  preprocessor/DynASM/VM generation with host gcc forced target; no ARM64/RV64
  runtime/QEMU validation is claimed.
- ASan/UBSan was run independently on `760fba53` (`07_stagec_guard_asan.log`:
  114 PASS, 2058 recoverable UBSan lines, `ASAN_RC=0`) and was not rerun after
  the docs-only `a0032a3f` change; non-doc tree diff is empty and old-epoch
  rebuild reproduces the exact verified binary SHA, so prior sanitizer evidence
  applies to identical code. Selfhost ASan was skipped, leak detection was off,
  sanitized JIT mcode is uninstrumented, and recoverable UBSan diagnostics are
  tolerated.
- Remote sync excludes `.git`; per-run numeric `.relver` materialization is
  required for version generation, and file-level delta evidence uses the local
  git objects at `760fba53`/`a0032a3f`.
- `crossbuild.sh` ARM64 static fallback is best-effort host-gcc preprocessing,
  not an ARM64 compiler/runtime test.
- `doc_check.sh` is not exhaustive; the independent stale-claim checks
  specifically cover the B-DOC-1..3 patterns and passed after `a0032a3f`.
- A known intermittent `xi_ssa_m3` trace-build flake was not observed in either
  full run; absence in these runs is not proof it cannot recur.
- Full harness log 12 ran on the docs-fix candidate with the updated harness
  and the pre-update proof file; final-tree logs 15/16 recheck
  `verify_platform_c.sh` guard (`rc=2`), `doc_check.sh` (`failures=0`) and the
  quick harness (`pass=152 fail=0`) after proof updates, with log 16 run on the
  exact committed proof tree. The full functional evidence remains the
  `12_verify_a0032a3f_full.log` run on the identical non-proof tree.

## 8. Final integrated-tree Stage B re-verification (`06c69c17`, docs-only on `ce48013e`)

**Verdict: PASS — independent harness `pass=167 fail=0` (`HARNESS_RC=0`),
explicit `doc_check.sh failures=0` (`DOC_RC=0`); no new Stage B defect and
historical `a0032a3f` 164/0 record preserved above.**

### 8.1 Base and worktree

- New worktree `/workspace/luajit3/wt_platform_b_verify_integ` on new branch
  `v3/platform-baseline-remove-verify-integ`; verifier artifacts committed
  locally only on top of the integrated base.
- Base commit initially created from `ce48013e1eaf53cce7438d8a7a67c4a3eb74ff50`;
  after lead update, branch reset to final integrated docs commit
  `06c69c17c2f93acb204656907dd631d4eec52b41` (`06c69c17`, epoch `1798360141`),
  parent `ce48013e`, message `docs: record final Stage B+M4 integrated
  verification and verifier-owned harnesses`.
- `ce48013e` integration contents: Stage B `a0032a3f` + XI-SSA M4 implementation
  `7b0264f5` and verifier `9ccbe1e3` (merges `5014e03e`/`e536eae3`) + audit
  fixes (`src/Makefile.dep` `lj_xi.o`/`ljamalg.o` deps, `UNUSED(pt)` no-JIT
  branch, `doc_check.sh` fail-closed/Stage B guards). `ce48013e..06c69c17`
  changes only 6 documentation files (193 insertions, 101 deletions); code and
  policy hashes are unchanged.
- Exclusive remote workspace: `luajit3_verify_platform_b_integ` (never used
  legacy `luajit3_core`/other workspaces); clean sync with
  `--clean --exclude .git --exclude '*.o' --exclude src/luajit --exclude '*.a'`.
- Numeric `.relver` materialized to `1798360141` (epoch from
  `git show -s --format=%ct HEAD` of the base; remote container has no `.git`
  because sync excludes it); `SOURCE_DATE_EPOCH=1798360141` and
  `V3_VERIFY_EXPECT_EPOCH=1798360141` used for the run.

### 8.2 Harness adaptations for the integrated tree (no weakening)

`v3/scripts/verify_platform_b.sh` was updated as verifier-owned code; all
fail-closed checks for 31 deletions, obsolete targets/backends/files, manifest
schema, policy override rejection, crossbuild/test accounting, docs honesty,
workflow audit, Stage C historical guard and source integrity were retained:

- Default expected epoch changed to integrated `1798360141` (header updated);
  `V3_VERIFY_EXPECT_EPOCH` override still supports historical candidate trees.
- `src/Makefile.dep` expected SHA-256 updated to integrated audit-fixed
  `f530bd75a36351809a906866ac10982fddcef80cd7488fd1cf4a43cb4ec62454`; in
  addition to the exact hash, the harness now explicitly verifies the
  audit-added `lj_xi.o` dependencies (`lj_trace.h`, `lj_jit.h`, `lj_dispatch.h`,
  `lj_traceerr.h`) and `ljamalg.o` dependency `lj_xi_ser.c`, plus matching
  source includes in `src/lj_xi.c` and `src/ljamalg.c`. `src/Makefile` hash
  remains the expected `f436433c...` Stage B value.
- Current tree inventory is asserted fail-closed: `test/v3` **58** scripts,
  **12** XI tests including `xi_ssa_m4.lua` and `xi_ssa_m4_diff.lua`.
- `sh test/v3/run.sh` expected **58 scripts ×2 = 116 invocations**, RC=0, 0 FAIL
  (dynamic count variables cross-checked against exact current values).
- `doc_check.sh` check now also requires exact dynamic counts
  `scripts=58 xi=12 quick=56` and `ASan selector files=59 invocations=118`, the
  Stage B stale removed-backend guards, root README guard and M3-only message
  guard PASS lines, and a fail-closed status. Separate harness checks confirm
  `doc_check.sh` retains the `awk` fail-closed guard and Stage B/M3 stale-doc
  guards.
- Root/v3 README non-claim check accepts the equivalent current Chinese wording
  `不是上游 #1092 共识` alongside `非上游 #1092 共识`; other non-claim checks
  unchanged. This adaptation fixed one verifier-owned stale wording assertion
  on the integrated docs (see logs 18/20), not a candidate defect.
- Clean-synced tree pre-build checks resolved the lead-observed residue issues:
  0 generated artifacts pre-existed, deleted-file reference count was exactly 4
  (generated `src/lj_vm.S` absent pre-build), and all 31 obsolete files were
  absent.

### 8.3 Commands and logs

Logs under `/workspace/luajit3/coord/platform_b_verify_logs/` (new numbered
integrated logs; historical candidate logs 01–16 preserved):

| Log | Scope / result |
|---|---|
| `17_sync_integ_06c69c17.log` | clean sync for integrated workspace: `OWBUILD_SYNC_OK` |
| `18_integ_quick_doc_06c69c17.log` | initial quick check: `doc_check failures=0`; quick harness `pass=154 fail=1` due verifier-owned root README wording check (candidate docs use `不是上游 #1092 共识`) |
| `19_sync_integ_harness2.log` | clean sync after harness equivalence fix: `OWBUILD_SYNC_OK` |
| `20_integ_quick_doc_06c69c17.log` | quick re-check: `doc_check failures=0`; quick harness `pass=155 fail=0`, `QUICK_RC=0` |
| `21_sync_integ_full_06c69c17.log` | clean sync immediately before full run: `OWBUILD_SYNC_OK` |
| `22_integ_full_06c69c17.log` | **official full independent harness + explicit doc_check**: `pass=167 fail=0`, `PLATFORM B VERIFICATION PASSED`, `HARNESS_RC=0`; `doc_check: failures=0`, `DOC_CHECK PASSED`, `DOC_RC=0` |

Full run command (remote command itself executed inside container with `cd
/workspace && printf ... > .relver && SOURCE_DATE_EPOCH=1798360141
V3_VERIFY_EXPECT_EPOCH=1798360141 V3_JOBS=8 bash
v3/scripts/verify_platform_b.sh; echo HARNESS_RC=$?; bash
v3/scripts/doc_check.sh; echo DOC_RC=$?`, wrapped locally in `timeout 2400
flock /workspace/luajit3/run.lock -c ...`).

### 8.4 Independent results on integrated tree (`22_integ_full_06c69c17.log`)

- Harness: `verify_platform_b: pass=167 fail=0`,
  `PLATFORM B VERIFICATION PASSED`, `HARNESS_RC=0`; explicit
  `bash v3/scripts/doc_check.sh`: `failures=0`, `DOC CHECK PASSED`,
  `DOC_RC=0`.
- Stage B deletion/retention: all 31 obsolete files absent; retained families
  exact (`vm_arm64.dasc`/`vm_x64.dasc`; x86/arm64 target/emit/asm; DynASM
  x86/x64/arm64+proto; disassemblers x86/x64/arm64/arm64be; console `.bat`
  five allowed); shared x64/x86+ARM64 files retained/non-empty.
- Hashes/audit:
  - `src/Makefile.dep` = `f530bd75a36351809a906866ac10982fddcef80cd7488fd1cf4a43cb4ec62454`
    with audit-added `lj_xi.o` (`lj_trace.h`/`lj_jit.h`/`lj_dispatch.h`/
    `lj_traceerr.h`) and `ljamalg.o` (`lj_xi_ser.c`) deps verified;
  - `src/Makefile` = `f436433c11e59e95d199d27a86f5f594074da11170a96f75894f1fe8395887ac`;
  - manifest hash unchanged `0c125cd8...`; policy scripts unchanged.
- Fail-closed audits: no obsolete `LJ_TARGET_*`/SOFTFP macros in
  `src/dynasm/Makefile`; obsolete `LUAJIT_ARCH_*` only in 5 Makefile rejection
  diagnostics; deleted filenames only in 4 explicit diagnostic/comment lines;
  no fake RV64/backend/capability leak; `host/buildvm.c` includes only
  proto+x86+arm64; root `FILES_JITLIB`/`bcsave.lua` map_arch trimmed; generated
  build residue absent pre-build; source integrity all pre-existing files
  unchanged after run.
- Manifest/policy: 8 rows × 11 fields; baseline 3 rows `implemented=0` /
  `capability_implemented=0`; 5 obsolete rows `deprecated_by_policy`; all
  schema negative tests fail closed; helper/probe read-only/no mutation;
  candidate `test_platform_policy.sh` reproduced `pass=72 fail=0`; all
  obsolete/legacy non-GC64 x64/RV64/unknown/override make and preprocessor
  negative tests passed.
- Clean native x64 build (`make clean && make -j8`): rc=0, 0 warning/error
  lines, no `ROLLING`/version warning; version
  `LuaJIT 2.1.1798360141 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/`;
  native binary SHA-256
  `5495a9675e73dc22198210f6e52cb9810c55e0bca981a0316e0ce0dfb28b038d`,
  size `867392` bytes. (Lead's `ce48013e` build at epoch `1798359117` reported
  binary SHA-256 `77b9f53e...10b3`; `06c69c17` is docs-only, and the binary
  embeds the release-version epoch, so SHA differs solely with that epoch.)
  Runtime smoke:
  `runtime_smoke_ok version=LuaJIT 2.1.1798360141 arch=x64 gc64=true ffi_64bit=true ffi_gc64=true`
  plus `jit.arch=x64`/dump roundtrip pass.
- `sh test/v3/run.sh`: 58 scripts (xi 12) ×2 = 116 invocations, RC=0, 0 FAIL,
  no flakes (including M4/M3 updated diffs).
- `matrix.sh`: `pass=60 skip=3 fail=0`; `crossbuild.sh` default x64+arm64:
  `pass=4 skip=1 fail=0` (ARM64 static generation only, full cross-build SKIP,
  no runtime claim); explicit obsolete+RV64 with/without override:
  `expected_removed=5 expected_unimplemented=1`, no make/gcc/buildvm/PASS/SKIP.
- `doc_check.sh`: `failures=0`, dynamic counts 58 scripts / xi 12 / quick 56 /
  ASan 59×2=118, Stage B stale-removed-backend guards PASS, root README
  obsolete-runtime guard PASS, M3-only message guard PASS.
- `gate.sh`: `ALL GATE CHECKS PASSED` (selfhost, v3 JIT tests, test/v3,
  docs). Workflow audit unchanged: exactly 6 jobs incl. `platform-policy`/
  sanitizer; cross-arch x64/arm64 only; no fake RV64 job; install/doc non-claim
  checks pass.
- Stage C historical mark: `verify_platform_c.sh`/`PLATFORM_C_PROOF.md`
  retained (guard still historical Stage B-aware, original FAIL→fix PASS record
  preserved).
- No new defects found; no implementation-owned file was modified by the
  verifier. ASan/UBSan was not rerun in this integrated pass (per efficiency
  instruction; lead's remote `ce48013e` ASan 59×2=118 result is recorded in
  integrated docs as context, not independent Stage B verifier evidence).

### 8.5 Integrated limits and residual risks

- Remote execution host remains x86-64; ARM64 remains static preprocessor/
  DynASM/VM generation only, no ARM64/RV64 runtime/QEMU validation.
- ASan/UBSan was not independently rerun on the integrated M4/audit tree in
  this pass; earlier sanitizer proof covered pre-M4 code. The lead-reported
  integrated ASan 59×2 PASS remains context only.
- Full integration includes M4 code (`src/lj_xi*.c/h`, `test/v3/xi_ssa_m4*`),
  which is outside the Stage B deletion/policy scope; Stage B harness executed
  the full test/v3 suite including M4 tests and doc_check but did not perform a
  dedicated M4 proof.
- `21_sync_integ_full_06c69c17.log` and `22_integ_full_06c69c17.log` are the
  evidence for the clean-synced full run; logs 17–20 document sync/quick
  iterations and the verifier-only wording fix.
