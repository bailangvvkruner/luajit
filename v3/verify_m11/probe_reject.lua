-- Verifier-owned M11-S1 P9/P10 negative surface: calls, varargs, upvalue/
-- global writes, CAT/LEN, allocation, string-key/metamethod, FFI, coroutine,
-- unsupported opcodes. Every negative shape must reject pre-effect with
-- original oracle behavior and no replay.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_reject"
L.header(probe)

local function pack_str(t, from)
  local parts = {}
  for i = from or 1, t.n do
    parts[#parts + 1] = L.stable(t[i], {}, 0)
  end
  return table.concat(parts, ",")
end

local function pcall_capture(f, ...)
  local r = L.pack(pcall(f, ...))
  if r[1] then
    return "OK:n=" .. tostring(r.n - 1) .. ":" .. pack_str(r, 2)
  end
  return "ERR:" .. L.norm_addr(r[2])
end

local CASES = {
  {
    name = "call",
    phase = "P9",
    src = [[
local function helper(x) return x + 1 end
local function f(t, x)
  t[1] = t[1] + 1
  local v = helper(x)
  return v, t[1]
end
return f
]],
    runner = function(vals)
      local t = { 10 }
      local r = pcall_capture(vals[1], t, 5)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end,
    expect = "r=OK:n=2:6,11|t={1=11}",
  },
  {
    name = "vararg",
    phase = "P9",
    src = [[
local function f(t, ...)
  local a, b = ...
  t[1] = t[1] + 1
  return a, b, t[1]
end
return f
]],
    runner = function(vals)
      local t = { 10 }
      local r = pcall_capture(vals[1], t, 1, 2)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end,
    expect = "r=OK:n=3:1,2,11|t={1=11}",
  },
  {
    name = "upvalue_write",
    phase = "P9",
    src = [[
local up = 5
local function f(t, x)
  up = up + x
  t[1] = t[1] + 1
  return up, t[1]
end
return f, function() return up end
]],
    runner = function(vals)
      local t = { 10 }
      local r = pcall_capture(vals[1], t, 3)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0) ..
             "|up=" .. tostring(vals[2]())
    end,
    expect = "r=OK:n=2:8,11|t={1=11}|up=8",
  },
  {
    name = "global_write",
    phase = "P9",
    src = [[
M11_REJ_GLOBAL_VERIFY = 10
local function f(t, x)
  M11_REJ_GLOBAL_VERIFY = M11_REJ_GLOBAL_VERIFY + x
  t[1] = t[1] + 1
  return M11_REJ_GLOBAL_VERIFY, t[1]
end
return f
]],
    runner = function(vals)
      local t = { 10 }
      local r = pcall_capture(vals[1], t, 4)
      local g = rawget(_G, "M11_REJ_GLOBAL_VERIFY")
      rawset(_G, "M11_REJ_GLOBAL_VERIFY", nil)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0) .. "|g=" .. tostring(g)
    end,
    expect = "r=OK:n=2:14,11|t={1=11}|g=14",
  },
  {
    name = "string_cat",
    phase = "P9",
    src = [[
local function f(t, x)
  t[1] = t[1] + 1
  local s = "pre_" .. x
  return s, t[1]
end
return f
]],
    runner = function(vals)
      local t = { 10 }
      local r = pcall_capture(vals[1], t, "ok")
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end,
    expect = 'r=OK:n=2:"pre_ok",11|t={1=11}',
  },
  {
    name = "string_len",
    phase = "P9",
    src = [[
local function f(t, x)
  t[1] = t[1] + 1
  local n = #x
  return n, t[1]
end
return f
]],
    runner = function(vals)
      local t = { 10 }
      local r = pcall_capture(vals[1], t, "abcd")
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end,
    expect = "r=OK:n=2:4,11|t={1=11}",
  },
  {
    name = "allocation",
    phase = "P9",
    src = [[
local function f(t, x)
  local a = { x, x + 1 }
  local b = { foo = x }
  t[1] = t[1] + 1
  return a[1] + a[2] + b.foo, t[1]
end
return f
]],
    runner = function(vals)
      local t = { 10 }
      local r = pcall_capture(vals[1], t, 3)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end,
    expect = "r=OK:n=2:10,11|t={1=11}",
  },
  {
    name = "string_key",
    phase = "P9",
    src = [[
local function f(t, x)
  t.foo = x
  t[1] = t[1] + 1
  return t.foo, t[1]
end
return f
]],
    runner = function(vals)
      local t = { 10 }
      local r = pcall_capture(vals[1], t, 7)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end,
    expect = 'r=OK:n=2:7,11|t={1=11;"foo"=7}',
  },
  {
    name = "numeric_for",
    phase = "P9",
    src = [[
local function f(t, n)
  for i = 1, n do
    t[1] = t[1] + i
  end
  return t[1]
end
return f
]],
    runner = function(vals)
      local t = { 0 }
      local r = pcall_capture(vals[1], t, 4)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end,
    expect = "r=OK:n=1:10|t={1=10}",
  },
  {
    name = "ffi_alloc",
    phase = "P9",
    src = [[
local ffi = require("ffi")
local function f(t, x)
  t[1] = t[1] + 1
  local c = ffi.new("int", x)
  return c, t[1]
end
return f
]],
    runner = function(vals)
      local t = { 10 }
      local r = pcall_capture(vals[1], t, 7)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end,
    expect = "r=OK:n=2:<cdata>,11|t={1=11}",
  },
  {
    name = "coroutine_yield",
    phase = "P9",
    src = [[
local function f(t, x)
  t[1] = t[1] + 1
  coroutine.yield(x)
  return t[1]
end
return f
]],
    runner = function(vals)
      local t = { 10 }
      local r = pcall_capture(vals[1], t, 7)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end,
    expect_prefix = "r=ERR:",
    extra_check = function(o2) return o2:find("|t={1=11}", 1, true) ~= nil end,
  },
  {
    name = "error_call",
    phase = "P9",
    src = [[
local function f(t, x)
  t[1] = t[1] + 1
  error("p9_rej_error")
end
return f
]],
    runner = function(vals)
      local t = { 10 }
      local r = pcall_capture(vals[1], t, 7)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end,
    expect_prefix = "r=ERR:",
    extra_check = function(o2) return o2:find("|t={1=11}", 1, true) ~= nil end,
  },
}

