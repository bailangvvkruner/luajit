-- Verifier-owned CP5 #2 (M10) P12 negative/reject-map and section 2.6 shape probes.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
local probe = "probe_reject"
L.header(probe)

local function zeros(n, v)
  local t = {}
  for i = 1, n do t[i] = v or 0 end
  return t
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

local function token_ok(err, tok)
  local s = tostring(err)
  if not L.is_explicit_reject(s, true) then return false end
  if tok == nil then return true end
  return s:find("XI_CF_REJ_" .. tok .. ":", 1, true) ~= nil
end

local function effect_state(vals)
  local v = vals and vals[2]
  if type(v) == "function" then
    local ok, a, b, c, d = pcall(v)
    if ok then
      local allz = tonumber(a or 0) == 0 and tonumber(b or 0) == 0 and
                   tonumber(c or 0) == 0 and tonumber(d or 0) == 0
      return "get:" .. tostring(a) .. "," .. tostring(b) .. "," ..
             tostring(c) .. "," .. tostring(d), allz
    end
    return "func", true
  elseif v ~= nil then
    return "state:" .. L.stable(v), true
  end
  return "absent", true
end

-- Reject-map / negative workload sources.
local SRC_STRAIGHT_PARAM = [[
local effects = 0
local function helper(x) return x + 1 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = helper(i)
    acc = acc + t[i]
    effects = effects + 1
    i = i + 1
  end
  return acc
end
return f, function() return effects end
]]

local SRC_CALL_THEN_STORE = [[
local calls = 0
local function helper(x)
  calls = calls + 1
  return x + 1
end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    t[i] = (t[i] or 0) + 1
    i = i + 1
  end
  return acc
end
return f, function() return calls end
]]

local SRC_EFF_STORE_CALL = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = t[i] + 1
    acc = acc + helper((i * 13) % 101)
    t[5] = t[5] + 2
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_CALL_EFF_MUTATE = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = t[i] + 1
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc
end
return f, helper
]]

local SRC_LOCAL_CALL_STORE = [[
local function helper(x) return x * 7 + 3 end
local function f(x)
  local t = { 0, 0 }
  t[1] = t[1] + 1
  local r = helper(x)
  t[2] = t[2] + 1
  return r, t[1], t[2]
end
return f, helper
]]

