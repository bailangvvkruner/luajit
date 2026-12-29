-- Verifier-owned M11-S1 P2/P3 effect-then-deopt, no-replay and exact live
-- state materialization probes.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_resume"
L.header(probe)

-- Effect (existing-slot raw table update) followed by an arithmetic guard
-- failure. Warm call is numeric; runtime call passes a string y. The live
-- local `a` was computed before the store and must be materialized exactly
-- before resuming at the later bytecode PC; t[1] must change exactly once.
local SRC_EFFECT_DEOPT = [[
local function f(t, x, y)
  local a = x + 1
  t[1] = t[1] + 1
  local b = a * 2 + y
  t[2] = t[2] + b
  return a, b, t[1], t[2]
end
return f
]]

-- Effectful multi-store loop with dynamic bound/local mutation: exact live
-- values (i, acc, a, n, table slots) and effect counts must match bytecode.
local SRC_LOOP_BOUND = [[
local function f(t, n, bump_at)
  local i = 1
  local acc = 0
  local a = 7
  while i <= n do
    local v = i * 3 + a
    t[1] = t[1] + 1
    if i == bump_at then
      n = n + 2
      a = a + 1
    end
    t[2] = t[2] + v
    acc = acc + v
    i = i + 1
  end
  return acc, t[1], t[2], a, i, n
end
return f
]]

-- Multiple independent stores on both sides of a dynamic loop-bound change.
local SRC_MULTI_EFFECT = [[
local function f(t, n, bump_at)
  local i = 1
  local acc = 0
  local a = 3
  local b = 5
  while i <= n do
    local v = (i * 3 + a) % 1000003
    t[1] = t[1] + 1
    t[5] = (t[5] * 3 + 1) % 1000003
    if i == bump_at then
      t[3] = t[3] + 1000
      n = n + 1
      a = a + 1
    end
    t[2] = t[2] + 2
    t[6] = (t[6] * 3 + 2) % 1000003
    t[4] = t[4] + 1
    acc = acc + v + b
    i = i + 1
  end
  return acc, t[1], t[2], t[3], t[4], t[5], t[6], a, i, n
end
return f
]]

