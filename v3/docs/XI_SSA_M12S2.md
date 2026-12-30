# XI-SSA M12-S2 bounded LEN/CAT whole-function LXIR v6 entry contract

This document describes the W2 implementation contract for M12-S2. It is an
implementation note, not independent verification evidence; W3 owns the
independent differential/negative harness and proof, and the tracker owns
compliance evidence.

## Scope and boundary

M12-S2 is a distinct runtime-only whole-function LXIR entry for bounded,
guard-checked raw `LEN` and guarded `CAT` fast paths on x64 GC64 Linux. It uses
official LuaJIT helpers (`lj_tab_len`, `lj_meta_cat`) only after all pre-effect
guards pass, never executes `lj_meta_len` from LXIR, and does not compose with
M12-S1 effect operations or any allocation/growth/barrier/upvalue/global-write
effect path.

LXIR version 6 (`LXIR_VERSION_V6 = 6`) carries two new opcodes,
`XI_OP_LEN = 33` and `XI_OP_CAT = 34`. XIB1 format 4 is the matching
single-frame wire format. M12-S2 runtime markers, metadata, and counters are
separate from M11-S1, M11-S2, and M12-S1 and are never serialized. Default
behavior, legacy M0-M12-S1 paths, legacy v4/v5 lowering/verification/dump/
preload bytes and diagnostics, and zero serialized LXIR flags remain unchanged.

W2 source files edited under authorization: `src/lj_xi.h`, `src/lj_xi.c`,
`src/lj_xi_lower.c`, `src/lj_xi_ser.c`, and `src/Makefile.dep` (dependency row
for the new `lj_meta.h`/`lj_buf.h`/`lj_strfmt.h` includes in `lj_xi.c`), plus
`test/v3/xi_ssa_m12s2.lua` and this note. No VM/core/GC/meta/str/buf/tab/
frame/debug/object/recorder/snap/opt/asm/trace file or `doc_check.sh` was
edited.

## API, identity, coexistence, and canonical counters

* `xi.m12s2.optin(f)` accepts a fixed-argument Lua function, attaches the
  runtime-only M12-S2 marker/metadata, and returns the exact original function
  identity (no wrapper, closure, or C frame). Repeating opt-in on an
  already M12-S2-active `(pt, xi)` is idempotent: same identity, no recompile,
  no metadata/registry mutation, and no `entry_compiled` increment.
* Existing v4/v5 sidecars, V5 callframe sidecars, and existing active or inert
  other-mode markers are rejected fail-closed without replacement or mutation.
  Unsupported prototype flags (`PROTO_VARARG`, `PROTO_CHILD`, `PROTO_FFI`,
  `PROTO_NOJIT`, `PROTO_ILOOP`) and out-of-contract opcodes/shapes fail closed
  as deterministic `nil, message` before attachment.
* Existing marker/registry consistency is enforced fail-closed: an active
  M12-S2 entry marker without its live metadata registry, or a live registry
  without its marker, is rejected without changing state.
* Cross-mode conflicts fail closed in every direction among M11-S1, M11-S2,
  M12-S1, and M12-S2. Rejecting a conflict increments only the called mode's
  `entry_rejected`, preserves the competing markers/registry/blob, and never
  activates two modes or silently downgrades one. Active M11/M11-S2/M12-S1
  runtime entries also decline dispatch if incompatible mode entry bits are
  present.
* `XI_F_M12S2_ENTRY` (512) is the runtime activation bit and is always paired
  with a live M12-S2 metadata registry entry. `XI_F_M12S2_VERIFIED` (1024) is
  inert provenance for byte-identical in-memory redump after Plan 4.4 preload
  clearing; it never activates entry execution, is never accepted from a blob,
  and is never serialized.
* `xi.m12s2.stats()` returns exactly these ten canonical keys, isolated from
  legacy `xi.stats`, `xi.m11.*`, `xi.m11s2.*`, and `xi.m12s1.*`:
  `entry_compiled`, `entry_rejected`, `entry_executed`, `entry_deopts`,
  `entry_guard_failures`, `entry_replays`, `entry_declined`,
  `entry_postcommit_deopts`, `entry_cat_commits`, `entry_len_commits`.
  `xi.m12s2.statsreset()` resets only M12-S2 counters.
  * `entry_compiled`: successful fresh/existing-v6 M12-S2 opt-in attachments
    (idempotent repeat and preload never increment it).
  * `entry_rejected`: M12-S2 opt-in rejections (including invalid argument,
    shape/version/marker/attach failures).
  * `entry_executed`: successful LXIR entries that reach the verified RET
    resume path.
  * `entry_deopts` / `entry_guard_failures`: pre-effect or post-effect guard
    failures inside an entered function that fall back to bytecode at exact
    source PC (both increment together).
  * `entry_replays`: remains zero by construction; committed effects are never
    replayed.
  * `entry_declined`: entry-level fail-closed declines before any LXIR effect
    (mode/registry/shape/GC state/hook/JIT/thread/allocator-limit/prototype
    flag/preflight mismatch).
  * `entry_postcommit_deopts`: subset of `entry_deopts` after at least one
    committed CAT in the current call.
  * `entry_cat_commits` / `entry_len_commits`: per-op successful CAT/LEN
    commits (LEN is pure and has no effect-ledger commit PC).

