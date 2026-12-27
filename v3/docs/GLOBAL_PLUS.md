# LuaJIT v3 Global+ (load-time binding)

Global+ is an optional, default-off load-time binding pass for LuaJIT v3. It
resolves read-only global/module paths such as `math.abs`, `math.pi`,
`string.format`, `table.insert`, nested `a.b.c` paths, and fields/methods of
top-level `require` aliases to constants at parse/load time. The resulting
bytecode keeps the live runtime assignment semantics, but subsequent compiled
reads use the values captured when the chunk was loaded.

The pass is intentionally conservative: unresolved or dynamic paths fall back
to ordinary `GGET`/`TGETS` bytecode, assignment targets are never bound, and
enabling Global+ never changes the bytecode or behavior of chunks compiled
with it off.

## Switch and scope

### Standalone launcher (`src/luajit`)

| Switch | Effect |
|---|---|
| `--global-plus` | Enable binding and normal (warning-only) linter |
| `--global-plus-strict` | Enable binding and strict linter (diagnostics are load errors) |
| `--global-plus=on`, `--global-plus=1` | Same as `--global-plus` |
| `--global-plus=strict`, `--global-plus=2` | Same as `--global-plus-strict` |
| `--global-plus=off`, `--global-plus=0` | Force off, overriding the environment |

Environment variable `LUAJIT_GLOBAL_PLUS` is read when no explicit CLI mode is
given (and `-E`/no-env is not active): `strict`/`2` selects strict mode,
`0`/`off`/`no`/empty is off, and any other non-empty value enables normal
Global+. CLI switches take precedence over the environment; when switches are
repeated, the last one wins. `--global-plus` and `--global-plus-strict` are
also accepted with `-b`/`-bl`.

The mode is applied before library initialization and reaches parser loads for
`-e` chunks, script files, stdin/REPL input, and `require`/`loadstring` chunks.
The switch is intentionally opt-in from standalone `src/luajit.c`:

- Embedded `luaL_loadstring`/`luaL_loadbuffer`/`luaL_loadfile` calls default to
  Global+ **off**.
- Embedded hosts can opt in per VM with
  `luaJIT_setglobalplus(L, LUAJIT_GLOBAL_PLUS_ON|STRICT|OFF)` (declared in
  `src/luajit_rolling.h` / generated `src/luajit.h`; implemented in
  `src/lj_dispatch.c`).
- Loading precompiled bytecode bypasses the parser, so its constants and
  behavior are unchanged by the parse-time switch.
- With Global+ off (the default), parser/compiler output is byte-for-byte
  identical to baseline `b82d612` (verified below).

## Binding rules

### What is bound

For a read expression rooted at a global variable in the current function
environment, the parser walks static dot-string suffixes and resolves each
segment against the live tables available at load time.

- `math.abs`, `math.pi`, `string.format`, `table.insert`, `os.clock`
- Nested table paths: `gp_chain.a.b.c`, `gp_chain.a.b.f`
- Calls and method calls: `math.abs(x)`, `string.format(...)`,
  `m.add(a, b)`, `m:method(x)`
- Values: booleans, numbers, strings, tables, functions, cdata, and tables
  reached through metatable-free module tables.
- `math.pi` and other numeric constants participate in the existing parser
  constant folder (for example `math.pi * 2` folds into a single numeric
  constant).

Values are snapshotted at chunk load time:

```lua
local readx, callf = loadstring([[
  local function readx() return gp_global.x end
  local function callf(v) return gp_global.f(v) end
  return readx, callf
]])()
_G.gp_global.x = 100
_G.gp_global.f = function() return -1 end
assert(readx() == 10)       -- load-time value
assert(callf(5) == 6)       -- load-time function
```

Replacing a global variable or mutating/replacing fields of its table does not
affect already-compiled bound reads or calls. A newly loaded chunk resolves
against the then-current values.

### What is never bound

- **Assignment targets are always dynamic.** Plain assignment, parallel
  assignment, compound assignment (`+=`, `..=`, etc.), and global function
  definitions (`function g.f()`, `function g:m()`) materialize the live
  global/table chain. For example, `math.abs = replacement` writes the real
  `math` table; `rawget(math, "abs")` observes the replacement.
- Reads after writes **within the same chunk** still use the load-time
  snapshot emitted when that chunk was parsed. The write itself updates the
  live global/table. A separately parsed chunk sees the updated value. This is
  the direct consequence of load-time binding; see *Limitations*.
