# X64 W3 independent M11-S2 verification proof (PASS)

STATUS=PASS

This is the W3 verifier-owned independent verification proof for the M11-S2
whole-function string/table/upvalue LXIR execution candidate
`2ac65243635370832242161da918b284b1915069` (tree
`0d84510d4dab55846ae8b9719b07a3146174b14e`, source epoch / numeric relver
`1798582041`, branch `v3/x64-m11s2`, worktree
`/workspace/luajit3/wt_x64_m11s2`). W3 reports verification evidence only; the
lead retains final acceptance, merge, and push decisions. No S2/default
promotion beyond this M11-S2 scope, C4/C5, unified-IR/full-3.0, performance,
cross-arch/selfhost/Platform, hook-aware mcode, or push/merge claim is made.

## Superseded blocker candidate (historical record)

Candidate `01ea370afdb467cd0140b90b87d280134c682169` (tree
`0e8a4aadd9761c505a7478e4115edfe143b29082`, relver `1798578608`, manifest SHA
`4d0337c36fd1a8094ef442544970d4fe1ea17093df9fb21f6c4ee518273e8fb2`) is
preserved as **BLOCKED / NOT PASS**, not accepted. The tracker confirmed the
Plan 4.4 cross-mode blocker: a legacy-compatible numeric loop with ordered
comparison against a parameter (`while i <= n`) freshly preloaded as legacy
format 2/version 4/flags 0, followed by `xi.m11s2.optin(f)` acceptance, then
failed `xi.dump` and same-blob `xi.preload` with `bad parameter guard metadata`
while leaving the S2 marker active; the S1-clear -> S2-optin route was also
affected. Tracker evidence
`coord/x64/m11s2_track_report.md` (`GATE_VERDICT=NOT PASS`,
`STATUS=BLOCKER_CONFIRMED`, `CANDIDATE_FIX_REQUIRED=true`) and lead decision
`coord/x64/m11_s2_logs/005_tracker_blocker_lead_decision.log` were followed.
Old verifier logs `coord/x64/m11s2_verify_logs/001_*` through `016_*`, the
existing frozen manifest `coord/x64/m11s2_verify_logs` history / verifier
commit `4b35fa3b`, and all W2/tracker historical artifacts are preserved
unchanged. W3 did not modify the candidate worktree, candidate files, legacy
M11-S1 artifacts, or historical proofs/manifests, and did not accept
`01ea370a`.

W2 published replacement fix candidate `2ac65243` in
`coord/x64/m11_s2_logs/006_w2_fix_candidate_ready.log` and
`coord/x64/m11s2_impl.md`. The fix in `src/lj_xi_lower.c` makes S2
verification accept stored parameter-guard metadata only when it matches the
exact S2 derivation or the exact legacy derivation from the same IR, while
still rejecting malformed metadata. W3 verified this independently through
the explicit regression routes below; W2 claims were not accepted unverified.

## Verified identity and frozen boundary

- Base commit `bba5bb9d0ba3c6e0fd9a3caf4df414ef3013afa2`, tree
  `5b27be1590ce49d69a6b881e62b8bc5f7605f3d0`, relver `1798576137`; baseline
  manifest `v3/verify_m11s2/baseline_manifest.sha256` SHA-256
  `c5a53e1aec55a0a49760d583007851dbdfa30af8d9e5fad80cf5efc94bfab711`
  (732 entries, `STATUS=FROZEN`).
- Candidate commit `2ac65243635370832242161da918b284b1915069`, tree
  `0d84510d4dab55846ae8b9719b07a3146174b14e`, epoch `1798582041`, clean
  committed worktree (`git status --porcelain` empty). Candidate diff vs base
  is exactly five allowed paths: modified `src/lj_xi.c`, `src/lj_xi.h`,
  `src/lj_xi_lower.c`, added `test/v3/xi_ssa_m11s2.lua`, added
  `v3/docs/XI_SSA_M11S2.md`; no legacy/historical/serializer/recorder/core
  file was changed. Host boundary precheck log
  `019_host_boundary_precheck_2ac65243.log`: `DRIVER_BOUNDARY_OK changed=3
  added=2`, exact-SHA manifest PASS. `src/lj_func.c` SHA-256
  `5296cf5eae9fcb6ee5b78dbbb790bf6c43d26096cc6a7c75bd046d8de1ac31e9` and
  `src/lj_parse.c` SHA-256
  `963ff8e35187224735ba0d424cfdeb08c01e51d8fd0a9279b2748ca56c61378d` are
  byte-identical between base `bba5bb9d` and candidate `2ac65243` (log `038`).
