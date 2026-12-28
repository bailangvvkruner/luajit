# C2 independent verification harness (x64 XI-SSA; historical M0–M5 fuzz/checkhook scope)

This document describes the independent C2 verification artifacts owned by
`v3/verify_c2/`. They add verification coverage only; no production source,
`test/v3/`, proof document, or existing per-slice verifier harness is modified.
All runtime evidence is produced on remote x64 Linux inside Docker from a clean
build; raw logs and digests live outside the repo under
`/workspace/luajit3/coord/x64/c2_verify_logs/` and are summarized in
`/workspace/luajit3/coord/x64/c2_verify.md`.

**Scope of this historical C2 section and CP3 extension:** the reusable C2
randomized fuzzer and checkhook harness described in Sections 1–4 were written
for the historical M0–M5 slices and still enumerate only those tests/shapes
(`xi_ssa_diff`, `m0`, `m1`, `m2`, preload, `m3`–`m5`). They are preserved
unchanged as historical C2 evidence. The CP3 verifier extension lives in the
separate namespace `v3/verify_cp3/` and adds M6–M9/general-shape randomized
differential coverage, a consolidated checkhook gate, strict/recover UBSan
driver reuse, runtime mutation sensitivity, and a fail-closed reusable
candidate manifest/driver (Section 5). The historical W3 per-slice harnesses
under `v3/verify_m6/`–`v3/verify_m9/` and `v3/verify_postm9_fix/` remain
unchanged and are also invoked by the CP3 checkhook gate.

## 1. Randomized Lua-subset differential fuzzer

Files:

- `v3/verify_c2/fuzz_gen.lua`: deterministic Park–Miller seeded generator.
  It combines a fixed 30-case corpus with generated cases (default: 300
  generated + 30 fixed = 330 small functions/programs). Fixed-seed runs are
  reproducible for the same `(seed, cases)` pair. Positive families cover:
  numeric/boolean scalars, arithmetic/comparisons, short-circuit `if/else`
  and `and`/`or` conditions, single/nested diamonds and loop PHIs, read-only
  table loads (`t.a`, `t[b]` constants, `t[i]`, `t[k]`), table-header loop
  bounds, `local` tables (TNEW/TDUP stores/reads, M1), string/local
  constants, read-only upvalues with live mutation (M2), strict fixed
  nested XI-to-XI calls (M2), and fixed multi-returns. A small explicit
  negative corpus (`numeric_for`, `pow`, global read, input table store,
  upvalue write, vararg) is classified as expected clean rejection (`SKIP`),
  not failure.
- `v3/verify_c2/fuzz_runner.lua`: compares success/failure, returned values
  (nil/boolean/string/number with `nan`/`inf`/`-inf`/`-0` normalization and
  `%.17g` formatting), and exact error strings against a fresh
  `jit.off` bytecode oracle across:
  - plain default-engine function with warmup/repeated calls,
  - `xi.compile(fn)` XI interpreter wrapper,
  - `xi.jit.compile(fn)` trace-bridge wrapper when accepted; clean static
    rejections of interpreter-only auto shapes are counted as expected
    `SKIP`/`jit_rejected` (not `FAIL`), while unexpected rejection of a
    known M5 trace shape is `FAIL`.

  Dynamic branch/PHI shapes (for example an alternating boolean carry or a
  short-circuit path that changes across iterations) follow the documented M5
  contract: either attach one verified loop-linked root trace (aborted XI
  attempts before success are allowed) or take the clean abort/penalty
  no-trace path (`BC_LOOP -> BC_ILOOP` or unchanged bytecode, never `JLOOP`).
  Fixed closed-shape cases still require one strict root trace with zero XI
  aborts. Differential equality, bytecode/dump stability, and truthful stats
  are enforced on both trace and clean-abort outcomes.

  Each case supplies runtime type/value variants (NaN, infinities, `-0`,
  numeric strings, bad strings, booleans, nil, tables, metatable `__index`,
  missing keys, extra args), repeated calls, periodic GC collection, table
  mutation/missing-key guard exits, and non-wrapper call fallback. Checks
  cover original function semantics/dump/bytecode stability, M2 `xi.stats`
  and `xi.jit.stats` sanity, M5 root-trace loop-link/patch (`BC_LOOP` →
  `BC_JLOOP`) invariants, `-joff` no-trace/no-patch behavior, and side-trace
  exclusion (monotonic stats plus loop-linked final trace; dynamic shapes may
  re-record a root trace after variant exits). Runner stdout is deterministic
  and must be byte-identical between default JIT and `-joff`; mode-specific
  trace counters (`jit_trace_cases`, `jit_abort_cases`, `jit_no_trace_cases`)
  go to an optional `--stats-out` file.
