# Selfhost Standalone Seed M0a — Independent Verification Plan and Proof (H-S1–H-S8)

**Status: PREPARED — awaiting implementation commits in `/workspace/luajit3/wt_seed`.**
This document defines the independent falsifiable verification hypotheses and
the execution protocol for LuaJIT v3 / #1092 **selfhost standalone seed M0a**.
The execution record with measured candidate commit, build/audit/test/stress
results, verdicts, defects and gaps will be appended after the implementation
candidate is available and verified remotely. Proof results are never inferred
from implementation docs/tests alone.

Core essential claim under test: the candidate produces a **standalone ELF**
without host LuaJIT runtime linkage that **executes a guest program generated
from source/IR by a build-time generator**, with **kernel-owned GC/roots** and
**semantics matching stock LuaJIT (`src/luajit -joff`)**, without hidden host
runtime calls, hardcoded outputs, or fake standalone wrappers.

Independent verifier worktree: `/workspace/luajit3/wt_seed_verify`, branch
`v3/core-seed-m0-verify`, base `52272a4`.
Implementation worktree (read-only for verifier): `/workspace/luajit3/wt_seed`,
branch `v3/core-seed-m0`.
Verifier-owned files only: `v3/seed/verify/*`, `v3/scripts/seed_verify.sh` (if
added), `v3/docs/SELFHOST_SEED_M0_PROOF.md`,
`/workspace/luajit3/coord/seed_m0_track.md`. Implementation files
(`v3/seed/` non-verify, `v3/kernel/`, `v3/scripts/seed_build.sh`,
`v3/docs/SELFHOST_SEED_M0.md`) are never modified by the verifier.

---

## 0. Hard execution boundaries

* **Remote build/test only**: all builds, audits and tests run inside the
  remote Docker builder container via
  `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py`.
  No local compilation or local test execution of candidate binaries.
* **Only remote workspace `luajit3_verify_seed`** is used. Never touch any
  other remote workspace, never CNB/trigger CI, never print credentials.
* **Serialization**: every remote command is wrapped with
  `flock /workspace/luajit3/run.lock timeout N ...`.
* **Candidate snapshot**: `git -C /workspace/luajit3/wt_seed archive HEAD` is
  extracted to `/tmp/seed_candidate`; verifier-owned files from
  `wt_seed_verify` are overlaid into that copy only. No modification to
  `wt_seed` and no direct worktree sync.
* **No trusting implementation checks**: `v3/seed/verify/*` and the independent
  differential oracle are verifier-owned. Implementation `seed_check.sh` /
  unit tests may be run as extra evidence but are not acceptance oracles.
* **Oracle**: stock LuaJIT built from the same candidate snapshot
  (`src/luajit`, default and `-joff`) is the differential semantic oracle;
  verifier vectors include values/programs not present in implementation
  tests.

## 1. Falsifiable hypotheses H-S1–H-S8

### H-S1 — Clean reproducible build and generator provenance
Hypothesis: From a clean candidate snapshot, following only the documented
build procedure (`v3/scripts/seed_build.sh` + `v3/docs/SELFHOST_SEED_M0.md`):
1. Any required host build-time generator prerequisite is built from candidate
   source in a clean tree (not satisfied by a stale/prebuilt external binary
   unless the docs explicitly define a supported prerequisite and the verifier
   rebuilds it from source).
2. The standalone seed ELF and provided generated C source are produced from
   candidate guest source/IR; generated C SHA-256 is captured.
3. Rebuilding twice from clean state (separate clean copies/output dirs, with
   `SOURCE_DATE_EPOCH`/documented determinism setting if required) yields
   identical generated C bytes and identical seed binary SHA-256 (or, if the
   toolchain embeds non-deterministic paths/timestamps, the documented
   reproducibility contract is checked and any difference localized/documented).
4. Changing the guest source/IR input (verifier overlay of an independent
   guest program) changes the generated C and seed behavior accordingly, and
   regenerated output is not stale prebuilt output.

Falsified by: build failure from clean snapshot, build requires undeclared
network/host components, generator output nondeterministic, rebuild differs
unexpectedly, generated C unchanged across distinct guest inputs, seed binary
not refreshed after input change, or build-time LuaJIT objects/libs leak into
the standalone link/runtime artifact.

### H-S2 — Standalone ELF with no host LuaJIT runtime linkage
Hypothesis: The seed artifact is a real ELF executable (not a script/wrapper).
`file` identifies ELF; `ldd` shows only minimal C runtime (`libc`, `libm`, and
optionally `libgcc_s`/loader/vdso; no `libluajit`, no `liblua`, no `libdl`);
`readelf -d` NEEDED contains no LuaJIT/Lua library; `readelf -Ws`, `nm -D` and
`nm` contain no host LuaJIT runtime symbols (`lua_*`, `luaL_*`, `luaJIT_*`,
`lj_vm_*`, `lj_parse_*`, `lj_dispatch_*`, host library symbols); embedded
strings show no `libluajit`/host runtime reference; no `dlopen` of LuaJIT; no
runtime dependency on repo files or `src/luajit`. Copied alone to a clean
`/tmp` directory, it runs successfully under `env -i PATH=/nonexistent` with
no `LUA_PATH`, `LUA_INIT`, `LD_LIBRARY_PATH`, or repo in environment/cwd.

