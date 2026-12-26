# XI-SSA M1 Independent Verification Plan and Proof (H11–H18)

**Status: VERIFIED — PASS (H11–H18 all pass under the lead-amended M1 contract
accepting `BC_TDUP`/template tables).** The pre-run protocol and hypotheses
H11–H18 are preserved below with the amendment marked explicitly; measured
results, verdicts, exact logs, source audit notes and transparent harness
amendments are recorded in the final execution section appended after the
remote runs.

**Contract amendment (lead decision):** `BC_TDUP`/template tables are accepted
as a documented positive M1 extension rather than a rejection shape. The
implementation represents a template by its prototype KGc table index in the
sidecar IR (no GC pointer in IR), duplicates it at runtime with `lj_tab_dup`,
and treats the returned copied table as a local table for write-barrier and
provenance purposes. The original pre-amendment verification (commit
`cab8f06`) recorded H13/H18 FAIL solely for TDUP rejection expectations; that
result is superseded by lead decision and transparent harness updates
`6ccb609`/`725f84d`, followed by a full independent build/test/ASan rerun
recorded in section 6.

**M2 expansion amendment (verifier branch `v3/core-xi-m2-verify`):**
Read-only upvalues, strict fixed 0/1-result nested CALL and fixed multiple
returns are accepted M2 shapes. `test/v3/xi_ssa_m1_diff.lua` was transparently
amended for that expanded accepted subset: the four M1-lifted negative probes
(`upvalue_add`, `upvalue_bool`, `multi_ret`, `multi_ret_nil`) were replaced
with seven genuine M2 rejects (`upvalue_setupval`, `upvalue_setupval_compound`,
`call_tail`, `call_multi_result`, `call_multret_args`, `ret_multret_call`,
`fnew_child_explicit`), and positive M2 upvalue/nested-call/ret2/ret4 probes
with differential result, dump/reload and stats assertions were added. All
M1 checks (general TValue, strings, TNEW/TDUP tables, raw table reads,
non-local store rejection, entry/runtime guards, effect safety, GC/rooting,
stats/reuse/selftest, dump/hook determinism) remain in place. Lead amendment:
fixed CALL accepts arbitrary fixed `nargs >= 0` (`C=nargs+1 >= 1` within
frame bounds) with 0/1 results (`B=1/2`), rejecting `B=0/B>=3`, `C=0`,
`CALLM`/`CALLT`/varargs; the earlier D1 record was a prompt operand-label
swap, not an implementation defect. Full M2 protocol, H19–H27 verdicts,
candidate provenance and run logs are recorded in
`v3/docs/XI_SSA_M2_PROOF.md`.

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
  array/hash hints; accepted positive `TDUP`/template tables referenced via
  the proto KGc table index and duplicated into fresh local tables via
  `lj_tab_dup`; raw table gets/sets `TGETS/TGETB/TGETV/TSETS/TSETB/TSETV`.
* External-effect invariant: stores are allowed only to tables allocated by
  `TNEW` or `TDUP` in the same function, including through MOV/PHI local-table
  provenance. Stores to input or loaded tables are rejected at compile time
  (`nil, err`). Calls, globals, upvalues, varargs, closures, multiple returns,
  FFI, coroutines, `^`, `//`, bitwise ops, numeric `for`, `LEN`, `CAT`, etc.
  reject cleanly. Accepted/rejected functions keep dump invariance (TDUP hash
  template byte-identity is verified in deterministic `string.dump(fn,"d")`
  mode; default dump compile invariance and reload semantics are also checked),
  reload independently, and have no XI serialization.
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
* Local `TDUP`/template tables (accepted positive M1 extension): constant
  array/hash templates including strings/booleans/numbers/nil markers, variable
  overlay (`{1,2,x=v,[k]=v}`), shared template immutability across calls and
  returned-copy mutation, fresh independent table per call, alias/MOV and PHI
  provenance, loop overlay, nested templates, input-table values written into
  the local copy without mutating input/template, compile reuse, dump/reload,
  and `jit.util.funck` audit that a prototype KGc table template exists.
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
all bitwise ops, numeric/generic `for`, `LEN`, `CAT`, metamethod/call shapes,
and repeated rejection of the same function. `BC_TDUP`/template tables are
**not** in the reject corpus after the lead contract amendment; they are
accepted positive shapes verified under H12/H16 instead.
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
* TDUP template tables/string constants remain intact across GC when wrappers
  are kept after originals drop (template retrieved through wrapper
  upvalue/proto); fresh copies mutate independently; TDUP results used as weak
  keys clear after strong references drop; TDUP write-barrier stress storing
  fresh strings/tables across GC preserves values and template raw fields.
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
`sh test/v3/run.sh` passes (50 test files x 2 modes); `v3/scripts/doc_check.sh`
passes; ASan/UBSan build runs the full scripted suite (51 files x 2 modes plus
selfhost) without new `lj_xi*` UBSan errors or ASan failures (pre-existing core
recover-mode limitations tolerated and named).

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
* TDUP/template tables are required accepted positive shapes under the lead
  amendment. Relative to pre-amendment text, the four TDUP rejection probes
  were removed from both harnesses and positive differential/dump/GC/alias/
  input-template vectors were added. Hash-template dump byte-identity uses
  deterministic `string.dump(fn,"d")`; default `string.dump` writes hash slots
  in physical order (base v3 dump behavior), so only default compile invariance
  and default-dump reload behavior are required, while deterministic mode tests
  canonical reload/recompile byte identity.

