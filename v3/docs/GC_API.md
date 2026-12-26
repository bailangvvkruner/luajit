# LuaJIT GC memory limit, accounting and profiler API

This document describes the public allocator-limit, memory-accounting and
profiler extensions delivered for the LuaJIT 3.0 GC scope.  The extensions
extend the existing `collectgarbage()` options and the C API (`lua_gc()` and
dedicated functions) while preserving the existing collector options and
`collectgarbage("count")`/`gcinfo()` KiB semantics.

## Lua API

The following options are appended to the existing `collectgarbage()` option
setspaces:

| Option | Argument | Result | Description |
|---|---|---|---|
| `"setallocatorlimit"` | optional number (bytes, `0` = unlimited, missing/nil = `0`) | old limit in bytes | Set the allocator byte limit. Returns the previous limit. |
| `"getallocatorlimit"` | none | number (bytes) | Current limit (`0` means unlimited). |
| `"allocated"` | none | number (bytes) | Currently tracked active bytes. This is the byte counterpart of `collectgarbage("count")`. |
| `"meminfo"` | none | table | Memory/GC profile snapshot (see below). |
| `"memprofile"` | none | table | Alias for `"meminfo"`. |

The existing options `"stop"`, `"restart"`, `"collect"`, `"count"`, `"step"`,
`"setpause"`, `"setstepmul"` and `"isrunning"` keep their original behavior.
`"count"` still returns KiB as a floating-point number and `gcinfo()` still
returns an integer in KiB.

Limits are byte counts and must be finite, non-negative, exact integers.  On
64-bit builds the maximum accepted Lua value is `2^53` (the largest exactly
representable integer range of `lua_Number`); larger values, negative values,
fractions, NaN and infinities raise a bad-argument "number out of range"
error and leave the current limit unchanged.  C code can pass any `size_t`
limit via `lua_gc_setallocatorlimit()`; on 32-bit builds limits are capped to
`LJ_MAX_MEM`.

Typical use:

```lua
collectgarbage("collect")
local base = collectgarbage("allocated")
collectgarbage("setallocatorlimit", base + 64 * 1024 * 1024)
local ok, err = pcall(work)
collectgarbage("setallocatorlimit", 0)
```

### Limit behavior

When an allocation would make `total + requested_growth > limit`:

1. The limit hit is counted (`limit_hits`).
2. A full emergency GC is attempted first.  If the collector/JIT compiler is
   in a non-reentrant state (mid-GC, JIT trace recording/optimization/assembly,
   or on a trace), the GC is deferred to the next safe point and the
   allocation fails immediately.
3. After the GC, the allocation is retried.  If it still does not fit, the
   allocation raises the normal Lua-catchable `"not enough memory"` error
   (`LUA_ERRMEM`) and the failure is counted (`limit_errors`).
4. A successful emergency GC increments `limit_gc` (shown as
   `meminfo.emergency_gc`).

Emergency GC intentionally skips finalization and buffer/stack/string-table
shrink operations so that C locals and stack pointers held at arbitrary
allocation points remain valid.  Weak tables are cleared and unreachable
garbage is reclaimed.  Finalizers are left for the next normal GC.  Newly
allocated GC objects are kept alive across an emergency GC (a "recent" list),
and that list is cleared at the next GC safe point (`lj_gc_check`,
`lj_gc_step`, JIT GC checks).  While a limit is active the normal GC threshold
is capped at the limit if it would otherwise exceed it, so safe points and
normal incremental GC still run before the limit is hit; ordinary pacing is
unchanged for large limits and when the limit is `0`.

If the collector is stopped with `collectgarbage("stop")`, a limit hit still
runs the emergency GC and restores the stopped state; it does not
implicitly restart the collector.

Hard allocation-size overflow checks (`LJ_MAX_MEM`, vector size overflow, etc.)
raise `"not enough memory"` independently of whether a limit is configured.
JIT machine-code allocation failures caused by the limit abort the trace and
fall back to the interpreter (disabling the JIT if no machine-code area can be
created); callback machine-code allocations over the limit raise a catchable
memory error.  The profiler table is built under a temporary limit bypass so it
remains inspectable when a limit is active.  Its own result allocations are
still counted in `total` and can therefore temporarily push `total` above the
limit; the next allocation will then trigger a limit check.

