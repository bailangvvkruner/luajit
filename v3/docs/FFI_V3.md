# FFI v3: 64-bit bitfields and partial 128-bit integer support

Branch: `v3/ffi` (base commit `b82d612`; integration worktree `/workspace/luajit3/integ`).
Date: 2026-12-26. Target tested: Linux x86-64, little-endian, LuaJIT 2.1 HEAD + v3 syntax backport.

## 1. Scope and research

This work implements the FFI-completion items from the v3.0 wishlist (#1092) that were
requested for this branch:

1. **64-bit bitfields** in C structs/bitfield declarations, matching the GCC/Clang C
   extension layout on the tested x86-64 ABI. Issue #951 ("64bit struct Bit Fields invalid
   value near ':'") is a user report of the previous parser limitation; issue #1461 asks for
   64-bit enums and bitfields to be handled in v3.0. Issue #30 ("FFI: Compile bit field
   access") is the earlier 32-bit-only JIT bitfield implementation. None of these issues were
   implemented for 64-bit fields upstream at the base commit.
2. **A useful, explicitly bounded subset of 128-bit integers**. The base already parsed
   `__int128`, `unsigned __int128`, `int128_t` and `uint128_t` with size/align 16/16, but
   rejected number conversions, had no arithmetic, and silently truncated/misbehaved in
   some paths. This branch adds conversions, decimal representation, comparison,
   add/sub/mul/unary minus, bitwise `&`/`|`/`~`/unary `~`, shifts `<<`/`>>`/`~>>`, and
   integer `/`/`%`/`//`, and rejects the remaining unsupported operations cleanly
   (`^` power, 128-bit C ABI/callbacks and specialized JIT recording).
3. Optional simple fixes from #27/#28/#29/#57 were researched and **not included**:
   - #27: internal preprocessor labels / `#define` integration (large parser feature).
   - #28: correct handling of redeclarations (requires general C parser/type table policy).
   - #29: all constant declarations / constant evaluator beyond ~32-bit limits.
   - #57: compile calls to C functions with aggregates passed/returned by value
     (upstream marks this "difficult" and it is a separate JIT/call ABI project).
   They are independent 3.0 FFI enhancements, not simple fixes; leaving them out keeps
   this branch focused on the two requested type extensions.

## 2. 64-bit bitfields

### Parsing and layout (`src/lj_ctype.h`, `src/lj_cparse.c`)

- `CTBSZ_MAX` raised from 32 to 64; bitfield containers can now be 1, 2, 4 or 8 bytes.
- `cp_struct_layout` uses the existing GCC-compatible bitfield layout algorithm with full
  container sizes up to 8 bytes: normal alignment, container sharing/re-alignment, and
  packed layout. Examples verified against GCC x86-64 C output:
  - `struct { uint64_t a:40; uint32_t b:8; }` -> size 8, align 8;
  - `struct { uint64_t a:40; uint64_t b:25; }` -> size 16, align 8;
  - `struct { uint64_t a:40; uint32_t b:25; }` -> size 16, align 8 (b re-aligned into a new
    8-byte container at offset 8, bit 0);
  - `struct { uint64_t a:40; uint32_t b:24; }` -> size 8, align 8 (b shares the container
    at offset 4, bit 8);
  - `struct __attribute__((packed)) { char x; uint64_t a:40; }` -> size 6, align 1;
  - `struct __attribute__((packed)) { uint64_t a:40; uint32_t b:24; }` -> size 8, align 1.
- A full-width, naturally aligned bitfield is still canonicalized to a regular field by the
  existing parser logic (e.g. `uint64_t a:64` at offset 0). That matches the existing FFI
  behavior for 32-bit fields.
- `CTBF_OVER` (unused info bit `0x80`, outside the 7-bit bit position mask) marks a
  bitfield whose container extends past the struct end. This occurs for packed layouts whose
  final field starts near the end of a storage container. It is set after the final struct
  size is computed.
- `ffi.offsetof` returns `(byte_offset, bit_position, bit_size)` for 64-bit bitfields,
  unchanged from the existing bitfield API.
- `__int128`/`uint128_t` bitfields remain rejected at parse time (`129..128` bit sizes are
  beyond `CTBSZ_MAX=64`).

### Interpreter reads/writes (`src/lj_cconv.c`)

- `lj_cconv_tv_bf` and `lj_cconv_bf_tv` support `csz == 8` containers using `uint64_t`
  values and masks, with 64-bit-aware sign extension (`bsz == 64` avoids undefined shifts).
- Value representation is consistent with the existing 32-bit fields:
  - bit sizes `<= 32` return/accept Lua numbers (and `bool` for `_Bool` bitfields);
  - bit sizes `> 32` return boxed `cdata<int64_t>` / `cdata<uint64_t>` values (requiring a
    GC step on read, as other boxed cdata results do).
- Writes mask and merge the field into the container (read-modify-write), accepting number
  or cdata inputs and wrapping/truncating to the field width.
- `CTBF_OVER` containers use byte-span helpers (`cconv_bf_read`/`cconv_bf_write`) that only
  touch bytes covered by the field inside the struct, supporting both little- and
  big-endian ordering. This prevents packed overhanging fields from clobbering adjacent
  objects/memory.
- Existing limitation preserved: a bitfield whose bit range crosses its own storage
  container (e.g. packed `char a:4; char b:8`) still raises
  `NYI: packed bit fields`. This is explicitly tested.

### JIT recording (`src/lj_crecord.c`)

- `crec_index_bf` handles `csz == 8`:
  - loads use `IR_XLOAD` with `IRT_I64`/`IRT_U64` and shifts/masks with I64/U64 IR ops;
  - signed values are sign-extended via `BSHL`/`BSAR`; unsigned values via `BSHR`/`BAND`;
  - results `<= 32` bits are narrowed/converted to the same number representation as the
    interpreter; results `> 32` bits are boxed with `IR_CNEWI` (`CTID_INT64`/`CTID_UINT64`);
  - stores convert the RHS through `crec_ct_tv`, mask/merge with I64/U64 ops, and emit
    `IR_XSTORE`.
- `CTBF_OVER` bitfields abort trace recording (`LJ_TRERR_BADTYPE`) and fall back to the
  interpreter rather than emitting an unsafe unaligned/overhanging access.
- 32-bit and smaller container paths are intentionally left byte-for-byte equivalent to the
  existing implementation; assertions were relaxed to `<= 64` bit support only.

### Tests

`test/v3/ffi_bitfield64.lua` covers:
- exact issue #951 snippet parsing plus clean union/layout/field insert/extract tests;
- rejection of invalid widths/types (33-bit `int`, 65-bit 64-bit type, zero/named/negative
  widths, float/128-bit bitfields, arrays inside bitfields);
- 20 GCC-verified layout size/align cases and bitfield `offsetof` triplets;
- raw little-endian byte layout checks for 40/33/32/20-bit combinations;
- unsigned and signed 40/33/12-bit reads/writes, boundaries, wraparound, arithmetic,
  boxed cdata types and decimal `tostring`;
- const bitfields, arrays, pointers, named/positional constructors, nested structs, and
  `ffi.copy`/reinterpretation;
- packed overhanging field neighbor isolation and the existing packed-crossing error.

`test/v3/ffi_bitfield64_jit.lua` exercises all widths in loops (scalar struct and
array/pointer paths), signed comparisons in branches, packed overhang fallback, and
constructors in loops. It asserts results against an independent mathematical mirror and
produces identical output with JIT on and `-joff`. With `-jv`, loops exercising 12/20/32/40
bit loads and stores compile into traces (17 traces total in the test; packed/constructor
paths report expected trace aborts and fall back to the interpreter).

## 3. Partial 128-bit integer support

### Type system and conversions (`src/lj_cconv.c`)

The base type system already had `CTID_INT128`/`CTID_UINT128` with size/align 16/16 and
parsing for `__int128`, `unsigned __int128`, `int128_t`, `uint128_t`. This branch adds:

- double <-> 128-bit conversion helpers (`cconv_load_u128`/`cconv_store_u128`,
  `cconv_num_to_u128`/`cconv_u128_to_double`), endian-aware, with truncation toward zero
  and modulo-2^128 wrapping for out-of-range doubles; signed/unsigned handled correctly.
- `lj_cconv_ct_tv` branch for number -> 16-byte integer destination;
- `lj_cconv_ct_ct` branch for 16-byte integer source -> double destination;
- existing generic integer-copy/size-conversion paths then provide:
  - 64/32/8-bit integer and bool -> `int128`/`uint128` (sign/zero extension as appropriate);
  - `int128`/`uint128` -> 64/32-bit integers (low bits truncation, matching C cast);
  - struct/array/table initializers and field assignment using the above conversions.

### Representation (`src/lj_ctype.c`, `src/lj_ctype.h`, `src/lib_ffi.c`)

- Added `lj_ctype_repr_int128`, formatting signed 128-bit values in decimal (with `-` when
  negative) and unsigned values modulo 2^128 in decimal.
- `ffi.__tostring` handles 16-byte integer cdata with this formatter. Output matches the
  existing int64 convention style (e.g. `tostring(ffi.new("__int128", 2^100))` prints
  `1267650600228229401496703205376`; `tostring(ffi.new("uint128_t", -1))` prints
  `340282366920938463463374607431768211455`).

### Arithmetic (`src/lj_carith.c`, `src/lib_ffi.c`, `src/lj_errmsg.h`)

- `carith_int128` is implemented with portable 64-bit half-word helpers (no reliance on
  `__int128`) and supports:
  - equality/ordering (`==`, `~=`, `<`, `<=`, `>`, `>=`) with signed/unsigned dominance
    rules matching C usual arithmetic conversions (unsigned wins when either 128-bit
    operand is unsigned);
  - add/sub/mul modulo 2^128 (schoolbook 4x32-bit multiplication);
  - unary minus modulo 2^128;
  - bitwise `&`, `|`, binary xor `~`, unary `~`; result is `uint128_t` if either 16-byte
    operand is unsigned, otherwise `int128_t`;
  - shifts `<<`, `>>` and `~>>`: counts 0..127 are valid, negative or >=128 counts raise
    `shift count out of range`; `>>` is logical, `~>>` is arithmetic for signed values;
  - integer `/` (truncation toward zero), `%` (remainder sign of dividend) and `//`
    (floor toward -infinity) for signed/unsigned operands including negative signs;
    zero divisor raises `attempt to divide by zero`; signed min / -1 wraps to signed min
    (and `% -1` is zero) matching int64 semantics;
  - mixed 128-bit + number/64-bit cdata operations via conversion to the selected 128-bit
    type.
- The eight v3 FFI metamethods `ffi_meta___idiv`, `___bnot`, `___band`, `___bor`,
  `___bxor`, `___shl`, `___shr`, `___sar` are bound in `lib_ffi.c` with
  `LJLIB_REC(cdata_arith ...)` annotations; `lj_err.c`'s FFI metamethod frame range check
  now extends through `FF_ffi_meta___sar`. Binary xor is written `~` in LuaJIT v3 syntax.
- Unsupported operators still fail explicitly instead of silently truncating:
  - `^` (exponentiation) returns `attempt to perform arithmetic on 'int128_t' and ...`;
  - the `bit.*` library remains 64-bit-only and rejects int128 operands with
    `cannot convert 'int128_t' to '64 bit integer'` (guards in
    `lj_carith_check64`/`lj_carith_checkbit64`).
- Invalid scalar conversions from strings/tables/functions/pointers report the standard
  `cannot convert '...' to 'int128_t'` error.

### JIT behavior

- 128-bit cdata is intentionally interpreter-only:
  - `recff_cdata_arith` aborts trace recording with `LJ_TRERR_NYICONV` when an operated
    operand is a numeric cdata larger than 64 bits (the new `LJLIB_REC(cdata_arith ...)`
    metamethods take the same safe abort path);
  - the >64-bit integer `XLOAD` path in `crec_ct_tv` likewise aborts with
    `LJ_TRERR_NYICONV` rather than miscompiling/truncating.
- `test/v3/ffi_int128.lua` and `test/v3/test_ffi128_ops.lua` warm loops verify default JIT
  and `-joff` produce identical results; `-jv` shows `NYI: unsupported C type conversion`
  (or related) trace aborts followed by interpreter fallback/retry, never wrong results
  or crashes.

### Tests and unsupported areas

`test/v3/ffi_int128.lua` covers:
- parse/type identity/sizes/alignment, pointers, arrays, struct/union/nested layout;
- double/64/32/bool -> 128 conversions, truncation/wrap, 128 -> double/int64/uint64/uint32
  casts, `tonumber`, decimal `tostring`, negative and unsigned max values;
- struct named/positional initializers, field assignment, arrays, pointers, `ffi.copy`,
  raw little-endian bytes, and union reinterpretation;
- equality/ordering including signed/unsigned mixed comparisons, add/sub/mul/unm,
  mixed number/64-bit operands, overflow/wrap corners (signed min/max, unsigned max);
- explicit error tests for pow, `bit.*`, unsupported `__int128` bitfields, and the new
  supported bitwise/shift/div/mod ops;
- JIT fallback consistency loop.

`test/v3/test_ffi128_ops.lua` covers 128-bit boundaries and word layout, bitwise `& | ~`
and unary `~` identities/compounds, shifts 0/1/63/64/127 plus negative/>=128 error counts,
unsigned/signed/`//` sign matrices with negative operands, zero divisors, signed min/-1
wrapping, large divisors with the high bit set, casts, mixed number/int64/128 operands,
string/table rejection, field access, ABI/callback signature rejection, and JIT default
vs `-joff` reference loops.

**Explicitly unsupported (documented, error or fallback rather than fake support):**
- `^` (exponentiation) on 128-bit values; the `bit.*` library remains 64-bit-only and
  rejects 128-bit operands;
- 128-bit bitfields (rejected by parser; `CTBSZ_MAX=64`);
- 128-bit C call ABI: passing/returning `__int128` by value through `ffi.C`/callbacks is
  not implemented; C calls and callbacks reject these signatures explicitly (see the
  `v3/fix-ffi-pattern` follow-up below), while pointers/fields/arrays are supported;
- specialized JIT recording of 128-bit arithmetic/loads (traces abort and use interpreter);
- full C standard conversion rules for every exotic mixed operand combination beyond the
  tested signed/unsigned 128 + integer/double subset.

## 4. Changed source files

| File | Change |
|---|---|
| `src/lj_ctype.h` | `CTBSZ_MAX 64`, `CTBF_OVER`, `lj_ctype_repr_int128` declaration |
| `src/lj_cparse.c` | layout marking of overhanging bitfield containers |
| `src/lj_cconv.c` | 64-bit bitfield read/write, `CTBF_OVER` byte helpers, 128-bit conversion helpers/paths |
| `src/lj_crecord.c` | 64-bit bitfield JIT load/store, trace abort for overhang and >64-bit numeric cdata loads |
| `src/lj_carith.c` | 128-bit comparisons/add/sub/mul/unm/bitwise/shifts/div/mod/idiv using portable 64-bit halves |
| `src/lj_errmsg.h` | `FFI_DIVZERO`, `FFI_BADSHIFT` errors |
| `src/lj_err.c` | extend FFI metamethod frame check through `FF_ffi_meta___sar` |
| `src/lj_ctype.c` | 128-bit decimal repr formatter |
| `src/lib_ffi.c` | `__tostring` branch; v3 `__idiv`/bit/shift metamethod bindings with `LJLIB_REC(cdata_arith ...)` |
| `test/v3/ffi_bitfield64.lua` | new layout/access/interpreter tests |
| `test/v3/ffi_bitfield64_jit.lua` | new JIT vs `-joff` bitfield loop tests |
| `test/v3/ffi_int128.lua` | new 128-bit conversion/arithmetic/error tests |
| `test/v3/test_ffi128_ops.lua` | comprehensive 128-bit bitwise/shift/div/mod semantics tests |

No new syntax, bytecode opcodes, VM dispatch changes, or public API changes were added;
default Lua 5.1/2.1 behavior for existing types is unchanged.

## 5. Verification results

All commands run with `timeout`; benchmarks run strictly serially.

### New tests

| Test | default JIT | `-joff` |
|---|---|---|
| `./src/luajit test/v3/ffi_bitfield64.lua` | rc 0, `ffi_bitfield64: OK` | rc 0, same |
| `./src/luajit test/v3/ffi_bitfield64_jit.lua` | rc 0, output `ffi_bitfield64_jit: OK` | rc 0, output identical |
| `./src/luajit test/v3/ffi_int128.lua` | rc 0, output `ffi_int128: OK` | rc 0, output identical |

### 128-bit ops follow-up (`v3/enhance-ffi128-ops`)

| Test | default JIT | `-joff` |
|---|---|---|
| `test/v3/test_ffi128_ops.lua` | rc 0, `test_ffi128_ops: OK` | rc 0, same |
| `test/v3/ffi_int128.lua` | OK | OK |
| `test/v3/fix_ffi_128.lua` | OK | OK |
| `test/v3/ffi_bitfield64.lua`, `ffi_bitfield64_jit.lua` | OK | OK |
| `test/v3/fix_ffi_bitfield_jit.lua`, `fix_ffi_bitfield_jv.lua` | OK | OK |
| `test/v3/test_idiv_bitmm.lua`, `test_compound3.lua` | OK | OK |

`LUA_PATH="./src/?.lua;;" ./src/luajit -jv test/v3/test_ffi128_ops.lua` exits rc 0 with
`test_ffi128_ops: OK`; trace output shows expected NYI C type conversion aborts and clean
retry/interpreter fallback for 128-bit values.

`LUA_PATH="./src/?.lua;;" ./src/luajit -jv test/v3/ffi_bitfield64_jit.lua` completes rc 0 with
17 traces; bitfield scalar/pointer loop traces compile, overhanging packed and constructor
loops abort to interpreter as designed.

### Existing suites / regressions

- Arena `luajit3_test/test.lua`: our binary **11 passed, 0 failed, 0 skipped**; official
  reference binary same 11/11.
- LuaJIT2 `lib/ffi` files: **27/32 pass** with both our binary and the reference binary;
  the same 5 files (`ffi_call.lua`, `ffi_convert.lua`, `ffi_enum.lua`, `ffi_jit_call.lua`,
  `ffi_jit_conv.lua`) fail in both because the bundle lacks the `../clib/ctest` shared
  library. No FFI regression relative to reference. (The tests use `dofile("../common/...")`
  relative to cwd; they were run from `lib/ffi` with a temporary `lib/common` symlink that
  was removed afterwards.)
- Lua 5.1 `all.lua` under the arena's 1 GiB ulimit: both our binary and the reference binary
  exit rc 1 at the same GC finalizer self-check (`ERROR in finalizer ... gc.lua:267/269`)
  before reaching later sections; this is a pre-existing baseline/environment behavior, not
  an FFI regression.

### 6 standard benchmarks (3 serial rounds, interleaved configs)

Outputs matched exactly across reference, our default JIT, and our `-joff` for all six.
Wall times are noisy on the shared container host; min/median in seconds:

| Benchmark | Output | ref min | ours min | ours/ref min | ours `-joff` min |
|---|---|---:|---:|---:|---:|
| spectral-norm | `0.361967397` | 0.3707 | 0.3850 | 1.039 | 5.4063 |
| n-body | `-0.169075164 -0.169092782` | 0.3155 | 0.2275 | 0.721 | 1.8706 |
| mandelbrot | `571628` | 0.5470 | 0.4957 | 0.906 | 2.8553 |
| fannkuch-redux | `38 73196` | 2.1019 | 2.0080 | 0.955 | 10.5049 |
| binary-trees | `32767 163830` | 1.5717 | 1.2217 | 0.777 | 1.6306 |
| nsieve | `98610` | 0.1760 | 0.1876 | 1.066 | 0.5051 |

The standard benchmarks do not use FFI; large host-load variance produced both apparent
speedups and small slowdowns (e.g. nsieve median ratio 1.187). No consistent performance
regression attributable to the FFI changes was observed. `-joff` is slower than JIT as
expected and produced identical results.

## 6. Follow-ups / integration notes

### `v3/fix-ffi-pattern` follow-up fixes and tests

- **Double -> 128-bit conversion (F-04)**: `cconv_num_to_u128` now decodes IEEE-754
  exponent/significand bits directly and keeps the low 128 bits modulo 2^128 instead
  of comparing against a double `2^128` bound. Values >=2^128 with low payload bits
  (e.g. `2^128 + 2^100`) wrap correctly; NaN/Inf/subnormals map deterministically to
  zero; negative values truncate toward zero then wrap. `test/v3/fix_ffi_128.lua`
  covers all boundaries via `ffi.new`, `ffi.cast`, assignment and fields.
- **16-byte cdata alignment (F-06)**: `lj_cconv_tv_ct` `copyval:` and `ffi_cast` now
  allocate via `lj_cdata_newx` (like `ffi.new`), so 128-bit field/pointer/cast copies
  and arithmetic results are 16-byte aligned. Verified with `string.format("%p")`
  in loops and under GC churn in `fix_ffi_128.lua` (default and `-joff`).
- **128-bit C call/struct ABI (F-05)**: `ccall_set_args` uses a recursive
  `ccall_ct_has_128` check for scalar/array/struct/union/bitfield fields and rejects
  return types, arguments and preallocated aggregate returns with
  `NYI: cannot call this C function (yet)` before any ABI classification or call.
  Callback signatures already accept only <=8-byte scalar/pointer/enum types and reject
  by-value 128-bit/aggregate forms; tests cover NULL function pointers, mixed args,
  struct/union fields and normal <=64-bit calls/callbacks still working.
- **128-bit operators and metamethods (P2-03 / P2-2)**: `lj_carith_canbit64` returns
  false for >8-byte integer cdata so 128-bit operands take the FFI metamethod path
  instead of the direct 64-bit VM fast path; `carith_int128` now implements portable
  128-bit bitwise `&`/`|`/`~`/unary `~`, shifts `<<`/`>>`/`~>>`, and `/`/`%`/`//` (with
  signedness dominance and explicit zero-divisor/shift-range/min-overflow semantics),
  while `^` power still errors. `bit.*` still rejects 128-bit operands with
  `cannot convert '<int128_t>' to '64 bit integer'`. `lj_err_callerv` normalizes
  `L->top` for Lua frames, fixing a stack-corruption/segfault in mixed/upvalue bitop
  error paths. Custom FFI `__idiv`/`__band`/`__bnot` metamethods on aggregates
  containing `__int128` still dispatch correctly. Covered in `fix_ffi_128.lua` and
  `test_ffi128_ops.lua`.
- **Packed bitfield JIT (F-03)**: `crec_index_bf` now rejects (trace aborts with
  `bad argument type`) `CTBF_OVER`, invalid container sizes, `bitpos >= 8*csz`,
  `bsz == 0`, `bsz > 8*csz`, `pos + bsz > 8*csz`, and full 32-bit unsigned bitfields
  before emitting any load/store. `test/v3/fix_ffi_bitfield_jit.lua` covers packed
  overhang, crossing 8/16/32 containers, shared containers, union/nested overhang,
  signed overhang loops and array neighbor isolation; `fix_ffi_bitfield_jv.lua`
  verifies an actual `[TRACE --- ... -- bad argument type]` abort and matching
  interpreter `NYI: packed bit fields` errors under `-jv`/default/`-joff`.

| Follow-up test | default JIT | `-joff` |
|---|---|---|
| `test/v3/fix_ffi_128.lua` | OK | OK |
| `test/v3/fix_ffi_bitfield_jit.lua` | OK | OK |
| `test/v3/fix_ffi_bitfield_jv.lua` | OK (also `-jv` trace abort checked) | OK |


- Packed layouts whose bitfields cross a storage container remain `NYI: packed bit fields`
  (existing limitation exposed by wider packed bitfields); supporting them would require
  reworking bitfield storage representation and JIT lowering.
- Full 128-bit support would still need exponentiation (`^`), 128-bit bitfields
  (container size >64), C call ABI/callback handling for 128-bit values, and specialized
  JIT IR; none of those are claimed here (portable bitwise/shift/div/mod are implemented).
- Potential target differences: layout was validated against GCC/Clang C extension rules on
  x86-64 Linux; MSVC bitfield packing and unusual non-GCC ABIs were not tested.
- `CTBF_OVER` is runtime-only metadata derived during `cp_struct_layout`; no serialization
  format change is required.
