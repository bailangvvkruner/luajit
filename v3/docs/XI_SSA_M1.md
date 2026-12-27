# XI-SSA M1: real values, strings, tables and guarded fallback

## Scope

M1 extends the opt-in, verifier-checked CFG-SSA sidecar from M0 to real Lua
values and the first table/string subset, while keeping the same API and
bytecode-dump contract:

- Parameters and SSA values are general Lua `TValue`s (numbers, booleans, nil,
  strings, tables, and opaque GC values passed through or stored as data).
- String constants are represented by their integer index into the owning
  prototype's GC constant table; no GC pointers are stored in the IR.
- Local tables can be allocated with `BC_TNEW`/`BC_TDUP`, read and written with
  raw `TGETV/TGETS/TGETB` and `TSETV/TSETS/TSETB`.
- Input tables can be read raw. Any table with a metatable takes an exact
  fallback, either at entry or at the runtime read guard.
- Numeric/equality/ordered-comparison guards and table/key guards fall back
  mid-run safely because accepted XI functions cannot perform an externally
  visible effect before returning.

Deliberate M1 non-goals remain calls, globals, upvalues, varargs, multiple
returns, numeric/for loops, `CAT`/`LEN`/`SETLIST`/`TSETM`, `^`/`//`/bitwise
operators, FFI, coroutines, tail calls, metamethod execution inside XI, JIT/VM
replacement, or sidecar serialization via `string.dump`/automatic bytecode
persistence (M1 has no sidecar serializer; the later explicit `xi.dump`/
`xi.preload` tooling is separate — see `XI_SSA_PRELOAD.md`).

## Implemented files

- `src/lj_xi.h`: M1 IR (`LXIR_VERSION = 2`), `XI_C_STR`, string/table/index
  helpers (`xi_kgc`, `XI_TNEW_ASIZE`, `XI_TNEW_HBITS`), table opcodes,
  `proto_sizekgc`, per-parameter entry guard bits (`XI_PREQ_NUM`,
  `XI_PREQ_TAB`) and packed `off_paramreq` section. `lj_xi_verify` now receives
  the owning `GCproto *` for GC-constant validation.
- `src/lj_xi_lower.c`: bytecode validation/lowering for `KSTR`, `TNEW`, `TDUP`,
  `TGETV/TGETS/TGETB`, `TSETV/TSETS/TSETB` and string comparisons
  `ISEQS/ISNES`; parameter entry guard analysis; verifier extensions for
  prototype GC constants, M1 types, local-table provenance, TSET base
  restrictions, operand encoding and guard metadata; expanded
  `_verify_selftest` templates and negative mutations.
- `src/lj_xi.c`: C interpreter for general `TValue`s, raw table reads/writes,
  GC rooting/allocation steps, table write barriers, guarded mid-run fallback,
  entry guard checks, string equality, and M1 statistics fields.
- `src/Makefile.dep`: manual dependency update for `lj_tab.h`/`lj_str.h` in
  `lj_xi.o` (no generated depend run).
- `test/v3/xi_ssa_m1.lua`: M1 differential, rejection, guard/fallback,
  metatable, unsupported-key, dump/reload, GC/write-barrier, wide-string-index
  and stats tests.
- `test/v3/xi_ssa_m0.lua`: minimal M0 negative-corpus update (`reject_table`
  now uses `#t`, which remains outside M1); all M0 numeric/fallback/stats
  contracts are preserved.
- Existing M0 integration hooks (`GCproto.xi`, parser/bcread init, `lj_func`
  free, `jit.xi` registration, `Makefile`, `ljamalg.c`) need no further edits.

## API and statistics

The Lua API is unchanged:

```lua
local xi = require("jit.xi")   -- also jit.xi
local w, err = xi.compile(fn)
xi.stats()
xi.statsreset()
xi._verify_selftest()
```

M0 stats keys are preserved: `compiled`, `rejected`, `fallbacks`, `executed`,
`xi_insns`, `reused`. M1 adds numeric `midfallbacks` and `deopts` (both count
mid-run guard fallbacks; `deopts` is an alias counter for later deopt work).

Semantics:

