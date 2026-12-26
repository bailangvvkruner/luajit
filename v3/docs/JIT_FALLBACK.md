# JIT Fallback/NYI Governance and IR Coverage

Current integration base: `v3-integ` at `97bd03b`; this document is owned by
the `v3/docs-final-sync` pass. The original work started on branch `v3/jit`
(base commit `b82d612`) and was extended by `v3/fix-jit` and
`v3/enhance-jit-frontier`. All measurements in sections 1-3 are historical
snapshots from those branches (single same-round runs, self-reported); they
were not re-run in the final docs pass. Section 8 records the later frontier
recording additions at the integration base.

## 1. Baseline findings and telemetry

The baseline trace JIT falls back via two very different mechanisms:

1. **Trace abort** (`lj_trace_err`), which penalizes/blacklists the starting
   bytecode and returns to the interpreter.  Common baseline reasons observed
   with `-jv`/`-jdump` were `NYI: bytecode FNEW`, `NYI: bytecode UCLO`,
   `LJ_TRERR_LLEAVE`, `LJ_TRERR_LINNER`, `LJ_TRERR_CUNROLL`, plus occasional
   `TRACEUV`/`STACKOV`/`MCODELM` conditions depending on workload.
2. **Fast-function fallback / stitch** (`recff_nyiu` / `recff_nyi`), which
   ends the trace at the fast-function boundary and lets the interpreter run
   the C function.  Baseline hotspots were `math.fmod`, `math.frexp`,
   non-base-10 `tonumber`, `string.format("%s")` with numerics/primitives,
   pattern `string.find/match/gsub`, `table.insert` with an explicit
   position, `table.remove`, `table.sort`, `coroutine.wrap_aux/yield`, and
   unrecorded `print`.

### Telemetry added (additive, opt-in)

* `require("jit.util").stats()` returns a table with:
  `on`, `started`, `compiled`, `aborted`, `mcode_retry`, `blacklisted`,
  `penalties`, `abort[reason]`, `nyi_bytecode[opcode]`,
  `fallback_ff[fastfunc]`, and `links[linktype]`.
* `require("jit.util").statsreset()` clears the counters.
* `LUAJIT_JITSTATS=1` prints the same compact summary to stderr when a
  `lua_State`/global state is torn down.  Official `-jv`, `-jdump` and
  `jit.util.trace*` APIs are unchanged.
* Counters are deliberately registered lazily in `jit.util` rather than in
  the startup `jit` table.  Adding two functions to the always-opened `jit`
  library shifted startup heap allocation/hot-counter hashing and caused a
  measurable (~2%) `fannkuch-redux` regression despite no execution-path
  change; moving them to `jit.util` removed that artifact.

Representative baseline/after standard-benchmark trace counts (single
same-round `-jv` run; trace topology varies with hot-counter hashing/ASLR):

| benchmark | baseline trace lines / abort lines | baseline abort reasons | new JITSTATS (representative) |
|---|---:|---|---|
| spectral-norm | 9 / 0 | none | started 9, compiled 9, aborted 0 |
| n-body | 9 / 2 | LLEAVE 2 | started 9, compiled 7, aborted 2 (LLEAVE 2) |
| mandelbrot | 5 / 0 | none | started 5, compiled 5, aborted 0 |
| fannkuch-redux | 74 / 12 | LLEAVE/LINNER variants | started 64, compiled 53, aborted 11 (LLEAVE 8, LINNER 3) |
| binary-trees | 60 / 3 | CUNROLL 3 | represented run: 112 started/83 compiled/29 CUNROLL (topology varies; 60/57/3 also seen) |
| nsieve | 13 / 0 | none | started 13, compiled 13, aborted 0 |

`binary-trees` also showed `fallback_ff print=1` in one representative run.
The important point is that the standard recursive/loop benchmarks were
already largely trace-compiled in the baseline; their remaining aborts are
deep-recursion/call-unroll/loop-leave limits, not the easy NYI/stitch cases
targeted here.

## 2. Implemented changes

### 2.1 `math.fmod` recorder
* `src/lib_math.c`: mark `math_fmod` with `LJLIB_REC(.)`.
* `src/lj_ircall.h`: add `fmod` as a 2-argument NUM C call.
* `src/lj_ffrecord.c`: `recff_math_fmod` converts both operands via
  `lj_ir_tonum` and emits `IRCALL_fmod`.
