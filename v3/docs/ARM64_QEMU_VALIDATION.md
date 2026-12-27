# ARM64 QEMU runtime validation and fixes

## Scope

This document records the first **runtime** validation of the retained
provisional ARM64 backend (`src/vm_arm64.dasc`) on the remote Docker build
machine (`192.168.10.183`) using user-mode QEMU. It is a validation of the
existing Stage B-retained ARM64 files plus the v3/XI-SSA tree on ARM64; it is
**not** an implementation of the planned `arm64-crypto` baseline backend
(manifest still `implemented=0`, no ARM64 CPU feature detection or Crypto
instruction selection), and it does not validate RV64 (still
`EXPECTED-UNIMPLEMENTED`). QEMU user-mode execution is not physical ARM64
hardware validation.

The work was done on branch `v3/qemu-arm64-runtime` (based on `v3-integ`
`9990ca23`), code/test fix commit `f6fbcfe1`, plus this document and the
related status updates. A post-QEMU audit follow-up on branch
`v3/qemu-arm64-audit-fix` (based on `v3-integ` `267875c6`) added code/test
commit `978b810b` for dual-number XI constant materialization (details below;
validated on the fresh ARM64 QEMU build with epoch `1798368240`). All
builds/tests ran inside remote Docker containers created from
`owbuild-builder:bookworm` with workspaces
`/data/openwrt-build/workspaces/luajit3_qemu_arm64` (initial) and
`/data/openwrt-build/workspaces/luajit3_qemu_arm64_fix` (follow-up); no local
compilation was performed and all remote commands were wrapped in serial
`flock` with `timeout` applied inside the remote shell.

## Environment and build

Remote container `lj3-qemu-arm64` (Debian 12 bookworm builder image) had:

- `qemu-user-static` 7.2 (`qemu-aarch64-static`);
- `gcc-aarch64-linux-gnu` / `libc6-dev-arm64-cross` (aarch64 cross compiler
  with sysroot `/usr/aarch64-linux-gnu`).

The source tree was synced cleanly (no prior build objects or stale test files)
and `src/luajit` was built with an explicit numeric `.relver` (`1798360813`):

```sh
make clean
make BUILDMODE=static TARGET_SYS=Linux HOST_CC=gcc \
  CROSS=aarch64-linux-gnu- TARGET_STRIP=:
```

Result: clean build RC=0 with **0 warnings / 0 errors**,
`LuaJIT 2.1.1798360813`, 64-bit AArch64 ELF, SHA-256
`058dc859edcf4edee2d8080d12363335666a9fb0d42dd86dd356435ff4cda5dd`
(unstripped build; `TARGET_STRIP=:`). The QEMU wrapper used for tests was:

```sh
#!/bin/sh
exec qemu-aarch64-static -L /usr/aarch64-linux-gnu /workspace/src/luajit "$@"
```

## Results

- `crossbuild.sh` with the cross toolchain installed (earlier run):
  **pass=4 skip=0 fail=0** — x64 native full+smoke PASS, ARM64 cross full
  build+QEMU smoke PASS (previously the default environment without the
  cross toolchain reported `pass=4 skip=1 fail=0`; the static-only arm64
  result is unchanged honest behavior when the toolchain is absent).
- ARM64 QEMU smoke: `arch=arm64 os=Linux jit=true xi_selftest=true`,
  `sum=500500`, `traces=7`, RC=0.
- Full `test/v3/run.sh` under QEMU with `LUAJIT=/tmp/qemu-luajit` on the clean
  tree (`test/v3/*.lua` = **58** scripts, 12 XI scripts): **116/116 calls
  RC=0**, zero FAIL. This includes both default (JIT) and `-joff` modes,
  `ctfe_core.lua` (including hook-dispatched compound/`//` guest ops),
  `gc_matrix.lua`, FFI bitop/128-bit syntax tests, serializer tests, and all
  XI-SSA tests. Key differential counts in both modes:
  M0 `13410`, M1 `8442`, M2 `5262`, preload `1131`, M3 `918`, M4 `2046`
  (all failures=0).
- Clean x64 regression check on the same tree (separate copy inside the
  builder container, x64 native build with the same `.relver`): clean build
  RC=0, 0 warnings/0 errors, `LuaJIT 2.1.1798360813`, SHA-256
  `c60c2d1c4b587f4943f285be1efef0b8fd77d47c8f863559fd90ed583f856331`;
  `test/v3/run.sh` **116/116 RC=0** with the same differential counts. This
  verifies that the shared dispatch/meta changes and the ARM64-guarded XI
  arithmetic/test branches do not regress single-number x64 behavior.
