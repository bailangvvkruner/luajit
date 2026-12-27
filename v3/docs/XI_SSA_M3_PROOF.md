# XI-SSA M3 Independent Verification Proof

Verifier: independent verifier agent (bailangvvkg identity for artifact
commits). Worktree: `/workspace/luajit3/wt_xi_m3_verify`; branch:
`v3/core-xi-m3-verify`. All builds, tests, sanitizer runs and probes were run
remotely on the x64 Linux Docker builder via `owbuild.py` inside the exclusive
workspace `luajit3_verify_xi_m3`; no local compilation or test execution was
performed. Remote commands were serialized with
`flock /workspace/luajit3/run.lock` and bounded with `timeout`. No CNB trigger
was used.

## Verdict

| Target | SHA / epoch | Independent verdict |
| --- | --- | --- |
| Integrated tree (`v3-integ`) | `a616018090b753a6a6f184704dc3c87d16fbff0a`, epoch `1798347422` (code identical to `c8dc75d`, docs-only difference) | **PASS** |
| Original M3 candidate | `ea27d32db8aeb50446e7780a5703ede63bcb22f3`, epoch `1798346064` | **FAIL** (independent preload-provenance and JIT-patch-normalization probes) |

The final M3 verdict is **PASS on the integrated tree at `a616018`** based on
independent remote runs recorded below. The candidate result is retained for
history: the candidate's own test suite passed, but independent probes found
two real defects that the integration commits fixed and that were then
independently re-tested on the integrated tree.

Base merge-base with `b7f064a`: `b7f064a47f75dd95f333ea90705b465e54a12d05`.

## Candidate `ea27d32` independent findings

Remote candidate build (`luajit3_verify_xi_m3`, clean sync from candidate
worktree before resetting the verify branch to the integrated tree):

- `make clean && make -j8`: RC 0, 0 warning/error lines.
- Version: `LuaJIT 2.1.1798346064`; binary SHA-256:
  `113699407eb93c5bc3c1ff8228bc0b8284bffa211cf1d79e0013758548325a65`.
- Candidate's own tests: `xi_ssa_preload.lua` default and `-joff` PASS;
  `xi_ssa_m3.lua` default and `-joff` PASS; `xi._verify_selftest()` true;
  probe JIT stats `compile_attempts=1 compile_rejections=0 trace_built=1
  trace_aborts=0`.
- Independent probe (`v3/verify_m3/candidate_probe.lua`):
  - `CANDIDATE_PROVENANCE_PRELOAD true`: a structurally valid blob with a
    forged numeric constant and recomputed CRC was accepted by
    `xi.preload`; the attached M2 wrapper then returned `5.00048828125`
    instead of `6` for input `5`. The probe's byte splice corrupts the
    constant payload bytes (off-by-one in the probe's double replacement, so
    the forged value is `0.00048828125`, not `2.0`); it is still a valid
    structurally verified forged payload with a valid CRC. Candidate
    `xi_preload_lua` attached after deserialization/verification without the
    prototype re-lowering provenance comparison later added by integration
    commit `6ca03cb` (and its test/preload support commits).
  - `CANDIDATE_PATCHED_DUMP false missing BC_LOOP for natural loop`: after
    warming the loop and letting the normal JIT patch `BC_LOOP` to
    `BC_JLOOP`, `xi.dump` failed. Candidate `xi_proto_hash` hashed raw
    `proto_bc(pt)[i]` and its v4 lowering/verifier did not normalize
    JIT-patched bytecode; integration commit `a3e7942` added `lj_xi_norm_bc`.
- Source audit also showed candidate `lj_xi_verify` lacked the target
  predecessor-range bounds check fixed by integration commit `7beb287`
  (`v.blocks[t].first_pred` was used before validating its range); the
  integrated ASan run exercised malformed predecessor/successor mutations and
  passed.

Candidate evidence log: `/workspace/luajit3/coord/xi_m3_verify_logs/candidate_build_probe.log`.

## Integrated tree `a616018` evidence