- `v3/verify_c2/mutation_check.sh`: copies the runner into `/tmp`, enables a
  synthetic fault marker in the copy (corrupting the first observed plain
  result), and verifies the mutated copy exits nonzero with a differential
  `FAIL` while the unmutated harness passes the same targeted case.

Pass/skip/fail rules: `PASS` = accepted paths match oracle and all contract
invariants hold (including allowed clean-abort no-trace outcomes on dynamic
or interpreter-only shapes); `SKIP` = explicit negative corpus expected
rejection, plus counted expected `xi.jit.compile` rejection of
interpreter-only auto shapes; `FAIL` = differential mismatch on an eligible
path, unexpected trace-shape rejection, unexpected negative acceptance, or
any stats/bytecode/dump/trace invariant failure.

Limits: the generator covers only the documented historical XI M0–M5 accepted
subset (plus explicit negative probes), not full Lua. It does not generate
numeric `for`, `^`, `//`, bit ops, varargs, globals, string concat/`LEN`,
method calls, coroutines, FFI, metamethod *execution* within XI, arbitrary
programs, or randomized M6–M9 call/allocation/table-store/coercion shapes;
metatables exercise guard fallback to original bytecode. It checks semantic
parity and contract invariants, not performance. M6–M9 coverage in the current
tree is the deterministic W3 per-slice harness set, not this C2 fuzzer.

## 2. Strict zero-UB / sanitizer gate

`v3/verify_c2/strict_ub_gate.sh` builds an independent static copy in `/tmp`
(never touches the worktree build) with:

- strict XI-source mode (`C2_UB_RECOVER=0`, default): target-only
  `TARGET_CFLAGS` instrumentation on the four XI implementation objects
  (`lj_xi.c`, `lj_xi_lower.c`, `lj_xi_ser.c`, `lj_xi_jit.c`) with
  `-fsanitize=undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer`
  and runtime `UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1:abort_on_error=0`.
  Other core LuaJIT objects are intentionally left uninstrumented so
  pre-existing core recover-mode diagnostics cannot abort the XI-scope run;
  the gate checks for `__ubsan_` symbols in the XI objects and fails if the
  strict instrumentation is missing. Host `minilua`/`buildvm` are never
  instrumented (they deliberately exercise unaligned/pointer tricks during
  header generation).
- recover baseline mode (`C2_UB_RECOVER=1`): full target build with
  `TARGET_CFLAGS="-fsanitize=undefined -fno-omit-frame-pointer"` and
  `UBSAN_OPTIONS=print_stacktrace=0:halt_on_error=0`; counts every diagnostic
  and prints unique `file:line` locations classified as pre-existing core
  diagnostic sites, failing if any originate in `src/lj_xi*.c`.

