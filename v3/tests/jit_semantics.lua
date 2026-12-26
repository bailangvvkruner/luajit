-- Semantics regression test for JIT fallback/NYI coverage changes.
-- Run with default JIT, -joff and the baseline interpreter; output must match.

local function assert_eq(a, b, what)
  if a ~= b then
    error(string.format("%s: got %s, expected %s", what or "value",
                        tostring(a), tostring(b)), 2)
  end
end

local function nan(x) return x ~= x end

-- 1. math.fmod recording (including special values and negatives).
local function fmod_case()
  assert_eq(math.fmod(-7, 3), -1, "fmod -7,3")
  assert_eq(math.fmod(7, -3), 1, "fmod 7,-3")
  assert(nan(math.fmod(1, 0)), "fmod div zero")
  assert(nan(math.fmod(0, 0)), "fmod 0/0")
  assert_eq(1 / math.fmod(-0.0, 1), -math.huge, "fmod -0 sign")
  local acc = 0
  for i = 1, 5000 do
    local a = (i * 37) % 211 - 105.5
    local b = (i % 17) + 1.25
    local q = a / b
    local t = q >= 0 and math.floor(q) or math.ceil(q)
    local want = a - t * b
    local got = math.fmod(a, b)
    if math.abs(got - want) > 1e-9 then
      error(string.format("fmod mismatch at %d: %.17g ~= %.17g", i, got, want))
    end
    acc = acc + got
  end
  return acc
end