- Entry fallback (missing/wrong numeric parameter, or a table-with-metatable
  parameter required by a raw table read): `fallbacks++`, zero XI instructions
  executed (`xi_insns` unchanged), `executed` unchanged.
- XI execution counts every executed non-PHI instruction; each entered
  block's PHIs are also counted as one executed IR instruction each. A
  completed XI return (including `RET0`) increments `executed`.
- Mid-run guard fallback: `fallbacks++`, `midfallbacks++`, `deopts++`,
  `executed` unchanged, and `xi_insns` includes instructions executed before the
  guard failed. The original Lua function is then called with the same
  arguments and original result/error semantics.

## Accepted M1 bytecode subset

In addition to the M0 subset:

- `BC_KSTR`: string constant from prototype `KGc` index.
- `BC_TNEW`: local table with decoded `hbits << 11 | asize` (0x7ff maps to
  0x801). Validated against `LJ_MAX_ASIZE`/`LJ_MAX_HBITS`.
- `BC_TDUP`: copy of a prototype `GCtab` template constant via
  `lj_tab_dup`; the template is rooted by the prototype.
- `BC_TGETV` (table + register key), `BC_TGETS` (string constant key),
  `BC_TGETB` (0..255 integer key).
- `BC_TSETV` (value + table + register key), `BC_TSETS` (value + table + string
  key), `BC_TSETB` (value + table + byte key).
- String equality/inequality comparisons `BC_ISEQS`/`BC_ISNES` (in addition to
  M0 `ISEQV/ISEQN/ISEQP` and ordered numeric comparisons).
- All other bytecodes and prototype flags remain rejected cleanly with
  `nil, error` (including table-creating call/multi-return shapes, `TSETM`,
  `SETLIST`, `CAT`, `LEN`, upvalue/global ops, child protos and patched JIT
  bytecode headers).

Table constant templates may contain only what parser/bytecode loader builds;
all prototype GC constants must be strings or tables, otherwise compilation is
rejected conservatively. String constants store only a prototype `KGc` index;
the runtime resolves them through `proto_kgc(pt, ~(ptrdiff_t)idx)`.

## Entry guards and local-table provenance

Lowering derives per-parameter entry guard bits (`XI_PREQ_NUM`,
`XI_PREQ_TAB`) from SSA use patterns and stores one byte per parameter in the
packed IR:

- Parameters whose values flow through `MOV`/PHI into arithmetic or ordered
  comparison operands require a Lua number (`XI_PREQ_NUM`).
- Parameters whose values flow into a raw table-read base require a table with
  no metatable (`XI_PREQ_TAB`).
- Passthrough, truthiness, `NOT`, equality/inequality, branch conditions and
  table values are unguarded and accept any `TValue`.
- Conflicting `NUM`+`TAB` requirements on one parameter reject compilation.
- The verifier recomputes the requirements independently and rejects IR whose
  stored guard bytes differ.

Because guards are derived before execution, entry fallbacks happen before any
XI instruction or effect. Some guards remain dynamic and are checked at runtime
(for example a table read whose base is a value loaded from a local table, a
numeric operand loaded from a table, or equality on non-primitive values).

Local table writes are only legal on a value proven to be a local table:
`TNEW`/`TDUP`, propagated through `MOV` and PHI only when every incoming PHI
value is local. The verifier computes this as a greatest fixed point by
propagating every non-local definition to dependent `MOV`/PHI definitions and
rejects any `TSETV/TSETS/TSETB` whose base is not local. Consequently a
parameter table (even one that happens to be passed around) and a table loaded
from another table can never be mutated by XI. Local tables cannot escape
before the final `RET0`/`RET1`; the single local table allocation path has no
metatable and cannot receive one without a rejected call/global op.

## Verifier (M1 extensions)

`lj_xi_verify(L, pt, xi, ...)` validates:

- Layout/limits/offset/size, including `proto_sizekgc == pt->sizekgc` and the
  new `off_paramreq` section.
- Constant pool tags; string constants must index a prototype `GCstr`; table
  templates used by `TDUP`/`TSETS/TGETS` key operands must index `GCstr`/`GCtab`
  as appropriate.
- All M1 instruction operand ranges, string/byte key encodings, TNEW size
  bounds, TDUP template tag, non-def store instructions and CFG/dominance rules.
