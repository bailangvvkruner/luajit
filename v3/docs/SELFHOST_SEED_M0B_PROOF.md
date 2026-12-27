# Selfhost Standalone Seed M0b — Independent Verification Plan and Proof (H-T1–H-T8)

**Status: PASS — RUN ON FROZEN CANDIDATE `4da1ff7` (independent verification).**
This document contains the independent verifier protocol, falsifiable
hypotheses H-T1–H-T8, independent guest/oracle/audit design, and the execution
record filled only from building and running a frozen committed candidate
snapshot in the allowed remote workspace. Proof results are never inferred from
implementation docs, implementation tests, or local builds.

**Historical-snapshot scope note (post-M0c integration):** this proof and
`v3/seed/verify_m0b/verify_m0b.sh` verify the frozen M0b candidate snapshot
(binary `b45403e3…`).  The later opt-in M0c external loader links additional
loader code into the default `lj3_seed` binary (`b52745c0…`, generated C still
`6c301830…`); M0c is verified independently in
`SELFHOST_SEED_M0C_PROOF.md`.  Re-running the historical M0b harness on the
M0c tree is expected to fail its M0b binary-hash check and requires a clean
snapshot free of prior build artifacts; it is not a regression of M0b.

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
  calls it with numeric input(s), printing all results with stock `print`
  formatting (tabs between scalar results; zero-result empty line), without
  implementation expected constants.
* `guests/*.lua` — independently authored M0b custom guests not present in
  implementation tests, covering arith/control/PHIs, calls/argument counts/
  recursion, nested multi-return/zero-return, top-level 0/2/3/4 multi-return
  with nil/boolean/string/number, tables/strings/GC, frames/GC and deep
  recursion.
* `audit_linkage_m0b.sh` — per-binary standalone linkage/isolated/strace audit
  also run for every custom binary.
* `verify_m0b.sh` — master remote runner including genericity/source/data
  audit (engine dispatch generic over serialized data, generator emits data not
  per-guest C body, no hardcoded outputs/lookup tables/guest-name dispatch,
  normalized same engine code across custom guest data, distinct data/behavior,
  docs boundary), clean host build, direct generator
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

## 4. Execution record (independent remote run on frozen candidate)

### 4.1 Frozen candidate and verifier overlay

- Implementation worktree `/workspace/luajit3/wt_seed_m0b`: frozen committed
  HEAD `4da1ff7fc6e98f6deb259d9ac93fd63b0f7e406a` (`v3/docs: document M0b generic
  seed VM architecture, subset and validation`; parent `2793a38`), commit epoch
  `1798317468`; tree clean at freeze time. Base `e6e9477`.
- Source code (`v3/kernel`, non-verify `v3/seed`, scripts) is identical to the
  implementation validation snapshot `2793a38`; `4da1ff7` adds only
  `v3/docs/SELFHOST_SEED_M0B.md`.
- Frozen snapshot created with
  `git -C /workspace/luajit3/wt_seed_m0b archive HEAD | tar -x -C /tmp/seed_m0b_candidate`
  (no writes to `wt_seed_m0b`). Verifier-owned files were overlaid from
  `wt_seed_m0b_verify` only. Inside the container numeric `.relver` was
  materialized as `1798317468` (verified `^[0-9]+$`); the exported archive
  placeholder was not used.
- Verifier branch `v3/core-seed-m0b-verify`; final verifier code commit
  `bbec7b9bd53a48dd55b09e279cf25a69bc8a4e88` (base `e6e9477`).
- All remote commands used `flock /workspace/luajit3/run.lock timeout N ...`
  with only workspace `luajit3_verify_seed_m0b`; no CNB, no credentials printed.

### 4.2 Remote build, provenance, reproducibility and hygiene (H-T3)

- Host prerequisite built from the frozen snapshot in the container with
  `make clean && make -j8`: rc=0, 0 warning/error lines; version
  `LuaJIT 2.1.1798317468`; binary SHA-256
  `2895f4bd607b2288f5f652b53c200ab3bbe42afd0ddcbc317011e0010678ff30`.
