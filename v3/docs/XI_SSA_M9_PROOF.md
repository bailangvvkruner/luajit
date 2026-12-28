# XI-SSA M9 Independent Verification Proof (PREP SCAFFOLD)

**STATUS=PREP_PENDING_CANDIDATE_FREEZE**

This is a W3 verifier-owned preparation scaffold only. It is **not** a proof of
an M9 implementation, **not** an acceptance decision, and **not** a performance
or LuaJIT 3.0 claim. At the time of preparation no M9 candidate was frozen, no
candidate SHA was verified, no implementation/test/remote/build/test command
was run, and no M9 result is asserted here. All candidate hashes, exact gate
values, candidate test counts, pre-S2 evidence, and remote logs remain
`TBD/PENDING` until W2 freezes the exact candidate and supplies the mandatory
pre-S2 probe addendum, and W3 independently verifies them after the freeze
handshake.

## Scope (lead decision `m9_plan.md` §8)

- Lead decision: `APPROVE-WITH-REVISIONS` candidate #4 only; base
  `fc35335e1737dede025a9a77ef3993459f2ebd27`; code/document merge head
  `74d3e9a4`.
- Accepted slice: unchanged `v3/bench/table_alloc_loop.lua`, body-local
  `XI_OP_TNEW` fresh table + fixed in-capacity array raw accesses
  (`XI_OP_TSETB/TGETB` or constant-numeric-key `TSETV/TGETV`) on that fresh
  table only, straight-line numeric body, read-after-preceding-store forwarding,
  no escape, no table/GC-valued stores or barriers, no body TDUP, no dynamic or
  string keys, no hash growth, no untouched-field reads, no nested table base,
  no calls/upvalues/globals/strings/coercions/metamethods/FFI/coroutines/
  varargs/child/nojit/ILOOP, no branches/PHIs with allocation, no header/nested
  allocations, no side traces. Existing M4/M5 scalar/raw-read and M6–M8
  accepted shapes remain unchanged; #2-general remains FREEZE/reject and #5
  `CAT`/`LEN` deferred.
- Format/API boundary: `LXIR_VERSION=4`, `XIB1` format 2, magic
  `0x31424958u`, only `XI_LOOP_SIMPLE=1u`/`XI_LOOP_BODY_CFG=2u`; no new
  opcode/field/serialized flag/stat counter; `XI_F_JIT_ELIGIBLE` recomputed on
  preload/lowering; default/JIT/`-joff` behavior unchanged; opt-in
  `xi.jit.compile` only; x64-only.
- Production source boundary: only `src/lj_xi_lower.c` and `src/lj_xi_jit.c`
  may differ from base. `src/lj_xi.h`, `src/lj_xi.c`, `src/lj_xi_ser.c`,
  serializer/recorder/trace/snap/sink/optimizer/assembler/GC/VM/parser/core and
  `src/Makefile.dep` must remain byte-identical to base. The exact retained M8
  active rejection literals are frozen unchanged in `src/lj_xi.c` and
  `src/lj_xi_jit.c`: `XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT`
  and `prototype has unsupported flags for M8 JIT`; no M9/stale M3–M7 literal.
- Official mechanism only: official `IR_TNEW`/`IRTG(IR_TNEW)` IR emission
  through official emitter/folder/optimizer (`lj_opt_fold`, official
  `lj_opt_sink` only if used), official table allocator
  (`lj_tab_new1`/`lj_tab_new`), official recorder `lj_record_idx`, official
  snapshots (`lj_snap_add`), official GC/root/barrier/safepoint/checkhook
  paths, standard loop stop/link and `BC_LOOP -> BC_JLOOP` patch machinery. No
  private allocator/emitter/snapshot/scalar-pass/bytecode patch.

## Mandatory pre-S2 probe handshake (must pass before any remote build/test)

W3 requires normalized evidence satisfying `v3/verify_m9/pre_s2_probe_audit.sh`
and an independent rerun via `v3/verify_m9/pre_s2_evidence.lua` against the
frozen candidate binary:

- unchanged `table_alloc_loop` bytecode/LXIR confirms a body-local `TNEW` plus
  fixed in-capacity array stores/reads (no TDUP/dynamic/string/hash/call/escape/
  branch/PHI), else W2 must stop for plan revision and must not widen;
- recording-only concrete shadow table is created via the official table
  allocator, rooted GC-safely during recording, causes no live-stack mutation
  visible to user code/recorder semantics, no Lua/weak-table/finalizer/GC
  observable effect, and is cleaned/restored on every exit/abort with no
  stale root/object;
- forced-GC and abort probes pass; guard-exit materialization is exactly once
  with no duplicate allocation/store and no replay;
- exact source-PC snapshots at TNEW/store/forwarded-read/loop-entry source PCs,
  no snapshot at patched loop PC, and exact frozen IR/mcode/exit/snapshot/
  loop-patch values (all currently `TBD/needs lead approval`, frozen by W2 in
  `gate_values.txt`/pre-S2 addendum before S2 results, never invented);
- W2 stops with `BLOCKED` for a plan revision if any probe condition cannot be
  proven within the allowed source boundary.

## Frozen gate summary (all values EXPECTED until probe freeze)

- Unchanged workloads/driver/schema/`x64_perf.sh`/bench files (bench
  `v3/bench/table_alloc_loop.lua` SHA-256
  `11ad5d090a98f28ff2dd188270a7ef32e6338fb25faa0eb8184ff7554b69820e`).
