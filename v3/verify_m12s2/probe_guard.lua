-- W3 independent M12-S2 GC/allocator/headroom/guard probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_guard"
L.header(probe)

local SRC_CAT = [[
local function f(a, b) return a .. b end
return f
]]
local SRC_LEN = [[
local function f(x) return #x end
return f
]]

local function make_pair(label, src)
  local fo = L.fresh(label, src)[1]
  local fx = L.fresh(label, src)[1]
  if L.is_candidate then L.must_optin(fx, label) end
  return fo, fx
end

local function same_values(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= "table" then return a == b end
  if a.n ~= b.n then return false end
  for i = 1, a.n do if a[i] ~= b[i] then return false end end
  return true
end

L.run(probe, function()
  local fo, fx = make_pair("m12s2_guard_cat", SRC_CAT)
  local flo, flx = make_pair("m12s2_guard_len", SRC_LEN)

  -- 1) Allocator-limit guard: entry must decline pre-effect, bytecode handles.
  -- Official 2.1 oracle lacks fork allocator-limit options; shared_* checks
  -- exact call values on both lanes, candidate stats check the decline.
  local ok_getlim, oldlim_probe = pcall(collectgarbage, "getallocatorlimit")
  local ok_alloc_probe, alloc_probe = pcall(collectgarbage, "allocated")
  local has_lim = ok_getlim and type(oldlim_probe) == "number" and
    ok_alloc_probe and type(alloc_probe) == "number"
  if has_lim then
    local ok_set_probe = pcall(collectgarbage, "setallocatorlimit", alloc_probe + 4096)
    if ok_set_probe then pcall(collectgarbage, "setallocatorlimit", oldlim_probe) end
    has_lim = ok_set_probe
  end
  collectgarbage("collect")
  local lim_before = L.entry_stats()
  local ok1, v1, ok2, v2
  local oldlim, basealloc
  if has_lim then
    oldlim = collectgarbage("getallocatorlimit")
    basealloc = collectgarbage("allocated")
    collectgarbage("setallocatorlimit", basealloc + 4096)
    ok1, v1 = pcall(fx, "l1", "l2")
    ok2, v2 = pcall(fo, "l1", "l2")
    collectgarbage("setallocatorlimit", oldlim)
  else
    ok1, v1 = pcall(fx, "l1", "l2")
    ok2, v2 = pcall(fo, "l1", "l2")
  end
  collectgarbage("collect")
  local lim_after = L.entry_stats()
  local lim_delta = L.stats_delta(lim_after, lim_before)
  local lim_vals_ok = ok1 == true and ok2 == true and
    type(v1) == "string" and type(v2) == "string" and
    v1 == "l1l2" and v2 == "l1l2"
  if L.is_candidate then
    L.crit(probe, "P06", "allocator_limit_entry_decline_pre_effect",
      has_lim and lim_vals_ok and lim_delta.complete and lim_delta.keys_exact and
      lim_delta.declined >= 1 and lim_delta.cat_commits == 0 and
      lim_delta.len_commits == 0 and lim_delta.executed == 0 and
      lim_delta.deopts == 0 and lim_delta.replays == 0,
      "has_lim=" .. tostring(has_lim) .. " vals=" .. tostring(lim_vals_ok) ..
      " ok1=" .. tostring(ok1) .. " ok2=" .. tostring(ok2) ..
      " v1=" .. tostring(v1) .. " d=" .. L.fmt_entry(lim_delta))
  else
    if not lim_vals_ok then
      L.harness_error(probe, "oracle_allocator_limit", tostring(ok1) .. "/" .. tostring(v1))
    end
  end
  L.sem(probe, "shared_allocator_limit_exact", lim_vals_ok and "ok" or "bad")

  -- 2) GC finalize phase guard: a Lua __gc finalizer invokes the entry while
  -- GC state is past atomic; entry must decline and bytecode must succeed.
  if type(newproxy) == "function" then
    local fin_result, fin_err = nil, nil
    local px = newproxy(true)
    local mt = getmetatable(px)
    mt.__gc = function()
      local ok, v = pcall(fx, "fin", "ab")
      if ok then fin_result = v else fin_err = tostring(v) end
    end
    if L.is_candidate then L.statsreset() end
    px = nil
    local okgc, gerr = pcall(collectgarbage, "collect")
    collectgarbage("collect")
    if L.is_candidate then
      local s = L.entry_stats()
      L.crit(probe, "P06", "gc_finalize_phase_entry_decline_exact",
        okgc and fin_result == "finab" and fin_err == nil and
        s.complete and s.keys_exact and s.raw.entry_declined >= 1 and
        s.raw.entry_executed == 0 and s.raw.entry_cat_commits == 0 and
        s.raw.entry_replays == 0,
        "okgc=" .. tostring(okgc) .. " gerr=" .. tostring(gerr) ..
        " result=" .. tostring(fin_result) .. " err=" .. tostring(fin_err) ..
        " stats=" .. L.fmt_entry(s))
    else
      if not okgc or fin_result ~= "finab" or fin_err ~= nil then
        L.harness_error(probe, "oracle_finalizer", tostring(okgc) .. "/" .. tostring(fin_result) .. "/" .. tostring(fin_err))
      end
    end
  end
  L.sem(probe, "shared_finalizer_exact", "finab")

  -- 3) GC stopped pressure: with stop, gc.threshold is effectively
  -- unbounded, so accepted calls legitimately commit all iterations; require
  -- exact 4 KiB results, commit invariants, no replay, and a normal call after
  -- restart/collect.  Guard-decline behavior is proved separately by the
  -- allocator-limit and finalizer-phase sections above.
  local biga = string.rep("T", 2048)
  local bigb = string.rep("U", 2048)
  local expected = biga .. bigb
  collectgarbage("collect")
  collectgarbage("stop")
  local keeper = {}
  local pressure_ok = true
  local before0 = L.entry_stats()
  local seen_commit, seen_deopt = false, false
  for i = 1, 1600 do
    keeper[(i % 256) + 1] = string.rep("x", 8192 + (i % 17))
    local b = L.entry_stats()
    if L.is_candidate then
      local ok, res = L.raw_call(fx, biga, bigb)
      local a = L.entry_stats()
      local d = L.stats_delta(a, b)
      if not ok or type(res) ~= "table" or res.n ~= 1 or res[1] ~= expected then
        pressure_ok = false
        L.harness_error(probe, "threshold_mismatch_" .. i, tostring(res and res[1]))
        break
      end
      if d.cat_commits == 1 and d.deopts == 0 then seen_commit = true end
      if d.cat_commits == 0 and d.deopts == 1 then
        seen_deopt = true
        if d.executed ~= 0 or d.postcommit_deopts ~= 0 then pressure_ok = false end
      end
      if d.replays ~= 0 then pressure_ok = false end
    else
      local ok, res = L.raw_call(fo, biga, bigb)
      if not ok or type(res) ~= "table" or res.n ~= 1 or res[1] ~= expected then
        pressure_ok = false
        L.harness_error(probe, "oracle_threshold_mismatch_" .. i, tostring(res and res[1]))
        break
      end
    end
  end
  local after0 = L.entry_stats()
  collectgarbage("restart")
  collectgarbage("collect")
  keeper = nil
  L.sem(probe, "shared_threshold_pressure_exact", pressure_ok and "ok" or "bad")
  if L.is_candidate then
    local dp = L.stats_delta(after0, before0)
    local nb = L.entry_stats()
    local normal_ok, normal_v = L.raw_call(fx, "a", "b")
    local na = L.entry_stats()
    local nd = L.stats_delta(na, nb)
    local normal_stats_ok = nd.complete and nd.keys_exact and nd.replays == 0 and
      ((nd.executed == 1 and nd.cat_commits == 1 and nd.deopts == 0 and nd.declined == 0) or
       (nd.executed == 0 and (nd.declined >= 1 or
         (nd.deopts >= 1 and nd.guard_failures >= 1))))
    L.crit(probe, "P06", "threshold_headroom_pressure_commits_and_declines",
      pressure_ok and (seen_commit or seen_deopt) and dp.complete and
      dp.keys_exact and (dp.cat_commits + dp.deopts >= 1) and
      dp.replays == 0 and normal_ok and normal_v.n == 1 and normal_v[1] == "ab" and
      normal_stats_ok,
      "seen_commit=" .. tostring(seen_commit) .. " seen_deopt=" .. tostring(seen_deopt) ..
      " dp=" .. L.fmt_entry(dp) .. " normal=" .. tostring(normal_ok) ..
      " nd=" .. L.fmt_entry(nd))
  end

  -- 4) GC stop/step/collect phases around accepted calls.
  collectgarbage("stop")
  local stop_ok, stop_v = L.raw_call(fx, "s", "t")
  collectgarbage("restart")
  collectgarbage("collect")
  local phase_ok = stop_ok and stop_v.n == 1 and stop_v[1] == "st"
  local phase_expect = {}
  for i = 1, 12 do
    local op = i % 3
    if op == 1 then collectgarbage("step")
    elseif op == 2 then collectgarbage("collect") end
    local ok, v = L.raw_call(fx, "p", tostring(i))
    local want = "p" .. tostring(i)
    phase_expect[i] = tostring(ok) .. ":" .. tostring(v and v[1])
    if not ok or v.n ~= 1 or v[1] ~= want then phase_ok = false end
    local okb = L.raw_call(fx, {1, 2, 3}, "q")
    if okb then phase_ok = false end
  end
  L.sem(probe, "shared_gc_phases", phase_ok and "ok" or "bad")
  if L.is_candidate then
    L.crit(probe, "P06", "gc_stop_step_collect_phase_parity",
      phase_ok and stop_ok and stop_v[1] == "st" and #phase_expect == 12 and
      L.entry_stats().keys_exact,
      "phase_ok=" .. tostring(phase_ok) .. " stop=" .. tostring(stop_v and stop_v[1]))
  end

  -- 5) Long tmpbuf growth: bounded helper path exact, no replay.
  collectgarbage("collect")
  if L.is_candidate then L.statsreset() end
  local la, lb = string.rep("A", 200000), string.rep("B", 100000)
  local lng_ok, lng_v = L.raw_call(fx, la, lb)
  local lng_o_ok, lng_o_v = L.raw_call(fo, la, lb)
  local lng_exact = lng_ok == lng_o_ok and lng_v and lng_o_v and
    lng_v.n == lng_o_v.n and lng_v.n == 1 and lng_v[1] == lng_o_v[1] and
    type(lng_v[1]) == "string" and #lng_v[1] == 300000 and
    lng_v[1]:sub(1, 1) == "A" and lng_v[1]:sub(-1) == "B"
  collectgarbage("collect")
  local after_long = L.entry_stats()
  L.sem(probe, "shared_long_tmpbuf_exact", lng_exact and "ok" or "bad")
  if L.is_candidate then
    L.crit(probe, "P06", "long_tmpbuf_bounded_exact_no_replay",
      lng_exact and after_long.complete and after_long.keys_exact and
      after_long.raw.entry_replays == 0,
      "exact=" .. tostring(lng_exact) .. " stats=" .. L.fmt_entry(after_long))
  end

  -- 6) String-table headroom/load pressure: keep many live unique strings
  -- while issuing CAT/LEN calls; every value must remain exact.
  collectgarbage("collect")
  if L.is_candidate then L.statsreset() end
  local uniq = {}
  local st_ok = true
  for i = 1, 1200 do
    local s = string.rep("h", (i % 13) + 1) .. ":" .. i
    uniq[i] = s
    local ok, v = L.raw_call(fx, s, "!")
    if not ok or v.n ~= 1 or v[1] ~= s .. "!" then st_ok = false; break end
    local ok2, v2 = L.raw_call(flx, s)
    if not ok2 or v2.n ~= 1 or v2[1] ~= #s then st_ok = false; break end
  end
  uniq = nil
  collectgarbage("collect")
  local st_stats = L.entry_stats()
  local tail_ok, tail_v = L.raw_call(fx, "tail", "!")
  L.sem(probe, "shared_string_table_pressure", st_ok and "ok" or "bad")
  if L.is_candidate then
    L.crit(probe, "P06", "string_table_pressure_exact_no_replay",
      st_ok and st_stats.complete and st_stats.keys_exact and
      st_stats.raw.entry_cat_commits >= 1 and st_stats.raw.entry_len_commits >= 1 and
      st_stats.raw.entry_replays == 0 and
      tail_ok and type(tail_v) == "table" and tail_v.n == 1 and tail_v[1] == "tail!",
      "st_ok=" .. tostring(st_ok) .. " stats=" .. L.fmt_entry(st_stats) ..
      " tail=" .. tostring(tail_ok) .. "/" .. tostring(tail_v and tail_v[1]))
  end

  L.crit(probe, "P06", "guard_probe_completed",
    L.is_oracle or (L.entry_stats().complete and L.entry_stats().keys_exact),
    "completed")
end)
