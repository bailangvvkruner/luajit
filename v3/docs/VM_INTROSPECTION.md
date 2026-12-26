# LuaJIT VM introspection, assertion dumps and source breakpoints

This document describes the diagnostic APIs added on branch `v3/instr`.
All features are optional and keep standard Lua 5.1 / LuaJIT 2.1 default
semantics and error messages.  Normal execution without an enabled debug
feature has no diagnostic path overhead.

## 1. VM introspection

### 1.1 Lua API

The full statistics snapshot is available from three entry points (the last
three are aliases of the same implementation):

```lua
local u = require("jit.util")
local stats = u.vmstats()              -- current thread
local stats = debug.vmstats()          -- current thread
local stats = debug.vmstats(thread)    -- another coroutine/thread
local stats = debug.vmstats({ thread = thread, objects = false })
local stats = debug.vmstats(true)      -- same as no arguments
local state = debug.vmstate([thread])  -- same schema, always counts objects
```

`debug.vmstate`, `debug.vmstats` and the two `jit.util` functions are ordinary
fields accessible as `debug.vmstate(...)` etc.  The new `debug` entries are
exposed through a metatable `__index` table so that the raw `debug` table
contents remain Lua 5.1 / LuaJIT 2 compatible (notably `pairs(debug)` used by
the legacy test suite).  `debug.getmetatable(debug).__index` holds these
extension functions.

`jit.util.funcinfo(func [, pc])` also gained three fields:

* `nojit` (boolean): `PROTO_NOJIT` is set for this prototype (explicit
  `jit.off`, a breakpoint installed on the function, or unsupported
  named-vararg `BC_VARGT` fallback).
* `hasbreakpoints` (boolean): at least one source breakpoint is installed on
  this function.
* `trace` (number): current trace number for the prototype, or `0`.

#### Snapshot schema

The returned table has the following raw fields (all fields exist in both JIT
and `-joff` builds; in a build compiled without JIT, `jit.compiled` is `false`,
`jit.state` is `"disabled"`, `jit.on` is `false`, and JIT counters remain `0`):

| Field | Type | Meaning |
|---|---|---|
| `abi` | number | Lua snapshot schema version, currently `1` |
| `version`, `version_num` | string, number | `LUAJIT_VERSION` / numeric version |
| `lua_version`, `lua_version_num` | string, number | Lua compatibility version (`Lua 5.1`, `501`) |
| `arch`, `os` | string | target architecture and OS name |
| `build` | table | `{ jit, ffi, profile, gc64, dualnum, fpu, buffer, flags }` |
| `build.flags` | number | bitmask: JIT=1, FFI=2, profile=4, GC64=8, dualnum=16, FPU=32, buffer=64 |
| `thread` | thread | target thread |
| `thread_status`, `thread_status_id` | string, number | `running`=0, `suspended`=1, `normal`=2, `dead`=3 |
| `vmstate`, `vmstate_id`, `vmstate_trace` | string, number, number | VM state; `"trace"` has id `-1` and trace number in `vmstate_trace` |
| `stack` | table | `{ frames, lua_frames, c_frames, depth, slots, size }` |
| `current` | table | nearest Lua frame, or top frame if none: `{ source, short_src, line, linedefined, lastlinedefined, what, name, namewhat, nups, nparams, isvararg, func }` |
| `current_line`, `current_func` | number, function/nil | convenience aliases for `current.line`/`current.func` |
| `current_source`, `current_rawsource`, `current_what`, `current_name` | string | convenience aliases |
| `gc` | table | `{ state, state_id, total, threshold, estimate, debt, pause, stepmul, objects, tables, functions, strings, protos, threads, cdata, udata, upvalues, traces, strings_interned }` |
| `jit` | table | `{ compiled, on, flags, state, state_id, pending, current_trace, parent_trace, trace_count, trace_limit, ir_instructions, ir_constants, mcode_bytes, mcode_alloc, mcode_limit, abort_count, blacklist_count, penalty_active, hotloop, hotexit, maxrecord, maxside, maxmcode }` |