local SRC_MULTI_RETURN_LOOP = [[
local function helper(x) return x, x + 1, x + 2 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    local a, b, c = helper(i)
    acc = acc + a + b + c
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_MULTI_ZERO_LOOP = [[
local function helper(x) return x + 1 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    helper(i)
    acc = acc + i
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_MULTI_CALL_SITES = [[
local function helper(x) return x + 1 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i) + helper(i + 1)
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_CALLER_UVSTORE = [[
local bias = 0
local function helper(x) return x + 1 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    bias = bias + 1
    acc = acc + helper(i) + bias
    i = i + 1
  end
  return acc
end
return f, function() return bias end
]]

local SRC_TAILCALL_LOOP = [[
local function h(x) return x + 1 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    if i == n then return h(acc) end
    acc = acc + i
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_CALLM_MULTIRES = [[
local function mr(x) return x, x + 1 end
local function h(a, b) return a + b end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + h(mr(i))
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_FRAME_EXTRA_ARGS_REJECT = [[
local function helper(a, b) return a + (b or 100) end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i, i + 1, i + 2)
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_GC_ALLOC_CALL = [[
local saved = {}
local function helper(i)
  local t = { i, i * 2 }
  saved[1] = t
  return t[1] + t[2]
end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, saved[1] and saved[1][1] or -1
end
return f, saved
]]

local SRC_CALLER_ALLOC_LOOP = [[
local function helper(x) return x + 1 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    local o = { i }
    acc = acc + helper(i) + o[1]
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_NESTED_CALL = [[
local function h2(x) return (x * 3 + 1) % 101 end
local function h1(x) return h2(x) + 1 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + h1(i)
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_RECURSIVE_CALLEE = [[
local function h(x)
  if x <= 0 then return 0 end
  return 1 + h(x - 1)
end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + h(4)
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_STACK_OVERFLOW = [[
local function h(n) return 1 + h(n - 1) end
local function f(n)
  return h(n)
end
return f
]]

local SRC_METAMETHOD_CALL = [[
local mt = { __call = function(self, x) return x + 1 end }
local c = setmetatable({}, mt)
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + c(i)
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_CALLEE_ALLOCATION = [[
local function helper(x)
  local t = { x, x + 1 }
  return t[1] + t[2]
end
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

local SRC_CALLEE_GC = [[
local function helper(x)
  collectgarbage("step")
  return x + 1
end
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

local SRC_VARARG_CALLEE = [[
local function helper(...)
  local n = select("#", ...)
  local a = ...
  return a + n
end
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

local SRC_FFI_CALLEE = [[
local ffi = require("ffi")
local function helper(x)
  local a = ffi.new("int[1]", x)
  return a[0]
end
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

local SRC_WEAK_TABLE_CALL = [[
local weak = setmetatable({}, { __mode = "v" })
local function helper(i)
  local t = { i }
  weak[i] = t
  return t[1]
end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc
end
return f, weak
]]

local SRC_ERROR_AFTER_EFFECT = [[
local t = { 0, 0 }
local function helper(x)
  t[1] = t[1] + 1
  error("probe-error-" .. tostring(x))
end
local function f(n)
  t[2] = t[2] + 1
  local r = helper(n)
  return r
end
return f, t
]]

-- Guard-exit accepted sources.
local SRC_CLOSURE_SWAP = [[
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
return f, helper
]]

local SRC_UPVALUEJOIN_SWAP = [[
local function h1(x) return x + 1 end
local function h2(x) return x + 100 end
local function g(x) return h2(x) end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + h1(i)
    i = i + 1
  end
  return acc
end
return f, g
]]

local SRC_NARGS_TYPE_CHANGE = [[
local function helper(x) return x + 1 end
local function f(x, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(x)
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_EFFECT_GUARD = [[
local function helper(x) return x + 1 end
local function f(n, bump_at)
  local t = { 0 }
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    if i == bump_at then n = n + 1 end
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, t[1]
end
return f
]]

local SRC_METAMETHOD_RUNTIME = [[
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

-- Runners (all called through shared dual_run call site).
local function r_param(vals)
  local t = zeros(8, 0)
  local ok, r = pcall(vals[1], t, 8)
  return tostring(ok) .. "|" .. tostring(r) .. "|t=" .. table.concat(t, ",")
end

local function r_call_then_store(vals)
  local t = zeros(8, 0)
  local ok, r = pcall(vals[1], t, 8)
  local calls = vals[2]()
  return tostring(ok) .. "|" .. tostring(r) .. "|calls=" .. tostring(calls) ..
         "|t=" .. table.concat(t, ",")
end

local function r_eff_store(vals)
  local t = zeros(7, 0)
  local ok, r = pcall(vals[1], t, 7)
  return tostring(ok) .. "|" .. tostring(r) .. "|t=" .. table.concat(t, ",")
end

local function r_eff_mutate(vals)
  local f = vals[1]
  local t = zeros(5, 0)
  local ok1, r1 = pcall(f, t, 3)
  local orig = L.orig_of(f)
  local h2 = function(x)
    t[5] = (t[5] or 0) + 1
    return (x * 11 + 1) % 89
  end
  if L.jit then pcall(L.jit.off, h2) end
  local oksw, errsw = pcall(debug.setupvalue, orig, 1, h2)
  local ok2, r2 = pcall(f, t, 3)
  return tostring(ok1) .. ":" .. tostring(r1) .. ":" .. tostring(ok2) ..
         ":" .. tostring(r2) .. "|sw=" .. tostring(oksw) .. "," .. tostring(errsw) ..
         "|t=" .. table.concat(t, ",")
end

local function r_simple_result(vals, arg)
  local ok, r = pcall(vals[1], arg or 6)
  return tostring(ok) .. "|" .. L.norm_addr(tostring(r))
end

local function r_two_results(vals, arg)
  local ok, a, b = pcall(vals[1], arg or 6)
  return tostring(ok) .. "|" .. tostring(a) .. "|" .. tostring(b)
end

local function r_gc_alloc(vals)
  local f, saved = vals[1], vals[2]
  local total = 0
  local last = -1
  for k = 1, 3 do
    local ok, a, b = pcall(f, 10)
    if not ok then return "ERR|" .. tostring(a) end
    total = total + a
    last = b
    collectgarbage("step")
    collectgarbage("step")
  end
  collectgarbage("collect")
  return total .. ":" .. last .. ":" .. tostring(saved[1] and saved[1][1])
end

local function r_weak_table(vals)
  local f, weak = vals[1], vals[2]
  local ok, r = pcall(f, 20)
  collectgarbage("collect")
  local count = 0
  for i = 1, 20 do if weak[i] ~= nil then count = count + 1 end end
  return tostring(ok) .. "|" .. tostring(r) .. "|count=" .. tostring(count)
end

local function r_stack_overflow(vals)
  local ok, err = pcall(vals[1], 100000)
  return tostring(ok) .. "|" .. L.norm_addr(tostring(err))
end

local function r_error_effect(vals)
  local f, t = vals[1], vals[2]
  local function handler(msg) return tostring(msg) end
  local ok, res = xpcall(function() return f(3) end, handler)
  return tostring(ok) .. "|" .. L.norm_addr(tostring(res)) ..
         "|t=" .. table.concat(t, ",")
end

local function r_closure_swap(meta)
  return function(vals)
    local f = vals[1]
    local r1 = f(1000)
    meta.trace_before = L.trace_of(f)
    local orig = L.orig_of(f)
    local h2 = function(x) return (x * 5 + 1) % 83 end
    if L.jit then pcall(L.jit.off, h2) end
    debug.setupvalue(orig, 1, h2)
    local r2 = f(10)
    return tostring(r1) .. ":" .. tostring(r2)
  end
end

local function r_upvaluejoin_swap(meta)
  return function(vals)
    local f, g = vals[1], vals[2]
    local r1 = f(1000)
    meta.trace_before = L.trace_of(f)
    local orig = L.orig_of(f)
    debug.upvaluejoin(orig, 1, g, 1)
    local r2 = f(10)
    return tostring(r1) .. ":" .. tostring(r2)
  end
end

local function r_nargs_type_change(meta)
  return function(vals)
    local f = vals[1]
    local ok1, a = pcall(f, 4, 1000)
    meta.trace_before = L.trace_of(f)
    local ok2, b = pcall(f, "bad", 3)
    return tostring(ok1) .. "|" .. tostring(a) .. "|" .. tostring(ok2) ..
           "|" .. L.norm_addr(tostring(b))
  end
end

local function r_effect_guard(meta)
  return function(vals)
    local f = vals[1]
    local w, wt = f(200, 0)
    meta.trace_before = L.trace_of(f)
    local r, t = f(20, 10)
    local inv = (wt == 200 and t == 21 and r == 252)
    return tostring(w) .. "|" .. tostring(wt) .. "|" .. tostring(r) .. "|" ..
           tostring(t) .. "|inv=" .. tostring(inv)
  end
end

local function r_metamethod_runtime(meta)
  return function(vals)
    local ts = setmetatable({}, { __index = function() return 0 end })
    local r = vals[1](ts, 300)
    meta.trace_before = L.trace_of(vals[1])
    return tostring(r)
  end
end

local function run_reject(name, src, runner, token)
  L.guard(probe, "p12_rej_" .. name, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        meta.eff0, meta.eff0_ok = effect_state(vals)
        local okc, res, cerr = L.compile_callframe(vals[1])
        meta.okc = okc; meta.res = res; meta.cerr = cerr; meta.f = vals[1]
        meta.eff1, meta.eff1_ok = effect_state(vals)
        meta.eff1_reason = (meta.eff0 == meta.eff1 and meta.eff0_ok and
                            meta.eff1_ok) and "zero" or
                           ("changed:" .. tostring(meta.eff0) .. "->" ..
                            tostring(meta.eff1))
        if not okc then pcall(L.jit.off) end
        return nil
      end
    end
    local o1, o2, dm = L.dual_run(probe, "p12_" .. name, src, runner, prepare)
    L.sem(probe, "p12_" .. name, o2)
    if L.is_oracle then return end
    local sem_ok = (o1 == o2)
    if L.is_baseline then
      L.crit(probe, "P12", "shape_" .. name, false,
        "baseline_no_callframe_api;sem=" .. tostring(sem_ok))
      return
    end
    local okc = meta.okc == true
    local cerr = tostring(meta.cerr)
    local explicit = (not okc) and token_ok(cerr, token)
    local zero_ok = (meta.eff0_ok == nil and meta.eff1_ok == nil) or
                    (meta.eff0_ok == true and meta.eff1_ok == true and
                     meta.eff0 == meta.eff1)
    local m2 = dm.d_run.m2
    local vm = dm.d_run.vm
    local js = dm.d_run.js
    local tr = dm.tr_after
    local pass = explicit and zero_ok and sem_ok and m2_clean(m2) and
                 vm_clean(vm) and tr == 0 and
                 dm.d_compile.js.callframe_rejects >= 1 and
                 dm.d_compile.js.callframe_compiled == 0
    local reason = pass and "explicit_reject_pre_effect_once" or
      ("reject_bad:okc=" .. tostring(okc) .. ";explicit=" .. tostring(explicit) ..
       ";want_tok=" .. tostring(token) .. ";zero=" .. tostring(zero_ok) ..
       ";sem=" .. tostring(sem_ok) .. ";m2=" .. L.fmt_m2(m2) ..
       ";vm=" .. L.fmt_vm(vm) .. ";tr=" .. tostring(tr) ..
       ";cerr=" .. cerr .. ";eff_reason=" .. tostring(meta.eff1_reason))
    L.info(probe, "p12_rej_" .. name .. "_js", L.fmt_js(js))
    L.crit(probe, "P12", "shape_" .. name, pass, reason)
  end)
end

local function run_guard(name, src, runner_factory, needs_trace, opts)
  opts = opts or {}
  L.guard(probe, "p12_guard_" .. name, function()
    local meta = {}
    local runner = runner_factory(meta)
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        local okc, res, cerr = L.compile_callframe(vals[1])
        meta.okc = okc; meta.res = res; meta.cerr = cerr; meta.f = vals[1]
        return nil
      end
    end
    local o1, o2, dm = L.dual_run(probe, "p12_" .. name, src, runner, prepare)
    L.sem(probe, "p12_" .. name, o2)
    if L.is_oracle then return end
    local sem_ok = (o1 == o2)
    if L.is_baseline then
      L.crit(probe, "P12", "shape_" .. name, false,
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
    local tb = meta.trace_before or 0
    local pass = okc and identity and sem_ok and m2_clean(m2) and
                 vm.black == 0 and vm.penalty == 0 and
                 dm.d_compile.js.callframe_compiled == 1 and
                 dm.d_compile.js.callframe_rejects == 0
    local reason = pass and "guard_exit_semantics_exact" or
      ("guard_bad:okc=" .. tostring(okc) .. ";identity=" .. tostring(identity) ..
       ";sem=" .. tostring(sem_ok) .. ";m2=" .. L.fmt_m2(m2) ..
       ";vm=" .. L.fmt_vm(vm) .. ";cerr=" .. tostring(meta.cerr))
    if pass and needs_trace then
      if L.is_default then
        if tb <= 0 then pass = false; reason = "default_warm_trace_missing"
        elseif tr <= 0 then pass = false; reason = "default_trace_after_missing"
        elseif js.callframe_built < 1 then pass = false; reason = "callframe_built_missing" end
      elseif L.is_joff then
        if tb ~= 0 then pass = false; reason = "joff_trace_before_present"
        elseif tr ~= 0 then pass = false; reason = "joff_trace_after_present"
        elseif js.callframe_built ~= 0 then pass = false; reason = "joff_callframe_built_nonzero" end
      end
    elseif pass and not needs_trace then
      if tr ~= 0 then pass = false; reason = "unexpected_trace_present"
      elseif js.callframe_built ~= 0 then pass = false; reason = "unexpected_callframe_built" end
    end
    if pass and opts.default_token ~= nil and L.is_default then
      if js.last_reject_token ~= opts.default_token then
        pass = false
        reason = "default_token_mismatch:" .. tostring(js.last_reject_token) ..
                 "_want_" .. tostring(opts.default_token)
      end
    end
    if pass and opts.min_ustore and L.is_default then
      local f = dm.runvals and dm.runvals[1] or meta.f
      local au = L.audit_trace(f)
      if not (au.valid and au.nustore >= opts.min_ustore and
              au.bad_rows == 0 and au.nforbid == 0) then
        pass = false
        reason = "guard_ustore_missing:" .. tostring(au.nustore) ..
                 "<" .. tostring(opts.min_ustore) ..
                 ";valid=" .. tostring(au.valid) ..
                 ";bad=" .. tostring(au.bad_rows) ..
                 ";forbid=" .. tostring(au.nforbid)
      end
    end
    L.info(probe, "p12_guard_" .. name .. "_tb", tb)
    L.info(probe, "p12_guard_" .. name .. "_ta", tr)
    L.info(probe, "p12_guard_" .. name .. "_token", js.last_reject_token)
    L.crit(probe, "P12", "shape_" .. name, pass,
      reason .. ";tb=" .. tostring(tb) .. ";ta=" .. tostring(tr) ..
      ";tok=" .. tostring(js.last_reject_token) .. ";js=" .. L.fmt_js(js))
  end)
end

-- Reject shapes.
run_reject("straight_param_store_call", SRC_STRAIGHT_PARAM, r_param, "SHAPE")
run_reject("straight_call_then_store", SRC_CALL_THEN_STORE, r_call_then_store, "METAMETHOD")
run_reject("eff_store_call_eff", SRC_EFF_STORE_CALL, r_eff_store, "METAMETHOD")
run_reject("eff_call_eff_mutate", SRC_CALL_EFF_MUTATE, r_eff_mutate, "METAMETHOD")
run_reject("straight_local_call_store", SRC_LOCAL_CALL_STORE,
  function(vals)
    local ok, a, b, c = pcall(vals[1], 4)
    return tostring(ok) .. "|" .. tostring(a) .. "|" .. tostring(b) .. "|" .. tostring(c)
  end, "NOT_LOOP")
run_reject("multi_return_fixed3", SRC_MULTI_RETURN_LOOP,
  function(vals) return r_simple_result(vals, 6) end, "SHAPE")
run_reject("multi_return_zero", SRC_MULTI_ZERO_LOOP,
  function(vals) return r_simple_result(vals, 6) end, "SHAPE")
run_reject("multi_call_sites", SRC_MULTI_CALL_SITES,
  function(vals) return r_simple_result(vals, 6) end, "MULTI_CALL")
-- Numeric/primitive caller upvalue store is accepted with USTORE + trace;
-- this is not a reject shape (CP5 #2 P6/effect-epoch acceptance).
local function r_caller_upvalue_accept(meta)
  return function(vals)
    local f = vals[1]
    local ok1, r1 = pcall(f, 200)
    local bias1 = vals[2]()
    meta.trace_before = L.trace_of(f)
    local ok2, r2 = pcall(f, 20)
    local bias2 = vals[2]()
    return tostring(ok1) .. "|" .. tostring(r1) .. "|" .. tostring(bias1) ..
           "|" .. tostring(ok2) .. "|" .. tostring(r2) .. "|" ..
           tostring(bias2)
  end
end
run_guard("caller_upvalue_store", SRC_CALLER_UVSTORE,
          r_caller_upvalue_accept, true, { min_ustore = 1 })
run_reject("tailcall_loop", SRC_TAILCALL_LOOP,
  function(vals) return r_simple_result(vals, 6) end, "CALLT")
run_reject("callm_multires", SRC_CALLM_MULTIRES,
  function(vals) return r_simple_result(vals, 6) end, "CALLM")
run_reject("frame_extra_args", SRC_FRAME_EXTRA_ARGS_REJECT,
  function(vals) return r_simple_result(vals, 6) end, "NARGS_CHANGE")
run_reject("gc_alloc_call", SRC_GC_ALLOC_CALL, r_gc_alloc, "METAMETHOD")
run_reject("caller_alloc_loop", SRC_CALLER_ALLOC_LOOP,
  function(vals) return r_simple_result(vals, 6) end, "ALLOC")
run_reject("nested_call", SRC_NESTED_CALL,
  function(vals) return r_simple_result(vals, 6) end, "RECURSION")
run_reject("recursive_callee", SRC_RECURSIVE_CALLEE,
  function(vals) return r_simple_result(vals, 6) end, "RECURSION")
run_reject("stack_overflow_call", SRC_STACK_OVERFLOW, r_stack_overflow, nil)
run_reject("metamethod_call", SRC_METAMETHOD_CALL,
  function(vals) return r_simple_result(vals, 6) end, "CLOSURE_SWAP")
run_reject("callee_allocation", SRC_CALLEE_ALLOCATION,
  function(vals) return r_simple_result(vals, 6) end, "ALLOC")
run_reject("callee_gc", SRC_CALLEE_GC,
  function(vals) return r_simple_result(vals, 6) end, "METAMETHOD")
run_reject("vararg_callee", SRC_VARARG_CALLEE,
  function(vals) return r_simple_result(vals, 6) end, "VARARG")
run_reject("ffi_callee", SRC_FFI_CALLEE,
  function(vals) return r_simple_result(vals, 6) end, nil)
run_reject("weak_table_call", SRC_WEAK_TABLE_CALL, r_weak_table, nil)
run_reject("error_after_effect", SRC_ERROR_AFTER_EFFECT, r_error_effect, nil)

-- Accepted guard-exit shapes.
run_guard("closure_swap", SRC_CLOSURE_SWAP, r_closure_swap, true, nil)
run_guard("upvaluejoin_swap", SRC_UPVALUEJOIN_SWAP, r_upvaluejoin_swap, true, nil)
run_guard("nargs_type_change", SRC_NARGS_TYPE_CHANGE, r_nargs_type_change, true, nil)
run_guard("effect_guard", SRC_EFFECT_GUARD, r_effect_guard, true,
          { default_token = 0 })
run_guard("metamethod_runtime", SRC_METAMETHOD_RUNTIME, r_metamethod_runtime,
          false, { default_token = 7 })

L.finish(probe)
