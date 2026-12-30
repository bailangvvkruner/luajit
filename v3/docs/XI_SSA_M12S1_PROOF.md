# X64 W3 independent M12-S1 verification proof (PASS)

STATUS=PASS

This is the W3 verifier-owned independent verification proof for the M12-S1
bounded allocation/raw-store whole-function LXIR execution candidate
`68c54a6c8b0a367a2c0edf7fdcf736c8dd2c07f6` (tree
`4d1c7258052b61e1c375e886db10d641c8840aa7`, source epoch / numeric relver
`1798594139`, branch `v3/x64-m12s1`, worktree
`/workspace/luajit3/wt_x64_m12s1`). W3 reports independent verification
evidence only; the lead retains final acceptance, merge, and push decisions.
No S2/default promotion beyond this M12-S1 runtime-only scope, C4/C5,
unified-IR/full-LuaJIT-3.0, performance, cross-arch/selfhost/Platform,
hook-aware mcode, combined ASan+UBSan PASS, or push/merge claim is made.

## Verified identity and frozen boundary

- Base commit `fb5143b59b29b5008f24ed35a982878af2b65294`, tree
  `40cb39e04b84f655115d042d2a21608e8d046c4e`, relver `1798584786`; baseline
  manifest `v3/verify_m12s1/baseline_manifest.sha256` SHA-256
  `10a8448804498040f7c3d1ab7c4cc7a44b0243c7bfa30600127c7a7a6c2a8f44`
  (`STATUS=FROZEN`, 769 entries). W2 report `coord/x64/m12s1_impl.md`
  (`STATUS=CANDIDATE_READY`) was treated as implementation evidence only, not
  independent PASS.
- Candidate commit/tree/relver/subject above; clean committed worktree
  (`git status --porcelain` empty), exactly one commit from the base. Candidate
  diff vs base is exactly five allowed paths: modified `src/lj_xi.h`,
  `src/lj_xi.c`, `src/lj_xi_lower.c`; added `test/v3/xi_ssa_m12s1.lua` and
  `v3/docs/XI_SSA_M12S1.md`. No `src/vm_x64.dasc`, serializer, recorder, snap,
  trace, GC, dispatch, bytecode, legacy M11/M11-S2 or doc_check file changed.
  Host precheck logs `001_candidate_clean_freeze.log` and
  `002_host_boundary_precheck.log`: `DRIVER_BOUNDARY_OK changed=3 added=2`,
  `DRIVER_REQUIRED_OK count=31`, `DRIVER_ALL_OK`, `CHECKHOOK_SOURCE=PRESENT`.
- Verifier frozen candidate manifest
  `v3/verify_m12s1/candidate_manifest.sha256`: SHA-256
  `ea02449cf8d16e7ba78ce7e0ae9f3357142054808e71b41d3a404dc0774acdf7`,
  771 entries, `STATUS=FROZEN`, exact candidate commit/tree/relver above.
  Manifest checks PASS pre/post/final in every final remote gate; host
  fail-closed checks against the staged candidate snapshot PASS (`entries=771`)
  and deliberately fail on a mismatched root/manifest. Candidate source SHA-256
  values from independent clean build (`026_final_remote_build_68c54a6c.log`):
  `src/lj_xi.h` `52048ad6dc9dd14b1c5a0ad60c6df1b325331717454d97d89f8f77b3510954b5`,
  `src/lj_xi.c` `6c5227a802feaa2b5af77dd0fdf3279caa0127811afb4f823675b628d865a43c`,
  `src/lj_xi_lower.c` `1c0048ce9fa7c5dc690cf2c927b334b7bc5dce8b9f31a7e5a6f4295927a1a848`;
  added test/doc SHA-256
  `eddab1c33d2bbc07dc7e88076dacdfca3b9c1ea63a2069591b20eb5aefbfc57e` and
  `65ec943f2bfe1ca616b788f34793825d9120707903fe73684dc3ef4aaa81e08c`
  respectively.
