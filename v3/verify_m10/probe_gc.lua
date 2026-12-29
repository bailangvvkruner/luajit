-- Verifier-owned CP5 #2 (M10) P5/P10/P11 GC, frame, barrier/eligibility probes.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
local probe = "probe_gc"
L.header(probe)

local SRC_GC_ROOTS = [[
local function helper(i) return (i * 7 + 3) % 97 end
local function f(a, n, fail_at)
  local t = { a, 0, 0, 0 }
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = a
    t[2] = t[2] + 1
    acc = acc + helper(i)
    t[3] = t[3] + 2
    if i == fail_at then
      t[4] = t[4] + 1000
    end
    i = i + 1
  end
  return acc, t
end
return f
]]

local SRC_PLAIN_FRAMED = [[
local function helper(x)
  if x > 50 then return x + 2 else return x + 1 end
end
local function f(n)
  local t = { 0, 0 }
  local i = 1
  while i <= n do
    t[1] = t[1] + 1
    t[2] = t[2] + helper(i)
    i = i + 1
  end
  return t[1], t[2]
end
return f
]]

local SRC_FRAME_TRACE = [[
local function helper(i) return i * 3 end
local function f(n, bad)
  local t = { 0 }
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    local v = helper(i)
    local key = (i == 1) and bad or 0
    acc = acc + v + key
    i = i + 1
  end
  return acc, t[1]
end
return f
]]