Tree state verified: HEAD `a616018090b753a6a6f184704dc3c87d16fbff0a`,
epoch `1798347422`, code identical to `c8dc75d` except two documentation files
(`v3/docs/XI_SSA_PRELOAD.md`, `v3/docs/XI_SSA_PRELOAD_PROOF.md`). Local and
remote source hashes matched for `src/lj_xi.h`, `src/lj_xi.c`,
`src/lj_xi_lower.c`, `src/lj_xi_ser.c`, `src/lj_xi_jit.c`, `src/lj_record.c`,
`src/lj_trace.c`, `src/lj_jit.h` (remote hashes in `integ_core.log`).

### Build and binary

- `make clean && make -j8` in remote container: RC 0, 0 warning/error lines.
- Version: `LuaJIT 2.1.1798347422`.
- Binary SHA-256:
  `2c887b9c7e827e0c4e30f469bc12692930cbb05bc0b2daa3e5428d2144e24dda`.

### Test and check results

| Check | Default JIT | `-joff` | Result |
| --- | --- | --- | --- |
| `xi_ssa_m0.lua` | PASS | PASS | 0 failures |
| `xi_ssa_m1.lua` | PASS | PASS | 0 failures |
| `xi_ssa_m2.lua` | PASS | PASS | 0 failures |
| `xi_ssa_preload.lua` | PASS | PASS | 0 failures |
| `xi_ssa_m3.lua` | PASS | PASS | 0 failures |
| `xi_ssa_diff.lua` | 13410 checks, 0 failures | 13410 checks, 0 failures | PASS |
| `xi_ssa_m1_diff.lua` | 8442 checks, 0 failures | 8442 checks, 0 failures | PASS |
| `xi_ssa_m2_diff.lua` | 5262 checks, 0 failures | 5262 checks, 0 failures | PASS |
| `xi_ssa_m3_diff.lua` (independent verifier harness) | 909 checks, 0 failures | 909 checks, 0 failures | PASS, identical stdout |
| `xi_ssa_preload_diff.lua` | 1131 checks, 0 failures | 1131 checks, 0 failures | PASS |
| `v3/verify_m3/trace_audit.lua` (verifier-only) | 674 checks, 0 failures | not applicable | PASS |
| `test/v3/run.sh` (full, benchmarks included) | 56 scripts × 2 modes = 112 invocations | included | RC 0, 0 failures |
| `v3/scripts/doc_check.sh` | — | — | failures=0; tree 56 scripts / xi 10 / quick 54; ASan selector 57 files / 114 invocations |
| `v3/scripts/asan.sh` (`V3_ASAN_SKIP_SELFHOST=1`) | 57 files × 2 modes = 114 invocations | included | `ASAN/UBSAN CHECKS PASSED` |

ASan/UBSan details: independent static sanitizer build succeeded in 21 s for
version `1798347422`; all 57 selected files passed both modes; no
AddressSanitizer memory error was reported. The run used
`ASAN_OPTIONS=detect_leaks=0`, `V3_ASAN_SKIP_SELFHOST=1`, default recover-mode
UBSan (`V3_ASAN_STRICT_UB` not enabled), and recorded 2069 recoverable UBSan
diagnostic lines (the script notes known pre-existing core LuaJIT diagnostics;
strict zero-UB was not claimed).

### Independent harness methodology

`test/v3/xi_ssa_m3_diff.lua` was replaced with a verifier-authored harness
that does not import or copy implementation harness helpers:

- Every tested function is loaded twice from the same source. The oracle copy
  has JIT disabled with `jit.off(oracle)` and therefore executes the original
  unmodified bytecode in the interpreter; the wrapper comes from
  `xi.jit.compile`.
- Results are compared through exact `pcall` captures, formatting numbers
  (`nan`, `inf`, `-inf`, `-0`, `%.17g`), strings, tables/functions, booleans,
  nil, error strings and multiple returns. Output is deterministic and
  identical under default JIT and `-joff` (`checks=909 failures=0`).
- 24 differential families cover all six comparisons, `ADD/SUB/MUL/DIV/MOD/
  UNM`, multiple and dead PHIs, header arithmetic chains, constant header
  loops, fractional/negative steps, zero-trip loops, NaN/inf/-0/div0/mod0,
  int32 edges, guard exits from string coercion and boolean/nil/table errors,
  repeated exits, multi-returns, and extra/missing arguments.
