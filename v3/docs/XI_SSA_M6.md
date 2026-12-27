# XI-SSA M6: raw table stores in effect-safe XI loop traces

## Status and non-claims

M6 is the W2 implementation slice on branch `v3/x64-m6` (base
`44839d58d8d644355ab3d70155ec5b1a0aa6fd6a`, after the `d8a7880a` W1b merge
and C1 documentation commit), extending the opt-in
`xi.jit.compile(fn)` XI-to-trace bridge from M5 branch/PHI scalar control flow
to **body-only raw table stores** to outside-loop table bases. This document is
the implementation design note, not an independent verification proof and not
a performance/fallback-reduction claim. The independent verifier owns
`test/v3/xi_ssa_m6_diff.lua`, `v3/verify_m6/`, and `v3/docs/XI_SSA_M6_PROOF.md`
(W3 work); W2 does not self-certify.

M6 keeps `LXIR_VERSION=4`, `XIB1` format 2, the M2 interpreter semantics in
`lj_xi.c`, `lj_record.c`, `lj_trace.c`, and the serializer unchanged. It adds
no new serialized opcode/field/layout: `XI_OP_TSETV/TSETS/TSETB` and the loop
flags already existed. Eligibility remains a transient non-serialized flag,
and a transient `XI_F_M6_PARAM_STORE` bit is never serialized and is validated
by recomputation on lower/preload. M6 is not full LuaJIT 3.0, not a unified VM,
not a new table implementation, not zero-warmup/zero-bytecode execution, and
makes no performance claim. Validation for this candidate is remote x64 Linux
only; arm64/rv64 runtime behavior is unverified here.

## Accepted shape

M6 accepts the M5 closed single natural loop with acyclic interior body CFG
(branch diamonds, scalar PHIs, short-circuit conditions, M4 read-only loads)
plus body-only raw stores:

- outside-loop raw table bases from a parameter with verified `XI_PREQ_TAB`
  guard metadata, or a local `TNEW`/`TDUP` constructed before the loop and
  propagated only through outside-loop `MOV`/PHI aliases; distinct local
  allocations are tracked as non-aliasing;
- body instructions `TSETV` (dynamic numeric header-PHI/outside scalar key),
  `TSETS` (constant string prototype key), and `TSETB` (0..255 byte key);
- store values are M5 numeric/boolean scalars or `true`/`false`/`nil`
  constants/PHI/MOV/NOT; no table/string/function values;
- read-modify-write and immediate readback through the official read path;
  local or parameter tables may be returned after the loop;
- outside-loop table parameters remain supported as M4/M5 bases, and a raw
  table parameter with a non-null metatable is never traced raw.

Unsupported/exotic shapes are rejected cleanly with the M6 message rather than
widening scope: calls, body allocations, table bases/PHIs in the loop, loaded
table bases, dynamic key expressions, local string/bool/nil keys, table/string
store values, loaded-result equality/carried/bases, nested/multiple loops,
returns in the loop, outside-loop stores/reads, and compound short-circuit
headers combined with stores (for example `header_short_circuit_store` is a
clean `XI IR is not eligible for M6 table-store loop JIT` rejection). `CAT`,
`LEN`, numeric `for`, globals/upvalues and FFI/child protos keep their earlier
lowerer/verifier rejections. `mixed_workload` remains rejected before
eligibility (not an M6 rejection-reason change).

## Effect-safety contract and official paths

The pre-registered gate is `v3/bench/table_store_loop.lua`: smoke `n=1000`
checksum `49906`, bench `n=200000` checksum `9999864`. With the default JIT the
XI path must accept, build an attached loop-linked root trace, and record
`trace_built=1`, `trace_aborts=0`, one `BC_LOOP(85)->BC_JLOOP(87)` patch; with
`-joff` it accepts compile with no trace, unchanged bytecode/dump, and exact
checksums. A clean no-trace result alone is insufficient for the gate.

The builder in `src/lj_xi_jit.c` emits only official recorder IR/snapshots:

- typed `SLOAD`/parameter guards run before any body effect; table accesses
  emit an official metatable-null `FLOAD`/guard and a source-PC snapshot;
- stores call official `lj_record_idx(J, &RecordIndex)` with `idxchain=0`
  after the builder's base/key/value and metatable guards, so official
  `IR_ASTORE`/`IR_HSTORE`/`IR_NEWREF`/`IR_TBAR`, array/hash/key guards,
  old-value guards, growth (`lj_tab_newkey`/official growth), OOM propagation,
  GC barriers, and `__newindex` fallback remain the only implementation;
- every guard exit uses a real original-bytecode source PC, never the patched
  `BC_JLOOP`/loop PC; pre-store exits resume at/before the store only before
  any effect, while any post-store guard snapshot must target a strictly later
  source PC than the completed store (`pc > last_effect_pc`);
