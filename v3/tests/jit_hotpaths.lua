-- Deterministic hot-path workload covering generic iteration, table/string
-- builtins, metamethods, closures/varargs/coroutines and small FFI loops.
-- Optional arg[1] sets the iteration scale (default 10000).
-- Every workload is checked against fixed default-N values and independent
-- closed-form/arithmetic oracles before the OK marker is printed; default and
-- -joff modes print identical output.

local DEFAULT_N = 10000
local N = tonumber(arg and arg[1]) or DEFAULT_N
assert(N >= 0 and N == math.floor(N),
       "jit_hotpaths: N must be a non-negative integer")

local function assert_eq(got, want, what)
  if got ~= want then
    error(string.format("%s: got %s, expected %s", what or "value",
                        tostring(got), tostring(want)), 2)
  end
end

local function digits10(n)
  local d = 0
  repeat
    d = d + 1
    n = math.floor(n / 10)
  until n == 0
  return d
end

-- Independent oracle for table_string(): final table shape after insert/remove
-- and exact formatted-string length/prefix contribution per iteration.
local function table_string_oracle(n)
  local tlen, tsum
  if n <= 63 then
    tlen = n + 1
    tsum = n * (n + 1) / 2
  else
    tlen = 64
    tsum = 63 * (n - 31)
  end
  local f = 0
  for i = 1, n do
    local d = digits10(i)
    local df = digits10(math.floor(i / 2))
    local len_s = 2 * d + df + 10
    local prefix = 0
    if d >= 6 then
      local p = 1
      for _ = 1, d - 6 do p = p * 10 end
      prefix = math.floor(i / p)
    end
    f = f + len_s + 5 + prefix
  end
  return tlen, tsum, f
end

-- Independent recurrence oracle for the metamethod accumulator (cap 2000).
local function metamethod_oracle(n)
  local MOD = 1000003
  local v = 1
  local steps = n < 2000 and n or 2000
  for i = 1, steps do
    v = (v * 2 + i) % MOD
  end
  return v
end

-- Independent period-11 closed form for sum((3*i) % 11), i=1..n.
local function coroutine_oracle(n)
  local q = math.floor(n / 11)
  local r = n % 11
  local s = q * 55
  for i = 1, r do s = s + (i * 3) % 11 end
  return s
end

-- Independent exact quarter-unit oracle for fmod_loop(): period 14;
-- math.fmod(i*1.25, 3.5) = ((5*i) % 14)/4 and math.fmod(-i, 2) = -1 on odd i.
local function fmod_oracle(n)
  local q = math.floor(n / 14)
  local r = n % 14
  local quarters = q * 63
  for i = 1, r do
    quarters = quarters + (5 * i) % 14
    if i % 2 == 1 then quarters = quarters - 4 end
  end
  return quarters / 4
end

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
  if not ok or type(ffi) ~= "table" then
    return 0, false
  end
  local a = ffi.new("int[128]")
  for i = 0, 127 do a[i] = (i * 5) % 97 end
  local s = 0
  for r = 1, N do
    local r0 = 0
    for i = 0, 127 do r0 = r0 + a[i] end
    s = s + (r0 % 1009)
  end
  return s, true
end

local function fmod_loop()
  local s = 0
  for i = 1, N do s = s + math.fmod(i * 1.25, 3.5) + math.fmod(-i, 2) end
  return string.format("%.6f", s)
end

local a = pairs_ipairs()
assert_eq(a, N * 4015, "pairs_ipairs oracle")
if N == DEFAULT_N then
  assert_eq(a, 40150000, "pairs_ipairs default value")
end

local b1, b2, b3 = table_string()
local tb1, tb2, tb3 = table_string_oracle(N)
assert_eq(b1, tb1, "table_string length oracle")
assert_eq(b2, tb2, "table_string sum oracle")
assert_eq(b3, tb3, "table_string f oracle")
if N == DEFAULT_N then
  assert_eq(b1, 64, "table_string default length")
  assert_eq(b2, 628047, "table_string default sum")
  assert_eq(b3, 265571, "table_string default f")
end

local c1, c2 = closures_varargs()
assert_eq(c1, 4 * N * N + 7 * N, "closures_varargs sum oracle")
assert_eq(c2, 2 * N, "closures_varargs c oracle")
if N == DEFAULT_N then
  assert_eq(c1, 400070000, "closures_varargs default sum")
  assert_eq(c2, 20000, "closures_varargs default c")
end

local d1, d2 = metamethods()
assert_eq(d1, metamethod_oracle(N), "metamethods acc oracle")
assert_eq(d2, N, "metamethods lt oracle")
if N == DEFAULT_N then
  assert_eq(d1, 663121, "metamethods default acc")
  assert_eq(d2, 10000, "metamethods default lt")
end

local e = coroutines()
assert_eq(e, coroutine_oracle(N), "coroutines oracle")
if N == DEFAULT_N then
  assert_eq(e, 49998, "coroutines default value")
end

local f, ffi_present = ffi_loop()
if ffi_present then
  assert_eq(f, N * 869, "ffi_loop oracle")
  if N == DEFAULT_N then
    assert_eq(f, 8690000, "ffi_loop default value")
  end
else
  -- Explicit FFI-unavailable skip branch: fallback must be deterministic 0
  -- and printed output keeps the same stable "ffi_loop <value>" shape.
  assert_eq(f, 0, "ffi_loop fallback value")
end

local g = fmod_loop()
assert_eq(g, string.format("%.6f", fmod_oracle(N)), "fmod_loop oracle")
if N == DEFAULT_N then
  assert_eq(g, "11249.000000", "fmod_loop default value")
end

print("pairs_ipairs", a)
print("table_string", b1, b2, b3)
print("closures_varargs", c1, c2)
print("metamethods", tostring(d1), d2)
print("coroutines", e)
print("ffi_loop", f)
print("fmod_loop", g)
print("OK jit_hotpaths")
