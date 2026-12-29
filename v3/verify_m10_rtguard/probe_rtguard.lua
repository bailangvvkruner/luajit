-- Verifier-owned CP5 #2 runtime-target-guard P13 probe.
-- Independent fail-closed P13 criteria for the VM-level callframe entry guard:
-- non-primitive USET target at entry / after warm must reject pre-effect with
-- token 13, cf_rejects>=1, no callframe trace reuse/build and clean VM stats,
-- while persistent targets reject and numeric/primitive controls stay accepted.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
local probe = "probe_rtguard"
L.header(probe)

local function vm_clean(v)
  return v.abort == 0 and v.black == 0 and v.penalty == 0
end

local function vm_reason(v)
  return "abort=" .. tostring(v.abort) .. ",black=" .. tostring(v.black) ..
         ",penalty=" .. tostring(v.penalty)
end

local function js_reason(j)
  return "compiled=" .. tostring(j.callframe_compiled) ..
         ",cf_built=" .. tostring(j.callframe_built) ..
         ",cf_aborts=" .. tostring(j.callframe_aborts) ..
         ",cf_rejects=" .. tostring(j.callframe_rejects) ..
         ",tok=" .. tostring(j.last_reject_token)
end

local function norm_val(v)
  local t = type(v)
  if t == "table" then return "table" end
  if t == "nil" then return "nil" end
  if t == "string" then return string.format("%q", v) end
  return tostring(v)
end

local function token13_reject_js(j)
  return j.callframe_rejects >= 1 and j.last_reject_token == 13 and
         j.callframe_built == 0 and j.callframe_compiled == 0
end

local function compile_ok(meta)
  return meta.okc == true and meta.res == meta.f and
         (debug.getinfo(meta.f, "S").what == "Lua") and
         meta.comp_js and meta.comp_js.callframe_compiled == 1 and
         meta.comp_js.callframe_rejects == 0 and
         meta.comp_js.last_reject_token == 0
end

local function compile_reason(meta)
  return "okc=" .. tostring(meta.okc) .. ";identity=" ..
         tostring(meta.res == meta.f) .. ";comp=" ..
         (meta.comp_js and L.fmt_js(meta.comp_js) or "nil") ..
         ";cerr=" .. tostring(meta.cerr)
end

local function baseline_fail(name, o1, o2)
  L.crit(probe, "P13", name, false,
    "baseline_no_callframe_api;sem=" .. tostring(o1 == o2))
end

local function emit_info(name, comp, warm, run, warm_vm, run_vm, warm_tr, tr)
  L.info(probe, name .. "_stats",
    "comp=" .. (comp and L.fmt_js(comp) or "nil") ..
    "|warm=" .. (warm and L.fmt_js(warm) or "nil") ..
    "|run=" .. (run and L.fmt_js(run) or "nil") ..
    "|warm_vm=" .. (warm_vm and L.fmt_vm(warm_vm) or "nil") ..
    "|vm=" .. (run_vm and L.fmt_vm(run_vm) or "nil") ..
    "|warm_tr=" .. tostring(warm_tr) .. "|tr=" .. tostring(tr))
end

-- Loop USET-before-call (p30/p33 case1/p34 order 1).
local SRC_BEFORE = [[
local k = nil
local function helper(x) return x + 1 end
local function caller(n)
  local i = 0
  local sum = 0
  while i < n do
    k = 1
    sum = sum + helper(i)
    i = i + 1
  end
  return sum, k
end
local function setk(v) k = v end
local function getk() return k end
return caller, setk, getk
]]

-- Loop call-before-USET (p34 order 2).
local SRC_AFTER = [[
local k = nil
local function helper(x) return x + 1 end
local function caller(n)
  local i = 0
  local sum = 0
  while i < n do
    sum = sum + helper(i)
    k = 1
    i = i + 1
  end
  return sum, k
end
local function setk(v) k = v end
local function getk() return k end
return caller, setk, getk
]]

