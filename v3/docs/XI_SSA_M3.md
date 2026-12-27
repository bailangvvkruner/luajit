# XI-SSA M3: v4 metadata and XI-built numeric-loop root traces

> M6 implementation candidate note: on the `v3/x64-m6` W2 branch the active
> rejection strings are lifted to M6 (`XI IR is not eligible for M6
> table-store loop JIT` / `prototype has unsupported flags for M6 JIT`) and
> M6 accepts the M5 branch/PHI scalar loop surface plus body-only raw table
> stores to outside-loop bases; see [`XI_SSA_M6.md`](XI_SSA_M6.md). This
> document records the historical M3/M4 slice and its verifier artifacts
> (M5 history in [`XI_SSA_M5.md`](XI_SSA_M5.md)).

> **Current-tree note (M4 supersedes the M3 gate/consumer):** M3 remains the
> v4 metadata and opt-in JIT API baseline. The current tree's M4 slice extends
> the same verified v4 sidecar and consumer with read-only raw table loads in
> closed numeric loops and updates the rejection messages to
> `prototype has unsupported flags for M4 JIT` /
> `XI IR is not eligible for M4 numeric/table loop JIT`; see
> [`XI_SSA_M4.md`](XI_SSA_M4.md). M3's closed numeric-only eligibility and
> trace mapping below are the historical baseline; the verifier-owned
> `XI_SSA_M3_PROOF.md`/`test/v3/xi_ssa_m3_diff.lua` artifacts are preserved
> unchanged and retain historical M3 rejection-message assertions. The M3
> implementation test `test/v3/xi_ssa_m3.lua` is updated for the current
> messages.

## Scope and non-claims

M3 is the first slice of the XI-SSA sidecar that is consumed directly by the
official LuaJIT trace JIT. It adds verified v4 def→slot and loop metadata, an
opt-in `xi.jit.compile(fn)` API, and a narrow XI→trace-IR builder for a
**closed numeric-loop shape**. The builder runs inside the standard trace
state machine at root hotloop setup, uses the real loop frame, and delegates
optimization, register allocation, mcode emission, exits and bytecode patching
to the existing JIT pipeline.

This is **not full LuaJIT 3.0**, **not a new VM or a replacement of the trace
JIT**, and **not** a claim that XI-SSA and trace IR are one identical in-memory
IR. It is **not** zero-bytecode execution, **not** no-warmup execution, and
**not** a performance claim. It does **not** support tables, strings,
upvalues, calls, allocations, multi-returns, metamethods, branches, side exits
or side traces inside generated traces; those remain on the M2 sidecar
interpreter or original bytecode. It is **not** serialized XI IR and does not
remove `dasc`, `selfhost`, the bytecode VM or any existing JIT fallback.
Initial validation is on **remote x64 Linux only**; arm64/rv64 runtime behavior
was unverified at that time. A later ARM64 QEMU validation branch
(`v3/qemu-arm64-runtime`, base `9990ca23`) passes M3 differential 918 checks in
both modes under QEMU user-mode (see `ARM64_QEMU_VALIDATION.md`); RV64 remains
unverified.

## API and statistics

- `xi.jit.compile(fn)` returns a C wrapper closure on success, or `nil, err` on
  rejection. The wrapper captures the original Lua closure and delegates to it
  exactly like the M2 fallback path, so results and error messages are
  differential by construction. `jit.xi.jit` exposes the same table.
- Static eligibility is checked against the verified v4 sidecar. Rejections
  leave bytecode, `string.dump` output, M2 `xi.stats()`, and any existing
  sidecar untouched and do not attach a JIT flag:
  - non-Lua/absent argument: `expected a Lua function`;
  - `PROTO_VARARG`/`PROTO_CHILD`/`PROTO_FFI`, or a build without JIT:
    `prototype has unsupported flags for M4 JIT` / `JIT compiler not available`;
  - lowerer/verifier failure: lowerer/verifier error;
  - verified IR outside the closed current M4 shape:
    `XI IR is not eligible for M4 numeric/table loop JIT`.
