# XI-SSA M2 Independent Verification Plan and Proof (H19–H27)

**Status: VERIFIED — PASS (H19–H27 all pass under the lead-amended M2
contract).** The candidate implementation is unchanged at
`4a0ddb65818d5e279ae78cf2b9f19b1f1417a714` (commit epoch `1798315649`).
No real multi-argument CALL semantic defect was found.

**D1 resolution (lead ruling):** The earlier verification run recorded D1
(`CALL C >= 3` accepted) because the initial prompt described accepted fixed
CALL as zero/one argument. The lead ruled that D1 was a prompt operand-label
swap, not an implementation defect: actual LuaJIT `BC_CALL` encoding in this
tree is `B = nresults+1`, `C = nargs+1` (as implementation/docs use), so
`C = 3` means two fixed arguments. **Amended M2 contract:** accept fixed-argument
calls with arbitrary fixed `nargs >= 0` (`C >= 1` within register/frame bounds),
fixed results ONLY 0 or 1 (`B == 1` or `B == 2`); reject `B == 0`, `B >= 3`,
`C == 0`, `CALLM`, `CALLT`/`TAILCALL`, varargs and multi-result forms.
Multi-arg fixed calls are positive accepted shapes. The three old D1 reject
probes were replaced by H27 positive multi-argument differential/strict-abort/
GC/stats/dump coverage and by additional actual `BC_CALLM` multret-argument
reject probes. No implementation source, test or doc file was modified by the
verifier.

The protocol is falsifiable and was fixed before the final candidate run.
Expected semantics are always derived from the **original unmodified Lua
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
| Candidate HEAD (docs) | `4a0ddb65818d5e279ae78cf2b9f19b1f1417a714` (unchanged) |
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
as above (byte-identical binary to the previous candidate build).

## 1. M2 contract checked (amended)

1. **Read-only upvalues**: `BC_UGET` reads the live upvalue cell of the
   original closure (closed or open), any TValue type/value identity,
   including table/string/function/thread/nil/NaN/±0; upvalue table reads obey
   raw-read guards and fall back exactly when metatable/non-table/unsupported
   key guards fail; `SETUPVAL` (`BC_USET*`), `FNEW`/child protos, and writes
   through upvalue tables are cleanly rejected; dump/reload/compile invariance
   and nil-bound reloaded upvalues are exact.
2. **Strict nested XI-to-XI calls (amended)**: bytecode `BC_CALL` with fixed
   result count zero or one (`B == 1` or `B == 2`) and arbitrary fixed
   argument count `nargs >= 0` (`C == nargs+1 >= 1`, within register/frame
   bounds) is the accepted subset; `B == 0`, `B >= 3`, `C == 0`, `CALLM`,
   `CALLT`/tail calls, varargs, and multi-result forms are rejected. A target
   is strictly executed only when it is an XI wrapper; ordinary Lua, C/fast
   functions, callable tables, nil/non-callable values and dynamically mutated
   targets abort the caller and fall back to the original caller exactly once.
   Strict nested failures (entry guard, runtime guard, non-wrapper target,
   depth cap) abort and propagate to the caller; no original callee side
   effect may be duplicated or missed; caller local table mutations are
   discarded and input tables remain unchanged. Caller stores of a
   callee-returned local table/string/input table as a **value** are accepted,
   while a `TSET` through a CALL-returned table base must reject or safely fall
   back (never gain local provenance). Recursion via upvalue and via fixed
   parameter, multi-level chains, multi-arg chains, depth cap, GC
   rooting/reallocation under nested calls and large local/argument counts are
   covered.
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
   nested/mixed loops, repeated multi-arg calls and deterministic dynamic
   `xi_insns` are checked.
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
   80-local caller/callee nested calls, and multi-arg caller table/argument
   rooting with 120-call GC stress + retained-result checks under GC.
7. **Hook honesty**: accepted nested/chain/upvalue/fixed-return/multi-arg paths
   emit zero line events from original caller/callee source (no original
   bytecode executed); direct original emits lines; ordinary-target/upvalue/
   abort/plain-target fallback line sequences equal direct original; side-effect
   and stats counters agree; dynamic `xi_insns` repeated deltas deterministic.
