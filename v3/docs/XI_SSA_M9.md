# XI-SSA M9: bounded #4 body-local TNEW fixed-array raw-access loop JIT

Status: W2 implementation document for the frozen M9 candidate on branch
`v3/x64-m9` (base integration tree `fc35335e1737dede025a9a77ef3993459f2ebd27`).
This is a W2 implementation/non-proof document; independent W3 verification
and lead acceptance are separate. It records the approved slice, measured
pre-S2 probe and gate evidence, implementation boundaries, tests, and explicit
non-claims.

## 1. Approved scope

Lead plan `/workspace/luajit3/coord/x64/m9_plan.md` section 8 approved only the
bounded candidate #4 slice:

- One straight-line loop body with exactly one body-local `TNEW` allocation of
  a fresh plain array table (`hbits == 0`, `asize` in `1..0x801`), no body
  branches/PHIs for table values, and no allocation outside the loop body.
- Fixed in-capacity numeric array keys only: `TSETB`/`TGETB` byte immediates in
  `1..0xff` and strictly below `asize`; constant numeric-key `TSETV`/`TGETV`
  integral keys `1.0 <= key < asize`. No hash-part, string, dynamic/possibly
  aliasing, non-integral, zero/negative, or out-of-capacity keys.
- Raw accesses operate only on that fresh `TNEW` base in source-PC order after
  the `TNEW` PC. Every fixed-array read must be supplied by a preceding
  same-key store in the straight-line body; pending store forwarding supplies
  the value. Untouched halo/nil fields are not read.
- No table escape (return, parameter/global/userdata store, table-valued store,
  table PHI, nested table, metatable/weak/finalizer exposure), no `TDUP` in the
  body, no calls, upvalues, strings, coercions, barriers, FFI, coroutines,
  varargs, child protos, or side traces.
- The implementation uses the official `IR_TNEW` allocation emitter and the
  official `lj_record_idx`/`IR_AREF`/`IR_ASTORE` recorder path, with snapshots,
  optimizer, assembler, and loop linking unchanged. Only `src/lj_xi_lower.c`
  and `src/lj_xi_jit.c` changed; `src/lj_xi.h`, `src/lj_xi.c`, serializer,
  recorder/trace/snap/opt/asm/GC/VM/parser/headers and Makefiles are
  byte-identical to base `fc35335e`.
- Unchanged `LXIR_VERSION=4`, `XIB1` format 2, loop flags, serialized fields,
  opcodes, and serializer format. No new serialized/transient flag, opcode, or
  message was added. The existing rejection literal is retained:
  `XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT`, as
  is `prototype has unsupported flags for M8 JIT`. M9 tests/docs use them as
  retained legacy literals, not as evidence of M8-only scope.
- Default LuaJIT execution, default JIT behavior, and `-joff` behavior are
  unchanged; M9 is opt-in through `xi.jit.compile` on the qualified shape.
  M2 execution for the unchanged workload remains zero-fallback, and prior
  M5/M6/M7/M8 shapes and gate values remain preserved.
- x64-only remote evidence, matching `coord/x64/m9_plan.md`; no ARM64/RV64,
  selfhost, Platform B-C, default-promotion, unified-IR/VM, or complete
  LuaJIT 3.0 claim.

## 2. Mandatory pre-S2 probe and stop-condition result

The pre-S2 probe in `coord/x64/m9_impl_logs/003_pre_s2_probe_default.log` and
`004_pre_s2_probe_joff.log` exercised unchanged
`v3/bench/table_alloc_loop.lua` (SHA-256
`11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`, not
modified) and passed in both modes (`PROBE_DONE`, `PROBE_RC=0`).
`001_baseline_capture.log` captured unchanged bytecode/LXIR, and
`002_pre_s2_probe_build.log` recorded the clean pre-S2 build (0 warnings/errors,
`LuaJIT 2.1.1798374001`).

Baseline LXIR shape from `001_baseline_capture.log` and
`008_gate_diag.log`:

- `blob_len=1381`, `nb=5`, `ni=23`, `nphi=5`, `nphiargs=10`, `npreds=5`,
  `nconsts=6`, `ndefs=21`, `nloops=1`.
- `TNEW` instruction: `def=12`, raw `imm=3`, source PC `6`, `asize=3`,
  `hbits=0`; two `TSETB` stores at PCs `7,9` and two `TGETB` reads at PCs
  `10,12`; loop `header=2`, `latch=4`, `loop_pc=5`, `entry_pc=6`, flags=1
  (`XI_LOOP_SIMPLE`).
- The lowerer emits the dead frame-slot header PHI with latch argument equal
  to the fresh TNEW def (slot 3, PHI 2 args `6,12`; header predecessors `1,4`,
  latch index 1). M9 tolerates only this exact single non-escaping header-PHI
  shape (`phi_tnew <= 1`, matching slot/predecessor/latch index); any general
  table/alloc PHI is rejected.

