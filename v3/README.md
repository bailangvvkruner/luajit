# LuaJIT v3 experimental tree (`v3/`)

This directory contains the experimental LuaJIT v3 work built on top of the
official LuaJIT 2.1 HEAD (`b82d612`). It follows Mike Pall's LuaJIT 3.0 / #1092
directions using the official C + DynASM + Lua code base and style. It does
**not** claim an official "LuaJIT 3.0" release or a finished #1092 rewrite:
this is a runnable vertical slice of syntax, GC, pattern, JIT, FFI, debug,
self-hosted SSA, standalone seed, CTFE, serializer, and tooling work with
explicit limits.

Current branch for this README: `v3-integ` at **`74d3e9a4`** after the verified
XI-SSA M8 merge (frozen candidate `b9129a08`, W3 PASS `5414d086`, merge
`17008d55`, cleanup correction merge `2b186c5e`, lead docs `1693ccd5`), the
post-M8 G2d benchmark/timing follow-up merge (`9c0b8763`) and G4 docs cleanup
merge (`74d3e9a4`); not #1092 consensus. It includes the enhancement,
docs-sync, selfhost TCO/host-reentry merges, XI-SSA M0–M8/preload, standalone
seed M0a/M0b/M0c, and platform policy Stage A/C history plus Stage B removal
(obsolete x86/arm/ppc/mips/mips64 VM/DynASM/emitter/disassembler backends
deleted; only x64 GC64 and provisional arm64 remain buildable; legacy non-GC64
x64 rejected). M3–M8 are opt-in x64 closed root-trace slices: numeric loops
(M3), read-only table loads (M4), acyclic branch/PHI coverage (M5, prerequisite
not a measured fallback-gain proof), effect-safe raw table stores (M6), bounded
numeric-string arithmetic coercion (M7), and effect-free outer + pure numeric
helper call (M8); complete unified IR/VM replacement, general call-frame/whole-
call deopt, per-iteration allocation/GC escape, and `CAT`/`LEN` remain open.
A **historical/frozen** follow-up validation branch `v3/qemu-arm64-runtime`
(based on `9990ca23`, fix commit `f6fbcfe1`) records ARM64 QEMU runtime
validation of the retained provisional ARM64 backend: clean cross build,
`test/v3/run.sh` 58×2=116 RC=0 under QEMU, M0–M4/preload differentials PASS,
and same-tree x64 regression 116/116 RC=0; this is not current x64 capability
and remains frozen during the x64-first track; see
[`docs/ARM64_QEMU_VALIDATION.md`](docs/ARM64_QEMU_VALIDATION.md). Stage A/C-era
reports and verification runs are recorded in `coord/` and
`docs/PLATFORM_BASELINE.md` (historical where they predate Stage B). Selfhost now has **19 test files: 16 guest differential tests + 3
host-only tests** (host default == `-joff`: 391 lines); full selfhost
`run_tests.sh` takes about 469s on the development host, so the gate defaults
are `V3_SELFHOST_TIMEOUT=300` / `V3_SELFHOST_WRAP_TIMEOUT=900`.

## 1. Branch / commit architecture

