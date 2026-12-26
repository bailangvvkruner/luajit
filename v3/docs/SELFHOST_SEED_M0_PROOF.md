# Selfhost Standalone Seed M0a — Independent Verification Plan and Proof (H-S1–H-S8)

**Status: VERIFIED — PASS (H-S1–H-S8 all pass) on implementation candidate
`143c940ef56b80b09ef351c28982cdb7720e86a9`.** Independent remote build,
linkage/standalone audit, generator/reproducibility checks, differential
semantics on unseen/default/custom guests, GC stress, ASan/UBSan, negative
CLI/generator checks and source/scope audit all completed in workspace
`luajit3_verify_seed` with zero verifier failures. The pre-run protocol and
hypotheses H-S1–H-S8 are preserved below; measured evidence, verdicts and
remaining documented gaps are in the final execution section appended at the
end. Proof results are never inferred from implementation docs/tests alone.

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

## 4. Execution record — candidate `143c940` (independent remote run 2026-12-26 19:57 UTC)

### 4.1 Provenance, remote command and build

| Item | Value |
| --- | --- |
| Implementation worktree / branch | `/workspace/luajit3/wt_seed` / `v3/core-seed-m0`, clean at snapshot |
| Candidate HEAD | `143c940ef56b80b09ef351c28982cdb7720e86a9` |
| Candidate commits | `1d3434c` kernel ABI/heap/GC/strings/tables/ops; `eedda47` generator/CLI/build/check; `48efcc6` header/typedef/slot-bounds fix; `1dd9ee0` modulo init; `588c5ba` `SEED_REGEN=0` C-only fix; `7af3b3b` stale-binary cleanup; `318f27a` Makefile default goal; `143c940` docs |
| Candidate epoch / `.relver` | `1798314935` (from HEAD committer time; materialized numerically inside container) |
| Verifier worktree / branch | `/workspace/luajit3/wt_seed_verify` / `v3/core-seed-m0-verify` |
| Verifier commits | `91296fa` hypotheses + linkage audit; `dc3223e` verifier oracle/custom guests/full verifier; final proof/track commit after run |
| Candidate snapshot | `git -C wt_seed archive HEAD` → `/tmp/seed_candidate`; overlaid `v3/seed/verify/*` and `v3/docs/SELFHOST_SEED_M0_PROOF.md` |
| Sync | `flock /workspace/luajit3/run.lock timeout 180 python3 .../owbuild.py sync /tmp/seed_candidate --name luajit3_verify_seed --clean --exclude .git --exclude '*.o' --exclude src/luajit --exclude '*.a' --exclude seed_verify_logs` |
| Remote workspace | `luajit3_verify_seed` only; all commands serialized under `flock /workspace/luajit3/run.lock` |
| Host prerequisite build | `make clean && make -j8` inside container; rc=0, 0 warning/error lines; `LuaJIT 2.1.1798314935 -- Copyright (C) 2005-2026 Mike Pall.`; host binary SHA-256 `2108d65f8066b3d350bdea09c5b0bd8814339fb17069c1bd99b1e296c4e58a6e` |
| Remote verifier command | `flock ... timeout 600 python3 .../owbuild.py run --name luajit3_verify_seed -- bash -lc 'cd /workspace; printf "1798314935\n" > .relver; bash v3/seed/verify/verify_seed.sh > seed_verify_run.log 2>&1; rc=$?; cat seed_verify_run.log; exit $rc'` → `REMOTE_VERIFY_RC=0` |
| Verifier result | `checks=144 failures=0`; `SEED M0a INDEPENDENT VERIFICATION PASSED` |
| Remote logs retained | `luajit3_verify_seed:/workspace/seed_verify_run.log` and `/workspace/seed_verify_logs/` (`host_build.log`, `audit_main.log`, `seed_build_{1,2,...}.log`, `gen_*`, `vec_*`, `stress_*`, `asan/`, `custom/`, `strace.log`, etc.) |
| Extra remote checks | `flock ... timeout 180 ... run` for n=10000/100000, custom arith n=100000, Makefile route in temp copy → all pass (see 4.4/4.8) |

