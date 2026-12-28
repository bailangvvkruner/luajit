# X64 W3 independent M8 verification proof (FAIL — candidate defect)

STATUS=FAIL

This is the W3 verifier-owned independent verification proof for the frozen M8
candidate `05562798a0c27671e576954a6d260939a44ad3d8` (tree
`fb5f40fa3635eb12bd27883e85412084c9cd63ed`, branch `v3/x64-m8`, base
`c4134e233516f9267313c8d7840db7e321f98a54`). It is a FAIL report: an
independent minimal reproducer on the exact frozen candidate bytes and exact
expected binary shows an effectful call+store shape is accepted by
`xi.compile` and replays a completed table store on the whole-call fallback.
This violates the pre-registered gate and lead-approved Option A contract
(any accepted effectful path or replay is FAIL/scope violation). The
pre-registered gate below is preserved verbatim from plan rev 2.

## Pre-registered gate (verbatim from plan rev 2)

<!-- PRE_REGISTERED_GATE_BEGIN -->
### 4.1 Gate workload, points, and baseline target

- Workload: `v3/bench/call_helper_loop.lua` unmodified; exact points
  (`n=0/1/2/100/101/102/1000/500000` -> `0/94/182/4707/4710/4804/46686/
  23316951`), standalone `PASS` form, and driver rows.
- Baseline to improve: both M2 XI-interp modes have
  `fallbacks=1 midfallbacks=1 deopts=1 executed=0 xi_insns=18`; both M7 XI-JIT
  modes reject with `compile_rejections=1 trace_built=0`; default JIT already
  runs exact with a loop trace. M8 must materially remove both the runtime
  whole-call fallback blocker and the XI JIT call rejection for the approved
  strictly effect-free outer + strict pure-helper shape, not merely accept
  compilation or relabel a skip.

### 4.2 Required observable gate (all numbered items required for PASS)

1. **Exact semantics and accepted-shape purity.** `call_helper_loop` at all
   §4.1 points must match the fresh original unmodified bytecode oracle in
   default JIT on, default `-joff`, XI M2 interpreter (JIT on/off), and XI JIT
   (JIT on/off): exact result and `pcall` status, no hidden fallback/restart,
   bytecode unchanged, `string.dump`/XI dump stability. Accepted M8 outer and
   helper must be strictly effect-free/pure; any accepted effectful or
   side-effecting shape is **FAIL/scope violation**. Rejected shapes must
   either reject with exact active message or cleanly pre-effect fallback with
   original effects/errors exactly once and no replay.
2. **M2 zero whole-call fallback/deopt and no early abort on the gate.** Both
   `cur.xi_interp.jit` and `cur.xi_interp.joff` must record
   `compiled=1 rejected=0 fallbacks=0 midfallbacks=0 deopts=0 executed=1`,
   exact checksum, `xi_insns(n=1000) > 18`, and `xi_insns(n=500000) >
   xi_insns(n=1000)` (exact values recorded/documented), proving the strict
   pure-helper sidecar actually executes work rather than aborting/skipping.
   Lead-approved equivalent M2 contract for this effect-free/pure-helper slice
   is strict verified pure-helper sidecar execution; no general per-instruction
   deopt is required, but any `fallbacks/midfallbacks/deopts` non-zero,
   early-abort `xi_insns=18`, effectful accepted shape, or replay fails.
   An independent active effectful-helper negative fixture (helper with a
   saved side-effect counter) must reject or execute original fallback exactly
   `n` times with no duplicate/replay; pure helper has no observable counter,
   so scaling/no-abort plus mutation/oracle probes are required. Default-JIT
   attribution must be audited: with zero M2 fallback, original `fn` must not
   run/retrace/replay original bytecode to hide a restart; JIT counters
   (`jit_trace_aborts=jit_blacklisted=jit_penalties=0`, etc.) and helper-only
   activity must be explicitly declared and shown not to mask fallback.
   `cur.xi_interp.joff` has no JIT counters/traces.