The pre-S2 probe specifically confirmed the allowed recording-only concrete
shadow table construction, rooting, official `IR_TNEW`/`lj_record_idx`
emission, snapshots, guard exits, and abort cleanup:

- `JIT_COMPILE ok=true err=nil`, `attempts=1 rejections=0 built=0 aborts=0`.
- Default warm calls reached exact checksums at `n=0/1/2/100/101/102/1000`
  (`0/3/9/1501500/15453/15759/1501500`) and `n=200000` (`299580`); `M2_RESULT`
  `1501500` with M2 zero fallback/midfallback/deopt and `executed=1`,
  `xi_insns=19016` at `n=1000` and `3800016` at `n=200000`.
- One loop-linked root trace (`trace=1`, `linktype=loop`, `link=1`,
  `nins=32`, `nexit=10`, `mcode_bytes=410`, `nk=12`, `nsnap=10`) with no side
  trace (`trace_built=1`, `trace_aborts=0`, default-JIT `aborted=0`,
  `blacklisted=0`, `penalties=0`).
- Debug line hook forced post-allocation/store exits: `ok1=true v1=45`,
  `ok2=true v2=45`, `lines=13`, no new trace/abort. Forced GC kept exact
  checksums and trace; flush/rebuild produced fresh trace `tr=2` with exact
  `1501500`. Weak-table/finalizer checks saw no escaped fresh table or retained
  proxy.
- Allocator-limit abort budgets `1024/2048/4096/8192/16384` all returned
  `not enough memory` cleanly, with post-abort fresh calls exact (`post_ok=true
  post_v=1288`), complete shadow cleanup, and `ABORT_POST_FRESH ok=true
  trace=8`. The probe's exact budget rows recorded `aborts_delta=3` at 4096
  and `aborts_delta=2 built_delta=1 trace=7` at 16384; all other budgets
  recorded zero trace-built delta. The fresh post-abort fixture successfully
  built and ran an independent trace.
- `METADATA blob_same=true dump_same=true` (the LXIR blob and `string.dump`
  stay unchanged under accepted compile/trace while bytecode is patched at
  loop PC 5 from `BC_LOOP` 85 to `BC_JLOOP` 87).
- `-joff` evidence (`004_pre_s2_probe_joff.log`): same accepted compile,
  `attempts=1 rejections=0 built=0 aborts=0`, `JIT_OFF accepted_no_trace`,
  `trace=0`, `M2_RESULT 1501500`, metadata stable.

Stop-condition result: the recording-only shadow is allocated only through the
official allocator (`lj_tab_new1`), rooted at `L->top` during recording, has no
live-stack/user-semantic/weak-table/finalizer/Lua-observable effect, and is
released/cleaned on every normal and abort exit, including the error-object
stack shape. The mandatory pre-S2 stop condition therefore did **not** trigger;
the probe passed in default and `-joff` modes.

## 3. Recording shadow, guards, snapshots, and cleanup

- `src/lj_xi_jit.c` adds a scratch `XICleanup` block (`magic=0x4d39434c`,
  active root flag, saved stack offset) inside the existing trace scratch
  allocation. `xi_shadow_create` reserves stack space (`L->top + 2 <=
  maxstack`), calls `lj_tab_new1(L, asize | (hbits << 24))` with validated
  `hbits=0`/`asize`, roots it at `L->top`, and records the stack offset.
- Store/read paths use the rooted shadow `GCtab` as the concrete table passed
  to official `lj_record_idx` only for the fresh TNEW def. They skip the
  one-time metatable-null guard for that fresh, unescaped table because it
  cannot have a Lua-visible metatable. The emitted trace uses official
  `IR_TNEW`, table-array `IR_FLOAD`, raw fixed-index `IR_AREF`/`IR_ASTORE`
  (with `IR_ALOAD` count zero because reads are forwarded), and official
  optimizer/assembler/snapshot paths; no custom mcode, allocator, recorder, or
  bytecode patch exists.
- `xi_emit_data` validates the TNEW is the single body-local TNEW, its source
  PC follows entry and prior effects, and its def belongs to the loop latch
  body. It emits the official TNEW with source-PC snapshot captured before the
  allocation effect. Every read/store emits an exact source-PC snapshot;
  guard-before-effect and post-effect source-PC ordering prevent replay or
  duplicate effects. Pending forwarding is limited to preceding same-base
  stores with provably equal keys (including constant numeric keys with
  differing KINT/KNUM TRef encodings); otherwise a same-table possible alias
  is rejected.
