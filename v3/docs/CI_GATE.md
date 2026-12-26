# LuaJIT v3 Gate / CI / Cross-architecture Guide

This document describes the portable gate (`v3/scripts/gate.sh`), CI
entrypoint (`v3/scripts/ci.sh`), sanitizer runner (`v3/scripts/asan.sh`),
cross-architecture validation (`v3/scripts/crossbuild.sh`), and the GitHub
Actions template (`.github/workflows/v3.yml`). Existing test semantics and
the default `V3_CHECK_*` gate behavior are unchanged; missing external
arena suites/benches are reported as `SKIP` instead of causing false errors.

## 1. What the gate checks

`v3/scripts/gate.sh [path-to-luajit]` runs serially and wraps every case
with `timeout`:

| Order | Check | Default | Pass criterion | Missing external behavior |
|---|---|---|---|---|
| 1 | smoke/version | always | `luajit -v` exits 0 within 10s | binary required (exit 2 if missing) |
| 2 | arena `luajit3_test/test.lua` | `V3_CHECK_LJ3=1` | rc 0 and output contains `11 passed, 0 failed` | `SKIP` |
| 3 | six benches default JIT | `V3_CHECK_BENCH=1` | exact stdout per bench (list below), timeout 120s | `SKIP` |
| 4 | six benches `-joff` | `V3_CHECK_BENCH=1` | exact stdout per bench, timeout 120s | `SKIP` |
| 5 | `v3/tests/jit_*.lua` | always if present | rc 0 in default and `-joff`, timeout 120s | internal (repo) |
| 6 | selfhost SSA/VM tests | `V3_CHECK_SELFHOST=1` | rc 0 and output contains `ALL SELFHOST TESTS PASSED` | internal (repo) |
| 7 | lua5.1 official suite | `V3_CHECK_51=0` | rc 0 and `final OK !!!`, timeout 180s | `SKIP` |
| 8 | luajit2 suite | `V3_CHECK_LJ2=0` | rc 0, timeout 180s | `SKIP` |
| 9 | `test/v3/*.lua` | always if present | rc 0 in default and `-joff`, timeout 120s | internal (repo) |
| 10 | perf rough timings | `V3_CHECK_PERF=0` | prints serial ms per bench/mode, timeout 120s | `SKIP` |

Exact benchmark stdout:

| Bench | Expected stdout |
|---|---|
| `spectral-norm` | `0.361967397` |
| `n-body` | `-0.169075164 -0.169092782` |
| `mandelbrot` | `571628` |
| `fannkuch-redux` | `38 73196` |
| `binary-trees` | `32767 163830` |
| `nsieve` | `98610` |

External layout:

```
$LUAJIT_ARENA/
  bench/
    spectral-norm.lua n-body.lua mandelbrot.lua fannkuch-redux.lua
    binary-trees.lua nsieve.lua
    tests/
      luajit3_test/test.lua            # 11 passed, 0 failed
      luajit2_test/test.lua            # V3_CHECK_LJ2=1
      lua5.1_test/all.lua              # V3_CHECK_51=1
```

Resolution order for external data (no hardcoded path is required):

1. `V3_BENCH_DIR` (benchmark `.lua` directory) and `V3_TESTS_DIR` (tests
   root containing `luajit3_test/` etc.) if set. If set to a nonexistent
   path, a `NOTE` is printed and that external source is disabled.
2. `LUAJIT_ARENA` root (`<arena>/bench`, `<arena>/bench/tests`).
3. Auto-probe: `$ROOT/../luajit-arena`, `$ROOT/../../luajit-arena`,
   `$ROOT/../../../luajit-arena`, `$HOME/luajit-arena`.

With `V3_STRICT_EXTERNAL=0` (default), unset/missing inline files produce
`SKIP ...` lines and a summary note, and the gate can pass portably without
an arena. With `V3_STRICT_EXTERNAL=1`, missing external suites/benches count
as failures. A present suite/bench that fails still fails regardless.

The gate uses `mktemp -d "${TMPDIR:-/tmp}/lj3gate.XXXXXX"`, treats temporary
error/output files carefully, and cleans up on exit or HUP/INT/TERM. It
requires Bash, coreutils `timeout`, and `date +%s%N` (normal Linux).

