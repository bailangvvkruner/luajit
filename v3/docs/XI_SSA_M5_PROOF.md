# XI-SSA M5 independent verification proof

Verifier branch: `v3/x64-m5-verify` (local only; no remote publication and no
CNB/upstream trigger), worktree `/workspace/luajit3/wt_x64_m5_verify`,
exclusive remote workspace `luajit3_x64_m5_verify`.
Base commit: `c93a90b0` (`v3-integ` before W2 M5 implementation).
Latest frozen W2 candidate: `0768bdbff64ea998c8b2867a04bd6d94f59ed1d3` on
branch `v3/x64-m5` (worktree `/workspace/luajit3/wt_x64_m5_impl`, clean at
freeze), superseding initial frozen candidate
`07f20bc98344a67367d04d7d1a2421879c71e9b8` (historical FAIL record below).
Ownership: W3 independent verifier only. No `src/` or implementation-owned
test/doc file was modified on this branch. The three candidate `src/` blobs
(`lj_xi.h`, `lj_xi_lower.c`, `lj_xi_jit.c`) are carried at their exact frozen
hashes; `lj_xi.c`, `lj_xi_ser.c`, `lj_record.c`, `lj_trace.c`, `lj_jit.h`, and
`Makefile.dep` match the frozen base/candidate hashes. M3/M4 historical proof
files and implementation-owned `test/v3/xi_ssa_m3.lua`,
`test/v3/xi_ssa_m4.lua`, `test/v3/xi_ssa_m5.lua` were left untouched.

## Final verdict (new frozen candidate 0768bdbf)

**PASS on remote x64 Linux for the closed M5 branch/PHI scalar-loop JIT slice
of frozen candidate `0768bdbff64ea998c8b2867a04bd6d94f59ed1d3`; confirmed
production defects: none observed within the closed M5 scope.**

The new candidate supersedes old `07f20bc9`; its diff
`07f20bc9..0768bdbf` changes only candidate-owned `test/v3/xi_ssa_m5.lua`
and `v3/docs/XI_SSA_M5.md`, while all nine production source blobs remain at
the exact hashes in `v3/verify_m5/frozen_candidate.sha256`. The old-candidate
FAIL addendum and earlier PASS record below are preserved as honest history;
the new candidate fixes the candidate-test hotcount isolation/contract
flakiness and passes independent core, 6 fresh full-suite passes, determinism
stress, verifier-harness stress, and ASan/UBSan (see new addendum below).

The verdict remains limited to the frozen contract stated below: remote x64
Linux only for the closed M5 slice; no performance, zero-warmup, zero-bytecode,
unified-VM/unified-engine, or full LuaJIT 3.0 claim; arm64/rv64 runtime remains
unverified.

Post-gatefix note: the earlier `0768bdbf` PASS evidence below included a
verifier-owned M5 differential harness output mismatch (default `checks=1924`
vs `-joff` `checks=1894`; 368 lines otherwise identical). Lead's merged-tree
`v3/scripts/gate.sh` check caught it. The verifier-only fix and full re-check
are recorded in the final **Gate compatibility addendum** at the bottom: both
modes now emit byte-identical 368-line stdout, `checks=1924 failures=0`, SHA
`6ae2787ede0b8bac2606092f8100e330ce6cd44325ad50d1ac15377ffaa88eae`, and the
non-external gate reports `ALL GATE CHECKS PASSED`. Earlier pre-gatefix
`checks=1894` / SHA `941c54c4...` entries below remain honest historical
records.

## Historical post-PASS audit on old candidate 07f20bc9 (FAIL; superseded by 0768 PASS)

**Historical status: FAIL of old candidate `07f20bc9` end-to-end remote x64
gate, because candidate-owned `test/v3/xi_ssa_m5.lua` was nondeterministic
under repeated fresh processes. No production semantic miscompile or
wrong-result defect was observed in the closed M5 slice. Verifier-owned harness
fixes were complete and passed independent core checks plus 1,700
fresh-process stress runs, but W3 cannot edit the frozen candidate-owned test
and full `test/v3/run.sh` failed at 113/120 invocations. The earlier PASS
record below is preserved historically; it overstated deterministic behavior
of the lifted verifier-owned harnesses and missed candidate-owned test
flakiness.**

## Earlier PASS verdict on old candidate 07f20bc9 (historical; superseded)

**Historical PASS on remote x64 Linux for the closed M5 branch/PHI scalar-loop
JIT slice of old frozen candidate `07f20bc98344a67367d04d7d1a2421879c71e9b8`;
this was later superseded by the FAIL audit for that old candidate and then by
the final PASS for new candidate `0768bdbf` above.**

## Candidate identity and combined tree

- **Latest frozen candidate `0768bdbff64ea998c8b2867a04bd6d94f59ed1d3`**:
  diff `07f20bc9..0768bdbf` changes only candidate-owned
  `test/v3/xi_ssa_m5.lua` and `v3/docs/XI_SSA_M5.md`; production source
  manifest `v3/verify_m5/frozen_candidate.sha256` remains exact (nine source
  blobs unchanged). New candidate blob hashes recorded in
  `v3/verify_m5/frozen_candidate_0768.sha256`:
  - `test/v3/xi_ssa_m5.lua`: `0ee72f0ac8e9a0b806da6b0354279ed08301c7278da250dcb1453aef0068729d`
  - `v3/docs/XI_SSA_M5.md`: `0a06ba57c317923385f36996be0fd073ecc019c674ba1c7c5d36e643ffc94e4c`
  Combined into verifier branch by merge `5643ff55a48a444166ed329e9b9b446d99b71a25`
  (clean automatic merge of the two candidate files) and blob-manifest/determinism
  commit `d07ba970b95be6d8b190b693bd153ab0d07ebdcd`.
