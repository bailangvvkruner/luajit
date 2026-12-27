-- Verifier-only M7 checkhook probe: compare line/count hook behavior on
-- fallback_coercion numeric-string arithmetic between plain interpreter,
-- plain default JIT, and XI JIT root loop trace. Records hook hits and
-- exact results; never claims checkhook-aware XI trace instrumentation.
local jitmod = require("jit")
local ju = require("jit.util")
local xi = require("jit.xi")

local function load_bench()
  local m = assert(loadfile("v3/bench/fallback_coercion.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
jitmod.off(load_bench)

local function strarr(n)
  local t = {}
  for i = 1, n do t[i] = tostring(i) end
  return t
end
jitmod.off(strarr)

local function call(fn, tbl, n)
  local out = {}
  local ok, r = pcall(fn, tbl, n)
  return ok, r
end
jitmod.off(call)

local function run_with_hook(fn, tbl, n, kind)
  local hits = 0
  local function hookfn() hits = hits + 1 end
  jitmod.off(hookfn)
  if kind == "line" then
    debug.sethook(hookfn, "l")
  else
    debug.sethook(hookfn, "", 1)
  end
  local ok, res = call(fn, tbl, n)
  debug.sethook()
  return hits, ok, res
end
jitmod.off(run_with_hook)

local function warm(fn, tbl_fn, trace_target, expect_trace)
  local ok = true
  for _ = 1, 160 do
    local t = tbl_fn()
    local rok, r = pcall(fn, t, 20)
    if not rok or r ~= 210 then ok = false break end
  end
  if expect_trace then
    for _ = 1, 4000 do
      if ju.funcinfo(trace_target).trace > 0 then break end
      local t = tbl_fn()
      local rok, r = pcall(fn, t, 20)
      if not rok or r ~= 210 then ok = false break end
    end
  end
  return ok, ju.funcinfo(trace_target).trace
end
jitmod.off(warm)

local function probe(name, fn, trace_target, tbl_fn, expect_trace)
  local ok, tr = warm(fn, tbl_fn, trace_target, expect_trace)
  for _, kind in ipairs({ "line", "count" }) do
    local hits, rok, res = run_with_hook(fn, tbl_fn(), 20, kind)
    print(string.format("PROBE_M7\t%s\t%s\twarm_ok=%s\ttrace=%d\thits=%d\tok=%s\tresult=%s",
      name, kind, tostring(ok), tr, hits, tostring(rok), tostring(res)))
    if not ok or not rok or res ~= 210 then
      print("FAIL probe result " .. name .. " " .. kind)
      os.exit(1)
    end
  end
end
jitmod.off(probe)

local function fresh_tbl20() return strarr(20) end
jitmod.off(fresh_tbl20)

-- Plain interpreter oracle.
do
  local m = load_bench()
  jitmod.off(m.fn)
  probe("plain_joff", m.fn, m.fn, fresh_tbl20, false)
end

-- Plain default-engine function; default JIT builds a normal loop trace.
do
  local m = load_bench()
  probe("plain_jit", m.fn, m.fn, fresh_tbl20, true)
end

-- XI JIT wrapper with exact root loop trace.
do
  local m = load_bench()
  local w, err = xi.jit.compile(m.fn)
  if not w then
    print("FAIL probe xi.jit.compile: " .. tostring(err))
    os.exit(1)
  end
  probe("xi_jit", w, m.fn, fresh_tbl20, true)
end

-- XI JIT guard exit on nonnumeric string with string metatable __add set:
-- exact result and hook activity after conversion-guard exit.
do
  local m = load_bench()
  local w, err = xi.jit.compile(m.fn)
  if not w then
    print("FAIL probe xi.jit.compile bad: " .. tostring(err))
    os.exit(1)
  end
  local ok, tr = warm(w, fresh_tbl20, m.fn, true)
  local oldmt = debug.getmetatable("")
  local nmt = {}
  for k, v in pairs(oldmt or {}) do nmt[k] = v end
  local calls = 0
  local function str_add(a, b) calls = calls + 1; return 100 end
  jitmod.off(str_add)
  nmt.__add = str_add
  debug.setmetatable("", nmt)
  local tbl = { [1] = "1", [2] = "2", [3] = "bad" }
  local hits, rok, res = run_with_hook(w, tbl, 3, "line")
  debug.setmetatable("", oldmt)
  print(string.format("PROBE_M7\txi_jit_guard_exit\tline\twarm_ok=%s\ttrace=%d\thits=%d\tok=%s\tresult=%s\tmm_calls=%d",
    tostring(ok), tr, hits, tostring(rok), tostring(res), calls))
  if not ok or not rok or res ~= 100 or calls ~= 1 then
    print("FAIL probe guard exit result")
    os.exit(1)
  end
end
print("PASS xi_m7_checkhook_probe")