- Official 2.1 oracle commit
  `b82d612fe6d4d9901e63cb9fb9d7ddd201b03180`, tree
  `08b6b9343928584ba1e650c3b56d0187a258ed05`, relver `1795877850`; oracle
  manifest `v3/verify_m12s1/oracle_manifest.sha256` SHA-256
  `9f5e02d67e50c3c76d01799b214f15bb6fbb5e61931cccf81248c00bcc2941ec`
  (`STATUS=FROZEN`, 231 entries), exact pre/post manifest checks in every gate.
  Independently clean-built oracle binary SHA-256
  `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`,
  version `LuaJIT 2.1.1795877850`.
- Remote exclusive workspace `luajit3_x64_m12s1_verify` was clean-synced from
  the staged committed candidate/oracle source and harness
  (`025_final_remote_sync_clean_68c54a6c.log`, `OWBUILD_SYNC_RC=0`), then built
  independently (`026_final_remote_build_68c54a6c.log`): `CLEAN_RC=0`,
  `BUILD_RC=0`, warnings/errors/rolling lines all `0`, driver required count
  31, checkhook source present, manifest pre/post/final PASS. Built candidate
  binary SHA-256
  `5eaa2a74f4d0a962eafae73af31694099e6abf267d00944dc2b7e706a85e0909`
  (matches W2 claim), version `LuaJIT 2.1.1798594139`; independently rechecked
  by `remote_probe.sh` (`ROOT_LUA_VERSION`, `ROOT_LUA_SHA256`).

## Verifier harness, diff, and harness history

Verifier branch `v3/x64-m12s1-verify` in
`/workspace/luajit3/wt_x64_m12s1_verify` (base `fb5143b5`) adds only the new
`v3/verify_m12s1/*` namespace, the verifier-owned
`test/v3/xi_ssa_m12s1_diff.lua`, and this proof. Harness commit
`3b8dba05bd87853f29847a25f0a4619fa53494e8` contains the final tested harness
and diff; this proof is a separate commit. `verifier_diff.lua` and
`test/v3/xi_ssa_m12s1_diff.lua` are byte-identical, SHA-256
`4b388b8cf80c9f97fc2676cc03f196e1c214c0347bc2ce78edf5666271aa30c3`; remote
runs executed the identical `verifier_diff.lua` copy. Legacy verifier files,
candidate source/tests/docs, historical M11/M11-S2 artifacts, `v3/scripts/
doc_check.sh`, and `/workspace/luajit3/integ` were not edited. No push, merge,
or CNB use was performed, and no credentials were printed.

The harness targets the distinct runtime-only
`xi.m12s1.optin/stats/statsreset` API, treats legacy `xi.m11`/`xi.m11s2` only
as compatibility context, uses fail-closed frozen manifests, and runs the
three-lane comparator over 14 probes (P01-P13; candidate default, genuine
`-joff`, official oracle). `candonly_` semantic keys are omitted from the
oracle lane and default/`-joff` must agree; canonical 10-counter stats are
required complete and exact. Harness selftests passed
(`024_harness_mutation_selftest.log`):
`MUTATION_SELFTEST_OK mutations=15 harness_tests=4`; shell `bash -n`, Python
compile, `git diff --check`, and candidate/oracle manifest checks passed.