Falsified by: NEEDED/imports include host LuaJIT/Lua, any forbidden runtime
symbol, dynamic loading of host VM, embedded host runtime, or runtime failure
when isolated from the repository and LuaJIT executable/environment.

### H-S3 — Build-time generated guest code actually executes (not hardcoded)
Hypothesis: The seed runs guest logic produced by the documented build-time
generator from source/IR: generated C contains executable guest operations /
loop or dispatch over the compiled guest program (verified by source audit and
generated file inspection), and distinct guest inputs (including verifier's
unseen program/vectors and multiple dynamic `n`) compile to distinct generated
C/binary behavior and match the oracle. The seed does not merely print
precomputed answers, nor invoke a LuaJIT/interpreter subprocess at runtime.
The runtime binary contains kernel + generated guest artifact only, not the
host parser/compiler/libraries.

Falsified by: generated C for different inputs has identical guest code,
output is looked up from a fixed table or only matches implementation's
published test values, seed spawns/execs a host interpreter, or generated
guest operations are dead/not reached at runtime.

### H-S4 — Differential semantics vs stock `src/luajit -joff`
Hypothesis: For the documented M0a guest subset, independent verifier vectors
run through the standalone seed produce stdout/exit behavior matching stock
LuaJIT (`src/luajit -joff`) on the same candidate snapshot. Coverage includes:
arithmetic (integer/float, negative, zero, large values, NaN/Inf where
accepted), comparisons/booleans, strings/escapes/concatenation/length,
tables (array/hash/nested/missing keys/mutation), loops/PHI/branches/functions/
calls and multiple return values as documented, plus numeric formatting and
boundary values; multiple `n`/loop counts and unseen vectors; invalid guest
input behavior is documented and checked against the stated contract (rejected
cleanly with nonzero status/diagnostic rather than silent wrong value/crash).
Any intentionally unsupported operation is documented as a gap and rejected
cleanly, not silently miscomputed.

Falsified by: any stdout/exit mismatch vs `-joff` oracle on a claimed subset
operation, hardcoded-only output, wrong edge numeric/string/table/loop result,
crash/UB, or silent miscomputation of unsupported input.

### H-S5 — Kernel-owned GC/roots and memory safety
Hypothesis: Guest allocation/tables/strings/errors and GC/rooting are owned by
the candidate kernel (source audit: no host LuaJIT GC/object APIs; kernel
allocator/GC tracks allocations and uses explicit root scopes), and runtime
behavior under stress preserves semantics:
* verifier stress runs many allocations/collections/low thresholds/forced GC
  cycles, large strings/tables, loops allocating objects and returning values;
  outputs match stock oracle and never crash/corrupt/use-after-free;
* roots keep live guest values (locals, temporaries, table elements, return
  values) across collections; unreferenced objects are reclaimable and memory
  does not grow unboundedly per stress iteration (leak check where ASan/LSan
  available; intentional static allocations documented and measured);
* ASan/UBSan build of kernel+generated seed passes verifier stress with no
  ASan/UBSan findings in candidate code (pre-existing third-party/toolchain
  caveats named explicitly, not silently tolerated in candidate files).

Falsified by: host GC/object APIs in kernel, live value corrupted/collected
across GC stress, crash/ASan/UBSan/leak in candidate kernel/GC/guest code,
missing root scope for a minted value, or GC accounting absent/not exercised.

### H-S6 — Negative/integrity/CLI/error handling and no external processes
Hypothesis: Malformed/invalid generator input (bad guest syntax/IR, unknown
opcode/field, missing/extra args, nonexistent input file) is rejected cleanly
with nonzero exit and non-empty diagnostic, without assertion/crash/UB.
Generator output is deterministic and changes with input. The standalone seed
has clean documented CLI behavior; runtime does not spawn external processes
(`strace -f` shows no `execve` after initial process start; source/symbol audit
confirms no `system`/`popen`/`exec*` use), does not read repo/LuaJIT files, and
does not perform dlopen. Build script fails cleanly on malformed input rather
than using stale output.

Falsified by: crash/assert/silent success on malformed input, nondeterministic
generator, external process spawn/dlopen of LuaJIT, hidden file/network
dependency, or stale artifact on failed rebuild.

### H-S7 — Honest scope/source audit (no fake standalone or hidden host dependence)
Hypothesis: Implementation documentation (`v3/docs/SELFHOST_SEED_M0.md`) states
the exact achieved subset, CLI/build interface, kernel GC/root design and
explicit gaps/non-goals, without overclaiming. Independent source audit finds:
* no `#include "lua.h"`, `lauxlib.h`, `lj_obj.h` or other host LuaJIT headers in
  standalone kernel/generated C (or any host LuaJIT header use explained as
  build-time generator only, never compiled into seed);