- Direct generator: deterministic repeated runs, deterministic `--meta`, path
  independent, no repo/input path embedded. Default data: 13046 bytes,
  SHA-256
  `6c301830daca998dfd68dda21c22548cf88a8b55a42ccdeec24de4c877aec2f5`;
  metadata counts
  `protos=6 blocks=29 instrs=85 phis=7 phiargs=15 terms=29 consts=21 params=9
  callargs=14 retvals=12 srcs=3 strdata=30 childids=5 max_phis=2` matched
  independent generator output and implementation doc. Built generated data
  is immutable `VmProgram`/`VmInstr`/opcode tables with no C functions, labels/
  gotos, printf/output, host headers or direct kernel calls.
- Documented `seed_build.sh` clean build rc=0, 0 warning/error lines; ELF
  SHA-256
  `b45403e345393c9b921d39c9908733af37058c0f43b5d73d320e167a6275182f`,
  65536 bytes; `.text` size `0x6f1f`, raw `.text` SHA-256
  `4edacc666ea9a3450fb4cecff31f0e3fe91e70991deddc4de4d5cdb50f856fb1`,
  normalized disassembly SHA-256
  `da2420927c40215f3a23acbfbe2aa3b7252df2455c84e7236f1df82db02dcc6d`.
- Clean rebuild with `SOURCE_DATE_EPOCH=1700000000`: byte-identical data and
  ELF. Temp-path copy build: byte-identical data and ELF. `SEED_REGEN=0`
  C-only build with `LUAJIT=/nonexistent/luajit`: rc=0, byte-identical ELF.
  Direct `v3/seed/Makefile` route: identical data/ELF. Failure hygiene passed
  (failed builds remove stale binary/data/meta).
- Generator negative corpus: 14 malformed/unsupported categories
  (`bad_syntax`, `unsupported_global`, `unsupported_for`, `unsupported_vararg`,
  `unsupported_tailcall`, `unsupported_pow`, `unsupported_idiv`,
  `unsupported_bitwise`, `unsupported_tablelist`, `top_side_effect`,
  `two_entry_protos`, `wrong_arity`, `nonfunction`, `empty`) plus missing
  source, zero/extra args and missing output dir: all rejected nonzero with
  `ssa2c:` diagnostics, no traceback, stale `.c`/meta removed, no `.tmp` left;
  `--help` works.

### 4.3 Standalone linkage/isolation (H-T2)

- `file`/`readelf`: ELF 64-bit LSB pie executable x86-64, ET_DYN, PT_INTERP
  `/lib64/ld-linux-x86-64.so.2`, BuildID
  `e33c2d91744f1c123bf8440ef86ec31ead8de3a9`.
- `ldd`: `linux-vdso.so.1`, `libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6`,
  `/lib64/ld-linux-x86-64.so.2`; `readelf -d` NEEDED only `libc.so.6`; no
  RPATH/RUNPATH. No `lua_*`/`luaL_*`/`luaJIT_*`/`lj_*`/libluajit symbols or
  strings; no `dlopen`/`dlsym`/`system`/`popen`/`exec*`/`fork`/`posix_spawn`
  dynamic imports; no embedded repo/build path strings.
- Isolated copy in empty `/tmp` under `env -i PATH=/nonexistent`: rc=0,
  stdout `3224\n` (5 bytes, SHA-256
  `09ebd0ce5dc2dfb2728e93d69ef19cacabfcc47c697ca5c9a15a6dcd882385f7`),
  stderr empty. `strace -f` (`execve,execveat,openat,connect`): 2 execve lines
  (`env` -> `./seed`) and 32 openat lines, no child/interpreter exec, no
  network connect, no repo/LuaJIT file opens. All 9 custom binaries passed the
  same linkage/isolated/strace audit.

### 4.4 Genericity and independent custom guests (H-T1)