local function pack_str(t, from)
  local vals = {}
  for i = from or 1, t.n do vals[#vals + 1] = L.stable(t[i], {}, 0) end
  return table.concat(vals, ",")
end

local function pack_run(f, ...)
  local r = L.pack(pcall(f, ...))
  if r[1] then
    return "OK:" .. pack_str(r, 2)
  end
  return "ERR:" .. L.norm_addr(r[2])
end

local function collect_f_locals(f, maxlvl)
  maxlvl = maxlvl or 12
  for lvl = 1, maxlvl do
    local fi = debug.getinfo(lvl, "f")
    if fi and fi.func == f then
      local parts = {}
      local idx = 1
      while true do
        local name, val = debug.getlocal(lvl, idx)
        if not name then break end
        if name:sub(1, 1) ~= "(" then
          parts[#parts + 1] = name .. "=" .. L.stable(val, {}, 0)
        end
        idx = idx + 1
      end
      table.sort(parts)
      return table.concat(parts, ";")
    end
  end
  return "NO_LOCAL_FRAME"
end

local function effect_deopt_runner(vals)
  local f = vals[1]
  local wt = { 10, 20 }
  local warm = pack_run(f, wt, 1, 2)
  local warm_t = L.stable(wt, {}, 0)
  local bt = { 10, 20 }
  local seen_locals = "UNSET"
  local handler = function(e)
    seen_locals = collect_f_locals(f)
    return tostring(e) .. "||" .. L.norm_addr(debug.traceback("", 1))
  end
  local ok, res = xpcall(function()
    return L.pack(f(bt, 1, "bad"))
  end, handler)
  local bad_part
  if ok then
    bad_part = "OK:" .. pack_str(res, 1)
  else
    bad_part = "ERR:" .. L.norm_addr(res)
  end
  return "warm=" .. warm .. "|wt=" .. warm_t ..
         "|bad=" .. bad_part .. "|bt=" .. L.stable(bt, {}, 0) ..
         "|locals=" .. seen_locals
end

local function loop_bound_runner(vals)
  local f = vals[1]
  local tw = { 0, 0 }
  local w = L.pack(f(tw, 8, 0))
  local wt = L.stable(tw, {}, 0)
  local tr = { 0, 0 }
  local r = L.pack(f(tr, 10, 5))
  return "w=" .. pack_str(w, 1) .. "|wt=" .. wt ..
         "|r=" .. pack_str(r, 1) .. "|rt=" .. L.stable(tr, {}, 0)
end

local function multi_effect_runner(vals)
  local f = vals[1]
  local tw = { 0, 0, 0, 0, 0, 0 }
  local w = L.pack(f(tw, 20, 0))
  local wt = L.stable(tw, {}, 0)
  local tr = { 0, 0, 0, 0, 0, 0 }
  local r = L.pack(f(tr, 100, 80))
  return "w=" .. pack_str(w, 1) .. "|wt=" .. wt ..
         "|r=" .. pack_str(r, 1) .. "|rt=" .. L.stable(tr, {}, 0)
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

-- P2/P3 case 1: effect then arithmetic guard failure, exact later PC and
-- materialized live local state.
L.guard(probe, "effect_deopt", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_compile(meta) end
  local o1, o2, dm = L.dual_run(probe, "p2_effect_deopt",
                                SRC_EFFECT_DEOPT, effect_deopt_runner,
                                prepare)
  L.sem(probe, "effect_deopt_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "P2", "effect_deopt_compile", dm)
  local deparsed = dm.d_run.entry
  local replay_zero = deparsed.replays == 0
  local pass = sem_ok and replay_zero and dm.okc == true and
               dm.res == dm.f
  L.crit(probe, "P2", "effect_deopt_no_replay", pass,
    "sem=" .. tostring(sem_ok) .. ";replay=" .. tostring(deparsed.replays) ..
    ";okc=" .. tostring(dm.okc) .. ";cerr=" .. tostring(dm.cerr))
  local state_ok = dm.okc == true and sem_ok and
                   o2:find("|bt={1=11;2=20}|", 1, true) ~= nil and
                   o2:find("|wt={1=11;2=26}|", 1, true) ~= nil
  L.crit(probe, "P2", "effect_committed_exactly_once", state_ok,
    "sem=" .. tostring(sem_ok) .. ";state=" .. L.enc(o2:sub(1, 240)))
  local deopt_ok = deparsed.deopts >= 1 and sem_ok and
                   o2:find("|locals=NO_LOCAL_FRAME", 1, true) == nil and
                   o2:find("|locals=UNSET", 1, true) == nil
  L.crit(probe, "P3", "post_effect_deopt_exact_later_pc", deopt_ok,
    "d_run=" .. L.fmt_entry(deparsed) .. ";sem=" .. tostring(sem_ok))
  local loc_ok = sem_ok and o2:find("|locals=", 1, true) ~= nil and
                 o2:find("|locals=NO_LOCAL_FRAME", 1, true) == nil and
                 o2:find("|locals=UNSET", 1, true) == nil
  L.crit(probe, "P3", "materialized_local_state_parity", loc_ok,
    "sem=" .. tostring(sem_ok) .. ";locals_match_oracle=" .. tostring(sem_ok) ..
    ";entry=" .. L.fmt_entry(deparsed))
  if not comp_ok then
    L.info(probe, "effect_deopt_compile", L.fmt_entry(dm.d_compile.entry))
  end
  L.info(probe, "effect_deopt_run", L.fmt_entry(deparsed))
  L.info(probe, "effect_deopt_raw", L.fmt_raw_stats(dm.entry_run_snapshot.raw))
end)

-- P2/P3 case 2: loop-bound and local mutation with live loop/table state.
L.guard(probe, "loop_bound", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_compile(meta) end
  local o1, o2, dm = L.dual_run(probe, "p2_loop_bound",
                                SRC_LOOP_BOUND, loop_bound_runner,
                                prepare)
  L.sem(probe, "loop_bound_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  L.crit_entry_compile(probe, "P3", "loop_bound_compile", dm)
  local d = dm.d_run.entry
  local invariants = o2:find("|rt={1=12;2=325}", 1, true) ~= nil and
                     o2:find("w=164,8,164,7,9,8|wt={1=8;2=164}|", 1, true) ~= nil
  local pass = sem_ok and invariants and d.replays == 0 and dm.okc == true
  L.crit(probe, "P2", "loop_bound_no_replay", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(invariants) ..
    ";d_run=" .. L.fmt_entry(d))
  L.crit(probe, "P3", "loop_bound_live_state_exact", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(invariants) ..
    ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "loop_bound_run", L.fmt_entry(d))
end)

-- P2/P3 case 3: multiple effect PCs before/after dynamic loop change.
L.guard(probe, "multi_effect", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_compile(meta) end
  local o1, o2, dm = L.dual_run(probe, "p2_multi_effect",
                                SRC_MULTI_EFFECT, multi_effect_runner,
                                prepare)
  L.sem(probe, "multi_effect_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  L.crit_entry_compile(probe, "P3", "multi_effect_compile", dm)
  local d = dm.d_run.entry
  local invariants = o2:find("|rt={1=101;2=202;3=1000;4=101;", 1, true) ~= nil and
                     o2:find("|wt={1=20;2=40;3=0;4=20;", 1, true) ~= nil
  local pass = sem_ok and invariants and d.replays == 0 and dm.okc == true and
               d.executed >= 1
  L.crit(probe, "P2", "multi_effect_ledger_exact", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(invariants) ..
    ";d_run=" .. L.fmt_entry(d))
  L.crit(probe, "P3", "multi_effect_live_values_exact", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(invariants) ..
    ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "multi_effect_run", L.fmt_entry(d))
end)

L.finish(probe)
