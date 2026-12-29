# X64 W3 independent M11-S1 verification proof (PASS)

STATUS=PASS

This is the W3 verifier-owned independent verification proof for the M11-S1
single-frame whole-function LXIR execution candidate
`dcf692a200fa3dd1f01c529fa09c912f03152a9a` (tree
`e00cf014a971d2074153f6ad27168f0dd4eac0e5`, source epoch / numeric relver
`1798572682`, branch `v3/x64-m11`, worktree
`/workspace/luajit3/wt_x64_m11`). W3 reports verification evidence only; the
lead retains final acceptance, merge, and push decisions. No S2/default
promotion, C4/C5, unified-IR/full-3.0, performance, cross-arch/selfhost/Platform
claim, or push/merge was made.

## Historical blocker record and replacement candidate

The previous candidate `e016b456a754d34b3bf9334c4ace240d82555672` (tree
`a725e75e15e5fcf4327d9036692204421b00c306`, relver `1798567302`, manifest SHA
`b6a5e5597407100eb0dfcccc978c8de7156891d36c521e413cb6d910de8c46ed`) was
reported honestly as `STATUS=BLOCKED`, not PASS:
`probe_serial/P9/same_blob_preload_clears_existing_marker FAIL` for both
default and `-joff` (Plan section 4.4 clear-on-preload contract violation),
plus combined ASan+UBSan baseline UBSan diagnostics. Those historical failure
logs (`coord/x64/m11_verify_logs/029...`, `039...`, `040...`, and the archived
old manifest `coord/x64/m11_verify_logs/old_candidate_manifest_e016b456.sha256`)
are preserved unchanged; old manifest hash is also preserved in log `043`.

Lead decision `coord/x64/m11_s1_logs/004_lead_decision_blocker1_fix_blocker2_scope.log`
classified blocker 1 as a genuine candidate contract violation requiring a
fix and clarified blocker 2 as an ASan-only scoped gate (not a waiver).
W2 published replacement candidate `dcf692a2` with
`coord/x64/m11_impl.md STATUS=CANDIDATE_READY`; W2 did not edit verifier files.

## Verified identity and frozen boundary

- Base commit `293fd6999b246aa85f3e309ac99ffcb38d109565`, tree
  `1e16fa8b9ec479f9ab1f95c01d3552f98fab0cef`, relver `1798555935`; baseline
  manifest `5db3969e00a3549265465fb6fbb94d8678dda46ea38be291c460abb3a543b170`
  (699 entries).
- Replacement candidate commit
  `dcf692a200fa3dd1f01c529fa09c912f03152a9a`, tree
  `e00cf014a971d2074153f6ad27168f0dd4eac0e5`, epoch `1798572682`, clean
  committed worktree. Candidate diff vs base is the seven allowed paths:
  `src/Makefile.dep`, `src/lj_xi.c`, `src/lj_xi.h`, `src/lj_xi_lower.c`,
  `src/vm_x64.dasc`, `test/v3/xi_ssa_m11.lua`, `v3/docs/XI_SSA_M11.md`; no
  optional handshake/serializer/recorder/historical/candidate-proof paths were
  changed. `DRIVER_BOUNDARY_OK changed=5 added=2` with exact-SHA manifest PASS.
- Verifier frozen candidate manifest
  `v3/verify_m11/candidate_manifest.sha256`: 701 entries, SHA-256
  `1ed7effd3485495329fb58c71871e5a0c484e26c1a300cd1653812b8be8ca245`,
  sidecar SHA-256 `a8cc1ed7be7457afcd6e4bea200c4ad97cde598224995f6968791a12fb417d2c`,
  `STATUS=FROZEN`, exact commit/tree/relver above. Freeze and boundary log:
  `coord/x64/m11_verify_logs/047_new_candidate_dcf_freeze_and_boundary.log`.