Generated C / ELF hashes (normal seed): generated_seed.c SHA-256
`2b818fd2102a7ef8c36c423dd6054688c7685b31bf562ef9d375d982f24e9161` (4465
bytes, 16 CFG blocks / 45 values / 12 constants / max_phi 2); standalone ELF
SHA-256 `e91c4b2d7117dc21c1052dcdef02d651e40c830c90a1c360672e5b4dbcdc64a7`,
size `31264` bytes. Build logs have no compiler warnings/errors; no prebuilt
generated C/ELF/ASan binary in candidate snapshot.

Reproducibility: direct generator runs twice and from a copied guest path are
byte-identical (`2b818f...`); documented `v3/scripts/seed_build.sh` generated C
matches direct generator output. Two clean script rebuilds with
`SOURCE_DATE_EPOCH=0` and `1700000000` produce identical C and ELF hashes. A
clean temp-path copy build produces the identical ELF; a C-only
(`SEED_REGEN=0`) build with `LUAJIT=/nonexistent/luajit` succeeds and produces
the identical ELF; the direct `make -C v3/seed clean && make -C v3/seed
LUAJIT=/workspace/src/luajit` route produces the identical ELF hash. Failed
builds (missing host, missing generated C, malformed guest) return nonzero and
remove stale target/generated artifacts.

### 4.2 Standalone / linkage audit (H-S2)

* `file`: `ELF 64-bit LSB pie executable, x86-64, dynamically linked, ...`
  (not a script; BuildID present, not stripped).
* `ldd`: only `linux-vdso.so.1`, `libc.so.6`, `/lib64/ld-linux-x86-64.so.2`;
  `readelf -d` single `NEEDED [libc.so.6]`, no RPATH/RUNPATH; no
  libluajit/liblua/libdl. (Verifier audit emitted a cosmetic NOTE naming the
  loader path under its minimal-dependency name check; resolver output confirms
  libc-only runtime.)
* `readelf -Ws`, `nm -D`, `nm`: no host LuaJIT runtime symbols
  (`lua_*`, `luaL_*`, `luaJIT_*`, `lj_vm_*`, `lj_parse_*`, `lj_dispatch_*`,
  host `lj_*` libs, `libluajit`); no dynamic imports of
  `dlopen/dlsym/system/popen/exec*/fork/vfork/posix_spawn`.
* `strings`: no `libluajit`/`liblua`/`/workspace`/`luajit` strings.
* Isolated run: copied alone to `/tmp/seed_iso.*`, `env -i PATH=/nonexistent
  HOME=... TMPDIR=... ./seed 17` → rc=0, stdout `429`, stderr empty.
* `strace -f -e trace=execve,execveat,openat,connect`: 2 execve lines
  (`env` + `./seed`), no interpreter/child exec, no network connect, no
  repo/LuaJIT file opens (32 openat library/runtime lines).

### 4.3 Generator provenance and negative inputs (H-S1/H-S3/H-S6)

* Default generated C has CFG labels/gotos and concrete guest kernel calls
  (35 kernel-op lines incl. `k_table_set/get`, `k_concat`, arithmetic, frame
  entry), no `printf`/output calls, only `#include "kabi.h"`, no host headers
  or host/spawn/dlopen APIs.
* Independent custom guests generated distinct deterministic C:
  `arith` `a3a35c2d...` 3757 B (negative modulo, division, comparisons,
  unary/not/nil); `control` `5955cc30...` 3337 B (loop PHI swap, booleans,
  string length, branches); `tables` `c613aef9...` 5562 B (nested tables,
  hash string keys, rehash/growth, concat/len/eq, missing-key nil, identity).
  Each built standalone via the documented script in a temp candidate copy and
  its generated C matched direct generator output.
* Generator negative corpus: bad syntax, unsupported numeric `for`, call/global,
  wrong arity, vararg, nested function, multi-return, empty source,
  non-function chunk, missing source, zero args, extra args, missing output
  directory — all rejected nonzero with `ssa2c:` diagnostic, no Lua traceback,
  stale output removed, no `.tmp` leftovers; `--help` prints usage rc=0.

### 4.4 Differential semantics (H-S4)