- Verifier frozen candidate manifest
  `v3/verify_m11s2/candidate_manifest.sha256`: 734 entries, SHA-256
  `526357215fe57d1e013a3d9cfc1664b32b9b0b29546d11ed62d8f009fdec1fa6`,
  `STATUS=FROZEN`, exact candidate commit/tree/relver above; freeze log
  `017_candidate_clean_freeze_2ac65243.log`. Manifest check PASS pre/post and
  final in all remote gates; final stage log
  `026_stage_rebuild_4dee1c23_2ac65243.log` records 1001 stage files, zero
  symlinks, zero real `.git` dirs, zero `__pycache__`, zero `.probes_tmp`,
  both candidate and oracle manifests PASS, and `DRIVER_REQUIRED_OK count=29`,
  with `probe_serial.lua` SHA-256
  `8b2a801f3a7bd732edf02ec2dd2114a9f0ceebae5d9142f67c45be6e28b7eb4b`,
  `compare_lanes.py` SHA-256
  `223061e4eec50b6c7f24ee5bef297bf88c3a79cfc4704bcb58fa03b3e121f7de`, and
  verifier diff `test/v3/xi_ssa_m11s2_diff.lua` SHA-256
  `ce9d4070ac746c31420affe82c45c52b0201b7e412dc7bc74f47fe61675e24d4`
  (matching committed verifier HEAD `4dee1c23...`).
- Official 2.1 oracle commit
  `b82d612fe6d4d9901e63cb9fb9d7ddd201b03180`, tree
  `08b6b9343928584ba1e650c3b56d0187a258ed05`, relver `1795877850`; oracle
  manifest SHA-256
  `a0ba5101a90ad91d0ca23189c678bc174a13fdd7ac60099832f5bd3e8571e285`
  (231 entries); independently built oracle binary SHA-256
  `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`,
  version `LuaJIT 2.1.1795877850` (logs `029`, `031`, `032`).
- Independent remote clean sync and clean build of the exact candidate tree
  (logs `027_remote_sync_clean_final_2ac65243.log`,
  `028_remote_build_final_2ac65243.log`): host boundary precheck acknowledged;
  manifest pre/post/final PASS; `CLEAN_RC=0`, `BUILD_RC=0`,
  warnings/errors/rolling lines all 0; `DRIVER_required_RC=0` with 29 required
  files; `CHECKHOOK_SOURCE=PRESENT`; built binary SHA-256
  `51c4b35bf653de3255adef993f5ae601f2b5a64e1c0e9bdec54aa104f352bfdb`,
  version `LuaJIT 2.1.1798582041`. Candidate worktree source hashes match the
  build log (`lj_xi.h` `10b849f6...`, `lj_xi.c` `0f848019...`,
  `lj_xi_lower.c` `671148c6...`); candidate test/doc hashes are
  `d9c9dbe9...` and `1bc14bdf...` respectively.

## Verifier harness and diff

Verifier branch `v3/x64-m11s2-verify` in
`/workspace/luajit3/wt_x64_m11s2_verify` (base `bba5bb9d`) added only the new
namespace `v3/verify_m11s2/*`, verifier-owned
`test/v3/xi_ssa_m11s2_diff.lua`, and this proof. Legacy `v3/verify_m11/*`,
`v3/docs/XI_SSA_M11*`, `test/v3/xi_ssa_m11.lua`,
`test/v3/xi_ssa_m11_diff.lua`, `v3/scripts/doc_check.sh`, historical manifests
and proofs, and all candidate files were left untouched. Verifier history:
`bcc1713c` (fail-closed S2 harness + diff), `4b35fa3b` (superseded candidate
manifest), `736b5eac` (M11-S2 oracle manifest pin), `3f2b0e61` (probe harness
repairs; fail-closed stats metadata), `8580f6b0` (paramreq blocker regression
coverage + new candidate manifest), `edf40c4a` / `4dee1c23` (S2 diff fixes;
oracle multi-return preservation), followed by the proof commit. Harness
selftests passed (`MUTATION_SELFTEST_OK mutations=15 harness_tests=4`; shell
`bash -n` and Python compile clean; `git diff --check` clean).

