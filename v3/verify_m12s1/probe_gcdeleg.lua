-- Verifier-owned M12-S1 P07 GC delegation / weak / finalizer / allocator-limit
-- / forced-GC probe. Ordinary accepted TNEW/store must not run GC steps or
-- alter partial GC state; weak/metatable shapes decline pre-effect (never
-- weak-cleared inside LXIR); finalizer-invoked function declines at entry gate
-- with no wrapper frame and bytecode/oracle parity; allocator-limit active
-- declines at entry pre-effect even when bytecode performs emergency GC/limit
-- accounting; explicit full/incremental GC outside LXIR preserves oracle
-- object/finalizer parity.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_gcdeleg"
L.header(probe)

local SRC_ORDINARY = [[
local function f(t, x)
  local u = { x }
  t.u = u
  t.k = x
  return u
end
return f
]]

local SRC_WEAK_STORE = [[
local function f(t, v)
  t.new = v
  return t.new
end
return f
]]

local SRC_FINALIZER = [[
local function f(t, x)
  local u = { x }
  t.pre = x
  t.u = u
  return u
end
return f
]]

local SRC_GENEROUS_LIMIT = [[
local function f(t, x)
  local u = { x, x + 1 }
  t.pre = x
  t.u = u
  return u
end
return f
]]

local limit_args = {}
for i = 1, 128 do limit_args[#limit_args + 1] = "x" end
local SRC_LIMIT_EMERGENCY = "local function f(t, x)\n" ..
  "  local u = { " .. table.concat(limit_args, ", ") .. " }\n" ..
  "  t.u = u\n" ..
  "  return u\n" ..
  "end\nreturn f\n"

local SRC_FORCE_GC = [[
local function f(t, x)
  local u = { x }
  t.u = u
  return u
end
return f
]]

-- P07: ordinary accepted TNEW/store does not run any GC step. Start a partial
-- propagate GC cycle with stepmul=1, then raise stepmul to a huge value; a
-- single accidental lj_gc_step inside LXIR would complete the cycle and change
-- gc.state/cycles/estimate. Public collectgarbage("meminfo") snapshots only
-- outside the LXIR call; exact accepted commit counts verified.
L.guard(probe, "ordinary_accepted_no_gc_step", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = {}
    if L.is_oracle then
      local ok, r = pcall(f, t, 5)
      return "oracle_ok=" .. tostring(ok and type(r) == "table")
    end
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "setpause", 1000)
      pcall(collectgarbage, "collect")
    end
    local mi0 = collectgarbage("meminfo")
    local cyc0 = mi0 and mi0.gc and mi0.gc.cycles or -1
    local e0 = L.entry_stats()
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "setstepmul", 1)
      pcall(collectgarbage, "step", 1)
    end
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "setstepmul", 10000)
    end
    -- No Lua table/string allocations or stats calls between the partial
    -- GC step and the direct accepted call; mi1 is taken immediately after.
    local r = f(t, 5)
    local mi1 = collectgarbage("meminfo")
    local e1 = L.entry_stats()
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "setstepmul", 200)
      pcall(collectgarbage, "setpause", 200)
      pcall(collectgarbage, "collect")
    end
    meta.call_delta = L.stats_delta(e1, e0)
    local state0 = "propagate"
    local state1 = mi1 and mi1.gc and mi1.gc.state or "nil"
    local cyc1 = mi1 and mi1.gc and mi1.gc.cycles or -1
    local state_same = state1 == state0
    local cycles_same = cyc1 == cyc0
    local val = type(r) == "table" and t.k == 5 and
                type(t.u) == "table" and t.u == r and t.u[1] == 5 and
                state0 == "propagate" and state_same and cycles_same
    meta.val = val
    meta.state0 = state0
    meta.state1 = state1
    meta.cyc0 = cyc0
    meta.cyc1 = cyc1
    -- Absolute GC cycle counters are process-cumulative across probes and
    -- lanes; keep only the lane-comparable invariants in the semantic record.
    return "r_ok=" .. tostring(type(r) == "table") ..
           "|state0=" .. state0 .. "|state1=" .. state1 ..
           "|state_same=" .. tostring(state_same) ..
           "|cycles_same=" .. tostring(cycles_same) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p07_ordinary_gc",
                                SRC_ORDINARY, runner, prepare)
  if L.is_oracle then return end
  L.sem(probe, "candonly_gcdeleg_ordinary", o2)
  local d = meta.call_delta or {}
  -- one call: TNEW u alloc 1; u[1], t.u, t.k stores = 3.
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 1 and d.alloc_commits == 1 and
                   d.store_commits == 3 and d.deopts == 0 and
                   d.guard_failures == 0 and d.declined == 0 and
                   d.postcommit_deopts == 0 and d.replays == 0
  local inv = o2:find("state0=propagate|state1=propagate|state_same=true|cycles_same=true|",
                      1, true) ~= nil and
              o2:find("|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P07", "ordinary_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P07", "ordinary_run", dm, 1, false)
  local pass = o1 == o2 and inv and meta.val and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P07", "ordinary_accepted_alloc_store_runs_no_gc_steps", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.crit(probe, "P07", "ordinary_accepted_gc_state_cycles_unchanged",
    meta.state0 == meta.state1 and meta.cyc0 == meta.cyc1 and meta.val,
    "state0=" .. tostring(meta.state0) .. ";state1=" .. tostring(meta.state1) ..
    ";cyc0=" .. tostring(meta.cyc0) .. ";cyc1=" .. tostring(meta.cyc1))
