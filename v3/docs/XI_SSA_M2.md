# XI-SSA M2: read-only upvalues, strict nested calls and fixed multiple returns

## Scope

M2 extends the opt-in, verifier-checked CFG-SSA sidecar from M1 to three
additional LuaJIT bytecode shapes while keeping the API, dump contract and
M0/M1 behavior:

- **Read-only upvalues**: `BC_UGET` lowers to `XI_OP_GETUPVAL` with the
  prototype upvalue index as an integer. Runtime reads the live upvalue cell
  of the original Lua closure (open or closed). Upvalue writes/assignments
  (`BC_USET*`) remain rejected; a table loaded from an upvalue never gains
  local-table provenance.
- **Strict XI-to-XI nested calls**: `BC_CALL` with a fixed result count of
  zero or one (`B == 1` or `B == 2`, i.e. `nresults+1`) lowers to
  `XI_OP_CALL`; arguments are kept as SSA operand IDs in a packed `opargs`
  section. A nested call executes only an XI wrapper target in strict mode
  (`allow_fallback = 0`). Any guard failure, non-wrapper target, depth cap or
  stack failure aborts the outer XI call; the outer wrapper then runs the
  original caller from scratch once through the normal fallback path.
- **Fixed-count multiple returns**: `BC_RET` with fixed result count `n >= 1`
  lowers to `RET0`/`RET1`/`XI_OP_RETN`. `RETN` carries `n >= 2` result SSA
  IDs in `opargs`, preserves nil values and exact result count, and is rooted
  before returning. Nested calls request one result and truncate callee
  results to the first value or nil for zero results.

Deliberate non-goals remain: upvalue stores, multi-result CALL (`B == 0` or
`B >= 3`), `CALLM`, `CALLT` tail calls, `RETM`/vararg returns, globals, child
closures, `CAT`/`LEN`/`SETLIST`/`TSETM`, metamethod execution inside XI,
numeric/for loops, FFI, coroutines/yielding across the wrapper C boundary,
JIT/trace replacement and sidecar serialization via `string.dump`/automatic
bytecode persistence (the later explicit `xi.dump`/`xi.preload` tooling is
separate; see `XI_SSA_PRELOAD.md`).

## Implemented files

- `src/lj_xi.h`: `LXIR_VERSION = 3`; new `XI_OP_GETUPVAL`, `XI_OP_CALL`,
  `XI_OP_RETN`; `nopargs`/`off_opargs` packed section and `xi_opargs()`
  accessor; M2 limits (`LXIR_MAX_OPARGS`). IR still stores no raw GC pointers.
- `src/lj_xi_lower.c`:
  - Whitelist/lowering for `BC_UGET`, fixed `BC_CALL` and `BC_RET`.
  - Bytecode validation for upvalue index bounds, CALL result/argument
    encoding (`B` result count, `C` argument count, argument base
    `A + 1 + LJ_FR2`), argument/result register spans, and fixed RET result
    spans.
  - Write-slot scan additions for `BC_UGET` and one-result `BC_CALL` (needed
    for PHI placement).
  - Packing/layout verification for `opargs`; selftest templates/negative
    mutations for M2 operands, spans, defs, offsets, flags, proto bytecode size
    and limits.
  - Verifier structural/dominance/type/provenance updates: `GETUPVAL`/`CALL`
    results are `ANY`; CALL callee/argument and RETN result operands are
    dominated; CALL result defs are non-local table provenance; CALL may have
    no result def; RETN requires `def == XI_NODEF`, `b == XI_NODEF`,
    `2 <= imm <= framesize` and a valid oparg span.
- `src/lj_xi.c`:
  - Runtime `GETUPVAL` reads `orig->l.uvptr[imm]`/`uvval()` with defensive
    bounds/null checks and copies the live `TValue` into the GC-visible SSA
    slot.
  - Runtime `CALL` detects XI wrappers robustly (C closure with function
    pointer `xi_call`, one upvalue, that upvalue a Lua closure whose proto owns
    a verified `LXIR`), recursively executes the callee IR strictly, restores
    caller stack offsets across `lua_checkstack`/GC/stack moves, roots args and
    results on the Lua stack, and truncates results to one or nil.
  - Runtime `RETN` buffers all result `TValue`s in a C stack array before
    lowering `L->top` and copies all results to the Lua stack with no
    allocation between the copies, preserving exact nil/extras counts.
  - `xi_exec` now takes explicit `(orig, pt, xi, nargs, allow_fallback, depth)`;
    local recursion depth is capped at 64. Entry stack reservation accounts
    for both `ndefs` and `framesize` so wide `RETN` writes stay inside the
    reserved stack extent.
  - Fallback/nested-abort semantics preserve M1 counters: the outer wrapper
    increments `fallbacks` once (and `midfallbacks`/`deopts` once for a mid-run
    or nested abort); nested strict failures do not increment counters inside
    `xi_exec`. `executed` counts completed top-level wrapper invocations;
    `xi_insns` counts executed instructions in all entered XI frames.
- `test/v3/xi_ssa_m2.lua`: M2 differential/acceptance/fallback/stats/dump/GC
  harness (default and `-joff`).
