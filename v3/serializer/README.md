# LuaJIT v3 experimental serializer (JSON prototype)

This directory contains an **experimental, pure-Lua** serializer prototype for
the #1092 "extensible compiler / serializer" work item. It is not loaded by
default and does not change the behavior or the wire format of the official
C serializer in `src/lj_serialize.c` / `string.buffer`.

The first module is a deterministic JSON codec:

```lua
package.path = "/path/to/luajit/?.lua;" .. package.path
local json = require("v3.serializer.json")

local text = json.encode({ b = 2, a = 1 })  -- {"a":1,"b":2}
local value = json.decode(text)             -- { a = 1, b = 2 }
```

Tests:

```sh
./src/luajit test/v3/serializer_json.lua
./src/luajit -joff test/v3/serializer_json.lua
./src/luajit test/v3/serializer_buffer.lua
./src/luajit -joff test/v3/serializer_buffer.lua
```

## API

### `json.encode(value [, opts]) -> string`

Encodes one Lua value as a single JSON document (compact, no trailing
newline). Determinism means that for the same Lua value and options the output
bytes are identical across runs and platforms: object keys are sorted
bytewise, numbers use one canonical decimal form, and table traversal uses raw
`next` (never `pairs`/`__pairs`/`__index`).

### `json.decode(str [, opts]) -> value`

Decodes exactly one JSON document. Leading/trailing JSON whitespace is
accepted; any non-whitespace trailing bytes are an error. This function never
throws structured tables: all failures are raised as Lua error strings with a
stable format (see *Errors*).

### Sentinel and explicit table markers

| Export | Meaning |
|---|---|
| `json.null` | Immutable sentinel table. Encodes as JSON `null`; returned by `decode` for JSON `null` by default. Identity comparison is used; `json.is_null(v)` checks it. |
| `json.array_mt` | Metatable marker: `setmetatable(t, json.array_mt)` forces `t` to encode as a JSON array. |
| `json.object_mt` | Metatable marker: `setmetatable(t, json.object_mt)` forces `t` to encode as a JSON object. |
| `json.is_null(v)` | Returns `v == json.null`. |
| `json._NAME`, `json._VERSION` | `"v3.serializer.json"`, `"v3-json 0.1"`. |

Table markers override `array_mode`; they do not change how `decode` creates
plain Lua tables.

## Encode options

All options are optional. Unknown option names, wrong types, and out-of-range
values raise an option error instead of being silently ignored.

| Option | Default | Values / behavior |
|---|---|---|
| `max_depth` | `128` | Integer `1..1000`. Maximum number of nested arrays/objects (a root container is depth 1). |
| `max_size` | `1048576` (1 MiB) | Integer `1..2147483647`. Maximum byte length of the emitted JSON. Checked incrementally. |
| `array_mode` | `"auto"` | `"auto"`: dense 1..n integer-only tables are arrays; other tables are objects. `"array"`: every table is an array (holes/keys validated). `"object"`: every table is an object. |
| `empty_table` | `"object"` | `"object"` -> `{}` or `"array"` -> `[]` for an empty unmarked table in `"auto"` mode. |
| `number_keys` | `"error"` | Object tables normally require string keys. `"string"` converts finite numeric keys with the same canonical number formatter; collisions (for example numeric `1` and string `"1"`) are rejected. |
| `nil_mode` | `"error"` | `"error"`: top-level `nil` and array holes are errors. `"null"`: emit `null` for top-level nil and array holes. (Use `json.null` explicitly for ordinary fields.) |
| `nonfinite` | `"error"` | `"error"`: reject NaN/Inf. `"null"`: encode as JSON `null`. `"string"`: encode as JSON strings `"NaN"`, `"Infinity"`, `"-Infinity"`. |
| `ascii_only` | `false` | If true, escape every non-ASCII Unicode scalar as `\uXXXX` (or a UTF-16 surrogate pair for U+10000..U+10FFFF). |
| `allow_shared` | `false` | By default a table reachable more than once is a shared-reference error. With `true`, shared (acyclic) subtrees are encoded repeatedly as copies; cycles are still rejected. |
| `unsupported` | `"error"` | How to handle functions, threads, userdata, and cdata: `"error"` rejects, `"null"` emits `null`, `"tostring"` converts via `tostring`, or a function `function(value, type_name, path)` returns a replacement Lua value to encode. `nil` is not an unsupported type (see `nil_mode`). |
| `cdata` | follows `unsupported` | Optional cdata-specific mode: `"error"`, `"null"`, `"string"` (uses `tostring`), `"number"` (only if `tonumber(cdata)` succeeds), or a converter function with the same signature. |

### Supported Lua values

* **nil**: rejected by default; `nil_mode="null"` emits `null`. Inside a table,
  absent keys are not part of the table; array holes are detected as described
  below.
* **boolean**: `true` / `false`.
* **number**: finite numbers only by default. `-0` is normalized to `0`. The
  encoder tries Lua's `tostring` representation if it is valid JSON and
  roundtrips through `tonumber`; otherwise it uses `%.17g`, guaranteeing a
  deterministic roundtrip for IEEE-754 doubles. NaN, +Inf, and -Inf use the
  `nonfinite` option. JSON number syntax is always emitted (no hex, no leading
  `+`, no leading zeros).
