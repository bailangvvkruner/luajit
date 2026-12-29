-- Verifier-owned CP5 #2 (M10) P1/P4 API/control probe.
-- All lane sem values use shared dual_run() call sites and source labels so
-- candidate default, candidate -joff and official 2.1 oracle tracebacks are
-- genuinely comparable without hidden verifier wrappers.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
local probe = "probe_api"
L.header(probe)

local SRC_PLAIN_NUM = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_OWNED_TSTORE = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(n)
  local t = { 0 }
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, t[1]
end
return f
]]

local SRC_SIMPLE_ERROR = [[
local function helper(x) return x + 1 end
local function f(x)
  local r = helper(x)
  return r
end
return f, helper
]]

local SRC_UPVALUE_ERROR = [[
local count = 0
local function helper(x)
  count = count + 1
  error("boom-" .. tostring(x))
end
local function f(x)
  local ok, v = xpcall(function() return helper(x) end, function(m) return m end)
  return count, ok, v
end
return f, function() return count end
]]

local function plain_runner(vals)
  return tostring(vals[1](1000))
end

local function owned_runner(vals)
  local a, b = vals[1](300)
  return tostring(a) .. "|" .. tostring(b)
end

local function simple_runner(vals)
  return L.error_capture(function() return vals[1]("bad") end)
end

local function upval_runner(vals)
  local err = L.error_capture(function() return vals[1](7) end)
  return err .. "|count=" .. tostring(vals[2]())
end

