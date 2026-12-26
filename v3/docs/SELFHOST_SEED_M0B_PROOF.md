# Selfhost Standalone Seed M0b — Independent Verification Plan and Proof (H-T1–H-T8)

**Status: PREPARED — NOT RUN (awaiting M0b implementation candidate).**
This document contains the independent verifier protocol, falsifiable
hypotheses H-T1–H-T8, independent guest/oracle/audit design, and the execution
record to be filled only after building and running a frozen candidate snapshot
in the allowed remote workspace. Proof results are never inferred from
implementation docs, implementation tests, or local builds.

Core essential claim under test (M0b, extends M0a): a **single generic
standalone engine** executes **deterministic serialized guest IR/bytecode data**
over **kernel-owned values/GC/roots**, supports **guest call frames, multiple
returns, recursion and tables/strings/PHIs**, with **no host LuaJIT runtime
linkage/dependency**, **semantics matching stock LuaJIT (`-joff`, also JIT
vector comparison)**, and **different guest programs run on the same generic
engine** (not per-guest generated CFG/C code or hardcoded outputs/lookup
tables).

## 0. Hard execution boundaries (verifier)

* **Remote build/test only**: all builds, audits and tests run inside the
  remote Docker builder container via
  `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py`.
  No local compilation or local execution of candidate binaries.
* **Only remote workspace `luajit3_verify_seed_m0b`** is used. Never touch any
  other remote workspace; no CNB; never print credentials.
* **Serialization**: every remote command is wrapped with
  `flock /workspace/luajit3/run.lock timeout N python3 .../owbuild.py ...`.
* **Candidate snapshot**: `git -C /workspace/luajit3/wt_seed_m0b archive HEAD`
  is extracted to `/tmp/seed_m0b_candidate`; verifier-owned files from
  `wt_seed_m0b_verify` (`v3/seed/verify_m0b/*`,
  `v3/docs/SELFHOST_SEED_M0B_PROOF.md`) are overlaid into that copy only.
  Numerical `.relver` is materialized inside the container from candidate
  committer epoch; the archive placeholder is untouched. Never write into
  `wt_seed_m0b` and never sync that worktree directly.
* **No trusting implementation checks**: `v3/seed/verify_m0b/*` and the
  independent differential oracle are verifier-owned. Implementation
  `seed_check.sh` / unit tests may be run only as extra evidence and are not
  acceptance oracles.
* **Oracle**: stock LuaJIT built from the same candidate snapshot (`src/luajit`,
  default and `-joff`) is the differential semantic oracle. Verifier guest
  programs and vectors include values/programs not present in implementation
  tests.
* **Verifier-owned files only**: `v3/seed/verify_m0b/*`,
  `v3/scripts/seed_verify_m0b.sh` (if added),
  `v3/docs/SELFHOST_SEED_M0B_PROOF.md`,
  `/workspace/luajit3/coord/seed_m0b_track.md`. Never edit implementation
  `v3/kernel/*`, `v3/seed/*` non-verify, implementation docs/scripts, or
  existing M0a verify files/impl docs.

## 1. Falsifiable hypotheses H-T1–H-T8

### H-T1 — Generic data-driven engine and genuine genericity (critical)
Hypothesis: The candidate builds one **generic guest VM engine** whose control
flow is a data-driven dispatch over a serialized guest program (opcodes/blocks/
constants/protos/call metadata) read from deterministic data. The documented
generator serializes compiled guest IR/bytecode; it does not emit per-guest C
functions/gotos, per-guest specialized engine code, wrappers around guest body,
or hardcoded outputs/lookup tables. The same unchanged engine implementation
executes independently authored verifier custom guests through the documented
generator/build path; changing guest source changes serialized data and runtime
behavior meaningfully (arithmetic/control/calls/recursion/tables/strings/PHIs/
multi-return). Generated data contains IR/bytecode (not per-guest function body
C), and distinct guests share the same generic engine code (engine source and
executable text/dispatch are not regenerated per guest).

