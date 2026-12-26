# XI-SSA M1 Independent Verification Plan and Proof (H11–H18)

**Status: VERIFIED — FAIL (single contract defect: TDUP/template tables are
accepted; all other executed checks pass).** The pre-run protocol and
hypotheses H11–H18 are preserved below; measured results, verdicts, exact logs,
source audit notes and transparent harness amendments are recorded in the
final execution section appended after the remote runs.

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


---

## 6. Final execution record (measured against implementation HEAD `3d6b80a`)

### 6.1 Provenance and exact build

| Item | Value |
| --- | --- |
| Implementation worktree | `/workspace/luajit3/wt_xi_m1`, branch `v3/core-xi-m1`, clean |
| Implementation commits validated | `4f74207` skeleton, `6a78100` tests, `5c306e6` GC steps/tests, `3d6b80a` docs + padding |
| Candidate HEAD | `3d6b80a098a59042a1a203063e9cb5bb45af3f2a` |
| Candidate `.relver` epoch | `1798310321` (from `git show -s --format=%ct HEAD`) |
| Verifier worktree / branch | `/workspace/luajit3/wt_xi_m1_verify` / `v3/core-xi-m1-verify` |
| Verifier harness commits | `1b44cb6`, `4081c8c`, `90f5c95`, `f90f62f`, `ab96dd4`; proof update committed after runs |
| Remote workspace | `luajit3_verify_m1` (`/workspace` in container), only workspace used |
| Candidate construction | `git -C /workspace/luajit3/wt_xi_m1 archive HEAD` into `/tmp/xi_m1_candidate`, then overlay verifier-owned `test/v3/xi_ssa_m1_diff.lua`, `test/v3/xi_ssa_diff.lua`, `v3/docs/XI_SSA_M1_PROOF.md`, `v3/docs/XI_SSA_PROOF.md` |
| Sync command | `flock /workspace/luajit3/run.lock timeout 180 .../owbuild.py sync /tmp/xi_m1_candidate --name luajit3_verify_m1 --clean --exclude .git --exclude '*.o' --exclude src/luajit --exclude '*.a'` |
| Build | `printf '%s\n' "$SRC_EPOCH" > .relver; make clean && make -j8` (remote) |
| Build result | `build_rc=0`; `LuaJIT 2.1.1798310321 -- Copyright (C) 2005-2026 Mike Pall`; `warn_count=0` |
| Binary SHA-256 | `97d80bf2c9d8729959719b8d735de314c53ddb1c157489acff92fccaeaae0fb7  src/luajit` |

### 6.2 Test results (both modes, serialized remote runs)

All tests run with `LUA_PATH= LUA_INIT=` and `./src/luajit` default JIT or
`-joff`.

| Test | Default JIT | `-joff` | Notes |
| --- | --- | --- | --- |
| `test/v3/xi_ssa_m1.lua` | PASS (`PASS xi_ssa_m1`) | PASS | Implementation-owned test |
| `test/v3/xi_ssa_m0.lua` | PASS (`PASS xi_ssa_m0`) | PASS | M0 numeric/fallback/stats preserved |
| `test/v3/xi_ssa_m1_diff.lua` | FAIL `checks=6366 failures=14` (repeated r1/r2 identical) | FAIL `checks=6366 failures=14` (repeated r1/r2 identical) | 14 checks are exactly TDUP rejection/counter cascade in `negative_case` for `template_array`, `template_hash_const`, `template_hash_dyn`; other 6352 checks pass |
| `test/v3/xi_ssa_diff.lua` | FAIL `checks=12707 failures=6` | FAIL `checks=12707 failures=6` | 6 checks are exactly `neg template_table` rejection/counter cascade; other 12701 checks pass |
| `test/v3/test_idiv_bitmm.lua` | PASS | PASS | |
| `test/v3/test_syntax_edges.lua` | PASS | PASS | |
| `test/v3/dump_compat.lua` | PASS | PASS | |
| `V3_QUICK=1 sh test/v3/run.sh` | rc=1 at `xi_ssa_diff` | n/a (script runs both modes per file) | Same single TDUP contract failure; script stops before later files |
| Filtered all other `test/v3/*.lua` (46 files, skipping benchmarks and the two failing xi diff harnesses) | 46/46 pass | 46/46 pass | No other regression failures |
| `bash v3/scripts/doc_check.sh` | PASS (`doc_check: failures=0`, `DOC CHECK PASSED`) | n/a | |