`C2_UB_SCOPE=xi` (default) runs `_verify_selftest`, all
`test/v3/xi_ssa_*.lua` tests default and `-joff`, the existing read-only
`v3/verify_m5/ir_metadata_audit.lua` (both modes) and `trace_audit.lua`
(default only; it requires JIT enabled), and the historical M0–M5 fuzz corpus
default and `-joff` (it does not add randomized M6–M9 generators). `C2_UB_SCOPE=all` runs the bounded whole-tree `test/v3` probe on the
same built binary (benchmarks and CLI/linter entry scripts skipped, matching
`v3/scripts/asan.sh`). The gate fails on any nonzero test exit or any UBSan
`runtime error:` in strict mode; the recover baseline reports total and
unique diagnostic locations without claiming zero-UB for the whole tree.
Pre-existing recover-mode core LuaJIT diagnostics are reported separately
from XI-scope strict results; no failure is hidden or reclassified as pass.

## 3. Checkhook build/test gate

`v3/verify_c2/checkhook_gate.sh` builds an independent static copy with
`XCFLAGS="-DLUAJIT_ENABLE_CHECKHOOK"` and runs selftest, the historical
implementation and verifier XI tests default/`-joff`
(`xi_ssa_m0/m1/m2/preload/m3/m4/m5`, `xi_ssa_m3/m4/m5_diff` only — not
M6–M9), the fuzz corpus default/`-joff`, and
`v3/verify_c2/checkhook_probe.lua`. The separate W3 per-slice gates
`v3/verify_m6/checkhook_gate.sh`–`v3/verify_m9/checkhook_gate.sh` cover the
current M6–M9 test/diff/probe sets; M9 also asserts positive hook hit counts
for plain interpreter/default-JIT/XI interpreter paths while recording
`xi_jit` hits honestly (no in-mcode hook claim). The probe compares line/count hook hit
counts on plain interpreter, plain default-JIT, and an XI-built loop trace
for the same source; `LUAJIT_ENABLE_CHECKHOOK` is a compile-time switch in
`lj_record.c` that skips the hookmask guard for XI-handled root traces, so
the probe records XI-specific hook behavior explicitly instead of assuming
test pass implies hook equivalence.

## 4. Remote usage for historical C2 (x64 Docker only)

All remote work uses the existing builder helper
`/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py` with a
unique workspace (`luajit3_x64_c2_verify`), the shared
`flock /workspace/luajit3/run.lock`, and `timeout` inside remote commands:

```sh
python3 .../owbuild.py sync /workspace/luajit3/wt_x64_c2_verify \
  --name luajit3_x64_c2_verify --clean --exclude .git \
  --exclude '*.o' --exclude src/luajit --exclude '*.a' --exclude .relver
python3 .../owbuild.py run --name luajit3_x64_c2_verify --no-kvm -- \
  bash -lc 'cd /workspace && timeout 600 bash v3/verify_c2/remote_build.sh'
python3 .../owbuild.py run --name luajit3_x64_c2_verify --no-kvm -- \
  bash -lc 'cd /workspace && timeout 600 bash v3/verify_c2/remote_fuzz.sh'
python3 .../owbuild.py run --name luajit3_x64_c2_verify --no-kvm -- \
  bash -lc 'cd /workspace && timeout 1500 bash v3/verify_c2/remote_strict_ub.sh'
python3 .../owbuild.py run --name luajit3_x64_c2_verify --no-kvm -- \
  bash -lc 'cd /workspace && timeout 900 bash v3/verify_c2/remote_checkhook.sh'
```

`v3/verify_c2/frozen_tree.sha256` is the default **current-tree snapshot**
manifest of listed C2 harness/source/test/doc blobs, refreshed for the current
tree by the verifier-fix pass; it is not a historical M0–M5 candidate freeze
and does not claim those old blobs. `remote_build.sh` checks the selected
manifest fail-closed with `sha256sum -c` and exits nonzero on any missing,
empty, tampered, or missing-entry manifest result, even when the build itself
succeeds (`BUILD_RC=0`); manifest failure is never masked by `BUILD_RC`.
For a per-candidate/frozen run, pass an explicit candidate manifest as the
first argument or via `C2_MANIFEST=/path/to/frozen.sha256` and record its
digest with the candidate evidence. `v3/verify_c2/manifest_failclosed_test.sh`
is the verifier-owned positive/negative test using temporary copies and a stub
`make` (tampered entry, missing entry, missing manifest file must exit
nonzero; current manifest and fresh temp manifest must pass). Remote temporary
build/test directories are under `/tmp/lj3_c2_*` and removed by the scripts;
the container is cleaned by `owbuild.py run --rm` and final cleanup is
verified with `NO_MATCHING_CONTAINERS`.

