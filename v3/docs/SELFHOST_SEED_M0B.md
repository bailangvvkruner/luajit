# Selfhost standalone seed M0b: generic VM engine + guest data (`v3/seed`, `v3/kernel`)

This milestone extends M0a (`e6e9477`, `SELFHOST_SEED_M0.md`) by replacing
the M0a **guest-specialized generated CFG** with a **generic standalone C VM
engine** compiled once, driven by immutable serialized guest IR/bytecode data.
Changing the guest source changes only generated data tables (and, for a
different entry signature, guest source itself); the engine and CLI source
remain unchanged.  The runtime is a standalone libc-only ELF and never loads
or invokes host LuaJIT or any child process.

## 1. Standalone boundary (build-time vs runtime)

Build time (host repo LuaJIT only):

```text
v3/seed/guest.lua or any subset guest source
  -> host LuaJIT: v3/seed/ssa2c.lua
       loads v3/selfhost/opcodes.lua, compiler.lua, ir.lua
       compiles guest source, runs ir.verify, enforces the M0b subset
       emits: deterministic data-only generated_guest.c (+ optional --meta)
  -> system C compiler (cc -std=c99 -O2 ...):
       generated_guest.c + v3/seed/vm_engine.c + v3/seed/seed_main.c
       + v3/kernel/{kstate,kstr,ktab,kops,kfunc}.c
  -> v3/seed/lj3_seed (ELF, libc only)
```

Runtime (`lj3_seed`) contains no host LuaJIT headers, code, or symbols, no
`lua_*`/`lj_*` host symbols, no `dlopen`/`fork`/`exec*`/`system`/`popen`,
no LuaJIT library dependency, and no repository paths.  `SEED_REGEN=0`
builds directly from an already generated `generated_guest.c` with no host
LuaJIT present (the build script does not invoke the generator in that mode).
`generated_guest.c` is data only: `VmProgram`/proto/block/instr/phi/const/
string/child-id/closure-source tables and the single `lj3_seed_program`
definition; it contains no guest-specific C labels, `goto` dispatch, printf,
host headers, paths, or timestamps.

## 2. Serialized guest data schema (`v3/seed/vm_guest.h`)

`VM_PROGRAM_VERSION = 1`.  All tables are flat, read-only C arrays with
zero-based C offsets; SSA value/constant ids in the source IR remain
one-based (value 0/constant 0 are unused/first slots accordingly as in the
compiler output).  Missing operands use `VM_NO_INDEX = 0xffffffffu`.

`VmProgram` contains:

- `protos`: per-function metadata (`nparams`, `nvalues`, `nconst`,
  `nblocks`, `nupvals`, offsets/counts into consts, params, blocks,
  closure child ids, plus `entry` and `version`).
- `consts`: immutable scalar constants (nil/boolean/number/string); strings
  live in one `strdata` byte array with offset/length slices.
- `blocks`: PHI slice offset/count, instruction slice offset/count, and
  terminator index.
- `instrs`: `VmInstr` records carrying generic `VmOp` enum (mirrors
  `v3/selfhost/opcodes.lua`), destination, typed operands, slice offsets
  for call args / closure sources, tuple index, and source line metadata.
- `phis`/`phiargs`: destination plus predecessor block -> value edges for
  parallel-copy PHI placement.
- `terms`: JMP/BR/RETURN generic terminators with target/condition/block
  indices, return value slice and optional multi-return tuple value, plus
  source line metadata.
- `params`, `callargs`, `retvals`, `closuresrcs`, `childids`: shared flat
  slices referenced by offsets.

`ssa2c.lua --help` documents the interface:

```sh
luajit v3/seed/ssa2c.lua <guest.lua> <out.c> [--meta <out.txt>]
```

Metadata is a deterministic text summary (`program version entry protos
blocks instrs phis phiargs terms consts params callargs retvals srcs
strdata childids max_phis`, per-proto counts).  The primary guest emits
13046 bytes of generated data and metadata:
`protos=6 blocks=29 instrs=85 phis=7 phiargs=15 terms=29 consts=21 params=9
callargs=14 retvals=12 srcs=3 strdata=30 childids=5 max_phis=2`.