- `xi_shadow_release` clears the root before the loop snapshot/stop on normal
  completion. `xi_shadow_cleanup` runs from `lj_xi_jit_trace_aborted` and from
  scratch free on every exit: normal root removal, error-object-at-root
  preservation for `trace_abort`, and error-object-above-root compaction that
  restores the pre-shadow top. The OOM/abort probe exercised cleanup across
  budgets and post-abort fresh calls.

## 4. Measured gate trace, IR, snapshots, and exact values

From the pre-S2 gate diagnostic `008_gate_diag.log` (fresh clean build
`LuaJIT 2.1.1798374001`) and confirmed by the candidate test:

- Compile: `GATE COMPILE ok=true err=nil`; compile stats
  `attempts=1 rejections=0 built=0 aborts=0`; metadata `dump_same=true
  blob_same=true`; stats after trace `built=1 aborts=0`.
- Trace: `tr=1`, `link=1`, `linktype=loop`, `nins=32`, `nk=12`, `nexit=10`,
  `nsnap=10`, `mcode_bytes=410`, `patch_count=1`, `patch_pc=5`,
  `patch_old=0xffffffff800a0355` (`BC_LOOP` opcode 85),
  `patch_new=0x10357` (`BC_JLOOP` opcode 87), warm trigger count 12.
- Exact official trace op histogram:
  `2:2, 17:1, 19:5, 20:1, 41:8, 56:4, 69:2, 71:3, 74:4, 81:2`.
  Thus `IR_LOOP=1`, `IR_PHI=5`, `IR_RENAME=1`, `IR_SLOAD=3`, `IR_ADD=8`,
  `IR_LE=2`, `IR_AREF=4`, `IR_FLOAD=2`, `IR_ASTORE=4`, `IR_TNEW=2`,
  `IR_ALOAD=0`; no `IR_TDUP`, hash loads/stores, barriers, calls, strings,
  coercion, or frame IR. The two official `IR_FLOAD(69)` table-array loads and
  two `IR_TNEW` nodes come from unchanged `lj_record_idx` plus the official
  loop optimizer's pre-roll/unroll duplication of the body TNEW; both remain
  official and checked by the trace audit.
- Snapshot rows (`sn:ref:pos`): `0:1:6`, `1:4:6`, `2:5:7`, `3:9:9`,
  `4:11:10`, `5:12:12`, `6:14:16`, `7:15:6`, `8:16:6`, `9:26:16`.
  Snapshot PC counts are `6:4, 7:1, 9:1, 10:1, 12:1, 16:2`; there is no
  snapshot at patched loop PC 5. Post-TNEW snapshots advance to PCs later than
  the TNEW source PC, capture the fresh table in the slot map, and each
  post-TNEW guard exit uses a strictly later source-PC snapshot.
- Gate values for the verifier-owned freeze handshake (schema
  `m9-gate-values-v1`, workload `table_alloc_loop`):
  `loop_patch_pc=5`, `tnew_pc=6`, `store_pcs=7,9`, `read_pcs=10,12`,
  `loop_entry_pc=6`, `ir_instructions=32`, `ir_nk=12`, `mcode_bytes=410`,
  `exit_count=10`, `snapshot_count=10`, `ir_loop=1`, `ir_phi=5`,
  `ir_tnew=2`, `ir_aref=4`, `ir_aload=0`, `ir_astore=4`. These are measured
  values only; W2 does not edit verifier-owned
  `v3/verify_m9/gate_values.txt`, which remains for the W3 freeze handshake.
- Gate checksums on unchanged workload: `n=0/1/2/100/101/102/1000/200000 ->
  0/3/9/15150/15453/15759/1501500/299580`; `n=200000` expected formula
  `299580`. M2 remains `compiled=1 rejected=0 fallbacks=0 midfallbacks=0
  deopts=0 executed=1` with `xi_insns=19016` at `n=1000` and `3800016` at
  `n=200000` (fresh wrappers; the probe's reused-wrapper aggregate in `008`
  was `e=3 ins=3819048`). The M8 tracked effect-replay reproducer remains
  entry-only fallback with exact `410`/`1,1,1,1,1` table and zero XI effects.
- Accepted fixed-array shape diagnostics (`009_shapes_diag.log`): baseline,
  three-read reorder, same-key rewrite, constant V-key, and KSHORT mixed
  V/B forms compile and trace with exact results; `v_constructor` (hash
  hbits), empty/hash/TDUP/nested/escape/branch/multi-TNEW/untouched-nil/
  param-store/M6-TNEW-store shapes reject with the retained M8 eligibility
  literal, and string coercion is rejected by the verifier with
  `XI verify failed: bad arithmetic operand type`; no trace/abort is created.

## 5. Tests, documentation, and local candidate evidence