- API/rejection checks cover non-functions, C functions, missing argument,
  16 rejected shapes (`table`, string concat, upvalue, call, allocation,
  `NOT`, boolean PHI, branch body, nested loop, return in loop, `for`, two
  loops, short-circuit header, vararg, child proto, M2 non-loop), exact error
  messages where documented, attempt/rejection counters, bytecode and
  `string.dump` stability, M2 stats isolation, separate M3 stats/reset, no
  attached trace on rejection, and accepted-compile side-effect checks.
- Preload checks cover XIB1 format 2 / LXIR v4, roundtrip and idempotence,
  bad magic/CRC/version/truncation, wrong-prototype binding, forged numeric
  constant with valid CRC rejected with `does not match prototype lowering`,
  v4 defslot mutation rejected, debug line mutation accepted, and JIT-patched
  bytecode dump/preload/compile normalization.
- Verifier helper functions and the main harness chunk are disabled with
  `jit.off` so harness bookkeeping cannot create incidental JIT traces.

### Independent trace authenticity / lifecycle audit

`v3/verify_m3/trace_audit.lua` passed 674 checks with 0 failures. It
independently checks:

- Root-entry restriction: 800 zero-trip calls on a marked proto build no
  trace at function entry and no XI trace.
- After warming, exactly one XI `trace_built`, no aborts, M2 stats unchanged,
  one attached root loop trace (`linktype=loop`, self-linked).
- Exactly one bytecode patch site (`BC_LOOP` → `BC_JLOOP`); trace IR contains
  exactly one `IR_LOOP`, loop-carried PHIs, numeric SLOADs, numeric arithmetic
  and comparison guards; only allowed numeric-loop IR ops appear (no
  tables/strings/calls/allocations/stores).
- Non-empty machine code, non-zero mcode address/loop offset, valid snapshots
  with loop-entry and exit PCs and no snapshot pointing at the patched
  `BC_JLOOP`.
- Repeated zero-trip and operand-guard exits (string coercion, boolean error)
  create no side trace, no new XI trace and no abort; the root trace stays
  attached.
- Lifecycle: `jit.flush` rebuilds and increments `trace_built`; `jit.off`
  suppresses traces; `jit.on` rebuilds; GC retains trace; `string.dump`/
  `loadstring` builds trace and dump remains stable; deep stack wrapper
  returns the expected result.

Source audit confirms the builder is invoked only from `lj_record_setup`'s
root `BC_LOOP` branch for a verified eligible v4 sidecar at the matching
`loop_pc`; `lj_xi_jit_record_loop` consumes the verified sidecar, emits trace
IR through `lj_ir_set`/`lj_opt_fold`/`lj_ir_emit`, uses real frame/slots and
snapshots, and stops via `lj_record_stop(J, LJ_TRLINK_LOOP, traceno)`.
Mismatched eligible starts abort through `J->xi_trace` instead of falling back
to the bytecode recorder. Side traces and non-loop root traces for marked
protos are rejected in `trace_start` before trace allocation. The C wrapper
delegates to `lj_xi_call_original`; rejection paths leave bytecode, dump,
sidecar and M2 stats untouched.

### Integration fixes independently re-tested

- `1abda7c`, `9d866db`: integrated `xi_ssa_preload.lua` default/`-joff` PASS;
  format-2 provenance test now exercises a valid numeric `CONST` mutation.
- `a3e7942`: independent harness dumps, preloads and M3-compiles a loop after
  normal JIT patching; all succeed and dump matches canonical blob. Candidate
  failed this probe with `missing BC_LOOP for natural loop`.
- `7beb287`: independent ASan run includes `xi_ssa_preload_diff.lua` malformed
  block `first_pred`/`succ_pred` mutations (valid CRC) and passes without an
  AddressSanitizer report; integrated source contains the bounds check.
- `6ca03cb`: independent harness rejects forged constant and defslot payloads
  and wrong-prototype blobs, while accepting debug line metadata; candidate
  accepted forged constant payload.
- `81e1a8a`: integrated `xi_ssa_preload_diff.lua` 1131/0 in both modes.
- `c8dc75d`: clean build has zero warning/error lines with dependency tracking
  fix. `a616018` differs from `c8dc75d` only in two preload documentation files.

## Commands executed (representative)

