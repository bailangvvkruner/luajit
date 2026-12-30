-- Verifier-owned M12-S1 P03 GC-visible values, barriers, rooting probe.
-- Stores strings/tables into white and black tables including newly allocated
-- tables only reachable through black-table barriers, TDUP template/result
-- survival after caller GC, loop allocation/rooting, forced full GC outside
-- LXIR only, no premature collection/stale alias, and exact commit counters.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_gcbarrier"
L.header(probe)

local SRC_STORE_BLACK = [[
local function f(t, s, x)
  local u = { s, x }
  t.new = u
  t.s = s
  local v = { x }
  t.deep = v
  return u, v
end
return f
]]

local SRC_ONLY_BARRIER = [[
local function f(t, x)
  local u = {}
  u[1] = x
  local v = {}
  v[1] = x + 1
  t.u = u
  t.v = v
  return x
end
return f
]]

local SRC_TDUP_TEMPLATE = [[
local function f(i)
  local t = { a = "tmpl", b = 2, [i] = "dyn" }
  return t
end
return f
]]

local SRC_LOOP_ALLOC = [[
local function f(t, n)
  local i = 1
  while i <= n do
    local u = { i, t.base }
    t[i] = u
    i = i + 1
  end
  return t
end
return f
]]

-- P03: white/black table stores of fresh string and table GC values, newly
-- allocated table only reachable via black-table barrier, forced full GC
-- after return (outside LXIR), survival/integrity, no premature collection.
L.guard(probe, "store_black_white_barrier", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function run_case(f, make_black)
    local t = { existing = "keep" }
    if make_black then
      L.make_black(t)
      meta.black_before = L.is_black(t)
      -- Stop GC for the LXIR call window so the black-table barrier path is
      -- exercised without a threshold-crossing allocation decline. GC is
      -- resumed outside LXIR before the forced collections below.
      if type(collectgarbage) == "function" then
        pcall(collectgarbage, "stop")
      end
    else
      if type(collectgarbage) == "function" then
        pcall(collectgarbage, "collect")
        pcall(collectgarbage, "collect")
      end
      meta.white_before = L.is_white(t)
    end
    local s = "white-value-" .. string.rep("q", 24) .. (make_black and "-B" or "-W")
    local e0 = L.entry_stats()
    local u, v = f(t, s, 41)
    local e1 = L.entry_stats()
    local delta = L.stats_delta(e1, e0)
    if make_black and type(collectgarbage) == "function" then
      pcall(collectgarbage, "restart")
    end
    u = nil
    v = nil
    s = nil
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "step", 1)
      pcall(collectgarbage, "collect")
    end
    local un = t.new
    local dn = t.deep
    local alive = type(un) == "table" and type(dn) == "table" and
                  type(un[1]) == "string" and un[1]:sub(1, 12) == "white-value-" and
                  un[2] == 41 and dn[1] == 41 and
                  type(t.s) == "string" and t.s:sub(1, 12) == "white-value-" and
                  t.existing == "keep"
    return alive, delta, t
  end
  local function runner(vals)
    local f = vals[1]
    local alive_b, delta_b, tb = run_case(f, true)
    local alive_w, delta_w, tw = run_case(f, false)
    meta.delta_b = delta_b
    meta.delta_w = delta_w
    meta.alive_b = alive_b
    meta.alive_w = alive_w
    return "black=" .. tostring(alive_b) .. "|white=" .. tostring(alive_w) ..
           "|bt=" .. L.stable(tb, {}, 0) .. "|wt=" .. L.stable(tw, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "p03_store_black", SRC_STORE_BLACK,
                                runner, prepare)
  L.sem(probe, "gcbarrier_store_black_white", o2)
  if L.is_oracle then return end
  -- Each of two calls (black+white) allocates 2 tables (u,v),
  -- stores 6 (u:{s,x} 2, t.new 1, t.s 1, v[1] 1, t.deep 1).
  local function exact(d)
    return d.complete == true and d.keys_exact == true and
           d.executed == 1 and d.alloc_commits == 2 and
           d.store_commits == 6 and d.deopts == 0 and
           d.guard_failures == 0 and d.declined == 0 and
           d.postcommit_deopts == 0 and d.replays == 0
  end
  local black_ok = meta.black_before == true
  local white_ok = meta.white_before == true
  local stats_ok = exact(meta.delta_b) and exact(meta.delta_w)
  local inv = o2:find("black=true|white=true|", 1, true) ~= nil and
              o2:find("bt={", 1, true) ~= nil and o2:find("wt={", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P03", "store_black_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P03", "store_black_run", dm, 2, false)
  local pass = o1 == o2 and inv and meta.alive_b and meta.alive_w and
               meta.okc == true and L.debug_stable(meta, dm) and black_ok and
               white_ok and stats_ok and ccrit and rcrit
  L.sem(probe, "candonly_store_black",
        "black_before=" .. tostring(meta.black_before) ..
        ";white_before=" .. tostring(meta.white_before) ..
        ";db=" .. L.fmt_entry(meta.delta_b) ..
        ";dw=" .. L.fmt_entry(meta.delta_w))
  L.crit(probe, "P03", "black_and_white_table_store_survives_forced_gc", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";black_before=" .. tostring(meta.black_before) ..
    ";white_before=" .. tostring(meta.white_before) ..
    ";alive_b=" .. tostring(meta.alive_b) .. ";alive_w=" .. tostring(meta.alive_w) ..
    ";db=" .. L.fmt_entry(meta.delta_b) .. ";dw=" .. L.fmt_entry(meta.delta_w))
  L.crit(probe, "P03", "black_barrier_new_table_string_only_reachable",
    meta.alive_b == true and meta.black_before == true and inv and o1 == o2,
    "alive_b=" .. tostring(meta.alive_b) .. ";black_before=" .. tostring(meta.black_before) ..
    ";inv=" .. tostring(inv))
end)