## 3. Generic engine (`v3/seed/vm_engine.{h,c}`)

The engine is one generic dispatch loop (`switch (ins->op)` and
`switch (term->op)`) with no guest-specific branches or generated control
flow.  It supports multiple guest protos, closures with upvalues, recursive
and non-tail calls, explicit call frames, and 0/1/2+ return values.

### Frames, values, roots

- Each active guest call has an explicit `GuestFrame` on a heap stack
  (`LJ3_VM_MAX_FRAMES = 256`), with its own `KFrame` root covering
  `slots[nvalues + 1]` (slot 0 is the callee closure; slots 1..nvalues are
  args/locals/PHI values/instruction destinations/temporaries).
- The constant pool is loaded once into a separate `KFrame` root, so every
  string/constant is rooted for the lifetime of the run.
- A frame's caller index, return destination, and return mode are stored in
  the frame, not in ambient state.  Frames are linked from
  `ks->frame` (newest at the bottom/head) so kernel GC marks every active
  guest frame, including suspended callers during recursion.
- Kernel allocation ops use temporary root scopes (`k_roots_mark`/
  `k_roots_push`/`k_roots_set`/`k_roots_pop`) for operands across
  allocation (e.g. string concatenation).  Within the engine, no GC can run
  between storing a result into a frame slot and the next allocation, so
  table/cell/closure stores need no write barrier; every object is made
  reachable before the next allocation point.  Call arguments and return
  values are copied between rooted frames before the callee frame is
  popped.
- Recursion above the frame limit returns a clean `VmError`
  (`guest call depth exceeded`), unwinding all frames/roots; the CLI exits
  non-zero.

### Calls, returns, PHIs

- `CALL0` discards results; `CALL1` takes the first result (or nil if the
  callee returned zero values); `CALLM` materializes all results into a
  heap `KTuple` referenced by a frame slot.  `TUPLEGET` extracts indexed
  values from a tuple (for multi-assignment/expansion).
- `RETURN` routes fixed `retvals` and/or an optional `multi` tuple:
  `VM_RET_DISCARD`, `VM_RET_FIRST`, or `VM_RET_TUPLE`.  Return counts of 0,
  1, and 2+ are all represented; the top-level entry returns a tuple for
  multi-return.  The primary guest exercises zero-return helper calls,
  1-value calls, 2-value returns expanded both as fixed+multi and as caller
  `CALLM`/`TUPLEGET`, and 3-value top-level/call results.
- Block entry executes PHIs with a parallel-copy snapshot (all source
  values read before any destination write) using the predecessor block id,
  so loops/merges with swap/cycle PHIs are correct.

### Supported generic IR subset

Implemented in the engine and emitted by the generator:

- arithmetic/compare/boolean: `ADD SUB MUL DIV MOD`, `EQ NE LT LE GT GE`,
  `UNM NOT`; `CONCAT` on strings; `LEN` (dense table prefix / string);
- tables/strings: `NEWTABLE`, `GETTABLE`, `SETTABLE` (string and positive
  integer keys; internal numeric keys use `KVal` number representation);
  read-only constants (nil/bool/number/string);
- control: `JMP`, `BR`, PHIs (parallel-copy), arbitrary CFG loops/ifs;
- closures/upvalues: `CELLNEW GET CELLSET`, `GETUPVAL SETUPVAL`, `CLOSURE`
  with captured local cells (kind 0) and forwarded parent upvalues (kind 1);
- calls/returns: `CALL0 CALL1 CALLM TUPLEGET`, `RETURN` fixed/multi/zero;
- terminator/error handling with deterministic `VmError` messages and
  `VmStats` counters (`vm_calls`, `vm_returns`, `vm_zero_returns`,
  `vm_multi_returns`, `vm_max_return_values`, `vm_max_depth`, `vm_phi_exec`,
  etc.).