| Ref / commit | Role |
|---|---|
| `b82d612` (`v3-base`) | Official LuaJIT 2.1 HEAD baseline |
| `37b5d96`, `8838644`, `ec60bea`, `1184e50`, `403d56a`, ... | Original feature merges (syntax, GC, Global+, pattern, selfhost, FFI, JIT, instrumentation, serializer, CTFE, tooling) |
| `ea8decd` | First integration/audit wave (fixes, cross-arch statics, no-FFI, docs/CI hardening) |
| `1622532` | Merge selfhost v3 syntax (`v3/enhance-selfhost-syntax`, `b1bdc5d`) |
| `d3e4b8e` | Merge FFI 128-bit bitwise/shift/div/mod (`v3/enhance-ffi128-ops`, `8717338`) |
| `75276e2` | Merge non-x64 bitop metamethod fix + dump loader hardening (`v3/fix-critical2`, `148567c`, `a87d5c9`) |
| `3e1503c` | Merge selfbuild fixed point / IR codec / C2 stage3 (`v3/enhance-selfbuild-fixedpoint`, `22f85d6`) |
| `81f42a1` | Merge build/gate/matrix/ASan/crossbuild/doc_check hardening (`v3/enhance-tooling-repro`, `cccecc1`) |
| `b8408fc` | Merge JIT frontier recording + fallback budget (`v3/enhance-jit-frontier`, `1b732ae`) |
| `00e32a3` | Merge selfhost pruned PHI / VM plans / shared constants (`v3/enhance-selfhost-phi`, `0f6f848`) |
| `0b85961` | Merge pattern/CTFE memory accounting (`v3/enhance-pattern-ctfe-accounting`, `0891dc4`) |
| `d8afea0` | Merge GC caught-OOM flag restoration + matrix test (`v3/enhance-gc-matrix`, `533593e`) |
| `97bd03b` | Merge serializer envelope v1, C decoder hardening, fuzz (`v3/enhance-serializer-envelope`, `207a6cc`) |
| `b79704e` | Merge final documentation sync (`v3/docs-final-sync`, `9c27068`): `v3/README.md`, stale-claim fixes, `doc_check.sh` 0 failures |
| `0ff2f0a` | Merge selfhost TCO + global host-reentry budget + internal chunk filter (`v3/enhance-selfhost-tco`, `110cf84`) |
| `2744c2e` | Final docs/timeout sync on top of TCO merge: selfhost gate/ASan budgets, final counts, V3_STATUS verification records |
| `2e097d4` | Merge XI-SSA M0 executable unified IR slice + independent verification (`v3/core-xi-ssa`; `97537b0`/`daf508f`/`07c30e8`/`eaf2d59`/`08d0eaf`) |
| `9af9291` | Merge XI-SSA UBSan null-memset fix + control-flow doc update (`v3/core-xi-ssa`, `87ed571`) |
| `54b0b74` | Merge XI-SSA M1 real values/strings/tables/guards + independent verification (`v3/core-xi-m1`/`v3/core-xi-m1-verify`; `4f74207`/`6a78100`/`5c306e6`/`3d6b80a`/`89d0bba`) |
| `52272a4` | M1 docs/counts sync: root README, v3/README, V3_STATUS, V3_DESIGN, CI_GATE, scripts/README, doc_check required docs |
| `a59ea36` | Merge selfhost standalone seed M0a kernel/generator + independent verification (`v3/core-seed-m0`/`v3/core-seed-m0-verify`; `1d3434c`..`c9ec638`) |
| `e6e9477` | Seed M0a docs/counts sync |
| `06c3c99` | Merge XI-SSA M2 read-only upvalues/strict nested calls/fixed returns + independent verification (`v3/core-xi-m2`/`v3/core-xi-m2-verify`; `08edfd8`/`13e36a9`/`4a0ddb6`/`079e6ce`) |
| `ab73b35` | Merge selfhost seed M0b generic VM engine/data + kernel frames/closures + independent verification (`v3/core-seed-m0b`/`v3/core-seed-m0b-verify`; `2793a38`/`4da1ff7`/`1e2ce34`) |
| `v3/core-seed-m0c` | Opt-in canonical external `VmProgram` loader (`--program`/`--load-program`), deterministic `LJ3VM` binary emitter (`ssa2c.lua --prog`/`.vmprog`), validated bounds/invariants/CRC-32/owned libc loader, `SEED_PROG`/Makefile `PROG`, M0c tests/docs; default M0b compiled-in route unchanged (implementation commits `dc8374f`,`e941b0d`) |
| `v3/platform-baseline-policy` | Stage A platform policy (historical): manifest/helper, default build rejection of obsolete targets + legacy non-GC64 x64, crossbuild/CI cutover (x64/arm64), policy tests; no backend deletion or new baseline backend |
| `v3/platform-baseline-probe-fix` | Stage C platform capability placeholders/probes + fail-closed manifest schema validation; all capabilities `implemented=0`, RV64 explicit unimplemented negative check, 70-check policy suite (initial Stage C candidate 55 checks; historical before Stage B) |
| `v3/platform-baseline-remove` | Stage B platform-baseline removal (merged into `v3-integ` `e337d4ba`, based on `dab1c711`; experimental, not #1092 consensus): deletes obsolete x86/arm/ppc/mips/mips64 VM/DynASM/emitter/assembler/target/disassembler backends and console build scripts, trims host buildvm/core conditionals to x64+arm64, removes the legacy non-GC64 x64 path, makes `LUAJIT_ALLOW_OBSOLETE_TARGET` ineffective, updates crossbuild/policy tests/docs; x64 GC64 + provisional arm64 only; 72-check policy suite |
| `v3/core-xi-preload` | XI-SSA canonical preload/serialization tooling: `xi.dump`/`xi.preload`, `XIB1` LE blob + CRC-32 + prototype fingerprint, strict decode/verify, tests/docs; not M3 shared JIT |
| `4e4390b` | Merge platform baseline policy Stage A + policy tests/crossbuild/CI cutover (`v3/platform-baseline-policy`; `f3d638b`) |
| `a21c347` | Merge XI-SSA canonical preload/serialization tooling (`v3/core-xi-preload`; `7d9d454`): `xi.dump`/`xi.preload`, `XIB1` blob + CRC-32 + prototype fingerprint, strict verify; not M3 JIT |
| `v3/core-xi-m3` | XI-SSA M3 branch merged into `v3-integ` (based `b7f064a`): `LXIR_VERSION=4`/`XIB1` format 2 def→slot/natural-loop metadata, independent verifier/selftest negatives, opt-in `xi.jit.compile`/`xi.jit.stats`, XI-built closed numeric-loop root traces via the standard trace state machine/optimizer/assembler with snapshots/deopt and side-trace blocking; original candidate FAIL on 2 independent probes (forged preload constant, JIT-patched dump), fixed on integration; integrated tree PASS (independent 909-check diff + 674-check trace audit) |
| `v3/core-xi-m4` | XI-SSA M4 branch based on `v3-integ` `dab1c711`, merged (`7b0264f5` + verifier `9ccbe1e3`, merge `e536eae3`): read-only table loads in verified closed numeric-loop traces — `TGETS`/`TGETB`/numeric-key `TGETV`, outside-loop TAB bases with metatable-null guard, raw `RecordIndex`/table-PC snapshots, numeric normalization/clean abort; no serializer/M2/recorder/trace core change; independent verifier harness `test/v3/xi_ssa_m4_diff.lua` 2046 checks, updated M3 diff 918 checks, `v3/verify_m4/` trace audit 1343 + source/docs audit 69, `XI_SSA_M4_PROOF.md`; candidate independent PASS; integrated-tree result recorded in proof |
| `v3/qemu-arm64-runtime` | Historical/frozen ARM64 QEMU runtime validation/fix branch based on `v3-integ` `9990ca23` (code/test commit `f6fbcfe1`): fixes appended normal-opcode dispatch ranges (`BC_IDIV`/`BC_COMPOUND`/`BC_VARGT` vs `BC_FUNCF`/call-hook slots), `vm_arm64.dasc` trace-exit hook static dispatch (`TMP1`), dual-number FFI bitop operand reads, XI dual-number ADD/SUB/MUL/MOD/UNM integer semantics, and dual-number serializer/preload differential expectations; clean ARM64 cross build 0 warnings/errors, QEMU `test/v3/run.sh` 58×2=116 RC=0, M0–M4/preload diffs 13410/8442/5262/1131/918/2046 PASS both modes, same-tree x64 regression 116/116 RC=0; not a new baseline backend, RV64 remains untested; see `docs/ARM64_QEMU_VALIDATION.md` |
| `v3/x64-m8` (verified candidate `b9129a08`, W3 PASS `5414d086`, merge `17008d55`) | Based on M7 merged tree `c4134e23`: bounded #2 `call_helper_loop` effect-free outer + pure numeric helper call slice (P0 pure-helper predicate/sidecar/M2 strict execution + guarded JIT helper inline). Runtime frame `SLOAD`/guarded `UREFC`/`ULOAD`/`EQ` check the helper closure at exact GETUPVAL source PCs; helper arithmetic inlined with official IR/folding, no calls/allocs/stores/tables/strings/barriers/side traces; unchanged `LXIR_VERSION=4`/XIB1 format 2/flags/serializer; M2 eligible shape zero fallback/deopt (`executed=1`, `xi_insns=26015`), XI JIT single loop root trace (`ir=41`/`mcode=368`), `-joff` accepted no trace; noneligible effectful/call wrappers entry-fallback before any XI instruction/effect (revision-1 `05562798` replay FAIL fixed and preserved); W2 test `xi_ssa_m8.lua`; W3 diff `425/0` dual-mode stdout SHA `76eba05b…ce0e`, trace 153/0, IR 138/0, source/docs 139/0, pre-S2 46/0, full `run.sh` 66×2=132, stress 930/0, ASan 67×2=134, checkhook 32/0; lead build binary `LuaJIT 2.1.1798373001` sha `f954e87e…d283`, core/probe/aux/gate PASS; merged into `v3-integ`; cleanup correction in `XI_SSA_M8_PROOF.md`; no general call-frame/whole-call deopt or #4/#5/default-promotion/performance claim |
| `v3/x64-bench-m8` (G2d done) | Post-M8 W1 benchmark/timing follow-up commit `58c4d6a1` (merge `9c0b8763`, base `1693ccd5`): unchanged workload/driver/schema; clean candidate binary `LuaJIT 2.1.1798373001` sha `f954e87e…d283`, reference `LuaJIT 2.1.1795877850` sha `36aa6b39…1998`; QUICK+ref `108 ok=62 skip=46 fail=0`, timing `REPEAT=3+ref 324 ok=186 skip=138 fail=0`; `call_helper_loop` checksums `46686`/`23316951`, M2 zero fallback/deopt `executed=1` `xi_insns=26015`/`13000015`, XI JIT single loop trace `links_loop=1`/`trace_count=1`/`ir=41`/`mcode=368`, `-joff` no trace; M6/M7/numeric/table_read/branch_phi regressions exact; #4/#5 honest rejects; host load `0.04/0.19/0.75`, timing `0.45/0.29/0.73`→`0.46/0.31/0.73` (low-load shared-host indicative only, no speedup/C4 claim); artifacts `v3/bench/results/x64_m8_*`, logs `coord/x64/bench_logs/m8_*`, cleanup `DOCKER_MATCHING=NONE`/`PS_MATCHING=NONE`; W1 self-run evidence reviewed/merged by lead, W3 verification not applicable to bench/docs-only follow-up |
| `v3/x64-g4-docs` (G4 cleanup done) | Convergence/documentation cleanup commit `219cd088` (merge `74d3e9a4`, base `1693ccd5`; docs-only, no src/test changes): shared README/V3_STATUS/CI_GATE/V3_DESIGN/ROUTE_REVIEW/X64_CONVERGENCE_SPEC provenance/labels/historical banners and current-state pointers; prior audit estimates clearly labeled from `coord/x64/GOALS.md`/ledger; counts preserved 66 scripts/20 xi/quick 64/default 132/ASan 67×2=134; doc_check 0 failures; source/docs audit 139/0 |
| `v3/x64-m9` (W2 candidate; W3 independent verification pending) | Branch from base `fc35335e` on `v3/x64-m9`: bounded #4 body-local `TNEW` fixed-array raw-access loop JIT for unchanged `table_alloc_loop`; only `src/lj_xi_lower.c`/`src/lj_xi_jit.c` core source edits; official `IR_TNEW`/`lj_record_idx`/`IR_AREF`/`IR_ASTORE`, fixed in-capacity array keys and pending forwarding, recording-only rooted shadow with complete abort cleanup, exact source-PC snapshots/no replay, unchanged `LXIR_VERSION=4`/XIB1 format 2/serializer/flags; retained M8 rejection literals; pre-S2 probe passed default and `-joff` (`coord/x64/m9_impl_logs/003`–`004`); candidate test `xi_ssa_m9.lua` and doc `XI_SSA_M9.md`; candidate-only counts 67 scripts/xi 21/quick 65/default 134/ASan 68×2=136; W3 verifier harness/proof and lead merge are on the verifier/lead branches; report `coord/x64/m9_impl.md`; no general #2/#4/#5/performance/default-promotion/full-3.0 claim |
| `v3-integ` | Current integration head `74d3e9a4` (+ lead docs): M8 merge `17008d55` + W3 cleanup-correction merge `2b186c5e` + lead docs `1693ccd5` + G2d merge `9c0b8763` + G4 docs cleanup merge `74d3e9a4`; XI-SSA M0–M8 (M5 `0768bdbf`/`a66eb404`, M6 `8d9f006a`/`8c7693c0`, M7 `defa2d93`/`86a39224`, M8 `b9129a08`/`5414d086`), C1/C2 evidence (`82174ad3`, `156dde12`), canonical preload format 2, standalone seed M0a/M0b/M0c, platform policy Stage A–C, Stage B obsolete-backend removal, full prior feature set; M8 lead remote validation: clean build `LuaJIT 2.1.1798373001` sha `f954e87e…d283` 0 warnings/errors, M8 diff 425/0 both modes identical stdout SHA `76eba05b…ce0e`, trace 153/0, IR 138/0, source/docs 139/0, pre-S2 46/0, full `run.sh` 66x2=132 PASS, gate ALL PASS, policy 72/0, seed PASS; G2d timing follow-up artifacts/evidence recorded (low-load shared-host indicative only, no speedup/C4); integrated-tree counts 66 scripts / xi 20 / quick 64 / default 132 invocations / ASan 67 files x2 = 134; this W2 M9 candidate branch has candidate-only counts 67 scripts / xi 21 / quick 65 / default 134 / ASan 68 files x2 = 136 (W3 independent verification pending) |

See [`docs/V3_STATUS.md`](docs/V3_STATUS.md) for the full feature-branch table,
reported validation provenance, and detailed remaining gaps.

## 2. Feature matrix (final integration tree)

| Area | Status at base | Entry point / docs | Key limits / notes |
|---|---|---|---|
| XI-SSA executable unified IR (M0–M8) | M0: opt-in per-function CFG-SSA sidecar bytecode→CFG/dominators/PHIs→immutable `LXIR`, verifier, bytecode-free C interpreter over real `TValue` slots, numeric scalar/control flow, entry fallback. M1: general Lua `TValue`, string constants via proto KGc index, local tables `TNEW`/`TDUP` (template tables via proto KGc index + `lj_tab_dup`), raw `TGETS/TGETB/TGETV/TSETS/TSETB/TSETV`, entry numeric/table-read guards, runtime guards + safe mid-run fallback (effect-free external invariant), `lj_gc_barriert` write barriers and stack-slot rooting. M2: `LXIR_VERSION=3`, read-only `BC_UGET` live open/closed upvalue reads, strict XI-to-XI nested fixed-arg calls (arbitrary fixed nargs, 0/1 results; wrapper-only target; guard/non-wrapper/depth abort → original caller once; depth cap 64), fixed `RET0/RET1/RETN` exact multi-returns/nil/truncation, verifier/selftest extensions, stats preserved. Preload tooling: canonical `XIB1` `xi.dump`/`xi.preload` with LE encoding, CRC-32, canonical template-table/bytecode prototype fingerprint, verifier-gated attachment and re-lowering provenance; stats untouched; `string.dump` still carries no sidecar. M3 (`v3/core-xi-m3`, merged + integration fixes; independent verification PASS on integrated tree after fixing candidate forged-preload/JIT-patched-dump/CFG-bounds defects): `LXIR_VERSION=4`/`XIB1` format 2 def→slot and natural-loop metadata, verifier/selftest negatives, opt-in `xi.jit.compile(fn)`/`xi.jit.stats()` (separate counters), XI-built closed numeric-loop root traces via `lj_xi_jit.c` inside the standard trace state machine with snapshots/deopt, side-trace blocking and `-joff` preservation. M4 (`v3/core-xi-m4`, based on `dab1c711`): extends the same v4 sidecar/consumer with closed read-only raw table loads — outside-loop TAB bases with scalar slots/no metatable, `TGETS` string const, `TGETB` 0..255, numeric-key `TGETV`, typed `IRT_TAB`/`IRT_NUM` SLOADs, metatable-null guard, raw `lj_record_idx` (`idxchain=0`) with table-PC snapshots, numeric result normalization and clean nonnumeric abort; no serializer/M2/recorder/trace-core changes; not full tables/strings/calls/stores/side traces | `src/lj_xi*.{h,c}`, `test/v3/xi_ssa_*.lua` (21 in this W2 candidate tree; M0–M8 tests and independent verifier diffs plus M9 W2 candidate `xi_ssa_m9.lua`), `docs/XI_SSA_M0.md`–`docs/XI_SSA_M9.md`, `docs/XI_SSA_PROOF.md`, `docs/XI_SSA_M1_PROOF.md`, `docs/XI_SSA_M2_PROOF.md`, `docs/XI_SSA_PRELOAD_PROOF.md`, `docs/XI_SSA_M3_PROOF.md`, `docs/XI_SSA_M4_PROOF.md`, `docs/XI_SSA_M5_PROOF.md`, `docs/XI_SSA_M6_PROOF.md`, `docs/XI_SSA_M7_PROOF.md`, `docs/XI_SSA_M8_PROOF.md` | Not full #1092 XI-SSA: M3 handles a closed numeric-loop shape; M4 adds only closed read-only table loads (no stores/allocations/calls/globals/upvalues/metamethod trace ops/boolean PHIs/short-circuit headers/nested loops/side traces); no globals/varargs/closures/upvalue writes/multi-result CALL/CALLM/tail calls/RETM/metamethod execution/FFI/coroutine/`^`/`//`/bitwise/for/LEN/CAT/input-table writes/VM replacement; recursion >64 falls back; preload is explicit tooling, not automatic bytecode persistence or full shared JIT; x64 remote validation plus historical/frozen later ARM64 QEMU differential pass (`docs/ARM64_QEMU_VALIDATION.md`; RV64 untested); M5 closed branch/PHI scalar-loop prerequisite, M6 effect-safe raw table-store loop JIT, M7 bounded numeric-string arithmetic coercion, and M8 effect-free outer + pure numeric helper call all independently verified and merged (M5 `0768bdbf`/`a66eb404`; M6 `8d9f006a`/`8c7693c0`; M7 `defa2d93`/`86a39224`; M8 `b9129a08`/`5414d086`, merge `17008d55`); M8 resolves only the isolated effect-free pure-helper shape, while #2 general call-frame/whole-call fallback-deopt, #4 allocations/GC escape and #5 strings `CAT`/`LEN` remain open; M0 perf ~3.7x `-joff`, ~28x trace JIT |
| v3 syntax extensions (C) | Implemented: `//`/`//=`/`__idiv`, bitops and metamethods, compound assignments, named vararg `...name`, cdata/constants/errors | `src/lj_parse.c`, `test/v3/test_*.lua`, `doc/extensions.html` | Extended opcodes gated by `BCDUMP_F_EXT`. x64 JIT records `//`, numeric/bitwise compounds, and `..=`; `BC_VARGT` keeps `PROTO_NOJIT`; cdata/128-bit compounds fall back safely. `PROTO_BITOP` removed (legacy dump bit accepted/stripped); `PROTO_NOJIT` not serialized. |
| Pattern rewrite + memory accounting | Implemented: token compiler, fast/iterative matcher, bounded memo/backref/gsub budgets, TLS cache, heap fallback; pattern buffers now GC-accounted | `src/lib_string.c`, `docs/PATTERN_REWRITE.md` | No optional pattern JIT; extreme patterns may return `pattern too complex` earlier than classic Lua; memo/aux caps 16 MiB/8 MiB; selfhost pattern library is separate. |
| GC limits / profiling / hardening | Implemented additive GC API, allocator limits/emergency GC, meminfo/memprofile; caught-OOM flag restoration in finalizers/vmevents; GC matrix test | `docs/GC_API.md`, `test/v3/gc_*.lua`, `doc/extensions.html` | Extension, not a new GC algorithm; emergency GC skips finalizer/shrink; some baseline `lua5.1_test` `gc.lua` failure remains; `gc_matrix` covers weak/finalizers/limits. |
| Global+ scope | Implemented optional default-off load-time binding, require hoisting, linter | `--global-plus*`, `LUAJIT_GLOBAL_PLUS`, `luaJIT_setglobalplus`, `docs/GLOBAL_PLUS.md` | Default-off bytecode/dump compatibility preserved; non-serializable bound table/function constants make `string.dump`/`-b` reject gracefully; `PROTO_FFI` only for real cdata constants; same-chunk snapshots. |
| JIT telemetry / fallback frontier | Enhanced: per-state `jit.util.stats/statsreset`, `LUAJIT_JITSTATS`, `math.fmod`, `string.format("%s")`, `table.insert`, FNEW/UCLO, `//`, `..=`, `table.remove`, non-decimal `tonumber`; fallback budget test | `docs/JIT_FALLBACK.md`, `v3/tests/jit_*.lua` (9 tests) | Still trace JIT; governed fallbacks remain for local-upvalue FNEW/UCLO, `math.frexp`, pattern string functions, `table.sort`, coroutine wrap/yield, `print`, `BC_VARGT`, cdata/128-bit compounds, and trace limits. |
| FFI completion | 64-bit bitfields (GCC x86-64 layout, packed overhang, JIT loads/stores) + 128-bit conversions/compare/add/sub/mul/neg/bitwise/shifts/`/`/`%`/`//` | `docs/FFI_V3.md`, `test/v3/ffi_*.lua`, `test/v3/test_ffi128_ops.lua` | `^` power, `bit.*` on 128-bit, 128-bit bitfields, by-value 128-bit C ABI/callbacks, and specialized 128-bit JIT IR are unsupported (clean errors/fallback); #27/#28/#29/#57 not done. |
| Instrumentation / debugging | Limited subset: `debug.vmstate/vmstats`, `jit.util.vmstats`, extended `funcinfo`, assert dump, source-line breakpoints | `docs/VM_INTROSPECTION.md`, `test/v3/instr_*.lua` | Breakpoints are interpreter line checks with `PROTO_NOJIT` (not mcode patching); assert dump default off; new introspection schema is experimental. |
| Self-hosted SSA VM prototype | Pure Lua compiler, SSA IR/verifier, deterministic line/metadata dump, versioned binary IR codec v1, interpreter/builtins subset, stage0-3 bootstrap, all-module C0/C1/C2 fixed point, stage3 guest C2/nested VM2, pruned/forwarded PHIs, cached VM PHI plans, shared frame constants, v3 syntax slice, proper tail calls (`TAILCALL` frame reuse), global host-reentry budget (`max_reentry=256`) | `selfhost/README.md`, `docs/selfhost-ssa-report.md`, `docs/SELFHOST_SEED_M0.md` | Pure-Lua prototype runs on host LuaJIT (`loadfile`/io/os/arg, VM0, lib primitives); standalone seed M0a (separate row) only covers a generated guest CFG slice; no full guest VM/IR loader/bootstrap fixed point; incomplete builtins/GC/coroutines/io/os/debug/ffi/load; partial error metadata/traceback; v3 syntax only a slice; codec verify smoke binds host `ir0`; nested stage3 is slow (~105/178s default/`-joff`). |
| Selfhost standalone seed M0a | Built-time host LuaJIT + `v3/selfhost` compiler generates deterministic C from guest source/SSA (`v3/seed/ssa2c.lua`); standalone CLI `lj3_seed` links only libc and executes CFG ops over an owned kernel (`v3/kernel/`: heap/accounting, mark-sweep GC, explicit `KFrame` roots + temp root scopes, strings, raw tables); independent 144-check H-S1–H-S8 PASS | `docs/SELFHOST_SEED_M0.md`, `docs/SELFHOST_SEED_M0_PROOF.md`, `v3/seed/m0a_legacy/`, `v3/seed/verify/` | Historical archived vertical slice (base `e6e9477`): not official-bytecode VM/bootstrap fixed point or `dasc` removal; build still needs host LuaJIT as generator/oracle; narrow single-function/one-param/one-return subset, no calls/closures/globals/varargs/for/multret/coroutine/io/os/ffi/pcall; x86-64 Linux only; stop-the-world GC without barriers/weak/finalizers; runtime errors are process-fatal exit 2. |
| Selfhost standalone seed M0b (default) | Generic standalone C VM engine (`v3/seed/vm_engine.c`) compiled once, driven by deterministic data-only `VmProgram` from build-time `ssa2c.lua` (selfhost compiler + IR verifier); multiple functions, explicit call frames/multi-return/PHIs, closures/cells/mutable upvalues, recursion cap 256, tables/strings/ops, kernel `KFunc/KCell/KTuple` GC/roots; independent 366-check H-T1–H-T8 PASS, 9 custom guests share identical normalized engine code | `docs/SELFHOST_SEED_M0B.md`, `docs/SELFHOST_SEED_M0B_PROOF.md`, `v3/seed/verify_m0b/`, `v3/scripts/seed_check.sh` | Vertical slice, not official LuaJIT bytecode VM/bootstrap fixed point or `dasc` removal; build-time host LuaJIT generator/verifier/oracle still required; rejects TAILCALL/TCO/numeric for/TONUM/POW/IDIV/bitwise/varargs/globals/SETLISTM; CONCAT strings-only; 256-frame recursion cap differs from stock; x86-64 Linux only; stop-the-world GC without incremental/write barrier/weak/finalizer; OOM/type errors process-fatal; default route executes compiled-in generated data (M0c adds opt-in external loader in the next row). |
| Selfhost standalone seed M0c (opt-in external loader) | Canonical little-endian `LJ3VM` program binary emitter in `ssa2c.lua` (`--prog`/`.vmprog`/`.lj3vm`), validated runtime loader `v3/seed/vm_loader.{h,c}` (`--program`/`--load-program`; magic/version/CRC-32/section table/bounds/canonical slices/opcode/value/const/string/closure/PHI/term invariants) over owned libc metadata, `SEED_PROG`/Makefile `PROG`; default M0b compiled-in route unchanged | `docs/SELFHOST_SEED_M0C.md`, `v3/seed/vm_loader.*`, `v3/seed/test_m0c_loader.sh`, `v3/scripts/seed_check.sh` | Opt-in loader, still not official LuaJIT bytecode VM/bootstrap fixed point/`dasc` removal; build-time host LuaJIT generator/verifier/oracle still required; same narrow IR subset/x86-64/256-frame/STW GC limits as M0b; untrusted program files fully validated before execution (CRC-32 integrity, not authentication); default compiled-in M0b behavior unchanged. |
| CTFE prototype | Pure Lua sandbox evaluator with step/time/depth/memory/string/output limits, deterministic Lua-literal/JSON output, deterministic serialization budgets | `ctfe/README.md`, `docs/CTFE_PROTOTYPE.md`, `test/v3/ctfe_*.lua` | Cooperative in-process sandbox, not OS isolation; not wired into the C compiler/IR/JIT; independent encoder kept alongside serializer; no macro syntax or dependency graph. |
| Serializer prototype | Deterministic pure-Lua JSON, versioned/checksummed envelope v1 (`LJ3S`), C `lj_serialize.c` decoder bounds/count hardening, deterministic fuzz/mutation matrix | `serializer/README.md`, `docs/SERIALIZER_ENVELOPE.md`, `test/v3/serializer_*.lua` | Envelope is Lua-only (not integrated into C compiler/IR/selfhost/cache); C binary wire format unchanged/unversioned; single-frame/streaming/schema gaps; ADLER-32 not cryptographic. |
| Dump loader / compatibility | Hardened `lj_bcread.c` bounds/ULEB/counts/opcode operands; `dump_compat.lua` matrix; legacy `0x80` accepted/stripped; `BCDUMP_F_EXT` gating | `src/lj_bcread.c`, `test/v3/dump_compat.lua`, `docs/JIT_FALLBACK.md` | Extension dumps require v3-aware loader; old v3 loaders reject/NOJIT them; standard source/dump behavior preserved; malformed dumps rejected. |
| Tooling / reproducibility / CI | `gate.sh`, `ci.sh`, `asan.sh`, `matrix.sh`, `crossbuild.sh`, `doc_check.sh`, `platform_policy.sh`, `test_platform_policy.sh`, workflow template; isolated `.relver` materialization; Makefile deps/ARM asserts; matrix default/noffi/gc64 | `scripts/README.md`, `docs/CI_GATE.md`, `docs/PLATFORM_BASELINE.md`, `.github/workflows/v3.yml` | Current Stage B: obsolete x86/arm/ppc/mips/mips64 VM/DynASM/emitter/disassembler backends and host buildvm branches deleted; only x64 GC64 + provisional arm64 remain, legacy non-GC64 x64 rejected, `LUAJIT_ALLOW_OBSOLETE_TARGET` ignored. Crossbuild default `x64 arm64` (`pass=4 skip=1 fail=0 expected_removed=0 expected_unimplemented=0`), policy tests **72/72** (Stage C historical 70 checks; Stage A historical 36 checks), matrix `pass=60 skip=3 fail=0`; manifest schema validation fails closed on malformed/tampered/duplicate rows and capabilities are derived from the manifest; Stage C probes keep `x64-v3`/`arm64-crypto`/`rv64-rva23` at `implemented=0` with no fake backend, and historical all-target crossbuild `pass=14 skip=5 fail=0` predates the policy cutover. Historical/frozen provisional ARM64 QEMU user-mode validation is recorded (clean cross build, `run.sh` 58×2=116 RC=0, M0–M4/preload diffs PASS, same-tree x64 regression 116/116; `docs/ARM64_QEMU_VALIDATION.md`; not current x64 capability, frozen during x64-first), while `arm64-crypto` remains `implemented=0` and RV64 remains untested; ASan leak off by default; full cross-arch CI runtime matrix remains environment-dependent. |

## 3. Build and self-test quickstart

Prerequisites: Linux, `bash`, GNU `make`, a C compiler (`gcc` or `clang`),
coreutils `timeout`, and `git` for version derivation (or a pre-materialized
numeric `.relver`). No network access is needed except to install toolchains.
When sharing a builder host, wrap invocations in an external lock/timeout
(for example `flock /path/to/run.lock ...`); scripts are serial internally and
only `make` uses `-j$V3_JOBS`.

```sh
# Build from the repository checkout root
make clean && make -j"${V3_JOBS:-2}"
./src/luajit -v                      # expects LuaJIT 2.1.<commit-epoch>, not ROLLING

# Minimal correctness gate (missing external arena/benches are SKIP)
V3_CHECK_BENCH=0 V3_CHECK_LJ3=0 V3_CHECK_LJ2=0 V3_CHECK_51=0 \
  ./v3/scripts/gate.sh ./src/luajit

# Quick CI smoke: incremental build, test/v3 65 scripts x2 modes, 9 JIT tests
./v3/scripts/ci.sh --quick

# Full CI/gate with optional external suites (arena auto-probe or LUAJIT_ARENA)
V3_CHECK_LJ2=1 ./v3/scripts/gate.sh ./src/luajit
./v3/scripts/ci.sh

# Individual component tests
./src/luajit test/v3/test_compound3.lua
./src/luajit -joff test/v3/test_compound3.lua
./src/luajit test/v3/serializer_fuzz.lua && ./src/luajit -joff test/v3/serializer_fuzz.lua
./src/luajit test/v3/ctfe_core.lua && ./src/luajit -joff test/v3/ctfe_memory.lua
./src/luajit v3/tests/jit_fallback_budget.lua
LUAJIT=./src/luajit sh v3/selfhost/run_tests.sh
SEED_CHECK_ASAN=1 bash v3/scripts/seed_check.sh  # standalone seed M0b/M0c + kernel/GC checks
bash v3/seed/test_m0c_loader.sh                  # M0c external program loader tests (built seed)
bash v3/seed/verify_m0b/verify_m0b.sh            # independent M0b verifier (H-T1..H-T8)
# historical M0a verifier (base e6e9477 snapshot only): v3/seed/verify/verify_seed.sh

# Isolated build variants / sanitizers / cross checks
./v3/scripts/asan.sh                 # ASan+UBSan static copy; leak check off by default
ASAN_DETECT_LEAKS=1 ./v3/scripts/asan.sh
./v3/scripts/matrix.sh               # default / no-FFI / GC64 isolated copies
./v3/scripts/crossbuild.sh           # Stage B default x64 arm64; obsolete EXPECTED-REMOVED, rv64 EXPECTED-UNIMPLEMENTED
bash v3/scripts/test_platform_policy.sh  # Stage B deletion/override-rejected + Stage C schema/helper/build rejection/probes/crossbuild accounting

# Documentation consistency (must pass 0 failures)
bash v3/scripts/doc_check.sh
for f in v3/scripts/*.sh; do bash -n "$f" || exit 1; done
sh -n v3/selfhost/run_tests.sh && sh -n test/v3/run.sh
```

Test counts at this W2 M9 candidate tree (W3 independent verification pending;
`xi_ssa_m9.lua` and `XI_SSA_M9.md` are W2-owned; W3-owned
`xi_ssa_m9_diff.lua`/`XI_SSA_M9_PROOF.md` live on the verifier branch):
67 scripts / xi 21 / quick 65 / default 134 invocations / ASan 68 files x2 = 136.
Historical W3 M8 combined merged tree (verified candidate `b9129a08`
`xi_ssa_m8.lua` / `XI_SSA_M8.md` merged with verifier-owned
`test/v3/xi_ssa_m8_diff.lua`; W3 independent proof PASS `XI_SSA_M8_PROOF.md`,
merge `17008d55`) had 66 scripts / xi 20 / quick 64 / default 132 invocations /
ASan 67 files x2 = 134; historical candidate-only count was
65/19/63/130/66x2=132; historical verified M7 tree counts were
64/18/62/128/65x2=130, and verified M6 tree counts were
62 scripts / xi 16 / quick 60 / default 124 / ASan 63x2=126; runtime pass
results are recorded in `XI_SSA_M8_PROOF.md`, `XI_SSA_M7_PROOF.md` and
`XI_SSA_M6_PROOF.md`):

