# X64 XI Metadata Contract (CP3 / B1)

Status: static B1 contract and documentation slice. This file and
`v3/metadata/x64_contract.tsv` add no source-code behavior, generated code,
build dependency, or runtime claim.

## Schema

[`v3/metadata/x64_contract.tsv`](../metadata/x64_contract.tsv) is a
tab-separated table with one header row and 14 columns in this exact order:

| Column | Meaning |
|---|---|
| `id` | Unique `op:<NAME>`, `guard:<name>`, `snapshot:<name>`, or `elig:<name>` row identifier. |
| `kind` | Exactly one of `op`, `guard`, `snapshot`, or `eligibility`. |
| `operand_def_constraints` | Static verifier/lowering/recorder operand, def, dtype, bounds, and provenance constraints. |
| `effect_class_commit_boundary` | Effect class, guard-before-effect rule, and commit point. |
| `guard_class_order` | Runtime/JIT/verifier guard class and required ordering. |
| `snapshot_pc_rule` | Source-PC and guard-exit/loop-stop snapshot rule. |
| `eligibility_predicate_flag` | Relevant eligibility predicate and transient `XI_F_*`/`XI_PREQ_*`/`XI_LOOP_*` token references. |
| `m2_disposition` | Interpreter/entry/fallback disposition: `supported`, `reject`, or `not-serialized`. |
| `jit_disposition` | Trace recorder/emitter disposition: `supported`, `reject`, or `not-serialized`. |
| `verifier_disposition` | Verifier/static-check disposition: `supported`, `reject`, or `not-serialized`. |
| `serializer_disposition` | Canonical LXIR payload disposition: `supported`, `reject`, or `not-serialized`. |
| `verifier_check_id` | Representative exact verifier error literal from `src/lj_xi_lower.c`, or `-` where the verifier has no direct error class for that row. |
| `owner_slice` | Owning lowering, runtime, recorder, verifier, serializer, or eligibility slice. |
| `exception_owner_exit_blocker` | `-` when no exception applies, otherwise `<owner>: <exit blocker/behavior>`. |

All four disposition fields are mandatory and use exactly one of
`supported`, `reject`, or `not-serialized`. No row invents support outside
the inspected implementation. Non-`-` verifier check IDs are checked as exact
quoted literals present in `src/lj_xi_lower.c`; row-to-row references of the
form `@<row-id>` must resolve to a table row. Eligibility/flag tokens such as
`XI_F_JIT_ELIGIBLE`, `XI_F_M6_PARAM_STORE`, `XI_PREQ_NUM`, `XI_PREQ_TAB`,
`XI_LOOP_SIMPLE`, and `XI_LOOP_BODY_CFG` must exist in `src/lj_xi.h`.

## Ownership and Exception Policy

- An exception is governed only by `-` or a nonempty `<owner>: <blocker>`
  pair naming the responsible slice and the concrete exit/fallback/rejection
  condition. Empty owners or empty blockers fail closed.
- `guard`, `snapshot`, and `eligibility` rows describe transient rules.
  Where a guard/snapshot is not held in the serialized LXIR payload, its
  serializer disposition is honestly `not-serialized`. Serialization persists
  the immutable instructions, source map, prototype/constant metadata,
  parameter requirements, loop metadata, and canonical layout; transient
  LXIR flags are zero in the blob header and recomputed on deserialization.
  Deserialization rejects nonzero blob flags and malformed/truncated/checksum
  or metadata mismatches, leaving the sidecar unattached.
- Unsupported operations or shapes are marked `reject` in the layer that
  rejects them. A row may be `supported` in one layer and `reject` in another
  (for example, an exit-block-only return shape verified for provenance but
  rejected on a marked loop body, or a runtime interpreter safety guard not
  present in the verifier).
- The table records observed behavior only. Where a check is absent (for
  example, an implicit reliance on verified metadata instead of a duplicate
  runtime check), it is marked as a gap rather than invented as support.

## Inventory Summary

`v3/metadata/x64_contract.tsv` contains:

- 35 `op` rows covering every current `XI_OP_*` enum entry from
  `XI_OP_PARAM` through `XI_OP_CAT` in `src/lj_xi.h`, one-to-one; the
  `XI_OP__MAX` sentinel is not an operation and is not a row. `op:LEN`
  (`XI_OP_LEN = 33`), `op:CAT` (`XI_OP_CAT = 34`) record the bounded
  M12-S2 LXIR v6 runtime-only LEN/CAT contract; M13-S1 adds `op:BOUNDARY`
  (`XI_OP_BOUNDARY = 35`, 36 ops, 67 rows) documenting the v7 exact-PC
  boundary marker and official-VM handoff metadata; no JIT consumption is
  claimed.
- 20 `guard` rows covering entry parameter requirements, checkhook, source-PC
  ordering, post-effect ordering, table metatable/key/value checks,
  store-before-effect ordering and effect commit, comparison/equality guards,
  M7 string arithmetic scope, M8 helper guard/lookup and sidecar lookup,
  canonical serializer format, entry/fallback safety, call depth, M2
  entry-safety call+effect rule, and M2 parameter-table store scanning.
- 4 `snapshot` rows covering the source map, entry snapshot, loop-stop
  snapshot, and guard exit snapshot.
- 7 `eligibility` rows covering M4 loop shape, M5-M7 generic loop eligibility,
  M6 parameter/local table stores, M8 outer/helper-sidecar eligibility, M9
  precheck/shadow constraints, and flag recomputation.

The checker validates this inventory dynamically rather than trusting a
hardcoded opcode count.

## Evidence Anchors

