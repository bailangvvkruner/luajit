# Selfhost standalone seed M0a (`v3/seed`, `v3/kernel`)

Status: M0a demonstration vertical slice toward LuaJIT v3 / #1092. It builds a
real standalone ELF executable that executes a guest function generated from
guest source/SSA at build time, using an owned minimal kernel runtime with
explicit allocation accounting, root frames/scopes and mark-sweep GC. It is
not a complete selfhost VM, not an official-bytecode interpreter, and not a
bootstrap fixed point.

## 1. Standalone boundary (build-time vs runtime)

```text
v3/seed/guest.lua
        |
        | build time only: host repo LuaJIT runs v3/seed/ssa2c.lua
        | (loads pure-Lua v3/selfhost/{opcodes,compiler,ir}.lua)
        v
SSA IR (verified) --> v3/seed/ssa2c.lua --> v3/seed/generated_seed.c
                                                    |
v3/kernel/*.c + v3/seed/seed_main.c ----------------+--> system C compiler/linker
                                                             |
                                                             v
                                                    v3/seed/lj3_seed (ELF)
```

- **Build-time only**: host LuaJIT (`src/luajit`, built from the same tree)
  runs `ssa2c.lua` to compile/verify the guest and generate
  `generated_seed.c`. The same host LuaJIT `-joff` also runs `guest_ref.lua`
  as the differential oracle. Host LuaJIT is never linked into the seed.
- **Runtime**: `lj3_seed` contains only `v3/kernel/*.c`,
  `generated_seed.c` and `seed_main.c`, compiled directly by the system C
  compiler. It links only libc, has no `src/*.o`/`libluajit`/`liblua`, no
  `lua_*`/`luaL_*`/`lj_vm_*`/`lj_parse_*` runtime symbols, no process-spawn or
  dlopen imports, and reads no files/network. It runs from an empty temp
  directory under `env -i PATH=/nonexistent LD_LIBRARY_PATH=`.
- **No prebuilt generated artifact is relied on**: `generated_seed.c` is not
  committed. The documented build script always regenerates it by default;
  `SEED_REGEN=0` is a C-only convenience for an already-generated C file.
  The Makefile's default rule also regenerates it via host LuaJIT when guest
  or generator inputs are newer. Failed generation/rebuild removes stale
  generated C and target binaries.

## 2. Files

| File | Role |
|---|---|
| `v3/kernel/kabi.h` | Explicit kernel ABI: opaque `KState`, `KVal` tags (nil/false/true/number/string/table), root frames, temp root scopes, stats, raw string/table/numeric operation declarations. No LuaJIT headers. |
| `v3/kernel/kinternal.h` | Kernel-internal object layouts (`KObj`, `KStr`, `KTab`, `KState`), raw allocator/GC/string helpers. |
| `v3/kernel/kstate.c` | Heap wrapper + byte accounting, deterministic OOM exit, mark-sweep GC, explicit root frames/temp root stack, adaptive/stress GC modes, stats, state teardown. |
| `v3/kernel/kstr.c` | Immutable copied byte strings with 32-bit FNV-1a hash, length/equality/concat allocation. |
| `v3/kernel/ktab.c` | Raw tables: dense positive-integer array part, open-addressed string-key hash part, get/set. |
| `v3/kernel/kops.c` | Raw arithmetic/comparison/truthiness/length/concat operations over `KVal`. |
| `v3/seed/guest.lua` | Guest function source: numeric while/if/modulo loop + one temporary table and strings per iteration + array/string-key table stores + lengths/equality. Returns one number. |
| `v3/seed/guest_ref.lua` | Stock LuaJIT `-joff` runner for differential checks (`guest_ref.lua <guest.lua> <n>`). |
| `v3/seed/ssa2c.lua` | Build-time generator: runs the pure-Lua selfhost compiler + IR verifier, checks the M0a subset, emits deterministic C. |
| `v3/seed/seed_main.c` | Standalone CLI: safe decimal parse, `--stress`/`--repeat`/`--gc-stats`, root/lifetime assertions, deterministic stdout. |
| `v3/seed/Makefile` | Low-level standalone C build; optional generation rule; never touches `src/`. |
| `v3/scripts/seed_build.sh` | Regenerate-with-host-LuaJIT-then-C build wrapper; ASan/C-only modes; stale-output cleanup. |
| `v3/scripts/seed_check.sh` | Differential vectors, stress, linkage/clean-env audit, generator negative tests, determinism, optional ASan/UBSan. |
| `v3/docs/SELFHOST_SEED_M0.md` | This document. |

