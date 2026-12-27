# XI-SSA M4: read-only table loads in XI-built loop traces

> M6 implementation candidate note: on the `v3/x64-m6` W2 branch the active
> rejection strings are lifted to M6 (`XI IR is not eligible for M6
> table-store loop JIT` / `prototype has unsupported flags for M6 JIT`) and
> M6 extends the M4 read-only loads plus M5 branch/PHI loop surface with
> body-only raw table stores to outside-loop bases; see
> [`XI_SSA_M6.md`](XI_SSA_M6.md). This document records the historical M3/M4
> slice and its verifier artifacts (M5 history in
> [`XI_SSA_M5.md`](XI_SSA_M5.md)).

## Scope and non-claims

M4 extends the M3 opt-in `xi.jit.compile(fn)` XI→trace-IR consumer so a verified
v4 sidecar can build a closed **numeric-loop root trace that also performs
read-only raw table lookups**: `TGETS` (prototype string constant),
`TGETB` (0..255 byte key), and numeric-key `TGETV`. Table bases are verified
outside-loop `TAB` values (parameters or pre-loop `MOV` aliases) with scalar
slots and no metatable. Loaded results are accepted only where they are
consumed by numeric arithmetic, ordered comparisons, or numeric header
condition data; at trace-build time a loaded value must be `int`/`num` or the
trace abort is clean and the original bytecode remains the exact oracle.

M4 **does not** change `LXIR_VERSION=4`, `XIB1` format 2, the serializer,
`lj_xi.c` M2 interpreter semantics, `lj_record.c`, or `lj_trace.c`. It does not
enable stores, allocations, calls, upvalues, globals, varargs, numeric `for`,
`CAT`/`LEN`, generic string operators, FFI/child protos, metatable/metamethod
execution in traces, table PHIs/loop-carried tables, table loads as bases,
dynamic key expressions, boolean PHIs/`NOT`, body branches, nested/multiple
loops, returns inside the traced loop, or side traces. M4 is **not** full
LuaJIT 3.0, not a new VM, not zero-warmup/zero-bytecode execution, and makes
no performance claim. Initial M4 validation was remote x64 Linux only;
arm64/rv64 runtime behavior was unverified at that time. A later post-M4
follow-up branch (`v3/qemu-arm64-runtime`, based on `9990ca23`) passes the M4
differential 2046 checks in both modes under ARM64 QEMU user-mode; RV64 remains
unverified. See `ARM64_QEMU_VALIDATION.md`. M3's historical scope and independent proof
remain in `XI_SSA_M3.md`/`XI_SSA_M3_PROOF.md`; this document describes the M4
extension layered on the same sidecar/API.

## API, rejection messages and statistics

- `xi.jit.compile(fn)` and `xi.jit.stats()`/`statsreset()` are unchanged in
  shape: a C wrapper delegates to the original Lua closure; rejection returns
  `nil, err` and leaves bytecode, `string.dump`, M2 `xi.stats()`, and any
  existing sidecar untouched.
- Current rejection messages are truthful for the combined numeric/table shape:
  - non-Lua/absent argument: `expected a Lua function`;
  - `PROTO_VARARG`/`PROTO_CHILD`/`PROTO_FFI`, or a build without JIT:
    `prototype has unsupported flags for M4 JIT` / `JIT compiler not available`;
  - lowerer/verifier failure: lowerer/verifier error;
  - verified IR outside the closed M4 shape:
    `XI IR is not eligible for M4 numeric/table loop JIT`.
- `xi.jit.stats()` remains separate from M2 stats:
  `compile_attempts`, `compile_rejections`, `trace_built`, `trace_aborts`.
- With `-joff`, `jit.off(fn)`, `PROTO_NOJIT`, or a build without JIT, no trace
  is built and the wrapper executes original bytecode with the same results.
- Marked protos still block non-loop roots and all side traces in `lj_trace.c`;
  guard exits resume the original bytecode exactly.

## Closed M4 eligibility shape

`xi_compute_eligibility` in `src/lj_xi_lower.c` and the independent verifier
recompute eligibility from verified IR/bytecode (transient
`XI_F_JIT_ELIGIBLE` is never serialized). The loop is still a single simple
natural loop with header + latch, `BC_LOOP` at `loop_pc`, entry
`loop_pc + 1`, and a straight-line numeric/read-only-table body:

- **Table bases** must be outside-loop defs: `XI_PREQ_TAB` parameters or
  pre-loop `MOV` aliases, with a single scalar destination slot. Table bases
  produced in the loop, table PHIs, `TNEW`/`TDUP`, `TGET*` results used as
  bases, and metatable-bearing tables (checked at trace build and guarded in
  trace) are rejected.
- **Reads**: `TGETS` with a verified prototype string constant (`KGc`),
  `TGETB` with `0..255`, and `TGETV` with a numeric scalar key from a numeric
  constant, a numeric header PHI, or an outside-loop scalar slot. A parameter
  key (e.g. `t[s]`, which M2 types as `ANY` unless `PREQ_NUM`/`PREQ_TAB` makes
  it narrower) is accepted as a numeric candidate, loaded with an `IRT_NUM`
  entry typecheck and validated at trace build; if its runtime value is not
  numeric the trace aborts cleanly and original bytecode handles coercion or
  errors. Local string constants/string-variable keys (`local s="x"; t[s]`),
  dynamic key expressions (`t[i+1]`), boolean/nil keys, and nonnumeric runtime
  keys reject/abort rather than recording coercion or metamethod logic.
- **Consumption**: table-load results (and `MOV` temporaries of them) may feed
  numeric arithmetic (`ADD/SUB/MUL/DIV/MOD/UNM`), ordered header comparisons
  (`LT/LE/GT/GE` with runtime numeric guards), and header condition numeric
  data. They may not be table bases, live/escaping PHIs, loop-carried values,
  keys, stores, call arguments, or outside-loop defs. Dead local temps may
  carry a load value without escaping the loop.
- **Numeric rules** remain as in M3: live header PHIs and incoming args are
  numeric with scalar/numeric outside defs; header/latch data is straight-line
  numeric/read ops; header comparison is `EQ/NE/LT/LE/GT/GE` followed by
  `BRTRUE`; latch ends with `BR`.
- **Everything else remains rejected**: stores (`TSET*`), allocations
  (`TNEW/TDUP`), `CALL`, `GETUPVAL`, globals, `NOT`, boolean PHIs/physical
  branches in the body, nested/multiple loops, returns in the loop, `CAT`,
  `LEN`, `for`, varargs/child protos/FFI, non-simple loops and side traces.
- `_verify_selftest()` retains independent verifier recomputation of
  paramreq/defslots/loops/eligibility and adds an M4 known-good table-loop
  template plus negative mutations for bad base/key/result/slot/string-key/
  byte-key/paramreq metadata.

## Trace IR mapping and guards

`src/lj_xi_jit.c` builds the root loop trace from verified v4 XI IR inside the
standard trace state machine:

- Per-def scratch kind map (`NUM`, `TAB`, table-load result `DYN`, other)
  derived defensively from verified metadata/ops; `MOV` kinds are resolved
  through their source chain.
- Typed entry SLOADs: `xi_load_slot(J, sc, slot, IRT)` emits
  `IRTG(IR_SLOAD, IRT_NUM|IRT_TAB)` with `IRSLOAD_TYPECHECK`, caches one SLOAD
  per slot/type, validates actual runtime `TValue` types at build time, and
  tracks table-base/key scalar slots for `RecordIndex.tabv`/`keyv`.
- Table bases with a non-null metatable abort the trace at build. The first
  raw read of a base def emits a one-time metatable-null guard:
  `FLOAD TAB_META` (`IRT_TAB`) followed by `IRTG(IR_EQ, IRT_TAB, null)`.
- `xi_emit_table_read` sets `J->pc = bc + in->srcpc`, calls `lj_snap_add(J)`
  at the table instruction PC before guards, then calls the official
  `lj_record_idx(J, &ix)` with `idxchain = 0`, `val = 0`, concrete
  `tabv`/`keyv`, and base/key TRefs. This reuses the standard raw lookup path
  (`FLOAD TAB_ASIZE/ARRAY/HMASK/NODE`, `AREF/ALOAD` or `HREFK/HREF/HLOAD`,
  `ABC`/nil/type guards) and never looks up/invokes metamethods.
- `TGETS` uses the prototype `KGc` string as `lj_ir_kstr`/TValue key;
  `TGETB` uses `lj_ir_kint`/integer key; `TGETV` requires a numeric key TRef
  and concrete numeric TValue from constant/scalar slot.
