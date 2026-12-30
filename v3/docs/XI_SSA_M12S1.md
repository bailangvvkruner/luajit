# XI-SSA M12-S1 bounded allocation/raw-store whole-function LXIR entry contract

This document describes the W2 implementation contract for M12-S1. It is an
implementation note, not an independent verification proof; W3 owns
`v3/verify_m12s1/*`, `test/v3/xi_ssa_m12s1_diff.lua`, and
`v3/docs/XI_SSA_M12S1_PROOF.md`.

## Scope and boundary

M12-S1 is a distinct runtime-only whole-function LXIR entry surface for a
bounded, GC-safe slice of table allocation and raw-table stores over existing
LXIR v4 opcodes. It adds no LXIR opcode, no LXIR version change, and no XIB1
format or serializer change. Default behavior, legacy M0-M11 paths/sidecars,
legacy `xi.m11.*`/`xi.m11s2.*` behavior/tests/artifacts, and legacy serialized
flags remain unchanged.

The M12 runtime marker (`XI_F_M12S1_ENTRY`), provenance bit
(`XI_F_M12S1_VERIFIED`), metadata magic (`XI_M12_META_MAGIC`), registry, and
counters are separate from S1/S2 and are never serialized. Serialized LXIR
flags remain zero; nonzero blob flags are rejected as before; no v4 or v5
blob can activate S1, S2, or M12 entry. The in-memory registry is removed by
`lj_xi_free` when the prototype sidecar is freed.

Only these W2 source files were edited: `src/lj_xi.h`, `src/lj_xi.c`,
`src/lj_xi_lower.c`. `src/Makefile.dep` was not changed. Immutable M11/M11-S2
tests/docs, serializer `lj_xi_ser.c`, VM/GC/table/core/recorder files, and
`v3/scripts/doc_check.sh` were not edited.

## API, coexistence, and counters

* `xi.m12s1.optin(f)` attaches the runtime-only M12 entry marker and metadata
  to an eligible fixed-argument Lua function and returns the exact original
  function identity (no wrapper, closure, or C frame). Repeating opt-in on an
  already M12-marked function is idempotent: same identity, no recompile, and
  no `entry_compiled` increment.
* A shape also accepted by S1/S2 is marked as M12 mode only when M12 opt-in is
  selected. Fresh compile mode 3 produces a v4 sidecar with
  `XI_F_M12S1_ENTRY | XI_F_M12S1_VERIFIED` set before `xi_m12_attach_meta`
  attaches the live metadata registry; attach accepts that fresh state.
* Existing-marker/registry consistency is enforced fail-closed by the opt-in
  API: an active M12 entry marker without its registry, or a live M12 registry
  without the marker, returns the deterministic `nil, message` rejection and
  leaves markers/registries/sidecar bytes unchanged.
* Cross-mode active-marker conflicts fail closed in every direction. Calling
  M12 opt-in on an actively S1- or S2-marked function is rejected, and calling
  S1 or S2 opt-in on an actively M12-marked function is rejected. Rejections
  increment only the called namespace's `entry_rejected`, do not alter the
  competing marker/registry/sidecar, and never downgrade, upgrade, or enable
  two active modes. Implemented rejection wording:
  * `M12-S1 opt-in rejected: active M11-S1 entry marker`
  * `M12-S1 opt-in rejected: active M11-S2 entry marker`
  * `M12-S1 opt-in rejected: inconsistent M12-S1 entry marker`
  * `M12-S1 opt-in rejected: inconsistent M12-S1 entry registry`
  * `M11 opt-in rejected: active M12-S1 entry marker`
  * `M11-S2 opt-in rejected: active M12-S1 entry marker`
  * `M12-S1 attach rejected: active M11 entry marker`
  * `M11-S1 attach rejected: active M12-S1 entry marker`
  * `M11-S2 attach rejected: active M12-S1 marker`
  * `M12-S1 requires verified v4 LXIR: %s`
  * `XI v5 callframe sidecar rejected by M12-S1 opt-in`
  * `XI M12-S1 prototype has unsupported flags`
  * `M12 attach arguments invalid`, `M12 metadata too large`, and
    `M12-S1 metadata rejected` / compiler fallback errors.
* An inert `VERIFIED` provenance bit is never activation, never accepted from
  a blob, and may remain only so a byte-identical in-memory redump can succeed.
  It is not an active cross-mode marker; successful preload clears every
  runtime entry marker and metadata registry for all three modes.
* `xi.m12s1.stats()` exposes exactly these canonical counters, isolated from
  legacy `xi.stats`, `xi.m11.*`, and `xi.m11s2.*`:
  `entry_compiled`, `entry_rejected`, `entry_executed`, `entry_deopts`,
  `entry_guard_failures`, `entry_replays`, `entry_declined`,
  `entry_postcommit_deopts`, `entry_alloc_commits`, `entry_store_commits`.
  `xi.m12s1.statsreset()` resets only M12 counters. `entry_replays` remains
  zero because committed effects are never replayed.

