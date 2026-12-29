-- Verifier-owned M11-S2 S7/P4/P9 read-only GETUPVAL of mixed scalar upvalues,
-- runtime upvalue mutation with no stale facts, and SETUPVAL fail-closed
-- rejection before any effect.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_upval"
L.header(probe)

local SRC_UPVALUES = [[
local un = 4
local us = "z"
local ub = false
local function f(x)
  local a = x + un
  local s = us == "z"
  if ub then return a + 100, s end
  return a, s
end
return f
]]

local SRC_BOTH = [[
local up = 1
local function f(t)
  local a = up
  t.foo = t.foo + a
  up = a + 1
  return up, t.foo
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

local function find_upvalue(f, name)
  for i = 1, 64 do
    local n, v = debug.getupvalue(f, i)
    if n == nil then break end
    if n == name then return i, v end
  end
  return nil, nil
end

-- S7/P4/P11: read-only GETUPVAL for number/string/bool values and runtime
-- upvalue mutation, including type change to string causing oracle error.
L.guard(probe, "upvalues_runtime_mutation", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local r1 = L.pcall_capture(f, 3)
    local r2 = L.pcall_capture(f, 5)
    local i_un, v_un = find_upvalue(f, "un")
    local i_us, v_us = find_upvalue(f, "us")
    local i_ub, v_ub = find_upvalue(f, "ub")
    local set1 = false
    if i_un and i_us and i_ub then
      debug.setupvalue(f, i_un, 10)
      debug.setupvalue(f, i_us, "a")
      debug.setupvalue(f, i_ub, true)
      set1 = true
    end
    local r3 = L.pcall_capture(f, 3)
    local set2 = false
    if i_un then
      debug.setupvalue(f, i_un, "bad")
      set2 = true
    end
    local r4 = L.pcall_capture(f, 3)
    return "init=" .. tostring(v_un) .. "," .. tostring(v_us) .. "," ..
           tostring(v_ub) .. "|r1=" .. r1 .. "|r2=" .. r2 ..
           "|set1=" .. tostring(set1) .. "|r3=" .. r3 ..
           "|set2=" .. tostring(set2) .. "|r4=" .. r4
  end
  local o1, o2, dm = L.dual_run(probe, "s7_upvalues", SRC_UPVALUES, runner, prepare)
  L.sem(probe, "upval_runtime_mutation_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "S7", "getupval_multi_compile", dm)
  local d = dm.d_run.entry
  local inv = o2:find("init=4,z,false|r1=OK:n=2:7,true|r2=OK:n=2:9,true|", 1, true) ~= nil and
              o2:find("|set1=true|r3=OK:n=2:113,false|set2=true|r4=ERR:", 1, true) ~= nil
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and
               L.debug_stable(meta, dm) and comp_ok and d.replays == 0 and
               (d.executed or 0) >= 2
  L.crit(probe, "S7", "read_only_getupval_multi_and_no_stale", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";okc=" .. tostring(meta.okc) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P4", "runtime_upvalue_mutation_no_stale_fact",
    pass and sem_ok and inv,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";d_run=" .. L.fmt_entry(d))
  L.crit(probe, "P11", "upval_no_replay_counters",
    comp_ok and d.replays == 0 and sem_ok,
    "sem=" .. tostring(sem_ok) .. ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "upvalues_run", L.fmt_entry(d))
end)

-- S7/P9/P3: any SETUPVAL use must reject the whole function before effect;
-- no partial GETUPVAL optimization or activation.
L.guard(probe, "setupval_mixed_reject", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local t1 = { foo = 5 }
    local r1 = L.pcall_capture(f, t1)
    local t2 = { foo = 20 }
    local r2 = L.pcall_capture(f, t2)
    return "r1=" .. r1 .. "|t1=" .. L.stable(t1, {}, 0) ..
           "|r2=" .. r2 .. "|t2=" .. L.stable(t2, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "s7_setupval_mixed", SRC_BOTH,
                                runner, prepare)
  L.sem(probe, "upval_setupval_mixed_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local dcomp = dm.d_compile.entry
  local drun = dm.d_run.entry
  local inv = o2:find("r1=OK:n=2:2,6|t1={\"foo\"=6}|", 1, true) ~= nil and
              o2:find("|r2=OK:n=2:3,22|t2={\"foo\"=22}", 1, true) ~= nil
  local rejected = meta.okc == false and meta.res == nil and
                   L.is_reject_error(meta.cerr) and dcomp.complete == true and
                   (dcomp.rejected or 0) >= 1 and (dcomp.compiled or 0) == 0 and
                   (dcomp.replays or 0) == 0
  local no_entry = drun.complete == true and (drun.executed or 0) == 0 and
                   (drun.compiled or 0) == 0 and (drun.deopts or 0) == 0 and
                   (drun.replays or 0) == 0
  local pass = sem_ok and inv and rejected and no_entry and L.debug_stable(meta, dm)
  L.crit(probe, "P9", "setupval_mixed_rejected_pre_effect", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";okc=" .. tostring(meta.okc) .. ";err=" .. L.enc(tostring(meta.cerr or "")) ..
    ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun))
  L.crit(probe, "P3", "setupval_no_partial_activation", pass and no_entry,
    "dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun))
  L.crit(probe, "P11", "setupval_no_replay_counter",
    sem_ok and (dcomp.replays or 0) == 0 and (drun.replays or 0) == 0,
    "dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun))
  L.info(probe, "setupval_mixed_compile", L.fmt_entry(dcomp))
end)

L.finish(probe)