## 5. Reporting and acceptance

M1 verification passes only if all H11–H18 hold on one recorded candidate
commit/overlay with build, test and regression logs preserved, plus source audit
of verifier selftest coverage and documented mid-run counter policy. Any
mismatch is reported as a bug with a minimal reproducer in
`/workspace/luajit3/coord/xi_m1_track.md` and the final summary; verifier does
not edit implementation files. Sanitizer-only low-severity issues are recorded
with exact file/line and classification even if functional checks pass.


---

## 6. Final execution record (lead-amended contract; candidate HEAD `3d6b80a`)

### 6.1 Provenance and exact build

| Item | Value |
| --- | --- |
| Implementation worktree | `/workspace/luajit3/wt_xi_m1`, branch `v3/core-xi-m1`, clean |
| Implementation commits validated | `4f74207` skeleton, `6a78100` tests, `5c306e6` GC steps/tests, `3d6b80a` docs + padding |
| Candidate HEAD | `3d6b80a098a59042a1a203063e9cb5bb45af3f2a` |
| Candidate `.relver` epoch | `1798310321` (from `git show -s --format=%ct HEAD`; archive contains numeric `.relver`) |
| Verifier worktree / branch | `/workspace/luajit3/wt_xi_m1_verify` / `v3/core-xi-m1-verify` |
| Verifier commits | `1b44cb6`, `4081c8c`, `90f5c95`, `f90f62f`, `ab96dd4`, `cab8f06` (initial pre-amendment record), `6ccb609` (TDUP accepted positive coverage / negative removal), `725f84d` (deterministic dump mode for hash-template byte identity), final proof/track commit after runs |
| Remote workspace | `luajit3_verify_m1` (`/workspace` in container), only workspace used |
| Candidate construction | `git -C /workspace/luajit3/wt_xi_m1 archive HEAD` into `/tmp/xi_m1_candidate`, then overlay verifier-owned `test/v3/xi_ssa_m1_diff.lua`, `test/v3/xi_ssa_diff.lua`, `v3/docs/XI_SSA_M1_PROOF.md`, `v3/docs/XI_SSA_PROOF.md` |
| Sync command | `flock /workspace/luajit3/run.lock timeout 180 .../owbuild.py sync --name luajit3_verify_m1 --clean /tmp/xi_m1_candidate` |
| Build command | `make clean >/dev/null 2>&1; make -j8` in `/workspace` remote container (numeric `.relver` already materialized in archive; no local build/test) |
| Build result | `build_rc=0`; `warn_count=0`; `LuaJIT 2.1.1798310321 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/` |
| Binary SHA-256 | `97d80bf2c9d8729959719b8d735de314c53ddb1c157489acff92fccaeaae0fb7  src/luajit` |
| Logs retained remotely | `xi_build.log`, `xi_binary.sha256`, `xi_ssa_m1_diff_{default,joff}_r{1,2,3}.out`, `xi_ssa_diff_{default,joff}_r{1,2}.out`, `xi_ssa_{m0,m1}_{default,joff}.out`, `xi_v3_tests.log`, `xi_doc_check.log`, `xi_asan.log`, `asan_build/test-xi_ssa*.log` |