* **string**: valid UTF-8 only. `"` and `\` are escaped; `\b`, `\f`, `\n`,
  `\r`, `\t` use short escapes; other bytes `< 0x20` use lowercase `\u00xx`.
  Non-ASCII UTF-8 is emitted raw unless `ascii_only=true`. Invalid UTF-8
  (overlong, encoded surrogate, > U+10FFFF, truncated, bad continuation) is
  rejected with a `[utf8]` error. Embedded NUL bytes are supported through
  `\u0000`; arbitrary binary strings are intentionally rejected.
* **table**:
  * In `"auto"` mode a non-empty table is an array iff all its raw keys are
    integers exactly `1..#keys` (dense, no holes, no other keys).
  * Explicit array mode requires positive integer keys. Missing slots in
    `1..max_key` are rejected unless `nil_mode="null"`. The upper array length
    is checked against `max_size` before iterating a huge sparse key.
  * Explicit object mode requires string keys (or finite numeric keys with
    `number_keys="string"`). Keys are sorted bytewise; proper UTF-8 key order
    therefore matches code-point order.
  * Traversal uses `next` and `rawget`; metatables are ignored except for the
    two marker metatables. A table key may not be a table, boolean, function,
    etc.
  * A table is marked active while being encoded. Re-entering an active table
    is a `[cycle]` error. A completed table seen again is a `[shared]` error
    unless `allow_shared=true`.
* **function / thread / userdata / cdata**: rejected as `[unsupported]` by
  default; see `unsupported` and `cdata` options above. With `cdata="number"`,
  an FFI scalar convertible by `tonumber` can be encoded as a JSON number;
  aggregate/incompatible cdata remain rejected. The `"tostring"`/`"string"`
  modes are explicit conversions (for userdata/functions the resulting
  string may contain an address and therefore is not deterministic across
  runs).

## Decode options

| Option | Default | Values / behavior |
|---|---|---|
| `max_depth` | `128` | Integer `1..1000`. Maximum nested array/object depth. |
| `max_size` | `1048576` | Integer `1..2147483647`. Maximum input string length in bytes. |
| `null_mode` | `"sentinel"` | `"sentinel"`: JSON `null` becomes `json.null`. `"nil"`: JSON `null` becomes Lua `nil` (arrays then have holes and object fields with null disappear when assigned). |
| `null_value` | `json.null` | If set to any non-`nil` Lua value, JSON `null` decodes to that value instead. Use `null_mode="nil"` to select Lua `nil`. |
| `duplicate_keys` | `"error"` | `"error"`: duplicate object members are rejected (with the byte position of the duplicate key). `"last"` / `"first"` keep the last or first value. |

Decoding is strict RFC 8259 JSON grammar:

* only space, tab, LF, and CR are whitespace;
* strings must be valid UTF-8, raw bytes `< 0x20` are rejected, only the
  standard escapes are accepted, and `\uXXXX` validates surrogate pairing
  (high `D800..DBFF` must be followed by `\uDC00..DFFF`; unpaired high/low
  surrogates are errors);
* numbers follow the JSON grammar (no `+1`, `.1`, `1.`, leading zeros, hex,
  or `NaN`/`Infinity` literals) and are rejected if they overflow Lua's double
  range;
* literals must be lowercase `true`/`false`/`null` and must be followed by a
  JSON delimiter;
* trailing commas, comments, BOMs, and extra top-level data are rejected;
* decoded arrays and objects are plain Lua tables with 1-based array indices.

## Errors

Errors are Lua strings with stable prefixes, categories, and positioning:

```text
json encode error at $.b [shared]: shared table reference (...)
json encode error at $ [number]: non-finite number (NaN) is not valid JSON
json decode error at byte 10 (line 2, column 8) [syntax]: unexpected byte 0x5d
json decode error at byte 2 (line 1, column 2) [unicode]: unpaired low surrogate \udc00
json encode option error: unknown option 'bogus'
```

Decode positions are 1-based byte offsets plus line (LF-based) and byte
column; EOF errors use the byte immediately after the input. Categories used
by the decoder include `syntax`, `eof`, `array`, `object`, `string`, `escape`,
`unicode`, `utf8`, `number`, `duplicate-key`, `trailing`, `depth`, `size`,
`type`, and option errors. Encoder categories include `unsupported`, `nil`,
`number`, `key`, `array`, `utf8`, `cycle`, `shared`, `depth`, and `size`.

## Security boundary

* `max_size` and `max_depth` bound both encoder output (incrementally) and
  decoder input/nesting; decoder recursion is bounded by `max_depth <= 1000`.
* Decoder object memory scales with input length; every array element and
  object member consumes at least one input byte, and an oversized input is
  rejected before parsing.
* Duplicate JSON keys are rejected by default so downstream consumers cannot
  disagree with the decoder about which member wins.
