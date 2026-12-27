# XI-SSA Preload / Serialization — Independent Verification Report

**Status: RESOLVED — initial candidate `b7f064a` FAILED verification with D1
(template-table fingerprint false rejection/non-determinism) and D2
(unreferenced instruction validation gap). The fixed candidate
`v3/core-xi-preload-fix` (`accf6d0`, plus follow-up audit fixes for canonical
table hashing, JIT-patched fingerprint normalization, compiler-lowering
provenance and JIT-patched dump stability) PASSES the independent harness in
both default and `-joff` modes: `checks=1123 failures=0`. The original
findings are retained below as historical evidence; see §7 for re-verification.**

## 1. Provenance and build

| Item | Value |
| --- | --- |
| Verification worktree/branch | `/workspace/luajit3/wt_xi_preload_verify`, `v3/core-xi-preload-verify` |
| Base/candidate HEAD | `b7f064a47f75dd95f333ea90705b465e54a12d05` (implementation `7d9d454`, merge `a21c347`) |
| Candidate commit epoch / `.relver` | `1798338726` |
| Remote builder | `192.168.10.183`, image `owbuild-builder:bookworm` |
| Exclusive remote workspace | `luajit3_verify_xi_preload` |
| Build helper | `/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py` |
| Clean build | `BUILD_RC=0`, 0 warnings/errors |
| Candidate binary | `LuaJIT 2.1.1798338726 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/` |
| Binary SHA-256 | `df99714faeb3d1a9070dc06d1024d6f07a2de8f0dff2f491475c069e13bd4021` |
| Independent harness | `test/v3/xi_ssa_preload_diff.lua` |

Remote discipline followed: every remote command used
`flock /workspace/luajit3/run.lock timeout N ...` around `owbuild.py`;
worktree sync used `--clean --exclude .git --exclude '*.o' --exclude
src/luajit --exclude '*.a'`; numeric `.relver` written in-container from
`git show -s --format=%ct HEAD`; no `make -C src depend`; no CNB; no
credentials printed; no local compile/test.

## 2. Scope and protocol

Required claims checked from `v3/docs/XI_SSA_PRELOAD.md`, `src/lj_xi_ser.c`,
`src/lj_xi.c`, `src/lj_xi.h`, `src/lj_xi_lower.c`, and
`test/v3/xi_ssa_preload.lua`:

1. API/contract: `xi.dump(fn)` deterministic canonical `XIB1` blob or
   `nil, err`, no attachment/stats side effects; `xi.preload(fn, blob)`
   validates/attaches, no stats side effects until compile, compile reuses
   sidecar, real M2 XI execution/stats/fallback/midfallback, idempotence,
   different-blob rejection preserving existing sidecar, clean failure,
   invalid args/types, unsupported functions, GC/lifecycle.
2. Format/validation: independent Lua parser for 48-byte header, payload
   counts/arrays/constants/guards, CRC-32, canonical layout, deterministic
   bytes, header/payload mutation with valid CRC, prototype binding
   (numeric/string/table/bytecode/layout/upvalues), no wrong-proto acceptance
   or false rejection of semantically identical fresh protos.
3. Differential execution across M2 shapes including numbers/branches/RETN/
   tables TDUP/TNEW/TGET/TSET/strings/upvalues/calls/loops/recursion, normal/
   error/NaN/inf/-0/missing-extra args/GC stress, `string.dump` roundtrip.
4. Integrity/security: deterministic malformed/untrusted blob mutation/fuzz,
   bounds, template mutation fingerprint effects, attached-sidecar `xi.dump`,
   preload after `jit.off`/`-joff`/GC, `string.dump` no sidecar persistence.
5. Existing M0–M2 regression, full `test/v3/run.sh` default/`-joff`,
   ASan/UBSan/LSan selected, doc_check.
6. Stop and report on first defect; do not weaken tests.

Because D1 was found during initial probes, items 3–5 were not completed in
full; honest gaps are listed in §6.

