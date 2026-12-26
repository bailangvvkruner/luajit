-- FFI 128-bit hardening: double modulo conversion, 16-byte alignment,
-- explicit ABI rejection for calls/callbacks/aggregates, and isolation.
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

do -- F-04: double -> 128 conversion modulo 2^128, including large/NaN/Inf.
  -- Exact integer truncation and boundaries around 2^52/2^64/2^127.
  okstr(I(0), "0", "0")
  okstr(I(-0.0), "0", "-0.0")
  okstr(I(0.5), "0", "trunc 0.5")
  okstr(I(-0.5), "0", "trunc -0.5")
  okstr(I(2.7), "2", "trunc 2.7")
  okstr(I(-2.7), "-2", "trunc -2.7")
  okstr(I(2^52 + 1), "4503599627370497", "2^52 + 1 exact")
  okstr(I(2^53), "9007199254740992", "2^53")
  okstr(I(2^64), "18446744073709551616", "2^64")
  okstr(I(2^127), "-170141183460469231731687303715884105728", "2^127 signed")
  okstr(U(2^127), "170141183460469231731687303715884105728", "2^127 unsigned")

  -- Previously broken: values >= 2^128 were all mapped to zero.
  okstr(U(3 * 2^127), "170141183460469231731687303715884105728", "3*2^127 wraps")
  okstr(I(3 * 2^127), "-170141183460469231731687303715884105728", "3*2^127 signed")
  okstr(U(2^128), "0", "2^128 wraps 0")
  okstr(I(2^128), "0", "2^128 signed wraps 0")
  okstr(U(2^128 + 2^100), "1267650600228229401496703205376", "2^128 + 2^100 low bits")
  okstr(I(2^128 + 2^100), "1267650600228229401496703205376", "2^128+2^100 signed")
  okstr(U(2^152 + 2^100), "1267650600228229401496703205376", "2^152 + 2^100 low bits")
  okstr(U(2^180), "0", "2^180 multiple of 2^128")
  okstr(U(2^181), "0", "2^181 multiple of 2^128")

  -- Negative values truncate toward zero first, then wrap modulo 2^128.
  okstr(U(-2.7), "340282366920938463463374607431768211454", "-2.7 wraps")
  okstr(I(-2.7), "-2", "-2.7 signed")
  okstr(U(-2^64), "340282366920938463444927863358058659840", "-2^64 wraps")
  okstr(I(-2^64), "-18446744073709551616", "-2^64 signed")
  okstr(U(-3 * 2^127), "170141183460469231731687303715884105728", "-3*2^127 wraps")
  okstr(I(-3 * 2^127), "-170141183460469231731687303715884105728", "-3*2^127 signed")
  okstr(U(-2^128), "0", "-2^128 wraps 0")
  okstr(U(-(2^128 + 2^100)), "340282365653287863235145205935065006080", "-(2^128+2^100)")
  okstr(I(-(2^128 + 2^100)), "-1267650600228229401496703205376", "negative large signed")

  -- NaN/Inf convert deterministically to zero without UB.
  local nan, inf = 0/0, 1/0
  okstr(U(nan), "0", "uint128 NaN")
  okstr(U(inf), "0", "uint128 +Inf")
  okstr(U(-inf), "0", "uint128 -Inf")
  okstr(I(nan), "0", "int128 NaN")
  okstr(I(inf), "0", "int128 +Inf")
  okstr(I(-inf), "0", "int128 -Inf")

  -- Same cases via ffi.cast and assignment/field conversion.
  okstr(ffi.cast("uint128_t", 3 * 2^127),
        "170141183460469231731687303715884105728", "cast 3*2^127")
  okstr(ffi.cast("uint128_t", -(2^128 + 2^100)),
        "340282365653287863235145205935065006080", "cast negative large")
  ffi.cdef[[ typedef struct { uint128_t v; } fix128_box_t; ]]
  local box = ffi.new("fix128_box_t")
  box.v = 2^128 + 2^100
  okstr(box.v, "1267650600228229401496703205376", "field assignment large double")
end

