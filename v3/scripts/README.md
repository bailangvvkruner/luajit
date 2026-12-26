# LuaJIT v3 verification scripts

Portable local/Docker/CI entrypoints for the `v3/*` branches. They use the
repository plus an optional external arena; no script requires a particular
container path, and correctness/benchmark runs are strictly serial with
`timeout` guards. Platform target is Linux with Bash, GNU make, a C compiler,
coreutils `timeout`, and GNU `date`/`sed` as used by the existing scripts.

Files:

- `gate.sh` — integration gate (smoke/version, arena luajit3, six benches,
  v3 JIT tests, selfhost, optional lua5.1/luajit2, `test/v3` dual mode with
  deterministic output equality, perf, docs check).
- `ci.sh` — one-shot serial CI entrypoint: build + `gate.sh`; `--quick` or
  `V3_QUICK=1` skips internal/external benches, selfhost and clean by default.
- `crossbuild.sh` — native/cross builds and static DynASM/buildvm VM
  generation validation for `x64 arm64 arm x86 ppc mips mips64`.
- `matrix.sh` — native x64 build-variant matrix (`default`, `noffi`, `gc64`)
  with focused v3/arena smoke in separate cleaned copies.
- `asan.sh` — independent `BUILDMODE=static` ASan+UBSan build and expanded key
  tests (pattern/gc/ffi/global+/instr/serializer/ctfe/syntax/v3 jit tests),
  plus selfhost.
- `doc_check.sh` — checks required V3 docs and known stale documentation
  claims; wired into `gate.sh` via `V3_CHECK_DOCS=1` (may fail until later
  docs pass updates non-tooling docs).
- `../docs/CI_GATE.md` — detailed gate/CI behavior, matrix and limitations.
- `../../.github/workflows/v3.yml` — GitHub Actions template.

## Quick start

Prerequisites: `bash`, GNU `make`, a C compiler (`gcc` or `clang`), and
coreutils `timeout`. Benchmarks/suites additionally need the optional arena
(see below).

```sh
# Full build + gate (missing external arena/benches are reported as SKIP)
./v3/scripts/ci.sh

# Quick smoke (incremental build, deterministic test/v3 + v3 JIT tests;
# internal/external benches, selfhost and clean skipped by default)
./v3/scripts/ci.sh --quick
# or: V3_QUICK=1 ./v3/scripts/ci.sh

# Reuse an already built binary without invoking make
V3_BUILD=0 ./v3/scripts/gate.sh ./src/luajit

# Gate with external suites/benches
LUAJIT_ARENA=/path/to/luajit-arena ./v3/scripts/gate.sh ./src/luajit
# or explicit directories:
V3_BENCH_DIR=/path/bench V3_TESTS_DIR=/path/bench/tests \
  ./v3/scripts/gate.sh ./src/luajit

# ASan/UBSan build + expanded key tests + selfhost (leak check off by default)
./v3/scripts/asan.sh
ASAN_DETECT_LEAKS=1 ./v3/scripts/asan.sh  # enable LeakSanitizer explicitly

# Build-variant matrix (default/no-FFI/GC64)
./v3/scripts/matrix.sh
V3_MATRIX_VARIANTS="default noffi" ./v3/scripts/matrix.sh

# Cross-architecture validation (local equivalent of CI matrix)
V3_CROSS_TARGETS=x64 ./v3/scripts/crossbuild.sh
V3_CROSS_TARGETS=arm64 ./v3/scripts/crossbuild.sh
./v3/scripts/crossbuild.sh    # all targets; missing toolchains SKIP static checks

# Documentation consistency check
./v3/scripts/doc_check.sh
```

Shell syntax self-check:

```sh
for f in v3/scripts/gate.sh v3/scripts/ci.sh v3/scripts/asan.sh \
         v3/scripts/crossbuild.sh v3/scripts/matrix.sh v3/scripts/doc_check.sh; do
  bash -n "$f"
done
sh -n v3/selfhost/run_tests.sh
sh -n test/v3/run.sh
```

## Docker usage

If the host has no compiler, run the same scripts inside a Linux builder
container with the checkout mounted. Use any container wrapper available to
you; there is no required workspace path. For example with plain Docker:

```sh
docker run --rm -v "$PWD:/work" -w /work owbuild-builder:bookworm -- \
  bash -c 'make clean && make -j2 && ./v3/scripts/gate.sh ./src/luajit'
```