- `test/v3/*.lua`: **67 scripts** = syntax/dump 7, pattern 6, gc 8, global+ 9,
  instr 4, ffi 7, serializer 3, ctfe 2, xi 21 (`xi_ssa_m0`, `xi_ssa_m1`, `xi_ssa_m2`,
  `xi_ssa_preload`, `xi_ssa_diff`, `xi_ssa_m1_diff`, `xi_ssa_m2_diff`,
  `xi_ssa_preload_diff`, `xi_ssa_m3`, `xi_ssa_m3_diff`, `xi_ssa_m4`,
  `xi_ssa_m4_diff`, `xi_ssa_m5`, `xi_ssa_m5_diff`, `xi_ssa_m6`, `xi_ssa_m6_diff`,
  `xi_ssa_m7`, `xi_ssa_m7_diff`, `xi_ssa_m8` (verified candidate `b9129a08`),
  `xi_ssa_m8_diff` (verifier-owned), `xi_ssa_m9` (W2 M9 candidate)). Two are internal benchmarks
  (`pattern_bench.lua`, `global_plus_microbench.lua`); default gate runs all 67
  x default/`-joff` (134 invocations), quick/`V3_CHECK_INTERNAL_BENCH=0` runs 65 x2 (130) and skips
  the benchmarks; ASan selector 68 files x2 = 136.
  Deterministic stdout must match
  across modes except `pattern_redos.lua` and the two timing benchmarks.