## 2. `ci.sh`: one-command local/CI flow

`v3/scripts/ci.sh` is a small wrapper that:

1. Optionally cleans and builds the repository (`make clean && make -j2` by
   default; `V3_CLEAN` controls clean, `V3_JOBS` controls jobs).
2. Invokes `gate.sh` with `./src/luajit` (or `V3_BIN`), inheriting all
   `V3_CHECK_*`, `LUAJIT_ARENA`, `V3_BENCH_DIR`, `V3_TESTS_DIR` and
   `V3_STRICT_EXTERNAL` variables.

Modes:

- Full (default): clean build; gate runs smoke, six benches, v3 JIT tests,
  selfhost, test/v3 dual mode, and arena luajit3 if available. External
  missing items are SKIP.
- `V3_QUICK=1`: skips clean (`V3_CLEAN` default 0), and skips selfhost,
  benches, perf unless those `V3_CHECK_*` variables were explicitly set. Still
  runs smoke, `v3/tests/jit_*.lua`, arena luajit3 (if available), and all
  `test/v3/*.lua` in default + `-joff`.
- `V3_BUILD=0`: no make; binary must already exist or `V3_BIN` must point to
  it.

Only the repository and an optional external arena are used; there is no
container path dependency.

## 3. Docker / no-host-compiler usage

On a host without `gcc`/`make`, run inside a Linux builder container with the
worktree mounted. Example using this workspace's minimal Docker helper:

```sh
node /workspace/luajit3/dkrun.js -w /workspace/luajit3/wt_feat_tooling -- \
  bash -c 'V3_BUILD=0 ./v3/scripts/gate.sh ./src/luajit'
```

For a full gate including external arena:

```sh
node /workspace/luajit3/dkrun.js \
  -w /workspace/luajit3/wt_feat_tooling \
  -e LUAJIT_ARENA=/workspace/luajit-arena -- \
  bash -c 'V3_CHECK_SELFHOST=0 V3_CHECK_LJ2=0 ./v3/scripts/gate.sh ./src/luajit'
```

Notes:

- `dkrun.js` mounts `/workspace`; `/tmp` is per-container scratch, so files
  under `/tmp` do not persist between separate invocations. Scripts clean
  their own temporary copies within one run.
- The builder image (`owbuild-builder:bookworm`) observed in this workspace
  contains `gcc 12.2`, `clang 14`, `make`, `gcc -m32`, `qemu-aarch64-static`
  and `qemu-arm-static`; it does not contain `zig` or GCC cross toolchains for
  arm64/ppc/mips/mips64. The scripts detect this and SKIP full cross builds,
  falling back to static VM generation validation.

## 4. `asan.sh`: ASan + UBSan validation

`v3/scripts/asan.sh` copies the worktree sources to an independent temporary
(or `V3_ASAN_BUILD_DIR`) directory, cleans `src`, and builds:

```sh
make BUILDMODE=static \
  XCFLAGS='-fsanitize=address,undefined -fno-omit-frame-pointer' \
  LDFLAGS='-fsanitize=address,undefined'
```

Design points:

- `BUILDMODE=static` avoids building a sanitizer-instrumented shared library
  and keeps the binary self-contained.
- `LDFLAGS` is required because upstream `TARGET_ALDFLAGS` uses `LDFLAGS`,
  not `XCFLAGS`.
- Host `minilua`/`buildvm` are also built with sanitizer flags. Buildvm is a
  one-shot tool that intentionally leaks allocations, so the build is run
  with `ASAN_OPTIONS=detect_leaks=0`; this is not a test failure.
- A pre-build probe compiles/links a trivial program with the sanitizer flags
  to detect an unsupported compiler/runtime early and print the compiler log.
- Key `test/v3` tests: pattern (`pattern_*.lua`, `fix_pattern_*.lua`,
  excluding the benchmark), GC (`gc_*.lua`), FFI (`ffi_*.lua`,
  `fix_ffi_*.lua`), syntax (`test_audit_subset.lua`, `test_compound3.lua`,
  `test_idiv_bitmm.lua`, `test_namedvararg.lua`, `test_syntax_edges.lua`),
  each under default JIT and `-joff`; then `v3/selfhost/run_tests.sh`.
