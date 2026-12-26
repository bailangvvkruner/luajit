# XI-SSA M1 Independent Verification Plan and Proof (H11–H18)

**Status: PREPARED — NOT RUN.** This document fixes the M1 verification
protocol, hypotheses, assumptions and expected observations *before* the M1
implementation is validated. The only measured results are recorded in the
final execution section appended after the remote runs. Any post-observation
harness amendment must be committed separately with a transparent explanation.

Independent verifier worktree: `/workspace/luajit3/wt_xi_m1_verify` on branch
`v3/core-xi-m1-verify`, base `3c3f669`. Implementation worktree (read-only for
the verifier): `/workspace/luajit3/wt_xi_m1` on `v3/core-xi-m1`. Independent
harness: `test/v3/xi_ssa_m1_diff.lua`; M0 baseline harness adapted for the M1
subset: `test/v3/xi_ssa_diff.lua`; tracking report:
`/workspace/luajit3/coord/xi_m1_track.md`.

The differential oracle is always the **original unmodified Lua bytecode
function** executed in the same candidate binary and same process, compared as
a complete result pack (pcall success/error, exact error value/message, return
count, every value). Implementation docs/tests are never used as semantic
oracles.

---

## 0. Hard execution boundaries

* No local compilation, build or test. Only remote Docker build/test via
  `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py`.
* Only remote workspace `luajit3_verify_m1` is used. Never touch
  `luajit3_core`, `luajit3_xi`, `luajit3_xi_m1`, `luajit3_verify`,
  `luajit2_core`, etc. Never CNB/trigger CI; never print credentials.
* Every remote command is serialized with
  `flock /workspace/luajit3/run.lock timeout N ...`.
* Never modify `/workspace/luajit3/wt_xi_m1` or other worktrees. A read-only
  candidate copy `/tmp/xi_m1_candidate` is made from `wt_xi_m1` when M1 commits
  are present (excluding `.git` and build artifacts), and verifier-owned
  harness/proof files are overlaid into that copy only.
* No `make -C src depend`. `.relver` numeric is materialized inside the
  container from candidate HEAD epoch; never committed.
* Verifier edits are restricted to:
  `test/v3/xi_ssa_m1_diff.lua`, `v3/docs/XI_SSA_M1_PROOF.md`,
  `test/v3/xi_ssa_diff.lua`, `v3/docs/XI_SSA_PROOF.md`, and
  `/workspace/luajit3/coord/xi_m1_track.md`.

## 1. Provenance anchors / exact commands

| Item | Value / location |
| --- | --- |
| Base commit | `3c3f669` (XI-SSA M0 recorded, docs + ASan/UBSan fix) |
| Verifier worktree / branch | `/workspace/luajit3/wt_xi_m1_verify` / `v3/core-xi-m1-verify` |
| Implementation worktree / branch | `/workspace/luajit3/wt_xi_m1` / `v3/core-xi-m1` |
| Remote builder | `192.168.10.183`, image `owbuild-builder:bookworm` |
| Allowed remote workspace | `luajit3_verify_m1` (`/workspace` in container) |
| Build helper | `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py` |
| Independent M1 harness | `test/v3/xi_ssa_m1_diff.lua` |
| Adapted M0 baseline harness | `test/v3/xi_ssa_diff.lua` |

Sync/build/test protocol (all commands remote through `owbuild.py`; only after
implementation commits exist and candidate overlay is prepared):

