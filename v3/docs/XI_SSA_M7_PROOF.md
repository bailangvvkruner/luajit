# XI-SSA M7 independent verification proof (PREPARATION SCAFFOLD)

**Status: PREP_ONLY / PENDING frozen candidate.** This document is a W3
preparation scaffold on branch `v3/x64-m7-verify` at base `1f36f4b8`. It does
not certify any implementation. W3 resumes final verification only after W2/lead
freezes an exact candidate SHA and the candidate is merged into this verifier
branch preserving W2 implementation/tests/docs bytes.

## Pre-registered gate (from `coord/x64/m7_plan.md` §2, verbatim)

<!-- PRE_REGISTERED_GATE_BEGIN -->
## 2. Pre-registered M7 gate (before implementation)

The gate is fixed from the post-M6 G2b measurements and must not be relaxed
after results.

### 2.1 Gate workload and exact values

`v3/bench/fallback_coercion.lua` (function and wrapper unchanged):

- smoke `n=1000`: expected checksum `500500`;
- timing `n=500000`: expected checksum `249125`;
- additional deterministic points for tests: `n=0 -> 0`, `n=1 -> 1`,
  `n=100 -> 5050`;
- function bytecode and `-bl` dump must be unchanged by M7.

### 2.2 Required observable gate

1. **All execution paths exact.** `fallback_coercion` at the points in §2.1
   must produce the exact expected checksum in default bytecode/JIT, `-joff`,
   XI M2 interpreter (JIT on and off), and XI JIT (JIT on and off), with no
   changed bytecode/dump and no hidden fallback/restart.
2. **M2 fallback/deopt eliminated for this workload.** Both
   `cur.xi_interp.jit` and `cur.xi_interp.joff` rows must record:
   `compiled=1`, `rejected=0`, `fallbacks=0`, `midfallbacks=0`,
   `deopts=0`, `executed=1`; `xi_insns` must be reported and must exceed the
   M6 fallback baseline of `14` at n=1000; exact checksum; no M2 rejection or
   deopt. For `cur.xi_interp.jit`, default-JIT interaction counters
   (`jit_trace_aborts`, `jit_blacklisted`, `jit_penalties`) must be `0` at
   smoke/timing.
3. **XI JIT trace built with no abort/penalty.** `cur.xi_jit.jit` must move
   from trace-abort to accepted trace:
   - `compile_attempts=1`, `compile_rejections=0`;
   - `trace_built=1`, `trace_aborts=0`;
   - `jit_blacklisted=0`, `jit_penalties=0`, `jit_aborted=0`;
   - exactly one root loop trace, loop-linked, with one
     `BC_LOOP -> BC_JLOOP` patch at the loop backedge (probe-recorded exact
     PC) and no side traces;
   - trace IR audit proves the official guarded numeric-string conversion
     (`IR_STRTO`/equivalent official guard) is emitted at the exact arithmetic
     source PC, before any dependent effect, with a real source-PC snapshot
     and no snapshot at patched `BC_JLOOP`/loop PC;
   - exact checksum at smoke `n=1000` and timing `n=500000`.
4. **`-joff` XI JIT accepted compile, no trace.** `cur.xi_jit.joff` must have
   `compile_attempts=1`, `compile_rejections=0`, `trace_built=0`,
   `trace_aborts=0`, no trace/side trace, and exact checksums.
5. **No regressions.**
   - `table_store_loop` retains M6 acceptance: `attempts=1`,
     `rejections=0`, `trace_built=1`, `trace_aborts=0`, exact checksums
     `49906` (smoke n=1000) and `9999864` (bench n=200000), unchanged trace
     loop/patch and store IR/snapshot audit.
   - `numeric_loop`, `table_read_loop`, and `branch_phi_loop` retain exact
     differentials and existing loop-trace acceptance.
   - `mixed_workload` remains lowerer-rejected at `CAT`/`LEN` before
     eligibility (`unsupported_bytecode_opcode`); `call_helper_loop`,
     `table_alloc_loop`, and `string_ops_loop` remain honest rejects; no
     benchmark gate/reject reason is masked by M7.
   - Default `cur.jit`/`cur.joff` rows remain exact; no default-JIT,
     bytecode, or M2/M6 sidecar behavior regression.
