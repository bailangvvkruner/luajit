-- Verifier-owned M11-S1 P2/P5 runtime mutation after warm: parameter type,
-- table identity/alias, metatable, key type/capacity, and pre-effect guard
-- failure with exact oracle behavior and no stale facts/replay.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_mutation"
L.header(probe)

local SRC_ARITH_TABLE = [[
local function f(t, x)
  local a = x + 1
  t[1] = t[1] + a
  return a, t[1]
end
return f
]]

local SRC_ALIAS = [[
local function f(t, u, x)
  t[1] = t[1] + 1
  u[1] = u[1] + x
  return t[1], u[1]
end
return f
]]

local SRC_META_READ = [[
local function f(t, x)
  t[1] = t[1] + 1
  local v = (t[2] or 0) + x
  return v, t[1], t[2]
end
return f
]]

local SRC_KEY_TYPE = [[
local function f(t, k, x)
  local a = t[k]
  t[k] = (a or 0) + x
  return t[k], t[1]
end
return f
]]

local SRC_CAPACITY = [[
local function f(t, x)
  t[1] = t[1] + 1
  local v = t[8] or 0
  t[8] = v + x
  return t[1], t[8]
end
return f
]]

local SRC_TABLE_REPLACE = [[
local function f(t, x)
  t[1] = t[1] + x
  return t[1], t[1] * 2
end
return f
]]