-- 2. string.format("%s") for primitive values and __tostring mutation.
local function format_case()
  local vals = {0, -0.0, 1.5, 1/0, -1/0, 0/0, true, false, nil, 2^31-1}
  local out = {}
  for i, v in ipairs({0, -0.0, 1.5, 1/0, -1/0, 0/0, true, false, 2^31-1}) do
    out[#out+1] = string.format("%s|%s|%q|%s", v, v, v, v)
  end
  out[#out+1] = string.format("%s|%s|%q|%s", nil, nil, nil, nil)
  assert_eq(string.format("%s", true), "true", "format true")
  assert_eq(string.format("%s", false), "false", "format false")
  assert_eq(string.format("%s", nil), "nil", "format nil")
  local s = table.concat(out, ";")
  local before = string.format("%s|%s", 42, 3.5)
  debug.setmetatable(1, {__tostring = function() return "NUM" end})
  local mt = {}
  for i = 1, 1000 do mt[#mt+1] = string.format("%s|%s", i, i * 2.0) end
  debug.setmetatable(1, nil)
  local mutated = table.concat(mt, ";")
  assert(mutated:find("NUM") ~= nil, "primitive __tostring fallback")
  -- Mutating the metatable during a hot loop must exit the trace cleanly.
  local mut = {}
  for i = 1, 1000 do
    if i == 200 then
      debug.setmetatable(1, {__tostring = function() return "M" end})
    elseif i == 400 then
      debug.setmetatable(1, nil)
    end
    mut[#mut+1] = string.format("%s", i)
  end
  debug.setmetatable(1, nil)
  local ms = table.concat(mut, ",")
  assert(ms:find("M") ~= nil, "mid-loop __tostring mutation")
  return s, before, mutated, ms
end

-- 3. table.insert with explicit positions, aliasing/load forwarding and GC.
local function insert_case()
  local function dump(t)
    local a = {}
    for i = 1, #t do a[i] = tostring(t[i]) end
    return #t .. ":" .. table.concat(a, ",")
  end
  local t = {1, 2, 3}
  local out = {}
  local function rec(tag) out[#out+1] = tag .. "=" .. dump(t) end
  for i = 1, 300 do
    local old1 = t[1]
    table.insert(t, 1, "a" .. i); rec("L" .. i)
    assert_eq(t[2], old1, "insert shift old t[1]")
    table.insert(t, 4, "b" .. i); rec("M" .. i)
    table.insert(t, #t + 1, "c" .. i); rec("R" .. i)
    table.insert(t, 3.7, "d" .. i); rec("F" .. i)
    table.insert(t, "2", "e" .. i); rec("S" .. i)
    table.insert(t, 1000, "z" .. i); rec("Z" .. i)
    t[1000] = nil
    table.insert(t, -1, "neg" .. i); rec("N" .. i)
    t[-1] = nil
    table.insert(t, 1, nil); rec("nil" .. i)
    collectgarbage("step")
    if #t > 12 then while #t > 4 do table.remove(t) end end
  end
  local ok1 = pcall(table.insert, t)
  local ok2 = pcall(table.insert, t, 1, 2, 3)
  assert(not ok1 and not ok2, "table.insert arg count errors")
  return #out, table.concat(out, "|")
end

-- 4. Closure creation (FNEW), inherited/local upvalues, UCLO and GC.
local function closure_case()
  local function zero(n)
    local s, last, same = 0, nil, 0
    for i = 1, n do
      local f = function(x) return x * 2 + 1 end
      if f == last then same = same + 1 end
      last = f
      s = s + f(i)
    end
    return s, same
  end
  local function inherited(n)
    local c = 0
    local function parent()
      return function(x) c = c + x; return c end
    end
    local sum = 0
    for i = 1, n do
      local f = parent()
      sum = sum + f(1)
    end
    return c, sum
  end
  local function localup(n)
    local a = 10
    local function parent()
      local b = 20
      return function(x) return a + b + x end
    end
    local s = 0
    for i = 1, n do local f = parent(); s = s + f(i) end
    return s
  end
  local function escaped(n)
    local t = {}
    for i = 1, n do t[i] = function() return i end end
    local s = 0
    for i = 1, n do s = s + t[i]() end
    for i = 1, n, 13 do collectgarbage("step") end
    return s
  end
  local function envfn(n)
    local function parent() return function() return X end end
    setfenv(parent, {X = 7})
    local s = 0
    for i = 1, n do s = s + parent()() end
    setfenv(parent, {X = 9})
    for i = 1, n do s = s + parent()() end
    return s
  end
  local function openuv(n, k)
    local x = 0
    local function get() return x end
    local s = 0
    for i = 1, n do
      x = x + i
      s = s + get()
      if k and i == k then break end
    end
    return s, x, get
  end
  assert_eq(zero(1000), 1002000, "zero closure sum")
  local same = select(2, zero(1000))
  assert_eq(same, 0, "fresh closures differ")
  local ih_c, ih_sum = inherited(1000)
  assert_eq(ih_c, 1000, "inherited upvalue c")
  assert_eq(ih_sum, 500500, "inherited upvalue sum")
  assert_eq(localup(1000), 530500, "local upvalue fallback")
  assert_eq(escaped(1000), 500500, "escaped closure array")
  assert_eq(envfn(1000), 16000, "setfenv closure env")
  local s1, x1, g1 = openuv(100, 2)
  local s2, x2, g2 = openuv(100, nil)
  assert_eq(s1, 4, "openuv break sum")
  assert_eq(x1, 3, "openuv break x")
  assert_eq(g1(), 3, "openuv break closure")
  assert_eq(s2, 171700, "openuv full sum")
  assert_eq(g2(), 5050, "openuv full closure")
  return zero(100), inherited(100), localup(100), escaped(100), envfn(100)
end

-- 5. Generic iteration, string/table builtins, metamethods, varargs, coroutines, FFI.
local function hotpaths_case()
  local t = {}
  for i = 1, 500 do t[i] = i end
  local sum = 0
  for i, v in ipairs(t) do sum = sum + i * v end
  local h = {a = 1, b = 2, c = 3, d = 4}
  for k, v in pairs(h) do sum = sum + v end
  for k, v in next, h do sum = sum + v end
  local ins = {0}
  for i = 1, 300 do table.insert(ins, 2, i) end
  assert_eq(#ins, 301, "insert length")
  assert_eq(ins[1], 0, "insert front")
  assert_eq(ins[2], 300, "insert top")
  assert_eq(ins[301], 1, "insert end")
  local fs = 0
  for i = 1, 2000 do
    local s = string.format("%s:%s:%.2f", i, i * 0.5, i)
    fs = fs + #s + #string.sub(s, 2, 7) + (tonumber(string.sub(s, 1, 3)) or 0)
  end
  -- metamethod arithmetic in a hot loop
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
  local acc = setmetatable({v = 1}, mt)
  for i = 1, 2000 do acc = acc * 2 + setmetatable({v = i}, mt) end
  local ref = 1
  for i = 1, 2000 do ref = (ref * 2 + i) % MOD end
  assert_eq(acc.v, ref, "metamethod loop")
  local function vsum(...)
    local n = select("#", ...)
    local s = 0
    for i = 1, n do s = s + (select(i, ...) or 0) end
    return s, n
  end
  local vs = 0
  for i = 1, 2000 do local s = vsum(i, i + 1, i + 2); vs = vs + s end
  assert_eq(vs, 6000 * 2001 / 2 + 2000 * 3, "vararg hot loop")
  -- coroutine hot loop (exercises coroutine yield/resume stitching)
  local co = coroutine.wrap(function()
    for i = 1, 2000 do coroutine.yield(i) end
  end)
  local cs = 0
  for i = 1, 2000 do cs = cs + co() end
  assert_eq(cs, 2000 * 2001 / 2, "coroutine hot loop")
  -- small FFI hot loop if available
  local ffi_ok, ffi = pcall(require, "ffi")
  local ffi_sum = 0
  if ffi_ok then
    local a = ffi.new("int[256]")
    for i = 0, 255 do a[i] = i end
    for r = 1, 100 do
      local s = 0
      for i = 0, 255 do s = s + a[i] end
      ffi_sum = ffi_sum + s
    end
    assert_eq(ffi_sum, 100 * 255 * 256 / 2, "ffi small loop")
  end
  return sum, fs, vs, cs, ffi_sum
end

local fmod_r = fmod_case()
local fmt_s, fmt_before, fmt_mut, fmt_dyn = format_case()
local ins_n, ins_s = insert_case()
local c1, c2, c3, c4, c5 = closure_case()
local h1, h2, h3, h4, h5 = hotpaths_case()
print("fmod", string.format("%.12g", fmod_r))
print("format", #fmt_s, #fmt_before, #fmt_mut, #fmt_dyn)
print("insert", ins_n, #ins_s)
print("closure", c1, c2, c3, c4, c5)
print("hotpaths", h1, h2, h3, h4, h5)
print("OK jit_semantics")