do -- F-06: every 128-bit cdata allocation must be 16-byte aligned.
  -- string.format("%p", x) exposes the cdata data pointer for scalars too.
  local function aligned(x, what)
    local p = string.format("%p", x)
    if not p:match("0$") then
      fail((what or "cdata").." not 16-byte aligned: "..p)
    end
  end
  ffi.cdef[[
    typedef struct { __int128 x; } fix128_s1;
    typedef struct { char c; __int128 x; char d; } fix128_s2;
    typedef union { __int128 a; unsigned char raw[16]; } fix128_u;
  ]]
  local s1 = ffi.new("fix128_s1")
  s1.x = 123
  aligned(ffi.new("uint128_t", 1), "ffi.new")
  aligned(ffi.cast("uint128_t", 2^100), "ffi.cast")
  aligned(ffi.cast("__int128", -7), "ffi.cast signed")
  aligned(ffi.cast("uint128_t", ffi.new("int64_t", 7)), "cast from int64")
  aligned(s1.x, "struct field read copyval")
  aligned(ffi.new("uint128_t", 0) + ffi.new("uint128_t", 5), "add result")
  aligned(-ffi.new("uint128_t", 1), "unary minus result")
  local arr = ffi.new("uint128_t[4]")
  arr[2] = 2^100
  aligned(arr[2], "array element copyval")
  local ptr = ffi.cast("uint128_t*", arr)
  aligned(ptr[2], "pointer load copyval")
  aligned(ffi.new("fix128_u").a, "union field copyval")
  local s2 = ffi.new("fix128_s2")
  s2.x = 9
  aligned(s2.x, "nested field copyval")
  -- Trigger allocator/GC churn and check all allocation paths repeatedly.
  for i = 1, 300 do
    local a = ffi.cast("uint128_t", i + 0.5)
    local b = ffi.new("uint128_t", 2^100 + i)
    local c = a + b
    local d = s1.x
    aligned(a, "churn cast")
    aligned(b, "churn new")
    aligned(c, "churn arith")
    aligned(d, "churn field")
    if i % 37 == 0 then collectgarbage("step") end
  end
  aligned(ffi.new("uint128_t[2]"), "array cdata")
  aligned(ffi.new("fix128_s2"), "struct cdata")
end

do -- F-05: 128-bit C call ABI and callbacks reject explicitly, never truncate.
  ffi.cdef[[
    typedef struct { __int128 a; } fix128_sret;
    typedef struct { long long a, b; } fix128_ok_s;
    typedef union { __int128 a; double d[2]; } fix128_uret;
  ]]
  local function reject_call(ct, args, what)
    local fn = ffi.cast(ct, 0)
    expect_err("cannot call this C function",
      function() return fn(unpack(args or {})) end, what)
  end
  -- NULL function pointers must be rejected before the C call is attempted.
  reject_call("__int128 (*)(void)", nil, "return int128")
  reject_call("unsigned __int128 (*)(void)", nil, "return uint128")
  reject_call("int (*)(__int128)", { U(1) }, "arg int128")
  reject_call("int (*)(unsigned __int128)", { U(1) }, "arg uint128")
  reject_call("fix128_sret (*)(void)", nil, "return struct with int128")
  reject_call("int (*)(fix128_sret)", { ffi.new("fix128_sret") }, "arg struct with int128")
  reject_call("int (*)(fix128_uret)", { ffi.new("fix128_uret") }, "arg union with int128")
  reject_call("int (*)(fix128_sret, __int128)", { ffi.new("fix128_sret"), U(2) },
              "mixed struct/int128 args")

  -- Callbacks with by-value 128-bit params/returns or such structs fail cleanly.
  expect_err("cannot convert", function()
    return ffi.cast("__int128 (*)(void)", function() return 1 end)
  end, "callback return int128")
  expect_err("cannot convert", function()
    return ffi.cast("void (*)(__int128)", function() end)
  end, "callback arg int128")
  expect_err("cannot convert", function()
    return ffi.cast("void (*)(fix128_sret)", function() end)
  end, "callback arg struct with int128")

  -- Ordinary (<=64-bit) callbacks and calls remain accepted.
  local cb1 = ffi.cast("int (*)(int)", function(x) return x + 1 end)
  local cb2 = ffi.cast("int64_t (*)(int64_t)", function(x) return x end)
  eq(type(cb1), "cdata", "small callback created")
  eq(type(cb2), "cdata", "64-bit callback created")
  ffi.cdef[[ int abs(int); ]]
  eq(ffi.C.abs(-5), 5, "ordinary C call still works")
end