Inside containers `/tmp` is normally ephemeral; scripts create and clean their
own temporary copies within one invocation (override with `TMPDIR` if needed).
Useful builder packages: `gcc`, `make`, `clang`, `gcc-multilib` (32-bit host),
cross compilers (`gcc-aarch64-linux-gnu`, etc.) and `qemu-user-static`.

## Environment variables

### Arena / external suites

Resolution order:

1. `V3_BENCH_DIR` for benchmarks and `V3_TESTS_DIR` for suite subdirectories
   (explicit directories win over arena inference).
2. `LUAJIT_ARENA` root; benches are `$LUAJIT_ARENA/bench`, suites are
   `$LUAJIT_ARENA/bench/tests`.
3. Auto-probe: `$ROOT/../luajit-arena`, `$ROOT/../../luajit-arena`,
   `$ROOT/../../../luajit-arena`, `$HOME/luajit-arena`.

`V3_TESTS_DIR` must contain `luajit3_test/`, `luajit2_test/`, and/or
`lua5.1_test/` (not an individual suite directory). If an explicit path is set
but not a directory, the gate prints `NOTE` and disables that source. Missing
suites/benches are `SKIP` by default; set `V3_STRICT_EXTERNAL=1` to make them
fail.

### `gate.sh`

| Variable | Default | Meaning |
|---|---|---|
| `V3_CHECK_LJ3` | `1` | arena `luajit3_test/test.lua` (`11 passed, 0 failed`) |
| `V3_CHECK_BENCH` | `1` | six standard benches, default and `-joff`, exact stdout |
| `V3_CHECK_SELFHOST` | `1` | `v3/selfhost/run_tests.sh` |
| `V3_CHECK_51` | `0` | lua5.1 suite (`final OK !!!`; known baseline failure in this env) |
| `V3_CHECK_LJ2` | `0` | luajit2 suite (rc=0) |
| `V3_CHECK_PERF` | `0` | print one serial rough ms timing per bench/mode |
| `V3_CHECK_INTERNAL_BENCH` | `1` | run repo `pattern_bench.lua` + `global_plus_microbench.lua`; `0` skips them with reported `SKIP` lines |
| `V3_CHECK_DOCS` | `1` | run `v3/scripts/doc_check.sh` (set `0` for focused local runs) |
| `V3_STRICT_EXTERNAL` | `0` | missing external suites/benches become failures |
| `V3_SELFHOST_TIMEOUT` | `120` | per-process timeout passed to selfhost runner |
| `V3_SELFHOST_WRAP_TIMEOUT` | `240` | outer wall timeout around selfhost runner |

Bench expected outputs: spectral-norm `0.361967397`, n-body
`-0.169075164 -0.169092782`, mandelbrot `571628`, fannkuch-redux
`38 73196`, binary-trees `32767 163830`, nsieve `98610`. The binary path is
the first positional argument (default `$ROOT/src/luajit`). On missing/not
executable binary the gate exits 2; test failures exit 1.

`test/v3/*.lua` runs in default and `-joff` modes; deterministic tests require
identical output across modes. Timing-based `pattern_redos.lua` and the two
internal benchmarks are excluded from stdio equality (benchmarks are also
skipped when `V3_CHECK_INTERNAL_BENCH=0`). Wrappers/children launched by
`global_plus_*`, `fix_global_plus.lua`, and `instr_assertdump.lua` propagate
`V3_JIT_MODE`/`-joff`, use `V3_LUAJIT_BIN`/`arg[-1]` rather than matching the
executable name, and assert the child's `jit.status()` matches.

### `ci.sh`

| Variable | Default | Meaning |
|---|---|---|
| `V3_BUILD` | `1` | `0` skips make and reuses `V3_BIN` |
| `V3_CLEAN` | `1` full, `0` quick | `1` runs `make clean` before build |
| `V3_JOBS` | `2` | make parallelism (tests remain serial) |
| `V3_QUICK` | `0` | quick defaults: no clean, selfhost/benches/perf/internal bench off; explicit `V3_CHECK_*` overrides respected. `--quick` sets the same |
| `V3_BIN` | `$ROOT/src/luajit` | binary passed to gate |
| `V3_BUILD_TIMEOUT` | `600` | clean/build timeout seconds |

`ci.sh` does not override `LUAJIT_ARENA`, `V3_BENCH_DIR`, `V3_TESTS_DIR`,
`V3_CHECK_LJ3/LJ2/51/PERF/DOCS` or `V3_STRICT_EXTERNAL`; they are inherited
by `gate.sh`.

### `crossbuild.sh`

