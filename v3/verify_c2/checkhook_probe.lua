-- C2 checkhook probe: compare line/count hook behavior between ordinary JIT /
-- interpreter paths and an XI-built loop trace on the same binary.
-- Hook callbacks count only events attributable to the probed Lua function
-- (or its original closure behind the XI wrapper). Prints PROBE_* lines;
-- always exits 0 so gate scripts can record and classify observed evidence.
local jitmod = require("jit")
local ju = require("jit.util")
local xi = require("jit.xi")

local function fresh()
  return assert(loadstring([[
    return function(n)
      local i = 0
      local s = 0
      while i < n do
        s = s + i
        i = i + 1
      end
      return s, i
    end
  ]]))()
end

local function call_pack(fn, n)
  local ok, a, b = pcall(fn, n)
  if not ok then return "ERR:" .. tostring(a) end
  return tostring(a) .. "/" .. tostring(b)
end

local function run_with_hook(fn, n, kind, orig)
  local hits = 0
  local hook = function()
    local info = debug.getinfo(2, "f")
    if info and (info.func == fn or info.func == orig) then
      hits = hits + 1
    end
  end
  jitmod.off(hook)
  if kind == "line" then
    debug.sethook(hook, "l")
  else
    debug.sethook(hook, "", 1)
  end
  local res = call_pack(fn, n)
  debug.sethook()
  return hits, res
end

local function nojit(fn)
  jitmod.off(fn)
  return fn
end

local function warm(fn, n, expect_trace)
  local ok = true
  for _ = 1, 160 do
    local p = { pcall(fn, n) }
    if not p[1] then ok = false break end
  end
  if expect_trace then
    for _ = 1, 4000 do
      if ju.funcinfo(fn).trace > 0 then break end
      local p = { pcall(fn, n) }
      if not p[1] then ok = false break end
    end
  end
  local tr = ju.funcinfo(fn).trace
  return ok, tr
end

local results = {}
local function probe(name, f, orig, warm_trace)
  local ok, tr = warm(f, 20, warm_trace)
  for _, kind in ipairs({ "line", "count" }) do
    local hits, res = run_with_hook(f, 20, kind, orig)
    results[#results + 1] = string.format(
      "PROBE\t%s\t%s\twarm_ok=%s\ttrace=%s\thits=%d\tresult=%s",
      name, kind, tostring(ok), tostring(tr), hits, res)
  end
end

jitmod.off(probe)
jitmod.off(run_with_hook)
jitmod.off(call_pack)
jitmod.off(warm)
jitmod.off(fresh)
jitmod.off(nojit)

-- Plain interpreter oracle
do
  local f = nojit(fresh())
  probe("plain_joff", f, f, false)
end

-- Plain default-engine function (JIT-enabled; warm builds a standard trace)
do
  local f = fresh()
  probe("plain_jit", f, f, false)
end

-- XI JIT bridge: compile, warm to root loop trace, then probe hooks
do
  local f = fresh()
  local w, err = xi.jit.compile(f)
  if not w then
    print("PROBE\txi_jit\tcompile_failed=" .. tostring(err))
  else
    local ok, tr = warm(f, 20, true)
    for _, kind in ipairs({ "line", "count" }) do
      local hits, res = run_with_hook(w, 20, kind, f)
      results[#results + 1] = string.format(
        "PROBE\txi_jit\t%s\twarm_ok=%s\ttrace=%s\thits=%d\tresult=%s",
        kind, tostring(ok), tostring(tr), hits, res)
    end
  end
end

for _, line in ipairs(results) do print(line) end
print("PROBE_DONE count=" .. #results)
