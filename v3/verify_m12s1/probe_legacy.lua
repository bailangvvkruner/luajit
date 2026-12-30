-- Verifier-owned M12-S1 P10/P11 legacy regression probe: immutable M11-S1
-- (xi.m11.*) and M11-S2 (xi.m11s2.*) surfaces, exact old 7-key stats shapes,
-- legacy opt-in accept/reject behavior preserved, M12-only allocation shapes
-- rejected by legacy APIs, S1<->S2 active conflicts fail closed, and Plan 4.4
-- same-blob preload clears S1/S2 runtime markers without activating other
-- modes while preserving blob/bytecode identity.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_legacy"
L.header(probe)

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

local OLD_KEYS = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
}

local function fresh_fn(label, src)
  return L.fresh(probe, label, src)[1]
end

local function keys_equal(raw, want)
  if type(raw) ~= "table" then return false end
  local have = {}
  for k, v in pairs(raw) do
    if type(k) == "string" and type(v) == "number" then
      have[#have + 1] = k
    end
  end
  table.sort(have)
  local w = {}
  for i = 1, #want do w[i] = want[i] end
  table.sort(w)
  if #have ~= #w then return false end
  for i = 1, #w do if have[i] ~= w[i] then return false end end
  return true
end

local function raw_snap(fn)
  local raw, ok = L.read_raw_stats(fn)
  local out = { available = ok, raw = raw or {} }
  if ok then
    for k, v in pairs(raw) do out[k] = v end
  end
  return out
end

local function raw_delta(a, b)
  local d = { complete = (a.available == true and b.available == true) }
  local keys = {}
  for k in pairs(a.raw or {}) do keys[k] = true end
  for k in pairs(b.raw or {}) do keys[k] = true end
  for k in pairs(keys) do
    d[k] = (a.raw[k] or 0) - (b.raw[k] or 0)
  end
  return d
end

local function raw_unchanged(a, b)
  if a.available ~= b.available then return false, "available" end
  local keys = {}
  for k in pairs(a.raw or {}) do keys[k] = true end
  for k in pairs(b.raw or {}) do keys[k] = true end
  for k in pairs(keys) do
    if (a.raw[k] or 0) ~= (b.raw[k] or 0) then return false, k end
  end
  return true, "ok"
end

local function raw_all_zero(d)
  for k in pairs(d or {}) do
    if k:match("^entry_") and (d[k] or 0) ~= 0 then return false end
  end
  return true
end

local function call_optin(api, f)
  local ok, res, err = pcall(api, f)
  return {
    ok = ok,
    res = res,
    err = err,
    is_identity = (ok and res == f),
    reject = (ok and (res == nil or res == false) and
              type(err) == "string" and #err > 0),
    msg = L.norm_addr(tostring(err or "")),
  }
end

local function outcome_key(o)
  return "ok=" .. tostring(o.ok) .. "|id=" .. tostring(o.is_identity) ..
         "|rej=" .. tostring(o.reject) .. "|" .. tostring(o.msg)
end

local function hdr_v4_flags_zero(s)
  if type(s) ~= "string" or #s < 48 then return false end
  if s:sub(1, 4) ~= "XIB1" then return false end
  local function u32(o)
    local a, b, c, d = s:byte(o + 1, o + 4)
    return a + b * 256 + c * 65536 + d * 16777216
  end
  return u32(4) == 2 and u32(8) == 4 and u32(36) == 0
end

-- P11/P10: M11-S1 surface/behavior immutable, rejects S2/M12-only shapes.
L.guard(probe, "m11_immutable", function()
  if L.is_oracle then return end
  local m11 = L.legacy_m11
  local api = L.legacy_api
  local stats = L.legacy_stats_fn
  if type(m11) ~= "table" or not api or not stats or
     type(m11.statsreset) ~= "function" then
    L.crit(probe, "P11", "legacy_m11_s1_surface_behavior_immutable", false,
      "m11_api_missing")
    return
  end
  local raw, got = L.legacy_raw_stats()
  local m12_before = L.entry_stats()
  local s2_before = raw_snap(L.s2_stats_fn)
  local f = fresh_fn("p11_m11_num", SRC_NUM)
  local o = call_optin(api, f)
  local t = { 10 }
  local a, b = f(t, 3)
  local f2 = fresh_fn("p11_m11_num2", SRC_NUM)
  local l0 = raw_snap(stats)
  local o2 = call_optin(api, f2)
  local t2 = { 5 }
  local a2, b2 = f2(t2, 4)
  local l1 = raw_snap(stats)
  local dl = raw_delta(l1, l0)
  local accept_ok = o.is_identity and a == 6 and b == 13 and t[1] == 13 and
                    o2.is_identity and a2 == 10 and b2 == 9 and t2[1] == 9 and
                    dl.complete and (dl.entry_compiled or 0) >= 1 and
                    (dl.entry_executed or 0) >= 1 and
                    (dl.entry_deopts or 0) == 0 and
                    (dl.entry_guard_failures or 0) == 0 and
                    (dl.entry_declined or 0) == 0 and
                    (dl.entry_replays or 0) == 0
  -- S2-only string-key shape must reject under M11-S1.
  local fs = fresh_fn("p11_m11_reject_s2", SRC_S2)
  local ld0 = raw_snap(stats)
  local ors = call_optin(api, fs)
  local ld1 = raw_snap(stats)
  local drs = raw_delta(ld1, ld0)
  local ts = { foo = 5, bar = 7 }
  local sa, sb, sc = fs(ts, 2)
  local reject_s2 = ors.reject and drs.complete and
                    (drs.entry_rejected or 0) >= 1 and
                    (drs.entry_compiled or 0) == 0 and
                    (drs.entry_executed or 0) == 0 and
                    (drs.entry_replays or 0) == 0 and
                    sa == 5 and sb == 7 and sc == 9 and ts.foo == 7 and
                    ts.bar == 9
  -- M12-only allocation shape must reject under M11-S1.
  local fm = fresh_fn("p11_m11_reject_m12", SRC_M12)
  local lm0 = raw_snap(stats)
  local orm = call_optin(api, fm)
  local lm1 = raw_snap(stats)
  local drm = raw_delta(lm1, lm0)
  local tm = {}
  local u, k, v = fm(tm, 1)
  local reject_m12 = orm.reject and drm.complete and
                     (drm.entry_rejected or 0) >= 1 and
                     (drm.entry_compiled or 0) == 0 and
                     (drm.entry_executed or 0) == 0 and
                     (drm.entry_replays or 0) == 0 and
                     type(u) == "table" and u == k and tm.k == u and v == "v"
  local s2_after = raw_snap(L.s2_stats_fn)
  local m12_after = L.entry_stats()
  local no_cross = raw_unchanged(s2_before, s2_after) and
                   (function()
                     local d = L.stats_delta(m12_after, m12_before)
                     return d.complete == true and d.keys_exact == true and
                            L.entry_zero_all(d)
                   end)()
  local keys_ok = got and keys_equal(raw, OLD_KEYS)
  local pass = keys_ok and accept_ok and reject_s2 and reject_m12 and no_cross
  local sem_s = "keys=" .. tostring(keys_ok) .. "|accept=" .. tostring(accept_ok) ..
                "|rejs2=" .. tostring(reject_s2) .. "|rejm12=" .. tostring(reject_m12) ..
                "|nocross=" .. tostring(no_cross)
  L.sem(probe, "candonly_legacy_m11_immutable", sem_s)
  L.crit(probe, "P11", "legacy_m11_s1_surface_behavior_immutable", pass,
    sem_s .. ";err=" .. L.enc(tostring(o.msg) .. "/" .. tostring(ors.msg) ..
                             "/" .. tostring(orm.msg)))
  L.crit(probe, "P10", "legacy_m11_rejects_s2_and_m12_only_shapes",
    reject_s2 and reject_m12, sem_s)
end)

-- P11/P10: M11-S2 surface/behavior immutable, rejects M12-only allocation.
L.guard(probe, "m11s2_immutable", function()
  if L.is_oracle then return end
  local s2 = L.s2
  local api = L.s2_api
  local stats = L.s2_stats_fn
  if type(s2) ~= "table" or not api or not stats or
     type(s2.statsreset) ~= "function" then
    L.crit(probe, "P11", "legacy_m11s2_surface_behavior_immutable", false,
      "s2_api_missing")
    return
  end
  local raw, got = L.s2_raw_stats()
  local m11_before = raw_snap(L.legacy_stats_fn)
  local m12_before = L.entry_stats()
  local f = fresh_fn("p11_s2_strkey", SRC_S2)
  local l0 = raw_snap(stats)
  local o = call_optin(api, f)
  local t = { foo = 5, bar = 7 }
  local a, b, c = f(t, 2)
  local l1 = raw_snap(stats)
  local d = raw_delta(l1, l0)
  local accept_ok = o.is_identity and a == 5 and b == 7 and c == 9 and
                    t.foo == 7 and t.bar == 9 and d.complete and
                    (d.entry_compiled or 0) >= 1 and
                    (d.entry_executed or 0) >= 1 and
                    (d.entry_deopts or 0) == 0 and
                    (d.entry_guard_failures or 0) == 0 and
                    (d.entry_declined or 0) == 0 and
                    (d.entry_replays or 0) == 0
  -- M12-only allocation shape must reject under M11-S2.
  local fm = fresh_fn("p11_s2_reject_m12", SRC_M12)
  local lm0 = raw_snap(stats)
  local orm = call_optin(api, fm)
  local lm1 = raw_snap(stats)
  local drm = raw_delta(lm1, lm0)
  local tm = {}
  local u, k, v = fm(tm, 2)
  local reject_m12 = orm.reject and drm.complete and
                     (drm.entry_rejected or 0) >= 1 and
                     (drm.entry_compiled or 0) == 0 and
                     (drm.entry_executed or 0) == 0 and
                     (drm.entry_replays or 0) == 0 and
                     type(u) == "table" and u == k and tm.k == u and v == "v"
  local m11_after = raw_snap(L.legacy_stats_fn)
  local m12_after = L.entry_stats()
  local no_cross = raw_unchanged(m11_before, m11_after) and
                   (function()
                     local dd = L.stats_delta(m12_after, m12_before)
                     return dd.complete == true and dd.keys_exact == true and
                            L.entry_zero_all(dd)
                   end)()
  local keys_ok = got and keys_equal(raw, OLD_KEYS)
  local pass = keys_ok and accept_ok and reject_m12 and no_cross
  local sem_s = "keys=" .. tostring(keys_ok) .. "|accept=" .. tostring(accept_ok) ..
                "|rejm12=" .. tostring(reject_m12) .. "|nocross=" .. tostring(no_cross)
  L.sem(probe, "candonly_legacy_m11s2_immutable", sem_s)
  L.crit(probe, "P11", "legacy_m11s2_surface_behavior_immutable", pass,
    sem_s .. ";err=" .. L.enc(tostring(o.msg) .. "/" .. tostring(orm.msg)))
  L.crit(probe, "P10", "legacy_m11s2_rejects_m12_only_shape",
    reject_m12 and accept_ok, sem_s)
end)

-- P11/P10: S1<->S2 active conflict handling remains deterministic fail-closed
-- and preserves the active mode's marker/registry/blob/counters.
L.guard(probe, "legacy_s1_s2_conflicts", function()
  if L.is_oracle then return end
  if not (L.legacy_api and L.s2_api and L.legacy_stats_fn and L.s2_stats_fn and
          L.xi and type(L.xi.dump) == "function") then
    L.crit(probe, "P11", "legacy_s1_s2_conflict_directions_immutable", false,
      "api_missing")
    return
  end
  local function run_conflict(label, active_api, active_stats,
                              attempt_api, attempt_stats)
    local f = fresh_fn("p11_conflict_" .. label, SRC_NUM)
    local oa = call_optin(active_api, f)
    local t0 = { 1 }
    local r0 = L.pcall_capture(f, t0, 2)
    local blob0 = select(1, L.xi.dump(f))
    local a0 = raw_snap(active_stats)
    local p0 = raw_snap(attempt_stats)
    local c1 = call_optin(attempt_api, f)
    local c2 = call_optin(attempt_api, f)
    local a1 = raw_snap(active_stats)
    local p1 = raw_snap(attempt_stats)
    local t1 = { 1 }
    local r1 = L.pcall_capture(f, t1, 2)
    local a2 = raw_snap(active_stats)
    local blob1 = select(1, L.xi.dump(f))
    local id0 = raw_snap(active_stats)
    local ic = call_optin(active_api, f)
    local id1 = raw_snap(active_stats)
    local ad_conf = raw_delta(a1, a0)
    local active_conf_ok = true
    for k, v in pairs(ad_conf) do
      if k ~= "complete" and v ~= 0 then active_conf_ok = false; break end
    end
    local ad_run = raw_delta(a2, a1)
    local ap_delta = raw_delta(p1, p0)
    local attempt_rej_only = ap_delta.complete and
                             (ap_delta.entry_rejected or 0) >= 1 and
                             (ap_delta.entry_compiled or 0) == 0 and
                             (ap_delta.entry_executed or 0) == 0 and
                             (ap_delta.entry_deopts or 0) == 0 and
                             (ap_delta.entry_guard_failures or 0) == 0 and
                             (ap_delta.entry_declined or 0) == 0 and
                             (ap_delta.entry_replays or 0) == 0
    local active_still = oa.is_identity and r0:find("OK:", 1, true) ~= nil and
                         r1:find("OK:", 1, true) ~= nil and ad_run.complete and
                         (ad_run.entry_executed or 0) >= 1
    local deterministic = outcome_key(c1) == outcome_key(c2)
    local reject_ok = c1.reject and c2.reject and deterministic and
                      not c1.is_identity and not c2.is_identity
    local idem_ok = ic.is_identity and raw_unchanged(id0, id1)
    local blob_ok = type(blob0) == "string" and hdr_v4_flags_zero(blob0) and
                    blob0 == blob1
    return oa.is_identity and active_still and active_conf_ok and
           attempt_rej_only and reject_ok and idem_ok and blob_ok,
           outcome_key(c1), ad_conf, ap_delta
  end
  local ok1, out1 = run_conflict("s1_then_s2", L.legacy_api, L.legacy_stats_fn,
                                 L.s2_api, L.s2_stats_fn)
  local ok2, out2 = run_conflict("s2_then_s1", L.s2_api, L.s2_stats_fn,
                                 L.legacy_api, L.legacy_stats_fn)
  local sem_s = "s1then2=" .. tostring(ok1) .. "|s2then1=" .. tostring(ok2) ..
                "|out1=" .. L.enc(tostring(out1)) ..
                "|out2=" .. L.enc(tostring(out2))
  L.sem(probe, "candonly_legacy_s1_s2_conflicts", sem_s)
  L.crit(probe, "P11", "legacy_s1_s2_conflict_directions_immutable",
    ok1 and ok2, sem_s)
end)

-- P10/P11/P12: Plan 4.4 preload clears S1/S2 runtime markers and registries
-- with same-blob identity preserved, failed/fresh preload never activates;
-- re-opt-in works once/idempotent; other namespaces remain isolated.
L.guard(probe, "legacy_preload_plan44", function()
  if L.is_oracle then return end
  if not (L.legacy_api and L.s2_api and L.legacy_stats_fn and L.s2_stats_fn and
          L.entry_api and L.xi and type(L.xi.preload) == "function" and
          type(L.xi.dump) == "function") then
    L.crit(probe, "P10", "legacy_plan44_same_blob_preload_clears_modes", false,
      "api_missing")
    return
  end
  L.reset()
  local function clear_case(label, api, stats, src, runner_fn, expected)
    local f = fresh_fn("p11_clear_" .. label, src)
    local b0 = raw_snap(stats)
    local o = call_optin(api, f)
    local b1 = raw_snap(stats)
    local dc = raw_delta(b1, b0)
    local sem0 = runner_fn(f)
    local blob = select(1, L.xi.dump(f))
    local r0 = raw_snap(stats)
    local m0 = L.entry_stats()
    local okp, rp, perr = pcall(L.xi.preload, f, blob)
    local r1 = raw_snap(stats)
    local m1 = L.entry_stats()
    local sem1 = runner_fn(f)
    local r2 = raw_snap(stats)
    local m2 = L.entry_stats()
    local blob_after = select(1, L.xi.dump(f))
    local clear_d = raw_delta(r2, r1)
    local other_m12 = L.stats_delta(m2, m1)
    local clear_ok = okp and rp == true and
                     L.entry_zero_all(L.stats_delta(m1, m0)) and
                     clear_d.complete and raw_all_zero(clear_d) and
                     other_m12.complete == true and
                     other_m12.keys_exact == true and
                     L.entry_zero_all(other_m12) and blob_after == blob and
                     hdr_v4_flags_zero(blob) and sem0 == sem1 and
                     sem0:find(expected, 1, true) ~= nil
    local q0 = raw_snap(stats)
    local o_re = call_optin(api, f)
    local q1 = raw_snap(stats)
    local d_reopt = raw_delta(q1, q0)
    local qa = raw_snap(stats)
    local sem2 = runner_fn(f)
    local qb = raw_snap(stats)
    local d_run = raw_delta(qb, qa)
    local qc = raw_snap(stats)
    local o_idem = call_optin(api, f)
    local qd = raw_snap(stats)
    local d_idem = raw_delta(qd, qc)
    local reopt_ok = o_re.is_identity and d_reopt.complete and
                     (d_reopt.entry_compiled or 0) == 1 and
                     (d_reopt.entry_rejected or 0) == 0 and
                     (d_reopt.entry_executed or 0) == 0 and
                     (d_reopt.entry_replays or 0) == 0 and
                     d_run.complete and (d_run.entry_executed or 0) >= 1 and
                     (d_run.entry_replays or 0) == 0 and sem2 == sem0 and
                     o_idem.is_identity and d_idem.complete and
                     (d_idem.entry_compiled or 0) == 0 and
                     (d_idem.entry_rejected or 0) == 0 and
                     (d_idem.entry_executed or 0) == 0 and
                     (d_idem.entry_replays or 0) == 0
    return o.is_identity and dc.complete and (dc.entry_compiled or 0) >= 1 and
           clear_ok and reopt_ok,
           { sem0 = sem0, clear_ok = clear_ok, reopt_ok = reopt_ok,
             perr = tostring(perr or "") }
  end
  local function s1_runner(f)
    local t = { 1 }
    local r = L.pcall_capture(f, t, 2)
    return r .. "|t=" .. L.stable(t, {}, 0)
  end
  local function s2_runner(f)
    local t = { foo = 5, bar = 7 }
    local r = L.pcall_capture(f, t, 2)
    return r .. "|t=" .. L.stable(t, {}, 0)
  end
  local ok_s1, info_s1 = clear_case("s1", L.legacy_api, L.legacy_stats_fn,
    SRC_NUM, s1_runner, "OK:")
  local ok_s2, info_s2 = clear_case("s2", L.s2_api, L.s2_stats_fn,
    SRC_S2, s2_runner, "OK:")
  -- Fresh preload never activates any mode; then S1/S2 re-optin works.
  local ref = fresh_fn("p11_clear_ref", SRC_NUM)
  local blob = select(1, L.xi.dump(ref))
  local g = fresh_fn("p11_clear_fresh_g", SRC_NUM)
  local gd0 = string.dump(g)
  local l0 = raw_snap(L.legacy_stats_fn)
  local s0 = raw_snap(L.s2_stats_fn)
  local m0 = L.entry_stats()
  local okp, rp = pcall(L.xi.preload, g, blob)
  local l1 = raw_snap(L.legacy_stats_fn)
  local s1 = raw_snap(L.s2_stats_fn)
  local m1 = L.entry_stats()
  local gsem = L.pcall_capture(g, { 1 }, 2)
  local l2 = raw_snap(L.legacy_stats_fn)
  local s2 = raw_snap(L.s2_stats_fn)
  local m2 = L.entry_stats()
  local dl_pre = raw_delta(l1, l0)
  local ds_pre = raw_delta(s1, s0)
  local dm_pre = L.stats_delta(m1, m0)
  local dl_run = raw_delta(l2, l1)
  local ds_run = raw_delta(s2, s1)
  local dm_run = L.stats_delta(m2, m1)
  local fresh_no_entry = okp and rp == true and raw_all_zero(dl_pre) and
                         raw_all_zero(ds_pre) and
                         dm_pre.complete == true and L.entry_zero_all(dm_pre) and
                         raw_all_zero(dl_run) and raw_all_zero(ds_run) and
                         dm_run.complete == true and L.entry_zero_all(dm_run) and
                         string.dump(g) == gd0 and select(1, L.xi.dump(g)) == blob
  local gs0 = raw_snap(L.s2_stats_fn)
  local sog = call_optin(L.s2_api, g)
  local q0 = raw_snap(L.s2_stats_fn)
  local gsem2 = L.pcall_capture(g, { 1 }, 2)
  local q1 = raw_snap(L.s2_stats_fn)
  local ds_opt = raw_delta(q1, q0)
  local fresh_reopt = fresh_no_entry and sog.is_identity and
                      ds_opt.complete and (ds_opt.entry_executed or 0) >= 1 and
                      (ds_opt.entry_replays or 0) == 0 and gsem2 == gsem
  local pass = ok_s1 and ok_s2 and fresh_no_entry and fresh_reopt
  local sem_s = "s1=" .. tostring(ok_s1) .. "|s2=" .. tostring(ok_s2) ..
                "|fresh=" .. tostring(fresh_no_entry) ..
                "|freopt=" .. tostring(fresh_reopt) ..
                "|Takeaway=" .. tostring(info_s1.sem0) .. "/" .. tostring(info_s2.sem0)
  L.sem(probe, "candonly_legacy_plan44", sem_s)
  L.crit(probe, "P10", "legacy_plan44_same_blob_preload_clears_modes", pass,
    sem_s .. ";s1=" .. L.safe(tostring(info_s1.perr)) ..
    ";s2=" .. L.safe(tostring(info_s2.perr)))
  L.crit(probe, "P11", "legacy_preload_cycle_and_fresh_no_activation",
    pass and fresh_reopt,
    sem_s .. ";dl=" .. L.entry_fields(dl_pre) ..
    ";ds=" .. L.entry_fields(ds_pre))
end)

L.exit(probe)