Independent verifier oracle `v3/seed/verify/oracle_ref.lua` executed with stock
`./src/luajit -joff` (never implementation expected constants) vs standalone
seed;
33 default-guest vectors **all matched** exact stdout/rc (stock JIT also
matched `-joff` for n=17,123):

```
-100 -7 -1 0 0.125 0.5 1 1.5 2 2.5 3 4 5 6 7 8 10 17 23 31 42 50 64 77 99
100 123 200 257 333 511 999 1000
```

Extra independent large probes: n=10000 → `66801668`, n=100000 →
`6668016668` both matched stock; custom `arith` n=100000 matched stock
(`7499725026.5`). Repeat runs n=2,17,123,999 deterministic and match stock.
Each of the 3 custom guests was built standalone and run from an empty temp
dir under `env -i PATH=/nonexistent` for vectors
`-3 0 0.5 1 2 3 5 7 10 17 23 50 100 7.25` (42 comparisons), all matched stock
oracle. Invalid/unsupported inputs were rejected cleanly as documented.

### 4.5 Kernel GC/rooting and sanitizer stress (H-S5)

* Default guest `--stress --gc-stats` n=0,1,2,17,50,100 matched stock; every
  run reported `live_objects=0 live_bytes=0 gc_stress=1` with forced
  collections (`gc_collections` 144/176/208/768/2000/3872, `free_objects ==
  alloc_objects`, `gc_freed_objects == alloc_objects`). Samples:
  * n=17: `alloc_objects=752 free_objects=752 live_objects=0 live_bytes=0 peak_live_bytes=2202 gc_collections=768 gc_freed_objects=752 gc_stress=1`
  * n=100: `alloc_objects=3856 free_objects=3856 live_objects=0 live_bytes=0 peak_live_bytes=8047 gc_collections=3872`
* `--repeat 4 --gc-stats 33` and large `--repeat 2 --gc-stats 1000` matched
  stock and left live_objects/bytes 0 (n=1000 stats `alloc_objects=4682
  free_objects=4682 gc_collections=40 peak_live_bytes=97201`).
* Custom `control` and `tables` guests under `--stress --gc-stats` n=17,50
  matched stock oracle and left 0 live objects/bytes (nested tables, string
  hash rehash, concat allocations).
* ASan+UBSan build via documented `SEED_ASAN=1 SEED_REGEN=1` succeeded, ldd has
  no libluajit/liblua; vectors n=0,1,17,50,100, stress n=17,50, repeat n=33
  and custom tables stress n=17 all matched stock and produced **zero** ASan /
  LeakSanitizer / UBSan diagnostics with `detect_leaks=1, abort_on_error=1` and
  `halt_on_error=1`.
* Source audit confirms owned mark-sweep heap (`KState.objects`, accounting,
  gray worklist, sweep/teardown), root frames (`k_frame_enter` scans all SSA
  slots) and temp root scopes (`k_roots_mark/push/set/pop` around concat), GC
  safepoints at object allocation, and no host LuaJIT GC/object APIs.

### 4.6 Negative CLI / integrity (H-S6)

* 16 invalid CLI cases (no args, non-numeric, nan/inf/-inf, overflow hex,
  extra arg, unknown option, missing/zero/negative/alpha/too-large repeat,
  --stress/--gc-stats without n) all exit 2 with stderr diagnostic and empty
  stdout, no crash/assert. `--help`/`-h` print usage rc=0. Valid decimal forms
  `+5 .5 1e2 -0 2.` and option ordering/repeat forms match stock oracle.
* Runtime source audit finds no spawn/dlopen calls and no file-read dependency;
  strace confirms no external process spawn.

### 4.7 Source/scope audit (H-S7) and hygiene (H-S8)

* Diff vs base `52272a4`: 14 new files / 2525 lines under `v3/kernel/`,
  `v3/seed/`, `v3/scripts/seed_build.sh`, `v3/scripts/seed_check.sh`,
  `v3/docs/SELFHOST_SEED_M0.md`; no existing `src/` changes, no committed
  generated C/binary. Stock host `make clean && make -j8` still succeeds
  warning-free and supplies the oracle.
