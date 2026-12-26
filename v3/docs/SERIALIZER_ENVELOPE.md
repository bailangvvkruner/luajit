# Serializer envelope v1 and hardening notes

Status: experimental prototype (`v3/serializer/envelope.lua`, pure Lua 5.1).
This document covers the versioned Lua envelope, the C binary serializer
hardening in `src/lj_serialize.c`, the deterministic fuzz matrix in
`test/v3/serializer_fuzz.lua`, and the remaining gaps. The existing JSON codec
API (`v3.serializer.json`, `v3-json 0.1`) and the C `string.buffer` binary wire
format are unchanged.

## 1. Envelope format v1

`v3.serializer.envelope` wraps JSON payloads (or arbitrary raw bytes through
`frame`/`unframe`) in a self-delimiting frame. All multi-byte integers are
big-endian, 1-based offsets:

| Offset | Size | Field |
|---|---:|---|
| `1..4` | 4 | magic bytes `"LJ3S"` (`0x4c 0x4a 0x33 0x53`) |
| `5` | 1 | format version = `1` |
| `6` | 1 | flags = `0` (reserved; nonzero is rejected) |
| `7` | 1 | schema length `S` (`1..64`) |
| `8..7+S` | `S` | schema token, ASCII `[A-Za-z0-9_.-]` |
| `8+S..11+S` | 4 | payload length `P` as u32 big-endian |
| `12+S..11+S+P` | `P` | payload bytes |
| `12+S+P..15+S+P` | 4 | ADLER-32 checksum (u32 big-endian) over bytes `1..11+S+P` |

Total frame length is `15 + S + P` bytes (`MAX_OVERHEAD = 79` including the
maximum schema). The checksum covers the header and payload; it detects
accidental corruption/truncation/trailing data, not an active attacker (it is
not a cryptographic MAC). Deterministic output: same value + options produce
identical bytes; object keys are sorted by the JSON layer.

Validation order: input type/size, magic, version, flags, schema length/token
(and optional expected schema match), declared payload length against
`max_payload`, exact total length (`truncated` vs `trailing`), then checksum,
then payload JSON decoding. Unknown option names are rejected; envelope options
are separated from JSON options, and the remaining options are validated by
`v3.serializer.json`. Decode never evaluates Lua code and creates only plain
Lua values.

## 2. API and limits

Module `v3.serializer.envelope` (file `v3/serializer/envelope.lua`):

- `encode(value [, opts]) -> string` (raises on error)
- `decode(data [, opts]) -> value` (raises on error)
- `try_encode(value [, opts]) -> string | nil, err`
- `try_decode(data [, opts]) -> value | nil, err`
- `frame(payload [, opts]) -> string` (raw bytes; no JSON validation)
- `unframe(data [, opts]) -> payload, meta` where `meta` has `version`,
  `flags`, `schema`, `payload_len`, `checksum`, `total_size`
- Constants: `_VERSION = "v3-envelope 0.1"`, `FORMAT_VERSION = 1`,
  `MAGIC = "LJ3S"`, `MAX_SCHEMA_LEN = 64`, `MAX_OVERHEAD = 79`,
  `DEFAULT_MAX_PAYLOAD = 1048576`, `MAX_PAYLOAD_CAP = 2147483647`,
  `DEFAULT_SCHEMA = "value"`

Envelope options:

| Option | Default | Behavior |
|---|---|---|
| `schema` | `"value"` on encode/frame; unrestricted on decode/unframe | Token length `1..64`, bytes `[A-Za-z0-9_.-]`. Encode/frame validates; decode/unframe validates the header and requires an exact match only if `opts.schema` is supplied. |
| `max_payload` | `1048576` (1 MiB) | Integer `1..2147483647`; bounds payload bytes on encode/frame and declared/actual payload on decode/unframe before checksum work. |

Stable errors are strings prefixed `envelope encode error [category]: ...` or
`envelope decode error [category]: ...` (categories include `type`,
`truncated`, `magic`, `version`, `flags`, `schema`, `size`, `trailing`,
`checksum`, `payload`); option failures use `envelope <phase> option error:`.
`try_decode` has the usual `nil, null_mode="nil"` ambiguity for a valid
top-level JSON `null`; check the second return or use `decode` when that case
matters. `frame`/`unframe` are bounded by `max_payload` too.