Explicitly rejected by the generator (clean diagnostic, no data output):
`POW TONUM FORCMP` (numeric `for`), `VARARG1 VARARGM VARGT`, `GETGLOBAL
SETGLOBAL`, `SETLISTM` (table constructor multi-expansion), `IDIV` and
bitwise ops (`BAND BOR BXOR SHL SHR SAR BNOT`), and `TAILCALL`.  The
generator also rejects malformed IR/operands, unknown opcodes, wrong entry
arity (`guest` must return one non-vararg, upvalue-free function with exactly
one parameter), top-level side effects, multiple top-level protos, non-function
chunk results, and empty/unreadable source.  It removes stale C/meta/tmp
outputs on failure and prints only `ssa2c: error: ...` (no traceback).

## 4. Kernel additions (`v3/kernel`)

`kabi.h`/`kinternal.h` add GC heap tags/kinds `K_TAG_FUNC=6`,
`K_TAG_CELL=7`, `K_TAG_TUPLE=8` with `KFunc` (proto id + upvalue cell array),
`KCell` (mutable captured slot), and `KTuple` (immutable return/expansion
tuple).  New `v3/kernel/kfunc.c` allocates all three through `k_obj_alloc`
(so GC stress and OOM accounting apply), validates inputs, and exposes
`k_cell_new/get/set`, `k_func_new/proto/nupvals/upval_cell`, and
`k_tuple_new/count/get`.  `kstate.c` marks/drains all three object kinds and
marks values of all new tags; `kops.c` gives identity equality for
functions/cells/tuples.  Cells/functions/tuples participate in the existing
stop-the-world mark-sweep GC, stress collections, and live-object/byte
accounting; kernel OOM remains a documented fatal path (`k_panic`, exit 2)
while VM-level errors return cleanly.  ASan/UBSan/LSan runs report no leaks
and no root/state leaks after guest return (`root_frames=0`, `temp_roots=0`,
`live_objects=0`, `live_bytes=0`).

## 5. Guests and CLI

- Primary guest `v3/seed/guest.lua`: loops, if/elseif, PHIs, tables with
  integer/string keys, string concat/len/eq, multiple local functions via
  closures/cells/upvalues, recursive `rec`, zero-return `store`, 1-value
  functions, 2-value `pair`/`rec`, 3-value `tri` (fixed + multi expansion),
  `CALLM`/`TUPLEGET`, bounded recursion depth dependent on `n`.  Its result
  matches stock `src/luajit -joff` on all vectors tested.
- Alternate guest `v3/seed/guest_alt.lua`: different proto/block/data counts
  (`protos=4 blocks=13 instrs=44 ... srcs=3 strdata=21 childids=3`) built with
  the same `vm_engine.c`/`seed_main.c`, proving genericity and a distinct
  data-only generated C/binary.
- Custom check guests under `seed_check.sh`: simple no-call guest,
  0/2/3-return scalar guest, nested-closure/mutable-upvalue guest, and
  recursive depth-limit guest.

CLI (`v3/seed/lj3_seed`):

```text
lj3_seed [--stress] [--repeat N] [--gc-stats] [--dump-ir] <n>
lj3_seed --help | -h
```

- `n` is one strict decimal number accepted by `strtod` (no nan/inf/hex/
  overflow/trailing junk); `--repeat N` is 1..1000000 (with `--stress` and
  no explicit repeat, default 16); options may appear before/after/in any
  order relative to `n`.
- Guest entry is invoked with 1 numeric argument.  It may return 0, 1, or
  2+ printable scalar values (nil/boolean/number/string); the CLI prints them
  space-separated with tabs on one line (zero returns print an empty line),
  matching Lua `print` for these scalars.  Non-scalar results (table/
  function/cell/tuple) are rejected cleanly (exit 3, stderr diagnostic, no
  stdout).  Output for repeats is compared byte-for-byte; mismatch exits 3.
- `--stress` enables kernel GC stress; `--gc-stats` prints combined kernel
  and VM stats to stderr (never stdout), including zero live/root counts.
  After each run under stress/repeat/gc-stats, `k_gc_collect` is forced and
  any nonzero `live_objects`/`live_bytes` is an error.
- `--dump-ir` prints a deterministic dump of the serialized program
  (version/entry/counts, protos, blocks, PHIs/edges, instructions with
  opcode/operands/line, terminators, constants, call/return/closure slices)
  without running the guest.  `--help`/`-h` print usage to stdout.

## 6. Build and check scripts

