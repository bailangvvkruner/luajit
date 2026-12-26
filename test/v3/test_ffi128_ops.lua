-- FFI 128-bit integer operations: bitwise, shifts, div/mod and JIT fallback.
local ffi = require("ffi")
local bit = require("bit")

local function fail(msg) error(msg, 2) end
local function eq(got, exp, what)
  if got ~= exp then
    fail((what or "value")..": got "..tostring(got)..", expected "..tostring(exp))
  end
end
local function expect_err(pat, fn, what)
  local ok, err = pcall(fn)
  if ok then fail((what or "operation").." unexpectedly succeeded") end
  err = tostring(err)
  if pat and not err:find(pat, 1, true) then
    fail((what or "operation")..": unexpected error: "..err)
  end
  return err
end

ffi.cdef[[
typedef union {
  struct { uint64_t lo, hi; } w;
  uint128_t u;
  int128_t i;
} ffi128_ops_words_t;
typedef struct {
  int128_t s;
  uint128_t u;
} ffi128_ops_box_t;
]]

local i128 = ffi.typeof("int128_t")
local u128 = ffi.typeof("uint128_t")
local u64t = ffi.typeof("uint64_t")
local i64t = ffi.typeof("int64_t")
local U32 = 4294967296
local function I(v) return ffi.new(i128, v) end
local function U(v) return ffi.new(u128, v) end

-- Build arbitrary 64-bit words from two exact 32-bit halves.
local function u64(hi32, lo32)
  return ffi.new(u64t, hi32) * ffi.new(u64t, U32) + ffi.new(u64t, lo32)
end

local function from_words(hi, lo)
  local w = ffi.new("ffi128_ops_words_t")
  w.w.hi = hi
  w.w.lo = lo
  return w.u
end

local function from_words_i(hi, lo)
  local w = ffi.new("ffi128_ops_words_t")
  w.w.hi = hi
  w.w.lo = lo
  return w.i
end

local function words_of(x)
  local w = ffi.new("ffi128_ops_words_t")
  w.u = ffi.cast("uint128_t", x)
  return w.w.hi, w.w.lo
end

local function hex128(x)
  local hi, lo = words_of(x)
  return bit.tohex(hi, 16)..bit.tohex(lo, 16)
end

local function check_words(x, ehi, elo, what)
  local hi, lo = words_of(x)
  if hi ~= ehi or lo ~= elo then
    fail((what or "words")..": got "..hex128(x)..
         ", expected "..bit.tohex(ehi, 16)..bit.tohex(elo, 16))
  end
end

local MAX_U128 = "340282366920938463463374607431768211455"
local MIN_I128 = "-170141183460469231731687303715884105728"
local MAX_I128 = "170141183460469231731687303715884105727"

do -- Boundary values, union field access and decimal/hex representation.
  eq(tostring(I(0)), "0", "signed zero")
  eq(tostring(I(1)), "1", "signed one")
  eq(tostring(I(-1)), "-1", "signed minus one")
  eq(tostring(U(0)), "0", "unsigned zero")
  eq(tostring(U(1)), "1", "unsigned one")
  eq(tostring(U(-1)), MAX_U128, "unsigned max")

  local smin = I(2^126) * 2
  local smax = smin - 1
  local umax = U(-1)
  eq(tostring(smin), MIN_I128, "signed min")
  eq(tostring(smax), MAX_I128, "signed max")
  check_words(smax, u64(0x7fffffff, 0xffffffff), u64(0xffffffff, 0xffffffff),
              "signed max words")
  check_words(smin, u64(0x80000000, 0), u64(0, 0), "signed min words")
  check_words(umax, u64(0xffffffff, 0xffffffff), u64(0xffffffff, 0xffffffff),
              "unsigned max words")

  local v = from_words(u64(0x01234567, 0x89abcdef),
                       u64(0xfedcba98, 0x76543210))
  eq(hex128(v), "0123456789abcdeffedcba9876543210", "constructed words hex")
  local vi = from_words_i(u64(0x01234567, 0x89abcdef),
                          u64(0xfedcba98, 0x76543210))
  eq(hex128(vi), "0123456789abcdeffedcba9876543210", "signed words hex")

  local p100 = U(1) << 100
  eq(tostring(p100), "1267650600228229401496703205376", "2^100")
  check_words(p100, u64(0x10, 0), u64(0, 0), "2^100 words")

  -- Signed/unsigned bit casts preserve the 128-bit pattern.
  eq(tostring(ffi.cast("int128_t", umax)), "-1", "u128 max to signed")
  eq(tostring(ffi.cast("uint128_t", I(-1))), MAX_U128,
     "signed -1 to uint128")
  eq(hex128(ffi.cast("int128_t", umax)), hex128(umax), "cast preserves bits")