- Dynamic indexing (`t[key]`, `t["literal"]`), values produced by calls,
  locals/upvalues that are not hoisted require aliases, and paths whose root
  is absent during parsing fall back to ordinary dynamic bytecode. A fallback
  read can still observe globals/tables created later at runtime.
- Non-table intermediates (`math.pi.x`, `io.stderr.write`) and unresolved
  paths emit their normal runtime chain and raise the usual runtime errors (or
  invoke `__index`) where applicable.
- Path key counts and binding/vector sizes are capped (`GP_MAXVEC` 65536);
  overflow falls back to dynamic bytecode.

### Colon method calls

For a path `obj:method(args)`, Global+ binds the `obj` chain and the method
function lookup `obj.method` as load-time constants while still evaluating the
object as the runtime `self` argument and evaluating all call arguments
normally. If the object path is unresolved or the alias is reassigned, the
normal dynamic method bytecode is emitted instead.

## Top-level `require` hoisting

Top-level `local m = require "mod"` and `local m = require("mod")` in the main
chunk (not inside a function/block, a single local name, single string literal
argument, one return value) are eagerly resolved while parsing:

- The parser calls the environment's `require` under `lua_pcall` protection,
  saves/restores `L->status` and `L->top`, and anchors GC values in a parse-root
  table so GC during compilation is safe.
- A per-VM guard chain (`global_State.gp_reqguard`) detects an in-progress
  module requiring itself or a cycle, skipping eager loading so parsing
  cannot recurse indefinitely. Runtime `require` then produces the normal
  module loop/previous-error behavior.
- If the eager require fails (missing module, module error, cyclic error) or
  `require` is not available in the current environment, the previous
  `package.loaded[modname]` value is restored and the chunk falls back to the
  ordinary runtime `require` bytecode. Loadstring succeeds; the runtime call
  raises the normal error.
- If it succeeds, the module result is cached by `require` as usual. The
  runtime `require` call remains in the bytecode and hits the cache: the module
  side effect runs once and returns the same module instance.
- For table module results, the alias registers a deferrable binding: later
  read-only `m.field`, nested `m.sub.field`, and `m:method` sites use load-time
  snapshots. Assigning the alias anywhere in the chunk or a nested closure
  marks it `VSTACK_VAR_RW` and patches all those sites to their dynamic
  fallback paths.
- Non-table module results (functions, strings, booleans, `true` for a module
  that returns nothing) keep the cached result and runtime require behavior,
  and field reads remain dynamic.
- Non-top-level requires, `do` blocks, multi-variable `local` statements,
  `const` aliases, non-literal/dynamic module names, and calls with extra
  arguments are not hoisted.
- Module table results with metatables still bind existing raw fields where
  safe, but missing-field diagnostics are suppressed and missing lookups fall
  through the metatable at runtime.

## Linter

Diagnostics are collected during parsing and emitted when the outermost main
chunk finishes successfully.

- **Normal mode**: writes warnings to `stderr` and still returns the compiled
  function. Examples:
  - `file:line: Global+: missing field 'math.abz'`
  - `file:line: Global+: unknown global 'nope_xyz'`
- **Strict mode**: the same diagnostics become load errors through
  `lj_err_lex`:
  - `[string "..."]:1: Global+: missing field 'math.abz'`
  - `[string "..."]:1: Global+: unknown global 'nope_xyz'`

### Missing fields

Missing-field diagnostics are only emitted for definitely known module
tables: roots whose table matches `package.loaded[root]` (standard libraries
such as `math`, `string`, `table`, `os`, `debug`, etc.) and resolved top-level
require aliases. They are suppressed when:

- the table has a metatable (`io.stderr.write`, custom `__index` modules);
- an intermediate value is not a table (`math.pi.x`);
- the path is under `package.loaded`, `package.preload`, `package.loaders`, or
  `package.searchers`;
- the root is `_G`;
- the same path is statically assigned in the chunk (including alias fields
  such as `m.value = v` and `_G.foo = v`);
- the alias was reassigned or the chunk is otherwise unresolved.

### Unknown globals

Strict mode errors on ordinary globals that are not:

- a local variable or parameter in scope (including `local`/loop/function
  shadowing);
- statically assigned somewhere in the chunk (`foo = ...`, `function foo()`,
  `_G.foo = ...`);