local SRC_WEAK_RUNTIME = [[
local function helper(t) return (t[1] or 0) + 1 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(t)
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_FINALIZER_RUNTIME = [[
local function helper(u) return (u.x or 0) + 1 end
local function f(u, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(u)
    i = i + 1
  end
  return acc
end
return f
]]

local function gc_roots_runner(vals)
  local a = { tag = "A" }
  local b = { tag = "B" }
  local gone = { tag = "GONE" }
  local weak = setmetatable({ a = a, b = b, gone = gone }, { __mode = "v" })
  gone = nil
  local acc, t = vals[1](a, 100, 80)
  local sum = 0
  for i = 1, 100 do sum = sum + ((i * 7 + 3) % 97) end
  collectgarbage("collect")
  collectgarbage("collect")
  local keep1 = (weak.a == a) and (weak.b == b) and (weak.gone == nil) and
                (t[1] == a) and (t[2] == 100) and (t[3] == 200) and
                (t[4] == 1000) and (acc == sum)
  collectgarbage("collect")
  collectgarbage("collect")
  local keep2 = (weak.a == a) and (weak.b == b) and (weak.gone == nil) and
                (t[1] == a) and (a.tag == "A") and (b.tag == "B")
  local accs, t1, t2, t3, t4 = tostring(acc), tostring(t[1] and t[1].tag),
                              tostring(t[2]), tostring(t[3]), tostring(t[4])
  a = nil; b = nil; t = nil
  collectgarbage("collect")
  collectgarbage("collect")
  local cleared = (weak.a == nil and weak.b == nil)
  return "acc=" .. accs .. "|t=" .. t1 .. "," .. t2 .. "," .. t3 .. "," .. t4 ..
         "|keep1=" .. tostring(keep1) .. "|keep2=" .. tostring(keep2) ..
         "|cleared=" .. tostring(cleared) ..
         "|inv=" .. tostring(keep1 and keep2 and cleared)
end

local function framed_runner(vals)
  local a, b = vals[1](100)
  local inv = (a == 100 and b == 5200)
  return "a=" .. tostring(a) .. "|b=" .. tostring(b) .. "|inv=" .. tostring(inv)
end

local function weak_runtime_runner(vals)
  local weak = setmetatable({}, { __mode = "v" })
  local r = vals[1](weak, 300)
  collectgarbage("collect")
  collectgarbage("collect")
  return "r=" .. tostring(r) .. "|inv=" .. tostring(r == 300)
end

local function finalizer_runtime_runner(vals)
  local u = newproxy(true)
  local mt = getmetatable(u)
  mt.__index = function() return 5 end
  mt.__gc = function() end
  local r = vals[1](u, 300)
  collectgarbage("collect")
  collectgarbage("collect")
  return "r=" .. tostring(r) .. "|inv=" .. tostring(r == 1800)
end

local function frame_trace_runner(vals)
  local warm_a, warm_t = vals[1](100, 0)
  local tb = L.error_capture(function() return vals[1](20, "bad") end)
  return "warm=" .. tostring(warm_a) .. "," .. tostring(warm_t) .. "|" .. tb
end

local function m2_clean(d)
  return d.midfallbacks == 0 and d.deopts == 0 and d.executed == 0 and
         d.xi_insns == 0
end

local function vm_clean(v)
  return v.abort == 0 and v.black == 0 and v.penalty == 0
end

-- P5 roots + P11 accepted-trace barrier audit (callframe accepted path).
L.guard(probe, "gc_roots", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle and not L.is_baseline then
    prepare = function(vals)
      local f = vals[1]
      local okc, res, cerr = L.compile_callframe(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr; meta.f = f
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p5_gc_roots", SRC_GC_ROOTS,
                                gc_roots_runner, prepare)
  L.sem(probe, "gc_roots_weak", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2) and (o2:find("|inv=true", 1, true) ~= nil)
  local m2 = dm.d_run.m2
  local vm = dm.d_run.vm
  local js = dm.d_run.js
  local tr = dm.tr_after
  if L.is_baseline then
    local pass = sem_ok and vm.abort == 0 and vm.black == 0 and vm.penalty == 0
    local reason = pass and "baseline_plain_gc_roots_match" or "baseline_plain_gc_roots_bad"
    if L.is_default then
      if pass and tr <= 0 then pass = false; reason = "baseline_default_trace_missing" end
    elseif pass and tr ~= 0 then pass = false; reason = "baseline_joff_trace_present" end
    L.crit(probe, "P5", "gc_roots_keep_weak_exact", pass,
      reason .. ";tr=" .. tostring(tr) .. ";vm=" .. L.fmt_vm(vm))
    local a = L.audit_trace(dm.runvals and dm.runvals[1] or dm.vals2[1])
    local audit_ok = L.is_joff and (tr == 0) or
      (L.is_default and tr > 0 and a.valid and a.nastore >= 1 and
       a.nbarrier >= 1 and a.nalloc == 0 and a.nforbid == 0)
    L.info(probe, "gc_roots_baseline_audit", "tr=" .. tostring(a.tr) ..
      ",nins=" .. tostring(a.nins) .. ",astore=" .. tostring(a.nastore) ..
      ",bar=" .. tostring(a.nbarrier) .. ",alloc=" .. tostring(a.nalloc) ..
      ",forbid=" .. tostring(a.nforbid))
    L.crit(probe, "P11", "accepted_trace_barrier_audit", audit_ok and sem_ok,
      "baseline_plain_audit=" .. tostring(audit_ok) .. ";sem=" .. tostring(sem_ok))
    return
  end
  local okc = meta.okc == true
  local identity = okc and meta.res == meta.f and
                   (debug.getinfo(meta.f, "S").what == "Lua")
  local base_ok = okc and identity and sem_ok and m2_clean(m2) and vm_clean(vm) and
                  dm.d_compile.js.callframe_compiled == 1 and
                  dm.d_compile.js.callframe_rejects == 0
  local reason = base_ok and "gc_roots_weak_exact" or
    ("gc_roots_bad:okc=" .. tostring(okc) .. ";identity=" .. tostring(identity) ..
     ";sem=" .. tostring(sem_ok) .. ";m2=" .. L.fmt_m2(m2) ..
     ";vm=" .. L.fmt_vm(vm) .. ";cerr=" .. tostring(meta.cerr))
  if base_ok and L.is_default then
    if tr <= 0 then base_ok = false; reason = "default_trace_missing"
    elseif js.callframe_built < 1 then base_ok = false; reason = "callframe_built_missing" end
  elseif base_ok and L.is_joff then
    if tr ~= 0 then base_ok = false; reason = "joff_trace_present"
    elseif js.callframe_built ~= 0 then base_ok = false; reason = "joff_callframe_built_nonzero" end
  end
  L.crit(probe, "P5", "gc_roots_keep_weak_exact", base_ok,
    reason .. ";tr=" .. tostring(tr) .. ";js=" .. L.fmt_js(js))

  local f = dm.runvals and dm.runvals[1] or dm.vals2[1]
  local a = L.audit_trace(f)
  L.info(probe, "gc_roots_audit", "tr=" .. tostring(a.tr) ..
    ",nins=" .. tostring(a.nins) .. ",astore=" .. tostring(a.nastore) ..
    ",hstore=" .. tostring(a.nhstore) .. ",bar=" .. tostring(a.nbarrier) ..
    ",alloc=" .. tostring(a.nalloc) .. ",forbid=" .. tostring(a.nforbid) ..
    ",bad=" .. tostring(a.bad_rows))
  local audit_ok
  local audit_reason
  if L.is_default then
    audit_ok = a.valid and a.nastore >= 1 and a.nbarrier >= 1 and
               a.nalloc == 0 and a.nforbid == 0 and a.bad_rows == 0
    audit_reason = audit_ok and "barrier_present_no_alloc_no_forbid" or
      ("audit_bad:tr=" .. tostring(a.tr) .. ";nins=" .. tostring(a.nins) ..
       ";astore=" .. tostring(a.nastore) .. ";bar=" .. tostring(a.nbarrier) ..
       ";alloc=" .. tostring(a.nalloc) .. ";forbid=" .. tostring(a.nforbid) ..
       ";bad=" .. tostring(a.bad_rows))
  else
    audit_ok = (tr == 0) and (a.tr == 0)
    audit_reason = audit_ok and "joff_trace_absent" or "joff_trace_present"
  end
  L.crit(probe, "P11", "accepted_trace_barrier_audit", audit_ok and base_ok,
    audit_reason .. ";base=" .. tostring(base_ok))
end)

-- P5 runtime weak/finalizer admission rejects pre-effect with token 9.
local function runtime_token_case(tag, src, runner, want_r)
  L.guard(probe, tag, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        local f = vals[1]
        local okc, res, cerr = L.compile_callframe(f)
        meta.okc = okc; meta.res = res; meta.cerr = cerr; meta.f = f
        return nil
      end
    end
    local o1, o2, dm = L.dual_run(probe, "p5_" .. tag, src, runner, prepare)
    L.sem(probe, "runtime_" .. tag, o2)
    if L.is_oracle then return end
    local sem_ok = (o1 == o2) and (o2:find("|inv=true", 1, true) ~= nil)
    local m2 = dm.d_run.m2
    local vm = dm.d_run.vm
    local js = dm.d_run.js
    local tr = dm.tr_after
    if L.is_baseline then
      L.crit(probe, "P5", tag .. "_token9_pre_effect", false,
        "baseline_no_callframe_runtime_guard;sem=" .. tostring(sem_ok) ..
        ";tr=" .. tostring(tr))
      return
    end
    local okc = meta.okc == true
    local identity = okc and meta.res == meta.f and
                     (debug.getinfo(meta.f, "S").what == "Lua")
    local pass = okc and identity and sem_ok and m2_clean(m2) and
                 vm.black == 0 and vm.penalty == 0 and
                 tr == 0 and dm.d_compile.js.callframe_compiled == 1 and
                 dm.d_compile.js.callframe_rejects == 0
    local reason = pass and "runtime_guard_pre_effect_exact" or
      ("runtime_bad:okc=" .. tostring(okc) .. ";identity=" .. tostring(identity) ..
       ";sem=" .. tostring(sem_ok) .. ";m2=" .. L.fmt_m2(m2) ..
       ";vm=" .. L.fmt_vm(vm) .. ";tr=" .. tostring(tr) ..
       ";token=" .. tostring(js.last_reject_token) .. ";cerr=" .. tostring(meta.cerr))
    if pass and L.is_default then
      if js.last_reject_token ~= 9 then
        pass = false; reason = "runtime_token_not_9:" .. tostring(js.last_reject_token)
      end
    end
    L.info(probe, tag .. "_token", js.last_reject_token)
    L.crit(probe, "P5", tag .. "_token9_pre_effect", pass, reason)
  end)
end

runtime_token_case("weak_runtime", SRC_WEAK_RUNTIME, weak_runtime_runner, 300)
runtime_token_case("finalizer_runtime", SRC_FINALIZER_RUNTIME,
                   finalizer_runtime_runner, 1800)

-- P10 plain official inlined-frame snapshot control.
L.guard(probe, "plain_inline_frame", function()
  local o1, o2, dm = L.dual_run(probe, "p10_plain_frame", SRC_PLAIN_FRAMED,
                                framed_runner, nil)
  L.sem(probe, "plain_inline_frame_sem", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2) and (o2:find("|inv=true", 1, true) ~= nil)
  local tr = dm.tr_after
  local f = dm.runvals and dm.runvals[1] or dm.vals2[1]
  local a = L.audit_frame_snapshots(f)
  L.info(probe, "plain_frame_snapshots", L.frame_string(a))
  local pass
  local reason
  if L.is_default then
    pass = sem_ok and tr > 0 and a.valid and a.frame_entries > 0 and
           a.snaps_with_frame > 0
    reason = pass and "plain_official_inline_frame_snapshots" or
      ("plain_frame_bad:sem=" .. tostring(sem_ok) ..
       ";trace=" .. L.frame_string(a))
  else
    pass = sem_ok and tr == 0 and a.tr == 0
    reason = pass and "joff_plain_frame_absent" or
      ("joff_plain_frame_bad:sem=" .. tostring(sem_ok) ..
       ";trace=" .. L.frame_string(a))
  end
  L.crit(probe, "P10", "plain_inline_frame_snapshots", pass, reason)
end)

-- P10 opt-in callframe identity + real frame snapshots.
L.guard(probe, "callframe_frame", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle and not L.is_baseline then
    prepare = function(vals)
      local f = vals[1]
      local okc, res, cerr = L.compile_callframe(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr; meta.f = f
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p10_callframe_frame",
                                SRC_PLAIN_FRAMED, framed_runner, prepare)
  L.sem(probe, "callframe_frame_sem", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2) and (o2:find("|inv=true", 1, true) ~= nil)
  if L.is_baseline then
    L.crit(probe, "P10", "callframe_frame_identity_snapshots", false,
      "baseline_no_callframe_api;sem=" .. tostring(sem_ok))
    return
  end
  local okc = meta.okc == true
  local identity = okc and meta.res == meta.f and
                   (debug.getinfo(meta.f, "S").what == "Lua")
  local m2 = dm.d_run.m2
  local vm = dm.d_run.vm
  local js = dm.d_run.js
  local tr = dm.tr_after
  local f = dm.runvals and dm.runvals[1] or dm.vals2[1]
  local a = L.audit_frame_snapshots(f)
  L.info(probe, "callframe_frame_snapshots", L.frame_string(a))
  local pass = okc and identity and sem_ok and m2_clean(m2) and vm_clean(vm) and
               dm.d_compile.js.callframe_compiled == 1 and
               dm.d_compile.js.callframe_rejects == 0
  local reason = pass and "callframe_frame_identity" or
    ("callframe_frame_bad:okc=" .. tostring(okc) .. ";identity=" .. tostring(identity) ..
     ";sem=" .. tostring(sem_ok) .. ";m2=" .. L.fmt_m2(m2) ..
     ";vm=" .. L.fmt_vm(vm) .. ";cerr=" .. tostring(meta.cerr))
  if pass and L.is_default then
    pass = tr > 0 and a.valid and a.frame_entries > 0 and a.snaps_with_frame > 0
    reason = pass and ("callframe_frame_snapshots_present:" .. L.frame_string(a)) or
      ("callframe_frame_snapshots_missing:" .. L.frame_string(a))
  elseif pass and L.is_joff then
    pass = (tr == 0) and (a.tr == 0) and js.callframe_built == 0
    reason = pass and "joff_callframe_frame_trace_absent" or
      ("joff_callframe_frame_bad:tr=" .. tostring(tr) ..
       ";js=" .. L.fmt_js(js))
  end
  L.crit(probe, "P10", "callframe_frame_identity_snapshots", pass, reason)
end)

-- P10 accepted trace stack/traceback parity with no wrapper C frame.
L.guard(probe, "accepted_traceback", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle and not L.is_baseline then
    prepare = function(vals)
      local f = vals[1]
      local okc, res, cerr = L.compile_callframe(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr; meta.f = f
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p10_frame_trace", SRC_FRAME_TRACE,
                                frame_trace_runner, prepare)
  L.sem(probe, "accepted_traceback_sem", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  if L.is_baseline then
    L.crit(probe, "P10", "accepted_traceback_no_wrapper_frame", false,
      "baseline_no_callframe_api;sem=" .. tostring(sem_ok))
    return
  end
  local okc = meta.okc == true
  local identity = okc and meta.res == meta.f and
                   (debug.getinfo(meta.f, "S").what == "Lua")
  local m2 = dm.d_run.m2
  local vm = dm.d_run.vm
  local js = dm.d_run.js
  local tr = dm.tr_after
  local extra_c = select(2, o2:gsub("%[C%]: at 0xHEX", "")) -
                  select(2, o1:gsub("%[C%]: at 0xHEX", ""))
  local pass = okc and identity and sem_ok and extra_c == 0 and
               m2_clean(m2) and vm.black == 0 and vm.penalty == 0 and
               dm.d_compile.js.callframe_compiled == 1 and
               dm.d_compile.js.callframe_rejects == 0
  local reason = pass and "accepted_traceback_exact_no_wrapper_frame" or
    ("accepted_tb_bad:okc=" .. tostring(okc) .. ";identity=" .. tostring(identity) ..
     ";sem=" .. tostring(sem_ok) .. ";extra_c=" .. tostring(extra_c) ..
     ";m2=" .. L.fmt_m2(m2) .. ";vm=" .. L.fmt_vm(vm) ..
     ";cerr=" .. tostring(meta.cerr))
  if pass and L.is_default then
    pass = tr > 0 and js.callframe_built >= 1
    reason = pass and "default_accepted_traceback_parity" or
      ("default_traceback_guard_bad:tr=" .. tostring(tr) .. ";js=" .. L.fmt_js(js))
  elseif pass and L.is_joff then
    pass = tr == 0 and js.callframe_built == 0
    reason = pass and "joff_accepted_traceback_parity" or "joff_trace_present"
  end
  L.info(probe, "frame_trace_tb", L.tb_counts(o2))
  L.crit(probe, "P10", "accepted_traceback_no_wrapper_frame", pass, reason)
end)

-- P11 pre-effect negative workloads. All must reject with explicit v5 token
-- before any effect, no trace, exact interpreter semantics once.
local REJECT_WORKLOADS = {
  {
    name = "allocation", crit = "reject_pre_effect_allocation",
    src = [[
local effects = 0
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    effects = effects + 1
    local o = { i }
    acc = acc + o[1]
    i = i + 1
  end
  return acc
end
return f, function() return effects end
]],
  },
  {
    name = "metamethod", crit = "reject_pre_effect_metamethod",
    src = [[
local effects = 0
local mt = { __index = function(t, k) return k + 100 end }
local function f(n)
  local t = setmetatable({}, mt)
  local i = 1
  local acc = 0
  while i <= n do
    effects = effects + 1
    acc = acc + t[i]
    i = i + 1
  end
  return acc
end
return f, function() return effects end
]],
  },
  {
    name = "c_call", crit = "reject_pre_effect_c_call",
    src = [[
local effects = 0
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    effects = effects + 1
    acc = acc + math.floor(i * 1.5)
    i = i + 1
  end
  return acc
end
return f, function() return effects end
]],
  },
  {
    name = "coroutine", crit = "reject_pre_effect_coroutine",
    src = [[
local effects = 0
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    effects = effects + 1
    local co = coroutine.create(function(x) return x + 1 end)
    local ok, v = coroutine.resume(co, i)
    acc = acc + v
    i = i + 1
  end
  return acc
end
return f, function() return effects end
]],
  },
  {
    name = "vararg", crit = "reject_pre_effect_vararg",
    src = [[
local effects = 0
local function g(...)
  local s = 0
  for i = 1, select("#", ...) do s = s + select(i, ...) end
  return s
end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    effects = effects + 1
    acc = acc + g(i, i + 1)
    i = i + 1
  end
  return acc
end
return f, function() return effects end
]],
  },
  {
    name = "ffi", crit = "reject_pre_effect_ffi",
    src = [[
local ffi = require("ffi")
local effects = 0
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    effects = effects + 1
    local p = ffi.new("int[1]", i)
    acc = acc + p[0]
    i = i + 1
  end
  return acc
end
return f, function() return effects end
]],
  },
}

local function getter_zero(vals)
  if type(vals[2]) ~= "function" then return false, "no_getter" end
  local ok, a, b, c, d = pcall(vals[2])
  if not ok then return false, "getter_error" end
  if tonumber(a or 0) ~= 0 or tonumber(b or 0) ~= 0 or
     tonumber(c or 0) ~= 0 or tonumber(d or 0) ~= 0 then
    return false, "nonzero:" .. tostring(a) .. "," .. tostring(b) ..
                   "," .. tostring(c) .. "," .. tostring(d)
  end
  return true, "zero"
end

local function workload_runner(vals)
  local f, get = vals[1], vals[2]
  local ok, r1, r2, r3 = pcall(f, 10)
  collectgarbage("collect")
  collectgarbage("collect")
  local e1, e2, e3 = get()
  return "ok=" .. tostring(ok) .. "|r1=" .. L.stable(r1) ..
         "|r2=" .. L.stable(r2) .. "|r3=" .. L.stable(r3) ..
         "|e=" .. tostring(e1) .. "," .. tostring(e2) .. "," .. tostring(e3)
end

-- P5 compile-time reject of old weak/finalizer write workloads.
local P5_REJECT = {
  {
    tag = "weak_compile",
    crit = "weak_compile_reject_pre_effect",
    src = [[
local effects = 0
local function make()
  local weak = {}
  setmetatable(weak, { __mode = "v" })
  local function f(n)
    local i = 1
    local acc = 0
    while i <= n do
      effects = effects + 1
      weak[i] = { tag = i }
      acc = acc + i
      i = i + 1
    end
    return acc, weak
  end
  return f, function() return effects end
end
return make()
]],
  },
  {
    tag = "finalizer_compile",
    crit = "finalizer_compile_reject_pre_effect",
    src = [[
local effects = 0
local finals = 0
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    effects = effects + 1
    local o = newproxy(true)
    getmetatable(o).__gc = function() finals = finals + 1 end
    o = nil
    acc = acc + i
    i = i + 1
  end
  return acc
end
return f, function() return effects, finals end
]],
  },
}

local function run_reject_like(name, crit_phase, crit_name, src, runner, p5mode)
  L.guard(probe, name, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        meta.f = vals[1]
        meta.eff0_ok = getter_zero(vals)
        local okc, res, cerr = L.compile_callframe(vals[1])
        meta.okc = okc; meta.res = res; meta.cerr = cerr
        meta.eff1_ok, meta.eff1_reason = getter_zero(vals)
        if not okc then pcall(L.jit.off) end
        return nil
      end
    end
    local o1, o2, dm = L.dual_run(probe, "rej_" .. name, src, runner, prepare)
    L.sem(probe, "reject_" .. name .. "_sem", o2)
    if L.is_oracle then return end
    local sem_ok = (o1 == o2)
    if L.is_baseline then
      L.crit(probe, crit_phase, crit_name, false,
        "baseline_no_callframe_reject_api;sem=" .. tostring(sem_ok))
      return
    end
    local okc = meta.okc == true
    local explicit = (not okc) and L.is_explicit_reject(tostring(meta.cerr), true)
    local m2 = dm.d_run.m2
    local vm = dm.d_run.vm
    local js = dm.d_run.js
    local tr = dm.tr_after
    local zero_ok = meta.eff0_ok and meta.eff1_ok
    local pass = explicit and zero_ok and sem_ok and m2_clean(m2) and
                 vm_clean(vm) and tr == 0 and
                 dm.d_compile.js.callframe_rejects >= 1 and
                 dm.d_compile.js.callframe_compiled == 0
    local reason = pass and "explicit_pre_effect_reject_semantics_once" or
      ("reject_bad:okc=" .. tostring(okc) .. ";explicit=" .. tostring(explicit) ..
       ";zero=" .. tostring(zero_ok) .. ";sem=" .. tostring(sem_ok) ..
       ";m2=" .. L.fmt_m2(m2) .. ";vm=" .. L.fmt_vm(vm) ..
       ";tr=" .. tostring(tr) .. ";cerr=" .. tostring(meta.cerr) ..
       ";eff=" .. tostring(meta.eff1_reason))
    L.info(probe, name .. "_compile_js", L.fmt_js(dm.d_compile.js))
    L.crit(probe, crit_phase, crit_name, pass, reason)
  end)
end

for _, w in ipairs(REJECT_WORKLOADS) do
  run_reject_like("p11_" .. w.name, "P11", w.crit, w.src, workload_runner, false)
end
for _, w in ipairs(P5_REJECT) do
  run_reject_like("p5_" .. w.tag, "P5", w.crit, w.src, workload_runner, true)
end

L.finish(probe)