- The existing Stage B/M4 integrated proofs and independent harnesses remain as
  recorded in `PLATFORM_B_PROOF.md` / `XI_SSA_M4_PROOF.md`; they describe their
  historical validation commits (x64 only at that time). This document records
  the later ARM64 QEMU validation; RV64 remains untested. The M4 differential
  and source/docs audit (`v3/verify_m4/source_docs_audit.sh`, 69 checks) were
  re-run on a temporary copy of this integrated tree with integrated hashes
  (including the post-M4 ARM64 `src/lj_xi.c` hash
  `a0b86bc515d8589616c24b06b16a407a5452d9b455b690e749f69cae57b08035`); the
  committed candidate audit script is unchanged and retains its historical
  candidate-pinned hashes, as documented by the integrated M4 re-verification.
  That 69-check temporary-copy run predates the later `978b810b` follow-up
  (which changes `src/lj_xi.c`); it was not re-run after that change. The
  follow-up is covered by clean ARM64/x64 builds, the full `run.sh`, mixed
  integer/constant tests and all M0-M4/preload differentials; the committed
  source/docs audit script remains historical/candidate-pinned.
- **Post-QEMU audit follow-up (`978b810b`, branch `v3/qemu-arm64-audit-fix`)**:
  a read-only audit found that XI lowering stores all numeric constants as
  `XI_C_NUM` doubles and `xi_set_const()` always materialized them with
  `setnumV()`. On dual-number ARM64, integral int32 proto constants are
  integer TValues, so expressions with an integer variable and an integral
  constant (for example `a * -1` with `a = 0`) differed in subtype/sign of
  zero even though both-int operands worked. `978b810b` materializes
  `XI_C_NUM` constants as int32 TValues under `#if LJ_DUALNUM` when they pass
  `lj_num2int_check` and are not `+-0` (matching the dual-number parser/proto
  normalization), and adds mixed integer/constant differential coverage to
  `test/v3/xi_ssa_m0.lua`. Fresh ARM64 QEMU validation at epoch `1798368240`:
  clean cross build RC=0, 0 warnings/0 errors, `LuaJIT 2.1.1798368240`,
  AArch64 ELF SHA-256
  `94fbf6beb98ee83fd048b034c096d670d67f04abd2ee5759039c5137c8903e46`;
  `test/v3/xi_ssa_m0.lua` PASS in JIT and `-joff` modes; full
  `test/v3/run.sh` **58 scripts ×2 = 116 calls RC=0 / 0 FAIL** with the same
  differential counts (M0 `13410`, M1 `8442`, M2 `5262`, preload `1131`,
  M3 `918`, M4 `2046`). Logs:
  `qemu_arm64_91_audit_fix_build.log`,
  `qemu_arm64_92_audit_fix_runsh.log`.

## Final integrated-tree checks (lead re-check)

After the ARM64 code/test fixes and doc/harness updates were in place, the
following final checks were run on the synced tree:

- x64 native clean build (epoch `1798365774`, isolated copy in the QEMU
  container): 0 warnings/errors, `LuaJIT 2.1.1798365774`, binary SHA-256
  `297b0e68b2b1241bbd68f1eb68452778c01d7cb1b31ff339383ee23061c36e64` (size
  867392), `test/v3/run.sh` **116/116 RC=0**, `v3/verify_m4/trace_audit.lua`
  **1343 checks / 0 fail**, M4 source/docs audit (integrated-hash temporary
  copy) **69 checks / 0 fail**, `doc_check.sh` failures=0,
  `test_platform_policy.sh` **72/0**, and `crossbuild.sh` with the cross
  toolchain present **pass=4 skip=0 fail=0**.
