# XI-SSA M2 Independent Verification Plan and Proof (H19–H26)

**Status: CONDITIONAL FAIL — one reproducible contract defect (D1); H19, H20,
H21, H23, H24, H25, H26 PASS; H22 positive multiple-return semantics PASS but
the required rejection corpus FAILS because bytecode `CALL` with `C >= 3`
(two or more fixed arguments) is accepted instead of cleanly rejected.**

The protocol below is falsifiable and was fixed before the final candidate
run. Expected semantics are always derived from the **original unmodified Lua
bytecode function** executed in the same candidate interpreter (default JIT
and `-joff`), compared as a complete result pack (pcall status, exact error,
return count including trailing nils, values and table/function/thread
identity). Implementation docs and implementation tests are not semantic
oracles.

Independent verifier worktree: `/workspace/luajit3/wt_xi_m2_verify`, branch
`v3/core-xi-m2-verify`, base `52272a4e9ba531e10124754956e3ed7a47facb83`.
Implementation worktree (read-only for the verifier):
`/workspace/luajit3/wt_xi_m2`, branch `v3/core-xi-m2`.

## 0. Provenance, boundaries and candidate

| Item | Value |
| --- | --- |
| Implementation code commit | `08edfd8f2fd14fe02af83d92cc6d2e06ee5b3bd3` |
| Implementation test commit | `13e36a9ae820f5f80e8e6092f318d9d57664bde4` |
| Candidate HEAD (docs) | `4a0ddb65818d5e279ae78cf2b9f19b1f1417a714` |
| Candidate commit epoch / `.relver` | `1798315649` |
| Candidate binary version | `LuaJIT 2.1.1798315649 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/` |
| Candidate binary SHA-256 | `af23f3f0d82f216c625692e48c3a44b17af348d3dddd71dbb166b351f21bcd3b  src/luajit` |
| Remote builder | `192.168.10.183`, image `owbuild-builder:bookworm` |
| Allowed remote workspace | only `luajit3_verify_m2` |
| Build helper | `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py` |
| Candidate snapshot | `git -C wt_xi_m2 archive HEAD` extracted to `/tmp/xi_m2_candidate`, then verifier-owned files overlaid |
| Independent M2 harness | `test/v3/xi_ssa_m2_diff.lua` |
| Adapted M0/M1 harnesses | `test/v3/xi_ssa_diff.lua`, `test/v3/xi_ssa_m1_diff.lua` |

Hard boundaries followed: no local build or test; every remote command was
serialized with `flock /workspace/luajit3/run.lock timeout N ...` through
`owbuild.py`; no other remote workspace or cloud build was used; no
credentials were printed; `wt_xi_m2` and implementation files/tests were never
modified; no `make -C src depend`; verifier edits are restricted to the
allowed verifier-owned test/proof/report files.

Clean remote build: `make clean && make -j8` after sync of the candidate
snapshot with numeric `.relver`; `BUILD_RC=0`, `warn_count=0`, version and hash
as above.

## 1. M2 contract checked

1. **Read-only upvalues**: `BC_UGET` reads the live upvalue cell of the
   original closure (closed or open), any TValue type/value identity,
   including table/string/function/thread/nil/NaN/±0; upvalue table reads obey
   raw-read guards and fall back exactly when metatable/non-table/unsupported
   key guards fail; `SETUPVAL` (`BC_USET*`), `FNEW`/child protos, and writes
   through upvalue tables are cleanly rejected; dump/reload/compile invariance
   and nil-bound reloaded upvalues are exact.
