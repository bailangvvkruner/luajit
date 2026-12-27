# Selfhost Standalone Seed M0c — Independent Verification Proof

**Verdict: PASS — 244 verifier checks passed, 0 failed, no candidate defects
found.**

- Candidate: `03a1ba81717a044dc18d4484fa260c14e7b03566` (`03a1ba8`),
  epoch `1798340758`, worktree `/workspace/luajit3/wt_seed_m0c_verify`,
  branch `v3/core-seed-m0c-verify`.
- Candidate implementation files were read-only and unmodified by the
  verifier. Only `v3/seed/verify_m0c/*` and this proof document were added.
- Authoritative remote run: `REMOTE_VERIFY_RC=0`,
  `=== SUMMARY: CHECKS=244 FAILS=0 ===`,
  `SEED M0c INDEPENDENT VERIFICATION PASSED`.
  Remote log: `/workspace/seed_m0c_verify_run.log` in exclusive workspace
  `luajit3_verify_seed_m0c`; supporting logs are under
  `/workspace/seed_m0c_logs/`. A fetched copy is at
  `/workspace/luajit3/fetched_m0c/seed_m0c_verify_run.log`.

## 1. Execution boundaries and method

All build/test work ran inside the mandated remote Docker builder via
`/home/node/.pi/agent/skills/openwrt-docker-build/scripts/owbuild.py`,
serialized with `flock /workspace/luajit3/run.lock timeout N ...`, in the
exclusive workspace `luajit3_verify_seed_m0c`. No local compile, build or test
was performed. The tree was synced clean with:

```text
--clean --exclude .git --exclude '*.o' --exclude src/luajit --exclude '*.a'
```

Inside the container, numeric `.relver=1798340758` was written from the
candidate HEAD epoch before building the host prerequisite and running the
verifier-owned suite:

```text
CANDIDATE_COMMIT=03a1ba81717a044dc18d4484fa260c14e7b03566 \
CANDIDATE_EPOCH=1798340758 \
bash v3/seed/verify_m0c/verify_m0c.sh
```

The verifier harness is independent of the candidate test tooling:

- `v3/seed/verify_m0c/oracle_ref.lua` — stock LuaJIT semantic oracle.
- `v3/seed/verify_m0c/vmprog_tool.lua` — independent `LJ3VM` v1 parser,
  canonical reserializer, semantic validator, malformed mutation generator
  and schema-valid mutation generator.
- `v3/seed/verify_m0c/guests/{closures_cells,phi_swap,multiret,tables_strings_gc,recursion_depth,toplevel_returns}.lua`
  — independently authored guests.
- `v3/seed/verify_m0c/loader_api_harness.c` — direct `vm_loader` API harness
  compiled and linked with only `vm_loader.c` (no kernel/engine/generated C).
- `v3/seed/verify_m0c/audit_linkage_m0c.sh` — ELF/linkage/isolation/strace
  audit.
- `v3/seed/verify_m0c/verify_m0c.sh` — master remote verifier.

The first exploratory verifier run exposed only verifier-side issues (Lua
oracle syntax, custom-guest arithmetic bug, mutation-corpus no-op cases, and a
missing verifier output directory). Those were corrected in verifier-owned
files; no candidate implementation file was changed or weakened.

## 2. Verification areas and results

### 2.1 Independent differential semantics and custom guests — PASS

- Independent stock oracle ran both `-joff` and default JIT; both stock outputs
  matched each other and the standalone seed's compiled-in and `--program`
  outputs for every vector.
- 93 differential vectors matched byte-for-byte across stock `-joff`, stock
  JIT, compiled-in M0b, loaded same-program, and default ELF loading the
  external program:
  - default guest: 24 vectors from `-100` through `1000`, plus large
    `n=10000` and `n=100000`;
  - alternate guest: 9 vectors;
  - 6 verifier custom guests: 58 vectors covering nested closures/cells,
    PHI swaps and negative modulo/unary/boolean ops, 0/1/2/3/4 returns with
    nil/boolean/string/number values and tuple expansion/truncation, tables/
    strings/GC allocation, bounded recursion, and top-level multi-return
    formatting.
- `--dump-ir` output matched builtin/same-loaded/default-loaded for default
  and every custom guest, with no embedded repository path.
- Normal and `--stress` `--gc-stats` outputs matched stock and each other for
  default and all custom guests; stress runs use the documented 16 repeats.
- Default compiled-in M0b route was unchanged: documented
  `--gc-stats 17` key counts matched, and default `--dump-ir` matched the
  loaded default program.

