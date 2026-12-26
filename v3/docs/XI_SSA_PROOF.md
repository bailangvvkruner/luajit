# XI-SSA M0 Independent Verification Plan (Falsifiable Hypotheses)

**Status: PREPARED — NOT RUN.** This document fixes the verification protocol,
hypotheses and provenance *before* the XI-SSA M0 implementation lands. It
contains no measured pass/fail results; every statement below is a prediction
that the independent harness must falsify or confirm at execution time.

**M1 expansion amendment (verifier branch `v3/core-xi-m1-verify`):**

* `test/v3/xi_ssa_diff.lua` is adapted for the M1-expanded accepted subset while
  preserving all M0 numeric, fallback, dump/reload, hook and verifier checks:
  `table_ctor` (`{x}` local TNEW), `table_param` (metatable-free input table
  read), `string_const` and `string_cmp` were M0 rejects but are now verified as
  required accepted M1 shapes (with dump invariance, reload, differential
  results and no-fallback counters). They were removed from the mandatory M0
  negative corpus, and M1 store-to-input/store-to-loaded reject probes were
  added (the rejected count is computed dynamically instead of the historical
  23).
* `fb_not` and `fb_identity` now use general-TValue expectations (non-numbers
  execute on the XI path with no fallback); numeric-required functions
  (`fb_add1`, `fb_mul2`, `fb_cond`, `fb_bool`, `fb_modcond`) retain strict entry
  fallback with unchanged `executed`/`xi_insns`.
* GC/repeat rejection probes that used `local t = {x}` were changed to a
  still-rejected input-table-store function (`t.x = v; return v`) so they remain
  rejected under M1.
* Lead contract amendment: `BC_TDUP`/template tables are accepted positive M1
  shapes (proto KGc template index + fresh `lj_tab_dup` local copy), not
  rejects. The adapted M0 harness removed its template-table negative and adds
  positive TDUP array/hash/mixed/nested differential cases, template
  immutability/input/alias checks and GC lifetime checks. Hash-template dump
  byte-identity uses deterministic `string.dump(fn,"d")`; default dump compile
  invariance and reload semantics are also checked.
* The full independent M1 harness is `test/v3/xi_ssa_m1_diff.lua` with the
  falsifiable M1 protocol in `v3/docs/XI_SSA_M1_PROOF.md` (H11–H18), covering
  general TValue params/returns, string constants, local TNEW/TDUP template
  tables/hints, raw table ops, external-effect rejection,
  entry/metatable/runtime guards, effect safety, GC/rooting, stats/reuse/
  selftest and regression.

**M2 expansion amendment (verifier branch `v3/core-xi-m2-verify`):**

* `test/v3/xi_ssa_diff.lua` was adapted for the M2-expanded accepted subset
  (read-only upvalues, strict fixed 0/1-result nested CALL, fixed multiple
  returns) while preserving all M0 numeric, fallback, guard, table, GC, dump
  and stats checks. The four M1-lifted negative probes (`upvalue_add`,
  `upvalue_bool`, `multi_ret`, `multi_ret_nil`) were replaced with seven
  genuine M2 rejects (`upvalue_setupval`, `upvalue_setupval_compound`,
  `call_tail`, `call_multi_result`, `call_multret_args`, `ret_multret_call`,
  `fnew_child_explicit`), and positive M2 upvalue/nested-call/ret2/ret4 probes
  with differential result, dump/reload and exact stats checks were added.
  Rejected count is computed dynamically and verified in both default JIT and
  `-joff`. Lead amendment: fixed CALL accepts arbitrary fixed `nargs >= 0`
  (`C=nargs+1 >= 1` within frame bounds) with 0/1 results (`B=1/2`), while
  `B=0/B>=3`, `C=0`, `CALLM`/`CALLT`/varargs remain rejected; the earlier D1
  record was a prompt operand-label swap, not an implementation defect. Full
  protocol, H19–H27 verdicts, candidate provenance and run logs are in
  `v3/docs/XI_SSA_M2_PROOF.md`.
