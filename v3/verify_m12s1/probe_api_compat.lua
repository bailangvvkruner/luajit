-- Verifier-owned M12-S1 P10 mode/API/legacy/preload compatibility probe (API
-- surface, identity/idempotence, rejection shape, legacy immutable surfaces,
-- cross-mode active-marker conflicts fail-closed in every direction, no
-- marker/registry mutation, legacy APIs do not accept M12-only allocation
-- shapes, and default/-joff lane state parity).
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_api_compat"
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
  return a, t.foo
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

local M2_KEYS = {
  "compiled", "rejected", "fallbacks", "executed", "xi_insns", "reused",
  "midfallbacks", "deopts",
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

local function hdr_flags_zero(blob)
  if type(blob) ~= "string" or #blob < 48 then return false end
  local b1, b2, b3, b4 = blob:byte(37, 40)
  return blob:sub(1, 4) == "XIB1" and
         b1 == 0 and b2 == 0 and b3 == 0 and b4 == 0
end

-- P10/P11: distinct namespace surfaces and unchanged legacy stats shapes.
L.guard(probe, "namespace_surface", function()
  if L.is_oracle then return end
  local xi = L.xi
  local m12 = xi and xi.m12s1
  local s2 = xi and xi.m11s2
  local m11 = xi and xi.m11
  local ns_ok = type(xi) == "table" and type(m12) == "table" and
                type(s2) == "table" and type(m11) == "table" and
                m12 ~= s2 and m12 ~= m11 and s2 ~= m11 and
                type(m12.optin) == "function" and
                type(m12.stats) == "function" and
                type(m12.statsreset) == "function" and
                L.entry_api_name == "xi.m12s1.optin" and
                L.stats_source == "xi.m12s1.stats" and
                L.legacy_api_name == "xi.m11.optin" and
                L.s2_api_name == "xi.m11s2.optin" and
                type(xi.compile) == "function" and
                type(xi.dump) == "function" and
                type(xi.preload) == "function" and
                type(xi.stats) == "function" and
                type(xi.statsreset) == "function"
  local raw, got = L.raw_stats()
  local m12_keys_ok = got and L.canonical_keys_exact(raw)
  local m12_types_ok = got
  if got then
    for k, v in pairs(raw) do
      if type(k) ~= "string" or type(v) ~= "number" or
         v < 0 or v ~= math.floor(v) or
         v == math.huge or v ~= v then
        m12_types_ok = false
      end
    end
  else
    m12_types_ok = false
  end
  local lraw, lgot = L.legacy_raw_stats()
  local sraw, sgot = L.s2_raw_stats()
  local old_l_ok = lgot and keys_equal(lraw, OLD_KEYS)
  local old_s_ok = sgot and keys_equal(sraw, OLD_KEYS)
  local m2raw, m2got = L.read_raw_stats(xi.stats)
  local m2_ok = m2got and keys_equal(m2raw, M2_KEYS)
  local selftest_ok, selftest_val = false, nil
  if type(xi._verify_selftest) == "function" then
    selftest_ok, selftest_val = pcall(xi._verify_selftest)
  end
  local pass = ns_ok and m12_keys_ok and m12_types_ok and old_l_ok and
               old_s_ok and m2_ok and selftest_ok and selftest_val == true
  local sem_s = "ns=" .. tostring(ns_ok) ..
                "|m12keys=" .. tostring(m12_keys_ok) ..
                "|m12types=" .. tostring(m12_types_ok) ..
                "|m11keys=" .. tostring(old_l_ok) ..
                "|s2keys=" .. tostring(old_s_ok) ..
                "|m2keys=" .. tostring(m2_ok) ..
                "|selftest=" .. tostring(selftest_ok and selftest_val == true)
  L.sem(probe, "candonly_api_surface", sem_s)
  L.crit(probe, "P10", "m12s1_distinct_namespace_and_legacy_shapes", pass,
    sem_s .. "|m12raw=" .. L.enc(L.raw_keys_string(raw)))
  L.crit(probe, "P11", "legacy_m11_s2_m2_stats_immutable_keys",
    old_l_ok and old_s_ok and m2_ok and selftest_ok and selftest_val == true,
    "m11=" .. tostring(old_l_ok) .. ";s2=" .. tostring(old_s_ok) ..
    ";m2=" .. tostring(m2_ok) .. ";selftest=" .. tostring(selftest_ok) ..
    "/" .. tostring(selftest_val))
end)

-- P10: non-function / non-Lua rejection shape and rejected counter only.
L.guard(probe, "non_function_reject_shape", function()
  if L.is_oracle then return end
  if not L.entry_api then
    L.crit(probe, "P10", "m12s1_rejection_shape_non_function_non_lua",
      false, "entry_api_missing")
    return
  end
  local c0 = L.entry_stats()
  local o1 = call_optin(L.entry_api, 42)
  local o2 = call_optin(L.entry_api, io.stdout)
  local o3 = call_optin(L.entry_api, nil)
  local c1 = L.entry_stats()
  local d = L.stats_delta(c1, c0)
  local all_rej = o1.reject and o2.reject and o3.reject
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.rejected == 3 and d.compiled == 0 and
                   d.executed == 0 and d.deopts == 0 and
                   d.guard_failures == 0 and d.declined == 0 and
                   d.postcommit_deopts == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.replays == 0
  local sem_s = "all_rej=" .. tostring(all_rej) ..
                "|o1=" .. outcome_key(o1) .. "|o2=" .. outcome_key(o2) ..
                "|o3=" .. outcome_key(o3)
  L.sem(probe, "candonly_apicompat_reject_shape", sem_s)
  L.crit(probe, "P10", "m12s1_rejection_shape_non_function_non_lua",
    all_rej and stats_ok,
    sem_s .. ";d=" .. L.fmt_entry(d))
end)

-- P10/P12: opt-in identity, idempotence, Lua frame/dump stability, exact
-- compile/run counters and TNEW allocation/store commit accounting.
L.guard(probe, "optin_identity_idempotence", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals, _o1, dmeta)
      local f = vals[1]
      meta.f = f
      meta.i0 = debug.getinfo(f, "S")
      meta.dump0 = string.dump(f)
      local c0 = L.entry_stats()
      local okc, res, cerr = L.compile_entry(f)
      local c1 = L.entry_stats()
      local ok2, res2, cerr2 = L.compile_entry(f)
      local c2 = L.entry_stats()
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      meta.ok2 = ok2; meta.res2 = res2; meta.cerr2 = cerr2
      meta.d_compile = L.stats_delta(c1, c0)
      meta.d_idem = L.stats_delta(c2, c1)
      L.record_compile(dmeta, f, okc, res, cerr)
      meta.i1 = debug.getinfo(f, "S")
      meta.dump1 = string.dump(f)
      return nil
    end
  end
  local function runner(vals)
    local f = vals[1]
    local t1, t2 = {}, {}
    local a1, b1, c1 = f(t1, 3)
    local a2, b2, c2 = f(t2, 5)
    local alias1 = a1 == b1 and t1.k == a1
    local alias2 = a2 == b2 and t2.k == a2
    local val1 = t1[13] == "v" and t1.k[1] == 3 and t1.k[2] == 4 and
                 t1.k ~= t2.k
    local val2 = t2[15] == "v" and t2.k[1] == 5 and t2.k[2] == 6
    return "alias=" .. tostring(alias1) .. "/" .. tostring(alias2) ..
           "|val=" .. tostring(val1) .. "/" .. tostring(val2) ..
           "|t1=" .. L.stable(t1, {}, 0) .. "|t2=" .. L.stable(t2, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "p10_m12_identity", SRC_M12,
                                runner, prepare)
  L.sem(probe, "api_m12_identity_state", o2)
  if L.is_oracle then return end
  local dcomp = meta.d_compile or {}
  local didem = meta.d_idem or {}
  local drun = dm.d_run.entry or {}
  local ident_ok = meta.okc == true and meta.res == meta.f and
                   meta.ok2 == true and meta.res2 == meta.f
  local idem_ok = didem.complete == true and didem.keys_exact == true and
                  didem.compiled == 0 and didem.rejected == 0 and
                  didem.executed == 0 and didem.deopts == 0 and
                  didem.guard_failures == 0 and didem.declined == 0 and
                  didem.postcommit_deopts == 0 and didem.alloc_commits == 0 and
                  didem.store_commits == 0 and didem.replays == 0
  local comp_ok = dcomp.complete == true and dcomp.keys_exact == true and
                  dcomp.compiled == 1 and dcomp.rejected == 0 and
                  dcomp.executed == 0 and dcomp.deopts == 0 and
                  dcomp.guard_failures == 0 and dcomp.declined == 0 and
                  dcomp.postcommit_deopts == 0 and dcomp.alloc_commits == 0 and
                  dcomp.store_commits == 0 and dcomp.replays == 0
  local run_ok = drun.complete == true and drun.keys_exact == true and
                 drun.executed == 2 and drun.deopts == 0 and
                 drun.guard_failures == 0 and drun.declined == 0 and
                 drun.postcommit_deopts == 0 and drun.alloc_commits == 2 and
                 drun.store_commits == 8 and drun.replays == 0 and
                 drun.compiled == 0 and drun.rejected == 0
  local no_wrapper = meta.i0 and meta.i1 and meta.i0.what == "Lua" and
                     meta.i1.what == "Lua" and
                     meta.dump0 == meta.dump1 and
                     L.debug_stable(meta, dm)
  local inv_ok = o2:find("alias=true/true|val=true/true|", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P10", "m12_optin_compile_identity", dm)
  local rcrit = L.crit_entry_run(probe, "P10", "m12_optin_run_counts", dm, 2, false)
  local pass = (o1 == o2) and inv_ok and ident_ok and idem_ok and comp_ok and
               run_ok and no_wrapper and ccrit and rcrit
  local sem_s = "ident=" .. tostring(ident_ok) .. "|idem=" .. tostring(idem_ok) ..
                "|comp=" .. tostring(comp_ok) .. "|run=" .. tostring(run_ok) ..
                "|wrap=" .. tostring(no_wrapper) .. "|inv=" .. tostring(inv_ok) ..
                "|sem=" .. tostring(o1 == o2)
  L.sem(probe, "candonly_apicompat_optin_identity", sem_s)
  L.crit(probe, "P10", "m12s1_optin_identity_idempotence_exact_counts", pass,
    sem_s .. ";d_comp=" .. L.fmt_entry(dcomp) ..
    ";d_idem=" .. L.fmt_entry(didem) .. ";d_run=" .. L.fmt_entry(drun) ..
    ";cerr=" .. tostring(meta.cerr or "") .. "/" .. tostring(meta.cerr2 or ""))
end)

-- P10: plain control function must not activate M12 entry implicitly.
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
  local function runner(vals)
    local f = vals[1]
    local t = {}
    local a, b, c = f(t, 2)
    return "r=" .. L.pack_str(L.pack(a, b, c), 1) ..
           "|t=" .. L.stable(t, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "p10_plain_control", SRC_M12,
                                runner, prepare)
  L.sem(probe, "api_plain_control_state", o2)
  if L.is_oracle then return end
  local dcomp = dm.d_compile.entry or {}
  local drun = dm.d_run.entry or {}
  local no_entry = dcomp.complete == true and dcomp.keys_exact == true and
                   L.entry_zero_all(dcomp) and
                   drun.complete == true and drun.keys_exact == true and
                   L.entry_zero_all(drun)
  local pass = (o1 == o2) and no_entry and meta.i0 and meta.i0.what == "Lua"
  L.sem(probe, "candonly_apicompat_plain_control",
    "no_entry=" .. tostring(no_entry) .. "|sem=" .. tostring(o1 == o2))
  L.crit(probe, "P10", "plain_control_no_implicit_entry", pass,
    "sem=" .. tostring(o1 == o2) .. ";no_entry=" .. tostring(no_entry) ..
    ";what=" .. tostring(meta.i0 and meta.i0.what))
end)

