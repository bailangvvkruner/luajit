-- Verifier-owned M12-S1 P04 after-effect exact-PC deopt/no-replay probe.
-- Committed TNEW/TDUP/stores followed by a later guard failure: exact later
-- source PC, complete slot/local materialization, no whole-call replay (no
-- duplicate allocation/store), exact-once effects, postcommit_deopts>0,
-- entry_replays=0, exact store/alloc commit counters; includes error/resume
-- continuity with metamethod/unsupported key/value and a store-crossing-GC-
-- threshold then TNEW exact-PC delegation to VM GC.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_aftereffect"
L.header(probe)

local SRC_NON_TABLE_ERR = [[
local function f(t, u)
  local n = t.counter
  if n == nil then n = 0 end
  t.counter = n + 1
  local a = {}
  a.x = 41
  t.a = a
  u.z = 2
  return a, t.counter
end
return f
]]

local SRC_AFTER_MM_RESUME = [[
local function f(t, u, x)
  t.pre = x
  u.k = x + 1
  return u.k, t.pre
end
return f
]]

local SRC_HIDDEN_FUNC_KEY_VAL = [[
local function f(t, outer, x)
  t.pre = x
  local k = t.key
  local v = t.val
  outer[k] = v
  return t.pre, outer[k]
end
return f
]]

local SRC_THRESHOLD_TNEW = [[
local function f(t, n, x)
  local i = 1
  while i <= n do
    t[i] = i
    i = i + 1
  end
  t.tail = x
  local u = { x }
  t.u = u
  local v = { x + 1 }
  t.v = v
  return u, v
end
return f
]]

-- P04: TNEW + multiple stores then a later table-operand guard failure.
-- Fail closed at the later exact PC with error/line/stack parity, committed
-- effects exact-once, complete returned locals materialized (a == t.a),
-- counter==1 proves no restart/replay.
L.guard(probe, "multi_effect_error_no_replay", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = {}
    local e0 = L.entry_stats()
    local r = L.capture_error_trace(f, t, 5)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local a = t.a
    local val = t.counter == 1 and type(a) == "table" and a.x == 41 and
                next(a, "x") == nil and t.z == nil and
                type(r) == "string" and r:find("^ERR:", 1) ~= nil
    meta.val = val
    return "r=" .. r .. "|counter=" .. tostring(t.counter) ..
           "|a=" .. L.stable(a or false, {}, 0) .. "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p04_after_effect_err", SRC_NON_TABLE_ERR,
                                runner, prepare)
  L.sem(probe, "aftereffect_error", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  -- t.counter store (1), TNEW a (alloc 1), a.x store (1), t.a store (1);
  -- u.z guard fails pre-effect (not committed). Deopt call does not count
  -- in entry_executed; deopts/gfail/postcommit increment instead.
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 1 and
                   d.store_commits == 3 and d.deopts >= 1 and
                   d.guard_failures >= 1 and d.postcommit_deopts >= 1 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("|counter=1|", 1, true) ~= nil and
              o2:find("|val=true", 1, true) ~= nil and
              o2:find("r=ERR:", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P04", "multi_err_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P04", "multi_err_run", dm, 0, true)
  local pass = o1 == o2 and inv and meta.val and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P04", "multi_effect_later_guard_error_exact_once_no_replay",
    pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.crit(probe, "P04", "multi_effect_postcommit_deopt_no_replay_counters",
    stats_ok and d.postcommit_deopts >= 1 and d.replays == 0 and
    d.store_commits == 3 and d.alloc_commits == 1,
    "stats=" .. L.fmt_entry(d))
end)

-- P04/P08: committed store then later inner table metatable guard failure;
-- resume exact later PC, invoke __newindex exactly once, complete and return.
L.guard(probe, "after_effect_metamethod_resume", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local mmcalls = 0
  local function runner(vals)
    local f = vals[1]
    local t = { inner = {} }
    local inner = t.inner
    mmcalls = 0
    setmetatable(inner, {
      __newindex = function(self, k, v)
        mmcalls = mmcalls + 1
        rawset(self, "mm", v)
      end,
    })
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, t, inner, 29)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = t.pre == 29 and inner.pre == nil and inner.mm == 30 and
                inner.k == nil and mmcalls == 1
    meta.val = val
    return "r=" .. r .. "|pre=" .. tostring(t.pre) ..
           "|mm=" .. tostring(inner.mm) .. "|calls=" .. tostring(mmcalls) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p04_after_mm_resume",
                                SRC_AFTER_MM_RESUME, runner, prepare)
  L.sem(probe, "aftereffect_mm_resume", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  -- committed t.pre store = 1; inner duplicate table store guard fails pre-
  -- effect, deopts and VM metamethod continuation is not a committed LXIR store.
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 1 and d.deopts >= 1 and
                   d.guard_failures >= 1 and d.postcommit_deopts >= 1 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("r=OK:n=2:nil,29|", 1, true) ~= nil and
              o2:find("|calls=1|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P04", "after_mm_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P04", "after_mm_run", dm, 0, true)
  local pass = o1 == o2 and inv and meta.val and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P04", "after_effect_deopt_resume_metamethod_once",
    pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
end)