- Per-definition abstract types over bit sets for nil, bool, number, string,
  table, other and `ANY`: table read results are `ANY`; table allocations are
  table; arithmetic is number; comparisons/NOT are boolean; parameters are
  number/table/any according to entry guards; PHIs are the union of inputs.
  Arithmetic/ordered comparisons require a numeric type bit, table reads/TSET
  bases require a table type bit, and stores must have local-table base
  provenance.
- Entry guard metadata equals the independently derived parameter requirements.
- Existing structural, SSA, dominance and PHI checks remain.

`_verify_selftest` now includes the M0 diamond template plus known-good M1
single-block table/string and diamond local-table-PHI templates, and negative
mutations for bad string constant tag/index, bad TNEW size, bad table read base
type, illegal store to a non-local table (including a PHI mixing a parameter and
a local table), invalid table read/store operand defs, bad string key indices
and bad parameter guard metadata.

## Runtime and safety invariant

The interpreter keeps SSA values in `TValue` slots on the Lua stack
(`L->top = vals + ndefs`) so GC sees and updates them. Pointers into the slot
array are recomputed after any allocation that can trigger GC/stack changes.
`lj_gc_check_fixtop` runs before `TNEW`/`TDUP` allocations to drive incremental
GC as VM table allocation does. `lj_tab_new`/`lj_tab_dup` allocate fresh local
tables; template tables stay rooted by the prototype. Every raw table store
copies the value into the slot returned by `lj_tab_set`/equivalent and then
calls `lj_gc_barriert(L, t, dst)` (mandatory for black/white incremental GC).

Raw read/write policy is exact and conservative:

- Table base must be a table with `metatable == NULL`; otherwise fallback.
- Input/direct-parameter table bases are checked at entry by `XI_PREQ_TAB`; a
  loaded-table base with a metatable triggers a mid-run guard fallback before
  any read/mutation.
- `TGETV/TSETV` keys support strings, booleans, integers and non-NaN numbers;
  nil, NaN and other key types take fallback so LuaJIT's exact write errors or
  raw-key semantics are preserved by the original function.
- `TGETS/TGETB/TSETS/TSETB` use the parser-provided string/byte keys directly.
- Primitive equality handles nil/bool/number/string; tables/functions/other GC
  values (including `__eq` cases) fall back. Ordered comparisons guard both
  operands as numbers with LuaJIT paired-JMP semantics.

Mid-run fallback safety invariant:

> An accepted XI function has no observable external effect before returning.
> It cannot perform calls, global/upvalue accesses, closure creation, varargs or
> multi-returns, string/table conversions (`CAT`/`LEN`/`SETLIST`/`TSETM`), or
> store into any non-local table. Raw table reads have no side effects (and
> metatabled tables fall back before reading). The only mutated tables are
> fresh local allocations that are unreachable from outside the XI frame and
> are discarded when execution falls back. Therefore restarting the original
> function with the same arguments produces the same result/error as LuaJIT.

On fallback, the wrapper resets `L->top = L->base + nargs`, increments the
fallback counters and invokes the original function through the same
`lua_call` mechanism as M0, preserving exact argument count, results and error
messages. The original closure remains the C wrapper's upvalue so the prototype
and its constants stay alive for the sidecar lifetime.

## Tests

`test/v3/xi_ssa_m0.lua` (updated minimally) and `test/v3/xi_ssa_m1.lua` cover:

- General `TValue` passthrough, truthiness, logical `and`/`or`, PHI selection,
  table/function/coroutine values stored and returned through tables.
- String constants, string equality/inequality, string table keys, table
  templates with string/nil-marker entries, and a generated function with more
  than 255 distinct string constants (`KSTR`/wide constant index path).
- `TNEW`/`TDUP`, `TGETV/TGETS/TGETB`, `TSETV/TSETS/TSETB`, local-table loops,
  nested local tables, local-table PHIs, returned local tables, and exact
  comparison with original functions.
- Input-table raw reads, missing/non-table arguments, metatable/`__index`
  fallback, loaded-table mid-run metatable guard fallback, `__eq` metamethod
  fallback, nil/NaN/table/function/unsupported-key fallbacks, and coercion /
  arithmetic/ordered-comparison mid-run fallbacks checked via `pcall`.