Exact failure list for `xi_ssa_m1_diff.lua` (identical in default/`-joff` and
both repeats):

```
FAIL neg template_array: reject returns nil (got <function>)
FAIL neg template_array: reject returns non-empty error string
FAIL neg template_array: stats.rejected expected 15 got 14
FAIL neg template_array: stats.compiled expected 0 got 1
FAIL neg template_hash_const: reject returns nil (got <function>)
FAIL neg template_hash_const: reject returns non-empty error string
FAIL neg template_hash_const: stats.rejected expected 15 got 14
FAIL neg template_hash_const: stats.compiled expected 1 got 2
FAIL neg template_hash_dyn: reject returns nil (got <function>)
FAIL neg template_hash_dyn: reject returns non-empty error string
FAIL neg template_hash_dyn: stats.rejected expected 15 got 14
FAIL neg template_hash_dyn: stats.compiled expected 2 got 3
FAIL negative corpus compiled: stats.compiled expected 0 got 3
FAIL negative corpus rejected count: stats.rejected expected 44 got 41
```

Exact failure list for adapted `xi_ssa_diff.lua`:

```
FAIL neg template_table: reject returns nil (got <function>)
FAIL neg template_table: reject returns non-empty error string
FAIL neg template_table: stats.rejected expected 8 got 7
FAIL neg template_table: stats.compiled expected 0 got 1
FAIL negative corpus compiled: stats.compiled expected 0 got 1
FAIL negative corpus rejected count: stats.rejected expected 22 got 21
```

### 6.3 Defect report (single root cause: H13)

**Defect: `BC_TDUP`/`XI_OP_TDUP` template tables are accepted and executed,
contrary to the M1 contract that TDUP/template tables reject cleanly with
`nil, non-empty err`.**

Exact minimal reproducer (run in candidate binary):

```lua
local xi = require("jit.xi")
local f1 = function() local t = {1, 2}; return t[1] + 1 end
local f2 = function() local t = {a = 1}; return t.a + 1 end
local f3 = function(x) local t = {a = x}; return t.a end
print(xi.compile(f1))  -- actual: function (wrapper), nil; expected: nil, string
print(xi.compile(f2))  -- actual: function (wrapper), nil; expected: nil, string
print(xi.compile(f3))  -- actual: function (wrapper), nil; expected: nil, string
```

Observed stats: `compiled` increments by 1 and `rejected` does not increment
for each of `f1`/`f2`/`f3`; wrappers execute and match original results
semantically, but compile acceptance violates the stated external-effect /
unsupported-feature rejection invariant. Implementation evidence:

* `src/lj_xi_lower.c`: `xi_op_supported()` lists `BC_TDUP`; `xi_lower_data()`
  emits `XI_OP_TDUP`; verifier accepts `XI_OP_TDUP` with `xi_vtab`; local-table
  provenance explicitly treats `XI_OP_TDUP` as local.
* `src/lj_xi.c`: `XI_OP_TDUP` runtime path calls `lj_tab_dup`; `test/v3/xi_ssa_m1.lua`
  compiles `mkconst`/`mkbyte`/template tests; `v3/docs/XI_SSA_M1.md` documents
  `BC_TDUP` as an accepted M1 bytecode.
* `test/v3/xi_ssa_m0.lua` was changed by implementation commit `4f74207` from
  `reject_table` with template `{1, 2}; a+t[1]` to `{1, 2}; a+#t` to avoid
  this rejection.

Action needed from main: either (a) implementation rejects `BC_TDUP`/template
tables (and restores a template-table negative test) so the original M1
contract holds, or (b) explicitly amend the M1 contract to accept TDUP as a
documented extension; in case (b) verifier must transparently remove the TDUP
negatives from both diff harnesses, add positive TDUP differential/GC/dump
coverage, and rerun. Verifier did not edit implementation or silently relax the
contract.

### 6.4 Hypothesis verdicts

