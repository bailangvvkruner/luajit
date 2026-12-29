-- Verifier-owned CP5 #2 (M10) P2/P3 one-time effect and resume-PC probes.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
local probe = "probe_resume"
L.header(probe)

local SRC_RESUME = [[
local function helper(i) return i * 3 end
local function f(n, fail_at)
  local t = {0,0,0,0,0,0,0,0}
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    t[5] = (t[5] * 3 + 1) % 1000003
    t[8] = t[8] + 1
    local v = helper(i)
    t[2] = t[2] + 2
    t[6] = (t[6] * 3 + 2) % 1000003
    if i == fail_at then
      t[3] = t[3] + 1000
    end
    t[4] = t[4] + 1
    t[7] = (t[7] * 3 + 3) % 1000003
    acc = acc + v
    i = i + 1
  end
  return acc, t, t[8]
end
return f
]]

local SRC_ORDER = [[
local function helper(i) return (i * 7 + 3) % 97 end
local function f(n)
  local t = {}
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = (t[i] or 0) + 1
    t[200] = (t[200] or 0) + 1
    acc = acc + helper(i)
    t[201] = (t[201] or 0) + 2
    i = i + 1
  end
  return acc, t
end
return f
]]

local SRC_ERROR_AFTER_EFFECT = [[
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

local function resume_runner(vals)
  local acc, t, marker = vals[1](100, 80)
  local inv = (acc == 15150) and (t[1] == 100) and (t[2] == 200) and
              (t[3] == 1000) and (t[4] == 100) and (t[8] == 100) and
              (t[5] > 0) and (t[6] > 0) and (t[7] > 0) and (marker == 100)
  return "acc=" .. tostring(acc) .. "|t=" .. table.concat(t, ",") ..
         "|m=" .. tostring(marker) .. "|inv=" .. tostring(inv)
end

local function order_runner(vals)
  local r1, t1 = vals[1](200)
  local r2, t2 = vals[1](20)
  local inv = (t1[1] == 1) and (t1[200] == 201) and (t1[201] == 400) and
              (t2[1] == 1) and (t2[200] == 20) and (t2[201] == 40) and
              (r1 ~= nil) and (r2 ~= nil)
  return "r1=" .. tostring(r1) .. "|t1=" .. tostring(t1[1]) .. "," ..
         tostring(t1[200]) .. "," .. tostring(t1[201]) ..
         "|r2=" .. tostring(r2) .. "|t2=" .. tostring(t2[1]) .. "," ..
         tostring(t2[200]) .. "," .. tostring(t2[201]) ..
         "|inv=" .. tostring(inv)
end

local function error_effect_runner(vals)
  local warm_a, warm_t = vals[1](100, 0)
  local got_count = -1
  local function handler(e)
    for lvl = 2, 16 do
      local i = 1
      while true do
        local name, val = debug.getlocal(lvl, i)
        if not name then break end
        if name == "t" and type(val) == "table" then
          got_count = tonumber(val[1]) or -1
          break
        end
        i = i + 1
      end
      if got_count >= 0 then break end
    end
    return tostring(e)
  end
  local ok, err = xpcall(function() return vals[1](200, "bad") end, handler)
  return "warm=" .. tostring(warm_a) .. "," .. tostring(warm_t) ..
         "|ok=" .. tostring(ok) .. "|err=" .. tostring(err) ..
         "|count=" .. tostring(got_count)
end

local function m2_clean(d)
  return d.midfallbacks == 0 and d.deopts == 0 and d.executed == 0 and
         d.xi_insns == 0
end

local function vm_clean(v)
  return v.abort == 0 and v.black == 0 and v.penalty == 0
end

-- P2/P3: effect-then-guard-failure sentinels and exact resume PC.
L.guard(probe, "resume_guard", function()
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
  local o1, o2, dm = L.dual_run(probe, "p2_resume_guard", SRC_RESUME,
                                resume_runner, prepare)
  L.sem(probe, "resume_guard_seq", o2)
  if L.is_oracle then return end
  if L.is_baseline then
    local sem_ok = (o1 == o2) and (o2:find("|inv=true", 1, true) ~= nil)
    local tr = dm.tr_after
    local vm = dm.d_run.vm
    local pass = sem_ok and vm_clean(vm)
    local reason = pass and "baseline_plain_resume_match" or "baseline_plain_resume_bad"
    if L.is_default then
      if pass and tr <= 0 then pass = false; reason = "baseline_default_trace_missing" end
    else
      if pass and tr ~= 0 then pass = false; reason = "baseline_joff_trace_present" end
    end
    L.crit(probe, "P2", "effect_no_replay_invariants", pass,
      reason .. ";sem=" .. tostring(sem_ok) .. ";tr=" .. tostring(tr) ..
      ";vm=" .. L.fmt_vm(vm))
    L.crit(probe, "P3", "post_effect_resume_pc", pass,
      reason .. ";tr=" .. tostring(tr))
    return
  end
  local okc = meta.okc == true
  local cerr = tostring(meta.cerr)
  local identity = okc and meta.res == meta.f and
                   (debug.getinfo(meta.f, "S").what == "Lua")
  local sem_ok = (o1 == o2) and (o2:find("|inv=true", 1, true) ~= nil)
  local m2 = dm.d_run.m2
  local vm = dm.d_run.vm
  local js = dm.d_run.js
  local tr = dm.tr_after
  local pass = okc and identity and sem_ok and m2_clean(m2) and vm_clean(vm) and
               dm.d_compile.js.callframe_compiled == 1 and
               dm.d_compile.js.callframe_rejects == 0
  local reason = pass and "accepted_guard_exit_sentinel_exact" or
    ("resume_bad:okc=" .. tostring(okc) .. ";identity=" .. tostring(identity) ..
     ";sem=" .. tostring(sem_ok) .. ";m2=" .. L.fmt_m2(m2) ..
     ";vm=" .. L.fmt_vm(vm) .. ";cerr=" .. cerr)
  if pass and L.is_default then
    if tr <= 0 then pass = false; reason = "default_trace_missing"
    elseif js.callframe_built < 1 then pass = false; reason = "callframe_built_missing" end
  elseif pass and L.is_joff then
    if tr ~= 0 then pass = false; reason = "joff_trace_present"
    elseif js.callframe_built ~= 0 then pass = false; reason = "joff_callframe_built_nonzero" end
  end
  L.info(probe, "resume_tr", tr)
  L.crit(probe, "P2", "effect_no_replay_invariants", pass,
    reason .. ";tr=" .. tostring(tr) .. ";js=" .. L.fmt_js(js))
  L.crit(probe, "P3", "post_effect_resume_pc", pass,
    reason .. ";tr=" .. tostring(tr) .. ";js=" .. L.fmt_js(js))
end)

-- P2: two effect-PCs before/after callee call across independent calls.
L.guard(probe, "effect_order", function()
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
  local o1, o2, dm = L.dual_run(probe, "p2_effect_order", SRC_ORDER,
                                order_runner, prepare)
  L.sem(probe, "effect_order_two_calls", o2)
  if L.is_oracle then return end
  if L.is_baseline then
    local sem_ok = (o1 == o2) and (o2:find("|inv=true", 1, true) ~= nil)
    local tr = dm.tr_after
    local vm = dm.d_run.vm
    local pass = sem_ok and vm_clean(vm)
    local reason = pass and "baseline_plain_effect_order_match" or "baseline_plain_effect_order_bad"
    if L.is_default then
      if pass and tr <= 0 then pass = false; reason = "baseline_default_trace_missing" end
    else
      if pass and tr ~= 0 then pass = false; reason = "baseline_joff_trace_present" end
    end
    L.crit(probe, "P2", "effect_order_two_calls", pass,
      reason .. ";sem=" .. tostring(sem_ok) .. ";tr=" .. tostring(tr) ..
      ";vm=" .. L.fmt_vm(vm))
    return
  end
  local okc = meta.okc == true
  local cerr = tostring(meta.cerr)
  local identity = okc and meta.res == meta.f and
                   (debug.getinfo(meta.f, "S").what == "Lua")
  local sem_ok = (o1 == o2) and (o2:find("|inv=true", 1, true) ~= nil)
  local m2 = dm.d_run.m2
  local vm = dm.d_run.vm
  local js = dm.d_run.js
  local tr = dm.tr_after
  local pass = okc and identity and sem_ok and m2_clean(m2) and vm_clean(vm) and
               dm.d_compile.js.callframe_compiled == 1 and
               dm.d_compile.js.callframe_rejects == 0
  local reason = pass and "effect_order_once_exact" or
    ("effect_order_bad:okc=" .. tostring(okc) .. ";identity=" .. tostring(identity) ..
     ";sem=" .. tostring(sem_ok) .. ";m2=" .. L.fmt_m2(m2) ..
     ";vm=" .. L.fmt_vm(vm) .. ";cerr=" .. cerr)
  if pass and L.is_default then
    if tr <= 0 then pass = false; reason = "default_trace_missing"
    elseif js.callframe_built < 1 then pass = false; reason = "callframe_built_missing" end
  elseif pass and L.is_joff then
    if tr ~= 0 then pass = false; reason = "joff_trace_present"
    elseif js.callframe_built ~= 0 then pass = false; reason = "joff_callframe_built_nonzero" end
  end
  L.info(probe, "effect_order_tr", tr)
  L.crit(probe, "P2", "effect_order_two_calls", pass,
    reason .. ";tr=" .. tostring(tr) .. ";js=" .. L.fmt_js(js))
end)

-- P3: post-effect error unwinds once to pcall boundary without replay.
L.guard(probe, "error_after_effect", function()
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
  local o1, o2, dm = L.dual_run(probe, "p3_error_after_effect",
                                SRC_ERROR_AFTER_EFFECT, error_effect_runner,
                                prepare)
  L.sem(probe, "error_after_effect_once", o2)
  if L.is_oracle then return end
  if L.is_baseline then
    local sem_ok = (o1 == o2) and (o2:match("|ok=false") ~= nil) and
                   (o2:match("|count=1$") ~= nil)
    local tr = dm.tr_after
    local vm = dm.d_run.vm
    local pass = sem_ok and vm.black == 0 and vm.penalty == 0
    local reason = pass and "baseline_plain_error_once" or "baseline_plain_error_bad"
    if L.is_default then
      if pass and tr <= 0 then pass = false; reason = "baseline_default_trace_missing" end
    else
      if pass and tr ~= 0 then pass = false; reason = "baseline_joff_trace_present" end
    end
    L.crit(probe, "P3", "error_after_effect_unwind_once", pass,
      reason .. ";sem=" .. tostring(sem_ok) .. ";tr=" .. tostring(tr) ..
      ";vm=" .. L.fmt_vm(vm))
    return
  end
  local okc = meta.okc == true
  local cerr = tostring(meta.cerr)
  local identity = okc and meta.res == meta.f and
                   (debug.getinfo(meta.f, "S").what == "Lua")
  local sem_ok = (o1 == o2) and (o2:match("|ok=false") ~= nil) and
                 (o2:match("|count=1$") ~= nil)
  local m2 = dm.d_run.m2
  local vm = dm.d_run.vm
  local js = dm.d_run.js
  local tr = dm.tr_after
  local pass = okc and identity and sem_ok and m2_clean(m2) and
               vm.black == 0 and vm.penalty == 0 and
               dm.d_compile.js.callframe_compiled == 1 and
               dm.d_compile.js.callframe_rejects == 0
  local reason = pass and "error_after_effect_unwound_once" or
    ("error_effect_bad:okc=" .. tostring(okc) .. ";identity=" .. tostring(identity) ..
     ";sem=" .. tostring(sem_ok) .. ";m2=" .. L.fmt_m2(m2) ..
     ";vm=" .. L.fmt_vm(vm) .. ";cerr=" .. cerr)
  if pass and L.is_default then
    if tr <= 0 then pass = false; reason = "default_trace_missing"
    elseif js.callframe_built < 1 then pass = false; reason = "callframe_built_missing" end
  elseif pass and L.is_joff then
    if tr ~= 0 then pass = false; reason = "joff_trace_present"
    elseif js.callframe_built ~= 0 then pass = false; reason = "joff_callframe_built_nonzero" end
  end
  L.info(probe, "error_effect_tr", tr)
  L.crit(probe, "P3", "error_after_effect_unwind_once", pass,
    reason .. ";tr=" .. tostring(tr) .. ";js=" .. L.fmt_js(js))
end)


-- P6: numeric/primitive caller/callee USETV/USETN/USETP acceptance with
-- official trace/USTORE audit, closure swap pre-effect once, and string/
-- non-primitive USETS rejection token 13 before trace/effect.
local function p6_m2_clean(d)
  return d.midfallbacks == 0 and d.deopts == 0 and d.executed == 0 and
         d.xi_insns == 0
end

local function p6_vm_clean(v)
  return v.abort == 0 and v.black == 0 and v.penalty == 0
end

local function p6_accept_case(tag, crit_name, src, runner, want_ustore,
                              extra_fn)
  L.guard(probe, tag, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        local f = vals[1]
        meta.f = f
        local okc, res, cerr = L.compile_callframe(f)
        meta.okc = okc; meta.res = res; meta.cerr = cerr
        return nil
      end
    elseif L.is_baseline then
      prepare = function(vals)
        meta.f = vals[1]
        return nil
      end
    end
    local o1, o2, dm = L.dual_run(probe, "p6_" .. tag, src, runner, prepare)
    L.sem(probe, tag .. "_sem", o2)
    if L.is_oracle then return end
    if L.is_baseline then
      L.crit(probe, "P6", crit_name, false,
        "baseline_no_callframe_api;sem=" .. tostring(o1 == o2))
      return
    end
    local okc = meta.okc == true
    local identity = okc and meta.res == meta.f and
                     (debug.getinfo(meta.f, "S").what == "Lua")
    local sem_ok = (o1 == o2)
    local m2 = dm.d_run.m2
    local vm = dm.d_run.vm
    local js_comp = dm.d_compile.js
    local js_run = dm.d_run.js
    local tr = dm.tr_after
    local f = dm.runvals and dm.runvals[1] or dm.vals2[1]
    local a = L.audit_trace(f)
    local pass = okc and identity and sem_ok and p6_m2_clean(m2) and
                 p6_vm_clean(vm) and
                 js_comp.callframe_compiled == 1 and
                 js_comp.callframe_rejects == 0
    local reason = pass and "primitive_uset_accept_semantics_exact" or
      ("uset_bad:okc=" .. tostring(okc) .. ";identity=" .. tostring(identity) ..
       ";sem=" .. tostring(sem_ok) .. ";m2=" .. L.fmt_m2(m2) ..
       ";vm=" .. L.fmt_vm(vm) .. ";js_comp=" .. L.fmt_js(js_comp) ..
       ";cerr=" .. tostring(meta.cerr))
    if pass and L.is_default then
      if tr <= 0 then pass = false; reason = "default_trace_missing"
      elseif js_run.callframe_built < 1 then
        pass = false; reason = "callframe_built_missing"
      elseif not a.valid then
        pass = false; reason = "trace_ir_audit_invalid"
      elseif a.nustore < want_ustore then
        pass = false; reason = "ustore_missing:" .. tostring(a.nustore) ..
          "<" .. tostring(want_ustore)
      elseif a.bad_rows ~= 0 or a.nforbid ~= 0 then
        pass = false; reason = "forbidden_ir_rows:" .. tostring(a.nforbid) ..
          ";bad=" .. tostring(a.bad_rows)
      end
      if pass then reason = "accepted_trace_ustore=" .. tostring(a.nustore) .. "_semantics_exact" end
    elseif pass and L.is_joff then
      if tr ~= 0 then pass = false; reason = "joff_trace_present"
      elseif js_run.callframe_built ~= 0 then
        pass = false; reason = "joff_callframe_built_nonzero"
      elseif a.tr ~= 0 then
        pass = false; reason = "joff_ir_trace_present"
      end
    end
    if pass and extra_fn then
      local exok, exreason = extra_fn(o1, o2, meta, dm)
      if not exok then
        pass = false; reason = "extra_assert_failed:" .. tostring(exreason)
      end
    end
    L.info(probe, tag .. "_audit", "tr=" .. tostring(a.tr) ..
      ",nins=" .. tostring(a.nins) .. ",ustore=" .. tostring(a.nustore) ..
      ",bar=" .. tostring(a.nbarrier) .. ",alloc=" .. tostring(a.nalloc) ..
      ",forbid=" .. tostring(a.nforbid) .. ",bad=" .. tostring(a.bad_rows))
    L.info(probe, tag .. "_js", L.fmt_js(dm.d_total.js))
    L.crit(probe, "P6", crit_name, pass, reason)
  end)
end

local SRC_P6_CALLEE_USET = [[
local counter = 0
local bias = 0
local flag = false
local function helper(x)
  counter = counter + 1
  bias = 4.5
  flag = true
  return x + counter + bias + (flag and 1 or 0)
end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, counter, bias, flag
end
return f
]]

local function p6_callee_runner(vals)
  local a, c, b, fl = vals[1](100)
  local a2, c2, b2, fl2 = vals[1](100)
  return "a=" .. tostring(a) .. "|c=" .. tostring(c) .. "|b=" ..
         tostring(b) .. "|fl=" .. tostring(fl) .. "|a2=" .. tostring(a2) ..
         "|c2=" .. tostring(c2) .. "|b2=" .. tostring(b2) ..
         "|fl2=" .. tostring(fl2)
end

p6_accept_case("callee_primitive", "callee_uset_primitive_accept_ustore",
  SRC_P6_CALLEE_USET, p6_callee_runner, 3, function(o1, o2, meta, dm)
    if o1 ~= o2 then return false, "oracle_sem_mismatch" end
    if not o2:find("|c=100|b=4.5|fl=true|a2=", 1, true) then
      return false, "callee_uset_state_first:" .. tostring(o2)
    end
    if not o2:find("|c2=200|b2=4.5|fl2=true", 1, true) then
      return false, "callee_uset_state_second:" .. tostring(o2)
    end
    return true, "ok"
  end)

local SRC_P6_CALLER_USET = [[
local k = 0
local bias = 0
local flag = true
local function helper(x) return x + 1 end
local function f(n)
  local i = 0
  local acc = 0
  while i < n do
    k = n
    bias = 4.5
    flag = false
    acc = acc + helper(i) + k + bias + (flag and 0 or 1)
    i = i + 1
  end
  return acc, k, bias, flag
end
return f
]]

local function p6_caller_runner(vals)
  local a, k, b, fl = vals[1](60)
  local a2, k2, b2, fl2 = vals[1](20)
  return "a=" .. tostring(a) .. "|k=" .. tostring(k) .. "|b=" ..
         tostring(b) .. "|fl=" .. tostring(fl) .. "|a2=" .. tostring(a2) ..
         "|k2=" .. tostring(k2) .. "|b2=" .. tostring(b2) ..
         "|fl2=" .. tostring(fl2)
end

p6_accept_case("caller_primitive", "caller_uset_primitive_accept_ustore",
  SRC_P6_CALLER_USET, p6_caller_runner, 3, function(o1, o2, meta, dm)
    if o1 ~= o2 then return false, "oracle_sem_mismatch" end
    if not o2:find("|k=60|b=4.5|fl=false|a2=", 1, true) then
      return false, "caller_uset_state_first:" .. tostring(o2)
    end
    if not o2:find("|k2=20|b2=4.5|fl2=false", 1, true) then
      return false, "caller_uset_state_second:" .. tostring(o2)
    end
    return true, "ok"
  end)

local SRC_P6_CLOSURE_SWAP = [[
local function make_helper(tag)
  local counter = 0
  local function helper(x)
    counter = counter + 1
    return x * 3 + tag
  end
  local function get() return counter end
  return helper, get
end
local function make_caller(h)
  local helper = h
  local function caller(n)
    local i = 1
    local acc = 0
    while i <= n do
      acc = acc + helper(i)
      i = i + 1
    end
    return acc
  end
  local function sethelper(v) helper = v end
  return caller, sethelper
end
local h1, g1 = make_helper(1)
local h2, g2 = make_helper(10)
local f, setf = make_caller(h1)
return f, setf, g1, g2, h2
]]

local function p6_swap_runner(vals)
  local f, setf, g1, g2, h2 = vals[1], vals[2], vals[3], vals[4], vals[5]
  local warm = f(80)
  local old_warm = g1()
  setf(h2)
  local after = f(80)
  local old_after = g1()
  local new_after = g2()
  return "warm=" .. tostring(warm) .. "|old_warm=" .. tostring(old_warm) ..
         "|after=" .. tostring(after) .. "|old_after=" .. tostring(old_after) ..
         "|new_after=" .. tostring(new_after)
end

p6_accept_case("closure_swap", "closure_swap_pre_effect_once",
  SRC_P6_CLOSURE_SWAP, p6_swap_runner, 1, function(o1, o2, meta, dm)
    if o1 ~= o2 then return false, "oracle_sem_mismatch" end
    if not o2:find("|old_warm=80|", 1, true) then
      return false, "old_warm_not_80:" .. tostring(o2)
    end
    if not o2:find("|old_after=80|new_after=80", 1, true) then
      return false, "swap_replay_or_stale:" .. tostring(o2)
    end
    if dm.d_compile.js.callframe_compiled ~= 1 or
       dm.d_compile.js.callframe_rejects ~= 0 then
      return false, "compile_stats"
    end
    return true, "ok"
  end)

local SRC_P6_CALLER_USETS = [[
local s = "a"
local function helper(x) return x + 1 end
local function f(n, v)
  local i = 0
  local acc = 0
  while i < n do
    s = v
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, s
end
local function get() return s end
return f, get
]]

local function p6_usets_runner(vals)
  local a, s = vals[1](40, "b")
  return "a=" .. tostring(a) .. "|s=" .. tostring(s) .. "|get=" ..
         tostring(vals[2]())
end

local function p6_reject_case(tag, crit_name, src, runner)
  L.guard(probe, tag, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        local f = vals[1]
        meta.f = f
        local okc, res, cerr = L.compile_callframe(f)
        meta.okc = okc; meta.res = res; meta.cerr = cerr
        if not okc then pcall(L.jit.off) end
        return nil
      end
    elseif L.is_baseline then
      prepare = function(vals) meta.f = vals[1]; return nil end
    end
    local o1, o2, dm = L.dual_run(probe, "p6_" .. tag, src, runner, prepare)
    L.sem(probe, tag .. "_sem", o2)
    if L.is_oracle then return end
    if L.is_baseline then
      L.crit(probe, "P6", crit_name, false,
        "baseline_no_callframe_api;sem=" .. tostring(o1 == o2))
      return
    end
    local okc = meta.okc == true
    local explicit = (not okc) and
      L.is_explicit_reject(tostring(meta.cerr), true)
    local token_ok = (dm.d_compile.js.last_reject_token == 13)
    local cerr = tostring(meta.cerr)
    local pfx_ok = cerr:find("XI_CF_REJ_UPVALUEJOIN", 1, true) ~= nil
    local m2 = dm.d_run.m2
    local vm = dm.d_run.vm
    local tr = dm.tr_after
    local pass = (not okc) and explicit and pfx_ok and token_ok and
                 (o1 == o2) and p6_m2_clean(m2) and p6_vm_clean(vm) and
                 tr == 0 and
                 dm.d_compile.js.callframe_rejects >= 1 and
                 dm.d_compile.js.callframe_compiled == 0
    local reason = pass and "usets_reject_token13_pre_effect_parity" or
      ("usets_reject_bad:okc=" .. tostring(okc) .. ";explicit=" ..
       tostring(explicit) .. ";pfx=" .. tostring(pfx_ok) .. ";token=" ..
       tostring(dm.d_compile.js.last_reject_token) ..
       ";sem=" .. tostring(o1 == o2) .. ";m2=" .. L.fmt_m2(m2) ..
       ";vm=" .. L.fmt_vm(vm) .. ";tr=" .. tostring(tr) ..
       ";js_comp=" .. L.fmt_js(dm.d_compile.js) .. ";cerr=" .. cerr)
    L.info(probe, tag .. "_js_compile", L.fmt_js(dm.d_compile.js))
    L.crit(probe, "P6", crit_name, pass, reason)
  end)
end

p6_reject_case("caller_usets", "caller_usets_reject_token13_pre_effect",
  SRC_P6_CALLER_USETS, p6_usets_runner)

local SRC_P6_CALLEE_USETS = [[
local s = "a"
local function helper(x, v)
  s = v
  return x + 1
end
local function f(n, v)
  local i = 0
  local acc = 0
  while i < n do
    acc = acc + helper(i, v)
    i = i + 1
  end
  return acc
end
local function get() return s end
return f, get
]]

local function p6_callee_usets_runner(vals)
  local a = vals[1](40, "b")
  return "a=" .. tostring(a) .. "|get=" .. tostring(vals[2]())
end

p6_reject_case("callee_usets", "callee_usets_reject_token13_pre_effect",
  SRC_P6_CALLEE_USETS, p6_callee_usets_runner)

local SRC_P6_PARAM_STR = [[
local k = 0
local function helper(x) return x + 1 end
local function f(n, v)
  local i = 0
  local acc = 0
  while i < n do
    k = v
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, k
end
return f
]]

local function p6_param_str_runner(vals)
  local a, k = vals[1](100, "b")
  return "a=" .. tostring(a) .. "|k=" .. tostring(k)
end

L.guard(probe, "nonprimitive_param", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle and not L.is_baseline then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      local okc, res, cerr = L.compile_callframe(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      return nil
    end
  elseif L.is_baseline then
    prepare = function(vals) meta.f = vals[1]; return nil end
  end
  local o1, o2, dm = L.dual_run(probe, "p6_param_str",
                                SRC_P6_PARAM_STR, p6_param_str_runner, prepare)
  L.sem(probe, "param_str_sem", o2)
  if L.is_oracle then return end
  if L.is_baseline then
    L.crit(probe, "P6", "nonprimitive_param_runtime_token13", false,
      "baseline_no_callframe_api;sem=" .. tostring(o1 == o2))
    return
  end
  local okc = meta.okc == true
  local identity = okc and meta.res == meta.f and
                   (debug.getinfo(meta.f, "S").what == "Lua")
  local m2 = dm.d_run.m2
  local vm = dm.d_run.vm
  local js_comp = dm.d_compile.js
  local js_run = dm.d_run.js
  local tr = dm.tr_after
  local pass = okc and identity and (o1 == o2) and p6_m2_clean(m2) and
               p6_vm_clean(vm) and tr == 0 and
               js_comp.callframe_compiled == 1 and
               js_comp.callframe_rejects == 0 and
               js_run.callframe_built == 0
  local runtime_ok = true
  if pass and L.is_default then
    runtime_ok = (js_run.last_reject_token == 13)
  elseif pass and L.is_joff then
    -- With JIT disabled no trace/guard runs; compile identity and no trace
    -- are the only observable lane requirements.
    runtime_ok = (js_run.last_reject_token == 0)
  end
  pass = pass and runtime_ok
  local reason = pass and "nonprimitive_param_runtime_token13_pre_effect" or
    ("param_str_bad:okc=" .. tostring(okc) .. ";identity=" .. tostring(identity) ..
     ";sem=" .. tostring(o1 == o2) .. ";m2=" .. L.fmt_m2(m2) ..
     ";vm=" .. L.fmt_vm(vm) .. ";tr=" .. tostring(tr) ..
     ";runtime_ok=" .. tostring(runtime_ok) ..
     ";js_comp=" .. L.fmt_js(js_comp) .. ";js_run=" .. L.fmt_js(js_run) ..
     ";cerr=" .. tostring(meta.cerr))
  L.info(probe, "param_str_js_run", L.fmt_js(js_run))
  L.crit(probe, "P6", "nonprimitive_param_runtime_token13", pass, reason)
end)

L.finish(probe)