* Semantics: the baseline `math.fmod` VM fast path already calls the C
  `fmod`; special values (`-0`, NaN, infinities, negative operands) are
  covered by `v3/tests/jit_semantics.lua`.

### 2.2 `string.format("%s")` for primitive values
* `src/lj_ffrecord.c` (`recff_format`): for non-string `%s` arguments that
  are numbers/primitives, guard the `__tostring` metamethod with
  `lj_record_mm_lookup`; if no metamethod exists, record numbers with
  `lj_ir_tostr` and booleans/nil with `lj_strfmt_obj`.
* Existing strings remain on the old fast path.  Tables/userdata/buffers
  and values with `__tostring` still use the governed `recff_nyiu`
  fallback/stitch path, so metamethod side effects and mutation mid-loop
  exit traces safely.

### 2.3 `table.insert(t, pos, value)` in the middle/end
* `src/lj_tab.c/h`: new `lj_tab_insert()` helper (copies the value before
  shifting, preserves the baseline LuaJIT bounds/truncation behavior, and
  applies the GC barrier on the final store).
* `src/lib_table.c`: the C entry point now delegates the 3-argument path to
  the helper, avoiding duplicated shifting logic.
* `src/lj_ffrecord.c`: records 3-argument `table.insert` as an IR call to
  `lj_tab_insert` using `lj_opt_narrow_toint` and `recff_tmpref`.
* `src/lj_opt_mem.c`: **correctness fix discovered by differential testing**.
  Generic `IR_CALLS` table mutations are not represented as `ASTORE` IR, so
  the forwarder could reuse a pre-insert `ALEN` or `ALOAD` across
  `lj_tab_insert`.  `fwd_aa_tab_write` now treats both `lj_tab_clear` and
  `lj_tab_insert` (including walking `CARG` to the table operand) as table
  write barriers for `ALEN`, `ALOAD/HLOAD`, `HREF/HREFK` and `FNEW`-adjacent
  load forwarding.  `v3/tests/jit_semantics.lua` exercises `#t`, `t[i]` and
  insert-shifting in the same hot loop.

### 2.4 `BC_FNEW` closures without local upvalues
* `src/lj_func.c/h`: `lj_func_newL_trace()` creates a closure directly from
  a trace, inheriting the parent environment and upvalue references.  It
  asserts that all proto upvalues are inherited (no `PROTO_UV_LOCAL` slot
  is needed).
* `src/lj_record.c` (`BC_FNEW`): if every upvalue is inherited, record the
  IR allocation/call; if any is local, keep the governed
  `NYI: bytecode FNEW` fallback.  This makes closure creation inside hot
  loops traceable for zero-upvalue and inherited-upvalue closures, with
  correct `setfenv`, escaped-closure GC, and nested-upvalue semantics.

### 2.5 `BC_UCLO` close-upvalue recording
* `src/lj_record.c`: record `BC_UCLO` as an IR call to the existing
  `lj_func_closeuv(L, level)` with
  `level = REF_BASE + 8 * (baseslot + A - 1 - FR2)`.
* `src/lj_ircall.h`: add `lj_func_closeuv` as a fast side-effect call.
* `src/lj_opt_mem.c`: invalidate `ULOAD` forwarding across `lj_func_closeuv`
  because closing an upvalue changes subsequent open/closed upvalue pointers.
* Local-upvalue `FNEW` remains NYI, so the recorder never creates an open
  local upvalue inside a compiled trace; UCLO recording safely covers
  inherited-scope and return-side paths and eliminates `NYI: UCLO` aborts.

### 2.6 Telemetry wiring
* `src/lj_jit.h`: `JitStats` structure and max bounds.
* `src/lj_trace.c/h`: counters in trace start/stop/abort/blacklist/penalty,
  NYI bytecode extraction (`J->errinfo` is read as a number because
  `LJ_DUALNUM` is off on x64), fast-function fallback hook in
  `src/lj_ffrecord.c`, opt-in report in `lj_trace_freestate`.
* `src/lib_jit.c`: `jit.util.stats()`/`statsreset()` implementation.
* Generated `src/lj_libdef.h`/`src/lj_recdef.h` are build outputs (ignored
  by git); the source definitions are tracked.

## 3. Verification and before/after data

### Build and tests

* From the repository checkout: `timeout 180 make -j2` -> rc 0, no warnings
  (historical `v3/jit` measurement; not re-run in this docs pass).
