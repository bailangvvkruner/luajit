-- Verifier-owned M12-S1 P05 pre-effect exact-PC guard decline probe.
-- Nil/NaN dynamic key, unsupported value types (function/userdata/thread/
-- cdata), metatable and weak table, non-table base, unsupported arithmetic
-- operand, threshold-exceeded TNEW and TDUP all decline before their effect
-- at exact source PC with oracle error/location/metamethod/table-state parity,
-- no allocation/store commit, no postcommit deopt, no replay.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_predecline"
L.header(probe)

local SRC_RAWSTORE = [[
local function f(t, k, v)
  t[k] = v
  return t.pre
end
return f
]]

local SRC_CONSTSTORE = [[
local function f(t, v)
  t.k = v
  return t.k
end
return f
]]

local SRC_ARITH = [[
local function f(x, t)
  local y = x + 1
  t.y = y
  return y
end
return f
]]

local SRC_TNEW_THRESHOLD = [[
local function f(t)
  local a = {}
  t.a = a
  return a
end
return f
]]

local SRC_TDUP_THRESHOLD = [[
local function f(t)
  local a = { 1, 2, 3, 4 }
  t.a = a
  return a
end
return f
]]

local function pre_effect_stats(d)
  if not d or d.complete ~= true or d.keys_exact ~= true then return false end
  if (d.executed or 0) ~= 0 then return false end
  if (d.alloc_commits or 0) ~= 0 or (d.store_commits or 0) ~= 0 or
     (d.postcommit_deopts or 0) ~= 0 or (d.replays or 0) ~= 0 then
    return false
  end
  -- Runtime pre-effect guard failure: accepted entry, guard failure
  -- deoptimizes the call; entry_executed remains zero for that call.
  return (d.declined or 0) == 0 and (d.deopts or 0) >= 1 and
         (d.guard_failures or 0) >= 1
end

