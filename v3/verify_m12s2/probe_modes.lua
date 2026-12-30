-- W3 independent M12-S2 cross-mode coexistence / Plan 4.4 / stats isolation probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_modes"
L.header(probe)

local LEGACY_KEYS = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
}
local M12S1_KEYS = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
  "entry_postcommit_deopts", "entry_alloc_commits", "entry_store_commits",
}

local function mode_optin(mode, f)
  if type(mode) ~= "table" or type(mode.optin) ~= "function" then
    return false, nil, "UNAVAILABLE"
  end
  local ok, res, err = pcall(mode.optin, f)
  if not ok then return false, nil, "THREW:" .. tostring(res) end
  if res == f then return true, f, "identity" end
  if res == false or res == nil then return false, nil, tostring(err or "nil") end
  return false, nil, "UNEXPECTED:" .. type(res)
end

local function raw_mode_stats(mode)
  if type(mode) ~= "table" or type(mode.stats) ~= "function" then
    return nil, false
  end
  local ok, t = pcall(mode.stats)
  if not ok or type(t) ~= "table" then return {}, false end
  local out = {}
  for k, v in pairs(t) do if type(k) == "string" and type(v) == "number" then out[k] = v end end
  return out, true
end

local function raw_copy(t)
  local o = {}
  if type(t) == "table" then for k, v in pairs(t) do o[k] = v end end
  return o
end