-- Mutated target persists at the call site (p33 cases 2/3).
local SRC_PERSIST = [[
local k = nil
local function helper(x) return x + 1 end
local function caller(n)
  local i = 0
  local sum = 0
  while i < n do
    if n > 1000000 then
      k = 1
    end
    sum = sum + helper(i)
    i = i + 1
  end
  return sum, k
end
local function setk(v) k = v end
local function getk() return k end
return caller, setk, getk
]]

-- Caller non-primitive parameter stored in the loop (p26/p37).
local SRC_PARAM_CALLER = [[
local k = 0
local function helper(x) return x + 1 end
local function caller(n, v)
  local i = 0
  local sum = 0
  while i < n do
    k = v
    sum = sum + helper(i)
    i = i + 1
  end
  return sum, k
end
local function getk() return k end
return caller, getk
]]

-- Callee non-primitive parameter stored to a shared upvalue (p26/p37).
local SRC_PARAM_CALLEE = [[
local bias = 0
local function helper(x, v)
  bias = v
  return x + 1
end
local function caller(n, v)
  local i = 0
  local sum = 0
  while i < n do
    sum = sum + helper(i, v)
    i = i + 1
  end
  return sum
end
local function getb() return bias end
return caller, getb
]]

-- Static loop-carried table USET shape (p30 loop_carried_table_usetv).
local SRC_LOOP_CARRIED_TABLE = [[
local k = 0
local t = {}
local function helper(x) return x + 1 end
local function caller(n)
  local i = 0
  local sum = 0
  local z = 0
  while i < n do
    k = z
    z = t
    sum = sum + helper(i)
    i = i + 1
  end
  return sum, k
end
local function getk() return k end
return caller, getk
]]

-- 1) Target non-primitive at function entry, overwritten before the call.
local function entry_case(name, src, val, n, expect_reject)
  L.guard(probe, "p13_" .. name, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        meta.f = vals[1]
        local okc, res, cerr = L.compile_callframe(vals[1])
        meta.okc = okc; meta.res = res; meta.cerr = cerr
        meta.comp_js = L.stats_js()
        L.statsreset()
        return nil
      end
    elseif L.is_baseline then
      prepare = function(vals) meta.f = vals[1]; return nil end
    end
    local runner = function(vals)
      vals[2](val)
      local ok, r, k = pcall(vals[1], n)
      return tostring(ok) .. ":" .. tostring(r) .. "," .. norm_val(k) ..
             "," .. norm_val(vals[3]())
    end
    local o1, o2, dm = L.dual_run(probe, "p13_" .. name, src, runner, prepare)
    L.sem(probe, "p13_" .. name, o2)
    if L.is_oracle then return end
    if L.is_baseline then baseline_fail(name, o1, o2); return end
    local comp = meta.comp_js
    local runjs = dm.d_run.js
    local runvm = dm.d_run.vm
    local tr = dm.tr_after
    local sem_ok = (o1 == o2)
    local pass = compile_ok(meta) and sem_ok
    local reason = pass and "entry_guard_ok" or
      ("entry_compile_or_sem_bad:" .. compile_reason(meta) ..
       ";sem=" .. tostring(sem_ok))
    if pass and L.is_default then
      if expect_reject then
        if not token13_reject_js(runjs) then
          pass = false
          reason = "entry_reject_counters_bad:" .. js_reason(runjs)
        elseif tr ~= 0 then
          pass = false; reason = "entry_reject_trace_nonzero:" .. tostring(tr)
        elseif not vm_clean(runvm) then
          pass = false; reason = "entry_reject_vm_dirty:" .. vm_reason(runvm)
        else
          reason = "entry_reject_token13_pre_effect_no_trace_clean"
        end
      else
        if runjs.callframe_rejects ~= 0 or runjs.last_reject_token ~= 0 then
          pass = false
          reason = "entry_accept_rejected:" .. js_reason(runjs)
        elseif tr <= 0 then
          pass = false; reason = "entry_accept_trace_missing:" .. tostring(tr)
        elseif runjs.callframe_built < 1 then
          pass = false
          reason = "entry_accept_cf_built_missing:" .. js_reason(runjs)
        elseif not vm_clean(runvm) then
          pass = false; reason = "entry_accept_vm_dirty:" .. vm_reason(runvm)
        else
          reason = "entry_accept_trace_built_clean_semantics_exact"
        end
      end
    elseif pass and L.is_joff then
      if runjs.callframe_rejects ~= 0 or runjs.last_reject_token ~= 0 then
        pass = false; reason = "joff_reject_counter_nonzero:" .. js_reason(runjs)
      elseif runjs.callframe_built ~= 0 or tr ~= 0 then
        pass = false; reason = "joff_trace_present:tr=" .. tostring(tr) ..
          ";" .. js_reason(runjs)
      elseif not vm_clean(runvm) then
        pass = false; reason = "joff_vm_dirty:" .. vm_reason(runvm)
      else
        reason = expect_reject and "joff_clean_nojit_semantics_exact" or
          "joff_accept_clean_semantics_exact"
      end
    end
    emit_info(name, comp, nil, runjs, nil, runvm, nil, tr)
    L.crit(probe, "P13", name, pass, reason)
  end)
