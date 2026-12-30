-- W3 independent deterministic adversarial/differential repeat probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_random"
L.header(probe)

local SRC_RAND1 = [[
local function f(mode, a, b, c, tx)
  local x = a
  local y = b
  local z = c
  local i = 0
  while i < mode do
    if i % 2 == 0 then
      x = x .. y
    else
      z = #x
    end
    i = i + 1
  end
  local out = x .. z
  local idx = tx[z]
  return out, z, idx
end
return f
]]
local SRC_RAND2 = [[
local function f(flag, a, b, t)
  local s = a .. b
  if flag then
    local n = #s
    if n > 2 then
      s = s .. n
    else
      s = s .. t[n]
    end
  else
    s = #t .. a
  end
  return s .. #s
end
return f
]]
local SRC_LOOPD = [[
local function f(n, t)
  local s = ""
  local i = 1
  while i <= n do
    s = s .. "x"
    if t[s] then return s end
    i = i + 1
  end
  return s
end
return f
]]

local function make_pair(label, src)
  local fo = L.fresh(label, src)[1]
  local fx = L.fresh(label, src)[1]
  if L.is_candidate then L.must_optin(fx, label) end
  return fo, fx
end

L.run(probe, function()
  local fo1, fx1 = make_pair("m12s2_rand1", SRC_RAND1)
  local fo2, fx2 = make_pair("m12s2_rand2", SRC_RAND2)
  local fo3, fx3 = make_pair("m12s2_rand3", SRC_LOOPD)

  local state = 1
  local function rnd(n)
    state = (state * 25173 + 13849) % 65536
    return (state % n) + 1
  end

  local pool = {
    "", "a", "ab", "a\0b", "\128\255\254", "xyz", string.rep("q", 33),
    0, 1, -1, 2, 1.5, 42, -0.0, math.huge,
    true, false,
    {}, { 1 }, { [1] = "one", [2] = "two" },
  }
  local tx_pool = {
    {}, { [0] = "z0", [1] = "z1", [2] = "z2", [3] = "z3" },
    { [2] = "two", [4] = "four", [5] = "five" },
    { a = "A", b = "B" },
  }
  local mt_tab = setmetatable({}, { __index = function(_, k)
    if k == "xx" or k == "xxx" then return true end
    if type(k) == "string" then return "MM:" .. k end
    return nil
  end })

  local mismatch = false
  local total = 0
  local digest = 2166136261
  local function mix(s)
    for i = 1, #s do
      digest = (digest * 131 + s:byte(i)) % 4294967296
    end
  end
  local function check(name, fo, fx, ...)
    total = total + 1
    local o = L.call(fo, ...)
    local x = L.call(fx, ...)
    if o ~= x then
      mismatch = true
      L.harness_error(probe, name .. "_" .. total, tostring(o) .. " / " .. tostring(x))
    end
    mix(o)
    mix("|")
    mix(x)
    mix("#")
  end

  -- 1) Random mixed LEN/CAT/table-read/mode loop differential.
  for i = 1, 60 do
    local mode = rnd(5) - 1
    local a = pool[rnd(#pool)]
    local b = pool[rnd(#pool)]
    local c = pool[rnd(#pool)]
    local tx = tx_pool[rnd(#tx_pool)]
    check("rand1", fo1, fx1, mode, a, b, c, tx)
  end

  -- 2) Random branch/table/error differential including metatable TGETV.
  for i = 1, 60 do
    local flag = (rnd(2) == 1)
    local a = pool[rnd(#pool)]
    local b = pool[rnd(#pool)]
    local t
    local sel = rnd(5)
    if sel == 1 then t = mt_tab
    elseif sel == 2 then t = { [1] = "one", [2] = "two", [3] = "three" }
    else t = tx_pool[rnd(#tx_pool)] end
    check("rand2", fo2, fx2, flag, a, b, t)
  end

  -- 3) Loop post-CAT TGETV meta/raw/error differential.
  for n = 0, 5 do
    check("loop_meta", fo3, fx3, n, mt_tab)
    check("loop_raw_true", fo3, fx3, n, { xx = true, ["x"] = 1 })
    check("loop_raw_none", fo3, fx3, n, { other = 1 })
    check("loop_bad", fo3, fx3, n, 123)
  end

  local digest_s = tostring(digest) .. "|n=" .. tostring(total) ..
    "|mismatch=" .. tostring(mismatch)
  L.sem(probe, "shared_random_digest", digest_s)
  L.sem(probe, "shared_random_count", tostring(total))

  if L.is_candidate then
    -- Repeat subset 3 times: exact deterministic outputs and zero replays.
    local repeat_ok = true
    local reps = {}
    for r = 1, 3 do
      local o1 = L.call(fx1, 3, "ab", "cd", 2, { [1] = "i1", [4] = "i4" })
      local o2 = L.call(fx2, true, "abc", "d", { [1] = "one", [4] = "four" })
      local o3 = L.call(fx3, 4, mt_tab)
      local sig = o1 .. "|" .. o2 .. "|" .. o3
      reps[r] = sig
      if sig ~= reps[1] then repeat_ok = false end
    end
    local repeat_e = L.entry_stats()
    repeat_ok = repeat_ok and repeat_e.complete and repeat_e.keys_exact and
      repeat_e.raw.entry_replays == 0
    L.crit(probe, "P13", "random_repeat_deterministic_no_replay",
      repeat_ok, "reps=" .. tostring(reps[1]) .. "/" .. tostring(reps[2]) ..
      "/" .. tostring(reps[3]) .. " stats=" .. L.fmt_entry(repeat_e))
  end

  -- 4) Randomized no-deopt numeric/string/table cases with exact repeat.
  if L.is_candidate then
    local all_ok = not mismatch and total == 144
    local fin = L.entry_stats()
    local stats_ok = fin.complete and fin.keys_exact and
      fin.raw.entry_replays == 0 and
      (fin.raw.entry_len_commits + fin.raw.entry_cat_commits) > 0
    L.crit(probe, "P13", "random_differential_exact_digest",
      all_ok,
      "total=" .. tostring(total) .. " mismatch=" .. tostring(mismatch) ..
      " digest=" .. digest_s)
    L.crit(probe, "P13", "random_commits_no_replays",
      stats_ok,
      L.fmt_entry(fin))
    L.sem(probe, "candonly_random_ok",
      (all_ok and stats_ok) and "random_ok" or "random_bad")
  end

  L.crit(probe, "P13", "random_probe_completed",
    L.is_oracle or (L.entry_stats().complete and L.entry_stats().keys_exact),
    "completed")
end)