- A nonzero test `rc`, any `AddressSanitizer`/`LeakSanitizer` output, or (when
  `V3_ASAN_STRICT_UB=1`) any UBSan `runtime error:` fails the script.
- By default UBSan runs in recover mode and diagnostics are counted/reported.
  Current core LuaJIT (not new pattern code) emits pre-existing UBSan warnings
  such as left shifts in `lj_buf.c`, misaligned loads in `lib_jit.c`, and
  union member accesses in `lj_parse.c`; these were observed both in default
  JIT and `-joff`. The script prints the count and a note; use
  `V3_ASAN_STRICT_UB=1` if a strict zero-UBSan job is desired.

Local Docker verification in this workspace: the ASan/UBSan static build and
all selected `test/v3` cases passed in default and `-joff` with zero ASan
errors; selfhost passed under ASan in about 80 seconds (zero ASan errors,
recoverable UBSan diagnostics counted). `V3_ASAN_SKIP_SELFHOST=1` is available
for faster local iterations, but CI runs it by default.

## 5. Cross-architecture validation (`crossbuild.sh`)

### 5.1 Upstream Makefile cross facts

- `src/Makefile` detects `TARGET_LJARCH` by preprocessing `lj_arch.h` with
  `TARGET_CC` and matching `LJ_TARGET_*` / `LJ_ARCH_BITS` macros
  (`TARGET_TESTARCH`). Setting `TARGET_LJARCH=...` alone is not a complete
  cross configuration; use a target compiler (or `TARGET_CC` command).
- `CROSS=<prefix>` prefixes target `gcc`, `ar`, `strip`, etc.
  `STATIC_CC=$(CROSS)$(CC)`, `TARGET_LD=$(CROSS)$(CC)`.
- Host `minilua` and `buildvm` are compiled from target-independent-ish
  sources but with target arch flags; `buildvm` emits target VM code. Host
  and target pointer sizes must match. For 32-bit targets on a 64-bit host,
  build the host part 32-bit (`HOST_CC="gcc -m32"` or a runnable 32-bit
  compiler); for 64-bit targets a 64-bit host is required.
- `buildvm_arch.h` is generated from `vm_<DASM_ARCH>.dasc` by `dynasm.lua`
  under host `minilua`; `buildvm` then generates `lj_vm.S` and the
  `lj_*def.h` / `jit/vmdef.lua` headers. An `undefined opcode` error from
  `buildvm` means the target `.dasc` backend is missing a bytecode case.
- Upstream cross examples (`doc/install.html`):

```sh
# ARM64 (64-bit host)
make -j2 CROSS=aarch64-linux-gnu-
# ARM hard-float (32-bit host part on x64)
make -j2 HOST_CC="gcc -m32" CROSS=arm-linux-gnueabihf-
# x86 32-bit (multilib)
make -j2 CC="gcc -m32" HOST_CC="gcc -m32"
# PPC 32-bit
make -j2 HOST_CC="gcc -m32" CROSS=powerpc-linux-gnu-
# MIPS32 big-endian
make -j2 HOST_CC="gcc -m32" CROSS=mips-linux-gnu-
# MIPS64 big-endian
make -j2 CROSS=mips64-linux-gnuabi64-
# or: make -j2 CROSS=mips-linux- TARGET_CFLAGS="-mips64r2 -mabi=64"
```

Run under QEMU example:

```sh
QEMU_LD_PREFIX=/usr/aarch64-linux-gnu qemu-aarch64-static ./src/luajit -v
# or: qemu-aarch64-static -L /usr/aarch64-linux-gnu ./src/luajit -v
```

### 5.2 Target matrix and dependencies

