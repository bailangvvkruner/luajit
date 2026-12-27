# XI-SSA M7 — numeric-string arithmetic coercion in the closed loop JIT

## Scope and status

This is the W2 implementation document for the M7 slice selected by
`coord/x64/m7_plan.md`: bounded **#3 numeric-string arithmetic coercion** for
the existing `XI_OP_ADD`/`XI_OP_SUB`/`XI_OP_MUL`/`XI_OP_DIV`/`XI_OP_MOD`
instructions in the closed M6 loop bridge. It is not a proof or independent
verification document; W3 owns `XI_SSA_M7_PROOF.md` and the independent
harnesses. The slice does not address #2 helper calls, #4 allocations, or #5
string-only workloads, and does not promote defaults or claim LuaJIT 3.0
completeness.

Base tree: `v3-integ` at `1f36f4b8` (combined M6 verified tree), worktree
`wt_x64_m7_impl`, branch `v3/x64-m7`. The candidate commit SHA is recorded in
`coord/x64/m7_impl.md` after the frozen validation and clean commit.

## Files and unchanged boundaries

Implementation changes are confined to:

- `src/lj_xi.c` — M2 runtime arithmetic coercion using official
  `lj_strscan_num` and `lj_vm_foldarith`/`setnumV`.
- `src/lj_xi_lower.c` — static M7 eligibility/ordering checks and active M7
  rejection messages.
- `src/lj_xi_jit.c` — string table-load value tracking, exact arithmetic-PC
  snapshot, official guarded `IR_STRTO`, and M7 active messages.

`src/lj_xi.h`, `src/lj_xi_ser.c`, `src/lj_record.c`, `src/lj_trace.c`,
`src/lj_meta.c`, `src/lj_strscan.c`, optimizer/asm files, and the serializer
are unchanged. `LXIR_VERSION=4`, XIB1 format 2, existing `XI_OP_*` encodings,
`XILoop.flags` (`XI_LOOP_SIMPLE`/`XI_LOOP_BODY_CFG`), and the transient
`XI_F_JIT_ELIGIBLE` flag remain unchanged. Eligibility is recomputed on
lowering/preload and serialized flags remain zero.

## M2 runtime coercion

`xi_arith_num()` converts numbers directly and strings only through official
`lj_strscan_num(strV(o), tmp)`. Binary arithmetic `ADD`/`SUB`/`MUL`/`DIV`/`MOD`
uses that helper; if either operand cannot convert, the existing
`XI_EXEC_FALLBACK` path is returned so original bytecode remains the sole
metamethod/error oracle. Successful conversions compute exact numeric results
through official `lj_vm_foldarith` and `setnumV`, including `MOD`/`DIV`,
fractional, exponent, hex, `-0`/`+0`, overflow, NaN/inf as accepted by the
official parser. The DUALNUM integer-only fast path is skipped when a string
is present (the string build uses official number semantics), and the
build is warning-free without DUALNUM.

Coercion is scoped to the verified M6/M7 closed-loop shape (`XI_F_JIT_ELIGIBLE`
on the lowered IR). Legacy M1/M2 straight-line shapes keep their historical
whole-call fallback behavior; this preserves the existing M0–M2 implementation
tests and independent differentials while covering every M7 accepted shape.
The M2 entry rejection of transient `XI_F_M6_PARAM_STORE` remains unchanged.
For nonnumeric/unsupported operands the pre-existing whole-call M2 fallback is
retained and is not expanded into a new effectful claim; the JIT trace path
provides exact post-store guard exits as tested below.

## Lowerer/verifier static checks

Existing M6 accepted/rejected shape rules remain. M7 adds:

- store forward source-PC ordering now checks every instruction in reachable
  successor body blocks, so all instructions reachable after a store in the
  body have `srcpc > store_pc` (including arithmetic that may emit a
  conversion guard);
- arithmetic with a dynamic table-load operand must have its source PC in the
  body region (`entry_pc <= srcpc < proto_sizebc`), keeping the exact
  post-store snapshot contract provable before tracing;
- active M7 messages:
  `prototype has unsupported flags for M7 JIT` and
  `XI IR is not eligible for M7 coercion/table-store loop JIT`.

String constants/locals/upvalues reaching arithmetic are rejected safely by
verification (`XI verify failed: bad arithmetic operand type` or the M7
eligibility message); string branches/equality, returns, live string PHIs,
string keys and `CAT`/`LEN` remain rejected/cleanly aborted according to M6
consumer rules. No new serialized opcode/field/flag is required.

## JIT conversion guard and snapshots

Raw table reads (`TGETV`/`TGETS`/`TGETB`) keep the M4/M6 metatable/base/key
guards and source-PC snapshots. When the concrete loaded value is a string,
the builder:

1. validates the concrete string with official `lj_strscan_num` (no
   allocation/mutation/metamethod) and rejects unused/dead or non-arithmetic
   concrete string loads with a clean pre-effect `lj_trace_err`; a load is
   accepted only if it reaches `ADD`/`SUB`/`MUL`/`DIV`/`MOD` directly or
   through `MOV` aliases;
2. records the raw string `TRef` and `XICV_STR` value tag internally (no
   serialization change) so existing official table-read/guard/snapshot paths
   remain intact;
3. when a string operand reaches one of the five binary arithmetic ops,
   calls `xi_check_post_effect_guard_pc()` at the arithmetic source PC,
   emits a non-merging exact source-PC snapshot with `xi_snap_for_guard()`
   (`xi_snap_at()`), then emits official
   `IRTG(IR_STRTO, IRT_NUM)` through `xi_emitir()` for each string operand,
   before dependent arithmetic IR and before any later table store;