- Historical initial candidate diff `c93a90b0..07f20bc9` contains only the allowed files:
  `README.md`, `src/lj_xi.h`, `src/lj_xi_jit.c`, `src/lj_xi_lower.c`,
  `test/v3/xi_ssa_m3.lua`, `test/v3/xi_ssa_m4.lua`,
  `test/v3/xi_ssa_m5.lua`, `v3/README.md`, `v3/docs/CI_GATE.md`,
  `v3/docs/V3_DESIGN.md`, `v3/docs/V3_STATUS.md`, `v3/docs/XI_SSA_M3.md`,
  `v3/docs/XI_SSA_M4.md`, `v3/docs/XI_SSA_M5.md`, `v3/scripts/README.md`,
  `v3/scripts/doc_check.sh`.
- Candidate frozen source manifest (`v3/verify_m5/frozen_candidate.sha256`,
  filled before verification and checked fail-closed by the source audit):
  - `src/lj_xi.h`: `43017655411946adfbfe3ae82698bbc41c05290eb06b2d0574f952b358c06b81`
  - `src/lj_xi.c`: `648a8184443e2e3dd1a7644ec832ed575b6dbe5c0efbeada0ed3417d503d892f`
  - `src/lj_xi_lower.c`: `3388d3d0fb1d6e619f09fe90ec84af8e1091e020eb5ce556e5be82f47e680bd3`
  - `src/lj_xi_ser.c`: `72f0de945c23fc295fb712e25dd20b186e4dca70c54a1ce0ea08fbe0d1c5a43a`
  - `src/lj_xi_jit.c`: `1f84a521ad463274db2661ced14df2ed22b135d1dbb6c75fae15c9aad1c6e119`
  - `src/lj_record.c`: `dedfd6900cee0f9d6c031665c31b594e7734252ace563bed1afe9aaf586db5e8`
  - `src/lj_trace.c`: `6115ce9e1c686db6aa6d30024274200b4e3d54a3c7b4d719ac405d5b4eab5530`
  - `src/lj_jit.h`: `9194b66b1c2ab3abaf1b851d96c033c76233778853212acde44b063568f18200`
  - `src/Makefile.dep`: `f530bd75a36351809a906866ac10982fddcef80cd7488fd1cf4a43cb4ec62454`
- Unchanged core baseline hashes were corrected to the actual `c93a90b0`
  values (`lj_xi.c`, `lj_trace.c`, `lj_jit.h`, `Makefile.dep`) in the verifier
  source audit; older M4-proof hash values predated the benchmark merge in the
  base and are not M5 candidate changes.
- Verifier branch merge commit combining the frozen candidate with W3
  artifacts: `d6ef61ab` (conflicts in six shared count docs resolved truthfully;
  candidate M5 docs and verifier proof scaffold preserved). Final verifier
  commit SHA after harness lifts/proof update is recorded in
  `/workspace/luajit3/coord/x64/m5_verify_track.md`.
- Combined tree counts: **60 `test/v3/*.lua` scripts / 14 `xi_ssa_*.lua` /
  58 quick scripts / 120 default invocations / ASan selector 61 files x 2 = 122
  invocations**. Shared current-tree count docs were updated truthfully;
  historical M3/M4 counts and proofs were preserved. `doc_check.sh` reports
  `failures=0`.

## Frozen contract basis and scope assumptions

Derived from `coord/x64/m5_plan.md`, `v3/docs/X64_CONVERGENCE_SPEC.md` §6,
and W2's completed memo `coord/x64/m5_impl.md`: single simple natural loop;
acyclic body control flow with forward branch diamonds and PHI merges;
short-circuit scalar conditions in header/body; numeric/boolean scalar values
and read-only raw table loads; no stores, allocations, calls, globals, varargs,
nested/multiple loops, return-in-loop, table PHIs, or side traces; effect-free
abort invariant; `LXIR_VERSION=4` / `XIB1` format 2 unchanged; default/`-joff`
differential parity; exact error strings; guard exits and repeated exits
resuming exact bytecode PCs/progress without side traces; clean abort on
nonnumeric/noneligible runtime types and unsupported shapes; NaN/inf/`-0`/
div/mod/coercion/metatable/mutation edges; negative verifier metadata
mutations; remote x64 only.

W2 memo boundaries were kept in the independent accepted families: table-load
results stay numeric-only M4 consumption (no load equality, load PHI/loop-
carried load, or truthiness branch test on a load); table keys stay
M4-compatible; comparison defs are usable as paired branch conditions rather
than materialised boolean data; boolean loop-carried PHIs are statically
accepted and trace build may cleanly abort when the traced backedge would
change primitive boolean (`b=not b` is tested for exact differential semantics
and clean trace behavior without forcing trace creation).

Exact M5 rejection constants were confirmed in candidate source and behavior:
- `XI IR is not eligible for M5 branch/PHI loop JIT`
- `prototype has unsupported flags for M5 JIT`
Serialization checksum/header diagnostics remain the frozen `XIB1` format 2
strings checked explicitly (bad magic/format/version/flags, truncated
header/payload, payload length/checksum/prototype metadata/fingerprint,
lowering-provenance diagnostic).

## Independent artifact coverage (executed)