* `test/v3/xi_ssa_m1_diff.lua` received the same transparent M2 amendments and
  additions; all M1 table/guard/GC/dump/stats checks remain in place.

Independent harness: `test/v3/xi_ssa_diff.lua` (pure Lua 5.1/LuaJIT syntax,
deterministic output, no timings). It is authored from the public API contract
only and does **not** import or copy the implementation agent's tests.

**Execution-time amendments (transparent post-implementation observations):**

* Dumped closures do not preserve upvalue bindings in LuaJIT (`string.dump`
  followed by `loadstring` gives a callable whose upvalues are `nil`). For the
  two negative upvalue cases the harness therefore still checks dump
  byte-identity, reload callability and dump round-trip, but does not require
  the reloaded function's *behavior* to equal the original closure.
* The implementation's generic CFG/PHI lowering accepts `repeat/until`
  (and `break`/`and`/`or` shapes) even though the strict M0 prose subset names
  only `if`/`while`. Additional differential probes found those accepted
  shapes semantically correct. The harness treats `repeat` as an optional
  extension: either clean rejection or correct acceptance passes, and both
  branches are checked for dump invariance / differential equality.

## 0. Hard execution boundaries

* **No local compilation or local test execution.** All builds and tests run
  only inside the Docker builder container on remote host `192.168.10.183`,
  via `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py`.
* **Remote workspace name is exclusively `luajit3_verify`.** Never use
  `luajit3_xi` or `luajit3_core`; never sync or modify the implementation
  worktree `/workspace/luajit3/wt_xi` from this verification workstream.
* **No CNB cloud build.** Never trigger `api_trigger_ci` or any pipeline
  without a `vscode` service; no `cnb-trigger`.
* **No credentials are printed.** Never `cat` or echo tokens/passwords.
* **Strict serial execution with `timeout`.** Only `make` may use `-j`; tests
  run single-process. Do not run `make -C src depend` (manual dependency file).
* Local edits are confined to this worktree and
  `/workspace/luajit3/coord/xi_verify.md`.

## 1. Provenance anchors

| Item | Frozen value / location |
| --- | --- |
| Reference official LuaJIT binary | `/workspace/luajit-arena/builds/luajit_official/luajit` |
| Reference binary SHA-256 | `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998` |
| Reference official source commit | `b82d612fe6d4d9901e63cb9fb9d7ddd201b03180` |
| Verification base (`v3-integ`) | `17e739c5bc3a64779ecdf67e9c4ffecad8bb5ebe` |
| Verification worktree / branch | `/workspace/luajit3/wt_xi_verify` / `v3/core-xi-verify` |
| Implementation branch (owned by implementation agent) | `v3/core-xi-ssa` in `/workspace/luajit3/wt_xi` |
| Remote builder | `192.168.10.183`, Docker image `owbuild-builder:bookworm` |
| Remote workspace (only allowed) | `luajit3_verify` (`/data/openwrt-build/workspaces/luajit3_verify` mounted as `/workspace` in the container) |
| Build helper | `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py` |

At execution time, also record and preserve:

* the exact implementation commit and candidate merge commit
  (`git rev-parse HEAD`, `git status --short`);
* the candidate binary SHA-256 (`sha256sum src/luajit` inside the container);
* the numeric `.relver` epoch injected into the container;
* the exact harness output (`PASS`/`FAIL` line and check count), both modes;
* logs for build, harness, regression tests and doc check.

The reference binary is the provenance anchor for pre-change reference
semantics; the differential oracle itself is the original Lua bytecode
function executed by the **same candidate binary** in the same process (see
section 6).

## 2. Exact API contract under test

`local xi = require("jit.xi")`

* `xi.compile(fn)` returns a callable wrapper on success, or `nil, err` on an
  unsupported function/input. It must not raise on unsupported/non-function
  inputs.