- If a table load returns an `int` TRef it is normalized to numeric for
  `IRTN` arithmetic/comparison with `IR_CONV NUM_INT`; the original load TRef
  is preserved in the slot map/snapshots. If the loaded TRef is not
  `int`/`num` (`nil/string/boolean/GC`), `lj_trace_err(J,
  LJ_TRERR_BADTYPE)` aborts cleanly and original bytecode handles coercion or
  errors.
- Header/latch numeric data, PHI updates, exit snapshot/guard at the computed
  exit PC, loop-entry snapshot, and
  `lj_record_stop(J, LJ_TRLINK_LOOP, traceno)` use the standard optimizer,
  assembler, snapshot/exit machinery and `BC_LOOP`→`BC_JLOOP` patch path.
  There is no direct `IR_PHI`, no new backend or mcode emitter.
- Exit snapshot PCs point at table instruction source PCs, loop entry, or
  exit; never at the patched `BC_JLOOP`. Metatable and table-shape/value type
  guard exits make progress by resuming the exact bytecode instruction and do
  not create side traces.

## Safety invariants

- **Effect safety**: traced loops perform only numeric arithmetic, comparisons
  and raw read-only table loads; no stores, allocations, calls, upvalue/global
  writes or metamethod execution. A guard exit can resume bytecode without
  undoing observable effects; metamethod-bearing tables abort at build and on
  later mutation the metatable-null guard exits before raw lookup.
- **GC/snapshot**: no GC allocation is introduced in the trace. Table bases
  are stack SLOADs rooted via the normal frame/snapshot mechanism; numeric
  load results are numeric TRefs; original table-load TRefs remain in the slot
  map for snapshot fidelity. Nonnumeric loads abort rather than escaping.
- **Serialization/preload**: `LXIR_VERSION=4` and `XIB1` format 2 are
  unchanged; no serializer edits. `xi.dump` remains canonical and stable
  before/after JIT patch normalization; `xi.preload` verifies/re-lowers
  provenance and recomputes eligibility. Forged header flags, parameter
  guard metadata, defslots or CONST indices reject; debug-line-only mutations
  remain accepted.
- **M2 isolation**: `xi.compile`/M2 stats are not changed by M4 compile,
  rejection, warmup, guard exits or aborts; M2 interpreter table semantics are
  unchanged.

## Tests and validation

`test/v3/xi_ssa_m4.lua` covers, in default and `-joff` modes:

- API/selftest/stats isolation and exact M4 rejection messages while verifying
  bytecode/dump/M2 stats remain untouched.
- Accepted shapes (`TGETS`, `TGETB`, numeric-key `TGETV` with header-PHI/const/
  outside scalar keys, table aliases, multiple bases, header table reads) and
  rejected shapes (allocation/store, dynamic/nonnumeric keys, TGET-result base/
  loop-carried/equality, table PHI, upvalue/call/NOT/boolean PHI/branch/nested/
  return/two-loop/short-circuit, vararg/child, and unsupported `CAT`/`LEN`/
  `for`/global forms). `210` headless M4 runs + `100` M3 runs across 50
  default/`-joff` cycles and a final 10-cycle pass completed without
  intermittent trace-count failures; all test-driver helpers are `jit.off`,
  and assertions compare per-function trace/loop-link state and isolated XI
  stats rather than unrelated global compiled counts.
- Genuine XI trace evidence via `jit.util`: typed `SLOAD` (`IRT_TAB`/
  `IRT_NUM`), `FLOAD TAB_META` guard, table lookup/load and `ABC`/type guards,
  numeric ops/compare guard, `IR_LOOP`/PHIs, non-empty mcode, one
  `BC_LOOP`→`BC_JLOOP` patch, snapshots at loop entry/table source PCs, no
  forbidden store/call/allocation/metamethod IR, and no side traces.
- Differential table semantics: array/hash/missing keys, string/byte/numeric/
  fractional/-0/NaN keys, table value types, metatables/`__index`/`__newindex`
  fallback counts, mutations between calls, all numeric arithmetic/comparisons
  with NaN/inf/-0/div/mod edge cases, exact pcall error messages.
- Guard/deopt exactness and progress: metatable added after build, missing key
  metamethod invoked once per read, line-hook resume, repeated exits without
  side traces, table shape/value type mutations and restoration.
- Clean build abort for nonnumeric dead loads (`trace_aborts` counted, no
  trace built, interpreter result exact); initial metatable table yields no
  trace and exact `__index` fallback.
- Serialization/preload: format 2/version 4, deterministic table-loop blob,
  preload/M2 wrapper/JIT trace/rebuilt dump stability, forged flags/
  paramreq/defslot/CONST rejection, line mutation acceptance.