### 6.2 Test results (both modes, serialized remote runs)

All tests run with `./src/luajit` default JIT or `-joff`.

| Test | Default JIT | `-joff` | Notes |
| --- | --- | --- | --- |
| `test/v3/xi_ssa_m1.lua` | PASS (`PASS xi_ssa_m1`) | PASS (`PASS xi_ssa_m1`) | Implementation-owned M1 test |
| `test/v3/xi_ssa_m0.lua` | PASS (`PASS xi_ssa_m0`) | PASS (`PASS xi_ssa_m0`) | M0 numeric/fallback/stats preserved |
| `test/v3/xi_ssa_m1_diff.lua` | PASS `checks=8273 failures=0` (r1/r2/r3 identical) | PASS `checks=8273 failures=0` (r1/r2/r3 identical) | All 6 output files share SHA-256 `01cc9548677f95ac7b71737581963c68cf94f3ee5d4ac138ebd1122498969d4b` |
| `test/v3/xi_ssa_diff.lua` | PASS `checks=13285 failures=0` (r1/r2 identical) | PASS `checks=13285 failures=0` (r1/r2 identical) | All 4 output files share SHA-256 `60377e85443286198a575c201962364eb6e5635ad77d4ded9e769b6e2ad29694` |
| `sh test/v3/run.sh` (full, not `V3_QUICK`) | rc=0 | script runs each file in both modes | 100 `==` entries (50 files x 2 modes), 0 `FAIL`; includes `xi_ssa_m1_diff`, `xi_ssa_diff`, `xi_ssa_m0`, `xi_ssa_m1`, `test_idiv_bitmm`, `test_syntax_edges`, `dump_compat` |
| `bash v3/scripts/doc_check.sh` | rc=0 | n/a | `doc_check: failures=0`; `DOC CHECK PASSED` |
| ASan/UBSan full script (`V3_ASAN_STRICT_UB=0`) | rc=0 | script runs both modes | `PASS ASan/UBSan build (70s; version=1798310321)`; 51 test files x 2 modes all PASS; selfhost ASan/UBSan PASS; `ASAN/UBSAN CHECKS PASSED` |

Prior pre-amendment history: the first run against `3d6b80a` with the
pre-amendment harnesses failed only the TDUP rejection expectations
(`xi_ssa_m1_diff` `checks=6366 failures=14`; `xi_ssa_diff` `checks=12707
failures=6`; all other checks passed). After lead decision that TDUP/template
tables are accepted, commits `6ccb609`/`725f84d` updated the harness and this
final rerun passed cleanly. The pre-amendment FAIL record remains in verifier
git history (`cab8f06`) and is superseded, not hidden.

### 6.3 TDUP contract amendment and positive verification

Lead decision: `BC_TDUP`/template tables are accepted as a documented M1
extension, not an implementation defect. Implementation evidence and source
audit:

* `src/lj_xi.h` IR `XI_OP_TDUP` stores only an integer proto KGc index (no GC
  pointer in sidecar IR); `src/lj_xi_lower.c` accepts `BC_TDUP`, emits
  `XI_OP_TDUP`, verifier `xi_vtab` checks bounds/tag, and local-table provenance
  treats `XI_OP_TDUP` as local alongside `XI_OP_TNEW` through MOV/PHI.
* `src/lj_xi.c` runtime executes `lj_tab_dup` into a fresh table; template is
  rooted by the owning prototype; returned table is a local table with normal
  `TSET*` write barriers.
* Base dump support (`src/lj_bcwrite.c` `BCDUMP_KGC_TAB`, `src/lj_bcread.c`
  `bcread_ktab`) already serializes/restores template tables; deterministic
  mode `string.dump(fn,"d")` sorts hash keys canonically.

Independent positive coverage added (commits `6ccb609`, `725f84d`):