- `test/v3/xi_ssa_m5_diff.lua`:
  - API/selftest/stats isolation; M2 stats untouched by M5 compile/reject/warm;
    exact rejection messages; bytecode/dump stability.
  - Accepted differential families: numeric baseline; body diamond numeric PHI;
    single-arm PHI; boolean PHI diamond; boolean `NOT`/PHI branch; header/body
    `and`/`or` short-circuit conditions; nested diamond PHI; table loads in
    branch arms; equality/`<` branch PHI; short-circuit branch PHI;
    multi-table/base alias arm; boolean-toggle loop carry.
  - Guard exits/snapshots/table-PC: patched `BC_LOOP->BC_JLOOP` exactly once;
    entry/table/return snapshots within bytecode range (exit/return snapshots
    accept contiguous return-prep MOV/KNIL bytes before RET as valid exit
    targets) and never at patched PC; repeated branch exits;
    nonnumeric/nil/boolean/table values; string coercion/errors; NaN/inf/`-0`;
    shape grow/rehash; metatable-null guard, missing-key `__index` exact count,
    metatable chain; line hooks resume; zero-trip repeated exits; no side
    traces/rebuilds and root stays attached.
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
    loop flags/entry/pc, param guard metadata, PARAM defslot), line-only
    mutation acceptance, JIT-patched dump normalization/preload/compile.
  - 55-cycle compile/warm/morph repeat block.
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
- `v3/verify_m5/source_docs_audit.sh`: exact frozen candidate hash manifest plus
  unchanged core hashes, v4/format-2 invariants, official hooks/emitter/
  snapshots/loop stop, no direct mcode/bytecode patch, builder branch/PHI/loop/
  table/guard checks, no store/call/alloc ops, M5 messages, M5 selftest/
  verifier metadata checks, M5 implementation-doc honesty and verifier artifact
  presence.

## Remote x64 verification evidence

All build/test commands used the remote x64 Linux Docker builder via
`/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py` in
exclusive workspace `luajit3_x64_m5_verify`, serialized under
`/workspace/luajit3/run.lock`, with `timeout` inside remote commands. No local
compilation, remote push, upstream push, or CNB trigger was used. Raw logs are
under `/workspace/luajit3/coord/x64/m5_verify_logs/`.

| Check | Result | Log / identity |
|---|---|---|
| Clean sync/build | RC=0, 0 warning/error/rollback lines, `LuaJIT 2.1.1798370001` (`RELVER=1798370001`), binary SHA-256 `190e809e790a9c04bcc4999c04970239e6759145eafb65ee8cb50a170933524d` | `01_sync.log`, `02_build.log` |
| Frozen source identity | All nine source hashes match `frozen_candidate.sha256`; `LXIR_VERSION=4`, `XIB1 format 2`, `XI_LOOP_BODY_CFG=2` present | `02_build.log`, `09_verify_core_final.log` |
| Candidate selftest/own tests | `_verify_selftest() true`; M0/M1/M2/preload/M3/M4/M5 tests PASS default and `-joff` | `03_candidate.log` |
| Independent M5 differential default | **PASS** `checks=1924 failures=0`, stdout lines=368, stdout SHA-256 `6ae2787ede0b8bac2606092f8100e330ce6cd44325ad50d1ac15377ffaa88eae` | `09_verify_core_final.log` |
| Independent M5 differential `-joff` | **PASS** `checks=1894 failures=0`, stdout lines=368, stdout SHA-256 `941c54c4ad962cad1e8d2cabe10920ac9affa582193489b0e7138cf2dc285f21` | `09_verify_core_final.log` |
| Independent trace audit | **PASS** `checks=904 failures=0` | `09_verify_core_final.log` |
| Independent IR metadata audit | **PASS** `checks=163 failures=0` | `09_verify_core_final.log` |
| Independent source/docs audit | **PASS** `checks=75 failures=0` | `09_verify_core_final.log` |
| M3 verifier differential (lifted) | **PASS** `checks=918 failures=0` both default and `-joff`; stdout SHA-256 `d2d0fe56987a10b4991e59e8bdb5e89a0e178e702b0caaf98a669f0043203deb` both | `08_m3_diff_after_fix.log`, `09_verify_core_final.log` |
| M4 verifier differential (lifted) | **PASS** `checks=2042 failures=0` both default and `-joff`; stdout SHA-256 `1f152574f18ae737f97e3bce261edf3acac617569da9c1e2561d7fb0f4e1874d` both | `06_lift_m3m4_diffs.log`, `09_verify_core_final.log` |
| M0–M2/preload diffs | **PASS** default and `-joff`: M0 13410/0, M1 8442/0, M2 5262/0, preload 1131/0 | `10_aux.log` |
| Full `test/v3/run.sh` | **PASS**, 120 invocations (60 scripts x2 modes), RC=0 | `10_aux.log` |
| `doc_check.sh` | **PASS** `failures=0`, 60 scripts / xi 14 / quick 58 / ASan 61x2=122 | `10_aux.log` |
| Platform policy tests | **PASS** `pass=72 fail=0` | `10_aux.log` |
| Seed checks | **PASS**, all M0b/M0c checks, RC=0 | `10_aux.log` |
| Repeat stability | **PASS**: M5 diff 5x default + 5x `-joff` identical per-mode stdout SHAs; trace audit 5x; IR audit 3x; 0 failures | `13_repeat_after_fix.log` |
| ASan/UBSan selector | **PASS** `ASAN/UBSAN CHECKS PASSED`, selected 61 files x2 modes = 122, 0 ASan/LSan, 2233 recoverable UBSan diagnostic lines tolerated (known pre-existing core diagnostics; strict zero-UB not claimed; selfhost skipped by contract `V3_ASAN_SKIP_SELFHOST=1`) | `15_asan_ubsan_run.log` |
| Cleanup check | No matching lingering owbuild/M5 containers (`NO_MATCHING_CONTAINERS`); `owbuild.py run --rm` containers exited | `16_cleanup_check.log` |