## C API

The public constants appended to `lua_gc()`'s option namespace in `lua.h` are:

```c
#define LUA_GCSETALLOCATORLIMIT 10
#define LUA_GCGETALLOCATORLIMIT 11
#define LUA_GCALLOCATED         12
#define LUA_GCMEMINFO           13
#define LUA_GCMEMPROFILE        14
```

`lua_gc(L, option, data)` supports all of them:

* `LUA_GCSETALLOCATORLIMIT`: `data` is an `int` byte limit (`< 0` is ignored
  and returns `-1`; `0` clears the limit).  Returns the old limit clamped to
  `INT_MAX`.
* `LUA_GCGETALLOCATORLIMIT`: returns the current limit clamped to `INT_MAX`.
* `LUA_GCALLOCATED`: returns active bytes clamped to `INT_MAX`.
* `LUA_GCMEMINFO` / `LUA_GCMEMPROFILE`: pushes a profile table onto the Lua
  stack and returns `1`.

For full-width values and convenience, `lua.h` also provides:

```c
LUA_API size_t lua_gc_allocated(lua_State *L);
LUA_API size_t lua_gc_peak(lua_State *L);
LUA_API size_t lua_gc_setallocatorlimit(lua_State *L, size_t limit);
LUA_API size_t lua_gc_getallocatorlimit(lua_State *L);
LUA_API int lua_gc_meminfo(lua_State *L);  /* pushes table, returns 1 */

#define lua_allocated(L)        lua_gc_allocated(L)
#define lua_setallocatorlimit(L, n) lua_gc_setallocatorlimit((L), (n))
#define lua_getallocatorlimit(L) lua_gc_getallocatorlimit(L)
#define lua_meminfo(L)          lua_gc_meminfo(L)
```

`lua_gc_setallocatorlimit()` returns the old limit and never throws for an
invalid/too-large value (it caps to the internal maximum on 32-bit builds).
`lua_gc_meminfo()` leaves the result table on top of the stack.

## `meminfo` / `memprofile` table

Top-level fields:

| Field | Type | Meaning |
|---|---|---|
| `total` | number | Snapshot of tracked active bytes (`allocated`). |
| `peak` | number | Highest tracked `total` seen. |
| `limit` | number | Current allocator limit in bytes (`0` = unlimited). |
| `allocated` | number | Alias of `total` (bytes). |
| `kb` | number | `total / 1024` (KiB, floating point). |
| `gc_total` | number | Sum of `types[*].bytes`. |
| `types_total` | number | Alias of `gc_total`. |
| `aux_total` | number | Sum of `aux.*` (all categories, including `other`). |
| `cycles` | number | Completed GC cycles. |
| `gc_cycles` | number | Alias of `cycles`. |
| `limit_hits` | number | Allocations which exceeded the limit (or hard maximum while a limit was active). |
| `emergency_gc` | number | Emergency full GCs run for the limit (`limit_gc`). |
| `limit_errors` | number | Allocation failures attributed to the limit. |
| `running` | boolean | Collector not stopped (`threshold != LJ_MAX_MEM`). |
| `paused` | boolean | Collector stopped. |
| `types` | table | Per-GC-object-type `{ count, bytes }` tables. |
| `aux` | table | Auxiliary memory category byte counts. |
| `gc` | table | Collector state/statistics (below). |

`types` contains exactly these keys, each with numeric `count` and `bytes`:

`string`, `table`, `function`, `thread`, `proto`, `upvalue`, `userdata`,
`cdata`, `trace`.

