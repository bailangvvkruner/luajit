-- Verifier-owned M12-S1 P06 loops/PHIs/branches with allocation/store probe.
-- Branch/PHI table values, multiple TNEW/TDUP in CFG, loop-carried table PHI,
-- per-iteration TNEW/store committed effects, early return and multi-value
-- returns with allocated tables, per-iteration later guard failure with
-- exact-PC resume/no replay/effect loss and exact commit counters.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_cfg"
L.header(probe)

local SRC_BRANCH_PHI = [[
local function f(t, flag, x)
  local u
  if flag then
    u = { a = x }
    t.first = u
  else
    u = { 1, 2, 3 }
    u[2] = x
    t.other = u
  end
  if x < 0 then
    return u, -x
  end
  return u, x, flag
end
return f
]]

local SRC_LOOP_PHI = [[
local function f(t, n)
  local acc = {}
  t.acc = acc
  local i = 1
  while i <= n do
    local u = { i, acc }
    if i == 1 then
      acc.first = u
    else
      acc.last = u
    end
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_LOOP_GUARD = [[
local function f(t, keys, n)
  local i = 1
  while i <= n do
    local u = { i }
    local k = keys[i]
    local c = t[k]
    if c == nil then
      c = 0
    end
    t[k] = u
    i = i + 1
  end
  return t
end
return f
]]

-- P06: branch/PHI table, TNEW/TDUP on different paths, early return, multi-
-- value return containing allocated table; exact commits per path.
L.guard(probe, "branch_phi_early_return", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local e0 = L.entry_stats()
    local t = {}
    local r1 = L.pcall_capture(f, t, true, 5)
    local t1 = L.stable(t, {}, 0)
    local t = {}
    local r2 = L.pcall_capture(f, t, false, 7)
    local t2 = L.stable(t, {}, 0)
    local t = {}
    local r3 = L.pcall_capture(f, t, true, -3)
    local t3 = L.stable(t, {}, 0)
    local t = {}
    local r4 = L.pcall_capture(f, t, false, 2)
    local t4 = L.stable(t, {}, 0)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val =
      r1 == "OK:n=3:" .. L.stable({ a = 5 }, {}, 0) .. ",5,true" and
      t1 == L.stable({ first = { a = 5 } }, {}, 0) and
      r2 == "OK:n=3:" .. L.stable({ 1, 7, 3 }, {}, 0) .. ",7,false" and
      t2 == L.stable({ other = { 1, 7, 3 } }, {}, 0) and
      r3 == "OK:n=2:" .. L.stable({ a = -3 }, {}, 0) .. ",3" and
      t3 == L.stable({ first = { a = -3 } }, {}, 0) and
      r4 == "OK:n=3:" .. L.stable({ 1, 2, 3 }, {}, 0) .. ",2,false" and
      t4 == L.stable({ other = { 1, 2, 3 } }, {}, 0)
    meta.val = val
    return "r1=" .. r1 .. "|t1=" .. t1 .. "|r2=" .. r2 .. "|t2=" .. t2 ..
           "|r3=" .. r3 .. "|t3=" .. t3 .. "|r4=" .. r4 .. "|t4=" .. t4 ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p06_branch_phi", SRC_BRANCH_PHI,
                                runner, prepare)
  L.sem(probe, "cfg_branch_phi", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  -- 4 calls: each one alloc (TNEW or TDUP) and 2 stores => alloc=4, store=8.
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 4 and d.alloc_commits == 4 and
                   d.store_commits == 8 and d.deopts == 0 and
                   d.guard_failures == 0 and d.declined == 0 and
                   d.postcommit_deopts == 0 and d.replays == 0
  local inv = o2:find("|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P06", "branch_phi_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P06", "branch_phi_run", dm, 4, false)
  local pass = o1 == o2 and inv and meta.val and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P06", "branch_phi_tables_multiret_early_return", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
end)

-- P06: loop-carried table PHI (acc) with per-iteration TNEW/store into both
-- fresh u and PHI acc; exact iteration state and commit counts.
L.guard(probe, "loop_phi_alloc_store", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = {}
    local e0 = L.entry_stats()
    local acc = f(t, 4)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local first, last = acc.first, acc.last
    local count = 0
    for k in pairs(acc) do count = count + 1 end
    local tcount = 0
    for k in pairs(t) do tcount = tcount + 1 end
    local val = type(acc) == "table" and t.acc == acc and
                type(first) == "table" and type(last) == "table" and
                first[1] == 1 and first[2] == acc and
                last[1] == 4 and last[2] == acc and
                first ~= last and count == 2 and tcount == 1 and
                acc.first[1] == 1 and acc.last[1] == 4
    meta.val = val
    return "acc=" .. L.stable(acc, {}, 0) .. "|t=" .. L.stable(t, {}, 0) ..
           "|count=" .. count .. "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p06_loop_phi", SRC_LOOP_PHI,
                                runner, prepare)
  L.sem(probe, "cfg_loop_phi", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  -- one call n=4: alloc acc 1 + u in loop 4 = 5? acc is {} TNEW alloc 1;
  -- each loop iteration TNEW u alloc 1 => alloc 5; stores t.acc 1 + per iter
  -- u[1],u[2],acc.first/last (1) = 1 + 4*3 = 13.
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 1 and d.alloc_commits == 5 and
                   d.store_commits == 13 and d.deopts == 0 and
                   d.guard_failures == 0 and d.declined == 0 and
                   d.postcommit_deopts == 0 and d.replays == 0
  local inv = o2:find("|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P06", "loop_phi_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P06", "loop_phi_run", dm, 1, false)
  local pass = o1 == o2 and inv and meta.val and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P06", "loop_phi_table_alloc_store_iteration_state", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
end)

-- P06: loop with TNEW/store per iteration then a later iteration guard failure
-- (function key from keys table); resumes at exact PC, VM completes remaining
-- iterations, no replay of earlier allocation/store, exact commit counters.
L.guard(probe, "loop_later_iteration_guard_failure", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local keyfn = function() return 99 end
  local function runner(vals)
    local f = vals[1]
    local t = {}
    local keys = { "a", keyfn, "c" }
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, t, keys, 3)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local ua = t.a
    local uk = t[keyfn]
    local uc = t.c
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    local val = type(ua) == "table" and ua[1] == 1 and
                type(uk) == "table" and uk[1] == 2 and
                type(uc) == "table" and uc[1] == 3 and
                ua ~= uk and uk ~= uc and count == 3 and
                ua[2] == nil and uk[2] == nil and uc[2] == nil
    meta.val = val
    return "r=" .. r .. "|count=" .. count ..
           "|a1=" .. tostring(ua and ua[1]) ..
           "|k1=" .. tostring(uk and uk[1]) ..
           "|c1=" .. tostring(uc and uc[1]) ..
           "|distinct=" .. tostring(ua ~= uk and uk ~= uc) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p06_loop_guard", SRC_LOOP_GUARD,
                                runner, prepare)
  L.sem(probe, "cfg_loop_guard", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  -- Iteration 1: u1 TNEW alloc, u1[1] store, t["a"]=u1 store (2 stores).
  -- Iteration 2: u2 TNEW alloc, u2[1] store (3rd store), then function key
  -- guard fails before t[keyfn]=u2 effect; exact-PC deopt; VM completes 2/3.
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 2 and
                   d.store_commits == 3 and d.deopts >= 1 and
                   d.guard_failures >= 1 and d.postcommit_deopts >= 1 and
                   d.declined == 0 and d.replays == 0
  -- pcall_capture of a table return uses stable(table) = contents string,
  -- not an address; check prefix OK:n=1: and val=true.
  local inv = o2:find("r=OK:n=1:", 1, true) == 1 and
              o2:find("|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P06", "loop_guard_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P06", "loop_guard_run", dm, 0, true)
  local pass = o1 == o2 and inv and meta.val and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P06", "loop_later_iteration_guard_failure_exact_pc_no_replay",
    pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.crit(probe, "P06", "loop_guard_effect_counts_exact_no_duplicate_alloc",
    stats_ok and d.alloc_commits == 2 and d.store_commits == 3 and
    d.replays == 0 and d.postcommit_deopts >= 1,
    "stats=" .. L.fmt_entry(d))
end)

L.exit(probe)
