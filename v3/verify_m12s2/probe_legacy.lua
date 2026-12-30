-- W3 independent M12-S2 legacy immutability/surface/regression probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_legacy"
L.header(probe)

local OLD_KEYS = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
}
local M12S1_KEYS = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
  "entry_postcommit_deopts", "entry_alloc_commits", "entry_store_commits",
}

local SRC_NUM = [[
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    acc = acc + i
    i = i + 1
  end
  return acc, t[1]
end
return f
]]
local SRC_S2 = [[
local function f(t, x)
  local a = t.foo
  t.foo = a + x
  t.bar = t.bar + x
  return a, t.foo, t.bar
end
return f
]]
local SRC_M12 = [[
local function f(t, x)
  local u = { x, x + 1 }
  t.k = u
  t[x + 10] = "v"
  return u, t.k, t[x + 10]
end
return f
]]
local SRC_LEN = [[
local function f(x) return #x end
return f
]]
local SRC_CAT = [[
local function f(a, b) return a .. b end
return f
]]
local SRC_ADD = [[
local function f(x) return x + 1 end
return f
]]

local function raw_stats(fn)
  if type(fn) ~= "function" then return {}, false end
  local ok, t = pcall(fn)
  if not ok or type(t) ~= "table" then return {}, false end
  local out = {}
  for k, v in pairs(t) do
    if type(k) == "string" and type(v) == "number" then out[k] = v end
  end
  return out, true
end

local function raw_copy(t)
  local o = {}
  for k, v in pairs(t or {}) do o[k] = v end
  return o
end

local function raw_same(a, b)
  for k, v in pairs(a or {}) do if (b or {})[k] ~= v then return false end end
  for k, v in pairs(b or {}) do if (a or {})[k] ~= v then return false end end
  return true
end

