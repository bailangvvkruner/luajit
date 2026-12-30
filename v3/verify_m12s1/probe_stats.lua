-- Verifier-owned M12-S1 P12 stats/counter audit probe: exact canonical
-- 10-key numeric stats shape, reset isolation between xi.stats / xi.m11.stats
-- / xi.m11s2.stats / xi.m12s1.stats, exact counters for accepted, rejected,
-- entry-declined, pre-effect deopt, post-effect deopt and effect commits,
-- replay counter always zero, repeated reset/use without leak or underflow.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_stats"
L.header(probe)

local CANON = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
  "entry_postcommit_deopts", "entry_alloc_commits", "entry_store_commits",
}

local OLD = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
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
  return a, t.foo
end
return f
]]

local SRC_ALLOC = [[
local function f(t, x)
  local u = { x, x + 1 }
  t.k = u
  t[x + 10] = x
  return t.k, t[x + 10]
end
return f
]]

local SRC_PRE = [[
local function f(t, k, v)
  t[k] = v
  return t[k]
end
return f
]]

local SRC_POST = [[
local function f(t, box)
  local u = { 1, 2 }
  t.pre = u
  t.x = 5
  local k = box.k
  local v = box.v
  t[k] = v
  return t.x, t.z
end
return f
]]

local SRC_CALL = [[
local function helper(n) return n + 1 end
local function f(t, x)
  local y = helper(x)
  t.v = y
  return y
end
return f
]]

local function fresh_fn(label, src)
  return L.fresh(probe, label, src)[1]
end

-- Run any pending GC/finalizer step outside the LXIR call so the entry gate
-- observes a quiescent collector pause and deterministic threshold headroom.
local function gc_settle()
  if type(collectgarbage) == "function" then
    pcall(collectgarbage, "collect")
  end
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

local function raw_zero(a)
  if not a.available then return false end
  for k, v in pairs(a.raw or {}) do
    if v ~= 0 then return false, k end
  end
  return true, "ok"
end