Independently authored verifier guests (under `v3/seed/verify_m0b/guests/`,
not implementation tests) were compiled through `ssa2c.lua` + `seed_build.sh`
and audited. All 10 programs (default + 9 custom) produced distinct serialized
data; all 9 custom full binaries are distinct while all share the same
normalized engine+CLI disassembly SHA `da2420...` and `.text` size `0x6f1f`
(raw linked `.text` bytes shift only in RIP-relative displacement operands
because generated rodata sizes shift compiler-merged string-literal addresses;
normalizing RIP displacements and objdump comments gives identical code).
Generic engine/kernel source aggregate SHA before/after all custom builds:
`bce3f0ba16f5a9c6f6fae3bef43c53f2d762ea6ef3dbb9dc7aa3f2215dac92da`
(unchanged). Each custom generated `.c` was data-only with expected opcode
kinds; each built meta matched direct generator output. A literal mutation of
`calls_args.lua` (`acc = acc + 2` -> `acc = acc + 4`) changed generated data
and oracle-matched output while normalized engine code/size stayed identical.

| guest | generated data SHA-256 (bytes) | binary SHA-256 | binary `.text` size / normalized code SHA |
|---|---|---|---|
| `arith_phi` | `3cb28533fecb9c0f8fc4afb7985a8e30dd130a1beec85bb271521a8ae2149f49` (6513) | `b32a72e611739af4d64df48f14e6b535855d219968d5b31e6f6c597b5719d3e5` | `006f1f` / `da2420927c40215f3a23acbfbe2aa3b7252df2455c84e7236f1df82db02dcc6d` |
| `calls_recursion` | `8b85947a4c169ed612a3daf10d334a3bb8734bdd1bc4408bd9d31a5763e6010a` (7413) | `2d0449421240abb444e1ccc53ebaee2bea03f44a9691faf175fb23d8923adae7` | same |
| `calls_args` | `0c7a0bc371dec75d23f039e7402f8aa71214a7d265c6c3c6266fba259e6a72d6` (9699) | `eecd4282a084f4fa1e7d7da0a2d3bd2bb370dcc9e837d68f284aa7c37a529300` | same |
| `multiret` | `24b4b888ea1898d80b53cbc60c76f63406a9f50c0dd8b5a1125cde515ad11aab` (12590) | `a073012e8ade337cb2c3b42eef53f0634561a58b751fc25efac9984516cfa432` | same |
| `tables_gc` | `c2c19029721154d523a87554ed8a6d2283d76e79e7f0af2e9d82176b539e9f96` (12246) | `810a94c5e50baf80176f9910d6bbf652e7d2ca7ff5ae0abbd65f5c1b8f2dd224` | same |
| `recursion` | `df86a3d404282ab4c7e4d10c92c3de93d440828d50dbe2b99698c3a11c485f47` (6635) | `7218c3561864c1b3805e3b381dda09ef291f7e743307858797b28d1174f41d87` | same |
| `frames_gc` | `f5872b08bb7e3c0a5208fa526f512da9917cd153576c1fa26e3afb8c92fbd87f` (10230) | `08ead7135475eec51b64cf8c4d3986f03d2a5c8b9de49b2eb776af0f2eec0237` | same |
| `deep_recursion` | `557be125ce885aa0d184e2c4c91d810cd52d2e918eb9367193ec38f3bfaa9420` (3528) | `5ade37597e7699be441094e27cdc8b9a6ce46aa07a7169f5cb3f60e825aa9bc5` | same |
| `toplevel_multi` | `315e00a32188a9294e86453ed4ba22ecda5ffb447645f537420f592abb07ec9d` (3032) | `3cfccd95e8157edcf5598a6025946a547d46948fc5eed5c6cab9cb9f7a12b2f1` | same |

Full per-guest raw/normalized `.text` evidence is also recorded in
`seed_m0b_logs/custom_gen_hashes.txt`, `custom_bin_hashes.txt`,
`custom_code_evidence.txt` (remote workspace).