- The Stage B integrated verifier harness `v3/scripts/verify_platform_b.sh`
  (its documentation-honesty checks were rebased to require truthful ARM64
  QEMU evidence plus remaining RV64/arm64-crypto non-claims; technical build,
  runtime, policy, matrix, crossbuild and gate checks were not relaxed) was
  run in a clean one-off `owbuild-builder:bookworm` container (no cross
  compiler/QEMU installed) on the final synced tree with epoch `1798365774`
  (`.relver`, `SOURCE_DATE_EPOCH` and `V3_VERIFY_EXPECT_EPOCH` overridden):
  **pass=167 fail=0**, including clean build 0 warnings/errors, `run.sh` 116
  calls, matrix 60/3/0, crossbuild default 4/1/0 (arm64 static only without
  toolchain), `doc_check.sh` 0 failures and full `gate.sh` (selfhost + v3 JIT +
  test/v3 + docs) PASS. This is a lead re-run using the verifier harness; the
  historical independent integrated verification remains recorded in
  `PLATFORM_B_PROOF.md` §8. The isolated one-off container exited and was
  removed. The harness default expected epoch remains the historical
  integrated snapshot `1798360141`; running it on this later tree requires
  materializing `.relver` and setting `SOURCE_DATE_EPOCH` plus
  `V3_VERIFY_EXPECT_EPOCH` to the tree's epoch (for the 1798365774 re-run and
  the follow-up fix run below, the epoch override was passed explicitly; the
  harness header documents this).
- The follow-up audit-fix tree (docs/scripts updated, source/test at
  `978b810b`) was re-checked with the same harness in a clean one-off
  `owbuild-builder:bookworm` container using `.relver=1798368240`,
  `SOURCE_DATE_EPOCH=1798368240` and
  `V3_VERIFY_EXPECT_EPOCH=1798368240`: **pass=167 fail=0**, with clean x64
  build 0 warnings/errors, `LuaJIT 2.1.1798368240`, binary SHA-256
  `2cbe3c1b65bb32cc1a200a298d6f9807a697117632510beefcb07f2c369b295d`,
  `run.sh` 58×2=116 RC=0, policy 72/0, matrix 60/3/0, crossbuild default
  4/1/0, `doc_check.sh` 0 failures and gate PASS (log
  `qemu_arm64_93_audit_fix_verifyb_x64.log`).
- Logs: `/workspace/luajit3/coord/qemu_arm64_88_x64_final_checks.log`,
  `/workspace/luajit3/coord/qemu_arm64_89_verifyb_x64.log`.

## Defects found and fixed on ARM64

All fixes are confined to `f6fbcfe1` and the post-QEMU audit follow-up
`978b810b` (plus docs/script/status updates):

1. **Appended extended normal opcode dispatch ranges** (`src/lj_dispatch.c`,
   `src/lj_dispatch.h`). Stage B/earlier non-x64 work appended
   `BC_IDIV`/`BC_COMPOUND`/`BC_VARGT` after `BC_FUNCF`; they are normal
   opcodes (`bc_isnormal`) but numerically above the function-header range.
   `GG_LEN_SDISP` still ended at `BC_FUNCF`, leaving their static dispatch
   slots uninitialized and letting INS/call-hook fill loops mis-handle them
   (for example, a `debug.sethook(..., "c", 100)` call hook plus `//`
   crashed or returned a wrong result). Fixed by making the static dispatch
   window cover `BC__MAX` normal slots and splitting call-hook updates into
   `[BC_FUNCF, BC_IDIV)` function/header fast-function slots and
   `[BC__MAX, GG_LEN_DDISP)` ASM fast-function pseudo-opcodes. Bytecode
   format/opcode numbers were unchanged, but `GG_LEN_SDISP`/`GG_LEN_DISP` (and
   therefore the dispatch table size / `GG_State` layout after the dispatch
   arrays) increased by three entries; this intentional dispatch-layout change
   matches the x64 VM's existing `BC_FUNCF`/`BC_IDIV`/`BC__MAX` handling.
2. **ARM64 trace-exit hook dispatch stale `TMP1`** (`src/vm_arm64.dasc`,
   `vm_exit_interp` hotcall/ins-hook block). After normal trace exit while a
   debug hook was active, the ARM64 block jumped to the normal dispatch path
   using a stale `TMP1` register; `TMP1` was first computed from the old `INS`
   word only at a later point. This caused unpredictable loop/call crashes
   with JIT + count/call hooks (for example `ctfe_core.lua` after trace 2/3
   stitch). Fixed by computing `TMP1 = GL + (INS & 0xff)<<3` before the
   header checks and loading the dynamic dispatch slot from
   `[TMP1, #GG_G2DISP]` at the normal re-dispatch label.
3. **Dual-number FFI bitop operands** (`src/lj_meta.c`). ARM64 uses
   `LJ_DUALNUM=1` (`LJ_ARCH_NUMMODE == LJ_NUMMODE_DUAL`); integral TValues are
   `TValue/int` and `numV()` is invalid for them. `meta_bitop_aux()` used
   `numV(rb)`/`numV(rc)` on Lua-number operands, so `ffi.new("uint64_t", 1)
   << 4` and related bit operations produced wrong values on ARM64. Fixed by
   reading operands with `numberVnum()` (which handles both integer and
   double TValues) before converting to `uint64_t`.