- For an accepted proto, compiling flushes any previous trace for the proto and
  the original loop's `BC_LOOP` warms up normally. With JIT enabled, the root
  loop trace is built from verified XI IR at the hot `BC_LOOP`; subsequent
  iterations execute the patched `BC_JLOOP` mcode. With `-joff`, `jit.off(fn)`,
  `PROTO_NOJIT`, or a trace abort, the original bytecode continues unchanged.
- `xi.jit.stats()` has separate counters: `compile_attempts`,
  `compile_rejections`, `trace_built`, `trace_aborts`. `xi.jit.statsreset()`
  resets them. M2 `xi.stats()` counters are untouched by JIT compilation and
  wrapper calls.
- Side traces are disabled for marked protos in M3, so observed root traces are
  XI-built and guard exits never spawn bytecode-recorded side traces.

## LXIR v4 metadata

`LXIR_VERSION` is now `4` (preload `XIB1` blob format is now `2`). Existing
arrays/ops/layout are unchanged; two packed arrays are appended after
`paramreq`, using `ndefslots`/`off_defslots` and `nloops`/`off_loops`:

```c
typedef struct XIDefSlot {  /* indexed by SSA def id */
  uint32_t slot;            /* first Lua register slot, or XI_NOSLOT for temps */
  uint32_t nslots;          /* 0, 1, or KNIL/entry-nil span */
} XIDefSlot;

typedef struct XILoop {
  uint32_t header;          /* XI header/condition block id */
  uint32_t latch;           /* XI unique latch/backedge block id */
  uint32_t loop_pc;         /* bytecode PC of BC_LOOP */
  uint32_t entry_pc;        /* bytecode PC after BC_LOOP (snapshot #0) */
  uint32_t flags;           /* XI_LOOP_SIMPLE */
} XILoop;
```

`LXIR` gains `ndefslots`, `nloops`, `off_defslots`, `off_loops`; `xi->flags`
may carry the transient verified bit `XI_F_JIT_ELIGIBLE`. The lowerer records
destination slots for definitions (including entry-nil and `KNIL` spans and
PHI slots) and computes natural loops from the CFG + bytecode. The independent
verifier recomputes expected defslots from each instruction's bytecode
destination and recomputes natural loops/`BC_LOOP` PCs from CFG + bytecode; it
validates packed metadata against those results and rejects malformed layout,
slot spans, loop header/latch/PCs, and eligibility flags. Deserialization
clears transient flags, verifies, then recomputes eligibility. `_verify_selftest`
includes the v4 loop template, M3 defslot/loop negative mutations, and the M4 known-good table-loop template plus M4 negative mutations.

## Closed numeric-loop eligibility (M3 baseline; M4 extends with read-only tables)

The verified sidecar must have exactly one natural loop whose hot bytecode
point is `BC_LOOP` and whose entry is `loop_pc + 1`, with a header block and a
single straight-line latch block:

- Header: two predecessors (preheader + latch), two successors (latch + exit),
  final comparison `EQ/NE/LT/LE/GT/GE` on numeric operands followed by
  `BRTRUE`; before the comparison, straight-line numeric condition data ops
  (`CONST` number, `MOV`, `ADD/SUB/MUL/DIV/MOD/UNM`) may appear, including
  chains of earlier header data defs. No header loop PHI is required to be
  live; dead header PHIs (e.g. loop-local temps with entry-nil) are ignored.
- Latch: one predecessor (header), one successor (header), no PHIs, final
  `BR`, and straight-line numeric data ops only. Latch data may consume header
  PHIs and latch defs, but may not consume non-PHI header data defs.
- Loop-carried live header PHIs must be numeric with numeric incoming args;
  incoming args cannot be defined in the header. Outside defs used by the loop
  must be numeric constants or have a scalar destination slot for entry SLOAD.
- Rejected examples: strings/upvalues/calls/allocations/`NOT`/boolean
  PHIs/`RETN`, branches or returns in the body, nested or multiple loops,
  short-circuit header conditions (`or`/`and` producing extra blocks), `for`
  loops, vararg/child/FFI protos. (M3 also rejected all table reads; M4 lifts
  only the closed read-only table-load shape documented in `XI_SSA_M4.md`.)