* Strict UTF-8 and surrogate validation prevents ambiguous Unicode and
  ill-formed text; invalid binary data must be encoded by the caller (for
  example via base64 in the application layer).
* The encoder does not invoke `pairs`, `__index`, `__pairs`, or `__tostring`
  by default. Only explicitly enabled options (`unsupported="tostring"` /
  custom converter) call user code.
* NaN/Infinity are never emitted as bare non-standard JSON tokens. The
  `nonfinite="string"` option produces valid JSON strings, not numbers.
* `decode` never evaluates Lua code; it only constructs strings, numbers,
  booleans, sentinel values, and plain tables. Do not feed unbounded
  untrusted input; raise or lower `max_size`/`max_depth` for your context.
* `null_mode="nil"` intentionally loses the distinction between `null` and an
  absent array slot/object field; prefer the default sentinel or a custom
  `null_value` when round-trip fidelity matters.

## Difference from official `lj_serialize.c` / `string.buffer`

| Aspect | `string.buffer` binary serializer (`src/lj_serialize.c`) | `v3.serializer.json` |
|---|---|---|
| Format | Internal LuaJIT binary tags, not human-readable, intended for LuaJIT-to-LuaJIT storage/transport; stream-concatenable without lengths | Standard JSON text, cross-language, single document per `encode`/`decode` |
| Determinism | Hash table entries encoded in internal node order; shared table references are serialized separately as trees; output is implementation/table-layout dependent | Keys sorted bytewise, canonical number text, stable output for the same logical table |
| Nil / null | Lua `nil` is a first-class tag; no JSON `null` distinction | `json.null` sentinel; bare Lua nil requires `nil_mode`; decoder has `null_mode`/`null_value` |
| Strings | 8-bit-clean arbitrary bytes including NUL | Strict UTF-8 text with full escapes/`\u` surrogate handling; binary strings rejected |
| Numbers | Encodes `nil`, booleans, int32 and IEEE double including NaN/Inf/-0; decoder canonicalizes non-canonical NaN | Finite numbers only by default; deterministic roundtrip formatting; non-finite behavior opt-in |
| Tables | Has array/hash/mixed tags based on internal table parts; ignores metatables unless `metatable` dictionary option; depth limit 100 | Auto dense-array detection or explicit markers/modes; sorted objects; depth and output size limits |
| cdata / FFI | Encodes FFI `int64_t`, `uint64_t`, `complex` (16 bytes); rejects other cdata; lightuserdata supported | Rejects all unsupported types by default; optional `cdata` conversion (`string`/`number`/`null`/callback); no lightuserdata support |
| References | Shared references become distinct copies; cycles fail via depth limit | Explicit `[cycle]` vs `[shared]` errors; `allow_shared=true` allows acyclic copies |
| Errors | Lua errors such as `cannot serialize ...`, `too deep to serialize`, `unexpected end of buffer`, `duplicate table key`; standalone decode also checks `left-over data` | Typed categories, encode path, decode byte/line/column positions |
| Limits | Depth 100; no explicit output/input size option; malformed short data with huge table counts is hardened in this branch before allocation | Configurable `max_depth`/`max_size` for both directions |
| Extras | `dict` string-key dictionary, `metatable` dictionary, buffer methods, streaming | No dictionaries/streaming yet; explicit `array_mt`/`object_mt` markers |

Both modules use pure Lua/C without changing default Lua semantics. JSON is
for interoperability, inspection, and stable deterministic exchange; the
binary encoder remains the high-throughput internal choice.

## Future plan (stable IR / version fields)

The prototype is intentionally small, but the module layout anticipates a
versioned serializer layer:

1. **Stable IR envelope**: define a wrapper such as
   `{ "$format": "luajit-v3-serializer", "$version": 1, "kind": "...",
      "payload": ... }` for AST/SSA/bytecode/compiler metadata, with explicit
   version and capability fields. Decoders should reject unknown major
   versions and ignore/record unknown optional fields.
2. **Shared reference / graph model**: promote the current cycle/shared checks
   into an optional reference table (`$ref`) for preserving DAG identity and
   a versioned schema for tables, cdata, and prototype constants.
3. **Canonical JSON profile**: if strict RFC 8785/JCS compatibility or
   cross-implementation deterministic numbers are needed, add an optional
   canonical mode with a documented number-formatting algorithm and test
   vectors. Keep the current safe default deterministic for Lua values.
4. **Schema and migration**: allow callers to supply encode/decode schemas
   (field validation, closed/open objects, migrations between versions) while
   keeping `encode`/`decode` dependency-free.
5. **Streaming and lower allocation**: incremental/SAX-style decode and a
   piecewise encoder for large datasets, plus limits applied per chunk.
6. **Optional acceleration**: only after the Lua contract and tests are
   stable, consider a C fast path (e.g. JSON string/number scanning) as an
   opt-in module, without altering `lj_serialize.c`'s binary format.
7. **Fuzzing/corpus**: differential roundtrip tests, malformed-input fuzzing,
   and cross-`jit`/`-joff` output equality for all serializer tests.
