# XI-SSA M0: executable per-function CFG-SSA IR

## Scope

M0 adds an opt-in sidecar SSA IR to LuaJIT v3, attached to a `GCproto` by
`require("jit.xi").compile(fn)`. It is a deliberately small, verifiable slice:
lowering from the official `GCproto` bytecode (not parser AST), static
verification, and a C interpreter executing the IR directly over real Lua stack
`TValue` slots. Accepted numeric-only calls do not re-enter the bytecode
interpreter. Default LuaJIT semantics and bytecode dumps are unchanged.

## Implemented files

- `src/lj_xi.h`: immutable `LXIR` layout, scalar constants, blocks, PHIs,
  instruction opcodes, limits, and public prototypes.
- `src/lj_xi_lower.c`: bytecode whitelist validation, reachable CFG/basic-block
  construction, dominators, dominance-frontier PHI insertion for loop/branch
  carried locals, SSA renaming, source PC/line recording, packed immutable IR,
  verifier (layout/CFG/dominators/uses/PHI arity and dominance/scalar types),
  and `_verify_selftest` negative cases.
- `src/lj_xi.c`: bytecode-free XI interpreter, wrapper C closure with numeric
  precheck and original-function fallback, `require("jit.xi")` API, counters,
  and GC lifetime handling.
- `src/lj_obj.h`: optional `GCproto.xi` `MRef` (initialized NULL by parser and
  bytecode reader; freed by `lj_func_freeproto`; not serialized by
  `string.dump`/automatic bytecode persistence; explicit `xi.dump`/`xi.preload`
  tooling is separate, see `XI_SSA_PRELOAD.md`).
- `src/lj_parse.c`, `src/lj_bcread.c`, `src/lj_func.c`, `src/lib_jit.c`,
  `src/Makefile`, `src/Makefile.dep`, `src/ljamalg.c`: hook, registration,
  build, and dependency wiring.
- `test/v3/xi_ssa_m0.lua`: differential, rejection, dump/reload, verifier,
  GC/lifetime, pcall/error and hot-caller tests.

## API

```lua
local xi = require("jit.xi")   -- also exposed as jit.xi when jit is loaded
local w, err = xi.compile(fn)  -- Lua function only; nil, error string on reject
xi.stats()                     -- compiled, rejected, fallbacks, executed,
                               -- xi_insns, reused
xi.statsreset()
xi._verify_selftest()          -- true or raises on verifier selftest failure
```

The wrapper keeps the original function as a C-closure upvalue. On entry it
checks every fixed parameter (`numparams`) is a Lua number; extra arguments are
allowed and ignored. If any fixed parameter is missing or non-number, it
increments `fallbacks` and calls the original function with all original
arguments **before any XI effect**. Otherwise it increments `executed`, runs
only XI instructions, and returns the XI scalar result. Compiling an already
compiled prototype reuses its immutable IR (counted as `reused`).

## M0 accepted subset

- Single fixed-argument function prototype, no upvalues/varargs/child protos,
  no GC constants (`string`, table, closure, cdata, etc.), no globals, calls,
  tables, strings, FFI, metamethods, coroutines or tail calls.
- Numeric parameters; locals/constants limited to number, boolean and nil
  scalars (statically checked).
- `MOV`, `KSHORT`, `KNUM`, `KPRI`, `KNIL`, numeric `ADD/SUB/MUL/DIV/MOD`
  (`VV/VN/NV`), `UNM`, `NOT`, numeric/boolean/nil comparisons
  (`ISLT/ISGE/ISLE/ISGT/ISEQ*/ISNE*`), tests `IST/ISF/ISTC/ISFC`,
  `LOOP`/`JMP`, `RET0`, `RET1`.
- Structured scalar control flow: `if`/else, `while`, `repeat/until`,
  `break`, and `and`/`or` short-circuit bytecode shapes, including PHIs for
  loop-carried and branch-merged locals. (Unsupported operations inside any
  shape still reject the whole function cleanly.)