do -- P2-03: unsupported 128-bit operators error, 64-bit paths stay isolated.
  local a = U(10)
  for _, op in ipairs({
    { "div", function() return a / 2 end },
    { "mod", function() return a % 2 end },
    { "pow", function() return a ^ 2 end },
    { "idiv", function() return a // 2 end },
  }) do
    expect_err("attempt to perform arithmetic", op[2], "128 "..op[1])
  end
  for _, op in ipairs({
    { "band", function() return a & 3 end },
    { "bor", function() return a | 3 end },
    { "bxor", function() return a ~ 3 end },
    { "bnot", function() return ~a end },
    { "shl", function() return a << 1 end },
    { "shr", function() return a >> 1 end },
    { "bit.band", function() return bit.band(a, 3) end },
    { "bit.bor", function() return bit.bor(a, 3) end },
    { "bit.bxor", function() return bit.bxor(a, 3) end },
    { "bit.bnot", function() return bit.bnot(a) end },
    { "bit.lshift", function() return bit.lshift(a, 1) end },
    { "bit.rshift", function() return bit.rshift(a, 1) end },
    { "bit.arshift", function() return bit.arshift(a, 1) end },
  }) do
    expect_err("64 bit integer", op[2], "128 "..op[1])
  end
  -- Mixed 128/64 must reject instead of silently truncating either way.
  local i64 = ffi.new("int64_t", 3)
  expect_err("64 bit integer", function() return i64 & a end, "mixed 64 & 128")
  expect_err("64 bit integer", function() return a & i64 end, "mixed 128 & 64")
  expect_err("64 bit integer", function() return i64 << a end, "mixed shift")
  -- Mixed/upvalue and hot-loop contexts must report the same clean error,
  -- never crash or corrupt the VM stack (regression from direct bitop path).
  local u64 = ffi.new("int64_t", 3)
  local ua = U(10)
  local function mixed_upvalues() return u64 & ua end
  expect_err("64 bit integer", mixed_upvalues, "upvalue mixed &")
  expect_err("64 bit integer", function() return ua & u64 end, "upvalue mixed reverse &")
  local function bad_band(x, y) return x & y end
  for i = 1, 100 do
    local ok, err = pcall(bad_band, U(i), ffi.new("int64_t", i))
    if ok or not tostring(err):find("64 bit integer", 1, true) then
      fail("hot mixed band loop failed at "..i..": "..tostring(err))
    end
  end
  -- Custom metatype metamethods still dispatch for aggregates containing
  -- 128-bit members (unsupported builtin paths must not bypass them).
  ffi.cdef[[ typedef struct { __int128 v; } fix128_meta_t; ]]
  local meta = ffi.metatype("fix128_meta_t", {
    __idiv = function(x, y) return "idiv:"..tostring(x.v)..":"..tostring(y.v) end,
    __band = function(x, y)
      local yv = type(y) == "cdata" and y.v or y
      return "band:"..tostring(x.v)..":"..tostring(yv)
    end,
    __bnot = function(x) return "bnot:"..tostring(x.v) end,
  })
  local m1, m2 = meta(3), meta(5)
  eq(m1 // m2, "idiv:3:5", "custom 128 struct __idiv")
  eq(m1 & m2, "band:3:5", "custom 128 struct __band")
  eq(~m1, "bnot:3", "custom 128 struct __bnot")
  eq(m1 & 2, "band:3:2", "custom 128 struct __band mixed")
  -- Ordinary 64-bit cdata arithmetic/bitops remain intact.
  eq(tostring(i64 + 4), "7LL", "int64 add")
  eq(tostring(i64 * 2), "6LL", "int64 mul")
  eq(tostring(bit.band(i64, 1)), "1LL", "int64 band")
  eq(tostring(bit.bor(i64, 4)), "7LL", "int64 bor")
  eq(tostring(bit.lshift(i64, 2)), "12LL", "int64 shift")
  eq(tostring(i64 // 2), "1LL", "int64 idiv")
end

do -- JIT default/-joff consistency loop for conversions and copyval paths.
  ffi.cdef[[ typedef struct { uint128_t v; } fix128_jit_box_t; ]]
  local box = ffi.new("fix128_jit_box_t")
  local function loop(n)
    local sum = 0
    for i = 1, n do
      box.v = i
      local x = box.v
      if x == U(i) then sum = sum + 1 end
      local c = ffi.cast("uint128_t", -i - 0.5)
      if c == U(-i) then sum = sum + 2 end
    end
    return sum
  end
  for _ = 1, 20 do
    eq(loop(100), 300, "jit conversion loop")
  end
end

print("fix_ffi_128: OK")
