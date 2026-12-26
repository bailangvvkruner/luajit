-- FFI 128 bit integer subset: parsing/layout, conversions, repr, comparison,
-- add/sub/mul/unary minus, and explicitly unsupported operations.
local ffi = require("ffi")

local function fail(msg) error(msg, 2) end
local function eq(got, exp, what)
  if got ~= exp then
    fail((what or "value")..": got "..tostring(got)..", expected "..tostring(exp))
  end
end
local function okstr(x, exp, what)
  eq(tostring(x), exp, what)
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

local i128 = ffi.typeof("__int128")
local u128 = ffi.typeof("uint128_t")
local function I(v) return ffi.new(i128, v) end
local function U(v) return ffi.new(u128, v) end

do -- Parsing, type identity, sizes and alignment.
  local types = {
    { "__int128", "int128_t" },
    { "signed __int128", "int128_t" },
    { "int128_t", "int128_t" },
    { "unsigned __int128", "uint128_t" },
    { "uint128_t", "uint128_t" },
    { "const __int128", "int128_t" },
  }
  for _, t in ipairs(types) do
    local ct = ffi.typeof(t[1])
    eq(ffi.sizeof(ct), 16, "sizeof "..t[1])
    eq(ffi.alignof(ct), 16, "alignof "..t[1])
    if not tostring(ct):find(t[2], 1, true) then
      fail("type string for "..t[1]..": "..tostring(ct))
    end
  end
  eq(ffi.typeof("__int128"), ffi.typeof("int128_t"), "int128 alias")
  eq(ffi.typeof("unsigned __int128"), ffi.typeof("uint128_t"), "uint128 alias")
  eq(ffi.sizeof(ffi.typeof("__int128*")), 8, "pointer size")
  eq(ffi.alignof(ffi.typeof("__int128*")), 8, "pointer align")
  eq(ffi.sizeof(ffi.typeof("__int128[4]")), 64, "array size")
  eq(ffi.alignof(ffi.typeof("__int128[4]")), 16, "array align")
  eq(ffi.sizeof(ffi.typeof("uint128_t[3]")), 48, "uint128 array size")
  eq(ffi.sizeof(ffi.typeof("__int128 (*)(__int128, unsigned __int128)")), 8, "fn ptr size")

  ffi.cdef[[
    typedef struct {
      __int128 a;
      unsigned __int128 b;
      char c;
    } i128_struct_t;

    typedef union {
      __int128 a;
      uint128_t b;
      unsigned char raw[16];
    } i128_union_t;

    typedef struct {
      char x;
      __int128 y;
    } i128_nest_t;
  ]]
  local sct = ffi.typeof("i128_struct_t")
  eq(ffi.sizeof(sct), 48, "struct size")
  eq(ffi.alignof(sct), 16, "struct align")
  eq(ffi.offsetof(sct, "a"), 0, "struct a offset")
  eq(ffi.offsetof(sct, "b"), 16, "struct b offset")
  eq(ffi.offsetof(sct, "c"), 32, "struct c offset")
  local uct = ffi.typeof("i128_union_t")
  eq(ffi.sizeof(uct), 16, "union size")
  eq(ffi.alignof(uct), 16, "union align")
  eq(ffi.offsetof(uct, "a"), 0, "union a offset")
  eq(ffi.offsetof(uct, "b"), 0, "union b offset")
  eq(ffi.offsetof(uct, "raw"), 0, "union raw offset")
  local nct = ffi.typeof("i128_nest_t")
  eq(ffi.sizeof(nct), 32, "nest size")
  eq(ffi.alignof(nct), 16, "nest align")
  eq(ffi.offsetof(nct, "x"), 0, "nest x offset")
  eq(ffi.offsetof(nct, "y"), 16, "nest y offset")
end