local function copy_vals_with(vals, idx, val)
  local rv = {}
  for i = 1, (vals.n or #vals) do rv[i] = vals[i] end
  rv.n = vals.n or #vals
  rv[idx] = val
  return rv
end

local function m2_clean(d)
  return d.midfallbacks == 0 and d.deopts == 0 and d.executed == 0 and
         d.xi_insns == 0
end

local function vm_clean(v)
  return v.abort == 0 and v.black == 0 and v.penalty == 0
end

-- P1: plain default-JIT official recorder control (no callframe sidecar).
L.guard(probe, "plain_num_loop", function()
  local o1, o2, meta = L.dual_run(probe, "p1_plain_num", SRC_PLAIN_NUM,
                                  plain_runner, nil)
  L.sem(probe, "plain_num_loop_1000", o2)
  if L.is_oracle then return end
  local tr = meta.tr_after
  local vm = meta.d_run.vm
  local pass = (o1 == o2)
  local reason = "plain_control_semantics_match"
  if not pass then reason = "plain_oracle_mismatch"
  elseif L.is_default then
    if tr <= 0 then pass = false; reason = "default_plain_trace_not_built"
    elseif not vm_clean(vm) then pass = false; reason = "default_plain_vm_dirty:" .. L.fmt_vm(vm) end
  elseif L.is_joff then
    if tr ~= 0 then pass = false; reason = "joff_plain_trace_present" end
  end
  L.crit(probe, "P1", "plain_default_control", pass,
    reason .. ";tr=" .. tostring(tr) .. ";vm=" .. L.fmt_vm(vm) ..
    ";oracle=" .. L.enc(o1) .. ";got=" .. L.enc(o2))
end)

-- P1: opt-in callframe API identity, bytecode/debug quiescence, accepted trace.
L.guard(probe, "callframe_identity", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      if L.is_baseline then
        meta.baseline_api_absent = true
        return nil
      end
      meta.dump0 = string.dump(f)
      local i0 = debug.getinfo(f, "S")
      meta.line0 = i0 and i0.linedefined or -1
      local okc, res, cerr = L.compile_callframe(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      if okc then
        meta.dump1 = string.dump(f)
        meta.i1 = debug.getinfo(f, "S")
      end
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p1_owned_tstore", SRC_OWNED_TSTORE,
                                owned_runner, prepare)
  L.sem(probe, "callframe_identity_300", o2)
  if L.is_oracle then return end
  if L.is_baseline then
    L.crit(probe, "P1", "callframe_api_identity_quiescence", false,
      "baseline_no_callframe_api")
    return
  end
  local okc = meta.okc == true
  local res = meta.res
  local cerr = tostring(meta.cerr)
  local f = dm.vals2 and dm.vals2[1] or meta.f
  local i2 = f and debug.getinfo(f, "S") or nil
  local identity = okc and res == meta.f and res == f and i2 ~= nil and
                   i2.what == "Lua" and i2.linedefined == meta.line0
  local dump2 = f and string.dump(f) or ""
  local stable = okc and meta.dump0 == meta.dump1 and meta.dump1 == dump2
  local m2 = dm.d_run.m2
  local vm = dm.d_run.vm
  local js_run = dm.d_run.js
  local js_comp = dm.d_compile.js
  local stats_ok = (js_comp.callframe_compiled == 1 and
                    js_comp.callframe_rejects == 0 and
                    dm.d_compile.m2.compiled == 0 and
                    dm.d_compile.m2.executed == 0)
  local pass = identity and stable and (o1 == o2) and m2_clean(m2) and
               vm_clean(vm) and stats_ok
  local reason = pass and "identity_quiescence_semantics_match" or
    ("identity=" .. tostring(identity) .. ";stable=" .. tostring(stable) ..
     ";sem=" .. tostring(o1 == o2) .. ";m2=" .. L.fmt_m2(m2) ..
     ";vm=" .. L.fmt_vm(vm) .. ";js_comp=" .. L.fmt_js(js_comp) ..
     ";js_run=" .. L.fmt_js(js_run) .. ";cerr=" .. cerr)
  local tr = dm.tr_after
  if pass and L.is_default then
    if tr <= 0 then pass = false; reason = "accepted_default_trace_missing"
    elseif js_run.callframe_built < 1 then
      pass = false; reason = "accepted_callframe_built_stat_missing"
    end
  elseif pass and L.is_joff then
    if tr ~= 0 then pass = false; reason = "joff_trace_present"
    elseif js_run.callframe_built ~= 0 then
      pass = false; reason = "joff_callframe_built_nonzero"
    end
  end
  L.info(probe, "identity_tr", tr)
  L.info(probe, "identity_js_compile", L.fmt_js(js_comp))
  L.info(probe, "identity_js_run", L.fmt_js(js_run))
  L.crit(probe, "P1", "callframe_api_identity_quiescence", pass, reason)
end)

-- P4: simple_error exact traceback parity without verifier wrapper asymmetry.
L.guard(probe, "simple_error", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      if L.is_baseline then
        local okc, w, cerr = L.compile_legacy_m2(f)
        meta.legacy_ok = okc; meta.legacy_err = cerr
        if okc then return copy_vals_with(vals, 1, w) end
        return nil
      end
      local okc, res, cerr = L.compile_callframe(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      if not okc then pcall(L.jit.off) end
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p4_simple_error", SRC_SIMPLE_ERROR,
                                simple_runner, prepare)
  L.sem(probe, "simple_error", o2)
  if L.is_oracle then return end
  if L.is_baseline then
    local ok = (meta.legacy_ok == false and type(meta.legacy_err) == "string" and #meta.legacy_err > 0)
    local reason = "baseline_known_legacy_extra_frame"
    if not ok then
      reason = "baseline_legacy_m2_unexpected_accept"
    elseif o2 ~= o1 then
      reason = "baseline_legacy_wrapper_frame_mismatch"
    end
    L.baseline(probe, "simple_error_legacy", tostring(meta.legacy_ok) .. "|" .. tostring(meta.legacy_err))
    L.crit(probe, "P4", "simple_error_parity", false, reason)
    return
  end
  local okc = meta.okc == true
  local cerr = tostring(meta.cerr)
  local explicit = L.is_explicit_reject(cerr, true)
  local m2 = dm.d_run.m2
  local vm = dm.d_run.vm
  local js_comp = dm.d_compile.js
  local pass = false
  local reason = ""
  if okc then
    -- If accepted, parity must be exact with no extra C frame and trace rules.
    pass = (o1 == o2) and m2_clean(m2) and vm_clean(vm) and
           ((L.is_default and dm.tr_after > 0) or (L.is_joff and dm.tr_after == 0))
    reason = pass and "accepted_exact_traceback_parity" or
      ("accepted_bad:sem=" .. tostring(o1 == o2) .. ";m2=" .. L.fmt_m2(m2) ..
       ";vm=" .. L.fmt_vm(vm) .. ";tr=" .. tostring(dm.tr_after))
  else
    pass = explicit and (o1 == o2) and m2_clean(m2) and vm_clean(vm) and
           dm.tr_after == 0 and js_comp.callframe_rejects >= 1 and
           js_comp.callframe_compiled == 0
    reason = pass and "simple_error_explicit_pre_effect_reject_parity" or
      ("reject_bad:explicit=" .. tostring(explicit) .. ";sem=" .. tostring(o1 == o2) ..
       ";m2=" .. L.fmt_m2(m2) .. ";vm=" .. L.fmt_vm(vm) ..
       ";tr=" .. tostring(dm.tr_after) .. ";cerr=" .. cerr)
  end
  local n_plain_c = select(2, o1:gsub("%[C%]: at 0xHEX", ""))
  local n_actual_c = select(2, o2:gsub("%[C%]: at 0xHEX", ""))
  if n_actual_c ~= n_plain_c then
    pass = false
    reason = reason .. ";extra_c_address=" .. tostring(n_actual_c - n_plain_c)
  end
  L.crit(probe, "P4", "simple_error_parity", pass, reason)
end)

-- P4: upvalue_error captured error negative shape, pre-effect reject/no replay.
L.guard(probe, "upvalue_error", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      if L.is_baseline then
        local okc, w, cerr = L.compile_legacy_m2(f)
        meta.legacy_ok = okc; meta.legacy_err = cerr
        if okc then return copy_vals_with(vals, 1, w) end
        return nil
      end
      local okc, res, cerr = L.compile_callframe(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      if not okc then pcall(L.jit.off) end
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p4_upvalue_error", SRC_UPVALUE_ERROR,
                                upval_runner, prepare)
  L.sem(probe, "upvalue_error", o2)
  if L.is_oracle then return end
  if L.is_baseline then
    local ok = (meta.legacy_ok == false and type(meta.legacy_err) == "string" and #meta.legacy_err > 0)
    local pass = ok and (o1 == o2)
    L.crit(probe, "P4", "upvalue_error_no_replay", pass,
      pass and "baseline_legacy_reject_pre_effect" or
      ("baseline_legacy_bad:ok=" .. tostring(meta.legacy_ok) .. ";err=" .. tostring(meta.legacy_err)))
    return
  end
  local okc = meta.okc == true
  local cerr = tostring(meta.cerr)
  local explicit = L.is_explicit_reject(cerr, true)
  local m2 = dm.d_run.m2
  local vm = dm.d_run.vm
  local js_comp = dm.d_compile.js
  local pass = false
  local reason = ""
  if okc then
    pass = (o1 == o2) and m2_clean(m2) and vm_clean(vm) and
           ((L.is_default and dm.tr_after > 0) or (L.is_joff and dm.tr_after == 0))
    reason = pass and "upvalue_error_accept_parity" or
      ("upvalue_error_accept_bad:sem=" .. tostring(o1 == o2) ..
       ";m2=" .. L.fmt_m2(m2) .. ";vm=" .. L.fmt_vm(vm))
  else
    pass = explicit and (o1 == o2) and m2_clean(m2) and vm_clean(vm) and
           dm.tr_after == 0 and js_comp.callframe_rejects >= 1 and
           js_comp.callframe_compiled == 0
    reason = pass and "upvalue_error_explicit_pre_effect_reject_parity" or
      ("upvalue_error_reject_bad:explicit=" .. tostring(explicit) ..
       ";sem=" .. tostring(o1 == o2) .. ";m2=" .. L.fmt_m2(m2) ..
       ";vm=" .. L.fmt_vm(vm) .. ";tr=" .. tostring(dm.tr_after) .. ";cerr=" .. cerr)
  end
  L.crit(probe, "P4", "upvalue_error_no_replay", pass, reason)
end)

L.finish(probe)
