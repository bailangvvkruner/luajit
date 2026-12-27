# Selfhost standalone seed M0c: canonical external `VmProgram` loader

M0c is an **opt-in external serialized guest-program loader** for the M0b
standalone seed (`v3/seed`).  The default M0b route is unchanged: without the
new CLI flag, `lj3_seed` still executes the immutable `VmProgram` compiled
into `generated_guest.c` and performs no program-file I/O.  With
`--program FILE` (alias `--load-program FILE`), the same generic
`vm_engine.c`/kernel executes a validated, immutable `VmProgram` decoded at
runtime from a canonical little-endian binary file emitted by the build-time
generator `ssa2c.lua`.

M0c is **not** the official LuaJIT bytecode VM, not a host-independent
bootstrap fixed point, and not `dasc` removal.  The build still requires the
host repository LuaJIT as the build-time compiler/IR verifier/generator and,
for differential checks, as the stock oracle.  The runtime ELF remains
standalone/libc-only and contains no host LuaJIT headers, symbols, library,
`dlopen`, child process, or network path.  The supported guest IR subset,
x86-64 Linux target, stop-the-world kernel GC/roots, recursion cap 256,
process-fatal kernel OOM/type errors, and all M0b semantic limits are
unchanged.

## 1. Binary program format (`LJ3VM`, format v1)

The generator writes one deterministic canonical file; the loader reads and
validates all of it before the engine executes anything.  All integers are
explicit little-endian; no C struct padding or host pointers are serialized.

### 1.1 Header (64 bytes)

| Offset | Size | Field | Required value / meaning |
|---:|---:|---|---|
| 0 | 8 | magic | `"LJ3VM\0\0\0"` |
| 8 | 4 | format_version | `1` |
| 12 | 4 | program_version | `VM_PROGRAM_VERSION` (`1`) |
| 16 | 4 | header_size | `272` (`64 + 13*16`) |
| 20 | 4 | flags | `0` (unknown flags rejected) |
| 24 | 8 | total_size | exact file byte length (<= 16 MiB) |
| 32 | 4 | checksum | CRC-32 over the whole file with bytes 32..35 treated as zero |
| 36 | 4 | entry_proto | zero-based proto index (< `nprotos`) |
| 40 | 4 | max_phis | exact maximum PHIs in any block |
| 44 | 4 | section_count | `13` |
| 48 | 4 | reserved0 | `0` |
| 52 | 4 | reserved1 | `0` |
| 56 | 8 | reserved2 | `0` |

CRC-32 is the standard reflected IEEE polynomial (`0xedb88320`, init
`0xffffffff`, final xor `0xffffffff`).  The checksum covers header fields and
payload, with only the checksum field itself zeroed during computation.

### 1.2 Section table and layout

At offset 64 there are 13 fixed-order 16-byte entries:

```text
u32 offset; u32 byte_length; u32 count; u32 reserved (=0)
```

Sections, in fixed order, are:

| # | Section | Wire element | Element bytes |
|---:|---|---|---:|
| 0 | `protos` | `VmProto`: 10 u32 (`nparams, params_off, nconst, const_off, nvalues, nblocks, blocks_off, nupvals, nchildren, children_off`) | 40 |
| 1 | `consts` | `VmConst`: `kind` u32, `num_bits` u64 LE, `str_off` u32, `str_len` u32 | 20 |
| 2 | `blocks` | `VmBlock`: 5 u32 (`phis_off, nphis, instrs_off, ninstrs, term`) | 20 |
| 3 | `instrs` | `VmInstr`: 11 u32 (`op, line, dst, a, b, c, args_off, nargs, multi, srcs_off, nsrcs`) | 44 |
| 4 | `phis` | `VmPhi`: 3 u32 (`dst, args_off, nargs`) | 12 |
| 5 | `phiargs` | `VmPhiArg`: 2 u32 (`pred, val`) | 8 |
| 6 | `terms` | `VmTerm`: 8 u32 (`op, line, a, b, c, vals_off, nvals, multi`) | 32 |
| 7 | `params` | u32 SSA value ids | 4 |
| 8 | `callargs` | u32 SSA value ids | 4 |
| 9 | `retvals` | u32 SSA value ids | 4 |
| 10 | `closuresrcs` | `VmClosureSrc`: 2 u32 (`kind, val`) | 8 |
| 11 | `strdata` | raw bytes | 1 |
| 12 | `childids` | u32 proto ids | 4 |

