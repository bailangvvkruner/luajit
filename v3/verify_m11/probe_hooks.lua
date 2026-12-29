-- Verifier-owned M11-S1 P8 active line/count hook decline-before-effect and
-- exact bytecode hook/error/traceback parity probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_hooks"
L.header(probe)

local SRC_HOOK = [[
local function f(t, n, x)
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    local y = i * 2 + x
    acc = acc + y
    if i == n then
      t[2] = t[2] + acc
    end
    i = i + 1
  end
  return acc, t[1], t[2]
end
return f
]]

local function pack_str(t, from)
  local parts = {}
  for i = from or 1, t.n do
    parts[#parts + 1] = L.stable(t[i], {}, 0)
  end
  return table.concat(parts, ",")
end

local function pcall_pack(f, ...)
  local r = L.pack(pcall(f, ...))
  if r[1] then
    return "OK:n=" .. tostring(r.n - 1) .. ":" .. pack_str(r, 2)
  end
  return "ERR:" .. L.norm_addr(r[2])
end

local function stack_snapshot(maxlvl)
  local parts = {}
  for lvl = 1, maxlvl or 8 do
    local di = debug.getinfo(lvl, "S")
    if not di then break end
    local what = (di.what == "C" or di.what == "Lua" or di.what == "main")
      and di.what or "other"
    parts[#parts + 1] = what .. ":" .. tostring(di.linedefined or -1) ..
                        ":" .. tostring(di.currentline or -1)
  end
  return table.concat(parts, ",")
end

local function hook_runner_factory(obs)
  return function(vals)
    local f = vals[1]
    -- Warm with no hooks: accepted function may enter XI here.
    local wt = { 0, 0 }
    local warm = pcall_pack(f, wt, 10, 3)
    local e_before_hooks = L.entry_stats()

    local function run_line(t, n, x)
      local hits = 0
      local lines = {}
      local first_stack = "UNSET"
      local function h(ev, line)
        hits = hits + 1
        if hits <= 120 then lines[#lines + 1] = tostring(line) end
        if hits == 1 then first_stack = stack_snapshot(8) end
      end
      debug.sethook(h, "l", 0)
      local r = pcall_pack(f, t, n, x)
      debug.sethook()
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0) ..
             "|hits=" .. hits .. "|lines=" .. table.concat(lines, ",") ..
             "|stack=" .. first_stack
    end

    local function run_count(t, n, x, count)
      local hits = 0
      local function h()
        hits = hits + 1
      end
      debug.sethook(h, "", count)
      local r = pcall_pack(f, t, n, x)
      debug.sethook()
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0) .. "|hits=" .. hits
    end

    local line4 = run_line({ 0, 0 }, 4, 3)
    local line6 = run_line({ 0, 0 }, 6, 1)
    local cnt1 = run_count({ 0, 0 }, 4, 3, 1)
    local cnt7 = run_count({ 0, 0 }, 4, 3, 7)
    local e_after_hooks = L.entry_stats()

    -- Hook error activation: raise from a line hook after several hits, no
    -- replay of already committed table effects, exact error/traceback.
    local t_err = { 0, 0 }
    local seen = 0
    local err_hits = 0
    local function he()
      err_hits = err_hits + 1
      seen = seen + 1
      if seen == 5 then
        debug.sethook()
        error("m11_hookstop")
      end
    end
    local function handler(e)
      return tostring(e) .. "||" .. L.norm_addr(debug.traceback("", 1))
    end
    debug.sethook(he, "l", 0)
    local ok, out = xpcall(function() return f(t_err, 5, 2) end, handler)
    debug.sethook()
    local hook_err = "ok=" .. tostring(ok) .. "|hits=" .. err_hits ..
                     "|out=" .. (ok and L.stable(out, {}, 0) or
                                 L.norm_addr(out)) ..
                     "|t=" .. L.stable(t_err, {}, 0)

    obs.e_before_hooks = e_before_hooks
    obs.e_after_hooks = e_after_hooks
    obs.d_hooks = L.stats_delta(e_after_hooks, e_before_hooks)
    obs.line4 = line4
    obs.line6 = line6
    obs.cnt1 = cnt1
    obs.cnt7 = cnt7
    obs.hook_err = hook_err
    return "warm=" .. warm .. "|wt=" .. L.stable(wt, {}, 0) ..
           "|line4=" .. line4 .. "|line6=" .. line6 ..
           "|cnt1=" .. cnt1 .. "|cnt7=" .. cnt7 ..
           "|hook_err=" .. hook_err
  end
end

local function prepare_compile(meta)
  return function(vals, _o1, dmeta)
    local f = vals[1]
    meta.f = f
    local okc, res, cerr = L.compile_entry(f)
    meta.okc = okc; meta.res = res; meta.cerr = cerr
    L.record_compile(dmeta, f, okc, res, cerr)
    return nil
  end
end

-- P8: warm, then line/count hooks and hook error parity.
L.guard(probe, "hooks_active", function()
  local meta = {}
  local obs = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_compile(meta) end
  local o1, o2, dm = L.dual_run(probe, "p8_hooks_active", SRC_HOOK,
                                hook_runner_factory(obs), prepare)
  L.sem(probe, "hooks_active_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  L.crit_entry_compile(probe, "P8", "hooks_compile", dm)
  local d = dm.d_run.entry
  local line_ok = o2:find("|line4=r=OK:n=3:32,4,32|t={1=4;2=32}|", 1, true) ~= nil and
                  o2:find("|line6=r=OK:n=3:48,6,48|t={1=6;2=48}|", 1, true) ~= nil
  local count_ok = o2:find("|cnt1=r=OK:n=3:32,4,32|t={1=4;2=32}|", 1, true) ~= nil and
                   o2:find("|cnt7=r=OK:n=3:32,4,32|t={1=4;2=32}|", 1, true) ~= nil
  local err_ok = o2:find("|hook_err=ok=false|hits=5|", 1, true) ~= nil and
                 o2:find("m11_hookstop", 1, true) ~= nil
  local dh = obs.d_hooks or {}
  local declined_ok = (dh.executed == 0) and (dh.compiled == 0) and
                      (dh.replays == 0) and ((dh.declined or 0) >= 1)
  local pass = dm.okc == true and dm.res == dm.f and sem_ok and line_ok and
               count_ok and err_ok and declined_ok and d.replays == 0
  L.crit(probe, "P8", "hooks_decline_before_effect_and_parity", pass,
    "okc=" .. tostring(dm.okc) .. ";sem=" .. tostring(sem_ok) ..
    ";line=" .. tostring(line_ok) .. ";count=" .. tostring(count_ok) ..
    ";err=" .. tostring(err_ok) .. ";declined=" .. tostring(declined_ok) ..
    ";d_hooks=" .. L.fmt_entry(dh) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(dm.cerr))
  L.crit(probe, "P8", "hook_traceback_no_extra_wrapper",
    sem_ok and err_ok and o2:find("|stack=Lua:", 1, true) ~= nil,
    "sem=" .. tostring(sem_ok) .. ";err=" .. tostring(err_ok))
  L.info(probe, "hooks_run", L.fmt_entry(d))
  L.info(probe, "hooks_delta_before_after", L.fmt_entry(dh))
  L.info(probe, "hooks_raw", L.fmt_raw_stats(obs.e_after_hooks and obs.e_after_hooks.raw or {}))
end)

-- P8: active line hook installed before the first call must decline at entry
-- even without a prior warm call; effect/help state stays exact once.
L.guard(probe, "hooks_prewarm", function()
  local meta = {}
  local obs = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_compile(meta) end
  local runner = function(vals)
    local f = vals[1]
    local e0 = L.entry_stats()
    local t = { 0, 0 }
    local hits = 0
    local lines = {}
    local function h(ev, line)
      hits = hits + 1
      if hits <= 120 then lines[#lines + 1] = tostring(line) end
    end
    debug.sethook(h, "l", 0)
    local r = pcall_pack(f, t, 4, 3)
    debug.sethook()
    local e1 = L.entry_stats()
    obs.d = L.stats_delta(e1, e0)
    obs.r = r
    return "r=" .. r .. "|t=" .. L.stable(t, {}, 0) .. "|hits=" .. hits ..
           "|lines=" .. table.concat(lines, ",")
  end
  local o1, o2, dm = L.dual_run(probe, "p8_hooks_prewarm", SRC_HOOK,
                                runner, prepare)
  L.sem(probe, "hooks_prewarm_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  L.crit_entry_compile(probe, "P8", "hooks_prewarm_compile", dm)
  local d = dm.d_run.entry
  local dh = obs.d or {}
  local effect_ok = o2:find("r=OK:n=3:32,4,32|t={1=4;2=32}|", 1, true) ~= nil
  local declined_ok = (dh.executed == 0) and (dh.compiled == 0) and
                      (dh.replays == 0) and ((dh.declined or 0) >= 1)
  local pass = dm.okc == true and dm.res == dm.f and sem_ok and effect_ok and
               declined_ok
  L.crit(probe, "P8", "hooks_prewarm_decline_before_effect", pass,
    "okc=" .. tostring(dm.okc) .. ";sem=" .. tostring(sem_ok) ..
    ";effect=" .. tostring(effect_ok) .. ";declined=" .. tostring(declined_ok) ..
    ";d_hook=" .. L.fmt_entry(dh) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(dm.cerr))
  L.info(probe, "hooks_prewarm_run", L.fmt_entry(d))
  L.info(probe, "hooks_prewarm_hook_delta", L.fmt_entry(dh))
end)

L.finish(probe)
