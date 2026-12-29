-- Verifier-owned M11-S2 S5/P2/P3/P4/P11 string-key TGETS/TSETS exact-once
-- effects, after-effect guard failure at the exact later PC with no replay,
-- dynamic string-key TGETV/TSETV existing-slot/meta/key/capacity guards, and
-- read-only GETUPVAL with no SETUPVAL support.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_table"
L.header(probe)

local SRC_STRKEY_BASIC = [[
local function f(t, x)
  local a = t.foo
  local b = t.foo + x
  t.foo = b
  local c = t.bar
  t.bar = c + a
  return a, b, c, t.foo, t.bar
end
return f
]]

local SRC_AFTER_EFFECT = [[
local function f(t, t2)
  local a = t.foo + 1
  t.foo = a
  local b = t2.bar
  t.bar = t.bar + b
  return a, b, t.foo, t.bar
end
return f
]]

local SRC_DYN_TGETV = [[
local function f(t, k, v)
  local a = t[k]
  local b = a + v
  t[k] = b
  return a, b, t[k]
end
return f
]]

local SRC_DYN_TSETV_CAP = [[
local function f(t, k, v)
  local a = t.foo + v
  t.foo = a
  local b = (t[k] or 0) + v
  t[k] = b
  return a, b, t.foo, t[k]
end
return f
]]

local SRC_GETUPVAL_PURE = [[
local up = 7
local function f(x)
  local a = x + up
  local b = up * 2
  return a, b
end
return f
]]

local SRC_SETUPVAL_REJECT = [[
local n = 0
local function f(t)
  t.foo = t.foo + 1
  n = n + 1
  return n
end
return f
]]

local function prepare_debug(meta, capture_upval)
  return function(vals, _o1, dmeta)
    local f = vals[1]
    meta.f = f
    meta.i0 = debug.getinfo(f, "S")
    meta.dump0 = string.dump(f)
    if capture_upval then
      local name, uv = debug.getupvalue(f, 1)
      meta.upname = name
      meta.upinitial = uv
    end
    local okc, res, cerr = L.compile_entry(f)
    meta.okc = okc; meta.res = res; meta.cerr = cerr
    L.record_compile(dmeta, f, okc, res, cerr)
    meta.i1 = debug.getinfo(f, "S")
    meta.dump1 = string.dump(f)
    return nil
  end
end

-- S4/P1: fixed string-key TGETS/TSETS exact-once effects and accepted execution.
L.guard(probe, "strkey_basic", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta, false) end
  local function runner(vals)
    local f = vals[1]
    local t1 = { foo = 5, bar = 7 }
    local r1 = L.pcall_capture(f, t1, 3)
    local t2 = { foo = -2, bar = 100 }
    local r2 = L.pcall_capture(f, t2, 11)
    return "r1=" .. r1 .. "|t1=" .. L.stable(t1, {}, 0) ..
           "|r2=" .. r2 .. "|t2=" .. L.stable(t2, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "s5_strkey_basic", SRC_STRKEY_BASIC,
                                runner, prepare)
  L.sem(probe, "table_strkey_basic_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "S4", "string_key_gets_sets_compile", dm)
  local run_ok = L.crit_entry_run(probe, "S4", "string_key_gets_sets_run_counts",
                                  dm, 2, false)
  local d = dm.d_run.entry
  local inv = o2:find("r1=OK:n=5:5,8,7,8,12|t1={\"bar\"=12;\"foo\"=8}|", 1, true) ~= nil and
              o2:find("|r2=OK:n=5:-2,9,100,9,98|t2={\"bar\"=98;\"foo\"=9}", 1, true) ~= nil
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and
               L.debug_stable(meta, dm) and comp_ok and run_ok and
               d.executed >= 2 and d.deopts == 0 and d.declined == 0 and
               d.replays == 0
  L.crit(probe, "S4", "string_key_gets_sets_exact_once", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";okc=" .. tostring(meta.okc) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P1", "string_key_gets_sets_no_wrapper",
    meta.okc == true and meta.res == meta.f and L.debug_stable(meta, dm),
    "okc=" .. tostring(meta.okc) .. ";dump_stable=" .. tostring(L.debug_stable(meta, dm)))
  L.info(probe, "strkey_basic_run", L.fmt_entry(d))
end)

