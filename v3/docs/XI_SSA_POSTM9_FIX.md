# XI-SSA post-M9 correctness fix candidate (W2 candidate, not a proof)

Status: W2 implementation candidate for the lead-approved post-M9 fix scope
(`coord/x64/postm9_fix_plan.md`). This document records the candidate changes,
boundaries, and non-claims only. Independent verification is separate; this
file is not an acceptance or verification PASS record.

## 1. Scope and source boundary

Base integration commit: `4b43a13daf3bbce36b248efdcf53fc4a5cf9a930`.
Allowed changed tracked paths for this candidate:

- `src/lj_record.c`, `src/lj_record.h` — shared checkhook guard helper
  (CORE-01).
- `src/lj_xi_jit.c` — CORE-01 guard call placement, CORE-03 comparison
  predicate fix, CORE-08 redundant condition removal.
- `src/Makefile.dep` — BLD-02 manual direct dependency additions only.
- New candidate test: `test/v3/xi_ssa_postm9_fix.lua`.
- New candidate document: `v3/docs/XI_SSA_POSTM9_FIX.md` (this file).

Historical M8/M9 proof, manifest, verifier, and frozen candidate files are
unchanged by this candidate. No shared count documents, verifier tests,
`v3/scripts/doc_check.sh`, `src/Makefile`, or integration trees are modified.
M9 candidate tests and docs remain byte-identical historical inputs.

## 2. Candidate fixes

### CORE-01 — shared checkhook guard for XI loop traces

`lj_record_emit_checkhook_guard()` is declared in `src/lj_record.h` and
implemented in `src/lj_record.c`. Under `LUAJIT_ENABLE_CHECKHOOK` it emits the
same volatile `&J2G(J)->hookmask` `IR_XLOAD`, `IR_BAND` with
`LUA_MASKLINE|LUA_MASKCOUNT` (`+12`), and `IR_EQ 0` guard used by the standard
recorder. Without `LUAJIT_ENABLE_CHECKHOOK` it is a no-op stub and the guard
emission call sites are compiled out. The standard recorder calls the shared
helper inside its existing guard block; the `xi_handled` bypass for the legacy
post-stop path is retained.

`lj_xi_jit_record_loop()` calls the helper immediately after snapshot #0 at
`entry_pc` and before `XI_LOAD_INIT_PHIS` or any body instruction (allocations,
stores, calls, arithmetic). Snapshot #0 has an empty slot map and entry PC and
is already an attached exit snapshot, so a hookmask guard failure exits to the
interpreter at the loop body entry before side effects, without adding or
reordering snapshots and without emitting IR after `lj_record_stop()`.

### CORE-03 — unordered NaN semantics in `xi_cmp_known`

For `XI_OP_LT/LE/GT/GE` with both concrete tags `XICV_NUM`,
`xi_cmp_known()` now delegates to `lj_ir_numcmp()` with `xi_cmp_irop()`.
This matches the executor and IR predicates: `LT = a < b`, `LE = a <= b`,
`GT = !(a <= b)`, `GE = !(a < b)`, so NaN is false for LT/LE and true for
GT/GE. Mixed or non-number tags still return "unknown" and take the runtime
reject/fallback path. `EQ/NE` handling is unchanged.

### CORE-08 — redundant condition removal

Only the redundant pair
`if (!sc->m8hfn && in->def >= sc->ndefs) lj_trace_err(...)` in
`xi_emit_m8_getupval()` is removed. The following combined bounds/operand
check remains. The two cleanup items reported in audit2 for duplicate
assignments are not present in this base tree and are not touched.

### BLD-02 — direct dependency lines

`src/Makefile.dep` is edited manually: `lj_xi.o` gains `lj_strscan.h`;
`lj_xi_jit.o` gains `lj_state.h`, `lj_tab.h`, and `lj_strscan.h`. No other
dependency line is reformatted and `make depend` is not run.

## 3. Candidate test coverage

`test/v3/xi_ssa_postm9_fix.lua` is a deterministic W2 candidate test, runnable
with JIT enabled and with `-joff`, printing only deterministic PASS/FAIL
status:

- Runtime parameter comparison matrix for `LT/LE`, source `>/>=`, synthetic
  `not (<=)`/`not (<)` (the unordered `GT/GE` bytecode predicates), and
  `EQ/NE`, covering NaN left/right/both, signed zeros, finite values, and
  `±inf`; asserts exact interpreter parity and trace build with zero aborts
  where legal.
- Const-known comparison matrix where both operands fold to concrete numeric
  constants (including folded NaN from `0/0`), asserting the explicit
  predicate rows and exact result.
- Post-trace numeric mutation to NaN/edge arguments with oracle parity.
- Mixed string/number, string/string, boolean, nil, and NaN-string runtime
  cases, checking interpreter error/fallback parity.
- Safe smoke of accepted M8 (`call_helper_loop`) and M9 (`table_alloc_loop`)
  shapes with exact checksums and trace status, without performance claims.

## 4. Explicit non-claims and remaining verification

- This is a W2 candidate; CORE-01/CORE-03/CORE-08/BLD-02 are not claimed fixed
  until independent verification completes.
- Only deterministic `debug.sethook`-style and probe-based checkhook evidence
  is targeted; no asynchronous signal/thread hook test is claimed by this
  document.
- No hook-aware XI machine-code instrumentation beyond the volatile entry guard
  is implemented or claimed.
- No performance, promotion, unified-IR/VM, ARM64/RV64, or complete LuaJIT 3.0
  claim is made. The checkhook build is an opt-in build variant; no claim is
  made that the checkhook guard is free or that any frozen M9 numerical gate
  value applies unchanged to the checkhook build.
- CORE-02 is not reopened; CORE-08 duplicate-assignment items absent from the
  base blob are not fabricated. Historical M9 manifest expectations remain
  historical and are not rewritten here.