do -- Conversion from numbers, 64 bit values, booleans and repr.
  eq(type(I(1)), "cdata", "cdata type")
  eq(ffi.istype("int128_t", I(1)), true, "istype signed")
  eq(ffi.istype("uint128_t", I(1)), false, "istype signed as unsigned")
  eq(ffi.istype("__int128", I(1)), true, "istype __int128")
  eq(ffi.istype("int128_t", U(1)), false, "istype unsigned as signed")
  eq(ffi.istype("uint128_t", U(1)), true, "istype unsigned")

  okstr(I(0), "0", "zero")
  okstr(I(1), "1", "one")
  okstr(I(-1), "-1", "minus one")
  okstr(U(-1), "340282366920938463463374607431768211455", "unsigned max")
  okstr(I(12345), "12345", "small positive")
  okstr(I(-12345), "-12345", "small negative")
  okstr(I(2^53), "9007199254740992", "2^53")
  okstr(I(2^63), "9223372036854775808", "2^63")
  okstr(I(2^64), "18446744073709551616", "2^64")
  okstr(I(2^100), "1267650600228229401496703205376", "2^100")
  okstr(I(-2^100), "-1267650600228229401496703205376", "-2^100")
  okstr(U(2^126), "85070591730234615865843651857942052864", "2^126")
  okstr(U(2^127), "170141183460469231731687303715884105728", "2^127")

  -- Truncating double conversions and modulo-2^128 wrap for out-of-range doubles.
  okstr(I(2.7), "2", "trunc +2.7")
  okstr(I(-2.7), "-2", "trunc -2.7")
  okstr(I(0.99), "0", "trunc 0.99")
  okstr(I(-0.99), "0", "trunc -0.99")
  okstr(U(2.7), "2", "unsigned trunc")
  okstr(U(2^128), "0", "unsigned 2^128 wraps")
  okstr(I(2^127), "-170141183460469231731687303715884105728", "signed 2^127 wraps min")
  okstr(I(-2^127), "-170141183460469231731687303715884105728", "signed -2^127 is min")
  okstr(I(2^128), "0", "signed 2^128 wraps 0")

  -- Integral conversion from 64/32 bit cdata and booleans.
  okstr(I(ffi.new("int64_t", -5)), "-5", "from int64 -5")
  okstr(I(ffi.new("int64_t", -2^63)), "-9223372036854775808", "from int64 min")
  okstr(I(ffi.new("uint64_t", -1)), "18446744073709551615", "from uint64 max")
  okstr(U(ffi.new("uint64_t", -1)), "18446744073709551615", "from uint64 max unsigned")
  okstr(I(ffi.new("uint32_t", 0xffffffff)), "4294967295", "from uint32 max")
  okstr(I(true), "1", "from true")
  okstr(I(false), "0", "from false")
  okstr(ffi.cast("__int128", 123), "123", "cast number to int128")
  okstr(ffi.cast("uint128_t", ffi.new("uint64_t", -1)), "18446744073709551615", "cast 64 to uint128")

  -- Casts back to double and to 64/32 bit integers.
  eq(tonumber(ffi.cast("double", I(12345))), 12345, "double cast")
  eq(tonumber(ffi.cast("double", I(-12345))), -12345, "double cast negative")
  eq(tonumber(ffi.cast("double", I(2^100))), 2^100, "double cast 2^100")
  eq(tonumber(ffi.cast("double", -I(2^100))), -2^100, "double cast -2^100")
  eq(tonumber(I(42)), 42, "tonumber")
  eq(tonumber(I(-5)), -5, "tonumber negative")
  eq(tonumber(I(2^100)), 2^100, "tonumber 2^100")
  eq(tonumber(U(-1)), 2^128, "tonumber unsigned max rounds")

  okstr(ffi.cast("int64_t", I(-5)), "-5LL", "cast int64 -5")
  okstr(ffi.cast("uint64_t", I(-5)), "18446744073709551611ULL", "cast uint64 -5")
  okstr(ffi.cast("int64_t", I(2^64) + 1), "1LL", "cast int64 low bits")
  okstr(ffi.cast("uint64_t", I(2^64) + 5), "5ULL", "cast uint64 low bits")
  okstr(ffi.cast("int64_t", U(-1)), "-1LL", "cast int64 all ones")
  eq(ffi.cast("uint32_t", I(0x123456789)) == 0x23456789, true, "cast uint32 low bits")
  eq(ffi.cast("int32_t", I(-5)) == -5, true, "cast int32 negative")

  -- Invalid scalar conversions.
  expect_err("cannot convert 'string' to 'int128_t'", function() return ffi.new(i128, "123") end, "string to int128")
  expect_err("cannot convert 'table' to 'int128_t'", function() return ffi.new(i128, {1}) end, "table to int128")
  expect_err("cannot convert 'function' to 'int128_t'", function() return ffi.new(i128, function() end) end, "function to int128")
  expect_err("cannot convert 'void *' to 'int128_t'", function() return ffi.new(i128, ffi.new("void*")) end, "pointer to int128")
