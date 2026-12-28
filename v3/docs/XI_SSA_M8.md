# XI-SSA M8 — guarded JIT helper inline for `call_helper_loop`

## Scope and status

This is the W2 implementation document for the approved M8 plan
(`coord/x64/m8_plan.md`, lead decision `APPROVE-WITH-REVISIONS`, Option A
only): P0 pure-helper predicate, sidecar compile/preload lifecycle and M2
strict helper execution, followed by the S1/S2 guarded JIT helper inline for
the unchanged `call_helper_loop` workload. This is revision 2 after W3's
initial independent verification FAIL (`coord/x64/m8_verify_track.md`,
reproducer `coord/x64/m8_verify_logs/repro_call_store_replay.lua`): the
noneligible M2 effect-before-fallback replay defect is fixed in `src/lj_xi.c`
with entry-only pre-effect fallback, and the negative non-idempotent effect
tests were expanded. It is not a proof or independent verification document;
W3 owns `XI_SSA_M8_PROOF.md`, `test/v3/xi_ssa_m8_diff.lua` and the independent
harnesses/probes. The slice does not implement general call frames, whole-call
replay/deoptimization, #4 per-iteration allocations, #5 string `CAT`/`LEN`,
default promotion, performance claims, or full LuaJIT 3.0 convergence.

Base tree: `v3-integ` at `c4134e233516f9267313c8d7840db7e321f98a54` (M7
verified/merged tree), worktree `wt_x64_m8_impl`, branch `v3/x64-m8`. The
frozen candidate SHA and complete W2 validation evidence are recorded in
`coord/x64/m8_impl.md` and `coord/x64/m8_impl_logs/` after final validation.

## Files and unchanged boundaries

Implementation changes are confined to the approved source boundary:

- `src/lj_xi.c` — tri-state helper lookup (`lj_xi_m8_helper_lookup`), helper
  eligibility re-discovery/attachment for compile/preload/JIT compile, and
  M2 strict helper execution inside XI without VM/interpreter re-entry.
- `src/lj_xi_lower.c` — M8 outer shape precheck, pure-helper prototype/
  sidecar checks (`lj_xi_helper_check` / `lj_xi_helper_prepare`), function
  value kinds (`XI_DK_FUNC`/`XIK_FUNC`), and M8 eligibility/messages.
- `src/lj_xi_jit.c` — guarded runtime helper lookup and official-IR helper
  inline at the outer loop's `GETUPVAL`/`CALL` source PCs, plus M8 message
  and root-trace hardening for qualified helper protos.

`src/lj_xi.h`, `src/lj_xi_ser.c`, `src/lj_record.c`, `src/lj_trace.c`,
`src/lj_meta.c`, `src/lj_strscan.c`, optimizer/asm files, parser/GC/core
files, and the serializer are unchanged. `LXIR_VERSION=4`, XIB1 format 2,
existing `XI_OP_*` encodings, `XILoop.flags`, struct layouts and transient
`XI_F_JIT_ELIGIBLE`/`XI_F_M6_PARAM_STORE` flags remain unchanged; serialized
flags remain zero and no new flag bit or helper payload in the outer blob is
added. Helper sidecars attach only to the helper prototype's existing
`proto->xi` slot and are re-discovered from the live helper closure/prototype
on preload.

## Accepted outer and pure-helper contract

The accepted outer shape remains the unchanged `call_helper_loop` shape: one
natural scalar loop with one direct `BC_UGET` (GETUPVAL) + `BC_CALL` call site
for a pure numeric Lua helper through an upvalue; numeric arguments/result;
strictly effect-free outer body (no stores, allocations, strings, globals,
table reads, varargs, tail calls, or metamethod effects). Helpers combined
with M6 stores, M7 strings, allocations, multiple/conditional/nested calls,
header/latch/exit calls, or nonnumeric consumers remain rejected or follow
the historical pre-effect fallback rules. In particular `mixed_workload`,
`table_alloc_loop` and `string_ops_loop` remain honestly rejected; call+store
and call+allocation shapes are rejected by M8 eligibility before JIT tracing.
For noneligible effectful/call-bearing shapes, `xi.jit.compile` and
`xi.preload` reject with the M8 eligibility literal, while `xi.compile`
installs the M2 wrapper that entry-falls back before executing any XI
instruction (`fallbacks=1, midfallbacks=0, deopts=0, executed=0,
xi_insns=0`): no store, allocation, string/table read, call, or any other
observable effect can run before fallback, so the original bytecode runs
exactly once and is never replayed after a completed effect.