4. **XI-SSA dual-number arithmetic/unm and constant subtype** (`src/lj_xi.c`,
   under `#if LJ_DUALNUM`; completed by audit follow-up `978b810b`). The XI
   interpreter originally folded numeric ops to doubles and stored `setnumV`,
   whereas the dual-number VM preserves integer results for int operands
   (including integer `+0` from `a * -1`/`a * 0` cases rather than `-0.0`, and
   floor-mod integer semantics via `lj_vm_modi`). `f6fbcfe1` added guarded
   integer fast paths for ADD/SUB/MUL/MOD, int32 overflow fallback, and UNM
   special cases (`0` -> `-0.0`, `INT32_MIN` -> `2147483648.0`, otherwise int
   negation). The audit then found mixed integer/constant cases still differed
   because `XI_C_NUM` constants were always materialized as doubles;
   `978b810b` now preserves int32 constant subtype on dual-number builds via
   `lj_num2int_check` (excluding `+-0`), matching parser/proto normalization.
   DIV remains floating-point as in the VM; `xi_ssa_m0.lua` has mixed
   integer/constant tests; single-number x64 is unchanged by the `#if`.
5. **Dual-number test expectations** (`test/v3/serializer_buffer.lua`,
   `test/v3/xi_ssa_preload_diff.lua`). The C serializer writes
   `SER_TAG_INT` for integer TValues on dual-number builds, and canonical
   prototype fingerprints hash integral constants as tag 3 + int32 rather
   than tag 4 + double bits. Tests now branch on
   `jit and jit.arch == "arm64"` (dual-number); x64 single-number behavior and
   checks are unchanged. No serializer wire change or production format bump
   was made.

## Honest limits

- QEMU user-mode only; this is not physical ARM64 board validation, and no
  ARM64 performance claim is made. Recover-mode UBSan/ASan were not run on
  the ARM64 QEMU build; the ASan selector remains an x64 validation record.
- ARM64 still uses the provisional retained `vm_arm64.dasc` backend; the
  planned `arm64-crypto` baseline capability remains `implemented=0` and
  `LUAJIT_ENABLE_CHECKHOOK`/strict zero-UB/checkhook coverage remain untested.
- RV64 has no toolchain/backend and was not built or run; it remains
  `EXPECTED-UNIMPLEMENTED` / `implemented=0`.
- M0–M4 remain the explicit closed XI-SSA slices documented in their docs;
  ARM64 coverage here is differential correctness of those slices and the
  full v3 `test/v3` suite, not full #1092 VM/JIT replacement, side traces,
  nonzero-warmup/zero-bytecode, or performance claims.
- Stage B's obsolete-backend deletion remains experimental and not #1092
  consensus. The ARM64 result above validates the retained existing ARM64
  backend and tests only.

## Logs and cleanup protocol

Raw logs are kept outside the repository under
`/workspace/luajit3/coord/qemu_arm64_*.log` (key runs:
`qemu_arm64_01_crossbuild.log`, `qemu_arm64_02_crossbuild.log`,
`qemu_arm64_03_build.log`, `qemu_arm64_04_smoke.log`,
`qemu_arm64_84_target_fix2.log`, `qemu_arm64_85_collect_after_fixes.log`,
`qemu_arm64_86_final_clean_runsh.log`,
`qemu_arm64_87_x64_regression.log`,
`qemu_arm64_88_x64_final_checks.log`,
`qemu_arm64_89_verifyb_x64.log`, `qemu_arm64_90_cleanup.log`,
`qemu_arm64_91_audit_fix_build.log`,
`qemu_arm64_92_audit_fix_runsh.log`,
`qemu_arm64_93_audit_fix_verifyb_x64.log`,
`qemu_arm64_94_audit_fix_cleanup.log`,
`qemu_arm64_95_audit_fix_proc_check.log`). After final validation the containers
`lj3-qemu-arm64` and `lj3-qemu-arm64-fix` were removed; the post-cleanup host
`/proc` scan (`qemu_arm64_95_audit_fix_proc_check.log`) reported
`HOST_PROC_MATCHES=0` and `DOCKER_PS_RELATED=0`, and no `src/luajit`/QEMU
processes were left running (unrelated host builds from other workspaces were
not touched). When running any remote validation, put `timeout`
inside the remote command and wrap the invocation with the shared serial lock
so local client timeout cannot leave an orphan container consuming CPU.
