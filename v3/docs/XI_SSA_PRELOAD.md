# XI-SSA canonical preload/serialization tooling slice

Status: experimental tooling follow-on to XI-SSA M2, **not M3** and not the
shared XI→trace-IR JIT slice. It serializes the existing immutable `LXIR`
sidecar to a canonical blob and re-attaches a verified sidecar to a matching
Lua prototype. It does not add a JIT consumer, does not persist XI IR into
`string.dump` output, and does not claim a stable cross-version format.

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
  - Deserializes, checks the prototype fingerprint/metadata, and runs the
    independent `lj_xi_verify()` verifier before attaching the sidecar.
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

## Canonical blob format (`XIB1`, format 1)

All integers are little-endian; the blob has no host padding and no GC
pointers. The 48-byte header is:

| Offset | Size | Field |
|---:|---:|---|
| 0 | 4 | magic `0x31424958` (`"XIB1"`) |
| 4 | 4 | blob format = `1` |
| 8 | 4 | `LXIR_VERSION` (currently `3`) |
| 12 | 4 | payload byte length |
| 16 | 4 | CRC-32 (IEEE, tableless) over payload bytes only |
| 20 | 4 | `proto_sizebc` |
| 24 | 4 | `proto_sizekgc` |
| 28 | 4 | `numparams` |
| 32 | 4 | `framesize` |
| 36 | 4 | `LXIR.flags` (must be `0` in format 1) |
| 40 | 8 | 64-bit FNV-1a prototype fingerprint |

The payload is a fixed sequence with no alignment padding:

1. nine `u32`: `entry`, `nblocks`, `ninsns`, `nphis`, `nphiargs`, `npreds`,
   `nconsts`, `ndefs`, `nopargs`;
2. `nblocks` × 11 `u32` (`XIBlock` fields);
3. `ninsns` × 7 `u32` (`XIInsn` fields, `line` bit-cast);
4. `nphis` × 4 `u32` (`XIPhi` fields);
5. `nphiargs` × `u32`; `npreds` × `u32`;
6. `nconsts` × (`u32 tag`, `u32 idx`, `u64` IEEE-754 double bits);
7. `nopargs` × `u32`;
8. `numparams` bytes of entry parameter guard bits (`XI_PREQ_*`).

The prototype fingerprint hashes prototype layout metadata (`numparams`,
`framesize`, persistent flags, `sizebc`, `sizekn`, `sizekgc`, `sizeuv`),
bytecode instructions, numeric constants (type + bits), and GC constants
(string bytes; template tables array/hash contents and metatable presence).
It deliberately excludes transient flags such as `PROTO_NOJIT` and debug line
information. A blob from a prototype with different constants or bytecode is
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
- any failure from `lj_xi_verify()` (layout/CFG/dominance/SSA/types/guards).

All deserialization allocations are bounded by the same `LXIR_MAX_*` limits
and freed on every error path. Malformed input is treated as untrusted data,
not as a reason to skip verification.

## Tests and validation

`test/v3/xi_ssa_preload.lua` (run by `test/v3/run.sh` in default and `-joff`
modes) covers:

- API surface and deterministic canonical blobs across fresh prototypes;
- zero M2 stats side effects for `dump`/`preload`, then `compile` reuse/stats;
- roundtrip across M2 op families: arithmetic, branches, `RETN`, local tables
  (`TNEW`/`TDUP`/raw get/set), strings, upvalues, calls and loops;
- prototype fingerprint/metadata rejection (numeric, string, table-template,
  parameter-layout and bytecode-size differences);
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

## Honest limits

- This is **not** the M3 shared JIT / XI→trace-IR numeric-loop slice; there is
  no JIT consumer and no mcode generated from XI IR.
- `xi.dump`/`xi.preload` are explicit tooling APIs. XI IR is still not
  serialized by `string.dump`, not auto-loaded from bytecode, and not stored in
  a separate package format.
- Blob format 1 is tied to `LXIR_VERSION` and the prototype fingerprint of the
  current build; cross-version/cross-build compatibility is not promised.
- The prototype fingerprint depends on template-table contents in their
  current deterministic layout; it is a binding check, not a general
  cross-implementation table canonicalization scheme.
- Same-build x64 validation only; ARM64/RV64 runtime and cross-arch blob
  interchange are unverified.