## 3. Findings

### D1 (primary defect) — `xi_proto_hash()` hashes template-table internal layout/capacity, not canonical contents

Source location: `src/lj_xi_ser.c` `xih_table()` (lines ~74–88) hashes
`t->asize`, `t->hmask`, array slots including trailing capacity, and physical
hash-node iteration order. These are allocation/layout properties, not
semantic contents; they differ between parser-built templates and
`string.dump`/load-reconstructed templates, between processes due to
randomized string IDs (`sid`), and after content-preserving table capacity
changes.

#### D1a — deterministic false rejection after `string.dump`/load (`{1,2,3}`)

Minimal reproduction (verified on candidate binary in default and `-joff`):

```lua
local xi = require("jit.xi")
local code = "return function(a) local t = {1, 2, 3}; t[1] = a; return t[1] end"
local f = assert(loadstring(code))()
local blob = assert(xi.dump(f))
local g = assert(loadstring(string.dump(f)))
local h = assert(loadstring(string.dump(f, "d")))
print(xi.preload(g, blob))  -- nil  XI blob prototype fingerprint mismatch
print(xi.preload(h, blob))  -- nil  XI blob prototype fingerprint mismatch
```

Probe output (default and `-joff` identical):

```
PROBE arr2  fresh_eq=true fp=5da87ffb6e83046a def_ok=true  det_ok=true
PROBE arr3  fresh_eq=true fp=e05514e3fea6e25c def_ok=nil(XI blob prototype fingerprint mismatch) det_ok=nil(XI blob prototype fingerprint mismatch)
  after_reject compile=true reused=0 compiled=1 rejected=0 err=nil
PROBE arr4  fresh_eq=true fp=95d48531253f9a08 def_ok=true  det_ok=true
PROBE arr5  fresh_eq=true fp=28a0a81de74137d4 def_ok=nil(XI blob prototype fingerprint mismatch) det_ok=nil(XI blob prototype fingerprint mismatch)
PROBE arr6  fresh_eq=true fp=5a793b383aca6548 def_ok=nil(XI blob prototype fingerprint mismatch) det_ok=nil(XI blob prototype fingerprint mismatch)
```

Root cause confirmed by code/bytecode analysis: parser template creation for
`{1,2,3}` grows array capacity to `asize=5` via `rehashtab()`; `bcwrite_ktab()`
writes `narray=4` (max non-nil index+1, trimming trailing nil capacity) and
`bcread_ktab()` creates `asize=4`. Contents and TDUP semantics are identical,
but `xih_table()` hashes `asize` 5 vs 4. `{1,2}` (asize=3 both) and `{1,2,3,4}`
(asize=5 both) pass, which explains why the implementation test using `{1,2}`
did not expose it. This violates the requirement of no valid-blob false
rejection for semantically identical prototypes and `string.dump` roundtrip
coverage.

#### D1b — non-deterministic fingerprint across processes/modes for hash templates

Probe: dump same-source hash template function in repeated separate processes
of the same candidate binary and inspect header fingerprint words at blob
offset 40/44 (low/high u32):

```
local f = assert(loadstring("return function(a) local t = {x=1,y=2}; t.x=a; return t.x+t.y end"))()
local b = assert(xi.dump(f))
-- print header fp words
```

Observed (same binary, separate invocations):

| Invocation | `{x=1,y=2}` fp | `{aa=1..hh=8}` fp |
| --- | --- | --- |
| default run 1 | `56d38bf996c85702` | `f4548ad833af2154` |
| default run 2 | `56d38bf996c85702` | `0fdb2abbb7d15bbc` |
| default run 3 | `56d38bf996c85702` | `ded3cfa3bad1e334` |
| default run 4 | `56d38bf996c85702` | `1b480435bd21b41c` |
| `-joff` run | `f14481e5203a77a6` | `ded3cfa3bad1e334` |

