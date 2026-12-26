# LuaJIT v3 verification scripts

These scripts are the portable local/Docker/CI entrypoints for the `v3/*`
branches. They use the repository plus an optional external arena only; no
script requires a particular container path, and all correctness/benchmark
runs are strictly serial with `timeout` guards.

Files:

- `gate.sh` — integration gate (smoke, arena luajit3, six benches, v3 JIT
  tests, selfhost, optional lua5.1/luajit2, `test/v3` dual mode, perf).
- `ci.sh` — one-shot serial CI entrypoint: build + `gate.sh`.
- `crossbuild.sh` — native/cross builds and static DynASM/buildvm VM
  generation validation for `x64 arm64 arm x86 ppc mips mips64`.
- `asan.sh` — independent `BUILDMODE=static` ASan+UBSan build and key tests.
- `../docs/CI_GATE.md` — detailed gate/CI behavior, matrix and limitations.
- `../../.github/workflows/v3.yml` — GitHub Actions template.

## Quick start

Prerequisites for normal Linux builds/tests: `bash`, GNU `make`, a C compiler
(`gcc` or `clang`), and coreutils `timeout`. `zip`/`unzip` are not needed.
Benchmarks/suites additionally need the optional arena (see below).

```sh
# Full build + gate (missing external arena/benches are reported as SKIP)
./v3/scripts/ci.sh

# Quick smoke (incremental build, test/v3 + JIT tests; benches/selfhost skipped)
V3_QUICK=1 ./v3/scripts/ci.sh

# Reuse an already built binary without invoking make
V3_BUILD=0 ./v3/scripts/gate.sh ./src/luajit

# Gate with external suites/benches
LUAJIT_ARENA=/path/to/luajit-arena ./v3/scripts/gate.sh ./src/luajit
# or explicit directories:
V3_BENCH_DIR=/path/bench V3_TESTS_DIR=/path/bench/tests \
  ./v3/scripts/gate.sh ./src/luajit

# ASan/UBSan build + key test/v3 (pattern/gc/ffi/syntax) + selfhost
./v3/scripts/asan.sh

# Cross-architecture validation (local equivalent of CI matrix)
V3_CROSS_TARGETS=x64 ./v3/scripts/crossbuild.sh
V3_CROSS_TARGETS=arm64 ./v3/scripts/crossbuild.sh
./v3/scripts/crossbuild.sh    # all targets; missing toolchains SKIP static checks
```

Shell syntax self-check:

```sh
for f in v3/scripts/gate.sh v3/scripts/ci.sh v3/scripts/asan.sh v3/scripts/crossbuild.sh; do
  bash -n "$f"
done
sh -n v3/selfhost/run_tests.sh
sh -n test/v3/run.sh
```

## Docker usage

If the host has no compiler (for example the coordinator container), run the
same scripts inside a Linux builder container with the repository mounted.
In this workspace the helper is:

```sh
node /workspace/luajit3/dkrun.js -w /workspace/luajit3/wt_feat_tooling -- \
  bash -c 'make clean && make -j2 && ./v3/scripts/gate.sh ./src/luajit'
```

Important: `/tmp` inside that helper is container-local/ephemeral. Do not
expect files under `/tmp` to survive between `dkrun.js` invocations; scripts
create and clean their own temporary copies within a single invocation.
Useful builder image packages for the full matrix: `gcc`, `make`, `clang`,
`gcc-multilib` (for 32-bit hosts), `gcc-aarch64-linux-gnu` (or other cross
compilers), and `qemu-user-static`. The builder in this workspace currently
has `gcc`, `clang`, `gcc -m32`, `qemu-aarch64-static`, `qemu-arm-static`;
`zig` and other cross compilers are absent.

## Environment variables

### Arena / external suites

Resolution order:

1. `V3_BENCH_DIR` for benchmarks and `V3_TESTS_DIR` for suite subdirectories
   (explicit directories win over arena inference).
2. `LUAJIT_ARENA` root; benches are `$LUAJIT_ARENA/bench`, suites are
   `$LUAJIT_ARENA/bench/tests`.