- Known shape limitation: a condition that short-circuits into multiple CFG
  blocks is rejected rather than partially traced.

## Trace IR mapping, snapshots and deopt

`lj_xi_jit.c` runs from `lj_record_setup`'s root `BC_LOOP` branch only when
`J->parent == 0`, the proto has a verified eligible v4 sidecar, and the start PC
matches `XILoop.loop_pc`. It consumes XI instructions directly (the bytecode
recorder is bypassed for that root trace) and maps:

| XI | Trace IR |
| --- | --- |
| live header PHIs / outside numeric operands | `IR_SLOAD` with numeric type and `IRSLOAD_TYPECHECK` (`lj_ir_set` + `lj_opt_fold`) |
| numeric `CONST` | `lj_ir_knum`; boolean constants use `TREF_*` (never emitted in current shape) |
| M4 table base/key/reads | see `XI_SSA_M4.md`: typed `IRT_TAB`/`IRT_NUM` SLOADs, metatable-null `FLOAD` guard, raw `RecordIndex`/`lj_record_idx` (`idxchain=0`) with table-instruction snapshots and numeric normalization |
| `MOV` | TRef rename and slot-map update |
| `ADD/SUB/MUL/DIV` | `IR_ADD/SUB/MUL/DIV` numeric |
| `MOD` | `IR_DIV` + `IR_FPMATH(FLOOR)` + `IR_MUL` + `IR_SUB` |
| `UNM` | `IR_NEG` with `LJ_KSIMD_NEG` global constant (`IR_FLOAD`) |
| header comparison | numeric ordered/unordered guard matching LuaJIT paired-JMP/NaN semantics; branch polarity is folded to the latch-vs-exit edge |
| loop-carried PHIs | update `J->base[slot]`; no direct `IR_PHI` is emitted — `lj_opt_loop` synthesizes `IR_PHI`/`IR_LOOP` |
| latch `BR` | `lj_record_stop(J, LJ_TRLINK_LOOP, traceno)` loop backedge |

Snapshots use the real frame (`J->L`, `J->baseslot = 1 + LJ_FR2`,
`J->maxslot = framesize`, `J->base` slot map). Snapshot #0 is taken at
`entry_pc` before entry SLOADs; the exit guard is taken with `J->pc` at the
computed exit PC (from the paired bytecode `JMP`), and the loop snapshot is at
`entry_pc` before `lj_record_stop`. Guard failure therefore exits through the
standard `lj_vm_exit_handler`/`lj_snap_restore` path to the exact bytecode PC
and stack slots without pointing at the patched `BC_JLOOP`; the interpreter
continues and makes progress. The trace subset is pure numeric/control with no
observable effects, so exit-to-interpreter is exact for NaN/inf/-0/div-by-zero/
modulo/error-coercion behavior; no whole-call restart is needed for JIT exits.
Compile abort/rejection never commits mcode or patches bytecode.

## Validation and tests

- The historical M3 test `test/v3/xi_ssa_m3.lua` (updated for M4 rejection messages) covers v4 selftest/verifier, API/stats isolation,
  eligibility/rejection and M2 untouched, genuine XI-built trace evidence
  (`funcinfo`, `traceinfo`, `traceir`, `tracemc`, `tracesnap`, bytecode patch
  site, `IR_LOOP`/numeric ops/PHIs), guard exits and hook/line-event resume,
  differential numeric loops (signs/zero/large/fractional/negative steps,
  `DIV/MOD/UNM`, multiple PHIs, all comparisons, header data expressions,
  extra/missing args, NaN/inf/-0, exact error strings), repeated guard exits
  with side-trace blocking, `jit.flush`/`jit.off`/`jit.on`/GC/dump/deep and
  near-limit frames, and `-joff`.