Canonical layout is enforced: sections start at offset 272 and are packed
contiguously in the order above with no gaps, overlaps, or padding;
`byte_length == count * element_bytes`; the final cursor must equal
`total_size` (so truncated or trailing data is rejected).  `VmConst.num_bits`
is the IEEE-754 binary64 bit pattern serialized as 64-bit little-endian; the
C `VmConst` struct's padding is never written to the file.

### 1.3 Loader limits and validation

Hard loader limits (also in `v3/seed/vm_loader.h`):

- file <= 16 MiB; `strdata` <= 8 MiB;
- `protos` <= 4096; each of `consts`, `blocks`, `instrs`, `phis`, `phiargs`,
  `terms`, `params`, `callargs`, `retvals`, `closuresrcs`, `childids` <=
  1,048,576; proto `nvalues` <= 1,048,576; `nupvals` <= 65,536.

Before any kernel state is created or any instruction executes, the loader
validates:

- magic, container format version, program version, header size, flags,
  reserved header/section fields, exact total size, CRC-32, section count,
  count/length agreement, contiguous canonical section layout, and no
  trailing bytes;
- required table pointers/count caps, `nprotos >= 1`, entry proto range,
  entry proto `nupvals == 0` and `nparams == 1`;
- canonical slice packing/coverage for every proto/block/PHI/instruction/
  terminator slice, with no unreferenced or trailing entries; exact
  `max_phis` metadata;
- constants: valid kind (`nil/false/true/number/string`), canonical zeroed
  unused fields, string offset/length within `strdata`;
- parameters: writable SSA value ids (`> nconst && <= nvalues`); child ids in
  range; block zero has no PHIs;
- PHIs: writable destination, non-empty argument list, predecessor in
  `[0, nblocks)`, unique predecessors per PHI, readable value ids;
- instructions: only the documented M0b subset opcodes, exact operand
  presence/absence (`VM_NO_INDEX`/0 canonical unused fields), readable source
  and writable destination SSA ids, upvalue indices in range, call-argument
  slices/ids, closure child proto in range with matching `nupvals`, closure
  source kinds/indices/ids, tuple index range, line metadata range;
- terminators: only `JMP`/`BR`/`RETURN`, target blocks in range, branch
  condition/return values readable, canonical return slices/ids;
- no unknown/unsupported opcodes or malformed records reach execution.

The loader never modifies the file buffer in place after decoding and never
exposes writable program tables to the engine.  Program data is immutable
after load.

## 2. Loader API, ownership, and error policy

New files:

- `v3/seed/vm_loader.h` / `v3/seed/vm_loader.c`:
  - `lj3_seed_vm_program_parse(bytes, size, out, err, err_cap)`
  - `lj3_seed_vm_program_load(path, out, err, err_cap)`
  - `lj3_seed_vm_program_free(loaded)`
  - `VmLoadedProgram` owns decoded arrays in `owned[13]` and the decoded
    `VmProgram` descriptor.

Allocation/ownership is deliberately consistent with `vm_engine.c`'s
metadata domain: loader arrays use libc `malloc`/`calloc` and are released by
`lj3_seed_vm_program_free()` on both success and every failure path (including
partial allocation/decode/validation failure).  They are **not** kernel GC
objects and are not counted in kernel `KStats`; the kernel `KState` remains
owned by the CLI and its `KVal` constant pool/frames/GC accounting are exactly
as in M0b.  This keeps the kernel heap/GC/roots model unchanged while making
program-file ownership explicit and leak-free under LSan.  A program loaded
from a file is read-only after load; the engine's constant-pool `KVal`s are
still created/rooted per run in the kernel as before.

CLI (`v3/seed/seed_main.c`):

```text
lj3_seed [--stress] [--repeat N] [--gc-stats] [--program FILE] <n>
lj3_seed --dump-ir [--program FILE]
lj3_seed --help | -h
```

- `--program FILE` (alias `--load-program FILE`) is opt-in; without it the
  compiled-in `lj3_seed_program` M0b route and all default behavior/output are
  unchanged.
- `--dump-ir --program FILE` dumps the loaded program deterministically;
  `--dump-ir` alone dumps the compiled-in program as before.
- `--stress`, `--repeat N`, `--gc-stats` work identically with loaded
  programs; loaded and compiled-in runs for the same program produce
  byte-identical stdout and stats (including `live_objects=0`, `live_bytes=0`,
  `root_frames=0`, `temp_roots=0`).