local function prepare_compile(meta)
  return function(vals, _o1, dmeta)
    local f = vals[1]
    meta.f = f
    meta.i0 = debug.getinfo(f, "S")
    meta.dump0 = string.dump(f)
    if type(vals[2]) == "function" then
      meta.getter = vals[2]
      local ok, uv = pcall(vals[2])
      meta.up0 = ok and uv or "ERR"
    end
    meta.global0 = rawget(_G, "M11_REJ_GLOBAL_VERIFY")
    local okc, res, cerr = L.compile_entry(f)
    meta.okc = okc; meta.res = res; meta.cerr = cerr
    L.record_compile(dmeta, f, okc, res, cerr)
    meta.i1 = debug.getinfo(f, "S")
    meta.dump1 = string.dump(f)
    meta.global1 = rawget(_G, "M11_REJ_GLOBAL_VERIFY")
    if meta.getter then
      local ok, uv = pcall(meta.getter)
      meta.up1 = ok and uv or "ERR"
    end
    return nil
  end
end

for i = 1, #CASES do
  local case = CASES[i]
  L.guard(probe, case.name, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle then prepare = prepare_compile(meta) end
    local runner = function(vals)
      return case.runner(vals)
    end
    local o1, o2, dm = L.dual_run(probe, "p9_rej_" .. case.name,
                                  case.src, runner, prepare)
    L.sem(probe, "reject_" .. case.name, o2)
    if L.is_oracle then return end
    local sem_ok = (o1 == o2)
    local f = meta.f
    local i2 = f and debug.getinfo(f, "S") or nil
    local dbg_stable = meta.i0 and meta.i1 and i2 and
      meta.i0.what == "Lua" and meta.i1.what == "Lua" and i2.what == "Lua" and
      meta.i0.linedefined == meta.i1.linedefined and
      meta.i0.linedefined == i2.linedefined and
      meta.i0.lastlinedefined == meta.i1.lastlinedefined and
      meta.i0.lastlinedefined == i2.lastlinedefined and
      meta.dump0 == meta.dump1
    local rejected = meta.okc == false and meta.res == nil and
                     L.is_reject_error(meta.cerr)
    local dcomp = dm.d_compile.entry
    local drun = dm.d_run.entry
    local stats_reject = dcomp.rejected >= 1 and dcomp.compiled == 0 and
                         drun.executed == 0 and drun.replays == 0
    local no_compile_effect = true
    if meta.getter then
      no_compile_effect = no_compile_effect and meta.up0 == meta.up1
    end
    if case.name == "global_write" then
      no_compile_effect = no_compile_effect and
                          meta.global0 == 10 and meta.global1 == 10
    end
    local invariant = true
    if case.expect then
      invariant = o2:find(case.expect, 1, true) ~= nil
    elseif case.expect_prefix then
      invariant = o2:find(case.expect_prefix, 1, true) ~= nil
    end
    if invariant and case.extra_check then
      invariant = case.extra_check(o2)
    end
    local pass = rejected and sem_ok and invariant and dbg_stable and
                 stats_reject and no_compile_effect
    L.crit(probe, case.phase, "reject_" .. case.name .. "_pre_effect", pass,
      "okc=" .. tostring(meta.okc) .. ";res=" .. tostring(meta.res) ..
      ";reject=" .. tostring(rejected) .. ";sem=" .. tostring(sem_ok) ..
      ";inv=" .. tostring(invariant) .. ";dbg=" .. tostring(dbg_stable) ..
      ";stats=" .. tostring(stats_reject) ..
      ";no_compile_effect=" .. tostring(no_compile_effect) ..
      ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun) ..
      ";cerr=" .. tostring(meta.cerr))
    L.info(probe, "reject_msg_" .. case.name,
      L.safe(L.norm_addr(tostring(meta.cerr or ""))))
    L.info(probe, "reject_compile_" .. case.name, L.fmt_entry(dcomp))
    L.info(probe, "reject_run_" .. case.name, L.fmt_entry(drun))
  end)
end

L.finish(probe)