## R1/C7 strict V6 noncomposition

V6 lowering (`xi_op_supported_v6`), the V6 verifier, M12-S2 metadata
preflight/derive, and runtime entry accept only the existing non-allocating
subset plus `LEN`/`CAT`:

* Admitted: `PARAM`, `CONST` (nil/boolean/number/STR), `MOV`, `NOT`, `UNM`,
  arithmetic, primitive `EQ`/`NE`, ordered `LT`/`LE`/`GT`/`GE`,
  `BR`/`BRTRUE`/`BRFALSE`, raw `TGETV`/`TGETS`/`TGETB`,
  `GETUPVAL` (read-only), `LEN`, `CAT`, `RET0`/`RET1`/`RETN`.
* Rejected fail-closed before effects or attachment: `TNEW`, `TDUP`,
  `TSETV`, `TSETS`, `TSETB`, `SETUPVAL`, `CALL`, global/upvalue stores,
  calls, vararg/child/FFI, and any unknown/out-of-range opcode. V6 verifier
  rejects the out-of-contract effect opcodes with a deterministic diagnostic;
  lowering never emits them; preflight/derive independently reject them.
* Legacy v4/v5 lowering/verification keeps its old supported-opcode set and
  rejects `XI_OP_LEN`/`XI_OP_CAT` (33/34) with version-gated "v6-only" errors.
  Legacy `xi.compile` remains v4-only and rejects CAT/LEN prototypes and any
  existing v6 sidecar; legacy `xi.dump` remains v4 for no-sidecar compile.

## Admitted LEN and CAT semantics

`XI_OP_LEN`: `def` result, `a` source def, `b` source bytecode register `D`,
`imm = 0`, `srcpc = BC_LEN` PC. Verifier requires normalized `BC_LEN`,
`bc_d(ins) == in->b`, non-self-use, source def dominates/covers `D`, result
defslot covers `A` with one slot, result dtype NUM, source dtype not
`XI_T_OTH`. Runtime pre-effect guard accepts:

* string: raw `GCstr->len`, ignoring any string metatable (matching the VM
  `BC_LEN` fast path); result is stored with DUALNUM `setintV` or non-DUALNUM
  `setnumV((lua_Number)(int32_t)len)`;
* table with `tabref(tab)->metatable == NULL`: official `lj_tab_len(tab)`,
  matching the VM `BC_LEN_Z` path;
* everything else (non-str/non-table, table with any metatable including
  absent `__len`/`LJ_52` `nomm` or present `__len`): decline pre-effect at
  exact `srcpc` to original bytecode, which delegates to official
  `lj_meta_len`/errors.

LEN is pure: `effect_class = NONE`, `commit_pc = XI_NO_EFFECT_PC`, increments
only `entry_len_commits` on success; a LEN operation does not mark the call as
effectful for `entry_postcommit_deopts`.

`XI_OP_CAT`: `def` result, `a` index into `opargs`, `b = RB`, `imm = n`
(`2 <= n <= framesize`), `srcpc = BC_CAT` PC; `opargs[a..a+n)` are ordered
operand defs. Verifier requires normalized `BC_CAT`, `BC_B == in->b`,
`C - B + 1 == imm`, range/coverage for each operand `RB+k`, non-self-use,
result slot `A` (one slot), result dtype `XI_T_STR`, operand dtypes compatible
with number/string. Statically each operand is NUM|STR or ANY (e.g. raw table
read); per-instruction runtime guards remain authoritative and fail closed.

CAT pre-effect path (before any official helper/allocation/effect):

1. Validate metadata/effect ledger, operand defs and slot coverage; reject
   `srcpc == 0` and `srcpc + 1 >= proto_sizebc`.
2. For each operand in order: accept string (raw length) or number
   (`STRFMT_MAXBUF_NUM = 32` bytes upper bound); compute conservative `tlen`
   in `uint64_t` with overflow checks; reject any non-string/non-number
   (tables/userdata/buffers/booleans/nil/etc.), `tlen >= LJ_MAX_STR`,
   `tlen > LJ_MAX_BUF`, `tlen > LJ_MAX_MEM32` (`0x7fffff00`), or
   `tlen > 0xffffffff`.