The harness targets only the distinct runtime-only
`xi.m11s2.optin/stats/statsreset` API; legacy `xi.m11.*` is observed
separately as regression context; probes never import candidate source or
fall back to `xi.m11` for S2 results. Comparator requires P1–P12 and S1–S13
coverage, exact default/`-joff`/oracle lane and API identity, empty stderr,
zero probe exits, complete canonical stat records, no harness errors, and
semantic equality; `candonly_` semantic keys are allowed only for
`probe_serial` and `probe_noalloc`.

## Blocker-fix and Plan 4.4 adversarial verification

Fetched remote criterion evidence is preserved in log `038` and probe logs
`029`. In both default and genuine `-joff` lanes, all of the following PASS:

- `probe_serial/S9/legacy_preq_s2_optin_dump_preload_identity` (`P13`/S9
  regression route): legacy numeric-loop function with parameter-bound
  ordered comparison (`while i <= n`) is freshly preloaded as legacy
  format 2/version 4/flags 0; no S2 entry activation; after
  `xi.m11s2.optin(f)` returns identity and executes once, `xi.dump(f)` and
  same-blob `xi.preload(f, blob)` succeed byte-identically, clear the S2
  marker/registry, leave semantics untouched, and permit clean re-opt-in and
  final clear.
- `probe_serial/P10/legacy_preq_fresh_preload_no_entry` and
  `probe_serial/P12/legacy_preq_s2_optin_reoptin_clear_clean` PASS in both
  lanes; `probe_serial/S9/same_blob_preload_clears_s2_marker`,
  `probe_serial/P12/s2_reoptin_after_preload_clean`, and
  `probe_serial/S9/same_blob_preload_clears_s1_marker` PASS.
- `probe_serial/S9/legacy_v4_blob_no_s2_activation` and
  `legacy_v5_blob_no_s2_activation` PASS with flags 0, no S2 entry activation,
  and byte-identical dump/preload; fresh legacy v5 preload has zero entry
  counters.
- `probe_serial/S9/fresh_generalized_blob_preload_clear_identity`,
  `P10/fresh_generalized_preload_no_activation`, and
  `P12/fresh_generalized_reoptin_clean` PASS: a constant-bound generalized
  string-key loop fresh-preloads as a legacy sidecar with no S2 activation,
  re-opt-in executes exactly twice, subsequent clear leaves zero entry
  counters, and blob bytes are preserved.
- `probe_serial/S9/legacy_s1_clear_then_s2_optin_dump_identity`,
  `P12/cross_api_after_s1_clear_s2_optin_works`, and
  `P10/legacy_s1_preload_clearing_isolated_stats` PASS: S1-clear ->
  S2-optin dump/preload identity holds and stats stay isolated.
- `probe_serial/S9/malformed_parameter_metadata_fail_closed`,
  `P9/malformed_paramreq_pre_effect_reject`,
  `P10/malformed_preq_preserves_active_leaves_fresh_untouched`,
  `P12/malformed_preq_reject_then_valid_clear_clean`,
  `S9/metadata_mutation_fail_closed`,
  `P9/blob_flags_nonzero_rejected_pre_effect`,
  `P10/failed_preload_preserves_s2_marker`, and
  `P12/metadata_failed_preload_clears_nothing` PASS: malformed stored preq
  bytes with recomputed valid CRC and all tested metadata/flag mutations
  fail closed before effect on fresh/active targets without partial
  attachment; failed preload clears nothing; a valid same-blob preload then
  clears cleanly.
- `probe_serial/P10/s2_blob_flags_zero_and_no_activation` PASS: the S2
  runtime marker/provenance is never serialized; serialized flags remain 0;
  nonzero blob flags are rejected on fresh and active targets.

## Three-lane P1–P12 / S1–S13 gate

Log `029_remote_probes_final_2ac65243.log`, fetched raw reports in
`034_fetch_final_remote_logs.log` and evidence appendix `038`:

- 36 probe runs: 12 probes × default (`-j` enabled), genuine `-joff`, and
  official oracle lane, all `rc=0`, empty stderr, zero harness errors, all
  `PROBE_DONE failures=0`.