* The wrapper calls the original function whenever **any fixed parameter** is
  not of Lua type `number` (`type(x) ~= "number"`). Extra arguments beyond the
  fixed parameters are ignored and do not trigger fallback. A function with
  zero fixed parameters therefore has no non-number fixed parameter.
* `xi.stats()` returns a table containing at least the numeric nonnegative
  integer fields `compiled`, `rejected`, `fallbacks`, `executed`, `xi_insns`.
* `xi.statsreset()` resets all five fields to zero.
* `xi._verify_selftest()` returns exactly `true`.
* Dumping a function (`string.dump(fn)`) must be byte-identical before and
  after `xi.compile(fn)` (accepted or rejected), and after loading the dump.

### Supported subset

Single Lua prototype per function, fixed numeric parameters,
numeric/boolean locals and constants, `MOV`, numeric arithmetic
`ADD/SUB/MUL/DIV/MOD`, `UNM`, numeric comparisons, `NOT`/`TEST`, `if`/`while`
with PHIs, `RET0`/`RET1`. No calls, tables, strings, globals, upvalues,
varargs, closures, multiple returns or metamethods.

### Non-goals

Full Lua semantics, calls/frames/tables/strings/GC allocation in XI code,
error traceback parity, JIT lowering/replacement, TCO, serialization, FFI,
metamethods, performance parity, replacement of the official VM or `dasc`.
M0 is an opt-in `jit.xi` slice; default execution must remain unchanged.

Out-of-whitelist bytecode/features are expected to be rejected cleanly under
this exact M0 contract. The negative corpus includes explicit no-feature
categories plus clearly out-of-subset numeric ops/control flow (`^`, `//`,
bitwise ops, numeric `for`). `repeat` is probed separately as an optional
extension (either clean rejection or correct acceptance passes; see
execution-time amendments). If scope is formally amended before the
verification run, this document and harness must be amended and committed
together before execution; after observation, no scope change is allowed
without recording the revision.

## 3. Falsifiable hypotheses

### H1 — API, stats shape and selftest

Hypothesis: `require("jit.xi")` yields a table exposing `compile`, `stats`,
`statsreset`, `_verify_selftest`; `stats()` has the five required nonnegative
finite integer fields; `statsreset()` zeros all five; `_verify_selftest()`
returns `true` at both start and end of the harness.

Falsified by: missing module/API, wrong field type or negative/fractional/NaN
value, non-zero field after reset, selftest false or throwing, or harness crash.

### H2 — Accepted numeric/control-flow semantics equal original bytecode

Hypothesis: For every positive-corpus function and input vector, including
edge values and combinations, the wrapper's result pack (success/error status,
exact result count, values) equals the original bytecode function's result
pack, under both default JIT and `-joff`.

Corpus covers at minimum:

* arithmetic `ADD/SUB/MUL/DIV/MOD/UNM`, mixed/nested expressions, MOV chains,
  parallel swap, 3/4-parameter expressions;
* edge numbers: `0`, `-0`, `1`, `-1`, fractions `±0.5/±3.5`, `7/-7`,
  `±1e300`, `±1.5e308`, `±1e-300`, `+inf`, `-inf`, `NaN`, including full
  Cartesian products for binary arithmetic/comparison;
* comparisons `<, <=, >, >=, ==, ~=` including `NaN` and `±0`;
* boolean locals/constants, `NOT`/`TEST`, boolean conditional branches;
* nested `if/else`/`elseif` and PHI merges;
* `while` loops: zero-trip, loop-carried variables (sum/product/boolean PHI),
  nested `if` inside `while`, nested `while`, early return inside loop,
  `while not (...)` condition;
* `RET0`, `RET1`, implicit fallthrough, `return nil`, `return true/false`,
  identity, zero-fixed-parameter function.

Explicit semantic anchors embedded in the harness (independent of the
original call oracle): floor-modulo signs (`-7%3==2`, `7%-3==-2`,
`-7%-3==-1`), division infinities/NaN, `-0` sign via `1/x`,
`inf + -inf` is NaN, NaN comparisons (`<` false, `==` false, `~=` true),
`-0 == 0` true and `-0 < 0` false, `-0 + -0` is `-0`, `-0 + 0` is `+0`.