| Target | Bits | clang target triple | Debian/Ubuntu cross packages / examples | QEMU names | Notes |
|---|---|---|---|---|---|
| `x64` | 64 | `x86_64-linux-gnu` | native `gcc`/`clang`; `x86_64-linux-gnu-gcc` | `qemu-x86_64[-static]` | native complete build on x86_64 |
| `arm64` | 64 | `aarch64-linux-gnu` | `gcc-aarch64-linux-gnu` (`CROSS=aarch64-linux-gnu-`), zig `aarch64-linux-musl` | `qemu-aarch64[-static]` | 64-bit host -> 64-bit target; full cross + QEMU supported |
| `arm` | 32 | `arm-linux-gnueabihf` | `gcc-arm-linux-gnueabihf` + `gcc-multilib` (`HOST_CC="gcc -m32"`), zig `arm-linux-musleabihf` | `qemu-arm[-static]` | requires runnable 32-bit host part; `TARGET_CFLAGS` can select CPU/float ABI |
| `x86` | 32 | `i686-linux-gnu` | `gcc-multilib` (`CC="gcc -m32" HOST_CC="gcc -m32"`), `gcc-i686-linux-gnu` | `qemu-i386[-static]` | 32-bit binary also runs natively on x86_64 Linux when 32-bit runtime present |
| `ppc` | 32 | `powerpc-linux-gnu` | `gcc-powerpc-linux-gnu` + `gcc-multilib` | `qemu-ppc[-static]` | only PPC32 supported; PPC64 is rejected by `lj_arch.h` (`#error "No support for PPC64"`) |
| `mips` | 32 | `mips-linux-gnu` | `gcc-mips-linux-gnu` + `gcc-multilib` (or `mipsel-linux-gnu-gcc`) | `qemu-mips[-static]` | big-endian default; little-endian via `mipsel` compiler defines |
| `mips64` | 64 | `mips64-linux-gnuabi64` | `gcc-mips64-linux-gnuabi64` (or `mips-linux-gnu-` with `TARGET_CFLAGS="-mips64r2 -mabi=64"`) | `qemu-mips64[-static]` | big-endian default; `mips64el` variant not auto-tried |

`crossbuild.sh` also accepts explicit overrides:
`V3_CROSS_PREFIX_<ARCH>=<prefix>` (for example
`V3_CROSS_PREFIX_ARM64=aarch64-linux-gnu-`), or `CROSS=<prefix>` when a
single target is selected. `zig cc` is probed automatically when available
with musl triples from the table above, `BUILDMODE=static`, and
`TARGET_LDFLAGS=-static`. The zig path is implemented but untested in the
current workspace because zig is not installed there.

### 5.3 Script behavior and honesty of results

For each selected target (serial):

1. **Native target** (`target == uname -m`): clean copy, full `make` build,
   then `luajit -v` and a tiny Lua smoke.
2. **Cross target with detected toolchain**: clean copy, full Makefile cross
   build with `BUILDMODE=static TARGET_SYS=Linux`, then `-v` + Lua smoke via
   QEMU (with `-L /usr/<triplet>` when that sysroot directory exists). Missing
   QEMU only SKIPs the run step; build failure is FAIL. Native x86 multilib
   runs directly.
3. **Cross target without full toolchain**: prints
   `SKIP full cross build <arch>: <reason>`, then runs static validation:
   - DynASM: `vm_<arch>.dasc -> host/buildvm_arch.h` using host `minilua` +
     `dynasm.lua` with a target preprocessor (`clang -target <triple>` if
     available, otherwise best-effort host `gcc -DLUAJIT_TARGET=LUAJIT_ARCH_<arch>`).
   - buildvm: compiles `host/buildvm` with a pointer-size-compatible host
     compiler and generates `lj_vm.S`, `lj_bcdef.h`/`lj_ffdef.h`/
     `lj_libdef.h`/`lj_recdef.h`/`lj_folddef.h`, `jit/vmdef.lua`.
   `FAIL` is recorded for any real compile/dasc/buildvm error. `SKIP` is
   recorded only when the preprocessor or pointer-size-compatible host
   compiler is unavailable, or when QEMU is absent for the smoke run. Thus
   `SKIP` with exit 0 never hides a source error.

Current observed status on this worktree base (`626c3ea`, before
`v3/fix-core-arch` is merged):

- `V3_CROSS_TARGETS=x64 ./v3/scripts/crossbuild.sh`: native x64 full build
  and smoke pass.
