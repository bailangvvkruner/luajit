# XI-SSA M5: acyclic branch/PHI scalar control flow in XI loop traces

> **M6 implementation candidate note (W2 branch `v3/x64-m6`):** active
> rejection strings are lifted to M6 (`XI IR is not eligible for M6
> table-store loop JIT` / `prototype has unsupported flags for M6 JIT`) and
> M6 extends the M5 branch/PHI loop surface with body-only raw table stores to
> outside-loop local/parameter table bases. M5's frozen candidate
> `0768bdbf` and independent proof `a66eb404` remain the historical verified
> prerequisite; see [`XI_SSA_M6.md`](XI_SSA_M6.md) for the M6 implementation
> candidate and W3 handoff boundaries. The M5 description below records the
> historical M5 slice; active messages and lifted shapes in the M6 tree are
> governed by M6.

## Status and non-claims

M5 is the W2 implementation candidate on branch `v3/x64-m5` (base
`c93a90b0`), extending the opt-in `xi.jit.compile(fn)` XI-to-trace bridge from
the M4 straight-line numeric/read-only-table loop to a single natural loop
whose interior body control flow is **acyclic** and whose merges use scalar
**PHIs**, including short-circuit scalar conditions and the existing M4
read-only raw table loads. This document is the implementation design note,
not an independent verification proof. The independent verifier owns
`test/v3/xi_ssa_m5_diff.lua`, `v3/verify_m5/`, `v3/docs/XI_SSA_M5_PROOF.md`,
and self-verification; W2 does not claim independent PASS or final acceptance.

M5 **does not** change `LXIR_VERSION=4`, `XIB1` **format 2**, the serializer,
the M2 interpreter semantics in `lj_xi.c`, or the official recorder/trace
hooks in `lj_record.c`/`lj_trace.c`. It adds no stores, allocations, calls,
upvalues, globals, varargs, numeric `for`, `CAT`/`LEN`, generic string
operators, FFI/child protos, metatable/metamethod execution, table/boolean
loop-carried table values, nested/multiple loops, returns inside the traced
loop, or side traces. It is **not** full LuaJIT 3.0, not a unified VM, not a
replacement for the original bytecode path, and makes no performance claim.
Validation for this candidate is remote x64 Linux only; arm64 and rv64
runtime behavior is unverified here (the historical ARM64 QEMU branch remains
a separate M4-era record in `ARM64_QEMU_VALIDATION.md`).

## API, active rejection messages and statistics

`xi.jit.compile(fn)` and `xi.jit.stats()`/`statsreset()` keep their M3/M4
shape: the wrapper delegates to the original Lua closure; rejection returns
`nil, err` without changing bytecode, `string.dump`, M2 `xi.stats()`, or any
existing sidecar; guard exits resume the original bytecode exactly.

The historical active M5 rejection strings were:

- non-Lua/absent argument: `expected a Lua function`;
- `PROTO_VARARG`/`PROTO_CHILD`/`PROTO_FFI`, or a build without JIT:
  `prototype has unsupported flags for M5 JIT` / `JIT compiler not available`;
- lowerer/verifier failure: the lowerer/verifier error;
- verified IR outside the closed M5 shape:
  `XI IR is not eligible for M5 branch/PHI loop JIT`.

On the M6 branch these active strings are lifted to M6
(`prototype has unsupported flags for M6 JIT` /
`XI IR is not eligible for M6 table-store loop JIT`); historical M5 proof
artifacts retain their M5-era texts and are lifted independently by W3.

M5 retains the separate `xi.jit.stats()` counters (`compile_attempts`,
`compile_rejections`, `trace_built`, `trace_aborts`). With `-joff`,
`jit.off(fn)`, `PROTO_NOJIT`, or a JIT-less build, no XI root trace is built
and the wrapper runs the original bytecode with unchanged results. Marked
protos still block non-loop roots and all side traces.

