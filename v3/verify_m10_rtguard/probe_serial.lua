-- Verifier-owned CP5 #2 (M10) P9/CF-10 serialization and M2 v5 pre-effect probes.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
local probe = "probe_serial"
L.header(probe)

local SRC_V4 = [[
local function f(t, n)
  local i = 1
  while i <= n do
    t[i] = t[i] + 1
    i = i + 1
  end
  return t[1], t[n]
end
return f
]]

local SRC_CF = [[
local function helper(x) return x + 1 end
local function f(n)
  local t = { 0 }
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

local SRC_EFF_STORE_CALL = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = t[i] + 1
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_LOCAL_CALL_STORE = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(n)
  local t = {}
  local i = 1
  while i <= n do
    t[i] = helper(i)
    i = i + 1
  end
  return t[2], t[3]
end
return f
]]

local SRC_FRAME_EXTRA_ARGS = [[
local function helper(a, b, c) return a + b + (c or 0) end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i, i + 1, i + 2)
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_GC_ALLOC_CALL = [[
local function helper(x) return x * 7 + 3 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    local t = { i, i + 1 }
    acc = acc + helper(t[1]) + t[2]
    i = i + 1
  end
  return acc
end
return f
]]

local function u32le(s, off)
  local a, b, c, d = s:byte(off + 1, off + 4)
  if not a then return nil end
  return a + b * 256 + c * 65536 + d * 16777216
end

local function blob_header(s)
  if type(s) ~= "string" or #s < 48 then return nil end
  return {
    magic = s:sub(1, 4),
    format = u32le(s, 4),
    version = u32le(s, 8),
    checksum = u32le(s, 16),
    flags = u32le(s, 36),
    size = #s,
  }
end

local function header_string(h)
  if not h then return "nil" end
  return "magic=" .. tostring(h.magic) .. ",fmt=" .. tostring(h.format) ..
         ",ver=" .. tostring(h.version) .. ",flags=" .. tostring(h.flags) ..
         ",size=" .. tostring(h.size) .. ",checksum=" .. tostring(h.checksum)
end

local function blob_poly(s)
  local h = 2166136261 % 2147483647
  for i = 1, #s do h = (h * 131 + s:byte(i)) % 2147483647 end
  return string.format("%08x", h)
end

local function dump_pcall(f)
  if not L.xi or type(L.xi.dump) ~= "function" then
    return false, "UNAVAILABLE:xi.dump"
  end
  local ok, a, b = pcall(L.xi.dump, f)
  if not ok then return false, tostring(a) end
  if type(a) == "string" then return true, a end
  return false, tostring(b or a)
end

local function contains_callframe(err)
  if type(err) ~= "string" or err == "" then return false end
  if err == "NIL_ERROR" or err == "threw" or err:match("^UNAVAILABLE") then return false end
  return err:lower():find("callframe", 1, true) ~= nil or
         err:find("v5 callframe", 1, true) ~= nil
end

local function m2_clean(d)
  return d.midfallbacks == 0 and d.deopts == 0 and d.executed == 0 and
         d.xi_insns == 0
end

local function vm_clean(v)
  return v.abort == 0 and v.black == 0 and v.penalty == 0
end

local function zeros(n, v)
  local t = {}
  for i = 1, n do t[i] = v or 0 end
  return t
end

local function v4_runner(vals)
  local t = zeros(20, 0)
  local a, b = vals[1](t, 20)
  return tostring(a) .. "|" .. tostring(b) .. "|" .. table.concat(t, ",")
end

local function cf_runner(vals)
  local a1, t1 = vals[1](300)
  local a2, t2 = vals[1](100)
  return "a1=" .. tostring(a1) .. "|t1=" .. tostring(t1) ..
         "|a2=" .. tostring(a2) .. "|t2=" .. tostring(t2)
end

local function copy_vals_with(vals, idx, val)
  local rv = {}
  for i = 1, (vals.n or #vals) do rv[i] = vals[i] end
  rv.n = vals.n or #vals
  rv[idx] = val
  return rv
end

local function shape_runner(name)
  if name == "eff_store_call_eff" then
    return function(vals)
      local t = zeros(20, 0)
      local r = vals[1](t, 20)
      local s = 0
      for i = 1, 20 do s = s + t[i] end
      return tostring(r) .. "|sumt=" .. tostring(s) ..
             "|t1=" .. tostring(t[1]) .. "|t20=" .. tostring(t[20])
    end
  elseif name == "straight_local_call_store" then
    return function(vals)
      local a, b = vals[1](20)
      return tostring(a) .. "|" .. tostring(b)
    end
  else
    return function(vals) return tostring(vals[1](20)) end
  end
end

local LEGACY_SHAPES = {
  { name = "eff_store_call_eff", src = SRC_EFF_STORE_CALL },
  { name = "straight_local_call_store", src = SRC_LOCAL_CALL_STORE },
  { name = "frame_extra_args", src = SRC_FRAME_EXTRA_ARGS },
  { name = "gc_alloc_call", src = SRC_GC_ALLOC_CALL },
}

-- P9 main candidate/common semantics: compile_callframe -> dump -> fresh attach
-- -> accepted trace runtime. Oracle lane runs the bare source with shared
-- dual_run labels; semantic outputs must match exactly.
L.guard(probe, "v5_attach_runner", function()
  local smeta = {}
  local prepare = nil
  if not L.is_oracle and not L.is_baseline then
    prepare = function(vals, oracle)
      if not L.has_callframe_api then
        smeta.err = "api_unavailable"
        return nil
      end
      local src_f = L.fresh(probe, "p9_cf_blob_src", SRC_CF)[1]
      local okc, res, cerr = L.compile_callframe(src_f)
      smeta.compile_ok = okc
      smeta.compile_err = cerr
      smeta.compile_identity = okc and res == src_f
      if not okc then return nil end
      local okd, blob = dump_pcall(src_f)
      smeta.dump_ok = okd
      smeta.blob = blob
      if not okd then return nil end
      smeta.hdr = blob_header(blob)
      local okd2, blob2 = dump_pcall(src_f)
      smeta.dump_det = okd2 and blob2 == blob
      local g = vals[1]
      smeta.g = g
      local okp, pa, pe = pcall(L.xi_jit.preload_callframe, g, blob)
      smeta.attach_ok = okp and (pa == true or pa == g)
      smeta.attach_err = okp and pe or pa
      if smeta.attach_ok then
        local okdg, dg = dump_pcall(g)
        smeta.attached_dump_equal = okdg and dg == blob
        return copy_vals_with(vals, 1, g)
      end
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p9_cf_attach", SRC_CF, cf_runner, prepare)
  L.sem(probe, "v5_attach_runner_sem", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  if L.is_baseline then
    L.crit(probe, "P9", "v5_sidecar_native_serialization", false,
      "baseline_no_v5_callframe_api;sem=" .. tostring(sem_ok))
    return
  end
  local hdr = smeta.hdr
  local hdr_ok = hdr ~= nil and hdr.magic == "XIB1" and hdr.format == 3 and
                 hdr.version == 5 and hdr.flags == 0
  local m2 = dm.d_run.m2
  local vm = dm.d_run.vm
  local js = dm.d_run.js
  local tr = dm.tr_after
  local pass = smeta.compile_ok == true and smeta.compile_identity == true and
               smeta.dump_ok == true and smeta.dump_det == true and hdr_ok and
               smeta.attach_ok == true and smeta.attached_dump_equal == true and
               sem_ok and m2_clean(m2) and vm_clean(vm) and
               dm.d_compile.js.callframe_compiled >= 1 and
               dm.d_compile.js.callframe_rejects == 0
  local reason = pass and "v5_dump_attach_trace_semantics_exact" or
    ("v5_serial_bad:compile=" .. tostring(smeta.compile_ok) ..
     ";ident=" .. tostring(smeta.compile_identity) ..
     ";dump=" .. tostring(smeta.dump_ok) .. ";det=" .. tostring(smeta.dump_det) ..
     ";hdr=" .. header_string(hdr) .. ";attach=" .. tostring(smeta.attach_ok) ..
     ";dgeq=" .. tostring(smeta.attached_dump_equal) ..
     ";sem=" .. tostring(sem_ok) .. ";m2=" .. L.fmt_m2(m2) ..
     ";vm=" .. L.fmt_vm(vm) .. ";err=" .. tostring(smeta.attach_err or smeta.compile_err))
  if pass and L.is_default then
    if tr <= 0 then pass = false; reason = "default_attached_trace_missing"
    elseif js.callframe_built < 1 then pass = false; reason = "callframe_built_missing" end
  elseif pass and L.is_joff then
    if tr ~= 0 then pass = false; reason = "joff_trace_present"
    elseif js.callframe_built ~= 0 then pass = false; reason = "joff_callframe_built_nonzero" end
  end
  L.info(probe, "v5_header", header_string(hdr))
  L.info(probe, "v5_blob_poly", smeta.blob and blob_poly(smeta.blob) or "none")
  L.crit(probe, "P9", "v5_sidecar_native_serialization", pass,
    reason .. ";tr=" .. tostring(tr) .. ";js=" .. L.fmt_js(js))
end)

-- P9 attach namespace aliases roundtrip.
L.guard(probe, "v5_attach_namespace", function()
  if L.is_oracle then return end
  if L.is_baseline then
    L.crit(probe, "P9", "v5_attach_namespace_roundtrip", false,
      "baseline_no_v5_callframe_api")
    return
  end
  L.reset()
  local src_f = L.fresh(probe, "p9_ns_blob_src", SRC_CF)[1]
  local okc, res, cerr = L.compile_callframe(src_f)
  if not okc then
    L.crit(probe, "P9", "v5_attach_namespace_roundtrip", false,
      "compile_callframe_failed:" .. tostring(cerr))
    return
  end
  local okd, blob = dump_pcall(src_f)
  if not okd then
    L.crit(probe, "P9", "v5_attach_namespace_roundtrip", false,
      "dump_failed:" .. tostring(blob))
    return
  end
  local apis = { "preload_callframe", "attach_callframe", "callframe_preload",
                 "callframe_attach" }
  local tested = 0
  local all_ok = true
  local details = {}
  for idx, name in ipairs(apis) do
    local fn = L.xi_jit and L.xi_jit[name]
    if type(fn) == "function" then
      tested = tested + 1
      local g = L.fresh(probe, "p9_ns_g_" .. tostring(idx), SRC_CF)[1]
      local okp, pa, pe = pcall(fn, g, blob)
      local ok = okp and (pa == true or pa == g)
      local okdg, dg = dump_pcall(g)
      local okdge = ok and okdg and dg == blob
      local semok = false
      if okdge then
        local serr, a, t1 = pcall(L.with_jit_off, function() return g(10) end)
        semok = serr and a == 65 and t1 == 10
      end
      if not (ok and okdge and semok) then all_ok = false end
      details[#details + 1] = name .. "=" .. tostring(ok and okdge and semok)
    end
  end
  local have_preload = type(L.xi_jit and L.xi_jit.preload_callframe) == "function"
  local pass = have_preload and all_ok and tested >= 1
  L.crit(probe, "P9", "v5_attach_namespace_roundtrip", pass,
    (pass and "attach_aliases_roundtrip_exact" or "attach_alias_bad") ..
    ";tested=" .. tostring(tested) .. ";have_preload=" .. tostring(have_preload) ..
    ";" .. table.concat(details, ","))
end)

-- P9 malformed v5 sidecar rejection before effects/attachment.
L.guard(probe, "v5_malformed", function()
  if L.is_oracle then return end
  if L.is_baseline then
    L.crit(probe, "P9", "v5_sidecar_malformed_rejected", false,
      "baseline_no_v5_callframe_api")
    return
  end
  L.reset()
  local src_f = L.fresh(probe, "p9_bad_blob_src", SRC_CF)[1]
  local okc, res, cerr = L.compile_callframe(src_f)
  if not okc then
    L.crit(probe, "P9", "v5_sidecar_malformed_rejected", false,
      "compile_callframe_failed:" .. tostring(cerr))
    return
  end
  local okd, blob = dump_pcall(src_f)
  if not okd then
    L.crit(probe, "P9", "v5_sidecar_malformed_rejected", false,
      "dump_failed:" .. tostring(blob))
    return
  end
  local bads = {
    truncated = blob:sub(1, #blob - 1),
    extended = blob .. "X",
    empty = "",
    random = "not-an-xi-blob",
    short_header = blob:sub(1, 40),
  }
  local bad_ok = true
  local details = {}
  for idx, name in ipairs({ "truncated", "extended", "empty", "random", "short_header" }) do
    local g = L.fresh(probe, "p9_bad_g_" .. tostring(idx), SRC_CF)[1]
    L.statsreset()
    local c0 = L.stats_m2()
    local okp, pa, pe = pcall(L.xi_jit.preload_callframe, g, bads[name])
    local d = L.delta(L.stats_m2(), c0)
    local rejected = okp and pa == nil and L.is_v5_attach_reject(pe)
    local clean = m2_clean(d) and L.trace_of(g) == 0
    if not (rejected and clean) then bad_ok = false end
    details[#details + 1] = name .. "=" .. tostring(rejected and clean) ..
                            "(" .. tostring(pe) .. ")"
  end
  L.crit(probe, "P9", "v5_sidecar_malformed_rejected", bad_ok,
    (bad_ok and "all_malformed_rejected_with_v5_token_zero_effects" or
     "malformed_bad") .. ";" .. table.concat(details, ","))
end)

-- P9 legacy preload/compile APIs reject v5 sidecars before effects/execution.
L.guard(probe, "v5_legacy_reject", function()
  if L.is_oracle then return end
  if L.is_baseline then
    L.crit(probe, "P9", "v5_sidecar_legacy_api_reject_pre_effect", false,
      "baseline_no_v5_callframe_api")
    return
  end
  L.reset()
  local src_f = L.fresh(probe, "p9_leg_blob_src", SRC_CF)[1]
  local okc, res, cerr = L.compile_callframe(src_f)
  if not okc then
    L.crit(probe, "P9", "v5_sidecar_legacy_api_reject_pre_effect", false,
      "compile_callframe_failed:" .. tostring(cerr))
    return
  end
  local okd, blob = dump_pcall(src_f)
  if not okd then
    L.crit(probe, "P9", "v5_sidecar_legacy_api_reject_pre_effect", false,
      "dump_failed:" .. tostring(blob))
    return
  end
  local all_ok = true
  local details = {}
  -- legacy xi.preload on fresh function rejects v5 blob explicitly.
  do
    local g = L.fresh(probe, "p9_leg_preload_g", SRC_CF)[1]
    L.statsreset()
    local c0 = L.stats_m2()
    local okp, pa, pe = pcall(L.xi.preload, g, blob)
    local d = L.delta(L.stats_m2(), c0)
    local ok = okp and pa == nil and contains_callframe(pe) and
               m2_clean(d) and L.trace_of(g) == 0
    if not ok then all_ok = false end
    details[#details + 1] = "legacy_preload=" .. tostring(ok) .. "(" .. tostring(pe) .. ")"
  end
  -- legacy xi.compile on function with attached v5 sidecar rejects before M2.
  do
    L.statsreset()
    local c0 = L.stats_m2()
    local okp, w, we = pcall(L.xi.compile, src_f)
    local d = L.delta(L.stats_m2(), c0)
    local ok = okp and w == nil and contains_callframe(we) and
               m2_clean(d) and d.compiled == 0 and L.trace_of(src_f) == 0
    if not ok then all_ok = false end
    details[#details + 1] = "legacy_compile=" .. tostring(ok) .. "(" .. tostring(we) .. ")"
  end
  -- legacy xi.jit.compile rejects same attached v5 sidecar before M2.
  do
    L.statsreset()
    local c0 = L.stats_m2()
    local okp, w, we = pcall(L.xi_jit.compile, src_f)
    local d = L.delta(L.stats_m2(), c0)
    local ok = okp and w == nil and contains_callframe(we) and
               m2_clean(d) and d.compiled == 0 and L.trace_of(src_f) == 0
    if not ok then all_ok = false end
    details[#details + 1] = "legacy_xijit_compile=" .. tostring(ok) .. "(" .. tostring(we) .. ")"
  end
  -- v5 dump of f remains unchanged after legacy rejects.
  local okd2, blob2 = dump_pcall(src_f)
  local dump_unchanged = okd2 and blob2 == blob
  if not dump_unchanged then all_ok = false end
  details[#details + 1] = "dump_unchanged=" .. tostring(dump_unchanged)
  L.crit(probe, "P9", "v5_sidecar_legacy_api_reject_pre_effect", all_ok,
    (all_ok and "legacy_apis_reject_v5_before_effect" or "legacy_reject_bad") ..
    ";" .. table.concat(details, "|"))
end)

-- P9 legacy v4 format-2 serialization unchanged (candidate-only semantics).
L.guard(probe, "v4_roundtrip", function()
  if L.is_oracle then return end
  local pass = false
  local reason = "xi_api_unavailable"
  local sem_value = "unavailable"
  if L.xi_present and type(L.xi.compile) == "function" then
    L.reset()
    local f = L.fresh(probe, "p9_v4_src", SRC_V4)[1]
    L.statsreset()
    local okc, w, cerr = L.compile_legacy_m2(f)
    if okc then
      sem_value = v4_runner({ w })
      local ok1, b1 = dump_pcall(f)
      local ok2, b2 = dump_pcall(f)
      local hdr = ok1 and blob_header(b1) or nil
      local hdr_ok = hdr and hdr.magic == "XIB1" and hdr.format == 2 and
                     hdr.version == 4 and hdr.flags == 0
      local det = ok1 and ok2 and b1 == b2
      local g = L.fresh(probe, "p9_v4_preload", SRC_V4)[1]
      local okp, pa, pe = pcall(L.xi.preload, g, b1)
      local okdg, dg = dump_pcall(g)
      local dgeq = okp and pa == true and okdg and dg == b1
      local gok, gw = false, nil
      if dgeq then
        local okw, ww, we = pcall(L.xi.compile, g)
        gok = okw and type(ww) == "function"
        gw = ww
      end
      local sem_g = false
      if gok then
        local t = zeros(20, 0)
        local serr, a, b = pcall(gw, t, 20)
        sem_g = serr and tostring(a) == "1" and tostring(b) == "1"
      end
      pass = okc and type(w) == "function" and hdr_ok and det and dgeq and sem_g
      reason = pass and "legacy_v4_format2_roundtrip_unchanged" or
        ("v4_bad:okc=" .. tostring(okc) .. ";hdr=" .. header_string(hdr) ..
         ";det=" .. tostring(det) .. ";dgeq=" .. tostring(dgeq) ..
         ";sem_g=" .. tostring(sem_g) .. ";err=" .. tostring(cerr or pe))
      if pass then
        L.info(probe, "v4_header", header_string(hdr))
        L.info(probe, "v4_blob_poly", blob_poly(b1))
      end
    else
      reason = "legacy_v4_compile_failed:" .. tostring(cerr)
    end
  end
  L.sem(probe, "legacy_v4_serial_sem", sem_value)
  L.crit(probe, "P9", "legacy_v4_serial_roundtrip", pass, reason)
end)

-- P9 legacy M2 effectful shapes: baseline fail/blocker evidence records only;
-- never reported as MI/callframe pass or silently replayed.
L.guard(probe, "legacy_shapes", function()
  if L.is_oracle then return end
  local all_recorded = true
  local summary = {}
  for _, sh in ipairs(LEGACY_SHAPES) do
    L.reset()
    local vals = L.fresh(probe, "p9_legacy_shape_" .. sh.name, sh.src)
    L.statsreset()
    local c0 = L.stats_m2()
    local v0 = L.stats_vm()
    local okc, w, cerr = L.compile_legacy_m2(vals[1])
    local out = "unavailable"
    local d = { compiled = 0, rejected = 0, fallbacks = 0, midfallbacks = 0,
                deopts = 0, executed = 0, reused = 0, xi_insns = 0 }
    local vmd = { trace_count = 0, ir = 0, mcode = 0, abort = 0, black = 0, penalty = 0 }
    local disp = "REJECT"
    if okc then
      local rv = { [1] = w, n = 1 }
      local rfun = shape_runner(sh.name)
      out = rfun(rv)
      d = L.delta(L.stats_m2(), c0)
      vmd = L.delta(L.stats_vm(), v0)
      disp = "LEGACY_M2_ACCEPTED"
    else
      out = "REJECT:" .. tostring(cerr)
      disp = "LEGACY_M2_REJECT"
    end
    L.sem(probe, "legacy_shape_" .. sh.name .. "_sem", out)
    local detail = "BASELINE_CONTROL_FAIL/PENDING_CANDIDATE|shape=" .. sh.name ..
      "|disposition=" .. disp .. "|m2=" .. L.fmt_m2(d) ..
      "|vm=" .. L.fmt_vm(vmd) .. "|sem=" .. L.enc(out)
    L.baseline(probe, "legacy_shape_" .. sh.name, detail)
    summary[#summary + 1] = sh.name .. ":" .. disp .. ":" .. L.fmt_m2(d)
    if disp == "LEGACY_M2_ACCEPTED" and
       (d.midfallbacks > 0 or d.deopts > 0 or d.xi_insns > 0) then
      -- Explicit baseline fail record, never a candidate MI pass.
    end
  end
  L.crit(probe, "P9", "legacy_m2_shapes_baseline_not_pass", all_recorded,
    "baseline_control_fail_pending_candidate_recorded;" .. table.concat(summary, ","))
end)

L.finish(probe)