## 3. Owned kernel runtime, allocation, GC and roots

- **Values**: `KVal` is a tagged union for nil, false, true, IEEE-754 binary64
  number, string pointer and table pointer. No LuaJIT `TValue`/`GCobj` or GC
  API is used.
- **Allocator**: kernel objects and table payload buffers go through
  `k_raw_alloc`/`k_raw_realloc`/`k_raw_free` wrappers around libc
  `malloc`/`realloc`/`free`. The state tracks live/peak bytes, live/freed
  object counts and heap call counts. OOM/unsupported operations fail
  deterministically via `k_panic` (stderr diagnostic, exit 2).
- **Objects**: all `KStr`/`KTab` objects are linked in `KState.objects`.
  Strings are immutable copied bytes with explicit length (embedded NUL bytes
  are supported by length-aware operations). Tables have a dense array part
  for positive integer keys `1..16777216` and a power-of-two open-addressed
  hash part for string keys; values/keys include tables/strings and are
  traced by GC. Table length is the contiguous prefix from index 1.
- **GC**: stop-the-world mark-sweep. Marking uses an explicit gray worklist
  (no recursive C marking), marks every slot of every active `KFrame`, then
  all temporary roots, then drains string/table children (including table
  cycles). Sweep unlinks/frees unreachable objects and frees table payloads.
- **Roots**: two explicit mechanisms:
  1. `KFrame`: caller-supplied slot array (generated guest uses a stack array
     of `nvalues+1` `KVal` slots for constants, parameters and all SSA values)
     linked into `KState.frame`; all slots are initialized to nil on entry and
     every GC scans all slots of all frames.
  2. Temporary root scope: `k_roots_mark/push/set/pop` fixed stack
     (`K_MAX_TEMP_ROOTS=256`) used for ephemeral operands around allocation
     (e.g. `k_concat` roots both strings across the string allocation and
     roots the new result before popping the scope).
- **Safepoint and barriers**: GC runs only at object-allocation entry
  (`k_obj_alloc` -> `k_gc_maybe`) and at explicit `k_gc_collect`. No GC can
  occur between a generated kernel op returning a new object and storing it
  in its rooted SSA slot; table array/hash growth uses raw realloc without GC.
  Therefore no incremental write barrier/remembered set is required in this
  stop-the-world design. Normal mode starts with a 32 KiB threshold and grows
  it adaptively after each collection; `--stress`/GC stress mode collects
  before every object allocation after the first live object.
- **Teardown**: `k_state_free` frees all remaining objects/payloads and
  buffers. `--stress` additionally asserts after each guest call that a fresh
  collection leaves `live_objects=0` and `live_bytes=0`.

## 4. Guest subset and build-time generator

`v3/seed/guest.lua` must be a chunk returning exactly one non-vararg,
upvalue-free function taking one parameter and returning exactly one value.
The committed guest computes a checksum with a `while` loop, `if` branches,
`%`/arithmetic/comparisons, a fresh temporary table per iteration, string
concatenation, string-key and array-key table stores/reads, `#` on strings and
the table, and string equality.

`ssa2c.lua` loads `v3/selfhost/opcodes.lua`, `compiler.lua` and `ir.lua`,
compiles the guest to CFG-SSA IR, runs `ir.verify` and rejects unsupported
input cleanly. Supported SSA operations emitted to C:

- Binary: `ADD`, `SUB`, `MUL`, `DIV`, `MOD`, `CONCAT`, `EQ`, `NE`, `LT`,
  `LE`, `GT`, `GE`.
- Unary: `UNM`, `NOT`, `LEN`.
- Tables: `NEWTABLE`, `GETTABLE`, `SETTABLE`.
- Control flow: `JMP`, `BR`, `RETURN` (one value, no multi-return) plus PHIs
  applied as parallel copies on CFG edges. This covers `if`, `while`,
  short-circuit `and`/`or` and other branch/loop CFGs that lower to these ops.
- Constants: nil, boolean, number (exact IEEE-754 bits emitted via
  `k_num_bits(UINT64_C(...))`), string (byte arrays with explicit length).

Deliberately rejected by the generator with a non-zero exit and
`ssa2c: error: ...` diagnostic (no Lua traceback, no stale output): calls/method
calls, globals, varargs, upvalues/closures/cells, nested functions,
multiple returns, numeric/generic `for` (lowers to `TONUM`/`FORCMP`),
`POW`/`IDIV`/bitwise ops, table-list multi-expansion, malformed syntax or
missing input.