* Runtime kernel/generated/seed_main sources include no host LuaJIT headers,
  reference no host LuaJIT symbols, and call no spawn/dlopen APIs; generated
  guest C contains concrete ops/CFG and no output calls. Docs accurately state
  the build-time-only host LuaJIT generator boundary, owned kernel GC/roots,
  narrow guest/value subset, CLI, and explicit non-goals/gaps; observed
  behavior matches the documented subset. No hidden host linkage, precomputed
  answer table, or fake wrapper found.

### 4.8 Hypothesis verdicts

| Hypothesis | Verdict | Key evidence |
| --- | --- | --- |
| H-S1 build reproducibility / generator provenance | **PASS** | Clean host + seed builds rc=0/0 warnings; generated C reproducible directly/script/temp-path; two clean rebuilds with different `SOURCE_DATE_EPOCH` byte-identical C+ELF; custom inputs change generated C/behavior; temp-path and C-only builds identical ELF; stale outputs removed on failure. |
| H-S2 standalone ELF / no host linkage | **PASS** | ELF PIE; `ldd` only vdso/libc/ld-linux; NEEDED libc only; no forbidden symbols/imports/strings; isolated `env -i PATH=/nonexistent` run matches stock; strace no interpreter/child/network/repo opens. |
| H-S3 generated guest code actually executes | **PASS** | Generated C has CFG labels/gotos + 35 kernel-op lines, no printf; 3 distinct custom guests generate distinct C, build standalone and match stock for unseen vectors; default unseen n=10000/100000 and custom n=100000 match stock; no host runtime invocation. |
| H-S4 differential semantics vs stock `-joff` | **PASS** | 33 default vectors (negative/fractional/unseen incl 999) all exact match; 42 custom-guest vector comparisons all match; repeats deterministic; invalid inputs cleanly rejected per documented contract. |
| H-S5 kernel-owned GC/roots + memory safety | **PASS** | Source audit root frames/temp roots/mark-sweep/accounting; stress n=0..100, repeat n=33/1000, custom control/tables stress match stock with live_objects=0/live_bytes=0 and forced collections; ASan/UBSan/LSan clean incl stress/repeat/custom tables; no host GC APIs. |
| H-S6 negative/integrity/CLI/no external process | **PASS** | 16 invalid CLI cases clean rc=2; generator 14 negative cases + CLI/help/output-dir rejects clean without traceback/stale output; deterministic generator; strace no spawn; no dlopen/file/network deps. |
| H-S7 honest scope/source audit | **PASS** | No host headers/symbols/calls in runtime or generated C; kernel GC/roots real and accounted; generated C from source/IR with concrete ops, no hardcoded output lookup/printf; docs state exact subset, build/runtime boundary, GC limits and non-goals matching observed behavior. |
| H-S8 build/artifact hygiene + no regression | **PASS** | No prebuilt artifacts in snapshot; failed builds remove stale BIN/C; custom guest/rebuild changes C+ELF; `SEED_REGEN=0` without host produces identical ELF; direct Makefile route produces identical ELF; stock host build/version/oracle unaffected. |

**Defects found:** none in candidate `143c940` under the documented M0a contract.

### 4.9 Remaining risks / documented gaps (not H-S failures)

* M0a is a vertical-slice demonstration, not a full selfhost VM/bytecode
  interpreter/bootstrap fixed point or dasc replacement; build-time host LuaJIT
  is still required to run `ssa2c.lua` (documented build-time prerequisite).
* Narrow guest/value semantics (one function/one param/one return, no calls/
  closures/varargs/for/multi-return, double-only arithmetic, integer-limited
  modulo, string/positive-integer table keys, raw tables only, process-fatal
  runtime panics, no pcall/error fidelity, stop-the-world GC without barriers/
  weak/finalizers, 256 temp-root slots). These are explicitly documented in
  `v3/docs/SELFHOST_SEED_M0.md` and observed behavior agrees.
* `%.14g` formatting equality is verified on tested finite vectors including
  large integer probes; extreme exponent/rounding edge cases are not claimed
  bit-for-bit by the implementation docs. Platform validated x86-64 Linux only.
* Verifier audit cosmetic note about `/lib64/ld-linux` is a regex labeling
  artifact, not a dependency issue (`readelf -d` NEEDED is libc only).
