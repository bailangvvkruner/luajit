-- Verifier-owned M11-S2 S1/P2/P3/P9 string constants, primitive/string
-- EQ/NE, string relational LT/LE/GT/GE oracle parity, mixed-type pre-effect
-- decline, exact-PC post-effect deopt/no-replay and metamethod fail-closed
-- surface.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_string"
L.header(probe)

local SRC_EQ_PRIM = [[
local function f(x, y)
  local e1 = x == "alpha"
  local e2 = y ~= "beta"
  local e3 = x == y
  if e1 and e2 then return "ab", 1 end
  if e3 then return "eq", 2 end
  if not e1 then return "na", 3 end
  return "other", 4
end
return f
]]

local SRC_EQ_UNSUP = [[
local function f(t, x)
  local a = t.foo + 1
  t.foo = a
  local e = x == "alpha"
  t.bar = t.bar + (e and 1 or 0)
  return e, a, t.foo, t.bar
end
return f
]]

local SRC_REL_STRING = [[
local function f(a, b)
  local lt = a < b
  local le = a <= b
  local gt = a > b
  local ge = a >= b
  local c1 = a < "m"
  local c2 = b <= "m"
  local c3 = a > "a"
  local c4 = b >= "z"
  return lt, le, gt, ge, c1, c2, c3, c4
end
return f
]]

