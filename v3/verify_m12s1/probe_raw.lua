-- Verifier-owned M12-S1 P02 raw table read/write/new-key/growth/rehash/alias
-- probe. Raw TGETV/TGETS/TGETB, TSETV/TSETS/TSETB, existing/missing array and
-- hash slots, overwrite/nil deletion, integer/boolean/number/string keys,
-- insertion loops forcing growth/rehash, alias parameters, local allocated
-- table base, caller-visible writes, and nil/NaN key exact-PC false-store
-- decline (pre-effect at later PC, no replay of committed store).
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_raw"
L.header(probe)

local SRC_BASIC = [[
local function f(t, k, v)
  local a = t.foo
  local b = t[1]
  t.bar = v
  t[k] = a + b + v
  t[2] = nil
  return t.foo, t.bar, t[k], t[2]
end
return f
]]

local SRC_DYNAMIC_KEYS = [[
local function f(t, k, v)
  local a = t[k]
  t[k] = v
  return a, t[k]
end
return f
]]

local SRC_GROW = [[
local function f(t, n, key)
  local i = 1
  while i <= n do
    t[i] = i * 2
    i = i + 1
  end
  t[key] = n
  return t
end
return f
]]

local SRC_DELETE = [[
local function f(t, k)
  local a = t[k]
  t[k] = nil
  local b = t[k]
  return a, b
end
return f
]]

local SRC_ALIAS = [[
local function f(a, b, x)
  a.k = x
  b.k2 = x + 1
  return a.k, b.k2
end
return f
]]

local SRC_LOCAL = [[
local function f(x)
  local a = {}
  a.k = x
  local b = a
  b[1] = x + 1
  local c = { x, a = x, b = x + 2 }
  c[2] = x + 3
  return a, b, c, a.k, a[1], c.a
end
return f
]]

local SRC_NILNAN_KEY = [[
local function f(t, k, v)
  local n = t.pre
  if n == nil then
    n = 0
  end
  t.pre = n + 1
  t[k] = v
  return n
end
return f
]]

-- P02: existing/missing array/hash reads, string constant, B-key, dynamic key
-- new key, overwrite/delete via nil, caller-visible mutation.
L.guard(probe, "raw_basic", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local e0 = L.entry_stats()
    local t1 = { foo = 4, [1] = 5, [2] = 77, existing = 1 }
    local r1 = L.pcall_capture(f, t1, "existing", 10)
    local s1 = L.stable(t1, {}, 0)
    local t2 = { foo = -3, [1] = 7 }
    local r2 = L.pcall_capture(f, t2, "newkey", 9)
    local s2 = L.stable(t2, {}, 0)
    local t3 = { foo = 0, [1] = 0 }
    local r3 = L.pcall_capture(f, t3, 17, 5)
    local s3 = L.stable(t3, {}, 0)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    meta.valok = t1.bar == 10 and t1.existing == 19 and t1[2] == nil and
                 t2.bar == 9 and t2.newkey == 13 and t2[2] == nil and
                 t3.bar == 5 and t3[17] == 5 and t3[2] == nil
    return "r1=" .. r1 .. "|s1=" .. s1 .. "|r2=" .. r2 .. "|s2=" .. s2 ..
           "|r3=" .. r3 .. "|s3=" .. s3 .. "|val=" .. tostring(meta.valok)
  end
  local o1, o2, dm = L.dual_run(probe, "p02_raw_basic", SRC_BASIC, runner, prepare)
  L.sem(probe, "raw_basic_state", o2)
  if L.is_oracle then return end
  local inv = o2:find("r1=OK:n=4:4,10,19,nil", 1, true) ~= nil and
              o2:find("r2=OK:n=4:-3,9,13,nil", 1, true) ~= nil and
              o2:find("r3=OK:n=4:0,5,5,nil", 1, true) ~= nil and
              o2:find("|val=true", 1, true) ~= nil
  local call = meta.call_delta or {}
  local stats_ok = call.complete == true and call.keys_exact == true and
                   call.executed == 3 and call.alloc_commits == 0 and
                   call.store_commits == 9 and call.deopts == 0 and
                   call.guard_failures == 0 and call.declined == 0 and
                   call.postcommit_deopts == 0 and call.replays == 0
  local ccrit = L.crit_entry_compile(probe, "P02", "raw_basic_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P02", "raw_basic_run", dm, 3, false)
  local pass = o1 == o2 and inv and meta.okc == true and meta.res == meta.f and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P02", "raw_basic_newkey_overwrite_delete_alias", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";okc=" .. tostring(meta.okc) .. ";stats=" .. L.fmt_entry(call) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.info(probe, "raw_basic_run", L.fmt_entry(dm.d_run.entry))
end)