2. **Strict nested XI-to-XI calls**: bytecode `BC_CALL` with fixed result
   count zero or one (`B == 1` or `B == 2`) and fixed argument count zero or
   one (`C == 1` or `C == 2`) is the accepted subset; `B == 0`, `B >= 3`,
   `C >= 3`, `CALLM`, `CALLT`/tail calls, varargs, and multi-result forms are
   rejected. A target is strictly executed only when it is an XI wrapper;
   ordinary Lua, C/fast functions, callable tables, nil/non-callable values
   and dynamically mutated targets abort the caller and fall back to the
   original caller exactly once. Strict nested failures (entry guard, runtime
   guard, non-wrapper target, depth cap) abort and propagate to the caller;
   no original callee side effect may be duplicated or missed; caller local
   table mutations are discarded and input tables remain unchanged. Caller
   stores of a callee-returned local table/string/input table as a **value**
   are accepted, while a `TSET` through a CALL-returned table base must reject
   or safely fall back (never gain local provenance). Recursion via upvalue
   and via single fixed parameter argument, multi-level chains, depth cap, GC
   rooting/reallocation under nested calls and large local counts are covered.
3. **Fixed multiple returns**: `RET0`, `RET1`, and fixed `RETN` counts 0/1/2/4
   (plus additional shapes) with scalars/strings/tables/nil, exact result count
   (`select("#", ...)`, direct pack trailing nil), trailing/leading nil,
   upvalue multi-returns, nested call truncation to the first result or nil (and
   zero-result discard), caller returning 4/2 values, metamethod errors before
   returns, local-table GC rooting and GC stress, dump/reload/compile
   invariance, and rejection of `CALLM`/`CALLT`/tail calls/multi-result
   CALL/`B=0`/`RETM`/varargs are checked.
4. **Stats exactness**: fields `compiled`, `rejected`, `fallbacks`, `executed`,
   `xi_insns`, `reused`, and optional `midfallbacks`, `deopts` are nonnegative
   finite integers and reset to zero. Compile reuse semantics, exact accept
   (`executed +1` per top-level wrapper completion; nested strict frames count
   in `xi_insns` but not `executed`), entry fallback (`fallbacks +1`, zero
   `xi_insns`/`midfallbacks`/`deopts`, `executed` unchanged), mid-run and
   nested abort (`fallbacks` and `midfallbacks`/`deopts` deltas; original
   caller/callee re-invocations add their own normal wrapper counters), hot
   nested/mixed loops, and deterministic dynamic `xi_insns` are checked.
5. **API/dump/verifier**: `require("jit.xi")`/`jit.xi`, compile/result/reject
   shape, non-function/missing-arg rejects, repeated compile reuse/distinct
   wrappers, dump invariance before/after compile/reject/reload/recompile,
   `_verify_selftest()` true at start/middle/end. The C verifier selftest
   internally contains known-good M2 templates (`GETUPVAL`+one-result `CALL`+
   `RETN(2)`, zero-result `CALL`+`RET0`) and negative mutations for upvalue
   index/operands, CALL callee/argument/result defs and spans/counts, RETN
   count/operands/fields, opargs offset/layout/flags/limits, and CALL result
   def presence; no public API exists to inject arbitrary malformed `LXIR`
   from Lua, so repeated selftest + clean rejection corpus is the public
   verification surface.
6. **GC/rooting**: upvalue table/string lifetime and weak-key clearing when the
   wrapper is dropped, nested-call allocation stress with GC steps/collections,
   abort GC stress (exactly one metamethod side effect per call), fixed
   multi-return local tables rooted and weak-cleared after strong refs drop,
   and 80-local caller/callee nested calls under GC.
7. **Hook honesty**: accepted nested/chain/upvalue/fixed-return paths emit zero
   line events from original caller/callee source (no original bytecode
   executed); direct original emits lines; ordinary-target/upvalue/abort
   fallback line sequences equal direct original; side-effect and stats
   counters agree; dynamic `xi_insns` repeated deltas are deterministic.

## 2. Hypotheses and verdicts (H19–H26)