-- P10/P11: legacy M11-S1, M11-S2, and M2 wrapper remain operational and do
-- not accept M12-only allocation shapes or share M12 counters.
L.guard(probe, "legacy_surfaces_immutable", function()
  if L.is_oracle then return end
  local xi = L.xi
  if not (L.legacy_api and L.s2_api and xi and type(xi.compile) == "function") then
    L.crit(probe, "P11", "legacy_m11_m11s2_m2_optin_behaviors_unchanged",
      false, "legacy_api_missing")
    L.crit(probe, "P10", "legacy_apis_do_not_accept_m12_only_shape",
      false, "legacy_api_missing")
    return
  end
  local m12_zero_ok = true
  local m12_before_legacy = L.entry_stats()
  -- M11-S1 numeric existing-slot opt-in.
  local f1 = fresh_fn("p10_legacy_m11", SRC_NUM)
  local l0 = raw_snap(L.legacy_stats_fn)
  local o_l = call_optin(L.legacy_api, f1)
  local t1 = { 10 }
  local a1, b1 = f1(t1, 3)
  local l1 = raw_snap(L.legacy_stats_fn)
  local dl = raw_delta(l1, l0)
  local m11_ok = o_l.is_identity and a1 == 6 and b1 == 13 and t1[1] == 13 and
                 dl.complete and (dl.entry_compiled or 0) >= 1 and
                 (dl.entry_executed or 0) >= 1 and
                 (dl.entry_replays or 0) == 0
  -- M11-S2 string-key opt-in.
  local f2 = fresh_fn("p10_legacy_s2", SRC_S2)
  local s0 = raw_snap(L.s2_stats_fn)
  local o_s = call_optin(L.s2_api, f2)
  local t2 = { foo = 5 }
  local a2, b2 = f2(t2, 2)
  local s1 = raw_snap(L.s2_stats_fn)
  local ds = raw_delta(s1, s0)
  local s2_ok = o_s.is_identity and a2 == 5 and b2 == 7 and t2.foo == 7 and
                ds.complete and (ds.entry_compiled or 0) >= 1 and
                (ds.entry_executed or 0) >= 1 and
                (ds.entry_replays or 0) == 0
  -- M2 legacy xi.compile wrapper.
  local f3 = fresh_fn("p10_legacy_m2", SRC_NUM)
  local m20 = raw_snap(xi.stats)
  local okw, wrap, werr = pcall(xi.compile, f3)
  local wrap_ok = okw and type(wrap) == "function"
  local t3 = { 10 }
  local a3, b3 = 0, 0
  if wrap_ok then a3, b3 = wrap(t3, 2) end
  local m21 = raw_snap(xi.stats)
  local dm2 = raw_delta(m21, m20)
  local m2_ok = wrap_ok and wrap ~= f3 and a3 == 3 and b3 == 12 and
                t3[1] == 12 and dm2.complete and
                ((dm2.executed or 0) + (dm2.fallbacks or 0)) >= 1 and
                (dm2.compiled or 0) >= 1
  -- Legacy APIs reject M12-only allocation shape; direct call works.
  local repeatt = fresh_fn("p10_legacy_reject_tnew_m11", SRC_M12)
  local l2 = raw_snap(L.legacy_stats_fn)
  local ro1 = call_optin(L.legacy_api, repeatt)
  local l3 = raw_snap(L.legacy_stats_fn)
  local drl = raw_delta(l3, l2)
  local t4 = {}
  local u4, k4, v4 = repeatt(t4, 1)
  local tnew_m11_ok = ro1.reject and drl.complete and
                      (drl.entry_rejected or 0) >= 1 and
                      (drl.entry_compiled or 0) == 0 and
                      (drl.entry_executed or 0) == 0 and
                      (drl.entry_replays or 0) == 0 and
                      type(u4) == "table" and u4 == k4 and
                      t4.k == u4 and v4 == "v"
  local repeat2 = fresh_fn("p10_legacy_reject_tnew_s2", SRC_M12)
  local s2b = raw_snap(L.s2_stats_fn)
  local ro2 = call_optin(L.s2_api, repeat2)
  local s2c = raw_snap(L.s2_stats_fn)
  local drs = raw_delta(s2c, s2b)
  local t5 = {}
  local u5, k5, v5 = repeat2(t5, 2)
  local tnew_s2_ok = ro2.reject and drs.complete and
                     (drs.entry_rejected or 0) >= 1 and
                     (drs.entry_compiled or 0) == 0 and
                     (drs.entry_executed or 0) == 0 and
                     (drs.entry_replays or 0) == 0 and
                     type(u5) == "table" and u5 == k5 and
                     t5.k == u5 and v5 == "v"
  local m12_after = L.entry_stats()
  local dm12 = L.stats_delta(m12_after, m12_before_legacy)
  local m12_untouched = dm12.complete == true and dm12.keys_exact == true and
                        L.entry_zero_all(dm12)
  local lraw, lgot = L.legacy_raw_stats()
  local sraw, sgot = L.s2_raw_stats()
  local keys_still_old = lgot and sgot and keys_equal(lraw, OLD_KEYS) and
                         keys_equal(sraw, OLD_KEYS)
  local pass = m11_ok and s2_ok and m2_ok and tnew_m11_ok and tnew_s2_ok and
               m12_untouched and keys_still_old
  local sem_s = "m11=" .. tostring(m11_ok) .. "|s2=" .. tostring(s2_ok) ..
                "|m2=" .. tostring(m2_ok) .. "|tnew_m11=" .. tostring(tnew_m11_ok) ..
                "|tnew_s2=" .. tostring(tnew_s2_ok) ..
                "|m12_untouched=" .. tostring(m12_untouched) ..
                "|keys=" .. tostring(keys_still_old)
  L.sem(probe, "candonly_apicompat_legacy_surfaces", sem_s)
  L.crit(probe, "P11", "legacy_m11_m11s2_m2_optin_behaviors_unchanged",
    m11_ok and s2_ok and m2_ok and keys_still_old,
    sem_s .. ";m11err=" .. tostring(o_l.msg) .. ";s2err=" .. tostring(o_s.msg) ..
    ";m2err=" .. tostring(werr))
  L.crit(probe, "P10", "legacy_apis_do_not_accept_m12_only_shape",
    tnew_m11_ok and tnew_s2_ok and m12_untouched,
    sem_s .. ";m11rej=" .. outcome_key(ro1) .. ";s2rej=" .. outcome_key(ro2) ..
    ";m12d=" .. L.fmt_entry(dm12))
end)