local function raw_delta(a, b)
  local d, changed = {}, {}
  local keys = {}
  for k in pairs(a or {}) do keys[k] = true end
  for k in pairs(b or {}) do keys[k] = true end
  for k in pairs(keys) do
    d[k] = ((b or {})[k] or 0) - ((a or {})[k] or 0)
    if d[k] ~= 0 then changed[#changed + 1] = k .. "=" .. tostring(d[k]) end
  end
  table.sort(changed)
  return d, table.concat(changed, ",")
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

local function optin_safe(mode, f)
  if type(mode) ~= "table" or type(mode.optin) ~= "function" then
    return false, nil, "unavailable"
  end
  local ok, res, err = pcall(mode.optin, f)
  if not ok then return false, nil, "THREW:" .. tostring(res) end
  if res == f then return true, res, "identity" end
  if res == nil or res == false then return false, res, tostring(err or "nil") end
  return false, nil, "UNEXPECTED:" .. type(res)
end

L.run(probe, function()
  if not L.is_candidate then return end
  if type(L.xi) ~= "table" or
     type(L.m11) ~= "table" or type(L.m11s2) ~= "table" or
     type(L.m12s1) ~= "table" then
    L.crit(probe, "P11", "legacy_requires_candidate_xi_api",
      false, "fork xi api unavailable on candidate lane")
    return
  end

  local details = {}
  local function note(k, v) details[#details + 1] = k .. "=" .. tostring(v) end
  local modes = {
    { name = "m11", mode = L.m11, stats_fn = L.legacy_stats_fn, keys = OLD_KEYS,
      api = L.m11.optin, src = SRC_NUM,
      mkargs = function() return { { 10 }, 3 } end,
      expect = "OK:{1=6;2=13;n=2}" },
    { name = "m11s2", mode = L.m11s2, stats_fn = L.s2_stats_fn, keys = OLD_KEYS,
      api = L.m11s2.optin, src = SRC_S2,
      mkargs = function() return { { foo = 5, bar = 7 }, 2 } end,
      expect = "OK:{1=5;2=7;3=9;n=3}" },
    { name = "m12s1", mode = L.m12s1, stats_fn = L.s1_stats_fn, keys = M12S1_KEYS,
      api = L.m12s1.optin, src = SRC_M12,
      mkargs = function() return { {}, 1 } end, expect = nil },
  }

  -- 1) Old mode surfaces: key shape, identity, results, counters, bytecode.
  local old_pass = {}
  local values = {}
  local bytecode_ok_all = true
  local keys_ok_all = true
  for i = 1, #modes do
    local ent = modes[i]
    local fo = L.fresh("m12s2_legacy_" .. ent.name .. "_o", ent.src)[1]
    local f = L.fresh("m12s2_legacy_" .. ent.name, ent.src)[1]
    local bd0 = string.dump(f)
    local info0 = debug.getinfo(f, "S")
    local sb = raw_stats(ent.stats_fn)
    local okc, res, err = optin_safe(ent.mode, f)
    local sa = raw_stats(ent.stats_fn)
    local dd, changed = raw_delta(sb, sa)
    local bd1 = string.dump(f)
    local info1 = debug.getinfo(f, "S")
    local keys_ok = keys_eq(sa, ent.keys)
    local calls_ok = true
    local outs = {}
    for rep = 1, 2 do
      local o = L.call(fo, L.unpackn(ent.mkargs()))
      local x = L.call(f, L.unpackn(ent.mkargs()))
      if o ~= x then calls_ok = false end
      if ent.expect and x ~= ent.expect then calls_ok = false end
      outs[#outs + 1] = x
      if rep == 1 then values[#values + 1] = ent.name .. "=" .. x end
    end
    local s2 = raw_stats(ent.stats_fn)
    local dc = raw_delta(sa, s2)
    local pass = okc and res == f and keys_ok and dd.entry_compiled == 1 and
      dd.entry_rejected == 0 and dd.entry_executed == 0 and
      dd.entry_deopts == 0 and dd.entry_guard_failures == 0 and
      dd.entry_declined == 0 and dd.entry_replays == 0 and
      dc.entry_compiled == 0 and dc.entry_rejected == 0 and
      dc.entry_executed == 2 and dc.entry_deopts == 0 and
      dc.entry_guard_failures == 0 and dc.entry_declined == 0 and
      dc.entry_replays == 0 and calls_ok and
      bd0 == bd1 and info0.what == "Lua" and info1.what == "Lua" and
      s2.entry_replays == 0
    old_pass[ent.name] = pass
    bytecode_ok_all = bytecode_ok_all and bd0 == bd1 and info0.what == "Lua"
    keys_ok_all = keys_ok_all and keys_ok
    note(ent.name, pass)
    note(ent.name .. "_changed", changed)
    note(ent.name .. "_calls", table.concat(outs, "/"))
  end

  -- 2) M12-S2 shape LEN/CAT rejected by every legacy opt-in, fail closed.
  local new_reject_pass = {}
  for i = 1, #modes do
    local ent = modes[i]
    local ok_all = true
    for _, pair in ipairs({ { "len", SRC_LEN, "abc" }, { "cat", SRC_CAT, "a", "b" } }) do
      local label = "m12s2_legacy_" .. ent.name .. "_rej_" .. pair[1]
      local fo = L.fresh(label .. "_o", pair[2])[1]
      local f = L.fresh(label, pair[2])[1]
      local sb = raw_stats(ent.stats_fn)
      local m12b = L.entry_stats()
      local okc, res, err = optin_safe(ent.mode, f)
      local sa = raw_stats(ent.stats_fn)
      local m12a = L.entry_stats()
      local dd, _ = raw_delta(sb, sa)
      local dm = L.stats_delta(m12a, m12b)
      local args = { pair[3], pair[4] }
      local o = L.call(fo, args[1], args[2])
      local x = L.call(f, args[1], args[2])
      local pass = (not okc) and type(err) == "string" and #err > 0 and
        dd.entry_rejected == 1 and dd.entry_compiled == 0 and
        dd.entry_executed == 0 and dd.entry_replays == 0 and
        dm.complete and dm.rejected == 0 and dm.compiled == 0 and
        dm.executed == 0 and dm.replays == 0 and o == x
      if not pass then ok_all = false end
      note(ent.name .. "_rej_" .. pair[1], pass)
      note(ent.name .. "_rej_" .. pair[1] .. "_err", tostring(err))
    end
    new_reject_pass[ent.name] = ok_all
  end

  -- 3) Legacy cross-shape rejections unchanged (M11 vs S2/M12; M11S2 vs M12).
  local cross_reject_ok = true
  local function reject_case(mode, stats_fn, label, src, mkargs)
    local fo = L.fresh("m12s2_legacy_x_" .. label .. "_o", src)[1]
    local f = L.fresh("m12s2_legacy_x_" .. label, src)[1]
    local sb = raw_stats(stats_fn)
    local okc, res, err = optin_safe(mode, f)
    local sa = raw_stats(stats_fn)
    local dd = raw_delta(sb, sa)
    local ao = mkargs(); local ax = mkargs()
    local o = L.call(fo, L.unpackn({ n = #ao, unpack(ao) }))
    local x = L.call(f, L.unpackn({ n = #ax, unpack(ax) }))
    local pass = (not okc) and type(err) == "string" and #err > 0 and
      dd.entry_rejected == 1 and dd.entry_compiled == 0 and
      dd.entry_executed == 0 and dd.entry_replays == 0 and o == x
    cross_reject_ok = cross_reject_ok and pass
    note("x_" .. label, pass)
  end
  reject_case(L.m11, L.legacy_stats_fn, "m11_s2", SRC_S2,
    function() return { { foo = 5, bar = 7 }, 2 } end)
  reject_case(L.m11, L.legacy_stats_fn, "m11_m12", SRC_M12,
    function() return { {}, 1 } end)
  reject_case(L.m11s2, L.s2_stats_fn, "m11s2_m12", SRC_M12,
    function() return { {}, 1 } end)

  -- 4) V4 legacy compile/dump/preload identity, cross V4<->V6 conflicts,
  -- active v4 preserved, legacy compile rejects v6 without corruption.
  local fv4 = L.fresh("m12s2_legacy_v4", SRC_ADD)[1]
  local o4, r4, e4 = optin_safe(L.m11, fv4)
  local d4, blob4 = dump_safe(fv4)
  local h4 = d4 and hdr(blob4) or nil
  local v4_fmt_ok = o4 and r4 == fv4 and h4 and h4.format == 2 and
    h4.version == 4 and h4.flags == 0 and L.call(fv4, 5) == "OK:6"
  local d4b, blob4b = dump_safe(fv4)
  v4_fmt_ok = v4_fmt_ok and d4b and blob4b == blob4
  local gv4 = L.fresh("m12s2_legacy_v4_fresh", SRC_ADD)[1]
  local p4ok, p4res, p4err = preload_safe(gv4, blob4)
  local dg4, bg4 = dump_safe(gv4)
  v4_fmt_ok = v4_fmt_ok and p4ok and p4res == true and dg4 and bg4 == blob4 and
    L.call(gv4, 6) == "OK:7"

  local fv6 = L.fresh("m12s2_legacy_v6", SRC_CAT)[1]
  local o6, r6 = L.optin(fv6)
  local d6, blob6 = dump_safe(fv6)
  local h6 = d6 and hdr(blob6) or nil
  local v6_fmt_ok = o6 and r6 == fv6 and h6 and h6.format == 4 and
    h6.version == 6 and h6.flags == 0
  local p_conf1_ok, p_conf1, p_conf1e = preload_safe(fv4, blob6)
  local d4c, b4c = dump_safe(fv4)
  local p_conf2_ok, p_conf2, p_conf2e = preload_safe(fv6, blob4)
  local d6c, b6c = dump_safe(fv6)
  local conflict_ok = v6_fmt_ok and p_conf1_ok and p_conf1 == nil and
    type(p_conf1e) == "string" and #p_conf1e > 0 and
    p_conf2_ok and p_conf2 == nil and type(p_conf2e) == "string" and #p_conf2e > 0 and
    d4c and b4c == blob4 and d6c and b6c == blob6 and
    L.call(fv4, 8) == "OK:9" and L.call(fv6, "x", "y") == "OK:xy"
  local sb6 = L.entry_stats()
  local cok, cres, cerr = pcall(L.xi.compile, fv6)
  local sa6 = L.entry_stats()
  local d6d, b6d = dump_safe(fv6)
  local legacy_compile_v6_ok = cok and cres == nil and type(cerr) == "string" and
    cerr:find("v6 sidecar rejected", 1, true) ~= nil and
    d6d and b6d == blob6
  collectgarbage("collect")
  local sc_before = L.entry_stats()
  local call6 = L.call(fv6, "ab", "c")
  local sc_after = L.entry_stats()
  local dc6 = L.stats_delta(sc_after, sc_before)
  legacy_compile_v6_ok = legacy_compile_v6_ok and call6 == "OK:abc" and
    dc6.complete and dc6.executed == 1 and dc6.len_commits == 0 and
    dc6.cat_commits == 1 and dc6.replays == 0
  note("compile_v6_err", tostring(cerr))
  note("compile_v6_call", call6 .. "/" .. L.fmt_entry(dc6))
  note("v4_identity", v4_fmt_ok)
  note("v4_v6_conflict", conflict_ok)
  note("compile_v6_reject", legacy_compile_v6_ok)
  local v4_v6_ok = v4_fmt_ok and conflict_ok and legacy_compile_v6_ok

  -- 5) V5 diagnostic if API available.
  local v5_avail, v5_ok = false, true
  if type(L.xi.jit) == "table" and type(L.xi.jit.compile_callframe) == "function" then
    local f5 = L.fresh("m12s2_legacy_v5", SRC_ADD)[1]
    local okc, cv = pcall(L.xi.jit.compile_callframe, f5)
    if okc and cv == f5 then
      v5_avail = true
      local d5, blob5 = dump_safe(f5)
      local h5 = d5 and hdr(blob5) or nil
      local fmt5 = d5 and h5 and h5.format == 3 and h5.version == 5 and h5.flags == 0
      local pk, pr, pe = preload_safe(f5, blob5)
      local pre_rej = pk and pr == nil and type(pe) == "string" and #pe > 0 and
        pe:find("v5 callframe", 1, true) ~= nil
      local ccok, ccres, ccerr = pcall(L.xi.compile, f5)
      local comp_rej = ccok and ccres == nil and type(ccerr) == "string" and
        ccerr:find("v5 callframe", 1, true) ~= nil
      local m12rej, m12res, m12err = L.optin(f5)
      local m12_ok = m12rej == false and m12res == nil and
        type(m12err) == "string" and #m12err > 0
      local d5b, blob5b = dump_safe(f5)
      v5_ok = fmt5 and pre_rej and comp_rej and m12_ok and d5b and blob5b == blob5 and
        L.call(f5, 7) == "OK:8"
      note("v5_ok", v5_ok)
      note("v5_err", tostring(pe) .. "/" .. tostring(ccerr) .. "/" .. tostring(m12err))
    end
  end

  -- 6) Legacy xi.stats() surface keys unchanged (base 8 keys) and reset.
  local xi_stats_ok = false
  if type(L.xi.stats) == "function" then
    local ok, raw = pcall(L.xi.stats)
    if ok and type(raw) == "table" then
      local want = { "compiled", "rejected", "fallbacks", "executed",
        "xi_insns", "reused", "midfallbacks", "deopts" }
      local keys = {}
      for k, v in pairs(raw) do
        if type(k) == "string" and type(v) == "number" then keys[k] = true end
      end
      local n, all = 0, true
      for _ in pairs(keys) do n = n + 1 end
      for i = 1, #want do if not keys[want[i]] then all = false end end
      if n ~= #want then all = false end
      xi_stats_ok = all
    end
  end
  note("xi_stats_keys", xi_stats_ok)

  -- 7) M12-S2 replays and legacy replays stay zero across probe.
  local m12_final = L.entry_stats()
  local replays_ok = m12_final.complete and m12_final.keys_exact and
    m12_final.raw.entry_replays == 0
  for i = 1, #modes do
    local raw = raw_stats(modes[i].stats_fn)
    if (raw.entry_replays or -1) ~= 0 then replays_ok = false end
  end
  local pass_all = old_pass.m11 and old_pass.m11s2 and old_pass.m12s1 and
    new_reject_pass.m11 and new_reject_pass.m11s2 and new_reject_pass.m12s1 and
    cross_reject_ok and v4_v6_ok and ((not v5_avail) or v5_ok) and
    xi_stats_ok and bytecode_ok_all and keys_ok_all and replays_ok

  L.sem(probe, "candonly_legacy_values", table.concat(values, "|"))
  L.crit(probe, "P02", "legacy_m11_surface_old_keys_behavior",
    old_pass.m11 and keys_ok_all, table.concat(details, ";"))
  L.crit(probe, "P02", "legacy_m11s2_surface_old_keys_behavior",
    old_pass.m11s2, table.concat(details, ";"))
  L.crit(probe, "P02", "legacy_m12s1_surface_old_keys_behavior",
    old_pass.m12s1, table.concat(details, ";"))
  L.crit(probe, "P02", "legacy_modes_reject_m12s2_len_cat_shapes",
    new_reject_pass.m11 and new_reject_pass.m11s2 and new_reject_pass.m12s1,
    table.concat(details, ";"))
  L.crit(probe, "P11", "legacy_cross_shapes_reject_fail_closed",
    cross_reject_ok, table.concat(details, ";"))
  L.crit(probe, "P11", "legacy_compile_preload_v4_identity_and_conflicts",
    v4_v6_ok, table.concat(details, ";"))
  L.crit(probe, "P11", "legacy_v5_preload_compile_diagnostic_if_available",
    (not v5_avail) or v5_ok,
    "avail=" .. tostring(v5_avail) .. " ok=" .. tostring(v5_ok))
  L.crit(probe, "P11", "legacy_xi_stats_old_surface_keys", xi_stats_ok,
    table.concat(details, ";"))
  L.crit(probe, "P11", "legacy_no_wrapper_bytecode_immutable",
    bytecode_ok_all, table.concat(details, ";"))
  L.crit(probe, "P11", "legacy_default_joff_values_no_replay",
    pass_all, table.concat(details, ";"))
  L.crit(probe, "P11", "legacy_probe_replays_zero", replays_ok,
    L.fmt_entry(m12_final))
  L.sem(probe, "candonly_legacy_ok", pass_all and "legacy_ok" or "legacy_bad")
end)