Counts are allocated GC objects in the GC heap, not necessarily logically
reachable objects: in particular, interned strings remain counted until
swept.  `bytes` are the tracked allocation sizes: string object size including
payload/terminator padding (`lj_str_size`), `GCtab` object plus its separately
allocated array/hash (those are additionally in `aux.table`), dynamic
`GCfunc` size, `GCthread` object (its stack is in `aux.stack`), full proto size,
upvalue object, userdata payload, cdata header/payload (fixed or VLA
including alignment overhead), and compact trace object including IR/snapshot
data.

`aux` contains exactly these numeric keys:

| Key | Contents / approximation |
|---|---|
| `stack` | Allocated thread stacks (`lua_State.stacksize * sizeof(TValue)` for every tracked thread). |
| `table` | Table array/hash allocations (separate arrays and hash nodes; colocated arrays are inside the `GCtab` allocation and counted under `types.table.bytes`). |
| `strbuf` | Global temporary string buffer (`g->tmpbuf`) plus non-borrowed/non-COW `string.buffer` userdata backing storage. Other via same `lj_mem_*` path counted in `total`/residual `other` only if not represented here. |
| `strtab` | String interning hash table (`(mask + 1) * sizeof(GCRef)`). |
| `ctype` | FFI `CTState`, CType table, callback id table, and (when allocated) callback machine-code page. |
| `jit` | JIT IR buffer, snapshot buffer, snapshot-map buffer and trace pointer array. |
| `mcode` | JIT machine-code areas allocated via mmap/VirtualAlloc (now included in `total` and GC pacing). |
| `gcstate` | `sizeof(GG_State) - sizeof(lua_State)` (global state/GC state/JIT state/hot counters/dispatch tables). |
| `other` | Explicit misc small allocations (e.g. 64-bit lightuserdata segment map) plus the residual `total - known_categories` for any tracked allocation not classified above. |

Because `other` absorbs the residual, for a snapshot built by this
implementation:

```
total == gc_total + aux_total
gc_total == sum(types[*].bytes)
aux_total == sum(aux[*])
```

`gc` contains: `cycles`, `collections` (alias), `threshold`, `estimate`,
`debt`, `pause`, `stepmul`, `state` (one of `"pause"`, `"propagate"`,
`"atomic"`, `"sweepstring"`, `"sweep"`, `"finalize"`), `running`, `paused`,
`limit_hits`, `emergency_gc`, `limit_errors`.

## Accounting scope and approximations

LuaJIT already routes most auxiliary memory through `lj_mem_realloc()`
(string buffers, thread stacks, table arrays/hash parts, prototypes/closures,
ctype tables, JIT IR/snapshot buffers, string tables, temporary buffers), and
that memory was and remains included in `gc.total` and therefore in GC
threshold/pacing calculations and JIT GC-step checks.  The work here also
accounts raw OS machine-code mappings that bypass `lj_mem_*`:

* JIT mcode areas are added to `gc.total` and `gc.peak` when allocated and
  removed when freed/flushed; JIT GC steps and the normal GC threshold now see
  them.
* FFI callback mcode pages (mmap/VirtualAlloc paths) are likewise accounted;
  the fallback small allocator path is already accounted by `lj_mem_new`.
* Systematic profiling categories cover stack, table aux, string buffers,
  string table, ctype/cdata, JIT IR/snapshot/mcode, global state and residual
  miscellaneous memory.

Approximations and deliberate exclusions:

* OS allocator metadata, alignment padding inside dlmalloc chunks and
  fragmentation are not included; `total` sums requested sizes.
* The recent-object protection list uses an inline 512-entry array at the
  end of `GG_State` (always present and included in `aux.gcstate`); if it
  ever grows beyond that, the fallback allocation is accounted in `gc.total`
  and categorized as `aux.other`.
* JIT machine code is counted by requested area size, not resident pages.
* `peak` is a monotone high-water mark of tracked total since state creation;
  it is not reset by `collectgarbage()`.
* `types.*.count/bytes` describe allocated objects in GC bookkeeping order,
  not a logical reachability survey; dead objects awaiting sweep are included.