### 4.5 Differential semantics and CLI/runtime contract (H-T4, H-T5, H-T7)

- Default guest: all 35 vectors matched stock `src/luajit -joff` byte-for-byte
  (including negative/fractional/zero/unseen values); large `n=10000` ->
  `710740668`, `n=100000` -> `71007406668` matched; stock JIT == `-joff` ==
  engine at `n=2,17,123,999`.
- Custom guest isolated `env -i PATH=/nonexistent` vectors vs stock `-joff` all
  matched: `arith_phi` 15, `calls_recursion` 15, `calls_args` 15, `multiret`
  15, `tables_gc` 14, `recursion` 15, `frames_gc` 13, `deep_recursion` 9,
  `toplevel_multi` 10 (121 total). Representative stock JIT == `-joff` ==
  engine for every custom guest. `--dump-ir` deterministic, path-free, shows
  expected IR ops for every custom guest.
- Call/multi-return/frames: `toplevel_multi` CLI prints 0/2/3/4 scalar returns
  including `nil`/`false`/string/number as tab-separated Lua-`print`-identical
  output; `two.lua` returns 2 values rc=0 matching stock; table result rejected
  cleanly rc=3 no stdout. `multiret`/`frames_gc`/`toplevel_multi` VM stats show
  zero-return and multi-return execution (`max_return_values` 3/4).
- Negative CLI: 18 invalid forms rejected nonzero with stderr/no stdout
  (noargs, nonnumeric, nan/inf/neginf/overflow/hex, extra arg, unknown option,
  missing/zero/negative/too-big/alpha repeat, `--stress`/`--gc-stats` without
  n, `--dump-ir` with n/stress); `--help`/`-h` rc=0; valid decimal forms
  `+5 .5 1e2 -0 2.` match stock; option ordering before/after n matches stock;
  repeats deterministic. Runtime kernel/engine source audit: no host LuaJIT
  headers/symbols, no spawn/dlopen APIs; generic `switch(op)` dispatch markers
  present, no per-guest CFG markers; kernel has `KFrame` roots/mark-sweep and
  cell/closure/tuple tracing markers.

### 4.6 GC stress/live-zero, root/frame stats and recursion limit (H-T5, H-T6)

- Normal `--gc-stats 17`: stdout `3224` matches stock; `live_objects=0`,
  `live_bytes=0`, `root_frames=0`, `temp_roots=0`, `gc_stress=0`,
  `alloc/free/freed=175/175/175`, `gc_collections=1`;
  `vm_frames_pushed=170 vm_calls=169 vm_returns=170 vm_instrs=1495
  vm_blocks=506 vm_phi_exec=123 vm_return_values=271 vm_zero_returns=34
  vm_multi_returns=118 vm_max_return_values=3 vm_max_depth=7`.
- Stress `n=0,1,2,17,50,100`: all matched stock with `gc_stress=1`,
  live/bytes/roots=0, alloc=free=freed; e.g. n=17 `alloc=2800 gc=2816
  vm_frames_pushed=2720 vm_calls=2704 vm_returns=2720 vm_instrs=23920
  vm_blocks=8096 vm_phi_exec=1968 vm_return_values=4336 vm_zero_returns=544
  vm_multi_returns=1888 vm_max_return_values=3 vm_max_depth=7`; n=100
  `alloc=15216 gc=15232 live=0 roots=0`.
- Repeats: `n=33 x4` and `n=1000 x2` matched stock, live/bytes/roots=0,
  `gc_stress=0`, alloc=free=freed (1304/1304/1304 and 18702/18702/18702).
- Custom GC stress/repeat (all matched stock, forced collect live=0 bytes=0
  roots=0/0): `frames_gc` 17x4,50x2; `tables_gc` 17x4,50x2; `multiret` 17x4;
  `calls_recursion` 17x4; `calls_args` 17x4; `recursion` 17x4;
  `toplevel_multi` -2x2,2x4. Stats examples: `frames_gc` n=17 depth=8
  multi=260 maxret=3; `multiret` zero=68 multi=544 maxret=3;
  `toplevel_multi` n=-2 zero=2, n=2 multi=4 maxret=4.