### 2.2 Independent `LJ3VM` v1 parsing/validation and malformed rejection — PASS

- Independent parser decoded the default program with:
  `size=6598 entry=0 max_phis=2 protos=6 consts=21 blocks=29 instrs=85
  phis=7 phiargs=15 terms=29 params=9 callargs=14 retvals=12 closuresrcs=3
  strdata=30 childids=5 crc=064dead7`.
  Canonical reserialization reproduced the exact input bytes.
- The same independent parser validated the alternate program and all 6 custom
  guest programs; all had distinct program bytes.
- 6,366 independent malformed/truncated/corrupt/out-of-range/limit mutations
  were generated with valid CRC where applicable and rejected cleanly by
  `lj3_seed --program` (exit 2, empty stdout, exactly one
  `lj3_seed: program error: ...` diagnostic, no sanitizer/crash text):
  - 3,958 default-program cases;
  - 803 `toplevel_returns` cases (including nil/false/true constants and
    top-level multi-return);
  - 1,605 `phi_swap` cases (including unary/boolean/negative-modulo opcodes).
- Coverage includes every header field, all 13 section-table entries, every
  field of every proto/const/block/PHI/PHI-arg/instruction/terminator record,
  params/callargs/retvals/closure-sources/child-ids element mutations, all
  documented count/limit boundaries, synthetic over-limit canonical files,
  >16 MiB file, proper prefixes of all three base programs (6,598; 1,458;
  and 2,664 prefixes), truncations, prepended/appended bytes, and trailing
  entries in every non-strdata section.
- Representative malformed cases were also rejected by `--dump-ir --program`
  with no stdout; a malformed program with huge `n=100000000` returned exit 2
  immediately, demonstrating rejection before guest execution.
- 3 schema-valid acceptance mutations were accepted and dumped faithfully:
  numeric NaN bit pattern, extra unreferenced `strdata` byte, and RETURN
  `multi=NO_INDEX`. This guards against over-rejection.
- Direct loader API harness rejected all 6,366 mutation files through both
  `lj3_seed_vm_program_parse` and `lj3_seed_vm_program_load`, and accepted all
  valid mutations.

### 2.3 Linkage, isolation and source audit — PASS

- Default standalone ELF: 78,560 bytes, SHA-256
  `b52745c0284e449cdb4ac1fde03d3ca7c8a919a20d050650fc77db297c15a95e`.
- ASan/UBSan/LSan ELF: 1,157,544 bytes, SHA-256
  `4300d901be71ba03ab4a3836cf23fce2c9b375dedd98677c1c3407dd13e5da9c`.
- ELF is x86-64 PIE with `PT_INTERP`; `ldd` and `NEEDED` show only
  `libc.so.6`; no RPATH/RUNPATH.
- No host LuaJIT headers/symbols/strings, no `lua_*`/`luaL_*`/`luaJIT_*`/
  `lj_*` runtime references, no `libdl`/`dlopen`/spawn/child-process imports,
  and no embedded repository/build path strings.
- Clean-environment (`env -i PATH=/nonexistent`) isolated runs matched stock
  output with empty stderr for default, loaded default program, and loaded
  unrelated alternate program. `strace` showed no child/interpreter exec, no
  network connect, and only the explicit `input.vmprog` open in loaded mode.
- The loader-only harness ELF was built with only `vm_loader.c` (no generated
  C, kernel, or engine) and passed libc-only/linkage audit, proving external
  program loading does not depend on generated guest C at runtime.
- Source audit of kernel/seed runtime sources found no host LuaJIT headers or
  symbols and no spawn/dlopen calls; default compiled-in route and opt-in
  `--program` load path are both present.

### 2.4 ASan/UBSan/LSan, error paths, repeated load/free and GC stats — PASS

- Verifier-owned ASan+UBSan+LSan loader API harness passed cleanly over all
  three mutation corpora, all 6,598/1,458/2,664 proper prefixes, 200 repeated
  parse/load/free cycles, double-free of zeroed descriptors, null/size/error
  buffer edge cases, missing/empty/directory paths, and all valid mutations.
- Standalone ASan/UBSan/LSan `lj3_seed` passed loaded default vectors
  (`n=0,17,50,257`), loaded stress (`n=17`), loaded alternate guest stress,
  loaded `--repeat 4 --gc-stats 33`, 76 representative malformed error paths,
  and missing-program error path, with no sanitizer or leak diagnostics.
- Every normal/stress/repeat loaded and built-in run checked:
  `live_objects=0`, `live_bytes=0`, `root_frames=0`, `temp_roots=0`,
  `alloc_objects == free_objects == gc_freed_objects`, and positive GC
  collections/stress markers.