| Hypothesis | Verdict | Evidence |
| --- | --- | --- |
| H11 API/stats/selftest | PASS | Harness 6366-check run verifies module/API, required six stats fields, reset zero, reuse deltas, extra `midfallbacks`/`deopts` semantics, selftest true start/end. Source audit confirms verifier selftest known-good M0/M1/M1-PHI templates and listed negative mutations; minor non-blocking note: selftest does not exercise the verifier's bad-TDUP-index mutation, and verifier does not cross-check `numparams`/`framesize`/`proto_sizebc` against owning proto (IR is internal, not Lua-reachable). |
| H12 M1 accepted semantics | PASS | All positive M1 differential/identity/string/local-table/PHI/raw-read vectors pass default/`-joff`, including general TValue types, returned mixed tables, string constants/escapes/equality, input table immutability, reload/dump identity; no result mismatches. |
| H13 external-effect/rejection invariant | **FAIL** | All required rejects pass except TDUP/template tables (`template_array`, `template_hash_const`, `template_hash_dyn`, adapted `template_table`); exact reproducer in 6.3. |
| H14 entry guards / metatable reads | PASS | Numeric-required entry fallback history preserved (`executed`/`xi_insns` unchanged), general TValue params accepted, metatable table reads exact `__index` side effects/fallback, non-table reads exact via fallback, input tables unchanged. |
| H15 runtime guards / deferred fallback | PASS | Arithmetic/mod/unm/ordered non-number and metamethod cases match exact pcall result/error and side-effect counts; scalar equality exact, non-scalar/`__eq` fallback exact; truthiness/NOT all-types exact; unsupported keys exact fallback/errors; local mutations before mid-run fallback safe and input unchanged; tightened counters (`fallbacks+1`, `executed` unchanged, dynamic `xi_insns` partial increase, optional mid-run counters +1) all pass. |
| H16 GC/rooting/weak/large | PASS | 2000-table loop, kept/dropped wrappers/string constants, weak-key clearing, weak-table input reads, large ndefs/60 local tables, 120 dynamic and 40 rejection stress calls all match original after GC; source audit confirms stack-slot rooting, recomputed `vals` after GC/allocation paths, write barriers on every TSET, proto-rooted constants; no sanitizer errors in xi code. |
| H17 hook honesty/stats/determinism | PASS | Zero original-source line events on accepted XI calls; fallback line sequences match direct original; hook/fallback/success stats exact; hot 3000 accepted/4000 mixed (800 fallback) results and counters exact; deterministic identical output default/`-joff` and repeats. |
| H18 build/regression/sanitizer integrity | **FAIL (blocked solely by H13)** | Build clean, version numeric, m0/m1/three focused regression tests and 46 filtered `test/v3` files pass both modes, doc_check passes; full `run.sh` and sanitizer aggregate fail only because the two strict TDUP diff expectations fail; no `lj_xi*` sanitizer findings. |

### 6.5 Source audit notes (correctness / UB / GC / rooting / barriers)

* IR contains no GC pointers: constants store scalar values or prototype KGc
  indices; `xi_kgc`/`xi_kstr`/`xi_vstr` validate/bounds-check against
  `pt->sizekgc`; TNEW/TDUP encoding matches `vm_x64.dasc` including the
  `0x7ff -> 0x801` array-size rule and `hbits = d >> 11`.
* TNEW/TDUP call `lj_gc_check_fixtop(L)` before allocation like VM, and
  recompute `vals = L->top - ndefs` after GC step/allocation; all SSA values
  remain in `TValue` slots rooted by `L->top`. A finalizer call on the same
  thread restores the stack top to the pre-call marker (verified against
  `gc_call_finalizer`/`lj_vm_pcall` layout), so slot recovery remains correct.
* Raw TGET/TSET paths guard table type and `metatable == NULL`, key guards
  reject nil/NaN/table/function keys via exact fallback, and TGETS/TGETB use
  raw lookup helpers. TSET paths recompute `vals` after `lj_tab_set` (which can
  allocate/rehash/GC), copy the value from rooted slots, and call
  `lj_gc_barriert(L, t, dst)` on every store. Local-table provenance is a
  greatest fixed point over MOV/PHI; all non-local TSET bases reject.