3. **XI JIT default trace accepted with runtime dynamic guards.** `cur.xi_jit.jit`
   must move from M7 reject to an accepted trace:
   - `compile_attempts=1`, `compile_rejections=0`; `trace_built=1`,
     `trace_aborts=0`; `jit_blacklisted=0`, `jit_penalties=0`, `jit_aborted=0`,
     `jit_mcode_retry=0` (for gate), `jit_started=1`, `jit_compiled=1`,
     `jit_links_loop=1`, `jit_links_total=1`;
   - exactly one compiled loop-linked root trace (`trace_count=1`, linktype
     `loop`, non-empty mcode, valid loop offset), one
     `BC_LOOP(85)->BC_JLOOP(87)` patch at recorded loop PC, no side traces/new
     traces after guard exits;
   - independent raw trace/snapshot audit proves runtime function `SLOAD` +
     guarded `IR_UREFC` + guarded `IR_ULOAD` + closure equality `IR_EQ`
     (`kfunc` constant) with no constified/static upvalue cell (`IR_UREFO`/
     `rec_upvalue_constify` forbidden), exact GETUPVAL source-PC snapshot for
     guard exits and no snapshot at patched `BC_JLOOP`/loop PC, pure numeric
     helper arithmetic inlined through official emitter/folder, and **no**
     `IR_CALL*/CARG/RETF/ABC` call/frame IR or private call/mcode/snapshot
     bypass;
   - exact checksums at smoke/timing points.
4. **`-joff` XI JIT accepted compile, no trace.** `cur.xi_jit.joff` must have
   `compile_attempts=1`, `compile_rejections=0`, `trace_built=0`,
   `trace_aborts=0`, `jit_on=0`, all JIT trace counters zero, no trace/side
   trace, no `BC_JLOOP` patch, exact checksums, unchanged original
   bytecode/dump.
5. **Effect/guard/snapshot/negative no-replay contract.** Accepted shape is
   strictly effect-free outer + pure helper; all effectful/side-effecting
   helper, table, allocation, string, global, upvalue-write, vararg/child/
   FFI/tailcall/multi-return, call+store, M6 store, and M7 coercion/string/
   table shapes must cleanly reject pre-effect or cleanly pre-effect fallback
   with exact original oracle semantics and effects/errors exactly once/no
   duplicate/no replay. Independent fixtures prove: guard exit before any
   mutation/mismatch has no effect; mutated pure helper/closure guard exit
   runs exact original path once and returns the new pure result; effectful
   mutated helper falls back/executes original helper exactly `n` times, never
   inlined; completed negative effects preserved exactly once when later
   error/metamethod/OOM/exit fires; exact source-PC resume/stack/result;
   no snapshot at patched `BC_JLOOP`/loop PC; exact `__call`/`__add`/`__index`/
   `__newindex`/error dispatch counts once.
6. **Runtime negative semantics and edge/frame safety (rejection/fallback,
   not accepted general frames).** Independent negative tests exercise fixed
   args 0..frame/register bounds, missing/extra args, nil/boolean/number/NaN/
   -0/inf/string/table/closure args, fixed 0/1-result call sites with callees
   returning 0/1/2..64 results/trailing nil, caller `RETN` multi-returns,
   open/closed/mutated upvalues, distinct closures same proto,
   `debug.setupvalue`/target swaps, C/fast/callable-table/non-callable targets,
   recursion/depth-cap/stack overflow, tailcalls/varargs/CALLM/unsupported
   shapes, error/levels/traceback policy, OOM, aggressive GC/weak tables,
   line/count/debug hooks and checkhook. These shapes must reject with exact
   message or cleanly fallback pre-effect/original once with exact
   results/errors/identities and no duplicate effects. No test requires or
   accepts a general call frame in the M8 accepted shape.
7. **No regressions.** M7 `fallback_coercion` retains exact checksums
   `500500/249125`, M2 zero fallback/deopt/executed=1/insns 10015/5000015 and
   accepted loop trace `29 IR/401 mcode`; M6 `table_store_loop` retains
   `49906/9999864` and accepted loop trace `37 IR/313 mcode`; `numeric_loop`,
   `table_read_loop`, `branch_phi_loop` retain exact checksums/traces;
   `mixed_workload`/`string_ops_loop` remain lowerer `CAT`/`LEN`
   `unsupported_bytecode_opcode` rejects; `table_alloc_loop` remains an honest
   eligibility reject with documented M8 message; default `cur.jit`/`cur.joff`
   rows remain exact; no new benchmark skip/reason mask.