- `table_alloc_loop`: smoke `1000/1501500`, timing `200000/299580`; M2 both
  modes zero fallback/mid/deopt `executed=1`, `xi_insns=19016/3800016`; XI JIT
  `.jit` `compile_attempts=1 rejections=0 trace_built=1 trace_aborts=0
  links_loop=1 links_total=1 trace_count=1`, exact IR/mcode/exit/snapshot/patch
  PC values frozen by pre-S2 probe; `-joff` accepted compile, zero trace/links/
  IR/mcode; one loop-linked root trace, exactly one `BC_LOOP->BC_JLOOP` patch,
  no snapshot at patched loop PC, no side traces/abort/blacklist/penalty.
- Source-PC/no-replay order: snapshot at TNEW before effect, store/forwarded
  read snapshots preserving exact PCs, post-effect guards strictly later than
  TNEW/store PCs, allocated table represented in snapshot slot maps at
  post-allocation exits, materialized once on guard exit; forced deopt/GC/weak
  probes must show exact original semantics with no duplicate effect.
- M5–M8 regressions: `call_helper_loop` `46686/23316951`, M2
  `26015/13000015`, XI `ir=41/mcode=368/links_loop=1/trace_count=1`;
  `table_store_loop` `49906/9999864`, M2 `16016/3200016`, XI
  `ir=37/mcode=313/links_loop=1/trace_count=1`; `fallback_coercion`
  `500500/249125`, M2 `10015/5000015`, XI `ir=29/mcode=401/links_loop=1/
  trace_count=1`; `numeric_loop` `1498497/992237507`, M2 `15015/75000015`,
  `ir=27/mcode=205`; `table_read_loop` `1001000/993000`, M2 `10015/10000015`,
  `ir=27/mcode=260`; `branch_phi_loop` `1502500/2489500`, M2
  `21016/21000016`, `ir=21/mcode=180`; `string_ops_loop` `4893/688895` and
  `mixed_workload` `10072/5252381` remain honest lowerer rejects. M8 revision-1
  fail-closed effect-replay reproducer and revision-2 entry-safety fixtures
  must remain PASS.
- Negative/mutation/preload gates: escape (return/param/outside/field/call/
  upvalue/global/table base-key/weak table), body TDUP, dynamic/string/hash
  keys, read without preceding store, untouched field, nested table base,
  branch/PHI/header/nested-loop allocations, table/GC-valued stores,
  calls/upvalues/globals/strings/coercion/mixed/M6–M8 combinations,
  metatables/`__newindex`/`__index`/`__len`, weak tables, FFI/coroutines/
  varargs/child/nojit/ILOOP; forged/preloaded sidecars with bad TNEW
  sizes/provenance/escape/PHI/slot/loop metadata or noneligible `flags==0` must
  reject/fallback pre-effect with exact active message, unchanged blob, no XI
  trace/effect.
- Sanitizer/checkhook/stress/determinism/docs/cleanup: clean x64 build under
  approved builder/lock/timeout only; 0 warnings/errors/rolling; ASan/UBSan 0
  ASan/LSan failures with recoverable UBSan reported transparently; checkhook
  independent build + probes; fresh-process stress at least 300 default + 50
  `-joff` for candidate test (W3 pre-registers 300/50, M9 diff 100/20, M3–M8
  diffs 50/10, M9 trace audit 50, IR audit 30, historical audits) with identical
  stdout SHA per mode; full `run.sh`, deterministic `doc_check` failures=0,
  platform policy/seed gates; cleanup proof by mount/container/process scan
  (not names only) with no matching residue and unrelated containers untouched.

## W3 verification ledger (to be filled after exact-SHA freeze handshake)

| Stage | Expected / status |
|---|---|
| Frozen candidate SHA/tree handoff | `TBD/PENDING` (W3 must verify exact SHA and allowed paths; no invented hash) |
| W2 pre-S2 probe evidence + W3 rerun | `TBD/PENDING` (must pass audit fields; gate values must be `FROZEN`) |
| Combined-tree manifest (23 entries) | `TBD/PENDING` (9 core + M3–M9 tests + M3–M9 docs; verifier paths excluded; bench audited not in manifest) |
| Source boundary/format/serializer/literal audit | `TBD/PENDING` (only lower+jit vs base; base aggregate `e4dc6a53...`) |
| Pre-S2 probe audit | `TBD/PENDING` |
| Build (remote clean x64, version/binary SHA) | `TBD/PENDING` |
| Candidate/interpreter/differential tests (`default`/`-joff`) | `TBD/PENDING` |
| Trace audit (IR/official TNEW/source-PC snapshots/guard exits/GC) | `TBD/PENDING` |
| IR metadata/preload/mutation audit | `TBD/PENDING` |
| M5–M8 regressions + M8 rev1/rev2 fixtures | `TBD/PENDING` |
| Sanitizer / checkhook / stress / determinism / full `run.sh` / docs / cleanup | `TBD/PENDING` |
| Final `STATUS` | `PREP_PENDING_CANDIDATE_FREEZE` (only W3 `PASS`/`FAIL` after freeze; lead retains acceptance) |

## W3 prep identity (outside remote verification)

- Verifier branch: `v3/x64-m9-verify`; base
  `fc35335e1737dede025a9a77ef3993459f2ebd27`.
- Prep commit/tree SHA, plan/track/log SHA-256 and final prep status are
  recorded in `coord/x64/m9_verify_track.md` and
  `coord/x64/m9_verify_logs/`; prep does not alter W2 files, `src/*`,
  historical M8 verifier artifacts, `integ`, `coord/STATUS.md` or
  `coord/x64/GOALS.md`.