- `test/v3/xi_ssa_m0.lua`, `test/v3/xi_ssa_m1.lua`: minimal updates for the
  expanded acceptance set:
  - M0 `reject_upval` now tests an upvalue **write**; `reject_multi` uses a
    `local x, y = pair(...)` CALL with multiple results (still rejected).
  - M1 `twoval` is now compiled and differentially tested (2 fixed returns);
    `bad_upval` tests an upvalue write (still rejected).
- Existing M0/M1 integration hooks (`GCproto.xi`, parser/bcread init,
  `lj_func` free, `jit.xi` registration, Makefile/amalg) already accommodate
  the new IR sections; no additional hook changes were required.

## API and statistics

The Lua API is unchanged:

```lua
local xi = require("jit.xi")   -- also jit.xi
local w, err = xi.compile(fn)
xi.stats()
xi.statsreset()
xi._verify_selftest()
```

All existing numeric fields are preserved: `compiled`, `rejected`,
`fallbacks`, `executed`, `xi_insns`, `reused`, `midfallbacks`, `deopts`.

Semantics with M2 nesting:

- Entry guard/stack failure of the outer wrapper: `fallbacks++`, zero
  `xi_insns`, no `midfallbacks`/`deopts`, `executed` unchanged.
- Successful outer XI call (including nested strict calls): `executed++`
  once for the top-level wrapper completion; `xi_insns` includes every
  executed instruction in outer and nested strict frames; no fallback counters.
- Mid-run guard failure or strict nested abort: `fallbacks++`,
  `midfallbacks++`, `deopts++`, `executed` unchanged; `xi_insns` includes
  instructions executed before the abort (including failed guard attempts).
  Nested strict execution does not increment these counters itself; the outer
  fallback charges them once. If the original caller fallback later invokes a
  wrapper callee again as a fresh top-level call, that is a separate wrapper
  invocation with its own normal stats.
- PHI instructions are counted as one executed IR instruction each per block
  entry; `CALL`/`RETN` are counted like other executed instructions.

## Runtime safety invariants

- **Upvalues**: `GETUPVAL` only reads `uvval()` of the original closure's
  actual `GCupval`. Open upvalues on caller frames and closed cells are both
  supported; `lua_checkstack`/GC stack relocations update open upvalue
  pointers through LuaJIT's normal `resizestack` path. No GC pointer is stored
  in IR; the copied value lives in a GC-marked SSA stack slot (`L->top = vals
  + ndefs`).
- **Strict nested calls**: A target is accepted for strict execution only if
  it is a wrapper C closure created by this runtime (checked by C function
  pointer `xi_call`, one Lua-function upvalue carrying the original closure,
  and a verified sidecar on its prototype). Non-wrapper targets abort before
  argument copying or any call/effect. A nested callee entry/guard/stack/depth
  failure returns `XI_EXEC_FALLBACK`; every enclosing CALL restores its saved
  stack offset and propagates, and the top-level wrapper resets
  `L->top = L->base + nargs` before invoking the original caller once.
- **Effect safety**: Accepted XI functions still cannot mutate any table except
  `TNEW`/`TDUP` tables allocated in the same invocation. `CALL` results and
  `GETUPVAL` results are statically non-local `ANY` values, so writes through
  callee-returned tables or upvalue tables are rejected at compile time. A
  strict abort therefore has no externally visible effect to undo; local
  allocations are discarded.
- **Multiple returns**: `RETN` requires fixed count `n >= 2` and stores all
  result SSA defs in `opargs`. Runtime copies every result (including nil)
  into a temporary `TValue[256]` buffer, lowers `L->top` to the frame argument
  base, then writes exactly `n` results to the Lua stack; no allocation/GC can
  run between the copies. Stack reservation in `xi_exec` covers
  `max(ndefs, framesize)` slots, including the case where RETN repeats one SSA
  value more times than the number of defs.
- **Nested CALL stack layout**: Before extending `L->top` with callee args, the
  caller saves a stack offset (`savestack`) and reserves enough stack for
  args plus the callee's `max(ndefs, framesize)`. After nested success/failure
  it restores that offset with `restorestack`, recomputes `vals` from the
  possibly moved stack, copies the first result (or nil) into the result def,
  and resets `L->top` to the caller SSA frame end.

## Verifier (M2 extensions)

`lj_xi_verify` extends M1 checks with:

- Layout/limits for `nopargs`/`off_opargs`, `flags == 0`, and
  `proto_sizebc == pt->sizebc` alongside existing `proto_sizekgc` and
  upvalue/index validation (`GETUPVAL imm < pt->sizeuv`).
- `CALL`: callee def range, `imm <= framesize`, `opargs` argument span and def
  ranges, result def required only when present, duplicate-def rejection, and
  dominance of callee/argument defs.
- `RETN`: terminator/no def, `b == XI_NODEF`, `2 <= imm <= framesize`,
  `opargs` result span/defs, and dominance of result defs.
- Type inference: `GETUPVAL` and `CALL` result defs are `ANY`; no parameter
  entry guard is imposed merely by passing a value to CALL or reading it from
  an upvalue. Runtime guards still check actual values.