* `aux.table` includes only separately allocated array/hash parts; colocated
  arrays are counted in `types.table.bytes`. `aux.cdata` does not exist;
  cdata bytes are in `types.cdata.bytes` and the CType state in `aux.ctype`.
* `meminfo` itself allocates its result table/strings; snapshots include that
  table as part of `total`/`types.table`/`types.string`, exactly matching the
  allocation state at the snapshot point.

## Hardening summary

* `lj_mem_newvec`/`lj_mem_reallocvec` reject vector size multiplication
  overflows via `lj_mem_checksize()` before allocation.
* `lj_mem_realloc`, `lj_mem_newgco`, `lj_mem_grow`, `lj_mem_free` and the
  external-accounting helpers guard maximum sizes, accounting underflow and
  oversized requests with the normal catchable memory error path.
* `lj_mem_grow` computes growth in 64-bit arithmetic and checks vector
  multiplication; buffer growth in `lj_buf.c` caps at `LJ_MAX_BUF`.
* Table allocation hints reject out-of-range array sizes before `a+1` can
  wrap; negative/huge `table.new` hints fail with `table overflow`.
* `string.rep` now rejects non-finite/out-of-`int32` repeat counts instead of
  silently truncating huge counts into negative/empty results; repeat length
  multiplication is already checked against `LJ_MAX_STR`.
* Trace copying checks the compact trace allocation size in 64-bit arithmetic
  against `LJ_MAX_MEM`.
* Failed limited allocations unwind through `lj_err_mem`'s preallocated error
  strings; transient GC-busy/emergency flags are cleared on that exceptional
  path to avoid recursive GC deadlock. `gc_call_finalizer` and `lj_vmevent_call`
  save/restore `gc_busy`, `limit_busy`, `no_shrink`, `no_finalize` and
  `limit_bypass` around protected callbacks, so a caught OOM inside a finalizer
  or vmevent no longer leaves GC flags corrupted for subsequent allocations
  (added by `v3/enhance-gc-matrix`, `533593e`). GC internal emergency traversal
  does not shrink stacks/buffers and protects unrooted new GC objects via the
  recent list; partial thread/table/ctype construction states are made safe for
  GC traversal.
* The implementation builds with the standard LuaJIT options, including
  `LUAJIT_USE_SYSMALLOC` (`XCFLAGS=-DLUAJIT_USE_SYSMALLOC`).

## Tests

GC tests live in `test/v3/gc_*.lua`:

* `gc_api.lua` — option types, boundary/error checks, C/Lua API shapes,
  `meminfo`/`memprofile` schema and pause/stepmul/stop/restart reflection.
* `gc_limit.lua` — limit errors, emergency GC counters, weak-table clearing,
  recovery, boundary headroom, stopped-collector behavior.
* `gc_meminfo.lua` — accounting self-consistency and per-category updates
  (strings, tables, functions, threads/upvalues, cdata/ctype, buffers, JIT
  trace/mcode).
* `gc_large.lua` — huge string/table/FFI/buffer requests, overflow guards,
  deep stack/allocation chains, recovery.
* `gc_options.lua` — regression coverage for existing `collectgarbage()` and
  `gcinfo()` options.
* `gc_matrix.lua` — systematic matrix (~960 lines) covering weak keys/values,
  ephemerons, weak cdata, finalizer ordering/resurrection/errors, allocator
  limits and emergency GC/recovery cycles, meminfo invariants, options/threshold/
  step/stopped collector behavior, invalid limit arguments, and caught-OOM GC
  flag restoration; deterministic output matches default vs `-joff` (two
  intentional finalizer error diagnostics go to stderr).
* `run_gc_tests.lua` — runs `gc_api`, `gc_limit`, `gc_meminfo`, `gc_large`,
  `gc_options` (5/5); `fix_gc_limits.lua` and `gc_matrix.lua` are separate tests
  in the gate.

Run with both interpreter and JIT modes:

```
cd test/v3
../../src/luajit -joff run_gc_tests.lua
../../src/luajit run_gc_tests.lua
```

All tests are designed to be run in either mode and to leave the limit
cleared after completion.