A helper qualifies only when all of the following hold, recomputed from the
live Lua closure and verified LXIR sidecar:

- Lua closure with no upvalues (`nupvalues == 0`), fixed arity (`numparams`
  1..8), non-vararg, no child/FFI/ILOOP/NOJIT flags, bounded straight-line
  prototype (`sizebc` 2..64, `sizeuv == 0`, valid frame bounds);
- entry opcode is `BC_FUNCF` or the default-JIT-patched `BC_IFUNCF`/
  `BC_JFUNCF` forms (the original helper prototype is never modified);
- helper sidecar has zero flags, passes `lj_xi_verify`, has no loops/PHIs/
  branches, ends in `RET1`, and contains only numeric `PARAM`/`CONST`/`MOV`/
  binary `ADD`/`SUB`/`MUL`/`DIV`/`MOD`/optional `UNM`/`RET1` with numeric
  operands and live numeric result;
- the call-site argument count exactly matches the helper's `numparams`.

Unknown/non-qualifying call shapes return the existing eligibility rejection;
qualified outer shapes whose helper sidecar is missing/stale/nonnumeric or
whose runtime closure differs are rejected or guard-exited before helper
arithmetic. Replacing the helper upvalue with a different closure, a C
function or a non-pure function is safe at runtime: M2 falls back before
observable effects and JIT guard exits resume original bytecode once at the
exact GETUPVAL/arithmetic source PC.

## Active API messages and M2 strict execution

M8 active messages are:

- `prototype has unsupported flags for M8 JIT` for unsupported outer/helper
  prototype flags at the JIT compile API;
- `JIT compiler not available` when JIT is disabled/unavailable;
- `expected a Lua function` for non-Lua/absent compile/dump arguments;
- `XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT`
  for non-qualified helper-call shapes and unsupported outer M8 eligibility;
- existing static verifier errors (for example
  `XI verify failed: bad arithmetic operand type`) keep exact semantics.

`xi.compile` silently attaches a qualified helper sidecar when present;
`xi.jit.compile` and `xi.preload` surface the M8 eligibility literal when a
call shape does not qualify. For noneligible effectful or call-bearing shapes,
`xi.jit.compile`/`xi.preload` reject with that literal, and `xi.compile`
returns a wrapper whose entry check rejects the sidecar before its first
instruction (`XI_EXEC_ENTRY_FALLBACK`), running the original bytecode once
with no XI instruction/effect/stat executed (`fallbacks` increments once,
`midfallbacks/deopts/executed/xi_insns` deltas are zero). Pre-existing
legacy no-call shapes whose verified sidecar contains noneligible
parameter-table stores or later runtime errors follow the same entry-only
pre-effect fallback (even when `xi.preload` accepts the legacy blob without
changing serialized format). Historical M0–M7 accepted sidecar shapes and
preload compatibility remain intact. Helper sidecar compilation/preload/
lifetime use existing compiler/verifier/GC infrastructure. Helper prototypes
that already had a default-JIT trace at attach time are flushed/reclaimed
(`trace_count` cleanup) and default-JIT root tracing is blocked for pure-helper
sidecars so the helper's unrelated entry trace does not coexist with the M8
loop trace. Default JIT and reference modes themselves are unchanged.

M2 executes a qualified pure helper strictly inside XI: numeric argument
copy, checked stack capacity/depth, recursive sidecar execution without
calling the original helper or re-entering the Lua VM/interpreter, numeric
result copy, and exact `L->top` restoration. A strict failure returns
`XI_EXEC_FALLBACK`; the accepted outer shape is effect-free, so the caller
resumes original bytecode once. `executed` counts only completed outer XI
invocations; `xi_insns` includes helper sidecar instructions. M2 does not
re-enter the interpreter for accepted calls.

## W3 initial FAIL and effect-replay fix (revision 2)