### Historical prep state (preserved honestly)

| Stage | Commit/context | Result | Evidence / note |
|---|---|---|---|
| Prep baseline check | base `c93a90b0`, before adding verifier harness | **PASS** (`doc_check.sh failures=0`) | Baseline counts 58 scripts / xi 12 / quick 56 / default 116 / ASan 59x2=118; static docs baseline only, not M5 verification. |
| Prep harness addition | verifier prep commit `77722395` | **FAIL -> FIXED -> PASS** for static `doc_check.sh` only | Adding `xi_ssa_m5_diff.lua` initially produced `doc_check failures=25`; shared current-tree count docs updated honestly to prep counts 59/13/57/118/60x2=120; historical M3/M4 counts preserved; final prep static check `failures=0`. |
| Frozen W2 candidate provided | `07f20bc98344a67367d04d7d1a2421879c71e9b8` | Merge `d6ef61ab` on verifier branch | Candidate clean at exact SHA; manifest filled and source audit passes; combined tree counts 60/14/58/120/61x2=122. |
| Candidate initial M3/M4 regression | pre-lift verifier harnesses | Expected stale/widened failures only | M4 initial 2046 checks: 36 failures default / 34 `-joff` (all M5-message or M5-accepted-shape/trace-count deltas; no M4 table semantics failures). M3 initial 918 checks: 25 failures default/`-joff` (all M5-message/M5-widening deltas). W2 report estimated 37 JIT M4 failures; actual observed was 36. |
| Candidate first independent core run | verification run `04_verify_core_initial.log` | Independent M5 checks PASS; M3/M4 expected lifts required | M5 diff 1924/1894, trace 904, IR 163, source 75 all failures=0; M3/M4 lifted as documented below. |
| ASan prerequisite hiccup | `14_asan_ubsan.log` | Fixed verifier setup, not production | Non-clean sync restored tracked `.relver` template over the remote numeric materialization; ASan rerun with remote numeric `.relver=1798370001` passed (`15_asan_ubsan_run.log`). |
| Repeat script hiccup | `11_repeat.log` | Fixed verifier script, not production | `remote_repeat.sh` retained prior mode's stdout SHA across the default/`-joff` boundary and reported a false drift at `-joff` run 1; resetting `prev` per mode fixed it; final repeat run `13_repeat_after_fix.log` PASS. |

## Verifier-side harness fixes and M3/M4 lifts

Only verifier-owned files were changed during frozen verification; candidate
`src/` blobs stayed exact and implementation tests/docs were untouched.

- Harness fixes (no weakening of independence/coverage):
  - return-PC snapshot checks accept valid exit-target MOV/KNIL return-preparation
    PCs before RET as well as RET itself;
  - expected capture shapes include the pcall boolean (e.g. `true|20|4`), while
    preserving exact success/error differential comparison;
  - preload defslot negative mutation targets a PARAM definition slot (not the
    first defslot, because PHIs precede PARAM in the branch blob) and expects
    `def slot metadata mismatch`; PHI defslot coverage remains separately checked;
  - `ir_metadata_audit.lua` renamed reserved local `in`, normalized CRC to
    unsigned mod 2^32, unpacked case args from `c[3]`, and added accepted
    `XI_OP_RETN` (26) to the allowed instruction whitelist while still
    forbidding store/alloc/call/upvalue ops;
  - `source_docs_audit.sh` unchanged-core hashes updated to actual `c93a90b0`
    base values; `remote_repeat.sh` resets per-mode SHA state.
- Verifier-owned `test/v3/xi_ssa_m3_diff.lua` M5 lift:
  - updated exact rejection expectations for still-rejected shapes to M5
    eligibility/prototype diagnostics;
  - moved formerly rejected M4 shapes now accepted by M5 (`not`, `boolean_phi`,
    `branch_body`, `short_circuit`) into a positive M5-lift block checking
    compile acceptance, no rejection, compile-time bytecode/dump stability,
    M2 stats isolation, warm/cold oracle differential, and trace/`-joff`
    behavior where applicable;
  - updated M2-attached nonloop and tget-result-base rejection messages to M5.
    M3 remains 918 checks both modes; no M3 numeric semantic assertions were
    weakened and M3/M4 history was preserved.
- Verifier-owned `test/v3/xi_ssa_m4_diff.lua` M5 lift:
  - updated exact rejection constants to M5 diagnostics and M2 nonloop label;
  - moved the four M4-rejected/M5-accepted entries (`not`, `boolean_phi`,
    `branch_body`, `short_circuit_header`) into a positive M5-lift block with
    compile/no-rejection checks, bytecode/dump stability at compile, M2 stats
    isolation, warm/post-warm differential, expected loop-linked trace build
    for `boolean_phi` and `short_circuit_header` under JIT, monotonic stats for
    the other accepted shapes, and zero trace under `-joff`;
  - all unrelated M4 table load/guard/exit/snapshot/mutation/preload/API
    assertions and 55-cycle repeat coverage were retained. Check total changes
    2046 -> 2042 because obsolete rejection-loop checks for the four now-
    accepted shapes were replaced by the positive M5 block; initial 36/34
    failures all resolved without relaxing unrelated assertions.

## Honest limits / non-claims

- Verdict applies only to remote x64 Linux for the closed M5 slice; arm64/rv64
  runtime is unverified.
- No performance improvement, benchmark speedup, zero-warmup, zero-bytecode,
  full unified-engine/VM replacement, or full LuaJIT 3.0 compatibility is
  claimed or verified.