- `COMPARE_RC=0`, `COMPARE_STATUS=PASS probes=12 P=12 S=13`; every criterion
  PASS in both candidate lanes: `crit_pass=213 crit_fail=0` default and
  `crit_pass=213 crit_fail=0` `-joff`; oracle lane provides semantic controls
  only (0 criterion failures).
- `PHASES_DEFAULT` and `PHASES_JOFF` both list all P1–P12 and S1–S13
  (alphabetical: P1,P10,P11,P12,P2,P3,P4,P5,P6,P7,P8,P9,S1,S10,S11,S12,S13,
  S2,S3,S4,S5,S6,S7,S8,S9). Identical phase totals both candidate lanes:
  `P1=7 P2=15 P3=21 P4=10 P5=3 P6=2 P7=4 P8=5 P9=24 P10=8 P11=27 P12=15`.
- Coverage includes string constants/equality/relational via official
  no-allocation helpers or fail-closed rejection; fixed/dynamic
  string-key `TGETS`/`TSETS` guards and effects; read-only `GETUPVAL` and
  `SETUPVAL` rejection; effect-then-deopt no replay/live state; CFG/branches/
  loops/args/multiret/early returns; debug/traceback without C wrapper;
  hooks active/prewarm decline and hook-error parity; negative pre-effect
  rejection; legacy v4/v5 and malformed blob fail-closed non-activation;
  deterministic randomized differential (`probe_random`); no-replay counters;
  and default vs `-joff` parity. `M11S2_PROBE_GATE=PASS`.

## Full regression, checkhook, and separated memory-safety gates

- Full legacy/regression gate (log `030_remote_legacy_final_2ac65243.log`):
  `test/v3/run.sh` `RUN_SH_RC=0` (150 header lines / 75 scripts in this
  verifier stage, i.e. candidate's full suite plus verifier-owned S2 diff;
  zero `^FAIL` lines). Explicit historical M0–M10/preload/post-M9 tests all
  pass both default/`-joff`; immutable `test/v3/xi_ssa_m11.lua` passes
  unchanged both lanes (`M11_OK executed=1 deopts=1 rejected=6 replays=0`);
  candidate `test/v3/xi_ssa_m11s2.lua` passes both lanes
  (`M11S2_OK compiled=0 executed=0 deopts=0 rejected=0`); verifier-owned
  `xi_ssa_m11s2_diff.lua` passes both lanes
  (`M11S2_DIFF_OK checks=166 random=8 neg=12 legacy_v4=1 legacy_v5=1
  s2_string=1 s2_table=1 s2_upval=1`) with identical stdout SHA-256
  `aaef9b58127c2e73defdf80c6247642d7be208db26873716ac84129c9f1bff25`;
  M10 repeat stability x10 both lanes `fail=0`; manifest post PASS;
  `M11S2_LEGACY_GATE=PASS`.
- Scoped checkhook gate (log `031_remote_checkhook_final_2ac65243.log`):
  isolated static `-DLUAJIT_ENABLE_CHECKHOOK` build against pinned oracle rc0
  with zero warnings/errors/rolling; checkhook binary SHA-256
  `0dec2558e704fa39733d57ae70eeedb081271261eb760bc7adcfddad68d0cfff`,
  version `LuaJIT 2.1.1798582041`; selftest true; all 36 probe runs rc0;
  `CHECKHOOK_COMPARE_RC=0`, `COMPARE_STATUS=PASS probes=12 P=12 S=13`, all
  phase coverage; verifier diff checkhook-default/checkhook-`-joff`/default
  stdout SHA parity `aaef9b58...`; checkhook smoke passes for historical
  M0–M10/preload, immutable S1 `xi_ssa_m11.lua` both lanes, and candidate S2
  `xi_ssa_m11s2.lua` both lanes; `M11S2_CHECKHOOK_GATE=PASS`. No hook-aware
  mcode claim.