local SRC_EQ_META = [[
local function f(t, x, y)
  t.foo = t.foo + 1
  local e = x == y
  t.bar = t.bar + (e and 1 or 0)
  return e, t.foo, t.bar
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

-- S1: primitive/string scalar EQ/NE must be accepted and execute through S2
-- for all primitive operand types (including mixed primitive types).
L.guard(probe, "eq_primitive", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local calls = {
      { "alpha", "gamma" }, { "alpha", "beta" }, { "zeta", "beta" },
      { 7, "beta" }, { nil, "beta" }, { true, "beta" },
      { 7, 7 }, { true, true }, { false, false }, { "alpha", "alpha" },
    }
    local ncalls = 10
    local parts = {}
    for i = 1, ncalls do
      local c = calls[i]
      parts[#parts + 1] = tostring(i) .. "=" .. L.pcall_capture(f, c[1], c[2])
    end
    return table.concat(parts, "|")
  end
  local o1, o2, dm = L.dual_run(probe, "s1_eq_primitive", SRC_EQ_PRIM,
                                runner, prepare)
  L.sem(probe, "string_eq_primitive_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "S1", "string_eq_primitive_compile", dm)
  local run_ok = L.crit_entry_run(probe, "S1", "string_eq_primitive_run", dm, 10, false)
  local d = dm.d_run.entry
  local pass = sem_ok and meta.okc == true and meta.res == meta.f and L.debug_stable(meta, dm) and
               comp_ok and run_ok and d.executed >= 10 and d.deopts == 0 and
               d.declined == 0 and d.replays == 0
  L.crit(probe, "S1", "string_eq_primitive_oracle_parity", pass,
    "sem=" .. tostring(sem_ok) .. ";okc=" .. tostring(meta.okc) ..
    ";accepted_expected=10;d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.info(probe, "eq_primitive_run", L.fmt_entry(d))
end)

-- S1/P2: unsupported equality operand (table) after a committed string-key
-- table effect must decline at the exact later source PC, effect exactly once,
-- no whole-call replay.
L.guard(probe, "eq_unsupported_pre_effect", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 0 }
    local wr = L.pcall_capture(f, tw, "alpha")
    local wt = L.stable(tw, {}, 0)
    local tb = { foo = 1, bar = 0 }
    local e0 = L.entry_stats()
    local br = L.pcall_capture(f, tb, {})
    local e1 = L.entry_stats()
    meta.bad_delta = L.stats_delta(e1, e0)
    return "wr=" .. wr .. "|wt=" .. wt .. "|br=" .. br ..
           "|bt=" .. L.stable(tb, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "s1_eq_unsupported", SRC_EQ_UNSUP,
                                runner, prepare)
  L.sem(probe, "string_eq_unsupported_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "S1", "string_eq_unsupported_compile", dm)
  local d = dm.d_run.entry
  local bad = meta.bad_delta or {}
  local inv = o2:find("|wt={\"bar\"=1;\"foo\"=2}|", 1, true) ~= nil and
              o2:find("|br=OK:n=4:false,2,2,0|", 1, true) ~= nil and
              o2:find("|bt={\"bar\"=0;\"foo\"=2}", 1, true) ~= nil
  local guard_ok = L.guard_declined(bad)
  local exact_once = inv and (bad.executed or 0) == 0 and (bad.replays or 0) == 0
  local pass = sem_ok and meta.okc == true and meta.res == meta.f and comp_ok and
               inv and guard_ok and exact_once and d.replays == 0 and
               (d.executed or 0) >= 1
  L.crit(probe, "P2", "string_eq_unsupported_pre_effect_no_replay", pass,
    "sem=" .. tostring(sem_ok) .. ";okc=" .. tostring(meta.okc) ..
    ";inv=" .. tostring(inv) .. ";guard=" .. tostring(guard_ok) ..
    ";exact_once=" .. tostring(exact_once) ..
    ";bad=" .. L.fmt_entry(bad) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "S1", "string_eq_mixed_pre_effect_decline", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";guard=" .. tostring(guard_ok) .. ";bad=" .. L.fmt_entry(bad))
  L.info(probe, "eq_unsupported_run", L.fmt_entry(d))
  L.info(probe, "eq_unsupported_bad_delta", L.fmt_entry(bad))
end)

-- S1: all string relational operators (dynamic and string-constant forms)
-- must either execute correctly through S2 or fail closed pre-effect/opt-in
-- with exact oracle parity. No wrong result/error/alloc is accepted.
L.guard(probe, "rel_string_parity", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local calls = {
    { "a", "b" }, { "b", "a" }, { "m", "m" }, { "", "a" },
    { "a\0", "a\0b" }, { "aa", "a" }, { "z", "a" }, { "\255", "\001" },
  }
  local ncalls = 8
  local function runner(vals)
    local f = vals[1]
    local parts = {}
    for i = 1, ncalls do
      local c = calls[i]
      parts[#parts + 1] = tostring(i) .. "=" .. L.pcall_capture(f, c[1], c[2])
    end
    return table.concat(parts, "|")
  end
  local o1, o2, dm = L.dual_run(probe, "s1_rel_string", SRC_REL_STRING,
                                runner, prepare)
  L.sem(probe, "string_rel_string_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local dcomp = dm.d_compile.entry
  local drun = dm.d_run.entry
  local pass = false
  local mode = "FAIL"
  if meta.okc == false then
    local rejected = L.is_reject_error(meta.cerr) and
                     meta.res == nil and dcomp.complete == true and
                     (dcomp.rejected or 0) >= 1 and (dcomp.compiled or 0) == 0 and
                     (dcomp.replays or 0) == 0
    mode = "OPTIN_REJECT"
    pass = rejected and sem_ok and L.debug_stable(meta, dm) and
           (drun.replays or 0) == 0
  else
    local compiled = meta.okc == true and meta.res == meta.f and
                     dcomp.complete == true and (dcomp.compiled or 0) >= 1 and
                     (dcomp.rejected or 0) == 0 and (dcomp.replays or 0) == 0
    local deopts = drun.deopts or 0
    local declined = drun.declined or 0
    local executed = drun.executed or 0
    local accounted = executed + deopts + declined
    local guard_counters = (deopts == 0 or (drun.guard_failures or 0) > 0)
    local fallback_ok = accounted >= ncalls or
                        (executed >= ncalls and deopts == 0 and declined == 0)
    mode = (deopts == 0 and declined == 0) and "ACCEPTED" or
           ((deopts > 0) and "DEOPT" or "DECLINED")
    pass = compiled and sem_ok and L.debug_stable(meta, dm) and
           (drun.replays or 0) == 0 and guard_counters and
           (executed + deopts + declined >= ncalls or
            (executed >= ncalls and deopts == 0 and declined == 0))
  end
  L.crit(probe, "S1", "string_rel_string_oracle_parity", pass,
    "mode=" .. mode .. ";sem=" .. tostring(sem_ok) ..
    ";okc=" .. tostring(meta.okc) .. ";cerr=" .. L.enc(tostring(meta.cerr or "")) ..
    ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun))
  L.info(probe, "rel_string_mode", mode)
  L.info(probe, "rel_string_run", L.fmt_entry(drun))
end)

-- Mixed-type string relational comparisons: number vs string error and table
-- metamethod. If compiled, the guard must decline at the comparison PC before
-- any metamethod/error in accepted path; prior committed effect exactly once.
local function run_rel_mixed(op, tag)
  local src = string.format([[
local function f(t, x, y)
  t.foo = t.foo + 1
  local a = t.foo
  local r = x %s y
  t.bar = t.bar + a
  return r, a, t.foo, t.bar
end
return f
]], op)
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 0 }
    local wr = L.pcall_capture(f, tw, "abc", "abd")
    local wt = L.stable(tw, {}, 0)
    local tb = { foo = 1, bar = 0 }
    local e0 = L.entry_stats()
    local br = L.pcall_capture(f, tb, 7, "abd")
    local e1 = L.entry_stats()
    meta.bad_delta = L.stats_delta(e1, e0)
    local tm = { foo = 1, bar = 0 }
    local calls = 0
    local mt = {
      __lt = function(a, b) calls = calls + 1; return true end,
      __le = function(a, b) calls = calls + 1; return false end,
    }
    setmetatable(tm, mt)
    local e2 = L.entry_stats()
    local xm = setmetatable({}, mt)
    local ym = setmetatable({}, mt)
    local mr = L.pcall_capture(f, tm, xm, ym)
    local e3 = L.entry_stats()
    meta.meta_delta = L.stats_delta(e3, e2)
    meta.meta_calls = calls
    return "wr=" .. wr .. "|wt=" .. wt .. "|br=" .. br ..
           "|bt=" .. L.stable(tb, {}, 0) .. "|mr=" .. mr ..
           "|mt=" .. L.stable(tm, {}, 0) .. "|calls=" .. tostring(calls)
  end
  L.guard(probe, "rel_mixed_" .. tag, function()
    local o1, o2, dm = L.dual_run(probe, "s1_rel_mixed_" .. tag, src,
                                  runner, prepare)
    L.sem(probe, "string_rel_mixed_" .. tag, o2)
    if L.is_oracle then return end
    local sem_ok = (o1 == o2)
    local dcomp = dm.d_compile.entry
    local drun = dm.d_run.entry
    local compiled = meta.okc == true and meta.res == meta.f
    local optin_reject = meta.okc == false and meta.res == nil and
                         L.is_reject_error(meta.cerr) and
                         dcomp.complete == true and
                         (dcomp.rejected or 0) >= 1 and
                         (dcomp.compiled or 0) == 0
    local inv_warm = o2:find("wr=OK:n=4:true,2,2,2|wt={\"bar\"=2;\"foo\"=2}", 1, true) ~= nil or
                     o2:find("wr=OK:n=4:false,2,2,2|wt={\"bar\"=2;\"foo\"=2}", 1, true) ~= nil
    local inv_err = o2:find("|br=ERR:", 1, true) ~= nil and
                    o2:find("|bt={\"bar\"=0;\"foo\"=2}|", 1, true) ~= nil
    local inv_meta = o2:find("|mt={\"bar\"=2;\"foo\"=2}|", 1, true) ~= nil and
                     o2:find("|calls=1", 1, true) ~= nil
    local bad = meta.bad_delta or {}
    local md = meta.meta_delta or {}
    local guard_err = L.guard_declined(bad) or optin_reject
    local guard_meta = L.guard_declined(md) or optin_reject
    local exact_err = (bad.executed or 0) == 0 and (bad.replays or 0) == 0
    local exact_meta = (md.executed or 0) == 0 and (md.replays or 0) == 0
    local pass = sem_ok and inv_warm and inv_err and inv_meta and
                 guard_err and guard_meta and exact_err and exact_meta and
                 (drun.replays or 0) == 0 and
                 ((compiled and dcomp.complete == true and
                   (dcomp.compiled or 0) >= 1 and (dcomp.rejected or 0) == 0) or
                  (optin_reject and (dcomp.replays or 0) == 0))
    L.crit(probe, "S1", "string_rel_mixed_" .. tag .. "_pre_effect", pass,
      "sem=" .. tostring(sem_ok) .. ";okc=" .. tostring(meta.okc) ..
      ";warm=" .. tostring(inv_warm) .. ";err=" .. tostring(inv_err) ..
      ";meta=" .. tostring(inv_meta) .. ";calls=" .. tostring(meta.meta_calls) ..
      ";guard_err=" .. tostring(guard_err) .. ";guard_meta=" .. tostring(guard_meta) ..
      ";bad=" .. L.fmt_entry(bad) .. ";meta_d=" .. L.fmt_entry(md) ..
      ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun) ..
      ";cerr=" .. L.enc(tostring(meta.cerr or "")))
    L.crit(probe, "P2", "string_rel_mixed_" .. tag .. "_no_replay", pass and
      (drun.replays or 0) == 0,
      "sem=" .. tostring(sem_ok) .. ";drun=" .. L.fmt_entry(drun) ..
      ";bad=" .. L.fmt_entry(bad) .. ";meta_d=" .. L.fmt_entry(md))
    L.crit(probe, "P3", "string_rel_mixed_" .. tag .. "_exact_later_pc",
      pass and (optin_reject or
        ((L.guard_declined(bad) and L.guard_declined(md)) and
         inv_err and inv_meta)),
      "optin_reject=" .. tostring(optin_reject) ..
      ";bad=" .. L.fmt_entry(bad) .. ";meta_d=" .. L.fmt_entry(md) ..
      ";inv_err=" .. tostring(inv_err) .. ";inv_meta=" .. tostring(inv_meta))
    L.info(probe, "rel_mixed_" .. tag .. "_run", L.fmt_entry(drun))
  end)
end

run_rel_mixed("<", "lt")
run_rel_mixed("<=", "le")
run_rel_mixed(">", "gt")
run_rel_mixed(">=", "ge")

-- S1/P9: equality between two tables with __eq must not invoke the metamethod
-- in the accepted path; after a prior effect it must decline pre-effect at the
-- EQ PC and the bytecode fallback invokes __eq exactly once.
L.guard(probe, "eq_metamethod_once", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 0 }
    local wr = L.pcall_capture(f, tw, "a", "a")
    local wt = L.stable(tw, {}, 0)
    local calls = 0
    local mt = {
      __eq = function(a, b) calls = calls + 1; return true end,
    }
    local tb = { foo = 1, bar = 0 }
    local x = setmetatable({}, mt)
    local y = setmetatable({}, mt)
    local e0 = L.entry_stats()
    local br = L.pcall_capture(f, tb, x, y)
    local e1 = L.entry_stats()
    meta.bad_delta = L.stats_delta(e1, e0)
    return "wr=" .. wr .. "|wt=" .. wt .. "|br=" .. br ..
           "|bt=" .. L.stable(tb, {}, 0) .. "|calls=" .. tostring(calls)
  end
  local o1, o2, dm = L.dual_run(probe, "s1_eq_meta", SRC_EQ_META,
                                runner, prepare)
  L.sem(probe, "string_eq_meta_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "S1", "string_eq_meta_compile", dm)
  local inv = o2:find("|wt={\"bar\"=1;\"foo\"=2}|", 1, true) ~= nil and
              o2:find("|br=OK:n=3:true,2,1|", 1, true) ~= nil and
              o2:find("|bt={\"bar\"=1;\"foo\"=2}|", 1, true) ~= nil and
              o2:find("|calls=1", 1, true) ~= nil
  local bad = meta.bad_delta or {}
  local guard_ok = L.guard_declined(bad)
  local accepted_path_absent = guard_ok and (bad.executed or 0) == 0 and
                               (bad.replays or 0) == 0
  local pass = sem_ok and meta.okc == true and meta.res == meta.f and comp_ok and
               inv and accepted_path_absent and (dm.d_run.entry.replays or 0) == 0
  L.crit(probe, "P9", "string_eq_metamethod_pre_effect_once", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";guard=" .. tostring(guard_ok) .. ";bad=" .. L.fmt_entry(bad) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry) .. ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P11", "string_no_replay_counters",
    sem_ok and (dm.d_run.entry.replays or 0) == 0 and
    (bad.replays or 0) == 0 and comp_ok,
    "sem=" .. tostring(sem_ok) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry) ..
    ";bad=" .. L.fmt_entry(bad))
  L.info(probe, "eq_meta_run", L.fmt_entry(dm.d_run.entry))
end)

L.finish(probe)