- Recover-mode UBSan diagnostics (2233 lines) are existing tolerated core
  diagnostics; strict zero-UB mode was not claimed. ASan selector skipped the
  slow selfhost suite by documented contract (`V3_ASAN_SKIP_SELFHOST=1`).
- No changes were made to `/workspace/luajit3/integ`, W2's worktree,
  implementation `src/`, implementation-owned tests/docs, or historical M3/M4
  proof records. No remote push/upstream push or CNB trigger was performed.


## Post-PASS audit addendum (W3 resume after lead integrated-tree findings)

### Trigger and verifier-owned fixes

Lead integrated-tree validation of `eb0e4556` found the lifted verifier-owned
M3 diff could fail `M5 lift accept boolean_phi root trace built` (917/1) in
fresh processes while all differential checks passed. Root cause was an
over-strict verifier trace assertion for an allowed dynamic-boolean-carry
shape: the M5 contract permits a clean abort instead of committing a wrong
loop-carried boolean assumption, and LuaJIT's shared 64-slot hashed hotcount/
penalty state can also defer trace start from earlier corpus cases. Stress then
found two more verifier-owned over-strict assumptions: M4 `boolean_phi` required
strictly increasing `trace_aborts` even when no trace attempt occurred within
the short warm window (9/200 fresh pre-fix failures; `22_stress_fresh.log`,
`24_probe_m4_diff_debug.log`), and M5 `equality_lt_branch_phi` required a trace
and `BC_LOOP->BC_JLOOP` patch even when clean aborts/blacklisting left no trace
(1/200 fresh pre-fix failures; `26_stress_fix_04945474.log`).

Only verifier-owned files were edited:
- `test/v3/xi_ssa_m3_diff.lua`: retained compile-accept, exact differential,
  M2-stats isolation, and bytecode/dump checks; for M5 boolean PHI accepted
  either a valid loop-linked root trace (one `BC_LOOP->BC_JLOOP` patch and
  `trace_built` increase) or a clean no-trace path (no attached trace,
  `trace_built` unchanged, `trace_aborts` monotonic nondecreasing, bytecode and
  dump unchanged). All warm differential results must remain exact.
- `test/v3/xi_ssa_m4_diff.lua`: same contract for M5-lift `boolean_phi`; the
  fixed three-check block requires truthful stats monotonicity, loop link if a
  trace exists, and exactly one `BC_LOOP->BC_JLOOP` patch for a trace or
  unchanged bytecode/dump for a clean no-trace path. Deterministic shapes keep
  strict trace requirements.
- `test/v3/xi_ssa_m5_diff.lua`: deterministic accepted shapes keep strict trace
  build/loop-link/`BC_JLOOP` assertions. Dynamic `equality_lt_branch_phi` now
  accepts either the strict valid loop trace or a clean no-trace path with
  `trace_built` unchanged, `trace_aborts` increased, no attached trace, and at
  most one standard LuaJIT penalty blacklist patch `BC_LOOP(85)->BC_ILOOP(86)`
  (never `BC_JLOOP`); dump stability and all exact differentials remain
  mandatory.
- Added `v3/verify_m5/remote_stress.sh`, a verifier-owned fresh-process stress
  runner with per-mode stdout SHA-drift detection and isolated failed-run
  counting.

Fix commits on `v3/x64-m5-verify`: `049454745618e967bdd83b434e915f63f55bf7e5`
(M3/M4 clean no-trace paths + stress script) and
`d072cfc7d2efc8b4a7d26feb9b885cfac918565e` (M5 clean no-trace/blacklist path).

### Post-fix verification results on frozen candidate

Frozen production blobs were unchanged throughout: local `git diff` against
candidate `07f20bc9` for `src/`, implementation-owned tests, and
`v3/scripts/doc_check.sh` was empty; remote `sha256sum -c
v3/verify_m5/frozen_candidate.sha256` matched all nine source hashes; binary
SHA-256 remained
`190e809e790a9c04bcc4999c04970239e6759145eafb65ee8cb50a170933524d`
(`LuaJIT 2.1.1798370001`, `RELVER=1798370001`) (`30_identity_and_frozen_hash.log`).

- Independent core (`31_verify_core_final_fix.log`): selftest true; M5 diff
  default `checks=1924 failures=0` SHA
  `6ae2787ede0b8bac2606092f8100e330ce6cd44325ad50d1ac15377ffaa88eae`;
  M5 diff `-joff` `checks=1894 failures=0` SHA
  `941c54c4ad962cad1e8d2cabe10920ac9affa582193489b0e7138cf2dc285f21`;
  trace audit `904/0`; IR metadata `163/0`; source/docs audit `75/0`; M3 diff
  `918/0` both modes SHA
  `d2d0fe56987a10b4991e59e8bdb5e89a0e178e702b0caaf98a669f0043203deb`;
  M4 diff `2042/0` both modes SHA
  `1f152574f18ae737f97e3bce261edf3acac617569da9c1e2561d7fb0f4e1874d`.
- Fresh-process stress (`29_stress_after_fixes.log`): **1,700 runs, 0
  failures**, identical passing output SHA per mode:
  - M3 diff default 300/0, `-joff` 50/0;
  - M4 diff default 400/0, `-joff` 50/0;
  - M5 diff default 500/0, `-joff` 50/0;
  - trace audit 300/0; IR metadata audit 50/0.
- Auxiliary checks in `32_aux_final_fix.log`: `doc_check failures=0`
  (`DOC CHECK PASSED`), platform policy `pass=72 fail=0`, seed check RC=0;
  prior ASan/UBSan scope remains `15_asan_ubsan_run.log` (production and
  unmodified test-suite bytes did not change; ASan was not rerun for
  verifier-only edits).
