-- Non-decimal tonumber(s, base) recording and edge fallbacks.
-- Deterministic default/-joff output; trace assertions apply when JIT is on.
local u = require("jit.util")
local function eq(a, b, msg)
  if a ~= b then
    error((msg or "mismatch") .. ": " .. tostring(a) .. " ~= " .. tostring(b), 2)
  end
end
local function errcall(...)
  local ok, err = pcall(...)
  assert(not ok, "expected error")
  return tostring(err)
end

-- Baseline conversion semantics and coercion.
eq(tonumber("ff", 16), 255, "base16 ff")
eq(tonumber("  -ff  ", 16), -255, "base16 whitespace/sign")
eq(tonumber("0x10", 16), 16, "base16 0x prefix")
eq(tonumber("101", 2), 5, "base2")
eq(tonumber("z", 36), 35, "base36")
eq(tonumber("10", 10), 10, "base10")
eq(tonumber(10, 16), 16, "number first arg")
eq(tonumber("ff", "16"), 255, "string base")
eq(tonumber("ff", 16.9), 255, "fractional base coercion")
eq(tonumber("", 16), nil, "empty string")
eq(tonumber("   ", 16), nil, "blank string")
eq(tonumber("2", 2), nil, "invalid digit")
eq(tonumber("ff x", 16), nil, "trailing garbage")
eq(tonumber("-0x10", 16), -16, "negative hex prefix")
local baseerr1 = errcall(tonumber, "10", 1)
local baseerr2 = errcall(tonumber, "10", 37)
assert(baseerr1:match("base out of range"), baseerr1)
assert(baseerr2:match("base out of range"), baseerr2)
local arg1err = errcall(tonumber, nil, 16)
assert(arg1err:match("string expected"), arg1err)

-- Hot loops: constant base, dynamic base, and dynamic valid/invalid string.
local function hot_const16(n)
  local sum = 0
  for i = 1, n do sum = sum + tonumber("ff", 16) end
  return sum
end
local function hot_dyn16(n)
  local tab = {"ff", "10", "-2a", "0x1f"}
  local sum = 0
  for i = 1, n do
    sum = sum + tonumber(tab[1 + (i % 4)], 16)
  end
  return sum
end
local function hot_dynbase(n)
  local sum = 0
  for i = 1, n do
    local b = 2 + (i % 3)  -- bases 3, 4, 2 (never 10)
    sum = sum + tonumber("101", b)
  end
  return sum
end
local function hot_invalid(n)
  local count = 0
  for i = 1, n do
    if tonumber("xyz", 16) == nil then count = count + 1 end
  end
  return count
end

u.statsreset()
local c16 = hot_const16(400)
local d16 = hot_dyn16(400)
local db = hot_dynbase(300)
local inv = hot_invalid(300)
local st = u.stats()
eq(c16, 255 * 400, "hot const16")
eq(d16, (255 + 16 - 42 + 31) * 100, "hot dyn16")
eq(db, ((10 + 17 + 5) * 100), "hot dynbase")
eq(inv, 300, "hot invalid")
if jit.status() then
  assert(st.started > 0 and st.compiled > 0, "tonumber base trace not compiled")
  eq((st.fallback_ff.tonumber or 0), 0, "unexpected tonumber base fallback")
  eq((st.abort.NYIBC or 0), 0, "unexpected NYIBC abort")
end

-- Non-string first argument intentionally falls back but stays correct.
local function hot_num(n)
  local sum = 0
  for i = 1, n do sum = sum + tonumber(10, 16) end
  return sum
end
u.statsreset()
local hn = hot_num(200)
eq(hn, 16 * 200, "hot numeric first arg")
local hst = u.stats()
if jit.status() then
  assert((hst.fallback_ff.tonumber or 0) > 0, "non-string tonumber fallback")
end

-- Invalid base range remains an error in hot loops too.
local function hot_badbase(n)
  local errs = 0
  for i = 1, n do
    local ok, err = pcall(tonumber, "10", 1)
    if not ok and tostring(err):match("base out of range") then errs = errs + 1 end
  end
  return errs
end
eq(hot_badbase(100), 100, "bad base error loop")

print("OK jit_tonumber_base", c16, d16, db, inv, hn)