The historical M4 implementation test `test/v3/xi_ssa_m4.lua` and M3
implementation test `test/v3/xi_ssa_m3.lua` were synchronized to the active
M5 rejection texts and no longer list M5-accepted shapes as rejects.
Verifier-owned historical artifacts (`test/v3/xi_ssa_m3_diff.lua`,
`test/v3/xi_ssa_m4_diff.lua`, `*_PROOF.md`, `v3/verify_*`) are untouched;
their M4-era assertions about old messages or old rejections are reported to
W3/lead for independent lifting rather than weakened by W2.

## Metadata: unchanged v4/format 2, generalized eligibility

The verified sidecar layout is unchanged (`LXIR_VERSION=4`, XIB1 format 2).
`xi_compute_loops` keeps the historical `XI_LOOP_SIMPLE=1u` flag for the
closed two-block loop and also sets `XI_LOOP_BODY_CFG=2u` when the natural
loop has a multi-block **acyclic** interior after removing the single
latch-to-header backedge. `XILoop.flags` remains the existing serialized loop
field; no layout or format change is introduced. Transient
`XI_F_JIT_ELIGIBLE` remains recomputed by the lowerer on entry and preload
(`!xi_compute_eligibility(...)`), never serialized.

The generalized checker `xi_compute_eligibility` runs after the historical
M4 checker fast path (`xi_compute_eligibility_m4`). It accepts a single
natural loop with:

- one header/latch pair, `BC_LOOP` at `loop_pc`, unique body entry at
  `loop_pc + 1`; bytecode condition blocks before `loop_pc`, body blocks from
  `entry_pc` onward;
- forward/reverse reachability and acyclicity of the interior CFG with only
  latch-to-header removed; any nested/multiple loop, return inside the loop,
  or unsupported CFG edge is rejected;
- body/header forward branches and merge blocks with scalar PHIs whose
  operands are numeric/boolean scalars (constants, parameters, outside scalar
  slots, loop-carried numeric/boolean PHIs, `MOV`s, supported arithmetic,
  `NOT`, comparisons used only as branch conditions, and existing M4
  read-only table loads consumed only as numeric data);
- the M4 table contract unchanged: outside-loop TAB bases with scalar slots,
  no metatable, `TGETS`/`TGETB`/numeric-key `TGETV`, and numeric-only result
  consumption; table PHIs/bases in the loop, dynamic keys, load PHIs, and
  load/branch-test data remain rejected;
- outside-loop liveness using an `outused` map: only live outside defs may
  make loop defs escape (`exituse`), only header PHIs may escape, and dead
  compiler-temp merge PHIs in exit blocks do not reject otherwise valid
  shapes (for example `while i<n and s<n*n do ... end`).

Live PHIs and exit-used header PHIs must resolve to `NUM` or `BOOL`; dead
compiler-temp PHIs may carry mixed/nil/load kinds but never a table kind.
PHI arity, ownership, slot uniqueness/range/def-slot agreement, operand kinds,
and consumption rules are revalidated by the verifier on preload and
selftest negative mutations.

## Trace builder mapping, guards and snapshots

`lj_xi_jit.c` walks the verified cold IR path entry to latch and the header
condition DAG back to entry, resolving PHI values from the chosen predecessor
and using the official `lj_opt_fold`/`lj_ir_emit`, `lj_snap_add(J)`,
`lj_record_idx(J, &ix)` (`idxchain = 0`), and
`lj_record_stop(J, LJ_TRLINK_LOOP, ...)`. It does not emit mcode directly,
patch bytecode, or call allocation/store/call IR ops.

- Entry preloads live header/counter/total PHIs and outside scalar/table defs
  through typed `IRT_NUM`/`IRT_TAB`/scalar `SLOAD` with type-check guards;
  runtime type mismatches abort cleanly through `lj_trace_err`.
- Boolean values are specialized as trace primitives with type guards;
  changing boolean backedge values abort rather than committing a wrong
  loop-carried assumption, while the original bytecode remains the exact
  oracle for every differential invocation.