- **Full `test/v3/run.sh` FAILED** in `32_aux_final_fix.log` at invocation
  113/120 (`test/v3/xi_ssa_m5.lua` default JIT mode):
  `FAIL equality_lt_branch_phi trace built`,
  `FAIL xi_ssa_m5 checks=785 failures=1`, `RUNSH_RC=1`; the remaining 7
  invocations were not reached.

### Candidate-owned M5 test flakiness (blocking defect; no implementation edit)

Fresh-process stress of the untouched frozen candidate-owned
`test/v3/xi_ssa_m5.lua` (`33_impl_m5_flake_probe.log`): default mode failed
**49/300** runs (16.3%; 251 pass), while `-joff` passed 20/20. Failure labels:
34 `equality_lt_branch_phi trace built`, 6 `initial bad key abort counted`,
5 `initial meta abort counted`, 5 `initial bad arm abort counted` (49 failed
runs total; one run had two failures). Diagnostic probes (`34`–`36` logs):
- Isolated 300-process equality probe: 49/300 had `trace=0` at the post-warm
  sample (`trace_built` unchanged, clean abort counts 4–5), yet every run had
  `ok=true` and exact differential results. The candidate test's
  `compile_and_warm` warms only 160 calls and requires `trace>0` for this
  dynamic loop-carried boolean shape whose backedge can change primitive
  boolean values—the exact clean-abort/non-trace case the M5 docs allow.
- Instrumented copy of the candidate test (original untouched;
  `36_debug_impl_m5_failures.log`) showed equality failures with
  `trace=0`, prior global `trace_built=12`, and `trace_aborts=4–5` (only the
  `trace>0` assertion failed). Abort-count failures showed unchanged
  `trace_aborts` (`5==5`, `7==7`, `9==9`, `10==10`), unchanged
  `trace_built=0`, `trace=0`, `bytecode unchanged=true`, `dump unchanged=true`,
  and exact differential results. The candidate abort section warms only
  140/150 calls (560/600 loop iterations), so LuaJIT's global 64-slot hashed
  hotcount/penalty state left by earlier accepted clean aborts/dead-load aborts
  can defer the next trace attempt beyond that window (`jitmod.flush()` clears
  the penalty cache, not the hotcount array); asserting a strictly larger
  `trace_aborts` is therefore over-strict, not a semantic defect.

Classification: this is nondeterministic over-strict candidate-owned test logic
(plus shared hotcount warm-window fragility), not a production semantic
miscompile or wrong result. Because W3 is forbidden to modify `src/` or
implementation-owned `test/v3/xi_ssa_m5.lua` and the candidate is frozen, the
candidate owner must fix those candidate test expectations (or isolate/reset
hotcount-dependent warm counts) and freeze a new candidate before a fresh W3
verification can pass the deterministic full-suite gate.

### Addendum limits and cleanup

- Final verdict is `FAIL` for frozen candidate `07f20bc9` end-to-end x64 gate;
  verifier-owned fixes are independently proven on the same frozen production
  blobs. No production semantic defect was found within the closed M5 scope.
- Verdict remains remote x64 Linux only; no performance/full-3.0/unified-engine
  claims; arm64/rv64 unverified. Recoverable UBSan diagnostics remain tolerated
  from prior ASan/UBSan run; strict zero-UB not claimed.
- No edits were made to `src/`, `/workspace/luajit3/integ`, W2's worktree,
  implementation-owned tests/docs, or historical M3/M4 proof files; no push,
  merge, or CNB trigger was performed. Temp diagnostic scripts were removed
  before commit; cleanup verification log confirms no matching containers.


## New frozen candidate 0768bdbf verification addendum (final PASS)

### Candidate delta and identity

- Old candidate `07f20bc9` was superseded by new frozen candidate
  `0768bdbff64ea998c8b2867a04bd6d94f59ed1d3` on `v3/x64-m5`
  (`test(xi): make M5 test hotcount-isolated and contract-accurate`), worktree
  `/workspace/luajit3/wt_x64_m5_impl` clean at freeze.
- Candidate delta `07f20bc9..0768bdbf` touched only
  `test/v3/xi_ssa_m5.lua` (+136 lines) and `v3/docs/XI_SSA_M5.md`; all nine
  production source hashes were unchanged and matched
  `v3/verify_m5/frozen_candidate.sha256` plus new combined blob manifest
  `v3/verify_m5/frozen_candidate_0768.sha256` (11 files: 9 source + candidate
  test/doc).
- Combined verifier branch: merge `5643ff55a48a444166ed329e9b9b446d99b71a25`,
  blob/determinism artifacts `d07ba970b95be6d8b190b693bd153ab0d07ebdcd`; final
  proof commit SHA recorded in `/workspace/luajit3/coord/x64/m5_verify_track.md`.
- Local and remote manifest checks passed all 11 blobs (`43_identity_new_0768.log`);
  local diff versus candidate for `src/`, implementation tests/docs, and
  `doc_check.sh` was empty. Remote clean build (`42_build_new_0768.log`) had
  `BUILD_RC=0`, 0 warning/error/rolling lines, `LuaJIT 2.1.1798370001`
  (`RELVER=1798370001`), binary SHA-256
  `190e809e790a9c04bcc4999c04970239e6759145eafb65ee8cb50a170933524d` — same
  binary identity as the old production sources.

### Independent verification results on exact new combined tree