-- P03: newly allocated local tables stored into black parameter table where
-- the only root after return is through the barrier; force full GC.
L.guard(probe, "barrier_only_root", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = {}
    L.make_black(t)
    meta.black_before = L.is_black(t)
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "stop")
    end
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, t, 73)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "restart")
    end
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "step", 1)
      pcall(collectgarbage, "collect")
    end
    local u, v = t.u, t.v
    local alive = type(u) == "table" and type(v) == "table" and
                  u[1] == 73 and v[1] == 74
    meta.alive = alive
    return "r=" .. r .. "|alive=" .. tostring(alive) ..
           "|u=" .. L.stable(u, {}, 0) .. "|v=" .. L.stable(v, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "p03_barrier_only", SRC_ONLY_BARRIER,
                                runner, prepare)
  L.sem(probe, "gcbarrier_only_root", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  -- one call: TNEW u,v (2), stores u[1],v[1],t.u,t.v (4).
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 1 and d.alloc_commits == 2 and
                   d.store_commits == 4 and d.deopts == 0 and
                   d.guard_failures == 0 and d.declined == 0 and
                   d.postcommit_deopts == 0 and d.replays == 0
  local inv = o2:find("r=OK:n=1:73|alive=true|", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P03", "barrier_only_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P03", "barrier_only_run", dm, 1, false)
  local pass = o1 == o2 and inv and meta.alive and meta.okc == true and
               L.debug_stable(meta, dm) and meta.black_before == true and
               stats_ok and ccrit and rcrit
  L.sem(probe, "candonly_barrier_only",
        "black_before=" .. tostring(meta.black_before) ..
        ";call=" .. L.fmt_entry(d))
  L.crit(probe, "P03", "new_allocated_tables_stored_into_black_only_barrier_root",
    pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";black_before=" .. tostring(meta.black_before) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P03: TDUP template/result survival after caller GC; template stays rooted
-- by prototype and unshared/mutable-copy clean across forced collections.
L.guard(probe, "tdup_template_survival", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local e0 = L.entry_stats()
    local a = f(1)
    local b = f(2)
    local keep = { a, b }
    a = nil
    b = nil
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "step", 1)
      pcall(collectgarbage, "collect")
    end
    local k1, k2 = keep[1], keep[2]
    local alive = type(k1) == "table" and type(k2) == "table" and
                  k1.a == "tmpl" and k1.b == 2 and k1[1] == "dyn" and
                  k2.a == "tmpl" and k2.b == 2 and k2[2] == "dyn" and
                  k1 ~= k2
    -- Mutate surviving copies; template must remain unchanged for fresh call.
    k1.a = "MUT"
    k2.b = 99
    keep = nil
    k1 = nil
    k2 = nil
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "collect")
    end
    local c = f(3)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local tpl_ok = type(c) == "table" and c.a == "tmpl" and c.b == 2 and
                   c[3] == "dyn" and c[1] == nil and c[2] == nil
    meta.alive = alive and tpl_ok
    return "alive=" .. tostring(alive) .. "|tpl=" .. tostring(tpl_ok) ..
           "|c=" .. L.stable(c, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "p03_tdup_survival", SRC_TDUP_TEMPLATE,
                                runner, prepare)
  L.sem(probe, "gcbarrier_tdup_survival", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  -- 3 calls: each TDUP alloc 1, dynamic store 1 -> alloc 3, store 3.
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 3 and d.alloc_commits == 3 and
                   d.store_commits == 3 and d.deopts == 0 and
                   d.guard_failures == 0 and d.declined == 0 and
                   d.postcommit_deopts == 0 and d.replays == 0
  local inv = o2:find("alive=true|tpl=true|", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P03", "tdup_survival_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P03", "tdup_survival_run", dm, 3, false)
  local pass = o1 == o2 and inv and meta.alive and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P03", "tdup_template_result_survival_caller_gc", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
end)

-- P03: loop TNEW + stores into caller table; forced GC after return; all
-- iteration tables survive and values/layout exact, no premature collection.
L.guard(probe, "loop_alloc_roots", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { base = "rooted-string-" .. string.rep("r", 16) }
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, t, 16)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    if type(collectgarbage) == "function" then
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "collect")
      pcall(collectgarbage, "step", 1)
      pcall(collectgarbage, "collect")
    end
    local ok = true
    for i = 1, 16 do
      local u = t[i]
      if type(u) ~= "table" or u[1] ~= i or
         type(u[2]) ~= "string" or u[2]:sub(1, 14) ~= "rooted-string-" then
        ok = false
      end
    end
    for k, v in pairs(t) do
      if k ~= "base" and (type(k) ~= "number" or k < 1 or k > 16) then ok = false end
    end
    meta.alive = ok
    return "r=" .. (r:gsub("rooted%-string%-[r]+", "ROOTED")) ..
           "|alive=" .. tostring(ok)
  end
  local o1, o2, dm = L.dual_run(probe, "p03_loop_alloc", SRC_LOOP_ALLOC,
                                runner, prepare)
  L.sem(probe, "gcbarrier_loop_alloc", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  -- loop body 16 times: alloc 1 each = 16; stores 3 each (u[1], u[2], t[i])
  -- = 48; one execution.
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 1 and d.alloc_commits == 16 and
                   d.store_commits == 48 and d.deopts == 0 and
                   d.guard_failures == 0 and d.declined == 0 and
                   d.postcommit_deopts == 0 and d.replays == 0
  local inv = o2:find("|alive=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P03", "loop_alloc_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P03", "loop_alloc_run", dm, 1, false)
  local pass = o1 == o2 and inv and meta.alive and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P03", "loop_allocated_tables_rooted_survive_forced_gc", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
end)

L.exit(probe)