- a standard Lua/LuaJIT global (`arg`, `_G`, `gcinfo`, `_VERSION`, all base
  library functions, `math`, `string`, `table`, `bit`, `io`, `os`, `debug`,
  `coroutine`, `package`, `jit`, `ffi`, etc.);
- inside dynamic code (`t.x`, `_G[expr]`, method calls), which is not flagged.

The linter is conservative and syntactic; it does not attempt full data-flow
analysis. In particular `rawset(_G, "x", 1)` and non-literal bracket
assignments are not recognized as statically assigned globals.

## Representation, JIT, and dump policy

### Bytecode and VM/JIT

No new bytecode opcode is added; `BC__MAX`, opcode numbering, dispatch sizes,
and `BC_FUNCF` boundaries are unchanged.

- Primitive values use existing `KSHORT`/`KNUM`/`KSTR`/`KPRI` constants.
- GC values (tables, functions, strings, cdata) reuse `BC_KCDATA` with a
  **dynamic GC type tag** derived from the GC object header `gct` field at
  runtime. x64 and the other VM backends extract `gct`, invert it to the
  `LJ_T*` tag, and tag the loaded pointer; the JIT recorder maps the constant
  object using `o->gch.gct` (`lj_ir_kgc(J, o, (IRType)o->gch.gct)`) rather
  than assuming cdata. Global+ table/function constants no longer force
  `PROTO_FFI`; `PROTO_FFI` is set only when a prototype genuinely contains
  cdata constants (`BC_KCDATA` for FFI datatypes), and that flag is preserved
  by bytecode dump/undump.
- JIT and `-joff` execute the same binding semantics; tests compare identical
  results and checksums in both modes. Test wrappers that re-exec or spawn a
  child (`global_plus_*`, `fix_global_plus.lua`, `global_plus_cli`) propagate
  `-joff`/`V3_JIT_MODE` and `V3_LUAJIT_BIN` (or `arg[-1]`) so the child really
  runs in the requested JIT mode and uses the tested binary rather than
  matching an executable named `luajit`.

### Dump/undump safety

`lj_bcwrite` runs `bcwrite_checksafe_proto` over the prototype and all child
prototypes before writing. It permits:

- strings, numbers, booleans, and nil;
- supported FFI numeric cdata constants (`CTID_INT64`, `CTID_UINT64`,
  `CTID_COMPLEX_DOUBLE`);
- child prototypes recursively.

Prototypes containing non-serializable bound GC constants (tables, functions,
arbitrary cdata, etc.) are rejected gracefully: `string.dump` raises the
normal `"unable to dump given function"` error instead of asserting or writing
a corrupt chunk. Bound numeric/string constants dump and undump normally.
Default-off bytecode/dump compatibility is unaffected and verified against the
baseline binary.

## Tests

New tests live in `test/v3/global_plus_*.lua` with fixtures in
`test/v3/fixtures/gp_*.lua`:

| File | Coverage |
|---|---|
| `global_plus_core.lua` | Path binding, snapshots, assignment targets, compound/method/global definitions, `math.pi`, nested paths, truthiness, metatable/non-table/missing fallbacks, GC stress, no-env fallback, hot loops |
| `global_plus_require.lua` | Top-level hoisting in both require syntaxes, cache/side-effect once, field/method snapshots, alias reassignment/fallback (top, nested, method), field writes, non-top-level/do/multi-local/dynamic-name/multi-return fallbacks, non-table modules, metatable modules, missing/error/cyclic modules and loaded rollback |
| `global_plus_linter.lua` | Normal-mode warnings do not block, warning text, no false positives for standard globals/metatables/non-table paths |
| `global_plus_linter_strict.lua` | Strict errors for missing fields/unknown globals; assignments/locals/params/standard globals/module aliases/`package.loaded`/dynamic code; GC after errors |
| `global_plus_cli.lua` | Default-off behavior, CLI flags/aliases, environment, precedence, last-switch-wins, `-E`, usage text |
| `global_plus_jit.lua` | Hot loops/JIT vs `-joff` equivalence, module bindings, mutation snapshots, table.insert |
| `global_plus_dump.lua` | Numeric/string/cdata dump/undump, table/function/child proto graceful rejection, deterministic numeric dumps, error-state recovery |
| `global_plus_microbench.lua` | `math.abs`, `string.format`, module calls, alternating path microbenchmarks with checksums/timing |

