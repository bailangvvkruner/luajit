-- W3 independent M12-S2 API/identity/counters probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_api"
local bit = require("bit")
L.header(probe)

local function sorted_names(t)
  local ks = {}
  for k in pairs(t) do ks[#ks + 1] = tostring(k) end
  table.sort(ks)
  return table.concat(ks, ",")
end

local function raw_equal(a, b)
  for k, v in pairs(a or {}) do if (b or {})[k] ~= v then return false end end
  for k, v in pairs(b or {}) do if (a or {})[k] ~= v then return false end end
  return true
end

local SRC_PLAIN = [[
local function f(a, b) return a .. b, #a end
return f
]]
local SRC_M12S2 = [[
local function f(a, b) return a .. b, #a end
return f
]]

L.run(probe, function()
  local fo = L.fresh("m12s2_api_plain", SRC_PLAIN)[1]
  local fx = L.fresh("m12s2_api_plain", SRC_PLAIN)[1]
  local plain_res
  local before_plain = L.entry_stats()
  if L.is_candidate then
    local r1 = L.call(fo, "ab", "c")
    plain_res = r1
    local r2 = L.call(fx, "ab", "c")
    if r1 ~= r2 then
      L.harness_error(probe, "plain_differential", tostring(r1) .. " / " .. tostring(r2))
    end
    L.sem(probe, "shared_plain", r2)
  else
    plain_res = L.call(fo, "ab", "c")
    L.sem(probe, "shared_plain", plain_res)
  end

  if L.is_candidate then
    local after_plain = L.entry_stats()
    local dplain = L.stats_delta(after_plain, before_plain)
    L.crit(probe, "P01", "namespace_and_plain_no_implicit_entry",
      dplain.complete and dplain.compiled == 0 and dplain.executed == 0 and
      dplain.deopts == 0 and dplain.declined == 0 and dplain.rejected == 0 and
      dplain.cat_commits == 0 and dplain.len_commits == 0 and
      L.m12s2 ~= nil and sorted_names(L.m12s2) == "optin,stats,statsreset" and
      type(L.entry_api) == "function" and type(L.stats_fn) == "function" and
      type(L.statsreset_fn) == "function",
      "plain_delta=" .. L.fmt_entry(dplain) .. " ns=" .. tostring(sorted_names(L.m12s2 or {})))

    -- Initial exact key shape and reset.
    L.statsreset()
    local z = L.entry_stats()
    local allzero = true
    for _, k in ipairs(L.ENTRY_STAT_KEYS) do
      if (z.raw[k] or -1) ~= 0 then allzero = false end
    end
    L.crit(probe, "P03", "initial_keys_exact_reset_zero",
      z.available and z.complete and z.keys_exact and allzero and
      L.raw_keys_string(z.raw) == "entry_cat_commits,entry_compiled,entry_declined,entry_deopts,entry_executed,entry_guard_failures,entry_len_commits,entry_postcommit_deopts,entry_rejected,entry_replays",
      L.fmt_entry(z) .. " rawkeys=" .. L.raw_keys_string(z.raw))

    -- Rejection: non-function argument, C function, vararg prototype.
    local rej_before = L.entry_stats()
    local okn, rn, en = pcall(L.entry_api, 42)
    local okc, rc, ec = pcall(L.entry_api, math.floor)
    local vfn = assert(loadstring("return function(...) return 1 end"))()
    local okv, rv, ev = pcall(L.entry_api, vfn)
    local rej_after = L.entry_stats()
    local dr = L.stats_delta(rej_after, rej_before)
    L.crit(probe, "P03", "reject_invalid_args_and_flags",
      okn and rn == nil and type(en) == "string" and en == "expected a Lua function" and
      okc and rc == nil and ec == "expected a Lua function" and
      okv and rv == nil and type(ev) == "string" and ev == "XI M12-S2 prototype has unsupported flags" and
      dr.complete and dr.rejected == 3 and dr.compiled == 0 and dr.executed == 0 and
      dr.deopts == 0 and dr.declined == 0 and dr.replays == 0 and
      dr.cat_commits == 0 and dr.len_commits == 0,
      "okn=" .. tostring(okn) .. ",en=" .. tostring(en) .. ",okc=" .. tostring(okc) ..
      ",ec=" .. tostring(ec) .. ",okv=" .. tostring(okv) .. ",ev=" .. tostring(ev) ..
      ",delta=" .. L.fmt_entry(dr))

    -- Optin identity + exact compiled count + idempotent repeat.
    L.statsreset()
    local f = L.fresh("m12s2_api_optin", SRC_M12S2)[1]
    local b0 = L.entry_stats()
    local ok1, res1, err1 = L.optin(f)
    local b1 = L.entry_stats()
    local d1 = L.stats_delta(b1, b0)
    local ok2, res2, err2 = pcall(L.entry_api, f)
    local b2 = L.entry_stats()
    local d2 = L.stats_delta(b2, b1)
    L.crit(probe, "P03", "optin_identity_idempotent_counters",
      ok1 and res1 == f and ok2 and res2 == f and
      d1.complete and d1.compiled == 1 and d1.rejected == 0 and
      d1.executed == 0 and d1.deopts == 0 and d1.declined == 0 and
      d1.replays == 0 and d1.cat_commits == 0 and d1.len_commits == 0 and
      d2.complete and d2.compiled == 0 and d2.rejected == 0 and
      d2.executed == 0 and d2.deopts == 0 and d2.declined == 0 and
      d2.replays == 0 and d2.cat_commits == 0 and d2.len_commits == 0,
      "d1=" .. L.fmt_entry(d1) .. " d2=" .. L.fmt_entry(d2) ..
      " err=" .. tostring(err1) .. "/" .. tostring(err2))

    -- Execution increments exact counters.
    local b3 = L.entry_stats()
    local call_res = L.call(f, "ab", "c")
    local b4 = L.entry_stats()
    local d3 = L.stats_delta(b4, b3)
    local fo = L.fresh("m12s2_api_optin", SRC_M12S2)[1]
    local oracle_res = L.call(fo, "ab", "c")
    L.sem(probe, "shared_optin_call", call_res)
    L.crit(probe, "P03", "accepted_call_exact_counters",
      call_res == oracle_res and d3.complete and d3.executed == 1 and
      d3.deopts == 0 and d3.declined == 0 and d3.replays == 0 and d3.rejected == 0 and d3.compiled == 0 and
      d3.cat_commits == 1 and d3.len_commits == 1 and
      d3.postcommit_deopts == 0,
      "call=" .. tostring(call_res) .. " oracle=" .. tostring(oracle_res) ..
      " delta=" .. L.fmt_entry(d3))

    -- Statsreset isolation from legacy counters in both directions.
    local f11 = L.fresh("m12s2_api_legacy11", [[
local function f(x) return x + 1 end
return f
]])[1]
    local f12 = L.fresh("m12s2_api_legacy12", [[
local function f(t, x) t.foo = x; return t.foo end
return f
]])[1]
    local fs1 = L.fresh("m12s2_api_legacy_s1", [[
local function f(x) local t = {}; return x + 1 end
return f
]])[1]
    local o11 = pcall(L.m11.optin, f11)
    local o12 = pcall(L.m11s2.optin, f12)
    local os1 = pcall(L.m12s1.optin, fs1)
    L.call(f11, 3)
    L.call(f12, { foo = 0 }, 5)
    L.call(fs1, 4)
    local r_legacy = { L.legacy_raw_stats(), L.s2_raw_stats(), L.s1_raw_stats(), L.m2_raw_stats() }
    local before_reset = L.entry_stats()
    L.statsreset()
    local after_reset = L.entry_stats()
    local after_zero = true
    for _, k in ipairs(L.ENTRY_STAT_KEYS) do
      if (after_reset.raw[k] or -1) ~= 0 then after_zero = false end
    end
    local legacy_after_m12reset = {
      L.legacy_raw_stats(), L.s2_raw_stats(), L.s1_raw_stats(), L.m2_raw_stats()
    }
    local leg_same = true
    for i = 1, 4 do
      if not raw_equal(r_legacy[i], legacy_after_m12reset[i]) then leg_same = false end
    end
    L.call(f, "x", "y")
    local snap12 = L.entry_stats().raw
    L.legacy_statsreset()
    local same1 = raw_equal(snap12, L.entry_stats().raw)
    L.s2_statsreset()
    local same2 = raw_equal(snap12, L.entry_stats().raw)
    L.s1_statsreset()
    local same3 = raw_equal(snap12, L.entry_stats().raw)
    L.m2_statsreset()
    local same4 = raw_equal(snap12, L.entry_stats().raw)
    L.crit(probe, "P12", "stats_shape_key_set_and_reset_isolation",
      o11 and o12 and os1 and before_reset.keys_exact and after_reset.keys_exact and
      after_reset.complete and after_zero and leg_same and same1 and same2 and
      same3 and same4 and L.keys_exact(snap12) and
      legacy_after_m12reset[1].entry_compiled >= 1 and
      legacy_after_m12reset[2].entry_compiled >= 1 and
      legacy_after_m12reset[3].entry_compiled >= 1,
      "o=" .. tostring(o11) .. "/" .. tostring(o12) .. "/" .. tostring(os1) ..
      " zero=" .. tostring(after_zero) .. " legsame=" .. tostring(leg_same) ..
      " resets=" .. tostring(same1) .. "/" .. tostring(same2) .. "/" ..
      tostring(same3) .. "/" .. tostring(same4))
    L.sem(probe, "candonly_api_ok", "api_optin_identity_reject_idempotent_isolation")

    -- Final clean reset.
    L.statsreset()
    local final = L.entry_stats()
    local final_zero = true
    for _, k in ipairs(L.ENTRY_STAT_KEYS) do
      if (final.raw[k] or -1) ~= 0 then final_zero = false end
    end
    L.crit(probe, "P12", "final_reset_zero",
      final.complete and final.keys_exact and final_zero,
      L.fmt_entry(final))
  else
    L.statsreset()
    L.sem(probe, "shared_optin_call", L.call(L.fresh("m12s2_api_optin", SRC_M12S2)[1], "ab", "c"))
  end
end)
