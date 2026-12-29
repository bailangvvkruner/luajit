# XI-SSA M11-S2 generalized whole-function LXIR entry contract

This document describes the W2 implementation contract for M11-S2. It is an
implementation note, not an independent verification proof; W3 owns
`v3/verify_m11s2/*`, `test/v3/xi_ssa_m11s2_diff.lua`, and
`v3/docs/XI_SSA_M11S2_PROOF.md`.

## Scope and boundary amendment

M11-S2 is a bounded generalization of the M11-S1 whole-function VM-entry and
exact-source-PC deopt contract over existing LXIR v4 opcodes. It adds no LXIR
opcode, no LXIR version change, and no XIB1 format/serializer change.
Default behavior, legacy M0-M11 paths and sidecars, the legacy `xi.m11.*` API,
and the immutable M11-S1 tests/verifier artifacts remain unchanged.

Because the frozen M11-S1 negative tests require `xi.m11.optin` to reject
string constants and string-key table shapes, M11-S2 is exposed through a
distinct runtime-only surface: `xi.m11s2.optin`, `xi.m11s2.stats`, and
`xi.m11s2.statsreset`. The S2 runtime marker (`XI_F_M11S2_ENTRY`), provenance
bit (`XI_F_M11S2_VERIFIED`), metadata magic, registry mode, and counters are
separate from S1. None of these bits are serialized; serialized LXIR flags
remain zero, and nonzero blob flags are rejected as before.

## API, coexistence, and counters

* `xi.m11s2.optin(f)` attaches the runtime-only S2 entry marker and metadata
  to an eligible fixed-argument Lua function and returns the exact original
  function identity (no wrapper). Repeating opt-in on an already S2-marked
  function is idempotent and does not recompile or increment `entry_compiled`.
* `xi.m11s2.stats()` exposes only the canonical counters `entry_compiled`,
  `entry_rejected`, `entry_executed`, `entry_deopts`,
  `entry_guard_failures`, `entry_replays`, `entry_declined`.
  `xi.m11s2.statsreset()` resets only the S2 counters; legacy `xi.m11.*`
  counters are isolated. `entry_replays` remains zero because committed
  effects are never replayed.
* `xi.m11.optin(f)` retains M11-S1 admission exactly, so S2-only shapes such
  as string constants/string-key table operations still reject under it, and
  a function actively marked by S2 is rejected by `xi.m11.optin`. Conversely
  `xi.m11s2.optin` rejects a function actively marked by S1. Cross-API
  rejection returns `nil, message` and leaves the existing marker, registry,
  metadata, and execution behavior intact; neither surface silently downgrades
  or activates both. After a successful same-blob clear of an S1 sidecar only
  the S1 verified provenance bit remains; S2 opt-in may then attach to that
  verified legacy sidecar (for example the numeric-loop parameter-order case)
  without changing its serialized bytes.
* Rejection returns `nil, message`; rejected functions retain their original
  bytecode and semantics.

## Plan 4.4 preload and serialization semantics

* A successful `xi.preload(f, blob)` — deserialize/preload or same-blob
  idempotent preload — clears both runtime entry markers and the metadata
  registry for `f`, preserving preload return semantics and blob bytes. A
  subsequent call executes without S2 entry counters; re-opt-in cleanly
  reattaches metadata once.
* Failed or rejected preload paths clear nothing and leave an existing S2
  marker/registry intact.
* A fresh preload never activates S2 entry. Blobs are deserialized/verified
  under legacy zero flags; shapes accepted by the legacy verifier preload as
  legacy sidecars with no S2 entry marker, while shapes requiring S2-only
  verification/metadata (for example string-only ordered comparisons or
  non-loop parameter-table string-key loops) fail closed during legacy
  preload without partial attachment.
* Parameter-guard metadata verification is consistent across cross-mode
  provenance without changing serialized preq bytes. Legacy v4 sidecars with
  ordered comparisons against parameters store the exact legacy requirement
  derivation (for example `XI_PREQ_NUM` on `LT`/`LE`/`GT`/`GE` operands).
  S2-compiled sidecars store the exact S2 derivation, which relaxes those
  ordered-comparison parameter requirements so string operands are admitted.
  Under S2 provenance verification accepts either exact source-derived
  requirement table (`s2 = 0` or `s2 = 1`), while static type inference uses
  the exact S2 table and runtime per-op guards remain fail-closed. A stored
  table matching neither exact derivation is rejected as malformed metadata.
  Thus a legacy-preloaded sidecar remains byte-identical across S2 opt-in,
  `xi.dump`, same-blob preload/clear, and re-opt-in; an S2-compiled
  parameter-relational sidecar likewise supports byte-identical same-blob
  dump/preload/clear/re-opt-in. Fresh zero-flag preload of an S2-compiled
  blob whose stored preq differs from the legacy derivation fails closed
  without attaching a sidecar or corrupting the target.