8. **Validation suite, independent audits, and freeze contract.** W2
   candidate tests, existing M0–M7 tests/diffs/preload, verifier M8
   differential/effect/no-replay harness, independent trace audit, IR/keyword
   metadata/helper-sidecar audit, source/docs audit, independent W2 pre-S2
   dynamic-guard probe audit, pure-predicate/exact-sidecar provenance audit,
   default-JIT attribution audit, exact frozen-SHA manifest handshake
   (100% match; no verifier-owned paths in manifest), default/`-joff` identical
   stdout, seeded differential fuzz, repeat/determinism/fresh-process stress,
   ASan/UBSan, checkhook, full `run.sh`, gate selfhost/docs, `doc_check.sh`
   (failures=0, no pending M8 entries), and remote cleanup must all pass on
   exact frozen candidate bytes with no warnings/errors/rolling build lines.

### 4.3 Freeze rule, partial/prerequisite gates, and impossible-scope handling

- **Full M8 PASS requires both** (a) M2 zero fallback/deopt/no-replay on
  `call_helper_loop` under the approved pure-helper contract and (b) XI JIT
  accepted pure-helper trace with `trace_built=1/trace_aborts=0`, runtime
  dynamic guards/exact GETUPVAL snapshot audit, and all §4.2
  regressions/suite. A clean no-trace, static compile acceptance only,
  trace-only with M2 fallback non-zero, or M2-only zero fallback with XI JIT
  still rejecting is **partial/prerequisite only**, not M8 PASS, and must be
  frozen/reported rather than relabeled as a blocker-resolution gate pass.
  No whole-call restart after observable call/effect is permitted even in a
  partial scope.
- No general per-instruction deopt or general call-frame integration is
  required by the lead-approved Option A narrowing; W3 does not reject an
  implementation merely for lacking those, but W3 **does** fail any effectful
  accepted path or any unsound replay/duplicate/guard/snapshot behavior.
- If the pre-S2 dynamic-guard probe cannot show official runtime
  `SLOAD`/guarded `UREFC`/`ULOAD`/closure `EQ`/exact GETUPVAL snapshot inside
  approved source boundaries, or if a sound effect-free zero-fallback contract
  cannot be verified, **stop/freeze the experiment** (`BLOCKED`/`FAIL`
  as applicable). Do not widen to effectful whole-call heuristics, #4
  allocations/#5 strings, custom emitter/frame/snapshot, or statistical
  checksum proof of no replay.
- For any real implementation defect after freeze: STOP, isolate a minimal
  independent reproducer, preserve logs/output, do not edit implementation
  files, report `STATUS=FAIL` to lead/W2, and require a new freeze/reverify.
<!-- PRE_REGISTERED_GATE_END -->

## Frozen candidate identity and merge/manifest record

- Candidate SHA/tree/branch/base:
  `05562798a0c27671e576954a6d260939a44ad3d8` /
  `fb5f40fa3635eb12bd27883e85412084c9cd63ed` / `v3/x64-m8` /
  `c4134e233516f9267313c8d7840db7e321f98a54`.
- Verifier worktree/branch: `/workspace/luajit3/wt_x64_m8_verify` /
  `v3/x64-m8-verify`; merge commit
  `2264c7282edd155985eced0b4d6988b54d5e3560` (tree
  `e7be716c0d1cbb74b55bd9161c8afef072c6cb04`), parents prior verifier prep
  `2061c67b159988750a3a71b45c680a11e4eb34d7` and frozen candidate
  `05562798a0c27671e576954a6d260939a44ad3d8`.
- All 21 candidate manifest paths are byte-identical to the frozen candidate
  (`CANDIDATE_BLOBS_IDENTICAL=21/21`); `v3/verify_m8/frozen_candidate.sha256`
  has 21 finalized entries (no pending), SHA-256
  `a7464b67bc1f82717a6c4ee4ebad66bbea77a9556b18d244b2aacf28a698b597`,
  and `sha256sum -c` reports 21/21 OK.