Tests may be run with explicit flags or plain (the mode-specific tests
self-reinvoke the same executable with the required flag so the repository gate
can run `test/v3/*.lua` uniformly):

```sh
./src/luajit --global-plus test/v3/global_plus_core.lua
./src/luajit --global-plus -joff test/v3/global_plus_core.lua
./src/luajit --global-plus test/v3/global_plus_require.lua
./src/luajit --global-plus test/v3/global_plus_linter.lua
./src/luajit --global-plus-strict test/v3/global_plus_linter_strict.lua
./src/luajit --global-plus-strict -joff test/v3/global_plus_linter_strict.lua
./src/luajit --global-plus test/v3/global_plus_cli.lua
./src/luajit --global-plus test/v3/global_plus_jit.lua
./src/luajit --global-plus -joff test/v3/global_plus_jit.lua
./src/luajit --global-plus test/v3/global_plus_dump.lua
./src/luajit test/v3/global_plus_microbench.lua
./src/luajit --global-plus test/v3/global_plus_microbench.lua
```

## Verification and performance

Environment: container x64 LuaJIT build (`make -j2`), baseline binary built
from baseline `b82d612` in `/workspace/luajit3/base/src/luajit`, compared
serially (single process at a time, no parallel benchmark runs).

### Correctness

- Arena `luajit3_test` suite: **11/11 passed** for baseline, current
  default-off, `--global-plus`, `--global-plus-strict`, and
  `--global-plus-strict -joff`.
- All new tests pass under their intended modes, including `-joff`, and pass
  when invoked plain via the gate path.
- Six standard benchmarks produce the exact expected outputs in default-off
  JIT and `-joff`.
- Embedded C API: default-off `luaL_loadstring` stays dynamic;
  `luaJIT_setglobalplus(ON/STRICT/OFF)` switches behavior; strict returns load
  errors on unknown/missing fields; `luaJIT_setglobalplus` is exported from
  `libluajit.so`.
- Default-off bytecode compatibility: deterministic `string.dump(f, "d")`
  length and checksum compared for all 35 repository/arena Lua files
  (15 arena syntax/FFI files, 6 benchmarks, 8 new test files, 6 fixtures):
  **35/35 identical** to baseline. A Global+ numeric dump (`math.pi * 2`) also
  loads and runs under the baseline binary.

### Standard benchmarks (3 serial reps, ms)

Outputs matched expected values in every run. Ratios `base/current`; values
near 1.000 are run-to-run noise (parsing is off at runtime).

| Benchmark | Mode | Base min | Base med | Current min | Current med | Min ratio | Med ratio |
|---|---|---:|---:|---:|---:|---:|---:|
| spectral-norm | JIT | 177 | 177 | 177 | 177 | 1.000 | 1.000 |
| n-body | JIT | 133 | 135 | 133 | 134 | 1.000 | 1.007 |
| mandelbrot | JIT | 215 | 216 | 216 | 216 | 0.995 | 1.000 |
| fannkuch-redux | JIT | 833 | 842 | 834 | 844 | 0.999 | 0.998 |
| binary-trees | JIT | 481 | 484 | 479 | 481 | 1.004 | 1.006 |
| nsieve | JIT | 160 | 161 | 161 | 161 | 0.994 | 1.000 |
| spectral-norm | -joff | 2990 | 2993 | 2987 | 2988 | 1.001 | 1.002 |
| n-body | -joff | 814 | 815 | 816 | 816 | 0.998 | 0.999 |
| mandelbrot | -joff | 1029 | 1029 | 1027 | 1029 | 1.002 | 1.000 |
| fannkuch-redux | -joff | 3552 | 3569 | 3524 | 3526 | 1.008 | 1.012 |
| binary-trees | -joff | 617 | 625 | 632 | 634 | 0.976 | 0.986 |
| nsieve | -joff | 366 | 369 | 362 | 369 | 1.011 | 1.000 |

No systematic regression is observed; default-off bytecode is identical, and
the small `-joff` binary-trees difference is within the observed run noise
(GC allocation timing). Default-off and Global+ runtime execution of the
standard benchmarks is correct.

### Microbenchmarks

`global_plus_microbench.lua` runs default 10,000,000 iterations for `abs`,
`module`, and `alt`, and 5,000,000 for `format`; timings below are ms, three
serial reps, each rep taking the script's own min of two runs. Checksums were
identical between baseline-off and Global+ in every run.