end

do -- Struct/union fields, array constructors, pointers, copy and byte layout.
  local sct = ffi.typeof("i128_struct_t")
  local s = ffi.new(sct, { a = -5, b = U(-1), c = 7 })
  okstr(s.a, "-5", "struct named a")
  okstr(s.b, "340282366920938463463374607431768211455", "struct named b")
  eq(s.c, 7, "struct named c")

  local s2 = ffi.new(sct, -123456789, U(123456789), 9)
  okstr(s2.a, "-123456789", "struct pos a")
  okstr(s2.b, "123456789", "struct pos b")
  eq(s2.c, 9, "struct pos c")
  s2.a = I(2^100) + 1
  s2.b = s2.b * 2
  okstr(s2.a, "1267650600228229401496703205377", "struct assign a")
  okstr(s2.b, "246913578", "struct assign b")

  local u = ffi.new("i128_union_t")
  u.a = -1
  okstr(u.b, "340282366920938463463374607431768211455", "union reinterpret")
  if ffi.abi("le") then
    local raw = ffi.string(u.raw, 16)
    eq(raw, string.rep("\255", 16), "union raw all ones")
    local var = ffi.new("i128_union_t")
    var.b = 1
    local raw1 = ffi.string(var.raw, 16)
    eq(raw1, "\1"..string.rep("\0", 15), "union raw little endian one")
  end

  local arr = ffi.new("__int128[3]", { 1, -2, I(2^64) + 1 })
  okstr(arr[0], "1", "array 0")
  okstr(arr[1], "-2", "array 1")
  okstr(arr[2], "18446744073709551617", "array 2")
  local p = ffi.cast("__int128*", arr)
  p[1] = I(2^100)
  okstr(arr[1], "1267650600228229401496703205376", "ptr write")
  p[2] = p[2] + 1
  okstr(arr[2], "18446744073709551618", "ptr update")

  local buf = ffi.new("uint8_t[48]")
  ffi.copy(buf, s2, ffi.sizeof(sct))
  local s3 = ffi.cast("i128_struct_t*", buf)[0]
  okstr(s3.a, "1267650600228229401496703205377", "copy a")
  okstr(s3.b, "246913578", "copy b")
  eq(s3.c, 9, "copy c")
  local s4 = ffi.new(sct)
  ffi.copy(s4, s2, ffi.sizeof(sct))
  okstr(s4.a, "1267650600228229401496703205377", "copy back a")

  local n = ffi.new("i128_nest_t", { x = 3, y = -2^100 })
  eq(n.x, 3, "nest x")
  okstr(n.y, "-1267650600228229401496703205376", "nest y")
  n.y = n.y + 2^100
  okstr(n.y, "0", "nest y update")
end

