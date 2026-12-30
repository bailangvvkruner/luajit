# XI-SSA M13-S1 Option-A boundary handoff contract (v7 / XIB1 format 5)

This note describes the W2 M13-S1 implementation contract. It is an
implementation record, not independent verification evidence: W3 owns
independent verification and the tracker owns compliance evidence.

## Scope and nonclaims

M13-S1 implements Option A only: a verified effect-safe LXIR prefix executes
inside a marked function; every call, tail-call, vararg, upvalue-write, return,
or other admitted boundary materializes exact live frame state and returns the
exact boundary source PC to the official VM. The official VM executes the
boundary instruction itself, so the callee is an ordinary official VM frame and
may re-enter M13-S1 at `BC_IFUNCF` or (via M13-A1) conditional `BC_IFUNCV`.
After a non-tail call/return, official bytecode continues the caller at the
exact post-call/return PC; LXIR never re-enters that caller frame.

W2 edited only `src/lj_xi.h`, `src/lj_xi.c`, `src/lj_xi_lower.c`,
`src/lj_xi_ser.c`, `src/lj_xi_jit.c` (H2 guards authorized by amendment
`AUTH_ID=X64-M13S1-001-A1` and A2 tailcall guard helper), `src/lj_record.c`
(single A2 active-V7 tailcall guard call at the start of `lj_record_tailcall`
authorized by amendment `AUTH_ID=X64-M13S1-001-A2`), `src/vm_x64.dasc` (one
bounded M13-A1 `BC_IFUNCV` runtime-gated hook after official vararg frame
setup), and new `test/v3/xi_ssa_m13s1.lua` / this note. No wrapper, synthetic frame, C-side
frame construction, C-held GC root across a call, direct `USET*`/`CALLM`/
`RETM`/`VARG` SSA/top manipulation, direct GC/upvalue-write execution, or JIT
consumption of M13 LXIR is implemented.

Nonclaims: no in-frame LXIR caller continuation; no direct vararg-body/VARG
execution in LXIR; no direct upvalue-write execution or direct GC barrier path;
no complete M13/full SSA executable IR; no default-lane LXIR execution,
performance, cross-arch/selfhost/Platform, or combined ASan+UBSan claim.

## Runtime surface, identity, and canonical counters

* `xi.m13s1.optin(f)` accepts a Lua function, attaches the runtime-only
  `XI_F_M13S1_ENTRY` marker and live metadata registry entry, and returns exact
  identity `(f)` with no wrapper/closure/C frame. Repeating opt-in on an
  already-active `(pt, xi)` is idempotent (same identity, no recompile or
  counter change).
* `XI_F_M13S1_ENTRY` is the runtime activation bit and requires a consistent
  live registry entry. `XI_F_M13S1_VERIFIED` is inert provenance only, never
  activates entry execution, is never accepted from a blob, and is never
  serialized. All M13 flags/metadata/registry state are runtime-only and zero
  on the wire. A successful preload clears all active-mode entry markers and
  registry entries while preserving identity; failed preload clears nothing;
  fresh preload is inert until clean opt-in.
* `xi.m13s1.stats()` returns exactly the canonical 13-entry keyset:
  `entry_compiled`, `entry_rejected`, `entry_executed`, `entry_deopts`,
  `entry_guard_failures`, `entry_replays` (always zero), `entry_declined`,
  `entry_call_boundaries`, `entry_tailcall_boundaries`,
  `entry_vararg_boundaries`, `entry_upvalue_write_boundaries`,
  `entry_return_boundaries`, `entry_other_boundaries`.
  `xi.m13s1.statsreset()` resets only these counters. Legacy `xi.stats` and
  M11/M11-S2/M12-S1/M12-S2 APIs/tests/counters remain unchanged and isolated;
  cross-mode conflicts fail closed in every direction and never activate or
  compose two modes.

## Option-A prefix, exact-PC rule, and boundary metadata/effect ledger