end

-- 2) Existing callframe trace warmed, then target mutated; rerun must not
-- reuse/build any callframe trace and must reject token13 pre-effect.
local function after_warm_case(name, src, val, n, expect_reject)
  L.guard(probe, "p13_" .. name, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        meta.f = vals[1]
        local okc, res, cerr = L.compile_callframe(vals[1])
        meta.okc = okc; meta.res = res; meta.cerr = cerr
        meta.comp_js = L.stats_js()
        return nil
      end
    elseif L.is_baseline then
      prepare = function(vals) meta.f = vals[1]; return nil end
    end
    local runner = function(vals)
      L.statsreset()
      local wok, wr, wk = pcall(vals[1], 1000)
      meta.warm_js = L.stats_js()
      meta.warm_vm = L.stats_vm()
      meta.warm_tr = L.trace_of(vals[1])
      vals[2](val)
      meta.pre_type = norm_val(vals[3]())
      L.statsreset()
      local ok, r, k = pcall(vals[1], n)
      meta.run_js = L.stats_js()
      meta.run_vm = L.stats_vm()
      meta.tr = L.trace_of(vals[1])
      return "w=" .. tostring(wok) .. ":" .. tostring(wr) .. "," ..
             norm_val(wk) .. "|r=" .. tostring(ok) .. ":" .. tostring(r) ..
             "," .. norm_val(k) .. "," .. norm_val(vals[3]())
    end
    local o1, o2, dm = L.dual_run(probe, "p13_" .. name, src, runner, prepare)
    L.sem(probe, "p13_" .. name, o2)
    if L.is_oracle then return end
    if L.is_baseline then baseline_fail(name, o1, o2); return end
    local comp = meta.comp_js
    local warmjs = meta.warm_js
    local warmvm = meta.warm_vm
    local warmtr = meta.warm_tr
    local runjs = meta.run_js
    local runvm = meta.run_vm
    local tr = meta.tr
    local sem_ok = (o1 == o2)
    local pass = compile_ok(meta) and sem_ok
    local reason = pass and "after_warm_ok" or
      ("after_warm_compile_or_sem_bad:" .. compile_reason(meta) ..
       ";sem=" .. tostring(sem_ok))
    if pass and L.is_default then
      if warmtr <= 0 or warmjs.callframe_built < 1 then
        pass = false
        reason = "after_warm_existing_trace_missing:warm_tr=" ..
          tostring(warmtr) .. ";" .. js_reason(warmjs)
      elseif warmjs.callframe_rejects ~= 0 or warmjs.last_reject_token ~= 0 then
        pass = false
        reason = "after_warm_warm_rejected:" .. js_reason(warmjs)
      elseif not vm_clean(warmvm) then
        pass = false; reason = "after_warm_warm_vm_dirty:" .. vm_reason(warmvm)
      elseif expect_reject then
        if not token13_reject_js(runjs) then
          pass = false
          reason = "after_warm_reject_counters_bad:" .. js_reason(runjs)
        elseif tr ~= 0 then
          pass = false; reason = "after_warm_reject_trace_reused_or_built:" ..
            tostring(tr)
        elseif not vm_clean(runvm) then
          pass = false; reason = "after_warm_reject_vm_dirty:" .. vm_reason(runvm)
        else
          reason = "after_warm_reject_token13_pre_effect_no_trace_clean"
        end
      else
        if runjs.callframe_rejects ~= 0 or runjs.last_reject_token ~= 0 then
          pass = false
          reason = "after_warm_accept_rejected:" .. js_reason(runjs)
        elseif tr <= 0 then
          pass = false; reason = "after_warm_accept_trace_missing:" ..
            tostring(tr)
        elseif not vm_clean(runvm) then
          pass = false; reason = "after_warm_accept_vm_dirty:" ..
            vm_reason(runvm)
        else
          reason = "after_warm_accept_trace_clean_semantics_exact"
        end
      end
    elseif pass and L.is_joff then
      if warmtr ~= 0 or warmjs.callframe_built ~= 0 or
         warmjs.callframe_rejects ~= 0 or warmjs.last_reject_token ~= 0 then
        pass = false
        reason = "joff_warm_nonzero:warm_tr=" .. tostring(warmtr) ..
          ";" .. js_reason(warmjs)
      elseif not vm_clean(warmvm) then
        pass = false; reason = "joff_warm_vm_dirty:" .. vm_reason(warmvm)
      elseif runjs.callframe_rejects ~= 0 or runjs.last_reject_token ~= 0 then
        pass = false; reason = "joff_run_reject_nonzero:" .. js_reason(runjs)
      elseif runjs.callframe_built ~= 0 or tr ~= 0 then
        pass = false; reason = "joff_run_trace_present:tr=" .. tostring(tr) ..
          ";" .. js_reason(runjs)
      elseif not vm_clean(runvm) then
        pass = false; reason = "joff_run_vm_dirty:" .. vm_reason(runvm)
      else
        reason = expect_reject and "joff_after_warm_clean_nojit_semantics_exact" or
          "joff_after_warm_accept_clean_semantics_exact"
      end
    end
    emit_info(name, comp, warmjs, runjs, warmvm, runvm, warmtr, tr)
    L.crit(probe, "P13", name, pass, reason)
  end)