* New tests:
  * `v3/tests/jit_semantics.lua`: fmod special values, `%s` primitives and
    `__tostring` mutation, table.insert edge positions/aliasing/GC, FNEW
    inherited/local/escaped/setfenv, UCLO/open upvalues, pairs/ipairs,
    strings/table builtins, metamethods, varargs, coroutine and FFI loops.
    Output is byte-identical for baseline JIT, baseline `-joff`, new JIT and
    new `-joff` (md5 `f518ab1bc7736ee3d6b32c5c1e245392`).
  * `v3/tests/jit_hotpaths.lua`: deterministic hot-path workload; identical
    md5 `7f41965a432398cdf5520d4753c4560b` across all four configurations.
  * `v3/tests/jit_telemetry.lua`: API compatibility, reset/zero behavior,
    compiled/FNEW-abort/link/fallback counters; skips cleanly on baseline
    where `jit.util.stats` is absent and stays green under `-joff`.
* Arena `luajit3_test/test.lua`: `11 passed, 0 failed, 0 skipped` (baseline
  also 11/11).
* `luajit2_test/test.lua`: `508 passed`, rc 0 (baseline 508 passed).
* `lua5.1_test/all.lua`: both baseline and new hit the same pre-existing
  finalizer/GC assertion failure at `gc.lua:269` (`error in finalizer` not
  propagated by the test expectation); no new failure location or traceback
  difference beyond progress-dot count/path/address.
* `v3/tests/feat/edge/fnew` differential checks:
  * `feat.lua`: md5 `499432b9c959e4614d876f33085784e1`
  * `edge.lua`: md5 `3b0c51b0f3364b7bcb1957adafce1f2b` (all four configs)
  * `fnew.lua`: md5 `fb14c165c25326aa47bc95b3b012b054` (all four configs)

### Standard 6 benchmarks

Serial, same-round, 7 rounds alternated order, pinned to CPU 0 with
`taskset -c 0`; outputs verified against arena expected values under both
default JIT and `-joff` for baseline and new (all match).  Shared-host load
made medians noisy, so minima are the primary comparison (all deltas within
noise/±1%):

| benchmark | base min (s) | new min (s) | base/new min | base med | new med |
|---|---:|---:|---:|---:|---:|
| spectral-norm | 0.1751 | 0.1748 | 1.0015 | 0.2078 | 0.2658 |
| n-body | 0.1328 | 0.1305 | 1.0179 | 0.2379 | 0.1842 |
| mandelbrot | 0.2139 | 0.2137 | 1.0008 | 0.2746 | 0.3162 |
| fannkuch-redux | 0.8344 | 0.8405 | 0.9927 | 1.2880 | 1.0241 |
| binary-trees | 0.4859 | 0.4865 | 0.9988 | 0.4949 | 0.7775 |
| nsieve | 0.1606 | 0.1593 | 1.0083 | 0.1757 | 0.1752 |

`fannkuch-redux` is trace-topology-sensitive; a separate 20-round alternating
run gave base/new min 0.8313/0.8488 (0.979x) before and 0.8339/0.8350
(0.9986x) after moving telemetry out of startup; median ratio ~0.996.  No
systematic standard-benchmark regression remains.

### Microbenchmarks (same process `os.clock`, 7 alternating rounds)

| case | base min (s) | new min (s) | speedup | result |
|---|---:|---:|---:|---|
| `math.fmod` (N=500k) | 0.0857 | 0.0677 | **1.27x** | 500000.5 |
| `string.format("%s:%s:%.2f")` (N=500k) | 0.4141 | 0.1437 | **2.88x** | 11555575 |
| `string.format("%s", int)` (N=500k) | 0.1388 | 0.0786 | **1.77x** | 2888895 |
| `table.insert(t,2,i)` (M=3000) | 0.0077 | 0.0066 | **1.17x** | 3001003001 |

Baseline `-jv` shows each baseline case as `stitch math.fmod`,
`stitch string.format`, or `stitch table.insert`; new build compiles one loop
trace for each (`started=1 compiled=1 aborted=0 links.loop=1`).

### Hot workload and fallback coverage

`v3/tests/jit_hotpaths.lua 10000` (pairs/ipairs, table/string builtins,
closures/varargs, metamethods, coroutine, FFI, fmod):