- Non-x64 validation detects real source failures on this base (full cross
  toolchains are absent except x86 multilib):
  - `arm64`/`mips64` (clang target, 64-bit host, full build SKIP): dasc
    generation passes, then `buildvm` fails
    `Error: undefined opcode BC_IDIV`.
  - `arm`/`mips` (clang target + `HOST_CC="gcc -m32"`, full build SKIP):
    dasc generation passes, then the same `undefined opcode BC_IDIV`.
  - `x86`: `gcc -m32` multilib is detected as a full cross build (no static
    fallback) and the build fails with `undefined opcode BC_IDIV`.
  - `ppc` (clang target + `HOST_CC="gcc -m32"`, full build SKIP): DynASM
    fails at `vm_ppc.dasc:4480: error: cannot use r0 in displacement:
    lbz TMP2, 9(TMP0)`.
- These are known unmerged core-arch issues recorded in
  `/workspace/luajit3/coord/audit_core.md`; after `v3/fix-core-arch` lands in
  `v3-integ`, rerun the same commands. No tooling script fakes a pass here.

## 6. GitHub Actions workflow template

`.github/workflows/v3.yml`:

- Triggers: push to `v3-integ` / `v3/**`, PR to `v3-integ`, manual dispatch.
- `permissions: contents: read`; `actions/checkout@v4` uses
  `persist-credentials: false`; no secrets, tokens, or private repositories are
  referenced. No cache action is used (if cache is added later, restrict it to
  public safe paths such as build tool caches, never credentials or arena
  checkouts).
- Jobs:
  - `x86_64-gate`: apt `build-essential`; shell syntax checks; full
    `ci.sh` clean build + gate (`V3_STRICT_EXTERNAL=0` so missing arena
    SKIPs); then a self-test that `V3_QUICK=1 V3_BUILD=0` works and
    `V3_STRICT_EXTERNAL=1` fails clearly when no arena exists.
  - `arena-bench`: builds and runs gate benches/luajit3 only if the public
    repository variable `LUAJIT_ARENA` points to an existing arena checkout;
    otherwise prints SKIP and succeeds. No secrets are used.
  - `cross-arch`: matrix `x64 arm64 arm x86 ppc mips mips64` on
    `ubuntu-latest`; installs the matching public apt cross/QEMU packages and
    runs `V3_CROSS_TARGETS=<target> crossbuild.sh`.
  - `sanitizer`: `bash v3/scripts/asan.sh` on `ubuntu-latest`.
- Concurrency cancels stale runs on the same ref; all jobs have
  `timeout-minutes: 30`.

This workflow cannot be executed in the current environment (no GitHub
Actions runner / no network assumption). It was reviewed for YAML logic and
locally approximated with `bash -n`, `gate.sh`, `ci.sh`, `asan.sh`, and
`crossbuild.sh`; see the workspace coordination notes for exact logs.

## 7. Known limitations

- External arena/suites/benches are not vendored in the repository. On a
  clean runner they SKIP; benchmarks are only meaningful when `LUAJIT_ARENA`,
  `V3_BENCH_DIR`, and/or `V3_TESTS_DIR` point to a populated arena.
- lua5.1 `all.lua` has an existing baseline failure in `gc.lua` finalizer
  assertions in this environment; `V3_CHECK_51=1` is optional and reports the
  baseline failure honestly.
- ASan/UBSan: LeakSanitizer is disabled for buildvm's intentional one-shot
  leaks and by default at runtime; UBSan recover-mode warnings from existing
  core LuaJIT are counted and tolerated unless `V3_ASAN_STRICT_UB=1`.
  Sanitized JIT-generated machine code is not instrumented by ASan.
- Cross-build full/QEMU and zig paths could not be executed in this workspace
  because only x64 native, clang target preprocessing, `gcc -m32`, and the
  static dasc/buildvm checks are available. 32-bit targets need a runnable
  32-bit host compiler; PPC64 is unsupported by the source.
- Current `v3-integ` base has the non-x64 dasc issues described in section
  5.3; crossbuild reports them as failures until `v3/fix-core-arch` is merged.
- Caches: the workflow intentionally uses no cache. If enabled later, only
  public build-tool paths should be cached, with no secrets/arena data.