Raw failed attempts were preserved and were verifier-harness-only repairs;
none weakened candidate requirements, and no candidate files were modified:
`005_remote_probes_68c54a6c.log` + `005_probe_first_run_logs/` (initial probe
assumption fixes), `008_remote_probes_probe_fix_68c54a6c.log` (remaining oracle
`candonly_`/predecline state fixes), `012_remote_legacy_68c54a6c.log` +
`012_legacy_first_run_logs/` (first verifier-diff allocation return-index
assertion fix), `016_remote_checkhook_68c54a6c.log` (failed only because a
clean sync removed the oracle before checkhook; corrected ordering runs
`remote_probe.sh` first), `018_remote_checkhook_final_68c54a6c.log` (checkhook
compare `FAIL reasons=11`, all in `probe_stats`/`probe_random` when an
accidental GC finalizer state was caught by the M12 entry gate; repaired
verifier-only by settling pending GC outside target calls), and
`021_remote_asan_only_68c54a6c.log` (ASan default `probe_serial` mutation case
caught a transient JIT hotcall trace state; repaired verifier-only by resetting
the JIT hotcount table immediately outside accepted-path target calls in
JIT-enabled lanes, skipped while debug hooks are installed). These are harness
hygiene fixes to measure the intended quiescent accepted path; the M12 entry
gate's hook/JIT/GC/finalizer declines remain independently exercised. All final
gates below were rerun after the last harness change, from a fresh clean sync.

## Independent functional and gate results

### Three-lane probes (final run)

`027_final_remote_probes_68c54a6c.log`: candidate manifest and oracle manifest
pre/post PASS; candidate binary SHA verified; clean oracle build
`ORACLE_CLEAN_BUILD_RC=0` with warnings/errors/rolling all `0` and binary
SHA-256 above; 42 probe runs (14 probes x default/`-joff`/oracle) all rc=0;
`COMPARE_STATUS=PASS probes=14 P=13`, compare report JSON
`status=PASS`, `reasons=[]` (raw report preserved in
`032_final_probe_compare_logs/`). Per-lane criteria counts (default and
`-joff` identical; oracle semantic-only) from the compare report:
P01=10, P02=23, P03=13, P04=14, P05=16, P06=10, P07=15, P08=18, P09=27,
P10=21, P11=6, P12=6, P13=21 (200 criteria per candidate lane, 0 failures;
probe totals sum 200 per lane). Highlights: P01 TNEW/TDUP shapes, `0x7ff ->
0x801`, fresh identities/no metatable/no wrapper, scalar/string/table template
parity and counts; P02 raw stores/new-key/growth/rehash/delete/alias/
caller-visible base/nil+NaN pre-effect; P03 white/black tables, barrier-only
rooting of new tables/strings, TDUP template/result survival, loops; P04
multi-effect exact-PC after-effect deopt/no-replay, metamethod once, threshold
store then TNEW delegation; P05 pre-effect declines for nil/NaN keys,
unsupported values/metatables/weak/non-table/unsupported operands and
threshold-exceeded TNEW/TDUP with oracle errors/states; P06 loops/PHIs/branches
and later-iteration exact-PC guard failure; P07 ordinary accepted no-GC-step
state invariance, weak-table decline, finalizer and allocator-limit/emergency
entry declines, forced GC parity; P08 line/count/return hooks, breakpoint,
hook errors/traceback/no C wrapper, metamethod original frame, comparison
errors, non-main thread; P09 negative opt-in rejections (calls, varargs,
upvalue/global, CAT/LEN, child/nojit/ILOOP/FFI/coroutine, unsupported keys)
and mutated/header/checksum/flags v4 blobs; P10/P11/P12 distinct API identity,
idempotence, legacy S1/S2/M2 surfaces immutable, all cross-mode conflict
directions rejecting without marker corruption, preload clear/fresh/re-opt-in
rules, v4/v5 no activation, serialized flags zero, canonical stats exact keys/
reset isolation/counter accounting/no leak; P13 deterministic xorshift32
randomized differential/property suite with negatives and forced-GC survival.

### Full legacy suite