| Hypothesis | Prediction / coverage | Verdict | Evidence |
| --- | --- | --- | --- |
| **H19 Read-only upvalues** | Live closed/open reads of numeric/string/table/nil/other TValues; table/metatable/non-table/key guard fallbacks exact with side-effect counts; dump/reload nil upvalue semantics; `SETUPVAL`/`FNEW`/child proto rejects; counters/dump preserved. | **PASS** | `xi_ssa_m2_diff` H19 section: no failures; all upvalue calls differential, stats fallback/accept, open/closed/debug.setupvalue, meta __index hits 0/1 and 1/1, mm __add hits 1/1, 7 clean rejects. |
| **H20 Strict nested calls** | Zero/single-result fixed calls with zero/one fixed arg; callee wrapper-only strict execution; non-wrapper Lua/C/callable/non-callable/nil target fallback; multi-level chain, upvalue/param recursion, depth-cap fallback; caller stores returned values; TSET returned table rejects/falls back; upvalue target mutation; input/local mutation safety. | **PASS** | `xi_ssa_m2_diff` H20 section: all differential/stats/callable hits/recursion/depth/TSET classification checks pass; 4 TSET probes classify as rejects (no silent writes); recursion single-arg context and upvalue recursion pass. |
| **H21 Abort propagation** | Entry/mid-run/nested-target/multi-level/erroring abort semantics exact; one metamethod/error side effect; caller local mutations discarded; inputs unchanged; expected `fallbacks/midfallbacks/deopts` deltas. | **PASS** | `xi_ssa_m2_diff` H21 section: entry +2/+1/+1, midrun +2/+2/+2, target-error +2/+2, multilevel +3/+3/+3, abort caller +2/+2, error message/input preservation, hits 1/1 all pass. |
| **H22 Fixed multiple returns and rejection corpus** | Fixed 0/1/2/4 returns exact counts/trailing nil/upvalue returns/nested truncation/metamethod error/GC/dump; reject CALLM/CALLT/TAILCALL/B=0/B>=3/multi-result CALL/RETM/varargs/C>=3. | **FAIL (D1)** | All positive multiple-return, nested truncation, metamethod, error and dump checks pass. 12 rejection probes pass; the three `CALL C>=3` probes (`ret_call_c3_two_args_result`, `ret_call_c3_two_args_stmt`, `ret_call_c4_three_args`) are accepted instead of rejected. Exactly 13 failed checks = 3 probes x 4 checks + H22 rejected-count check (expected 15, observed 12). |
| **H23 Stats exactness** | Compile reuse; RET0/RET1/RET2/RET4 executed; nested accept/dynamic loop insns; outer entry fallback zero xi_insns; outer mid-run/after-nested/abort deltas; hot 300 strict + 200 mixed exact counters. | **PASS** | `xi_ssa_m2_diff` H23 section: all counters/shape/reuse/hot-loop/deterministic-insns checks pass. |
| **H24 API/reuse/dump/verifier** | Selftest repeated true; 8 non-function/missing rejects; fresh-proto compile reuse; wrapper identity; dump/reload/recompile invariance for calls and RETN; reset zero. | **PASS** | `xi_ssa_m2_diff` H24 section: all checks pass; `_verify_selftest()` true start/H24/final. |
| **H25 GC/rooting/weak/large** | Upvalue table/string weak lifetime; 600 nested GC iterations; 150 abort GC calls hits 150; ret4 weak clear; 80-local caller/callee GC stress. | **PASS** | `xi_ssa_m2_diff` H25 section: all fields/weak clearing/hits/counters/GC stress checks pass. |
| **H26 Hook honesty/stats determinism** | Accepted nested/chain/upvalue/ret4 zero original line events; direct original emits lines; plain/upvalue/abort fallback line sequences equal original; stats/hits exact; dynamic xi_insns deterministic. | **PASS** | `xi_ssa_m2_diff` H26 section: all hook sequence/zero-line/hits/stats/determinism checks pass. Direct original lines emit; fresh multi-line abort caller/fallback sequence equality; accepted chain result 10. |

All non-H22-reject checks in the `checks=4380` run pass in both JIT modes; the
13 failures are localized to D1.

## 3. Defect D1 — `BC_CALL C >= 3` accepted instead of rejected

