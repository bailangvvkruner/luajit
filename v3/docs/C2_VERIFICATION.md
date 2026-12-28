# C2 independent verification harness (x64 XI-SSA; historical M0–M5 fuzz/checkhook scope)

This document describes the independent C2 verification artifacts owned by
`v3/verify_c2/`. They add verification coverage only; no production source,
`test/v3/`, proof document, or existing per-slice verifier harness is modified.
All runtime evidence is produced on remote x64 Linux inside Docker from a clean
build; raw logs and digests live outside the repo under
`/workspace/luajit3/coord/x64/c2_verify_logs/` and are summarized in
`/workspace/luajit3/coord/x64/c2_verify.md`.

**Scope limitation (current tree):** the reusable C2 randomized fuzzer and
checkhook harness were written for the historical M0–M5 slices and still
enumerate only those tests/shapes (`xi_ssa_diff`, `m0`, `m1`, `m2`, preload,
`m3`–`m5`). They do **not** generate randomized M6–M9, effectful-call,
general-allocation, or string (`CAT`/`LEN`) cases. Current M6–M9 verification
uses the reusable per-slice W3 harnesses under `v3/verify_m6/`–`v3/verify_m9/`
(especially `v3/verify_m9/remote_verify_core.sh`, `remote_probe.sh`,
`trace_audit.lua`, `ir_metadata_audit.lua`, `source_docs_audit.sh`,
`pre_s2_probe_audit.sh`, and `checkhook_gate.sh`), which run curated exact
differential/trace/IR/checkhook/regression checks. Extending the C2 fuzzer and
checkhook lists to M6–M9/general shapes remains a follow-up (audit RTE-07) and
is not claimed here.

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

## 4. Remote usage (x64 Docker only)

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

## 5. Honest limits

- The fuzzer uses a restricted historical M0–M5 generator, not full Lua
  grammar; it can miss unsupported-opcode interactions or deep CFG errors
  outside its templates, and it has no randomized M6–M9/general-shape family
  (RTE-07 follow-up; not claimed).
- Fuzz case counts are bounded (default 330 small cases plus extra seeded
  subset); they are evidence, not a formal soundness proof.
- Strict UBSan covers compiled C code reachable from the XI scope/fuzz
  corpus; JIT/DynASM-generated machine code is not instrumented and is
  outside UBSan coverage. Whole-tree strict mode may expose historical
  recover-mode core diagnostics; those are reported, not suppressed.
- The C2 checkhook build/gate verifies compile/runtime/test behavior and
  probes hook visibility for its historical M0–M5 set; it does not run M6–M9
  tests and does not claim checkhook-aware XI trace instrumentation. Current
  M6–M9 checkhook coverage is the separate W3 per-slice gate set; M7/M8 gates
  now fail closed when a required test/diff file is missing.
- The manifest refresh and negative shell tests in this verifier-fix pass are
  static/temporary-copy checks; no local compile, remote build, or new remote
  runtime evidence was produced here. Historical C2/M9 logs and proofs are
  preserved unchanged.
- All runtime/clean-build evidence is remote x64 Linux Docker only; no
  ARM64/RV64, QEMU, or performance claim is made.