| Workload | Mode | Base min / med (ms) | Global+ min / med (ms) | Speedup (min / med) |
|---|---|---:|---:|---:|
| `math.abs(x)` | JIT | 51.20 / 51.38 | 50.29 / 50.33 | 1.02x / 1.02x |
| `string.format` | JIT | 721.81 / 790.96 | 734.89 / 736.84 | ~1.00x (noisy) |
| module calls | JIT | 36.57 / 37.07 | 36.57 / 36.63 | 1.00x / 1.01x |
| alternating abs/module | JIT | 116.64 / 119.08 | 82.62 / 83.51 | **1.41x / 1.43x** |
| `math.abs(x)` | -joff | 313.84 / 313.85 | 242.71 / 242.72 | **1.29x / 1.29x** |
| `string.format` | -joff | 1025.80 / 1027.03 | 961.06 / 966.11 | **1.07x / 1.06x** |
| module calls | -joff | 622.45 / 636.93 | 554.39 / 555.59 | **1.12x / 1.15x** |
| alternating abs/module | -joff | 475.29 / 476.03 | 434.79 / 435.18 | **1.09x / 1.09x** |

Interpretation:

- With JIT on, a simple loop's `math.abs`/module table lookup is loop
  invariant, so the baseline JIT already hoists the `GGET`/`TGETS` out of the
  trace; the loop bodies are identical and speedup is neutral. `string.format`
  is dominated by the C call and is also neutral under JIT.
- When the path lookup cannot be hoisted (branching between two bound paths,
  where the side trace performs the lookup per iteration in the baseline),
  Global+ gives a measurable **1.41x** JIT speedup.
- With JIT off (`-joff`), Global+ removes a bytecode lookup on every iteration:
  `math.abs` 1.29x, `string.format` 1.07x (mostly C-call cost), module calls
  1.12x, alternating workload 1.09x.
- The alternating and module workloads use the `gp_mod` fixture; module
  functions are load-time snapshots, so runtime mutation of module fields does
  not alter hot calls.

## Limitations and future work

- **Same-chunk snapshot semantics**: reads after writes within one chunk keep
  the load-time value. If dynamic read-after-write behavior within a chunk is
  required later, added path invalidation (tracking assigned paths and forcing
  subsequent reads to fallback) would provide it while preserving pre-write
  snapshots.
- **Top-level require hoisting scope**: only main-chunk single-local
  `require "literal"` / `require("literal")`. Nested, multi-return, dynamic
  names, and `const` aliases stay runtime-dynamic. Eager loading shifts a
  module's successful initialization side effect to parse time; failures are
  rolled back and left to runtime `require`, including cycle errors.
- **Dump limitation**: arbitrary bound tables/functions cannot be serialized;
  `string.dump` and CLI `-b` reject them gracefully rather than emitting a
  corrupt chunk. Future work could emit a bytecode fallback using `GGET`/
  `TGETS` for dumped prototypes, or serialize only safe primitive/table
  subsets.
- **Linter conservatism**: no full data-flow/points-to analysis; dynamic
  assignments via `rawset`/computed `_G[...]` are not recognized as static
  assignments in strict mode. Missing-field checking requires a table that is
  definitely `package.loaded[root]` or a resolved require alias; tables with
  metatables and non-table intermediates are intentionally skipped.
- **Other VM backends**: dynamic `BC_KCDATA` tag decoding was ported to all
  then-existing `vm_*.dasc` backends during this feature's initial work, but
  only x64 was built and tested then. Stage B later deleted the obsolete
  x86/arm/ppc/mips/mips64 backends; the retained provisional ARM64 backend was
  subsequently runtime-validated under QEMU on the full `test/v3` suite
  (including Global+ tests; see `ARM64_QEMU_VALIDATION.md`). RV64/new baseline
  backends remain unimplemented/unvalidated.
- **Mode scope**: Global+ state lives in `global_State` (per VM) rather than
  per source/LexState; changing mode while nested loads/chunks are active is
  not intended. `luaJIT_setglobalplus` is the supported embedded switch.
- **`PROTO_FFI` scope (historical note)**: early prototype revisions set
  `PROTO_FFI` for all Global+ GC constants; current code sets `PROTO_FFI` only
  for real cdata constants. Table/function GC constants use the dynamic
  `BC_KCDATA` GC tag without that flag, so no-FFI builds and ordinary dumps
  behave normally; no opcode or dispatch layout changes were made.