## Plan 4.4 preload and serialization semantics

* A successful `xi.preload(f, blob)` — deserialize/preload or same-blob
  idempotent preload — clears the runtime entry markers and metadata registry
  for S1, S2, and M12 on `f`, preserving preload return value and blob bytes.
  A subsequent call executes without M12 entry counters; re-opt-in cleanly
  reattaches metadata once.
* Failed or rejected preload paths clear nothing and leave an existing M12
  marker/registry intact.
* A fresh preload never activates M12 entry. Blobs are deserialized/verified
  under legacy zero flags; a blob cannot activate M12 entry from serialized
  flags. Fresh preload of a shape requiring M12-only metadata/verification
  fails closed without partial attachment.
* Verified in-memory provenance may remain after same-blob clear solely for a
  byte-identical `xi.dump`; it never activates execution. Legacy v4/v5 dump
  and preload APIs retain their exact v5 callframe rejection wording,
  including `XI v5 callframe sidecar rejected by M12-S1 opt-in`.

## Admitted M12 subset and fail-closed gates

M12 consumes verified v4 LXIR for a fixed-argument prototype with no
`PROTO_VARARG`, `PROTO_CHILD`, `PROTO_FFI`, `PROTO_NOJIT`, or `PROTO_ILOOP`
flags, at most 1024 SSA defs and 256 PHIs, and a frame of at most 255 slots.
Runtime entry rechecks those prototype flags after opt-in, so `jit.off(f)`
(`PROTO_NOJIT`) or a trace-patched `PROTO_ILOOP` fails closed to original
bytecode before any LXIR effect. Genuine `-joff` only clears `JIT_F_ON` and
does not set `PROTO_NOJIT`, so it does not by itself disable the entry path.

Admitted operations are the S1/S2-compatible non-allocating subset
(`PARAM`, `CONST`, `MOV`, `NOT`, `UNM`, arithmetic, primitive EQ/NE, ordered
LT/LE/GT/GE, `BR`/`BRTRUE`/`BRFALSE`, `TGETV`/`TGETS`/`TGETB`,
`GETUPVAL`, `RET0`/`RET1`/`RETN`) plus:

* `XI_OP_TNEW`: verified `BC_TNEW` D encoding, `asize`/`hbits` bounds
  (`0x7ff` maps to `0x801` via `XI_TNEW_ASIZE`), table constant encoding
  validation, destination slot mapping, and allocation through official
  `lj_tab_new`.
* `XI_OP_TDUP`: verified `BC_TDUP` table-KGc template constant, destination
  slot mapping, and fresh/unshared table allocation through official
  `lj_tab_dup`; the template remains prototype-rooted and unchanged.
* `XI_OP_TSETV`/`XI_OP_TSETS`/`XI_OP_TSETB`: raw stores through official
  `lj_tab_set` after all pre-effect guards. Existing and new keys, array/hash
  insertion, growth/rehash, overwrite, nil-delete, and GC-visible string/table
  values are admitted through the official store path. Keys must pass the
  dynamic key guard (interned string, boolean, integer, or non-NaN number;
  nil/NaN keys decline before `lj_tab_set` so the original bytecode raises
  the official error at the exact source PC). Store values are limited to
  nil/boolean/number/string/table; function/userdata/thread/cdata/lightuserdata
  values decline pre-effect. Base tables with metatables or `LJ_GC_WEAK` mark
  decline pre-effect. All guards pass before `lj_tab_set`; the value is copied
  into the returned slot and then `lj_gc_barriert` runs, matching the official
  store/barrier order.

Still rejected fail-closed before attachment or entry: calls, varargs,
upvalue/global writes, `CAT`/`LEN`, metamethods/errors, FFI, coroutines,
active debug hooks/breakpoints, active trace/recorder state, `GCSfinalize`,
non-main threads, unknown/unsupported opcodes/flags, and allocation/table
shapes outside the guards. No accepted path invokes a metamethod, calls a
Lua/C function, or performs a GC step. Ordered comparison formulas match the
parser's normalized `ISLT/ISLE/ISGT/ISGE` mapping (including string `cr`
comparisons and dual-number semantics).

## M12 metadata, guards, and exact-PC effect ledger

For each M12-marked `(pt, xi)` the runtime registry holds an `XIM12Meta` with
magic, total size, IR counts, frame size, live-slot mask, effect count, first
effect commit PC, followed by one `XIM12OpMeta` per IR instruction recording
exact `srcpc`, `resume_pc`, `commit_pc`, `guard_mask`, `effect_class`, and
the mirrored opcode. `lj_xi_m12s1_derive` derives this ledger from already
verified v4 LXIR.