local function pack_str(t, from)
  local vals = {}
  for i = from or 1, t.n do vals[#vals + 1] = L.stable(t[i], {}, 0) end
  return table.concat(vals, ",")
end

local function pcall_capture(f, ...)
  local r = L.pack(pcall(f, ...))
  if r[1] then return "OK:" .. pack_str(r, 2) end
  return "ERR:" .. L.norm_addr(r[2])
end

local function arith_string_runner(vals)
  local f = vals[1]
  local tw = { 10 }
  local wr = pcall_capture(f, tw, 1)
  local wt = L.stable(tw, {}, 0)
  local tb = { 10 }
  local br = pcall_capture(f, tb, "bad")
  return "wr=" .. wr .. "|wt=" .. wt .. "|br=" .. br ..
         "|bt=" .. L.stable(tb, {}, 0)
end

local function arith_meta_runner(vals)
  local f = vals[1]
  local tw = { 10 }
  local wr = pcall_capture(f, tw, 1)
  local wt = L.stable(tw, {}, 0)
  local meta_calls = 0
  local mt = {
    __add = function(a, b)
      meta_calls = meta_calls + 1
      return 100
    end
  }
  local tm = { 10 }
  local xm = setmetatable({}, mt)
  local mr = pcall_capture(f, tm, xm)
  return "wr=" .. wr .. "|wt=" .. wt .. "|mr=" .. mr ..
         "|mtr=" .. L.stable(tm, {}, 0) .. "|calls=" .. meta_calls
end

local function alias_distinct_then_alias_runner(vals)
  local f = vals[1]
  local tw, uw = { 10 }, { 20 }
  local w1, w2 = f(tw, uw, 2)
  local ta = { 10 }
  local a1, a2 = f(ta, ta, 3)
  return "w=" .. tostring(w1) .. "," .. tostring(w2) ..
         "|wt=" .. L.stable(tw, {}, 0) ..
         "|uw=" .. L.stable(uw, {}, 0) ..
         "|a=" .. tostring(a1) .. "," .. tostring(a2) ..
         "|ta=" .. L.stable(ta, {}, 0)
end

local function alias_alias_then_distinct_runner(vals)
  local f = vals[1]
  local tw = { 10 }
  local w1, w2 = f(tw, tw, 2)
  local td1, td2 = { 10 }, { 20 }
  local a1, a2 = f(td1, td2, 3)
  return "w=" .. tostring(w1) .. "," .. tostring(w2) ..
         "|tw=" .. L.stable(tw, {}, 0) ..
         "|a=" .. tostring(a1) .. "," .. tostring(a2) ..
         "|td1=" .. L.stable(td1, {}, 0) ..
         "|td2=" .. L.stable(td2, {}, 0)
end

local function meta_read_runner(vals)
  local f = vals[1]
  local tw = { 10, 5 }
  local w1, w2, w3 = f(tw, 2)
  local calls = 0
  local mt = {
    __index = function(t, k)
      calls = calls + 1
      if k == 2 then return 40 end
    end
  }
  local tm = setmetatable({ 10 }, mt)
  local m1, m2, m3 = f(tm, 2)
  return "w=" .. tostring(w1) .. "," .. tostring(w2) .. "," .. tostring(w3) ..
         "|wt=" .. L.stable(tw, {}, 0) ..
         "|m=" .. tostring(m1) .. "," .. tostring(m2) .. "," .. tostring(m3) ..
         "|mt=" .. L.stable(getmetatable(tm), {}, 0) ..
         "|calls=" .. calls
end

local function meta_empty_runner(vals)
  local f = vals[1]
  local tw = { 10, 5 }
  local w1, w2, w3 = f(tw, 2)
  local tm = setmetatable({ 10 }, {})
  local m1, m2, m3 = f(tm, 2)
  return "w=" .. tostring(w1) .. "," .. tostring(w2) .. "," .. tostring(w3) ..
         "|wt=" .. L.stable(tw, {}, 0) ..
         "|m=" .. tostring(m1) .. "," .. tostring(m2) .. "," .. tostring(m3) ..
         "|m1=" .. L.stable(tm[1], {}, 0) ..
         "|m2=" .. L.stable(tm[2], {}, 0)
end

local function key_type_runner(vals)
  local f = vals[1]
  local tw = { 10 }
  local wr = pcall_capture(f, tw, 1, 2)
  local wt = L.stable(tw, {}, 0)
  local tb = { bad = 7 }
  local br = pcall_capture(f, tb, "bad", 3)
  return "wr=" .. wr .. "|wt=" .. wt .. "|br=" .. br ..
         "|bt=" .. L.stable(tb, {}, 0)
end

local function capacity_runner(vals)
  local f = vals[1]
  local tw = { 1, 2, 3, 4, 5, 6, 7, 10 }
  local wr = pcall_capture(f, tw, 2)
  local wt = L.stable(tw, {}, 0)
  local tb = { 10 }
  local br = pcall_capture(f, tb, 3)
  return "wr=" .. wr .. "|wt=" .. wt .. "|br=" .. br ..
         "|bt=" .. L.stable(tb, {}, 0)
end

local function table_replace_runner(vals)
  local f = vals[1]
  local tw = { 10 }
  local wr = pcall_capture(f, tw, 5)
  local td = { 100 }
  local br = pcall_capture(f, td, 7)
  return "wr=" .. wr .. "|wt=" .. L.stable(tw, {}, 0) ..
         "|br=" .. br .. "|dt=" .. L.stable(td, {}, 0)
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

local function run_mut_case(case_name, phase, src, runner, sem_name,
                            invariant_fn, min_exec, allow_error)
  L.guard(probe, case_name, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle then prepare = prepare_compile(meta) end
    local o1, o2, dm = L.dual_run(probe, "p5_" .. case_name, src, runner,
                                  prepare)
    L.sem(probe, sem_name, o2)
    if L.is_oracle then return end
    local sem_ok = (o1 == o2)
    local comp_ok = L.crit_entry_compile(probe, phase, case_name .. "_compile", dm)
    local d = dm.d_run.entry
    local invariants = invariant_fn and invariant_fn(o2) or true
    local replay_zero = d.replays == 0
    local exec_ok = d.executed >= (min_exec or 1)
    local pass = dm.okc == true and dm.res == dm.f and sem_ok and invariants and
                 replay_zero and exec_ok
    if allow_error == false and o2:find("|br=ERR:", 1, true) then pass = false end
    L.crit(probe, phase, case_name .. "_mutation_exact_once", pass,
      "okc=" .. tostring(dm.okc) .. ";sem=" .. tostring(sem_ok) ..
      ";inv=" .. tostring(invariants) .. ";replays=" .. tostring(d.replays) ..
      ";d_run=" .. L.fmt_entry(d) .. ";cerr=" .. tostring(dm.cerr))
    L.crit(probe, "P5", case_name .. "_no_stale_fact", pass and sem_ok,
      "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(invariants) ..
      ";d_run=" .. L.fmt_entry(d))
    L.info(probe, case_name .. "_run", L.fmt_entry(d))
    if not comp_ok then
      L.info(probe, case_name .. "_compile", L.fmt_entry(dm.d_compile.entry))
    end
  end)
end

-- Runtime parameter type change number -> string: guard must fail before the
-- committed store; bytecode fallback errors exactly like oracle with t[1]
-- unchanged (no partial XI effect).
run_mut_case("arith_string", "P2", SRC_ARITH_TABLE, arith_string_runner,
  "mut_arith_string",
  function(o2)
    return o2:find("|wt={1=12}|", 1, true) ~= nil and
           o2:find("|bt={1=10}|", 1, true) ~= nil and
           o2:find("|br=ERR:", 1, true) ~= nil
  end, 1, true)

-- Runtime parameter type change number -> table with __add metamethod:
-- decline/deopt before effect, oracle metamethod runs exactly once, no replay.
run_mut_case("arith_meta", "P5", SRC_ARITH_TABLE, arith_meta_runner,
  "mut_arith_meta",
  function(o2)
    return o2:find("|wt={1=12}|", 1, true) ~= nil and
           o2:find("|mr=OK:100,110|", 1, true) ~= nil and
           o2:find("|mtr={1=110}|", 1, true) ~= nil and
           o2:find("|calls=1", 1, true) ~= nil
  end, 1, true)

-- Table identity: warm distinct then alias, and warm alias then distinct.
run_mut_case("alias_distinct_to_alias", "P5", SRC_ALIAS,
  alias_distinct_then_alias_runner, "mut_alias_distinct_to_alias",
  function(o2)
    return o2:find("|w=11,22|", 1, true) ~= nil and
           o2:find("|a=14,14|", 1, true) ~= nil and
           o2:find("|ta={1=14}|", 1, true) ~= nil
  end, 1, true)

run_mut_case("alias_alias_to_distinct", "P5", SRC_ALIAS,
  alias_alias_then_distinct_runner, "mut_alias_alias_to_distinct",
  function(o2)
    return o2:find("|w=13,13|", 1, true) ~= nil and
           o2:find("|tw={1=13}|", 1, true) ~= nil and
           o2:find("|a=11,23|", 1, true) ~= nil and
           o2:find("|td1={1=11}|", 1, true) ~= nil and
           o2:find("|td2={1=23}|", 1, true) ~= nil
  end, 1, true)

-- Metatable added after warm: null-metatable guard must decline/deopt before
-- any effect; __index metamethod must run in official fallback exactly twice.
run_mut_case("metatable_added", "P5", SRC_META_READ, meta_read_runner,
  "mut_metatable_added",
  function(o2)
    return o2:find("|w=7,11,5|", 1, true) ~= nil and
           o2:find("|m=42,11,40|", 1, true) ~= nil and
           o2:find("|calls=2", 1, true) ~= nil
  end, 1, true)

-- Non-null metatable without metamethod still must decline before effect.
run_mut_case("metatable_empty", "P5", SRC_META_READ, meta_empty_runner,
  "mut_metatable_empty",
  function(o2)
    return o2:find("|w=7,11,5|", 1, true) ~= nil and
           o2:find("|m=2,11,nil|", 1, true) ~= nil and
           o2:find("|m1=11|", 1, true) ~= nil and
           o2:find("|m2=nil", 1, true) ~= nil
  end, 1, true)

-- Key type mutation numeric -> string and table slot/content mutation.
run_mut_case("key_type", "P5", SRC_KEY_TYPE, key_type_runner,
  "mut_key_type",
  function(o2)
    return o2:find("|wr=OK:12,12|", 1, true) ~= nil and
           o2:find("|wt={1=12}|", 1, true) ~= nil and
           o2:find("|br=OK:10,nil|", 1, true) ~= nil and
           o2:find('|bt={"bad"=10}|', 1, true) ~= nil
  end, 1, true)

-- Capacity/existing-slot mutation: warm table has slot 8; fresh table has
-- only slot 1. Guard must fail at or before slot 8 without resizing inside
-- XI; fallback commits t[1] once and grows table through official bytecode.
run_mut_case("capacity_slot", "P5", SRC_CAPACITY, capacity_runner,
  "mut_capacity_slot",
  function(o2)
    return o2:find("|wr=OK:2,12|", 1, true) ~= nil and
           o2:find("|wt={1=2;2=2;3=3;4=4;5=5;6=6;7=7;8=12}|", 1, true) ~= nil and
           o2:find("|br=OK:11,3|", 1, true) ~= nil and
           o2:find("|bt={1=11;8=3}|", 1, true) ~= nil
  end, 1, true)

-- Warm then replace parameter table with identical shape but different
-- identity/contents; no stale table/key/capacity facts may leak.
run_mut_case("table_identity", "P5", SRC_TABLE_REPLACE, table_replace_runner,
  "mut_table_identity",
  function(o2)
    return o2:find("|wr=OK:15,30|", 1, true) ~= nil and
           o2:find("|wt={1=15}|", 1, true) ~= nil and
           o2:find("|br=OK:107,214|", 1, true) ~= nil and
           o2:find("|dt={1=107}|", 1, true) ~= nil
  end, 1, true)

L.finish(probe)
