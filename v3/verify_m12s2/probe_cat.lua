-- W3 independent M12-S2 CAT differential/postcommit exact-PC probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_cat"
L.header(probe)

local SRC2 = [[
local function f(a, b) return a .. b end
return f
]]
local SRC3 = [[
local function f(a, b, c) return a .. b .. c end
return f
]]
local SRC_POST = [[
local function f(a, b, x, y)
  local s = a .. b
  local n = x + y
  return s, n
end
return f
]]
local SRC_POST2 = [[
local function f(a, b, t)
  local s = a .. b
  local v = t[1]
  return s, v
end
return f
]]
local SRC_LOOP = [[
local function f(a, b, n)
  local s = a
  local i = 1
  while i <= n do
    s = s .. b
    i = i + 1
  end
  return s
end
return f
]]
local SRC_ALIAS = [[
local function f(a, b, c)
  a = a .. b
  return a .. c
end
return f
]]
local SRC_NEST = [[
local function f(a, b)
  local s = a .. b
  return s .. s
end
return f
]]
local SRC_LENAFTER = [[
local function f(a, b)
  local s = a .. b
  return #s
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
  local fo2, fx2 = make_pair("m12s2_cat2", SRC2)
  local fo3, fx3 = make_pair("m12s2_cat3", SRC3)
  local fop, fxp = make_pair("m12s2_catpost", SRC_POST)
  local fop2, fxp2 = make_pair("m12s2_catpost2", SRC_POST2)
  local fol, fxl = make_pair("m12s2_catloop", SRC_LOOP)
  local foa, fxa = make_pair("m12s2_catalias", SRC_ALIAS)
  local fon, fxn = make_pair("m12s2_catnest", SRC_NEST)
  local fla, lxa = make_pair("m12s2_catlenafter", SRC_LENAFTER)

  local strs = { "", "a", "ab", "a\0b", "\128\255\254", string.rep("z", 200) }
  local nums = { 0, -1, 42, 1.5, -0.0, math.huge, -math.huge, 0/0 }
  local r2, r3, rpost, ruse = {}, {}, {}, {}

  -- Mixed string/number CAT2 differential.
  for i = 1, #strs do
    for j = 1, #nums do
      local s, n = strs[i], nums[j]
      local o = L.call(fo2, s, n)
      local x = L.call(fx2, s, n)
      if o ~= x then L.harness_error(probe, "cat2_sn_" .. i .. "_" .. j, tostring(o) .. " / " .. tostring(x)) end
      r2[#r2 + 1] = tostring(i) .. "_" .. tostring(j) .. "=" .. x
      local o2 = L.call(fo2, n, s)
      local x2 = L.call(fx2, n, s)
      if o2 ~= x2 then L.harness_error(probe, "cat2_ns_" .. i .. "_" .. j, tostring(o2) .. " / " .. tostring(x2)) end
      r2[#r2 + 1] = "r" .. tostring(i) .. "_" .. tostring(j) .. "=" .. x2
    end
  end
  -- Ternary CAT coverage.
  local triples = {
    { "a", "b", "c" }, { 1, 2, 3 }, { "x", 12, "y" },
    { -0.0, 1.25, "\0" }, { "", "", "" }, { math.huge, "z", -1 },
    { 0/0, "n", 7 }, { "q", -math.huge, "r" },
  }
  for i = 1, #triples do
    local t = triples[i]
    local o = L.call(fo3, t[1], t[2], t[3])
    local x = L.call(fx3, t[1], t[2], t[3])
    if o ~= x then L.harness_error(probe, "cat3_" .. i, tostring(o) .. " / " .. tostring(x)) end
    r3[#r3 + 1] = tostring(i) .. "=" .. x
  end
  -- Invalid CAT operands (must fail same before bytecode error).
  local invalid = { nil, true, false, function() end, {1}, {a = 1} }
  for i = 1, #invalid do
    local bad = invalid[i]
    local o = L.call(fo2, "a", bad)
    local x = L.call(fx2, "a", bad)
    if o ~= x then L.harness_error(probe, "cat_bad_" .. i, tostring(o) .. " / " .. tostring(x)) end
    r2[#r2 + 1] = "bad" .. i .. "=" .. x
  end

  -- Post-CAT arithmetic deopt (numeric strings and __add metamethod).
  local add_mt = setmetatable({}, { __add = function(a, b)
    return "ADDMM" .. tostring(a == nil and "?" or "T")
  end })
  local post_cases = {
    { "a", "b", "3", "4" },
    { "a", "b", 10, 20 },
    { 12, 34, "x", 5 },
    { "p", "q", add_mt, 2 },
    { "", "", 1, 2 },
  }
  for i = 1, #post_cases do
    local c = post_cases[i]
    local o = L.call(fop, c[1], c[2], c[3], c[4])
    local x = L.call(fxp, c[1], c[2], c[3], c[4])
    if o ~= x then L.harness_error(probe, "cat_post_" .. i, tostring(o) .. " / " .. tostring(x)) end
    rpost[#rpost + 1] = tostring(i) .. "=" .. x
  end
  -- Post-CAT TGETV guard deopt (table metatable and non-table).
  local mt_tab = setmetatable({}, { __index = function() return "IDXMM" end })
  local post2_cases = {
    { "a", "b", { [1] = "one" } },
    { "a", "b", mt_tab },
    { "a", "b", 77 },
    { 1, 2, { [1] = "numkey" } },
  }
  for i = 1, #post2_cases do
    local c = post2_cases[i]
    local o = L.call(fop2, c[1], c[2], c[3])
    local x = L.call(fxp2, c[1], c[2], c[3])
    if o ~= x then L.harness_error(probe, "cat_post2_" .. i, tostring(o) .. " / " .. tostring(x)) end
    rpost[#rpost + 1] = "t" .. tostring(i) .. "=" .. x
  end
  -- Loop-carried string PHI CAT.
  for n = 0, 4 do
    local o = L.call(fol, "x", "y", n)
    local x = L.call(fxl, "x", "y", n)
    if o ~= x then L.harness_error(probe, "cat_loop_" .. n, tostring(o) .. " / " .. tostring(x)) end
    rpost[#rpost + 1] = "loop" .. n .. "=" .. x
  end
  -- A/B/C overlap, nested, and LEN after CAT.
  local alias_cases = {
    { "a", "b", "c" }, { 12, 3, "!" }, { "", "", "" }, { "long", string.rep("q", 50), "end" },
  }
  for i = 1, #alias_cases do
    local c = alias_cases[i]
    local o = L.call(foa, c[1], c[2], c[3])
    local x = L.call(fxa, c[1], c[2], c[3])
    if o ~= x then L.harness_error(probe, "cat_alias_" .. i, tostring(o) .. " / " .. tostring(x)) end
    local o2 = L.call(fon, c[1], c[2])
    local x2 = L.call(fxn, c[1], c[2])
    if o2 ~= x2 then L.harness_error(probe, "cat_nest_" .. i, tostring(o2) .. " / " .. tostring(x2)) end
    local o3 = L.call(fla, c[1], c[2])
    local x3 = L.call(lxa, c[1], c[2])
    if o3 ~= x3 then L.harness_error(probe, "cat_lenafter_" .. i, tostring(o3) .. " / " .. tostring(x3)) end
    ruse[#ruse + 1] = tostring(i) .. "=" .. x .. "/" .. x2 .. "/" .. x3
  end

  -- Long tmpbuf growth concatenation.
  local la, lb = string.rep("A", 70000), string.rep("B", 30000)
  local lo, lx = L.call(fo2, la, lb), L.call(fx2, la, lb)
  if lo ~= lx then L.harness_error(probe, "cat_long", "mismatch") end
  ruse[#ruse + 1] = "long=" .. tostring(#lx)

  -- String metatable __concat is ignored by VM fast path and LXIR fast path.
  local smeta = getmetatable("")
  if type(smeta) == "table" then
    local old = rawget(smeta, "__concat")
    rawset(smeta, "__concat", function() return "STRMETA" end)
    local o = L.call(fo2, "a", "b")
    local x = L.call(fx2, "a", "b")
    if old == nil then rawset(smeta, "__concat", nil) else rawset(smeta, "__concat", old) end
    if o ~= x or not (x:find("ab", 1, true)) then
      L.harness_error(probe, "cat_string_meta", tostring(o) .. " / " .. tostring(x))
    end
    ruse[#ruse + 1] = "smeta=" .. x
  end

  L.sem(probe, "shared_cat_binary", table.concat(r2, "|"))
  L.sem(probe, "shared_cat_ternary", table.concat(r3, "|"))
  L.sem(probe, "shared_cat_postdeopt", table.concat(rpost, "|"))
  L.sem(probe, "shared_cat_use", table.concat(ruse, "|"))

  if L.is_candidate then
    -- Exact accepted binary CAT commit.
    L.statsreset()
    local b0 = L.entry_stats()
    local rx = L.call(fx2, "ab", "cd")
    local ro = L.call(fo2, "ab", "cd")
    local b1 = L.entry_stats()
    local d = L.stats_delta(b1, b0)
    L.crit(probe, "P05", "cat_binary_exact_commit",
      rx == ro and d.complete and d.keys_exact and d.executed == 1 and
      d.cat_commits == 1 and d.len_commits == 0 and d.deopts == 0 and
      d.guard_failures == 0 and d.declined == 0 and d.postcommit_deopts == 0 and
      d.replays == 0 and d.rejected == 0,
      L.fmt_entry(d) .. " rx=" .. tostring(rx))

    -- Ternary commits at least once and returns via RET.
    L.statsreset()
    local t0 = L.entry_stats()
    local tx = L.call(fx3, "a", "b", "c")
    local to = L.call(fo3, "a", "b", "c")
    local t1 = L.entry_stats()
    local dt = L.stats_delta(t1, t0)
    L.crit(probe, "P05", "cat_ternary_commit",
      tx == to and dt.complete and dt.executed == 1 and dt.cat_commits >= 1 and
      dt.deopts == 0 and dt.replays == 0 and dt.rejected == 0 and
      dt.postcommit_deopts == 0,
      L.fmt_entry(dt) .. " tx=" .. tostring(tx))

    -- Post-CAT arithmetic deopt: commit once, deopt postcommit, no replay.
    L.statsreset()
    local p0 = L.entry_stats()
    local px = L.call(fxp, "a", "b", "3", "4")
    local po = L.call(fop, "a", "b", "3", "4")
    local p1 = L.entry_stats()
    local dp = L.stats_delta(p1, p0)
    L.crit(probe, "P05", "cat_postcommit_deopt_numeric_string",
      px == po and dp.complete and dp.keys_exact and dp.cat_commits == 1 and
      dp.deopts == 1 and dp.guard_failures == 1 and dp.postcommit_deopts == 1 and
      dp.executed == 0 and dp.replays == 0 and dp.len_commits == 0,
      L.fmt_entry(dp) .. " px=" .. tostring(px) .. " po=" .. tostring(po))

    -- Post-CAT TGETV guard deopt on metatable and non-table.
    local mt = setmetatable({}, { __index = function() return "M" end })
    L.statsreset()
    local q0 = L.entry_stats()
    local qx = L.call(fxp2, "p", "q", mt)
    local qo = L.call(fop2, "p", "q", mt)
    local q1 = L.entry_stats()
    local dq = L.stats_delta(q1, q0)
    L.crit(probe, "P05", "cat_postcommit_deopt_tgetv_meta",
      qx == qo and dq.complete and dq.cat_commits == 1 and dq.deopts == 1 and
      dq.guard_failures == 1 and dq.postcommit_deopts == 1 and dq.replays == 0,
      L.fmt_entry(dq) .. " qx=" .. tostring(qx) .. " qo=" .. tostring(qo))

    -- Invalid CAT operands fail before effect/commit.
    L.statsreset()
    local i0 = L.entry_stats()
    local ix = L.call(fx2, "a", true)
    local io = L.call(fo2, "a", true)
    local i1 = L.entry_stats()
    local di = L.stats_delta(i1, i0)
    L.crit(probe, "P05", "cat_invalid_operand_predecline",
      ix == io and ix:match("^ERR:") ~= nil and di.complete and
      di.cat_commits == 0 and di.executed == 0 and di.deopts == 1 and
      di.guard_failures == 1 and di.postcommit_deopts == 0 and di.replays == 0,
      L.fmt_entry(di) .. " ix=" .. tostring(ix))

    -- Loop iterations commit per iteration and never replay.
    L.statsreset()
    local l0 = L.entry_stats()
    local lxres = L.call(fxl, "x", "y", 3)
    local lores = L.call(fol, "x", "y", 3)
    local l1 = L.entry_stats()
    local dl = L.stats_delta(l1, l0)
    L.crit(probe, "P05", "cat_loop_commits_no_replay",
      lxres == lores and dl.complete and dl.executed == 1 and
      dl.cat_commits >= 3 and dl.deopts == 0 and dl.replays == 0 and
      dl.rejected == 0,
      L.fmt_entry(dl) .. " lx=" .. tostring(lxres))

    -- CAT result use by LEN commits both ops in order.
    L.statsreset()
    local u0 = L.entry_stats()
    local ux = L.call(lxa, "hello", "world")
    local uo = L.call(fla, "hello", "world")
    local u1 = L.entry_stats()
    local du = L.stats_delta(u1, u0)
    L.crit(probe, "P05", "cat_len_result_use",
      ux == uo and du.complete and du.executed == 1 and du.cat_commits == 1 and
      du.len_commits == 1 and du.deopts == 0 and du.replays == 0,
      L.fmt_entry(du) .. " ux=" .. tostring(ux))

    -- Long CAT either commits or safely deopts; result must be exact.
    L.statsreset()
    local lng0 = L.entry_stats()
    local lngx, lngo = L.call(fx2, la, lb), L.call(fo2, la, lb)
    local lng1 = L.entry_stats()
    local dlg = L.stats_delta(lng1, lng0)
    L.crit(probe, "P05", "cat_long_bounded_exact",
      lngx == lngo and dlg.complete and
      (dlg.cat_commits == 1 or (dlg.cat_commits == 0 and dlg.deopts >= 1)) and
      dlg.replays == 0,
      L.fmt_entry(dlg) .. " len=" .. tostring(#lngx))

    local fin = L.entry_stats()
    L.crit(probe, "P05", "cat_replays_zero",
      fin.complete and fin.keys_exact and fin.raw.entry_replays == 0,
      L.fmt_entry(fin))
    L.sem(probe, "candonly_cat_ok", "cat_diff_postdeopt_noreplay")
  end
end)
