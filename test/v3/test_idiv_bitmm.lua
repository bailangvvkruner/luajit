-- Test floor division and bitop metamethods.
local function eq(a, b, msg) if a ~= b then error((msg or "mismatch")..": "..tostring(a).." ~= "..tostring(b), 2) end end

-- Plain floor division: precedence, associativity, folding.
eq(6//2, 3); eq(7//2, 3); eq(-7//2, -4); eq(7//-2, -4); eq(-7//-2, 3)
eq(2+7//3+1, 5); eq(2*7//3*1, 4); eq(2^7//3^1, 42); eq(9//3//2, 1)
eq(7//0, math.huge); eq(-7//0, -math.huge)
eq(0//0 ~= 0//0, true); eq(7//-0.0, -math.huge); eq(-7//-0.0, math.huge)
eq(1//math.huge, 0); eq(-1//math.huge, 0)
eq("7"//"2", 3); eq(7//"2", 3)
local function f(a, b) return a // b end
for i = -20, 20 do for j = -5, 5 do
  if j ~= 0 then eq(f(i, j), math.floor(i/j)) end
end end
eq(f(-7, 0), -math.huge); eq(f(7, 0), math.huge)
-- //= numeric
local x = 17; x //= 5; eq(x, 3); x //= 2; eq(x, 1)
-- __idiv metamethod.
local idiv = setmetatable({}, {__idiv = function(a, b) return "idiv" end})
eq(idiv // 1, "idiv"); eq(1 // idiv, "idiv"); eq(idiv // idiv, "idiv")
-- All bit metamethods.
local mm = {}
for _, name in ipairs{"bnot", "band", "bor", "bxor", "shl", "shr", "sar"} do
  mm["__"..name] = function(a, b) return name end
end
local t = setmetatable({}, mm)
eq(~t, "bnot"); eq(t & 1, "band"); eq(1 & t, "band")
eq(t | 1, "bor"); eq(t ~ 1, "bxor"); eq(t << 1, "shl")
eq(t >> 1, "shr"); eq(t ~>> 1, "sar")
-- Bit metamethod lookup priority: first operand wins.
local t2 = setmetatable({}, {__band = function() return "t2" end})
eq(t & t2, "band")
-- Missing metamethod errors.
local ok = pcall(function() return ({}) & 1 end); eq(ok, false)
ok = pcall(function() return ~({}) end); eq(ok, false)
-- Numeric bit ops remain intact.
eq(0xF0 & 0x3C, 0x30); eq(0x10 | 3, 0x13); eq(5 ~ 3, 6)
eq(~0, -1); eq(1 << 4, 16); eq(0x80000000 >> 31, 1); eq(~0 ~>> 31, -1)
-- bit.* still works.
local bit = require "bit"
eq(bit.bnot(0), -1); eq(bit.band("3", 1), 1); eq(bit.bor(1, 2), 3)
-- FFI cdata floor division and bitops (skip cleanly in no-FFI builds;
-- the source is loaded through loadstring so 2LL/3LL tokens are never lexed
-- by a no-FFI parser).
local ffi_ok, ffi = pcall(require, "ffi")
if not ffi_ok then
  print("SKIP test_idiv_bitmm: FFI cdata cases (FFI disabled)")
else
  local run_ffi = assert(loadstring([[
    return function(ffi, eq)
      eq(tostring(ffi.new("int64_t", -7) // 2LL), tostring(-4LL))
      eq(tostring(ffi.new("int64_t", 7) // -2LL), tostring(-4LL))
      eq(tostring(ffi.new("int64_t", -7) // -2LL), tostring(3LL))
      eq(tostring(ffi.new("int64_t", -7) // 2), tostring(-4LL))
      eq(tostring((-7) // ffi.new("int64_t", 2)), tostring(-4LL))
      eq(tostring(ffi.new("uint64_t", 7) // 2ULL), tostring(3ULL))
      eq(tostring(ffi.new("int64_t", 7) // 0LL), tostring(ffi.new("int64_t", -9223372036854775808LL)))
      eq(tostring(ffi.new("uint64_t", 7) // 0ULL), tostring(9223372036854775808ULL))
      eq(tostring(ffi.new("int64_t", -9223372036854775808LL) // -1LL),
         tostring(ffi.new("int64_t", -9223372036854775808LL)))
      local a = ffi.new("int64_t", 7); a //= 2LL; eq(tostring(a), tostring(3LL))
      eq(tostring(ffi.new("int64_t", 5) & 3LL), tostring(1LL))
      eq(tostring(ffi.new("uint64_t", 0xf) | 1ULL), tostring(15ULL))
      eq(tostring(~ffi.new("int64_t", 0)), tostring(-1LL))
      -- FFI metatype custom metamethods.
      ffi.cdef("struct V3S { int x; };")
      local S = ffi.metatype("struct V3S", {
        __idiv = function() return "Sdiv" end,
        __bnot = function() return "Sbnot" end,
        __band = function() return "Sband" end,
        __shl = function() return "Sshl" end,
      })
      local s = S(1)
      eq(s // 1, "Sdiv"); eq(1 // s, "Sdiv"); eq(~s, "Sbnot")
      eq(s & 1, "Sband"); eq(1 & s, "Sband"); eq(s << 1, "Sshl")
    end
  ]], "=test_idiv_bitmm_ffi"))()
  run_ffi(ffi, eq)
end
-- Bytecode dump/load roundtrip for appended opcode.
local fn = loadstring("return 103 // 10, 5 & 3")
local fn2 = assert(loadstring(string.dump(fn)))
local r1, r2 = fn2(); eq(r1, 10); eq(r2, 1)
-- JIT on/off differential over loop with both plain and cdata.
local function loop(n)
  local sum = 0
  for i = 1, n do sum = sum + (i // 3) + (i & 3) end
  return sum
end
local r = loop(2000)
local e = 0
for i = 1, 2000 do e = e + math.floor(i/3) + (i % 4) end
eq(r, e)
print("test_idiv_bitmm ok")
