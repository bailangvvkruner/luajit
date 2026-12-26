-- v3 syntax extensions differential test: floor division, bitwise operators,
-- compound assignments (with third metamethod argument true), named varargs.
local function eq(a, b, msg)
  if a ~= b then
    error((msg or "mismatch") .. ": " .. tostring(a) .. " ~= " .. tostring(b), 0)
  end
end
local function err_tail(e)
  local s = tostring(e)
  local marks = { "attempt to perform", "attempt to concatenate",
                  "attempt to compare", "bad argument", "mismatch" }
  for i = 1, #marks do
    local p = string.find(s, marks[i], 1, true)
    if p ~= nil then return string.sub(s, p) end
  end
  return s
end

-- Floor division numeric semantics including zero/infinity/NaN and coercion.
print("idiv-basic", 6 // 2, 7 // 2, -7 // 2, 7 // -2, -7 // -2)
print("idiv-prec", 2 + 7 // 3 + 1, 2 * 7 // 3 * 1, 2 ^ 7 // 3 ^ 1, 9 // 3 // 2)
print("idiv-zero", 7 // 0, -7 // 0, 7 // -0.0, -7 // -0.0,
      0 // 0 ~= 0 // 0, 1 // math.huge, -1 // math.huge)
print("idiv-coerce", "7" // "2", 7 // "2", "-7" // "2")
do
  local function f(a, b) return a // b end
  local ok = true
  for i = -20, 20 do
    for j = -5, 5 do
      if j ~= 0 and f(i, j) ~= math.floor(i / j) then ok = false end
    end
  end
  print("idiv-grid", ok, f(-7, 0) == -math.huge, f(7, 0) == math.huge)
end

-- Numeric bitwise operators and precedence/coercion/32-bit wrap.
print("bits-basic", 0xF0 & 0x3C, 0x10 | 3, 5 ~ 3, ~0,
      1 << 4, 0x80000000 >> 31, ~0 ~>> 31)
print("bits-neg", -1 >> 31, -1 ~>> 31, -8 ~>> 1, 0 ~ 0xFFFFFFFF)
print("bits-prec", 1 + 2 << 2, 1 << 2 + 1, 0xF0 & 0x3C | 3, 5 ~ 3 & 1)
print("bits-tobit", 1.5 ~ 0, 2.5 ~ 0, -1.5 ~ 0, 3.5 & 1,
      4294967296 | 1, -2147483649 & 0xFFFFFFFF)
print("bits-shiftmask", 1 << 33, 0x80000000 >> 33, -8 ~>> 33)
do
  local ok1, e1 = pcall(function() return "3" & 1 end)
  local ok2, e2 = pcall(function() return 1 & "3" end)
  local ok3, e3 = pcall(function() return ~"0" end)
  local ok4, e4 = pcall(function() return ({}) & 1 end)
  print("bits-coerce-errors", ok1, err_tail(e1), ok2, err_tail(e2),
        ok3, err_tail(e3), ok4, err_tail(e4))
end

-- Compound assignments on plain, indexed, upvalue and global targets.
do
  local a = 3; a += 2
  local b = 3; b -= 2
  local c = 3; c *= 2
  local d = 3; d /= 2
  local e = 7; e //= 2
  local f = 7; f %= 4
  local g = 3; g &= 2
  local h = 1; h |= 2
  local i = 3; i ~= 2
  local j = 3; j <<= 2
  local k = 8; k >>= 1
  local l = -3; l ~>>= 1
  local m = "x"; m ..= "y"
  local n = 2; n ..= 3
  print("compound-plain", a, b, c, d, e, f, g, h, i, j, k, l, m, n)
  local t = { x = 2, [1] = 5 }; t.x += 3; t[1] //= 2
  local u = 4
  local function bump() u += 6 end
  bump()
  G_V3_COMPOUND = 2; G_V3_COMPOUND += 3
  print("compound-targets", t.x, t[1], u, G_V3_COMPOUND)
  -- Evaluation order: base/key, get, rhs, set (single evaluation of key).
  local log = {}
  local function mark(x) log[#log + 1] = x; return x end
  local proxy = setmetatable({}, {
    __index = function(_, key) mark("get:" .. key); return 10 end,
    __newindex = function(_, key, val)
      mark("set:" .. key .. "=" .. val); rawset(_, key, val)
    end,
  })
  local function idx() return mark("index") end
  local function rv() log[#log + 1] = "rhs"; return 2 end
  proxy[idx()] += rv()
  print("compound-order", table.concat(log, ","), rawget(proxy, "index"))
end

-- All compound arithmetic/bit/concat metamethods get third arg true; normal
-- binary operators get only two arguments.
do
  local names = { "add", "sub", "mul", "div", "idiv", "mod",
                  "band", "bor", "bxor", "shl", "shr", "sar", "concat" }
  local log = {}
  local mt = {}
  for _, name in ipairs(names) do
    mt["__" .. name] = function(...)
      log[#log + 1] = name .. ":" .. tostring(select(3, ...)) ..
                      ":" .. tostring(select("#", ...))
      return 99
    end
  end
  local function T() return setmetatable({}, mt) end
  local x
  x = T(); x += 1
  x = T(); x -= 1
  x = T(); x *= 1
  x = T(); x /= 1
  x = T(); x //= 1
  x = T(); x %= 1
  x = T(); x &= 1
  x = T(); x |= 1
  x = T(); x ~= 1
  x = T(); x <<= 1
  x = T(); x >>= 1
  x = T(); x ~>>= 1
  x = T(); x ..= "x"
  print("compound-mmlog", #log, table.concat(log, " "))
  local count_normal, count_compound, third
  local function rec(...)
    local n = select("#", ...)
    third = select(3, ...)
    return n
  end
  local mm2 = { __add = function(...) return rec(...) end }
  local a, b = setmetatable({}, mm2), setmetatable({}, mm2)
  count_normal = a + b
  local c = setmetatable({}, { __add = function(...)
    count_compound = rec(...); return 7
  end })
  c += 1
  print("compound-mmargs", count_normal, third, count_compound, third, c)
  -- Metamethod only on RHS receives (lhs, rhs, true) on compounds.
  local rlog = {}
  local rmt = {}
  for _, name in ipairs(names) do
    rmt["__" .. name] = function(...)
      rlog[#rlog + 1] = name .. ":" .. tostring(select("#", ...)) ..
                       ":" .. tostring(select(3, ...))
      return 77
    end
  end
  local R = setmetatable({}, rmt)
  local s
  s = 1; s += R
  s = 1; s -= R
  s = 1; s *= R
  s = 1; s /= R
  s = 1; s //= R
  s = 1; s %= R
  s = 1; s &= R
  s = 1; s |= R
  s = 1; s ~= R
  s = 1; s <<= R
  s = 1; s >>= R
  s = 1; s ~>>= R
  s = "s"; s ..= R
  print("compound-rhsmm", #rlog, table.concat(rlog, " "))
end

-- __idiv and all bit metamethods, including lookup priority and missing error.
do
  local idiv = setmetatable({}, { __idiv = function(a, b)
    return "idiv:" .. select("#", a, b) .. ":" .. tostring(select(3, a, b, nil))
  end })
  print("idiv-mm", idiv // 1, 1 // idiv, idiv // idiv)
  local nargs, ma, mb
  local idiv2 = setmetatable({}, { __idiv = function(...)
    nargs = select("#", ...); ma = select(1, ...); mb = select(2, ...)
    return 42
  end })
  local got = idiv2 // 1
  print("idiv-mm-args", got, nargs, ma == idiv2, mb)
  local idc = setmetatable({}, { __idiv = function(...)
    return select("#", ...), select(3, ...)
  end })
  local z = idc; z //= 2
  print("idiv-mm-compound", z)

  local mm = {}
  local bnames = { "bnot", "band", "bor", "bxor", "shl", "shr", "sar" }
  for _, name in ipairs(bnames) do
    mm["__" .. name] = function(...)
      return name .. ":" .. tostring(select("#", ...))
    end
  end
  local t = setmetatable({}, mm)
  print("bits-mm", ~t, t & 1, 1 & t, t | 1, t ~ 1, t << 1,
        t >> 1, t ~>> 1)
  local p2 = setmetatable({}, { __band = function() return "left" end })
  local p1 = setmetatable({}, { __band = function() return "right" end })
  print("bits-mm-priority", p1 & p2)
  local ok1, e1 = pcall(function() return ({}) & 1 end)
  local ok2, e2 = pcall(function() return ~({}) end)
  print("bits-mm-missing", ok1, err_tail(e1), ok2, err_tail(e2))
end

-- Named vararg: table [1..n] plus .n, nil holes, missing fixed params, plain ...
do
  local function f(a, b, ...va)
    return a, b, va.n, va[1], va[2], va[3]
  end
  print("vararg-basic", f("A", "B", "c", nil, "e"))
  print("vararg-nils", f(1, 2, nil, nil))
  print("vararg-few", f(1))
  local _, _, n0 = f()
  print("vararg-none", n0)
  print("vararg-lambda", (|...va| -> va.n)(nil, nil),
        (|...va| -> #va)(nil, nil), (|...va| -> va[2])(nil, "two"),
        (|...va| -> va.n)(), (|a, ...va| -> a + va.n + (va[1] or 0))(10, 20, nil))

  local function both(...va)
    local c1, c2, c3 = ...
    return va.n, c1, c2, c3, select("#", ...)
  end
  print("vararg-both", both(1, nil, 3))
  local function retboth(...va) return va.n, ... end
  print("vararg-retboth", retboth("a", nil))

  local function mutate(...va)
    va[1] = "changed"
    return va.n, va[1]
  end
  local mn, mv = mutate(1)
  local function fresh(...va)
    va[1] = (va[1] or 0) + 1
    return va[1]
  end
  print("vararg-mutable", mn, mv, fresh(0), fresh(0))

  local function outer(...va)
    local function inner() return va.n, va[2] end
    return inner()
  end
  print("vararg-capture", outer("a", nil, "c"))

  local obj = {}
  function obj:m(x, ...va)
    return self == obj, x, va.n, va[1]
  end
  print("vararg-method", obj:m("x", 42, 43))

  local function tailcall(n, ...va)
    if n == 0 then return va.n, va[1], va[2], va[3] end
    return tailcall(n - 1, ...)
  end
  print("vararg-tail", tailcall(3, "a", nil, "c"))

  local big = {}
  for i = 1, 300 do big[i] = i end
  local function bigv(...va) return va.n, va[1], va[150], va[300] end
  print("vararg-big", bigv(unpack(big)))

  local sum = 0
  for i = 1, 200 do
    local function g(...va)
      return (va.n or 0) + (va[1] or 0) + (va[2] or 0)
    end
    sum += g(i, i + 1, nil)
  end
  print("vararg-loop", sum)
end

print("16_v3_syntax ok")