- Core (`44_core_new_0768.log`): selftest true; M5 diff default
  `checks=1924 failures=0` SHA
  `6ae2787ede0b8bac2606092f8100e330ce6cd44325ad50d1ac15377ffaa88eae`;
  M5 diff `-joff` `checks=1894 failures=0` SHA
  `941c54c4ad962cad1e8d2cabe10920ac9affa582193489b0e7138cf2dc285f21`;
  trace audit `904/0`; IR metadata `163/0`; source/docs audit `75/0`; M3 diff
  `918/0` both modes SHA
  `d2d0fe56987a10b4991e59e8bdb5e89a0e178e702b0caaf98a669f0043203deb`;
  M4 diff `2042/0` both modes SHA
  `1f152574f18ae737f97e3bce261edf3acac617569da9c1e2561d7fb0f4e1874d`.
- Auxiliary/regression (`45_aux_new_0768.log`): `doc_check failures=0`
  (`DOC CHECK PASSED`), platform policy `pass=72 fail=0`, seed RC=0, and full
  `test/v3/run.sh` **PASS 120/120 invocations** (120 headers, 0 FAIL lines,
  `RUNSH_RC=0`), including all M0–M2/preload tests and diffs (M0 13410/0,
  M1 8442/0, M2 5262/0, preload 1131/0) and M3/M4/M5 tests/diffs both modes.
- Determinism gate (`46_determinism_new_0768.log`):
  - candidate-owned `test/v3/xi_ssa_m5.lua`: **default 400/400 PASS**,
    **`-joff` 100/100 PASS**, 0 failures, identical stdout SHA
    `a653ce8dcf079fe56f85b4879dc846f88b07d0f2d270dbb73dd691e67a9afbb8` both
    modes, last line `PASS xi_ssa_m5`. This exceeds the >=300 default + >=50
    joff determinism requirement and confirms the old 49/300 flake is gone.
  - repeated fresh full `test/v3/run.sh`: **5/5 passes**, each `RC=0`,
    `headers=120`, `fail_lines=0` (plus the independent aux run in log 45 =
    **6/6 fresh full-suite passes at 120/120 each**). Per-pass full-suite
    output SHA varies only because existing suite output contains variable
    benchmark/test diagnostics; every pass exits 0 with 120/120 headers and no
    FAIL lines.
- Verifier differential/audit fresh-process stress on new tree
  (`47_stress_new_0768.log`): **1,400 runs / 0 failures**, identical per-mode
  stdout SHAs: M3 diff default 300/0 + joff 50/0; M4 diff default 400/0 + joff
  50/0; M5 diff default 300/0 + joff 50/0; trace audit 200/0; IR metadata
  50/0.
- ASan/UBSan selector on new candidate tree (`48_asan_ubsan_new_0768.log`):
  `PASS ASan/UBSan build (86s; version=1798370001)`, selected **61 test files
  x 2 modes = 122**, all PASS, `ASAN/UBSAN CHECKS PASSED`, **0 ASan/LSan
  failures**, **2220 recoverable UBSan diagnostic lines** tolerated
  (`V3_ASAN_SKIP_SELFHOST=1` per documented contract; strict zero-UB not
  claimed). This rerun covers the changed implementation test; prior-scope gap
  is closed.
- Final tree sync/audit and cleanup (`49_final_sync_new_0768.log`,
  `50_final_tree_audit_new_0768.log`, `51_cleanup_new_0768.log`) reconfirm
  exact 11-blob manifest, source/docs audit `75/0`, `doc_check failures=0`,
  binary identity `190e809e...33524d`, and `NO_MATCHING_CONTAINERS`.
- Consolidated new identity/digests are in
  `52_identity_and_digests_new_0768.txt`.

### Final limits

- PASS applies only to remote x64 Linux for the closed M5 slice of frozen
  candidate `0768bdbf`; no performance, zero-warmup, zero-bytecode,
  unified-engine/VM-replacement, or full LuaJIT 3.0 claim; arm64/rv64 runtime
  remains unverified.
- Recoverable UBSan diagnostics (2220 lines) remain tolerated by existing
  policy; strict zero-UB not claimed. Selfhost was skipped by documented ASan
  contract.
- No `src/`, `/workspace/luajit3/integ`, W2 worktree, or implementation-owned
  test/doc was edited by W3; no push, merge to integration, or CNB trigger was
  performed. Old `07f20bc9` FAIL history and earlier PASS records are preserved
  above.

## Gate compatibility addendum (post-0768 PASS; final verifier-only fix)

### Defect caught by lead merged-tree gate

Lead ran `v3/scripts/gate.sh` on the exact merged tree `09d0dbee`
(`LuaJIT 2.1.1798370001`, binary SHA-256
`190e809e790a9c04bcc4999c04970239e6759145eafb65ee8cb50a170933524d`) and
reported `FAIL xi_ssa_m5_diff.lua (default vs -joff output differs)` in
`/workspace/luajit3/coord/x64/m5_final_lead_gate_bench.log`: default
`checks=1924`, `-joff` `checks=1894`, all other 368 lines identical. This was
a **verifier-owned gate-policy defect only**: `v3/docs/CI_GATE.md` and
`v3/scripts/gate.sh` require deterministic byte-identical stdout across
default/`-joff` for `test/v3/*.lua` except timing-based `pattern_redos.lua`
and the two internal benchmarks. Production and candidate-owned files were
clean and unchanged; W3 did not modify `src/`, candidate-owned
`test/v3/xi_ssa_m5.lua` / `v3/docs/XI_SSA_M5.md`, or `v3/scripts/gate.sh`.

Root cause in verifier-owned `test/v3/xi_ssa_m5_diff.lua`: mode-specific
`if jit_on` blocks executed 30 fewer checks under `-joff`:
- guard trace structural/snapshot block: 28 JIT checks (14 fixed + 2 per each
  of 7 trace snapshots) versus 2 `-joff` checks, delta 26;