```sh
OW=/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py
# Create read-only-derived candidate copy from implementation worktree:
rm -rf /tmp/xi_m1_candidate
mkdir -p /tmp/xi_m1_candidate
git -C /workspace/luajit3/wt_xi_m1 archive HEAD | tar -x -C /tmp/xi_m1_candidate
# Overlay verifier-owned harness/proof files from wt_xi_m1_verify:
cp /workspace/luajit3/wt_xi_m1_verify/test/v3/xi_ssa_m1_diff.lua \
   /tmp/xi_m1_candidate/test/v3/
cp /workspace/luajit3/wt_xi_m1_verify/test/v3/xi_ssa_diff.lua \
   /tmp/xi_m1_candidate/test/v3/
cp /workspace/luajit3/wt_xi_m1_verify/v3/docs/XI_SSA_M1_PROOF.md \
   /tmp/xi_m1_candidate/v3/docs/
cp /workspace/luajit3/wt_xi_m1_verify/v3/docs/XI_SSA_PROOF.md \
   /tmp/xi_m1_candidate/v3/docs/
# Sync candidate to the single allowed workspace:
flock /workspace/luajit3/run.lock timeout 180 \
  "$OW" sync /tmp/xi_m1_candidate --name luajit3_verify_m1 --clean \
  --exclude .git --exclude '*.o' --exclude src/luajit --exclude '*.a'
# Inside container: materialize numeric .relver from candidate epoch, then:
#   make clean && make -j8
```

Execution-time candidate details to record: implementation commit hash(es),
candidate HEAD epoch, `git status --short`, candidate binary SHA-256, exact
`make clean && make -j8` log, `.relver` numeric, version string (must not be
`ROLLING`).

Remote test commands (both modes, repeat determinism, serialized; keep logs):

```sh
timeout 180 env LUA_PATH= LUA_INIT= ./src/luajit test/v3/xi_ssa_m1_diff.lua
timeout 180 env LUA_PATH= LUA_INIT= ./src/luajit -joff test/v3/xi_ssa_m1_diff.lua
timeout 180 env LUA_PATH= LUA_INIT= ./src/luajit test/v3/xi_ssa_m1_diff.lua
timeout 180 env LUA_PATH= LUA_INIT= ./src/luajit -joff test/v3/xi_ssa_m1_diff.lua
timeout 180 env LUA_PATH= LUA_INIT= ./src/luajit test/v3/xi_ssa_m0.lua
timeout 180 env LUA_PATH= LUA_INIT= ./src/luajit -joff test/v3/xi_ssa_m0.lua
timeout 180 env LUA_PATH= LUA_INIT= ./src/luajit test/v3/xi_ssa_diff.lua
timeout 180 env LUA_PATH= LUA_INIT= ./src/luajit -joff test/v3/xi_ssa_diff.lua
timeout 90 env LUA_PATH= LUA_INIT= ./src/luajit test/v3/test_idiv_bitmm.lua
timeout 90 env LUA_PATH= LUA_INIT= ./src/luajit -joff test/v3/test_idiv_bitmm.lua
timeout 90 env LUA_PATH= LUA_INIT= ./src/luajit test/v3/test_syntax_edges.lua
timeout 90 env LUA_PATH= LUA_INIT= ./src/luajit -joff test/v3/test_syntax_edges.lua
timeout 90 env LUA_PATH= LUA_INIT= ./src/luajit test/v3/dump_compat.lua
timeout 90 env LUA_PATH= LUA_INIT= ./src/luajit -joff test/v3/dump_compat.lua
timeout 420 env LUA_PATH= LUA_INIT= V3_QUICK=1 V3_CHECK_INTERNAL_BENCH=0 \
  LUAJIT=./src/luajit sh test/v3/run.sh
bash v3/scripts/doc_check.sh
# Optional sanitizer build (ASan/UBSan), selected xi tests, lj_xi* UBSan=0:
V3_ASAN_BUILD_DIR=/tmp/xi_m1_asan V3_ASAN_KEEP_BUILD=1 \
  V3_ASAN_SKIP_SELFHOST=1 V3_JOBS=8 ASAN_OPTIONS=detect_leaks=0 \
  bash v3/scripts/asan.sh
```

Deterministic harness summary line:

```
PASS xi_ssa_m1_diff checks=<N> failures=0
```

or on failure:

```
FAIL xi_ssa_m1_diff checks=<N> failures=<F>
```

`<N>` must be identical across default JIT, `-joff` and repeated runs. The exact
value is deliberately not predicted before execution.

## 2. M1 contract under test

M1 extends the M0 sidecar CFG-SSA IR from numeric scalars to real Lua TValues:

* General TValue params/returns; string constants referenced via the proto GC
  constant index (no GC pointers stored in IR); local `TNEW` tables with correct
  array/hash hints; raw table gets/sets `TGETS/TGETB/TGETV/TSETS/TSETB/TSETV`.
* External-effect invariant: stores are allowed only to tables allocated by
  `TNEW` in the same function, including through PHI local-table provenance.
  Stores to input or loaded tables are rejected at compile time (`nil, err`).
  Calls, globals, upvalues, varargs, closures, multiple returns, FFI,
  coroutines, `^`, `//`, bitwise ops, numeric `for`, TDUP/template tables,
  `LEN`, `CAT`, etc. reject cleanly. Accepted/rejected functions keep
  byte-identical dumps, reload independently, and have no XI serialization.
* Entry guards (M0 contract preserved): functions with statically
  numeric-required fixed parameters fall back to the original function with
  exact arguments/results **before any XI execution/effects** when a fixed
  param is missing/nil/string/bool/table; `fallbacks+1`, `executed` and
  `xi_insns` unchanged. Table-read-required input params with metatables fall
  back to the original before XI execution or otherwise preserve exact
  `__index`/`__newindex` semantics; no raw XI table get may silently bypass a
  metamethod. General-TValue functions (identity/passthrough/NOT/truthiness,
  local table storage) accept non-numbers on the XI path with no fallback.
* Runtime guards / deferred fallback: arithmetic/ordered comparisons on
  non-number operands (numeric/coercible strings, tables with `__add`/`__lt`,
  invalid operations) fall back to the original from the start and match exact
  original result/error (pcall status + value/error text). Equality is exact
  for nil/bool/number/string scalar cases on the XI path and falls back for
  table/function/userdata/thread/cdata/metamethod cases. Truthiness/NOT is
  exact for any TValue. Table keys nil/NaN/table/function/bool/string/number
  get/set semantics match original exactly (nil/NaN set errors match; `t[nil]`
  get returns nil); local table values mixed types preserved; freshly allocated
  `TNEW` tables returned with contents intact; missing keys yield nil.
* Effect safety: local table mutations before a runtime-guard fallback must not
  mutate external/input tables; original result/error must be exact; local
  tables must be GC-safe. Read-only input tables stay unchanged.
* GC/rooting: allocation/GC stress across many XI calls with `TNEW`/`TSET`,
  strings and returned tables; `collectgarbage("collect")` and low GC thresholds
  must not crash, corrupt fields, or leave stale GC pointers; long loops must
  survive GC inside table allocations. Weak-table/GC lifetime and large
  `ndefs`/`lua_checkstack` probes are included.
* Stats: `compiled`, `rejected`, `fallbacks`, `executed`, `xi_insns`, `reused`
  are nonnegative finite integers; `statsreset` zeroes all six; repeated compile
  reuses IR (`compiled+1`, `reused+1`, dump unchanged); M0 numeric fallback
  behavior is unchanged; mid-run fallback counters match the implementation's
  documented policy (verified independently against source/doc and encoded
  exactly); `_verify_selftest() == true` including malformed IR negatives for
  new ops/constants/local-table provenance/type/PHI.

## 3. Falsifiable hypotheses H11–H18

### H11 — API surface, stats shape/reset/reuse, verifier selftest

Hypothesis: `require("jit.xi")` exposes `compile/stats/statsreset/
_verify_selftest`; `jit.xi` shares the same module table. `stats()` contains
nonnegative finite integer fields `compiled, rejected, fallbacks, executed,
xi_insns, reused`; `statsreset()` zeroes all six. `_verify_selftest()` returns
exactly `true` at harness start and end, and the implementation's selftest
includes negative mutations for new opcodes/constant indices/local-table set
provenance/types/PHIs (verified by source inspection because the verifier
exposes no raw IR mutation API). Repeated `xi.compile(fn)` on the same prototype
returns usable wrappers and increments `compiled` and `reused` by 1 each with
dump unchanged and no fallback/reject; rejected compile increments only
`rejected` and leaves `xi_insns` unchanged.