L.guard(probe, "cross_mode_conflicts", function()
  if L.is_oracle then return end
  local xi = L.xi
  if not (L.entry_api and L.legacy_api and L.s2_api and xi and
          type(xi.dump) == "function") then
    L.crit(probe, "P10", "cross_mode_conflict_m12_then_m11_preserves_m12",
      false, "required_api_missing")
    L.crit(probe, "P10", "cross_mode_conflict_m11_then_m12_preserves_m11",
      false, "required_api_missing")
    L.crit(probe, "P10", "cross_mode_conflict_m12_then_m11s2_preserves_m12",
      false, "required_api_missing")
    L.crit(probe, "P10", "cross_mode_conflict_m11s2_then_m12_preserves_m11s2",
      false, "required_api_missing")
    return
  end

  local function run_dir(label, active_name, active_api, active_stats_fn,
                         attempt_api, attempt_stats_fn, src)
    local f = fresh_fn("p10_conflict_" .. label, src)
    local ab0 = raw_snap(active_stats_fn)
    local oa = call_optin(active_api, f)
    local ab1 = raw_snap(active_stats_fn)
    local da_comp = raw_delta(ab1, ab0)
    local function mk_t()
      if src == SRC_NUM then return { 1 } end
      return { foo = 5 }
    end
    local t0 = mk_t()
    local r0 = L.pcall_capture(f, t0, 2)
    local blob0 = select(1, xi.dump(f))
    local a0 = raw_snap(active_stats_fn)
    local c1 = call_optin(attempt_api, f)
    local c2 = call_optin(attempt_api, f)
    local a1 = raw_snap(active_stats_fn)
    local t1 = mk_t()
    local r1 = L.pcall_capture(f, t1, 2)
    local a2 = raw_snap(active_stats_fn)
    local blob1 = select(1, xi.dump(f))
    -- active namespace still executes after conflict
    local da_after = raw_delta(a2, a1)
    local act_stat_ok = true
    local active_fail_key = nil
    local act_delta_conflict = raw_delta(a1, a0)
    for k, v in pairs(act_delta_conflict) do
      if k ~= "complete" and v ~= 0 then
        act_stat_ok = false; active_fail_key = k; break
      end
    end
    local active_exec_key = active_name == "m12" and "entry_executed" or
                            "entry_executed"
    local active_still = oa.is_identity and da_comp.complete and
                         (da_comp.entry_compiled or 0) >= 1 and
                         r0 ~= nil and r0:find("OK:", 1, true) ~= nil and
                         r1 ~= nil and r1:find("OK:", 1, true) ~= nil and
                         da_after.complete and
                         (da_after[active_exec_key] or 0) >= 1
    -- Idempotence of active mode while active: same identity and no active
    -- counter movement (marker/registry intact).
    local id0 = raw_snap(active_stats_fn)
    local ic = call_optin(active_api, f)
    local id1 = raw_snap(active_stats_fn)
    local idem_ok = ic.is_identity and raw_unchanged(id0, id1)
    local deterministic = outcome_key(c1) == outcome_key(c2)
    local reject_ok = c1.reject and c2.reject and deterministic and
                      not c1.is_identity and not c2.is_identity
    local blob_ok = type(blob0) == "string" and blob0 ~= "" and
                    blob0 == blob1 and hdr_flags_zero(blob0)
    local pass = oa.is_identity and active_still and act_stat_ok and
                 reject_ok and idem_ok and blob_ok
    return {
      pass = pass, label = label, oa = oa, c1 = c1, c2 = c2,
      active_still = active_still, act_stat_ok = act_stat_ok,
      active_fail_key = active_fail_key, reject_ok = reject_ok,
      idem_ok = idem_ok, blob_ok = blob_ok, r0 = r0, r1 = r1,
      act_delta_conflict = act_delta_conflict,
    }
  end

  -- M12 active then M11-S1 attempt.
  local d1 = run_dir("m12_then_m11", "m12", L.entry_api, L.stats_fn,
                     L.legacy_api, L.legacy_stats_fn, SRC_NUM)
  -- M11-S1 active then M12 attempt.
  local d2 = run_dir("m11_then_m12", "m11", L.legacy_api, L.legacy_stats_fn,
                     L.entry_api, L.stats_fn, SRC_NUM)
  -- M12 active then M11-S2 attempt (string-key shape in both subsets).
  local d3 = run_dir("m12_then_s2", "m12", L.entry_api, L.stats_fn,
                     L.s2_api, L.s2_stats_fn, SRC_S2)
  -- M11-S2 active then M12 attempt.
  local d4 = run_dir("s2_then_m12", "m11s2", L.s2_api, L.s2_stats_fn,
                     L.entry_api, L.stats_fn, SRC_S2)

  local function check_d(d, ptag, name)
    L.sem(probe, "candonly_apicompat_conflict_" .. d.label,
      "outcome=" .. L.enc(outcome_key(d.c1)) ..
      "|active_still=" .. tostring(d.active_still) ..
      "|reject=" .. tostring(d.reject_ok) ..
      "|idem=" .. tostring(d.idem_ok) ..
      "|blob=" .. tostring(d.blob_ok) ..
      "|actstat=" .. tostring(d.act_stat_ok))
    L.crit(probe, ptag, name, d.pass,
      "okc=" .. tostring(d.oa.is_identity) ..
      ";outcome=" .. L.enc(outcome_key(d.c1)) ..
      ";det=" .. tostring(outcome_key(d.c1) == outcome_key(d.c2)) ..
      ";active_still=" .. tostring(d.active_still) ..
      ";act_stat=" .. tostring(d.act_stat_ok) ..
      ";failkey=" .. tostring(d.active_fail_key) ..
      ";idem=" .. tostring(d.idem_ok) ..
      ";blob=" .. tostring(d.blob_ok) ..
      ";r0=" .. L.enc(tostring(d.r0)) .. ";r1=" .. L.enc(tostring(d.r1)) ..
      ";actconf=" .. L.entry_fields(d.act_delta_conflict))
  end
  check_d(d1, "P10", "cross_mode_conflict_m12_then_m11_preserves_m12")
  check_d(d2, "P10", "cross_mode_conflict_m11_then_m12_preserves_m11")
  check_d(d3, "P10", "cross_mode_conflict_m12_then_m11s2_preserves_m12")
  check_d(d4, "P10", "cross_mode_conflict_m11s2_then_m12_preserves_m11s2")
end)