4. converts any remaining dynamic numeric operand and emits the arithmetic
   IR. The guard exit snapshot preserves the original raw string operands and
   resumes exactly at the arithmetic source PC; original bytecode performs
   official coercion, metamethod, or error once. No snapshot is emitted at the
   patched `BC_JLOOP`/loop PC.

For a post-store fixture (`t[i] = i; acc = acc + s[i]`), the recorded trace
places the store before the `IR_STRTO` guard, emits the arithmetic snapshot at
PC 8 while the store is at PC 6, and on a nonnumeric/type-change guard exit
the original bytecode completes with the table entries written exactly once.
Propagated store-to-load pending forwarding stays limited to numeric scalar
values from M6; a string store value still aborts cleanly before effect.
Numeric values retain the existing M4/M6 fast path without `IR_STRTO`.

## Accepted and rejected shapes

Accepted runtime extension (within the unchanged M6 loop shape): table-load
string values from `TGETV`/`TGETS`/`TGETB` (array, hash, bounded constant
keys), direct or through `MOV`, consumed by the five binary arithmetic ops;
numeric/string operand mixes, both-string operands, local-store/parameter
store loop shapes that M6 already accepts; all existing M6 accepted shapes and
M6 raw stores remain accepted with exact checksums.

Newly rejected/unchanged: string constants, parameters, locals, upvalues in
arithmetic; string stores, string returns, live loop-carried string PHIs,
string comparisons/equality/branch tests/NOT/keys/bases, `CAT`/`LEN`, unary
minus on strings, helper calls, allocations, `mixed_workload`, `call_helper_loop`,
`table_alloc_loop`, and `string_ops_loop`. Comparisons/unary-minus/store/
return/PHI consumers that are statically accepted by existing M6 rules reach a
clean pre-effect trace abort or unchanged original fallback; they do not add
string coercion paths.

## Pre-registered gate evidence (W2)

`v3/bench/fallback_coercion.lua` function/wrapper are unchanged. With the M2
runtime and M7 builder:

- M2 `xi.compile` executes `n=1000` with exact checksum `500500`, stats
  `compiled=1 rejected=0 fallbacks=0 midfallbacks=0 deopts=0 executed=1`,
  `xi_insns > 14` (M6 baseline), and zero default-JIT
  abort/blacklist/penalty counters; `n=0,1,100,1000,500000` all exact
  (`0,1,5050,500500,249125`).
- XI JIT (`xi.jit.compile`) default-JIT run builds one loop-linked root trace
  with `compile_attempts=1 compile_rejections=0 trace_built=1 trace_aborts=0`;
  the trace contains official guarded `IR_STRTO` at the arithmetic source PC
  before `IR_ADD`, exact source-PC snapshots at table read/arithmetic/entry
  PCs, and no side traces or snapshot at the loop PC. `-joff` accepts compile
  with no trace/abort and exact checksums.
- `table_store_loop` M6 regression retains exact `49906`/`9999864` checksums,
  attempts/rejections, one loop-linked trace, patch and store/snapshot audit;
  `numeric_loop`, `table_read_loop`, `branch_phi_loop` retain exact results;
  `mixed_workload` rejects at `CAT`/`LEN` lowering and the other wider
  workloads remain rejected.

## Tests and validation

`test/v3/xi_ssa_m7.lua` (implementation-owned, plus synchronized M3–M6
implementation tests) is deterministic and hotcount-isolated, run in default
and `V3_JIT_MODE=off` modes with identical PASS stdout. It covers the gate,
accepted coercion shapes/audits, parser edge corpus, nonnumeric/metamethod/
error semantics, post-store guard exits with exact table/no replay, runtime
type/metatable changes, rejected consumer matrix, preload canonical roundtrip
and negative arithmetic/operand/source-PC metadata mutations, official
allocator-limit OOM partial-store exactness/no replay, aggressive GC,
weak values/keys, line hooks, lifecycle flush/off/on, seeded differential fuzz,
bench regressions, and M2 no-allocation/zero-fallback checks. W2 validation
also runs M0–M6 implementation tests, M0–M2/preload independent diffs, full
`test/v3/run.sh` with documented W3-owned historical diff expectations, fresh
stress (>=300 default, >=50 `-joff`), ASan/UBSan/checkhook, `doc_check.sh`,
and remote cleanup; exact results/logs are in `coord/x64/m7_impl.md` and
`coord/x64/m7_impl_logs/`.

## Known limits and handoff to W3

- This is a bounded slice; #2 calls, #4 allocations, #5 strings, default
  promotion, performance/fallback-reduction claims, and full LuaJIT 3.0
  convergence are outside scope.
- M2 nonnumeric whole-call fallback and M2 entry rejection of parameter-table
  stores (`XI_F_M6_PARAM_STORE`) are pre-existing M6/M2 behavior; M2 string
  coercion is exercised for eligible read-only and local-store loop shapes,
  while post-store parameter-table fixtures are JIT-guard tested.
- String concrete-value acceptance uses official `lj_strscan_num` at build
  time purely as a clean-abort filter; runtime nonnumeric/type-change values
  use the official guarded `IR_STRTO` exit snapshot path.
- W3 must independently audit exact frozen tree/binary, official-path reuse,
  parser/coercion/error/metamethod/GC/OOM/weak semantics, snapshots/guards and
  no-replay ordering, gate rows, sanitizer/checkhook/fuzz/stress evidence, and
  lift historical verifier-owned M3–M6 diff expectations/counts as planned.