-- P2/P3/S5: committed TSETS t.foo effect followed by later TGETS t2.bar guard
-- failure at the exact later PC; t.foo must not replay and __index runs once.
L.guard(probe, "after_effect_guard", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta, false) end
  local function runner(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 10 }
    local t2w = { bar = 5 }
    local wr = L.pcall_capture(f, tw, t2w)
    local wt = "w=" .. L.stable(tw, {}, 0) .. ";t2w=" .. L.stable(t2w, {}, 0)
    local calls = 0
    local t2b = setmetatable({}, {
      __index = function(_, k)
        calls = calls + 1
        if k == "bar" then return 99 end
        return nil
      end,
    })
    local tb = { foo = 1, bar = 10 }
    local e0 = L.entry_stats()
    local br = L.pcall_capture(f, tb, t2b)
    local e1 = L.entry_stats()
    meta.bad_delta = L.stats_delta(e1, e0)
    meta.calls = calls
    return "wr=" .. wr .. "|" .. wt .. "|br=" .. br ..
           "|bt=" .. L.stable(tb, {}, 0) .. "|calls=" .. tostring(calls)
  end
  local o1, o2, dm = L.dual_run(probe, "s5_after_effect", SRC_AFTER_EFFECT,
                                runner, prepare)
  L.sem(probe, "table_after_effect_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "P2", "after_effect_guard_compile", dm)
  local d = dm.d_run.entry
  local bad = meta.bad_delta or {}
  local inv = o2:find("wr=OK:n=4:2,5,2,15|w={\"bar\"=15;\"foo\"=2};t2w={\"bar\"=5}|", 1, true) ~= nil and
              o2:find("|br=OK:n=4:2,99,2,109|bt={\"bar\"=109;\"foo\"=2}|calls=1", 1, true) ~= nil
  local guard_ok = L.guard_declined(bad)
  local no_replay = (bad.executed or 0) == 0 and (bad.replays or 0) == 0 and
                    (d.replays or 0) == 0 and (meta.calls == 1)
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and comp_ok and
               guard_ok and no_replay and (d.executed or 0) >= 1
  L.crit(probe, "P2", "after_effect_guard_failure_exact_once_no_replay", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";guard=" .. tostring(guard_ok) .. ";no_replay=" .. tostring(no_replay) ..
    ";bad=" .. L.fmt_entry(bad) .. ";d_run=" .. L.fmt_entry(d) ..
    ";calls=" .. tostring(meta.calls))
  L.crit(probe, "P3", "after_effect_guard_failure_exact_later_pc",
    pass and guard_ok and inv,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";guard=" .. tostring(guard_ok) .. ";bad=" .. L.fmt_entry(bad))
  L.info(probe, "after_effect_bad_delta", L.fmt_entry(bad))
  L.info(probe, "after_effect_run", L.fmt_entry(d))
end)

-- S5/P3/P4: dynamic string-key TGETV/TSETV guards on existing slot, missing
-- slot capacity growth after an effect, invalid key, and metamethod table.
L.guard(probe, "dynamic_tgetv_tsetv", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta, false) end
  local function runner(vals)
    local f = vals[1]
    -- Warm accepted dynamic string key existing slot.
    local tw = { foo = 1 }
    local wr = L.pcall_capture(f, tw, "foo", 2)
    local wt = L.stable(tw, {}, 0)
    -- Missing slot: nil + v error before TSETV; pre-effect decline/no state change.
    local tm = { foo = 1 }
    local e0 = L.entry_stats()
    local mr = L.pcall_capture(f, tm, "missing", 2)
    local e1 = L.entry_stats()
    meta.missing_delta = L.stats_delta(e1, e0)
    local mt = L.stable(tm, {}, 0)
    -- Invalid numeric key: key guard pre-effect, no state change, oracle error.
    local tn = { foo = 1 }
    local e2 = L.entry_stats()
    local nr = L.pcall_capture(f, tn, 1, 2)
    local e3 = L.entry_stats()
    meta.numkey_delta = L.stats_delta(e3, e2)
    local nt = L.stable(tn, {}, 0)
    -- Metamethod table keyed by string, __newindex must not be invoked in
    -- accepted path; guard fails at first TGETV pre-effect, fallback once.
    local calls = 0
    local mm = setmetatable({ foo = 1 }, {
      __index = function(_, k)
        calls = calls + 1
        if k == "virt" then return 5 end
        return nil
      end,
      __newindex = function(_, k, v)
        calls = calls + 1
        rawset(_, k, v)
      end,
    })
    local e4 = L.entry_stats()
    local mtr = L.pcall_capture(f, mm, "virt", 3)
    local e5 = L.entry_stats()
    meta.meta_delta = L.stats_delta(e5, e4)
    meta.meta_calls = calls
    return "wr=" .. wr .. "|wt=" .. wt .. "|mr=" .. mr .. "|mt=" .. mt ..
           "|nr=" .. nr .. "|nt=" .. nt .. "|mtr=" .. mtr ..
           "|mmt=" .. L.stable(mm, {}, 0) .. "|mkey=" .. tostring(mm.virt) ..
           "|calls=" .. tostring(calls)
  end
  local o1, o2, dm = L.dual_run(probe, "s5_dynamic_base", SRC_DYN_TGETV,
                                runner, prepare)
  L.sem(probe, "table_dynamic_tgetv_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "S5", "dynamic_tgetv_compile", dm)
  local d = dm.d_run.entry
  local inv = o2:find("wr=OK:n=3:1,3,3|wt={\"foo\"=3}|", 1, true) ~= nil and
              o2:find("|mr=ERR:", 1, true) ~= nil and
              o2:find("|mt={\"foo\"=1}|", 1, true) ~= nil and
              o2:find("|nr=ERR:", 1, true) ~= nil and
              o2:find("|nt={\"foo\"=1}|", 1, true) ~= nil
  local missing = meta.missing_delta or {}
  local numkey = meta.numkey_delta or {}
  local mdelta = meta.meta_delta or {}
  local key_guard = L.guard_declined(numkey)
  local meta_guard = L.guard_declined(mdelta)
  local no_replay = (missing.replays or 0) == 0 and (numkey.replays or 0) == 0 and
                    (mdelta.replays or 0) == 0 and (d.replays or 0) == 0
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and comp_ok and
               (d.executed or 0) >= 1 and key_guard and meta_guard and no_replay and
               (meta.meta_calls or 0) == 2
  L.crit(probe, "S5", "dynamic_string_key_tgetv_tsetv_guards", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";key_guard=" .. tostring(key_guard) .. ";meta_guard=" .. tostring(meta_guard) ..
    ";no_replay=" .. tostring(no_replay) .. ";calls=" .. tostring(meta.meta_calls) ..
    ";missing=" .. L.fmt_entry(missing) .. ";numkey=" .. L.fmt_entry(numkey) ..
    ";meta_d=" .. L.fmt_entry(mdelta) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P4", "dynamic_string_key_invalid_key_decline_pre_effect",
    pass and key_guard and inv,
    "key_guard=" .. tostring(key_guard) .. ";inv=" .. tostring(inv) ..
    ";numkey=" .. L.fmt_entry(numkey))
  L.info(probe, "dynamic_base_run", L.fmt_entry(d))
end)

