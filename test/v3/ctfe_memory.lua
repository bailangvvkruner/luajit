-- CTFE max_mem / memory accounting tests.
-- Run with default JIT and -joff:
--   luajit test/v3/ctfe_memory.lua
--   luajit -joff test/v3/ctfe_memory.lua

-- Guest protos are JIT-disabled by CTFE; disable host JIT too so the
-- repeated allocator-limit/error stress loop is independent of host traces.
if jit then jit.off() end

local ctfe = dofile("v3/ctfe/ctfe.lua")

local passed, failed = 0, 0
local function check(name, cond, detail)
  if cond then
    passed = passed + 1
  else
    failed = failed + 1
    io.stderr:write("FAIL: " .. name .. (detail and (" -- " .. tostring(detail)) or "") .. "\n")
  end
end

local function eq(name, got, exp)
  check(name, got == exp, "got " .. tostring(got) .. ", expected " .. tostring(exp))
end

local function assert_limit(fn, needle, name)
  collectgarbage("collect")
  collectgarbage("collect")
  local ok, err = pcall(fn)
  check(name .. " raises", not ok, "unexpected success")
  if ok then return end
  local s = tostring(err)
  check(name .. " prefix", s:sub(1, 20) == "ctfe: limit exceeded",
        s)
  if needle then
    check(name .. " text", s:find(needle, 1, true) ~= nil, s)
  end
end

local function assert_host_error(fn, name)
  local ok, err = pcall(fn)
  check(name .. " raises host error", not ok, "unexpected success")
  if not ok then
    local s = tostring(err)
    check(name .. " not limit", not s:find("ctfe: limit exceeded", 1, true), s)
  end
end

local function get_limit()
  local ok, v = pcall(collectgarbage, "getallocatorlimit")
  if ok and type(v) == "number" then return v end
  return nil
end

local function allocated()
  return collectgarbage("allocated")
end

local lim0 = get_limit()

---------------------------------------------------------------------------
-- 1. Tables / arrays / guest string builds under max_mem
---------------------------------------------------------------------------
do
  eq("small table under budget",
     ctfe.eval("local t={} for i=1,100 do t[i]=i end return #t",
               { mode = "chunk", max_mem = 131072, max_steps = 50000 }), 100)

  assert_limit(function()
    return ctfe.eval([=[
      local t = {}
      for i = 1, 10000 do
        t[i] = { i, string.rep("x", 64) }
      end
      return #t
    ]=], { mode = "chunk", max_mem = 8192, max_string = 65536,
           max_steps = 1000000 })
  end, "memory limit", "large table/array loop")

  assert_limit(function()
    return ctfe.eval([=[
      local out = {}
      for i = 1, 500 do out[i] = string.rep("a", 32) end
      return table.concat(out, ",")
    ]=], { mode = "chunk", max_mem = 8192, max_string = 65536,
           max_steps = 1000000 })
  end, "memory limit", "table.concat accumulation")

  eq("string.rep under budget",
     ctfe.eval("return #string.rep('a', 4096)",
               { max_mem = 65536, max_string = 65536 }), 4096)

  assert_limit(function()
    return ctfe.eval("return string.rep('a', 20000)",
                     { max_mem = 8192, max_string = 65536 })
  end, "memory limit", "string.rep over max_mem")

  assert_limit(function()
    return ctfe.eval("return string.upper(string.rep('a', 10000))",
                     { max_mem = 16384, max_string = 65536 })
  end, "memory limit", "string.upper growth over max_mem")

  eq("string.lower within budget",
     ctfe.eval("return string.lower('AB'):rep(5)",
               { max_mem = 65536, max_string = 1024 }), "ababababab")

  assert_limit(function()
    return ctfe.eval("return string.rep('a', 100)",
                     { max_mem = 65536, max_string = 50 })
  end, "string limit", "string.rep over max_string")
end

---------------------------------------------------------------------------
-- 2. string.format output sizing and numeric prechecks
---------------------------------------------------------------------------
do
  local fmt_src = [[
    return string.format("%+08.2f/%d/%x/%s/%q", 3.5, -42, 255, "ok", "a\nb")
  ]]
  local opts = { max_mem = 65536, max_string = 1024 }
  eq("format normal output", ctfe.eval(fmt_src, opts),
     string.format("%+08.2f/%d/%x/%s/%q", 3.5, -42, 255, "ok", "a\nb"))
  eq("format percent literal",
     ctfe.eval([[return string.format("%%:%d%%", 7)]],
               { max_mem = 65536, max_string = 1024 }), "%:7%")
  eq("format width success",
     ctfe.eval([[return string.format("%10s", "x")]],
               { max_mem = 65536, max_string = 15 }), string.format("%10s", "x"))

  assert_limit(function()
    return ctfe.eval([=[
      local a = {}
      for i = 1, 20 do a[i] = "x" end
      return string.format(string.rep("%99s", 20), unpack(a))
    ]=], { mode = "chunk", max_mem = 1024, max_string = 65536,
           max_steps = 50000 })
  end, "memory limit", "format width over max_mem")

  assert_limit(function()
    return ctfe.eval([=[
      local a = {}
      for i = 1, 20 do a[i] = 1.5 end
      return string.format(string.rep("%.99f", 20), unpack(a))
    ]=], { mode = "chunk", max_mem = 1024, max_string = 65536,
           max_steps = 50000 })
  end, "memory limit", "format precision over max_mem")

  assert_limit(function()
    return ctfe.eval([[return string.format("%50s", "x")]],
                     { max_mem = 65536, max_string = 20 })
  end, "string limit", "format width over max_string")

  assert_limit(function()
    return ctfe.eval([[return string.format("%q", string.rep(string.char(1), 10))]],
                     { max_mem = 65536, max_string = 30 })
  end, "string limit", "format quoted escape over max_string")

  eq("format quoted escape within max_string",
     ctfe.eval([[return string.format("%q", string.rep(string.char(1), 10))]],
               { max_mem = 65536, max_string = 64 }),
     string.format("%q", string.rep(string.char(1), 10)))

  -- Invalid format specifiers/argument counts must keep host errors, not
  -- be misclassified as limit failures.
  assert_host_error(function()
    return ctfe.eval([[return string.format("%y", 1)]])
  end, "format invalid conversion")
  assert_host_error(function()
    return ctfe.eval([[return string.format("%d")]])
  end, "format missing argument")