The whole-function lowerer/verifier admits a verified prefix of pure,
guard-checked operations (`PARAM`, `CONST`, `MOV`, `NOT`, `UNM`, arithmetic
including guarded variants, primitive comparisons/tests/branches, raw table
reads `TGETV`/`TGETS`/`TGETB`/`TGETR`, read-only `GETUPVAL`, and guarded
`LEN`/`CAT` where supported) under the M12 strict-or-stricter runtime gates.
Everything else fails closed at compile/preload time or as a pre-effect `-1`
decline with bytecode, slots, top, and hook state unchanged.

Every admitted boundary is represented explicitly by an `LXIR` op with
`XI_M13S1_FX_BOUNDARY`, exact `srcpc`, `span = 1`, `guard_mask = 0`,
`boundary_kind`, `effect_class`, `arg_first`/`arg_count`, and
`result_first`/`result_count` (or `XI_NODEF` for opaque dynamic ranges),
`resume_pc`, and `continuation_pc`. Boundary blocks have no LXIR successor;
the verifier/preflight enforce dominance and exact continuation metadata.
Dynamic multi-result ranges (`CALL`/`CALLM` with dynamic result count,
`CALLT`/`CALLMT`, `VARG`, `RETM`) remain opaque: they carry zero SSA result
defs and any LXIR path consuming a dynamic result must prove boundary dominance,
otherwise failure is fail-closed.

`CALL`/`CALLM`/`CALLT`/`CALLMT`, `VARG`, `RETM`/`RET`/`RET0`/`RET1`, upvalue
writes `USETV`/`USETS`/`USETN`/`USETP`, and admitted other effect boundaries
(`TNEW`, `TDUP`, `TSET*`, `GGET`/`GSET`, `CAT`, `FNEW`, `UCLO`, iterator/loop
forms, compound/bitwise operations) hand off to the official VM at the exact
boundary source PC. Boundary returns are non-negative; a negative entry return
is a pre-effect decline in the current frame. The official VM executes the
boundary with exact live frame slots/top; it continues the caller at the
official post-call/return PC and does not re-enter the caller in LXIR.

Entry/preflight gates require at least M12 strictness: active main-thread
Lua state, no debug/user hook or hook active state, idle trace/JIT state,
GC-safe/allocator/stack-safe conditions, consistent marker/registry, exact
prototype fingerprint and shape, no `PROTO_CHILD`/`PROTO_FFI`/`PROTO_NOJIT`/
`PROTO_ILOOP` (vararg `PROTO_VARARG` is admitted only through M13-A1), valid
opcode/operand/branch/SSA/dominance/effect metadata. Fail closed before any
effect.

## M13-A1 vararg entry and M13 boundary classes

M13-A1 is the single bounded `BC_IFUNCV` entry hook in `src/vm_x64.dasc`,
placed after official vararg frame setup/parameter handling and matching the
`BC_IFUNCF` entry convention. It is runtime-gated on the prototype `xi`
pointer and reloads `BASE` from `L->base` on a negative decline because the C
call may clobber it. Official vararg frames retain `FRAME_VARG` function/delta
layout, fixed-parameter copies, missing-slot clearing, and vararg markers; LXIR
does not manipulate vararg markers/delta/top. `BC_VARG` and vararg-dependent
top operations are handoff boundaries. `BC_IFUNCV` is entered only when the
`PROTO_VARARG` prototype/header is verified (`BC_FUNCV` header); non-vararg
functions use inherited `BC_IFUNCF` dispatch.

Boundary classification in metadata and counters is call (`CALL`/`CALLM`),
tailcall (`CALLT`/`CALLMT`), vararg (`VARG`), upvalue-write (`USET*`),
return (`RET*`/`RETM`), and other admitted effect boundary (`XI_M13S1_BK_OTHER`).
- H4 upvalue/table boundaries: `USET*` hand off to the official VM so the
  official store/GC barrier/open-upvalue semantics execute; LXIR never executes
  the store or barrier directly. Open-upvalue, `FNEW`, table-metamethod, and
  `__index`/`__add` cases fail closed pre-effect when not provable and are
  explicitly tested.
- Effect ledger fields (`boundary_kind`, `srcpc`, `span`, arg/result ranges,
  liveness, `continuation_pc`, `effect_class`) are verified at compile/preload
  and re-verified after deserialization; no boundary instruction is split
  between LXIR and VM.

