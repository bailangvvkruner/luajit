-- CTFE prototype core tests (#1092).
-- Run from the repository root with default JIT and -joff:
--   luajit test/v3/ctfe_core.lua
--   luajit -joff test/v3/ctfe_core.lua

local ctfe = dofile("v3/ctfe/ctfe.lua")

local function eq(a, b, msg)
  if a ~= b then
    error((msg or "mismatch") .. ": got " .. tostring(a) ..
          ", expected " .. tostring(b), 2)
  end
end

local function assert_err(fn, needle, msg)
  local ok, err = pcall(fn)
  if ok then
    error((msg or "expected error") .. ": call unexpectedly succeeded", 2)
  end
  if needle then
    local s = tostring(err)
    if not s:find(needle, 1, true) then
      error((msg or "error text mismatch") .. ": [" .. s ..
            "] does not contain [" .. tostring(needle) .. "]", 2)
    end
  end
  return err
end

local function assert_limit(fn, needle, msg)
  local err = assert_err(fn, nil, msg)
  local s = tostring(err)
  if s:sub(1, 20) ~= "ctfe: limit exceeded" then
    error((msg or "expected limit error") .. ": got [" .. s .. "]", 2)
  end
  if needle and not s:find(needle, 1, true) then
    error((msg or "limit text mismatch") .. ": [" .. s ..
          "] does not contain [" .. tostring(needle) .. "]", 2)
  end
  return err
end

-- Numeric equality that treats NaN == NaN and distinguishes signed zero.
local function eqnum(a, b)
  if type(a) ~= "number" or type(b) ~= "number" then return a == b end
  if a ~= a and b ~= b then return true end
  if a == 0 and b == 0 then return (1 / a < 0) == (1 / b < 0) end
  return a == b
end

local function host_eval(src)
  local f = assert(loadstring("return " .. src))
  return f()
end

---------------------------------------------------------------------------
-- 1. Arithmetic, comparisons, logic, v3 syntax / bitwise operators
---------------------------------------------------------------------------
do
  eq(ctfe.eval("1 + 2 * 3"), 7)
  eq(ctfe.eval("(1 + 2) * 3"), 9)
  eq(ctfe.eval("2 ^ 3 ^ 2"), 512)
  eq(ctfe.eval("10 / 4"), 2.5)
  eq(ctfe.eval("10 % 3"), 1)
  eq(ctfe.eval("-7 % 3"), 2)
  eq(ctfe.eval("7 // 2"), 3)
  eq(ctfe.eval("-7 // 2"), -4)
  local p = ctfe.eval_pack("return 2 < 3, 3 <= 3, 2 > 3, 3 >= 4, 1 == 1, 1 ~= 2")
  eq(p.n, 6)
  eq(p[1], true); eq(p[2], true); eq(p[3], false)
  eq(p[4], false); eq(p[5], true); eq(p[6], true)

  -- Short-circuiting must not evaluate rejected globals on the dead branch.
  eq(ctfe.eval("false and io.open('x')"), false)
  eq(ctfe.eval("true or os.execute('true')"), true)
  eq(ctfe.eval("nil or 42"), 42)
  eq(ctfe.eval("1 and 2 and 3"), 3)

  -- v3 native bitwise operators.
  eq(ctfe.eval("(7 // 2) + (5 & 3) + (1 << 4) + (8 ~>> 1)"), 24)
  eq(ctfe.eval("5 | 2"), 7)
  eq(ctfe.eval("5 ~ 3"), 6)
  eq(ctfe.eval("~0"), -1)
  eq(ctfe.eval("-3 ~>> 1"), -2)
  local b1, b2 = ctfe.eval("return 1 << 31, 1 << 32")
  eq(b1, host_eval("1 << 31"))
  eq(b2, 1)

  -- v3 compound assignment, const, short function, named vararg.
  eq(ctfe.eval("local a=7; a //= 2; return a", { mode = "chunk" }), 3)
  eq(ctfe.eval("local a=3; a &= 2; return a", { mode = "chunk" }), 2)
  eq(ctfe.eval("local a=1; a |= 2; return a", { mode = "chunk" }), 3)
  eq(ctfe.eval("local a=3; a ~= 2; return a", { mode = "chunk" }), 1)
  eq(ctfe.eval("local a=3; a <<= 2; return a", { mode = "chunk" }), 12)
  eq(ctfe.eval("local a=8; a >>= 1; return a", { mode = "chunk" }), 4)
  eq(ctfe.eval("local a=-3; a ~>>= 1; return a", { mode = "chunk" }), -2)
  eq(ctfe.eval("local s='a'; s ..= 'b'; return s", { mode = "chunk" }), "ab")
  eq(ctfe.eval("const k = 5; return k * 2", { mode = "chunk" }), 10)
  eq(ctfe.eval("local f = |x| -> x + 1; return f(4)"), 5)
  local np = ctfe.eval_pack([=[
    local function f(a, ...va)
      return a, va.n, va[1], va[2], select("#", ...)
    end
    return f(10, 20, nil, 30)
  ]=], { mode = "chunk" })
  eq(np[1], 10); eq(np[2], 3); eq(np[3], 20); eq(np[4], nil); eq(np[5], 3)

  -- Standard vararg, multi-return, select/unpack.
  local p2 = ctfe.eval_pack([=[
    local function f(a, ...)
      return a, select("#", ...), ...
    end
    return f(1, "x", nil, 3)
  ]=])
  eq(p2.n, 5); eq(p2[1], 1); eq(p2[2], 3)
  eq(p2[3], "x"); eq(p2[4], nil); eq(p2[5], 3)
  eq(ctfe.eval("return table.unpack({7, 8, 9})") ~= nil, true)
  local up = ctfe.eval_pack("return table.unpack({7, 8, 9})")
  eq(up.n, 3); eq(up[1], 7); eq(up[2], 8); eq(up[3], 9)
end

---------------------------------------------------------------------------
-- 2. Strings, tables, base subset
---------------------------------------------------------------------------
do
  eq(ctfe.eval([=[ "ab" .. "cd" ]=]), "abcd")
  eq(ctfe.eval([=[ #"hello" ]=]), 5)
  eq(ctfe.eval([=[ string.len("hello") ]=]), 5)
  eq(ctfe.eval([=[ string.sub("abcdef", 2, 4) ]=]), "bcd")
  eq(ctfe.eval([=[ string.upper("aBc") .. string.lower("XyZ") ]=]), "ABCxyz")
  eq(ctfe.eval([=[ string.reverse("abc") ]=]), "cba")
  eq(ctfe.eval([=[ string.rep("ab", 3) ]=]), "ababab")
  eq(ctfe.eval([=[ ("AbC"):lower() ]=]), "abc")
  eq(ctfe.eval([=[ ("abc"):upper() ]=]), "ABC")
  eq(ctfe.eval([=[ string.byte("A") ]=]), 65)
  eq(ctfe.eval([=[ string.char(65, 66) ]=]), "AB")
  eq(ctfe.eval([=[ string.find("hello world", "wor", 1, true) ]=]), 7)
  eq(ctfe.eval([=[ string.match("x=42", "(%a+)=(%d+)") ]=]), "x")
  local m = ctfe.eval_pack([=[ string.match("x=42", "(%a+)=(%d+)") ]=])
  eq(m.n, 2); eq(m[1], "x"); eq(m[2], "42")
  eq(ctfe.eval([=[ string.gsub("a1b2", "%d", "#") ]=]), "a#b#")
  eq(ctfe.eval([=[ select(2, string.gsub("a1b2", "%d", "#")) ]=]), 2)
  eq(ctfe.eval([=[ string.format("%s:%d:%.2f", "x", 7, 1.5) ]=]), "x:7:1.50")
  eq(ctfe.eval([=[
    local out = {}
    for w in string.gmatch("a1b2c3", "%a") do out[#out + 1] = w end
    return table.concat(out, ",")
  ]=], { mode = "chunk" }), "a,b,c")
  eq(ctfe.eval([=[
    local out = {}
    for w in string.gfind("x-y", "%a") do out[#out + 1] = w end
    return table.concat(out, "")
  ]=], { mode = "chunk" }), "xy")

  -- base helpers.
  eq(ctfe.eval("type({})"), "table")
  eq(ctfe.eval("type(nil)"), "nil")
  eq(ctfe.eval("tostring(12) .. tostring(true) .. tostring(nil)"), "12truenil")
  eq(ctfe.eval("tonumber('0x10')"), 16)
  eq(ctfe.eval("tonumber('101', 2)"), 5)
  eq(ctfe.eval("tonumber('not-a-number')"), nil)
  local ap = ctfe.eval_pack("return assert(1, 2, 3)")
  eq(ap.n, 3); eq(ap[1], 1); eq(ap[2], 2); eq(ap[3], 3)
  local unp = ctfe.eval_pack("return unpack({1, 2, 3})")
  eq(unp.n, 3); eq(unp[1], 1); eq(unp[2], 2); eq(unp[3], 3)
  local unpn = ctfe.eval_pack("return unpack({1, nil, 3}, 1, 3)")
  eq(unpn.n, 3); eq(unpn[1], 1); eq(unpn[2], nil); eq(unpn[3], 3)

  -- pairs/ipairs/next/rawget/rawset/rawequal.
  eq(ctfe.eval([=[
    local t = {a = 1, b = 2}
    local s = 0
    for k, v in pairs(t) do s = s + v end
    return s
  ]=], { mode = "chunk" }), 3)
  eq(ctfe.eval([=[
    local s = 0
    for i, v in ipairs({10, 20, 30}) do s = s + i * v end
    return s
  ]=], { mode = "chunk" }), 140)
  eq(ctfe.eval([=[
    local t = {}
    rawset(t, "x", 5)
    return rawget(t, "x"), rawequal(t, t), rawequal({}, {})
  ]=], { mode = "chunk" }), 5)

  -- table subset.
  eq(ctfe.eval("local t={3,1,2}; table.sort(t); return table.concat(t, ',')", { mode = "chunk" }), "1,2,3")
  eq(ctfe.eval("local t={1,2}; table.insert(t, 3); table.insert(t, 1, 0); table.remove(t, 2); return table.concat(t, ',')", { mode = "chunk" }), "0,2,3")
  eq(ctfe.eval("table.maxn({[1]=1, [10]=2})"), 10)
  eq(ctfe.eval("local t={4,5}; return #t, table.getn(t)"), 2)

  -- tostring on aggregate values is intentionally rejected (address is not
  -- deterministic).
  assert_err(function() return ctfe.eval("tostring({})") end, "not deterministic")
end

---------------------------------------------------------------------------
-- 3. Control flow, functions, closures, loops
---------------------------------------------------------------------------
do
  eq(ctfe.eval([=[
    local x = 0
    if x == 0 then x = 1 elseif x == 1 then x = 2 else x = 3 end
    return x
  ]=], { mode = "chunk" }), 1)
  eq(ctfe.eval([=[
    local s = 0
    local i = 1
    while i <= 10 do s = s + i; i = i + 1 end
    repeat s = s + 1 until s >= 60
    for j = 10, 1, -2 do s = s + j end
    return s
  ]=], { mode = "chunk" }), 55 + 5 + (10 + 8 + 6 + 4 + 2))
  eq(ctfe.eval([=[
    local s = 0
    for i = 1, 100 do
      if i > 5 then break end
      s = s + i
    end
    return s
  ]=], { mode = "chunk" }), 15)
  eq(ctfe.eval([=[
    local function fib(n)
      if n < 2 then return n end
      return fib(n - 1) + fib(n - 2)
    end
    return fib(12)
  ]=], { mode = "chunk" }), 144)
  eq(ctfe.eval([=[
    local function mk(acc)
      return function(x)
        acc = acc + x
        return acc
      end
    end
    local add = mk(10)
    return add(2) + add(3)
  ]=], { mode = "chunk" }), 27)
  eq(ctfe.eval([=[
    local function mod(a, b) return a, b, a % b end
    local a, b, r = mod(17, 5)
    return a * 100 + b * 10 + r
  ]=], { mode = "chunk" }), 1752)
  eq(ctfe.eval([=[
    local t = { n = 5 }
    function t:add(x) self.n = self.n + x; return self.n end
    return t:add(3)
  ]=], { mode = "chunk" }), 8)
  eq(ctfe.eval([=[
    local t = {}
    for i = 1, 5 do t[i] = i * i end
    return #t, t[3], t[5]
  ]=], { mode = "chunk" }), 5)
  eq(ctfe.eval("local p = {x = 1}; local q = p; q.x = 9; return p.x", { mode = "chunk" }), 9)
end

---------------------------------------------------------------------------
-- 4. Side-effect / host-access rejection and purity check
---------------------------------------------------------------------------
do
  local forbidden = {
    { "io.open('/tmp/never', 'w')", "io" },
    { "return io.stdout", "io" },
    { "os.execute('true')", "os" },
    { "return os.time()", "os" },
    { "return os.exit(0)", "os" },
    { "debug.getinfo(1)", "debug" },
    { "return debug.traceback()", "debug" },
    { "return ffi.new('int', 1)", "ffi" },
    { "require('ffi')", "require" },
    { "return package.loaded", "package" },
    { "dofile('x.lua')", "dofile" },
    { "loadfile('x.lua')", "loadfile" },
    { "loadstring('return 1')", "loadstring" },
    { "load('return 1')", "load" },
    { "collectgarbage('collect')", "collectgarbage" },
    { "return gcinfo()", "gcinfo" },
    { "return coroutine.create(function() end)", "coroutine" },
    { "return jit.status()", "jit" },
    { "return bit.band(3, 1)", "bit" },
    { "setmetatable({}, {})", "setmetatable" },
    { "return getmetatable('')", "getmetatable" },
    { "return getfenv(1)", "getfenv" },
    { "setfenv(1, {})", "setfenv" },
    { "return newproxy()", "newproxy" },
    { "print('side effect')", "print" },
    { "return _G", "_G" },
    { "x = 1", "global assignment" },
    { "string.dump(function() end)", "dump" },
    { "math.random()", "random" },
    { "math.randomseed(1)", "randomseed" },
  }
  for i = 1, #forbidden do
    local src, needle = forbidden[i][1], forbidden[i][2]
    local ok, err = pcall(ctfe.eval, src)
    if ok then error("forbidden source succeeded: " .. src) end
    if not tostring(err):find(needle, 1, true) then
      error("forbidden error missing '" .. needle .. "' for " .. src ..
            ": " .. tostring(err))
    end
    local pure, why = ctfe.is_pure(src)
    eq(pure, false, "is_pure must reject: " .. src)
    eq(type(why), "string")
  end
  eq(ctfe.eval("return string.dump == nil"), true)
  -- String method lookup is redirected to the sandbox string table, so the
  -- host string metatable (and its dump) is not reachable via `("x").dump`.
  assert_err(function()
    return ctfe.eval([=[ return ("x").dump(function() end) ]=])
  end, "dump")

  -- Guest pcall can catch ordinary sandbox errors but cannot perform the
  -- side effect.
  local seen_ok, seen_err = ctfe.eval([=[
    local ok, err = pcall(function()
      return io.open("/tmp/never_created_by_ctfe", "w")
    end)
    return ok, type(err)
  ]=], { mode = "chunk" })
  eq(seen_ok, false)
  eq(seen_err, "string")

  -- Host globals and environment are untouched.
  _G.__ctfe_sentinel = 123
  eq(ctfe.eval("return 1"), 1)
  eq(_G.__ctfe_sentinel, 123)
  _G.__ctfe_sentinel = nil

  -- Each evaluation gets a fresh local sandbox; mutating library tables in
  -- one eval does not leak to the next.
  eq(ctfe.eval([=[
    math.ctfe_mut = 7
    string.rep = function() return "mutated" end
    return math.ctfe_mut
  ]=], { mode = "chunk" }), 7)
  eq(ctfe.eval([=[ return math.ctfe_mut == nil, string.rep("x", 2) ]=]), true)

  -- is_pure positive cases and non-serializable results.
  eq(ctfe.is_pure("1 + 2"), true)
  eq(ctfe.is_pure("local x = 3; return x * 4", { mode = "chunk" }), true)
  local pfalse, preason = ctfe.is_pure("return function() return 1 end", { mode = "chunk" })
  eq(pfalse, false)
  eq(type(preason), "string")
end

---------------------------------------------------------------------------
-- 5. Resource / recursion / allocation / output limits
---------------------------------------------------------------------------
do
  assert_limit(function()
    return ctfe.eval("local s=0; for i=1,100000 do s=s+i end; return s",
                     { max_steps = 1000 })
  end, "step limit", "step budget")

  -- Limits are catchable by the host pcall wrapper.
  local ok, err = pcall(ctfe.eval, "1 + 1", { max_steps = 100 })
  eq(ok, true); eq(err, 2)

  assert_limit(function()
    return ctfe.eval("while true do end",
                     { max_steps = false, max_time = 0.02 })
  end, "time limit", "wall/CPU timeout")

  -- Guest pcall must not be able to swallow a resource limit and continue.
  assert_limit(function()
    return ctfe.eval("while true do pcall(function() while true do end end) end",
                     { max_steps = 1000 })
  end, "step limit", "guest pcall cannot catch step limit")
  assert_limit(function()
    return ctfe.eval("local ok = pcall(function() while true do end end); return ok",
                     { max_steps = 1000 })
  end, "step limit", "guest pcall cannot escape step limit")

  assert_limit(function()
    return ctfe.eval([=[
      local function f(n)
        if n <= 0 then return 0 end
        return 1 + f(n - 1)
      end
      return f(200)
    ]=], { mode = "chunk", max_depth = 8 })
  end, "recursion depth", "recursion limit")

  -- Named-vararg source uses the count-hook recursion path (see module note).
  assert_limit(function()
    return ctfe.eval([=[
      local function f(n, ...va)
        if n <= 0 then return 0 end
        return 1 + f(n - 1, ...)
      end
      return f(200, 1)
    ]=], { mode = "chunk", max_depth = 8 })
  end, "recursion depth", "named vararg recursion limit")

  eq(ctfe.eval([=[
    local function f(n)
      if n <= 0 then return 0 end
      return 1 + f(n - 1)
    end
    return f(10)
  ]=], { mode = "chunk", max_depth = 16 }), 10)
  eq(ctfe.eval([=[
    local function f(n, ...va)
      if n <= 0 then return va.n end
      return f(n - 1, ...)
    end
    return f(50, "a", "b")
  ]=], { mode = "chunk", max_depth = 8, max_steps = 10000 }), 2)

  assert_limit(function()
    return ctfe.eval([=[
      local t = {}
      for i = 1, 100000 do
        t[i] = { i, string.rep("x", 80) }
      end
      return #t
    ]=], { mode = "chunk", max_mem = 16384 })
  end, "memory limit", "allocation limit")

  assert_limit(function()
    return ctfe.eval("string.rep('x', 10000)", { max_string = 100 })
  end, "string limit", "string.rep limit")
  assert_limit(function()
    return ctfe.eval([=[ string.format('%s%s', string.rep('x', 60), string.rep('x', 60)) ]=],
                     { max_string = 100 })
  end, "string limit", "string.format output limit")
  assert_limit(function()
    return ctfe.eval([=[
      local s = ""
      for i = 1, 50 do s = s .. "abc" end
      return s
    ]=], { mode = "chunk", max_string = 100 })
  end, "string limit", "guest concat result string limit")

  assert_limit(function()
    return ctfe.eval("string.rep('x', 100)", { max_output = 20 })
  end, "output limit", "output serialization limit")

  assert_limit(function()
    return ctfe.eval("return 1", { max_source = 3 })
  end, "source limit", "source size limit")

  assert_limit(function()
    return ctfe.eval("return unpack({1, 2, 3, 4})", { max_values = 2 })
  end, "result count", "result value count limit")

  -- Limit failures must clean up host hooks, allocator limit and the host
  -- string metatable.
  local env_before = {}
  local h0, m0, c0 = debug.gethook()
  local lim0 = nil
  do
    local ok, v = pcall(collectgarbage, "getallocatorlimit")
    if ok and type(v) == "number" then lim0 = v end
  end
  assert_limit(function()
    return ctfe.eval("while true do end", { max_steps = 500 })
  end, "step limit")
  local h1, m1, c1 = debug.gethook()
  eq(h1, h0); eq(m1, m0); eq(c1, c0)
  if lim0 ~= nil then
    local ok, now = pcall(collectgarbage, "getallocatorlimit")
    assert(ok)
    eq(now, lim0, "host allocator limit restored")
  end
  eq(("AbC"):lower(), "abc")
  eq(type(string.dump), "function")
end

---------------------------------------------------------------------------
-- 6. Error propagation and syntax/runtime error handling
---------------------------------------------------------------------------
do
  assert_err(function() return ctfe.eval("error('boom')") end, "boom")
  local ok, err = ctfe.eval([=[
    local p, e = pcall(function() error("inner-boom") end)
    return p, e
  ]=], { mode = "chunk" })
  eq(ok, false)
  assert(type(err) == "string" and err:find("inner-boom", 1, true))

  local xp, xv = ctfe.eval([=[
    local p, v = xpcall(function() error("x") end,
      function(e) return "handled:" .. tostring(e) end)
    return p, v
  ]=], { mode = "chunk" })
  eq(xp, false)
  eq(xv, "handled:x")

  local eok, et = ctfe.eval([=[
    local p, e = pcall(function() error({ code = 7 }) end)
    return p, e
  ]=], { mode = "chunk" })
  eq(eok, false)
  eq(type(et), "table")
  eq(et.code, 7)

  assert_err(function() return ctfe.eval("assert(false, 'custom-assert')") end, "custom-assert")
  assert_err(function() return ctfe.eval("local x =", { mode = "chunk" }) end, "compile error")
  assert_err(function() return ctfe.eval("return nil + 1", { mode = "chunk" }) end, "arithmetic")
  assert_err(function() return ctfe.eval("local t = nil; return t.x", { mode = "chunk" }) end, "index")
  assert_err(function() return ctfe.eval("tostring({})") end, "not deterministic")
  assert_err(function() return ctfe.eval("require('nope')") end, "require")

  -- Unserializable result shapes are rejected with explicit diagnostics.
  assert_err(function()
    return ctfe.eval("return function() return 1 end", { mode = "chunk" })
  end, "unsupported type function")
  assert_err(function()
    return ctfe.eval([=[
      local t = {}
      t.self = t
      return t
    ]=], { mode = "chunk" })
  end, "cyclic")
  assert_err(function()
    return ctfe.eval([=[
      local k = {}
      local t = {}
      t[k] = 1
      return t
    ]=], { mode = "chunk" })
  end, "table key")
end

---------------------------------------------------------------------------
-- 7. NaN / floating point / integer boundary behavior (v3 host semantics)
---------------------------------------------------------------------------
do
  local nan = ctfe.eval("0/0")
  assert(nan ~= nan)
  local nan2 = ctfe.eval("math.sqrt(-1)")
  assert(nan2 ~= nan2)
  eq(ctfe.eval("1/0"), math.huge)
  eq(ctfe.eval("-1/0"), -math.huge)
  eq(ctfe.eval("math.huge == 1/0"), true)
  eq(ctfe.eval("math.huge * 0 ~= math.huge * 0"), true)
  eq(ctfe.eval("math.huge > 1e308"), true)
  eq(ctfe.eval("-math.huge < -1e308"), true)
  local negzero = ctfe.eval("-0.0")
  assert(negzero == 0 and 1 / negzero < 0)

  local expr_list = {
    "0", "-0.0", "1", "-1", "0.1", "0.1 + 0.2", "1/3", "math.pi",
    "2^53", "2^53 + 1", "2^63", "1e-308", "1e308", "1e308 * 10",
    "0/0", "1/0", "-1/0",
    "7 // 2", "-7 // 2", "7 % 3", "-7 % 3",
    "5 & 3", "5 | 2", "5 ~ 3", "~0", "1 << 31", "1 << 32",
    "8 >> 1", "-8 >> 1", "8 ~>> 1", "-8 ~>> 1",
    "math.abs(-3)", "math.floor(-1.5)", "math.ceil(-1.5)",
    "math.fmod(-7, 3)", "math.min(3, 1, 2)", "math.max(3, 1, 2)",
    "math.sqrt(16)", "math.pow(2, 10)", "math.ldexp(1, 10)",
  }
  for i = 1, #expr_list do
    local e = expr_list[i]
    local a = ctfe.eval(e)
    local b = host_eval(e)
    assert(eqnum(a, b), "boundary mismatch for " .. e ..
           ": ctfe=" .. tostring(a) .. " host=" .. tostring(b))
  end

  -- Multiple-return math helpers preserve all values.
  local mf = ctfe.eval_pack("math.modf(3.25)")
  local hf = (function()
    local f = assert(loadstring("return math.modf(3.25)"))
    local a, b = f()
    return { a, b }
  end)()
  eq(mf.n, 2); assert(eqnum(mf[1], hf[1]) and eqnum(mf[2], hf[2]))
  local fr = ctfe.eval_pack("math.frexp(8)")
  eq(fr.n, 2); eq(fr[1], 0.5); eq(fr[2], 4)

  -- Serializer round-trips special numbers and binary strings.
  local specials = { "0/0", "1/0", "-1/0", "-0.0", "math.pi", "2^53",
                     "0.1 + 0.2", "9223372036854775807" }
  for i = 1, #specials do
    local v = ctfe.eval(specials[i])
    local lit = ctfe.serialize(v)
    local v2 = ctfe.eval("return " .. lit)
    assert(eqnum(v, v2), "serialize roundtrip failed for " .. specials[i] ..
           " lit=" .. lit)
  end
  local bin = "a\"b\\c\n\r\t\0\127\255xyz"
  local blit = ctfe.serialize(bin)
  eq(ctfe.eval("return " .. blit), bin)
end

---------------------------------------------------------------------------
-- 8. Deterministic serialization, folding, cache, determinism
---------------------------------------------------------------------------
do
  eq(ctfe.serialize({ b = 2, a = 1 }), ctfe.serialize({ a = 1, b = 2 }))
  eq(ctfe.serialize({ [3] = "x", [1] = "a", b = true }),
     '{[1]="a",[3]="x",["b"]=true}')
  local tlit = ctfe.serialize({ z = "last", a = 1, [3] = true, [1] = "first" })
  local tp = ctfe.eval_pack("return " .. tlit)
  eq(tp.n, 1)
  eq(tp[1].a, 1); eq(tp[1].z, "last"); eq(tp[1][1], "first"); eq(tp[1][3], true)
  eq(ctfe.to_json({ 10, 20, 30 }), "[10,20,30]")
  eq(ctfe.to_json({ b = 2, a = 1 }), '{"a":1,"b":2}')
  eq(ctfe.to_json("a\n\""), '"a\\n\\""')
  assert_err(function() return ctfe.to_json(0 / 0) end, "JSON")

  -- Constant folding API.
  eq(ctfe.fold("1 + 2 * 3"), "7")
  eq(ctfe.fold("(7 // 2) + (5 & 3)"), "4")
  eq(ctfe.fold([[ "a" .. string.rep("b", 3) ]]), '"abbb"')
  eq(ctfe.fold("local x=2; if x>1 then return x*3 end", { mode = "chunk" }), "6")
  local flit = ctfe.fold("return { b = 2, a = 1, [1] = 'x' }", { mode = "chunk" })
  local fp = ctfe.eval_pack("return " .. flit)
  eq(fp[1].a, 1); eq(fp[1].b, 2); eq(fp[1][1], "x")
  assert_err(function() return ctfe.fold("return 1, 2", { mode = "chunk" }) end, "exactly one")
  assert_err(function() return ctfe.fold("local x = 1", { mode = "chunk" }) end, "exactly one")

  -- Repeated evaluation is deterministic; aggregate results are fresh tables.
  local p1 = ctfe.eval_pack("local t={}; for i=1,5 do t[i]=i*i end; return t, #t")
  local p2 = ctfe.eval_pack("local t={}; for i=1,5 do t[i]=i*i end; return t, #t")
  eq(p1.n, 2); eq(p2.n, 2)
  eq(p1[2], 5); eq(p2[2], 5)
  eq(ctfe.serialize(p1[1]), ctfe.serialize(p2[1]))
  assert(p1[1] ~= p2[1])

  -- Evaluator cache: hits, cloning, alias preservation, mutation isolation,
  -- and limit-sensitive cache keys.
  local ev = ctfe.new()
  local src = "local t = {1, 2}; return {t, t}, 'fixed'"
  local r1, s1 = ev.eval(src)
  local r2, s2 = ev.eval(src)
  eq(s1, "fixed"); eq(s2, "fixed")
  assert(r1[1] == r1[2])
  assert(r2[1] == r2[2])
  assert(r1[1] ~= r2[1])
  assert(ev.stats.misses >= 1 and ev.stats.hits >= 1)
  r1[1][1] = 99
  local r3 = ev.eval(src)
  eq(r3[1][1], 1, "cache hit must be isolated from caller mutation")
  assert(r3[1] == r3[2])
  local hits_before = ev.stats.hits
  ev.clear_cache()
  ev.eval(src)
  assert(ev.stats.hits == hits_before, "clear_cache forces a miss")
  eq(ev.stats.misses >= 2, true)

  local ev2 = ctfe.new()
  ev2.eval("1 + 1", { max_steps = 1000 })
  ev2.eval("1 + 1", { max_steps = 2000 })
  eq(ev2.stats.hits, 0)
  eq(ev2.stats.misses, 2)

  ctfe.clear_cache()
  eq(ctfe.eval("2 * 21", { cache = true }), 42)
  eq(ctfe.eval("2 * 21", { cache = true }), 42)
  ctfe.clear_cache()
end

---------------------------------------------------------------------------
-- 9. evalfile (read-only source) and example fixture
---------------------------------------------------------------------------
do
  local path = "v3/ctfe/examples/pure_chunk.lua"
  local fh = assert(io.open(path, "rb"))
  local original = fh:read("*a")
  fh:close()

  local t, msg, q, bits = ctfe.evalfile(path)
  eq(type(t), "table")
  eq(t.fib10, 55)
  eq(t.total, 15)
  eq(t.joined, "compile-time-eval")
  eq(msg, "fib(10)=55")
  eq(q, 3)
  eq(bits, 1)

  -- File remains unchanged (read-only evaluation).
  local fh2 = assert(io.open(path, "rb"))
  eq(fh2:read("*a"), original)
  fh2:close()

  assert_err(function() return ctfe.evalfile("/nonexistent/ctfe_missing.lua") end, "evalfile")
  assert_limit(function()
    return ctfe.evalfile(path, { max_source = 32 })
  end, "source limit", "evalfile source cap")
  assert_err(function() return ctfe.evalfile(123) end, "evalfile")

  -- Evaluator object evalfile uses its own cache as well.
  local ev = ctfe.new()
  eq(ev.evalfile(path) ~= nil, true)
  local before = ev.stats.hits
  local t2 = ev.evalfile(path)
  eq(t2.fib10, 55)
  assert(ev.stats.hits > before, "evaluator evalfile cache hit")
end

print("ctfe_core OK")
