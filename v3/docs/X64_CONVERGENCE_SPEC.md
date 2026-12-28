# X64 Convergence Spec (LuaJIT 3.0 x64-first track)

Status: design specification for the x64 core track; original design baseline
`a1299c16` (`v3-integ`). This document changes no source, tests, proofs, or
counts. It sets the contract, exit criteria, freeze policy, and staged path for
converging the XI-SSA work toward a main x64 execution/compilation path.

## Current status snapshot (post-M9; authoritative pointer for this spec)

- **Current integration**: `v3-integ` merge head =
  `7e19cc444accd41ea82a1a09eedfeadfc2536198` (tree
  `be2caf4dcc7d085fd04f3e1f1b78b7aaf5e703f5`, audit2 fixes merged: C2/M9/M7/M8
  verifier fail-closed, gate compare/hotpaths assertions, seed/docs coverage;
  M9+G2e closed; lead docs closeout on top; org refs in `coord/lsremote_org.txt`),
  historical code/merge head =
  `a2b7c0dbba48ceab6b6445d8817bd5484d700b33` (tree
  `911e5f9e740872eeff29cbb9295c06831a22cd9b`); lead accepted W3 exact-SHA
  M9 `STATUS=PASS` and merged `v3/x64-m9-verify` (HEAD
  `d1ffb97d72ff9538197c6b265ab117b26a5a3bc5`, tree `911e5f9e...`) `--no-ff` into
  `v3-integ`, candidate blobs preserved, integ clean. W2 frozen candidate is
  `bddb91d5a8564d6f7a1a071219d33ab090d0a456` (tree
  `e605ab9b9c1df94f765ccb109b88d6fd1d80e501`, branch `v3/x64-m9`, base
  `fc35335e1737dede025a9a77ef3993459f2ebd27`); W3 merge candidate
  `82036f62e1ceaf75d693a9dc8f8a96e220cf6abd` preserved candidate blobs. W3
  proof `v3/docs/XI_SSA_M9_PROOF.md` SHA-256
  `046c8d5698a624c1b5e60fd8948f7083de96156a4ed68e0635f821a5b25f7962`
  `STATUS=PASS`; lead remote integration validation workspace
  `luajit3_m9_integ` core/aux/gate/cleanup PASS (`coord/x64/lead_logs/m9_*`).
  Post-M9 follow-ups merged into `v3-integ`: W0 M9 docs closeout
  (`db0df669`, merge `69b7b62c`) and W1 G2e benchmark/timing/artifacts
  (`b0252858`/`d849ce53`, merge `8a00ebcd`; self-run evidence reviewed/merged by
  lead, W3 verification N/A for bench/docs-only, low-load shared-host
  indicative only, no speedup/C4/default/full-3.0 claim). Current integration
  historical code head remains `a2b7c0db`; current integration merge head after
  follow-ups, audit2 fixes and lead docs closeout is
  `7e19cc444accd41ea82a1a09eedfeadfc2536198` (tree
  `be2caf4dcc7d085fd04f3e1f1b78b7aaf5e703f5`; M9+G2e closed; org refs in
  `coord/lsremote_org.txt`).
  Historical integration head `74d3e9a4` (M8 merge `17008d55` + W3
  cleanup-correction merge `2b186c5e` + lead docs `1693ccd5` + G2d merge
  `9c0b8763` + G4 docs-cleanup merge `74d3e9a4` + lead docs; M8 frozen
  candidate `b9129a08`, independent W3 PASS `5414d086`, G2d W1 `58c4d6a1`,
  bench/docs-only follow-up reviewed/merged by lead, W3 not applicable) is kept
  as historical baseline; x64-only active track.