end

-- 3) Non-primitive runtime parameter rejection.
local function param_case(name, src, val, n, is_callee, expect_reject)
  L.guard(probe, "p13_" .. name, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        meta.f = vals[1]
        local okc, res, cerr = L.compile_callframe(vals[1])
        meta.okc = okc; meta.res = res; meta.cerr = cerr
        meta.comp_js = L.stats_js()
        L.statsreset()
        return nil
      end
    elseif L.is_baseline then
      prepare = function(vals) meta.f = vals[1]; return nil end
    end
    local runner = function(vals)
      if is_callee then
        local ok, r = pcall(vals[1], n, val)
        return tostring(ok) .. ":" .. tostring(r) .. "," ..
               norm_val(vals[2]())
      end
      local ok, r, k = pcall(vals[1], n, val)
      return tostring(ok) .. ":" .. tostring(r) .. "," .. norm_val(k) ..
             "," .. norm_val(vals[2]())
    end
    local o1, o2, dm = L.dual_run(probe, "p13_" .. name, src, runner, prepare)
    L.sem(probe, "p13_" .. name, o2)
    if L.is_oracle then return end
    if L.is_baseline then baseline_fail(name, o1, o2); return end
    local comp = meta.comp_js
    local runjs = dm.d_run.js
    local runvm = dm.d_run.vm
    local tr = dm.tr_after
    local sem_ok = (o1 == o2)
    local pass = compile_ok(meta) and sem_ok
    local reason = pass and "param_ok" or
      ("param_compile_or_sem_bad:" .. compile_reason(meta) ..
       ";sem=" .. tostring(sem_ok))
    if pass and L.is_default then
      if expect_reject then
        if not token13_reject_js(runjs) then
          pass = false; reason = "param_reject_counters_bad:" .. js_reason(runjs)
        elseif tr ~= 0 then
          pass = false; reason = "param_reject_trace_nonzero:" .. tostring(tr)
        elseif not vm_clean(runvm) then
          pass = false; reason = "param_reject_vm_dirty:" .. vm_reason(runvm)
        else
          reason = "param_runtime_reject_token13_pre_effect_clean"
        end
      else
        if runjs.callframe_rejects ~= 0 or runjs.last_reject_token ~= 0 then
          pass = false; reason = "param_accept_rejected:" .. js_reason(runjs)
        elseif tr <= 0 or runjs.callframe_built < 1 then
          pass = false; reason = "param_accept_trace_missing:tr=" ..
            tostring(tr) .. ";" .. js_reason(runjs)
        elseif not vm_clean(runvm) then
          pass = false; reason = "param_accept_vm_dirty:" .. vm_reason(runvm)
        else
          reason = "param_accept_trace_built_clean_semantics_exact"
        end
      end
    elseif pass and L.is_joff then
      if runjs.callframe_rejects ~= 0 or runjs.last_reject_token ~= 0 then
        pass = false; reason = "joff_param_reject_nonzero:" .. js_reason(runjs)
      elseif runjs.callframe_built ~= 0 or tr ~= 0 then
        pass = false; reason = "joff_param_trace_present:tr=" ..
          tostring(tr) .. ";" .. js_reason(runjs)
      elseif not vm_clean(runvm) then
        pass = false; reason = "joff_param_vm_dirty:" .. vm_reason(runvm)
      else
        reason = expect_reject and "joff_param_clean_nojit_semantics_exact" or
          "joff_param_accept_clean_semantics_exact"
      end
    end
    emit_info(name, comp, nil, runjs, nil, runvm, nil, tr)
    L.crit(probe, "P13", name, pass, reason)
  end)