8. **Actual bytecode confirmation (amended CALL contract)**: remote
   `jit.util.funcbc` probe on the candidate binary recorded:
   * 2/3/4 fixed-arg one-result callers: `CALL A=3 B=2 C=3`,
     `CALL A=4 B=2 C=4`, `CALL A=5 B=2 C=5`; zero-result statement:
     `CALL A=3 B=1 C=3`. Fixed calls therefore encode `B=nresults+1`,
     `C=nargs+1 >= 1`.
   * rejection shapes: `local a,b=c(x)` -> `CALL B=3 C=2` (B>=3);
     `local t={c(x)}` -> `CALL B=0 C=2` (B=0).
   * multret-argument calls are **not** `BC_CALL C=0`; parser emits
     `BC_CALLM`: `f(g(x))` -> `CALL B=0 C=2` for inner then
     `CALLM A=3 B=2 C=0`; `f(...)` -> `CALLM B=2 C=0`;
     `f(a,g(x))` -> inner `CALL` then `CALLM A=4 B=2 C=1`;
     `f(a,...)` -> `CALLM A=2 B=2 C=1`. Thus `C==0` is a valid encoding only
     on `BC_CALLM` (zero fixed-prefix args); all CALLM shapes are rejected
     cleanly at opcode level by the M2 whitelist. `BC_CALL C=0` is not emitted
     by the parser for fixed-arg calls and the lowering's `C < 1` guard remains
     defensive only.
   * large fixed arity N=120: generated callee `params=120 stackslots=122`;
     generated caller `params=121 stackslots=243` (< `LJ_MAX_SLOTS=250`),
     `bytecodes=124`, `CALL A=121 B=2 C=121`, compiled and executed
     differentially.

## 2. Hypotheses and verdicts (H19–H27)