Falsified by: missing/wrong API or stats field, negative/fractional/NaN values,
nonzero reset, selftest false/throw, missing new-op/PHI/provenance negatives in
source audit, wrong compile/reuse counter deltas, or dump change on reuse.

### H12 — M1 accepted semantics: TValue params/returns, strings, local TNEW, raw table ops

Hypothesis: For every required M1 accepted shape, `xi.compile` returns a
wrapper and every positive vector executes on the XI path (`executed+1`,
`fallbacks` unchanged, `xi_insns` per dynamic/static mode) with a result pack
equal to the original bytecode function under both default JIT and `-joff`:

* Identity/return of nil, booleans, numbers (incl. `-0`/NaN/Inf), strings,
  tables, functions, userdata, threads and cdata (when FFI available); unused
  params do not spuriously guard.
* String constants returned, compared with `==`/branches and multiple distinct
  constants/escapes, preserving exact string values across GC and reload.
* Local `TNEW` tables: `local t={}` field stores/loads with `TSETS/TSETB/TSETV`,
  array sequence `{a,b,c}` TNEW array hints (`#t`/indexes), dynamic-key
  `{[k]=v}` hash hints, nested table values, PHI local-table provenance across
  branches and loop-carried locals, returned table contents/intact empty/missing
  nil, and mixed TValue values in table fields.
* Raw reads from metatable-free input tables: `TGETS/TGETB/TGETV` return
  present/missing values exactly and leave the input table byte-for-byte
  unchanged.

Falsified by: clean rejection of a required M1 shape, any result/error/return
count mismatch, explicit anchor value mismatch, fallback on an accepted path,
input mutation, or dump/reload/recompile mismatch.

### H13 — External-effect invariant and rejection corpus integrity

Hypothesis: Every store to an input table (alias, branch, mixed PHI), loaded
table (field/element/low-level loaded local), and every unsupported feature
class rejects at compile time with `nil, non-empty err`, incrementing only
`rejected`; original functions remain usable before/after, dump bytes are
identical before/after rejection and after reload, reloaded originals work for
non-upvalue functions, and no XI serialization appears in dumps. Required
rejects include stores to input/loaded tables, calls/globals, upvalues,
varargs, closures/child protos, multiple returns, FFI, coroutines, `^`, `//`,
all bitwise ops, numeric/generic `for`, TDUP/template tables, `LEN`, `CAT`,
metamethod/call shapes, and repeated rejection of the same function.
Non-function compile inputs (`nil`, bool, number, string, table, C function,
missing arg) reject without throwing and leave the module usable.

Falsified by: accidental acceptance of any required reject, throw from
`xi.compile`, wrong counters, original/dump/reload change, or module breakage.

### H14 — Entry guards: numeric-required precision and metatable table reads

Hypothesis:

* Functions with statically numeric-required fixed params (`add`, cmp/loop
  expressions) fall back at entry for missing/nil/string/bool/table/function
  args: exact original result/error, `fallbacks+1`, `executed` unchanged,
  `xi_insns` unchanged. Extra non-number arguments beyond fixed params do not
  fall back. Zero-param functions never fall back on extra args.
* Functions whose params are not numeric-required (identity/passthrough, NOT,
  unused params, local-table value storage) accept strings/tables/nil/bools/
  functions/userdata on the XI path with no fallback.
* Table-read-required input params: plain table reads execute on XI path; a
  table carrying a metatable (`__index` function/table) yields exact original
  result and exact `__index` side-effect count (missing key forces fallback; no
  raw XI get returns nil where original calls `__index`). Non-table values for
  table-read params match original exact error/string-metatable behavior via
  fallback, never a raw table op on a non-table. Loaded-table reads with a
  metatable either cleanly reject or match exact metamethod semantics/side
  effects (including hooks/traces). Read-only input tables remain unchanged.

Falsified by: wrong fallback/executed/xi_insns delta on numeric-required
fallback, general-TValue param falling back or misbehaving, metamethod bypass,
missing `__index` side effect, non-table raw indexing, or input mutation.

### H15 — Runtime guards, deferred fallback, equality, truthiness, table keys, effect safety