- Official 2.1 oracle commit
  `b82d612fe6d4d9901e63cb9fb9d7ddd201b03180`, tree
  `08b6b9343928584ba1e650c3b56d0187a258ed05`, relver `1795877850`; oracle
  manifest SHA-256
  `7c90d23a17eebfaa48e115cb246cf70128a9fc4d73fb00269325b0e3107af100`
  (231 entries); independent fresh oracle binary SHA-256
  `36aa6b39cdb975aa1049a89bec3a8afdff45afcaa82347b33738a4c3f9791998`,
  version `LuaJIT 2.1.1795877850`.
- Independent remote clean build of exact candidate tree (log
  `054_remote_build_dcf692a2_after_host_precheck.log`): manifest pre/post/final
  PASS; `CLEAN_RC=0`, `BUILD_RC=0`, warnings/errors/rolling all 0; binary
  SHA-256 `3a52c13da9493e9e0bada45e415cd65ebfe9ea54942a25abe761a6eb5000b216`,
  version `LuaJIT 2.1.1798572682`. Preceded by host boundary precheck log `053`
  and preserved failed build attempt log `051` (missing precheck env), plus
  failed manifest-pin precheck log `052`.
- Verifier history: harness commits `543c22d1` (ASan-only separation and
  baseline record), `f563402a` (dcf692a2 manifest freeze/baseline invariance),
  and `0ec4c9fb` (adversarial `XI_F_M11_VERIFIED` probe coverage); prior
  harness fixes `0b4b0343`, `e54752df`, `3b759892` preserved. W3 edited only
  `v3/verify_m11/*` and verifier-owned `test/v3/xi_ssa_m11_diff.lua`; no
  candidate source/tests, impl/integ, or historical artifacts were edited.

## Blocker-1 fix adversarial verification (Plan section 4.4)

Logs `055_remote_probes_three_lane_dcf692a2.log` and fetched criterion evidence
`060_fetch_probe_serial_adversarial_evidence_dcf692a2.log` show PASS in both
default and genuine `-joff` (identical evidence):

- `probe_serial/P9/same_blob_preload_clears_existing_marker PASS`:
  `plan_4_4_cleared_on_preload=true;marker_cleared=true;marker_retained=false;pre_exec=1;post_preload_exec=0;post_d_run=compiled=0,rejected=0,executed=0,deopts=0,guard_failures=0,replays=0,declined=0;post_sem=OK:3,7,3;post_sem_zero=true;hdr2=magic=XIB1,fmt=2,ver=4,plen=1202,flags=0,size=1250;post_blob_eq=true;fresh_exec=0;preload_ok=true;sem=true`.
- `same_blob_preload_fresh_no_activation PASS`: fresh preload does not activate
  M11 entry (`fresh_exec=0`, all entry counter deltas 0), bytecode/dump
  unchanged, serialized header flags 0.
- `entry_dump_runtime_marker_not_serialized PASS`: in-memory M11-opted sidecar
  dumps format 2/version 4 with flags 0; fresh preload has zero entry activity.
- `verified_bit_blob_flags_rejected PASS`: serialized `lxflags` stays 0;
  mutated header flags `8`, `16`, `24` (`ENTRY`, `VERIFIED`, both) on fresh
  targets reject with `bad XI blob flags`, leave bytecode/semantics untouched
  and all entry counters zero, and a subsequent valid preload still succeeds
  without activating entry.
- `verified_bit_failed_preload_preserves_marker PASS`: truncated, mutated-byte,
  flags `8/16/24`, zero-filled and v5 blobs preloaded onto an active M11
  function all reject and leave the prior marker/registry intact; the next call
  executes M11 entry exactly once (`executed=1`, all other entry counters 0)
  with expected semantics.
- `verified_bit_cycles_legacy_no_entry PASS`: four clear/re-opt-in cycles;
  each re-opt-in after clear works exactly once (`compiled=1`), repeated
  opt-in while active is idempotent (all deltas 0), same-blob preload clears
  marker/registry with blob byte identity and flags 0 preserved, and direct,
  `pcall`, `xpcall`, and coroutine calls after clear execute legacy original
  bytecode with all entry counter deltas 0. After the final clear, legacy
  `xi.compile` wrapper, `xi.dump` byte identity and `xi._verify_selftest=true`
  all work with zero M11 entry deltas. Runner after final clear also has
  `d_run` all-zero counters.