3. Auto-probe: `$ROOT/../luajit-arena`, `$ROOT/../../luajit-arena`,
   `$ROOT/../../../luajit-arena`, `$HOME/luajit-arena`.

`V3_TESTS_DIR` must be the directory containing `luajit3_test/`,
`luajit2_test/`, and/or `lua5.1_test/` (not an individual suite directory).
If an explicit path is set but not a directory, the gate prints a `NOTE` and
disables that external source. Missing suites/benches are `SKIP` with an
explanation by default; set `V3_STRICT_EXTERNAL=1` to make them fail (useful
for a job that must have an arena).

### `gate.sh`

| Variable | Default | Meaning |
|---|---|---|
| `V3_CHECK_LJ3` | `1` | arena `luajit3_test/test.lua` (`11 passed, 0 failed`) |
| `V3_CHECK_BENCH` | `1` | six standard benches, default and `-joff`, exact stdout match |
| `V3_CHECK_SELFHOST` | `1` | `v3/selfhost/run_tests.sh` |
| `V3_CHECK_51` | `0` | lua5.1 suite (`final OK !!!`; known baseline failure in this env) |
| `V3_CHECK_LJ2` | `0` | luajit2 suite (rc=0) |
| `V3_CHECK_PERF` | `0` | print one serial rough ms timing per bench/mode |
| `V3_STRICT_EXTERNAL` | `0` | missing external suites/benches become failures |
| `V3_SELFHOST_TIMEOUT` | `120` | per-process timeout passed to selfhost runner |

Bench expected outputs are fixed: spectral-norm `0.361967397`, n-body
`-0.169075164 -0.169092782`, mandelbrot `571628`, fannkuch-redux
`38 73196`, binary-trees `32767 163830`, nsieve `98610`. The binary path is
the first positional argument (default `$ROOT/src/luajit`). On missing/not
executable binary the gate exits 2; test failures exit 1.

### `ci.sh`

| Variable | Default | Meaning |
|---|---|---|
| `V3_BUILD` | `1` | `0` skips make and reuses `V3_BIN` |
| `V3_CLEAN` | `1` full, `0` quick | `1` runs `make clean` before build |
| `V3_JOBS` | `2` | make parallelism (tests remain serial) |
| `V3_QUICK` | `0` | quick defaults: no clean, `V3_CHECK_SELFHOST=0`, `V3_CHECK_BENCH=0`, `V3_CHECK_PERF=0`; explicit `V3_CHECK_*` overrides respected |
| `V3_BIN` | `$ROOT/src/luajit` | binary passed to gate |
| `V3_BUILD_TIMEOUT` | `600` | clean/build timeout seconds |

`ci.sh` does not override `LUAJIT_ARENA`, `V3_BENCH_DIR`, `V3_TESTS_DIR`,
`V3_CHECK_LJ3/LJ2/51/PERF` or `V3_STRICT_EXTERNAL`; they are inherited by
`gate.sh`. Quick mode still runs smoke, `v3/tests/jit_*.lua` default+`-joff`,
arena luajit3 (if available), and all `test/v3/*.lua` default+`-joff`.

### `crossbuild.sh`

Targets: `x64 arm64 arm x86 ppc mips mips64` (positional args or
`V3_CROSS_TARGETS`; default all). `V3_CROSS_MODE=auto` (default) does a full
native build for the host target, a full cross build + qemu smoke when a
cross toolchain is detected, and otherwise explicitly `SKIP`s the full build
and runs static VM generation validation. `V3_CROSS_MODE=static` runs only
static validation for every target.