3. Conservative official-fast-path guard `xi_m12s2_cat_guard(L, tlen)`:
   * require `gc_busy == 0`, `alloclimit == 0`, `limit_pending == 0`,
     `limit_busy == 0`, `limit_suspend == 0`, `limit_bypass == 0`, and
     `gc.state <= GCSatomic`;
   * string table: require `g->str.tab != NULL`, `mask < LJ_MAX_STRTAB - 1`,
     `g->str.num <= g->str.mask` (so the post-increment resize check in
     `lj_str_alloc` cannot fire), read-only scan all unmarked (anchor bit 0
     clear) sparse bucket chains, reject `N > 32` and `N + Mmax > 32` where
     `Mmax` is the maximum multiplicity of identical `(hash, len)` pairs
     (using `LJ_STR_MAXCOLL = 32`); marked/dense buckets are skipped because
     candidate lookups there set `hashalg = 1` and cannot call
     `lj_str_rehash_chain`;
   * tmpbuf: require `sbufflag & SBUF_MASK_FLAG == 0`, valid `b/w/e`
     null/ordering geometry, `osz = e - b` nonzero/fit when `b != NULL`, and
     replicate `buf_grow` in `uint64_t` from `osz`/`LJ_MIN_SBUF` with doubling
     cutoff at `LJ_MAX_BUF`; reject overflow/`tlen > nsz`/allocation limit;
     compute exact maximum `tmp_delta`;
   * bound `str_max = lj_str_size((MSize)tlen)`, reject `str_max >
     LJ_MAX_ALLOC`, overflow in `max_delta = tmp_delta + str_max`,
     `max_delta > LJ_MAX_MEM`, and `gc.total > LJ_MAX_MEM - max_delta`;
   * require strict threshold headroom:
     `gc.total < gc.threshold`,
     `max_delta < gc.threshold`, and
     `gc.total < gc.threshold - max_delta` (equality declines).
4. Only after all guards pass, materialize the complete rooted Lua frame in
   `base`, place operands at `base[B..B+n-1]`, set `cframe_pc` to the exact
   source-next-PC convention `&proto_bc(pt)[srcpc+1]` for the helper call,
   call official `lj_meta_cat(L, &base[B+n-1], n-1)`, restore the saved
   cframe PC, and fail closed if a non-NULL continuation is ever returned
   (unreachable under the guards).
5. Snapshot rooted result from `base[B]`; synchronize exact post-CAT frame
   slots (`B` result, `B+1..C` original operands), then copy result to `A`
   last to implement VM `[BASE+RA] = [BASE+RB]` without replay, including
   `A` inside `B..C`. Increment `entry_cat_commits` (and internal effects
   ledger) only after commit. On any later guard failure, materialize all
   frame slots and resume at the failing bytecode PC; committed CAT is never
   replayed.
6. Metamethod/callable `__concat`, non-string/number operands, buffers,
   erroring/non-callable metamethods, string-metatable `__concat`, allocation/
   threshold/limit/GC-state guards all decline pre-effect to exact `srcpc`
   bytecode delegation. No LXIR path calls `lj_meta_len`, `lj_meta_cat`
   metamethod branches, or performs a GC step/barrier/resize/sweep allocation.

## Metadata, loops, and exact-PC fail-closed ledger

`XIM12S2Meta` (magic `XI_M12S2_META_MAGIC`, total size, IR counts, live slot
mask, static CAT effect count, first effect commit PC) is followed by one
`XIM12S2OpMeta` per IR instruction (mirrored opcode, exact `srcpc`, pre-effect
`resume_pc = srcpc`, `commit_pc`, verified guard mask, effect class). Guard
masks cover numeric, key, table, no-metatable, primitive/string comparison,
string-key, read-only upvalue, `XI_M12S2_G_LEN`, and `XI_M12S2_G_CAT`.
`lj_xi_m12s2_derive()` verifies prototype identity (`proto_sizebc`,
`proto_sizekgc`, `numparams`, `framesize`), metadata bounds, all admitted op
source PC/register/defslot mappings, effect ledger count (`neffects` counts
CAT only; LEN pure; returns use exact RET source PC), resume/commit PCs, and
live mask against verified v6 LXIR. Runtime preflight revalidates the same
ledger against memory before any op; mismatch declines before effect.

Loops and PHIs execute through the generic V6 SSA/PHI slot path, including
numeric and loop-carried string PHIs produced by CAT/LEN, with per-iteration
values stored/rooted in frame slots; no whole-function/loop replay occurs.
Guard decline inside a loop resumes bytecode at that exact loop body PC with
the complete frame slot image, and bytecode continues from there once.