- Deep recursion boundary (documented `LJ3_VM_MAX_FRAMES = 256`):
  `n=254` rc=0 matches stock, `live=0 roots=0`, `vm_max_depth=256`,
  `vm_frames_pushed=256`; `n=255`, `1000`, `20000` rc=2, stdout empty, stderr
  exactly `lj3_seed: runtime error: guest call depth exceeded (limit 256)`,
  no crash/assert/sanitizer; `recursion` custom n=255 same rc=2 exact error.
  Stock `deep_recursion` n=1000 succeeds (`501500`), documenting the intended
  fixed-frame-limit divergence rather than a wrong computation.
- ASan+UBSan/LSan build (flags `-fsanitize=address,undefined
  -fno-omit-frame-pointer`, no libluajit/liblua): default vectors `0,1,17,50,100`
  matched stock clean; stress `17,50` and repeat `33x3` clean live=0 roots=0;
  ASan custom `frames_gc`, `multiret`, `tables_gc`, `calls_args`,
  `deep_recursion` stress `17x4` matched stock clean live=0 roots=0; ASan
  `deep_recursion` error path n=255 rc=2 with exact engine error line and no
  sanitizer/leak/UB diagnostic. Sanitizer audit explicitly distinguishes the
  CLI's own documented `lj3_seed: runtime error: ...` line from UBSan
  `runtime error:` diagnostics.

### 4.7 Scope/docs/docs-consistency audit (H-T8)

- `v3/docs/SELFHOST_SEED_M0B.md` is 325 lines and honestly describes: generic
  serialized-data VM boundary, build-time-only host LuaJIT generator
  prerequisite, schema/engine semantics, supported subset and rejected
  constructs, kernel closure/cell/tuple GC/root additions, CLI and multi-return
  scalar printing, 256-frame limit/exact error, and explicit non-goals (not
  official LuaJIT bytecode/VM, not full selfhost pure-Lua runtime, no TCO/
  numeric for/varargs/globals/table-list expansion/metatables/iteration/etc.).
- Independent measurements match doc validation record: default generated data
  SHA/size (`6c3018...`, 13046 bytes), metadata counts, standalone binary SHA
  `b45403...`/65536 bytes, default stats values, 256-frame limit/error. Doc
  mentions build-time host prerequisite, limits/non-goals, calls/multi-return/
  recursion. No overclaim of official bytecode VM/bootstrap/JIT/full Lua was
  found. Minor wording note only: CLI synopsis lists `<n>` with `--dump-ir`
  while implementation/docs bullet require `--dump-ir` alone; observed
  behavior is documented and tested, not a scope overclaim.
- Snapshot hygiene: no prebuilt generated C/binary/tmp artifacts in archive;
  clean archive build works; sanitizer/C-only/temp builds do not pollute
  default hash; stock host build/oracle unaffected.

### 4.8 Final verdicts and defects

Remote final run log (workspace `luajit3_verify_seed_m0b`, file
`seed_m0b_verify_run.log`, 438 lines) recorded
`REMOTE_VERIFY_RC=0`, **`checks=366 failures=0`**, and
`SEED M0b INDEPENDENT VERIFICATION PASSED` (executed 2026-12-26T20:44:32Z).