| Variable | Meaning |
|---|---|
| `V3_CROSS_TARGETS` | whitespace-separated target list |
| `V3_CROSS_MODE` | `auto` (default) or `static` |
| `V3_CROSS_PREFIX_<ARCH>` | explicit cross prefix, e.g. `V3_CROSS_PREFIX_ARM64=aarch64-linux-gnu-` |
| `CROSS` | explicit prefix honored when exactly one target is selected |
| `V3_CROSS_HOST_CC` | host C compiler for host tools/native build |
| `V3_CROSS_HOST_CC_32` | runnable 32-bit host compiler command (default probe `gcc -m32`/`clang -m32`) |
| `V3_JOBS` | make jobs |
| `V3_CROSS_BUILD_TIME` | timeout seconds for one make invocation (default 600) |
| `V3_CROSS_SMOKE_TIME` | timeout seconds for target `-v`/smoke (default 30) |
| `V3_CROSS_KEEP_BUILD` | `1` keeps copied build trees/temp logs |
| `V3_CROSS_LOG_DIR` | copy per-target build logs here |

Makefile facts and target dependencies are in
[`../docs/CI_GATE.md`](../docs/CI_GATE.md). Summary:

- The Makefile derives `TARGET_LJARCH` from `TARGET_TESTARCH` (preprocessing
  `lj_arch.h` with `TARGET_CC`); passing `TARGET_LJARCH=...` alone is not a
  complete cross configuration.
- `CROSS=<prefix>` prefixes target tools (`$(CROSS)gcc`, `ar`, `strip`).
  `HOST_CC` builds host `minilua`/`buildvm` and must have the same pointer
  size as the target; 32-bit targets on a 64-bit host need
  `HOST_CC="gcc -m32"` (or `gcc-multilib`), while 64-bit targets need a
  64-bit host.
- 32-bit `x86` can also use the native multilib build `CC="gcc -m32"`
  `HOST_CC="gcc -m32"` (detected automatically when `gcc -m32` compiles and
  runs).
- `zig cc` is probed for cross builds when present (`-target ...-linux-musl`,
  `BUILDMODE=static`, `TARGET_LDFLAGS=-static`); it is untested in the current
  workspace builder because zig is not installed there.
- Static validation uses clang `-target <triplet>` for accurate target
  preprocessor macros, or a best-effort host gcc forced
  `-DLUAJIT_TARGET=LUAJIT_ARCH_<arch>` fallback. It checks both
  `vm_<arch>.dasc -> host/buildvm_arch.h` (DynASM) and `buildvm ->
  lj_vm.S` + generated headers. Missing toolchain/preprocessor/qemu is
  reported as `SKIP`; a real dasc/buildvm error is reported as `FAIL` and
  exits nonzero (never faked as pass).
- To point at an installed toolchain: `PATH` must contain the cross tools,
  or set `V3_CROSS_PREFIX_<ARCH>`, or run with a single target and `CROSS=`.
  QEMU user mode is used only for target `-v` + tiny Lua smoke, with
  `-L /usr/<triplet>` when available; if QEMU is missing the run step SKIPs.

### `asan.sh`

| Variable | Default | Meaning |
|---|---|---|
| `V3_ASAN_BUILD_DIR` | temp dir | empty directory for the independent copy; kept by default when explicitly set |
| `V3_ASAN_KEEP_BUILD` | `0` (temp), `1` (explicit dir) | keep copied source/build/logs |
| `V3_ASAN_CC` | auto: `gcc`, else `clang` | compile/link driver |
| `V3_ASAN_TIME` | `120` | per-test timeout seconds |
| `V3_ASAN_SELFHOST_TIME` | `120` | per-process timeout inside selfhost runner |
| `V3_ASAN_SELFHOST_WRAP_TIME` | `420` | wall timeout around selfhost runner |
| `V3_ASAN_SKIP_SELFHOST` | `0` | `1` skips selfhost under ASan |
| `V3_ASAN_STRICT_UB` | `0` | `1` fails on any recoverable UBSan diagnostic |
| `V3_ASAN_BUILD_TIME` | `600` | build timeout seconds |
| `ASAN_OPTIONS` / `UBSAN_OPTIONS` | `detect_leaks=0` / `print_stacktrace=0` | runtime overrides |

The build uses:

```sh
make BUILDMODE=static \
  XCFLAGS='-fsanitize=address,undefined -fno-omit-frame-pointer' \
  LDFLAGS='-fsanitize=address,undefined'
```