* M1 harness removed `template_array`/`template_hash_const`/
  `template_hash_dyn` negative probes and added:
  `td_array_const`, `td_hash_const` (nil marker + pairs count), `td_mixed_overlay`,
  `td_nil_marker_overlay`, `td_alias_phi`, `td_nested_templates`,
  `td_input_overlay`, `td_loop_overlay`; dedicated `td_shared` (template
  audit, shared template immutability under returned-copy mutation/GC, fresh
  per-call copies, compile reuse, deterministic dump/reload plus default-dump
  reload behavior), `td_alias_shared` (MOV/branch), `td_input_holder` (input/
  template unchanged); GC tests `gc_tdup_*` kept wrappers with template
  constants intact after originals dropped, `gc_tdup_weak` clearing, and
  `gc_tdup_barrier` fresh table/string stores across aggressive GC.
* Adapted M0 diff harness removed `template_table` negative and added
  `m1_tdup_array/hash/mixed/nested` accepted expanded cases plus
  shared/alias/input template checks and GC kept-wrapper/weak-key checks.
* Template presence audited independently via official `jit.util.funck`
  negative KGc indices (table values in prototype constant pool).

Results: all positive TDUP differential, template immutability, fresh-copy
isolation, nil-marker, variable/input/loop overlay, alias/PHI, nested-template,
compile-reuse, dump/reload/recompile, weak-key and GC/write-barrier checks pass
under default JIT and `-joff`, repeated runs, and ASan/UBSan. No TDUP runtime
defect (marker/scalar semantics, GC rooting, write barriers, or dump behavior)
was observed.

**Dump-order observation (harness amendment `725f84d`):** default
`string.dump(fn)` serializes hash-template nodes in physical hash-slot order
(`src/lj_bcwrite.c` uses sorted order only when `BCDUMP_F_DETERMINISTIC` flag
`"d"` is requested). Reloading a hash-template dump can therefore arrange
hash slots differently, so default dump bytes after reload are not guaranteed
byte-identical even though compile does not alter dumps and reloaded behavior
is exact. This is existing base v3 dump behavior (implementation docs/test
explicitly use deterministic `string.dump(...,"d")` for TDUP templates), not a
TDUP semantics/compile defect. The harness uses deterministic mode for
hash-template byte-identity reload/recompile checks while separately checking
default dump invariance across compile and default-dump reload semantics.

### 6.4 Hypothesis verdicts

| Hypothesis | Verdict | Evidence |
| --- | --- | --- |
| H11 API/stats/selftest | PASS | Final 8273-check run verifies module/API, required six stats fields, reset zero, reuse deltas, extra `midfallbacks`/`deopts` semantics, selftest true start/end. Source audit confirms verifier selftest known-good M0/M1/M1-PHI templates and negative mutations for string const tag/index, TNEW hbits, raw table ops/types/operands/keys, non-local table store and PHI local-table merge. One non-blocking coverage gap noted under remaining risks: selftest lacks a dedicated bad-TDUP-index/tag mutation (the live verifier does check `xi_vtab` for `XI_OP_TDUP`) and does not cross-check `numparams`/`framesize`/`proto_sizebc` against owning proto (IR internal only). |
| H12 M1 accepted semantics | PASS | All positive differential/identity/string/local-TNEW/PHI/raw-read and accepted TDUP/template differential vectors pass default/`-joff` with exact results and no fallback; includes array/hash/nil-marker/variable-overlay/nested/alias/loop/input-template shapes, template audit, fresh copies, dump/reload/recompile and compile reuse. |
| H13 external-effect/rejection invariant | PASS | All required rejects (stores to input/loaded/PHI-nonlocal tables, calls/globals/upvalues/varargs/closures/multi-return/FFI/coroutines/ops/numeric-for/LEN/CAT/metamethod shapes) cleanly reject with nil+nonempty error string, exact counters, dump invariance/reload; non-function inputs reject without throw; TDUP is accepted positive extension per amendment and excluded from reject corpus. |
| H14 entry guards / metatable reads | PASS | Numeric-required entry fallback preserved (`fallbacks+1`, `executed`/`xi_insns` unchanged), general TValue params accepted on XI path, metatable table reads exact `__index` side effects/fallback, non-table reads exact via fallback, input tables unchanged. |
| H15 runtime guards / deferred fallback | PASS | Arithmetic/mod/unm/ordered non-number and metamethod cases match exact pcall result/error and side-effect counts; scalar equality exact, non-scalar/`__eq` fallback exact; truthiness/NOT all-types exact; unsupported keys exact fallback/errors; local mutations before mid-run fallback safe and input unchanged; documented mid-run counters (`fallbacks+1`, `midfallbacks+1`, `deopts+1`, `executed` unchanged, dynamic `xi_insns` partial increase / static unchanged) all pass. |
| H16 GC/rooting/weak/large | PASS | 2000-table loop, kept/dropped wrappers/string constants, TDUP template constants after originals dropped, TDUP weak-result clearing, TDUP write-barrier stress, weak-table input reads, large ndefs/60 local tables, 120 dynamic and 40 rejection stress calls all match original/expected after GC; source audit confirms stack-slot rooting, recomputed `vals` after GC/allocation, template proto rooting, write barriers on every TSET; no sanitizer errors in xi code. |
| H17 hook honesty/stats/determinism | PASS | Zero original-source line events on accepted XI calls; fallback line sequences match direct original; hook/fallback/success stats exact; hot 3000 accepted/4000 mixed (800 fallback) results and counters exact; byte-identical harness output across default/`-joff` and repeated runs (`m1_diff` 6 runs identical; `xi_ssa_diff` 4 runs identical). |
| H18 build/regression/sanitizer integrity | PASS | Build clean `build_rc=0`, `warn_count=0`, numeric version `2.1.1798310321`; `xi_ssa_m0`/`xi_ssa_m1` pass both modes; adapted `xi_ssa_diff` passes both modes (13285 checks); `xi_ssa_m1_diff` passes both modes (8273 checks) with identical outputs; full `sh test/v3/run.sh` rc=0 with 100 entries/0 failures; `doc_check.sh` rc=0; full ASan/UBSan script rc=0 (`ASAN/UBSAN CHECKS PASSED`), no `lj_xi*` findings. |