GC state names: `pause`, `propagate`, `atomic`, `sweepstring`, `sweep`,
`finalize` (ids 0..5).  VM state names: `interp`, `c`, `gc`, `exit`,
`record`, `opt`, `asm`, or `trace`.

`objects = false` (or `false` in the options table) skips the `O(objects)` GC
root-list walk: all object/type count fields in `gc` are returned as `0`.
`strings_interned` (the string interning table size) is still reported, and
the other GC timing/state fields are always reported.  All other fields are
unaffected.

Queries allocate the result table and keys/strings (and may therefore trigger
GC/finalizers like any Lua allocation), but do not mutate VM/JIT state, do not
directly invoke user debug hooks, and can be used from `pcall`.  Invalid arguments (`vmstats(123)`, `vmstate(123)`) raise a
normal Lua argument error inside `pcall`.  For a lower-allocation/hotter query
use `vmstats({ objects = false })`.

#### Stable versus diagnostic fields

Stable interpretation (kept compatible across future `abi` 1 additions):

* Snapshot key names/types, `abi`, version/architecture/OS/build flags,
  `thread`, `thread_status`, `stack.depth`/`stack.size`, `elapsed`-style
  counters, `gc.state`/`total`/`threshold`/`estimate`/`debt`/`pause`/`stepmul`,
  `gc.strings_interned`, `jit.compiled`/`on`/`flags`/`trace_count`/limits,
  `jit.abort_count` (monotonic since VM start), `jit.blacklist_count`
  (monotonic since VM start), and the current-frame fields when a Lua frame
  exists.

Diagnostic approximations (useful for debugging, not suitable for strict
arithmetic assertions):

* `gc.objects` and the per-type counts are a snapshot walk of the GC root
  chain plus the string interning table; temporary objects created by the
  query itself are included, and GC activity concurrent with collection is
  not stopped.  `strings == strings_interned` because all LuaJIT strings are
  interned; `objects` includes those strings.
* `stack.frames`/`lua_frames`/`c_frames` mirror the internal frame walk and
  omit synthetic vararg/dummy frames; counts can change if a frame layout
  changes.  `depth`/`slots` is used slots (`L->top`) and `size` is the
  allocated stack capacity.
* `current` prefers the nearest Lua frame within the first 64 stack levels;
  if all inspected levels are C frames it uses level 0.  `current.line` is
  `-1` for C frames or stripped bytecode without line info.  For very deep C
  stacks the reported current frame may be only an approximation.
* `jit.trace_count`/`ir_instructions`/`ir_constants`/`mcode_bytes` aggregate
  live trace objects and machine-code sizes (`ir_*` totals are derived from
  trace IR/constant limits and are approximate).
* `jit.penalty_active` is the number of occupied trace penalty slots.
  `jit.current_trace`/`parent_trace` are transient compiler state.
* `stack.frames` and GC object counts depend on internal recordings and
  should be used as diagnostics, not persisted data.

### 1.2 Stable C ABI

`#include <luajit.h>` (the build-generated header from
`src/luajit_rolling.h`) exposes:

```c
#define LUAJIT_VMSTATS_ABI 1
#define LUAJIT_VMSTATS_BUILD_JIT     0x01u
#define LUAJIT_VMSTATS_BUILD_FFI     0x02u
#define LUAJIT_VMSTATS_BUILD_PROFILE 0x04u
#define LUAJIT_VMSTATS_BUILD_GC64    0x08u
#define LUAJIT_VMSTATS_BUILD_DUALNUM 0x10u
#define LUAJIT_VMSTATS_BUILD_FPU     0x20u
#define LUAJIT_VMSTATS_BUILD_BUFFER  0x40u

typedef struct luaJIT_vmstats { ... } luaJIT_vmstats;
LUA_API int luaJIT_getvmstats(lua_State *L, luaJIT_vmstats *out);
```