- Lifecycle: `jit.flush`/`jit.off`/`jit.on`, GC and weak table stress,
  `string.dump`/loadstring, deep stack and near-limit wide frame with table
  reads, and `-joff` no-trace behavior.

Historical implementation-branch `test/v3/xi_ssa_m4_diff.lua` provided 249
checks for accepted/rejected table shapes, metatable/mutation fallbacks,
serialization/preload stability and differential stdout equality (SHA-256
`db6b9096…439ac9`). The independent verifier branch (`9ccbe1e3`, merged
`e536eae3`) now owns `test/v3/xi_ssa_m4_diff.lua` with **2046 checks** both
modes and identical stdout SHA-256
`0c76a3c71e04c975396921fca2bc1a182bc3c4f9b9b5a44837a38cfed141c0fc`, updates
`test/v3/xi_ssa_m3_diff.lua` to **918 checks** (M3 rejection-message
expectations aligned with M4 truth wording), and adds
`v3/verify_m4/trace_audit.lua` (**1343 checks**), `v3/verify_m4/source_docs_audit.sh`
(69 checks), and `XI_SSA_M4_PROOF.md`. Current real tree counts are 58 `test/v3`
scripts (xi 12; quick 56; default 116 invocations; ASan 59 files x2 = 118).
Candidate `7b0264f5` passed independent verification; integrated-tree
(`ce48013e`) lead validation: clean build 0 warnings/errors (`LuaJIT
2.1.1798359117`, SHA-256 `77b9f53e…10b3`), `run.sh` 58×2=116 RC=0, M0–M4/
preload differentials 13410/8442/5262/918/2046/1131 PASS, trace audit 1343/0,
doc_check 0, policy 72/0, matrix 60/3/0, crossbuild 4/1/0, seed/M0c PASS, gate
(selfhost+docs) PASS, ASan/UBSan 59×2=118 PASS (0 ASan/LSan, 2151 recover-mode
UBSan tolerated). Integrated-tree independent re-verification at `ce48013e`
**PASSED** (verifier commit `e706203e`, `XI_SSA_M4_PROOF.md`: clean build
0 warnings/errors, binary SHA-256
`77b9f53e3fc8074dff78aa89316a14f30cfd5141840a38e20f4b67b4214b10b3`, M4 2046
checks, M3 918 checks, trace audit 1343, source/docs audit 69, full run.sh 116
calls RC=0, doc_check 0; no production defects).

## Validation record

### Candidate implementation-branch validation (historical)

Measured on the remote x64 build (branch `v3/core-xi-m4`, base
`dab1c711`, remote `.relver=1798349186`; full logs under
`/workspace/luajit3/coord/xi_m4_logs/`, report
`/workspace/luajit3/coord/xi_m4_impl.md`):

- Required clean sync `OWBUILD_SYNC_OK`; clean build RC=0 with no warnings/
  errors, `LuaJIT 2.1.1798349186`, `src/luajit` SHA-256
  `e9804829b4d506bdb3b90db23d5af4b0c82f1e2738016de8f6b6eb33c939efd5`
  (`48_final_clean_sync.log`, `49_final_build.log`). Final committed HEAD clean
  build after docs-only commit (same source/tests and relver `1798349186`)
  reproduced the same 0-warning build/version/SHA and M4/M3/M4-diff default/
  `-joff` + doc_check smoke (`51_final_commit_sync.log`,
  `52_final_commit_build.log`, `53_final_commit_smoke.log`).
- `_verify_selftest() == true`; `xi_ssa_m0/m1/m2/preload/m3/m4/m4_diff`
  PASS default and `-joff`; pre-existing differential harnesses PASS both modes
  with identical stdout: `xi_ssa_diff` 13410, `xi_ssa_m1_diff` 8442,
  `xi_ssa_m2_diff` 5262, `xi_ssa_preload_diff` 1131 checks
  (`41_core_diff.log`, `50_final_smoke_repeat.log`).
- New `xi_ssa_m4_diff` PASS 249 checks default/`-joff`, identical stdout,
  repeated 10x each mode with no drift; M4/M3 repeated 50 cycles each mode
  (`200` test invocations) plus final 10 cycles each mode all PASS, confirming
  the earlier 1/20 morph-exit counter flake is fixed without weakening root
  trace assertions (`33_repeat_core.log`, `40_m4diff_repeat.log`,
  `50_final_smoke_repeat.log`).