- `v3/tests/jit_*.lua`: **9 tests** x default/`-joff`, rc-checked (some print
  mode-specific summaries).
- `v3/selfhost/tests/`: **19 files** = 16 guest differential tests
  (`01..13`, `16_v3_syntax.lua`, `18_phi_semantics.lua`, `19_stack_tco.lua`) + 3
  host-only harness tests (`14_verifier_bad_ir.lua` 64 checks,
  `15_compiler_negative.lua`, `17_ir_codec.lua` 49 checks); stage0..3 run in
  default/`-joff`.
- External arena: `luajit3_test` **11 passed**; `luajit2_test` reported
  **508 passed**; `lua5.1_test` has a pre-existing baseline `gc.lua` failure
  in this environment.

See [`scripts/README.md`](scripts/README.md) and [`docs/CI_GATE.md`](docs/CI_GATE.md)
for every environment variable, timeout, ASan matrix exclusion, and CI job.

## 4. v3 vs LuaJIT 2.1 compatibility

- **Default behavior**: standard Lua 5.1 and LuaJIT 2.1 semantics are
  preserved by default. Global+ is opt-in (`--global-plus*`,
  `LUAJIT_GLOBAL_PLUS`, C API); default-off bytecode was checked byte-for-byte
  against the baseline (reported 35/35 dumps identical, and baseline loading a
  Global+ numeric dump).