Targets: `x64 arm64 arm x86 ppc mips mips64` (positional args or
`V3_CROSS_TARGETS`; default all). `V3_CROSS_MODE=auto` (default) does a full
native build for the host target, a full cross build + qemu smoke when a cross
toolchain is detected, and otherwise explicitly `SKIP`s the full build and
runs static VM generation validation. `V3_CROSS_MODE=static` runs only static
validation.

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

Behavior and build facts:

- `TARGET_LJARCH` is derived from `TARGET_TESTARCH` (preprocessing `lj_arch.h`
  with `TARGET_CC`); passing `TARGET_LJARCH=...` alone is not complete.
- `CROSS=<prefix>` prefixes target tools (`$(CROSS)gcc`, `ar`, `strip`).
  `HOST_CC` builds host `minilua`/`buildvm` and must match target pointer size;
  32-bit targets on x64 need `HOST_CC="gcc -m32"` or a runnable 32-bit host
  compiler, while 64-bit targets need a 64-bit host.
- Every isolated copy gets a numeric `.relver` materialized from
  `SOURCE_DATE_EPOCH`, `git show -s --format=%ct`, or an already-numeric
  `.relver`; build logs and smoke `-v` are required to contain `2.1.<epoch>`
  and must not contain `ROLLING`/`$Format` warnings.
- Static validation uses clang `-target <triplet>` when validated, otherwise a
  best-effort host gcc forced-target fallback with correct ABI defines
  (`-U_LP64` for ppc32, `_MIPS_SIM` for mips/mips64, `__ARM_EABI__`/VFP/ARCH
  for arm) and verifies `LJ_ARCH_NAME`, `LJ_ARCH_BITS`, `LJ_ARCH_ENDIAN`,
  `LJ_GC64`, and `LJ_HASFFI` rather than just `LJ_ARCH_NAME`. If no validated
  preprocessor is available the target `SKIP`s honestly.
- Static validation checks both `vm_<arch>.dasc -> host/buildvm_arch.h`
  (DynASM) and `buildvm -> lj_vm.S` + generated headers; a real dasc/buildvm
  error is `FAIL`, never faked as pass. Missing qemu only `SKIP`s the smoke.
- `zig cc` is probed when present (`-target ...-linux-musl`,
  `BUILDMODE=static`, `TARGET_LDFLAGS=-static`); it is untested where zig is
  absent. QEMU user mode runs only `-v` + a tiny Lua smoke, not the full gate.

### `matrix.sh`

| Variable | Default | Meaning |
|---|---|---|
| `V3_MATRIX_VARIANTS` | `default noffi gc64` | space-separated subset of variants |
| `V3_JOBS` | `2` | make jobs |
| `V3_MATRIX_BUILD_TIME` | `600` | per-build timeout seconds |
| `V3_MATRIX_TEST_TIME` | `120` | per-smoke-test timeout seconds |
| `V3_MATRIX_KEEP_BUILD` | `0` | `1` keeps copied build trees/logs |
| `LUAJIT_ARENA` / `V3_TESTS_DIR` | unset | optional arena luajit3 suite smoke |

Each variant uses its own cleaned copy (never touches the worktree build):
`default` (no extra `XCFLAGS`), `noffi` (`-DLUAJIT_DISABLE_FFI`), and `gc64`
(`-DLUAJIT_ENABLE_GC64`; asserts `build.gc64=1`). Every build checks numeric
version materialization and no `ROLLING`, runs a runtime
`jit.util.vmstats().build`/FFI smoke, runs focused `test/v3` tests in default
and `-joff` (including no-FFI-guarded idiv/compound/syntax tests), and runs
the arena luajit3 suite if present. Default target is native x64; other hosts
print a clear `SKIP`.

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
| `ASAN_DETECT_LEAKS` | `0` | `1` enables runtime `detect_leaks=1` (LeakSanitizer) |
| `ASAN_OPTIONS` / `UBSAN_OPTIONS` | `detect_leaks=$ASAN_DETECT_LEAKS` / `print_stacktrace=0` | runtime overrides |

Build flags are `BUILDMODE=static XCFLAGS='-fsanitize=address,undefined
-fno-omit-frame-pointer' LDFLAGS='-fsanitize=address,undefined'`. `LDFLAGS`
carries the sanitizer runtime (XCFLAGS alone is not in `TARGET_ALDFLAGS`).
Host `minilua`/`buildvm` are sanitized too, with `ASAN_OPTIONS=detect_leaks=0`
during build because one-shot `buildvm` intentionally leaks allocations.