-- P04/P05: committed store then hidden unsupported function key/value from a
-- table field (avoiding entry argument rejection); guard fails pre-effect at
-- the TSETV PC, VM resumes and successfully stores the function key/value.
L.guard(probe, "after_effect_hidden_function_key_resume", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local keyfn = function() return 111 end
    local valfn = function() return 222 end
    local t = { key = keyfn, val = valfn }
    local outer = {}
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, t, outer, 37)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local stored = outer[keyfn]
    local val = t.pre == 37 and stored == valfn and
                stored() == 222 and keyfn() == 111
    meta.val = val
    return "r=" .. r .. "|pre=" .. tostring(t.pre) ..
           "|val=" .. tostring(val) .. "|samekey=" .. tostring(stored == valfn)
  end
  local o1, o2, dm = L.dual_run(probe, "p04_after_hidden_fn",
                                SRC_HIDDEN_FUNC_KEY_VAL, runner, prepare)
  L.sem(probe, "aftereffect_hidden_fn", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 1 and d.deopts >= 1 and
                   d.guard_failures >= 1 and d.postcommit_deopts >= 1 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("|pre=37|val=true|samekey=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P04", "after_hidden_fn_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P04", "after_hidden_fn_run", dm, 0, true)
  local pass = o1 == o2 and inv and meta.val and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P04", "after_effect_hidden_unsupported_key_value_resume",
    pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
end)

-- P04: store loop grows a table and crosses g->gc.total past g->gc.threshold;
-- following TNEW guard must deopt before allocation at exact source PC and
-- delegate to official bytecode; committed loop/tail stores never replayed;
-- stats alloc_commits=0, store_commits=n+1, postcommit_deopts>0, replays=0.
L.guard(probe, "store_cross_threshold_then_tnew_delegation", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local n = 65536
  local x = 123
  local function runner(vals)
    local f = vals[1]
    local t = {}
    if type(collectgarbage) == "function" then
      -- Full collect with pause=101 sets threshold ~= 1.01*estimate. The
      -- 65536-entry array growth below adds ~512 KiB total without taking GC
      -- steps inside LXIR, crossing the threshold before the first TNEW.
      pcall(collectgarbage, "setpause", 101)
      pcall(collectgarbage, "collect")
    end
    local e0 = L.entry_stats()
    local r1 = L.pcall_capture(f, t, n, x)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    local u = t.u
    local v = t.v
    local val = type(u) == "table" and type(v) == "table" and u ~= v and
                t[1] == 1 and t[n] == n and t.tail == x and
                count == n + 3 and u[1] == x and v[1] == x + 1
    meta.val = val
    meta.t = t
    return "r=" .. r1 .. "|count=" .. tostring(count) ..
           "|tail=" .. tostring(t.tail) .. "|u1=" .. tostring(u and u[1]) ..
           "|v1=" .. tostring(v and v[1]) .. "|fresh=" .. tostring(u ~= v) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p04_threshold_tnew",
                                SRC_THRESHOLD_TNEW, runner, prepare)
  L.sem(probe, "aftereffect_threshold_tnew", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == n + 1 and d.deopts >= 1 and
                   d.guard_failures >= 1 and d.postcommit_deopts >= 1 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("|count=65539|tail=123|u1=123|v1=124|fresh=true|val=true",
                      1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P04", "threshold_tnew_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P04", "threshold_tnew_run", dm, 0, true)
  local pass = o1 == o2 and inv and meta.val and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P04", "store_crossing_threshold_then_tnew_exact_pc_delegation",
    pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.crit(probe, "P04", "threshold_tnew_delegation_no_alloc_replay",
    stats_ok and d.alloc_commits == 0 and d.store_commits == n + 1 and
    d.replays == 0 and d.declined == 0,
    "stats=" .. L.fmt_entry(d))
end)

L.exit(probe)