* Base min 0.0648 s (med 0.0665), new min 0.0586 s (med 0.0599):
  **1.11x** speedup.
* Baseline `-jv`: 48 trace event lines, 19 abort lines: 13 FNEW, 5 LLEAVE,
  1 NYIRETL.
* New JITSTATS: `started=27 compiled=21 aborted=6`, links
  `root=6 loop=11 stitch=4`, aborts `LLEAVE=4 LINNER=1 NYIRETL=1`, no NYI
  bytecode, `fallback_ff: tonumber=2 coroutine_yield=1
  coroutine_wrap_aux=1`.

`fnew.lua` (closure factory workload):

* Baseline `-jv`: 57 trace event lines, 48 abort lines, all `NYI: bytecode
  FNEW`.
* New JITSTATS: `started=34 compiled=20 aborted=14`, all remaining aborts
  are `FNEW=14`; no `UCLO` NYI.  (Local-upvalue closures intentionally stay
  governed fallback; zero/inherited closure paths now compile.)

Remaining fallback probe (`fallback_probe.lua`: local-upvalue closures,
non-base-10 `tonumber`, `math.frexp`, pattern string functions,
`table.sort`, `table.remove`, coroutine, print):

* New JITSTATS: `started=29 compiled=22 aborted=7` (NYIBC=5 FNEW=5,
  LLEAVE=2); links `root=8 loop=5 stitch=9`; fallback fast functions:
  `tonumber=2`, `coroutine_yield=1`, `coroutine_wrap_aux=1`,
  `math_frexp=1`, `string_find=1`, `string_match=1`, `string_gsub=1`,
  `table_sort=1`.

## 4. Governed fallbacks left intentionally (current at base 97bd03b)

* `UCLO` close-upvalue paths with new local captures (reached only through
  the local-upvalue `FNEW` fallback); existing `lj_func_closeuv` call is
  recorded for safe inherited-scope paths. Local-upvalue `FNEW` remains NYI.
* Governed fallback edges for the now-recorded operations: non-base-10
  `tonumber(s, base)` records string first arguments with base 2..36 guards
  and non-constant base != 10 guards, but falls back to the interpreter for
  non-string first arguments (including numeric coercions), invalid/out-of-range
  bases (interpreter raises `base out of range`), and non-numeric base values;
  `table.remove` records valid 1-arg/2-arg table operations, but falls back for
  non-table arguments and invalid/out-of-range/NaN/fractional position types
  (return/error semantics preserved).  `..=` records string/number and
  `__concat` metamethod paths (parser/loader no longer set `PROTO_NOJIT` for
  `..=`); unsupported errors still go through the interpreter path.
* Still intentionally governed: `math.frexp`/other multiple result math
  helpers, pattern `string.find/match/gsub/gmatch`, `table.sort`, coroutine
  `wrap_aux/yield` stitching, and unrecorded `print` fallback.
* New-syntax paths not recorded: `BC_VARGT` (`...name`, which builds a fresh
  table at function entry) keeps `PROTO_NOJIT`; cdata/128-bit compound
  operations (including 128-bit integer arithmetic) intentionally abort or
  fall back to the interpreter rather than emitting unsafe truncating IR.
* Deep call-unroll/loop-leaving/return-to-lower-frame root aborts
  (`CUNROLL`, `LLEAVE`, `LINNER`, `NYIRETL`) and register-pressure/mcode/
  snapshot limits remain governed by the normal penalty/blacklist logic.

## 5. Relation to XI-SSA unified IR and next steps

Trace JIT fallback is a cliff because the recorder must translate each
bytecode/C fast function into trace IR; every unrecorded opcode aborts the
whole trace and penalizes the loop.  The telemetry here makes that cliff
measurable per reason/opcode/fast function and provides before/after gates.

XI-SSA direction: a unified SSA/PHI interpreter and IR should make fallback
gradual rather than an all-or-nothing trace abort: interpreter bytecode and
builtins execute from the same unified IR, and a trace/SSA backend can
selectively compile supported regions while falling back locally.  The
practical next steps are:

1. Reuse the semantic helpers added here (`lj_func_newL_trace`,
   `lj_tab_insert`, close-upvalue record formula) when lowering unified
   IR/builtins, so baseline interpreter/JIT and SSA interpreter agree.