Hypothesis:

* Arithmetic/mod/unary minus and ordered comparisons on values loaded from
  plain input tables fall back to original from the start when operands are
  non-number/coercible strings/tables with `__add`/`__lt`/`__unm`/invalid
  types; exact result/error/return count; metamethod side-effect counts and
  `__eq` side effects match original; errors match exact pcall error string.
* Equality for scalar nil/bool/number/string runs on XI path with exact
  semantics (`NaN~=NaN`, `-0==0`, number-vs-string false, etc.); non-scalar
  table/function/userdata/thread/cdata and `__eq` cases fall back with exact
  results and duplicate-evaluation-safe side effects.
* Truthiness/NOT/branch is exact for every TValue type, executed on XI path.
* Table get/set with keys nil, NaN, table, function, bool, string, number:
  valid keys preserve values in returned local tables; nil/NaN set raises exact
  original error; nil/NaN get matches original (nil); input table keys remain
  unchanged; invalid keys do not corrupt/crash.
* Mid-run effect safety: a function that mutates local tables before a runtime
  arithmetic guard fails (string coercion, non-arith table error, `__add`
  metamethod) returns/raises exactly the original result/error, leaves input/
  external tables unchanged, and repeatedly GC'd partial local tables cause no
  corruption; loop-local table mutations before guard failure behave likewise.
* Mid-run fallback counters match the documented policy verified from
  implementation source/docs (harness encodes exact `fallbacks`, `executed`,
  `xi_insns` deltas; entry guard fallback remains 0 XI execution).

Falsified by: any result/error mismatch, raw XI operation bypassing guard
(wrong nil/coercion/metamethod), wrong side-effect count, external table
mutation, counter mismatch vs documented/source behavior, crash, or GC
corruption.

### H16 — GC/rooting, weak tables, large ndefs, lifetime stress

Hypothesis: Under aggressive `collectgarbage("collect")` cycles and low pause/
stepmul thresholds (when supported):

* A long XI loop allocating 2000 local tables (`TNEW` + `TSETS/TSETB/TSETV`
  including table-in-table references) matches original, survives GC inside
  allocations, and selected fields/indexes/lengths remain intact after GC.
  Repeated medium loops with kept/dropped results and GC between calls never
  corrupt returned tables or crash.
* Dynamically loaded functions with many distinct string constants compile,
  run, dump-check, survive GC when wrappers are kept after originals dropped,
  and still return exact string values.
* Returned local tables with string-constant fields survive GC, work as weak
  keys while strongly referenced, and clear from weak tables after strong refs
  drop; weak-table input reads with metatable are GC-safe.
* Large `ndefs`/framesize probes (120 locals numeric chain; 60 local TNEW tables)
  compile and execute correctly before/after GC without `lua_checkstack`/stack
  overflow or corruption.
* 120 mixed dynamic accepted shapes and 40 rejected shapes compile/call/dump and
  are dropped across GC cycles without crash, stale results, or corruption.

Falsified by: crash/assert, sanitizer error, wrong result after GC, weak entry
not clearing while unreferenced or vanishing while rooted, dump change, or
large-frame/stack failure.

### H17 — XI-path honesty, hook observability, exact stats, determinism

Hypothesis: Accepted XI calls execute **zero** line events from the original
function's source under `debug.sethook(...,"l")` with JIT disabled, while entry
fallback and mid-run runtime fallback execute the full original line-event
sequence (same sequence as direct original call) and match results/errors.
Hook probes cover numeric add accepted/entry fallback, M1 local-table/string
accepted and mid-run arithmetic fallback, and table-read accepted/fallback.
Stats: positive corpus counters exact; numeric M0 fallback unchanged; accepted
XI path `executed+1`/`fallbacks` unchanged and `xi_insns` per mode; fallback
counters exact; hot loops (3000 accepted calls; 4000 mixed calls with 800
fallbacks) produce exact results and expected counters; repeated compile reuse
and reset behavior exact; output byte-identical across default JIT, `-joff`
and repeated runs.