-- S5/P2/P3/P4: dynamic TSETV missing slot after a committed string-key TSETS
-- effect must decline at TSETV PC, preserve prior effect exactly once, and let
-- bytecode grow table once; missing slot must not be applied twice.
L.guard(probe, "dynamic_tsetv_capacity_after_effect", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta, false) end
  local function runner(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 5 }
    local wr = L.pcall_capture(f, tw, "bar", 2)
    local wt = L.stable(tw, {}, 0)
    local tb = { foo = 1, bar = 5 }
    local e0 = L.entry_stats()
    local br = L.pcall_capture(f, tb, "newkey", 2)
    local e1 = L.entry_stats()
    meta.bad_delta = L.stats_delta(e1, e0)
    return "wr=" .. wr .. "|wt=" .. wt .. "|br=" .. br ..
           "|bt=" .. L.stable(tb, {}, 0) .. "|new=" .. tostring(tb.newkey)
  end
  local o1, o2, dm = L.dual_run(probe, "s5_tsetv_cap", SRC_DYN_TSETV_CAP,
                                runner, prepare)
  L.sem(probe, "table_dynamic_tsetv_capacity_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "S5", "dynamic_tsetv_compile", dm)
  local d = dm.d_run.entry
  local bad = meta.bad_delta or {}
  local inv = o2:find("wr=OK:n=4:3,7,3,7|wt={\"bar\"=7;\"foo\"=3}|", 1, true) ~= nil and
              o2:find("|br=OK:n=4:3,2,3,2|bt={\"bar\"=5;\"foo\"=3;\"newkey\"=2}|new=2", 1, true) ~= nil
  local guard_ok = L.guard_declined(bad)
  local no_replay = (bad.executed or 0) == 0 and (bad.replays or 0) == 0 and
                    (d.replays or 0) == 0
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and comp_ok and
               guard_ok and no_replay and (d.executed or 0) >= 1
  L.crit(probe, "S5", "dynamic_tsetv_capacity_guard_after_effect", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";guard=" .. tostring(guard_ok) .. ";no_replay=" .. tostring(no_replay) ..
    ";bad=" .. L.fmt_entry(bad) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P2", "dynamic_tsetv_capacity_no_replay", pass,
    "bad=" .. L.fmt_entry(bad) .. ";d_run=" .. L.fmt_entry(d))
  L.crit(probe, "P3", "dynamic_tsetv_capacity_exact_later_pc", pass and inv,
    "inv=" .. tostring(inv) .. ";bad=" .. L.fmt_entry(bad))
  L.info(probe, "tsetv_cap_bad_delta", L.fmt_entry(bad))
end)