```sh
# Candidate and integrated sync (exclusive workspace)
timeout 300 flock /workspace/luajit3/run.lock -c \
  'python3 /home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py sync \
   /workspace/luajit3/wt_xi_m3_verify --name luajit3_verify_xi_m3 --clean \
   --exclude .git --exclude "*.o" --exclude src/luajit --exclude "*.a"'

# Remote build/tests (workspace luajit3_verify_xi_m3; .relver written inside container)
timeout 900 flock /workspace/luajit3/run.lock -c \
  'python3 /home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py run \
   --name luajit3_verify_xi_m3 -- bash -lc \
   "echo 1798347422 > .relver && bash v3/verify_m3/remote_core.sh"'

timeout 960 flock /workspace/luajit3/run.lock -c \
  'python3 /home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py run \
   --name luajit3_verify_xi_m3 -- bash -lc \
   "timeout 900 env LUA_PATH= LUA_INIT= V3_LUAJIT_BIN=./src/luajit V3_JIT_MODE=on sh test/v3/run.sh"'

timeout 1600 flock /workspace/luajit3/run.lock -c \
  'python3 /home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py run \
   --name luajit3_verify_xi_m3 -- bash -lc \
   "timeout 1500 env V3_ASAN_BUILD_DIR=/tmp/xi_m3_asan_verify_a616018 \
    V3_ASAN_KEEP_BUILD=0 V3_ASAN_SKIP_SELFHOST=1 V3_JOBS=8 \
    ASAN_OPTIONS=detect_leaks=0 bash v3/scripts/asan.sh"'
```

Exact logs (local): `/workspace/luajit3/coord/xi_m3_verify_logs/`:

- `candidate_sync.log`, `candidate_sync2.log`, `candidate_sync3.log`
- `candidate_build_probe.log`
- `integ_sync.log`, `integ_core.log`, `integ_runsh.log`, `integ_asan.log`
- `integ_m3_debug.log`, `integ_debug2.log`, `integ_debug3.log` (harness
  development/diagnostic runs; final independent pass is
  `integ_final_checks.log` plus `integ_core.log`/`integ_runsh.log`/
  `integ_asan.log`)
- `integ_sync_final.log`, `integ_final_checks.log` (final clean sync and re-run
  after removing debug-only stderr hooks from the harness)

## Verifier-side harness corrections (not M3 defects)

During harness development, two verifier-side issues were diagnosed and fixed
before the final runs: (1) an infinite `while i ~= n` test with a missing
argument (`n=nil`) was removed; (2) helper-function JIT compilation created an
incidental return trace that made `jit.util.stats().compiled` increase during
the audit, so verifier helpers are now `jit.off`. Final runs have zero
failures.

## Honest limits

- Validation is remote x64 Linux only; ARM64/RV64 and cross-architecture blob
  interchange were not run.
- ASan/UBSan validation skipped the slow selfhost suite
  (`V3_ASAN_SKIP_SELFHOST=1`), used recover-mode UBSan (2069 tolerated
  pre-existing diagnostics; strict zero-UB not tested), and used
  `detect_leaks=0`. The normal `test/v3/run.sh` ran all 56 scripts including
  both benchmarks, but the separate selfhost gate was not independently rerun.
- Trace authenticity evidence combines source audit with runtime `jit.util`
  inspection of IR ops, types, snapshots, mcode, stats, patch site and
  side-trace blocking; it is not a formal proof of C implementation
  equivalence.
- M3 scope remains the documented closed numeric-loop slice; no claim is made
  for tables, strings, upvalues, calls, allocations, branches, nested loops,
  `NOT`/boolean PHIs, multi-return inside traces, side exits/side traces,
  performance, zero warmup or zero bytecode.
- `LUAJIT_ENABLE_CHECKHOOK` builds were not tested (documented as not
  integrated in the builder).
- The implementation-owned `v3/docs/XI_SSA_M3.md` still cites the prior
  implementation diff harness count (1912) and prior candidate validation;
  the verifier replaced `test/v3/xi_ssa_m3_diff.lua` with the independent
  909-check harness. Implementation docs were not edited without lead
  approval. The integrated tree's code and behavior were verified at
  `a616018`; the original candidate `ea27d32` remains historically failed on
  the two independent probes above.