-- P05/P02: nil and NaN dynamic keys fail at TSETV before effect; VM errors
-- at exact line with traceback/locals parity; t.pre untouched.
L.guard(probe, "nil_nan_key_pre_effect", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { pre = "unchanged" }
    local e0 = L.entry_stats()
    local r1 = L.capture_error_trace(f, t, nil, 7)
    local r2 = L.capture_error_trace(f, t, 0 / 0, 8)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = t.pre == "unchanged" and next(t, "pre") == nil
    meta.val = val
    return "r1=" .. r1 .. "|r2=" .. r2 .. "|pre=" .. tostring(t.pre) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p05_nilnan", SRC_RAWSTORE,
                                runner, prepare)
  L.sem(probe, "predecline_nil_nan", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts >= 2 and
                   d.guard_failures >= 2 and d.postcommit_deopts == 0 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("r1=ERR:", 1, true) == 1 and
              o2:find("|r2=ERR:", 1, true) ~= nil and
              o2:find("|pre=unchanged|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P05", "nilnan_compile", dm)
  L.crit(probe, "P05", "nil_nan_key_pre_effect_exact_error_no_state",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit and pre_effect_stats(d),
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P05: unsupported values function/userdata/thread/cdata at TSET stores
-- decline pre-effect; oracle bytecode stores them and returns exact value.
L.guard(probe, "unsupported_values_pre_effect", function()
  local okf, ffi = pcall(require, "ffi")
  if not okf then error("FFI required for cdata unsupported-value probe") end
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local fn = function() return 7 end
    local th = coroutine.create(function() end)
    local ud = io.stdout
    local cd = ffi.new("int[1]", 5)
    local vals2 = { fn, th, ud, cd }
    local e0 = L.entry_stats()
    local out = {}
    local ts = {}
    for i = 1, 4 do
      local t = {}
      ts[i] = t
      out[i] = L.pcall_capture(f, t, vals2[i])
    end
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = ts[1].k == fn and ts[2].k == th and ts[3].k == ud and
                ts[4].k == cd and type(cd) == "cdata"
    meta.val = val
    return table.concat(out, "|") .. "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p05_unsupported_vals",
                                SRC_CONSTSTORE, runner, prepare)
  L.sem(probe, "predecline_unsupported_values", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts >= 4 and
                   d.guard_failures >= 4 and d.postcommit_deopts == 0 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("OK:n=1:<function>|OK:n=1:<thread>|", 1, true) ~= nil and
              o2:find("|OK:n=1:<userdata>|OK:n=1:<cdata>|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P05", "unsupported_vals_compile", dm)
  L.crit(probe, "P05", "unsupported_function_userdata_thread_cdata_pre_effect",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit and pre_effect_stats(d),
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P05: metatable on target table declines pre-effect; VM invokes __newindex
-- exactly once and returns nil via __index absence; raw table stays empty.
L.guard(probe, "metatable_pre_effect", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local calls = 0
    local backing = {}
    local t = setmetatable({}, {
      __newindex = function(self, k, v)
        calls = calls + 1
        rawset(backing, k, v)
      end,
    })
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, t, 88)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = calls == 1 and backing.k == 88 and t.k == nil and
                next(t) == nil
    meta.val = val
    return "r=" .. r .. "|calls=" .. tostring(calls) ..
           "|backing=" .. tostring(backing.k) .. "|tk=" .. tostring(t.k) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p05_metatable",
                                SRC_CONSTSTORE, runner, prepare)
  L.sem(probe, "predecline_metatable", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local inv = o2:find("r=OK:n=1:nil|calls=1|backing=88|tk=nil|val=true",
                      1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P05", "metatable_compile", dm)
  L.crit(probe, "P05", "metatable_table_pre_effect_metamethod_once",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and pre_effect_stats(d) and
    (d.declined + d.deopts) >= 1 and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P05/P07: weak-value table declines pre-effect; VM store works, weak entry
-- survives while value rooted, clears after drop+collect (outside LXIR).
L.guard(probe, "weak_table_pre_effect", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local wv = {}
    local t = setmetatable({}, { __mode = "v" })
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, t, wv)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local before = t.k == wv
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "collect")
    end
    local rooted = t.k == wv
    wv = nil
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "collect")
    end
    local cleared = t.k == nil
    local val = before and rooted and cleared
    meta.val = val
    return "r=" .. r .. "|before=" .. tostring(before) ..
           "|rooted=" .. tostring(rooted) .. "|cleared=" .. tostring(cleared) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p05_weak_table",
                                SRC_CONSTSTORE, runner, prepare)
  L.sem(probe, "predecline_weak", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local inv = o2:find("r=OK:n=1:{}|before=true|rooted=true|cleared=true|val=true",
                      1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P05", "weak_compile", dm)
  L.crit(probe, "P05", "weak_table_pre_effect_define_preclear_outside",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and pre_effect_stats(d) and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P05: non-table bases number/nil decline pre-effect at TSET and error at
-- exact line/traceback; no state mutated.
L.guard(probe, "non_table_base_pre_effect", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local e0 = L.entry_stats()
    local r1 = L.capture_error_trace(f, 5, 11)
    local r2 = L.capture_error_trace(f, nil, 12)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    return "r1=" .. r1 .. "|r2=" .. r2
  end
  local o1, o2, dm = L.dual_run(probe, "p05_nontable",
                                SRC_CONSTSTORE, runner, prepare)
  L.sem(probe, "predecline_nontable", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts >= 2 and
                   d.guard_failures >= 2 and d.postcommit_deopts == 0 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("r1=ERR:", 1, true) == 1 and
              o2:find("|r2=ERR:", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P05", "nontable_compile", dm)
  L.crit(probe, "P05", "non_table_base_pre_effect_error_location",
    o1 == o2 and inv and meta.okc == true and L.debug_stable(meta, dm) and
    stats_ok and pre_effect_stats(d) and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P05: unsupported arithmetic operands table/string fail at ADD pre-effect;
-- later table store never happens; exact error/traceback parity.
L.guard(probe, "unsupported_operand_pre_effect", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { keep = 1 }
    local e0 = L.entry_stats()
    local r1 = L.capture_error_trace(f, { 1 }, t)
    local r2 = L.capture_error_trace(f, "notnumber", t)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = t.keep == 1 and t.y == nil and next(t, "keep") == nil
    meta.val = val
    return "r1=" .. r1 .. "|r2=" .. r2 .. "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p05_arith", SRC_ARITH,
                                runner, prepare)
  L.sem(probe, "predecline_arith", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts >= 2 and
                   d.guard_failures >= 2 and d.postcommit_deopts == 0 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("r1=ERR:", 1, true) == 1 and
              o2:find("|r2=ERR:", 1, true) ~= nil and
              o2:find("|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P05", "arith_compile", dm)
  L.crit(probe, "P05", "unsupported_operand_pre_effect_no_later_store",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and pre_effect_stats(d) and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

local function threshold_case(probe_name, label, src, is_tdup)
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local okb, tabnew = pcall(require, "table.new")
    if not okb or type(tabnew) ~= "function" then
      error("table.new module required for threshold probe")
    end
    local t = {}
    local e0 = L.entry_stats()
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "setpause", 101)
      pcall(collectgarbage, "collect")
    end
    -- Create a large pre-sized table with no subsequent GC check: table.new
    -- runs lj_gc_check before allocation, then its multi-hundred-KiB array
    -- allocation pushes gc.total past gc.threshold and returns immediately.
    -- No Lua API call intervenes before the direct target call, so the target's
    -- TNEW/TDUP threshold guard observes total>=threshold with no GC step.
    local big = tabnew(65536, 0)
    local r = f(t)
    local a = t.a
    local val
    if is_tdup then
      val = type(a) == "table" and a[1] == 1 and a[2] == 2 and
            a[3] == 3 and a[4] == 4 and a[5] == nil and t.a == a
    else
      val = type(a) == "table" and next(a) == nil and t.a == a
    end
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    meta.val = val
    local res = "r=" .. L.stable(r, {}, 0) .. "|val=" .. tostring(val) ..
                "|is_tdup=" .. tostring(is_tdup)
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "setpause", 200)
      pcall(collectgarbage, "collect")
    end
    return res
  end
  local o1, o2, dm = L.dual_run(probe, label, src, runner, prepare)
  L.sem(probe, label .. "_sem", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts >= 1 and
                   d.guard_failures >= 1 and d.postcommit_deopts == 0 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P05", label .. "_compile", dm)
  L.crit(probe, "P05", probe_name,
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and pre_effect_stats(d) and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end

L.guard(probe, "tnew_threshold_pre_effect", function()
  threshold_case("threshold_exceeded_tnew_pre_effect_delegates_vm",
                 "p05_tnew_threshold", SRC_TNEW_THRESHOLD, false)
end)

L.guard(probe, "tdup_threshold_pre_effect", function()
  threshold_case("threshold_exceeded_tdup_pre_effect_delegates_vm",
                 "p05_tdup_threshold", SRC_TDUP_THRESHOLD, true)
end)

L.exit(probe)