`028_final_remote_legacy_68c54a6c.log`: candidate manifest pre/post PASS;
full `test/v3/run.sh` default + genuine `-joff` `RUN_SH_RC=0`; explicit
historical M0-M10, preload, post-M9, all differential suites default/`-joff`
passed; immutable M11/M11-S2 suites passed with exact legacy outputs; candidate
M12 test `test/v3/xi_ssa_m12s1.lua` default/`-joff` PASS (`M12S1_OK`); verifier
diff default/`-joff` rc=0, identical stdout SHA-256
`e99a6762f76f04ea10146107f897ed447f628d9f7aaa61cbbe2527efa6b22111`,
`M12S1_DIFF_OK checks=174 random=8 neg=10 legacy_v4=1 legacy_v5=1 ... alloc=1`;
M10 repeat stability 10/10 both lanes fail=0; `M12S1_LEGACY_GATE=PASS`.

### Enabled checkhook gate

`029_final_remote_checkhook_68c54a6c.log`: candidate/oracle manifests pre PASS
and candidate post PASS; clean checkhook build `CHECKHOOK_BUILD_RC=0` with
warning/error/rolling lines `0`; selftest PASS; 42/42 checkhook probe runs
rc=0; `CHECKHOOK_COMPARE_RC=0`, `COMPARE_STATUS=PASS probes=14 P=13`; all
default/`-joff` criteria PASS; verifier diff default/`-joff`/stdout parity
identical SHA above; legacy/M11/M11-S2/M12 smoke both lanes pass;
`M12S1_CHECKHOOK_GATE=PASS`.

### Scoped ASan-only gate and preserved combined nonclaim

`030_final_remote_asan_only_68c54a6c.log`: **official sanitizer gate is
AddressSanitizer-only** and passes. Scope `address-only`; build flags
`-fsanitize=address -fno-omit-frame-pointer`, link `-fsanitize=address`;
build/run `ASAN_OPTIONS=detect_leaks=0` (run also `halt_on_error=1`); clean
uninstrumented host-tool build rc=0 with 0 warnings/errors/rolling/ASan
diagnostics; target build rc=0 with 0 warnings/errors/rolling/ASan
diagnostics; ASan binary SHA-256
`70602be10360624e04950c74e6182d8c293e22d4d91d33031355e1e227884834`, version
`LuaJIT 2.1.1798594139`; selftest PASS; 42/42 probe runs rc=0, compare PASS;
verifier diff parity identical SHA; key legacy default/`-joff` smoke through
M12 PASS; manifest post PASS. Log line:
`M12S1_ASAN_GATE=PASS (scope=address-only; combined ASan+UBSan remains
separately FAIL)`.

The preserved wide combined ASan+UBSan script was also run for honest
nonclaim (`031_remote_asan_combined_preserved_68c54a6c.log`): scope
`address+undefined`, build rc=0, all 42 probes/compare PASS, but legacy smoke
`xi_ssa_m2.lua` default and `-joff` both fail on the pre-existing unchanged
baseline diagnostic `src/lj_func.c:153:46: runtime error: left shift of 49174
by 24 places cannot be represented in type 'int'`; exit rc=1
(`san=2 legacy=4`). This combined-wide result is **FAIL / NOT PASS**, is not
waived, is not the official scoped ASan-only gate, and no combined ASan+UBSan
PASS and no separate UBSan-only gate PASS is claimed.

## Contract, boundary, GC, exact-PC, mode/preload, and serialization audit

The independent source audit and probes agree on the following M12-S1
contract:

- **Boundary/runtime-only shape:** exact allowed files only; existing v4 LXIR
  consumed without new LXIR opcodes/version, no XIB1 format/serializer source
  change, whole-function entry only for eligible fixed-argument prototypes
  with no VARARG/CHILD/FFI/NOJIT/ILOOP flags and zero callframe sidecars.
  TNEW/TDUP and raw stores use official allocation/table helpers; no
  metatable/weak-table store path, no upvalue/global writes, calls, varargs,
  CAT, or LEN are admitted.
