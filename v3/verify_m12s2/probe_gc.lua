-- W3 independent M12-S2 GC/no-allocation/rooting probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_gc"
L.header(probe)

local SRC_LEN = [[
local function f(x) return #x end
return f
]]
local SRC_CAT = [[
local function f(a, b) return a .. b end
return f
]]
local SRC_CATP = [[
local function f(a, b) return a .. b end
return f
]]

local function make_pair(label, src)
  local fo = L.fresh(label, src)[1]
  local fx = L.fresh(label, src)[1]
  if L.is_candidate then L.must_optin(fx, label) end
  return fo, fx
end

L.run(probe, function()
  local fo, fx = make_pair("m12s2_gc_len", SRC_LEN)
  local co, cx = make_pair("m12s2_gc_cat", SRC_CAT)
  local po, px = make_pair("m12s2_gc_catp", SRC_CATP)

  local ok_alloc_probe, alloc_probe = pcall(collectgarbage, "allocated")
  local has_allocated = ok_alloc_probe and type(alloc_probe) == "number"

  -- 1) Accepted LEN must not allocate any GC object (string and raw table).
  -- The official 2.1 oracle lacks collectgarbage("allocated"); allocation
  -- measurement is fork-only (candonly_), while shared_* checks the exact
  -- semantic values on both lanes.
  collectgarbage("collect")
  collectgarbage("stop")
  local t = { 10, 20, 30 }
  local s = "abcdef"
  local before, after, len_delta = nil, nil, nil
  if has_allocated then before = collectgarbage("allocated") end
  local acc = 0
  for i = 1, 24 do
    acc = acc + fx(s)
    acc = acc + fx(t)
  end
  if has_allocated then
    after = collectgarbage("allocated")
    len_delta = after - before
  end
  collectgarbage("restart")
  collectgarbage("collect")
  L.sem(probe, "shared_len_result", (acc == 24 * (6 + 3)) and "ok" or "bad")
  if has_allocated then
    L.sem(probe, "candonly_len_no_alloc", (len_delta == 0) and "ok" or "bad")
  end
  if L.is_candidate then
    L.crit(probe, "P07", "len_accepted_zero_gc_allocation",
      has_allocated and len_delta == 0 and acc == 24 * (6 + 3) and before == after,
      "has_allocated=" .. tostring(has_allocated) ..
      " delta=" .. tostring(len_delta) .. " acc=" .. tostring(acc))
    L.statsreset()
    local e = L.entry_stats()
    L.crit(probe, "P07", "len_no_persistent_frame_growth",
      e.complete and e.keys_exact and e.raw.entry_len_commits == 0 and
      e.raw.entry_cat_commits == 0 and e.raw.entry_executed == 0,
      L.fmt_entry(e))
  else
    if acc ~= 24 * (6 + 3) then
      L.harness_error(probe, "oracle_len_result", "acc=" .. tostring(acc))
    end
  end

  -- 2) Repeated accepted CAT with interned result must not persistently
  -- allocate or leak tmpbuf/objects after warmup.
  collectgarbage("collect")
  local warm = cx("gcA", "gcB")
  L.sem(probe, "shared_cat_warm", warm == "gcAgcB" and "ok" or "bad")
  collectgarbage("collect")
  collectgarbage("stop")
  local cbefore, cafter, cat_delta = nil, nil, nil
  if has_allocated then cbefore = collectgarbage("allocated") end
  local r = nil
  for i = 1, 24 do r = cx("gcA", "gcB") end
  if has_allocated then
    cafter = collectgarbage("allocated")
    cat_delta = cafter - cbefore
  end
  collectgarbage("restart")
  collectgarbage("collect")
  L.sem(probe, "shared_cat_repeat_result", (r == "gcAgcB") and "ok" or "bad")
  if has_allocated then
    L.sem(probe, "candonly_cat_repeat_no_alloc", (cat_delta == 0 and r == "gcAgcB") and "ok" or "bad")
  end
  if L.is_candidate then
    L.crit(probe, "P07", "cat_repeat_interned_zero_gc_allocation",
      has_allocated and cat_delta == 0 and r == "gcAgcB" and cbefore == cafter,
      "has_allocated=" .. tostring(has_allocated) ..
      " delta=" .. tostring(cat_delta) .. " r=" .. tostring(r))
  else
    if r ~= "gcAgcB" then
      L.harness_error(probe, "oracle_cat_result", "r=" .. tostring(r))
    end
  end

  -- 3) Fresh CAT results and operands survive forced GC after entry return.
  local out_ok = true
  local expect = nil
  do
    local a = string.rep("R", 128)
    local b = string.rep("S", 72)
    expect = a .. b
    local got = cx(a, b)
    a = nil; b = nil
    collectgarbage("collect")
    collectgarbage("step", 1)
    collectgarbage("collect")
    if type(got) ~= "string" or got ~= expect or #got ~= 200 then
      out_ok = false
    end
    local tab = { 1, 2, 3, 4, 5, 6, 7, 8 }
    local n = fx(tab)
    tab = nil
    collectgarbage("collect")
    collectgarbage("collect")
    if n ~= 8 then out_ok = false end
  end
  L.sem(probe, "shared_result_root_survival", out_ok and "ok" or "bad")
  if L.is_candidate then
    L.crit(probe, "P07", "cat_len_results_survive_forced_gc",
      out_ok, "out_ok=" .. tostring(out_ok))
  else
    if not out_ok then L.harness_error(probe, "oracle_gc_survive", "bad") end
  end

  -- 4) Fresh input strings can be collected after CAT returns without alias
  -- corruption; result must keep its own bytes.
  local live = {}
  local alias_ok = true
  for i = 1, 12 do
    local a = string.rep("a", 64) .. tostring(i)
    local b = string.rep("b", 64) .. tostring(i)
    local c = string.rep("c", 64) .. tostring(i)
    local x = px(a, b)
    local y = px(x, c)
    local want = a .. b .. c
    live[#live + 1] = { x = x, y = y, want = want }
    a, b, c = nil, nil, nil
    if i % 3 == 0 then
      collectgarbage("step", 1)
    end
  end
  collectgarbage("collect")
  collectgarbage("collect")
  for i = 1, #live do
    local e = live[i]
    if e.x ~= e.want:sub(1, #e.x) or e.y ~= e.want then alias_ok = false end
  end
  L.sem(probe, "shared_cat_fresh_root_survival", alias_ok and "ok" or "bad")
  if L.is_candidate then
    L.crit(probe, "P07", "cat_fresh_operands_results_alias_safe",
      alias_ok, "alias_ok=" .. tostring(alias_ok))
  end

  -- 5) Stats table/query itself must be stable, exact-key, and not mutate on
  -- observation (no side effects from stats calls).
  if L.is_candidate then
    L.statsreset()
    local a = L.entry_stats()
    local b = L.entry_stats()
    local same = a.raw and b.raw and
      L.raw_keys_string(a.raw) == L.raw_keys_string(b.raw) and
      a.complete and a.keys_exact and b.complete and b.keys_exact
    local allzero = true
    local keys = { "entry_compiled", "entry_rejected", "entry_executed",
      "entry_deopts", "entry_guard_failures", "entry_replays", "entry_declined",
      "entry_postcommit_deopts", "entry_cat_commits", "entry_len_commits" }
    for i = 1, #keys do
      if b.raw[keys[i]] ~= 0 then allzero = false end
    end
    L.crit(probe, "P07", "stats_query_stable_reset_zero",
      same and allzero,
      "same=" .. tostring(same) .. " raw=" .. L.fmt_entry(b))
  end

  L.crit(probe, "P07", "gc_probe_completed",
    L.is_oracle or (L.entry_stats().complete and L.entry_stats().keys_exact),
    "completed")
end)
