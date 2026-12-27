# XI-SSA M5 independent verification proof (prep scaffold)

Verifier branch: `v3/x64-m5-verify` (local only; no remote publication and no
CNB/upstream trigger), worktree `/workspace/luajit3/wt_x64_m5_verify`,
exclusive remote workspace `luajit3_x64_m5_verify`.
Base commit: `c93a90b0` (`v3-integ` before W2 M5 implementation).
Ownership: W3 independent verifier only. No `src/` or implementation-owned
test/doc file was modified on this branch. M3/M4 historical proof files and
`test/v3/xi_ssa_m3.lua`, `test/v3/xi_ssa_m4.lua`, `test/v3/xi_ssa_m5.lua` were
left untouched.

## Current status (HONEST PREP STATE)

**PREP ONLY — frozen W2 candidate SHA has not been provided. Final M5 verdict is
PENDING; this document makes no final PASS or FAIL claim and does not certify
the unfrozen base `c93a90b0` as M5.**

- Verifier artifacts prepared and committed on `v3/x64-m5-verify`:
  - `test/v3/xi_ssa_m5_diff.lua` (independent differential/adversarial harness)
  - `v3/verify_m5/trace_audit.lua` (independent trace/guard/snapshot audit)
  - `v3/verify_m5/ir_metadata_audit.lua` (independent XIB1/LXIR metadata audit)
  - `v3/verify_m5/source_docs_audit.sh` (verifier-only source/docs honesty audit)
  - `v3/verify_m5/frozen_candidate.sha256` (exact-hash manifest; entries are
    `PENDING_FREEZE` until W3 receives the frozen W2 candidate SHA)
  - `v3/verify_m5/remote_build.sh`, `remote_candidate.sh`,
    `remote_verify_core.sh`, `remote_aux.sh`, `remote_repeat.sh`,
    `remote_probe.sh`, `probe_trace.lua`
  - this proof scaffold and `/workspace/luajit3/coord/x64/m5_verify_track.md`
- Remote build/tests of the frozen M5 candidate: **PENDING** (not run against
  any W2 implementation commit; no unfrozen base is verified or claimed).
- Final verdict: **PENDING**.

## Frozen contract basis and scope assumptions

Derived from `coord/x64/m5_plan.md` and
`v3/docs/X64_CONVERGENCE_SPEC.md` section 6 (proposal): single simple natural
loop; acyclic body control flow with forward branch diamonds and PHI merges;
short-circuit scalar conditions in header/body; numeric/boolean scalar values
and read-only raw table loads; no stores, allocations, calls, globals, varargs,
nested/multiple loops, return-in-loop, table PHIs, or side traces; effect-free
abort invariant; `LXIR_VERSION=4` / `XIB1` format 2 unchanged if possible;
default/`-joff` differential parity, exact error strings, guard exits and
repeated exits resuming exact bytecode PCs/progress without side traces, clean
abort on nonnumeric/noneligible runtime types and unsupported shapes,
NaN/inf/`-0`/div/mod/coercion/metatable/mutation edges, negative verifier
metadata mutations, and remote x64 only.

W2's early design memo (`coord/x64/m5_impl.md`) additionally records intended
narrower shape boundaries: table-load results stay numeric-only M4 consumption
(no load equality, load PHI/loop-carried load, or truthiness branch test on a
load); table keys stay M4-compatible (numeric constant, live header PHI, or
outside scalar slot); comparison defs are usable as their block's paired branch
condition rather than materialised boolean data; boolean loop-carried PHIs are
statically accepted but trace build may cleanly abort when the traced backedge
would change a primitive boolean value (`b=not b` is tested for exact
differential semantics and clean trace behavior, not forced trace creation).
The independent harness keeps accepted families within these stated boundaries
while adding adversarial negative matrices and mutation/guard coverage.

Verifier-assumed exact rejection constants (recorded explicitly in the harness;
if the frozen candidate chooses different wording this is reported as a
contract/candidate mismatch for lead routing rather than silently weakened):
- `XI IR is not eligible for M5 branch/PHI loop JIT`
- `prototype has unsupported flags for M5 JIT`
Serialization checksum/header diagnostics remain the frozen `XIB1` format 2
strings checked explicitly by the harness (bad magic/format/version/flags,
truncated header/payload, payload length/checksum/prototype metadata/fingerprint,
and lowering-provenance diagnostic).

