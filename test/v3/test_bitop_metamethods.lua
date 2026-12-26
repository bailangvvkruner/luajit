-- Regression test for bitwise metamethods: __bnot/__band/__bor/__bxor/
-- __shl/__shr/__sar, error paths, numeric fast paths, and FFI cdata guards.
local function eq(a, b, msg)
  if a ~= b then
    error((msg or "mismatch")..": "..tostring(a).." ~= "..tostring(b), 2)
  end
end

local function expect_err(fn, name)
  local ok, err = pcall(fn)
  eq(ok, false, name..": expected error")
  assert(type(err) == "string" and err:find("perform arithmetic", 1, true),
         name..": unexpected error: "..tostring(err))
end

-- Numeric fast paths (default and -joff must agree).
eq(0xF0 & 0x3C, 0x30)
eq(0x10 | 3, 0x13)
eq(5 ~ 3, 6)
eq(~0, -1)
eq(~0.0, -1)
eq(1 << 4, 16)
eq(0x80000000 >> 31, 1)
eq(~0 ~>> 31, -1)

local names = { "band", "bor", "bxor", "shl", "shr", "sar" }
local ops = {
  { name = "band", fn = function(a, b) return a & b end },
  { name = "bor",  fn = function(a, b) return a | b end },
  { name = "bxor", fn = function(a, b) return a ~ b end },
  { name = "shl",  fn = function(a, b) return a << b end },
  { name = "shr",  fn = function(a, b) return a >> b end },
  { name = "sar",  fn = function(a, b) return a ~>> b end },
}

local function make_mt(log, tag)
  local mt = {}
  for _, name in ipairs(names) do
    mt["__"..name] = function(...)
      local a, b, c = ...
      local n = select("#", ...)
      log[#log+1] = { name = name, a = a, b = b, c = c, n = n }
      if tag then return tag..":"..name..":"..tostring(c)..":"..n end
      return "R:"..name
    end
  end
  mt.__bnot = function(...)
    local a, b, c = ...
    local n = select("#", ...)
    log[#log+1] = { name = "bnot", a = a, b = b, c = c, n = n }
    if tag then return tag..":bnot:"..tostring(c)..":"..n end
    return "R:bnot"
  end
  return mt
end

-- Complete 7-metamethod coverage. Each handler returns a distinct marker.
do
  local function reset(t)
    for i = #t, 1, -1 do t[i] = nil end
  end
  local log = {}
  local mt = make_mt(log)
  local t = setmetatable({ id = "t" }, mt)
  eq(~t, "R:bnot")
  eq(#log, 1)
  eq(log[1].name, "bnot")
  eq(log[1].a, t)
  eq(log[1].b, t)
  eq(log[1].n, 2, "bnot arg count")
  for _, op in ipairs(ops) do
    reset(log)
    eq(op.fn(t, 7), "R:"..op.name)
    eq(#log, 1)
    eq(log[1].name, op.name)
    eq(log[1].a, t)
    eq(log[1].b, 7)
    eq(log[1].n, 2)
    -- Right-operand lookup when the left operand has no handler.
    reset(log)
    local r = setmetatable({}, mt)
    eq(op.fn(7, r), "R:"..op.name)
    eq(#log, 1)
    eq(log[1].name, op.name)
    eq(log[1].a, 7)
    eq(log[1].b, r)
    eq(log[1].n, 2)
  end

  -- Left operand metamethod takes priority when both sides provide one.
  local logL = {}
  local tl = setmetatable({}, make_mt(logL, "L"))
  local tr = setmetatable({}, make_mt({}, "R"))
  for _, op in ipairs(ops) do
    eq(op.fn(tl, tr), "L:"..op.name..":nil:2")
  end
  eq(tl & tl, "L:band:nil:2")

  -- Missing handlers on all non-bnot ops through either operand.
  local plain = {}
  for _, op in ipairs(ops) do
    expect_err(function() return op.fn(plain, 1) end, op.name.." left")
    expect_err(function() return op.fn(1, plain) end, op.name.." right")
    expect_err(function() return op.fn(plain, plain) end, op.name.." both")
  end
end

-- Unary bnot handler errors and non-number string error paths.
do
  expect_err(function() return ~({}) end, "bnot missing handler")
  expect_err(function() return ~("x") end, "bnot string")
  local s = "x"
  expect_err(function() return 1 & s end, "band string")
  expect_err(function() return s | 1 end, "bor string")
  expect_err(function() return 1 << s end, "shl string")
end

-- Compound bitop assignments pass the third argument true.
do
  local log = {}
  local mt = {}
  for _, name in ipairs(names) do
    mt["__"..name] = function(...)
      local a, b, c = ...
      local n = select("#", ...)
      log[#log+1] = name..":"..tostring(c)..":"..n
      return name..":C"
    end
  end
  local function T() return setmetatable({}, mt) end
  local a
  a = T(); a &= 1;  eq(a, "band:C"); eq(log[#log], "band:true:3")
  a = T(); a |= 1;  eq(a, "bor:C");  eq(log[#log], "bor:true:3")
  a = T(); a ~= 1;  eq(a, "bxor:C"); eq(log[#log], "bxor:true:3")
  a = T(); a <<= 1; eq(a, "shl:C");  eq(log[#log], "shl:true:3")
  a = T(); a >>= 1; eq(a, "shr:C");  eq(log[#log], "shr:true:3")
  a = T(); a ~>>= 1; eq(a, "sar:C"); eq(log[#log], "sar:true:3")
end

-- FFI cdata numeric bitops and metatype custom metamethods (when available).
do
  local okffi, ffi = pcall(require, "ffi")
  if okffi then
    eq(tostring(ffi.new("int64_t", 5) & 3LL), tostring(1LL))
    eq(tostring(ffi.new("uint64_t", 0xf) | 1ULL), tostring(15ULL))
    eq(tostring(ffi.new("int64_t", 5) ~ 3LL), tostring(6LL))
    eq(tostring(~ffi.new("int64_t", 0)), tostring(-1LL))
    eq(tostring(ffi.new("uint64_t", 1) << 4), tostring(16ULL))
    eq(tostring(ffi.new("uint64_t", 16) >> 2), tostring(4ULL))
    eq(tostring(ffi.new("int64_t", -8) ~>> 1), tostring(-4LL))

    ffi.cdef("struct V3BitOpMeta { int x; };")
    local S = ffi.metatype("struct V3BitOpMeta", {
      __bnot = function(...) return "S:bnot:"..select("#", ...) end,
      __band = function(...) return "S:band:"..select("#", ...) end,
      __bor  = function(...) return "S:bor:"..select("#", ...) end,
      __bxor = function(...) return "S:bxor:"..select("#", ...) end,
      __shl  = function(...) return "S:shl:"..select("#", ...) end,
      __shr  = function(...) return "S:shr:"..select("#", ...) end,
      __sar  = function(...) return "S:sar:"..select("#", ...) end,
    })
    local s = S(1)
    eq(~s, "S:bnot:2")
    eq(s & 1, "S:band:2")
    eq(1 & s, "S:band:2")
    eq(s | 1, "S:bor:2")
    eq(s ~ 1, "S:bxor:2")
    eq(s << 1, "S:shl:2")
    eq(s >> 1, "S:shr:2")
    eq(s ~>> 1, "S:sar:2")
  end
end

print("test_bitop_metamethods: PASS")