Falsified by: per-guest generated CFG/function-body C (e.g. labels/gotos/
concrete kernel calls for guest code), engine source or dispatch specialized/
rewritten per guest, hardcoded expected outputs/result lookup, guest name/
hash dispatch, source-level or binary-level engine code differing across guest
inputs beyond guest data, generated data containing host/guest C body, custom
guest failing to compile/run on same engine, or guest change not changing
data/behavior. Audit: read generator/engine/build scripts/generated data;
independently create new custom guests; compile/run them on the same engine;
compare engine code sections/hashes across guests; inspect data vs C/opcodes.

### H-T2 — Standalone ELF with no host LuaJIT runtime linkage/dependency
Hypothesis: The engine artifact executing guest data is a real ELF PIE
executable (not script/wrapper). `file` identifies ELF PIE; `ldd` shows only
minimal C runtime (libc; optionally ld-linux/vdso/libm/libgcc_s; no libluajit,
liblua, libdl); `readelf -d` NEEDED contains no LuaJIT/Lua library and no
RPATH/RUNPATH; `readelf -Ws`, `nm -D`, `nm` contain no host LuaJIT runtime
symbols (`lua_*`, `luaL_*`, `luaJIT_*`, `lj_vm_*`, `lj_parse_*`,
`lj_dispatch_*`, host `lj_*` libs, `libluajit`) and no undefined imports of
`dlopen/dlsym/system/popen/exec*/fork/vfork/posix_spawn`; embedded strings show
no libluajit/liblua/luajit/repo path runtime dependency. Copied alone to an
empty `/tmp` dir, it runs successfully under `env -i PATH=/nonexistent` with
no `LUA_PATH`/`LUA_INIT`/`LD_LIBRARY_PATH`/repo. `strace -f` shows no child/
interpreter exec, no network connect, no repo/LuaJIT file opens.

Falsified by: NEEDED/imports include host LuaJIT/Lua/dl, any forbidden runtime
symbol/string, dyn-load/spawn of host VM, embedded interpreter, runtime
failure isolated from repository/LuaJIT executable, or strace child/repo/open.

### H-T3 — Reproducible build, generator provenance, C-only and failure hygiene
Hypothesis: From a clean candidate snapshot following documented build
procedure:
1. Required host build-time generator prerequisite (host LuaJIT) is built from
   candidate source in a clean tree (not satisfied by stale external binary).
2. Generator produces deterministic serialized guest data (byte-identical
   across repeated runs, input/output paths, `SOURCE_DATE_EPOCH`/locale) and
   engine build produces reproducible ELF/data hashes across clean rebuilds/
   epochs/path copies (or documented differences localized).
3. C-only build mode (`SEED_REGEN=0` or documented equivalent) builds the
   standalone engine from existing generated data with no host LuaJIT
   available, yielding identical ELF; direct documented Makefile/script routes
   agree.
4. Changing/removing guest input or malformed input/generated data causes
   clean nonzero failure and removes stale outputs; rebuild refreshes engine/
   data; no prebuilt generated binary/data is relied upon.

Falsified by: build failure from clean snapshot, undeclared network/host
component, nondeterministic data/ELF, rebuild differs unexpectedly, generated
data unchanged across distinct guests, stale artifact retained after failure
or input change, host LuaJIT artifacts leaking into standalone link/runtime.

### H-T4 — Differential semantics vs stock LuaJIT (`-joff` and JIT vector check)
Hypothesis: For the documented M0b guest/IR subset and CLI contract, standalone
engine output/exit behavior matches stock `src/luajit -joff` run on the same
guest source/vectors. Coverage includes default guest and independently
authored custom guests exercising arithmetic (0, ±, fractional, large n,
negative modulo/division), comparisons/booleans/nil, strings/escapes/concat/
length/equality, tables (array/string/nested/missing/mutation/identity),
loops/PHIs/branches, calls/recursion, multiple returns (counts/nil where
supported), deep/large loop counts and unseen vectors. Stock JIT vs `-joff`
agreement is also checked for representative vectors. Documented unsupported
constructs/inputs are rejected cleanly (nonzero diagnostic), not silently
miscomputed. CLI invalid numbers/options etc. cleanly rejected per contract.