The ABI 1 struct layout is fixed: field offsets and meanings are stable for
`LUAJIT_VMSTATS_ABI == 1`; future incompatible changes must bump the ABI (and
the size check below rejects callers compiled against a different-size
struct).  The flat C fields mirror the Lua snapshot: `size`, `abi`,
`version_num`, `build_flags`, `version`, `arch`, `os`, GC state/pause/
stepmul/total/threshold/estimate/debt/objects, stack frames/lua/c/depth/size,
`thread_status`, JIT compiled/on/state/current_trace/parent_trace/
trace_count/ir_instructions/mcode_bytes/mcode_alloc/abort_count/
blacklist_count/penalty_active, `current_line`, `current_source`
(`LUA_IDSIZE`), `current_short_src` (`LUA_IDSIZE`), `current_what`
(`16` bytes), and `thread`.

Callers must set `out->size` to `0` (accepted and replaced) or at least
`sizeof(luaJIT_vmstats)`.  `luaJIT_getvmstats` returns `1` on success and `0`
for `NULL`/too-small `out`; on success it zeroes and fills the whole struct
and sets `out->size = sizeof(luaJIT_vmstats)`.  Pointers in the struct
(`version`, `arch`, `os`) point to static strings; `thread` points to `L`.
The C path does not allocate Lua memory and does not invoke hooks/GC.  The
explicit layout is also exercised by compiling a small C caller against
`src/libluajit.a` and `src/luajit.h`.

## 2. Assertion diagnostics (hookable, default compatible)

### 2.1 Control and options

Assertion diagnostics are **off by default**, so default `assert` failures
produce exactly the standard LuaJIT error message and no extra output.

Enable or customize with either:

* Environment variable `LUAJIT_ASSERT_DUMP`:
  `1` (or any non-empty value other than the off spellings) enables stderr
  output; `stdout` selects stdout; `0`, `off`, `false`, `no`, `none` disable.
* `debug.setassertdump(value)`:

  * no argument, `nil`, or `false`: disable;
  * `true`: enable built-in text dump to stderr;
  * function: use as hook only (no built-in text output);
  * table: `{ enabled = true|false, hook = function|nil|false,
    stream = "stderr"|"stdout"|"none", traceback = true|false,
    locals = true|false, upvalues = true|false,
    maxframes = 1..64, maxlocals = 0..64, maxupvalues = 0..64,
    maxvalue = 8..512 }`
    (`maxframes` default 16, `maxlocals`/`maxupvalues` default 16,
    `maxvalue` default 80; omitted `stream` defaults to `"none"` when a hook
    function is present, otherwise `"stderr"`);
  * string `"env"` or `"default"`: clear the override and use the environment
    variable again.

  Invalid values raise a normal Lua argument error from `pcall`.
  `debug.getassertdump()` returns the active override value (`false`, `true`,
  a function, or a sanitized table with all option fields and `hook`); with
  no override it reflects the environment as `false`, `true`, or a table
  with `stream = "stdout"` when stdout was selected.

### 2.2 Error compatibility

`assert` failure semantics are unchanged:

* `assert(false, "x")` in chunk `src` line `L` still raises the string
  `"src:L: x"`;
* `assert(false)` still raises `"src:L: assertion failed!"`;
* numeric messages are converted to strings as before;
* non-string error objects (tables, userdata, etc.) are still thrown as the
  exact same object;
* `pcall`/`xpcall` return values and error unwinding are unchanged.  The dump
  is collected before the original error is thrown; any error inside dump
  collection or a user hook is swallowed so it cannot replace the original
  assertion error.  Recursive assertion failures while a dump is being
  generated are suppressed.

The dump path is safe for coroutines, deep stacks (frames bounded by
`maxframes`), stripped bytecode without line information, failures inside
JIT compilation/trace exits, and errors inside `__gc` finalizers.  Assertion
failures that occur while a trace is recording temporarily suspend trace
recording/starts (`diag_suspend`) so the diagnostic hook is never recorded
into a trace and cannot corrupt compiler state; the previous trace state is
restored before throwing.

### 2.3 Structured information and output

A hook receives one table with these fields:

