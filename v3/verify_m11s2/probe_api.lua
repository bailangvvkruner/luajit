-- Verifier-owned M11-S2 P1/P12 API identity, legacy immutability, cross-API
-- fail-closed coexistence, and default/-joff lane trust probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_api"
L.header(probe)

local SRC_ENDPOINT_S2 = [[
local function f(t, x)
  local a = x + 1
  local v = t.foo
  t.foo = v + a
  if x > 2 then return "hi", t.foo end
  return "lo", t.foo
end
return f
]]

local SRC_NUMERIC = [[
local function f(t, x)
  t[1] = t[1] + x
  return t[1], x + 1
end
return f
]]

local SRC_LEGACY_M2 = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, t[1]
end
return f
]]

local SRC_S2_ONLY_STRCONST = [[
local function f(t, x)
  local a = x + 1
  t.foo = t.foo + a
  return "s2const", t.foo
end
return f
]]

local function endpoint_runner(vals)
  local t1 = { foo = 10 }
  local a1, b1 = vals[1](t1, 1)
  local t2 = { foo = 20 }
  local a2, b2 = vals[1](t2, 3)
  return "a1=" .. tostring(a1) .. "|b1=" .. tostring(b1) ..
         "|t1=" .. L.stable(t1, {}, 0) ..
         "|a2=" .. tostring(a2) .. "|b2=" .. tostring(b2) ..
         "|t2=" .. L.stable(t2, {}, 0)
end

local function numeric_runner(vals)
  local t = { 10 }
  local a, b = vals[1](t, 2)
  local c, d = vals[1](t, 3)
  return tostring(a) .. "," .. tostring(b) .. "," .. tostring(c) .. "," ..
         tostring(d) .. "/" .. L.stable(t, {}, 0)
end

local function legacy_runner(vals)
  local t = { 0 }
  local a, b = vals[1](t, 15)
  local c, d = vals[1](t, 4)
  return tostring(a) .. "," .. tostring(b) .. "," .. tostring(c) .. "," ..
         tostring(d) .. "/" .. tostring(t[1])
end