- Program load/validation errors (missing/unreadable file, malformed,
  truncated, trailing, corrupt checksum, unknown format/program version,
  bad flags/reserved fields, bad section layout/counts, out-of-range
  indices/slices, unsupported opcodes, invariant violations) are rejected
  cleanly with **exit code 2**, a single `lj3_seed: program error: ...`
  diagnostic on stderr, no stdout, and no kernel state/guest execution.  No
  crash/assert path is expected for malformed data.  Existing CLI usage/runtime
  errors remain exit 2 and non-printable-result/repeat-mismatch errors remain
  exit 3.

## 3. Generator, build, and Makefile integration

`v3/seed/ssa2c.lua` keeps its M0b C/meta interface and adds deterministic
program binary emission using the same compiled/verified IR data:

```sh
luajit v3/seed/ssa2c.lua <guest.lua> <out.c> [--meta <out.txt>] [--prog <out.vmprog>]
luajit v3/seed/ssa2c.lua <guest.lua> <out.vmprog> [--meta <out.txt>]
luajit v3/seed/ssa2c.lua <guest.lua> --prog <out.vmprog> [--meta <out.txt>]
```

Output paths ending in `.vmprog` or `.lj3vm` select binary-only output;
`--prog <path>` can be added to a normal C generation run to emit both.  All
outputs are written atomically via temp files; on failure all requested final
and temp outputs are removed.  C emission remains byte-identical to M0b for
the same guest (primary guest C SHA-256 unchanged).

`v3/scripts/seed_build.sh` adds optional `SEED_PROG=<path>` (passed to the
generator as `--prog`, removed with the other outputs on failed builds).
`v3/seed/Makefile` adds optional `PROG=<path>` to the regeneration recipe;
default `make`/`REGEN=0` behavior is unchanged.  `SEED_REGEN=0` remains the
C-only build path (it compiles existing generated C without host LuaJIT and
produces the same ELF; a program file is not required for that build path).

## 4. Tests and checks

- `v3/seed/test_m0c_loader.sh`: standalone M0c loader test entrypoint
  (requires built host LuaJIT only as build-time generator/oracle and built
  `lj3_seed`; optional `SEED_ALT_BIN`/`SEED_ASAN_BIN`).  Covers deterministic
  program bytes (binary-only vs C+`--prog`, repeated runs, copied input path,
  magic), default/alternate/custom multi-return/closure loaded vectors vs
  stock and compiled-in, `--dump-ir`/stats/stress/repeat parity, clean-env
  isolated loaded run, 34 malformed/truncated/corrupt/unknown/out-of-range
  rejection cases (exit 2, no stdout/crash), and optional ASan/UBSan/LSan
  loaded execution + malformed rejection.
- `v3/seed/vmprog_test_tool.lua`: build-time test mutation helper (host LuaJIT
  only; never linked into the seed) that applies deterministic field
  mutations and refreshes CRC for deeper validation tests.
- `v3/scripts/seed_check.sh` (updated; 35 PASS groups including optional
  `SEED_CHECK_ASAN=1`): retains all M0b checks (default compiled-in vectors,
  stress/repeat, alt/custom guests, depth limit, CLI negatives, ELF/linkage/
  symbols/strings/clean-env/strace audit, C-only/repro/failure cleanup),
  adds `SEED_PROG`/Makefile `PROG` emission checks, same-binary compiled-in
  vs loaded program comparisons for simple/multi-return/closure/depth custom
  guests, loaded strace audit, source-audit inclusion of the loader, the
  dedicated M0c loader script (default + alt + custom + malformed), and ASan/
  UBSan/LSan loader vectors/stress/malformed rejection.

## 5. Validation record

Validated on the mandated remote Docker builder in exclusive workspace
`luajit3_seed_m0c` (worktree synced with `--clean` and excludes `.git`,
`*.o`, `src/luajit`, `*.a`; numeric `.relver` written from HEAD epoch; host
LuaJIT `2.1.1798340170` built cleanly with `make clean && make -j8`):

