-- W3 independent M12-S2 LEN differential/counter probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_len"
L.header(probe)

local SRC_ONE = [[
local function f(s) return #s end
return f
]]
local SRC_PAIR = [[
local function f(s, t) return #s, #t end
return f
]]
local SRC_USE = [[
local function f(s, t) local n = #s; return n + 1, t[n] end
return f
]]
local SRC_LOOP = [[
local function f(t, n)
  local last = 0
  local i = 1
  while i <= n do
    last = #t
    i = i + 1
  end
  return last
end
return f
]]
local SRC_MIX = [[
local function f(flag, s, t)
  if flag then return #s else return #t end
end
return f
]]

local function make_pair(label, src)
  local fo = L.fresh(label, src)[1]
  local fx = L.fresh(label, src)[1]
  if L.is_candidate then L.must_optin(fx, label) end
  return fo, fx
end

local function cmp_case(name, fo, fx, ...)
  local o = L.call(fo, ...)
  local x = L.call(fx, ...)
  return o, x
end

L.run(probe, function()
  L.statsreset()
  local fo1, fx1 = make_pair("m12s2_len_one", SRC_ONE)
  local fo2, fx2 = make_pair("m12s2_len_pair", SRC_PAIR)
  local fo3, fx3 = make_pair("m12s2_len_use", SRC_USE)
  local fo4, fx4 = make_pair("m12s2_len_loop", SRC_LOOP)
  local fo5, fx5 = make_pair("m12s2_len_mix", SRC_MIX)

  local strings = {
    "", "a", "abc", "a\0b", "\128\255\254", string.rep("xy", 500),
  }
  local tables = {
    {}, {1, 2, 3}, {1, nil, 3}, {[1] = 1, [3] = 3, [10] = 10},
    { a = 1, b = 2 }, { [0] = 4, [1] = 5, [2] = 6 },
    { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 },
  }
  local bads = { 0, 1.5, -3, math.huge, -math.huge, true, false,
                 function() end }

  local r1, r2 = {}, {}
  -- String cases (including embedded NUL / high bytes / long).
  for i = 1, #strings do
    local s = strings[i]
    local o, x = cmp_case("str" .. i, fo1, fx1, s)
    r1[#r1 + 1] = "str" .. i .. "=" .. x
    if o ~= x then L.harness_error(probe, "len_string_" .. i, tostring(o) .. " / " .. tostring(x)) end
    local o2, x2 = cmp_case("pairstr" .. i, fo2, fx2, s, s)
    r2[#r2 + 1] = "pairstr" .. i .. "=" .. x2
    if o2 ~= x2 then L.harness_error(probe, "len_pair_string_" .. i, tostring(o2) .. " / " .. tostring(x2)) end
  end
  -- Raw table cases.
  for i = 1, #tables do
    local t = tables[i]
    local o, x = cmp_case("tab" .. i, fo1, fx1, t)
    r1[#r1 + 1] = "tab" .. i .. "=" .. x
    if o ~= x then L.harness_error(probe, "len_table_" .. i, tostring(o) .. " / " .. tostring(x)) end
    local o2, x2 = cmp_case("pairtab" .. i, fo2, fx2, t, strings[((i - 1) % #strings) + 1])
    r2[#r2 + 1] = "pairtab" .. i .. "=" .. x2
    if o2 ~= x2 then L.harness_error(probe, "len_pair_table_" .. i, tostring(o2) .. " / " .. tostring(x2)) end
  end
  -- Erroring/non-length operand cases.
  for i = 1, #bads do
    local bad = bads[i]
    local o, x = cmp_case("bad" .. i, fo1, fx1, bad)
    r1[#r1 + 1] = "bad" .. i .. "=" .. x
    if o ~= x then L.harness_error(probe, "len_bad_" .. i, tostring(o) .. " / " .. tostring(x)) end
  end
  -- Meta-table __len variants: table with __len function/non-callable/no __len,
  -- plus string metatable __len (bytecode BC_LEN fast path ignores it).
  local mt_seen = 0
  local mt_cases = {
    { {}, "fn" }, { {}, "num" }, { {1, 2}, "none" },
  }
  local saved_len_mt = {}
  for mi = 1, #mt_cases do
    local t = mt_cases[mi][1]
    local kind = mt_cases[mi][2]
    local mt
    if kind == "fn" then
      mt = { __len = function(tv) mt_seen = mt_seen + 1; return 77 + mi end }
    elseif kind == "num" then
      mt = { __len = 12 }
    else
      mt = {}
    end
    setmetatable(t, mt)
    local o, x = cmp_case("mt" .. mi, fo1, fx1, t)
    r1[#r1 + 1] = "mt" .. mi .. "=" .. x
    if o ~= x then L.harness_error(probe, "len_meta_" .. mi, tostring(o) .. " / " .. tostring(x)) end
  end
  local smeta = getmetatable("")
  local old_slen = nil
  if type(smeta) == "table" then
    old_slen = rawget(smeta, "__len")
    rawset(smeta, "__len", function() return "SMETA_LEN" end)
    local o, x = cmp_case("smeta", fo1, fx1, "abc")
    r1[#r1 + 1] = "smeta=" .. x
    if o ~= x then L.harness_error(probe, "len_string_meta", tostring(o) .. " / " .. tostring(x)) end
    if old_slen == nil then rawset(smeta, "__len", nil)
    else rawset(smeta, "__len", old_slen) end
  end
  -- Result-use (numeric arithmetic + raw TGETV index) and loops/branches.
  local tuse = { [2] = "two", [4] = "four" }
  local use_cases = {
    { "a", tuse }, { "abc", tuse }, { {1, 2}, tuse },
    { "a\0b", { [4] = "four" } },
  }
  for i = 1, #use_cases do
    local c = use_cases[i]
    local o, x = cmp_case("use" .. i, fo3, fx3, c[1], c[2])
    r2[#r2 + 1] = "use" .. i .. "=" .. x
    if o ~= x then L.harness_error(probe, "len_use_" .. i, tostring(o) .. " / " .. tostring(x)) end
  end
  for i = 1, #tables do
    local n = (i % 4)
    local o, x = cmp_case("loop" .. i, fo4, fx4, tables[i], n)
    r2[#r2 + 1] = "loop" .. i .. "=" .. x
    if o ~= x then L.harness_error(probe, "len_loop_" .. i, tostring(o) .. " / " .. tostring(x)) end
  end
  for _, flag in ipairs({ true, false }) do
    local s = flag and "abc" or {1, 2, 3}
    local t = flag and { [1] = 9, [3] = 8 } or "xy"
    local o, x = cmp_case("mix", fo5, fx5, flag, s, t)
    r2[#r2 + 1] = "mix" .. tostring(flag) .. "=" .. x
    if o ~= x then L.harness_error(probe, "len_mix_" .. tostring(flag), tostring(o) .. " / " .. tostring(x)) end
  end

  L.sem(probe, "shared_len_values", table.concat(r1, "|"))
  L.sem(probe, "shared_len_uses_loops", table.concat(r2, "|") .. "|seen=" .. tostring(mt_seen))

  if L.is_candidate then
    -- Exact accepted LEN commit counters: one string, one raw table.
    L.statsreset()
    local b0 = L.entry_stats()
    local a = L.call(fx1, "abc")
    local b = L.call(fx1, {1, 2, 3})
    local b1 = L.entry_stats()
    local d = L.stats_delta(b1, b0)
    L.crit(probe, "P04", "len_accepted_counters",
      a == L.call(fo1, "abc") and b == L.call(fo1, {1, 2, 3}) and
      d.complete and d.keys_exact and d.executed == 2 and d.len_commits == 2 and
      d.cat_commits == 0 and d.deopts == 0 and d.declined == 0 and
      d.postcommit_deopts == 0 and d.replays == 0 and d.rejected == 0,
      L.fmt_entry(d) .. " a=" .. tostring(a) .. " b=" .. tostring(b))

    -- Delegated/erroring cases must deopt pre-effect without LEN commits.
    local mt = setmetatable({1, 2, 3}, { __len = function() return 42 end })
    local c0 = L.entry_stats()
    local m1 = L.call(fx1, mt)
    local m1o = L.call(fo1, mt)
    local m2 = L.call(fx1, 123)
    local c1 = L.entry_stats()
    local dd = L.stats_delta(c1, c0)
    L.crit(probe, "P04", "len_delegated_predecline_no_commit",
      m1 == m1o and m2:match("^ERR:") ~= nil and
      dd.complete and dd.len_commits == 0 and dd.cat_commits == 0 and
      dd.executed == 0 and dd.deopts == 2 and dd.guard_failures == 2 and
      dd.postcommit_deopts == 0 and dd.replays == 0,
      L.fmt_entry(dd) .. " m1=" .. tostring(m1) .. " m2=" .. tostring(m2))

    -- Differential exactness for every shared result key.  The metatable
    -- call count is compared differentially via shared_len_uses_loops; on
    -- the default LJ_52=0 VM raw-table/string BC_LEN fast paths it is 0.
    L.crit(probe, "P04", "len_differential_exact",
      #r1 > 20 and #r2 > 20,
      "r1=" .. #r1 .. " r2=" .. #r2 .. " mt_seen=" .. tostring(mt_seen))

    -- No LEN/CAT replays after repeated calls.
    for i = 1, 5 do
      local s = strings[((i - 1) % #strings) + 1]
      local t = tables[((i - 1) % #tables) + 1]
      if L.call(fx2, s, t) ~= L.call(fo2, s, t) then
        L.harness_error(probe, "len_repeat_" .. i, "mismatch")
      end
    end
    local rep = L.entry_stats()
    L.crit(probe, "P04", "len_replays_zero",
      rep.complete and rep.keys_exact and rep.raw.entry_replays == 0,
      L.fmt_entry(rep))
    L.sem(probe, "candonly_len_ok", "len_exact_commits_deopt_no_replay")
  end
end)