end

-- 4) Static compile-time loop-carried non-primitive target reject control.
local function static_reject_case(name, src, n)
  L.guard(probe, "p13_" .. name, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        meta.f = vals[1]
        local okc, res, cerr = L.compile_callframe(vals[1])
        meta.okc = okc; meta.res = res; meta.cerr = cerr
        meta.comp_js = L.stats_js()
        L.statsreset()
        return nil
      end
    elseif L.is_baseline then
      prepare = function(vals) meta.f = vals[1]; return nil end
    end
    local runner = function(vals)
      if meta.okc == false and L.jit then pcall(L.jit.off) end
      local ok, r, k = pcall(vals[1], n)
      return tostring(ok) .. ":" .. tostring(r) .. "," .. norm_val(k) ..
             "," .. norm_val(vals[2]())
    end
    local o1, o2, dm = L.dual_run(probe, "p13_" .. name, src, runner, prepare)
    L.sem(probe, "p13_" .. name, o2)
    if L.is_oracle then return end
    if L.is_baseline then baseline_fail(name, o1, o2); return end
    local okc = meta.okc == true
    local cerr = tostring(meta.cerr or "")
    local comp = meta.comp_js
    local runvm = dm.d_run.vm
    local tr = dm.tr_after
    local sem_ok = (o1 == o2)
    local explicit = (not okc) and L.is_explicit_reject(cerr, true) and
      cerr:find("XI_CF_REJ_UPVALUEJOIN", 1, true) ~= nil
    local pass = explicit and comp and comp.callframe_rejects >= 1 and
                 comp.last_reject_token == 13 and
                 comp.callframe_compiled == 0 and sem_ok and
                 vm_clean(runvm) and tr == 0
    local reason = pass and "static_loop_carried_reject_token13_clean" or
      ("static_reject_bad:okc=" .. tostring(okc) .. ";explicit=" ..
       tostring(explicit) .. ";sem=" .. tostring(sem_ok) ..
       ";tr=" .. tostring(tr) .. ";vm=" .. vm_reason(runvm) ..
       ";comp=" .. (comp and L.fmt_js(comp) or "nil") .. ";cerr=" .. cerr)
    emit_info(name, comp, nil, dm.d_run.js, nil, runvm, nil, tr)
    L.crit(probe, "P13", name, pass, reason)
  end)