* `event = "assert"`, `message` (the exact Lua error message string,
  including `source:line:` prefix for string asserts, or
  `"(non-string error object: <type>)"` for non-string objects),
  `error_type` (`"string"`, `"table"`, ...);
* `thread` (the failing thread/coroutine);
* `stack_frames`, `stack_lua_frames`, `stack_depth`;
* current-frame aliases: `source`, `short_src`, `line`, `linedefined`,
  `lastlinedefined`, `what`, `name`, `namewhat`, `nups`, `nparams`,
  `isvararg`, `func`;
* `frames` array (nearest frame first) and `frame_count`; each frame has
  `level`, `source`, `short_src`, `line`, `linedefined`, `lastlinedefined`,
  `what`, `name`, `namewhat`, `nups`, `nparams`, `isvararg`, `func`, and,
  when enabled, `locals` and `upvalues` arrays.  Local/upvalue entries have
  `name`, `type`, `repr`, `value`, and for truncated strings
  `truncated = true`.  Fields disabled by options are omitted;
* `traceback` when enabled: a bounded string starting with
  `stack traceback:`;
* `gc` and `jit` summary tables and `stats` (the full `vmstats({objects=true})`
  snapshot; `stats.gc`/`stats.jit` are the same tables as `gc`/`jit`);
* `locals`/`upvalues` aliases for the nearest Lua frame when present.

The built-in text representation (stderr/stdout) starts with
`===== LuaJIT assertion dump =====` and ends with
`===== end assertion dump =====`, and contains `message:`, `error_type:`,
`location:`, optional `source:`, `traceback:`, `frames:` with local and
upvalue lines, a `gc:` summary, and a `jit:` summary.  Hooks are called after
framing/collection (and after built-in text output if a stream is also set).
The text representation truncates long strings for readability; hook tables
retain bounded per-value representations controlled by `maxvalue`.

## 3. Fast source-line breakpoints

### 3.1 API

```lua
local old = debug.setbreakpoint(func, line [, handler])
-- line > 0 integer; func is a Lua function (or GCproto)
-- handler is a Lua function; nil removes the breakpoint for this line
-- returns previous handler or nil

local handler = debug.getbreakpoint(func, line)
local map = debug.getbreakpoints(func) -- copy table { [line] = handler, ... }
local removed = debug.clearbreakpoints(func) -- removed count for this func
```

Invalid arguments (non-Lua function, `line <= 0`, non-function handler)
raise normal Lua errors.  Multiple breakpoints may be installed on different
lines and on different functions independently.  `getbreakpoints` returns a
fresh table; mutating it does not change installed breakpoints.  Handler
replacement returns the previous handler; removing via `nil` or clearing
returns/removes the old handlers.  Breakpoints stored per prototype hold a
strong reference to the prototype until cleared.

### 3.2 Semantics and JIT interaction

* A breakpoint fires on Lua source-line transitions like the standard line
  hook: when execution enters the line or changes from another line.  Loop
  body lines fire once per iteration; branches/backedges follow bytecode line
  semantics.  Lines with no executable instruction can be stored but will
  not fire.  The handler is called with `(line, func)`, where `func` is the
  currently executing Lua function.
* Handler execution is protected from recursive hook/breakpoint re-entry in
  the same way as standard debug hooks (`HOOK_ACTIVE`).  Errors raised by a
  handler propagate as normal Lua errors (and can be caught by `pcall` or a
  coroutine resume callback); unwind clears the active-hook state and
  subsequent hits/errors recover normally.  Tail calls and coroutine
  yield/resume are supported; handlers run at the normal C call boundary and
  cannot yield across it (same limitation as Lua 5.1 debug hooks).