- `legacy_v4_blob_no_entry_activation`, `legacy_v5_blob_no_entry_activation`
  and `malformed_metadata_fail_closed`/`malformed_metadata_no_entry_promotion`
  all PASS (12 malformed mutations fail closed; no entry promotion).
- Baseline `src/lj_parse.c` and `src/lj_func.c` remain byte-identical to base
  `293fd699` for both historical `e016b456` and replacement `dcf692a2`
  (`963ff8e3...` and `5296cf5e...` respectively; logs `043`, `048`).

## Three-lane P1–P12 gate

Log `055_remote_probes_three_lane_dcf692a2.log` (fresh official oracle built
from pinned source):

- 24 probe runs: 8 probes x default/`-joff`/oracle all `rc=0`, empty stderr,
  no `M11_HARNESS_ERROR`, all `M11_PROBE_DONE failures=0 harness_errors=0`.
- `COMPARE_STATUS=PASS probes=8 phases=12`; all candidate criteria PASS both
  modes: `crit_pass=84 crit_fail=0` default and `crit_pass=84 crit_fail=0`
  `-joff`; oracle lane records semantic controls only.
- `M11_PROBE_GATE=PASS`.
- Phase totals default and `-joff` identical:
  `P1=5 P2=7 P3=6 P4=2 P5=25 P6=6 P7=1 P8=5 P9=21 P10=2 P11=1 P12=3`.
- P1–P12 cover: entry identity/no-wrapper/no-recompile and plain control;
  effect-then-deopt exact later PC, no replay and materialized live-state
  parity; runtime mutation after warm (params/table/metatable/key/capacity/alias);
  whole-function CFG/branches/loops/arg arity/multi-return/early return;
  frame/stack/debug/traceback parity without C wrapper; hook decline/parity;
  negative pre-effect rejection surfaces; legacy v4/v5 blob non-activation and
  malformed metadata fail-closed; randomized 32-case deterministic differential
  (32/32 compiled/sem/replay0/exec/vm0, guard paths); no-replay counters;
  default vs `-joff` parity.
- Verifier harness JIT isolation (module/probe/helper functions JIT-off;
  target chunks JIT-enabled) removed verifier-loop trace contamination; random
  per-call VM audit fails closed on entry-path trace/recorder activity while
  allowing permitted official bytecode trace only on deopt/decline paths with
  attached target trace. No M11 entry trace activity was observed.

## Legacy, repeats, checkhook, and separated ASan gates

- Legacy default/`-joff` (log `056_remote_legacy_dcf692a2.log`):
  full `test/v3/run.sh` `RUN_SH_RC=0`; explicit M0–M10/preload/post-M9/diff
  tests and candidate `xi_ssa_m11.lua` all pass both modes
  (`M11_OK executed=1 deopts=1 rejected=6 replays=0`); verifier-owned diff
  default/`-joff` stdout SHA identical
  `f2573644662b94c76145de95d4ae2fbd2d26f4090059b2b50451b88e0dcba287`
  (`M11_DIFF_OK checks=137 random=8 neg=12 legacy_v4=1 legacy_v5=1`); M10
  stability x10 both modes fail=0; manifest post PASS;
  `M11_LEGACY_GATE=PASS`.
- Deterministic repeats (log `061_repeat_determinism_dcf692a2.log`):
  independent candidate M11 smoke x30 default and x30 genuine `-joff` all pass
  identically (`sha=8bdbd3d9...`, `M11_OK executed=1 deopts=1 rejected=6
  replays=0`); verifier diff x3 default and `-joff` all pass with identical
  output and `M11_DIFF_REPEAT_PARITY=PASS`.