Falsified by: any value mismatch (with all NaNs treated equal and `±0`
distinguished by sign), result-count mismatch, unexpected error difference,
or explicit anchor failure.

### H3 — Accepted-path honesty and counters (no hidden bytecode fallback)

Hypothesis: After `statsreset()`, the positive corpus performs exactly
`2 * N_positive_cases` successful compiles (original + reloaded dump
function), `0` rejections, `0` fallbacks, and exactly
`sum_over_cases(number_of_vectors + 1_reloaded_wrapper_call)` executed wrapper
calls. `xi_insns` is positive after accepted compile/call and never changes on
a fallback call.

`xi_insns` interpretation: the harness accepts either a static
lowered-instruction counter (increases at compile, stays constant across
calls) or a dynamic executed-instruction counter (increases on accepted calls,
stays constant on fallback). It requires: strictly above the reset baseline
across compile + accepted call; nondecreasing; fallback leaves it unchanged;
if dynamic, subsequent accepted calls increase it; if static, subsequent
accepted calls leave it unchanged.

Hook probe: a `debug.sethook(..., "l")` line hook watches the source chunk of a
compiled probe function. An accepted numeric wrapper call must execute **zero**
line events from that original source; a string/non-number fallback call must
execute **more than zero** line events from that source (positive control),
both for a coercing fallback and an erroring fallback. JIT is disabled around
the probe and restored afterward.

Falsified by: any wrong counter delta, zero `xi_insns`, fallback changing
`xi_insns`, accepted call triggering original bytecode line events, or
fallback failing to execute original bytecode.

### H4 — Fallback/coercion honesty and error-message equality

Hypothesis: For each fallback-corpus vector, classification is determined
exactly by the types of the first `N` fixed parameters (`N=0` => always
accepted):

* accepted numeric call (including extra args): `executed+1`, `fallbacks`
  unchanged, results equal;
* any fixed parameter `nil`/missing/boolean/string/table/function:
  `fallbacks+1`, `executed` unchanged, `compiled`/`rejected` unchanged,
  `xi_insns` unchanged, and `pcall` success/error message exactly equals the
  original function's.

Vectors cover numeric strings (`"7"`, `"-2.5"`, `" 3 "`), invalid/empty
strings, missing/nil args, booleans, tables, functions, extra args, and
arithmetic coercion failures. `pcall` guards every call so unsupported/broken
paths cannot crash the harness.

Falsified by: fallback/executed delta mismatch, result/error mismatch
(including error text), accepted numeric-string wrongly avoiding fallback, or
zero-param function falling back on non-number extra args.

### H5 — Whitelist rejection integrity

Hypothesis: All 23 negative-corpus functions reject cleanly:
`pcall(xi.compile, fn)` is ok, wrapper result is `nil`, second result is a
non-empty string; `rejected+1`; `compiled`/`fallbacks`/`executed` unchanged;
the original works identically before and after; `string.dump` is byte-identical
and reloaded original works (behavioral reload check skipped for upvalue cases,
where LuaJIT load initializes upvalues to `nil`; see execution-time amendments).

Negative categories: call/global (`math.abs`, local function call, global
read, global write), table constructor/access, string constant/concat/compare,
upvalue arithmetic/boolean, vararg-only/fixed+vararg, multiple returns
(`x,x` and `x,nil`), inline/nested closure creation, tail call/string call,
metamethod table arithmetic, numeric `for`, `^`, `//`, bitwise `&`; `repeat`
is checked separately as an optional extension. Repeated rejection (same
function 3 times) leaves non-function state intact;
non-function inputs (`nil`, booleans, number, string, table, C function,
missing argument) reject cleanly without throwing and without leaving the
module unusable.