- Default and custom guest stats confirmed call/PHI/multi-return activity;
  custom `multiret` showed zero, multi, and max 4 return values; top-level
  returns matched stock tabs/nil/boolean/string formatting.

### 2.5 Regression, CLI, 256-frame boundary, reproducibility, scripts — PASS

- 256-frame boundary: recursion `n=254` matched stock and reached
  `vm_max_depth=256`, `vm_frames_pushed=256`; `n=255`, `1000`, and `20000`
  returned exit 2 with empty stdout and exact diagnostic
  `lj3_seed: runtime error: guest call depth exceeded (limit 256)`.
- CLI options and errors: `--help`, `-h`, `--program`, `--load-program`,
  option ordering, `--dump-ir --program`, malformed/missing/empty/directory
  program paths, invalid numbers (`nan`, `inf`, overflow, hex), missing/zero/
  oversized repeats, and invalid option combinations all behaved cleanly.
- Generator determinism: default C/meta/program bytes identical across repeated
  runs, copied input paths, differing `SOURCE_DATE_EPOCH`, and C+`--prog` vs
  binary-only `--prog`; custom guest C/meta/program bytes deterministic.
  Generator failure removed stale C/meta/program/tmp outputs and rejected
  colliding output paths.
- Build reproducibility: default ELF/C/program byte-identical across clean
  rebuild with different epoch, temporary-path build, `SEED_REGEN=0` C-only
  build without host LuaJIT, and direct Makefile `PROG=` route. Failed builds
  removed stale binary/C/meta/program/tmp outputs.
- Default generated C unchanged: 13,046 bytes, SHA-256
  `6c301830daca998dfd68dda21c22548cf88a8b55a42ccdeec24de4c877aec2f5`.
  Default program: 6,598 bytes, SHA-256
  `7c724c5a1df00f4766833d4b2be4a067afc65e9b819153358066f204802a1fef`.
  Alternate program: 3,509 bytes, SHA-256
  `a1f428e75f1787ef77b48ecaa0a59c8d346369b4033a14ef97493ef7d6776b94`.
- Candidate scripts passed:
  `v3/seed/test_m0c_loader.sh` (8 PASS, 0 FAIL),
  `SEED_CHECK_ASAN=1 v3/scripts/seed_check.sh` (35 PASS groups, 0 FAIL), and
  `v3/scripts/doc_check.sh` (`failures=0`).

### 2.6 Documentation honesty, limits and trust boundary — PASS

- `v3/docs/SELFHOST_SEED_M0C.md` explicitly states that M0c is an opt-in
  external serialized `VmProgram` loader and **not** the official LuaJIT
  bytecode VM, **not** a host-independent bootstrap fixed point, and **not**
  `dasc` removal; the build still requires host LuaJIT for generation/oracle.
- The doc explicitly documents limits: 16 MiB file, 8 MiB `strdata`, 4096
  protos, 1,048,576 per table count, 65,536 upvalues, 1,048,576 `nvalues`,
  256-frame cap, x86-64 Linux scope, stop-the-world GC, and process-fatal
  kernel OOM/type errors.
- Trust boundary is explicit: CRC-32 detects accidental corruption and is not
  cryptographic authentication; the loader validates the documented schema and
  invariants but is not a general untrusted-code sandbox.
- Measured hashes/sizes above match the M0c document; doc_check found no stale
  or overclaim wording.

## 3. Defects

**None found in candidate commit `03a1ba8`.** All required verifier checks
passed after correcting verifier-owned tooling. No candidate implementation
file was modified, and no approval for a candidate change was required.

## 4. Remaining risks and scope notes

- Validation is on x86-64 Linux with the remote builder C compiler/toolchain;
  other architectures, platforms, static builds and cross-compilation were not
  tested.
- M0c remains the narrow M0b IR subset with the documented 256-frame cap and
  stop-the-world GC semantics; it is not a full LuaJIT bytecode interpreter or
  host-independent bootstrap.
- Loader metadata uses libc allocation outside kernel GC accounting; malformed
  program bytes are validated before kernel state/execution, but CRC-32 is an
  integrity check, not a signature/authentication mechanism.
- The malformed corpus is exhaustive per record field and section/limit class
  for the tested programs, not a formal proof over all possible byte strings.
- Candidate HEAD `03a1ba8` contains docs-only commits on top of implementation
  tree `127efe4`; the implementation files are unchanged, and the full
  independent verification was run at `03a1ba8`.