- **Verified merged slices**: M0–M2 executable LXIR/verifier/interpreter
  foundation + preload tooling; M3 numeric-loop and M4 read-only-table-load
  root-trace slices; M5 closed acyclic branch/PHI **prerequisite** slice (not a
  measured fallback-gain proof); M6 effect-safe raw table-store loop (C1 #1
  isolated `table_store_loop` shape); M7 bounded numeric-string arithmetic
  coercion (C1 #3 isolated `fallback_coercion` shape); M8 effect-free outer +
  pure numeric helper call (C1 #2 isolated `call_helper_loop` **pure-helper
  only** shape); M9 bounded #4 body-local fresh `TNEW` plain fixed-array
  raw-access loop (isolated `table_alloc_loop` shape: `hbits==0`, fixed
  in-capacity keys, straight-line numeric loop, preceding-store forwarding; no
  escape/TDUP/dynamic/hash/string keys/general allocation/GC barriers/calls/
  branches/PHIs with allocation/metamethods/strings/FFI/coroutines/varargs/
  child/nojit/ILOOP; `table_alloc_loop.lua` unchanged; source boundary
  `fc35335e..a2b7c0db` only `src/lj_xi_jit.c` +169/-11 and `src/lj_xi_lower.c`
  +325/-28; `LXIR_VERSION=4`/`XIB1` format 2/flags/serializer and M8 reject
  literals unchanged). C1 9-workload evidence, C2 restricted fuzz/strict-
  `lj_xi*` UBSan/checkhook, and G2b/G2c/G2d/G2e low-load shared-host indicative
  timings are recorded in `X64_BENCH_BASELINE.md`, `V3_STATUS.md`, and
  `coord/x64/`. G2e confirms the bounded M9 #4 `table_alloc_loop` slice is
  accepted (`1501500`/`299580`) with exact M8/M7/M6 regressions and honest #5
  `string_ops_loop`/`mixed_workload` rejects; artifacts
  `v3/bench/results/x64_m9_*`, logs `coord/x64/bench_logs/m9_*`. Post-M9 fix
  candidate-cycle verification prep (branch `v3/x64-postm9-fix-verify`, base
  `4b43a13d`; new namespace `v3/verify_postm9_fix/`, verifier diff
  `test/v3/xi_ssa_postm9_fix_diff.lua`, proof scaffold
  `XI_SSA_POSTM9_FIX_PROOF.md` `STATUS=PREP_PENDING`; candidate W2 freeze
  pending, verification prep only, no PASS/merge/push acceptance recorded)
  planned counts are 70 scripts / xi 24 / quick 68 / default 140 /
  ASan 71 files x2=142. Historical M9 merged integration tree counts remain
  68 scripts / xi 22 / quick 66 / default 136 / ASan 69 files x2=138
  (historical W2 candidate-alone 67/21/65/134/68x2=136; historical M8 merged tree
  66/20/64/132/67x2=134).
- **Remaining blockers**: #2 general call-frame/whole-call fallback-deopt
  remains open (M8 resolves only the isolated effect-free pure-helper shape);
  #4 general allocations/GC escape remains open (M9 resolves only the bounded
  body-local fresh `TNEW` fixed-array slice verified and merged at
  `a2b7c0db`); #5 string `CAT`/`LEN` remains open. Unified IR/VM/JIT
  replacement, `dasc` retirement, and full LuaJIT 3.0 remain uncompleted.
- **Gates and freeze**: **C4 feature default promotion = 0; C5 x64 core/main =
  0**; every M5–M9 path remains opt-in (`xi.jit.compile`) with original
  bytecode as default/fallback/oracle. ARM64/RV64/selfhost-seed/Platform
  Stage B–C extension remain frozen; historical ARM64 QEMU provisional-backend
  record is not current x64 capability or a new baseline backend. No
  default-promotion/performance/speedup/C4/C5/unified IR/VM/full-3.0/
  hook-aware XI mcode/selfhost ASan/strict-zero-UB claim is made.
- **Three separated prior audit estimates** (historical, from
  `coord/x64/GOALS.md` / `coord/x64/g4_convergence_ledger.md`, not new
  measurements and not from `ROUTE_REVIEW.md`): direction alignment ~75–85%,
  direct core work share ~10–18%, #1092 core completion ~5–10%. Do not combine
  them into one metric.
- **Authoritative convergence ledger / audit**: see
  `coord/x64/g4_convergence_ledger.md` (post-M9 status facts including §8,
  frozen non-claims, stale-doc audit). This spec's C0–C5 contract and design remain
  authoritative; the M5 proposal in §6 and the post-M5 note in §7 are
  historical/resolved records.