end

-- 5) Preloaded/pre-attached v5 sidecar must obey the same entry guard.
local function preload_case(name, src, val, n)
  L.guard(probe, "p13_" .. name, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        meta.source_f = vals[1]
        local okc, res, cerr = L.compile_callframe(vals[1])
        meta.okc = okc; meta.res = res; meta.cerr = cerr
        meta.comp_js = L.stats_js()
        if not okc then return nil end
        local okd, blob = pcall(L.xi.dump, vals[1])
        meta.dump_ok = okd and type(blob) == "string"
        if not meta.dump_ok then meta.dump_err = tostring(blob); return nil end
        local tv = L.fresh(probe, "p13_" .. name .. "_preload", src)
        local target = tv[1]
        meta.target_f = target
        local okp, pa, pe = pcall(L.xi_jit.preload_callframe, target, blob)
        meta.attach_ok = okp and (pa == true or pa == target)
        meta.attach_err = okp and tostring(pe) or tostring(pa)
        L.statsreset()
        if meta.attach_ok then return tv end
        return nil
      end
    elseif L.is_baseline then
      prepare = function(vals) meta.f = vals[1]; return nil end
    end
    local runner = function(vals)
      vals[2](val)
      local ok, r, k = pcall(vals[1], n)
      return tostring(ok) .. ":" .. tostring(r) .. "," .. norm_val(k) ..
             "," .. norm_val(vals[3]())
    end
    local o1, o2, dm = L.dual_run(probe, "p13_" .. name, src, runner, prepare)
    L.sem(probe, "p13_" .. name, o2)
    if L.is_oracle then return end
    if L.is_baseline then baseline_fail(name, o1, o2); return end
    local comp = meta.comp_js
    local runjs = dm.d_run.js
    local runvm = dm.d_run.vm
    local tr = dm.tr_after
    local sem_ok = (o1 == o2)
    local attach_ok = meta.attach_ok == true
    local pass = meta.okc == true and meta.res == meta.source_f and
                 meta.comp_js and meta.comp_js.callframe_compiled == 1 and
                 meta.comp_js.callframe_rejects == 0 and
                 meta.comp_js.last_reject_token == 0 and
                 meta.dump_ok == true and attach_ok and sem_ok
    local reason = pass and "preload_entry_ok" or
      ("preload_compile_or_attach_bad:okc=" .. tostring(meta.okc) ..
       ";dump=" .. tostring(meta.dump_ok) .. ";attach=" ..
       tostring(meta.attach_ok) .. ";err=" .. tostring(meta.attach_err or meta.cerr) ..
       ";sem=" .. tostring(sem_ok))
    if pass and L.is_default then
      if not token13_reject_js(runjs) then
        pass = false; reason = "preload_entry_reject_counters_bad:" ..
          js_reason(runjs)
      elseif tr ~= 0 then
        pass = false; reason = "preload_entry_trace_nonzero:" .. tostring(tr)
      elseif not vm_clean(runvm) then
        pass = false; reason = "preload_entry_vm_dirty:" .. vm_reason(runvm)
      else
        reason = "preload_entry_reject_token13_pre_effect_no_trace_clean"
      end
    elseif pass and L.is_joff then
      if runjs.callframe_rejects ~= 0 or runjs.last_reject_token ~= 0 then
        pass = false; reason = "joff_preload_reject_nonzero:" .. js_reason(runjs)
      elseif runjs.callframe_built ~= 0 or tr ~= 0 then
        pass = false; reason = "joff_preload_trace_present:tr=" ..
          tostring(tr) .. ";" .. js_reason(runjs)
      elseif not vm_clean(runvm) then
        pass = false; reason = "joff_preload_vm_dirty:" .. vm_reason(runvm)
      else
        reason = "joff_preload_clean_nojit_semantics_exact"
      end
    end
    emit_info(name, comp, nil, runjs, nil, runvm, nil, tr)
    L.crit(probe, "P13", name, pass, reason)
  end)