| Hypothesis | Prediction / coverage | Verdict | Evidence |
| --- | --- | --- | --- |
| **H19 Read-only upvalues** | Live closed/open reads of numeric/string/table/nil/other TValues; table/metatable/non-table/key guard fallbacks exact with side-effect counts; dump/reload nil upvalue semantics; `SETUPVAL`/`FNEW`/child proto rejects; counters/dump preserved. | **PASS** | `xi_ssa_m2_diff` H19 section: no failures; all upvalue calls differential, stats fallback/accept, open/closed/debug.setupvalue, meta __index hits 0/1 and 1/1, mm __add hits 1/1, 7 clean rejects. |
| **H20 Strict nested calls** | Zero/single-result fixed calls with fixed args; callee wrapper-only strict execution; non-wrapper Lua/C/callable/non-callable/nil target fallback; multi-level chain, upvalue/param recursion, depth-cap fallback; caller stores returned values; TSET returned table rejects/falls back; upvalue target mutation; input/local mutation safety. | **PASS** | `xi_ssa_m2_diff` H20 section: all differential/stats/callable hits/recursion/depth/TSET classification checks pass; 4 TSET probes classify as rejects (no silent writes); recursion single-arg context and upvalue recursion pass. |
| **H21 Abort propagation** | Entry/mid-run/nested-target/multi-level/erroring abort semantics exact; one metamethod/error side effect; caller local mutations discarded; inputs unchanged; expected `fallbacks/midfallbacks/deopts` deltas. | **PASS** | `xi_ssa_m2_diff` H21 section: entry +2/+1/+1, midrun +2/+2/+2, target-error +2/+2, multilevel +3/+3/+3, abort caller +2/+2, error message/input preservation, hits 1/1 all pass. |
| **H22 Fixed multiple returns and rejection corpus** | Fixed 0/1/2/4 returns exact counts/trailing nil/upvalue returns/nested truncation/metamethod error/GC/dump; reject CALLM/CALLT/TAILCALL/B=0/B>=3/multi-result CALL/RETM/varargs and multret-argument CALLM forms. | **PASS** | All positive multiple-return, nested truncation, metamethod, error and dump checks pass. All 17 rejection probes pass cleanly with unchanged dumps and counters, including `B=0` one-arg/multi-arg, `B=3/4/5` result2/3/4 (incl. multiarg result2), and five CALLM probes (`f(g(x))`, `f(...)`, `f(a,g(x))`, `f(a,b,g(x))`, `f(a,...)`). The three old mistaken D1 probes were removed. |
| **H23 Stats exactness** | Compile reuse; RET0/RET1/RET2/RET4 executed; nested accept/dynamic loop insns; outer entry fallback zero xi_insns; outer mid-run/after-nested/abort deltas; hot 300 strict + 200 mixed exact counters. | **PASS** | `xi_ssa_m2_diff` H23 section: all counters/shape/reuse/hot-loop/deterministic-insns checks pass. |
| **H24 API/reuse/dump/verifier** | Selftest repeated true; 8 non-function/missing rejects; fresh-proto compile reuse; wrapper identity; dump/reload/recompile invariance for calls and RETN; reset zero. | **PASS** | `xi_ssa_m2_diff` H24 section: all checks pass; `_verify_selftest()` true start/H24/final. |
| **H25 GC/rooting/weak/large** | Upvalue table/string weak lifetime; 600 nested GC iterations; 150 abort GC calls hits 150; ret4 weak clear; 80-local caller/callee GC stress. | **PASS** | `xi_ssa_m2_diff` H25 section: all fields/weak clearing/hits/counters/GC stress checks pass. |
| **H26 Hook honesty/stats determinism** | Accepted nested/chain/upvalue/ret4 zero original line events; direct original emits lines; plain/upvalue/abort fallback line sequences equal original; stats/hits exact; dynamic xi_insns deterministic. | **PASS** | `xi_ssa_m2_diff` H26 section: all hook sequence/zero-line/hits/stats/determinism checks pass. Direct original lines emit; fresh multi-line abort caller/fallback sequence equality; accepted chain result 10. |
| **H27 Multi-argument fixed CALL (amended contract)** | 2/3/4 fixed args positive differential with 0/1 results, statement discard, truncation/discard of multi-return callee, zero-return callee; sequential 2/3/4 nested chains and 3-level wrapper chain; wrapper/plain Lua (hit count)/C/callable/nil/table targets; numeric entry-guard abort and table-param guard fallback and mid-run abort with exact side-effect counts/stats; caller table/argument rooting GC stress, abort caller discard/error paths; N=120 large arity near frame limit; dump/reload/recompile caller+callee; 120 repeated calls per arity with GC/stats/sum anchors; hook honesty. | **PASS** | `xi_ssa_m2_diff` H27 section: all checks pass. Fixtures compile for 2/3/4 args and N=120; accepted wrapper stats fallbacks=0/executed+1; all runtime/entry/midrun abort stats exact; root GC loop bad=0 with retained results intact; repeated sums exact; hook zero-line accepted and fallback sequence equality. |

The complete harness exits `PASS xi_ssa_m2_diff checks=5262 failures=0` in both
JIT modes and all repeats.

## 3. D1 resolution record

Under the amended contract, fixed `CALL` with `C >= 1` is accepted subject to
frame bounds and `B == 1`/`B == 2`; the candidate's lowering already accepted
multi-arg fixed calls (`src/lj_xi_lower.c` `BC_CALL`: `nb != 1 && nb != 2`
rejects result counts, `nc < 1` rejects argument count < 1, argument base
`a + 1 + LJ_FR2` and slot bounds checked) and its verifier allows
`imm <= framesize` with opargs span/defs checked. The old D1 probes asserted
the opposite of the lead-ruling encoding; they were removed and replaced by
H27 positive coverage (2/3/4-arg positive semantics and all edge cases) and by
additional CALLM/B0/B>=3 reject probes. No semantic bug was observed on the
accepted multi-argument path in differential, abort, GC, stats, dump or hook
tests.

## 4. Negative corpus and boundary coverage

Passing clean rejects (with original-before/after, dump unchanged and reload
checks where applicable):

- H19: `uv_setupval_setv`, `uv_setupval_setn`, `uv_setupval_sets`,
  `uv_setupval_compound`, `fnew_child_called`, `fnew_child_capture`,
  `fnew_child_closure_table` (7).