-- P1: S2 opt-in API identity, Lua frame/dump stability, compile/run counters.
L.guard(probe, "entry_identity", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals, _o1, dmeta)
      local f = vals[1]
      meta.f = f
      local i0 = debug.getinfo(f, "S")
      meta.i0 = i0
      meta.dump0 = string.dump(f)
      local okc, res, cerr = L.compile_entry(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      L.record_compile(dmeta, f, okc, res, cerr)
      meta.i1 = debug.getinfo(f, "S")
      if okc then meta.dump1 = string.dump(f) else meta.dump1 = "" end
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p1_s2_endpoint", SRC_ENDPOINT_S2,
                                endpoint_runner, prepare)
  L.sem(probe, "s2_endpoint_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "P1", "entry_api_identity_compile", dm)
  local run_ok = L.crit_entry_run(probe, "P1", "entry_api_identity_run", dm, 2, false)
  local dump_ok = L.debug_stable(meta, dm)
  local no_wrapper = meta.okc == true and meta.res == meta.f and
                     meta.i0 and meta.i0.what == "Lua" and dump_ok
  local pass = no_wrapper and sem_ok and comp_ok and run_ok and
               dm.d_run.entry.replays == 0
  L.crit(probe, "P1", "entry_api_identity_no_wrapper", pass,
    "okc=" .. tostring(meta.okc) .. ";res_identity=" .. tostring(meta.res == meta.f) ..
    ";api=" .. tostring(L.entry_api_name) .. ";sem=" .. tostring(sem_ok) ..
    ";dump_stable=" .. tostring(dump_ok) ..
    ";replays=" .. tostring(dm.d_run.entry.replays) ..
    ";cerr=" .. tostring(meta.cerr))
  local comp0 = dm.d_run.entry.compiled == 0 and dm.d_run.entry.rejected == 0
  L.crit(probe, "P1", "entry_no_recompile_on_run",
    comp_ok and run_ok and comp0 and dm.d_run.entry.replays == 0,
    "comp0=" .. tostring(comp0) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.info(probe, "entry_identity_compile", L.fmt_entry(dm.d_compile.entry))
  L.info(probe, "entry_identity_run", L.fmt_entry(dm.d_run.entry))
  L.info(probe, "entry_identity_raw", L.fmt_raw_stats(dm.entry_run_snapshot.raw))
end)

-- P1: unattached plain control must not activate S2 entry implicitly.
L.guard(probe, "plain_control", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      meta.f = vals[1]
      meta.i0 = debug.getinfo(vals[1], "S")
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p1_plain_control", SRC_NUMERIC,
                                numeric_runner, prepare)
  L.sem(probe, "plain_control_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local no_entry = (dm.d_compile.entry.compiled or 0) == 0 and
                   (dm.d_run.entry.executed or 0) == 0 and
                   (dm.d_run.entry.compiled or 0) == 0 and
                   (dm.d_run.entry.replays or 0) == 0
  local pass = sem_ok and meta.i0 and meta.i0.what == "Lua" and no_entry
  L.crit(probe, "P1", "plain_control_no_implicit_entry", pass,
    "sem=" .. tostring(sem_ok) .. ";what=" .. tostring(meta.i0 and meta.i0.what) ..
    ";d_compile=" .. L.fmt_entry(dm.d_compile.entry) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.info(probe, "plain_control_tr", tostring(dm.tr_after))
end)

-- P12: legacy M2 wrapper remains intact and does not activate S2 entry.
L.guard(probe, "legacy_m2_api", function()
  local smeta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      smeta.f = f
      if L.xi and type(L.xi.compile) == "function" then
        local ok, w, err = pcall(L.xi.compile, f)
        smeta.ok = ok and type(w) == "function"
        smeta.wrap = w
        smeta.err = err
        if smeta.ok then return L.copy_vals_with(vals, 1, w) end
      else
        smeta.ok = false
        smeta.err = "xi.compile unavailable"
      end
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p12_legacy_m2", SRC_LEGACY_M2,
                                legacy_runner, prepare)
  L.sem(probe, "legacy_m2_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local wrapper_ok = smeta.ok == true and type(smeta.wrap) == "function"
  local no_s2 = (dm.d_run.entry.executed or 0) == 0 and
                (dm.d_run.entry.compiled or 0) == 0 and
                (dm.d_run.entry.replays or 0) == 0
  local pass = sem_ok and wrapper_ok and no_s2
  L.crit(probe, "P12", "legacy_m2_api_intact", pass,
    "sem=" .. tostring(sem_ok) .. ";wrapper=" .. tostring(wrapper_ok) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry) ..
    ";d_compile=" .. L.fmt_entry(dm.d_compile.entry) ..
    ";err=" .. tostring(smeta.err))
end)

-- P12/S13: immutable legacy xi.m11 M11-S1 surface and cross-API conflict
-- handling. Legacy counters are read separately and never merged into S2.
local function legacy_stats_snapshot()
  local raw = L.legacy_raw_stats()
  local out = {
    raw = raw, available = false,
    compiled = raw.entry_compiled or 0,
    rejected = raw.entry_rejected or 0,
    executed = raw.entry_executed or 0,
    deopts = raw.entry_deopts or 0,
    guard_failures = raw.entry_guard_failures or 0,
    replays = raw.entry_replays or 0,
    declined = raw.entry_declined or 0,
  }
  out.available = raw.entry_compiled ~= nil and raw.entry_executed ~= nil and
                  raw.entry_rejected ~= nil and raw.entry_replays ~= nil
  return out
end

local function legacy_delta(a, b)
  return {
    compiled = (a.compiled or 0) - (b.compiled or 0),
    rejected = (a.rejected or 0) - (b.rejected or 0),
    executed = (a.executed or 0) - (b.executed or 0),
    deopts = (a.deopts or 0) - (b.deopts or 0),
    guard_failures = (a.guard_failures or 0) - (b.guard_failures or 0),
    replays = (a.replays or 0) - (b.replays or 0),
    declined = (a.declined or 0) - (b.declined or 0),
  }
end

local function conflict_outcome(fn, f)
  local ok, res, err = pcall(fn, f)
  if not ok then
    return { category = "THREW", res_identity = false,
             msg = L.norm_addr(tostring(res)) }
  end
  if res == f then
    return { category = "IDENTITY", res_identity = true, msg = "" }
  end
  return {
    category = type(res) .. ":" .. tostring(res),
    res_identity = false,
    msg = L.norm_addr(tostring(err or "")),
  }
end

local function outcome_key(o)
  return o.category .. "|" .. o.msg
end

L.guard(probe, "legacy_m11_regression", function()
  if L.is_oracle then return end
  local present = L.xi and type(L.xi.m11) == "table" and
                  type(L.xi.m11.optin) == "function" and
                  type(L.xi.m11.stats) == "function" and
                  type(L.xi.m11.statsreset) == "function"
  L.crit(probe, "P12", "legacy_m11_namespace_immutable",
    present and L.legacy_api_name == "xi.m11.optin",
    "present=" .. tostring(present) .. ";legacy_api=" .. tostring(L.legacy_api_name))
  if not present then return end

  local before = legacy_stats_snapshot()
  local vals = L.fresh(probe, "p12_legacy_numeric", SRC_NUMERIC)
  local f = vals[1]
  local okc, res, cerr = L.compile_entry(f)
  local s2_conflict_on_plain = okc and res == f
  local t = { 10 }
  local a, b = f(t, 2)
  local after_compile = legacy_stats_snapshot()
  -- This call above was via S2 if accepted; use a fresh function for legacy.
  local vals2 = L.fresh(probe, "p12_legacy_numeric2", SRC_NUMERIC)
  local g = vals2[1]
  local lok, lres, lerr = pcall(L.xi.m11.optin, g)
  local legacy_ident = lok and lres == g
  local t2 = { 10 }
  local ga, gb = g(t2, 2)
  local after_run = legacy_stats_snapshot()
  local d_compile = legacy_delta(after_run, before)
  local d_run = legacy_delta(legacy_stats_snapshot(), after_compile)
  local legacy_pass = legacy_ident and ga == 12 and gb == 3 and t2[1] == 12 and
                      after_run.available and
                      (after_run.executed - before.executed) >= 1 and
                      (after_run.compiled - before.compiled) >= 1 and
                      after_run.replays == before.replays and
                      (after_run.replays or 0) == 0
  L.crit(probe, "P12", "legacy_m11_optin_numeric_intact", legacy_pass,
    "ident=" .. tostring(legacy_ident) .. ";sem=" .. tostring(ga) .. "," ..
    tostring(gb) .. "/" .. L.stable(t2, {}, 0) ..
    ";legacy_avail=" .. tostring(after_run.available) ..
    ";d_compile=" .. L.entry_fields(d_compile) ..
    ";d_run=" .. L.entry_fields(d_run) .. ";err=" .. tostring(lerr))

  -- Legacy optin must still reject an S2-only shape as M11-S1.
  local vals3 = L.fresh(probe, "p12_legacy_s2_only_reject", SRC_S2_ONLY_STRCONST)
  local h = vals3[1]
  local l0 = legacy_stats_snapshot()
  local rok, rres, rerr = pcall(L.xi.m11.optin, h)
  local l1 = legacy_stats_snapshot()
  local rejected = rok and rres == nil and L.is_reject_error(rerr) and
                   (l1.rejected - l0.rejected) >= 1 and
                   (l1.compiled - l0.compiled) == 0 and
                   (l1.executed - l0.executed) == 0 and
                   (l1.replays - l0.replays) == 0
  L.crit(probe, "P12", "legacy_m11_rejects_s2_only_shape", rejected,
    "ok=" .. tostring(rok) .. ";res=" .. tostring(rres) ..
    ";err=" .. tostring(rerr) ..
    ";d_rej=" .. tostring(l1.rejected - l0.rejected) ..
    ";d_comp=" .. tostring(l1.compiled - l0.compiled) ..
    ";d_exec=" .. tostring(l1.executed - l0.executed))
  L.info(probe, "legacy_numeric_s2_conflict_probe",
    "s2_accepts_numeric=" .. tostring(s2_conflict_on_plain))
end)

-- P12/S13: distinct marker/registry cross-API coexistence fail-closed.
L.guard(probe, "cross_api_coexistence", function()
  if L.is_oracle then return end
  if not (L.xi and type(L.xi.m11) == "table" and
          type(L.xi.m11.optin) == "function" and
          type(L.xi.m11.stats) == "function" and
          L.entry_api and L.legacy_api) then
    L.crit(probe, "P12", "cross_api_s2_then_legacy_reject_preserves_s2", false,
      "required_api_missing")
    L.crit(probe, "P12", "cross_api_legacy_then_s2_reject_preserves_s1", false,
      "required_api_missing")
    return
  end
  local function call_s2(f, t, x)
    local e0 = L.entry_stats()
    local ok, a, b = pcall(f, t, x)
    local e1 = L.entry_stats()
    return ok, a, b, (e1.executed - e0.executed),
           (e1.deopts - e0.deopts), (e1.replays - e0.replays)
  end
  local function call_s1(f, t, x)
    local e0 = legacy_stats_snapshot()
    local ok, a, b = pcall(f, t, x)
    local e1 = legacy_stats_snapshot()
    return ok, a, b, (e1.executed - e0.executed),
           (e1.deopts - e0.deopts), (e1.replays - e0.replays)
  end
  -- S2 marker then legacy optin must fail closed deterministically and leave
  -- the S2 marker executing.
  local v1 = L.fresh(probe, "p12_cross_s2_first", SRC_NUMERIC)
  local f1 = v1[1]
  local c0 = L.entry_stats()
  local okc1, res1, cerr1 = L.compile_entry(f1)
  local dcomp_s2 = L.stats_delta(L.entry_stats(), c0)
  local ts2a = { 10 }
  local ok_a, ra, rb, ex_a, de_a, rp_a = call_s2(f1, ts2a, 2)
  local conflict1 = conflict_outcome(L.legacy_api, f1)
  local conflict2 = conflict_outcome(L.legacy_api, f1)
  local deterministic1 = outcome_key(conflict1) == outcome_key(conflict2)
  local ts2b = { 10 }
  local s0 = L.entry_stats()
  local ok_b, rc, rd = pcall(f1, ts2b, 2)
  local d_after_conflict = L.stats_delta(L.entry_stats(), s0)
  local c1 = L.entry_stats()
  local okc_idem, res_idem = pcall(L.entry_api, f1)
  local d_idem = L.stats_delta(L.entry_stats(), c1)
  local s2_still = ok_a and ra == 12 and rb == 3 and ts2a[1] == 12 and
                   ex_a >= 1 and de_a == 0 and rp_a == 0 and
                   ok_b and rc == 12 and rd == 3 and ts2b[1] == 12 and
                   d_after_conflict.executed >= 1 and
                   d_after_conflict.deopts == 0 and d_after_conflict.replays == 0
  local legacy_reject_ok = not conflict1.res_identity and
                           conflict1.category ~= "IDENTITY" and
                           conflict1.msg ~= "" and deterministic1
  local idem_ok = okc_idem and res_idem == f1 and
                  (d_idem.compiled or 0) == 0 and (d_idem.rejected or 0) == 0 and
                  (d_idem.replays or 0) == 0
  local pass1 = okc1 and res1 == f1 and s2_still and legacy_reject_ok and idem_ok
  L.crit(probe, "P12", "cross_api_s2_then_legacy_reject_preserves_s2", pass1,
    "s2_compile=" .. tostring(okc1) .. ";s2_still=" .. tostring(s2_still) ..
    ";legacy_conflict=" .. outcome_key(conflict1) ..
    ";deterministic=" .. tostring(deterministic1) ..
    ";idem=" .. tostring(idem_ok) ..
    ";dcomp=" .. L.entry_fields(dcomp_s2) ..
    ";d_after=" .. L.entry_fields(d_after_conflict) ..
    ";d_idem=" .. L.entry_fields(d_idem) ..
    ";s2cerr=" .. tostring(cerr1))

  -- Legacy S1 marker then S2 optin must fail closed deterministically and
  -- leave the legacy marker executing.
  local v2 = L.fresh(probe, "p12_cross_s1_first", SRC_NUMERIC)
  local f2 = v2[1]
  local l0 = legacy_stats_snapshot()
  local lok1, lres1, lerr1 = pcall(L.legacy_api, f2)
  local l1 = legacy_stats_snapshot()
  local dcomp_s1 = legacy_delta(l1, l0)
  local ts1a = { 10 }
  local ok_c, ca, cb, ex_c, de_c, rp_c = call_s1(f2, ts1a, 2)
  local c2 = L.entry_stats()
  local conflict3 = conflict_outcome(L.entry_api, f2)
  local conflict4 = conflict_outcome(L.entry_api, f2)
  local d_conflict_s2 = L.stats_delta(L.entry_stats(), c2)
  local deterministic2 = outcome_key(conflict3) == outcome_key(conflict4)
  local ts1b = { 10 }
  local ok_d, da, db, ex_d, de_d, rp_d = call_s1(f2, ts1b, 2)
  local l2 = legacy_stats_snapshot()
  local lok_idem, lres_idem = pcall(L.legacy_api, f2)
  local l3 = legacy_stats_snapshot()
  local d_idem_s1 = legacy_delta(l3, l2)
  local s1_still = lok1 and lres1 == f2 and ok_c and ca == 12 and cb == 3 and
                   ts1a[1] == 12 and ex_c >= 1 and de_c == 0 and rp_c == 0 and
                   ok_d and da == 12 and db == 3 and ts1b[1] == 12 and
                   ex_d >= 1 and de_d == 0 and rp_d == 0
  local s2_reject_ok = not conflict3.res_identity and
                       conflict3.category ~= "IDENTITY" and
                       conflict3.msg ~= "" and deterministic2
  local legacy_still_ok = lok_idem and lres_idem == f2 and
                          (d_idem_s1.compiled or 0) == 0 and
                          (d_idem_s1.rejected or 0) == 0 and
                          (d_idem_s1.replays or 0) == 0
  local pass2 = s1_still and s2_reject_ok and legacy_still_ok and
                (d_conflict_s2.compiled or 0) == 0 and
                (d_conflict_s2.executed or 0) == 0 and
                (d_conflict_s2.replays or 0) == 0
  L.crit(probe, "P12", "cross_api_legacy_then_s2_reject_preserves_s1", pass2,
    "s1_compile=" .. tostring(lok1) .. ";lres_id=" .. tostring(lres1 == f2) ..
    ";s1_still=" .. tostring(s1_still) ..
    ";s2_conflict=" .. outcome_key(conflict3) ..
    ";deterministic=" .. tostring(deterministic2) ..
    ";legacy_idem=" .. tostring(legacy_still_ok) ..
    ";dcomp_s1=" .. L.entry_fields(dcomp_s1) ..
    ";d_conflict_s2=" .. L.entry_fields(d_conflict_s2) ..
    ";d_idem_s1=" .. L.entry_fields(d_idem_s1) ..
    ";s1cerr=" .. tostring(lerr1))
  L.info(probe, "cross_api_outcomes",
    "s2_then_legacy=" .. outcome_key(conflict1) ..
    ";legacy_then_s2=" .. outcome_key(conflict3))
end)

L.guard(probe, "verify_selftest", function()
  if L.is_oracle then return end
  if L.xi and type(L.xi._verify_selftest) == "function" then
    local ok, v = pcall(L.xi._verify_selftest)
    L.crit(probe, "P12", "verify_selftest_unchanged",
      ok and v == true, "ok=" .. tostring(ok) .. ";val=" .. tostring(v))
  else
    L.crit(probe, "P12", "verify_selftest_unchanged", false, "selftest_api_missing")
  end
end)

L.guard(probe, "lane_state", function()
  local o1, o2, dm = L.dual_run(probe, "p12_lane_state", SRC_NUMERIC,
                                numeric_runner, nil)
  L.sem(probe, "lane_state_snapshot", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local api_ok = L.entry_api_name == "xi.m11s2.optin" and
                 L.stats_source == "xi.m11s2.stats"
  local jit_ok = (L.is_joff and not L.jit_initial_on) or
                 (L.is_default and L.jit_initial_on)
  L.crit(probe, "P12", "default_joff_state_parity",
    sem_ok and api_ok and jit_ok and dm.d_run.entry.replays == 0,
    "sem=" .. tostring(sem_ok) .. ";api_ok=" .. tostring(api_ok) ..
    ";jit_ok=" .. tostring(jit_ok) .. ";lane=" .. L.lane ..
    ";is_joff=" .. tostring(L.is_joff) ..
    ";jit_initial_on=" .. tostring(L.jit_initial_on) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry))
end)

L.finish(probe)