end

do -- Bitwise & | ~ (xor), unary ~, identities, result types and compounds.
  local a = from_words(u64(0, 1), u64(0, 0xf))
  local b = from_words(u64(0, 3), u64(0, 0xc))

  eq(tostring(a & b), "18446744073709551628", "band decimal")
  eq(hex128(a & b), "0000000000000001000000000000000c", "band hex")
  eq(tostring(a | b), "55340232221128654863", "bor decimal")
  eq(hex128(a | b), "0000000000000003000000000000000f", "bor hex")
  eq(tostring(a ~ b), "36893488147419103235", "bxor decimal")
  eq(hex128(a ~ b), "00000000000000020000000000000003", "bxor hex")

  check_words(a & b, u64(0, 1), u64(0, 0xc), "band words")
  check_words(a | b, u64(0, 3), u64(0, 0xf), "bor words")
  check_words(a ~ b, u64(0, 2), u64(0, 3), "bxor words")

  -- Identities across the 64-bit boundary.
  eq((a & U(-1)) == a, true, "band all ones identity")
  eq((a | U(0)) == a, true, "bor zero identity")
  eq((a ~ a) == U(0), true, "bxor self zero")
  eq((a ~ U(0)) == a, true, "bxor zero identity")
  eq(((a | b) & ~(a & b)) == (a ~ b), true, "xor from and/or/not identity")
  eq((~(a & b)) == ((~a) | (~b)), true, "demorgan band")
  eq((~(a | b)) == ((~a) & (~b)), true, "demorgan bor")

  -- Unary bitwise not on signed and unsigned values.
  eq(hex128(~a), "fffffffffffffffefffffffffffffff0", "not constructed")
  check_words(~a, u64(0xffffffff, 0xfffffffe),
              u64(0xffffffff, 0xfffffff0), "not words")
  eq(~a == U(-1) - a, true, "unsigned not equals max minus a")
  eq(tostring(~I(a)), "-18446744073709551632", "signed not decimal")
  eq(~I(a) == -I(a) - I(1), true, "signed not equals -a-1")
  eq(tostring(~I(0)), "-1", "signed not zero")
  eq(tostring(~I(-1)), "0", "signed not -1")
  eq(tostring(~U(0)), MAX_U128, "unsigned not zero")

  -- Result signedness follows the FFI 128-bit conversion convention.
  eq(ffi.istype("int128_t", I(1) & I(3)), true, "signed band type")
  eq(ffi.istype("uint128_t", U(1) & U(3)), true, "unsigned band type")
  eq(ffi.istype("uint128_t", I(1) & U(3)), true, "mixed band unsigned")
  eq(ffi.istype("int128_t", I(1) & 3), true, "signed band number type")
  eq(ffi.istype("uint128_t", U(1) & 3), true, "unsigned band number type")

  -- Number and 64-bit cdata operands convert according to the same rules.
  eq(tostring(b & 0xf), "12", "band with number")
  eq(tostring(I(-1) & 0xff), "255", "signed band with number")
  eq(tostring(I(-1) | 0x100), "-1", "signed bor with number")
  eq(tostring((I(1) & ffi.new("int64_t", 3))), "1", "signed band int64")
  eq(tostring(U(0xf0) & ffi.new("int64_t", 0x3c)), "48",
     "unsigned band int64")
  eq(tostring(1 & U(3)), "1", "number band u128")
  eq(tostring(1 | U(2)), "3", "number bor u128")
  eq(tostring(ffi.new("int64_t", 3) | U(4)), "7",
     "mixed int64/u128 bor")

  -- Compound bit assignments.
  local x = a
  x &= b; eq(tostring(x), "18446744073709551628", "compound and")
  x = a
  x |= b; eq(tostring(x), "55340232221128654863", "compound or")
  x = a
  x ~= b; eq(tostring(x), "36893488147419103235", "compound xor")