The same source produces different canonical blob fingerprints across process
invocations (and between default/`-joff`) for hash-keyed templates. Root
cause: LuaJIT string IDs are randomized (`lj_str.c`: `g->str.id` reseed /
`lj_prng_u64`), `hashstr()` uses `s->sid`, physical hash-node placement depends
on `sid`, and `xih_table()` hashes physical node order and `hmask`. Thus
`xi.dump` blobs are not deterministic across processes and a blob generated
in one process is rejected by another process for the same source/build.
Default `string.dump` reload of `hash8` also intermittently rejected with
fingerprint mismatch; deterministic `"d"` passed in those runs (but see D1a,
which fails even with `"d"`).

#### D1c — content-preserving capacity mutation changes fingerprint

`jit.util.funck(fn, -idx)` exposes the actual template table. On a fresh
`{x=1,y=2}` template, executing `t.z = 3; t.z = nil` restores exact contents
but expands hash capacity (`hmask` 1 -> 3). `xi.dump(fn)` then produces a
different fingerprint and blobs no longer cross-preload with a fresh
same-source proto, although TDUP execution semantics are identical. Same root
cause (internal layout hashed).

### D2 (secondary validation gap) — unaccounted payload instructions accepted

`lj_xi_verify()` validates each block's instruction range but does not verify
that block ranges partition/cover all `ninsns` payload entries (or that all
phi/pred/opargs arrays are fully referenced). Crafted blob:

- start from valid blob of `return function(a) return a + 1 end`;
- insert one 28-byte unreferenced `XIInsn` (`op=0xff`, other fields 0) after
  the insn array;
- increment payload `ninsns` count (offset 8) by 1 and header payload length
  by 28; recompute CRC-32;

Result on candidate binary:

```
PROBE extra_unreferenced_insn preload=true err=nil
PROBE extra_unreferenced_insn call=42
```