- branch-exit, bad-value, metatable-exit and zero-trip `-joff` branches each
  had one fewer check than the JIT branch (delta 4).

### Fix (verifier-owned only)

Updated only `test/v3/xi_ssa_m5_diff.lua` (commit recorded in
`/workspace/luajit3/coord/x64/m5_verify_track.md`) without weakening any JIT
check or dropping output lines:
- Guard `-joff` branch now runs 26 additional meaningful negative/no-trace
  checks (total 28 matching the JIT branch): bytecode length/content unchanged
  from pre-warm, zero patch sites, `BC_LOOP` located/in range/remains opcode
  85, no `BC_JLOOP` at loop or anywhere, single loop backedge, table-source
  PCs preserved, return PC/opcode/return-prep/entry range preserved; raw
  pre-warm stats show no XI trace build/abort/new compile attempt/rejection and
  no side-trace compile; dump stable/nonempty and equal fresh-source dump;
  fresh-source bytecode equality; wrapper equals direct interpreter call.
- Added one equivalent `-joff` bytecode-unchanged/no-patch check to each of
  branch-exit, bad-value, metatable-exit and zero-trip blocks, matching the
  three-check JIT counterparts.
- Default JIT path and check total remain unchanged; stdout remains the same
  368 lines. Both modes now emit `PASS xi_ssa_m5_diff checks=1924 failures=0`
  with byte-identical stdout SHA
  `6ae2787ede0b8bac2606092f8100e330ce6cd44325ad50d1ac15377ffaa88eae`. The
  pre-fix `-joff` `checks=1894` / SHA
  `941c54c4ad962cad1e8d2cabe10920ac9affa582193489b0e7138cf2dc285f21` is
  preserved as historical evidence only.

### Re-verification on unchanged frozen candidate `0768bdbf`

All remote x64 runs were on unchanged production/candidate blobs (11-blob
manifest `v3/verify_m5/frozen_candidate_0768.sha256` verified exact after the
verifier-only edit; only `test/v3/xi_ssa_m5_diff.lua` changed):
- Clean build/identity and manifest (`53_sync_and_build_gatefix.log`):
  `BUILD_RC=0`, 0 warning/error/rolling lines, `LuaJIT 2.1.1798370001`
  (`RELVER=1798370001`), binary SHA-256
  `190e809e790a9c04bcc4999c04970239e6759145eafb65ee8cb50a170933524d`;
  all 11 candidate blobs and 9 source blobs `OK`.
- Independent core (`54_core_gatefix.log`): selftest true; M5 diff default and
  `-joff` both `checks=1924 failures=0`, 368 lines, identical SHA
  `6ae2787e...eae`; trace audit `904/0`; IR metadata `163/0`; source/docs
  `75/0`; M4 diff `2042/0` both modes SHA `1f152574...874d`; M3 diff `918/0`
  both modes SHA `d2d0fe56...3deb`.
- Official non-external gate (`55_gate_gatefix.log`) with
  `V3_CHECK_LJ3=0 V3_CHECK_LJ2=0 V3_CHECK_51=0 V3_CHECK_SELFHOST=1
  V3_CHECK_BENCH=0 V3_CHECK_PERF=0 V3_CHECK_INTERNAL_BENCH=0 V3_CHECK_DOCS=1`:
  `PASS xi_ssa_m5_diff.lua (default)`, `PASS xi_ssa_m5_diff.lua (-joff)`, no
  output-diff failure; selfhost `ALL SELFHOST TESTS PASSED`; `doc_check
  failures=0`; final `ALL GATE CHECKS PASSED`, `GATE_RC=0`.
- Determinism subset after harness change (`56_determinism_subset_gatefix.log`):
  candidate-owned `test/v3/xi_ssa_m5.lua` default `100/100` PASS, `-joff`
  `20/20` PASS, 0 failures, identical stdout SHA
  `a653ce8dcf079fe56f85b4879dc846f88b07d0f2d270dbb73dd691e67a9afbb8`, last
  line `PASS xi_ssa_m5`; fresh full `test/v3/run.sh` `1/1` PASS, `rc=0`,
  `headers=120`, `fail_lines=0`; `DET_TOTAL... impl_runs=120 runsh_runs=1
  failures=0`. Prior full determinism evidence (`46`: 400/100 + 5 full runs)
  remains valid and unaffected.
- Fresh-process stress (`57_stress_gatefix.log`): **330 runs / 0 failures**:
  M5 diff default `120/0` + `-joff` `30/0`, both identical stdout SHA
  `6ae2787e...eae`; M3 default `50/0` + joff `10/0`; M4 `50/0` + joff `10/0`;
  trace audit `50/0`; IR metadata `10/0`.
- ASan/UBSan was not rerun because production and unmodified test-suite bytes
  did not change and this edit is verifier-only; prior new-candidate ASan
  scope remains `48_asan_ubsan_new_0768.log` (61 files x 2 = 122, 0 ASan/LSan
  failures, 2220 recoverable UBSan lines tolerated). Strict zero-UB not
  claimed.
- Final post-commit tree sync/audit and cleanup logs are
  `58_postcommit_sync_audit_gatefix.log` and
  `59_cleanup_gatefix.log`; consolidated identity/digests are in
  `60_identity_and_digests_gatefix.txt`. Final verdict remains **PASS** for
  frozen candidate `0768bdbf` remote x64 closed M5 slice; prior PASS/FAIL
  history and pre-gatefix mismatch evidence are preserved honestly. No push,
  integration merge, CNB trigger, or implementation edit was performed.