- `v3/seed/Makefile`: `GEN=generated_guest.c`, `GUEST ?= guest.lua`,
  `REGEN ?= 1`; default target builds `lj3_seed` from generated data +
  `vm_engine.c` + `seed_main.c` + kernel C with system CC; `make GUEST=...`
  regenerates via host LuaJIT; `REGEN=0` skips generation; `clean` removes
  both M0a/M0b generated names and binaries.
- `v3/scripts/seed_build.sh`: supports `SEED_GUEST`, `SEED_GEN` (default
  `v3/seed/generated_guest.c`), `SEED_GEN_SCRIPT`, `SEED_META`,
  `SEED_REGEN`, `SEED_ASAN`, `SEED_BIN`, plus timeouts; runs generator with
  `LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH`, deletes target binary/gen/meta before
  builds, and cleans stale artifacts on failure.  Default builds standalone
  `v3/seed/lj3_seed`; `SEED_REGEN=0` is the C-only build path.
- `v3/scripts/seed_check.sh`: full M0b validation (~34 PASS groups) covering
  generator determinism/path independence/metadata/13 negative inputs and
  stale-output cleanup; deterministic build/rebuild; C-only build with
  nonexistent host; temp-path vs Makefile byte-identical ELF; failure cleanup;
  ELF/linkage/strings/symbol audit; clean-env run and strace no external
  interpreter/network/repo opens; source audit; differential vectors against
  stock `-joff` and JIT==`-joff`; deterministic stdout/stats/root checks;
  `--dump-ir`; stress/repeat; alternate/simple/multi-return/nested-closure
  custom guests; recursion depth limit; CLI negative/valid forms; optional
  `SEED_CHECK_ASAN=1` ASan+UBSan/LSan vectors+stress+repeat+alternate guest.
- M0a reference: the old guest-specialized files are archived under
  `v3/seed/m0a_legacy/` with a README; `v3/seed/verify/` (verifier-owned)
  and `v3/docs/SELFHOST_SEED_M0_PROOF.md` are unchanged and remain the M0a
  independent-verification record for base commit `e6e9477`.  M0b is the new
  default seed route.

## 7. Validation record (remote workspace `luajit3_seed_m0b`)

All builds/runs were on the remote build host through the mandated
`owbuild.py` workflow (no local compile/test), syncing the worktree with
excludes `.git`, `*.o`, `src/luajit`, `*.a`.  Final implementation snapshot
validated at commit `2793a38` (base `e6e9477`), with `.relver` written from
HEAD epoch inside the container (host built cleanly: `make clean && make -j8`,
LuaJIT 2.1.1798317246, zero warnings):

- Primary generated data: SHA-256
  `6c301830daca998dfd68dda21c22548cf88a8b55a42ccdeec24de4c877aec2f5`,
  13046 bytes; deterministic metadata as listed above.
- Standalone deterministic rebuild: SHA-256
  `b45403e345393c9b921d39c9908733af37058c0f43b5d73d320e167a6275182f`,
  65536 bytes; ELF 64-bit x86-64 PIE; `ldd` libc only (`libc.so.6`); no
  forbidden NEEDED/RPATH; undefined symbols only libc; no host LuaJIT/
  `lua_*`/`lj_*` or spawn/dlopen imports; `strings` bad-pattern count 0.
- Differential vectors vs stock `src/luajit -joff` all matched:
  `0 1 2 3 5 10 17 50 100 257 -1 -7 1000 0.5 3.5` (e.g. n=17 -> 3224,
  n=1000 -> 7174068, n=3.5 -> 265); stock JIT == `-joff` on key vectors.
- Normal `--gc-stats 17`: stdout `3224`; stats include
  `alloc_objects=175 free_objects=175 live_objects=0 live_bytes=0
  gc_collections=1 root_frames=0 temp_roots=0 vm_frames_pushed=170
  vm_calls=169 vm_returns=170 vm_instrs=1495 vm_phi_exec=123
  vm_return_values=271 vm_zero_returns=34 vm_multi_returns=118
  vm_max_return_values=3 vm_max_depth=7`.