Isolated copies get a numeric `.relver` and are version-checked. Tests run
from the copied build root with cleaned `LUA_PATH`/`LUA_INIT`; coverage
includes pattern (`pattern_*.lua`/`fix_pattern_*.lua`, excluding
`pattern_bench.lua`), GC (`gc_*.lua`/`fix_gc_*.lua`), FFI
(`ffi_*.lua`/`fix_ffi_*.lua`), Global+ (`global_plus_*.lua` plus
`fix_global_plus.lua`; excludes `global_plus_microbench.lua` and the
child-stdio-asserting `global_plus_cli.lua`/`global_plus_linter.lua` whose
captures recover-mode UBSan stderr would contaminate), instrumentation
(`instr_*.lua`/`fix_instr_*.lua`), `serializer_*.lua`, syntax
`test_audit_subset.lua`, `test_compound3.lua`, `test_idiv_bitmm.lua`,
`test_namedvararg.lua`, `test_syntax_edges.lua`, `ctfe_core.lua`,
`run_gc_tests.lua`, and `v3/tests/jit_*.lua`, then selfhost (including
host-only tests). Any `AddressSanitizer`/`LeakSanitizer` output or nonzero rc
fails; `ASAN_DETECT_LEAKS=1` makes leak findings fail. UBSan recover-mode
diagnostics are counted and tolerated unless `V3_ASAN_STRICT_UB=1`.

### `doc_check.sh`

No environment variables; verifies required V3 docs and scans V3 markdown for
stale claims (obsolete base commit references, unpushed/no-push wording, old
selfhost sizes/counts, unmerged wording, obsolete error-location prefix claims,
nonexistent audit-report references, old prototype/JIT-fallback flag claims).
It is wired into the
gate with `V3_CHECK_DOCS=1`; failures list exact `file:line:content`. It may
fail on non-tooling docs until the later docs pass updates them.

## GitHub Actions

`.github/workflows/v3.yml` has five jobs:

1. `x86_64-gate` — shell syntax checks, full `ci.sh` (clean build + gate +
  test/v3 + selfhost), plus quick-mode and strict-external self-tests with
  `LUAJIT_ARENA=/nonexistent/luajit-arena`.
2. `arena-bench` — optional benches/LJ3 when repository variable
  `LUAJIT_ARENA` points to an existing arena; otherwise clear SKIP.
3. `cross-arch` — matrix `x64 arm64 arm x86 ppc mips mips64` with matching apt
  cross/QEMU packages and `crossbuild.sh`.
4. `build-matrix` — `v3/scripts/matrix.sh` (default/no-FFI/GC64).
5. `sanitizer` — `asan.sh` (ASan/UBSan, default leak off).

Permissions are `contents: read`; checkout uses `persist-credentials: false`;
no secrets/caches are used. CI relies on apt/network access for toolchains.

## Known limitations

- External arena is not part of this repository; on a clean CI runner arena
  suites/benches `SKIP` unless configured.
- Full cross builds/QEMU and `zig cc` are environment-dependent; the host-gcc
  fallback is validated macro-checked but still best-effort target
  preprocessing, not a target C compiler. PPC64 is unsupported by this source.
  Static VM generation does not replace architecture runtime semantics tests.
- ASan/UBSan runtime tests run both `-joff` and default JIT; UBSan recover mode
  reports pre-existing core diagnostics unless `V3_ASAN_STRICT_UB=1`;
  `global_plus_cli.lua`/`global_plus_linter.lua` are excluded for that reason.
  LeakSanitizer is off by default (`ASAN_DETECT_LEAKS=1` enables it). Sanitized
  JIT mcode is not instrumented by ASan. `jit_stats_multistate.lua` compiles a
  C harness against the copied build's `src/libluajit.a`, honoring
  `V3_TEST_CC`/`V3_TEST_CFLAGS` (set by `asan.sh`) and `TMPDIR`.
- `gate.sh` runs `test/v3` and `v3/tests` whenever present; full gate keeps all
  39 `test/v3` scripts including internal benchmarks. Quick mode
  (`ci.sh --quick`/`V3_QUICK=1` or `V3_CHECK_INTERNAL_BENCH=0`) skips
  `pattern_bench.lua` and `global_plus_microbench.lua` with clear SKIP lines.
- `doc_check.sh` currently fails on stale claims owned by the later docs pass;
  run `V3_CHECK_DOCS=0 ./v3/scripts/ci.sh --quick` for focused code validation
  until those documents are updated.