end

do -- Shifts: 0, 1, 63, 64 and 127 are valid; negative/>=128 error.
  for _, t in ipairs({
    { 0, "1" },
    { 1, "2" },
    { 63, "9223372036854775808" },
    { 64, "18446744073709551616" },
    { 127, "170141183460469231731687303715884105728" },
  }) do
    eq(tostring(U(1) << t[1]), t[2], "u128 << "..t[1])
  end
  eq(hex128(U(1) << 127), "80000000000000000000000000000000",
     "u128 << 127 hex")
  eq(tostring(I(1) << 127), MIN_I128, "signed 1 << 127")
  eq(tostring(U(3) << 64), "55340232221128654848", "3 << 64")
  check_words(U(1) << 64, u64(0, 1), u64(0, 0), "1 << 64 words")

  eq(tostring(I(-1) << 64), "-18446744073709551616",
     "signed -1 << 64")
  check_words(I(-1) << 64, u64(0xffffffff, 0xffffffff), u64(0, 0),
              "signed -1 << 64 words")

  -- >> is logical, ~>> is arithmetic for signed int128.
  eq(tostring((U(1) << 127) >> 127), "1", "logical shift back 127")
  eq(tostring((U(1) << 64) >> 64), "1", "logical shift back 64")
  eq(tostring(I(-1) >> 1), MAX_I128, "signed logical >> 1")
  eq(ffi.istype("int128_t", I(-1) >> 1), true, "signed >> result type")
  eq(ffi.istype("uint128_t", U(-1) >> 1), true, "unsigned >> result type")
  eq(tostring(I(-1) >> 64), "18446744073709551615", "signed >> 64")
  eq(tostring(I(-1) >> 127), "1", "signed >> 127")
  eq(tostring(I(2^126) * 2 >> 127), "1", "min >> 127")

  eq(tostring(I(-8) ~>> 1), "-4", "signed ~>> 1")
  eq(tostring(I(-1) ~>> 1), "-1", "signed -1 ~>> 1")
  eq(tostring(I(-1) ~>> 64), "-1", "signed -1 ~>> 64")
  eq(tostring(I(-1) ~>> 127), "-1", "signed -1 ~>> 127")
  eq(tostring(I(-(2^100)) ~>> 63), "-137438953472", "signed ~>> large")
  eq(tostring(I(2^126) * 2 ~>> 127), "-1", "min ~>> 127")
  eq(tostring(I(2^126) * 2 ~>> 64), "-9223372036854775808",
     "min ~>> 64")
  eq(tostring(U(-1) ~>> 1), "170141183460469231731687303715884105727",
     "unsigned ~>> is logical")
  check_words(U(1) << 1, u64(0, 0), u64(0, 2), "nested shift result")

  -- Shift counts may be numbers, 64-bit cdata or 128-bit cdata.
  eq(tostring(U(1) << ffi.new("int64_t", 64)),
     "18446744073709551616", "shift int64 count")
  eq(tostring(I(1) << ffi.new("int64_t", 64)),
     "18446744073709551616", "signed shift int64 count")
  eq(tostring(U(1) << U(64)), "18446744073709551616",
     "shift u128 count")
  eq(tostring(I(1) << I(64)), "18446744073709551616",
     "signed shift i128 count")
  eq(tostring(I(1) << U(127)), "170141183460469231731687303715884105728",
     "mixed shift u128 count")
  eq(tostring(1 << U(64)), "18446744073709551616",
     "number shifted by u128 count")
  eq(ffi.istype("uint128_t", I(1) << U(1)), true,
     "mixed shift unsigned result type")

  -- Compound shifts.
  local x = U(1)
  x <<= 64; eq(tostring(x), "18446744073709551616", "compound shl")
  x >>= 63; eq(tostring(x), "2", "compound shr")
  x = I(-8)
  x ~>>= 1; eq(tostring(x), "-4", "compound sar")

  local bad_counts = {
    -1, -128, 128, 129, 1024, 2^32,
    U(128), U(-1), I(-1), I(128),
    ffi.new("int64_t", 128), ffi.new("int64_t", -1),
    ffi.new("uint64_t", 128),
  }
  for _, c in ipairs(bad_counts) do
    local label = tostring(c)
    expect_err("shift count out of range",
      function() return U(1) << c end, "invalid shl "..label)
    expect_err("shift count out of range",
      function() return U(1) >> c end, "invalid shr "..label)
    expect_err("shift count out of range",
      function() return I(-1) ~>> c end, "invalid sar "..label)
  end
  expect_err("shift count out of range",
    function() return U(1) << -1 end, "negative shl count")
  expect_err("shift count out of range",
    function() return I(1) << 128 end, "out of range signed shl")