W3's initial independent verification on candidate `05562798` failed the
effect-safety contract. Root cause: `xi_exec` rejected transient
`XI_F_M6_PARAM_STORE` in noneligible sidecars but accepted `flags == 0`
sidecars and could execute verified effectful instructions (`TSETV`/M6
stores, `TNEW`/`TDUP`, table reads, or a preceding call) before a later
instruction hit `XI_EXEC_FALLBACK`; the wrapper then ran the original
bytecode from the start, replaying completed effects. The exact W3
reproducer stores `t[i] = t[i] + 1` before a pure helper call: the oracle
produced `410` with table `1,1,1,1,1`, while the old wrapper produced `410`
with `2,1,1,1,1` and stats `fallbacks=1 midfallbacks=1 deopts=1 executed=0`.

Revision 2 adds an allocation-free entry safety scan in `src/lj_xi.c`
(`xi_m2_entry_safe`, invoked at the top of `xi_exec` before `xi_entry_ok`
and any XI instruction/effect). It runs only for sidecars without
`XI_F_JIT_ELIGIBLE`; JIT-eligible M6/M7/M8 shapes keep their existing
eligibility/transient-flag protection. For `flags == 0` sidecars it rejects
at entry when either:

- any raw store (`TSETV`/`TSETS`/`TSETB`) has a base definition that may be a
  parameter table, computed conservatively through `PARAM`/`MOV`/`PHI` and
  `TNEW`/`TDUP` provenance (alias/MOV/PHI paths stay conservative);
- the sidecar contains a `CALL` together with effectful operations
  (`TNEW`/`TDUP`/table read or store/string constant) and either a
  `GETUPVAL` callee or a loop. Legacy straight-line generic `CALL`+local-table
  shapes without `GETUPVAL` retain their historical internal M2 behavior;
  loop/generic-call+effect shapes and helper-call/upvalue effect shapes now
  entry-fall back before any iteration effect.

The scan never runs after an effect, mutates metadata, changes the
serialized format, widens M8 eligibility, or accepts an effectful M8 shape.
On rejection `xi_exec` returns `XI_EXEC_ENTRY_FALLBACK` with zero XI
instructions executed and zero `midfallbacks`/`deopts`/`executed` deltas;
`xi.compile` returns a wrapper that executes the original bytecode once.
`xi.jit.compile` rejects effectful call shapes with the M8 literal, and
`xi.preload` rejects call-bearing shapes with the M8 literal while leaving
the target prototype blob unchanged; legacy no-call noneligible preloads
remain accepted but runtime entry-fall back before stores. W3's exact
reproducer now gives `410` and `1,1,1,1,1` in both default and `-joff`, with
`XI_STATS 1 0 0 0 0`.

The new negative tests in `test/v3/xi_ssa_m8.lua` cover: the exact W3
reproducer, call-before-store with an active helper effect counter,
store→coercion→call, call→store→metatable error, multiple non-idempotent
stores, metatable `__index`/`__newindex` counts, alloc+call local escaping
table, local table stored into a parameter table, string/table coercion+call,
parameter-table alias through `MOV`, helper-parameter loop call+effects
(legacy preload accepted, wrapper entry-fallback), and pre-existing
noneligible parameter-store shapes with allocation/upvalue-read later
fallback/error. All assert exact-once stores/metatable counts/helper calls,
oracle parity, no trace/abort, bytecode/dump/blob stability, M2 zero
`midfallbacks/deopts/executed/xi_insns`, and entry `fallbacks=1` in default
and `-joff` modes; harness helpers reset global hotcounts to keep stress
runs deterministic.

## Guarded JIT inline and snapshot ordering

At the outer `GETUPVAL` source PC the builder emits one source-PC snapshot
(`xi_snap_for_guard`) followed, before any helper arithmetic/result use, by:

1. raw runtime frame function `IR_SLOAD` (`IRT_FUNC`, frame slot offset
   `baseslot - 1 - LJ_FR2`, typed/readonly, writes `J->base[-1-LJ_FR2]`);
2. guarded `IR_UREFC` (`IRT_PGC`) for the real upvalue cell and guarded
   `IR_ULOAD` (`IRT_FUNC`);
