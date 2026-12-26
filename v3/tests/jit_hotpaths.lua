-- Deterministic hot-path workload covering generic iteration, table/string
-- builtins, metamethods, closures/varargs/coroutines and small FFI loops.
-- Optional arg[1] sets the iteration scale (default 10000).

local N = tonumber(arg and arg[1]) or 10000

local function pairs_ipairs()
  local a = {}
  for i = 1, 1000 do a[i] = i end
  local s = 0
  for i = 1, N do
    for k, v in ipairs(a) do s = s + (v % 7) + (k % 3) end
    local h = {x = 1, y = 2, z = 3}
    for k, v in pairs(h) do s = s + v end
    for k, v in next, h do s = s + v end
  end
  return s
end

local function table_string()
  local t = {0}
  local f = 0
  for i = 1, N do
    table.insert(t, 2, i)
    if #t > 64 then table.remove(t) end
    local s = string.format("%s:%s:%.2f:%s", i, true, i * 0.5, tostring(i))
    f = f + #s + #string.sub(s, 1, 5) + (tonumber(string.sub(s, 1, 6)) or 0)
  end
  local sum = 0
  for i = 1, #t do sum = sum + t[i] end
  return #t, sum, f
end

local function closures_varargs()
  local sum = 0
  local function v(...)
    local n = select("#", ...)
    local r = 0
    for i = 1, n do r = r + (select(i, ...) or 0) end
    return r
  end
  local c = 0
  local function parent()
    return function(x) c = c + x; return c end
  end
  for i = 1, N do
    local f = function(x) return x * 3 end
    local g = parent()
    sum = sum + f(i) + g(2) + v(i, i + 1, i + 2)
  end
  return sum, c
end

local function metamethods()
  local MOD = 1000003
  local mt = {}
  mt.__add = function(a, b)
    if type(a) == "table" then a = a.v end
    if type(b) == "table" then b = b.v end
    return setmetatable({v = (a + b) % MOD}, mt)
  end
  mt.__mul = function(a, b)
    if type(a) == "table" then a = a.v end
    if type(b) == "table" then b = b.v end
    return setmetatable({v = (a * b) % MOD}, mt)
  end
  mt.__index = function(t, k) return rawget(t, "v") + k end
  local mt2 = {}
  mt2.__lt = function(a, b) return a.v < b.v end
  local acc = setmetatable({v = 1}, mt)
  local n = N < 2000 and N or 2000
  for i = 1, n do
    acc = acc * 2 + setmetatable({v = i}, mt)
    local _ = acc[3]
  end
  local x = setmetatable({v = 1}, mt2)
  local y = setmetatable({v = 2}, mt2)
  local lt = 0
  for i = 1, N do if x < y then lt = lt + 1 end end
  return acc.v, lt
end

local function coroutines()
  local c = 0
  local co = coroutine.wrap(function()
    for i = 1, N do coroutine.yield((i * 3) % 11) end
  end)
  for i = 1, N do c = c + co() end
  return c
end

local function ffi_loop()
  local ok, ffi = pcall(require, "ffi")
  if not ok then return 0 end
  local a = ffi.new("int[128]")
  for i = 0, 127 do a[i] = (i * 5) % 97 end
  local s = 0
  for r = 1, N do
    local r0 = 0
    for i = 0, 127 do r0 = r0 + a[i] end
    s = s + (r0 % 1009)
  end
  return s
end

local function fmod_loop()
  local s = 0
  for i = 1, N do s = s + math.fmod(i * 1.25, 3.5) + math.fmod(-i, 2) end
  return string.format("%.6f", s)
end

local a = pairs_ipairs()
local b1, b2, b3 = table_string()
local c1, c2 = closures_varargs()
local d1, d2 = metamethods()
local e = coroutines()
local f = ffi_loop()
local g = fmod_loop()
print("pairs_ipairs", a)
print("table_string", b1, b2, b3)
print("closures_varargs", c1, c2)
print("metamethods", tostring(d1), d2)
print("coroutines", e)
print("ffi_loop", f)
print("fmod_loop", g)
print("OK jit_hotpaths")