The rows are derived from the current sources in this worktree:
`src/lj_xi.h` (SSA opcodes, layout, flags, TNEW bound macros), `src/lj_xi.c`
(interpreter entry checks, fallback, table/arithmetic/call behavior, M2 entry
safety, M12-S2 v6 runtime entry), `src/lj_xi_lower.c` (op lowering, eligibility, effect-safe store
ordering, verifier literals, helper checks), `src/lj_xi_jit.c` (recorder
guards, snapshots, pending store forwarding, M8/M9 emission), `src/lj_xi_ser.c`
(canonical format, checksum/fingerprint validation, transient flag handling),
and `src/lj_record.c`/`src/lj_record.h` (shared checkhook guard). The table
uses representative exact verifier error literals; it is not a replacement
for the verifier source.

## Checker and Negative Self-Test

- `v3/scripts/xi_metadata_check.sh` is a fail-closed bash/awk checker with no
  Lua or build dependency. It checks the exact header and 14-column shape,
  nonempty required fields, allowed `kind` values, unique IDs, prefix/kind
  consistency, allowed disposition tokens, governed exceptions, exact 1:1
  correspondence between `XI_OP_*` enum names extracted from `src/lj_xi.h`
  and `kind=op` rows, presence of rule rows, consistency of referenced row
  IDs, existence of referenced flag tokens in the header, and exact presence
  of non-dash verifier error literals in `src/lj_xi_lower.c`.
- `v3/scripts/test_xi_metadata_check.sh` runs the checker on the current table
  and on temporary defective copies, asserting failure for: missing op row,
  duplicate row, invalid disposition token, empty exception field, malformed
  column count, ungoverned exception token, and unresolved rule reference. It
  cleans its temporary directory on exit.
- `v3/scripts/doc_check.sh` invokes both checks and requires this document.
  `v3/scripts/README.md` documents the scripts without changing dynamic
  test/ASan count wording.

## Scope and Non-Claims

- **B1 (this slice):** static metadata contract, documentation, and
  fail-closed metadata/self-test/doc-check wiring; M12-S2 closeout adds the
  two matching v6 op metadata rows and inventory wording; M13-S1 closeout
  adds only the matching v7 `op:BOUNDARY` row and inventory wording, with no
  source behavior change in this file. No behavior change, no
  generated opcode tables, no C source edit, no new runtime feature.
- **B2 (future consolidation):** shared opcode/eligibility classes and
  table-driven guard/snapshot ordering; removing duplicate M8 JIT eligibility
  rechecks is permitted only after parity and negative mutation coverage. The
  serializer remains untouched unless a separately versioned plan is approved.
- **B3 (future verifier consolidation):** one candidate driver/manifest
  replacing per-slice verifier scaffolding; exit when each op/guard has one
  source and no unrecorded duplicates remain.
- **Option A defer trigger:** Option A remains deferred; B1 does not switch
  architectures. Switch only after the agreed timebox/trigger or failed
  parity: if the bridge needs a second semantic implementation, if S2/S3 are
  blocked by recorder/snapshot limits, or if B2 parity fails without rewriting
  the official recorder, the response is to keep Option B, freeze expansion,
  and use the timebox/lead-defined window for an independent architecture
  review and lead approval. Option A is not a fallback escape.

Explicit non-claims: this slice does not claim x64 behavior changes, default
enablement, speedup or performance improvement, unified IR/VM, DynASM or
recorder retirement, full LuaJIT 3.0, general #2/#4/#5, strict-zero-UB,
hook-aware XI mcode, selfhost ASan, side traces, `string.dump`/auto-load, or
full Option A. M5-M9 remain bounded opt-in evidence slices; M10 and
peripheral expansion remain NO-GO; ARM64/RV64/selfhost/Platform Stage B-C
expansion remains frozen; C4=C5=0 remains a hard constraint.

## Gap List (Timeboxed B1 Static Review)

1. **Runtime `RET1` operand bounds:** in `src/lj_xi.c` the `XI_OP_RET1`
   handler copies `vnow[in->a]` without an explicit duplicate runtime
   `a < ndefs` bounds check; it relies on verified metadata. This is recorded
   as a gap, not claimed fixed or invented as a runtime guard.
2. **Non-exhaustive verifier literal mapping:** `verifier_check_id` records one
   representative exact error literal for a row's primary check class. It is
   not an exhaustive list of every verifier error branch touching that row;
   the checker validates the recorded value exists but does not prove
   per-branch completeness.
3. **Partially inspected M8 emitter tail:** within the CP3 timebox, the
   `xi_emit_m8_call` header/early checks and surrounding M8 guard emission were
   inspected, while its full inline body tail and a few late verifier/helper
   paths were not exhaustively re-read line by line. The M8 rows reflect
   observed headers, comments, and checks; a full line-by-line independent
   audit remains a follow-up gap.
4. **No runtime/compile validation in B1:** local checks cover shell syntax,
   the structural checker/self-test, and `doc_check.sh` only. No build,
   runtime differential, or negative mutation of individual implementation
   guard branches was run in this slice; B2/verification slices must provide
   that coverage before consolidation.
5. **Verification-owner reconciliation:** this slice adds metadata/scripts/docs
   and the required minimal `doc_check.sh`/README wiring in the metadata
   worktree. Frozen per-slice candidate manifests and combined-tree
   reconciliation remain owned by W3; no frozen manifest or verifier-owned
   proof is modified here.
6. **Implicit metadata reliance:** several rows inherit bounds/type/preq
   guarantees from the verifier rather than repeating them at runtime or JIT.
   Such rows are marked with the actual layer disposition (`reject` or
   unsupported leverage) rather than claiming new checks; these remain
   material for B2/B3 source-of-truth consolidation.