- **Versioning**: no official 3.0 version is claimed; builds report
  `2.1.<commit-epoch>` (scripts refuse `ROLLING`/unexpanded `.relver` in
  isolated copies).
- **Syntax/bytecode**: v3-only syntax extensions are additive; ordinary source
  dumps remain `BCDUMP_VERSION` 2 and append-only. Dumps using extended
  opcodes set `BCDUMP_F_EXT` and require a v3-aware loader; old v3 loaders
  reject those extended dumps, while the legacy `0x80` proto flag is accepted
  and stripped. `PROTO_BITOP` was removed from proto flags; `PROTO_NOJIT` is
  not serialized (loader reconstructs unsupported named-vararg fallback).
- **GC**: new `collectgarbage` options/C APIs are additive; existing options
  and KiB `count` semantics are unchanged. `string.rep` rejects invalid
  non-finite/out-`int32` repeat counts as intentional hardening.
- **FFI**: 128-bit support is explicitly partial: portable bitwise/shifts/
  `/`/`%`/`//` work, while `^`, 128-bit bitfields, by-value 128-bit C
  ABI/callbacks, and specialized 128-bit JIT recording remain unsupported.
- **Serializer / CTFE**: the C `string.buffer` wire format is unchanged and
  unversioned; the versioned envelope and JSON modules are pure-Lua opt-in
  prototypes; CTFE is a separate pure-Lua module/CLI.