end

-- P13 reject criteria: non-primitive target at entry before first loop store.
entry_case("entry_target_string_before_first_store_reject",
  SRC_BEFORE, "target_string", 200, true)
entry_case("entry_target_table_before_first_store_reject",
  SRC_BEFORE, {}, 100, true)

-- P33 case 1 residual mutation overwritten before call.
entry_case("residual_target_string_overwritten_before_call_reject",
  SRC_BEFORE, "target_string", 200, true)
entry_case("residual_target_table_overwritten_before_call_reject",
  SRC_BEFORE, {}, 100, true)

-- P33 cases 2/3 persistence-at-call controls.
entry_case("entry_target_string_persists_at_call_reject",
  SRC_PERSIST, "target_string", 100, true)
entry_case("entry_target_table_persists_at_call_reject",
  SRC_PERSIST, {}, 100, true)

-- P34 after-warm target mutation with existing callframe trace, both loop orders.
after_warm_case("after_warm_top_string_uset_before_call_reject",
  SRC_BEFORE, "target_string", 200, true)
after_warm_case("after_warm_top_table_uset_before_call_reject",
  SRC_BEFORE, {}, 100, true)
after_warm_case("after_warm_string_call_before_uset_reject",
  SRC_AFTER, "target_string", 200, true)
after_warm_case("after_warm_table_call_before_uset_reject",
  SRC_AFTER, {}, 100, true)

-- Parameter nonprimitive runtime rejection.
param_case("param_caller_string_runtime_reject",
  SRC_PARAM_CALLER, "target_string", 200, false, true)
param_case("param_caller_table_runtime_reject",
  SRC_PARAM_CALLER, {}, 100, false, true)
param_case("param_callee_string_runtime_reject",
  SRC_PARAM_CALLEE, "target_string", 200, true, true)
param_case("param_callee_table_runtime_reject",
  SRC_PARAM_CALLEE, {}, 100, true, true)

-- Numeric/primitive accepted controls (must still work).
entry_case("control_entry_target_number_accept", SRC_BEFORE, 7, 200, false)
entry_case("control_entry_target_boolean_accept", SRC_BEFORE, false, 100, false)
entry_case("control_entry_target_nil_accept", SRC_BEFORE, nil, 100, false)
after_warm_case("control_after_warm_mutate_number_accept",
  SRC_BEFORE, 7, 200, false)
after_warm_case("control_after_warm_mutate_boolean_accept",
  SRC_BEFORE, false, 100, false)
param_case("control_param_number_accept",
  SRC_PARAM_CALLER, 7, 200, false, false)
param_case("control_param_boolean_accept",
  SRC_PARAM_CALLER, true, 100, false, false)
param_case("control_param_nil_accept",
  SRC_PARAM_CALLER, nil, 100, false, false)

-- Static compile-time loop-carried target reject control (unchanged token 13).
static_reject_case("static_loop_carried_table_reject",
  SRC_LOOP_CARRIED_TABLE, 100)

-- Preloaded sidecar entry-guard control.
preload_case("preload_entry_target_string_reject",
  SRC_BEFORE, "target_string", 200)

L.finish(probe)