* The first breakpoint installed on a prototype sets `PROTO_NOJIT`, aborts
  recording and flushes all existing traces (`lj_trace_flushall`), so the
  function executes in the interpreter and every line transition can be
  checked.  While breakpoints remain on a prototype, explicit `jit.on` does
  not re-enable JIT for it.  Clearing the last breakpoint automatically
  clears the `PROTO_NOJIT` set for breakpoint purposes and re-enables the
  prototype with `lj_trace_reenableproto` if JIT was still enabled; explicit
  `jit.off` before or during breakpoint installation is preserved (tracked
  per prototype), and `jit.on` while a breakpoint is installed takes effect
  after the last breakpoint is cleared.  `jit.util.funcinfo(f).nojit`,
  `hasbreakpoints` and `trace` expose this state.
* Breakpoints work identically under `-joff`.  With JIT enabled, hot
  functions with breakpoints are interpreted and hit reliably; other
  functions can still be JIT compiled while breakpoints are active.
* Breakpoint dispatch adds `LUA_MASKLINE` to the effective internal hook
  mask while at least one breakpoint is active, but preserves the user hook
  mask in `g->userhookmask`; `debug.sethook`/`debug.gethook` and the C API
  `lua_gethookmask` report only the user's mask, and breakpoints do not create
  a fake user hook.  A user line hook and breakpoints can coexist: the user
  hook receives its normal line events and the breakpoint handler is invoked
  separately.  No user hook and no breakpoint means no extra dispatch path.

### 3.3 Implementation subset and future path

This branch uses the feasible interpreter subset allowed by the task:
breakpointed prototypes are forced to `PROTO_NOJIT` and checked by the
interpreter at source-line transitions; all traces are flushed when a
breakpoint is installed.  Consequently, while any breakpoint is active the
interpreter uses instruction dispatch and interpreted non-breakpoint code
(especially under `-joff`) pays line-dispatch overhead; JIT-compiled
non-breakpoint traces are not affected.  A future zero-cost implementation can
replace this with:

1. per-line bytecode patching (e.g. trap/deopt instructions at breakpoint
   line boundaries) plus a per-proto breakpoint mask so only functions with
   breakpoints use line dispatch; and/or
2. patching `mcode`/side-exit snapshots for breakpoint lines and exiting
   compiled traces at the line in question, leaving non-breakpoint lines and
   functions untouched.

The current API, prototype bookkeeping and JIT-state tracking are designed to
allow those paths to be added without changing the Lua API.

## 4. Tests and compatibility

* `test/v3/instr_vmstats.lua`: schema/field presence in JIT and `-joff`,
  build flag consistency, GC counts/growth/shrink, `objects=false`, coroutine
  states, current/stack frames, pcall safety, low-side-effect queries,
  trace/abort monotonicity.
* `test/v3/instr_assertdump.lua`: exact default error compatibility, hooks,
  structured fields, locals/upvalues, non-string objects, hook errors and
  recursion suppression, coroutine/deep/stripped-bytecode cases, option
  limits/truncation, disabled/env/`default` handling, child-process text
  format checks for stderr and stdout.
* `test/v3/instr_breakpoints.lua`: hit counts/line/function arguments, loop
  and tail calls, multiple lines/functions, replacement/removal/clear,
  `funcinfo` fields, trace flush and JIT re-enable, explicit `jit.off`
  preservation, hot interpreted breakpoint hits, coroutine yield/resume,
  handler error recovery, user `debug.sethook` coexistence, and `-joff`.

Run them with the built interpreter from the repository root:

```sh
timeout 30 ./src/luajit test/v3/instr_vmstats.lua
timeout 30 ./src/luajit test/v3/instr_assertdump.lua
timeout 30 ./src/luajit test/v3/instr_breakpoints.lua
timeout 30 ./src/luajit -joff test/v3/instr_vmstats.lua
timeout 30 ./src/luajit -joff test/v3/instr_assertdump.lua
timeout 30 ./src/luajit -joff test/v3/instr_breakpoints.lua
```

The standard LuaJIT 2 test suite (`luajit2_test`) passes 508/508 with these
additions; the arena LuaJIT 3 syntax suite passes 11/11.  `lua5.1_test` has a
pre-existing failure in `gc.lua` under a 1 GiB virtual-memory ulimit in this
container, identical on the unmodified baseline binary.