end)

-- P07/P05: weak table with unreachable value; store into weak table must be
-- declined pre-effect and never weak-clear the old unreachable value inside
-- LXIR; explicit GC outside clears both entries; oracle state parity.
L.guard(probe, "weak_never_cleared_inside_lxir", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local weak = setmetatable({}, { __mode = "v" })
    do
      local old = { marker = 41 }
      weak.old = old
      old = nil
    end
    local fresh = { x = 9 }
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, weak, fresh)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local old_alive = type(weak.old) == "table" and weak.old.marker == 41
    local new_alive = weak.new == fresh
    fresh = nil
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "collect")
    end
    local old_cleared = weak.old == nil
    local new_cleared = weak.new == nil
    local val = old_alive and new_alive and old_cleared and new_cleared
    meta.val = val
    return "r=" .. r .. "|old_alive=" .. tostring(old_alive) ..
           "|new_alive=" .. tostring(new_alive) ..
           "|old_cleared=" .. tostring(old_cleared) ..
           "|new_cleared=" .. tostring(new_cleared) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p07_weak_lxir",
                                SRC_WEAK_STORE, runner, prepare)
  L.sem(probe, "gcdeleg_weak", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  -- runtime no-metatable/weak guard failure at first store: no effect commit.
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts >= 1 and
                   d.guard_failures >= 1 and d.postcommit_deopts == 0 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("r=OK:n=1:" .. L.stable({ x = 9 }, {}, 0) ..
                       "|old_alive=true|new_alive=true|", 1, true) ~= nil and
              o2:find("|old_cleared=true|new_cleared=true|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P07", "weak_lxir_compile", dm)
  L.crit(probe, "P07", "weak_table_decline_never_weak_clear_inside_lxir",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P07/P08: finalizer-invoked function declines at entry gate (gc_busy != 0 /
-- GCSfinalize), executes original bytecode once, same semantics as oracle, no
-- LXIR alloc/store commits and no wrapper frame; exact entry counters.
L.guard(probe, "finalizer_entry_decline", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local target = {}
    local fin_called, fin_ok, fin_ret, fin_err = 0, nil, nil, nil
    do
      local u = newproxy(true)
      getmetatable(u).__gc = function()
        fin_called = fin_called + 1
        local ok, ret = pcall(f, target, 42)
        fin_ok = ok
        if ok then fin_ret = ret else fin_err = tostring(ret) end
      end
      u = nil
    end
    local e0 = L.entry_stats()
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "collect")
    end
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = fin_called == 1 and fin_ok == true and fin_err == nil and
                type(fin_ret) == "table" and fin_ret[1] == 42 and
                target.pre == 42 and target.u == fin_ret
    meta.val = val
    return "called=" .. tostring(fin_called) ..
           "|ok=" .. tostring(fin_ok) .. "|err=" .. tostring(fin_err) ..
           "|pre=" .. tostring(target.pre) ..
           "|same=" .. tostring(target.u == fin_ret) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p07_finalizer",
                                SRC_FINALIZER, runner, prepare)
  L.sem(probe, "gcdeleg_finalizer", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts == 0 and
                   d.guard_failures == 0 and d.postcommit_deopts == 0 and
                   d.declined >= 1 and d.replays == 0
  local inv = o2:find("called=1|ok=true|err=nil|pre=42|same=true|val=true",
                      1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P07", "finalizer_compile", dm)
  L.crit(probe, "P07", "finalizer_invoked_function_entry_decline_no_lxir_effect",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P07: active allocator limit (generous) declines at entry before any LXIR
-- effect; bytecode executes and returns oracle-identical result; limit restored.
L.guard(probe, "allocator_limit_generous_decline", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = {}
    if L.is_oracle then
      local ok, r = pcall(f, t, 17)
      return "oracle_ok=" .. tostring(ok and type(r) == "table")
    end
    local cur = collectgarbage("allocated")
    local prev = collectgarbage("setallocatorlimit", cur + 100000000)
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, t, 17)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    collectgarbage("setallocatorlimit", 0)
    local active = collectgarbage("getallocatorlimit")
    local val = r == "OK:n=1:" .. L.stable({ 17, 18 }, {}, 0) and t.pre == 17 and
                type(t.u) == "table" and t.u[1] == 17 and t.u[2] == 18 and
                active == 0
    meta.val = val
    return "r=" .. r .. "|pre=" .. tostring(t.pre) ..
           "|limit_after=" .. tostring(active) .. "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p07_limit_generous",
                                SRC_GENEROUS_LIMIT, runner, prepare)
  if L.is_oracle then return end
  L.sem(probe, "candonly_gcdeleg_limit_generous", o2)
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts == 0 and
                   d.guard_failures == 0 and d.postcommit_deopts == 0 and
                   d.declined >= 1 and d.replays == 0
  local inv = o2:find("r=OK:n=1:" .. L.stable({ 17, 18 }, {}, 0) ..
                       "|pre=17|limit_after=0|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P07", "limit_generous_compile", dm)
  L.crit(probe, "P07", "allocator_limit_active_entry_decline_no_lxir_effects",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P07: allocator limit active + tight limit + large TNEW inside original
-- bytecode triggers emergency GC/limit accounting outside LXIR; entry must
-- decline pre-effect (no LXIR alloc/store), bytecode succeeds, meminfo shows
-- limit_hits and emergency_gc incremented with no limit_errors.
L.guard(probe, "allocator_limit_emergency_delegation", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    if L.is_oracle then
      local ok, r = pcall(f, {}, 7)
      return "oracle_ok=" .. tostring(ok and type(r) == "table")
    end
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "setpause", 100000)
      pcall(collectgarbage, "collect")
    end
    local mi_before = collectgarbage("meminfo")
    local junk = {}
    for i = 1, 2000 do junk[i] = { i } end
    junk = nil
    local cur = collectgarbage("allocated")
    local t = {}
    local prev = collectgarbage("setallocatorlimit", cur + 512)
    local e0 = L.entry_stats()
    local ok, res = pcall(f, t, 7)
    collectgarbage("setallocatorlimit", 0)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local mi_after = collectgarbage("meminfo")
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "setpause", 200)
      pcall(collectgarbage, "collect")
    end
    local hits0 = mi_before.gc.limit_hits
    local hits1 = mi_after.gc.limit_hits
    local em0 = mi_before.gc.emergency_gc
    local em1 = mi_after.gc.emergency_gc
    local err0 = mi_before.gc.limit_errors
    local err1 = mi_after.gc.limit_errors
    local val = ok == true and type(res) == "table" and t.u == res
    local full = true
    if val then
      for i = 1, 128 do
        if res[i] ~= 7 then full = false end
      end
      for k, _ in pairs(t) do
        if k ~= "u" then full = false end
      end
    else
      full = false
    end
    local emergency = hits1 > hits0 and em1 > em0 and err1 == err0
    local hits_inc = hits1 > hits0
    local em_inc = em1 > em0
    local err_same = err1 == err0
    local pass_val = val and full and emergency
    meta.val = pass_val
    return "ok=" .. tostring(ok).. "|val=" .. tostring(val) ..
           "|full=" .. tostring(full) ..
           "|hits_inc=" .. tostring(hits_inc) ..
           "|em_inc=" .. tostring(em_inc) ..
           "|err_same=" .. tostring(err_same) ..
           "|emergency=" .. tostring(emergency) ..
           "|pass=" .. tostring(pass_val)
  end
  local o1, o2, dm = L.dual_run(probe, "p07_limit_emergency",
                                SRC_LIMIT_EMERGENCY, runner, prepare)
  if L.is_oracle then return end
  L.sem(probe, "candonly_gcdeleg_limit_emergency", o2)
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts == 0 and
                   d.guard_failures == 0 and d.postcommit_deopts == 0 and
                   d.declined >= 1 and d.replays == 0
  local inv = o2:find("|val=true|full=true|", 1, true) ~= nil and
              o2:find("|hits_inc=true|em_inc=true|err_same=true|emergency=true|pass=true",
                      1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P07", "limit_emergency_compile", dm)
  L.crit(probe, "P07", "allocator_limit_entry_decline_bytecode_emergency_gc",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P07: explicit full/incremental GC outside LXIR between ordinary accepted
-- calls; collected objects and finalizer order match oracle; exact accepted
-- allocation/store counters across all calls.
L.guard(probe, "forced_gc_outside_lxir", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { keep = 1 }
    local e0 = L.entry_stats()
    local r1 = L.pcall_capture(f, t, 1)
    -- Weak collect outside LXIR.
    local weak = setmetatable({}, { __mode = "v" })
    do weak.v = { mark = 3 } end
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "collect")
    end
    local weak_cleared = weak.v == nil
    local r2 = L.pcall_capture(f, t, 2)
    -- Finalizer order outside LXIR.
    local order = {}
    do
      local function make_fin(label)
        return function() order[#order + 1] = label end
      end
      for _, name in ipairs({ "fa", "fb", "fc" }) do
        local u = newproxy(true)
        getmetatable(u).__gc = make_fin(name)
        u = nil
      end
      if type(collectgarbage) == "function" then
        pcall(collectgarbage, "collect")
        pcall(collectgarbage, "step", 1)
        pcall(collectgarbage, "collect")
      end
    end
    local os = {}
    for _, name in ipairs(order) do os[name] = true end
    local order_ok = #order == 3 and os.fa and os.fb and os.fc
    local r3 = L.pcall_capture(f, t, 3)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = r1 == "OK:n=1:{1=1}" and r2 == "OK:n=1:{1=2}" and
                r3 == "OK:n=1:{1=3}" and weak_cleared and order_ok and
                t.keep == 1 and type(t.u) == "table" and t.u[1] == 3
    meta.val = val
    -- Do not put the heap-layout-dependent finalizer order itself in the
    -- oracle/lane semantic record; only set-membership parity is observable.
    return "r1=" .. r1 .. "|r2=" .. r2 .. "|r3=" .. r3 ..
           "|weak=" .. tostring(weak_cleared) ..
           "|order_ok=" .. tostring(order_ok) ..
           "|keep=" .. tostring(t.keep) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p07_forced_gc",
                                SRC_FORCE_GC, runner, prepare)
  L.sem(probe, "gcdeleg_forced_gc", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  -- 3 calls: each TNEW alloc 1 + store u[1] 1 + t.u 1 = alloc3? 2 stores each
  -- => alloc=3, store=6; executed=3.
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 3 and d.alloc_commits == 3 and
                   d.store_commits == 6 and d.deopts == 0 and
                   d.guard_failures == 0 and d.declined == 0 and
                   d.postcommit_deopts == 0 and d.replays == 0
  local inv = o2:find("|weak=true|order_ok=true|", 1, true) ~= nil and
              o2:find("|keep=1|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P07", "forced_gc_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P07", "forced_gc_run", dm, 3, false)
  local pass = o1 == o2 and inv and meta.val and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P07", "forced_gc_between_calls_weak_and_finalizer_order", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
end)

L.exit(probe)