- H22 (17):
  * B>=3 multi-result CALL: `ret_call_result2`, `ret_call_result3`,
    `ret_call_result4`, `ret_call_multiarg_result2` (actual B=3/4/5; multiarg
    B=3).
  * B==0 table-expansion CALL: `ret_call_b0_table`,
    `ret_call_multiarg_b0_table` (actual B=0).
  * CALLM/multret-argument CALL: `ret_callm_nested` (`f(g(x))`),
    `ret_callm_vararg` (`f(...)`), `ret_callm_fixed_plus_nested`
    (`f(a,g(x))`), `ret_callm_two_fixed_plus_nested` (`f(a,b,g(x))`),
    `ret_callm_fixed_plus_vararg` (`f(a,...)`).
  * CALLT/tail and RETM/varargs: `ret_callt_return`, `ret_callt_named`,
    `ret_retm_call`, `ret_retm_vararg`, `ret_vararg_only`, `ret_vararg_fixed`.

Adapted M0/M1 harnesses retain their full rejection corpora including
stores to input/loaded tables, globals, FFI, numeric/for, bitwise/pow/idiv,
closures/child protos, upvalue writes, varargs, multi-result CALL/CALLM/CALLT,
and keep their M2 rejection cases (`upvalue_setupval`, `upvalue_setupval_compound`,
`call_tail`, `call_multi_result`, `call_multret_args`, `ret_multret_call`,
`fnew_child_explicit`) in place. All adapted rejects pass.

## 5. Remote run record (candidate `4a0ddb6` / epoch `1798315649`)

Commands used (all through `owbuild.py`, serialized under `flock`; only remote
workspace `luajit3_verify_m2`):

