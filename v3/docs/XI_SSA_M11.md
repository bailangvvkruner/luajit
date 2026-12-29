# XI-SSA M11-S1 single-frame whole-function LXIR entry contract

This document describes the W2 implementation contract for M11-S1. It is an
implementation note, not an independent verification proof; W3 owns
`v3/verify_m11/*` and the formal proof document.

## Scope

M11-S1 adds an opt-in, runtime-only whole-function LXIR execution entry in the
existing Lua frame. The entry is reached from the normal `BC_IFUNCF` VM stub;
it does not create a C closure, C wrapper frame, or `xpcall` frame. Unsupported
or entry-sensitive calls decline before any XI-visible effect and fall through
to the original bytecode at the current instruction.

Default behavior, legacy M0-M10 paths and sidecars, LXIR v4/v5, and XIB1
formats 2/3 are unchanged. The official recorder/JIT remains the backend and is
not modified in S1. `-joff` has identical semantics. The internal M11 entry
marker is runtime state only and is never serialized or trusted from a blob.
No optional handshake files (`lj_dispatch.c/.h`, `lj_jit.h`, `lj_trace.c`) are
modified.

## API and counters

* `xi.m11.optin(f)` attaches the runtime-only entry marker and associated
  metadata to an eligible fixed-argument Lua function. On success it returns
  the exact original function identity (no wrapper). Repeating opt-in on an
  already marked function returns the same identity without recompiling or
  incrementing `entry_compiled`.
* A successful `xi.preload(f, blob)` clears the runtime-only M11 entry marker
  and metadata registry for `f`, including the same-blob idempotent preload
  path on an already opted-in function. Subsequent calls execute legacy
  original bytecode without M11 entry execution or entry counters; opt-in can
  later cleanly reattach the marker/metadata once. Failed or rejected preload
  paths leave an existing marker/registry unchanged.
* Rejection returns `nil, message`; rejected functions retain their original
  bytecode and semantics.
* `xi.m11.stats()` exposes only the canonical entry counters:
  `entry_compiled`, `entry_rejected`, `entry_executed`, `entry_deopts`,
  `entry_guard_failures`, `entry_replays`, `entry_declined`.
  `xi.m11.statsreset()` resets them. Internal accounting detail remains in C
  state and is intentionally not exposed to Lua; `entry_replays` remains zero
  in S1 because an effect is never re-executed.

## Admitted subset and fail-closed gates

The entry consumes verified v4 LXIR for a fixed-argument prototype with no
`PROTO_VARARG`, `PROTO_CHILD`, `PROTO_FFI`, `PROTO_NOJIT`, or `PROTO_ILOOP`
flags, at most 1024 SSA defs and 256 PHIs, and a frame of at most 255 slots.

Accepted operations are parameters/constants, moves/not/unary minus, numeric
arithmetic and comparisons, scalar EQ/NE, branches and PHI merges,
whole-function branches/loops, raw table reads (`TGETV`/`TGETB` with no
metatable), existing-slot raw table stores with numeric keys and numeric
values only (`TSETV`/`TSETB`), and zero/one/multi-value returns backed by the
official RET bytecode PCs.

Calls, varargs, upvalue/global writes, string constants, string-key table
operations, allocations (`TNEW`/`TDUP`), FFI, coroutine yields, metamethods,
errors, and unsupported opcodes/flags are rejected before attachment. Active
debug hooks/breakpoints, an active trace/recorder state, or a non-main thread
cause the VM entry to decline before any effect and execute the original
bytecode.

## Verifier-derived runtime metadata and effect ledger

For each marked prototype `(pt, xi)`, a runtime registry holds an allocation
of `XIM11Meta` followed by one `XIM11OpMeta` per LXIR instruction, freed when
the prototype sidecar is freed. Metadata is derived in
`lj_xi_m11_derive` only from already verified v4 LXIR:

* `srcpc` is the exact source bytecode PC of the instruction.
* `resume_pc` is the exact source PC used for a pre-effect or post-effect
  guard decline/resume.
* Table stores have `effect_class = XI_M11_FX_TABLE_STORE` and
  `commit_pc = srcpc + 1`; the metadata records the effect count and first
  commit PC. Returns have `effect_class = XI_M11_FX_RETURN` and resume at the
  official RET bytecode PC. All other admitted operations have
  `XI_M11_FX_NONE`.
* `guard_mask` records the conservative pre-effect guard set: numeric operand
  guard, primitive/non-NaN dynamic key guard, table guard, no-metatable guard,
  existing-slot store guard, and primitive equality guard.
* `live_mask` conservatively marks all frame slots live, so deopt always
  materializes the complete slot frame.

Before executing any operation, the VM entry runs a fail-closed metadata
preflight over the whole admitted IR: it validates metadata magic/counts,
limits, def-slot ranges, CFG successor/pred bounds, PHI ranges and def-slot
mapping, expected guard bits, admitted opcode/source-PC/operand bounds,
table-store commit PCs, return resume PCs, live-mask equality, and the exact
effect count/first-commit ledger. Any mismatch increments
`entry_declined` and returns to the original bytecode before any effect.
Existing sidecars are re-verified by `lj_xi_verify` during opt-in.

## Execution, stores, and exact-PC resume

The entry executes over the real Lua frame using local definition and slot
images, and uses numeric-only arithmetic so numeric strings/metamethods decline
at the exact source PC and are handled by the official bytecode. Table reads
use raw reads only with no metatable. Table stores are restricted to primitive
numeric keys (integer or non-NaN number), primitive numeric values, tables
without metatables, and existing non-nil slots; they are in-place writes with
no allocation, rehash, GC barrier, weak-table, or metamethod path. Missing
slots, non-numeric values, string/non-primitive keys, metatables, and other
guard failures decline before the store effect and resume at that exact
source PC.

On any guard/platform decline after some earlier committed stores, all frame
slots are materialized into the existing Lua frame and the VM resumes at the
exact later bytecode PC, never restarting the call or replaying committed
effects. Normal returns materialize the frame and return the official RET
bytecode PC so the normal VM return path completes the call. No C wrapper
frame is introduced.

## Serialization and compatibility

The entry marker and metadata are runtime-only. `xi.dump` continues to emit
the existing format-2/version-4 XIB1 blob (and legacy v5 callframe still uses
format 3), with serialized flags zero. A successful `xi.preload`
(deserialize/preload path), including same-blob preload on an already
M11-opted function, clears the runtime M11 marker and registry so the target
remains a legacy sidecar and subsequent calls execute original bytecode; it
never activates M11 entry from a blob and preserves preload return semantics,
blob identity, and fresh-target non-activation. An in-memory verifier
provenance bit set only after successful M11 opt-in (never serialized or
accepted from a blob) may remain solely so an already verified sidecar can be
re-dumped byte-identically; it cannot activate entry execution. Failed/rejected
preload and malformed/mutated blobs leave existing marker/registry, target
bytecode, and semantics unchanged. Legacy M0-M10 APIs, wrappers, preload, and
the verifier self-test remain unchanged.

## W2 test and files

* Source: `src/lj_xi.h`, `src/lj_xi.c`, `src/lj_xi_lower.c`, `src/vm_x64.dasc`,
  `src/Makefile.dep` (only the `lj_frame.h` dependency row for `lj_xi.o`).
* W2 smoke test: `test/v3/xi_ssa_m11.lua`.
* This note: `v3/docs/XI_SSA_M11.md`.
* W3 owns the independent harness and `test/v3/xi_ssa_m11_diff.lua`; W2 does
  not edit or weaken verifier files.
