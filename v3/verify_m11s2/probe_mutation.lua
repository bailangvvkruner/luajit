-- Verifier-owned M11-S2 S5/S6/P4/P9/P11 runtime alias/table/metatable/key/
-- capacity mutation after warm; no stale warm assumptions; metamethod tables
-- fail closed; no replay counters.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_mutation"
L.header(probe)

local SRC_ALIAS = [[
local function f(t, u, x)
  local a = t.foo
  t.foo = a + x
  u.foo = u.foo + a
  return t.foo, u.foo
end
return f
]]

local SRC_TABLE_PARAM = [[
local function f(t, x)
  local a = t.foo
  t.foo = a + x
  return t.foo, t.bar
end
return f
]]

local SRC_KEY_MUTATION = [[
local function f(t, k, v)
  local a = t[k]
  local b = a + v
  t[k] = b
  return a, b, t[k]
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

-- S6/P4: alias t == u after warm must not be assumed for later distinct
-- parameters or different aliasing shapes.
L.guard(probe, "runtime_alias_mutation", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local ta = { foo = 3 }
    local ra = L.pcall_capture(f, ta, ta, 2)
    local sa = L.stable(ta, {}, 0)
    local t2, u2 = { foo = 10 }, { foo = 20 }
    local r2 = L.pcall_capture(f, t2, u2, 2)
    local s2 = L.stable(t2, {}, 0) .. "/" .. L.stable(u2, {}, 0)
    local t3 = { foo = 2 }
    local r3 = L.pcall_capture(f, t3, t3, 3)
    local s3 = L.stable(t3, {}, 0)
    return "ra=" .. ra .. "|sa=" .. sa .. "|r2=" .. r2 .. "|s2=" .. s2 ..
           "|r3=" .. r3 .. "|s3=" .. s3
  end
  local o1, o2, dm = L.dual_run(probe, "s6_alias", SRC_ALIAS, runner, prepare)
  L.sem(probe, "mutation_alias_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "S6", "mutation_alias_compile", dm)
  local d = dm.d_run.entry
  local inv = o2:find("ra=OK:n=2:8,8|sa={\"foo\"=8}|", 1, true) ~= nil and
              o2:find("|r2=OK:n=2:12,30|s2={\"foo\"=12}/{\"foo\"=30}|", 1, true) ~= nil and
              o2:find("|r3=OK:n=2:7,7|s3={\"foo\"=7}", 1, true) ~= nil
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and comp_ok and
               d.executed >= 3 and d.deopts == 0 and d.declined == 0 and d.replays == 0
  L.crit(probe, "S6", "runtime_alias_mutation_no_aliasing_assumption", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";okc=" .. tostring(meta.okc) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P4", "alias_mutation_oracle_parity", pass and sem_ok and inv,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv))
  L.crit(probe, "P5", "alias_mutation_no_stale_facts",
    sem_ok and inv and (d.replays or 0) == 0,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "alias_run", L.fmt_entry(d))
end)

-- S6/P4/P9: runtime table replacement/capacity, in-place metatable addition
-- after warm with observable __index/__newindex fallback exactly once.
L.guard(probe, "runtime_table_metatable_mutation", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local t1 = { foo = 1, bar = 10 }
    local r1 = L.pcall_capture(f, t1, 3)
    local s1 = L.stable(t1, {}, 0)
    local t2 = { foo = 2, bar = 20, a = 1, b = 2, c = 3, d = 4, e = 5, f = 6 }
    local r2 = L.pcall_capture(f, t2, 5)
    local s2 = L.stable(t2, {}, 0)
    local t3 = { foo = 3, bar = 30 }
    local r3 = L.pcall_capture(f, t3, 1)
    local s3 = L.stable(t3, {}, 0)
    -- In-place mutation after warm: remove slot and add metatable.
    local calls = 0
    t1.foo = nil
    setmetatable(t1, {
      __index = function(_, k)
        calls = calls + 1
        if k == "foo" then return 40 end
        return nil
      end,
      __newindex = function(_, k, v)
        calls = calls + 1
        rawset(_, k, v)
      end,
    })
    local e0 = L.entry_stats()
    local r4 = L.pcall_capture(f, t1, 2)
    local e1 = L.entry_stats()
    meta.meta_delta = L.stats_delta(e1, e0)
    meta.meta_calls = calls
    return "r1=" .. r1 .. "|s1=" .. s1 .. "|r2=" .. r2 .. "|s2=" .. s2 ..
           "|r3=" .. r3 .. "|s3=" .. s3 .. "|r4=" .. r4 ..
           "|s4=" .. L.stable(t1, {}, 0) .. "|calls=" .. tostring(calls)
  end
  local o1, o2, dm = L.dual_run(probe, "s6_table_meta", SRC_TABLE_PARAM,
                                runner, prepare)
  L.sem(probe, "mutation_table_meta_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "S6", "mutation_table_meta_compile", dm)
  local d = dm.d_run.entry
  local md = meta.meta_delta or {}
  local inv = o2:find("r1=OK:n=2:4,10|s1={\"bar\"=10;\"foo\"=4}|", 1, true) ~= nil and
              o2:find("|r2=OK:n=2:7,20|", 1, true) ~= nil and
              o2:find("|r3=OK:n=2:4,30|s3={\"bar\"=30;\"foo\"=4}|", 1, true) ~= nil and
              o2:find("|r4=OK:n=2:42,10|s4={\"bar\"=10;\"foo\"=42}|calls=2", 1, true) ~= nil
  local guard_ok = L.guard_declined(md)
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and comp_ok and
               guard_ok and (meta.meta_calls or 0) == 2 and
               (md.replays or 0) == 0 and (d.replays or 0) == 0 and
               (d.executed or 0) >= 3
  L.crit(probe, "S6", "runtime_table_capacity_metatable_mutation", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";guard=" .. tostring(guard_ok) .. ";calls=" .. tostring(meta.meta_calls) ..
    ";meta_d=" .. L.fmt_entry(md) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P9", "runtime_metatable_addition_fail_closed",
    pass and guard_ok and (meta.meta_calls or 0) == 2,
    "guard=" .. tostring(guard_ok) .. ";calls=" .. tostring(meta.meta_calls) ..
    ";meta_d=" .. L.fmt_entry(md))
  L.crit(probe, "P4", "runtime_table_replacement_oracle_parity", pass and sem_ok and inv,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv))
  L.crit(probe, "P5", "table_meta_mutation_no_stale_facts",
    pass and sem_ok and inv and (md.replays or 0) == 0,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";meta_d=" .. L.fmt_entry(md))
  L.crit(probe, "P11", "mutation_no_replay_from_warm",
    sem_ok and (md.replays or 0) == 0 and (d.replays or 0) == 0,
    "meta_d=" .. L.fmt_entry(md) .. ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "table_meta_run", L.fmt_entry(d))
end)

-- S5/P4/P11: runtime key mutation (string existing -> string existing ->
-- numeric existing -> missing string key error); no stale key fact and no
-- replay; where the runtime key is unsupported/declined it must remain
-- semantically identical to oracle.
L.guard(probe, "runtime_key_mutation", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { foo = 1, bar = 5, [1] = 9 }
    local r1 = L.pcall_capture(f, t, "foo", 2)
    local s1 = L.stable(t, {}, 0)
    local r2 = L.pcall_capture(f, t, "bar", 2)
    local s2 = L.stable(t, {}, 0)
    local e0 = L.entry_stats()
    local r3 = L.pcall_capture(f, t, 1, 2)
    local e1 = L.entry_stats()
    meta.num_delta = L.stats_delta(e1, e0)
    local s3 = L.stable(t, {}, 0)
    local e2 = L.entry_stats()
    local r4 = L.pcall_capture(f, t, "missing", 2)
    local e3 = L.entry_stats()
    meta.missing_delta = L.stats_delta(e3, e2)
    return "r1=" .. r1 .. "|s1=" .. s1 .. "|r2=" .. r2 .. "|s2=" .. s2 ..
           "|r3=" .. r3 .. "|s3=" .. s3 .. "|r4=" .. r4 ..
           "|s4=" .. L.stable(t, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "s5_key_mutation", SRC_KEY_MUTATION,
                                runner, prepare)
  L.sem(probe, "mutation_key_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "S5", "mutation_key_compile", dm)
  local d = dm.d_run.entry
  local nd = meta.num_delta or {}
  local md = meta.missing_delta or {}
  local inv = o2:find("r1=OK:n=3:1,3,3|s1={1=9;\"bar\"=5;\"foo\"=3}|", 1, true) ~= nil and
              o2:find("|r2=OK:n=3:5,7,7|", 1, true) ~= nil and
              o2:find("|r3=OK:n=3:9,11,11|", 1, true) ~= nil and
              o2:find("|s3={1=11;\"bar\"=7;\"foo\"=3}|r4=ERR:", 1, true) ~= nil and
              o2:find("|s4={1=11;\"bar\"=7;\"foo\"=3}", 1, true) ~= nil
  local guard_ok = L.guard_declined(md)
  local accounted = (d.executed or 0) + (d.deopts or 0) + (d.declined or 0)
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and comp_ok and
               guard_ok and (d.executed or 0) >= 2 and
               (d.executed or 0) + (d.deopts or 0) + (d.declined or 0) >= 4 and
               (d.replays or 0) == 0 and (nd.replays or 0) == 0 and
               (md.replays or 0) == 0
  L.crit(probe, "S5", "runtime_key_mutation_guards_no_stale_key", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";guard=" .. tostring(guard_ok) .. ";accounted=" .. tostring(accounted) ..
    ";num_d=" .. L.fmt_entry(nd) .. ";missing_d=" .. L.fmt_entry(md) ..
    ";d_run=" .. L.fmt_entry(d) .. ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P4", "key_mutation_oracle_parity", pass and sem_ok and inv,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv))
  L.crit(probe, "P5", "key_mutation_no_stale_facts",
    pass and sem_ok and inv and (nd.replays or 0) == 0 and (md.replays or 0) == 0,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";num_d=" .. L.fmt_entry(nd) .. ";missing_d=" .. L.fmt_entry(md))
  L.crit(probe, "P11", "key_mutation_no_replay",
    sem_ok and (d.replays or 0) == 0 and (nd.replays or 0) == 0 and
    (md.replays or 0) == 0,
    "nd=" .. L.fmt_entry(nd) .. ";md=" .. L.fmt_entry(md) ..
    ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "key_mutation_run", L.fmt_entry(d))
end)

L.finish(probe)