Falsified by: any stdout/exit mismatch vs stock oracle on claimed subset
operation/vector, wrong edge numeric/string/table/loop/call/multi-return result,
crash/UB, silent miscomputation of unsupported input, or invalid CLI accepting/
crashing.

### H-T5 — Guest call frames, multi-return, recursion and deep-recursion behavior
Hypothesis: The generic engine owns guest call frames (args/locals/temporaries/
results rooted across GC), supports nested calls, recursion and documented
multiple-return counts/values (including nil/missing/extra adjustment as
documented), preserves caller state/order across calls, and matches oracle on
custom call/recursion/multi-return guests. Recursion depth in normal/deep
ranges matches documented behavior; at/over the documented recursion/stack
limit the candidate either produces the documented exact error/fallback or
cleanly rejects like the documented contract (no silent wrong value, no host
stack blowup, no crash/UB). Calls/returns under stress preserve semantics and
leave zero live objects/bytes after top-level guest return.

Falsified by: wrong multi-return count/nil/expansion, call frame corruption/
argument aliasing/PHI clobber, recursion mismatch vs oracle, crash/assert/UB
at depth, silent truncation or wrong result, leak/dangling root across calls,
or undocumented behavior inconsistent with docs/stock.

### H-T6 — Kernel-owned values/GC/roots across frames and memory safety
Hypothesis: Source audit confirms the kernel owns values/objects/allocator/GC/
roots (no host LuaJIT GC/object APIs); guest frames/args/results/locals and
returned strings/tables are rooted across GC; GC collects at allocation
safepoints under stress; unreachable objects reclaim and live_objects/bytes
return to 0 after guest top-level return; stress/repeat modes preserve oracle
results. ASan+UBSan+LSan build of kernel+engine+data passes verifier stress and
custom call/table/recursion/multi-return guests with zero sanitizer/leak
diagnostics in candidate code.

Falsified by: host GC/object APIs in kernel/engine, unrooted returned string/
table corrupted/collected under forced GC stress, missing root scope across
frames/args/results/locals, wrong result/leak/nonzero live_objects/bytes in
stress, or ASan/UBSan/LSan finding in candidate code.

### H-T7 — Negative/integrity, malformed data/CLI and no external processes
Hypothesis: Malformed/invalid generator input (bad guest syntax/IR, unsupported
constructs, wrong arity/args, missing file, missing output dir) is rejected
cleanly (nonzero exit, non-empty diagnostic, no traceback/crash/assert, no
stale/tmp output). If the documented standalone engine accepts/validates
generated data or malformed data tests are applicable, it rejects malformed/
truncated data cleanly per documented contract (or docs state data is trusted
build-time input). Invalid CLI inputs are rejected cleanly; runtime does not
spawn external processes/dlopen/read repo files or network; source/symbol audit
confirms no system/popen/exec*/fork/dlopen, and strace confirms no child/
interpreter.

Falsified by: crash/assert/UB/silent success on malformed input, nondeterministic
generator, external process spawn/dlopen, hidden file/network dependency, stale
artifact on failed rebuild, invalid CLI accepting/crashing.

### H-T8 — Honest scope/docs/source audit and artifact hygiene/no regression
Hypothesis: Implementation documentation is honest about the generic engine vs
guest data boundary, serialized data format/contract, build-time host LuaJIT
generator prerequisite, supported IR/guest subset (including calls/multi-return/
recursion limits and what remains unsupported), kernel GC/roots, CLI and
explicit non-goals/gaps. It does not claim official LuaJIT bytecode VM,
bootstrap fixed point, dasc removal, production VM, full Lua semantics or JIT
that are not implemented. Observed behavior/audit matches claims. Candidate
snapshot contains no prebuilt generated data/binary relied on; clean build from
archive only works; changing guest forces regeneration/build; stock host build
(`make clean && make -j8`) and oracle unaffected. Sanitizer/C-only builds do
not pollute normal artifact hashes.

Falsified by: docs overclaim/contradict observed behavior/subset, hidden host
dependency/fake standalone, hardcoded outputs/kernel GC claim false/unaccounted,
prebuilt artifact relied on/stale binary after input change, stock build/oracle
regression, or build-device pollution.

---

## 2. Independent verifier artifacts and procedure