* The runtime provenance bits (`XI_F_M11_VERIFIED`,
  `XI_F_M11S2_VERIFIED`) may remain only so an in-memory sidecar can be
  re-dumped byte-identically; they never activate entry execution and are
  never accepted from a blob. Legacy v4/v5 blobs cannot activate S1 or S2.

## Admitted S2 subset and fail-closed gates

S2 consumes verified v4 LXIR for a fixed-argument prototype with no
`PROTO_VARARG`, `PROTO_CHILD`, `PROTO_FFI`, `PROTO_NOJIT`, or `PROTO_ILOOP`
flags, at most 1024 SSA defs and 256 PHIs, and a frame of at most 255 slots.
It admits all M11-S1 operations plus the bounded generalized subset:

* String constants as scalar values, primitive/string scalar EQ/NE, and
  string ordered comparisons LT/LE/GT/GE through the official no-allocation
  `lj_str_cmp` helper. Numeric ordered comparisons retain dual-number
  semantics. Mixed numeric/string or other unsupported operand types decline
  at the exact comparison source PC before that comparison has any effect;
  the resumed bytecode handles the oracle error/metamethod path.
* Fixed string-key raw table reads `XI_OP_TGETS` via official
  `lj_tab_getstr` and existing-slot raw writes `XI_OP_TSETS` via official
  `lj_tab_getstr` lookup followed by in-place scalar update. Stores require a
  table with no metatable, an already existing string slot, and a scalar
  numeric/boolean/nil value only. Missing slots, metatables, string/GC-object
  values, and non-primitive cases decline pre-effect and resume at the exact
  source PC.
* Dynamic `XI_OP_TGETV`/`XI_OP_TSETV` with primitive/string keys under the
  explicit key guard (interned string, boolean, integer, or non-NaN number).
  Stores remain restricted to tables without metatables, existing slots, and
  numeric/boolean/nil scalar values. Unsupported keys/values, missing slots,
  new-key creation, and metatables decline pre-effect.
* Read-only `XI_OP_GETUPVAL` values rooted by the live closure/upvalue via
  official `uvval`; no `SETUPVAL`, upvalue writes, or global writes. The
  runtime checks the upvalue index against both the prototype and closure
  before reading, and live external mutation of the captured value is observed.

Still rejected fail-closed before attachment or execution: calls, varargs,
upvalue/global writes, string CAT/LEN, `TNEW`/`TDUP` allocation, GC-object
table value stores, new-key creation/table resize/rehash, metamethods/errors,
FFI, coroutines, active debug hooks/breakpoints, active trace/recorder state,
non-main threads, and unknown/unsupported opcodes/flags. No accepted path
allocates, runs GC, needs a GC write barrier, requires a new table key, or
invokes a metamethod/error path.

## S2 metadata, guards, and exact-PC resume

For each S2-marked `(pt, xi)` the runtime registry holds S2 metadata with its
own magic (`XI_M11S2_META_MAGIC`) and mode, freed with the sidecar/registry.
`lj_xi_m11s2_derive` derives per-op `srcpc`, exact `resume_pc`, `commit_pc`,
`effect_class`, and conservative guard masks from already verified v4 LXIR.
The additional guard bits cover validated string metadata, primitive/string
dynamic keys, string-capable ordered comparison, numeric/boolean/nil scalar
store values, and validated read-only upvalue indices. Table stores
(`TSETV`/`TSETS`/`TSETB`) have `XI_M11_FX_TABLE_STORE` and `commit_pc =
srcpc + 1`; returns use `XI_M11_FX_RETURN` and the official RET PC; all other
ops are `XI_M11_FX_NONE`.

Before executing any instruction the S2 entry runs a fail-closed metadata
preflight over the complete IR and metadata, validating magic/counts, frame
and def-slot ranges, CFG/PHI ranges, source PCs, exact expected guard masks,
admitted opcodes, string constant/key kgc indices/types, upvalue index
bounds, exact store/return effect ledger and commit/resume PCs, and live-slot
mask. Any mismatch increments S2 `entry_declined` and falls back to original
bytecode before any effect. Verifier parameter-guard cross-checks accept only
the exact legacy or exact S2 requirement derivation under S2 provenance, as
described in the Plan 4.4 compatibility section, and reject all other stored
paramreq values.

The S2 entry executes over the real Lua frame using local definition/slot
images. On a guard decline after earlier committed stores, it materializes
all frame slots into the existing Lua frame and returns the exact later source
bytecode PC; it never restarts the call or replays committed effects. On a
normal return it materializes the frame and returns the official RET bytecode
PC so the normal VM return path completes the call. No C wrapper frame is
created. Default JIT and genuine `-joff` lanes share these semantics.

## W2 files

* Source: `src/lj_xi.h`, `src/lj_xi.c`, `src/lj_xi_lower.c`.
* W2 test: `test/v3/xi_ssa_m11s2.lua`.
* This note: `v3/docs/XI_SSA_M11S2.md`.
* Existing M11-S1 files, manifests, docs, W3 harness, and tracker files are
  untouched by W2.