| Hypothesis | Verdict | Evidence |
|---|---|---|
| H-T1 generic data-driven engine / genericity | **PASS** | data-only generator, switch dispatch audit; 10 distinct guest data sets, 9 distinct binaries, identical normalized engine code+`0x6f1f` `.text`, unchanged engine sources, mutation/oracle change (4.4) |
| H-T2 standalone ELF no host LuaJIT | **PASS** | PIE, libc-only NEEDED, no forbidden symbols/strings/imports, isolated env run, strace no child/network/repo, all custom binaries audited (4.3) |
| H-T3 repro/C-only/failure hygiene | **PASS** | clean host build, deterministic data/meta, epoch/temp byte-identical rebuild, C-only without host, Makefile route, stale cleanup, generator negatives (4.2) |
| H-T4 differential semantics + JIT/CLI | **PASS** | 35 default + large n + 121 custom isolated vectors match stock `-joff`; JIT reps match; CLI/multi-return/table rejection/negative options (4.5) |
| H-T5 call frames/multi-return/recursion | **PASS** | call args/zero/multi/top-level 4-return stats; stress/repeat preserving semantics; boundary n=254/256 frames, n>=255 exact clean limit error matching docs (4.5–4.6) |
| H-T6 kernel GC/roots/memory safety | **PASS** | kernel root/GC markers; live=0/bytes=0/roots=0 under normal/stress/repeat/custom/error paths; ASan+UBSan+LSan clean incl deep error path (4.6) |
| H-T7 negative/integrity/no external processes | **PASS** | 14 generator rejects + arg/missing/outdir cleanup; 18 CLI rejects; runtime non-scalar exit 3; source/strace no spawn/dlopen/network/repo; data is build-time trusted compiled-in input with no external data-loading surface (4.2, 4.3, 4.5) |
| H-T8 honest scope/docs/artifact hygiene | **PASS** | 325-line doc claims match measurements; explicit non-goals/limits/build-time host role; no prebuilt artifact; stock host/oracle unaffected; only minor `<n>` synopsis wording note (4.7) |

**Implementation defects found: none.** Earlier exploratory verification before
the final run exposed only verifier-side assumptions/false positives, all
corrected in verifier commit `bbec7b9`: path-qualified loader `ldd` entry
normalization; raw linked `.text` hash vs normalized RIP-displacement-aware
disassembly (linked code symmetric; rodata address shifts only); non-stress
repeat stats should expect `gc_stress=0`; UBSan grep must not match the CLI's
own `lj3_seed: runtime error:`; M0b entry multi-return is a supported
contract (tab-separated print), not an error. Candidate commit `4da1ff7` also
supplied the implementation doc that was still absent at exploratory snapshot
`2793a38`.

### 4.9 Remaining risks / gaps (explicit)

- Verification environment was x86-64 Linux with the remote builder C compiler
  only; other architectures/compilers/static toolchains/cross-builds untested.
- M0b is a generic serialized-data VM for the documented seed subset, not an
  official LuaJIT bytecode VM or full selfhost pure-Lua runtime; unsupported
  IR/guest features remain rejected by design, and recursion is deliberately
  capped at 256 guest frames (stock LuaJIT reaches deeper at n=1000).
- Serialized guest data is compiled-in trusted build-time input; malformed
  in-memory data fuzzing is not part of the CLI exposure (generator malformed
  inputs and CLI/runtime errors were fully exercised).
- Kernel OOM/type violations remain process-fatal via documented `k_panic`
  rather than resumable Lua errors; GC is stop-the-world mark-sweep with no
  incremental/weak/finalizer support; no write barrier is needed under the
  documented no-allocation-between-store-and-root invariant.
- Minor docs synopsis wording: CLI usage line includes `<n>` alongside
  `--dump-ir` even though `--dump-ir` is required to be alone; implementation
  diagnostics/tests and docs prose agree on alone-mode behavior.
- Authoritative remote logs/evidence: `/workspace/seed_m0b_verify_run.log` and
  `/workspace/seed_m0b_logs/` in workspace `luajit3_verify_seed_m0b` (including
  `host_build.log`, `audit_main.log`, `custom_code_evidence.txt`,
  `custom_bin_hashes.txt`, `custom_gen_hashes.txt`, `stress_stats.txt`,
  `asan/build.log`). Local fetched copies were used only to transcribe this
  record; all builds/runs happened remotely.