`LDFLAGS` carries the sanitizer runtime to the link line (`XCFLAGS` alone is
not in `TARGET_ALDFLAGS`). Host `minilua`/`buildvm` are sanitized too, and
`ASAN_OPTIONS=detect_leaks=0` is required during make because the one-shot
`buildvm` intentionally does not free all allocations. If the compiler cannot
compile/link a trivial sanitizer probe or the build fails, `asan.sh` prints
the probe/build log excerpt and exits nonzero with the specific reason.

Selected tests under `test/v3` (pattern `pattern_*.lua`/`fix_pattern_*.lua`
excluding the benchmark, `gc_*.lua`, `ffi_*.lua`/`fix_ffi_*.lua`, and syntax
`test_audit_subset.lua`, `test_compound3.lua`, `test_idiv_bitmm.lua`,
`test_namedvararg.lua`, `test_syntax_edges.lua`) run under both default JIT
and `-joff`; then `v3/selfhost/run_tests.sh` runs. Failures or any
`AddressSanitizer`/`LeakSanitizer` output fail the script. UBSan recover-mode
diagnostics are counted and reported: current LuaJIT core emits pre-existing
UBSan warnings (e.g. `lj_buf.c` left shift, `lib_jit.c` misaligned load,
`lj_parse.c` union member access), so they are tolerated unless
`V3_ASAN_STRICT_UB=1`.

## GitHub Actions

`.github/workflows/v3.yml` has four jobs:

1. `x86_64-gate` — clean build + `ci.sh` (gate, JIT tests, `test/v3`,
   selfhost, benches/LJ3 SKIP without arena); also self-tests quick mode and
   strict-external failure when no arena exists.
2. `arena-bench` — builds and runs gate with benches/LJ3 only when the public
   repository variable `LUAJIT_ARENA` points to an existing arena checkout;
   otherwise prints a clear SKIP and exits 0.
3. `cross-arch` — matrix `x64 arm64 arm x86 ppc mips mips64`; installs the
   matching public apt cross/QEMU toolchain and runs `crossbuild.sh`.
4. `sanitizer` — runs `asan.sh` (ASan/UBSan build, key test/v3 + selfhost).

Permissions are `contents: read`; checkout uses `persist-credentials: false`;
no secrets or caches are used (so no cache-key/path safety concern). The
workflow cannot be executed in this workspace; local equivalents are the
scripts above and their syntax/behavior self-tests.

## Known limitations

- External arena is not part of this repository. On a clean CI runner,
  arena suites/benchmarks are expected to `SKIP`; run `arena-bench` only with
  a public/self-hosted arena path configured via `LUAJIT_ARENA`.
- Current `v3-integ` base (before merging `v3/fix-core-arch`) lacks new v3
  opcode cases in non-x64 `.dasc` backends and has a `vm_ppc.dasc` DynASM
  displacement error. `crossbuild.sh` reports these as real `FAIL`s for
  non-x64 full cross builds/static validation; `V3_CROSS_TARGETS=x64` passes
  natively. Re-run
  after the core-arch fixes are merged; no source fix is hidden by this
  tooling branch.
- `crossbuild.sh` full cross builds/QEMU runs and `zig cc` path are
  implemented against the upstream Makefile but could not be exercised in
  this workspace (only x64 native, clang target preprocessing, `gcc -m32`,
  and static dasc/buildvm validation are available here). 32-bit targets
  require a runnable 32-bit host compiler; PPC64 is not supported by this
  LuaJIT source (`#error "No support for PPC64"`).
- ASan/UBSan runtime tests use `-joff` and default JIT; UBSan recover mode
  reports pre-existing core diagnostics as warnings. LeakSanitizer is off by
  default. Sanitized JIT mcode is not instrumented by ASan (upstream
  limitation).
- `gate.sh` still runs `test/v3` and `v3/tests` unconditionally when present;
  `V3_CHECK_BENCH=0` is a new optional gate control introduced for quick CI
  and does not change default full-gate behavior.