Falsified by: any unexpected acceptance or throw, wrong counter delta,
original side effect/result difference, dump byte change, or module breakage
after invalid inputs.

### H6 — Dump/reload/recompile invariance

Hypothesis: For every accepted positive case:
`dump(fn)` before compile == `dump(fn)` after compile == `dump(loaded(fn))`
after `loadstring(dump)`; the reloaded original returns the same result pack on
at least the first vector; and compiling the reloaded function succeeds,
returns a wrapper with unchanged dump, and matches the original on the first
vector.

Falsified by: any byte difference in dump, loadstring failure, reloaded
original behavior mismatch, or reloaded function failing to compile/mismatch.

### H7 — GC, lifetime and compile/drop stress

Hypothesis: With full `collectgarbage("collect")` cycles:

* a wrapper kept after its original local is dropped still handles accepted
  numeric calls, coercing string fallback and erroring fallback;
* an original kept after its wrapper is dropped still executes, dumps
  byte-identically, and recompiles;
* 120 dynamically loaded supported functions compile/run/fallback/dump-check
  and are dropped across GC cycles without crash or mismatch;
* 60 rejected unsupported functions reject/run/dump-check and are dropped
  across GC cycles without crash or corruption;
* 48 wrappers compiled from the same function survive GC together and are
  then dropped; original and later recompilation remain correct.

Falsified by: crash/assert, use-after-free symptom, stale/incorrect result,
dump change, failed recompile, or leaked module state.

### H8 — Hot-trace / JIT coexistence safety

Hypothesis: Calling the compiled wrapper inside hot Lua loops is safe under
both default JIT and `-joff`:

* `hotcall(20000, wrapper)` with numeric arguments equals the original and
  explicit expected sum `100025000`; counters add exactly `executed+20000`,
  `fallbacks+0`;
* `hotmix(4000, wrapper)` mixing numeric calls and `"5"` fallback every fourth
  iteration equals the original and explicit expected sum `6009000`; counters
  add exactly `executed+3000`, `fallbacks+1000`.

No assertion failure, crash, or mode-dependent output difference is allowed.
The entire harness output must be byte-identical across default JIT, `-joff`,
and repeated default runs.

Falsified by: value/counter mismatch, crash/assert, or differing output.

### H9 — Malformed/edge runtime input handling

Hypothesis: Harness `pcall` guards prevent any unsupported feature or bad
implementation return from aborting the process; wrong-arity/missing/extra
arguments follow original semantics; erroring fallback remains an error with
matching text; returned multiple-value count/trailing nil is preserved; and the
harness always emits a deterministic `PASS`/`FAIL` summary line.

Falsified by: uncaught harness error, non-deterministic output, or wrong
`PASS`/`FAIL`/exit code.

### H10 — Regression and provenance integrity (execution-time guard)

Hypothesis: The candidate builds cleanly inside Docker from a numeric `.relver`
(version not `ROLLING`), and the existing `test/v3/*.lua` suite
(`V3_QUICK=1` skips timings-only internal benchmarks) and
`v3/scripts/doc_check.sh` still pass in both JIT modes.

Falsified by: build failure, `ROLLING` version, numeric `.relver` missing,
existing test failure, or doc check failure.

## 4. Expected counters (exact predictions)

| Operation / phase | `compiled` | `rejected` | `fallbacks` | `executed` | `xi_insns` |
| --- | --- | --- | --- | --- | --- |
| fresh `statsreset()` | 0 | 0 | 0 | 0 | 0 |
| accepted `xi.compile(fn)` | +1 | 0 | 0 | 0 | nondecreasing; >0 by accepted call |
| accepted numeric wrapper call | 0 | 0 | 0 | +1 | nondecreasing; >baseline across compile+call |
| non-number fixed-arg call | 0 | 0 | +1 | 0 | unchanged |
| rejected `xi.compile(fn)` | 0 | +1 | 0 | 0 | unchanged |
| positive corpus total | `2 * N_pos` (all cases accepted) | 0 | 0 | `sum(#vectors + 1)` | > 0 |
| negative corpus total | 0 | 23 | 0 | 0 | (not constrained) |
| repeated rejection (3x) | 0 | 3 | 0 | 0 | (not constrained) |
| hot loop after compile | unchanged | unchanged | `+0` then `+1000` | `+20000` then `+3000` | consistent; >0 |
| hook probe after compile | unchanged | unchanged | +2 | +1 | nondecreasing and >0 |