-- P02: dynamic key types boolean/int/non-NaN number/string and dynamic values.
L.guard(probe, "raw_dynamic_keys", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local keys = { "foo", 42, 3.5, true, false }
    local e0 = L.entry_stats()
    local t = { foo = 7, [42] = 8, [3.5] = 9, [true] = "T", [false] = "F" }
    local out = {}
    for i = 1, #keys do
      local k = keys[i]
      local r = L.pcall_capture(f, t, k, i * 11)
      out[#out + 1] = r
    end
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local ok = t.foo == 11 and t[42] == 22 and t[3.5] == 33 and
               t[true] == 44 and t[false] == 55
    return table.concat(out, "|") .. "|val=" .. tostring(ok) .. "|t=" ..
           L.stable(t, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "p02_dynamic_keys", SRC_DYNAMIC_KEYS,
                                runner, prepare)
  L.sem(probe, "raw_dynamic_keys_state", o2)
  if L.is_oracle then return end
  local inv = o2:find("r=n", 1, true) == nil and o2:find("|val=true|", 1, true) ~= nil and
              select(2, o2:gsub("OK:n=2:", "")) == 5
  local call = meta.call_delta or {}
  local stats_ok = call.complete == true and call.keys_exact == true and
                   call.executed == 5 and call.alloc_commits == 0 and
                   call.store_commits == 5 and call.deopts == 0 and
                   call.guard_failures == 0 and call.declined == 0 and
                   call.postcommit_deopts == 0 and call.replays == 0
  local ccrit = L.crit_entry_compile(probe, "P02", "raw_dynamic_keys_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P02", "raw_dynamic_keys_run", dm, 5, false)
  local pass = o1 == o2 and inv and meta.okc == true and meta.res == meta.f and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P02", "raw_dynamic_key_types_boolean_int_num_string", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(call) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.crit(probe, "P02", "raw_dynamic_key_exact_store_counts",
    stats_ok and call.store_commits == 5 and call.executed == 5 and
    call.replays == 0, "stats=" .. L.fmt_entry(call))
end)

-- P02: insertion loops growing array+hash and rehash; next/pairs order parity.
L.guard(probe, "raw_growth", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local e0 = L.entry_stats()
    local t1 = { [1] = 1, [2] = 2 }
    local r1 = L.pcall_capture(f, t1, 33, "tail")
    local t2 = {}
    local r2 = L.pcall_capture(f, t2, 64, 99)
    local function order(t)
      local ks = {}
      local k = nil
      while true do
        local nk, nv = next(t, k)
        if nk == nil then break end
        -- Avoid addresses in key representation; numeric/string keys only.
        ks[#ks + 1] = type(nk) .. ":" .. tostring(nk) .. "=" .. tostring(nv)
        k = nk
      end
      return table.concat(ks, ",")
    end
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local ok1 = t1[1] == 2 and t1[2] == 4 and t1[33] == 66 and t1.tail == 33
    local ok2 = t2[1] == 2 and t2[64] == 128 and t2[99] == 64
    local count1, count2 = 0, 0
    for _ in pairs(t1) do count1 = count1 + 1 end
    for _ in pairs(t2) do count2 = count2 + 1 end
    local pairs_ok = count1 == 34 and count2 == 65
    meta.valok = ok1 and ok2 and pairs_ok and r1:find("^OK:n=1:") ~= nil and
                 r2:find("^OK:n=1:") ~= nil
    return "r1=" .. r1:sub(1, 18) .. "|r2=" .. r2:sub(1, 18) ..
           "|ord1=" .. order(t1) .. "|ord2=" .. order(t2) ..
           "|val=" .. tostring(meta.valok)
  end
  local o1, o2, dm = L.dual_run(probe, "p02_raw_growth", SRC_GROW, runner, prepare)
  L.sem(probe, "raw_growth_state", o2)
  if L.is_oracle then return end
  local inv = o2:find("|val=true", 1, true) ~= nil
  local call = meta.call_delta or {}
  -- n+1 stores per call: 34 + 65 = 99; no TNEW/TDUP allocations.
  local stats_ok = call.complete == true and call.keys_exact == true and
                   call.executed == 2 and call.alloc_commits == 0 and
                   call.store_commits == 99 and call.deopts == 0 and
                   call.guard_failures == 0 and call.declined == 0 and
                   call.postcommit_deopts == 0 and call.replays == 0
  local ccrit = L.crit_entry_compile(probe, "P02", "raw_growth_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P02", "raw_growth_run", dm, 2, false)
  local pass = o1 == o2 and inv and meta.okc == true and meta.res == meta.f and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P02", "raw_growth_rehash_next_pairs_parity", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(call) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.crit(probe, "P02", "raw_growth_exact_store_counts_no_alloc",
    stats_ok and call.store_commits == 99 and call.alloc_commits == 0 and
    call.replays == 0, "stats=" .. L.fmt_entry(call))
end)