### 6.5 Source audit notes (correctness / UB / GC / rooting / barriers)

* IR contains no GC pointers: constants store scalar values or prototype KGc
  indices; `xi_kgc`/`xi_kstr`/`xi_vstr`/`xi_vtab` validate/bounds-check against
  `pt->sizekgc` and expected tags; `XIConst` padding is zeroed (commit
  `3d6b80a`). TNEW/TDUP encoding matches `vm_x64.dasc` including the
  `0x7ff -> 0x801` array-size rule and `hbits = d >> 11`.
* TNEW/TDUP call `lj_gc_check_fixtop(L)` before allocation like VM, and
  recompute `vals = L->top - ndefs` after GC step/allocation; all SSA values
  remain in `TValue` slots rooted by `L->top`. TDUP template tables are rooted
  through the owning prototype (never exposed to Lua computations); a finalizer
  call on the same thread restores the stack top to the pre-call marker
  (verified against `gc_call_finalizer`/`lj_vm_pcall` layout), so slot recovery
  remains correct.
* Raw TGET/TSET paths guard table type and `metatable == NULL`, key guards
  reject nil/NaN/table/function keys via exact fallback, and TGETS/TGETB use
  raw lookup helpers. TSET paths recompute `vals` after `lj_tab_set` (which can
  allocate/rehash/GC), copy the value from rooted slots, and call
  `lj_gc_barriert(L, t, dst)` on every store. Local-table provenance is a
  greatest fixed point over MOV/PHI, including TNEW and TDUP; all non-local
  TSET bases reject.
* TDUP runtime path: `lj_tab_dup` copies same asize/hmask, removes `nomm`,
  replaces template nil-marker table values with nil, relocates `next`, and
  returns a fresh local table; TSET barriers and GC rooting apply identically
  to TNEW tables. Template hash serialization/dump behavior is as noted in 6.3.
* Fallback resets `L->top = L->base + nargs`, checks stack space, pushes the
  original closure and arguments, invokes `lua_call` with multret, and returns
  exact result count; entry and mid-run counters match
  `v3/docs/XI_SSA_M1.md` (entry: `fallbacks++`, no XI insns; mid-run:
  `fallbacks++`, `midfallbacks++`, `deopts++`, partial `xi_insns`, `executed`
  unchanged; successful return `executed++`). Harness commit `ab96dd4` encodes
  this and all vectors pass.