**Requirement:** reject fixed CALL with `C >= 3` (two or more fixed arguments)
cleanly; accepted fixed CALL subset is zero/one result and zero/one argument.

**Observed:** `xi_validate_data` in `src/lj_xi_lower.c` validates `B` with
`if (nb != 1 && nb != 2)` (rejects `B=0`/`B>=3`) but validates `C` only with
`if (nc < 1)`, so all `nc >= 2` (one or more arguments) are accepted, including
`C = 3` (two arguments) and `C = 4` (three arguments). The verifier's
`XI_OP_CALL` check (`src/lj_xi_lower.c:2326`) permits `imm <= framesize` rather
than the contract's `imm <= 1`, so even an IR-level check does not enforce the
one-argument limit. The committed implementation test `test/v3/xi_ssa_m2.lua`
also treats 2/3-argument calls as accepted (`call2` at lines 269/390/846,
`call3` at line 560), contradicting the explicit rejection requirement.

Exact reproducers (all compiled/executed in the candidate binary):

```lua
local xi = require("jit.xi")
local function f2(c, a, b) local r = c(a, b) return r end
local function f2s(c, a, b) c(a, b) return 1 end
local function f3(c, a, b, d) local r = c(a, b, d) return r end
local w, err = xi.compile(f2)   -- returns wrapper; expected nil, nonempty err
local w2, e2 = xi.compile(f2s)  -- returns wrapper; expected rejection
local w3, e3 = xi.compile(f3)   -- returns wrapper; expected rejection
```

Independent harness evidence (`xi_ssa_m2_diff` H22 rejection block):
`ret_call_c3_two_args_result`, `ret_call_c3_two_args_stmt`,
`ret_call_c4_three_args` each return a wrapper with no error, increment
`compiled`, do not increment `rejected`, and H22 observes `rejected=12`
instead of the required 15. Differential execution of these wrappers even
matches the originals, confirming acceptance is functional, not merely a
missed guard. All other negative CALL shapes (`B=0` table expansion, fixed
multi-result CALL `B=3/4/5`, `CALLM`, `CALLT`/tail calls, `RETM`, varargs) are
cleanly rejected with unchanged dumps.

**Impact:** contract non-compliance; an implementation cannot claim complete
M2 rejection closure while accepting `C>=3`. The fix is two conservative bounds
(`nc > 2` in bytecode validation; `imm > 1` in verifier/selftest negative
coverage as appropriate) plus updating implementation tests to assert
rejection. No runtime safety bug was observed in the accepted multi-argument
path; the defect is acceptance outside the required conservative subset.

## 4. Negative corpus and boundary coverage

Passing clean rejects (with original-before/after, dump unchanged and reload
checks where applicable):

- H19: `uv_setupval_setv`, `uv_setupval_setn`, `uv_setupval_sets`,
  `uv_setupval_compound`, `fnew_child_called`, `fnew_child_capture`,
  `fnew_child_closure_table` (7).
- H22: fixed multi-result CALL `ret_call_result2/3/4`, nested CALLM
  `ret_callm_nested`, vararg CALLM `ret_callm_vararg`, CALLT/tail
  `ret_callt_return`, `ret_callt_named`, `ret_retm_call`, `ret_retm_vararg`,
  `ret_vararg_only`, `ret_vararg_fixed`, `ret_call_b0_table` (12).

Failing due D1: `ret_call_c3_two_args_result`, `ret_call_c3_two_args_stmt`,
`ret_call_c4_three_args` (3).

Adapted M0/M1 harnesses also retain their full rejection corpora including
stores to input/loaded tables, globals, FFI, numeric/for, bitwise/pow/idiv,
closures/child protos, upvalue writes, varargs, multi-result CALL/CALLM/CALLT,
and add M2 rejection cases (`upvalue_setupval`, `upvalue_setupval_compound`,
`call_tail`, `call_multi_result`, `call_multret_args`, `ret_multret_call`,
`fnew_child_explicit`) in place of four M1-lifted cases. All adapted rejects
pass.