do -- Equality, ordering, add/sub/mul and unary minus.
  eq(I(5) == I(5), true, "eq")
  eq(I(5) ~= I(6), true, "ne")
  eq(I(5) > I(4), true, "gt")
  eq(I(4) < I(5), true, "lt")
  eq(I(5) >= I(5), true, "ge")
  eq(I(5) <= I(5), true, "le")
  eq(I(-5) < I(-4), true, "signed lt")
  eq(I(-5) < 0, true, "signed lt number")
  eq(I(5) > 0, true, "signed gt number")
  eq(I(5) == 5, true, "eq number")
  eq(I(-5) == -5, true, "eq negative number")
  eq(I(5) == ffi.new("int64_t", 5), true, "eq int64")
  eq(I(-5) == ffi.new("int64_t", -5), true, "eq int64 negative")
  eq(I(5) + ffi.new("int64_t", 5) == 10, true, "mixed add int64")

  -- Usual arithmetic conversions between signed and unsigned 128 bit cdata.
  local neg = I(-1)
  local one = U(1)
  eq(neg > one, true, "signed -1 converts to unsigned max")
  eq(one < neg, true, "unsigned 1 less than max")
  eq(neg < one, false, "max not less than 1")
  eq(I(-1) == U(-1), true, "signed -1 equals unsigned max bits")
  eq(I(1) < U(-1), true, "1 less than unsigned max")
  eq(U(-1) > I(1), true, "unsigned max greater than 1")
  eq(I(-1) < U(0), false, "signed -1 converted unsigned max not < 0")
  eq(U(-1) > ffi.new("uint64_t", -1), true, "u128 max > u64 max")
  eq(U(ffi.new("uint64_t", -1)) == ffi.new("uint64_t", -1), true, "u128 equals u64 max")

  okstr(I(10) + I(5), "15", "add")
  okstr(I(10) - I(3), "7", "sub")
  okstr(I(10) * I(3), "30", "mul")
  okstr(I(-10) * I(3), "-30", "mul negative")
  okstr(I(-10) * I(-3), "30", "mul double negative")
  okstr(I(10) + 5, "15", "add number right")
  okstr(5 + I(10), "15", "add number left")
  okstr(I(10) - 3, "7", "sub number right")
  okstr(3 - I(10), "-7", "sub number left")
  okstr(I(10) * 2, "20", "mul number right")
  okstr(2 * I(10), "20", "mul number left")
  okstr(-I(5), "-5", "unm positive")
  okstr(-I(-5), "5", "unm negative")
  okstr(-U(1), "340282366920938463463374607431768211455", "unm unsigned 1")
  okstr(-U(2), "340282366920938463463374607431768211454", "unm unsigned 2")
  eq(-U(1) == U(-1), true, "unm unsigned wraps")

  okstr(I(2^100) + I(1), "1267650600228229401496703205377", "add 2^100")
  okstr(I(2^100) - I(1), "1267650600228229401496703205375", "sub 2^100")
  okstr(I(2^60) * I(2^60), "1329227995784915872903807060280344576", "mul 2^120")
  okstr(-I(2^100) * 2, "-2535301200456458802993406410752", "mul negative 2^101")
  eq(I(2^100) + I(2^100) == I(2^101), true, "add 2^101 equality")

  -- Modulo-2^128 wraparound and signed overflow.
  local maxu = U(-1)
  okstr(maxu + 1, "0", "unsigned max + 1")
  eq(maxu + 1 == 0, true, "unsigned max + 1 == 0")
  okstr(maxu * 2, "340282366920938463463374607431768211454", "unsigned max * 2")
  okstr(maxu + maxu, "340282366920938463463374607431768211454", "unsigned max + itself")
  local min = I(2^126) * 2
  okstr(min, "-170141183460469231731687303715884105728", "signed min")
  okstr(min - 1, "170141183460469231731687303715884105727", "signed min - 1 wraps max")
  okstr(-min, "-170141183460469231731687303715884105728", "negating min wraps min")
  okstr(I(2^126) * 2 - 1, "170141183460469231731687303715884105727", "signed max")
  okstr((min - 1) + 1, "-170141183460469231731687303715884105728", "signed overflow wrap")
  eq((min - 1) >= I(0), true, "signed max >= 0")
  eq(min < I(0), true, "signed min < 0")
end