So an untrusted blob can smuggle arbitrary unverified instruction bytes
(including unknown opcode) into an attached sidecar. No memory-safety issue
observed because the unreferenced instruction is never executed; serializer
would re-emit it. Whether strict validation must reject unaccounted payload
entries is left to lead; requirement 2 wording ("mutate every ... payload
structural field ... assert clean rejection") suggests it should.

### Non-defect observations

- Mutating serialized instruction `line` field to `0x7fffffff` with valid CRC
  is accepted (`xi.preload` returns true); `line` is informational source-map
  metadata, excluded from fingerprint/debug binding and not used by execution.
- `xi.dump` blobs are deterministic within a single process for fresh
  same-source prototypes (`fresh_eq=true` observed for all array/hash/mixed/
  nonconst probes).
- `xi.dump` on a proto with already-attached sidecar, idempotent preload, and
  different-blob rejection all behaved as documented in probes.
- `jit.off(g)` then preload succeeded (`jitoff_preload=true`), dump bytes
  matched (`jitoff_dump_eq=true`), wrapper result `42`.
- `string.dump` output unchanged before/after preload+compile; loaded proto
  has no sidecar (`compile` fresh: `reused=0`, `compiled=1`).
- After failed preload, `xi.compile` compiles fresh cleanly (`reused=0`,
  `compiled=1`, `rejected=0`).
- Template contents mutation after dump changes fingerprint; old blob accepted
  by unmutated fresh proto, new blob rejected by fresh proto.

## 4. Independent harness and actual run result

`test/v3/xi_ssa_preload_diff.lua` is the verifier-owned adversarial/
differential harness (pure Lua 5.1/LuaJIT syntax, deterministic output,
runnable via `test/v3/run.sh` in default and `-joff` modes). It includes:

- independent `XIB1` header/payload parser, canonical layout/coverage checks,
  CRC-32 recomputation (known vectors + every dumped blob), independent
  FNV-1a 64-bit fingerprint recomputation for non-table prototypes via
  `jit.util` + FFI (known vector + header match), and independent validation
  of metadata/constants/guards;
- API/contract checks: invalid args/types/C functions/vararg/child/global
  functions, deterministic blobs, no attachment/stats side effects from
  dump/preload, idempotence, attached different-blob rejection preserving
  sidecar, clean failure, compile reuse/stats, `jit.off`, `string.dump` no
  sidecar persistence, weak-GC/lifecycle and GC stress;
- header/block/instruction/PHI/constant/oparg/paramreq mutations with valid
  CRC and clean-rejection checks, prototype binding across numeric/string/
  table/bytecode/layout/upvalue/debug-line/jit-off cases, template mutation
  binding checks, and explicit failing checks for D1a, D1c (same root cause
  as D1b), and D2;
- differential execution across M2 shapes (numbers/NaN/inf/-0/strings/
  branches/RETN/RET0/RET1/tables TDUP/TNEW/TGET/TSET/table-key fallback/
  loops/upvalues/live shared closures/calls/C fallback/recursion), stats
  entry/mid-run fallback accounting, and deterministic malformed-blob fuzz
  (180 mutations + huge/64KB malformed blobs).

Actual remote run on the candidate binary (`df99714f...`, default and
`-joff`) after the final clean sync/build:

```text
FAIL D1a array3 default string.dump roundtrip: xi.preload expected true (got nil err="XI blob prototype fingerprint mismatch")
FAIL D1a array3 deterministic string.dump roundtrip: xi.preload expected true (got nil err="XI blob prototype fingerprint mismatch")
FAIL D1c content-preserving template capacity mutation keeps blob
FAIL D1c mutated blob preload fresh proto: xi.preload expected true (got nil err="XI blob prototype fingerprint mismatch")
FAIL D2 unreferenced payload instruction: expected nil,string reject (got true,nil)
FAIL xi_ssa_preload_diff checks=1122 failures=5
DEFAULT_RC=1
FAIL D1a array3 default string.dump roundtrip: xi.preload expected true (got nil err="XI blob prototype fingerprint mismatch")
FAIL D1a array3 deterministic string.dump roundtrip: xi.preload expected true (got nil err="XI blob prototype fingerprint mismatch")
FAIL D1c content-preserving template capacity mutation keeps blob
FAIL D1c mutated blob preload fresh proto: xi.preload expected true (got nil err="XI blob prototype fingerprint mismatch")
FAIL D2 unreferenced payload instruction: expected nil,string reject (got true,nil)
FAIL xi_ssa_preload_diff checks=1122 failures=5
JOFF_RC=1
```

Thus 1117/1122 checks passed in both modes; the 5 failures are exactly the
D1a (2), D1c (2), and D2 (1) defect checks. The D1b cross-process
non-determinism is a separate probe (not a single-process harness check) and
is recorded in §3. No implementation test was modified or weakened.

## 5. Commands used

All remote commands serialized under `flock /workspace/luajit3/run.lock`:

```sh
# sync candidate worktree
python3 .../owbuild.py sync . --name luajit3_verify_xi_preload --clean \
  --exclude .git --exclude '*.o' --exclude src/luajit --exclude '*.a'

# build inside builder container
owbuild.py run --name luajit3_verify_xi_preload -- bash -lc \
  'cd /workspace && printf "%s\n" 1798338726 > .relver && make -j8 ...'

# final clean build + harness run (default and -joff)
owbuild.py run --name luajit3_verify_xi_preload -- bash -lc \
  'cd /workspace && echo 1798338726 > .relver &&
   make clean >/tmp/xi_clean.log 2>&1 && make -j8 >/tmp/xi_build.log 2>&1 &&
   ./src/luajit -v && sha256sum src/luajit &&
   env LUA_PATH= LUA_INIT= ./src/luajit test/v3/xi_ssa_preload_diff.lua;
   env LUA_PATH= LUA_INIT= ./src/luajit -joff test/v3/xi_ssa_preload_diff.lua'
```

Earlier probe evidence (D1a/D1b/D1c/D2) was produced by a temporary
verifier-owned probe `test/v3/_xi_probe.lua` on the same clean-built candidate
binary in default and `-joff` modes; the temporary file was removed before
the final clean sync/commit and its raw outputs are quoted in §3.

## 6. Honest gaps / not run because verification stopped at defect

- Full M0–M2 regression (`xi_ssa_m0/m1/m2/preload` and
  `xi_ssa_diff/m1_diff/m2_diff` default/`-joff`), full `test/v3/run.sh`
  default/`-joff` (which would also include the intentionally failing new
  harness), ASan/UBSan/LSan selected suite, and `doc_check.sh` were **not**
  run after D1/D2 were confirmed, per stop-on-defect instruction.
- The independent harness executed its differential matrix (M2 shapes,
  errors/NaN/inf/-0/missing-extra args, GC stress) and 180-mutation fuzz
  campaign in both default and `-joff` modes, with all non-defect checks
  passing. D1b cross-process non-determinism was verified with the separate
  temporary probe (same binary repeated invocations); the harness itself is
  single-process and deterministically exposes the shared root cause via D1c.
- NaN constant literal binding was not probed (Lua 5.1 source cannot spell a
  NaN literal directly without runtime arithmetic); numeric binding was
  probed with integer/float/inf/-inf/-0 via source literals in harness where
  available. Same-build x64 only; ARM64/RV64 and cross-arch unverified.
- D1 is a real implementation defect in candidate code `7d9d454`; no
  implementation files were changed by verifier.


## 7. Re-verification of fixed candidate

The lead fixed the defects in worktree `wt_xi_preload_fix`, branch
`v3/core-xi-preload-fix`. The independent harness `test/v3/xi_ssa_preload_diff.lua`
was merged unchanged (apart from its header comment no longer calling the
regressions "known defects"); the fixed candidate re-ran on a clean remote
build in exclusive workspace `luajit3_xi_preload_fix`.

| Item | Fixed candidate |
| --- | --- |
| Fix HEAD | `accf6d0` (implementation fix commits `359da03`, `1448fc9`, `accf6d0`) |
| Candidate epoch / `.relver` | `1798342267` (rebuilt clean in workspace `luajit3_xi_preload_fix`) |
| Build | clean build success, 0 warnings/errors |
| Implementation tests | `test/v3/xi_ssa_preload.lua` PASS default and `-joff` |
| Independent harness (default) | `PASS xi_ssa_preload_diff checks=1123 failures=0` (RC=0) |
| Independent harness (`-joff`) | `PASS xi_ssa_preload_diff checks=1123 failures=0` (RC=0) |

Fixes confirmed by the harness:

- **D1/D1a/D1c**: `xi_proto_hash()` now hashes canonical template-table
  contents with a commutative content accumulator (array/hash logical entries,
  self-marker entries treated as absent, nested tables memoized and
  cycle/depth bounded). Array3 `string.dump` default/`"d"` roundtrips accept;
  content-preserving capacity mutation keeps a byte-identical blob; mutating
  template contents still changes the fingerprint.
- **D2**: `lj_xi_verify()` now requires every payload instruction index to be
  covered by exactly one block range; unreferenced/duplicate instructions are
  rejected.
- **Audit follow-ups**: canonical table hashing avoids exponential self-marker
  recursion; JIT-patched bytecode variants normalize in the fingerprint
  (`BC_JLOOP` resolved from the trace `startins` where present); `xi.preload`
  re-lowers the target prototype and rejects forged semantically-valid payloads
  unless equivalent to compiler output (ignoring debug `line` metadata); the
  implementation test covers self-marker templates, forged payloads, line
  metadata acceptance, JIT-patched dump/preload and array3 roundtrips.

Re-verification command (serialized with `flock /workspace/luajit3/run.lock`
around `owbuild.py sync`/`run`; no local build, no CNB):

```sh
owbuild.py sync /workspace/luajit3/wt_xi_preload_fix --name luajit3_xi_preload_fix   --clean --exclude .git --exclude '*.o' --exclude src/luajit --exclude '*.a'
owbuild.py run --name luajit3_xi_preload_fix -- bash -lc   'cd /workspace && echo 1798342267 > .relver && make -j8 &&
   ./src/luajit test/v3/xi_ssa_preload.lua &&
   ./src/luajit -joff test/v3/xi_ssa_preload.lua &&
   ./src/luajit test/v3/xi_ssa_preload_diff.lua &&
   ./src/luajit -joff test/v3/xi_ssa_preload_diff.lua'
```

Raw final output from the fixed candidate run:

```text
XI SSA PRELOAD TESTS PASSED
PRELOAD_RC=0
XI SSA PRELOAD TESTS PASSED
PRELOAD_JOFF_RC=0
PASS xi_ssa_preload_diff checks=1123 failures=0
DIFF_RC=0
PASS xi_ssa_preload_diff checks=1123 failures=0
DIFF_JOFF_RC=0
```

Remaining honest gaps: full M0–M2 regression/full `test/v3/run.sh`/ASan and
doc_check for the merged integration candidate are run by the lead at merge
time, not in this focused re-verification; same-build x64 only. Allocator OOM
longjmp cleanup is documented as not promised in `XI_SSA_PRELOAD.md`; the
implementation does not claim OOM recovery. Cross-process D1b determinism is
covered by the canonical table hash and by harness D1a/D1c; no separate
multi-process fuzz was re-run here.


## 8. Integration with XI-SSA M3 (`LXIR_VERSION=4`, `XIB1` format 2)

After merging the XI-SSA M3 candidate into `v3-integ`, the canonical blob
layout became `XIB1` format 2 / `LXIR_VERSION=4` (11 payload counts plus
trailing `defslots`/`loops` metadata). The preload tooling fixes and D1/D2
checks remain intact; the independent harness was adapted in place (not
weakened) to parse/validate the format-2 layout and the stricter v4 verifier.
Additional integration fixes found while running the combined tree:

- `lj_xi_norm_bc()` normalizes JIT-patched bytecode (`BC_JLOOP`/`BC_JFORL`/`BC_JITERL`/`BC_JFUNCF`/`BC_JFUNCV` family
  via trace `startins`, interpreter patch opcodes directly) for v4 lowering and
  verifier; `xi_ssa_preload.lua` JIT-patched dump/preload now passes.
- `lj_xi_verify()` CFG edge checking bounds-checks the target block's
  predecessor range before indexing `preds`; ASan previously caught an OOB read
  on a malformed mutated payload.
- `lj_xi_ir_equal()` now compares `ndefslots`/`nloops` and the packed
  `XIDefSlot`/`XILoop` arrays in addition to executable IR/constants.
- `xi_ssa_preload_diff.lua` parses format 2, validates `ndefslots==ndefs` and
  loop metadata, and adapts the ndefs+1 rejection needle to the earlier
  count/layout error; D1/D2 and all provenance/fingerprint checks still run.

Integrated-tree remote result (x64 Docker builder, `luajit3_core`, commit
`6ca03cb` code tree, epoch `1798347067`):

| Item | Result |
| --- | --- |
| `xi_ssa_preload.lua` default / `-joff` | PASS / PASS |
| `xi_ssa_preload_diff.lua` default | `PASS xi_ssa_preload_diff checks=1131 failures=0` |
| `xi_ssa_preload_diff.lua` `-joff` | `PASS xi_ssa_preload_diff checks=1131 failures=0` |
| Full `test/v3/run.sh` (56 scripts × 2) | RC=0 |
| ASan/UBSan selector (57 files × 2) | `ASAN/UBSAN CHECKS PASSED` |

The historical 1123-check result in §7 remains the record of the original
preload-fix candidate; the 1131-check result above is the current integrated
format-2 harness. Format-2 adaptation is a compatibility change, not a new
security/authentication claim.