6. **Validation suite.** The W2 M7 test suite, existing M0–M6 implementation
   tests, M0–M2/preload diffs, full regression expectations (with only
   documented W3-owned historical diff updates), seeded differential fuzz,
   ASan/UBSan/checkhook, fresh-process stress (>=300 default, >=50 `-joff`),
   output identity, source/doc audit, and `doc_check.sh` must pass as in §7.
   W3 independently re-runs the gate and audits the exact frozen SHA.

### 2.3 Freeze rule / gate failure

If `fallback_coercion` cannot reach `trace_built=1`, `trace_aborts=0`, zero
M2 fallback/deopt, and exact semantics while satisfying the guard/snapshot/no-
replay contract using official paths, **stop and freeze the slice**. Do not
widen to helper calls, allocations, string `CAT`/`LEN`, custom coercion
helpers, default promotion, or another closed template. A clean no-trace or
M2-only partial improvement is not a M7 gate pass.
<!-- PRE_REGISTERED_GATE_END -->

## Active M7 API and rejection contract (pre-registered)

- `xi.jit.compile(fn)` API/stats unchanged; `-joff` accepted compile with no trace.
- Exact active rejection messages:
  - non-Lua/absent: `expected a Lua function`;
  - proto flags/no JIT: `prototype has unsupported flags for M7 JIT` /
    `JIT compiler not available`;
  - verified IR outside M7 shape:
    `XI IR is not eligible for M7 coercion/table-store loop JIT`.
- No new serialized opcode/field/format: `LXIR_VERSION=4`, XIB1 format 2,
  `XI_LOOP_SIMPLE=1u`/`XI_LOOP_BODY_CFG=2u`, `XI_F_JIT_ELIGIBLE` recomputed and
  never serialized. No serializer/format/layout change, no new serialized flag.
- Official semantics only: M2 uses `lj_strscan_num`/`lj_vm_foldarith`; trace
  uses official guarded `IRTG(IR_STRTO, IRT_NUM)` and `asm_strto`; no custom
  parser, no direct mcode/asm/call emitters, no table/GC/strscan/recorder edits.
- Accepted new runtime coercion only for raw table-load string values consumed
  by binary `ADD/SUB/MUL/DIV/MOD` directly or through `MOV` aliases. String
  constants/params/locals/upvalues, string stores/returns/PHIs/keys/comparisons/
  branches/calls, `CAT`/`LEN`/`UNM`, nil/boolean/table/other values, allocations,
  helper calls, and unsupported shapes remain out of scope (clean pre-effect
  reject/abort or original-bytecode fallback only; no new effectful restart).
- Guard/snapshot: arithmetic source-PC snapshot before official conversion guard,
  no snapshot at patched `BC_JLOOP`/loop PC, guard before dependent arithmetic
  and any later effect; after a completed store, arithmetic snapshot PC strictly
  greater than last completed store PC; guard exit resumes exact arithmetic PC
  once with original string/stack state and must not replay stores.
- Scope/claims: remote x64 Linux only; no arm64/rv64, performance, default
  promotion, unified engine, full LuaJIT 3.0, or strict zero-UB claims.

## Preparation artifacts (placeholder until candidate freeze)

- `test/v3/xi_ssa_m7_diff.lua`
- `v3/verify_m7/{trace_audit.lua,ir_metadata_audit.lua,source_docs_audit.sh,
  base_source_paths.txt,probe_trace.lua,checkhook_probe.lua,
  checkhook_gate.sh,remote_build.sh,remote_candidate.sh,remote_aux.sh,
  remote_probe.sh,remote_verify_core.sh,remote_repeat.sh,
  remote_determinism.sh,remote_stress.sh,remote_checkhook.sh,remote_asan.sh,
  frozen_candidate.sha256,frozen_candidate_paths.txt}`
- Historical lifts (active M7 messages/outcomes, assertion strength preserved):
  `test/v3/xi_ssa_m3_diff.lua`, `xi_ssa_m4_diff.lua`, `xi_ssa_m5_diff.lua`,
  `xi_ssa_m6_diff.lua`.
- Shared combined-tree counts pre-set for full M7 tree: 64 scripts / 18 xi /
  quick 62 / default 64x2=128 / ASan selector 65x2=130; `doc_check.sh` passes
  with prep-only manifest-pending exemption.

## Final verification (to be completed after frozen candidate merge)

`STATUS=PENDING_FROZEN_CANDIDATE`.