do -- Explicitly unsupported operations must fail cleanly, never truncate silently.
  local a, b = I(10), I(2)
  expect_err("attempt to perform arithmetic", function() return a / b end, "div")
  expect_err("attempt to perform arithmetic", function() return a % b end, "mod")
  expect_err("attempt to perform arithmetic", function() return a ^ b end, "pow")
  expect_err("64 bit integer", function() return a & b end, "bitwise and")
  expect_err("64 bit integer", function() return a | b end, "bitwise or")
  expect_err("64 bit integer", function() return a ~ b end, "bitwise xor")
  expect_err("64 bit integer", function() return ~a end, "bitwise not")
  expect_err("64 bit integer", function() return a << 2 end, "shift left")
  expect_err("64 bit integer", function() return a >> 2 end, "shift right")
  expect_err("64 bit integer", function() return bit.band(a, 2) end, "bit.band")
  expect_err("64 bit integer", function() return bit.bor(a, 2) end, "bit.bor")
  expect_err("64 bit integer", function() return bit.bxor(a, 2) end, "bit.bxor")
  expect_err("64 bit integer", function() return bit.bnot(a) end, "bit.bnot")
  expect_err("64 bit integer", function() return bit.lshift(a, 1) end, "bit.lshift")
  expect_err("64 bit integer", function() return bit.rshift(a, 1) end, "bit.rshift")
  expect_err("64 bit integer", function() return bit.arshift(a, 1) end, "bit.arshift")
  local ok = pcall(ffi.typeof, "struct { __int128 a:40; }")
  eq(ok, false, "int128 bitfield rejected")
  local ok2 = pcall(ffi.typeof, "struct { uint128_t a:1; }")
  eq(ok2, false, "uint128 bitfield rejected")
end

do -- JIT fallback: 128 bit arithmetic/field accesses must stay interpreter-correct.
  local function loop(n)
    local a, b = I(0), I(1)
    local s = ffi.new("i128_struct_t", { a = 0, b = 0, c = 0 })
    for _ = 1, n do
      a = a + b
      b = b + 1
      s.a = a
      s.b = s.b + b
    end
    return a, b, s.a, s.b
  end
  local function expected(n)
    local sum = n * (n + 1) / 2
    local bsum = sum + n
    return sum, n + 1, sum, bsum
  end
  local n = 1000
  local ea, eb, esa, esb = expected(n)
  for _ = 1, 10 do
    local a, b, sa, sb = loop(n)
    okstr(a, tostring(ea), "jit loop a")
    okstr(b, tostring(eb), "jit loop b")
    okstr(sa, tostring(esa), "jit loop sa")
    okstr(sb, tostring(esb), "jit loop sb")
  end
end

do -- 128-bit // and bitwise/compound error paths (no crash/hang).
  local a, b = I(10), I(2)
  expect_err("attempt to perform arithmetic", function() return a // b end, "floor div")
  local function top_direct() return a // 2 end
  expect_err("attempt to perform arithmetic", top_direct, "floor div fn")
  local function compound_idiv() local x = a; x //= 2 end
  expect_err("attempt to perform arithmetic", compound_idiv, "compound idiv")
  local function compound_bit() local x = a; x &= b end
  expect_err("64 bit integer", compound_bit, "compound bit")
  local function bit_arg(x) return x & 1 end
  local ok, err = pcall(bit_arg, a)
  eq(ok, false, "bit arg pcall")
  assert(tostring(err):find("64 bit integer", 1, true), "bit arg error")
  local up = a
  local function upfun(x) return up | x end
  ok, err = pcall(upfun, b)
  eq(ok, false, "upvalue bit pcall")
  assert(tostring(err):find("64 bit integer", 1, true), "upvalue bit error")
  local function errstr(x) return tostring(x & 1) end
  ok, err = pcall(errstr, a)
  eq(ok, false, "tostring bit pcall")
  assert(tostring(err):find("64 bit integer", 1, true), "tostring bit error")
  local ok2, err2 = pcall(function() return bit.band(a, 1) end)
  eq(ok2, false, "bit.band pcall")
  assert(tostring(err2):find("64 bit integer", 1, true), "bit.band error")
end

print("ffi_int128: OK")