## v7 / XIB1 format 5 serialization gate

`LXIR_VERSION_V7 = 7` and `XI_SER_FORMAT_V7 = 5` are the actual next unused
pair after M12-S2 closeout (formats 2/3/4 and versions 4/5/6 remain unchanged).
The v7/format-5 header carries exact prototype fingerprint fields
(bytecode/parameter/GC-constant/framesize metadata), zero serialized flags,
bounded table sizes, no trailing bytes, CRC over the payload, and structural
re-verification after deserialization. Any mismatch in magic, format/version
pairing, flags, payload length, CRC, fingerprint, table sizes, opcode/operand/
branch/SSA/boundary/effect metadata, or trailing bytes fails closed without
mutation. Legacy `xi.*` compile/dump/preload/exec APIs reject v7 sidecars
fail-closed; legacy v4/v5/v6 serialized bytes, behavior, and diagnostics
remain unchanged (including historical format-5 mutation diagnostic), and
runtime modes never serialize.

## H2 JIT fail-closed guards and opt-in hazards

Under amendment `AUTH_ID=X64-M13S1-001-A1`, JIT guards are runtime-gated on
`XI_F_M13S1_ENTRY`:
* `lj_xi_jit_root_blocked` and `lj_xi_jit_side_blocked` reject traces rooted at
  or side-exiting from an active V7 prototype; inactive/inert V7 preloads and
  legacy V4/V5 behavior are unchanged.
* `lj_xi_callframe_before_call` performs bounded direct-V7-callee rejection
  (closure or `__call` metamethod resolved) by aborting recording on active-V7
  callers, while preserving valid V5 callframe paths.
* A2 closes the tailcall recorder bypass without touching legacy V5 callframe
  semantics: `lj_record_tailcall` has exactly one call to the narrow
  `lj_xi_m13s1_tailcall_guard` before `rec_call_setup`. The helper applies the
  same bounded active-V7 direct Lua callee or directly resolvable `MM_call`
  check and aborts recording via `lj_trace_err(J, LJ_TRERR_BADTYPE)`. It does
  not route `BC_CALLT`/`BC_CALLMT` through the legacy V5 callframe token/stat
  path; existing root/side/direct-call guards and inert/legacy behavior remain
  unchanged.
* `xi_m13s1.optin` rejects active JIT/GC trace hazards pre-effect (`HOOK_GC`,
  non-idle `J->state`, non-null `jit_base`) and flushes a pre-existing proto
  trace via `lj_trace_flushproto` only after clean activation. Inert preload,
  failed opt-in, and legacy behavior remain unchanged.

## Tests and implementation evidence

The owned authoritative test `test/v3/xi_ssa_m13s1.lua` covers C1-C4: API/
keyset/reset/mode isolation; call result counts zero/one/multiple, tailcalls,
recursion, stack growth, C/fast/metamethod/`__call` callees; returns
`RET0`/`RET1`/`RETN`/`RETM`; vararg M13-A1 entry (`BC_FUNCV` header, fixed
params, missing slots, VARG boundary, 500-arg growth, vararg tailcall, debug
locals/traceback parity); upvalues `USET*`/open upvalue/`FNEW`/`__index`/
`__add` H4 fail-closed behavior; opaque multi-result dominance; error/pcall/
xpcall/traceback frame identity; coroutine yield/resume non-main-thread
fail-closed parity; line/count/call/return hooks; H2 JIT active/inert/callee/
`__call`/trace-flush/trace-callback/GC-finalizer hazard tests; v7/format 5
serialization mutations and legacy/cross-mode preload isolation; default and
`-joff` lanes; A2 regression covers unmarked hot caller tailcalls via
`BC_CALLT`/`BC_CALLMT`/`__call` to active V7 callees (500 calls must enter M13
with no caller trace consuming the callee), plus plain unmarked/inert preload
default-JIT and no-JIT parity. Raw W2 logs are under
`coord/x64/m13s1_impl_logs/` and `coord/x64/m13s1_impl_logs_a2/`; W2 does not
self-certify independent verification PASS.