## Independent artifact coverage plan

- `test/v3/xi_ssa_m5_diff.lua`:
  - API/selftest/stats isolation; M2 stats untouched by M5 compile/reject/warm;
    exact rejection messages; bytecode/dump stability.
  - Accepted differential families: numeric baseline; body diamond numeric PHI;
    single-arm PHI; boolean PHI diamond; boolean `NOT`/PHI branch;
    header/body `and`/`or` short-circuit conditions; nested diamond PHI; table
    loads in branch arms; equality/`<` branch PHI; short-circuit branch PHI;
    multi-table/base alias arm; boolean-toggle loop carry (`b=not b`, exact
    differential and clean trace behavior).
  - Guard exits/snapshots/table-PC: patched `BC_LOOP->BC_JLOOP` exactly once;
    entry/table/return snapshots within bytecode range and never at patched
    PC; repeated branch exits; nonnumeric/nil/boolean/table values; string
    coercion/errors; NaN/inf/`-0`; shape grow/rehash; metatable-null guard,
    missing-key `__index` exact count, metatable chain; line hooks resume;
    zero-trip repeated exits; no side traces/rebuilds and root stays attached.
  - Clean aborts: dead nonnumeric load, initial nonnumeric arm value, initial
    nonnumeric param key, initial metatable table; abort count/build/patch/dump
    isolation and exact differential/error results.
  - Unsupported shape/API rejection matrix with exact messages and isolation:
    upvalue, calls, allocations, branch-with-call/alloc/store, stores,
    table/store PHIs, table-result bases/carried values, dynamic/string/
    boolean/nil keys, nested/multiple loops, return-in-loop, string concat,
    length, `for`, global, varargs, child prototype, M2 nonloop JIT rejection.
  - Serialization/preload: deterministic `XIB1` format 2 / `LXIR_VERSION=4`
    blob, header/layout checks, preload/JIT warm/dump stability, exact forged
    magic/format/version/flags/truncation/CRC/proto-size/fingerprint and forged
    CONST provenance errors, negative verifier metadata mutations on branch/PHI
    blob (duplicate/out-of-range PHI slot, PHI arity, PHI arg, PHI defslot,
    loop flags/entry/pc, param guard metadata, defslot), line-only mutation
    acceptance, JIT-patched dump normalization/preload/compile.
  - 55-cycle compile/warm/morph repeat robustness across branch/PHI shapes.
- `v3/verify_m5/trace_audit.lua`: root restrictions on zero-trip calls; genuine
  XI branch/table trace IR whitelist and required typed SLOADs, metatable
  guard, raw `AREF/ALOAD`/`HREFK/HREF/HLOAD`, `ABC`/CONV, comparison guards,
  `IR_LOOP`/PHIs, mcode/loop offset, single patch, entry/table/exit snapshots;
  guard-exit/metatable/hook/zero-trip repeated progress with no side traces;
  else-arm, boolean-PHI and short-circuit-header trace evidence; mutation;
  flush/off/on/GC/weak/dump/deep-stack/wide-frame lifecycle.
- `v3/verify_m5/ir_metadata_audit.lua`: independent little-endian payload parse
  of numeric/branch/boolean/short-circuit blobs; header/CRC/format/version/
  flags/defslot/block/successor/pred/PHI/instruction/loop metadata consistency;
  simple vs body-CFG loop flags; preload/JIT round-trip; exact provenance and
  checksum mutations.
- `v3/verify_m5/source_docs_audit.sh`: exact candidate hash manifest plus
  unchanged core hashes (`lj_xi.c`, `lj_xi_ser.c`, `lj_record.c`, `lj_trace.c`,
  `lj_jit.h`, `Makefile.dep`), v4/format-2 invariants, official hooks/emitter/
  snapshots/loop stop, no direct mcode/bytecode patch, builder branch/PHI/loop/
  table/guard checks, no store/call/alloc ops, M5 messages, M5 selftest/verifier
  metadata checks, M5 implementation-doc honesty and verifier artifact presence.