end

do -- Division and modulo: unsigned, signed trunc/floor, sign matrix, errors.
  local p50 = U(1) << 50
  local p64 = U(1) << 64
  local p100 = U(1) << 100
  eq(tostring(U(100) / U(7)), "14", "unsigned div")
  eq(tostring(U(100) % U(7)), "2", "unsigned mod")
  eq(tostring(U(100) // U(7)), "14", "unsigned idiv")
  eq(tostring(U(1) / U(2)), "0", "unsigned div small")
  eq(tostring(U(1) % U(2)), "1", "unsigned mod small")

  eq(tostring((p100 + U(12345)) / p50), "1125899906842624",
     "large dividend / low divisor")
  eq(tostring((p100 + U(12345)) % p50), "12345",
     "large dividend % low divisor")
  eq(tostring((p100 + U(12345)) / (U(1) << 90)), "1024",
     "large dividend / high divisor")
  eq(tostring((p100 + U(12345)) % (U(1) << 90)), "12345",
     "large dividend % high divisor")
  eq(tostring((U(1) << 127) / p64), "9223372036854775808",
     "2^127 / 2^64")
  eq(tostring((U(1) << 127) % p64), "0", "2^127 % 2^64")
  eq(tostring(U(-1) / p64), "18446744073709551615",
     "max / 2^64")
  eq(tostring(U(-1) % p64), "18446744073709551615",
     "max % 2^64")
  eq(tostring(U(-1) % U(3)), "0", "max mod 3")
  local uq = U(-1) / U(3)
  eq(uq * U(3) == U(-1), true, "unsigned div identity")
  eq(tostring(U(-1) / U(2)), "170141183460469231731687303715884105727",
     "max / 2")
  local p127 = U(1) << 127
  eq(tostring(U(-1) / p127), "1", "max / 2^127 divisor high bit")
  eq(tostring(U(-1) % p127), "170141183460469231731687303715884105727",
     "max % 2^127 divisor high bit")
  eq(tostring(p127 / U(-1)), "0", "2^127 / max")
  eq(tostring(p127 % U(-1)), "170141183460469231731687303715884105728",
     "2^127 % max")
  eq(tostring(U(-1) / U(-1)), "1", "max / max")
  eq(tostring(U(-1) % U(-1)), "0", "max % max")

  -- Arbitrary 128-bit operands, including a divisor with the high bit set.
  for _, p in ipairs({
    { from_words(u64(0x01234567, 0x89abcdef),
                 u64(0xfedcba98, 0x76543210)),
      from_words(u64(0, 0), u64(0x9e3779b9, 0x7f4a7c15)) },
    { from_words(u64(0xfedcba98, 0x76543210),
                 u64(0x01234567, 0x89abcdef)),
      from_words(u64(0x81234567, 0x89abcdef),
                 u64(0x0f0f0f0f, 0x0f0f0f0f)) },
  }) do
    local qq, rr = p[1] / p[2], p[1] % p[2]
    eq(qq * p[2] + rr == p[1], true, "unsigned div identity big")
    eq(qq == p[1] // p[2], true, "unsigned floor equals div")
    eq(rr < p[2], true, "unsigned remainder < divisor")
  end

  -- Signed truncation toward zero for /, remainder sign of dividend for %,
  -- and floor semantics for //.
  local cases = {
    { 7, 2, 3, 1, 3 },
    { -7, 2, -3, -1, -4 },
    { 7, -2, -3, 1, -4 },
    { -7, -2, 3, -1, 3 },
    { -7, 3, -2, -1, -3 },
    { 7, -3, -2, 1, -3 },
  }
  for _, c in ipairs(cases) do
    local a, b = I(c[1]), I(c[2])
    local label = c[1].."/"..c[2]
    eq(tostring(a / b), tostring(c[3]), "signed div "..label)
    eq(tostring(a % b), tostring(c[4]), "signed mod "..label)
    eq(tostring(a // b), tostring(c[5]), "signed idiv "..label)
    eq(tostring(a / c[2]), tostring(c[3]), "signed div number "..label)
    eq(tostring(a % c[2]), tostring(c[4]), "signed mod number "..label)
    eq(tostring(a // c[2]), tostring(c[5]), "signed idiv number "..label)
  end
  for i = -12, 12 do
    for j = -5, 5 do
      if j ~= 0 then
        local a, b = I(i), I(j)
        local q, r = a / b, a % b
        local qf = a // b
        local label = "property "..i.."/"..j
        eq(q * b + r == a, true, label.." identity")
        eq(r == I(0) or ((i < 0) == (r < I(0))), true,
           label.." remainder sign")
        if r ~= I(0) and ((i < 0) ~= (j < 0)) then
          q = q - I(1)
        end
        eq(qf == q, true, label.." floor")
      end
    end
  end

  local p100i = I(1) << 100
  local posbig = p100i + I(1)
  local negbig = -p100i - I(1)
  eq(tostring(posbig / I(-(2^50))), "-1125899906842624",
     "large signed div negative")
  eq(tostring(posbig % I(-(2^50))), "1", "large signed mod negative")
  eq(tostring(posbig // I(-(2^50))), "-1125899906842625",
     "large signed floor div positive/negative")
  eq(tostring(posbig / I(2^50)), "1125899906842624",
     "large signed div positive")
  eq(tostring(posbig % I(2^50)), "1", "large signed mod positive")
  eq(tostring(negbig / I(2^50)), "-1125899906842624",
     "negative large signed div")
  eq(tostring(negbig % I(2^50)), "-1", "negative large signed mod")
  eq(tostring(negbig // I(2^50)), "-1125899906842625",
     "negative large signed floor div")

  local smin = I(2^126) * 2
  local smax = smin - 1
  eq(tostring(smin), MIN_I128, "division min value")
  eq(tostring(smax), MAX_I128, "division max value")
  eq(tostring(smin / I(-1)), MIN_I128, "min / -1 wraps")
  eq(tostring(smin // I(-1)), MIN_I128, "min // -1 wraps")
  eq(tostring(smin % I(-1)), "0", "min % -1 is zero")
  eq(tostring(smax / I(-1)), "-170141183460469231731687303715884105727",
     "max / -1")
  eq(tostring(smax % I(-1)), "0", "max % -1")
  eq(tostring(smin / I(2)), "-85070591730234615865843651857942052864",
     "min / 2")
  eq(tostring(smin % I(2)), "0", "min % 2")
  eq(tostring(smin % I(3)), "-2", "min % 3 remainder sign")
  local q3, r3 = smin / I(3), smin % I(3)
  eq(q3 * I(3) + r3 == smin, true, "signed div identity")
  eq(r3 == I(-2), true, "signed remainder instance")
  eq(tostring(smin / smax), "-1", "min / max high divisor")
  eq(tostring(smin % smax), "-1", "min % max high divisor")
  eq(tostring(smin // smax), "-2", "min // max high divisor")
  eq(tostring(smax / smin), "0", "max / min high divisor")
  eq(tostring(smax % smin), MAX_I128, "max % min high divisor")
  eq(tostring(smax // smin), "-1", "max // min high divisor")

  -- Signed/unsigned mixing uses the FFI unsigned-dominance convention.
  eq(tostring(I(-7) / U(2)), "170141183460469231731687303715884105724",
     "signed -7 / u128 2")
  eq(tostring(I(-7) % U(2)), "1", "signed -7 % u128 2")
  eq(tostring(U(7) / I(2)), "3", "u128 7 / signed 2")
  eq(tostring(U(-1) / I(2)), "170141183460469231731687303715884105727",
     "u128 max / signed 2")

  -- Mixed 64-bit cdata and double operands convert before division.
  local i64_2 = ffi.new("int64_t", 2)
  eq(tostring(I(-7) / i64_2), "-3", "signed div int64")
  eq(tostring(I(-7) % i64_2), "-1", "signed mod int64")
  eq(tostring(I(-7) // i64_2), "-4", "signed idiv int64")
  eq(tostring(U(7) / ffi.new("uint64_t", 2)), "3", "unsigned div uint64")
  eq(tostring(U(7) % ffi.new("uint64_t", 2)), "1",
     "unsigned mod uint64")
  eq(tostring(I(10) / 2.9), "5", "div double truncates rhs")
  eq(tostring(I(-10) / 2.5), "-5", "div negative double rhs")
  eq(tostring(I(-10) % 2.5), "0", "mod double rhs")

  -- No truncation across the 64-bit boundary.
  local bigq = (p100 + U(12345)) / p50
  eq(ffi.istype("uint128_t", bigq), true, "div result unsigned type")
  eq(ffi.istype("int128_t", I(10) / I(2)), true, "div result signed type")

  -- Divide-by-zero errors for all integer division forms.
  local zero_cases = {
    { "u128 div zero", function() return U(1) / U(0) end },
    { "u128 mod zero", function() return U(1) % U(0) end },
    { "u128 idiv zero", function() return U(1) // U(0) end },
    { "i128 div zero", function() return I(1) / I(0) end },
    { "i128 mod zero", function() return I(1) % I(0) end },
    { "i128 idiv zero", function() return I(1) // I(0) end },
    { "i128 div zero rhs", function() return I(-1) / 0 end },
    { "i128 mod zero rhs", function() return I(-1) % 0.0 end },
    { "u128 div double zero", function() return U(1) / 0.5 end },
    { "mixed div zero", function() return I(1) / ffi.new("int64_t", 0) end },
  }
  for _, t in ipairs(zero_cases) do
    expect_err("attempt to divide by zero", t[2], t[1])
  end

  -- Unsupported pow and bit.* library operations still reject 128-bit values.
  expect_err("attempt to perform arithmetic",
    function() return U(2) ^ U(3) end, "128 pow")
  for _, t in ipairs({
    { "bit.band", function() return bit.band(U(1), 1) end },
    { "bit.bor", function() return bit.bor(U(1), 1) end },
    { "bit.bxor", function() return bit.bxor(U(1), 1) end },
    { "bit.bnot", function() return bit.bnot(U(1)) end },
    { "bit.lshift", function() return bit.lshift(U(1), 1) end },
    { "bit.rshift", function() return bit.rshift(U(1), 1) end },
    { "bit.arshift", function() return bit.arshift(U(1), 1) end },
  }) do
    expect_err("64 bit integer", t[2], "128 "..t[1])
  end

  -- String/table operands are not coerced for cdata arithmetic.
  expect_err("attempt to perform arithmetic",
    function() return U(1) & "1" end, "string bit operand")
  expect_err("attempt to perform arithmetic",
    function() return U(1) + {} end, "table arithmetic operand")
end

do -- Field access, conversions and explicit ABI/callback rejection.
  local box = ffi.new("ffi128_ops_box_t")
  box.u = (U(1) << 100) | U(0x1234)
  eq(tostring(box.u), "1267650600228229401496703210036", "box u")
  check_words(box.u, u64(0x10, 0), u64(0, 0x1234), "box u words")
  box.s = I(-7) // I(2)
  eq(tostring(box.s), "-4", "box s")
  box.s = box.s & I(-1)
  eq(tostring(box.s), "-4", "box s bitwise")

  eq(tostring(ffi.cast("int128_t", U(-1))), "-1", "cast u128 max signed")
  eq(tostring(ffi.cast("uint128_t", I(-1))), MAX_U128,
     "cast signed -1 unsigned")

  local fn = ffi.cast("int128_t (*)(void)", 0)
  expect_err("cannot call this C function",
    function() return fn() end, "128-bit ABI return rejected")
  expect_err("cannot convert",
    function() return ffi.cast("void (*)(uint128_t)", function() end) end,
    "128-bit callback rejected")
end

-- Independent reference loops (all intermediates fit in 32 bits for the
-- unsigned loop and 53-bit exact Lua numbers for the signed loop).
local function u32(x)
  return x % U32
end

local function ref_uloop(n)
  local a, acc = 0x12345678, 0
  for i = 1, n do
    local x = u32(bit.bxor(a, u32(i * 2654435761)))
    local y = u32(bit.lshift(x, 3))
    local z = u32(bit.bor(bit.rshift(x, 5), bit.bxor(y, 0xffffffff)))
    local q = math.floor(z / 3)
    local r = z % 7
    acc = u32(acc + q + bit.band(r, 1) + u32(bit.bxor(z, z)))
    a = u32(u32(bit.bxor(bit.lshift(a, 1), bit.rshift(a, 2))) + i)
  end
  return acc
end

local function uloop(n)
  local M = U(0xffffffff)
  local a, acc = U(0x12345678), U(0)
  for i = 1, n do
    local x = (a ~ U(u32(i * 2654435761))) & M
    local y = (x << 3) & M
    local z = ((x >> 5) | (y ~ M)) & M
    local q = z / U(3)
    local r = z % U(7)
    acc = (acc + q + (r & U(1)) + (z ~ z)) & M
    a = (((a << 1) ~ (a >> 2)) + U(i)) & M
  end
  return acc
end

local function ref_idiv(a, b)
  local q = a / b
  if q >= 0 then
    q = math.floor(q)
  else
    q = math.ceil(q)
  end
  return q
end

local function ref_sloop(n)
  local a, acc = -12345, 0
  for i = 1, n do
    local d = 17 + (i % 7)
    local q = ref_idiv(a, d)
    local r = a - q * d
    local fq = math.floor(a / d)
    local ar = math.floor(a / 4)
    acc = acc + q + r + fq + ar
    a = a + i * 3
    if a > 100000 then a = a - 200000 end
    if a < -100000 then a = a + 200000 end
  end
  return acc
end

local function sloop(n)
  local a, acc = I(-12345), I(0)
  for i = 1, n do
    local d = I(17 + (i % 7))
    local q = a / d
    local r = a % d
    local fq = a // d
    local ar = a ~>> 2
    acc = acc + q + r + fq + ar
    a = a + I(i * 3)
    if a > I(100000) then a = a - I(200000) end
    if a < I(-100000) then a = a + I(200000) end
  end
  return acc
end

do -- JIT default/-joff consistency and trace-abort/retry safety.
  for _ = 1, 12 do
    eq(tostring(uloop(80)), tostring(ref_uloop(80)), "unsigned loop")
    eq(tostring(sloop(80)), tostring(ref_sloop(80)), "signed loop")
  end
end

print("test_ffi128_ops: OK")