local function call_optin(api, f)
  local ok, res, err = pcall(api, f)
  return {
    ok = ok, res = res, err = err,
    is_identity = (ok and res == f),
    reject = (ok and (res == nil or res == false) and
              type(err) == "string" and #err > 0),
    msg = L.norm_addr(tostring(err or "")),
  }
end

local function call_compile_m12(f)
  local c0 = L.entry_stats()
  local okc, res, cerr = L.compile_entry(f)
  local c1 = L.entry_stats()
  return { okc = okc, res = res, cerr = cerr,
           delta = L.stats_delta(c1, c0) }
end

local function zero_entry_delta(d)
  return d and d.complete == true and d.keys_exact == true and
         L.entry_zero_all(d)
end

-- P12: exact canonical numeric key set and strict reset isolation between all
-- four stats namespaces.
L.guard(probe, "stats_shape_reset_isolation", function()
  if L.is_oracle then return end
  if not (L.entry_api and L.stats_fn and L.statsreset_fn and
          L.legacy_api and L.legacy_stats_fn and L.legacy_m11 and
          type(L.legacy_m11.statsreset) == "function" and
          L.s2_api and L.s2_stats_fn and L.s2_statsreset_fn and
          L.xi and type(L.xi.stats) == "function" and
          type(L.xi.statsreset) == "function") then
    L.crit(probe, "P12", "m12s1_stats_exact_key_set_and_reset_isolation", false,
      "required_api_missing")
    return
  end
  -- Strict stats returned table: only canonical numeric string keys.
  local okstats, rawstats = pcall(L.stats_fn)
  local strict_keys = okstats and type(rawstats) == "table"
  local count = 0
  if strict_keys then
    for k, v in pairs(rawstats) do
      if type(k) ~= "string" or type(v) ~= "number" or
         v < 0 or v ~= math.floor(v) or v ~= v or v == math.huge then
        strict_keys = false
      end
      count = count + 1
    end
    if not keys_equal(rawstats, CANON) or count ~= #CANON then
      strict_keys = false
    end
  end
  local es = L.entry_stats()
  local shape_ok = strict_keys and es.available == true and es.complete == true and
                   es.keys_exact == true and keys_equal(es.raw, CANON)
  -- Reset all four namespaces to a clean baseline.
  pcall(L.statsreset_fn)
  pcall(L.legacy_m11.statsreset)
  pcall(L.s2_statsreset_fn)
  pcall(L.xi.statsreset)
  local z_m12 = L.entry_stats()
  local z_m11 = raw_snap(L.legacy_stats_fn)
  local z_s2 = raw_snap(L.s2_stats_fn)
  local z_m2 = raw_snap(L.xi.stats)
  local base_zero = zero_entry_delta(z_m12) and raw_zero(z_m11) and
                    raw_zero(z_s2) and raw_zero(z_m2)
  -- Generate increments in all namespaces.
  local f12 = fresh_fn("p12_m12_gen", SRC_ALLOC)
  local oc12 = call_compile_m12(f12)
  local t12 = {}
  local rr12 = L.pcall_capture(f12, t12, 4)
  local fm11 = fresh_fn("p12_m11_gen", SRC_NUM)
  local om11 = call_optin(L.legacy_api, fm11)
  local tm11 = { 1 }
  local ra11, rb11 = fm11(tm11, 2)
  local fs2 = fresh_fn("p12_s2_gen", SRC_S2)
  local os2 = call_optin(L.s2_api, fs2)
  local ts2 = { foo = 3 }
  local sa2, sb2 = fs2(ts2, 2)
  local fm2 = fresh_fn("p12_m2_gen", SRC_NUM)
  local okw, wrap, werr = pcall(L.xi.compile, fm2)
  local tm2 = { 1 }
  local ma2, mb2 = 0, 0
  if okw and type(wrap) == "function" then ma2, mb2 = wrap(tm2, 2) end
  local m0 = L.entry_stats()
  local l0 = raw_snap(L.legacy_stats_fn)
  local s0 = raw_snap(L.s2_stats_fn)
  local x0 = raw_snap(L.xi.stats)
  local all_generated = (m0.compiled or 0) >= 1 and (m0.executed or 0) >= 1 and
                        (l0.raw.entry_compiled or 0) >= 1 and
                        (l0.raw.entry_executed or 0) >= 1 and
                        (s0.raw.entry_compiled or 0) >= 1 and
                        (s0.raw.entry_executed or 0) >= 1 and
                        (x0.raw.compiled or 0) >= 1 and
                        ((x0.raw.executed or 0) +
                         (x0.raw.fallbacks or 0)) >= 1
  -- Reset M12 only; other namespaces unchanged.
  pcall(L.statsreset_fn)
  local m1 = L.entry_stats()
  local l1 = raw_snap(L.legacy_stats_fn)
  local s1 = raw_snap(L.s2_stats_fn)
  local x1 = raw_snap(L.xi.stats)
  local reset_m12_ok = zero_entry_delta(m1) and raw_unchanged(l0, l1) and
                       raw_unchanged(s0, s1) and raw_unchanged(x0, x1)
  -- Reuse M12, then reset M11 only; M12/S2/M2 unchanged, M11 zero.
  local f12b = fresh_fn("p12_m12_gen2", SRC_ALLOC)
  local oc12b = call_compile_m12(f12b)
  local rb12 = L.pcall_capture(f12b, {}, 5)
  local m2 = L.entry_stats()
  pcall(L.legacy_m11.statsreset)
  local m2b = L.entry_stats()
  local l2 = raw_snap(L.legacy_stats_fn)
  local s2 = raw_snap(L.s2_stats_fn)
  local x2 = raw_snap(L.xi.stats)
  local reset_m11_ok = zero_entry_delta(L.stats_delta(m2b, m2)) and
                       raw_zero(l2) and raw_unchanged(s1, s2) and
                       raw_unchanged(x1, x2)
  -- Reset S2 only; M12/M11/M2 unchanged.
  pcall(L.s2_statsreset_fn)
  local m3 = L.entry_stats()
  local l3 = raw_snap(L.legacy_stats_fn)
  local s3 = raw_snap(L.s2_stats_fn)
  local x3 = raw_snap(L.xi.stats)
  local reset_s2_ok = raw_unchanged(m2b, m3) and raw_unchanged(l2, l3) and
                      raw_zero(s3) and raw_unchanged(x2, x3)
  -- Reset old xi.stats only; M12/M11/S2 unchanged.
  pcall(L.xi.statsreset)
  local m4 = L.entry_stats()
  local l4 = raw_snap(L.legacy_stats_fn)
  local s4 = raw_snap(L.s2_stats_fn)
  local x4 = raw_snap(L.xi.stats)
  local reset_m2_ok = raw_unchanged(m3, m4) and raw_unchanged(l3, l4) and
                      raw_unchanged(s3, s4) and raw_zero(x4)
  local gen_ok = oc12.okc and oc12.res == f12 and
                 rr12:find("OK:", 1, true) ~= nil and
                 om11.is_identity and ra11 == 3 and rb11 == 3 and
                 os2.is_identity and sa2 == 3 and sb2 == 5 and
                 okw and type(wrap) == "function" and ma2 == 3 and mb2 == 3
  local pass = base_zero and shape_ok and all_generated and reset_m12_ok and
               reset_m11_ok and reset_s2_ok and reset_m2_ok and gen_ok
  local sem_s = "shape=" .. tostring(shape_ok) ..
                "|base0=" .. tostring(base_zero) ..
                "|gen=" .. tostring(all_generated) ..
                "|reset12=" .. tostring(reset_m12_ok) ..
                "|reset11=" .. tostring(reset_m11_ok) ..
                "|resets2=" .. tostring(reset_s2_ok) ..
                "|resetm2=" .. tostring(reset_m2_ok) ..
                "|genok=" .. tostring(gen_ok)
  L.sem(probe, "candonly_stats_reset_isolation", sem_s)
  L.crit(probe, "P12", "m12s1_stats_exact_key_set_and_reset_isolation",
    pass, sem_s .. ";m12raw=" .. L.enc(L.raw_keys_string(rawstats)) ..
    ";oc12=" .. L.fmt_entry(oc12.delta or {}) ..
    ";err=" .. L.safe(L.enc(tostring(oc12.cerr or "") .. "/" ..
                            tostring(werr or ""))))
end)

-- P12: exact counter accounting on every observed path (compile, accepted
-- execution with alloc/store commits, pre-effect deopt, post-effect deopt,
-- entry decline, rejection) and zero replay/declined leakage.
L.guard(probe, "counter_accounting_paths", function()
  if L.is_oracle then return end
  if not (L.entry_api and L.stats_fn and L.statsreset_fn) then
    L.crit(probe, "P12", "m12s1_counter_accounting_all_paths", false,
      "entry_api_missing")
    return
  end
  local all_ok = true
  local parts = {}
  local function check_path(name, ok, detail)
    if not ok then all_ok = false end
    parts[#parts + 1] = name .. "=" .. tostring(ok) .. "(" .. detail .. ")"
  end
  -- Accepted allocation/store path.
  L.statsreset_fn()
  local f_ok = fresh_fn("p12_path_ok", SRC_ALLOC)
  local c_ok = call_compile_m12(f_ok)
  local ok_comp = c_ok.okc and c_ok.res == f_ok and
                  c_ok.delta.complete == true and c_ok.delta.keys_exact == true and
                  c_ok.delta.compiled == 1 and c_ok.delta.rejected == 0 and
                  c_ok.delta.executed == 0 and c_ok.delta.deopts == 0 and
                  c_ok.delta.guard_failures == 0 and c_ok.delta.declined == 0 and
                  c_ok.delta.postcommit_deopts == 0 and
                  c_ok.delta.alloc_commits == 0 and
                  c_ok.delta.store_commits == 0 and c_ok.delta.replays == 0
  local tok = {}
  gc_settle()
  local e0 = L.entry_stats()
  local rok, aok, bok = pcall(f_ok, tok, 4)
  local e1 = L.entry_stats()
  local d_ok = L.stats_delta(e1, e0)
  local ok_run = rok and aok ~= nil and bok ~= nil and
                 d_ok.complete == true and d_ok.keys_exact == true and
                 d_ok.compiled == 0 and d_ok.rejected == 0 and
                 d_ok.executed == 1 and d_ok.deopts == 0 and
                 d_ok.guard_failures == 0 and d_ok.declined == 0 and
                 d_ok.postcommit_deopts == 0 and d_ok.alloc_commits == 1 and
                 d_ok.store_commits == 4 and d_ok.replays == 0
  check_path("accepted", ok_comp and ok_run,
    "comp=" .. tostring(ok_comp) .. ",run=" .. tostring(ok_run) ..
    ",d=" .. L.fmt_entry(d_ok))

  -- Pre-effect deopt (nil dynamic key), bytecode error, no prior effect.
  L.statsreset_fn()
  local f_pre = fresh_fn("p12_path_pre", SRC_PRE)
  local c_pre = call_compile_m12(f_pre)
  local pre_arg = {}
  gc_settle()
  local ep0 = L.entry_stats()
  local ppre, epre = pcall(f_pre, pre_arg, nil, 1)
  local ep1 = L.entry_stats()
  local d_pre = L.stats_delta(ep1, ep0)
  local pre_ok = c_pre.okc and c_pre.res == f_pre and c_pre.delta.compiled == 1 and
                 (not ppre) and type(epre) == "string" and #epre > 0 and
                 d_pre.complete == true and d_pre.keys_exact == true and
                 d_pre.compiled == 0 and d_pre.rejected == 0 and
                 d_pre.executed == 0 and d_pre.deopts == 1 and
                 d_pre.guard_failures == 1 and d_pre.declined == 0 and
                 d_pre.postcommit_deopts == 0 and d_pre.alloc_commits == 0 and
                 d_pre.store_commits == 0 and d_pre.replays == 0
  check_path("pre_deopt", pre_ok, "d=" .. L.fmt_entry(d_pre) ..
    ",err=" .. L.enc(L.norm_addr(tostring(epre or ""))))

  -- Post-effect deopt: TNEW + two stores committed before unsupported value
  -- guard at t[k]=v; bytecode writes function value after resume; executed=0.
  L.statsreset_fn()
  local f_post = fresh_fn("p12_path_post", SRC_POST)
  local c_post = call_compile_m12(f_post)
  local tpost = {}
  local vfun = function() return 1 end
  local post_arg = { k = "z", v = vfun }
  gc_settle()
  local epp0 = L.entry_stats()
  local okpost, rx, rz = pcall(f_post, tpost, post_arg)
  local epp1 = L.entry_stats()
  local d_post = L.stats_delta(epp1, epp0)
  local post_ok = c_post.okc and c_post.res == f_post and
                  c_post.delta.compiled == 1 and okpost and rx == 5 and
                  rz == vfun and type(tpost.pre) == "table" and
                  tpost.pre[1] == 1 and tpost.pre[2] == 2 and tpost.x == 5 and
                  tpost.z == vfun and
                  d_post.complete == true and d_post.keys_exact == true and
                  d_post.compiled == 0 and d_post.rejected == 0 and
                  d_post.executed == 0 and d_post.deopts == 1 and
                  d_post.guard_failures == 1 and d_post.declined == 0 and
                  d_post.postcommit_deopts == 1 and d_post.alloc_commits == 1 and
                  d_post.store_commits == 2 and d_post.replays == 0
  check_path("post_deopt", post_ok, "d=" .. L.fmt_entry(d_post))

  -- Entry decline pre-effect with active line hook on allocation function.
  L.statsreset_fn()
  local f_dec = fresh_fn("p12_path_decline", SRC_ALLOC)
  local c_dec = call_compile_m12(f_dec)
  local ed0 = L.entry_stats()
  local hook_on, hook_err = pcall(debug.sethook, function() end, "l", 0)
  local tdec = {}
  local okdec, adec, bdec = pcall(f_dec, tdec, 7)
  local hook_off, hook_err2 = pcall(debug.sethook)
  local ed1 = L.entry_stats()
  local d_dec = L.stats_delta(ed1, ed0)
  local dec_sem = okdec and type(adec) == "table" and type(bdec) == "number" and
                  type(tdec.k) == "table" and tdec.k[1] == 7 and
                  tdec[17] == 7 and tdec.k[2] == 8
  local dec_ok = c_dec.okc and c_dec.res == f_dec and
                 hook_on and hook_off and dec_sem and
                 d_dec.complete == true and d_dec.keys_exact == true and
                 d_dec.compiled == 0 and d_dec.rejected == 0 and
                 d_dec.executed == 0 and d_dec.deopts == 0 and
                 d_dec.guard_failures == 0 and d_dec.declined == 1 and
                 d_dec.postcommit_deopts == 0 and d_dec.alloc_commits == 0 and
                 d_dec.store_commits == 0 and d_dec.replays == 0
  check_path("entry_decline", dec_ok, "d=" .. L.fmt_entry(d_dec) ..
    ",hook=" .. tostring(hook_on) .. "/" .. tostring(hook_off) ..
    ",sem=" .. tostring(dec_sem))

  -- Static rejection: unsupported CALL shape; only rejected increments.
  L.statsreset_fn()
  local f_rej = fresh_fn("p12_path_reject", SRC_CALL)
  local er0 = L.entry_stats()
  local o_rej = call_optin(L.entry_api, f_rej)
  local er1 = L.entry_stats()
  local d_rej = L.stats_delta(er1, er0)
  local rej_ok = o_rej.reject and
                 d_rej.complete == true and d_rej.keys_exact == true and
                 d_rej.compiled == 0 and d_rej.rejected == 1 and
                 d_rej.executed == 0 and d_rej.deopts == 0 and
                 d_rej.guard_failures == 0 and d_rej.declined == 0 and
                 d_rej.postcommit_deopts == 0 and d_rej.alloc_commits == 0 and
                 d_rej.store_commits == 0 and d_rej.replays == 0
  check_path("rejected", rej_ok, "d=" .. L.fmt_entry(d_rej))

  local sem_s = table.concat(parts, "|")
  L.sem(probe, "candonly_stats_counter_paths", sem_s)
  L.crit(probe, "P12", "m12s1_counter_accounting_all_paths", all_ok, sem_s)
end)

-- P12: repeated reset/use cycles do not leak/underflow and replay stays zero.
L.guard(probe, "repeated_reset_use", function()
  if L.is_oracle then return end
  if not (L.entry_api and L.stats_fn and L.statsreset_fn) then
    L.crit(probe, "P12", "m12s1_repeated_reset_use_no_leak_underflow", false,
      "entry_api_missing")
    return
  end
  local cycles = 5
  local all_ok = true
  local details = {}
  for i = 1, cycles do
    pcall(L.statsreset_fn)
    local z0 = L.entry_stats()
    local z1 = L.entry_stats()
    local zero_ok = zero_entry_delta(z0) and zero_entry_delta(z1)
    local f = fresh_fn("p12_cycle_" .. i, SRC_ALLOC)
    local c0 = L.entry_stats()
    local okc, res, cerr = L.compile_entry(f)
    local c1 = L.entry_stats()
    local dcomp = L.stats_delta(c1, c0)
    local t = {}
    gc_settle()
    local rok, a, b = pcall(f, t, i + 1)
    local c2 = L.entry_stats()
    local drun = L.stats_delta(c2, c1)
    local cycle_ok = zero_ok and okc and res == f and
                     dcomp.complete == true and dcomp.keys_exact == true and
                     dcomp.compiled == 1 and dcomp.rejected == 0 and
                     dcomp.executed == 0 and dcomp.deopts == 0 and
                     dcomp.guard_failures == 0 and dcomp.declined == 0 and
                     dcomp.postcommit_deopts == 0 and dcomp.alloc_commits == 0 and
                     dcomp.store_commits == 0 and dcomp.replays == 0 and
                     rok and type(a) == "table" and b == i + 1 and
                     drun.complete == true and drun.keys_exact == true and
                     drun.compiled == 0 and drun.rejected == 0 and
                     drun.executed == 1 and drun.deopts == 0 and
                     drun.guard_failures == 0 and drun.declined == 0 and
                     drun.postcommit_deopts == 0 and drun.alloc_commits == 1 and
                     drun.store_commits == 4 and drun.replays == 0
    pcall(L.statsreset_fn)
    local z2 = L.entry_stats()
    local z3 = L.entry_stats()
    local tail_zero = zero_entry_delta(z2) and zero_entry_delta(z3)
    cycle_ok = cycle_ok and tail_zero
    if not cycle_ok then all_ok = false end
    details[#details + 1] = "c" .. i .. "=" .. tostring(cycle_ok) ..
      ":z=" .. tostring(zero_ok) .. "/" .. tostring(tail_zero) ..
      ":run=" .. L.fmt_entry(drun)
  end
  local sem_s = "cycles=" .. tostring(cycles) .. "|all=" .. tostring(all_ok) ..
                "|" .. table.concat(details, ";")
  L.sem(probe, "candonly_stats_repeated_reset", sem_s)
  L.crit(probe, "P12", "m12s1_repeated_reset_use_no_leak_underflow", all_ok,
    sem_s)
end)

L.exit(probe)