- Clean effect-safety rejection for stores to parameters, `MOV` aliases, loaded
  tables and mixed local/input PHIs; calls, globals, upvalues, methods,
  `CAT`, `LEN`, numeric for loops, multiple returns, varargs and closures.
- Dump stability before/after compile (including deterministic `string.dump`
  with `TDUP` templates), reload and recompile of dumped functions, and
  differential behavior.
- GC/lifetime stress: write-barrier stress with aggressive incremental GC,
  5000-iteration XI allocation loop, wrapper/loadstring churn after
  `collectgarbage`, and string/table identity.
- Stats contracts for entry fallback, successful execution, mid-run fallback
  and new numeric fields; verifier selftest true.

## Remote validation

Only remote workspace `luajit3_xi_m1` was used (no local compile/test, no
other workspace touched). Commands were wrapped in
`flock /workspace/luajit3/run.lock timeout ...`. Validation results:

- Clean remote build `make clean && make -j8`: success, no compiler warnings.
- `./src/luajit test/v3/xi_ssa_m1.lua` and `-joff`: PASS (repeated 3x each).
- `./src/luajit test/v3/xi_ssa_m0.lua` and `-joff`: PASS.
- Regressions default and `-joff`: `test/v3/test_idiv_bitmm.lua`,
  `test/v3/test_syntax_edges.lua`, `test/v3/dump_compat.lua` all pass.
- `V3_QUICK=1 timeout 300 env LUA_PATH= LUA_INIT= sh test/v3/run.sh`: all
  non-XI tests pass; verifier-owned `test/v3/xi_ssa_diff.lua` reports 122
  expected failures because it still asserts M0 rejection/fallback behavior
  for now-accepted M1 cases (not edited here):
  - `fb_not` vectors 7-12 and `fb_identity` vectors 5-10,12 expect non-number
    fallback stats/zero XI insns, but M1 intentionally executes passthrough and
    truthiness cases (stats + `xi_insns` differences only; results match).
  - Negative corpus cases `table_ctor`, `table_param`, `string_const`,
    `string_cmp` are now accepted by M1; repeater/GC negative loops reuse the
    same corpus and therefore report compile-success stats differences.
  No differential result mismatches were reported; verifier must update its
  harness for M1.
- ASan/UBSan (`V3_ASAN_SKIP_SELFHOST=1 V3_JOBS=8 V3_ASAN_STRICT_UB=0`,
  `detect_leaks=0`): sanitizer build passed (24s); `xi_ssa_m0.lua` and
  `xi_ssa_m1.lua` pass in both modes with no ASan errors (only tolerated
  recoverable core UBSan diagnostics); `xi_ssa_diff.lua` shows the same 122
  old-harness expectations, causing the script's aggregate test check to fail
  but no sanitizer finding in M1 code.

## Known limitations and conservative choices

- Raw table writes are restricted to freshly allocated local tables. Mutating
  a table loaded from a local table (even if it is actually local at runtime)
  is rejected because provenance is static; this keeps the escape/safety
  invariant simple.
- Tables with metatables always fall back for raw reads, including when the
  requested raw field exists. This is conservative but exact.
- Equality on tables/functions/userdata/threads always falls back (so `__eq`
  semantics are exact); only nil/bool/number/string equality executes in XI.
- Ordered comparisons only execute for numeric operands; string/other ordered
  comparisons reject at compile time or fall back through later loads.
- A parameter used both as a number and as a raw table base is rejected as a
  conflicting entry requirement.
- GC finalizers/weak tables during internal table allocation are only affected
  at GC scheduling level; no external Lua reference exists to any local table
  before return, so mid-run fallback remains semantically restartable.
- Stats are process-global as in M0; `midfallbacks` and `deopts` both count
  mid-run fallbacks in M1. Sidecar IR is not serialized by `string.dump`/
  automatic bytecode persistence; reloaded dumps lower independently. The
  explicit `xi.dump`/`xi.preload` canonical blob tooling is documented
  separately in `XI_SSA_PRELOAD.md`.