- **Build variants**: default x64 is GC64; `LUAJIT_DISABLE_FFI` (no-FFI) is
  supported and exercised by `matrix.sh`. The legacy non-GC64 x64 path
  (`vm_x86.dasc`) was deleted in Stage B; `LUAJIT_DISABLE_GC64` is rejected by
  `src/Makefile`/`src/lj_arch.h` with a Stage B policy diagnostic, and
  `LUAJIT_ALLOW_OBSOLETE_TARGET=1` no longer restores any removed backend.
- **Non-x64 / target policy**: Stage B removed the obsolete x86/arm/ppc/mips/
  mips64 VM/DynASM/emitter/assembler/target/disassembler backends. Only x64
  GC64 (full native runtime validated) and provisional arm64 remain; a
  historical/frozen ARM64 QEMU user-mode validation record exists on the remote
  build machine (crossbuild `pass=4 skip=0 fail=0` with cross toolchain, clean
  build, full `test/v3` under `qemu-aarch64-static`, M0–M4/preload differentials,
  x64 regression; no physical-hardware/no new baseline/current x64 capability
  claim; frozen during x64-first) recorded in `docs/ARM64_QEMU_VALIDATION.md`. Without a cross toolchain `crossbuild.sh`
  still `SKIP`s ARM64 runtime and runs static generation only; RV64 RVA23 is
  policy-only `EXPECTED-UNIMPLEMENTED` (not built or run). Existing appended
  opcodes remain implemented in the retained x64/arm64 DynASM backends; no
  new x64-v3/ARM64 Crypto/RV64 backend is implemented.

## 5. Documentation index