* no host LuaJIT function calls/objects/GC/parser/VM in seed runtime;
* generated C genuinely derived from source/IR by the generator, with guest
  operations/loop; no precomputed result lookup for vectors;
* kernel owns allocation/GC/roots with accounting/barriers/root scopes, not a
  stub returning constants or delegating to host;
* gaps (unsupported Lua features, no full bytecode VM/JIT/etc.) documented
  honestly and match observed behavior.

Falsified by: hidden host dependency/call/link, docs contradicting observed
behavior/subset, hardcoded outputs, kernel GC/root claim false or unaccounted,
or gaps hidden/overclaimed.

### H-S8 — Build/artifact hygiene, rebuild sensitivity and no regression
Hypothesis: Candidate snapshot contains no prebuilt seed binary/generated
runtime artifacts relied upon by the build; clean build from archive only works.
Touching/changing guest source forces regeneration and rebuild; removing build
outputs and rebuilding succeeds. The standalone seed build is isolated from
stock LuaJIT build (does not silently reuse `/workspace/.../src/luajit` or
objects from a prior stock build) and does not break the existing stock build
(`make clean && make -j8` still builds and `src/luajit -joff` oracle works for
differential checks). Sanitizer build uses an independent output tree and
leaves no candidate-tree artifacts that affect the normal seed hash.

Falsified by: committed/prebuilt seed or generated C relied on as source of
truth, stale binary after input removal/change, build silently uses host
prebuilt artifacts, stock build/oracle regression, or build-device pollution
changes seed artifact unexpectedly.

---

## 2. Independent verifier artifacts and procedure

Verifier-owned harness (under `v3/seed/verify/`):

* `audit_linkage.sh` — ELF/file, `ldd`, `readelf -d/-Ws`, `nm -D`, `nm`,
  embedded-representation checks, isolated `env -i PATH=/nonexistent` run.
* `verify_semantics.sh` / differential guest programs and vectors (added once
  the candidate's documented CLI/generator interface is visible; independent
  oracle = stock `src/luajit -joff`).
* `verify_gc_stress.sh` / sanitizer driver and negative-input probes.
* Master runner `v3/seed/verify/verify_seed.sh` invoked remotely in
  `luajit3_verify_seed`, preserving logs.

Execution protocol (remote, serialized):

```sh
OW=/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py
# Once implementation commits exist:
rm -rf /tmp/seed_candidate && mkdir -p /tmp/seed_candidate
git -C /workspace/luajit3/wt_seed archive HEAD | tar -x -C /tmp/seed_candidate
# Overlay verifier-owned files from wt_seed_verify (v3/seed/verify/*, proof).
cp -a /workspace/luajit3/wt_seed_verify/v3/seed/verify/. /tmp/seed_candidate/v3/seed/verify/
cp /workspace/luajit3/wt_seed_verify/v3/docs/SELFHOST_SEED_M0_PROOF.md /tmp/seed_candidate/v3/docs/
# Sync only allowed workspace:
flock /workspace/luajit3/run.lock timeout 180 \
  "$OW" sync /tmp/seed_candidate --name luajit3_verify_seed --clean \
  --exclude .git --exclude '*.o' --exclude 'src/luajit' --exclude '*.a'
# Then inside container (single serialized remote run): clean build generator
# prerequisite + standalone seed twice/SOURCE_DATE_EPOCH, hash generated C and
# binary, linkage audit, isolated run, stock oracle build if needed, semantic
# vectors, GC stress, negative checks, ASan/UBSan build/run, source audit.
```

Measured evidence to record in the execution section:
* candidate commit hash(es), verifier commit, generated C and binary SHA-256/
  size, build commands and exit statuses, warnings, reproducibility diffs;
* linkage audit outputs (file/ldd/readelf/nm/strings/isolated run);
* independent vector table vs stock `-joff` (stdout/exit, unseen values/n);
* GC stress iteration counts, thresholds, leak/ASan/UBSan results;
* negative input/CLI/no-spawn observations and source audit file/line notes;
* per-hypothesis PASS/FAIL verdicts, exact defects/reproducers, honest gaps.

## 3. Acceptance

M0a verification passes only if H-S1–H-S8 hold on one recorded candidate
commit + verifier overlay with logs preserved, without modifying implementation
files. Any defect gets an exact minimal reproducer and is reported in
`/workspace/luajit3/coord/seed_m0_track.md`; if implementation is not ready
after reasonable polling, this prepared proof/harness is committed and status
is reported as PREPARED / NOT RUN for main to resume.

---

## 4. Execution record

_(To be appended after remote verification: candidate provenance, build/
reproducibility, linkage audit, differential semantics, GC/sanitizer, negative/
integrity, source audit, verdicts, defects/gaps.)_