## 5. Remote run record (candidate `4a0ddb6` / epoch `1798315649`)

Commands used (all through `owbuild.py`, serialized under `flock`; only remote
workspace `luajit3_verify_m2`):

```sh
git -C /workspace/luajit3/wt_xi_m2 archive HEAD | tar -x -C /tmp/xi_m2_candidate
cp wt_xi_m2_verify/test/v3/xi_ssa_m2_diff.lua wt_xi_m2_verify/test/v3/xi_ssa_diff.lua \
   wt_xi_m2_verify/test/v3/xi_ssa_m1_diff.lua /tmp/xi_m2_candidate/test/v3/
EP=$(git -C /workspace/luajit3/wt_xi_m2 show -s --format=%ct HEAD)
printf '%s\n' "$EP" > /tmp/xi_m2_candidate/.relver
flock /workspace/luajit3/run.lock timeout 180 \
  python3 /home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py \
  sync /tmp/xi_m2_candidate --name luajit3_verify_m2 --clean --exclude .git \
  --exclude '*.o' --exclude 'src/luajit' --exclude '*.a'
flock /workspace/luajit3/run.lock timeout 600 \
  python3 /home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py \
  run --name luajit3_verify_m2 -- bash -lc \
  'cd /workspace; make clean >/tmp/clean.log 2>&1 || true; make -j8 >/tmp/build.log 2>&1; ...'
```

Results:

| Check | Result | Details |
| --- | --- | --- |
| Clean remote build | PASS | `BUILD_RC=0`, warnings/errors count 0; version `2.1.1798315649`; binary SHA-256 `af23f3f0...21bcd3b`. |
| `xi_ssa_m2_diff.lua` default | FAIL (D1 only) | `checks=4380 failures=13`; all 13 failures are the three `CALL C>=3` rejects and H22 total. Repeated 3x byte-identical SHA-256 `067a9828...154246`. |
| `xi_ssa_m2_diff.lua -joff` | FAIL (D1 only) | `checks=4380 failures=13`; identical output/hash to default. |
| `xi_ssa_m0.lua` default / `-joff` | PASS | `PASS xi_ssa_m0` both. |
| `xi_ssa_m1.lua` default / `-joff` | PASS | `PASS xi_ssa_m1` both. |
| `xi_ssa_m2.lua` default / `-joff` | PASS | `PASS xi_ssa_m2` both (implementation-owned; positive multiarg tests are the D1 contradiction). |
| Adapted `xi_ssa_diff.lua` default / `-joff` | PASS | `checks=13410 failures=0` both; repeated outputs SHA-256 `8ddc0c7e...e2cf83d` identical. |
| Adapted `xi_ssa_m1_diff.lua` default / `-joff` | PASS | `checks=8442 failures=0` both; repeated outputs SHA-256 `d52b1497...1c6ef50` identical. |
| Targeted `test_idiv_bitmm` default / `-joff` | PASS | `test_idiv_bitmm ok`. |
| Targeted `test_syntax_edges` default / `-joff` | PASS | `test_syntax_edges ok`. |
| Targeted `dump_compat` default / `-joff` | PASS | `dump_compat: PASS`. |
| Full `sh test/v3/run.sh` | FAIL (D1 only) | rc=1; 103 `==` entries reached: all 51 non-D1 files x 2 modes = 102 PASS entries; `xi_ssa_m2_diff (JIT)` entry 103 fails with the 13 D1 checks and `set -e` stops before its `-joff` entry (run separately above, same 13 failures). |
| `bash v3/scripts/doc_check.sh` | PASS | rc=0, `doc_check: failures=0`, `DOC CHECK PASSED` (run on candidate overlay with this proof + M0/M1 amendments). |
| ASan/UBSan selected suite (`V3_ASAN_SKIP_SELFHOST=1`) | Build PASS; assertion FAIL only D1 | Build `PASS ASan/UBSan build (20s; version=1798315649)`; 53 test files x 2 modes; all XI tests pass except `xi_ssa_m2_diff` rc=1 assertion (13 D1 checks); `AddressSanitizer`/`LeakSanitizer` hits = 0 for all 12 XI logs; UBSan recover-mode counts: diff 56/8, m0 41/5, m1 43/5, m1_diff 57/8, m2 43/6, m2_diff 57/8; zero `lj_xi*`/`lj_xi_lower` source refs (legacy core files only). Script summary `ASAN/UBSAN CHECKS FAILED` is caused solely by the D1 test assertion rc. |