Runtime semantics are intentionally a subset; unsupported runtime operands
fail via kernel panic (exit 2) rather than silently mismatching Lua:

- Numeric: binary64 `+ - * /`, floor-modulo for finite integer-valued
  operands in +/-2^53 with non-zero divisor, numeric ordered comparisons.
- Equality: nil/boolean/number/string-content/table-identity.
- Concatenation: string operands only (no number-to-string coercion).
- Tables: raw get/set/length only; string keys and positive integer keys
  1..16777216; no metatables/`__index`, sparse length is the prefix from 1,
  nil stores clear values (hash entries are not compacted until table GC).

Generated C is deterministic: constants/bytes/blocks appear in fixed IR order,
no absolute paths, timestamps, `__DATE__`/`__TIME__` or host-specific format
calls are emitted. It initializes all constants into rooted slots, enters one
root frame, transfers the parameter, then executes CFG labels with `goto` and
direct kernel calls; PHI edges copy sources to `phi_tmp` before writing
destinations. It leaves the root frame before returning the one result.

## 5. CLI

```text
lj3_seed [--stress] [--repeat N] [--gc-stats] <n>
```

- `<n>` is validated by a strict decimal syntax scanner then `strtod`; only
  finite values are accepted. NaN/Inf/hex/whitespace/trailing garbage and bad
  options/repeat counts/extras are rejected with exit 2, a stderr diagnostic
  and no stdout.
- Normal run executes the guest once and prints one result line with C
  `%.14g` (matching stock LuaJIT for the documented integer/simple-decimal
  result vectors, including large results such as n=100000).
- `--stress` sets GC-stress mode and repeats 16 times (or `--repeat N`);
  after each call it collects and fails (exit 3) if live objects/bytes remain
  or repeat results differ. Output remains the single result line.
- `--gc-stats` prints one `lj3_seed: stats ...` line to stderr (stdout stays
  result-only).

## 6. Build and run

Prerequisite: host LuaJIT built from this tree (`make -j8` creates
`src/luajit`). It is used only for build-time generation and the stock `-joff`
oracle.

```sh
# Build standalone seed: host generator -> generated_seed.c -> system CC only
bash v3/scripts/seed_build.sh
./v3/seed/lj3_seed 17
./v3/seed/lj3_seed --stress --gc-stats 17

# Full differential + standalone linkage + GC stress + optional ASan/UBSan
SEED_CHECK_ASAN=1 bash v3/scripts/seed_check.sh

# Low-level Makefile route (regenerates C via host LuaJIT, then CC)
make -C v3/seed clean && make -C v3/seed

# C-only build from an already generated generated_seed.c
SEED_REGEN=0 bash v3/scripts/seed_build.sh

# ASan/UBSan standalone seed binary (v3/seed/lj3_seed_asan)
SEED_ASAN=1 SEED_REGEN=0 bash v3/scripts/seed_build.sh
```

`LUAJIT=...`, `CC=...`, `SEED_BIN=...` override paths; no script hardcodes a
particular container or repository path. All commands use `set -eu` and
timeouts in the build/check scripts.

## 7. Validation results (remote workspace `luajit3_seed`)

Validated on the remote build container in workspace `luajit3_seed` only
(serialized with `flock /workspace/luajit3/run.lock` and outer `timeout`), at
implementation code commit `318f27a` (this docs commit changes docs only):

- Clean host build `make clean && make -j8`: success, no warnings; host
  `./src/luajit -v` reports `LuaJIT 2.1.1798314854`.