2. Extend recorder coverage in priority order from the remaining probe:
   non-base-10 `tonumber` via a guarded C helper (base/string validation),
   `math.frexp`/multi-result math via IR temp refs, pattern string functions
   via string-pattern IR or governed side traces, `table.remove`/`table.sort`
   helpers, and coroutine fast-function guards.
3. Improve trace guard/side-trace quality: loop-unroll/return-side-trace
   budget tuning, snapshot/register-pressure diagnostics (`nyi_bytecode` and
   `abort_reason` counters already expose `TRACEOV`/`STACKOV`/`MCODELM`),
   and eventually SSA-level guard elimination/folding in the unified IR.
4. Keep telemetry zero-impact by default: counters are additive and the
   public API lives in lazily loaded `jit.util`; optional `LUAJIT_JITSTATS`
   is read only at state teardown.

## 6. Integration notes / risks

* `JitStats` is stored per `lua_State/global_State` (appended to `GG_State`
  after `recent_fixed`, preserving existing field offsets). `jit.util.statsreset()`
  and `LUAJIT_JITSTATS` only affect/report the owning state; C embedding with
  multiple states and sequential teardown is covered by
  `v3/tests/jit_stats_multistate.c` (run via `v3/tests/jit_stats_multistate.lua`).
  The counters remain non-thread-safe within one state.
* `lj_func_newL_trace` requires all proto upvalues to be inherited; the
  recorder guards this before emitting the call and the helper asserts it.
  Local-upvalue FNEW remains the safe interpreter/stitch fallback.
* `lj_tab_insert`, `lj_tab_remove` and `lj_tab_remove_last` are side-effect
  `IR_CALLS`; `lj_opt_mem.c` treats all of them as table write barriers
  (including walking `CARG` for the table argument).  Future table-mutating C
  helpers recorded as `IR_CALLS` must get the same treatment or use
  first-class IR stores.
* `BC_UCLO` level arithmetic depends on the FR2/base-slot layout; revisit
  if frame layout changes in the XI-SSA VM.  `lj_opt_fwd_uload` also treats
  `lj_func_closeuv` as a clobber barrier.
* `lua5.1_test` has a pre-existing finalizer/GC failure in both baseline and
  new builds under the conformance harness; it is not caused by these
  changes.

## 7. v3 syntax / FFI / dump governance update (v3/fix-jit)

* `BC_IDIV` (`//`) and numeric/bitwise `BC_COMPOUND` (`+=`, `//=`, `&=`, ...)
  are now recorded: `lj_record.c` emits `IR_DIV` + `IR_FPMATH(FLOOR)` for
  `BC_IDIV`/`//=` and the existing narrowed arithmetic/bit IR for compound
  assignments. `lj_parse.c` no longer sets `PROTO_NOJIT` for these opcodes.
  Non-numeric operands use the existing metamethod recorder; `BC_COMPOUND`
  metamethod calls are recorded with the compound third argument `true`
  (`rec_mm_arith3`). Tests: `v3/tests/jit_syntax_record.lua`.
* Governed new-syntax fallbacks retained:
  * `BC_COMPOUND` with `BC_CAT` (`..=`) was previously forced `PROTO_NOJIT` in
    the parser and on bytecode load; it is now recorded in `lj_record.c` via
    `TOSTR`/`BUFHDR`/`BUFPUT`/`BUFSTR` for string/number operands and
    `rec_mm_arith3(..., MM_concat)` for metamethod/non-string operands (third
    argument `true` preserved). `lj_parse.c` and `lj_bcread.c` no longer set
    `PROTO_NOJIT` for this subop; loader validation of `BCDUMP_F_EXT` and valid
    `BC_COMPOUND` subops remains, and ordinary `..` is unchanged. Thus
    `PROTO_NOJIT` is no longer used for `..=` in parsing or dump/load
    reconstruction.
  * `BC_VARGT` (`...name` named vararg) keeps `PROTO_NOJIT` because it builds a
    fresh table with frame-dependent varargs at function entry; bytecode load
    restores `PROTO_NOJIT` from the `BCDUMP_F_EXT` scan. Its interpreter path
    still fixes `L->top` before allocation (`lj_meta_vargt`).
  * cdata/128-bit operands in compound bit/arithmetic stay on the interpreter
    metamethod path rather than recording unsafe truncation; 128-bit `//` and
    bitwise/compound operations return normal Lua errors (no crash/hang),
    covered by `test/v3/ffi_int128.lua`.
  * `lj_meta.c` `meta_cat2` now synchronizes `L->top = curr_topL(L)` before
    buffer allocation/GC step, matching `lj_meta_cat`/`lj_meta_vargt`; this
    fixed interpreter-only crashes when concatenating long/numerous strings.