- Scoped checkhook gate (log `057_remote_checkhook_dcf692a2.log`): isolated
  static checkhook build rc0, warning/error/rolling 0; binary SHA
  `5d97b12c0b516a52b2e4ec0852bc1539304b30ef5b8488aa37b803666620d3da`;
  selftest true; `CHECKHOOK_COMPARE_RC=0`, `COMPARE_STATUS=PASS probes=8
  phases=12`, all criteria PASS both modes; diff checkshook/default parity;
  legacy checkhook smoke pass; `M11_CHECKHOOK_GATE=PASS`. No hook-aware mcode
  claim.
- Official scoped ASan-only gate per lead decision 004 (log
  `058_remote_asan_only_dcf692a2.log`): `ASAN_SCOPE=address-only`,
  `-fsanitize=address -fno-omit-frame-pointer`, clean uninstrumented host
  tools rc0 diagnostics=0, `detect_leaks=0`; target build rc0 with zero ASan
  diagnostics; binary SHA
  `68a93f860b6670b3fa21afd6f86b4a8bd41586ebc9c3233de5ca417b65b0c1bd`;
  selftest true; all 8 probes default/`-joff`/oracle rc0, comparator PASS,
  84/84 criteria each mode; verifier diff ASan-default/ASan-joff/default stdout
  SHA parity; key legacy smoke m0/m1/m2/preload/m10 default/`-joff` all pass
  with zero ASan diagnostics and empty stderr; `M11_ASAN_GATE=PASS`.
- Combined wide ASan+UBSan is explicitly **NOT PASS** and is reported honestly
  (log `059_preserved_combined_asan_ubsan_wide_failure_dcf692a2.log`): preserved
  wide script `remote_asan_combined.sh` on `dcf692a2` fails closed on unchanged
  baseline `src/lj_parse.c:1493:12` null-pointer `union GCobj` member access
  (default/`-joff` `probe_cfg`) and `src/lj_func.c:153:46` left shift of 49174
  by 24 places in `int` (default/`-joff` `xi_ssa_m2` smoke), with zero
  AddressSanitizer diagnostic lines observed. Baseline files are unchanged vs
  base and were not modified or waived. Historical combined failure log `040`
  on `e016b456` is also preserved. This combined-wide failure is not a waiver
  and no combined ASan+UBSan PASS is claimed.

## Remote cleanup proof and final state

- Successful cleanup log `064_remote_cleanup_dcf692a2_gzip_payload.log`: first
  scan workspace `/data/openwrt-build/workspaces/luajit3_x64_m11_verify`
  present=1; Docker total=6 (running=1, stopped=5 unrelated), mount-source
  matches=0, name matches=0, `/proc` cmdline matches=0, host `/tmp/lj3_m11_*`
  before/after=0; workspace removed=1, after present=0; immediate recheck
  total=6, mount-source/name/`/proc` matches=0, tmp leftovers=0;
  `REMOTE_CLEANUP_PROOF=PASS`, `OWBUILD_CLEANUP_RC=0`. Earlier SSH attempt
  `062` failed with broken pipe before executing the script and is preserved;
  ping check `063` passed; gzip-compressed payload fixed command length.
- No idle/orphan containers/processes or remote `/tmp/lj3_*` leftovers remain.
- Local staging `/tmp/lj3_m11_stage` and `/tmp/lj3_*` temporary files were
  removed; verifier worktree is committed and clean; no `__pycache__` or
  `.probes_tmp` remains. Historical artifacts are unchanged.

## Final status

All required M11-S1 scoped gates on exact candidate `dcf692a2` and frozen
manifest `1ed7effd...` passed: independent clean build, three-lane P1–P12
probes, legacy default/`-joff` full regression, deterministic repeats,
scoped checkhook, separated ASan-only memory-safety gate, and cleanup with
immediate recheck. The old blocker-1 contract failure is fixed and
adversarially re-tested; combined ASan+UBSan baseline diagnostics remain
honestly reported as NOT PASS. `STATUS=PASS` applies only to the scoped
M11-S1 verification above; no broader promotion is claimed.