- Stress `--stress --gc-stats 17`: stdout `3224`; `gc_stress=1`,
  `alloc_objects=2800 free_objects=2800 live_objects=0 live_bytes=0
  gc_collections=2816 root_frames=0 temp_roots=0 vm_frames_pushed=2720
  vm_calls=2704 vm_returns=2720 vm_instrs=23920 vm_phi_exec=1968
  vm_return_values=4336 vm_zero_returns=544 vm_multi_returns=1888
  vm_max_return_values=3 vm_max_depth=7`.
- Alternate guest: generated data SHA-256
  `81060a826972ba519b61af611979039e2aa054006b0bfd5748aef3ebb81634a8`,
  binary SHA-256 `e23509c00ffa37f49d9ada6fa599552ff8c3934d68b6e68dcd2a49a9bd307c06`
  (61432 bytes), all vectors/stress matched stock with live=0.
- Generator negatives: 13 categories rejected cleanly with non-zero, no
  traceback, no stale output `.c`/meta/tmp (syntax error, numeric `for`/
  TONUM, `pow`, `idiv`, global, table list expansion, tailcall, wrong entry
  arity, vararg entry, top-level side effect, multiple top-level protos,
  non-function result, empty source); missing source/argc/output directory
  also rejected; `--help` works.
- GC stress n=0,1,17,50 matched stock with forced collections and live=0/
  roots=0; repeat n=33 x4 and n=1000 x2 matched and live=0.
- Custom simple, multi-return (0/2/3 scalar results), nested-closure/mutable
  upvalue, and depth-limit (n=10 matches; n=300 clean depth error) guests
  passed; CLI invalid forms (no args, non-numeric, nan/inf/overflow/hex,
  extra args, unknown/missing/bad repeat, missing n, dump-ir conflicts)
  rejected non-zero with stderr/no stdout.
- `SEED_CHECK_ASAN=1` standalone ASan+UBSan/LSan build
  (`lj3_seed_asan`, SHA-256
  `399bc78ae64642fa7f2fee03c41e8227053bd009632797f891beadf061c70c58`,
  754512 bytes) passed vectors, stress, repeat, and alternate guest clean;
  full check exited `CHECK_RC=0` with all 34 PASS groups and `all seed M0b
  checks passed`.
- Extra ad-hoc probes: a repeat/and-or/table/string guest matched stock for
  n = -2,0,1,2,3,5,10,17,100 and stress n=17 with live=0; the archived M0a
  README command generated 4465 bytes, compiled clean, and matched the old
  stock guest (n=17 -> 429).

## 8. Honest limits and non-goals

- M0b is a **generic IR/bytecode data VM** for this seed subset, not the
  official LuaJIT bytecode format/VM and not a full selfhost pure-Lua
  runtime.  It relies on the host LuaJIT **at build time only** to run the
  selfhost compiler/IR verifier/generator and (for checks) as the stock
  oracle; the generated seed runtime does not contain or invoke it.
- No tail calls/TCO (`TAILCALL` rejected), no numeric `for`/`TONUM`/`POW`/
  integer division/bitwise ops, no varargs, no globals/host libraries, no
  table-list multiple expansion (`SETLISTM`), no table/function iteration or
  metatables; table semantics are the kernel's string/positive-integer-key
  map with dense-prefix `#` (same as M0a).  Guest entry contract is one
  parameter returning a printable scalar (or multiple scalars for CLI print);
  recursion is capped at 256 guest frames.
- Kernel type/argument errors and allocation OOM are process-fatal via
  `k_panic`/exit 2 (consistent with the M0a kernel boundary), not resumable
  Lua exceptions; VM-level frame/entry/version/result errors return clean
  diagnostics.  GC is stop-the-world mark-sweep with stress remaps; there is
  no incremental GC, weak table, or finalizer support.  No write barrier is
  needed because the engine performs no allocation between a store and the
  next root/slot write (documented in `vm_engine.c`); adding such an
  allocation would require a barrier.
- Validation is on x86-64 Linux with the remote system C compiler; other
  architectures/platforms and cross-compilation were not tested.  Generated
  C/ELF determinism is demonstrated for the checked toolchain/flags; compiler
  version changes may naturally change binary bytes.