-- P02: nil deletion existing/missing and alias/parameter/local-table bases.
L.guard(probe, "raw_delete_alias_local", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local e0 = L.entry_stats()
    local t = { a = 5, b = 6 }
    local r1 = L.pcall_capture(f, t, "a")
    local r2 = L.pcall_capture(f, t, "b")
    local r3 = L.pcall_capture(f, t, "missing")
    local gone = t.a == nil and t.b == nil and next(t) == nil
    local other = { x = 1 }
    local r4 = L.pcall_capture(f, other, "x")
    local other_gone = other.x == nil and next(other) == nil
    local e1 = L.entry_stats()
    meta.delete_delta = L.stats_delta(e1, e0)
    return "r1=" .. r1 .. "|r2=" .. r2 .. "|r3=" .. r3 ..
           "|r4=" .. r4 .. "|gone=" .. tostring(gone) ..
           "|othergone=" .. tostring(other_gone)
  end
  local o1, o2, dm = L.dual_run(probe, "p02_raw_delete", SRC_DELETE, runner, prepare)
  L.sem(probe, "raw_delete_state", o2)
  if L.is_oracle then return end
  local inv = o2:find("r1=OK:n=2:5,nil", 1, true) ~= nil and
              o2:find("r2=OK:n=2:6,nil", 1, true) ~= nil and
              o2:find("r3=OK:n=2:nil,nil", 1, true) ~= nil and
              o2:find("r4=OK:n=2:1,nil", 1, true) ~= nil and
              o2:find("|gone=true|", 1, true) ~= nil and
              o2:find("|othergone=true", 1, true) ~= nil
  local d = meta.delete_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 4 and d.alloc_commits == 0 and
                   d.store_commits == 4 and d.deopts == 0 and
                   d.guard_failures == 0 and d.declined == 0 and
                   d.postcommit_deopts == 0 and d.replays == 0
  local ccrit = L.crit_entry_compile(probe, "P02", "raw_delete_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P02", "raw_delete_run", dm, 4, false)
  L.crit(probe, "P02", "raw_delete_nil_overwrite_and_missing", inv and o1 == o2 and
    meta.okc == true and stats_ok and ccrit and rcrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

L.guard(probe, "raw_alias", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local e0 = L.entry_stats()
    local t = {}
    local r1 = L.pcall_capture(f, t, t, 10)
    local v1 = t.k == 10 and t.k2 == 11
    local a = {}
    local b = {}
    local r2 = L.pcall_capture(f, a, b, 20)
    local v2 = a.k == 20 and b.k2 == 21 and a.k2 == nil and b.k == nil
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    return "r1=" .. r1 .. "|r2=" .. r2 .. "|val=" .. tostring(v1 and v2) ..
           "|same=" .. L.stable(t, {}, 0) .. "|a=" .. L.stable(a, {}, 0) ..
           "|b=" .. L.stable(b, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "p02_raw_alias", SRC_ALIAS, runner, prepare)
  L.sem(probe, "raw_alias_state", o2)
  if L.is_oracle then return end
  local inv = o2:find("r1=OK:n=2:10,11", 1, true) ~= nil and
              o2:find("r2=OK:n=2:20,21", 1, true) ~= nil and
              o2:find("|val=true|", 1, true) ~= nil
  local call = meta.call_delta or {}
  local stats_ok = call.complete == true and call.keys_exact == true and
                   call.executed == 2 and call.alloc_commits == 0 and
                   call.store_commits == 4 and call.deopts == 0 and
                   call.guard_failures == 0 and call.declined == 0 and
                   call.postcommit_deopts == 0 and call.replays == 0
  local ccrit = L.crit_entry_compile(probe, "P02", "raw_alias_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P02", "raw_alias_run", dm, 2, false)
  L.crit(probe, "P02", "raw_alias_same_table_and_independent_tables",
    o1 == o2 and inv and meta.okc == true and L.debug_stable(meta, dm) and
    stats_ok and ccrit and rcrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(call))
end)

L.guard(probe, "raw_local_table_base", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local e0 = L.entry_stats()
    local a1, b1, c1, ak, a1v, ca = f(5)
    local a2, b2, c2, ak2, a1v2, ca2 = f(9)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = a1 == b1 and a1 ~= a2 and a1.k == 5 and a1[1] == 6 and
                c1.a == 5 and c1.b == 7 and c1[2] == 8 and
                a2.k == 9 and a2[1] == 10 and c2[2] == 12 and
                getmetatable(a1) == nil and getmetatable(c1) == nil and
                ak == 5 and a1v == 6 and ca == 5 and
                ak2 == 9 and a1v2 == 10 and ca2 == 9
    return "val=" .. tostring(val) .. "|a1=" .. L.stable(a1, {}, 0) ..
           "|c1=" .. L.stable(c1, {}, 0) .. "|a2=" .. L.stable(a2, {}, 0) ..
           "|c2=" .. L.stable(c2, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "p02_raw_local", SRC_LOCAL, runner, prepare)
  L.sem(probe, "raw_local_state", o2)
  if L.is_oracle then return end
  local inv = o2:find("val=true", 1, true) ~= nil
  local call = meta.call_delta or {}
  -- Two calls, each: TNEW a (alloc 1, 2 stores: a.k, a[1]); TNEW c
  -- (alloc 1, 4 stores: c[1], c.a, c.b, c[2]) = 2 alloc, 6 stores per call.
  local stats_ok = call.complete == true and call.keys_exact == true and
                   call.executed == 2 and call.alloc_commits == 4 and
                   call.store_commits == 12 and call.deopts == 0 and
                   call.guard_failures == 0 and call.declined == 0 and
                   call.postcommit_deopts == 0 and call.replays == 0
  local ccrit = L.crit_entry_compile(probe, "P02", "raw_local_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P02", "raw_local_run", dm, 2, false)
  L.crit(probe, "P02", "raw_local_allocated_table_base_caller_visible",
    o1 == o2 and inv and meta.okc == true and L.debug_stable(meta, dm) and
    stats_ok and ccrit and rcrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(call) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
end)

-- P02/P05: nil and NaN dynamic keys fail closed at the later store after a
-- committed pre-store; exact error/line/stack parity, t.pre mutated once only.
L.guard(probe, "raw_nil_nan_keys", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t1 = {}
    local e0 = L.entry_stats()
    local r1 = L.capture_error_trace(f, t1, nil, 7)
    local e1 = L.entry_stats()
    local tn = {}
    local e2 = L.entry_stats()
    local r2 = L.capture_error_trace(f, tn, 0 / 0, 9)
    local e3 = L.entry_stats()
    meta.nil_delta = L.stats_delta(e1, e0)
    meta.nan_delta = L.stats_delta(e3, e2)
    local val = t1.pre == 1 and next(t1, "pre") == nil and tn.pre == 1 and
                next(tn, "pre") == nil
    return "r1=" .. r1 .. "|pre1=" .. tostring(t1.pre) ..
           "|r2=" .. r2 .. "|pre2=" .. tostring(tn.pre) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p02_raw_nilnan", SRC_NILNAN_KEY,
                                runner, prepare)
  L.sem(probe, "raw_nil_nan_state", o2)
  if L.is_oracle then return end
  local inv = o2:find("pre1=1", 1, true) ~= nil and
              o2:find("pre2=1", 1, true) ~= nil and
              o2:find("|val=true", 1, true) ~= nil and
              o2:find("r1=ERR:", 1, true) ~= nil and
              o2:find("r2=ERR:", 1, true) ~= nil
  local nd, nnd = meta.nil_delta or {}, meta.nan_delta or {}
  local function one_ok(d)
    return d.complete == true and d.keys_exact == true and
           d.executed == 0 and d.alloc_commits == 0 and
           d.store_commits == 1 and d.deopts >= 1 and
           d.guard_failures >= 1 and d.postcommit_deopts >= 1 and
           d.declined == 0 and d.replays == 0
  end
  local stats_ok = one_ok(nd) and one_ok(nnd)
  local ccrit = L.crit_entry_compile(probe, "P02", "raw_nil_nan_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P02", "raw_nil_nan_run", dm, 0, true)
  L.crit(probe, "P02", "raw_nil_nan_key_pre_effect_later_store_no_replay",
    o1 == o2 and inv and meta.okc == true and L.debug_stable(meta, dm) and
    stats_ok and ccrit and rcrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";nil=" .. L.fmt_entry(nd) .. ";nan=" .. L.fmt_entry(nnd) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry))
end)

L.exit(probe)