- `test/v3/run.sh`: full actual tree RC=1 solely because the untouched
  verifier-owned historical `xi_ssa_m3_diff.lua` retains M3 rejection-message
  expectations (909 checks, 12 failures both modes); with that remote file
  temporarily moved out, full all-other `57×2=114` invocations RC=0 and quick
  all-other `55×2=110` RC=0; `58`-script actual quick/full selection counts and
  doc counts are documented above (`43_runsh_full_quick.log`).
- `matrix.sh` pass=60 skip=3 fail=0; `test_platform_policy.sh` 70/70 PASS;
  `seed_check.sh` PASS; `doc_check.sh` failures=0 on actual `58` scripts
  (`46_selftest_doc_matrix_platform_seed.log`).
- `gate.sh` actual tree: selfhost PASS, `doc_check` PASS, all `test/v3` except
  the stale historical `xi_ssa_m3_diff` PASS; RC=1 solely old M3 message
  expectations (`47_gate_actual_with_selfhost.log`). ASan/UBSan selector with
  stale diff moved out: `58` files ×2 = `116` invocations,
  `ASAN/UBSAN CHECKS PASSED`, 0 ASan/LSan, 2101 pre-existing recover-mode UBSan
  diagnostic lines; actual selector `59` files×2=118 includes the stale harness
  whose two mode runs fail only on old M3 messages (`45_asan_excluding_stale.log`).

### Independent verifier and integrated-tree validation

The independent verifier branch (`9ccbe1e3`, merged `e536eae3`) replaced the
implementation-owned M4 diff with a 2046-check harness, updated the M3 diff to
918 checks, and reported candidate independent PASS: clean build 0 warnings/
errors (`LuaJIT 2.1.1798349186`, SHA-256 `e9804829…39efd5`), full `run.sh`
116 calls, M0–M4/preload differentials 13410/8442/5262/918/2046/1131, trace
audit 1343/0, source/docs audit 69, policy 70/0, matrix 60/3/0, seed PASS,
doc_check failures=0, ASan/UBSan 59×2=118 PASS (2143 recover-mode UBSan
tolerated; `V3_ASAN_SKIP_SELFHOST=1`). See `XI_SSA_M4_PROOF.md` and
`/workspace/luajit3/coord/xi_m4_verify_logs/`.

Lead integrated-tree validation at `ce48013e` (Stage B + M4 impl/verify +
audit fixes; remote x64 Docker `luajit3_core`, logs
`/workspace/luajit3/coord/xi_m4_integ_validation1.log`,
`xi_m4_integ_aux.log`, `xi_m4_integ_gate.log`, `xi_m4_integ_asan.log`):
clean build 0 warnings/errors (`LuaJIT 2.1.1798359117`, SHA-256
`77b9f53e3fc8074dff78aa89316a14f30cfd5141840a38e20f4b67b4214b10b3`);
`run.sh` 58×2=116 RC=0; M3 918 / M4 2046 / preload 1131 / M0 13410 / M1 8442 /
M2 5262 checks PASS both modes; trace audit 1343/0; doc_check failures=0;
policy 72/0; matrix 60/3/0; crossbuild 4/1/0; seed/M0c PASS; gate
(selfhost+docs) ALL GATE CHECKS PASSED; ASan/UBSan 59×2=118 PASS (0 ASan/LSan,
2151 recover-mode UBSan tolerated, skip selfhost). Integrated-tree independent
re-verification result is recorded in `XI_SSA_M4_PROOF.md`.

Honest limits remain: closed read-only-table numeric-loop root trace subset
only; initial M4/independent proof validation was remote x64 runtime only, and
the later post-M4 ARM64 QEMU pass covers this same diff both modes (RV64 is
still untested; no physical-hardware/no new ARM64 baseline claim);
recover-mode UBSan tolerated (strict zero-UB untested); `LUAJIT_ENABLE_CHECKHOOK`
untested; no performance/zero-bytecode/zero-warmup/full-LuaJIT-3.0 claim; no
side traces, stores, allocations, calls, globals, upvalue writes, metamethod
trace ops, varargs, or numeric `for` loops.

No claim is made for performance, zero warmup, zero bytecode execution, full
LuaJIT 3.0 compatibility, RV64/new baseline runtime validation, or physical
ARM64 hardware validation. `ARM64_QEMU_VALIDATION.md` records the post-M4
ARM64 QEMU run; `XI_SSA_M4_PROOF.md` remains the historical x64 verification
record.