- Official scoped AddressSanitizer-only memory-safety gate (log
  `032_remote_asan_final_2ac65243.log`, per lead decision and
  `BASELINE_UBSAN_DIAGNOSTICS.md`): `ASAN_SCOPE=address-only`,
  `ASAN_BUILD_OPTIONS=detect_leaks=0`, clean uninstrumented host tools rc0
  diagnostics=0; target build rc0 with zero warnings/errors/rolling/ASan
  diagnostics; ASan binary SHA-256
  `2df2b0581d99fe8d679f7e4d3f1af96a453ad4fdbb8ad4882e97167f45de1516`,
  version `LuaJIT 2.1.1798582041`; selftest true; all 36 probe runs rc0;
  `ASAN_COMPARE_RC=0`, `COMPARE_STATUS=PASS probes=12 P=12 S=13`,
  `crit_pass=213 crit_fail=0` each candidate lane; verifier diff
  ASan-default/ASan-`-joff`/uninstrumented-default stdout SHA parity
  `aaef9b58...`; key legacy smoke M0/M1/M2/preload/M10, immutable S1 M11,
  and candidate S2 default/`-joff` all pass with zero ASan diagnostics and
  empty stderr; `M11S2_ASAN_GATE=PASS (scope=address-only; combined
  ASan+UBSan remains separately FAIL)`.
- Combined wide ASan+UBSan script is preserved and explicitly **NOT PASS**
  (log `033_remote_asan_combined_preserved_2ac65243.log`): its build,
  selftest, probes, comparator, and verifier diff pass, but legacy smoke
  `xi_ssa_m2.lua` in both default/`-joff` triggers pre-existing baseline UBSan
  `src/lj_func.c:153:46: runtime error: left shift of 49174 by 24 places
  cannot be represented in type 'int'` (`san=2 legacy=4`,
  `OWBUILD_ASAN_COMBINED_RC=1`). `src/lj_func.c` is byte-identical to base
  `bba5bb9d` (hash in log `038`), was not modified or waived, and this
  combined-wide failure is not a waiver or an ASan-only PASS claim.

## Remote cleanup proof and final state

- Successful final cleanup log `037_remote_cleanup_final_2ac65243.log`:
  remote host workspace
  `/data/openwrt-build/workspaces/luajit3_x64_m11s2_verify` present=1;
  Docker available=1, total containers=6 (1 running, 5 stopped unrelated),
  mount-source matches=0, name matches=0, `/proc` cmdline matches=0; host
  `/tmp/lj3_m11s2_*` before/after=0; workspace removed=1 and after present=0;
  immediate recheck total containers=6 (1 running, 5 stopped), mount/name/
  `/proc` matches=0, tmp leftovers=0; `REMOTE_CLEANUP_PROOF=PASS`,
  `CLEANUP_RC=0`.
- Earlier cleanup invocation attempts log `035` (empty stdin, no script
  execution) and log `036` (SSH broken-pipe with oversized inline payload) are
  preserved as failed attempts; log `037` invoked the already-synced script
  path on the host and produced the verified proof. No idle/orphan
  containers or matching host processes/workspace/tmp files remain; no
  unrelated running container was stopped.
- Remote proof logs were fetched before cleanup (log `034`), with key report
  evidence preserved in log `038`. Local temporary fetch/staging directories
  were used only for verification and removed/cleaned; verifier worktree is
  committed and clean after the proof commit; no `__pycache__` or
  `.probes_tmp` remains. Historical `01ea370a` logs and artifacts are intact.

## Final status

All required M11-S2 scoped gates on exact candidate `2ac65243` and frozen
manifest `526357215fe57d1e013a3d9cfc1664b32b9b0b29546d11ed62d8f009fdec1fa6`
passed: independent clean remote build with matching binary SHA, three-lane
P1–P12/S1–S13 probes (all criteria PASS default and genuine `-joff`, oracle
semantic parity), exact blocker/Plan 4.4 regression routes including
parameter-guard cross-mode dump/preload identity and S1-clear -> S2-optin,
full `test/v3/run.sh` plus explicit legacy/immutable S1 and verifier diff,
scoped checkhook gate, AddressSanitizer-only scoped memory gate, and cleanup
with immediate recheck. Combined ASan+UBSan baseline diagnostics remain
honestly reported as NOT PASS, not waived. Historical superseded candidate
`01ea370a` remains BLOCKED/NOT PASS and is not accepted. `STATUS=PASS`
applies only to the scoped M11-S2 verification above; no broader promotion
or push/merge is claimed.