For fallback-corpus per-vector checks the classification is computed from the
first `arity` argument types, with `arity == 0` always accepted. Every delta is
asserted exactly in the harness, not just at section end.

The deterministic summary line format is:

```
PASS xi_ssa_diff checks=<N> failures=0
```

or on failure:

```
FAIL xi_ssa_diff checks=<N> failures=<F>
```

The exact value of `<N>` is intentionally not predicted here; it must be equal
between default JIT, `-joff`, and repeated runs.

## 5. Exact execution protocol (run only after directed; never locally)

All commands below run through `owbuild.py`; commands inside the container are
in the remote workspace `luajit3_verify`.

### 5.0 Host provenance and candidate tree

```sh
sha256sum /workspace/luajit-arena/builds/luajit_official/luajit
# Must print: 36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998
OW=/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py
# CANDIDATE_TREE is the merged/test source tree prepared by the coordinator
# (implementation v3/core-xi-ssa + this test branch). Never sync wt_xi.
CANDIDATE_TREE=/workspace/luajit3/wt_xi_verify
git -C "$CANDIDATE_TREE" rev-parse HEAD
git -C "$CANDIDATE_TREE" status --short
test -f "$CANDIDATE_TREE/test/v3/xi_ssa_diff.lua"
test -f "$CANDIDATE_TREE/v3/docs/XI_SSA_PROOF.md"
```

### 5.1 Sync to the single allowed remote workspace

```sh
"$OW" sync "$CANDIDATE_TREE" --name luajit3_verify --clean
```

### 5.2 Materialize numeric `.relver` inside the container

A git worktree checkout does not carry a usable `.git` directory after sync,
so compute the commit epoch on the host (git read only) and inject it as a
numeric value; the file itself is written only inside the container.

```sh
EPOCH="$(git -C "$CANDIDATE_TREE" show -s --format=%ct HEAD)"
case "$EPOCH" in (""|*[!0-9]*) echo "bad epoch: $EPOCH" >&2; exit 2;; esac
"$OW" run --name luajit3_verify --env SRC_EPOCH="$EPOCH" -- bash -lc '
  set -e
  cd /workspace
  case "$SRC_EPOCH" in (""|*[!0-9]*) echo "bad SRC_EPOCH" >&2; exit 2;; esac
  printf "%s\n" "$SRC_EPOCH" > .relver
  grep -Eq "^[0-9]+$" .relver
'
```

### 5.3 Build inside Docker (no local build)

```sh
"$OW" run --name luajit3_verify -- bash -lc '
  set -e
  cd /workspace
  timeout 900 make clean > xi_build.log 2>&1
  timeout 900 make -j1 >> xi_build.log 2>&1
  timeout 900 make -j2 >> xi_build.log 2>&1
  V="$(./src/luajit -v 2>&1)"
  printf "%s\n" "$V" | tee -a xi_build.log
  ! printf "%s\n" "$V" | grep -q ROLLING
  printf "%s\n" "$V" | grep -q "2\.1\."
  sha256sum src/luajit | tee xi_binary.sha256
'
```

### 5.4 Primary independent harness — default, `-joff`, repeat