* No UB/ASan findings in `src/lj_xi*.c`/`lj_xi.h` in source inspection or
  sanitizer runs; only pre-existing core recover-mode UBSan diagnostics
  observed (`lj_emit_x86.h`, `lj_asm_x86.h`, `lj_asm.c`, `lj_parse.c`,
  `lj_func.c:153`, `lib_jit.c:850`).

### 6.6 ASan/UBSan record

Remote command actually run:

```sh
flock /workspace/luajit3/run.lock timeout 900 \
  python3 /home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py \
  run --name luajit3_verify_m1 -- bash -lc \
  'cd /workspace; V3_ASAN_BUILD_DIR=/workspace/asan_build \
   V3_ASAN_STRICT_UB=0 bash v3/scripts/asan.sh > xi_asan.log 2>&1'
```

* Build: `PASS ASan/UBSan build (70s; version=1798310321)`; script finished
  `asan_rc=0` and `ASAN/UBSAN CHECKS PASSED`.
* Selected 51 test files x 2 modes; all pass in recover mode, including new
  TDUP/GC/dump coverage; selfhost ASan/UBSan tests also pass.
* XI logs (`asan_build/test-xi_ssa*.log`): `AddressSanitizer`/`LeakSanitizer`
  hits = 0 for every XI test/mode. UBSan recover-mode diagnostic line counts:
  `xi_ssa_diff` 55 default / 8 `-joff`; `xi_ssa_m0` 41 / 5; `xi_ssa_m1` 43 / 5;
  `xi_ssa_m1_diff` 58 / 8. Source references are only pre-existing core files
  (`lj_emit_x86.h`, `lj_asm_x86.h`, `lj_asm.c`, `lj_parse.c`, `lj_func.c:153`,
  `lib_jit.c:850`), **none in `lj_xi*` or `lj_xi_lower.c`**.
* Recover-mode legacy core UBSan diagnostics are known/tolerated by
  `asan.sh` with `V3_ASAN_STRICT_UB=0`; no M1-specific sanitizer finding.

### 6.7 Transparent harness/proof amendments

* `90f5c95`: fixed vector packing, `__add` metamethod expected result, and
  split hook fallback checks into entry vs runtime.
* `f90f62f`: isolated adapted M0 diff TDUP negative probe by changing repeat/GC
  negative loops to still-rejected input-table stores.
* `ab96dd4`: tightened documented mid-run counters and table-key guard
  expectations after source/doc inspection; all non-TDUP vectors passed.
* `6ccb609`: after lead decision, removed TDUP rejection probes from both
  harnesses and added independent positive TDUP differential, template
  immutability/fresh-copy/alias/PHI/nested/input/loop, compile reuse, dump,
  and GC/weak/barrier coverage.
* `725f84d`: after observing that default `string.dump` hash-template bytes
  can differ after reload due to physical hash-slot ordering while semantic
  checks passed, switched hash-template byte-identity reload/recompile checks
  to deterministic mode `string.dump(fn,"d")`; retained default dump compile
  invariance and default-dump reload behavior checks. This exposes base v3
  dump ordering behavior rather than weakening any semantic or TDUP oracle.
* No implementation files were modified by the verifier. Proof/harness
  updates are committed only on `v3/core-xi-m1-verify`; candidate copy used
  `git archive` plus verifier overlay.

### 6.8 Remaining risks / gaps

* No functional defect remains under the lead-amended contract; H11–H18 all
  pass.
* Default `string.dump(fn)` for hash template tables is non-canonical in hash
  node order (existing base v3 behavior); deterministic `"d"` mode is
  canonical and reload/recompile byte-identical. Both default and deterministic
  dumps reload and execute correctly; documented in `v3/docs/XI_SSA_M1.md`.
* GC finalizers during internal local-table/TDUP allocation can run arbitrary
  user code at GC scheduling points; implementation docs acknowledge this and
  no external Lua reference exists to local tables before return, but finalizer
  side-effect ordering relative to a mid-run fallback is not explicitly
  differential-tested in this harness.
* Minor non-blocking selftest coverage gap: verifier validates bad TDUP
  constant index/tag (`xi_vtab`) and string constant indices, but
  `lj_xi_verify_selftest` has no dedicated known-good/negative TDUP template
  mutation, and does not cross-check `numparams`/`framesize`/`proto_sizebc`
  against owning proto; these paths are internal-only and not reachable through
  public Lua API.