-- P12: attempted namespace rejection-only accounting on conflicted targets.
L.guard(probe, "conflict_rejected_counters", function()
  if L.is_oracle then return end
  if not (L.entry_api and L.legacy_api and L.s2_api) then return end
  local cases = {
    {
      name = "m12_then_m11_attempt_rejected_only",
      active_api = L.entry_api, attempt_api = L.legacy_api,
      attempt_stats_fn = L.legacy_stats_fn, src = SRC_NUM,
    },
    {
      name = "m11_then_m12_attempt_rejected_only",
      active_api = L.legacy_api, attempt_api = L.entry_api,
      attempt_stats_fn = L.stats_fn, src = SRC_NUM,
    },
    {
      name = "m12_then_s2_attempt_rejected_only",
      active_api = L.entry_api, attempt_api = L.s2_api,
      attempt_stats_fn = L.s2_stats_fn, src = SRC_S2,
    },
    {
      name = "s2_then_m12_attempt_rejected_only",
      active_api = L.s2_api, attempt_api = L.entry_api,
      attempt_stats_fn = L.stats_fn, src = SRC_S2,
    },
  }
  local all_ok = true
  local parts = {}
  for i = 1, #cases do
    local c = cases[i]
    local f = fresh_fn("p10_conflict_stats_" .. i, c.src)
    local okact = call_optin(c.active_api, f)
    local p0
    if c.attempt_stats_fn == L.stats_fn then
      p0 = L.entry_stats()
    else
      p0 = raw_snap(c.attempt_stats_fn)
    end
    local cr = call_optin(c.attempt_api, f)
    local p1
    if c.attempt_stats_fn == L.stats_fn then
      p1 = L.entry_stats()
    else
      p1 = raw_snap(c.attempt_stats_fn)
    end
    local rej_only = false
    if c.attempt_stats_fn == L.stats_fn then
      local d = L.stats_delta(p1, p0)
      rej_only = d.complete == true and d.keys_exact == true and
                 d.rejected >= 1 and d.compiled == 0 and d.executed == 0 and
                 d.deopts == 0 and d.guard_failures == 0 and d.declined == 0 and
                 d.postcommit_deopts == 0 and d.alloc_commits == 0 and
                 d.store_commits == 0 and d.replays == 0
      parts[#parts + 1] = c.name .. "=rej:" .. tostring(d.rejected) ..
        ",comp:" .. tostring(d.compiled) .. ",exec:" .. tostring(d.executed) ..
        ",replay:" .. tostring(d.replays)
    else
      local d = raw_delta(p1, p0)
      rej_only = d.complete and (d.entry_rejected or 0) >= 1 and
                 (d.entry_compiled or 0) == 0 and
                 (d.entry_executed or 0) == 0 and
                 (d.entry_deopts or 0) == 0 and
                 (d.entry_guard_failures or 0) == 0 and
                 (d.entry_declined or 0) == 0 and
                 (d.entry_replays or 0) == 0
      parts[#parts + 1] = c.name .. "=rej:" .. tostring(d.entry_rejected or 0) ..
        ",comp:" .. tostring(d.entry_compiled or 0) ..
        ",exec:" .. tostring(d.entry_executed or 0) ..
        ",replay:" .. tostring(d.entry_replays or 0)
    end
    if not (okact.is_identity and cr.reject and rej_only) then all_ok = false end
  end
  local sem_s = table.concat(parts, "|")
  L.sem(probe, "candonly_apicompat_conflict_counters", sem_s)
  L.crit(probe, "P12", "cross_mode_attempt_rejects_increment_only_rejected",
    all_ok, sem_s)
end)

L.finish(probe)