| Document | Contents |
|---|---|
| [`docs/V3_STATUS.md`](docs/V3_STATUS.md) | Full status report, branch/commit table, feature counts, validation provenance, #1092 gaps |
| [`docs/ROUTE_REVIEW.md`](docs/ROUTE_REVIEW.md) | Historical route-audit snapshot (baseline `9990ca23`, M0–M4 scope): alignment with #1092, core gaps/risks, reviewability limits, papers/primary sources, historical next steps + post-M8 status addendum/ledger pointer |
| [`docs/X64_CONVERGENCE_SPEC.md`](docs/X64_CONVERGENCE_SPEC.md) | X64-first convergence specification: top post-M8 status snapshot/remaining blockers, staged LXIR/interpreter/trace/guard/deopt/fallback contract, milestones/exit criteria, missing pieces, explicit non-x64 freeze, historical M5 proposal marked resolved |
| [`docs/XI_SSA_M0.md`](docs/XI_SSA_M0.md) / [`docs/XI_SSA_PROOF.md`](docs/XI_SSA_PROOF.md) | XI-SSA M0 executable unified IR slice: API, accepted subset, non-goals, independent proof/hypotheses |
| [`docs/XI_SSA_M1.md`](docs/XI_SSA_M1.md) / [`docs/XI_SSA_M1_PROOF.md`](docs/XI_SSA_M1_PROOF.md) | XI-SSA M1 real values/strings/local tables/raw ops/guards/fallback contract, GC root/barrier argument, independent H11–H18 proof |
| [`docs/XI_SSA_M2.md`](docs/XI_SSA_M2.md) / [`docs/XI_SSA_M2_PROOF.md`](docs/XI_SSA_M2_PROOF.md) | XI-SSA M2 read-only upvalues, strict nested calls/abort safety, fixed multiple returns, independent H19–H27 proof |
| [`docs/XI_SSA_PRELOAD.md`](docs/XI_SSA_PRELOAD.md) | XI-SSA canonical preload/serialization tooling: `xi.dump`/`xi.preload`, `XIB1` format, prototype fingerprint/CRC/verifier checks, tests and limits (not the opt-in loop JIT consumer; M4 uses format 2 unchanged) |
| [`docs/XI_SSA_M3.md`](docs/XI_SSA_M3.md) / [`docs/XI_SSA_M3_PROOF.md`](docs/XI_SSA_M3_PROOF.md) | XI-SSA M3 v4 defslot/loop metadata, independent verifier, `xi.jit.compile`/stats API, closed numeric-loop XI→trace-IR mapping, snapshots/deopt, side-trace blocking and honest limits; independent proof (candidate FAIL on forged preload/JIT-patched dump; integrated tree PASS with 909-check diff + 674-check trace audit) |
| [`docs/XI_SSA_M4.md`](docs/XI_SSA_M4.md) / [`docs/XI_SSA_M4_PROOF.md`](docs/XI_SSA_M4_PROOF.md) | Historical XI-SSA M4 closed read-only table-load loop JIT slice: accepted/rejected shapes, M4 rejection messages, typed SLOAD/metatable-null guard/raw `lj_record_idx`/table-PC snapshots, numeric normalization/clean abort, safety invariants, tests and limits; merged independent verifier proof |
| [`docs/XI_SSA_M5.md`](docs/XI_SSA_M5.md) / [`docs/XI_SSA_M5_PROOF.md`](docs/XI_SSA_M5_PROOF.md) | XI-SSA M5 closed acyclic branch/PHI scalar control-flow loop JIT slice (frozen prerequisite, not measured fallback-gain proof): unchanged v4/format 2, acyclic interior CFG metadata, generalized eligibility/liveness, boolean/numeric PHIs, short-circuit guards, read-only table loads in arms, official trace builder/snapshots/clean abort; frozen candidate `0768bdbf` independently verified **PASS** by verifier `a66eb404` (M5 diff 1924 checks both modes identical stdout SHA-256 `6ae2787e...eae`, trace audit 904, IR metadata 163, source/docs 75, M3 918, M4 2042, full `run.sh` 120/120, determinism 400/100 + 5 full runs, stress 1400/0, ASan 61x2=122 with 0 ASan/LSan failures and tolerated recover-mode UBSan; earlier candidate `07f20bc9` FAIL history preserved; gate-compat addendum in proof) |
| [`docs/XI_SSA_M6.md`](docs/XI_SSA_M6.md) / [`docs/XI_SSA_M6_PROOF.md`](docs/XI_SSA_M6_PROOF.md) | XI-SSA M6 effect-safe raw table-store loop JIT slice (verified, merged `17a87fff`): frozen W2 candidate `8d9f006a`, independent W3 verifier PASS `8c7693c0`; raw body-only stores to outside-loop TNEW/TDUP/PARAM tables (`TSETV`/`TSETS`/`TSETB`), official `lj_record_idx` store/growth/barrier/metamethod paths, guard-before-effect + exact post-store snapshots/no whole-call replay, pending same-iteration readback forwarding, unchanged v4/format 2 and transient eligibility/param-store flags; M6 diff `1359/0` default/-joff identical stdout SHA `12df8a67...e22901`, trace audit `1739/0`, IR metadata `429/0`, source/docs `127/0`, full `run.sh` 62x2=124, W3 stress `840/0`, ASan 63x2=126 (0 ASan/LSan, recover-mode UBSan tolerated); `table_store_loop` n=200000 checksum `9999864` accepted XI trace (`trace_built=1`, `trace_aborts=0`), `-joff` accepted no trace; lead integrated remote validation PASS; x64-only, not full #1092/default-promotion/performance claim |
| [`docs/XI_SSA_M7.md`](docs/XI_SSA_M7.md) / [`docs/XI_SSA_M7_PROOF.md`](docs/XI_SSA_M7_PROOF.md) | XI-SSA M7 bounded #3 numeric-string arithmetic coercion loop JIT slice (verified, merged `aaff9a1c`): frozen W2 candidate `defa2d93`, independent W3 verifier PASS `86a39224`; official `lj_strscan_num`/`lj_vm_foldarith`, guarded `IR_STRTO` (`IRT_NUM`) with exact arithmetic-PC snapshots, no string stores/returns/PHIs/keys/comparisons/`CAT`/`LEN`/calls/allocs, unchanged v4/format 2/flags/serializer; M2 eligible closed-loop coercion zero fallback/deopt (`executed=1`, `xi_insns>14`), gate `fallback_coercion` checksums 500500/249125, XI JIT trace_built=1/abort=0/blacklist/penalties=0 single loop trace/patch, `-joff` compile no trace; M7 diff 1447/0 dual-mode same SHA, trace 208/0, IR 470/0, source/docs 152/0, stress 830/0, ASan 65x2=130; lead integrated remote validation PASS; x64-only, no #2/#4/#5/default-promotion/full-3.0/performance claim |
| [`docs/XI_SSA_M8.md`](docs/XI_SSA_M8.md) / [`docs/XI_SSA_M8_PROOF.md`](docs/XI_SSA_M8_PROOF.md) | XI-SSA M8 verified merged slice (merge `17008d55`; candidate `b9129a08`, W3 PASS `5414d086`, cleanup correction `394d733d`): bounded #2 `call_helper_loop` effect-free outer + pure numeric helper call via P0 pure-helper predicate/sidecar/M2 strict execution plus guarded JIT helper inline with runtime frame `SLOAD`/guarded `UREFC`/`ULOAD`/`EQ` at exact GETUPVAL source PC, official arithmetic IR/folding, no calls/allocs/stores/tables/strings/barriers/side traces, unchanged v4/format 2/flags/serializer; M2 zero fallback/deopt `executed=1`/`xi_insns=26015`, XI single loop trace (`ir=41`/`mcode=368`), gate checksums `46686`/`23316951`, noneligible effectful/call wrapper entry fallback fixes revision-1 replay FAIL; W3 diff `425/0` dual-mode stdout SHA `76eba05b…ce0e`, trace 153/0, IR 138/0, source/docs 139/0, pre-S2 46/0, full run.sh 66×2=132, stress 930/0, ASan 67×2=134, checkhook 32/0; rejects call+store/alloc/string and mixed/alloc/string_ops workloads honestly; no general call-frame/whole-call deopt, #4/#5/default-promotion/full-3.0/performance claim |
| [`docs/SELFHOST_SEED_M0.md`](docs/SELFHOST_SEED_M0.md) / [`docs/SELFHOST_SEED_M0_PROOF.md`](docs/SELFHOST_SEED_M0_PROOF.md) | Standalone seed M0a (historical/archived) kernel/GC/roots, build-time SSA→C generator, ELF/linkage boundaries, caps and independent H-S1–H-S8 proof |
| [`docs/SELFHOST_SEED_M0B.md`](docs/SELFHOST_SEED_M0B.md) / [`docs/SELFHOST_SEED_M0B_PROOF.md`](docs/SELFHOST_SEED_M0B_PROOF.md) | Standalone seed M0b (default): generic data-driven VM engine, guest IR schema, call frames/multi-return/closures/GC roots, caps and independent H-T1–H-T8 proof |
| [`docs/SELFHOST_SEED_M0C.md`](docs/SELFHOST_SEED_M0C.md) | Standalone seed M0c (opt-in): canonical `LJ3VM` external program format, validated loader bounds/invariants/ownership/error policy, generator/build/CLI integration, tests and honest limits; default M0b compiled-in route unchanged |
| [`docs/PLATFORM_BASELINE.md`](docs/PLATFORM_BASELINE.md) | Platform baseline policy Stage B+C: obsolete backend deletion and build-policy rejection, manifest/schema validation, capability placeholders/probes, crossbuild/CI accounting, validation and non-claims |
| [`docs/ARM64_QEMU_VALIDATION.md`](docs/ARM64_QEMU_VALIDATION.md) | ARM64 QEMU runtime validation/fixes on the remote Docker builder: environment/commands, binary SHA-256, full 58×2 test run, x64 regression, dispatch/hook/dual-number/XI fixes and honest limits |
| [`docs/V3_DESIGN.md`](docs/V3_DESIGN.md) | Design rationale, #1092 scope mapping, current feature/architecture status, honest boundaries |
| [`docs/CI_GATE.md`](docs/CI_GATE.md) | Gate/CI/matrix/ASan/crossbuild/doc_check behavior, environment variables, timeouts/locks, limitations |
| [`docs/JIT_FALLBACK.md`](docs/JIT_FALLBACK.md) | JIT telemetry/fallback governance, recording coverage, remaining NYI/fallback paths |
| [`docs/PATTERN_REWRITE.md`](docs/PATTERN_REWRITE.md) | Bounded pattern engine, ReDoS budgets, cache, memory accounting, benchmarks |
| [`docs/GC_API.md`](docs/GC_API.md) | `collectgarbage`/C GC limit, meminfo/memprofile, hardening, GC test matrix |
| [`docs/GLOBAL_PLUS.md`](docs/GLOBAL_PLUS.md) | Global+ binding rules, require hoisting, linter, dump/JIT policy, tests |
| [`docs/FFI_V3.md`](docs/FFI_V3.md) | 64-bit bitfields, 128-bit conversion/arithmetic/bitwise/shift/div/mod, unsupported areas |
| [`docs/VM_INTROSPECTION.md`](docs/VM_INTROSPECTION.md) | `debug.vmstate/vmstats`, assert dump, source-line breakpoints, C ABI |
| [`docs/CTFE_PROTOTYPE.md`](docs/CTFE_PROTOTYPE.md) | CTFE sandbox design, limits, serialization relationship, tests, limits |
| [`docs/SERIALIZER_ENVELOPE.md`](docs/SERIALIZER_ENVELOPE.md) | Envelope v1 format/API/errors, C decoder hardening, fuzz matrix, gaps |
| [`docs/selfhost-ssa-report.md`](docs/selfhost-ssa-report.md) | Selfhost SSA compiler/VM/IR codec/fixed-point/stage3 technical report |
| [`selfhost/README.md`](selfhost/README.md) | Selfhost quickstart, architecture, tests, timings, limits |
| [`ctfe/README.md`](ctfe/README.md) | CTFE CLI/API quickstart and limits |
| [`serializer/README.md`](serializer/README.md) | Serializer JSON/envelope API, C hardening, tests, remaining gaps |
| [`scripts/README.md`](scripts/README.md) | Script usage, environment variables, Docker/builder notes, limitations |
| [`../doc/extensions.html`](../doc/extensions.html) | User-facing LuaJIT extension docs including v3 syntax and GC API notes |