Verifier-owned harness under `v3/seed/verify_m0b/`:
* `audit_linkage_m0b.sh` — ELF PIE, `ldd`/`readelf -d` NEEDED/RPATH/RUNPATH,
  `readelf -Ws`/`nm -D`/`nm` runtime symbol/import audit, embedded strings,
  isolated `env -i PATH=/nonexistent` run from empty temp dir, optional strace
  child/open/network audit.
* `oracle_ref.lua` — independent stock-LuaJIT oracle; loads verifier guest and
  calls it with numeric input(s), printing deterministic result(s) without
  implementation expected constants.
* `guests/*.lua` — independently authored M0b custom guests not present in
  implementation tests, covering arith/control/PHIs, calls/recursion,
  multi-return/nil, strings/tables/GC, deep recursion and stress.
* `audit_genericity.sh` — genericity/source/data audit: checks engine dispatch
  is generic over serialized data, generator emits data not per-guest C body,
  no hardcoded outputs/lookup tables/guest-name dispatch, same engine code run
  across custom guest data, distinct data/behavior; checks docs boundary.
* `verify_m0b.sh` — master remote runner (clean host build, direct generator
  determinism/custom generation, documented engine build, repro/C-only/failure
  hygiene, linkage audit/isolated/strace, differential vectors default+custom
  vs stock `-joff` and JIT check, call/multi-return/recursion/deep-limit tests,
  GC stress/repeat/live-zero/ASan+UBSan+LSan, negative CLI/generator, source/
  scope audit), preserving logs.

Execution protocol (remote, serialized):
```sh
OW=/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py
# Freeze candidate snapshot read-only:
rm -rf /tmp/seed_m0b_candidate && mkdir -p /tmp/seed_m0b_candidate
git -C /workspace/luajit3/wt_seed_m0b archive HEAD | tar -x -C /tmp/seed_m0b_candidate
# Overlay only verifier-owned files:
cp -a /workspace/luajit3/wt_seed_m0b_verify/v3/seed/verify_m0b/. \
      /tmp/seed_m0b_candidate/v3/seed/verify_m0b/
cp /workspace/luajit3/wt_seed_m0b_verify/v3/docs/SELFHOST_SEED_M0B_PROOF.md \
   /tmp/seed_m0b_candidate/v3/docs/
# Sync only allowed remote workspace:
flock /workspace/luajit3/run.lock timeout 180 "$OW" sync /tmp/seed_m0b_candidate \
  --name luajit3_verify_seed_m0b --clean --exclude .git --exclude '*.o' \
  --exclude src/luajit --exclude '*.a' --exclude seed_m0b_logs
# One serialized remote run materializes .relver from candidate epoch, builds
# host prerequisite, runs verifier, preserves logs; additional focused remote
# probes as needed.
```

Measured evidence recorded in final execution section:
* candidate/verifier commit hashes, candidate epoch/.relver, build commands/rc/
  warnings, generated data and ELF SHA-256/size, repro diffs;
* linkage audit file/ldd/readelf/nm/strings/isolated/strace;
* genericity audit observations (engine source/data format/dispatch, engine
  code comparison across custom guests, generated data inspection);
* independent vector tables vs stock `-joff` (default+custom, unseen/0/±/
  fractional/large n) and JIT comparison;
* call/multi-return/recursion/deep-limit results, GC stress/live stats, ASan/
  UBSan/LSan findings;
* negative CLI/generator results, source/docs scope audit notes;
* per-hypothesis H-T1–H-T8 PASS/FAIL verdicts, exact defects/reproducers, gaps/
  remaining risks.

## 3. Acceptance and non-readiness fallback

M0b verification passes only if H-T1–H-T8 hold on one recorded candidate
commit + verifier overlay with logs preserved, without modifying implementation
files. Any defect gets exact minimal reproducer and is reported in
`/workspace/luajit3/coord/seed_m0b_track.md`. If implementation commits do not
appear/finalize within reasonable polling, prepared protocol/proof/verifier
are committed and status reported PREPARED / NOT RUN for main to resume.

---

## 4. Execution record (to be appended after candidate run)

_Not yet run. Status: PREPARED / NOT RUN._