* `PROTO_BITOP` was removed from `GCproto.flags` (it overlapped the closure
  counter high bits). Dump flags are derived by recursively scanning bytecode:
  `BC_BNOT..BC_BSAR` -> `BCDUMP_F_BITOP`; `BC_IDIV`/`BC_COMPOUND`/`BC_VARGT` ->
  `BCDUMP_F_EXT`. `BCDUMP_VERSION` remains 2 and old v3 loaders still accept
  these dumps (EXT dumps are marked `NOJIT` by old loaders); the loader rejects
  extended opcodes without `BCDUMP_F_EXT`, invalid `BC_COMPOUND` subops,
  `BC_VARGT` on non-vararg protos, and unknown header flags.
* `PROTO_NOJIT` is not serialized in phead flags (upstream boundary); explicit
  `jit.off`/breakpoint state is local to the loaded function, while the
  unsupported `BC_VARGT` syntax fallback is reconstructed by the loader.
  `BC_COMPOUND` `BC_CAT`/`BC_IDIV`/arithmetic/bit subops remain JIT-able across
  dump/load; unsupported subops still fail loader validation.

## 8. JIT frontier recording additions (v3/enhance-jit-frontier, integrated at 97bd03b)

* `..=` (compound concatenation) is recorded on x64 for string/number
  operands and `__concat` metamethod paths (third argument `true` preserved)
  and is JIT-able across `string.dump`/load (`BCDUMP_F_EXT` loader validation
  remains). `PROTO_NOJIT` is no longer used for `..=`. Covering test:
  `v3/tests/jit_concat_compound.lua` (hot trace, dump/load, metamethod and
  non-string error parity, default == `-joff`).
* `table.remove` is now a recorded C fast function (`LJLIB_CF(table_remove)`
  with `recff_table_remove`), replacing the `LJLIB_LUA` bytecode body.
  `lj_tab_remove`/`lj_tab_remove_last` perform raw array/hash shifting with
  pre-created target slots for GC safety and return status/old value through
  an out-pointer. The recorder guards table type, numeric/string position
  coercion, tracked length/status and old-value type; it records both the
  1-argument last-element and 2-argument indexed forms. Non-table, invalid/NaN
  position and error paths abort/stitch to the interpreter; out-of-range and
  sparse tables preserve return-count/no-op semantics. `lj_opt_mem.c` lists
  the remove calls as alias/write barriers for `ALEN`/`ALOAD`/`HLOAD`
  forwarding. Tests: `v3/tests/jit_table_remove.lua`.
* Non-decimal `tonumber(s, base)` is recorded via
  `lj_strscan_base`/`IRCALL_lj_strscan_base`; integer bases 2..36 are guarded
  (including `base != 10` for non-constant bases), whitespace/sign/prefix/
  invalid parsing matches the interpreter `strtoull` path, and non-string
  first arguments or invalid base values use interpreter fallback. Tests:
  `v3/tests/jit_tonumber_base.lua`.
* `jit.util.stats()`/`statsreset()` remain per `lua_State`/global state; the
  per-state fallback budget test `v3/tests/jit_fallback_budget.lua` asserts
  valid hot `..=`/`table.remove`/`tonumber(s, base)` loops compile with zero
  NYIBC/COMPOUND/CAT/table_remove/tonumber fallbacks and links > 0, then checks
  NaN-remove and non-string-tonumber edge fallback accounting, reset, and clean
  reruns in default and `-joff` modes.
* At base `97bd03b` `v3/tests/jit_*.lua` contains 9 tests: `jit_concat_compound`,
  `jit_fallback_budget`, `jit_hotpaths`, `jit_semantics`, `jit_stats_multistate`,
  `jit_syntax_record`, `jit_table_remove`, `jit_telemetry`, and
  `jit_tonumber_base`. The enhancement reports recorded default/`-joff` runs
  passing for all of them; the final docs pass did not re-run builds/tests.
  Remaining governed fallbacks are listed in section 4 (local-upvalue
  FNEW/UCLO, `math.frexp`, pattern functions, `table.sort`, coroutine
  wrap/yield, `print`, `BC_VARGT`, cdata/128-bit compounds).