## 5. CP3 verifier extension (`v3/verify_cp3/`, current post-M9-fix tree)

All CP3 artifacts are verifier-owned; historical `v3/verify_c2/` files,
historical M7/M8/M9/post-M9-fix frozen manifests/proofs/verifiers, and
candidate `test/v3/` files are byte-identical to their frozen versions.
Remote CP3 logs live outside the repo under
`/workspace/luajit3/coord/x64/cp3_verify_logs/` and are summarized in
`/workspace/luajit3/coord/x64/cp3_verify.md`.

### 5.1 M6–M9 and general-shape randomized differential fuzzer

- `v3/verify_cp3/fuzz_gen.lua` is a deterministic Park–Miller generator in a
  CP3 namespace (no edits to C2 files). Fixed corpus: 22 curated cases;
  default generated corpus: 120 cases (`--cases`), total 142 cases.
  Generated families cycle across eight templates: M6 local/param table-store
  loops, M7 numeric-string coercion (`+ - * / %`), M8 pure-helper loop, M9
  fixed-array allocation/rewrite/constant-key loop, M9 eligibility rejection
  shapes (dynamic key, string key, escape, multiple allocations), general
  impure helper-call, general allocation/escaping param store, and general
  string CAT/LEN rejection shapes with randomized constants and seeds.
  Fixed cases also load the current `v3/bench/mixed_workload.lua` and
  `v3/bench/string_ops_loop.lua` blockers explicitly as expected rejections.
- `v3/verify_cp3/fuzz_runner.lua` compares each case against a fresh
  `jit.off` oracle across default JIT and `-joff` modes, checks exact M2
  wrapper parity, exact active M8 eligibility literal rejection
  (`XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT`),
  non-stale error text, `compile_attempts`/`compile_rejections` truthfulness,
  and no trace built on rejected JIT compile. Accepted M2/JIT cases check
  result/value/table parity including mutated argument tables (`inspect_args`
  for param-store/general-alloc shapes). Accepted JIT cases also warm the
  wrapper to a loop-linked trace (`traceinfo(trace).linktype == "loop"`,
  `link == trace`), verify `trace_built` increases with `trace_aborts`
  unchanged, and re-check all variants after trace attachment. Its stdout is
  deterministic CASE lines plus one summary and is byte-identical between
  default JIT and `-joff`; mode-specific and accepted/rejected counts go only
  to `--stats-out`. The built-in anchor
  `local HARNESS_FAULT_MARKER = false -- CP3_FUZZ_MUTATION_ANCHOR` is used by
  `v3/verify_cp3/fuzz_mutation_check.sh` on a temporary copy only.
- `v3/verify_cp3/remote_fuzz.sh` requires a numeric `CP3_RELVER`, runs CP3
  driver manifest/required/checkhook-source prechecks, selftest, default seed
  `20261227`/120 generated cases, `-joff` parity, extra seed
  `424242`/48 cases parity, deterministic repeat seed `777`/8 cases, stats
  isolation, and the temporary-copy mutation sensitivity check. Recorded
  remote CP3 run (`012_remote_fuzz.log`): default seed total 142 cases
  (`pass=142 fail=0 accept=68 reject_jit=53 reject_m2=21`), default-vs-`-joff`
  stdout byte-identical; extra seed total 70 cases
  (`pass=70 fail=0 accept=32 reject_jit=26 reject_m2=12`),
  default-vs-`-joff` byte-identical; repeat seed 8 cases deterministic
  byte-identical; temporary-copy fuzzer mutation baseline rc=0/mutated rc=1.
  Exact output SHA-256 values and per-mode stats are recorded in the remote
  CP3 log.