- `xi_snap_at` avoids snapshot merging hiding distinct PCs when needed; the
  loop-stop snapshot uses the original entry PC for the next iteration;
- any `lj_trace_err` aborts without partial mcode or store/growth/barrier
  effects; official trace-exit/snapshot restore resumes the original bytecode
  with real heap state, so completed stores persist and are never replayed by
  a whole-call restart or M2 fallback;
- pending store-to-load forwarding is used only inside the builder to model
  same-iteration readback before recorded stores execute concretely: exact
  symbolic base+key forwards, distinct local allocations skip, the same
  concrete table under different symbolic bases gets a runtime table-identity
  guard, dynamic/possibly aliasing keys block forwarding and fall back
  cleanly. Pending state is cleared before the header path so cross-iteration
  read-modify-write reads runtime table state through official paths.

The lowerer/verifier in `src/lj_xi_lower.c` validates store metadata/operands,
outside-loop table provenance (`PARAM` with `XI_PREQ_TAB` or `TNEW`/`TDUP`
through outside `MOV`/PHI), key/value restrictions, static post-effect
source-PC forward ordering, and parameter-requirement exactness. A build with
`LUAJIT_ENABLE_TABLE_BUMP` is explicitly rejected for M6 stores because its
recording-time bytecode-mutation retry path is outside the effect/snapshot
contract; the default x64 build has table bump disabled.

Official optimizer/assembler interactions were audited: `lj_opt_fold.c`
`TBAR`/`OBAR`/`TNEW` barrier folding, `lj_opt_mem.c` alias/forwarding/DSE
paths, `lj_snap.c` snapshot merging, `lj_asm_x86.h` `asm_ahustore`/`asm_tbar`,
and `vm_x64.dasc` TSETV/TSETS/TSETB plus `lj_meta_tset` semantics. M6 does not
add a table rename/allocation fast path or bypass official barriers.

## API and active rejection messages

`xi.jit.compile(fn)`, `xi.jit.stats()`, and `statsreset()` keep their shape
(`compile_attempts`, `compile_rejections`, `trace_built`, `trace_aborts`).
The active M6 messages are:

- non-Lua/absent argument: `expected a Lua function`;
- `PROTO_VARARG`/`PROTO_CHILD`/`PROTO_FFI` or a build without JIT:
  `prototype has unsupported flags for M6 JIT` / `JIT compiler not available`;
- lowerer/verifier failure: the specific lowerer/verifier error (for example
  `table store base is not a local table`);
- verified IR outside the closed M6 shape:
  `XI IR is not eligible for M6 table-store loop JIT`.

M3/M4/M5 implementation-owned tests and docs were synchronized to these active
messages and lifted store shapes; verifier-owned historical diffs/proofs
(`test/v3/xi_ssa_m3_diff.lua`, `xi_ssa_m4_diff.lua`, `xi_ssa_m5_diff.lua`,
`*_PROOF.md`, `v3/verify_*`) remain untouched for W3 to lift independently.

## Implementation tests and validation evidence

`test/v3/xi_ssa_m6.lua` covers the API/selftest/stats isolation, the
pre-registered gate (`n=0,1,2,100,1000` plus `200000`, exact checksums, loop
trace/patch/dump evidence), accepted local/parameter/TDUP stores, TSETV/TSETS/
TSETB, bool/nil/string keys, branches and outside-loop table PHIs/MOV aliases,
immediate forwarding, preinitialized RMW, aliases/multi tables, sparse hash
growth, runtime key/bad-base errors, initial/late metatable `__newindex`
semantics, allocator-limit OOM with partial stores and no replay, aggressive
GC/weak tables with string-key survival, line hooks on post-store exits,
flush/off/on lifecycle, serialization/preload metadata and negative mutations,
a rejected-shape matrix with exact M6 messages/stats/bytecode isolation, and
seeded differential fuzzing. Tests isolate the global hashed hotcount table
test-side via an engine off/on transition, as in M5, and use a wrapper-only
trigger window with fresh arguments before the differential warm pair so
helper/oracle loops cannot keep the 64-slot hashed hotcounter occupied or
reset; deterministic shapes must build loop-linked traces with zero abort, and
only explicitly dynamic bool-toggle and nil-read-error shapes accept counted
clean no-trace abort.

W2 validation records (logs under `/workspace/luajit3/coord/x64/m6_impl_logs/`
and summary in `/workspace/luajit3/coord/x64/m6_impl.md`) must be read on the
frozen candidate; this note does not claim independent verification or
lead final benchmark acceptance. Historical verifier-owned M3/M4/M5 diff
failures from old messages/old reject entries are expected until W3 updates
them.