- Candidate tree at `127efe4` (implementation commits `dc8374f`,`e941b0d`;
  base `b7f064a`), full `SEED_CHECK_ASAN=1 bash v3/scripts/seed_check.sh`
  exited `CHECK_RC=0`, 35 `PASS` groups, 0 `FAIL`, ending
  `PASS: all seed M0b/M0c checks passed`; `bash v3/scripts/doc_check.sh`
  exited 0 (`doc_check: failures=0`).  Logs captured during validation were
  fetched to `/workspace/luajit3/coord/seed_m0c_check.log`,
  `/workspace/luajit3/coord/seed_m0c_host_build.log`,
  `/workspace/luajit3/coord/seed_m0c_evidence.txt`, and
  `/workspace/luajit3/coord/seed_m0c_doc_check.log`; the remote workspace
  `luajit3_seed_m0c` was re-synced clean for final docs-only doc_check
  (`seed_m0c_doc_check_final.log`).
- Default generated C is unchanged from M0b: 13,046 bytes SHA-256
  `6c301830daca998dfd68dda21c22548cf88a8b55a42ccdeec24de4c877aec2f5`.
- Default generated program file: 6,598 bytes SHA-256
  `7c724c5a1df00f4766833d4b2be4a067afc65e9b819153358066f204802a1fef`;
  alternate guest program: 3,509 bytes SHA-256
  `a1f428e75f1787ef77b48ecaa0a59c8d346369b4033a14ef97493ef7d6776b94`.
  Program bytes are deterministic across repeated runs, copied input paths,
  epochs, and C+`--prog` vs binary-only generation.
- Standalone `v3/seed/lj3_seed` (deterministic rebuild): 78,560 bytes SHA-256
  `b52745c0284e449cdb4ac1fde03d3ca7c8a919a20d050650fc77db297c15a95e`;
  ELF 64-bit x86-64 PIE; `ldd` libc only; no forbidden NEEDED/RPATH/RUNPATH,
  host LuaJIT symbols/strings, spawn/dlopen imports, or repo paths; isolated
  `env -i` and strace loaded/default runs match stock with only the expected
  program-file open for `--program`.
- ASan/UBSan/LSan standalone ELF `v3/seed/lj3_seed_asan`: 1,157,544 bytes
  SHA-256 `4300d901be71ba03ab4a3836cf23fce2c9b375dedd98677c1c3407dd13e5da9c`;
  loaded vectors/stress/repeat and malformed rejection clean (no sanitizer/
  leak diagnostics; malformed cases exit 2 without executing).

## 6. Honest limits and non-goals

- M0c is an opt-in **external `VmProgram` file loader** for the narrow M0b
  seed IR subset; it is not an official LuaJIT bytecode loader/VM, not a
  self-hosted bootstrap fixed point, not `dasc` removal, and not a general
  untrusted-code sandbox.  The loader validates the documented schema and
  invariants before execution, but the guest subset/kernel runtime limits and
  x86-64 Linux validation scope remain exactly those of M0b (narrow IR subset,
  no tail calls/TCO/numeric for/varargs/globals/bitwise/POW/IDIV, CONCAT
  strings-only, 256-frame cap, stop-the-world GC without incremental/write
  barrier/weak/finalizer, kernel OOM/type errors process-fatal exit 2).
- The default M0b compiled-in route is preserved and is not removed or
  regressed; `--program` is opt-in.  Loading a file still requires the
  build-time host LuaJIT generator/oracle to have produced the program; no
  host-independent bootstrap exists.
- Loader-owned program metadata uses libc allocation and is intentionally not
  tracked in kernel GC stats (kernel `KVal`/GC accounting is unchanged and
  zero-live after runs); malformed program files are rejected before kernel
  state allocation.  The loader is bounds/limit/invariant hardened, not a
  cryptographic authentication format: CRC-32 detects accidental corruption,
  not a maliciously crafted valid program with different semantics.
- Validation is on x86-64 Linux with the remote system C compiler; other
  architectures/platforms and cross-compilation were not tested.  Program
  binary determinism is demonstrated for the checked generator/toolchain;
  compiler version changes may change ELF bytes but not the canonical program
  format.
- **Relationship to the historical M0b verifier**: `v3/seed/verify_m0b/verify_m0b.sh`
  is scoped to the frozen M0b candidate snapshot and checks the M0b proof's
  binary hash `b45403e3…`; it is not an acceptance harness for the M0c tree.
  M0c links the optional loader into the default `lj3_seed` (same generated C
  `6c301830…`, new ELF `b52745c0…`) and is verified independently by
  `v3/seed/verify_m0c/verify_m0c.sh` (244 checks).  Running the historical
  M0b harness on the M0c tree is expected to report the M0b binary-hash
  mismatch, and its snapshot-hygiene checks also require a clean sync without
  prior `generated_guest.c`/`lj3_seed` build residue.