### 5.2 Consolidated checkhook gate and runtime mutation sensitivity

- `v3/verify_cp3/checkhook_gate.sh` first runs fail-closed CP3 driver
  manifest/required/checkhook-source prechecks, the frozen
  `v3/verify_postm9_fix/manifest_check.sh`, the pending-placeholder scan of
  `v3/verify_postm9_fix/gate_values.txt`, and
  `v3/verify_postm9_fix/source_docs_audit.sh` before any build. It then copies
  the candidate tree to an independent temporary directory and builds a
  static binary with `XCFLAGS="-DLUAJIT_ENABLE_CHECKHOOK"` (never touching the
  worktree binary).
- Runtime coverage in the gate: selftest; CP3 runtime hook probe
  (`v3/verify_cp3/checkhook_probe.lua`) covering line and count hooks on plain
  interpreter, plain JIT, XI interpreter wrapper, and accepted XI JIT loop
  trace (`table_alloc_loop`), exact results, non-idempotent field-store
  no-replay, and hook-off resume on the same XI store trace; post-M9
  ordinary+XI hookmask IR audit (`checkhook_ir_audit.lua` with frozen
  `gate_values.txt`); post-M9 checkhook probe regression; CP3 fuzzer
  default/`-joff` byte-identical stdout; M0–M2/preload/post-M9-fix candidate
  tests default and `-joff`; M3–M9 candidate tests `-joff`; post-M9-fix
  differential default and `-joff` with byte-identical stdout plus
  default-build-vs-checkhook stdout parity. Historical frozen M3–M9
  default-mode exact-IR-shape tests are not run under checkhook (same
  preserved-test rationale as `v3/verify_postm9_fix/checkhook_gate.sh`; no
  historical test is weakened). The default-build parity check requires the
  candidate default build at `$ROOT/src/luajit` (produced from the CP3
  manifest before the gate) and fails closed if it is absent. The gate
  prechecks manifest/audit failure before build, so a manifest failure
  cannot be masked by a successful build.
- Honest claim boundary: the probe verifies volatile hookmask guard exit for
  accepted XI loop traces and exact hook parity. For `xi_m2`, the probe
  records zero original/wrapper-frame hook events while verifying that hooks
  remain active in the caller (`all_hits > 0`); it does not claim
  hook-aware XI mcode instrumentation or inlined XI frame line events.
- `v3/verify_cp3/remote_checkhook.sh` requires numeric `CP3_RELVER` and runs
  the gate with bounded timeout.
- Recorded remote CP3 checkhook run (`013_remote_checkhook.log`): static
  checkhook build succeeded with 0 warning lines and 0 error lines (binary
  `40afd20010416a38e0e6646faaa99aa2520d2448dd57ec846b203ae050300810`),
  gate summary `runs=22 failures=0 probe_rc=0 ir_rc=0 postm9_probe_rc=0
  fuzz_rc=0`, CP3 runtime probe `checks=72 failures=0` (line/count parity,
  no-replay, hook-off resume), post-M9 IR audit `checks=35 failures=0`, and
  CP3 fuzzer parity `pass=142 fail=0`.
- `v3/verify_cp3/checkhook_mutation_test.sh` copies the gate script and probe
  into a temporary directory, flips only the temporary probe's anchor
  `local HARNESS_FAULT_MARKER = false -- CP3_CHECKHOOK_MUTATION_ANCHOR`, and
  runs the temporary gate copy against the original candidate root (so the
  original repository probe/manifest stay untouched). The temporary gate must
  pass all prechecks, fail at runtime on the faulted probe, and exit nonzero;
  the repository probe SHA is re-checked unchanged. `remote_mutation.sh` runs
  this with numeric `CP3_RELVER`. Recorded remote run
  (`014_remote_checkhook_mutation.log`): the faulted temporary probe failed
  at runtime (`FAIL cp3_checkhook_probe CP3_CHECKHOOK_MUTATION_ANCHOR active`,
  probe `checks=75 failures=1`, gate `runs=22 failures=1`, mutated gate rc=1)
  while the repository probe SHA stayed unchanged.