## 6. Honest #1092 gaps / long-term status

This tree is a runnable prototype collection, not the finished #1092 LuaJIT
3.0 architecture:

- **Full XI-SSA unified C engine / VM replacement**: M0 scalar slice, M1
  real-value/string/local-table/raw-op/guard/fallback slice, M2 read-only
  upvalue/strict nested fixed-arg call/fixed multi-return slice, plus M3–M8
  verified opt-in closed root-trace slices: numeric loops (M3), read-only table
  loads (M4), acyclic branch/PHI coverage (M5, prerequisite rather than measured
  fallback gain), effect-safe raw table stores (M6), bounded numeric-string
  arithmetic coercion (M7), and effect-free outer + pure numeric helper call
  (M8). This is not the full unified IR/VM replacement: no globals/varargs/
  closures/upvalue writes/multi-result CALL/CALLM/tail calls/RETM/metamethod
  execution/FFI/coroutine/`^`/`//`/bitwise/for/LEN/CAT/input-table writes, no
  general call-frame/whole-call deopt, no per-iteration allocation/GC escape or
  string JIT, no side traces, no automatic XI persistence (only explicit
  `xi.dump`/`xi.preload` canonical blob tooling). M8 only resolves the isolated
  pure-helper effect-free shape; general helper calls and whole-call fallback/
  deopt remain open. Recursion >64 falls back; M0 perf probe is ~3.7x slower than
  `-joff` bytecode and ~28x slower than trace JIT. The
  selfhost SSA compiler/interpreter remains a pure-Lua prototype on top of host
  LuaJIT; standalone **seed M0a/M0b/M0c** provide libc-only ELFs over an owned
  kernel/GC (M0a specialized CFG H-S1–H-S8; M0b generic data-driven VM with
  calls/closures/upvalues/multi-return H-T1–H-T8; M0c opt-in validated external
  `VmProgram` loader with deterministic `LJ3VM` program files and default M0b
  compiled-in route preserved), but none is an official-bytecode VM/bootstrap
  fixed point, build still needs host LuaJIT as a generator/verifier/oracle,
  and there is no host-independent bootstrap; partial error/debug metadata;
  TCO/host-reentry budget now implemented.
- **Cross-architecture runtime / platform baseline**: Stage B (experimental,
  not #1092 consensus) deleted the obsolete x86/arm/ppc/mips/mips64 VM/DynASM/
  emitter/assembler/target/disassembler backends and their host buildvm
  branches, leaving only x64 GC64 and provisional arm64; `src/Makefile`/
  `lj_arch.h` reject obsolete targets and legacy non-GC64 x64 with policy
  diagnostics, and `LUAJIT_ALLOW_OBSOLETE_TARGET=1` is ignored. Stage C retains
  fail-closed 11-field manifest schema validation, manifest-derived
  `capabilities`, and read-only x64-v3/ARM64 Crypto/RV64 RVA23 prerequisite
  probes with explicit `implemented=0` non-claims; crossbuild/CI default to
  x64+arm64 and report obsolete/rv64 honestly (`EXPECTED-REMOVED`/
  `EXPECTED-UNIMPLEMENTED`). x64 (default/GC64/no-FFI) and provisional arm64
  now have runtime validation; ARM64 was validated under remote Docker QEMU
  user-mode (crossbuild `pass=4 skip=0 fail=0` with cross toolchain, clean
  build, full `test/v3` 58×2=116 RC=0, M0–M4/preload differentials, x64
  regression 116/116; see `ARM64_QEMU_VALIDATION.md`), while static-only
  crossbuild behavior remains when the cross toolchain is missing. RV64 RVA23
  was not built/run and remains untested; x64-v3, ARM64 Crypto and RV64 RVA23
  backends/features are not implemented (`implemented=0`). Legacy `vm_x86` was
  deleted and is outside the support matrix.
- **FFI**: 128-bit `^` exponentiation, 128-bit bitfields, by-value 128-bit C
  ABI/callback support, specialized 128-bit JIT IR, packed overhang full
  support, and FFI issues #27/#28/#29/#57 remain open.
- **Pattern / GC / instrumentation**: no optional pattern JIT; pattern budget
  thresholds can reject extreme patterns earlier than classic Lua; GC work is
  API/accounting/hardening/flag-restoration rather than a new GC algorithm or
  finalizer/shrink redesign; breakpoints are interpreter line checks, not
  machine-code patching.
- **CTFE / serializer**: CTFE is a cooperative in-process sandbox and not
  integrated into the C compiler/IR/JIT (no macro system, dependency graph,
  or persistent cache); serializer envelope v1 is pure-Lua and not integrated
  into C/IR/selfhost/`string.buffer`; no cross-language schema registry,
  streaming/compression, or cryptographic authentication (ADLER-32 only).
- **Build/CI coverage**: `Makefile.dep` is manually maintained; historical/frozen
  ARM64 QEMU runtime validation was performed manually on the remote builder
  (not current x64 capability; not yet an automated per-commit CI runtime
  matrix), RV64 has no toolchain/backend,
  `LUAJIT_DISABLE_GC64` remains outside the supported matrix, LeakSanitizer is
  off by default, ARM64 QEMU did not run ASan/UBSan, and full ASan/cross/matrix
  runs are environment-dependent. Reported validation numbers in these docs
  are provenance-marked snapshots from the enhancement branches; docs-only
  passes ran `doc_check.sh` and shell syntax checks, not builds/tests.

For exact provenance and reproduction commands, see
[`docs/V3_STATUS.md`](docs/V3_STATUS.md).