3. guarded `IR_EQ` against `lj_ir_kfunc(J, hfn)` for the exact helper closure;
4. only then the inlined helper arithmetic generated with official IR
   emitters: `PARAM`/`CONST`/`MOV`, binary `ADD`/`SUB`/`MUL`/`DIV`,
   `MOD` via official floor-division sequence
   (`IR_DIV` -> `IR_FPMATH(FLOOR)` -> `IR_MUL` -> `IR_SUB`), optional `UNM`
   via `IR_NEG` + `lj_ir_ksimd(LJ_KSIMD_NEG)`, and constant folding via
   `lj_vm_foldarith`. No helper `IR_CALL*`/`IR_CARG`, frame creation,
   allocation/table/store/barrier/string IR, static/constified upvalue cell
   address, or side trace is emitted.

Guard exits leave the helper closure/upvalue cell untouched and resume the
original bytecode at the real GETUPVAL source PC (or later exact source PC),
so the original GETUPVAL/CALL executes once; the immutable-upvalue shortcut
must not be used because `debug.setupvalue`/`debug.upvaluejoin` can change
the closure at runtime. Arithmetic/source PCs remain in the real prototype
range and never point at `BC_JLOOP`/loop metadata. The accepted outer shape
is effect-free and has no calls after completed observable stores; calls
combined with stores/allocations/strings are rejected pre-effect, and there
is no whole-call replay after effects. Default-JIT/XI trace guards are
verified on the official IR/optimizer/assembler path (see pre-S2 probe logs
and W2/S3 matrix logs in `coord/x64/m8_impl_logs/`).

## Tests and W2 validation

`test/v3/xi_ssa_m8.lua` (implementation-owned) is deterministic and
hotcount-isolated, with harness functions marked `nojit`, run in default and
`-joff` modes. It covers:

- unchanged `call_helper_loop` gate: checksums `0/94/182/46686/23316951`;
  M2 default/`-joff` `compiled=1 rejected=0 fallbacks=0 midfallbacks=0
  deopts=0 executed=1` and `xi_insns=26015`; default-JIT zero
  abort/blacklist/penalty counters; XI JIT `attempts=1 rejections=0
  trace_built=1 trace_aborts=0`, single loop-linked root trace/one backedge
  patch, trace audit of runtime frame `SLOAD`, guarded `UREFC`/`ULOAD`/`EQ`,
  exact GETUPVAL source PC snapshots, guard-before-arithmetic, no
  call/alloc/store/table/string/barrier IR or side traces; `-joff` accepted
  compile with no trace/checksum exactness;
- accepted helper variants (two params, unary minus/div, sub/mul/mod chains,
  three params/locals, result-only exits, edge numeric values),
  preload/dump canonical roundtrip and fingerprint/M8 message rejection;
- nonnumeric args/results, callable-table/C helper replacement, metamethod
  argument/result calls once with exact oracle/pcall, param-table metamethod
  fixtures;
- runtime upvalue mutation (`debug.setupvalue`, `debug.upvaluejoin`),
  stale/missing helper sidecar, open/closed upvalue cells, shared factory
  closures, and exact guard-exit/no-replay results;
- rejected shape matrix (call+store/alloc/string, multiple/conditional/
  nested/recursive calls, header/latch/exit calls, vararg/child/FFI/NOJIT
  protos, non-Lua APIs, mixed/alloc/string_ops workloads) with exact active
  messages/stats/no trace/no M2 delta;
- revision-2 non-idempotent effect-safety negatives listed above: W3 exact
  reproducer, alias/escaping/parameter/local stores, active helper counters,
  metamethod counts/errors, multiple stores, pre-existing noneligible
  parameter-store + allocation/upvalue-read fallback/error, helper-parameter
  loop call+effects, exact entry-only fallback stats and metadata stability;
- preload metadata mutations (magic/format/version/length/CRC/flags/proto
  hash/opcode/operand/loop), GC/weak helper closure collection, hooks/
  flush/off/on lifecycle, allocator-limit OOM compile/preload/runtime
  partial-store exactness without trace-build under limit;
- seeded differential fuzz and M4–M7 bench regressions (`numeric_loop`,
  `table_read_loop`, `branch_phi_loop`, `table_store_loop`,
  `fallback_coercion`), plus `xi._verify_selftest()`.