- `SEED_CHECK_ASAN=1 bash v3/scripts/seed_check.sh`: exit 0, all checks PASS:
  - generator deterministic (`generated_seed.c` 4465 bytes) and guest ops
    (`k_table_set`, `k_table_get`, `k_concat`, CFG labels) present;
  - malformed syntax, unsupported `for` IR and missing source rejected
    cleanly with `ssa2c:` diagnostics and no stale output;
  - standalone build and deterministic rebuild: identical ELF
    `sha256=e91c4b2d7117dc21c1052dcdef02d651e40c830c90a1c360672e5b4dbcdc64a7`,
    size 31264 bytes;
  - `file`: ELF 64-bit LSB PIE executable, x86-64, dynamically linked;
  - `ldd`: only `linux-vdso`, `libc.so.6`, `ld-linux`; `readelf -d`: single
    `NEEDED [libc.so.6]`, no RPATH/RUNPATH; `nm -u`: libc memory/stdio/strtod/
    strtoull imports only, no Lua/LuaJIT symbols, no dlopen/exec/fork/system;
  - clean-env run (`env -i PATH=/nonexistent HOME=... LD_LIBRARY_PATH=` from
    empty temp dir) matches stock;
  - differential vectors vs stock `-joff` all match:
    `0, 1, 2, 3, 5, 10, 17, 50, 100, 257, -1, -7, 1000, 0.5, 3.5`
    (outputs e.g. `0->0, 1->9, 17->429, 50->2371, 257->47669, 1000->680168,
    -7->0, 3.5->46`), plus additional probes `10000->66801668` and
    `100000->6668016668` matched;
  - GC stress (`--stress --gc-stats` n=17,50): matches stock, forced
    collections, `live_objects=0 live_bytes=0` after each call; n=50 sample:
    `alloc_objects=1984 free_objects=1984 live_objects=0 live_bytes=0
    peak_live_bytes=4582 gc_collections=2000 gc_freed_objects=1984
    gc_stress=1`;
  - normal n=257 sample stats: `alloc_objects=607 free_objects=294
    live_objects=313 live_bytes=35224 peak_live_bytes=35224
    gc_collections=4 gc_freed_objects=294`;
  - CLI invalid inputs (no args, non-numeric, nan, inf, unknown option, extra
    arg, bad repeat) rejected with non-zero exit, stderr diagnostic and no
    stdout;
  - ASan+UBSan standalone build (`-fsanitize=address,undefined`) vectors and
    stress clean with LeakSanitizer enabled (`ASAN_OPTIONS=detect_leaks=1`,
    `UBSAN_OPTIONS=halt_on_error=1`).
- Direct `make -C v3/seed clean && make -C v3/seed`: built `lj3_seed` with the
  same SHA-256; `SEED_REGEN=0` C-only build also matched hash.
- Failed rebuild test on a temp copy with broken guest source: script and
  Makefile generation rules exited non-zero and removed both stale target
  binary and stale `generated_seed.c`.
- Generator generality probes on alternate guest sources (table/string keys,
  self-referential table cycle, missing key, mutation, escaped/NUL string,
  booleans/comparisons, negative modulo, float arithmetic): built via the same
  generator/kernel and matched stock `-joff`; generated C hashes changed per
  guest, and stress left zero live objects. No `/workspace` or `luajit` strings
  appear in the ELF (`strings` check).

## 8. Honest gaps and non-goals

- **Not a full selfhost VM / bootstrap**: there is no guest bytecode decoder,
  generic interpreter loop, official LuaJIT bytecode execution, JIT, or
  compiler fixed point in the seed. Generated C is a deterministic,
  guest-specialized CFG execution slice emitted by a build-time host tool.
  The compiler/generator still run on host LuaJIT at build time; the seed does
  not compile or run itself.
- **Narrow guest contract**: one function, one parameter, one return value.
  No calls, recursion, methods, globals, closures/upvalues/cells, varargs,
  multiple returns, nested prototypes, `for` loops, `POW`/`IDIV`/bitwise ops,
  or table-list multi-expansion. Runtime errors are process-fatal exit 2, not
  Lua errors/pcall; there is no error/traceback fidelity.
- **Narrow value/object semantics**: binary64-only numbers (no LuaJIT
  dual-number int32 behavior); modulo limited to finite integer operands in
  +/-2^53; no number-to-string coercion in concat; ordered comparisons are
  numeric-only; no metatables/coercion/`__index`/metamethods; tables support
  only positive integer array keys <= 16777216 and string keys, with dense
  prefix length, no deletion compaction, no weak tables/finalizers, no
  string interning. No full base/string/table/math/io/os/ffi/coroutine
  libraries or dasc removal.
- **GC limits**: stop-the-world mark-sweep triggered only at object-allocation
  safepoints/explicit collect; no incremental GC, write barriers, compaction,
  weak tables or finalizers; OOM exits the process; fixed 256-entry temporary
  root stack. This is sufficient for the demonstrated vertical slice, not a
  production collector.
- **Formatting/large inputs**: CLI prints `%.14g`; equality with LuaJIT's
  custom G14 formatter was checked on the listed finite vectors and larger
  integer probes, but extreme exponent/rounding edge cases are not claimed
  bit-for-bit identical. Very large `n` loops are unbounded apart from outer
  `timeout` guards.
- **Platform/build**: validated on Linux x86-64 only. The committed tree does
  not include `generated_seed.c`; default builds require a built host LuaJIT
  generator prerequisite (C-only mode requires the generated file from a
  prior successful generation).