local function raw_same(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do if b[k] ~= v then return false end end
  for k, v in pairs(b) do if a[k] ~= v then return false end end
  return true
end

local function keys_eq(raw, want)
  local got = {}
  for k, v in pairs(raw or {}) do
    if type(k) == "string" and type(v) == "number" then got[#got + 1] = k end
  end
  table.sort(got)
  local w = {}
  for i = 1, #want do w[i] = want[i] end
  table.sort(w)
  if #got ~= #w then return false end
  for i = 1, #w do if got[i] ~= w[i] then return false end end
  return true
end

local function hdr(blob)
  if type(blob) ~= "string" or #blob < 48 or blob:sub(1, 4) ~= "XIB1" then return nil end
  local function u(o)
    local a, b, c, d = blob:byte(o + 1, o + 4)
    return a + b * 256 + c * 65536 + d * 16777216
  end
  return { format = u(4), version = u(8), flags = u(36), plen = u(12) }
end

local function dump_safe(f)
  if type(L.xi) ~= "table" or type(L.xi.dump) ~= "function" then return false, nil, "no dump" end
  local ok, res, err = pcall(L.xi.dump, f)
  if ok and type(res) == "string" then return true, res, nil end
  return false, nil, ok and tostring(err) or tostring(res)
end

local function preload_safe(f, blob)
  if type(L.xi) ~= "table" or type(L.xi.preload) ~= "function" then return false, nil, "no preload" end
  local ok, res, err = pcall(L.xi.preload, f, blob)
  return ok, res, err
end

L.run(probe, function()
  if not L.is_candidate then return end
  if type(L.xi) ~= "table" or
     type(L.m11) ~= "table" or type(L.m11s2) ~= "table" or
     type(L.m12s1) ~= "table" then
    L.crit(probe, "P10", "modes_requires_candidate_xi_api",
      false, "fork xi modes unavailable on candidate lane")
    return
  end

  local details = {}
  local function note(k, v) details[#details + 1] = k .. "=" .. tostring(v) end
  local modes = {
    { name = "m11", keys = LEGACY_KEYS,
      src = [[local function f(x) return x + 1 end; return f]],
      args = function() return { 3 } end, expect = "OK:4" },
    { name = "m11s2", keys = LEGACY_KEYS,
      src = [[local function f(t, x) t.foo = x; return t.foo end; return f]],
      args = function() return { { foo = 1 }, 2 } end, expect = "OK:2" },
    { name = "m12s1", keys = M12S1_KEYS,
      src = [[local function f(x) local t = {}; return x + 1 end; return f]],
      args = function() return { 4 } end, expect = "OK:5" },
  }

  -- 1) Legacy active modes reject M12-S2 opt-in and stay active/identical.
  local legacy_results = {}
  for i = 1, #modes do
    local ent = modes[i]
    local mode = L[ent.name]
    local fo = L.fresh("m12s2_modes_" .. ent.name .. "_o", ent.src)[1]
    local f = L.fresh("m12s2_modes_" .. ent.name, ent.src)[1]
    local okm, rm, em = mode_optin(mode, f)
    local r_same = okm and rm == f
    local dbefore, blob = dump_safe(f)
    local h = dbefore and hdr(blob) or nil
    local fmt_ok = h and h.format == 2 and h.version == 4 and h.flags == 0
    local info0 = debug.getinfo(f, "S")
    local sb = L.entry_stats()
    local rj, rres, ej = L.optin(f)
    local sa = L.entry_stats()
    local dd = L.stats_delta(sa, sb)
    local db2, blob2 = dump_safe(f)
    local dump_same = db2 and blob2 == blob
    local o1 = L.call(fo, L.unpackn(ent.args()))
    local x1 = L.call(f, L.unpackn(ent.args()))
    local o2 = L.call(fo, L.unpackn(ent.args()))
    local x2 = L.call(f, L.unpackn(ent.args()))
    local idem, rid = mode_optin(mode, f)
    local info1 = debug.getinfo(f, "S")
    local rawm, rawok = raw_mode_stats(mode)
    local legacy_exact_keys = rawok and keys_eq(rawm, ent.keys)
    local stats_res = rawm and rawm.entry_executed or -1
    local pass = r_same and fmt_ok and rj == false and rres == nil and
      type(ej) == "string" and #ej > 0 and
      dd.complete and dd.keys_exact and dd.rejected == 1 and dd.compiled == 0 and
      dd.executed == 0 and dump_same and x1 == o1 and x1 == ent.expect and
      x2 == o2 and idem and rid == f and info0.what == "Lua" and info1.what == "Lua" and
      legacy_exact_keys and stats_res >= 2 and rawm.entry_replays == 0
    legacy_results[ent.name] = pass
    note(ent.name .. "_rej", rj == false and rres == nil and type(ej) == "string" and #ej > 0)
    note(ent.name .. "_err", tostring(ej))
    note(ent.name .. "_fmt", fmt_ok and (h.format .. "/" .. h.version .. "/" .. h.flags))
    note(ent.name .. "_keys", legacy_exact_keys)
    note(ent.name .. "_exec", stats_res)
  end

  -- 2) Active M12-S2 rejects all legacy opt-ins, preserves dump and entry,
  -- increments the legacy rejected counter with no wrapper/recompile.
  local f2 = L.fresh("m12s2_modes_active", [[local function f(x) return x + 1 end; return f]])[1]
  local o2ok, r2 = L.optin(f2)
  local db2, blob2 = dump_safe(f2)
  local h2 = db2 and hdr(blob2) or nil
  local active_dump_ok = o2ok and r2 == f2 and h2 and h2.format == 4 and
    h2.version == 6 and h2.flags == 0
  L.statsreset()
  local cross = {}
  local active_ok = active_dump_ok
  for i = 1, #modes do
    local ent = modes[i]
    local mode = L[ent.name]
    local rb = raw_mode_stats(mode)
    local sb = L.entry_stats()
    local okx, rx, rxerr = mode_optin(mode, f2)
    local sa = L.entry_stats()
    local ra = raw_mode_stats(mode)
    local da = L.stats_delta(sa, sb)
    local db3, blob3 = dump_safe(f2)
    local dump_same = db3 and blob3 == blob2
    local legacy_inc = ra and rb and ra.entry_rejected == rb.entry_rejected + 1 and
      ra.entry_compiled == rb.entry_compiled and ra.entry_executed == rb.entry_executed
    local p = (not okx) and type(rxerr) == "string" and #rxerr > 0 and
      legacy_inc and dump_same and da.complete and da.compiled == 0 and
      da.executed == 0 and da.rejected == 0
    cross[ent.name] = p
    active_ok = active_ok and p
    note(ent.name .. "_cross", p)
    note(ent.name .. "_cross_err", tostring(rxerr))
  end
  -- Active entry still works after all rejects; idempotent opt-in unchanged.
  local cb = L.entry_stats()
  local cr = L.call(f2, 7)
  local ca = L.entry_stats()
  local dc = L.stats_delta(ca, cb)
  local idemp, ridemp = L.optin(f2)
  local dafter = L.entry_stats()
  local active_continues = cr == "OK:8" and dc.executed == 1 and dc.len_commits == 0 and
    dc.cat_commits == 0 and dc.replays == 0 and idemp and ridemp == f2 and
    dafter.compiled == 0
  active_ok = active_ok and active_continues
  note("active_continues", active_continues)

  -- 3) Plan 4.4 same-blob preload clears active M12-S2 marker, leaves inert
  -- VERIFIED provenance non-active, and re-opt-in attaches once.
  local fi = L.fresh("m12s2_modes_inert", [[local function f(a, b) return a .. b end; return f]])[1]
  local oi, ri = L.optin(fi)
  local dbi, bi = dump_safe(fi)
  local plan44_ok = oi and ri == fi and dbi
  local pk0, pr0 = preload_safe(fi, bi)
  local ib = L.entry_stats()
  local cir = L.call(fi, "a", "b")
  local ia = L.entry_stats()
  local di = L.stats_delta(ia, ib)
  local db0, bi0 = dump_safe(fi)
  local ci_before = L.entry_stats()
  local oi2, ri2 = L.optin(fi)
  local ci_after = L.entry_stats()
  local db1, bi1 = dump_safe(fi)
  L.statsreset()
  local ib2 = L.entry_stats()
  local cir2 = L.call(fi, "c", "d")
  local ia2 = L.entry_stats()
  local di2 = L.stats_delta(ia2, ib2)
  plan44_ok = plan44_ok and pk0 and pr0 == true and cir == "OK:ab" and
    di.complete and di.executed == 0 and di.cat_commits == 0 and di.len_commits == 0 and
    db0 and bi0 == bi and oi2 and ri2 == fi and
    ci_after.complete and ci_after.compiled == ci_before.compiled + 1 and
    db1 and bi1 == bi and
    cir2 == "OK:cd" and di2.executed == 1 and di2.cat_commits == 1 and
    di2.len_commits == 0 and di2.replays == 0
  note("plan44_inert", plan44_ok)

  -- 4) Plan 4.4 clears active M11 / M11-S2 / M12-S1 entries too.
  local clear_legacy = {}
  local clear_expect = {
    { name = "m11", src = [[local function f(x) return x + 1 end; return f]], args = { 3 }, want = "OK:4" },
    { name = "m11s2", src = [[local function f(t, x) t.foo = x; return t.foo end; return f]],
      args = { { foo = 1 }, 2 }, want = "OK:2" },
    { name = "m12s1", src = [[local function f(x) local t = {}; return x + 1 end; return f]],
      args = { 4 }, want = "OK:5" },
  }
  for i = 1, #clear_expect do
    local ent = clear_expect[i]
    local mode = L[ent.name]
    local f = L.fresh("m12s2_modes_clear_" .. ent.name, ent.src)[1]
    local okm, rm = mode_optin(mode, f)
    local db, blob = dump_safe(f)
    local r0 = raw_mode_stats(mode)
    local pk, pr, pe = preload_safe(f, blob)
    local r1 = raw_mode_stats(mode)
    local args_pack = { n = #ent.args, unpack(ent.args) }
    local okc, cres = pcall(function() return f(L.unpackn(args_pack)) end)
    local r2 = raw_mode_stats(mode)
    local pk2, pr2 = preload_safe(f, blob)
    local db2, blob2 = dump_safe(f)
    local pass = okm and rm == f and db and pk and pr == true and
      r0 and r1 and r2 and r1.entry_executed == r0.entry_executed and
      r2.entry_executed == r0.entry_executed and okc and ("OK:" .. tostring(cres)) == ent.want and
      pk2 and pr2 == true and db2 and blob2 == blob
    clear_legacy[ent.name] = pass
    note("clear_" .. ent.name, pass)
    note("clear_" .. ent.name .. "_err", tostring(pe))
  end

  -- 5) Stats key shapes and reset isolation across all namespaces.
  -- Make M12-S2 nonzero by one accepted call; snapshot all modes.
  local fiso = L.fresh("m12s2_modes_iso", [[local function f(a, b) return #a .. b end; return f]])[1]
  L.optin(fiso)
  L.call(fiso, "ab", "c")
  local m12_snap = raw_copy((L.raw_stats()))
  local leg = {}
  for i = 1, #modes do
    leg[modes[i].name] = raw_copy((raw_mode_stats(L[modes[i].name])))
  end
  local m12_keys_ok = L.keys_exact(m12_snap)
  local legacy_keys_ok = true
  for i = 1, #modes do
    if not keys_eq(leg[modes[i].name], modes[i].keys) then legacy_keys_ok = false end
  end
  L.s12_reset = nil
  L.statsreset()
  local m12_zero = L.entry_stats()
  local m12_zero_ok = m12_zero.complete and m12_zero.keys_exact and
    m12_zero.compiled == 0 and m12_zero.rejected == 0 and m12_zero.executed == 0 and
    m12_zero.deopts == 0 and m12_zero.guard_failures == 0 and m12_zero.replays == 0 and
    m12_zero.declined == 0 and m12_zero.postcommit_deopts == 0 and
    m12_zero.cat_commits == 0 and m12_zero.len_commits == 0
  local leg_unchanged = true
  for i = 1, #modes do
    local now = raw_copy((raw_mode_stats(L[modes[i].name])))
    if not raw_same(now, leg[modes[i].name]) then leg_unchanged = false end
  end
  -- Set M12-S2 nonzero again, then reset every legacy namespace and xi.stats.
  L.call(fiso, "zy", "!")
  local m12_keep = raw_copy(L.raw_stats())
  pcall(L.legacy_statsreset)
  pcall(L.s2_statsreset)
  pcall(L.s1_statsreset)
  pcall(L.m2_statsreset)
  local m12_after_leg_reset = raw_copy(L.raw_stats())
  local m12_unchanged = raw_same(m12_keep, m12_after_leg_reset)
  local leg_zero_ok = true
  for i = 1, #modes do
    local raw = raw_mode_stats(L[modes[i].name])
    for k, v in pairs(raw or {}) do if v ~= 0 then leg_zero_ok = false end end
  end
  local iso_ok = m12_keys_ok and legacy_keys_ok and m12_zero_ok and leg_unchanged and
    m12_unchanged and leg_zero_ok
  note("m12_keys", m12_keys_ok)
  note("legacy_keys", legacy_keys_ok)
  note("m12_zero", m12_zero_ok)
  note("legacy_unchanged", leg_unchanged)
  note("m12_unchanged", m12_unchanged)
  note("legacy_zero", leg_zero_ok)

  -- 6) No wrapper/closure or bytecode mutation on opt-in paths.
  local fwrap = L.fresh("m12s2_modes_wrap", [[local function f(a, b) return a .. b end; return f]])[1]
  local info_b = debug.getinfo(fwrap, "S")
  local owi, rwi = L.optin(fwrap)
  local info_a = debug.getinfo(fwrap, "S")
  local wrap_ok = owi and rwi == fwrap and info_b.what == "Lua" and
    info_a.what == "Lua" and info_a.source == info_b.source and
    info_a.linedefined == info_b.linedefined
  note("no_wrapper", wrap_ok)

  local overall = legacy_results.m11 and legacy_results.m11s2 and legacy_results.m12s1 and
    active_ok and plan44_ok and clear_legacy.m11 and clear_legacy.m11s2 and
    clear_legacy.m12s1 and iso_ok and wrap_ok
  L.crit(probe, "P10", "modes_m11_active_rejects_m12s2_preserved",
    legacy_results.m11, table.concat(details, ";"))
  L.crit(probe, "P10", "modes_m11s2_active_rejects_m12s2_preserved",
    legacy_results.m11s2, table.concat(details, ";"))
  L.crit(probe, "P10", "modes_m12s1_active_rejects_m12s2_preserved",
    legacy_results.m12s1, table.concat(details, ";"))
  L.crit(probe, "P10", "modes_m12s2_active_rejected_by_legacy",
    active_ok and cross.m11 and cross.m11s2 and cross.m12s1,
    table.concat(details, ";"))
  L.crit(probe, "P10", "modes_plan44_clear_inert_reoptin",
    plan44_ok, "plan44=" .. tostring(plan44_ok))
  L.crit(probe, "P10", "modes_plan44_clears_legacy_entries",
    clear_legacy.m11 and clear_legacy.m11s2 and clear_legacy.m12s1,
    "m11=" .. tostring(clear_legacy.m11) .. " m11s2=" .. tostring(clear_legacy.m11s2) ..
    " m12s1=" .. tostring(clear_legacy.m12s1))
  L.crit(probe, "P12", "modes_stats_shape_reset_isolation", iso_ok,
    table.concat(details, ";"))
  L.crit(probe, "P10", "modes_no_wrapper_identity", wrap_ok,
    "wrap=" .. tostring(wrap_ok))
  L.sem(probe, "candonly_modes_ok", overall and "modes_ok" or "modes_bad")
end)