### 5.3 Strict/recover UBSan scope and boundaries

- `v3/verify_cp3/remote_ub.sh` reuses the existing
  `v3/verify_c2/remote_strict_ub.sh` / `strict_ub_gate.sh` unchanged after
  CP3 manifest/driver and post-M9 manifest prechecks, passing numeric
  `CP3_RELVER` as `C2_RELVER`.
- `C2_UB_SCOPE=xi` current-tree glob runs selftest, all current
  `test/v3/xi_ssa_*.lua` tests default and `-joff` (including M6–M9 and the
  post-M9-fix candidate/diff tests), M5 trace/IR audits, and the historical
  C2 fuzz corpus (not the new CP3 fuzzer). Strict mode instruments only the
  four `src/lj_xi*.c` objects with
  `-fsanitize=undefined -fno-sanitize-recover=undefined` and
  `halt_on_error=1`; other core LuaJIT objects remain uninstrumented, so this
  is **not** whole-tree strict-zero-UB.
- `C2_UB_SCOPE=all` in strict mode reuses that split build and runs the
  bounded whole-tree `test/v3` default/`-joff` probe; it is a probe under the
  same XI-instrumented build, not a whole-tree strict-instrumented build.
- Strict/recover test invocation counts and outcomes in the recorded remote
  CP3 run (`015_remote_ub.log`): strict `scope=xi` `runs=54 ub_lines=0
  failures=0` (XI objects instrumented, non-XI core uninstrumented); strict
  `scope=all` `runs=133 ub_lines=0 failures=0` (the same XI-only split
  instrumentation, bounded whole-tree probe, **not** whole-tree strict-zero-
  UB); recover `scope=xi` `runs=54` with 1,166 tolerated core `runtime error:`
  reports and `RECOVER_XI_SOURCE_UB_LOCATIONS=0 failures=0`; recover
  `scope=all` `runs=133` with 2,429 tolerated core reports and
  `RECOVER_XI_SOURCE_UB_LOCATIONS=0 failures=0`. Tolerated recover
  diagnostics were in pre-existing core compiler/parser/assembler code (for
  example `lib_jit.c:792` misaligned `uint32_t` load, `lj_parse.c:1290/1313/
  1330` misaligned `GCobj` member access, and `lj_emit_x86.h`/
  `lj_asm_x86.h`/`lj_asm.c` sites), never in `src/lj_xi*.c`. Runtime
  diagnostic line counts can vary slightly between runs due to execution/trace
  nondeterminism; invocation counts above are exact for the current-tree
  scripts included by the reuse gate (the gate's historical C2 fuzz corpus,
  not the new CP3 fuzzer). Recover mode instruments the full target with
  `-fsanitize=undefined`, records total/unique `runtime error:` diagnostic
  locations, tolerates those pre-existing core diagnostics at runtime, and
  fails if any originate in `src/lj_xi*.c`. Thus the strict boundary is zero
  UB in instrumented XI C objects/scope only, not zero UB across the whole
  tree or JIT/DynASM-generated machine code.

### 5.4 Reusable manifest/driver and static negative self-tests

- `v3/verify_cp3/candidate_manifest.sha256` is an explicit sorted `sha256sum`
  manifest of current-tree candidate source, build inputs, `test/v3`, bench,
  docs, scripts, and verifier harnesses (not the manifest itself; no generated
  binary/log/placeholder entries). Override with `CP3_MANIFEST=/path` or
  `CP3_ROOT=/path` for another candidate. The `v3/verify_cp3/driver.sh`
  parser fails closed on missing/empty/malformed/duplicate/forbidden-path/
  missing-file/hash-mismatch entries; `--required-only` fails closed on
  missing/empty required audit/script files; `--checkhook-source-only` checks
  the shared guard definition/call sites in `src/lj_record.c` and
  `src/lj_xi_jit.c`; `--plan-c2` now runs the manifest check before printing
  or optionally executing C2 commands. `manifest` failure is checked before
  build in CP3 remote drivers/gates and is never masked by `BUILD_RC=0`.
  `v3/verify_cp3/remote_build.sh` runs the CP3 manifest/driver and post-M9
  frozen-manifest prechecks before and after a clean default build and exits
  nonzero on manifest failure regardless of build result.