## 6. Transparent harness/proof amendments

- `test/v3/xi_ssa_m2_diff.lua` is new, independent, pure Lua 5.1/LuaJIT
  syntax, deterministic output, no timings. It defines H19–H26, exact result
  pack/identity oracle, API/stats shape/reset checks, dynamic/static `xi_insns`
  probe, clean reject helper with dump/reload, and lazy/GC/hook coverage.
- `test/v3/xi_ssa_diff.lua` (M0 baseline): transparently amended for M2:
  removed the four M1-lifted negative probes (`upvalue_add`, `upvalue_bool`,
  `multi_ret`, `multi_ret_nil`); replaced them with seven genuine M2 rejects
  (`upvalue_setupval`, `upvalue_setupval_compound`, `call_tail`,
  `call_multi_result`, `call_multret_args`, `ret_multret_call`,
  `fnew_child_explicit`) and added positive M2 differential/stats/dump probes
  for upvalue reads, one-arg strict nested call, and fixed 4 returns. All M0
  numeric/fallback/guard/GC/table checks remain intact; rejected count is
  computed dynamically.
- `test/v3/xi_ssa_m1_diff.lua` (M1 baseline): same four lifted negatives
  replaced with the same seven M2 rejects (preserving M1 store-input/non-local
  and all other rejects), plus positive M2 upvalue/nested-call/ret2/ret4 probes
  with differential results, dump/reload and stats assertions. All M1
  table/guard/GC/stats/check counts otherwise preserved; dynamic reject count.
- `v3/docs/XI_SSA_PROOF.md` and `v3/docs/XI_SSA_M1_PROOF.md` received M2
  amendment notes pointing to this proof and documenting the accepted-subset
  adaptation. Implementation files/tests were never edited.
- Harness bugs fixed during execution (verifier-only): factory chunks returned
  by `load_chunk` are called once instead of twice; `INSNS_DYNAMIC` is declared
  before helper closures (lexical scope); H21 abort fixture uses a real
  metatable and level-0 error strings; H22 long-string quotes are unescaped;
  H22 reject count uses a per-section base; H23 nested accept snapshots stats
  after the oracle; H24 compile reuse uses a fresh prototype; H26 plain and
  abort hook callers use fresh distinct/multi-line sources so line trace is
  independent of previously hot functions; chain expected result corrected to
  10 (`3+2=5`, `5*2=10`); TSET reject probe passes fresh state table.

## 7. Remaining notes / risks

- D1 (`CALL C>=3` accepted) is the sole observed functional contract defect;
  it is reported with exact reproducer, source locations and implementation
  test contradiction; verifier did not modify implementation code.
- C verifier selftest internally exercises M2 known-good and malformed
  upvalue/CALL/RETN negative mutations, but no public Lua API can inject
  arbitrary malformed `LXIR`; public verification is repeated selftest plus
  clean compile rejection and dump invariance.
- Fallback error tracebacks across the C wrapper boundary may differ in frames
  from direct calls (existing M0/M1 limitation); this harness compares exact
  error values/messages returned by pcall, not traceback formatting.
- Recover-mode UBSan diagnostics are pre-existing core LuaJIT diagnostics and
  contain zero `lj_xi*` references; no M2-specific sanitizer finding.
- The implementation-owned `xi_ssa_m2.lua` pass does not override D1: its
  `call2`/`call3` cases explicitly assume multi-argument CALL acceptance that
  the contract requires rejected.