## Serialization: LXIR v6 / XIB1 format 4

`XI_SER_FORMAT_V6 = 4`, header size 48, magic `XIB1`, existing offsets/
encoding/opcodes unchanged. Format 4 payload layout is identical to format 2:
11 count fields (`entry`, `nblocks`, `ninsns`, `nphis`, `nphiargs`, `npreds`,
`nconsts`, `ndefs`, `nopargs`, `ndefslots`, `nloops`) followed by the same
block/instruction/phi/phiarg/pred/const/oparg/paramreq/defslot/loop arrays.
There are no callsites, no new header/payload fields, and `lxflags` is always
written zero; runtime markers/metadata/VERIFIED bits are never serialized.

* Writer `lj_xi_serialize` verifies with the version-specific verifier first,
  derives format solely from `xi->version` (V4 -> 2, V5 -> 3, V6 -> 4),
  preserves legacy v4/v5 bytes/errors, and rejects unknown versions before
  allocation/write. `xi_ser_payload_size` validates version before layout,
  including V6 format-4 sizing.
* Reader `lj_xi_deserialize` accepts only exact pairs `(format 2, version 4)`,
  `(format 3, version 5)`, `(format 4, version 6)`, rejects all other pairs,
  unknown format/version, nonzero `lxflags`, payload/CRC/header/count/trailing
  mismatch, prototype metadata/fingerprint mismatch, V6 callsite count or
  format-3 layout on format 4, and any verifier failure, leaving existing
  sidecar/markers/registry untouched. Legacy diagnostics are preserved and
  explicit format-4 diagnostics are emitted for wrong version/mismatched pair
  and verification errors.
* `xi.dump` on a verified v6 sidecar emits format 4/version 6 with zero flags,
  is byte-stable across repeated dump/preload/redump, and does not activate
  entry execution or mutate state. Existing v4/v5 dump/preload/redump remain
  byte/behavior identical (including V5 callframe preload rejection).
* Fresh V6 preload deserializes/verifies under zero flags, re-lowers V6 and
  compares with `lj_xi_ir_equal`, rejects mismatch atomically, attaches an
  inert generic V6 sidecar without M8 helper eligibility/activation, clears
  all runtime mode entry markers/registries, and returns `true`; same-blob
  idempotent V6 preload serializes/compares, skips legacy M8 eligibility,
  clears all modes, and preserves bytes/return. Failed/rejected preloads clear
  nothing. A fresh V6 sidecar never activates M12-S2; re-opt-in attaches once.

## W2 test and validation scope

`test/v3/xi_ssa_m12s2.lua` exercises P03-P13-style coverage: API identity/
idempotence/key/reset isolation; LEN strings/tables/holes/integer/noninteger
keys/array edges/metatables/errors/result use/TGETV post-feature deopt; CAT
binary/ternary/nested number formatting edges/intern identity/metamethods/
buffers/string metatable/long tmpbuf growth/result use/A-B-C overlap/postcommit
exact-PC deopts/errors; loops with numeric and loop-carried string PHIs plus
in-loop exact-PC deopt/no replay; strict R1 noncomposition negatives; upvalue/
global read distinctions; GC pressure/weak/finalizer/threshold strict guard,
GC phases, hooks, allocator limits, string-table headroom pressure; V4/V5
legacy bytes/preload and V6 format-4 dump/preload/redump/inert clear/failed
preserve, legacy no-sidecar CAT/LEN rejection and V6 legacy-compile rejection;
malformed/mutated header/format/version/flag/CRC/count/opcode/LEN/CAT payload
pins with atomic failure and active-state preservation; cross-mode conflicts
in all directions and Plan 4.4 clears; repeat deterministic output. The test
uses `jit.off()` internally in default-JIT runs (restoring original JIT state)
so hot runtime-only entry counters are not bypassed by trace inlining, and is
also run with genuine `-joff`.

Remote validation (clean build, new test default/-joff and x30 repeats, full
M0-M12-S1 legacy suites, scoped checkhook, scoped ASan-only with
`ASAN_OPTIONS=detect_leaks=0`, truthful `doc_check.sh` result, and cleanup
proof) is recorded outside the repo under `coord/x64/m12s2_impl_logs/` and
summarized in `coord/x64/m12s2_impl.md`. Combined ASan+UBSan is not built/run/
claimed; baseline diagnostics `src/lj_parse.c:1493:12` and
`src/lj_func.c:153:46` are not waived. Explicit nonclaims: no M12-S2/default
promotion, no C4/C5, no unified-IR/full LuaJIT 3.0, no performance,
cross-arch/self-hosting/Platform, no OOM/error/traceback parity, and no
combined ASan+UBSan pass claim.