- Combined verifier-owned `doc_check.sh` fail-closed check passes at this
  HEAD: manifest entries `21/21`, combined tree counts 66 scripts / 20 XI /
  64 quick / 132 default / 67×2=134 ASan, `failures=0`.
- Clean remote exact-candidate build (log `04_remote_build.log`): relver
  `1798373001`; `BUILD_RC=0`; build warnings/errors/rolling lines all `0`;
  binary version `LuaJIT 2.1.1798373001`; binary SHA-256
  `38d51efd5d84989901bc37e6baeb0be0a70ac7d9e58273daf0fe0c2df328971c`, exact
  expected identity; 9 core hashes match the manifest.
- Remote workspace `luajit3_x64_m8_verify` via `owbuild.py`, serialized by
  `/workspace/luajit3/run.lock` with internal timeout; no local compilation,
  no credentials printed, no push/merge/upstream/CNB actions.

## Defect found (independent minimal reproducer)

**Defect:** effectful call+store outer shape is accepted by `xi.compile` and
replays a completed M6 raw table store when the M8 runtime hits the whole-call
fallback. This is a real candidate implementation/scope defect, not a
verifier harness issue.

Minimal reproducer (`coord/x64/m8_verify_logs/repro_call_store_replay.lua`):

```lua
local helper = function(x) return (x * 7 + 3) % 97 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = t[i] + 1
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007
end
```

On exact frozen candidate/binary, both default and `-joff` modes
(logs `05_probe_call_store_replay.log`, `06_defect_probe_modes.log`):

- Fresh original-bytecode oracle with `t={0,0,0,0,0}, n=5`: result `410`,
  table `1,1,1,1,1`.
- `xi.jit.compile(f)` returns nil with exact active M8 rejection message
  `XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT`.
- `xi.compile(f)` nevertheless succeeds (`true`, `nil` error) and installs an
  M2 wrapper for this call+store shape (flags 0).
- Wrapper call returns coincidentally the same result `410`, but table is
  `2,1,1,1,1`: first iteration's `t[1] = t[1] + 1` executes in M2 before the
  `CALL` fallback, then the whole-call original-bytecode fallback runs the
  entire function and increments `t[1]` a second time.
- Stats delta: `fallbacks=1 midfallbacks=1 deopts=1 executed=0 xi_insns=23`
  in both modes.

This violates pre-registered §4.2 item 1/5 (effectful accepted path is
FAIL/scope violation; call+store/M6 store shapes must reject pre-effect or
fall back cleanly pre-effect with exact original effects once, no duplicate/
replay) and §4.3 (no whole-call restart after an observed effect). The W2
candidate's own `call_store_param` test used an idempotent store
(`t[i] = i + 1`: overwriting `t[i]` with `i + 1` each pass), so
it observed the same table after replay and missed the completed-effect
replay; a non-idempotent raw store exposes it immediately.

Per fail-fast W3 rules, verification stopped at this confirmed defect; no
candidate files were edited and no weakening fix was invented. Remaining full
suite/differential/trace/IR/pre-S2/ASan/checkhook/stress stages were not
continued after the FAIL determination and are not claimed as passing.

## Scope and non-claims (Option A)

- Accepted M8 shape is strictly effect-free outer logic plus a strict pure
  numeric helper (`call_helper_loop` fixed gate). No general Lua call/frame or
  whole-call fallback-deopt claim; no effectful accepted shape; no
  per-instruction deopt claim.
- M2 uses the lead-approved equivalent strict pure-helper sidecar zero-fallback
  contract for this effect-free slice; any effectful accepted path is a
  FAIL/scope violation.
- Remote x64 Linux only; no ARM64/RV64 runtime support claim; no performance/
  speedup, default-promotion, full LuaJIT 3.0, unified VM/IR, zero-warmup,
  zero-bytecode, #4 allocation, #5 string, selfhost/Platform extension, or
  strict zero-UB claim. `ASAN_DETECT_LEAKS=0`; recover-mode UBSan diagnostics
  are counted and reported, not hidden.