## Honest history and pending placeholders

| Stage | Commit/context | Result | Evidence / note |
|---|---|---|---|
| Prep baseline check | base `c93a90b0`, before adding verifier harness | **PASS** (`doc_check.sh failures=0`) | Baseline counts 58 scripts / xi 12 / quick 56 / default 116 / ASan 59x2=118; this was only a static docs baseline check, not M5 verification. |
| Prep harness addition | verifier prep commit (see track file) | **FAIL -> FIXED -> PASS** for static `doc_check.sh` only | Adding `test/v3/xi_ssa_m5_diff.lua` initially produced `doc_check failures=25` because shared current-tree count docs were stale. Required count updates were applied honestly to the current verifier tree: 59 scripts / xi 13 / quick 57 / default 118 / ASan 60x2=120. Historical M3/M4 counts and proof texts were preserved. Final prep static check: `doc_check failures=0`. This is NOT a candidate verdict. |
| Frozen W2 candidate provided | — | **PENDING** | Lead has not supplied exact W2 candidate SHA; manifest entries remain `PENDING_FREEZE`. |
| Remote clean x64 build / selftest | — | **PENDING** | Logs and binary/source hashes to be recorded at candidate verification. |
| M5 independent differential default/`-joff` | — | **PENDING** | Check count and stdout SHA equality to be recorded. |
| Trace audit / IR metadata audit / source-docs audit | — | **PENDING** | Check counts and exact candidate manifest to be recorded. |
| M3/M4 verifier harness regression | — | **PENDING** | Any M4-lift for M5-intended widening will be limited to verifier-owned `test/v3/xi_ssa_m4_diff.lua` and reported honestly; no weakening. |
| Full `test/v3/run.sh`, doc_check, policy/seed, ASan/UBSan | — | **PENDING** | Remote x64 only; logs/digests to be recorded. |
| Repeat stability (default/`-joff`, trace/IR audits) | — | **PENDING** | Repeated stdout SHAs and failures to be recorded. |
| Final independent verdict | — | **PENDING** | W3 final PASS/FAIL will be written only after frozen candidate remote verification; defects stop verification and are reported to lead/W2. |

## Count-change note (honest, prep branch only)

This verifier branch has 59 `test/v3/*.lua` scripts, 13 `xi_ssa_*.lua`
scripts, 57 quick scripts (118 default / 114 quick invocations), and 60 ASan
selector files (120 invocations). Global current-tree count lines in
`v3/README.md`, `v3/docs/CI_GATE.md`, `v3/scripts/README.md`,
`v3/docs/V3_DESIGN.md`, `v3/docs/V3_STATUS.md`, and root `README.md` were
updated only as required for `doc_check.sh failures=0` on this branch, while
historical counts were left intact. The W2 candidate branch adds its own
`test/v3/xi_ssa_m5.lua`; when verifier artifacts are combined with the frozen
candidate (expected 60 scripts / 14 xi / 58 quick / 120 default / 61 ASan
files x2=122), W2/lead must synchronize shared count docs truthfully before the
final gate/merge. No count was reused as verification evidence.

## Remaining risks / blockers

- No frozen W2 candidate SHA or exact candidate tree is available yet;
  remote verification and final verdict remain blocked on lead freeze.
- M5 exact rejection wording is a verifier contract assumption recorded above;
  a mismatch must be reported and routed, not hidden by relaxing checks.
- M3/M4 historical harnesses and docs may expose expected stale-message or
  widened-shape failures on the frozen candidate; the verifier may lift only
  M5-intended expectations in verifier-owned `test/v3/xi_ssa_m4_diff.lua`
  without weakening coverage or relaxing unrelated assertions, preserving
  M3/M4 history honestly.
- Remote x64 Linux only; arm64/rv64 runtime behavior remains unverified. No
  performance, zero-warmup, zero-bytecode, unified-VM or full LuaJIT 3.0 claim
  is made or verified here.