- Parser-generated comparisons with their paired `JMP`; taken/fallthrough
  successors follow LuaJIT's branch semantics.
- Other bytecode (including numeric `for`, calls, table/string/global ops,
  extended ops, or already JIT-patched `ILOOP`/`IFUNCF` bytecode) is rejected
  cleanly with `nil, error`.

## Numeric fidelity

Arithmetic uses `lj_vm_foldarith` (the same helper as VM/parser numeric
operations) for `add/sub/mul/div/mod`, including floor-modulo semantics for
negative operands and `-0`/NaN/Inf. Unary minus and equality comparisons use
scalar Lua number semantics. Ordered branch predicates match LuaJIT's
paired-JMP bytecode semantics: `ISLT` branches on `x < y`, `ISLE` on `x <= y`,
and `ISGE`/`ISGT` on `!(x < y)` / `!(x <= y)` (branches on unordered/NaN), which
is required for inverted parser conditions such as `while i < n`. Constants
retain raw IEEE-754 values in the sidecar (no GC pointers are stored). `-0`,
NaN, infinities, negative modulo, and large values are covered by differential
tests.

## Verification

`lj_xi_verify` runs during compile before attaching any code. It validates
layout/offsets/size/limits, block instruction/PHI/predecessor ranges, CFG
edge/predecessor consistency and reachability, single entry with no
predecessors, SSA definition uniqueness, terminator placement, PHI arity and
predecessor-indexed arguments, dominance of every operand and PHI input,
and conservative abstract scalar types per instruction (arithmetic requires
numbers; comparisons produce booleans; branches/returns accept scalar values).
`_verify_selftest` constructs a known-good diamond/PHI template and checks
negative mutations for malformed magic/layout/limits/CFG/terminators/SSA
duplicates/dominance/PHI arity/target/dominance/types/constants.

## Build and test

```sh
make clean && make -j8
./src/luajit test/v3/xi_ssa_m0.lua
./src/luajit -joff test/v3/xi_ssa_m0.lua
```

Existing regression tests can be run alongside, e.g.:

```sh
./src/luajit test/v3/test_idiv_bitmm.lua
./src/luajit test/v3/test_syntax_edges.lua
./src/luajit test/v3/dump_compat.lua
V3_QUICK=1 ./test/v3/run.sh
```

Validation status: clean remote build with no compiler warnings, M0 test passes
under default JIT and `-joff`, targeted regressions pass, and the quick v3
regression suite (`run.sh`) exits 0 with both JIT modes.

## Explicit non-goals

M0 does not implement the full Lua language, calls/returns with multiple values,
tables/strings/upvalues/globals, metamethods, deoptimization, JIT integration or
unification of the trace compiler with XI, interpreter bytecode replacement,
debug hooks/line stepping in XI frames, or any new bytecode dump/load
serialization for XI IR as part of the M0 milestone. A reloaded dump must lower
again independently. (The later explicit `xi.dump`/`xi.preload` tooling is
documented in `XI_SSA_PRELOAD.md`; it is not automatic bytecode persistence and
`string.dump` still carries no sidecar.)

## Known risks / limitations

- Static typing is conservative: a merge of number/nil or number/boolean types
  can reject a typed arithmetic later even if a particular dynamic path is
  numeric. Rejection is preferred to miscompilation.
- Functions with JIT-patched bytecode (`PROTO_ILOOP` / `ILOOP`/`JLOOP` or
  `IFUNCF` headers) are rejected rather than normalized.
- `stats` are process-global C counters shared by all Lua states in one host;
  `statsreset` resets them globally. M0 tests are single-state.
- The C interpreter is a direct block/PHI walker with scalar `TValue` slots; it
  is not machine-code generated and M0 intentionally has no deopt/guard
  metadata beyond the wrapper's fixed-parameter check.
- `xi.compile` retains the original Lua function through the wrapper upvalue;
  the sidecar is freed with its `GCproto` when all closures/protos referencing
  it become unreachable.