- `test/v3/xi_ssa_m3_diff.lua` is a deterministic differential harness whose
  stdout is identical under default JIT and `-joff`.  The implementation-era
  harness reported 1912 checks on the candidate; after the independent
  verification merge the committed file is the verifier-authored independent
  harness reporting 909 checks on the integrated tree (see
  `XI_SSA_M3_PROOF.md`). The independent M3 harness predates M4 and is not
  edited by M4; its old message assertions are superseded on the verifier
  branch.
- Remote validation on the x64 Docker builder (candidate `ab2999e`,
  `LuaJIT 2.1.1798345914`, `src/luajit` SHA-256
  `5426d74c66050b5fbb98404c41f682aa941d06dccfa9ba7c17555619b69a83f0`):
  clean build 0 warnings/errors; `xi_ssa_m0/m1/m2/preload/m3` default and
  `-joff` PASS; `xi_ssa_diff` 13410, `xi_ssa_m1_diff` 8442, `xi_ssa_m2_diff`
  5262, `xi_ssa_m3_diff` 1912 checks PASS in both modes with identical stdout
  SHA-256; full `test/v3/run.sh` 55 scripts x2 = 110 invocations RC=0 and quick
  (`V3_CHECK_INTERNAL_BENCH=0`) 53 x2 = 106 RC=0; matrix `pass=60 skip=3 fail=0`;
  selected ASan/UBSan `ASAN/UBSAN CHECKS PASSED` (1986 recoverable pre-existing
  UBSan diagnostics tolerated; 0 sanitizer failures/`lj_xi` findings);
  `doc_check.sh` failures=0. Local captured logs: `/tmp/xi_m3_full1.log`,
  `/tmp/xi_m3_matrix_run.log`, `/tmp/xi_m3_asan_run.log`,
  `/tmp/xi_m3_test2.log`, `/tmp/xi_m3_diff*.log`, `/tmp/xi_m3_binhash.log`.
- Independent verification (verifier branch `v3/core-xi-m3-verify`, commit
  `f1878865`, merged `860b6df`): original candidate `ea27d32` **FAIL** on two
  independent probes (forged numeric constant payload accepted by `xi.preload`;
  `xi.dump` failed after JIT patched `BC_LOOP`) plus a missing CFG
  predecessor-range bounds check in `lj_xi_verify`.  All were fixed on
  integration (`6ca03cb`/`1abda7c`/`9d866db`, `a3e7942`, `7beb287`) and
  independently re-tested on integrated tree `a616018` (epoch `1798347422`,
  `LuaJIT 2.1.1798347422`, `src/luajit` SHA-256
  `2c887b9c7e827e0c4e30f469bc12692930cbb05bc0b2daa3e5428d2144e24dda`):
  **PASS** — independent differential harness 909 checks / 0 failures in both
  modes with identical stdout; `v3/verify_m3/trace_audit.lua` 674 checks / 0
  failures; full `test/v3/run.sh` 56×2 = 112 invocations RC=0; ASan/UBSan
  selector 57 files x2 = 114 PASS (`V3_ASAN_SKIP_SELFHOST=1`); `doc_check.sh`
  failures=0.  Initial validation was x64 remote only; a later ARM64 QEMU
  branch passes M3 diff 918 checks both modes (`ARM64_QEMU_VALIDATION.md`).
  Limits remain: closed numeric-loop subset, no `LUAJIT_ENABLE_CHECKHOOK`,
  selfhost gate not independently rerun on M3 proof, trace authenticity based
  on source audit + `jit.util`, no performance/warmup/zero-bytecode claim, no
  RV64 validation.  Full record: `XI_SSA_M3_PROOF.md`,
  `/workspace/luajit3/coord/xi_m3_track.md`.
  Implementation report: `/workspace/luajit3/coord/xi_m3_impl.md`.
- Known limits: LUAJIT_ENABLE_CHECKHOOK is not integrated into the XI builder
  (default builds do not enable it); line hooks resume on guard exits but
  in-trace iterations skip line events like ordinary LuaJIT traces. Initial
  proof validated x64 remote execution; later ARM64 QEMU validation passes this
  closed numeric-loop subsystem (`ARM64_QEMU_VALIDATION.md`), while RV64 and
  new arm64-crypto baseline runtime remain unvalidated/unimplemented.