```sh
git -C /workspace/luajit3/wt_xi_m2 archive HEAD | tar -x -C /tmp/xi_m2_candidate
cp wt_xi_m2_verify/test/v3/xi_ssa_m2_diff.lua wt_xi_m2_verify/test/v3/xi_ssa_diff.lua \
   wt_xi_m2_verify/test/v3/xi_ssa_m1_diff.lua /tmp/xi_m2_candidate/test/v3/
cp wt_xi_m2_verify/v3/docs/XI_SSA_M2_PROOF.md wt_xi_m2_verify/v3/docs/XI_SSA_PROOF.md \
   wt_xi_m2_verify/v3/docs/XI_SSA_M1_PROOF.md /tmp/xi_m2_candidate/v3/docs/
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
| Clean remote build | PASS | `BUILD_RC=0`, warnings/errors count 0; version `2.1.1798315649`; binary SHA-256 `af23f3f0...21bcd3b` unchanged. |
| `xi_ssa_m2_diff.lua` default | PASS | `checks=5262 failures=0`; 2 repeats + default/-joff all rc=0 byte-identical SHA-256 `9f8b9ee2a744207756620449402ba887f18f6afbafbb100a0a0c11e6ccb1e7af`. |
| `xi_ssa_m2_diff.lua -joff` | PASS | `checks=5262 failures=0`; identical output/hash to default; 2 repeats. |
| `xi_ssa_m0.lua` default / `-joff` | PASS | `PASS xi_ssa_m0` both (full `run.sh`). |
| `xi_ssa_m1.lua` default / `-joff` | PASS | `PASS xi_ssa_m1` both (full `run.sh`). |
| `xi_ssa_m2.lua` default / `-joff` | PASS | `PASS xi_ssa_m2` both (implementation-owned). |
| Adapted `xi_ssa_diff.lua` default / `-joff` | PASS | `checks=13410 failures=0` both, def repeat rc=0; identical SHA-256 `8ddc0c7e50fa40c8dd7a6f59f6f7fd888a3f5bfd8dffc4566ba203066e2cf83d`. |
| Adapted `xi_ssa_m1_diff.lua` default / `-joff` | PASS | `checks=8442 failures=0` both, def repeat rc=0; identical SHA-256 `d52b1497e82e6cc253c91c96a696b26610b40c0707ab87a125a93e30f1c6ef50`. |
| Full `sh test/v3/run.sh` | PASS | rc=0; 104 `==` entries (52 files x 2 modes), all pass including `xi_ssa_m2_diff` both modes, adapted diffs, implementation M0/M1/M2 tests, targeted/core tests. |
| `bash v3/scripts/doc_check.sh` | PASS | rc=0, `doc_check: failures=0`, `DOC CHECK PASSED` (run on candidate overlay with final proof + M0/M1 amendment notes). |
| ASan/UBSan selected suite (`V3_ASAN_SKIP_SELFHOST=1`, `V3_ASAN_STRICT_UB=0`) | PASS | Script rc=0 (`ASAN/UBSAN CHECKS PASSED`); build `PASS ASan/UBSan build (20s; version=1798315649)`; 53 test files x 2 modes all pass, including `xi_ssa_m2_diff` `checks=5262 failures=0` both modes; `AddressSanitizer`/`LeakSanitizer` hits = 0 for all 12 XI logs; UBSan recover-mode diagnostic counts: diff 56/8, m0 40/5, m1 44/5, m1_diff 57/8, m2 44/6, m2_diff 56/8; zero `lj_xi*`/`lj_xi_lower` source refs (legacy core files only). |

## 6. Transparent harness/proof amendments

- `test/v3/xi_ssa_m2_diff.lua` is new, independent, pure Lua 5.1/LuaJIT
  syntax, deterministic output, no timings. It defines H19–H27, exact result
  pack/identity oracle, API/stats shape/reset checks, dynamic/static `xi_insns`
  probe, clean reject helper with dump/reload, and lazy/GC/hook coverage.
  Final amendment: removed the three erroneous D1 `CALL C>=3` reject probes;
  added five actual CALLM multret-argument reject probes plus B=0/B>=3 multiarg
  reject probes; added H27 2/3/4 multi-arg positive differential, chains,
  wrapper/non-wrapper targets, numeric/table entry guard and mid-run strict
  aborts, caller table/argument rooting under GC and abort, N=120 near-frame-
  limit call, caller/callee dump/reload/recompile, 120 repeated calls per arity
  with GC/stats anchors, and hook honesty checks. All H19–H26 checks and
  adapted M0/M1 harness adaptations remain intact.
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
- `v3/docs/XI_SSA_PROOF.md` and `v3/docs/XI_SSA_M1_PROOF.md` carry M2 amendment
  notes pointing to this proof and documenting the amended accepted subset
  (including arbitrary fixed `nargs >= 0` with 0/1 fixed results) and the D1
  resolution. Implementation files/tests were never edited.
- Earlier verifier harness fixes retained: factory chunks called once;
  `INSNS_DYNAMIC` declaration ordering; H21 abort side-effect fixture level-0
  errors; H22 string quote unescape; H22 dynamic reject count base; H23 nested
  accept stats snapshot after oracle; H24 fresh-proto reuse; H26 fresh/multi-
  line hook sources; chain expected result 10; TSET reject fresh state table.
- Verifier commits in `wt_xi_m2_verify`: `de974c5` (initial H19–H26 harness,
  M0/M1 adaptations, D1 record), `1384aa1` (doc_check record), plus this
  amendment commit replacing D1 rejects with H27/amended-contract coverage and
  PASS proof; current verifier branch HEAD is recorded by git history/report.

## 7. Remaining notes / risks

- No functional defect remains under the lead-amended M2 contract; no
  implementation files were changed. D1 was a prompt operand-label swap; real
  fixed `CALL` encoding is verified from actual candidate bytecode
  (`B=nresults+1`, `C=nargs+1`), and multi-arg fixed calls pass independent
  positive/abort/GC/stats/dump/hook verification.
- `C==0` is not emitted as `BC_CALL` for valid fixed-argument calls; parser
  emits `BC_CALLM` with `C=0/1` for multret-argument forms (`f(...)`,
  `f(a,g())`, etc.), which are cleanly rejected as CALLM with unchanged dumps.
  The lowering's defensive `BC_CALL C<1` guard remains present.
- C verifier selftest internally exercises M2 known-good and malformed
  upvalue/CALL/RETN negative mutations, but no public Lua API can inject
  arbitrary malformed `LXIR`; public verification is repeated selftest plus
  clean compile rejection and dump invariance.
- Fallback error tracebacks across the C wrapper boundary may differ in frames
  from direct calls (existing M0/M1 limitation); this harness compares exact
  error values/messages returned by pcall, not traceback formatting.
- Recover-mode UBSan diagnostics are pre-existing core LuaJIT diagnostics and
  contain zero `lj_xi*` references; no M2-specific sanitizer finding.
