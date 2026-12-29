-- Verifier-owned M11-S2 S12/P10/P11 deterministic randomized differential
-- subset: string constants/EQ/relational, string-key and dynamic-key table
-- ops, read-only GETUPVAL/mutation, CFG/loops/missing-extra args/multiret,
-- metatable after warm and after-effect new-key capacity guard decline.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_random"
L.header(probe)

local SEED = 20260401
local seed = SEED
local function rnd(n)
  seed = (seed * 16807) % 2147483647
  local q = math.floor(seed / 65536)
  return (q % n) + 1
end

local WORDS = { "alpha", "beta", "gamma", "foo", "bar", "baz", "tag", "qux", "left", "right" }
local function pick_word()
  return WORDS[rnd(#WORDS)]
end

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

local function find_upvalue(f, name)
  for i = 1, 64 do
    local n, v = debug.getupvalue(f, i)
    if n == nil then break end
    if n == name then return i, v end
  end
  return nil, nil
end

local function entry_complete(d, want_avail)
  return want_avail == false or (d and d.complete == true)
end

local random_passes = 0
local random_cases = 16

for i = 1, random_cases do
  local kind = ((i - 1) % 8) + 1
  L.guard(probe, "random_case_" .. i, function()
    local meta = {}
    local shape = {}
    local prepare = nil
    if not L.is_oracle then prepare = prepare_debug(meta) end
    local src, runner, min_exec, mode
    if kind == 1 then
      local A, B, C, D, E = pick_word(), pick_word(), pick_word(), pick_word(), pick_word()
      src = string.format([[
local function f(a, b)
  local e1 = a == "%s"
  local e2 = b ~= "%s"
  local e3 = a == b
  if e1 and e2 then return "%s", 1, e3 end
  if e3 then return "%s", 2, e1 end
  return "%s", 3, e2
end
return f
]], A, B, C, D, E)
      runner = function(vals)
        local f = vals[1]
        local calls = {
          { A, B }, { A, "z" }, { "i", "i" },
          { 7, B }, { nil, B }, { true, false },
        }
        local ncalls = 6
        local parts = {}
        for j = 1, ncalls do
          local c = calls[j]
          parts[#parts + 1] = tostring(j) .. "=" .. L.pcall_capture(f, c[1], c[2])
        end
        return table.concat(parts, "|")
      end
      min_exec = 6
      mode = "accepted"
    elseif kind == 2 then
      local A, B, C, D = pick_word(), pick_word(), pick_word(), pick_word()
      src = string.format([[
local function f(a, b)
  local c1 = a < b
  local c2 = a <= "%s"
  local c3 = b > "%s"
  local c4 = a >= b
  local c5 = a > "%s"
  local c6 = b < "%s"
  return c1, c2, c3, c4, c5, c6
end
return f
]], A, B, C, D)
      runner = function(vals)
        local f = vals[1]
        local calls = {
          { "a", "b" }, { A, B }, { B, A },
          { "m", "m" }, { "", "z" }, { 7, B },
        }
        local ncalls = 6
        local parts = {}
        for j = 1, ncalls do
          local c = calls[j]
          parts[#parts + 1] = tostring(j) .. "=" .. L.pcall_capture(f, c[1], c[2])
        end
        return table.concat(parts, "|")
      end
      min_exec = 0
      mode = "optional_rel"
    elseif kind == 3 then
      local K1, K2 = pick_word(), pick_word()
      if K2 == K1 then K2 = K2 .. "2" end
      local N = 2 + rnd(3)
      local X = rnd(7) + 1
      local Extra = pick_word()
      local ExtraVal = 99
      src = string.format([[
local function f(t, n, x)
  local i = 1
  local acc = 0
  while i <= n do
    local a = t.%s
    t.%s = a + x
    local b = t.%s
    t.%s = b + a
    acc = acc + i
    i = i + 1
  end
  return acc, t.%s, t.%s
end
return f
]], K1, K1, K2, K2, K1, K2)
      runner = function(vals)
        local f = vals[1]
        local t1 = { [K1] = 1, [K2] = 10 }
        local r1 = L.pcall_capture(f, t1, N, X)
        local s1 = L.stable(t1, {}, 0)
        local t2 = { [K1] = N, [K2] = -X, [Extra] = ExtraVal }
        local r2 = L.pcall_capture(f, t2, 2, X + 1)
        local s2 = L.stable(t2, {}, 0)
        return "r1=" .. r1 .. "|s1=" .. s1 .. "|r2=" .. r2 .. "|s2=" .. s2
      end
      min_exec = 2
      mode = "accepted"
    elseif kind == 4 then
      local K1, K2 = pick_word(), pick_word()
      if K2 == K1 then K2 = K2 .. "2" end
      local X = rnd(7) + 1
      src = string.format([[
local function f(t, k1, k2, v)
  local a = t[k1]
  t[k1] = a + v
  local b = t[k2]
  t[k2] = b + a
  return a, b, t[k1], t[k2]
end
return f
]], X)
      runner = function(vals)
        local f = vals[1]
        local tw = { [K1] = 1, [K2] = 5 }
        local w1 = L.pcall_capture(f, tw, K1, K2, X)
        local w2 = L.pcall_capture(f, tw, K2, K1, X + 1)
        local ws = L.stable(tw, {}, 0)
        local tb = { [K1] = 1, [K2] = 5 }
        local e0 = L.entry_stats()
        local bad = L.pcall_capture(f, tb, {}, K2, X)
        local e1 = L.entry_stats()
        shape.bad_delta = L.stats_delta(e1, e0)
        return "w1=" .. w1 .. "|w2=" .. w2 .. "|ws=" .. ws ..
               "|bad=" .. bad .. "|ts=" .. L.stable(tb, {}, 0)
      end
      min_exec = 2
      mode = "guard_dynamic_key"
    elseif kind == 5 then
      local U = 2 + rnd(8)
      local M = 2 + rnd(5)
      local T = pick_word()
      local NewTag = pick_word() .. "X"
      src = string.format([[
local up = %d
local tag = "%s"
local function f(x)
  local a = x + up
  local b = up * %d
  local c = tag == "%s"
  return a, b, c
end
return f
]], U, T, M, T)
      runner = function(vals)
        local f = vals[1]
        local r1 = L.pcall_capture(f, 3)
        local idx = find_upvalue(f, "up")
        local set_ok = false
        if idx then
          set_ok = debug.setupvalue(f, idx, U + 3) ~= nil
        end
        local r2 = L.pcall_capture(f, 4)
        local idx2 = find_upvalue(f, "tag")
        local set2 = false
        if idx2 then
          set2 = debug.setupvalue(f, idx2, NewTag) ~= nil
        end
        local r3 = L.pcall_capture(f, 5)
        return "r1=" .. r1 .. "|set=" .. tostring(set_ok) .. "|r2=" .. r2 ..
               "|set2=" .. tostring(set2) .. "|r3=" .. r3
      end
      min_exec = 3
      mode = "accepted"
    elseif kind == 6 then
      local Thresh = 2 + rnd(3)
      local Max = Thresh + 2 + rnd(2)
      local X = rnd(5) + 1
      local A, B, C, D = pick_word(), pick_word(), pick_word(), pick_word()
      src = string.format([[
local function f(t, n, x)
  if n == nil then return "%s", t.foo end
  t.foo = t.foo + x
  if n < 0 then return "%s", x end
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + i + x
    if i == %d then t.bar = t.bar + i end
    i = i + 1
  end
  if n > %d then return "%s", acc, t.foo, t.bar end
  return "%s", acc, t.foo, t.bar
end
return f
]], A, B, Thresh, Max, C, D)
      runner = function(vals)
        local f = vals[1]
        local t = { foo = 1, bar = 10 }
        local calls = {
          { nil }, { 0, X }, { 2, X }, { Thresh + 1, X },
          { -1, X }, { Max + 1, X, "extra" },
        }
        local ncalls = 6
        local parts = {}
        for j = 1, ncalls do
          local c = calls[j]
          local r = L.pcall_capture(f, t, c[1], c[2], c[3])
          parts[#parts + 1] = tostring(j) .. "=" .. r
        end
        return table.concat(parts, "|") .. "|t=" .. L.stable(t, {}, 0)
      end
      min_exec = 6
      mode = "accepted"
    elseif kind == 7 then
      local K = pick_word()
      local X = rnd(5) + 1
      src = string.format([[
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t.%s = t.%s + 1
    acc = acc + i
    i = i + 1
  end
  return acc, t.%s
end
return f
]], K, K, K)
      runner = function(vals)
        local f = vals[1]
        local tw = { [K] = 1 }
        local warm = L.pcall_capture(f, tw, X)
        local ws = L.stable(tw, {}, 0)
        local lookups = 0
        local mt = {
          __index = function(_, k)
            lookups = lookups + 1
            return 10
          end,
          __newindex = function(_, k, v)
            lookups = lookups + 1
            rawset(_, k, v)
          end,
        }
        local tb = setmetatable({}, mt)
        local e0 = L.entry_stats()
        local bad = L.pcall_capture(f, tb, 2)
        local e1 = L.entry_stats()
        shape.bad_delta = L.stats_delta(e1, e0)
        shape.lookups = lookups
        return "warm=" .. warm .. "|ws=" .. ws .. "|bad=" .. bad ..
               "|bs=" .. L.stable(tb, {}, 0) .. "|lookups=" .. tostring(lookups)
      end
      min_exec = 1
      mode = "guard_meta"
    else
      local K1 = pick_word()
      local New = "new" .. pick_word()
      local X = rnd(7) + 1
      src = string.format([[
local function f(t, k, v)
  local a = t.%s + v
  t.%s = a
  local b = (t[k] or 0) + v
  t[k] = b
  return a, b, t.%s, t[k]
end
return f
]], K1, K1, K1)
      runner = function(vals)
        local f = vals[1]
        local tw = { [K1] = 1, [New] = 5 }
        local warm = L.pcall_capture(f, tw, New, X)
        local ws = L.stable(tw, {}, 0)
        local tb = { [K1] = 1 }
        local e0 = L.entry_stats()
        local bad = L.pcall_capture(f, tb, "newkey", X)
        local e1 = L.entry_stats()
        shape.bad_delta = L.stats_delta(e1, e0)
        return "warm=" .. warm .. "|ws=" .. ws .. "|bad=" .. bad ..
               "|bs=" .. L.stable(tb, {}, 0)
      end
      min_exec = 1
      mode = "guard_capacity"
    end

    local o1, o2, dm = L.dual_run(probe, "p12_random_" .. i .. "_" .. kind,
                                  src, runner, prepare)
    L.sem(probe, "random_case_" .. i .. "_" .. kind .. "_state", o2)
    if L.is_oracle then return end
    local sem_ok = (o1 == o2)
    local dcomp = dm.d_compile.entry or {}
    local drun = dm.d_run.entry or {}
    local pass = false
    local reason = ""
    if mode == "optional_rel" then
      if meta.okc == false then
        local rejected = meta.res == nil and L.is_reject_error(meta.cerr) and
                         dcomp.complete == true and (dcomp.rejected or 0) >= 1 and
                         (dcomp.compiled or 0) == 0 and (dcomp.replays or 0) == 0
        pass = sem_ok and rejected and
               meta.i0 and meta.i1 and meta.i0.linedefined == meta.i1.linedefined and
               (drun.replays or 0) == 0
        reason = "mode=OPTIN_REJECT;sem=" .. tostring(sem_ok) ..
                 ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun)
      else
        local accepted = meta.okc == true and meta.res == meta.f and
                         L.debug_stable(meta, dm) and dcomp.complete == true and
                         (dcomp.compiled or 0) >= 1 and (dcomp.rejected or 0) == 0
        local accounted = (drun.executed or 0) + (drun.deopts or 0) +
                          (drun.declined or 0)
        local guard_ok = (drun.deopts or 0) == 0 or
                         (drun.guard_failures or 0) > 0
        pass = sem_ok and accepted and accounted >= 6 and guard_ok and
               (drun.replays or 0) == 0
        reason = "mode=OPTIONAL_ACCEPT;sem=" .. tostring(sem_ok) ..
                 ";accounted=" .. tostring(accounted) ..
                 ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun)
      end
    elseif mode == "accepted" then
      local accepted = meta.okc == true and meta.res == meta.f and
                       L.debug_stable(meta, dm) and dcomp.complete == true and
                       (dcomp.compiled or 0) >= 1 and (dcomp.rejected or 0) == 0 and
                       (dcomp.replays or 0) == 0
      pass = sem_ok and accepted and drun.complete == true and
             (drun.executed or 0) >= min_exec and (drun.deopts or 0) == 0 and
             (drun.declined or 0) == 0 and (drun.replays or 0) == 0
      reason = "mode=ACCEPTED;sem=" .. tostring(sem_ok) ..
               ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun) ..
               ";cerr=" .. tostring(meta.cerr)
    else
      local accepted = meta.okc == true and meta.res == meta.f and
                       L.debug_stable(meta, dm) and dcomp.complete == true and
                       (dcomp.compiled or 0) >= 1 and (dcomp.rejected or 0) == 0 and
                       (dcomp.replays or 0) == 0
      local delta = shape.bad_delta or {}
      local guard_ok = L.guard_declined(delta) and (delta.executed or 0) == 0 and
                       (delta.replays or 0) == 0
      pass = sem_ok and accepted and guard_ok and drun.complete == true and
             (drun.executed or 0) >= min_exec and (drun.replays or 0) == 0
      reason = "mode=" .. mode .. ";sem=" .. tostring(sem_ok) ..
               ";bad=" .. L.fmt_entry(delta) .. ";drun=" .. L.fmt_entry(drun) ..
               ";lookups=" .. tostring(shape.lookups) ..
               ";cerr=" .. tostring(meta.cerr)
    end
    if pass then random_passes = random_passes + 1 end
    L.crit(probe, "S12", "random_case_" .. i .. "_" .. kind .. "_differential",
      pass, reason)
    L.crit(probe, "P11", "random_case_" .. i .. "_" .. kind .. "_no_replay",
      pass and (dcomp.replays or 0) == 0 and (drun.replays or 0) == 0 and
      (shape.bad_delta == nil or (shape.bad_delta.replays or 0) == 0),
      "dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun) ..
      ";bad=" .. L.fmt_entry(shape.bad_delta or {}))
    L.info(probe, "random_case_" .. i .. "_kind", kind)
  end)
end

L.guard(probe, "random_aggregate", function()
  if L.is_oracle then return end
  L.crit(probe, "P10", "random_subset_oracle_parity_and_no_replay",
    random_passes == random_cases,
    "passed=" .. tostring(random_passes) .. "/" .. tostring(random_cases) ..
    ";seed=" .. tostring(SEED))
  L.info(probe, "random_seed", SEED)
  L.info(probe, "random_case_count", random_cases)
end)

L.finish(probe)