* `XI_OP_TDUP` acceptance is the contract defect above; its runtime handling
  (`lj_tab_dup`, template rooted by proto) did not produce semantic or GC
  failures in tested vectors.
* Fallback resets `L->top = L->base + nargs`, checks stack space, pushes the
  original closure and original arguments, invokes `lua_call` with multret,
  and returns exact result count; entry and mid-run counters match
  `v3/docs/XI_SSA_M1.md` (entry: `fallbacks++`, no XI insns; mid-run:
  `fallbacks++`, `midfallbacks++`, `deopts++`, partial `xi_insns`, `executed`
  unchanged; successful return `executed++`). This supersedes the
  pre-observation loose delta in section 4; harness commit `ab96dd4`
  tightened to the documented/source policy and all non-TDUP vectors pass.
* No UB/ASan findings in `src/lj_xi*.c`/`lj_xi.h` in source inspection or
  sanitizer runs; only pre-existing core recover-mode UBSan diagnostics
  observed (`lj_emit_x86.h`, `lj_asm_x86.h`, `lj_parse.c`, `lj_func.c:153`,
  `lib_jit.c:850`).

### 6.6 ASan/UBSan record

Remote command (workspace preserved under `/workspace/asan_build`):

```sh
V3_ASAN_BUILD_DIR=/workspace/asan_build V3_ASAN_KEEP_BUILD=1 \
  V3_ASAN_SKIP_SELFHOST=1 V3_JOBS=8 ASAN_OPTIONS=detect_leaks=0 \
  V3_ASAN_STRICT_UB=0 V3_TEST_TIMEOUT=180 bash v3/scripts/asan.sh
```

* Build: `PASS ASan/UBSan build (76s; version=1798310321)`.
* Selected 51 test files x 2 modes; all non-XI tests pass; `xi_ssa_m0.lua` and
  `xi_ssa_m1.lua` PASS both modes (`ub=41/5` and `42/5` recoverable legacy core
  diagnostics, no ASan errors).
* `xi_ssa_m1_diff.lua` and adapted `xi_ssa_diff.lua` fail only the same TDUP
  contract checks (`checks=6366 failures=14` and `checks=12707 failures=6`);
  `AddressSanitizer|LeakSanitizer` hits = 0 in all xi logs; UBSan source
  references are only pre-existing core files, none in `lj_xi*` or
  `lj_xi_lower.c`.
* Script aggregate `ASAN/UBSAN CHECKS FAILED` is caused solely by the TDUP
  harness failures in recover mode; no new sanitizer finding for M1 code.

### 6.7 Transparent post-observation harness amendments

* `90f5c95`: fixed vector packing (`A(vc[2])` not two positional args),
  corrected `__add` metamethod expected result `55`, and split hook fallback
  checks into entry vs runtime (`executed`/partial `xi_insns`).
* `f90f62f`: isolated the adapted M0 diff TDUP negative probe by changing
  repeat/GC negative loops from template-table constructions to still-rejected
  input-table stores, so only one explicit template-table probe reports the
  contract mismatch instead of 65 cascaded counter failures.
* `ab96dd4`: after reading final implementation docs/source, tightened
  mid-run counters (`executed` unchanged, dynamic `xi_insns` strictly increases,
  static unchanged, optional `midfallbacks`/`deopts` exact increments) and
  table-key guard expectations (valid scalar keys accepted on XI path,
  nil/NaN/table/function keys exact fallback); all tightened non-TDUP checks
  pass in both modes.
* No implementation files were modified. Proof/harness updates are committed
  only on `v3/core-xi-m1-verify`; candidate copy used `git archive` plus
  verifier overlay.

### 6.8 Remaining risks / gaps

* TDUP contract decision above is the blocking issue.
* GC finalizers during internal local-table allocation can run arbitrary user
  code at GC scheduling points; the implementation docs acknowledge this and
  no external Lua reference exists to local tables before return, but finalizer
  side-effect ordering relative to a mid-run fallback is not explicitly
  differential-tested in this harness (weak-table GC behavior is tested).
* Verifier hardening gaps noted in H11 (proto metadata cross-check and TDUP
  negative selftest) are not reachable through public API because IR attachment
  is internal only.
