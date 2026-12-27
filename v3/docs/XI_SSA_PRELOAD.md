# XI-SSA canonical preload/serialization tooling slice

Status: experimental tooling follow-on to XI-SSA M2, now carrying the
`LXIR_VERSION=4` (`XIB1` format 2) def→slot/natural-loop metadata introduced by
M3 and unchanged by M4's read-only table-load extension. Preload tooling itself
still attaches a verified M2 interpreter sidecar; `xi.jit.compile` is a separate
API/consumer for the closed numeric/read-only-table loop shapes. It does not persist
XI IR into `string.dump` output and does not claim a stable cross-version
format.

## API

`require("jit.xi")` / `jit.xi` keeps the M0–M2 API and adds two helpers:

- `xi.dump(fn)` → `blob` or `nil, err`
  - `fn` must be a Lua function.
  - If the prototype already has a verified `LXIR` sidecar, serializes it.
  - Otherwise compiles a temporary sidecar, serializes it, and frees the
    temporary IR. **`xi.dump` does not attach a sidecar to the prototype.**
  - Does not change any `xi.stats()` counter.
- `xi.preload(fn, blob)` → `true` or `nil, err`
  - `fn` must be a Lua function and `blob` must be a string.
  - Deserializes, checks the prototype fingerprint/metadata, runs the
    independent `lj_xi_verify()` verifier, and re-lowers the prototype to
    confirm that the payload is semantically equivalent to the compiler's
    lowering (debug `line` metadata is ignored). A structurally valid but
    forged/mutated payload is therefore rejected with `does not match
    prototype lowering`.
  - Does not change any `xi.stats()` counter. A later `xi.compile(fn)` sees
    the attached sidecar and counts it as reused (normal `compile` stats).
  - If the prototype already has a sidecar: the same canonical blob is
    idempotent (`true`); a different blob returns `nil, err` without changing
    the existing sidecar.
  - Failed preload leaves the prototype without a sidecar (or with its previous
    sidecar unchanged).

`xi.compile`, `xi.stats`, `xi.statsreset`, `xi._verify_selftest` and the M2
runtime/fallback semantics are unchanged. Preloaded IR executes only through
the normal M2 XI interpreter path.

## Canonical blob format (`XIB1`, format 2)

All integers are little-endian; the blob has no host padding and no GC
pointers. The 48-byte header is:

| Offset | Size | Field |
|---:|---:|---|
| 0 | 4 | magic `0x31424958` (`"XIB1"`) |
| 4 | 4 | blob format = `2` |
| 8 | 4 | `LXIR_VERSION` (currently `4`) |
| 12 | 4 | payload byte length |
| 16 | 4 | CRC-32 (IEEE, tableless) over payload bytes only |
| 20 | 4 | `proto_sizebc` |
| 24 | 4 | `proto_sizekgc` |
| 28 | 4 | `numparams` |
| 32 | 4 | `framesize` |
| 36 | 4 | `LXIR.flags` (must be `0`; transient eligibility flags are not serialized) |
| 40 | 8 | 64-bit FNV-1a prototype fingerprint |

The payload is a fixed sequence with no alignment padding:

1. eleven `u32`: `entry`, `nblocks`, `ninsns`, `nphis`, `nphiargs`, `npreds`,
   `nconsts`, `ndefs`, `nopargs`, `ndefslots`, `nloops`;
2. `nblocks` × 11 `u32` (`XIBlock` fields);
3. `ninsns` × 7 `u32` (`XIInsn` fields, `line` bit-cast);
4. `nphis` × 4 `u32` (`XIPhi` fields);
5. `nphiargs` × `u32`; `npreds` × `u32`;
6. `nconsts` × (`u32 tag`, `u32 idx`, `u64` IEEE-754 double bits);
7. `nopargs` × `u32`;
8. `numparams` bytes of entry parameter guard bits (`XI_PREQ_*`);
9. `ndefslots` × (`u32 slot`, `u32 nslots`) v4 def→slot metadata;
10. `nloops` × five `u32` (`header`, `latch`, `loop_pc`, `entry_pc`, `flags`)
    natural-loop metadata (recomputed and verified against CFG/bytecode on
    load; transient eligibility flags are recomputed).

The prototype fingerprint hashes prototype layout metadata (`numparams`,
`framesize`, persistent flags, `sizebc`, `sizekn`, `sizekgc`, `sizeuv`),
normalized bytecode instructions, numeric constants (type + bits), and GC
constants (string bytes; canonical template-table contents and metatable
contents). Template tables are hashed by logical contents, independent of
internal `asize`/`hmask`/node order; self-reference entries used by LuaJIT as
nil-value template markers are treated as absent/nil entries, and nested
tables are memoized/cycle-bounded. Transient flags such as `PROTO_NOJIT` and
debug line information are excluded. JIT-patched bytecode variants
(`BC_IFUNCF`/`BC_JFUNCF`, `BC_ILOOP`, `BC_JFORI`, etc.) are normalized; a
`BC_JLOOP` patch is resolved to the trace's original `startins` when the trace
is present. The same normalization is used by v4 lowering/verifier, so dumping
or preloading an existing sidecar after JIT patching remains stable; unresolved
patches without an owning trace fail closed. A blob from a prototype with different constants or bytecode is
rejected even when the XI IR shape is otherwise identical.

## Validation and failure behavior

`lj_xi_deserialize()` rejects before attachment on any of:

- truncated/short header or payload, trailing bytes, payload-length mismatch;
- bad magic, unsupported format, `LXIR_VERSION` mismatch, non-zero flags;
- CRC-32 mismatch;
- prototype metadata (`sizebc`/`sizekgc`/`numparams`/`framesize`) or
  fingerprint mismatch;
- counts outside `LXIR_MAX_*`, inconsistent CFG edge bounds, or payload layout
  not matching the counts;
- constant tag outside `XI_C_NIL..XI_C_STR`;
- any failure from `lj_xi_verify()` (layout/CFG/instruction coverage/
  dominance/SSA/types/guards); every payload instruction must be covered by
  exactly one block range;
- provenance mismatch after re-lowering the target prototype.

All deserialization/verification allocations are bounded by the same
`LXIR_MAX_*` limits and freed on structural/validation error returns. As
elsewhere in the LuaJIT core, an allocator OOM longjmp can abort an operation
without running C cleanup; graceful recovery from OOM during `dump`/`preload`
is not promised. Malformed input is treated as untrusted data, not as a
reason to skip verification.

The CRC-32 and prototype fingerprint are integrity/binding checks, not
authentication. `xi.preload` additionally checks compiler-lowering provenance
(ignoring debug line metadata), so a payload that passes verification but
changes executable behavior relative to the prototype is rejected. Callers
should still treat serialized blobs as executable artifacts from a trusted
source; the format does not provide signatures.

## Tests and validation

`test/v3/xi_ssa_preload.lua` (run by `test/v3/run.sh` in default and `-joff`
modes) covers:

- API surface and deterministic canonical blobs across fresh prototypes;
- zero M2 stats side effects for `dump`/`preload`, then `compile` reuse/stats;
- roundtrip across M2 op families: arithmetic, branches, `RETN`, local tables
  (`TNEW`/`TDUP`/raw get/set), strings, upvalues, calls and loops;
- prototype fingerprint/metadata rejection (numeric, string, table-template,
  parameter-layout and bytecode-size differences);
- canonical template-table binding: array-template `string.dump` roundtrips
  (default and deterministic `"d"`), content-preserving capacity mutation
  stability, self-marker templates, and layout-independent hashing;
- provenance rejection of a structurally valid forged payload, while debug
  `line` metadata mutations remain accepted;
- JIT-patched prototype dump normalization/preload stability for hot loops;
- corrupt/truncated/malformed blobs with and without valid CRC, including
  payload count/layout/entry/constant-tag mutations;
- idempotent preload, different-blob rejection, invalid API arguments,
  entry-guard fallback accounting and `string.dump` interaction (including a
  table-template function);
- GC/lifecycle stress with fresh prototypes, repeated preload/compile and
  `collectgarbage("collect")`.

Remote validation (x64 Docker builder, serialized workspace
`luajit3_xi_preload`): clean build 0 warnings; `xi_ssa_preload.lua` default and
`-joff` PASS; existing `xi_ssa_m0/m1/m2` and `xi_ssa_diff`/`m1_diff`/`m2_diff`
default/`-joff` all PASS; full `test/v3/run.sh` 53 scripts × 2 = 106
invocations RC=0, 0 FAIL. ASan/UBSan validation is recorded in
`V3_STATUS.md`/the integration validation log.

## M4 compatibility notes

M4 adds read-only table loads to the closed XI-built loop JIT consumer using
the same `LXIR_VERSION=4`/`XIB1` format 2 sidecar; the serializer layout,
canonical blob and provenance rules are unchanged. `xi.dump`/`xi.preload`
roundtrip a table-loop sidecar, `xi.preload` recomputes transient eligibility
after re-lowering, and JIT-patched table-loop prototypes dump stably because
`lj_xi_norm_bc` normalizes patched bytecode. Forged eligibility flags,
parameter guard metadata, defslot entries or CONST instruction indices reject;
debug-line mutations remain accepted. See `XI_SSA_M4.md` for the M4 shape and
tests.

## Honest limits

- This tooling is separate from the opt-in M3/M4 loop JIT consumer; it does
  not by itself generate mcode, and `xi.preload` executes through the M2 XI
  interpreter unless the caller separately invokes `xi.jit.compile`.
- `xi.dump`/`xi.preload` are explicit tooling APIs. XI IR is still not
  serialized by `string.dump`, not auto-loaded from bytecode, and not stored in
  a separate package format.
- Blob format 2 is tied to `LXIR_VERSION=4` and the prototype fingerprint of
  the current build; cross-version/cross-build compatibility is not promised.
- The prototype fingerprint hashes canonical template-table contents rather
  than internal table layout, but it is a binding check for this build's
  prototype constants, not a general cross-implementation table
  canonicalization or stable cross-version format.
- `xi.preload` performs a full prototype re-lowering for provenance checking;
  it is not a compile-free shortcut and still uses the M2 XI interpreter, not
  a JIT consumer.
- JIT-patched bytecode variants are normalized from the owning trace's
  `startins` when available; unresolved patches (for example after a trace was
  flushed while stale patched bytecode remains) fail closed. Dumping an existing
  sidecar after JIT patching uses normalized bytecode and stable fingerprint.
- Initial validation was same-build x64 only; cross-arch blob interchange is
  still unverified. Later ARM64 QEMU validation passes the preload
  differential 1131 checks both modes with dual-number fingerprint
  expectations adapted (`ARM64_QEMU_VALIDATION.md`); RV64 remains untested.