end

---------------------------------------------------------------------------
-- 3. gsub output and callback/capture accounting
---------------------------------------------------------------------------
do
  eq("gsub captures under budget",
     ctfe.eval([[return (string.gsub("a1b2c3", "(%a)(%d)", "%2%1"))]],
               { max_mem = 65536, max_string = 1024 }),
     "1a2b3c")

  assert_limit(function()
    return ctfe.eval([[return string.gsub(string.rep("a", 2000), "a", "xyz")]],
                     { max_mem = 4096, max_string = 65536 })
  end, "memory limit", "large gsub output over max_mem")

  assert_limit(function()
    return ctfe.eval([[return (string.gsub(string.rep("a", 100), "a", "bb"))]],
                     { max_mem = 65536, max_string = 100 })
  end, "string limit", "gsub output over max_string")

  assert_limit(function()
    return ctfe.eval([=[
      return (string.gsub(string.rep("ab", 80), "(a)(b)", function(a, b)
        return string.rep(a .. b, 20)
      end))
    ]=], { mode = "chunk", max_mem = 8192, max_string = 65536,
           max_steps = 100000 })
  end, "memory limit", "gsub callback output over max_mem")
end

---------------------------------------------------------------------------
-- 4. Serializer/JSON output budgets remain enforced before building escapes
---------------------------------------------------------------------------
do
  assert_limit(function()
    return ctfe.serialize(string.rep(string.char(1), 10000),
                          { max_output = 1000 })
  end, "output limit", "serialize value output budget")

  assert_limit(function()
    return ctfe.to_json({ [string.rep(string.char(1), 200)] = 1 },
                        { max_output = 100 })
  end, "output limit", "to_json escaped key output budget")

  assert_limit(function()
    return ctfe.to_json({ s = string.rep("a\n", 200) },
                        { max_output = 100 })
  end, "output limit", "to_json value output budget")

  eq("serialize small result still works",
     ctfe.serialize({ b = 2, a = "x\n" }),
     '{["a"]="x\\n",["b"]=2}')
end

---------------------------------------------------------------------------
-- 5. max_mem=false and recovery/cleanup under repeated failures
---------------------------------------------------------------------------
do
  eq("max_mem=false disables guest memory budget",
     ctfe.eval("local s=string.rep('x', 100000) return #s",
               { mode = "chunk", max_mem = false, max_string = 200000,
                 max_steps = 50000 }), 100000)

  -- Host JIT traces/mcode are unrelated to CTFE accounting; disable host JIT
  -- while measuring the loop so the bound is identical under -joff.
  local jit_was_on = jit and jit.status()
  if jit_was_on then jit.off() end
  collectgarbage("collect")
  collectgarbage("collect")
  local base = allocated()

  local eval = ctfe.eval
  for _ = 1, 12 do
    collectgarbage("collect")
    collectgarbage("collect")
    local ok1, e1 = pcall(eval, "return string.rep('x', 50000)",
                          { max_mem = 4096, max_string = 65536 })
    check("loop rep limit", not ok1 and
          tostring(e1):find("memory limit exceeded", 1, true) ~= nil,
          tostring(e1))

    collectgarbage("collect")
    collectgarbage("collect")
    local ok2, e2 = pcall(eval, [=[
      local a = {}
      for i = 1, 20 do a[i] = "x" end
      return string.format(string.rep("%99s", 20), unpack(a))
    ]=], { mode = "chunk", max_mem = 1024, max_string = 65536,
           max_steps = 50000 })
    check("loop format limit", not ok2 and
          tostring(e2):find("memory limit exceeded", 1, true) ~= nil,
          tostring(e2))

    collectgarbage("collect")
    collectgarbage("collect")
    local ok3, e3 = pcall(eval,
                          [[return string.gsub(string.rep("a",2000),"a","xyz")]],
                          { max_mem = 4096, max_string = 65536 })
    check("loop gsub limit", not ok3 and
          tostring(e3):find("memory limit exceeded", 1, true) ~= nil,
          tostring(e3))

    local ok4, v4 = pcall(eval, "return 40 + 2",
                          { max_mem = 65536, max_string = 1024 })
    check("loop recovery eval", ok4 and v4 == 42,
          tostring(ok4) .. " " .. tostring(v4))
  end

  collectgarbage("collect")
  collectgarbage("collect")
  local after = allocated()
  if jit_was_on then jit.on() end
  check("repeated limit failures bounded host memory",
        after - base <= 16384, tostring(after - base))

  eq("allocator limit restored", get_limit(), lim0)
  eq("host string metatable intact", ("AbC"):lower(), "abc")
  check("host string.dump intact", type(string.dump) == "function")
  check("host hook intact", type(debug.gethook) == "function")
end

print(string.format("ctfe_memory: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