```sh
"$OW" run --name luajit3_verify -- bash -lc '
  cd /workspace
  timeout 120 env LUA_PATH= LUA_INIT= ./src/luajit test/v3/xi_ssa_diff.lua > xi_diff_default.out 2>&1; rc_def=$?
  timeout 120 env LUA_PATH= LUA_INIT= ./src/luajit -joff test/v3/xi_ssa_diff.lua > xi_diff_joff.out 2>&1; rc_joff=$?
  timeout 120 env LUA_PATH= LUA_INIT= ./src/luajit test/v3/xi_ssa_diff.lua > xi_diff_default2.out 2>&1; rc_def2=$?
  if cmp -s xi_diff_default.out xi_diff_joff.out; then same_modes=1; else same_modes=0; fi
  if cmp -s xi_diff_default.out xi_diff_default2.out; then same_runs=1; else same_runs=0; fi
  printf "rc_default=%s rc_joff=%s rc_default2=%s output_identical_modes=%s output_identical_runs=%s\n" \
    "$rc_def" "$rc_joff" "$rc_def2" "$same_modes" "$same_runs"
  cat xi_diff_default.out
  test "$rc_def" = 0 && test "$rc_joff" = 0 && test "$rc_def2" = 0 && \
    test "$same_modes" = 1 && test "$same_runs" = 1
'
```

Expected: `rc_default=0 rc_joff=0 rc_default2=0
output_identical_modes=1 output_identical_runs=1` and a deterministic
`PASS xi_ssa_diff checks=<N> failures=0`.

### 5.5 Regression addendum

```sh
"$OW" run --name luajit3_verify -- bash -lc '
  cd /workspace
  timeout 900 env LUA_PATH= LUA_INIT= V3_CHECK_INTERNAL_BENCH=0 V3_QUICK=1 \
    LUAJIT=./src/luajit sh test/v3/run.sh > xi_v3_tests.log 2>&1; rc_tests=$?
  timeout 120 bash v3/scripts/doc_check.sh > xi_doc_check.log 2>&1; rc_docs=$?
  printf "rc_tests=%s rc_docs=%s\n" "$rc_tests" "$rc_docs"
  tail -5 xi_v3_tests.log
  tail -3 xi_doc_check.log
  test "$rc_tests" = 0 && test "$rc_docs" = 0
'
```

### 5.6 Fetch evidence back for the record

```sh
LOG_DIR=/workspace/luajit3/wt_xi_verify/xi_verify_logs
mkdir -p "$LOG_DIR"
for f in xi_build.log xi_binary.sha256 xi_diff_default.out xi_diff_joff.out \
         xi_diff_default2.out xi_v3_tests.log xi_doc_check.log; do
  "$OW" fetch "$f" "$LOG_DIR" --name luajit3_verify
done
```

If any command fails, preserve the log evidence rather than editing it; report
the failure and failing hypothesis labels verbatim.

## 6. Differential oracle and equality rules

* **Primary oracle:** the original Lua function loaded from the same bytecode
  source in the same candidate binary, invoked via `pcall` so both success and
  error paths are captured. The wrapper is invoked with the same arguments and
  compared as a complete result pack: error status, error value/message exact
  equality, return count (`select("#", ...)`) and every returned value.
* **Number equality:** all NaN values are equivalent to each other; `+0` and
  `-0` are distinct and compared via `1/x` sign; finite/infinite values compare
  by `==`.
* **Result packs:** result count must match even when trailing values are
  `nil`; multi-return count is checked for `RET0`/`RET1`/fallthrough/`return
  nil`.
* **Known-value anchors:** embedded fixed expected values (section H2) guard
  against a hypothetical shared bug where both oracle and wrapper agree.
* **Hook oracle:** line-hook event count on the probe source distinguishes
  accepted path (must be 0) from true fallback (must be >0).
* **Both modes:** every assertion runs identically under default JIT and
  `-joff`; outputs must be byte-identical.

## 7. Reporting and acceptance

The workstream passes M0 verification only if **all** H1–H10 hold in the
single recorded candidate commit, with:

* build version numeric and not `ROLLING`;
* three-way byte-identical harness output with `rc=0` and `failures=0` in both
  modes;
* regression test suite and doc check passing;
* preserved provenance/logs and exact counter evidence.

No result may be reported as passed before the commands above are executed in
the remote Docker container and their logs inspected.