- Local-table provenance fixed point treats CALL/GETUPVAL result defs as
  non-local; MOV/PHI propagation preserves that, so TSET bases derived from
  CALL/upvalue results are rejected.
- `_verify_selftest()` known-good M2 templates (`GETUPVAL`+one-result
  `CALL`+`RETN(2)` and zero-result `CALL`+`RET0`) plus negative mutations for
  bad upvalue index/operands, CALL callee/arg/result defs/spans/counts,
  RETN count/operands/fields, opargs offset, layout flags/proto size/limits,
  and missing/extra CALL result defs.

## Tests

`test/v3/xi_ssa_m2.lua` covers (default and `-joff`):

- Closed/open upvalue reads, live mutation, multiple upvalue ordering, nil and
  false values, GC during open/closed cell lifetime, upvalue table raw reads
  and metatable fallback, rejection of upvalue writes/assignments and upvalue
  table stores.
- Fixed multiple returns: 0/1/2/3/64 results, nil padding/truncation, table
  identity, local-table returns, GC stress, 64 repeated SSA values in one
  `RETN`, branch-selected `RET0`/`RET1`/`RETN` dynamic counts, and reloaded
  dumped functions with nil upvalue cells plus `debug.setupvalue` live reads.
- Strict nested calls: upvalue/parameter/result-chained callees, wrappers with
  distinct captured closures, callee upvalue reads, extra/missing/zero args,
  zero/one/many/nil-first callee result truncation, statement calls with zero
  results, calls in loops/PHIs/branches, caller-local table arguments,
  caller post-call guards, three-level chains, recursion depth cap fallback
  and 200-deep exact result.
- Abort semantics: non-wrapper Lua/C/fast targets abort before invocation
  (side-effect counters prove single fallback execution), original caller
  restarts from scratch once preserving multi-return/error behavior, nested
  entry fallback with metatable invokes metamethod once, nested mid-run guard
  failure preserves exact error messages, outer entry fallback keeps zero
  `xi_insns`/`midfallbacks`/`deopts`.
- Rejection corpus: multi-result CALL, CALLM nested result pass, tail calls,
  vararg/tail calls, child closures and write-through-CALL-result tables.
- Dump stability before/after compile/reject/reload for new shapes; GC
  lifetime stress of wrappers/upvalues; M2 verifier selftest true.

## Remote validation

Only remote workspace `luajit3_xi_m2` was used through `owbuild.py`,
serialized with `flock /workspace/luajit3/run.lock`, with numeric `.relver`
injected and `make clean && make -j8` (no local build/test, no CNB, no other
workspace touched).

Results (base `52272a4`, implementation `08edfd8`, tests `13e36a9`):

- Clean build `make clean && make -j8`: success, no compiler errors/warnings.
- `./src/luajit test/v3/xi_ssa_m0.lua` and `-joff`: PASS.
- `./src/luajit test/v3/xi_ssa_m1.lua` and `-joff`: PASS.
- `./src/luajit test/v3/xi_ssa_m2.lua` and `-joff`: PASS.
- Old verifier-owned independent M0/M1 diff harnesses (not edited here) now
  report only expected acceptance differences for the four M2-lifted cases
  (`upvalue_add`, `upvalue_bool`, `multi_ret`, `multi_ret_nil`):
  `xi_ssa_diff.lua` checks=13285 failures=18 and
  `xi_ssa_m1_diff.lua` checks=8273 failures=18, all compile/rejection/stats
  expectation mismatches for those four cases; no differential result or GC
  failures were observed. Their M2 successors must remove those from the
  negative corpus and add M2 positive/negative coverage.

## Known limitations and conservative choices

- Nested strict calls are limited to XI wrapper targets; every other target
  (including regular Lua functions, C/fast functions, or original closures not
  wrapped by `xi.compile`) aborts to original caller execution even when it
  would be semantically safe to call directly.
- Recursion depth is capped locally at 64 `xi_exec` frames; deeper recursion
  aborts and falls back, so call chains beyond the cap execute original
  bytecode once at the fallback point (exact result/error preserved, but not
  fully on the XI path).
- Fixed multiple returns are supported for `BC_RET` only; calls whose bytecode
  requests zero or one result are supported, while multi-result CALL/CALLM,
  tail calls and RETM/vararg returns remain rejected.
- Upvalue reads are live and therefore runtime type/table guards may fall
  back if the cell's value changed to an unsupported type/metatable after
  compile; fallback is exact.
- Coroutines/yielding across the C wrapper boundary remains outside scope
  (same LuaJIT C-call-boundary limitation as M0/M1); error traceback frames may
  differ from direct calls, as documented for M0/M1.
- Sidecar IR is still not serialized by `string.dump`/automatic bytecode
  persistence; dumped/reloaded functions lower independently, and loaded
  closures have nil upvalue bindings until set (tested with
  `debug.setupvalue`). Explicit `xi.dump`/`xi.preload` canonical blob tooling
  exists separately (see `XI_SSA_PRELOAD.md`), but it is not automatic bytecode
  persistence.