Falsified by: any original-source line event on accepted XI call, missing/
different line sequence on fallback, counter mismatch, nondeterministic output
difference between modes/runs, or wrong hot-loop result/counter.

### H18 — Regression, provenance, build and sanitizer integrity

Hypothesis: Candidate builds cleanly (`make clean && make -j8`, numeric
`.relver`, version not `ROLLING`, zero compiler warnings/errors in log) inside
`luajit3_verify_m1`. Existing implementation test `test/v3/xi_ssa_m0.lua` passes
in both modes; adapted `test/v3/xi_ssa_diff.lua` passes both modes with all M0
numeric/fallback/dump/verifier checks preserved; M1 harness passes both modes
and repeats with identical output; `test_idiv_bitmm.lua`,
`test_syntax_edges.lua`, `dump_compat.lua` pass both modes; full
`V3_QUICK=1 test/v3/run.sh` passes; `v3/scripts/doc_check.sh` passes; optional
ASan/UBSan build runs selected xi tests without new `lj_xi*` UBSan errors or
ASan failures (pre-existing core recover-mode limitations tolerated and named).

Falsified by: build warning/error, ROLLING/non-numeric version, any regression
test failure, doc check failure, nondeterministic mode output, or sanitizer
failure in `lj_xi*`.

## 4. Harness structure and assumptions (recorded before run)

* `test/v3/xi_ssa_m1_diff.lua` uses only pure Lua 5.1/LuaJIT syntax and
  deterministic diagnostics; no timings or addresses are printed. Failure
  labels include check names and formatted values.
* Numeric equality treats all NaNs equal and distinguishes `+0`/`-0` via sign.
  Tables compare structurally for returned local tables (identity shortcut for
  shared objects); cdata results from separate original calls compare via
  safe `==` pcall; volatile thread/cdata results in negative corpus are checked
  by type rather than object identity.
* `xi_insns` mode detection: harness accepts either dynamic executed-instruction
  counting (increases on accepted calls, unchanged on entry fallback) or static
  lowered-instruction counting (unchanged across calls after compile). The
  observed mode is determined at runtime and asserted consistently.
* Required M1 positive shapes must compile and execute on the XI path (no
  fallback). `tget_nested_meta` (loaded-table read whose result has a
  metatable) is currently an adversarial probe accepting either clean compile
  rejection or exact metamethod semantics/side-effect match; it must never
  silently return nil/raw bypass. All other listed positive shapes require
  acceptance.
* Mid-run/runtime fallback counters: base invariants asserted immediately
  (`fallbacks+1`, compiled/rejected unchanged, executed delta 0/1, xi_insns
  nondecreasing). Exact `executed`/`xi_insns` deltas for mid-run fallback are
  compared against the documented policy after inspecting implementation
  source/`v3/docs/XI_SSA_M1.md`; if implementation documentation differs from
  observed/source behavior, report as a defect (documented-counter mismatch).
* `_verify_selftest` is the only verifier entry exposed to Lua; malformed-IR
  negative details for new ops/constant indices/local-table provenance/types/
  PHIs are audited in `src/lj_xi_lower.c` and the implementation test, while
  the harness asserts the selftest hook returns true before/after stress.
* M1 harness uses FFI only from harness code to create cdata values and to
  exercise an FFI-referencing rejected function; the XI-compiled functions
  under test never contain FFI bytecode. If FFI is unavailable on a candidate
  build, cdata probes are skipped and recorded as an environment gap (not a
  silent pass).
* Expected check count is not fixed in advance; determinism is verified by
  byte-identical harness output across default JIT, `-joff` and repeated runs.

## 5. Reporting and acceptance

M1 verification passes only if all H11–H18 hold on one recorded candidate
commit/overlay with build, test and regression logs preserved, plus source audit
of verifier selftest coverage and documented mid-run counter policy. Any
mismatch is reported as a bug with a minimal reproducer in
`/workspace/luajit3/coord/xi_m1_track.md` and the final summary; verifier does
not edit implementation files. Sanitizer-only low-severity issues are recorded
with exact file/line and classification even if functional checks pass.
