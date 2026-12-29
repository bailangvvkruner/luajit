-- Verifier-owned M11-S2 P2/P3/P4/P11 effect-then-deopt at exact later PC,
-- no whole-call replay, multiple committed string-key effects, dynamic
-- string-key TSETV capacity guard, loops/branches/missing-or-extra args/
-- multiret/early returns and debug identity.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_resume"
L.header(probe)

local SRC_MULTI_EFFECT = [[
local function f(t, k, v)
  t.foo = t.foo + 1
  t.bar = t.bar + 2
  local a = t[k] or 0
  t[k] = a + v
  return t.foo, t.bar, a + v
end
return f
]]

local SRC_CFG = [[
local function f(t, n, a, b)
  if n == nil then return "missing" end
  if n < 0 then return "neg", a end
  local i = 1
  local acc = 0
  while i <= n do
    t.foo = t.foo + i
    if a == nil then
      acc = acc + 1
    elseif b ~= nil then
      acc = acc + a + b
    else
      acc = acc + a
    end
    if i == 2 then
      t.bar = t.bar + 1
    end
    i = i + 1
  end
  if n == 1 then return "one", acc end
  return "many", acc, t.foo, t.bar
end
return f
]]

local function prepare_debug(meta)
  return function(vals, _o1, dmeta)
    local f = vals[1]
    meta.f = f
    meta.i0 = debug.getinfo(f, "S")
    meta.dump0 = string.dump(f)
    local okc, res, cerr = L.compile_entry(f)
    meta.okc = okc; meta.res = res; meta.cerr = cerr
    L.record_compile(dmeta, f, okc, res, cerr)
    meta.i1 = debug.getinfo(f, "S")
    if okc then meta.dump1 = string.dump(f) else meta.dump1 = "" end
    return nil
  end
end

-- P2/P3/P11: two committed TSETS effects, a dynamic TGETV/OR/ADD then a new-slot
-- TSETV guard failure at the exact later PC; committed effects exactly once,
-- intermediate value synchronized for resume, no replay.
L.guard(probe, "multi_effect_exact_pc", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 10, baz = 5 }
    local wr = L.pcall_capture(f, tw, "baz", 3)
    local wt = L.stable(tw, {}, 0)
    local tb = { foo = 1, bar = 10 }
    local e0 = L.entry_stats()
    local br = L.pcall_capture(f, tb, "newkey", 3)
    local e1 = L.entry_stats()
    meta.bad_delta = L.stats_delta(e1, e0)
    return "wr=" .. wr .. "|wt=" .. wt .. "|br=" .. br ..
           "|bt=" .. L.stable(tb, {}, 0) .. "|new=" .. tostring(tb.newkey)
  end
  local o1, o2, dm = L.dual_run(probe, "p2_multi_effect", SRC_MULTI_EFFECT,
                                runner, prepare)
  L.sem(probe, "resume_multi_effect_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "P2", "multi_effect_compile", dm)
  local d = dm.d_run.entry
  local bad = meta.bad_delta or {}
  local inv = o2:find("wr=OK:n=3:2,12,8|wt={\"bar\"=12;\"baz\"=8;\"foo\"=2}|", 1, true) ~= nil and
              o2:find("|br=OK:n=3:2,12,3|bt={\"bar\"=12;\"foo\"=2;\"newkey\"=3}|new=3", 1, true) ~= nil
  local exact = L.guard_declined(bad) and (bad.executed or 0) == 0 and
                (bad.replays or 0) == 0
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and comp_ok and
               exact and (d.executed or 0) >= 1 and (d.replays or 0) == 0
  L.crit(probe, "P2", "multi_effect_deopt_exact_once_no_replay", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";bad=" .. L.fmt_entry(bad) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P3", "multi_effect_deopt_exact_later_pc", pass and exact and inv,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";bad=" .. L.fmt_entry(bad))
  L.crit(probe, "P11", "multi_effect_no_replay_counter",
    sem_ok and (bad.replays or 0) == 0 and (d.replays or 0) == 0,
    "bad=" .. L.fmt_entry(bad) .. ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "multi_effect_bad_delta", L.fmt_entry(bad))
  L.info(probe, "multi_effect_run", L.fmt_entry(d))
end)

-- P4/P6/P7: whole-function CFG/branches/loops/missing-extra args/multiret/
-- early returns accepted path, Lua debug frame identity, trace quiescence.
L.guard(probe, "cfg_branches_loops_multiret", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { foo = 10, bar = 20 }
    local calls = {
      { t, nil },
      { t, 0, 5 },
      { t, 1, 3 },
      { t, 2 },
      { t, 3, 5, 7, "extra" },
      { t, 1 },
      { t, 4, -2 },
      { t, -1, 7 },
    }
    local parts = {}
    for i = 1, #calls do
      local c = calls[i]
      local r = L.pack(pcall(f, c[1], c[2], c[3], c[4], c[5]))
      if r[1] then
        local p = {}
        for j = 2, r.n do p[#p + 1] = L.stable(r[j], {}, 0) end
        parts[#parts + 1] = tostring(i) .. "=OK:n=" .. tostring(r.n - 1) ..
                            ":" .. table.concat(p, ",")
      else
        parts[#parts + 1] = tostring(i) .. "=ERR:" .. L.norm_addr(r[2])
      end
    end
    return table.concat(parts, "|") .. "|tfinal=" .. L.stable(t, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "p4_cfg", SRC_CFG, runner, prepare)
  L.sem(probe, "resume_cfg_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "P4", "cfg_compile", dm)
  local d = dm.d_run.entry
  local ncalls = 8
  local inv = o2:find("1=OK:n=1:\"missing\"|2=OK:n=4:\"many\",0,10,20|", 1, true) ~= nil and
              o2:find("|3=OK:n=2:\"one\",3|", 1, true) ~= nil and
              o2:find("|4=OK:n=4:\"many\",2,14,21|", 1, true) ~= nil and
              o2:find("|5=OK:n=4:\"many\",36,20,22|", 1, true) ~= nil and
              o2:find("|6=OK:n=2:\"one\",1|", 1, true) ~= nil and
              o2:find("|7=OK:n=4:\"many\",-8,31,23|", 1, true) ~= nil and
              o2:find("|8=OK:n=2:\"neg\",7|tfinal={\"bar\"=23;\"foo\"=31}", 1, true) ~= nil
  local trace_ok = dm.tr_after == 0 and dm.tr_orig == 0
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and
               L.debug_stable(meta, dm) and comp_ok and
               d.executed >= ncalls and d.deopts == 0 and d.declined == 0 and
               d.replays == 0
  L.crit(probe, "P4", "cfg_branches_loops_missing_multiret_early", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";okc=" .. tostring(meta.okc) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P6", "multiret_early_return_oracle_parity", pass and inv,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";d_run=" .. L.fmt_entry(d))
  L.crit(probe, "P7", "cfg_no_c_wrapper_debug_trace",
    meta.okc == true and meta.res == meta.f and L.debug_stable(meta, dm) and trace_ok,
    "okc=" .. tostring(meta.okc) .. ";debug_stable=" .. tostring(L.debug_stable(meta, dm)) ..
    ";tr_after=" .. tostring(dm.tr_after) .. ";tr_orig=" .. tostring(dm.tr_orig))
  L.crit(probe, "P11", "cfg_no_replay_counters",
    sem_ok and d.replays == 0 and d.deopts == 0 and d.declined == 0,
    "sem=" .. tostring(sem_ok) .. ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "cfg_run", L.fmt_entry(d))
end)

L.finish(probe)
