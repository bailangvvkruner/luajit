# XI-SSA post-M9 fix verification proof (PREP scaffold)

STATUS=PREP_PENDING
SCOPE=post-M9 fix candidate-cycle independent verification preparation
BASE=4b43a13daf3bbce36b248efdcf53fc4a5cf9a930
BASE_TREE=7a088af5c5139ae582fd9be3d94345d4a1870e4a
VERIFIER_BRANCH=v3/x64-postm9-fix-verify
VERIFIER_NAMESPACE=v3/verify_postm9_fix/
APPROVED_CHANGE_AREAS=CORE-01,CORE-03,CORE-08,BLD-02
MANIFEST_STATUS=PENDING_FREEZE
CANDIDATE_FREEZE=PENDING
INDEPENDENT_VERIFICATION=PENDING

## Preparation state

This file is a verifier-owned PREP scaffold created on the W3 verification-prep
branch before the W2 post-M9 fix candidate is frozen for verification. It does
not claim PASS, independent verification, merge, or push acceptance. The frozen
candidate manifest template contains 26 `<PENDING_FREEZE>` entries and the gate
values template contains pending placeholders; no candidate hashes or measured
gate values are invented here.

Prep planned document/test counts for the candidate cycle are **70 scripts**,
24 `xi_ssa_*.lua` files, quick 68 scripts x2 modes (136 invocations), default
140 invocations, and ASan 71 files x2 = 142 invocations. Historical M9 merged
integration counts 68/22/66/136/69x2=138 remain historical records; M8/M9
manifests, proofs, tests, trace/IR audits, gate values and evidence bytes are
immutable and pinned by SHA-256 in verifier scripts and `doc_check.sh`.
Historical manifest mismatches are allowed only for explicitly approved changed
paths when a valid frozen new manifest contains the exact current hash and the
old manifest bytes match their pinned SHA-256 (fail-closed, never blanket).

## Required prep artifacts

- `v3/verify_postm9_fix/manifest_check.sh`: fail-closed 26-entry candidate
  manifest parser (pending template vs frozen exact hashes; verifier-owned paths
  forbidden).
- `v3/verify_postm9_fix/source_docs_audit.sh`: source boundary/base aggregate,
  immutable M8/M9 pins, CORE-01 shared hookmask guard wiring, CORE-03 unordered
  NaN comparison semantics, CORE-08 cleanup, BLD-02 direct-include dependencies,
  serializer/flag invariants and candidate doc/test checks.
- `v3/verify_postm9_fix/remote_build.sh`: numeric `POSTM9_RELVER` and
  fail-closed manifest checks independent of `BUILD_RC` (manifest failures exit 2).
- `v3/verify_postm9_fix/remote_verify_core.sh`: M0-M9 plus new diff default/`-joff`
  stdout SHA identity, post-M9 source audit, M9 historical trace/IR/pre-S2
  regression, M8-M5 historical regressions, M9 history identity check.
- `v3/verify_postm9_fix/checkhook_gate.sh`, `checkhook_probe.lua`,
  `checkhook_ir_audit.lua`: isolated static checkhook build, M0-M9 and candidate
  tests default/`-joff`, M3-M9 plus new diff stdout SHA parity, default vs
  checkhook new-diff parity, volatile hookmask XLOAD/BAND/EQ guard audit, and
  line/count hook hits>0 exact result parity plus non-idempotent store
  no-replay checks.
- `test/v3/xi_ssa_postm9_fix_diff.lua`: independent deterministic oracle for
  CORE-03 LT/LE/GT/GE unordered NaN semantics (known and runtime branches, +/-0,
  +/-inf, equal/finite, mixed string/number errors), default-build trace smoke,
  M6 parameter-store no-replay smoke and M8 reject literal stability.
- `v3/verify_postm9_fix/remote_probe.sh` and `remote_cleanup.sh`: fail-closed
  manifest/gate guards, workload smoke and temp-artifact cleanup proof.
- `m9_history_check.sh`: immutable M9 historical manifest/proof/test/gate checks
  with exact new-manifest supersession only.

## Remaining freeze checklist (prep exit criteria)

1. W2 freeze the candidate commit/tree and fill all 26 exact SHA-256 entries in
   `v3/verify_postm9_fix/frozen_candidate.sha256`; remove all `<PENDING_FREEZE>`
   placeholders.
2. Insert the approved candidate doc `v3/docs/XI_SSA_POSTM9_FIX.md` and candidate
   test `test/v3/xi_ssa_postm9_fix.lua`; keep verifier-owned diff/proof and
   immutable M8/M9 artifacts out of the candidate manifest.
3. Pin numeric `POSTM9_RELVER` and fill measured `v3/verify_postm9_fix/gate_values.txt`
   keys with `status=FROZEN`; run `manifest_check.sh`, `remote_build.sh`,
   `remote_verify_core.sh`, `remote_checkhook.sh`, `remote_probe.sh`,
   `remote_cleanup.sh` and source/docs audit on the frozen candidate.
4. Verify default and checkhook builds produce identical new-diff stdout by
   mode, checkhook IR audit sees volatile hookmask XLOAD/BAND/EQ guard before
   loop effects, and line/count hooks show hits>0 exact result parity with
   non-idempotent store no-replay.
5. Update this proof from `STATUS=PREP_PENDING` only after independent remote
   verification records actual commands/results; never claim PASS before then.

## Deferred optional prep items

Optional remote determinism/repeat/ASan/stress wrappers and a dedicated post-M9
`pre_s2_probe_audit.sh` are deferred until candidate freeze; the essential
fail-closed build/core/checkhook/probe/cleanup scripts are present in this prep
commit.