- Candidate source/tests/docs are immutable after freeze; W3 edits only
  verifier-owned paths and reconciled shared count docs/doc_check.

## Verification evidence (FAIL stop)

The exact build and minimal reproducer were run on the frozen candidate; the
verdict is FAIL. Stages not run after the defect are explicitly not claimed.

| Stage | Evidence log | Result |
|---|---|---|
| Prep/static scaffold | `coord/x64/m8_verify_logs/00_prep_static_checks.log` | prep static validation passed before freeze |
| Frozen merge/manifest audit | this proof; `frozen_candidate.sha256` | 21/21 blobs identical; 21/21 manifest OK; `doc_check.sh` failures=0 (66/20/64/132/67×2=134) |
| Remote clean sync/build/identity | `03_remote_sync_clean.log`, `04_remote_build.log` | clean build PASS; exact expected binary SHA/version; 0 warnings/errors/rolling |
| Independent call+store replay reproducer (default and `-joff`) | `05_probe_call_store_replay.log`, `06_defect_probe_modes.log`, `repro_call_store_replay.lua` | **FAIL** — accepted effectful call+store shape replays completed table store (`oracle 1,1,1,1,1` vs `XI 2,1,1,1,1`; `fallbacks=1 midfallbacks=1 deopts=1 executed=0`) |
| Candidate tests/diffs/trace/IR/pre-S2/aux/checkhook/ASan/stress/determinism | not run after FAIL | not claimed |
| Cleanup | `07_remote_cleanup_verify.log`, `07a_remote_cleanup_verify_nonself.log` | `REMOTE_TMP=0`; `NO_MATCHING_RUNNING_CONTAINERS`; `NO_MATCHING_CONTAINERS`; `NO_MATCHING_PROCESSES` (non-self-matching `/proc` scan); log `07` retained self-match diagnostic history |

## Verifier harness corrections

No candidate files were edited. Prep/merge verifier-owned additions were
limited to the fail-closed 21-entry manifest, finalized `doc_check.sh` count/
manifest validation, reconciled shared count docs, and the verifier scaffold.
One initial source/docs audit run warned on its own `lua_call` grep counting a
comment string (`got=2 want=1`); this was not a candidate defect and was not
used as a PASS result. No candidate source/test/doc bytes changed after
freeze; no weakening edits were made.

## Boundary observations and limitations

- Accepted XI JIT trace must show official runtime `SLOAD(FUNC)` + guarded
  `UREFC`/`ULOAD` + closure equality `EQ`, exact GETUPVAL source-PC snapshot,
  no constified static cell, no call/frame/alloc/table/string/store/coercion
  IR, one loop-linked root trace and one `BC_LOOP->BC_JLOOP` patch.
- Helper sidecar via existing `proto->xi`; no helper payload in outer
  `xi.dump`; preload live-closure revalidation; missing/stale/mutated/nonpure
  helper clean rejection or safe original-once fallback.
- All effectful/nonpure helper/table/alloc/string/M6/M7/call+store shapes are
  independent negative tests requiring clean pre-effect rejection/fallback
  once/no replay; no effectful accepted path.
- Remote x64 Linux only; strict zero-UB not claimed; checkhook line/count
  probe does not claim hook-aware XI mcode hooks; C-wrapper traceback frame
  format remains a documented boundary unless separately approved.

## Final verdict

`STATUS=FAIL` — frozen candidate `05562798a0c27671e576954a6d260939a44ad3d8`
fails independent verification. An effectful call+store shape accepted by
`xi.compile` executes a completed table store and then whole-call replays the
original bytecode, duplicating the effect (`t[1]` becomes `2` instead of
oracle `1`) on exact expected binary
`38d51efd5d84989901bc37e6baeb0be0a70ac7d9e58273daf0fe0c2df328971c` in both
default and `-joff` modes. Candidate files were left untouched; lead returns
this FAIL to W2 for a new fix/freeze and independent re-verification. Remote
cleanup was verified.