W2 validation also runs M0–M8 implementation tests and historical diffs in
both modes, full `test/v3/run.sh` (historical verifier-owned diffs may show
expected active-message/M7 call-reject lift failures only, reported for W3
without editing verifier files), `x64_perf.sh QUICK=1` and timing functional
checks from the implementation worktree, fresh stress (>=300 default, >=50
`-joff`, identical stdout hashes), selected ASan/UBSan runs, checkhook,
`doc_check.sh`, shell syntax, and remote cleanup. Exact counts, binary/tree
SHAs, gate rows, logs and cleanup proof are recorded in
`coord/x64/m8_impl.md`.

W2 validation snapshot (revision 2, pre-freeze, x64 remote Docker builder;
binary `LuaJIT 2.1.1798373001`, SHA-256
`f954e87ef9f2e51847fc742d47aa3f8396deafd2b232ac8cb81065d17d70d283`;
top-level fix commits `35af2d56`/`d828ed46`, logs `091`–`103`): clean build
0 warnings/errors; exact W3 reproducer default/`-joff` oracle `410` /
`1,1,1,1,1`, `XI 410 1,1,1,1,1`, `XI_STATS 1 0 0 0 0`; implementation-owned
`xi_ssa_m0..m8`, `xi_ssa_preload`, `xi_ssa_m1/m2/preload_diff` all PASS in
default/`-joff`; full 65-script loop both modes 120/130 PASS, only the 10
W3-owned historical `xi_ssa_m3..m7_diff` active-M8-message / M7
`call_helper_loop` lift expectations fail (plus timing-benchmark stdout
differences and the expected failing M7 diff stdout); `x64_perf.sh QUICK=1`
`runs=108 ok=44 skip=64 fail=0 RESULT=PASS` with unchanged `call_helper_loop`
checksum `46686`/`23316951`, M2 zero fallback/deopt and `xi_insns=26015`,
XI JIT single loop-linked trace `trace_count=1, mcode_bytes=368,
ir_instructions=41`; timing-mode `QUICK=0 REPEAT=1` functional run
`RESULT=PASS` (no reference binary configured; no timing/speedup claim);
stress 300 default + 50 `-joff` all identical stdout (SHA-256
`c4b3168d2c1a72827c5fdc7ed4d4dbbdb636c3eefbb877b425a84707586e3da6`,
`STRESS_FAIL=0`); ASan/UBSan selected 66x2=132 with focused M8 default/
`-joff` PASS (`ub=33/7` recoverable, zero ASan diagnostics; LSan disabled by
project default `ASAN_DETECT_LEAKS=0`, total 2457 recoverable UBSan diagnostic
lines; full selector rc=1 only from the expected 10 W3-owned diff failures);
checkhook build/tests PASS (`CH_BUILD_WARN=0`, 26 implementation/preload/diff
runs default/`-joff`, M7 checkhook probe); `doc_check.sh` failures=0; shell
syntax rc=0.

## Known limits and handoff to W3

- Only the unchanged `call_helper_loop` shape is the M8 claim. General Lua
  calls, call frames, recursion/tail calls, general deoptimization,
  whole-call replay after observable effects, and helper upvalues are out of
  scope.
- #4 allocations/GC escape, #5 string `CAT`/`LEN`, default promotion,
  performance/speedup, ARM64/RV64 and full LuaJIT 3.0 claims are explicitly
  excluded.
- Helper sidecars are attached only via the existing `proto->xi` compile/
  preload lifecycle; outer `xi.dump` remains free of helper payload.
  Replacing the helper upvalue forces a runtime guard exit to original
  bytecode; stale or non-pure helper sidecars reject/fallback safely.
- W3 must merge/re-verify the revision-2 frozen candidate SHA/tree/binary
  (old failed candidate `05562798` is preserved only in history and is not
  the candidate), independently verify official dynamic guard/snapshot/
  no-constification proof, effect-safety/no-replay/mutation/GC/OOM/weak/hook
  semantics (including the W3 call+store reproducer and new negatives),
  gate rows and trace audits, author `test/v3/xi_ssa_m8_diff.lua`,
  `v3/verify_m8/*` and `v3/docs/XI_SSA_M8_PROOF.md`, lift historical
  verifier-owned M3–M7 diff expectations/counts (including M7-era
  `call_helper_loop` rejection), and record `STATUS=PASS|FAIL` in
  `coord/x64/m8_verify_track.md` for lead integration/final acceptance.