- Numeric comparisons and branch conditions are emitted as folded trace
  guards; comparisons used only as `BRTRUE`/`BRFALSE` conditions are not
  materialized as data. Guards are emitted before the corresponding effect
  or snapshot point where an exit must resume, and each snapshot uses the
  real source bytecode PC (never `loop_pc` or `BC_JLOOP`).
- Table reads keep the M4 metatable-null guard (`IR_FLOAD` of `IRFL_TAB_META`
  plus `IR_EQ` null guard), raw `lj_record_idx`, table-source-PC snapshot,
  numeric result validation/normalization, and clean `BADTYPE` abort for
  nonnumeric loaded values.
- Live outside-loop liveness in the builder temporarily reuses the
  `tabguarded` scratch map to trace exit-use reachability through live
  outside PHIs, rejecting non-header or table escapes and clearing the map
  before normal tracing resumes.

## Effects, abort and fallback invariant

The builder never commits partial mcode or side effects on a trace abort:
all IR is built in the standard trace recorder state, guard failures and
unsupported runtime metadata call `lj_trace_err`, and the original function's
bytecode/dump remains byte-identical. The existing trace abort path handles
cleanup/penalty; `-joff` and non-eligible shapes preserve the exact original
bytecode oracle. Stores, allocations, calls, globals, varargs, side traces,
and unsupported table/metamethod behavior remain out of scope and reject or
abort before any trace commit.

## Serialization and preload

`xi.dump`/`xi.preload` keep canonical XIB1 format 2 with CRC-32, proto
fingerprint, loop metadata including `XILoop.flags`, and verifier-gated
attachment/re-lowering. Preload rejects malformed PHI/loop metadata and
recomputes eligibility; `XI_F_JIT_ELIGIBLE` is never carried in the blob.
`string.dump` still carries no sidecar. M5-specific negative metadata mutations
are covered by the implementation test, by lowerer verifier checks, and by
eligibility recomputation on preload.

## Implementation-owned tests and validation state

`test/v3/xi_ssa_m5.lua` covers the API/stats isolation, M5 accepted scalar
numeric/boolean shapes (single-arm/diamond/nested PHIs, short-circuit `and`/`or`
headers and bodies, equality/ordered branches, read-only table loads in arms,
and multi-alias table/boolean cases), differential edge inputs, zero-trip and
guard-exit behavior, metatable/hooks/morphs, clean aborts for nonnumeric dead
loads/arms/keys and initial metatable tables, serialization/preload format 2
metadata mutations, lifecycle/GC/deep/wide frames, and `-joff`.

To keep fresh-process runs deterministic without weakening coverage, the
implementation test resets LuaJIT's global 64-slot hashed hotcount array before
each warm window via the test-only JIT engine off->on transition (engine
`lj_dispatch_init_hotcount`); `jit.flush()`/`jit.mod.flush()` clear traces and
penalty entries but not that array, so fresh prototypes could otherwise inherit
an inflated penalty hotcount and miss a trace attempt in a short warm window.
For deterministic M5 shapes the test requires a valid loop-linked root trace,
one `BC_LOOP(85)`->`BC_JLOOP(87)` patch, truthful `trace_built` delta, stable
dump/M2 stats and exact differentials. For dynamic loop-carried boolean
`equality_lt_branch_phi` it accepts either that strict valid loop trace or a
truthful clean no-trace path (`trace_aborts` delta, no attached trace,
unchanged bytecode or at most one standard `BC_LOOP(85)`->`BC_ILOOP(86)`
penalty patch, stable dump/M2 stats and exact differentials). Initial
nonnumeric dead-load/arm/key and metatable abort shapes reset hotcounts before
warming so a trace attempt actually occurs before asserting the counted abort
delta, no trace built, unchanged bytecode/dump and exact differentials.

The updated implementation test passed 300/300 fresh default processes and
50/50 fresh `-joff` processes with zero failures, plus the remote x64
implementation test suite in both modes. The new candidate still requires an
independent W3 verifier run on its exact frozen SHA; W2 does not claim
independent PASS. Verifier-owned diffs/proof remain unchanged by W2.