- **GC barriers/rooting:** accepted alloc/store paths allocate/grow/store
  through official helpers/barriers after guards; black/white/barrier-only
  rooting and TDUP template/result survival probes pass under forced GC. The
  entry gate declines pre-effect for hooks/breakpoints, active JIT trace
  state/jit_base, non-main threads, GC busy/allocator-limit/limit-pending/
  finalize state and excluded prototype flags; accepted LXIR performs no GC
  steps and threshold checks delegate at exact source PC to bytecode/VM.
  P07 also verifies finalizer, weak, allocator-limit/emergency, and forced-GC
  parity; P05 verifies pre-effect exact-PC decline/table-state preservation.
- **Exact-PC deopt/no-replay and counters:** postcommit/after-effect tests
  verify alloc/store commits still count after later guard failure/error,
  `entry_executed` counts successful completions only, postcommit/guard
  failure/deopt/decline counters match observed paths, all alloc/store
  effects occur exactly once, and `entry_replays` remains zero across probes,
  random suite and candidate tests. Metadata guard-mask/preflight mismatch
  paths are fail-closed by whole-ledger source audit plus independent
  malformed/mutated sidecar/activation probes; no private core hooks or
  unexecuted runtime metadata-injection probe is claimed.
- **Mode/API/legacy/preload/serialization:** distinct runtime-only
  `xi.m12s1` namespace and 10 canonical counters with isolated reset; legacy
  `xi.m11`/`xi.m11s2`/M2 surfaces immutable; active cross-mode conflicts all
  directions reject without mutating marker/registry/blob/counters; serialized
  flags remain zero; nonzero flags and mutated/truncated/wrong-header/format/
  version/checksum/payload v4 blobs (including valid-CRC opcode/PC/constant/
  table-index/length changes) fail closed pre-effect on fresh and active
  targets; v4/v5 blobs never activate M12 entry; same-blob preload clears
  active M12 marker/registry with byte identity preserved, failed/different
  preload clears nothing, fresh preload never activates, re-opt-in is clean;
  Plan 4.4 S1/S2 clear-then-opt-in routes remain immutable. Runtime-only M12
  marker/provenance/metadata are not serialized and registry cleanup is tied
  to prototype sidecar teardown (`lj_xi_free`).

## Cleanup proof and explicit nonclaims

`033_final_remote_cleanup_proof_68c54a6c.log`: host inspection via `owbuild
ssh` with outer flock/inner timeout recorded truthful first scan: Docker
available, 6 unrelated containers total (1 running, 5 stopped), matching
mount-source `0`, matching name `0`, active `/proc` cmdline matches `0`,
`/tmp/lj3_m12s1_*` leftovers before/after `0/0`; no orphan verifier container
needed removal; remote workspace removed (`REMOVED=1`,
`AFTER_PRESENT=0`); second pre-scan matched `0`; immediate recheck still saw
the 6 unrelated containers preserved with mount matches `0`, name matches `0`,
proc matches `0`, tmp leftovers `0`, workspace absent; `REMOTE_CLEANUP_PROOF=
PASS`, `OWBUILD_CLEANUP_RC=0`.

The verifier did not build or execute LuaJIT locally, did not edit
`/workspace/luajit3/integ`, candidate files, legacy documentation/verifier/
manifests, or old artifacts, and did not merge or push. All remote operations
used `owbuild.py` with outer `flock /workspace/luajit3/run.lock` and inner
remote `timeout` in exclusive workspace `luajit3_x64_m12s1_verify`.
Explicit nonclaims: only x64 GC64 Linux runtime-only M12-S1 is verified; no
S2/default promotion, C4/C5, unified-IR/full-LuaJIT-3.0, performance,
cross-arch/selfhost/Platform, hook-aware mcode, combined ASan+UBSan PASS, or
metadata-injection probe claim. Evidence logs/report are under
`/workspace/luajit3/coord/x64/m12s1_verify_logs/` and
`/workspace/luajit3/coord/x64/m12s1_verify.md`; lead acceptance remains final.
