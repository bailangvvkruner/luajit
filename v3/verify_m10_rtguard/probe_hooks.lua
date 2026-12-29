-- Verifier-owned CP5 #2 (M10) P7/P8 hook parity and mid-trace hook/error/policy probes.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
local probe = "probe_hooks"
L.header(probe)

local SRC_EFFECT_HOOK = [[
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

local function m2_clean(d)
  return d.midfallbacks == 0 and d.deopts == 0 and d.executed == 0 and
         d.xi_insns == 0
end

local function make_hook_runner(mode, countarg, meta)
  return function(vals)
    local f = vals[1]
    local w1, w2 = f(200, 0)
    meta.trace_before = L.trace_of(f)
    local hits = 0
    local evs = {}
    local lines = {}
    local function h(ev, line)
      hits = hits + 1
      if ev == "line" then evs[#evs + 1] = "L"
      elseif ev == "" or ev == "count" then evs[#evs + 1] = "C"
      else evs[#evs + 1] = tostring(ev) end
      if line ~= nil then lines[#lines + 1] = tostring(line) end
    end
    if mode == "line" then
      debug.sethook(h, "l", 0)
    else
      debug.sethook(h, "", countarg)
    end
    local ok, r, t = pcall(f, 20, 10)
    debug.sethook()
    return "warm=" .. tostring(w1) .. "," .. tostring(w2) ..
           "|hits=" .. tostring(hits) ..
           "|ok=" .. tostring(ok) .. "|r=" .. tostring(r) ..
           "|t=" .. tostring(t) .. "|ev=" .. table.concat(evs, ",") ..
           "|ln=" .. table.concat(lines, ",")
  end
end

local function make_error_runner(meta)
  return function(vals)
    local f = vals[1]
    local w1, w2 = f(200, 0)
    meta.trace_before = L.trace_of(f)
    local dots = 0
    local function h()
      dots = dots + 1
      if dots == 5 then error("HOOKERR", 0) end
    end
    local function handler(e)
      return tostring(e) .. "||" .. L.norm_addr(debug.traceback("", 1))
    end
    debug.sethook(h, "l", 0)
    local ok, out = xpcall(function() return f(20, 10) end, handler)
    debug.sethook()
    local ok2, r, t = pcall(f, 5, 0)
    return "warm=" .. tostring(w1) .. "," .. tostring(w2) ..
           "|dots=" .. tostring(dots) .. "|ok=" .. tostring(ok) ..
           "|out=" .. tostring(out) .. "|ok2=" .. tostring(ok2) ..
           "|post=" .. tostring(r) .. "," .. tostring(t)
  end
end

local function make_clear_runner(meta)
  return function(vals)
    local f = vals[1]
    local w1, w2 = f(200, 0)
    meta.trace_before = L.trace_of(f)
    local hits = 0
    local function h()
      hits = hits + 1
      if hits == 4 then debug.sethook() end
    end
    debug.sethook(h, "", 1)
    local ok, r, t = pcall(f, 20, 10)
    debug.sethook()
    return "warm=" .. tostring(w1) .. "," .. tostring(w2) ..
           "|hits=" .. tostring(hits) .. "|ok=" .. tostring(ok) ..
           "|r=" .. tostring(r) .. "|t=" .. tostring(t)
  end
end

local function make_policy_runner(meta)
  return function(vals)
    local f = vals[1]
    local w1, w2 = f(200, 0)
    meta.trace_before = L.trace_of(f)
    local hits = 0
    local policy = 0
    local function h()
      hits = hits + 1
      if hits == 5 then
        policy = policy + 1
        if L.jit then pcall(L.jit.off, f) end
      end
    end
    debug.sethook(h, "", 1)
    local ok, r, t = pcall(f, 20, 10)
    debug.sethook()
    return "warm=" .. tostring(w1) .. "," .. tostring(w2) ..
           "|hits=" .. tostring(hits) .. "|policy=" .. tostring(policy) ..
           "|ok=" .. tostring(ok) .. "|r=" .. tostring(r) ..
           "|t=" .. tostring(t)
  end
end


-- Steady-state P7 runners: hooks are active before the effectful call starts,
-- so no warm trace exists before the hook is installed. The default lane must
-- still observe exact -joff/oracle hook events, line sequence, results and
-- effect counters (guard-exit to interpreter, never hook-aware mcode).
local function make_steady_hook_runner(mode, countarg, meta)
  return function(vals)
    local f = vals[1]
    meta.trace_before = L.trace_of(f)
    local hits = 0
    local evs = {}
    local lines = {}
    local function h(ev, line)
      hits = hits + 1
      if ev == "line" then evs[#evs + 1] = "L"
      elseif ev == "" or ev == "count" then evs[#evs + 1] = "C"
      else evs[#evs + 1] = tostring(ev) end
      if line ~= nil then lines[#lines + 1] = tostring(line) end
    end
    if mode == "line" then
      debug.sethook(h, "l", 0)
    else
      debug.sethook(h, "", countarg)
    end
    local ok, r, t = pcall(f, 20, 10)
    debug.sethook()
    meta.hook_hits = hits
    return "hits=" .. tostring(hits) .. "|ok=" .. tostring(ok) ..
           "|r=" .. tostring(r) .. "|t=" .. tostring(t) ..
           "|ev=" .. table.concat(evs, ",") ..
           "|ln=" .. table.concat(lines, ",")
  end
end

local function make_steady_error_runner(meta)
  return function(vals)
    local f = vals[1]
    meta.trace_before = L.trace_of(f)
    local dots = 0
    local function h()
      dots = dots + 1
      if dots == 5 then error("HOOKERR", 0) end
    end
    local function handler(e)
      return tostring(e) .. "||" .. L.norm_addr(debug.traceback("", 1))
    end
    debug.sethook(h, "l", 0)
    local ok, out = xpcall(function() return f(20, 10) end, handler)
    debug.sethook()
    local ok2, r, t = pcall(f, 5, 0)
    meta.hook_hits = dots
    return "dots=" .. tostring(dots) .. "|ok=" .. tostring(ok) ..
           "|out=" .. tostring(out) .. "|ok2=" .. tostring(ok2) ..
           "|post=" .. tostring(r) .. "," .. tostring(t)
  end
end

local function run_hook_case(tag, phase, crit, runner_factory, policy, steady)
  if steady == nil then steady = false end
  L.guard(probe, tag, function()
    local meta = {}
    local runner = runner_factory(meta)
    local prep_meta = {}
    local prepare = nil
    if not L.is_oracle and not L.is_baseline then
      prepare = function(vals)
        local f = vals[1]
        local okc, res, cerr = L.compile_callframe(f)
        prep_meta.okc = okc; prep_meta.res = res; prep_meta.cerr = cerr
        prep_meta.f = f
        return nil
      end
    end
    local o1, o2, dm = L.dual_run(probe, "hook_" .. tag,
                                  SRC_EFFECT_HOOK, runner, prepare)
    L.sem(probe, "hook_" .. tag .. "_sem", o2)
    if L.is_oracle then return end
    local sem_ok = (o1 == o2)
    if L.is_baseline then
      L.crit(probe, phase, crit, false,
        "baseline_no_callframe_hook_guard;sem=" .. tostring(sem_ok) ..
        ";trace_before=" .. tostring(meta.trace_before))
      return
    end
    local okc = prep_meta.okc == true
    local identity = okc and prep_meta.res == prep_meta.f and
                     (debug.getinfo(prep_meta.f, "S").what == "Lua")
    local m2 = dm.d_run.m2
    local vm = dm.d_run.vm
    local js = dm.d_run.js
    local tb = meta.trace_before or 0
    local hook_ok = (not steady) or ((meta.hook_hits or 0) > 0)
    local pass = okc and identity and sem_ok and hook_ok and m2_clean(m2) and
                 vm.black == 0 and vm.penalty == 0 and
                 dm.d_compile.js.callframe_compiled == 1 and
                 dm.d_compile.js.callframe_rejects == 0
    local reason = pass and "hook_semantics_exact" or
      ("hook_bad:okc=" .. tostring(okc) .. ";identity=" .. tostring(identity) ..
       ";sem=" .. tostring(sem_ok) .. ";m2=" .. L.fmt_m2(m2) ..
       ";vm=" .. L.fmt_vm(vm) .. ";cerr=" .. tostring(prep_meta.cerr))
    if pass and L.is_default then
      if not steady and tb <= 0 then
        pass = false; reason = "default_warm_trace_before_hook_missing"
      elseif not steady and js.callframe_built < 1 then
        pass = false; reason = "callframe_built_stat_missing"
      end
    elseif pass and L.is_joff then
      if tb ~= 0 then pass = false; reason = "joff_trace_before_hook_present"
      elseif js.callframe_built ~= 0 then pass = false; reason = "joff_callframe_built_nonzero" end
    end
    if pass and policy then
      -- jit.off policy is expected to remove the trace; no replay/penalty.
      if vm.black ~= 0 or vm.penalty ~= 0 then
        pass = false; reason = "policy_vm_dirty"
      end
    end
    L.info(probe, tag .. "_trace_before", tb)
    L.info(probe, tag .. "_trace_after", dm.tr_after)
    L.info(probe, tag .. "_vm", L.fmt_vm(vm))
    L.crit(probe, phase, crit, pass,
      reason .. ";tb=" .. tostring(tb) .. ";ta=" .. tostring(dm.tr_after) ..
      ";js=" .. L.fmt_js(js) .. ";vm=" .. L.fmt_vm(vm))
  end)
end

-- P7: exact line/count/hook-error parity on accepted effectful callframe trace.
L.guard(probe, "p7_checkhook_build", function()
  L.info(probe, "checkhook_build", L.checkhook)
end)

run_hook_case("p7_line", "P7", "effectful_hook_line_parity",
  function(meta) return make_steady_hook_runner("line", 0, meta) end, false, true)
run_hook_case("p7_count1", "P7", "effectful_hook_count1_parity",
  function(meta) return make_steady_hook_runner("count", 1, meta) end, false, true)
run_hook_case("p7_count7", "P7", "effectful_hook_count7_parity",
  function(meta) return make_steady_hook_runner("count", 7, meta) end, false, true)
run_hook_case("p7_hook_error", "P7", "hook_error_traceback_parity",
  function(meta) return make_steady_error_runner(meta) end, false, true)

-- P8: mid-trace hook installation, clear, error continuation, policy abort.
run_hook_case("p8_install_line", "P8", "midtrace_hook_install_line",
  function(meta) return make_hook_runner("line", 0, meta) end, false)
run_hook_case("p8_install_count", "P8", "midtrace_hook_install_count",
  function(meta) return make_hook_runner("count", 1, meta) end, false)
run_hook_case("p8_clear", "P8", "midtrace_hook_clear",
  function(meta) return make_clear_runner(meta) end, false)
run_hook_case("p8_error", "P8", "midtrace_hook_error_callback",
  function(meta) return make_error_runner(meta) end, false)
run_hook_case("p8_policy", "P8", "midtrace_policy_abort_continuation",
  function(meta) return make_policy_runner(meta) end, true)

L.finish(probe)