-- S7/P1/P4/P11: read-only GETUPVAL accepted; runtime upvalue mutation and
-- type change cannot leave stale facts; no SETUPVAL admission.
L.guard(probe, "getupval_pure", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta, true) end
  local function runner(vals)
    local f = vals[1]
    local r1 = L.pcall_capture(f, 3)
    local r2 = L.pcall_capture(f, 5)
    local name1, uv1 = debug.getupvalue(f, 1)
    local set_ok = false
    if name1 == "up" then set_ok = debug.setupvalue(f, 1, 20) ~= nil end
    local r3 = L.pcall_capture(f, 3)
    local name2, uv2 = debug.getupvalue(f, 1)
    local set2 = false
    if name2 == "up" then set2 = debug.setupvalue(f, 1, "z") ~= nil end
    local r4 = L.pcall_capture(f, 3)
    return "r1=" .. r1 .. "|r2=" .. r2 .. "|set=" .. tostring(set_ok) ..
           "|r3=" .. r3 .. "|set2=" .. tostring(set2) .. "|r4=" .. r4 ..
           "|uvname=" .. tostring(name1)
  end
  local o1, o2, dm = L.dual_run(probe, "s7_getupval_pure", SRC_GETUPVAL_PURE,
                                runner, prepare)
  L.sem(probe, "table_getupval_pure_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "S7", "getupval_compile", dm)
  local d = dm.d_run.entry
  local inv = o2:find("r1=OK:n=2:10,14|r2=OK:n=2:12,14|set=true|", 1, true) ~= nil and
              o2:find("|r3=OK:n=2:23,40|set2=true|r4=ERR:", 1, true) ~= nil and
              o2:find("|uvname=up", 1, true) ~= nil
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and
               L.debug_stable(meta, dm) and meta.upname == "up" and
               meta.upinitial == 7 and comp_ok and d.replays == 0
  L.crit(probe, "S7", "read_only_getupval_and_runtime_mutation", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";okc=" .. tostring(meta.okc) .. ";up=" .. tostring(meta.upname) .. "=" ..
    tostring(meta.upinitial) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P1", "getupval_no_wrapper_identity",
    meta.okc == true and meta.res == meta.f and L.debug_stable(meta, dm),
    "okc=" .. tostring(meta.okc) .. ";dump_stable=" .. tostring(L.debug_stable(meta, dm)))
  L.crit(probe, "P4", "getupval_runtime_mutation_no_stale_fact", sem_ok and inv and
    d.replays == 0,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "getupval_run", L.fmt_entry(d))
end)

-- S7/P9: SETUPVAL must be rejected pre-effect and not opt in.
L.guard(probe, "setupval_reject", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta, false) end
  local function runner(vals)
    local f = vals[1]
    local t1 = { foo = 1 }
    local r1 = L.pcall_capture(f, t1)
    local t2 = { foo = 10 }
    local r2 = L.pcall_capture(f, t2)
    return "r1=" .. r1 .. "|t1=" .. L.stable(t1, {}, 0) ..
           "|r2=" .. r2 .. "|t2=" .. L.stable(t2, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "s7_setupval_reject", SRC_SETUPVAL_REJECT,
                                runner, prepare)
  L.sem(probe, "table_setupval_reject_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local dcomp = dm.d_compile.entry
  local drun = dm.d_run.entry
  local inv = o2:find("r1=OK:n=1:1|t1={\"foo\"=2}|", 1, true) ~= nil and
              o2:find("|r2=OK:n=1:2|t2={\"foo\"=11}", 1, true) ~= nil
  local rejected = meta.okc == false and meta.res == nil and
                   L.is_reject_error(meta.cerr) and dcomp.complete == true and
                   (dcomp.rejected or 0) >= 1 and (dcomp.compiled or 0) == 0 and
                   (dcomp.replays or 0) == 0
  local no_entry = (drun.executed or 0) == 0 and (drun.replays or 0) == 0 and
                   (drun.compiled or 0) == 0
  local pass = sem_ok and inv and rejected and no_entry and L.debug_unchanged(meta, dm)
  L.crit(probe, "P9", "setupval_rejected_pre_effect", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";okc=" .. tostring(meta.okc) .. ";err=" .. L.enc(tostring(meta.cerr or "")) ..
    ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun))
  L.crit(probe, "P3", "setupval_reject_no_activation", pass and no_entry,
    "dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun))
  L.info(probe, "setupval_compile", L.fmt_entry(dcomp))
end)

L.finish(probe)