## 1. Current x64 state and non-claims

The active implementation is a set of **opt-in sidecar slices plus a narrow
bridge into the official trace JIT**:

- **XI LXIR + verifier** (`src/lj_xi.h`, `src/lj_xi_lower.c`): immutable
  per-proto CFG-SSA IR (v4) with no GC pointers in the IR; scalar/string
  constants reference prototype KGc indices; the independent verifier
  recomputes and checks layout, CFG/dominance/PHI/SSA rules, parameter guards,
  def->slot metadata, natural-loop metadata, and slice eligibility (M4–M9).
- **XI C interpreter** (`src/lj_xi.c`): executes verified LXIR directly over
  real Lua `TValue` stack slots without bytecode dispatch. M0-M2 cover scalar
  control flow, local/raw tables with write barriers, strings, read-only
  upvalues, strict XI-to-XI calls, and fixed returns. Entry guards fall back
  before any XI effect; mid-run guards and strict nested aborts increment
  `fallbacks`/`midfallbacks`/`deopts` and restart the original function once.
  That restart is safe only because the accepted subset is effect-free outside
  non-escaping local tables; it is **not** per-instruction deoptimization.
- **XI-to-trace bridge** (`src/lj_xi_jit.c`, hook in `src/lj_record.c` at root
  `BC_LOOP`, blocking/accounting in `src/lj_trace.c`): `xi.jit.compile(fn)`
  lowers a verified v4 sidecar for the closed loop slices M3–M9 (numeric/read-only-table loops, M5 acyclic branch/PHI, M6 raw table stores, M7 bounded numeric-string coercion, M8 effect-free pure-helper call, M9 bounded #4 body-local fresh `TNEW` fixed-array raw-access loop)
  into official trace IR using the real frame, `lj_ir_set`/`lj_opt_fold`,
  `lj_snap_add`, `lj_record_idx`, the standard optimizer/assembler/snapshot
  path, and `BC_LOOP`->`BC_JLOOP` patching. Guard exits restore the exact
  bytecode PC through the standard exit/snapshot mechanism; side traces for
  marked protos are blocked; ineligible shapes, trace aborts, `-joff`, and
  `PROTO_NOJIT` leave execution on original bytecode.
- **XIB1 preload tooling** (`src/lj_xi_ser.c`): explicit, verified canonical
  serialization via `xi.dump`/`xi.preload`; it is not automatic persistence and
  does not change `string.dump`.

Non-claims for the current tree:

- M0–M9 slices (including the historical M0–M4 foundation and the bounded M9 body-local TNEW fixed-array slice) are **not a unified main engine**, **not a new VM**, **not zero-bytecode
  or zero-warmup execution**, and **not a complete LuaJIT 3.0 implementation**.
- The official bytecode interpreter, bytecode recorder, and handwritten
  `*.dasc` backends remain the default execution/JIT paths and the exact
  semantics oracle/fallback.
- There is no performance claim, no full-Lua compatibility claim, and no
  claim that XI and official trace IR are one identical in-memory IR.

## 2. X64-only target architecture and staged contract

The target for this track is **x64 GC64 on Linux only**. The x64 convergence
architecture has five explicit layers and contracts:

1. **Front end (bytecode -> LXIR)**: lowers a prototype's bytecode to verified
   CFG-SSA LXIR, preserving source PC/line maps and slot/guard metadata.
   Eligibility and op semantics must be derived from verifiable metadata, not
   ad-hoc producer assumptions.
2. **XI interpreter (LXIR -> Lua values)**: executes the same verified LXIR on
   real stack `TValue` slots. It is the semantic reference for XI-accepted
   subsets and must agree with the bytecode oracle, including errors/coercions
   when those are accepted rather than rejected.
3. **Official trace IR/JIT (XLIR/front-end shape -> trace IR -> mcode)**:
   remains the code-generation and guard/deopt engine. The bridge may emit
   only through official recorder helpers and must use the official
   optimizer, snapshot engine, assembler, and exit handler. It is not a second
   backend or mcode emitter.
4. **Guard/snapshot/deoptimization contract**: both interpreter fallback and
   JIT guard exits must preserve one explicit invariant: at any guard or abort
   point, either execution can resume at an exact bytecode PC with exact stack
   values and already-committed heap effects, or the accepted subset guarantees
   no observable effect occurred before the failure. For trace guards this is
   the official snapshot/exit contract: snapshot PCs point at source bytecode
   instructions (never at a patched `BC_JLOOP`), table/metatable/type guards are
   emitted before the guarded side effect, and guard failure resumes original
   bytecode to make progress. For interpreter whole-call restart, the current
   accepted subset must remain externally effect-free; widening it to observable
   writes/calls requires a stronger per-effect guard contract, not a statistical
   assumption.
5. **Original bytecode fallback/oracle**: default bytecode execution remains
   the oracle for every differential test, unsupported prototype/semantic
   case, guard failure, `-joff`, hooks/breakpoints, FFI/C/vararg/child flags,
   and trace build abort. No XI path may silently change observable Lua
   semantics; when it cannot preserve them, it declines/falls back before
   committing a wrong result.

### Staged contract

| Stage | Purpose | Required contract | Default behavior |
| --- | --- | --- | --- |
| S0 (foundation M0–M4; M5–M9 opt-in evidence slices) | Proving slices | Verified sidecar only; closed templates; official bridge for loop traces; exact fallback | Fully opt-in (`xi.compile`, `xi.jit.compile`); default unchanged |
| S1 evidence + shared semantics | Real x64 workload and semantic base | Reproducible benchmark/fallback harness; shared op/guard/snapshot metadata checked by verifier; fuzz/sanitizer/CI evidence | Still opt-in; no default promotion |
| S2 feature promotion | Move proven features/paths from opt-in to default | S1 exit criteria plus pre-registered no-regression/win thresholds and independent verification; explicit opt-out/fallback retained | Promotion is per feature/path, not whole-track |
| S3 x64 core/main | XI path becomes the default core path for eligible x64 functions | All S2 gates for the supported surface; explicit fallback map for remaining bytecode/recorder/dasc paths; old paths are retained until a separate retirement gate | Default on for eligible functions; original bytecode remains fallback/oracle |

Old-path retirement is intentionally **not** implied by S3: the bytecode
interpreter remains the fallback at minimum for unsupported/flagged prototypes,
hooks, errors, and oracle comparison. The bytecode recorder and `*.dasc`
backends are retired only under a separate documented gate after the eligible
core surface, fallback map, and replacement semantics are complete; no deletion
is authorized by this spec alone.

### Option comparison and recommendation

**Option A — evolve LXIR into the canonical execution IR consumed by both
interpreter and trace/JIT.** The interpreter and trace builder share one IR and
one lowering/guard/snapshot semantic definition; official trace IR becomes a
lowering target or is eventually replaced.

- Strengths: directly removes the two-IR/two-semantics risk; one guard/deopt
  metadata source; strongest alignment with the #1092 unified-IR direction.
- Costs/risks: the official recorder/trace optimizer/snapshot engine and
  `*.dasc` backend are deeply tied to bytecode/TValue and trace IR; replacing
  them is a large rewrite with high regression risk. Current coverage is a
  closed subset, so an immediate rewrite would either stall or discard working
  fallback safety.

**Option B — keep a formally specified stratified front-end/bridge with an
explicit retirement/convergence plan.** LXIR is the canonical verified source
of truth for XI-compiled prototypes and the interpreter's execution IR; the
official trace IR is a constrained lowering target through official recorder
helpers. Interpreter and bridge share declarative op/guard/snapshot metadata
and a verifier-owned contract; closed templates are not expanded without
coverage/evidence. Convergence milestones require measurable coverage,
fallback reduction, and duplicate-semantics reduction; a defined freeze gate
halts unrewarded sidecar expansion, and a future switch to Option A is an
explicit reviewed fork if the bridge cannot reach the core gates.

- Strengths: incremental and reviewable; preserves the working official
  optimizer/assembler/snapshot/deopt machinery and bytecode oracle; allows
  evidence-driven promotion and honest freezing; reduces duplicate semantics now
  without pretending the official trace IR has been replaced.
- Costs/risks: side-by-side paths can become permanent if discipline fails;
  requires strict milestone gates, shared metadata, and an explicit retirement/
  re-evaluation plan.

**Recommendation: Option B for the staged x64 path, with Option A as the
long-term convergence direction only if its exit gates are met.** Proceed with
S0->S1->S2->S3; require each slice to either advance a measurable milestone or
be frozen. This is the lowest-risk path from the current opt-in slices to an
honest x64 core while preserving an exact fallback oracle.

## 3. Measurable convergence milestones and exit criteria

The following gates are measurable and independently reviewable. Numbers from
future measurements must keep their logs/digests and host conditions; no gate
may be relaxed after seeing results without a recorded waiver.

- **C0 — current baseline**: opt-in APIs only; verified LXIR and closed M3–M9
  loop-bridge slices (M4 read-only loads through M9 bounded body-local TNEW
  fixed-array loop; M5 prerequisite, no measured fallback gain); existing differential/verifier/
  audit suites pass; default execution unchanged; explicit fallback to original
  bytecode. (Already the honest labeling requirement, not evidence of
  convergence.)
- **C1 — benchmark/fallback evidence**: W1 harness compares official 2.1
  baseline vs current tree default, `-joff`, XI interpreter path, and XI JIT
  path on a checked-in workload suite (standard/real Lua programs plus
  micro-cases), on a quiet x64 host, recording runtime, fallback/midfallback/
  deopt counts, trace build/abort reasons, compile time, mcode size, and memory.
  Exit: reproducible scripts/docs, raw logs and digests in repo or an explicitly
  reconstructible path, and a blocker ranking from real functions. No
  performance claim beyond measured data.
- **C2 — shared semantics and guard/deopt contract**: op/guard/snapshot rules
  are specified once, cross-checked by the independent verifier, and exercised
  by interpreter/JIT differential tests; guard-before-effect ordering and
  bytecode-PC snapshot exactness are tested, including table/metatable mutation,
  NaN/inf/-0/div-by-zero/errors, and repeated exits. Exit: zero accepted-subset
  result divergence vs bytecode oracle over curated + randomized Lua-subset
  fuzz; strict zero-UB/checkhook run for `lj_xi*`; no unresolved verifier
  mutation failures.
- **C3 — real-program semantic coverage**: generalize from closed templates in
  an order driven by C1 blockers (general CFG/body branches/PHIs/loops,
  then stores/allocations/strings/calls/upvalues/globals/metamethods/errors/
  deopt as selected). Exit for a slice: material reduction in measured
  fallback/abort blockers on the workload suite, not merely a new template;
  verifier recomputes all new metadata; original-bytecode fallback remains
  exact; unresolved semantics reject cleanly.
- **C4 — feature default promotion**: a feature/path moves from opt-in to
  default only when (a) C1 shows it reduces a named real-program blocker or
  improves fallback/JIT coverage, (b) C2 verification/fuzz/strict-sanitizer/CI
  gates pass on the frozen candidate, (c) a pre-registered quiet-host
  comparison shows no material regression against the official baseline and
  the targeted fallback metric improves (thresholds recorded before the run;
  no threshold = no promotion), and (d) independent verifier PASS plus lead
  review approves the promotion, with opt-out/fallback retained and docs
  updated. If thresholds are missed, the feature stays opt-in.
- **C5 — x64 core/main**: reached only when S2 promotion has made the XI/x64
  path the default for its declared eligible surface and the fallback map is
  explicit and tested: unsupported/flagged prototypes (`PROTO_VARARG`,
  `PROTO_CHILD`, `PROTO_FFI`, `PROTO_NOJIT`), hooks/breakpoints/checkhook,
  coroutines/yield, FFI/C, unsupported multi-result/tail calls, non-eligible
  bytecode, and any failed guard/abort return to original bytecode. Only then
  may docs call the XI path core/main. Removing old bytecode interpreter,
  recorder, or `*.dasc` paths requires a separate retirement gate with
  replacement coverage and migration evidence, not merely C5.
- **Freeze rule**: a slice/experiment that (i) misses its pre-declared
  functional/evidence/exit gate, (ii) adds duplicate semantics without
  measurable real-program fallback improvement, or (iii) cannot be verified in
  the wave budget is frozen as an opt-in/frozen experiment (documented,
  separate branch or disabled flag), not expanded into more closed templates.
  Frozen work must not change default behavior or block the x64 fallback path.

## 4. Missing pieces in priority order

1. **Benchmark and fallback evidence (W1)**: reproducible official-vs-current
   x64 harness and blocker ranking. Post-M8 there is C1 9-workload evidence/
   ranking and G2b/G2c low-load shared-host indicative timing, but still no
   quiet-host pre-registered C4 comparison or new performance claim; this doc
   adds no new measurement.
2. **Semantic generalization from closed templates (W2)**: move from M4 closed
   shapes to general CFG/body branches/PHIs/loops and then stores/allocations,
   strings, calls, upvalues/globals, metamethods, errors, and deopt semantics,
   ordered by measured real-program fallback blockers. M5–M9 resolved only
   isolated closed slices (branch/PHI prerequisite, raw table stores,
   numeric-string coercion, effect-free pure-helper call, bounded body-local
   fresh `TNEW` fixed-array loop); general CFG/body
   branches, general allocations/GC escape (M9 only bounded slice), strings `CAT`/`LEN`, general call-frame/
   whole-call fallback-deopt, and remaining semantics stay open.
3. **Shared guard/deopt/snapshot semantics**: one specification and verifier
   contract for interpreter guards, trace guard ordering, snapshots, exits,
   whole-call restart safety, and effect-safe widening; reduce duplicate
   semantics and dependence on the old recorder for marked protos.
4. **Verification hardening (W3)**: randomized Lua-subset differential fuzz
   across default/`-joff`/XI, verifier mutation/property tests, explicit
   snapshot/deopt exactness tests, strict zero-UB/checkhook job, and an x64
   automated CI gate with frozen-candidate handoff.
5. **Provenance/log evidence and reviewability (W1/W3/W4)**: commit or
   reconstructibly index logs, digests, binary hashes, host/quiet conditions,
   and workload scripts; keep candidate vs integrated-tree identities explicit
   so reviewers can reproduce claims from git.

## 5. Explicit freeze for non-x64 and adjacent tracks

While the x64 core track runs, **ARM64, RV64, selfhost-seed, and platform
Stage B/C extension are frozen** (in force post-M9 through lead M9 merge at `a2b7c0db`; historical G2d/G4 docs at `74d3e9a4` preserved):

- No new ARM64/RV64 runtime/backend work, no new selfhost-seed features or
  loader/format extensions, and no new Stage B/C platform-policy removal or
  capability expansion on this track.
- Existing ARM64 QEMU validation, provisional ARM64 source, selfhost seed
  M0a-M0c, and platform policy artifacts/docs remain as separate experimental
  tracks with their existing honest limits; nothing here deletes or upgrades
  them, and they must not be used to delay x64 convergence evidence.
- Cross-architecture porting of new XI slices is deferred until x64 C5/S2
  gates pass; any ARM64/RV64/selfhost/platform continuation requires a separate
  reviewed track and cannot be claimed as part of this convergence.

## 6. Historical M5 proposal (resolved; no longer the next slice)

> **Resolved / historical:** This proposal was implemented as M5 (frozen
> candidate `0768bdbf`, verifier PASS `a66eb404`) and is preserved for design
> history; it is not the current next step. Post-M8 remaining blockers and
> current status are in the top snapshot; any next slice requires a separate
> plan-only decision per `coord/x64/g4_convergence_ledger.md`.

This was a **proposal**, not a detailed design and not a commitment to accept
it unchanged; W1's blocker ranking could adjust scope before implementation.

- **Candidate M5**: generalize a single-loop XI shape from the closed
  straight-line M4 body to **acyclic body control flow with PHI merges** —
  forward branch diamonds (`if/else`) and short-circuit scalar conditions in
  the header/body, using numeric/boolean scalar values and read-only raw table
  loads (no stores, allocations, calls, globals, varargs, or side traces).
  It keeps the effect-free exit invariant and exercises shared CFG/PHI/guard/
  snapshot metadata in both the XI interpreter and the official trace bridge.
  Rationale: M4 rejects body branches and short-circuit headers, so real loops
  with an `if` fall back even when their values are numeric/read-only; this
  slice is also the prerequisite for later effectful/CFG semantic work. If W1
  shows another blocker (for example local table stores/calls) has larger
  fallback impact, the same entry/exit/ownership process applies with a
  revised slice rather than adding another one-off closed template.
- **Entry tests**: verifier recomputes new branch/PHI/slot/loop/eligibility
  metadata and rejects malformed mutations; accepted functions with body
  diamonds, merged numeric/boolean PHIs, and short-circuit header conditions
  produce XI-built root traces with official IR/snapshots (no forbidden IR);
  interpreter and JIT agree with original bytecode on the accepted subset.
- **Exit tests/exit criteria**: default/`-joff` differential parity and exact
  error strings; guard exits and repeated exits resume exact bytecode PCs and
  make progress without side traces; clean abort on nonnumeric/noneligible
  runtime types and unsupported shapes; NaN/inf/-0/div/mod/coercion edge cases
  and metatable/mutation fallback; randomized differential fuzz + verifier
  negative mutations; strict `lj_xi*` sanitizer/zero-UB and doc_check passes;
  independent verifier PASS on the frozen SHA before merge. If the slice fails
  an exit criterion or does not reduce measured fallback blockers, freeze it
  rather than expanding templates.
- **Ownership split**: W2 implementation owns `src/lj_xi*` changes plus its
  acceptance test/design notes and never self-certifies; W3 independent
  verifier owns the differential/fuzz/audit harness and proof artifacts,
  probes exact frozen candidate SHAs, reports PASS/FAIL with logs/digests, and
  returns defects to W2 for re-freeze/re-verification; W1 supplies workload
  blockers/metrics and benchmark harness; W4 lead owns merge, remote lock/
  cleanup, final x64 gate/benchmark evidence, and integration docs. Only the
  lead performs any org push; no upstream push is part of this track.

## 7. Post-M5 status note (historical integration record; superseded by M6–M8 merges and top snapshot)

M5 was implemented in frozen candidate `0768bdbff64ea998c8b2867a04bd6d94f59ed1d3`
(`v3/x64-m5`) and independently verified **PASS** by verifier `a66eb404`
(`v3/x64-m5-verify`; earlier candidate `07f20bc9` FAIL and pre-gatefix
`09d0dbee` `-joff` output mismatch are preserved in `XI_SSA_M5_PROOF.md` and
`coord/x64/m5_verify_track.md`). It is merged into `v3-integ` as `a66eb404`.
This closes M5 as a closed acyclic branch/PHI scalar-loop **prerequisite
verification slice**, not as evidence of reduced fallback/abort or JIT/3.0
completion: M5 is a prerequisite/coverage slice only and did not itself
measure fallback/abort reduction (the route audit `ROUTE_REVIEW.md` predates M5; the
later C1 baseline measured real blockers); core progress remains far below a
"90% on-track" claim.
The freeze rule in §3 stays in force: complete the C1 blocker/fallback workload
ranking first (the W1 initial 4-workload baseline is in
`X64_BENCH_BASELINE.md`), then choose the next semantic slice by measured
blocker impact rather than adding another closed template. ARM64/RV64/selfhost
seed/Platform Stage B/C extension remains frozen while the x64 track runs.
**Historical status:** this note predates M6–M9; the C1 ranking and M6/M7/M8/M9
slices subsequently completed as recorded in the top post-M9 snapshot (M9
bounded body-local `TNEW` fixed-array slice verified by W3 PASS `d1ffb97d` and
merged at `a2b7c0db`, lead remote integration validation PASS). The
freeze rule and remaining blockers (#2 general call-frame/whole-call
fallback-deopt, #4 general alloc/GC-escape, #5 string `CAT`/`LEN`) remain in
force per the top snapshot and `coord/x64/g4_convergence_ledger.md` §8.