* Pure non-effect ops have `effect_class == XI_M12_FX_NONE` and
  `commit_pc == XI_NO_EFFECT_PC`.
* `TNEW`/`TDUP` use `XI_M12_FX_ALLOC` and `commit_pc = srcpc + 1`;
  `alloc_commits` increments only after the official allocation helper and
  result store to the verified def/frame slot complete.
* `TSETV`/`TSETS`/`TSETB` use `XI_M12_FX_TABLE_STORE` and
  `commit_pc = srcpc + 1`; `store_commits` increments only after `lj_tab_set`,
  value copy, and `lj_gc_barriert` complete. The S1/S2 existing-slot-only
  requirement is removed for M12 raw stores.
* Returns use `XI_M12_FX_RETURN` and the official RET source PC as both
  `resume_pc` and `commit_pc`; `RET0`/`RET1`/`RETN` resume through the normal
  VM return path after restoring the saved cframe PC.

Guard masks cover validated numeric, key, table, metatable, primitive/string
comparison, string constant/key, read-only upvalue, store-value, allocation
gate, and store-gate requirements. Pre-effect failure resumes at the exact
failing instruction's `srcpc` without committing that effect. Any guard
failure after committed allocation/store effects materializes all live frame
slots and resumes at the later failing instruction's exact `srcpc`, increments
`entry_deopts`/`entry_guard_failures` and `entry_postcommit_deopts`, and never
restarts the call or replays earlier effects. Loops and PHIs with effects keep
per-iteration SSA/live-slot semantics; `entry_replays` stays zero. Preflight
verifies the complete metadata/effect ledger against the verified IR before
running any op; any mismatch declines before effect.

## Bounded GC-safe slice and frame/PC materialization

Entry-level gates decline before any LXIR effect when `gc_busy`, allocator
limits (`alloclimit`/`limit_pending`), `GCSfinalize`, hooks/breakpoints, active
JIT trace/recorder/`jit_base`, non-main thread, or unsupported prototype
flags are present. Before each `TNEW`/`TDUP` allocation, the entry checks
`g->gc.total < g->gc.threshold` together with `gc_busy`, allocator limits, and
`GCSfinalize`; failure declines at the exact allocation `srcpc` before any
allocation so the resumed original `BC_TNEW`/`BC_TDUP` performs the official
GC step and allocation. GC cycles, weak processing, finalizers, emergency
GC, and allocation/table errors therefore remain in original bytecode; M12
makes no claim to execute GC machinery or exact OOM/TABOV message/traceback
parity.

Before any allocate/throw-capable helper (`lj_tab_new`, `lj_tab_dup`,
`lj_tab_set`), M12 materializes the complete live frame into the real Lua
frame slots and sets `cframe_pc` to `proto_bc(pt)[srcpc + 1]`, the executing
instruction's next-PC convention used by `debug_framepc`/`lj_err_optype`.
The saved cframe PC is restored on normal helper return and on deopt/return.
Allocated/stored GC values are rooted in verified frame slots before later
helpers or deopt/return; string constants are prototype-rooted, `TDUP`
templates are prototype-rooted and duplicates are fresh/unshared. Store
barriers respect GC state: `GCSfinalize` and `(GCSpause && isblack(table))`
decline pre-effect; non-black `GCSpause` stores are allowed because sweep/white
reset leaves no black tables, so `lj_gc_barriert`/`lj_gc_anybarriert` cannot
enter the `lj_gc_barrierback` assertion. No C wrapper/closure frame is
created; default JIT and genuine `-joff` lanes share these semantics.

## W2 validation and files

W2 tests are in `test/v3/xi_ssa_m12s1.lua` and exercise allocation shapes,
template freshness/rooting, raw stores/new keys/growth/rehash/nil-delete,
GC-visible values with forced GC, after-effect exact-PC deopt/no-replay,
loops/PHIs/branches/returns, primitive/constant/upvalue ops, hooks/non-main
declines, allocator limits, fail-closed negatives/cross-mode/preload/damaged
blobs/v5 rejection, stats/reset isolation, and default/`-joff` identity.
Scoped checkhook and ASan-only runs and the truthful remote cleanup proof are
recorded under `coord/x64/m12s1_impl_logs/` and summarized in
`coord/x64/m12s1_impl.md`. Combined ASan+UBSan is not run or claimed; baseline
UBSan diagnostics `src/lj_parse.c:1493:12` and `src/lj_func.c:153:46` are
untouched/not suppressed.

W2 files: `src/lj_xi.h`, `src/lj_xi.c`, `src/lj_xi_lower.c`,
`test/v3/xi_ssa_m12s1.lua`, this note, and W2 report/logs.