- Candidate-owned test: `test/v3/xi_ssa_m9.lua`. It covers the exact baseline
  blob/loop/TNEW metadata, M2 zero-fallback gate and points, preload positive
  roundtrip, accepted fixed-array variants, exact gate trace/IR/mcode/snapshot/
  patch audit (including official FLOAD handling and fresh-table snapshot
  presence), guard exits/line hooks/forced GC/weak/finalizer probes, flush/
  rebuild determinism, allocator-limit abort cleanup with fresh post-abort
  trace, negative shape fixtures with retained literal and M2 observable
  parity, the M8 revision-2 entry-safety reproducer, M5-M8 regression
  checksums/traces, honest `string_ops_loop`/`mixed_workload` and vararg
  rejects, malformed-CRC/length/forged metadata preload negatives, and seeded
  differential checks. It is designed to run in default and `-joff` modes with
  identical deterministic stdout `PASS xi_ssa_m9`; W2 candidate-only logs are
  in `coord/x64/m9_impl_logs/`.
- Candidate-only tree counts after adding this document and test:
  **67 scripts / xi 21 / quick 65 / default 134 / ASan 68 files x2 = 136**
  (the W3 combined verifier tree target is 68 / 22 / 66 / 136 / 69 x2 = 138;
  W3-owned `xi_ssa_m9_diff.lua`/`XI_SSA_M9_PROOF.md` are not in this candidate
  tree and were not edited by W2). Shared docs were updated to these
  candidate-only counts; historical M8 combined counts (66/20/64/132/67 x2)
  are retained as historical snapshots.
- `doc_check.sh` candidate-only run and final remote clean build/test logs are
  recorded in `coord/x64/m9_impl_logs/` and summarized in
  `coord/x64/m9_impl.md`; W2 does not claim independent W3 verification.

## 6. Known verification notes and limits/non-claims

- Official trace note for verifier prep: the accepted trace contains two
  official `IR_FLOAD(69)` table-array loads (`FLOAD` type 9) emitted by
  unchanged `lj_record_idx`, alongside `IR_AREF(56)` and `IR_ASTORE(74)`, and
  `IR_ALOAD(66)` count zero due to pending forwarding. W3's verifier-owned
  trace allowlist/probe must account for these official FLOAD/zero-ALOAD
  values during the freeze handshake; W2 did not modify verifier files. The
  verifier-owned `gate_values.txt` remains pending for W3 to freeze exact
  measured values listed above.
- W3 verifier prep snapshot note: the prepared `v3/verify_m9/trace_audit.lua`
  (commit `c057cdfe`, not edited by W2) additionally treats any snapshot with
  `ref > first_TNEW_IR` and `pos <= tnew_pc` as a post-allocation snapshot
  failure. The measured official loop trace contains two `TNEW` nodes from the
  optimizer's pre-roll/unroll duplication, with loop-entry snapshots
  `sn=7:r15:p6` and `sn=8:r16:p6` for the duplicated loop body; the actual
  guard-exit snapshots after allocation advance to PCs 7/9/10/12/16/16, and no
  snapshot is placed at patched loop PC 5. W3 owns reconciliation of that
  generic check with the official duplicated-body snapshot shape; W2 keeps the
  measured trace/snapshot values unchanged and does not edit verifier files.
- Candidate test lift note: `test/v3/xi_ssa_m6.lua`, `xi_ssa_m7.lua`, and
  `xi_ssa_m8.lua` were narrowly updated only for `table_alloc_loop` moving
  from historical eligibility reject to accepted bounded M9 compile and M8's
  `outer_alloc_only` fixture (`{i}[1]`, a valid body-local TNEW fixed-array
  store/read shape) moving from M8 reject to accepted M9 compile, retaining
  their bytecode/dump/blob/stats checks and all other rejects. `doc_check.sh`
  records those M8 candidate test hashes as superseded only while the M9
  candidate doc/test exist, so W3's M9 manifest reconciles them without
  weakening M8 historical proofs or other M8 manifest entries. W3-owned
  `test/v3/xi_ssa_m7_diff.lua` was not edited and still contains its historical
  `table_alloc_loop` reject assertion pending W3's independent M9 lift.
- Non-claims: M9 does not implement general #2 call frames/whole-call
  deoptimization or effectful call fallback, does not implement general
  allocation/escape/GC-barrier/weak/metatable allocation handling, does not
  implement #5 string `CAT`/`LEN`, string keys/values, coercion combinations,
  dynamic/hash/out-of-capacity keys, `TDUP`, side traces, or default
  promotion. It does not claim performance/speedup, a unified IR/VM/JIT
  replacement, `dasc` retirement, default C4/C5 change, ARM64/RV64 runtime,
  selfhost/Platform B-C extension, or a complete/full LuaJIT 3.0
  implementation. All accepted shapes remain opt-in x64-only closed slices;
  rejected shapes stay on unchanged default/M2/fallback behavior.