## 3. C serializer (`src/lj_serialize.c`) hardening

The binary `string.buffer` format and API are preserved. Hardening changes in
decode:

- remaining-length checks use `(size_t)(w - r)` instead of forming `r + n`
  pointers near/past the end, for U124 prefixes, strings, ints, doubles,
  lightuserdata, int64/uint64/complex;
- dictionary/metatable index `0xffffffff` is rejected before the post-read
  `idx++` can wrap to slot 0;
- table tags with a zero array/hash count, or a leading-hole tag with array
  count `< 2`, are rejected as bad tags;
- the existing remaining-byte count bounds (`narray`/`nhash` must fit the
  remaining bytes) still prevent short malformed buffers from requesting huge
  table allocations;
- depth guard (100), duplicate hash key checks, nil/NaN key rejection,
  standalone trailing-data check and valid-stream behavior remain intact.

Encoder-side depth/cycle/unsupported-type rejection is unchanged and covered by
the fuzz test. No version/magic/checksum was added to the C binary format
(would break `string.buffer` compatibility); the versioned envelope lives in
the Lua layer.

## 4. Tests and validation

`test/v3/serializer_fuzz.lua` uses a deterministic 32-bit LCG PRNG and checks:

- envelope format header/API/round-trip/determinism, try_* return contract,
  option validation, custom schema, raw/empty frames;
- every proper truncation and every single-bit flip of an envelope frame is
  rejected, plus trailing/concatenated/prepended bytes, unknown version/flags,
  corrupted schema/length/checksum/payload, payload-length bombs, oversized
  input and framed invalid JSON (duplicate keys, trailing data, invalid UTF-8,
  deep nesting);
- JSON strict grammar truncations/control-byte injection/bit flips/duplicate
  keys/UTF-8/cycles/shared/depth/size and randomized garbage/mutations;
- C `string.buffer` roundtrips, all proper prefixes (EOB), trailing data,
  every single-bit flip, random bytes through `decode` and buffer methods,
  random mutations, invalid tags `0x13..0x1f`, inconsistent/huge table counts,
  duplicate/nil/NaN keys, crafted depth 101, dictionary index overflow and
  encoder rejection paths;
- CTFE `to_json`/`serialize` consistency with `v3.serializer.json` and the
  envelope for its supported subset (finite numbers, valid UTF-8 strings,
  acyclic plain tables; exact bytes for a shared simple subset). Unsupported
  CTFE JSON cases (non-finite numbers, cycles) still reject as documented.

Run under the serialized build/test lock from the repository root:

```sh
./src/luajit test/v3/serializer_fuzz.lua
./src/luajit -joff test/v3/serializer_fuzz.lua
```

Default and `-joff` print the identical final line with check count and
ADLER-like digest. Existing tests (`serializer_json.lua`,
`serializer_buffer.lua`, `ctfe_core.lua`, `ctfe_memory.lua`) remain unchanged
and should also pass in both modes.

## 5. Remaining gaps / honest limitations

- The envelope is a pure Lua prototype: it is not loaded by default, not
  integrated into the C compiler/IR/selfhost/cache, and C `string.buffer`
  streams cannot carry or validate envelope headers.
- No cross-language schema registry or semantic payload validation: the schema
  token is an ASCII identifier only; callers must validate decoded structure.
- ADLER-32 is an integrity check, not cryptographic authentication. Untrusted
  inputs still need transport authentication and application limits.
- Single-frame API only (`unframe` rejects trailing bytes); no multi-frame
  streaming API, no streaming/SAX JSON, no dictionary/compression, no pretty
  output.
- JSON payload remains strict UTF-8 text: arbitrary binary Lua strings/cdata
  need `frame`/`string.buffer`/app-level encoding.
- CTFE keeps its independent JSON/literal encoder (differences such as empty
  table `[]` vs `{}` and `%.17g` formatting are intentional in the prototype);
  consistency is tested only within the documented supported subset, not
  forced for unsupported features or `string.buffer`/cdata.
- No C-side fuzz target/sanitizer corpus beyond this Lua runner; no full
  C engine integration or cross-language serializer schema yet.