- Historical `v3/verify_c2/frozen_tree.sha256` is preserved byte-identical. It
  pins the historical pre-CP3 `v3/docs/C2_VERIFICATION.md`; a direct
  `sha256sum -c` therefore reports only that documented doc update as a
  mismatch while all other historical C2 entries still match. The frozen C2
  manifest is not edited or weakened; the CP3 candidate manifest pins the
  current C2 doc and all historical C2 frozen files.
- `v3/verify_cp3/negative_mutation_test.sh` runs baseline manifest/required/
  guard checks and injected static defects using temporary copies/trap
  cleanup: bad manifest hash, missing manifest, empty manifest, malformed
  manifest, `--plan-c2` missing-manifest fail-closed, missing required audit,
  missing required script, and omitted XI loop checkhook guard call.
- `v3/verify_cp3/source_docs_audit_matrix.sh` documents and verifies the
  historical audit boundary: the frozen historical M7/M8/M9
  `source_docs_audit.sh` scripts remain unchanged and are expected to fail on
  the post-M9-fix tree due to their historical frozen hashes/source
  boundaries, while current `v3/verify_postm9_fix/manifest_check.sh` and
  `source_docs_audit.sh` must pass. No historical audit is weakened or
  rewritten. Recorded remote CP3 run
  (`016_remote_source_docs_audit_matrix.log`): historical M7 audit rc=1
  fail_lines=15, M8 rc=1 fail_lines=10, M9 rc=1 fail_lines=6;
  `CURRENT_POSTM9_MANIFEST PASS ... entries=26/26` and
  `CURRENT_POSTM9_AUDIT PASS ... checks=173 failures=0`; matrix prints
  `PASS cp3_source_docs_audit_matrix historical_expected_failures=3
  current_pass=2`.

## 6. Honest limits

- The historical C2 fuzzer uses a restricted M0–M5 generator, and the CP3
  extension covers the documented M6–M9 and general call/alloc/CAT/LEN
  rejection shapes only; neither is full Lua grammar or a formal soundness
  proof. CP3 fuzz case counts are bounded (default 142 total cases plus extra
  seeded 70-case and 30-case runs).
- Strict UBSan covers compiled C code reachable from the XI scope/fuzz
  corpus; JIT/DynASM-generated machine code is not instrumented and is
  outside UBSan coverage. Strict mode is XI-object-only, so no whole-tree
  strict-zero-UB claim is made; recover mode reports pre-existing core
  diagnostics without suppressing them and fails on any XI-source diagnostic.
- The historical C2 checkhook gate remains M0–M5-only and unchanged. The CP3
  consolidated checkhook gate covers the current tree runtime/probe/tests/fuzz
  under `LUAJIT_ENABLE_CHECKHOOK`, but does not claim hook-aware XI mcode
  instrumentation or inlined XI frame line events. It also does not add M10
  or any new XI eligibility slice.
- Historical `source_docs_audit.sh` scripts for frozen M7/M8/M9 are expected
  to fail on the post-M9-fix tree and are retained byte-for-byte; only the
  current `v3/verify_postm9_fix/` audit and manifest check are current-tree
  authority.
- All runtime/clean-build evidence is remote x64 Linux Docker only; no
  local compilation, ARM64/RV64, QEMU, or performance claim is made. Historical
  C2/M9 logs and proofs are preserved unchanged; static negative tests are
  temporary-copy checks and do not replace remote runtime evidence.
