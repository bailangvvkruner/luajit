-- Verifier-owned M11-S2 S9/P10/P12 serialization/preload boundary:
-- legacy v4/v5 blobs cannot activate S2 entry; S2 runtime marker is never
-- serialized and same-blob preload clears S2 (and legacy S1) markers with blob
-- and bytecode identity preserved; failed/mutated preloads clear nothing;
-- metadata/flag mutations fail closed; fresh preload cannot activate entry;
-- re-opt-in after clear is clean.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_serial"
L.header(probe)
local bit = require("bit")

local SRC_V4 = [[
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    acc = acc + i
    i = i + 1
  end
  return acc, t[1], i
end
return f
]]

local SRC_V5 = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, i
end
return f
]]

local SRC_S2 = [[
local up = 2
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t.foo = t.foo + 1
    local r = t.bar == "tag"
    acc = acc + i + up + (r and 1 or 0)
    i = i + 1
  end
  return acc, t.foo, t.bar
end
return f
]]

local SRC_S1 = [[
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

-- Constant-bound generalized string-key loop: accepted by legacy zero-flag
-- verification/preload as a legacy sidecar, and by S2 opt-in.
local SRC_ADV = [[
local function f(t)
  local i = 1
  while i <= 3 do
    t.foo = t.foo + 1
    i = i + 1
  end
  return t.foo
end
return f
]]

local ADV_EXPECT = "r1=OK:n=1:3|s1={\"foo\"=3}|r2=OK:n=1:8|s2={\"foo\"=8}"

local ENTRY_KEYS = {
  "compiled", "rejected", "executed", "deopts",
  "guard_failures", "replays", "declined",
}

local function entry_zero_all(d)
  if type(d) ~= "table" or d.complete ~= true then return false end
  for _, k in ipairs(ENTRY_KEYS) do
    if (d[k] or 0) ~= 0 then return false end
  end
  return true
end

local function entry_exact(d, want)
  if type(d) ~= "table" or d.complete ~= true then return false end
  for _, k in ipairs(ENTRY_KEYS) do
    if (d[k] or 0) ~= (want[k] or 0) then return false end
  end
  return true
end

local function legacy_snapshot()
  local raw, ok = L.legacy_raw_stats()
  local out = { available = false, complete = false, gaps = {}, raw = raw }
  if ok and type(raw) == "table" then
    local all = true
    for _, k in ipairs(ENTRY_KEYS) do
      local rk = "entry_" .. k
      local v = raw[rk]
      if type(v) == "number" then
        out[k] = v
      else
        out[k] = 0
        all = false
        out.gaps[#out.gaps + 1] = rk
      end
    end
    out.available = true
    out.complete = all
  else
    for _, k in ipairs(ENTRY_KEYS) do out[k] = 0 end
    out.gaps[1] = "legacy_stats_unavailable"
  end
  return out
end

local function legacy_delta(a, b)
  local r = { gaps = {} }
  for _, k in ipairs(ENTRY_KEYS) do
    r[k] = (a[k] or 0) - (b[k] or 0)
  end
  r.available = (a.available == true) and (b.available == true)
  r.complete = (a.complete == true) and (b.complete == true)
  if not r.available then r.gaps[#r.gaps + 1] = "legacy_snapshot_unavailable" end
  if not (a.complete == true) then r.gaps[#r.gaps + 1] = "legacy_a_incomplete" end
  if not (b.complete == true) then r.gaps[#r.gaps + 1] = "legacy_b_incomplete" end
  return r
end

local function u32(s, o)
  local a, b, c, d = s:byte(o + 1, o + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end

local function blob_header(s)
  if type(s) ~= "string" or #s < 48 then return nil end
  return {
    magic = s:sub(1, 4),
    format = u32(s, 4),
    version = u32(s, 8),
    payload_len = u32(s, 12),
    checksum = u32(s, 16),
    lxflags = u32(s, 36),
    size = #s,
  }
end

local function hdr_str(h)
  if not h then return "nil" end
  return "magic=" .. h.magic .. ",fmt=" .. h.format .. ",ver=" .. h.version ..
         ",plen=" .. h.payload_len .. ",flags=" .. h.lxflags .. ",size=" .. h.size
end

local function hdr_v4(h)
  return h ~= nil and h.magic == "XIB1" and h.format == 2 and
         h.version == 4 and h.lxflags == 0
end

local function hdr_v5(h)
  return h ~= nil and h.magic == "XIB1" and h.format == 3 and
         h.version == 5 and h.lxflags == 0
end

local function mutate_byte(s, pos, x)
  if type(s) ~= "string" or pos < 1 or pos > #s then return s end
  local b = s:byte(pos)
  b = (b ~ x) % 256
  return s:sub(1, pos - 1) .. string.char(b) .. s:sub(pos + 1)
end

local CRC_POLY = bit.tobit(0xedb88320)

local function crc32_bytes(s)
  local crc = -1
  for i = 1, #s do
    crc = bit.bxor(crc, s:byte(i))
    for _ = 1, 8 do
      if bit.band(crc, 1) ~= 0 then
        crc = bit.bxor(bit.rshift(crc, 1), CRC_POLY)
      else
        crc = bit.rshift(crc, 1)
      end
    end
  end
  return bit.bnot(crc)
end

local function put_u32(s, off0, v)
  local b1 = bit.band(v, 0xFF)
  local b2 = bit.band(bit.rshift(v, 8), 0xFF)
  local b3 = bit.band(bit.rshift(v, 16), 0xFF)
  local b4 = bit.band(bit.rshift(v, 24), 0xFF)
  return s:sub(1, off0) .. string.char(b1, b2, b3, b4) .. s:sub(off0 + 5)
end

local function preq_span(s)
  if type(s) ~= "string" or #s < 48 then return nil end
  local plen = u32(s, 12)
  if 48 + plen ~= #s then return nil end
  local base = 48
  local nblocks = u32(s, base + 4)
  local ninsns = u32(s, base + 8)
  local nphis = u32(s, base + 12)
  local nphiargs = u32(s, base + 16)
  local npreds = u32(s, base + 20)
  local nconsts = u32(s, base + 24)
  local nopargs = u32(s, base + 32)
  local nparams = u32(s, 28)
  local poff = base + 11 * 4 + nblocks * 11 * 4 + ninsns * 7 * 4 +
               nphis * 4 * 4 + nphiargs * 4 + npreds * 4 +
               nconsts * 16 + nopargs * 4
  if nparams < 1 or poff + nparams > 48 + plen then return nil end
  return poff, nparams
end

local function mutate_preq_byte_keep_crc(s, param_index, newval)
  local poff, nparams = preq_span(s)
  if not poff or param_index < 1 or param_index > nparams then return nil end
  local pos = poff + param_index
  local old = s:byte(pos)
  local b = s:sub(1, pos - 1) .. string.char(newval) .. s:sub(pos + 1)
  local plen = u32(b, 12)
  local crc = crc32_bytes(b:sub(49, 48 + plen))
  return put_u32(b, 16, crc), old, pos
end

local function fresh_fn(label, src)
  return L.fresh(probe, label, src)[1]
end

local function make_prepare(meta)
  return function(vals, _o1, dmeta)
    local f = vals[1]
    meta.f = f
    meta.i0 = debug.getinfo(f, "S")
    meta.dump0 = string.dump(f)
    local okc, res, cerr = L.compile_entry(f)
    meta.okc = okc; meta.res = res; meta.cerr = cerr
    L.record_compile(dmeta, f, okc, res, cerr)
    meta.i1 = debug.getinfo(f, "S")
    meta.dump1 = string.dump(f)
    return nil
  end
end

local function s2_runner(vals)
  local f = vals[1]
  local t1 = { foo = 1, bar = "tag" }
  local r1 = L.pcall_capture(f, t1, 3)
  local s1 = L.stable(t1, {}, 0)
  local t2 = { foo = 10, bar = "other" }
  local r2 = L.pcall_capture(f, t2, 2)
  local s2 = L.stable(t2, {}, 0)
  return "r1=" .. r1 .. "|s1=" .. s1 .. "|r2=" .. r2 .. "|s2=" .. s2
end

local function v4_runner(vals)
  local f = vals[1]
  local t1 = { 0 }
  local a1, b1, c1 = f(t1, 4)
  local t2 = { 10 }
  local a2, b2, c2 = f(t2, 7)
  return "a1=" .. tostring(a1) .. "|b1=" .. tostring(b1) ..
         "|c1=" .. tostring(c1) .. "|t1=" .. L.stable(t1, {}, 0) ..
         "|a2=" .. tostring(a2) .. "|b2=" .. tostring(b2) ..
         "|c2=" .. tostring(c2) .. "|t2=" .. L.stable(t2, {}, 0)
end

local function v5_runner(vals)
  local f = vals[1]
  return "r1=" .. tostring(f(10)) .. "|r2=" .. tostring(f(100))
end

local function s1_runner(vals)
  local f = vals[1]
  local t1 = { 10 }
  local r1 = L.pcall_capture(f, t1, 3)
  local s1 = L.stable(t1, {}, 0)
  local t2 = { 0 }
  local r2 = L.pcall_capture(f, t2, 2)
  local s2 = L.stable(t2, {}, 0)
  return "r1=" .. r1 .. "|s1=" .. s1 .. "|r2=" .. r2 .. "|s2=" .. s2
end

local function adv_runner(vals)
  local f = vals[1]
  local t1 = { foo = 0 }
  local r1 = L.pcall_capture(f, t1)
  local st1 = L.stable(t1, {}, 0)
  local t2 = { foo = 5 }
  local r2 = L.pcall_capture(f, t2)
  local st2 = L.stable(t2, {}, 0)
  return "r1=" .. r1 .. "|s1=" .. st1 .. "|r2=" .. r2 .. "|s2=" .. st2
end

-- S9/P10: legacy v4 blob fresh preload cannot activate S2 entry; direct
-- execution stays bytecode; later S2 opt-in works cleanly.
L.guard(probe, "legacy_v4_no_s2", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      local blob, derr = L.xi.dump(f)
      meta.blob = blob; meta.derr = derr
      meta.hdr = blob_header(blob)
      local g = fresh_fn("p10_v4s2_g", SRC_V4)
      meta.g = g
      meta.gdump0 = string.dump(g)
      local s0 = L.entry_stats()
      local okp, rp, perr = pcall(L.xi.preload, g, blob)
      local s1 = L.entry_stats()
      meta.okp = okp; meta.rp = rp; meta.perr = perr
      meta.preload_d = L.stats_delta(s1, s0)
      meta.gdump1 = string.dump(g)
      meta.blob_after_pre, meta.blob_after_pre_err = L.xi.dump(g)
      local g0 = L.entry_stats()
      meta.gsem = L.pcall_capture(g, { 0 }, 3)
      local g1 = L.entry_stats()
      meta.g_run_d = L.stats_delta(g1, g0)
      local o0 = L.entry_stats()
      local okc, res, cerr = L.compile_entry(g)
      local o1 = L.entry_stats()
      meta.g_opt = { okc = okc, res = res, cerr = cerr,
                     delta = L.stats_delta(o1, o0) }
      local a0 = L.entry_stats()
      meta.g_opt_sem = L.pcall_capture(g, { 0 }, 3)
      local a1 = L.entry_stats()
      meta.g_opt_run_d = L.stats_delta(a1, a0)
      meta.blob2, meta.blob2_err = L.xi.dump(g)
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "s9_v4_no_s2", SRC_V4, v4_runner, prepare)
  L.sem(probe, "legacy_v4_no_s2_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local h = meta.hdr
  local hdr_ok = hdr_v4(h)
  local preload_ok = meta.okp == true and meta.rp == true
  local fresh_no_entry = entry_zero_all(meta.preload_d or {}) and
                         entry_zero_all(meta.g_run_d or {}) and
                         meta.gsem == "OK:n=3:6,3,4"
  local gdump_ok = meta.gdump0 == meta.gdump1
  local blob_pre_ok = type(meta.blob) == "string" and meta.blob ~= "" and
                      meta.blob_after_pre == meta.blob
  local blob_reopt_ok = meta.blob2 == meta.blob
  local unchanged = gdump_ok and blob_pre_ok and blob_reopt_ok
  local d = dm.d_run.entry
  local no_entry = entry_zero_all(d)
  local pass = sem_ok and hdr_ok and preload_ok and fresh_no_entry and unchanged and no_entry
  L.crit(probe, "S9", "legacy_v4_blob_no_s2_activation", pass,
    "sem=" .. tostring(sem_ok) .. ";hdr=" .. L.enc(hdr_str(h)) ..
    ";preload=" .. tostring(preload_ok) ..
    ";fresh_no_entry=" .. tostring(fresh_no_entry) ..
    ";unchanged=" .. tostring(unchanged) ..
    ";gdump=" .. tostring(gdump_ok) .. ";blob_pre=" .. tostring(blob_pre_ok) ..
    ";blob_reopt=" .. tostring(blob_reopt_ok) ..
    ";blob_after_pre_err=" .. L.enc(tostring(meta.blob_after_pre_err or "")) ..
    ";blob2_err=" .. L.enc(tostring(meta.blob2_err or "")) ..
    ";g_run_d=" .. L.fmt_entry(meta.g_run_d) ..
    ";d_run=" .. L.fmt_entry(d) .. ";perr=" .. tostring(meta.perr))
  L.crit(probe, "S11", "legacy_v4_blob_sidecar_no_entry",
    sem_ok and hdr_ok and preload_ok and fresh_no_entry and unchanged and no_entry,
    "sem=" .. tostring(sem_ok) .. ";hdr=" .. L.enc(hdr_str(h)) ..
    ";preload=" .. tostring(preload_ok) ..
    ";fresh_no_entry=" .. tostring(fresh_no_entry) ..
    ";unchanged=" .. tostring(unchanged) .. ";d_run=" .. L.fmt_entry(d))
  local opt = meta.g_opt or {}
  local opt_ok = opt.okc == true and opt.res == meta.g and
                 entry_exact(opt.delta or {}, { compiled = 1 }) and
                 entry_exact(meta.g_opt_run_d or {}, { executed = 1 }) and
                 meta.g_opt_sem == "OK:n=3:6,3,4" and
                 type(meta.blob2) == "string" and meta.blob2 == meta.blob and
                 (meta.blob2_err == nil or meta.blob2_err == "")
  L.crit(probe, "P12", "legacy_v4_preload_reoptin_s2_clean", opt_ok,
    "okc=" .. tostring(opt.okc) .. ";delta=" .. L.fmt_entry(opt.delta) ..
    ";run_d=" .. L.fmt_entry(meta.g_opt_run_d) ..
    ";sem=" .. tostring(meta.g_opt_sem) .. ";cerr=" .. tostring(opt.cerr))
  L.sem(probe, "candonly_v4_s2_header",
    hdr_str(h) .. "|fresh_no_entry=" .. tostring(fresh_no_entry) ..
    "|preload=" .. tostring(meta.rp) .. "|d_run_zero=" .. tostring(no_entry))
end)

-- S9/P10: legacy v5 callframe blob cannot activate S2 entry on fresh preload.
L.guard(probe, "legacy_v5_no_s2", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      if not (L.xi_jit and type(L.xi_jit.compile_callframe) == "function" and
              type(L.xi_jit.preload_callframe) == "function") then
        meta.err = "xi.jit callframe API missing"
        return nil
      end
      local okc, res, cerr = pcall(L.xi_jit.compile_callframe, f)
      meta.okc = okc and (res == f or res == true)
      meta.cerr = cerr
      local blob, derr = L.xi.dump(f)
      meta.blob = blob; meta.derr = derr
      meta.hdr = blob_header(blob)
      local g = fresh_fn("p10_v5s2_g", SRC_V5)
      meta.g = g
      meta.gdump0 = string.dump(g)
      local s0 = L.entry_stats()
      local okp, rp, perr = pcall(L.xi_jit.preload_callframe, g, blob)
      local s1 = L.entry_stats()
      meta.okp = okp; meta.rp = rp; meta.perr = perr
      meta.preload_d = L.stats_delta(s1, s0)
      meta.gdump1 = string.dump(g)
      local g0 = L.entry_stats()
      meta.gsem = L.pcall_capture(g, 10)
      local g1 = L.entry_stats()
      meta.g_run_d = L.stats_delta(g1, g0)
      local blob2 = select(1, L.xi.dump(g))
      meta.blob2 = blob2
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "s9_v5_no_s2", SRC_V5, v5_runner, prepare)
  L.sem(probe, "legacy_v5_no_s2_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local h = meta.hdr
  local hdr_ok = hdr_v5(h)
  local preload_ok = meta.okp == true and (meta.rp == true or meta.rp == meta.g)
  local no_entry = entry_zero_all(meta.preload_d or {}) and
                   entry_zero_all(meta.g_run_d or {}) and
                   entry_zero_all(dm.d_run.entry or {})
  local unchanged = meta.gdump0 == meta.gdump1 and type(meta.blob) == "string" and
                    meta.blob2 == meta.blob
  local pass = meta.okc == true and sem_ok and hdr_ok and preload_ok and
               no_entry and unchanged
  L.crit(probe, "S9", "legacy_v5_blob_no_s2_activation", pass,
    "okc=" .. tostring(meta.okc) .. ";sem=" .. tostring(sem_ok) ..
    ";hdr=" .. L.enc(hdr_str(h)) .. ";preload=" .. tostring(meta.rp) ..
    ";no_entry=" .. tostring(no_entry) ..
    ";pre_run=" .. L.fmt_entry(meta.preload_d) ..
    ";g_run=" .. L.fmt_entry(meta.g_run_d) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry) ..
    ";cerr=" .. tostring(meta.cerr) .. ";perr=" .. tostring(meta.perr) ..
    ";err=" .. tostring(meta.err))
  L.crit(probe, "S11", "legacy_v5_blob_sidecar_no_entry",
    pass and no_entry and unchanged,
    "okc=" .. tostring(meta.okc) .. ";hdr=" .. L.enc(hdr_str(h)) ..
    ";no_entry=" .. tostring(no_entry) .. ";unchanged=" .. tostring(unchanged) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.crit(probe, "P10", "legacy_v5_fresh_preload_no_entry", pass and no_entry,
    "no_entry=" .. tostring(no_entry) .. ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.sem(probe, "candonly_v5_s2_header",
    hdr_str(h) .. "|preload=" .. tostring(meta.rp == true or meta.rp == meta.g) ..
    "|entry_exec=" .. tostring((meta.g_run_d or {}).executed or 0))
end)

-- S9/P12/P10: S2 runtime marker is never serialized; same-blob preload clears
-- S2 marker with blob/bytecode identity preserved; failed fresh preload cannot
-- activate; re-opt-in and idempotence cycle clean.
L.guard(probe, "s2_marker_preload_clear", function()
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
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      L.record_compile(dmeta, f, okc, res, cerr)
      local c1 = L.entry_stats()
      meta.d_compile = L.stats_delta(c1, c0)
      meta.i1 = debug.getinfo(f, "S")
      meta.dump1 = string.dump(f)
      local blob, derr = L.xi.dump(f)
      meta.blob = blob; meta.derr = derr
      meta.hdr = blob_header(meta.blob)
      local a0 = L.entry_stats()
      meta.pre_sem = L.pcall_capture(f, { foo = 1, bar = "tag" }, 2)
      local a1 = L.entry_stats()
      meta.pre_delta = L.stats_delta(a1, a0)
      meta.blob_same = select(1, L.xi.dump(f))
      local p0 = L.entry_stats()
      local okp, rp, perr = pcall(L.xi.preload, f, meta.blob)
      local p1 = L.entry_stats()
      meta.preload = { okp = okp, rp = rp, perr = perr }
      meta.preload_d = L.stats_delta(p1, p0)
      meta.blob_after = select(1, L.xi.dump(f))
      meta.hdr_after = blob_header(meta.blob_after)
      local b0 = L.entry_stats()
      meta.post_sem = L.pcall_capture(f, { foo = 1, bar = "tag" }, 2)
      local b1 = L.entry_stats()
      meta.post_d = L.stats_delta(b1, b0)
      -- Re-opt-in after clear, execute, idempotent repeat, clear again.
      local r0 = L.entry_stats()
      local ok2, res2, cerr2 = L.compile_entry(f)
      local r1 = L.entry_stats()
      meta.reopt = { okc = ok2, res = res2, cerr = cerr2,
                     delta = L.stats_delta(r1, r0) }
      local e0 = L.entry_stats()
      meta.re_sem = L.pcall_capture(f, { foo = 10, bar = "other" }, 2)
      local e1 = L.entry_stats()
      meta.re_d = L.stats_delta(e1, e0)
      local i0 = L.entry_stats()
      local ok3, res3, cerr3 = L.compile_entry(f)
      local i1 = L.entry_stats()
      meta.idem = { okc = ok3, res = res3, cerr = cerr3,
                    delta = L.stats_delta(i1, i0) }
      local p2 = L.entry_stats()
      local okp2, rp2, perr2 = pcall(L.xi.preload, f, meta.blob)
      local p3 = L.entry_stats()
      meta.preload2 = { okp = okp2, rp = rp2, perr = perr2,
                        delta = L.stats_delta(p3, p2) }
      local b2 = L.entry_stats()
      meta.post2_sem = L.pcall_capture(f, { foo = 1, bar = "tag" }, 2)
      local b3 = L.entry_stats()
      meta.post2_d = L.stats_delta(b3, b2)
      meta.blob_post = select(1, L.xi.dump(f))
      meta.hdr_post = blob_header(meta.blob_post)
      -- Fresh function preload cannot activate S2 entry; re-opt-in works.
      local g = fresh_fn("p10_s2_fresh_g", SRC_S2)
      meta.g = g
      meta.gdump0 = string.dump(g)
      local gp0 = L.entry_stats()
      local okgp, rgp, gperr = pcall(L.xi.preload, g, meta.blob)
      local gp1 = L.entry_stats()
      meta.gpreload = { okp = okgp, rp = rgp, perr = gperr,
                        delta = L.stats_delta(gp1, gp0) }
      meta.gdump1 = string.dump(g)
      local g0 = L.entry_stats()
      meta.g_sem = L.pcall_capture(g, { foo = 1, bar = "tag" }, 3)
      local g1 = L.entry_stats()
      meta.g_run_d = L.stats_delta(g1, g0)
      local go0 = L.entry_stats()
      local gok, gres, gcerr = L.compile_entry(g)
      local go1 = L.entry_stats()
      meta.gopt = { okc = gok, res = gres, cerr = gcerr,
                    delta = L.stats_delta(go1, go0) }
      local ga0 = L.entry_stats()
      meta.g_opt_sem = L.pcall_capture(g, { foo = 1, bar = "tag" }, 3)
      local ga1 = L.entry_stats()
      meta.g_opt_run_d = L.stats_delta(ga1, ga0)
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "s9_s2_preload_clear", SRC_S2,
                                s2_runner, prepare)
  L.sem(probe, "s2_marker_preload_clear_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local h = meta.hdr
  local hdr_ok = hdr_v4(h) and hdr_v4(meta.hdr_after) and
                 hdr_v4(meta.hdr_post)
  local blob_ok = type(meta.blob) == "string" and meta.blob ~= "" and
                  meta.blob == meta.blob_same and
                  meta.blob_after == meta.blob and
                  meta.blob_post == meta.blob
  local preload = meta.preload or {}
  local preload_ok = preload.okp == true and preload.rp == true and
                     meta.dump0 == meta.dump1 and
                     meta.gdump0 == meta.gdump1 and
                     meta.i0 and meta.i1 and meta.i0.linedefined == meta.i1.linedefined and
                     meta.i0.lastlinedefined == meta.i1.lastlinedefined
  local pre_active = meta.okc == true and meta.res == meta.f and
                     entry_exact(meta.d_compile or {}, { compiled = 1 }) and
                     entry_exact(meta.pre_delta or {}, { executed = 1 }) and
                     meta.pre_sem == "OK:n=3:9,3,\"tag\""
  local post_cleared = entry_zero_all(meta.post_d or {}) and
                       meta.post_sem == "OK:n=3:9,3,\"tag\"" and
                       entry_zero_all(meta.preload_d or {}) and
                       entry_zero_all(meta.post2_d or {}) and
                       meta.post2_sem == "OK:n=3:9,3,\"tag\""
  local clear2 = meta.preload2 or {}
  local clear2_ok = clear2.okp == true and clear2.rp == true and
                    entry_zero_all(clear2.delta or {})
  local reopt = meta.reopt or {}
  local idem = meta.idem or {}
  local reopt_ok = reopt.okc == true and reopt.res == meta.f and
                   entry_exact(reopt.delta or {}, { compiled = 1 }) and
                   entry_exact(meta.re_d or {}, { executed = 1 }) and
                   meta.re_sem == "OK:n=3:7,12,\"other\"" and
                   idem.okc == true and idem.res == meta.f and
                   entry_zero_all(idem.delta or {})
  local gpre = meta.gpreload or {}
  local g_fresh_reject = gpre.okp == true and
                         (gpre.rp == nil or gpre.rp == false) and
                         type(gpre.perr) == "string" and #gpre.perr > 0
  local g_ok = g_fresh_reject and
               entry_zero_all(gpre.delta or {}) and
               meta.gdump0 == meta.gdump1 and
               entry_zero_all(meta.g_run_d or {}) and
               meta.g_sem == "OK:n=3:15,4,\"tag\""
  local gopt = meta.gopt or {}
  local g_reopt_ok = gopt.okc == true and gopt.res == meta.g and
                     entry_exact(gopt.delta or {}, { compiled = 1 }) and
                     entry_exact(meta.g_opt_run_d or {}, { executed = 1 }) and
                     meta.g_opt_sem == "OK:n=3:15,4,\"tag\""
  local drun_zero = entry_zero_all(dm.d_run.entry or {})
  local pass_clear = sem_ok and hdr_ok and blob_ok and preload_ok and
                     pre_active and post_cleared and clear2_ok and
                     reopt_ok and drun_zero
  L.crit(probe, "S9", "same_blob_preload_clears_s2_marker", pass_clear,
    "sem=" .. tostring(sem_ok) .. ";hdr=" .. L.enc(hdr_str(h)) ..
    ";hdr_after=" .. L.enc(hdr_str(meta.hdr_after)) ..
    ";blob_ok=" .. tostring(blob_ok) .. ";preload=" .. tostring(preload_ok) ..
    ";pre_active=" .. tostring(pre_active) ..
    ";post_cleared=" .. tostring(post_cleared) ..
    ";clear2=" .. tostring(clear2_ok) .. ";reopt=" .. tostring(reopt_ok) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry) ..
    ";pre_d=" .. L.fmt_entry(meta.pre_delta) ..
    ";post_d=" .. L.fmt_entry(meta.post_d) ..
    ";err=" .. tostring(preload.perr))
  L.crit(probe, "P12", "s2_reoptin_after_preload_clean",
    pass_clear and reopt_ok and clear2_ok,
    "reopt=" .. tostring(reopt_ok) .. ";clear2=" .. tostring(clear2_ok) ..
    ";re_d=" .. L.fmt_entry(meta.re_d) ..
    ";idem=" .. L.fmt_entry(idem.delta) ..
    ";re_sem=" .. tostring(meta.re_sem))
  L.crit(probe, "P10", "s2_blob_flags_zero_and_no_activation",
    sem_ok and hdr_ok and blob_ok and g_ok and g_reopt_ok and drun_zero,
    "sem=" .. tostring(sem_ok) .. ";hdr_ok=" .. tostring(hdr_ok) ..
    ";blob_ok=" .. tostring(blob_ok) .. ";g_ok=" .. tostring(g_ok) ..
    ";g_reopt=" .. tostring(g_reopt_ok) ..
    ";g_d=" .. L.fmt_entry(meta.g_run_d) ..
    ";g_opt_d=" .. L.fmt_entry(meta.gopt and meta.gopt.delta or {}) ..
    ";g_reject=" .. tostring(g_fresh_reject) ..
    ";g_perr=" .. L.enc(tostring(gpre.perr or "")) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.info(probe, "s2_preload_clear_meta",
    "blob_len=" .. tostring(type(meta.blob) == "string" and #meta.blob or -1) ..
    "|pre=" .. L.fmt_entry(meta.pre_delta) ..
    "|post=" .. L.fmt_entry(meta.post_d) ..
    "|g=" .. L.fmt_entry(meta.g_run_d))
  L.sem(probe, "candonly_s2_preload_clear",
    "hdr=" .. L.enc(hdr_str(meta.hdr_after)) ..
    "|preload=" .. tostring(preload.rp == true) ..
    "|pre_exec=" .. tostring((meta.pre_delta or {}).executed or 0) ..
    "|post_exec=" .. tostring((meta.post_d or {}).executed or 0) ..
    "|reopt=" .. tostring(reopt_ok) .. "|fresh_preload=" .. tostring(gpre.rp == true) ..
    "|fresh_exec=" .. tostring((meta.g_run_d or {}).executed or 0) ..
    "|fresh_reopt=" .. tostring(g_reopt_ok))
end)

-- S9/P10/P12: a constant-bound generalized string-key S2 blob is accepted by
-- fresh legacy preload as a legacy sidecar with no S2 entry activation; it
-- executes bytecode-only until S2 opt-in, re-opt-in attaches once, and a
-- same-blob preload afterward clears the S2 marker preserving blob identity.
L.guard(probe, "fresh_generalized_preload", function()
  if L.is_oracle then return end
  local m = {}
  local f = fresh_fn("s9_fresh_loop_f", SRC_ADV)
  m.f = f
  local c0 = L.entry_stats()
  local okc, res, cerr = L.compile_entry(f)
  local c1 = L.entry_stats()
  m.compile = { okc = okc, res = res, cerr = cerr,
               delta = L.stats_delta(c1, c0) }
  m.blob, m.derr = L.xi.dump(f)
  m.hdr = blob_header(m.blob)
  local g = fresh_fn("s9_fresh_loop_g", SRC_ADV)
  m.g = g
  m.gdump0 = string.dump(g)
  local p0 = L.entry_stats()
  local okp, rp, perr = pcall(L.xi.preload, g, m.blob)
  local p1 = L.entry_stats()
  m.pre = { okp = okp, rp = rp, perr = perr,
            delta = L.stats_delta(p1, p0) }
  m.gdump1 = string.dump(g)
  local r0 = L.entry_stats()
  m.run1 = adv_runner({ g })
  local r1 = L.entry_stats()
  m.run1_d = L.stats_delta(r1, r0)
  local o0 = L.entry_stats()
  local gok, gres, gcerr = L.compile_entry(g)
  local o1 = L.entry_stats()
  m.reopt = { okc = gok, res = gres, cerr = gcerr,
              delta = L.stats_delta(o1, o0) }
  local u0 = L.entry_stats()
  m.run2 = adv_runner({ g })
  local u1 = L.entry_stats()
  m.run2_d = L.stats_delta(u1, u0)
  local q0 = L.entry_stats()
  local okp2, rp2, perr2 = pcall(L.xi.preload, g, m.blob)
  local q1 = L.entry_stats()
  m.clear = { okp = okp2, rp = rp2, perr = perr2,
              delta = L.stats_delta(q1, q0) }
  local v0 = L.entry_stats()
  m.run3 = adv_runner({ g })
  local v1 = L.entry_stats()
  m.run3_d = L.stats_delta(v1, v0)
  m.blob2, m.derr2 = L.xi.dump(g)
  local comp = m.compile or {}
  local pre = m.pre or {}
  local reopt = m.reopt or {}
  local clear = m.clear or {}
  local base_ok = comp.okc == true and comp.res == f and
                  entry_exact(comp.delta or {}, { compiled = 1 }) and
                  hdr_v4(m.hdr) and type(m.blob) == "string"
  local pre_ok = pre.okp == true and pre.rp == true and
                 m.gdump0 == m.gdump1 and
                 entry_zero_all(pre.delta or {}) and
                 entry_zero_all(m.run1_d or {}) and m.run1 == ADV_EXPECT
  local reopt_ok = reopt.okc == true and reopt.res == g and
                   entry_exact(reopt.delta or {}, { compiled = 1 }) and
                   entry_exact(m.run2_d or {}, { executed = 2 }) and
                   m.run2 == ADV_EXPECT
  local clear_ok = clear.okp == true and clear.rp == true and
                   entry_zero_all(clear.delta or {}) and
                   entry_zero_all(m.run3_d or {}) and m.run3 == ADV_EXPECT and
                   m.blob2 == m.blob
  L.crit(probe, "S9", "fresh_generalized_blob_preload_clear_identity",
    base_ok and pre_ok and reopt_ok and clear_ok,
    "base=" .. tostring(base_ok) .. ";pre=" .. tostring(pre_ok) ..
    ";reopt=" .. tostring(reopt_ok) .. ";clear=" .. tostring(clear_ok) ..
    ";pre_rp=" .. tostring(pre.rp) .. ";pre_err=" .. L.enc(tostring(pre.perr or "")) ..
    ";clear_rp=" .. tostring(clear.rp) .. ";clear_err=" .. L.enc(tostring(clear.perr or "")) ..
    ";run1_d=" .. L.fmt_entry(m.run1_d) ..
    ";run2_d=" .. L.fmt_entry(m.run2_d) ..
    ";run3_d=" .. L.fmt_entry(m.run3_d) ..
    ";derr=" .. L.enc(tostring(m.derr2 or "")))
  L.crit(probe, "P10", "fresh_generalized_preload_no_activation",
    base_ok and pre_ok,
    "base=" .. tostring(base_ok) .. ";pre=" .. tostring(pre_ok) ..
    ";run1_d=" .. L.fmt_entry(m.run1_d) ..
    ";run1=" .. L.enc(tostring(m.run1 or "")))
  L.crit(probe, "P12", "fresh_generalized_reoptin_clean",
    reopt_ok and clear_ok,
    "reopt=" .. tostring(reopt_ok) .. ";clear=" .. tostring(clear_ok) ..
    ";run2_d=" .. L.fmt_entry(m.run2_d) ..
    ";run3_d=" .. L.fmt_entry(m.run3_d) ..
    ";blob_equal=" .. tostring(m.blob2 == m.blob))
  L.sem(probe, "candonly_fresh_generalized_preload",
    "preload=" .. tostring(pre.rp == true) ..
    "|no_activation=" .. tostring(pre_ok) ..
    "|reopt=" .. tostring(reopt_ok) ..
    "|clear=" .. tostring(clear_ok) ..
    "|dump=" .. tostring(m.blob2 == m.blob) ..
    "|run=" .. L.enc(tostring(m.run2 or "")))
end)

-- S9/P12/P10: legacy S1 marker is cleared by same-blob preload while S2 stays
-- inactive; after clear S2 opt-in works cleanly on the same function; S2
-- marker itself then clears; legacy/S2 counters remain isolated.
L.guard(probe, "legacy_s1_preload_clear", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      if not (L.legacy_api and L.legacy_stats_fn) then
        meta.err = "legacy xi.m11 missing"
        return nil
      end
      local l0 = legacy_snapshot()
      local okc, res, cerr = pcall(L.legacy_api, f)
      local l1 = legacy_snapshot()
      meta.s1_opt = { okc = okc, res = res, cerr = cerr,
                      delta = legacy_delta(l1, l0) }
      meta.blob = select(1, L.xi.dump(f))
      meta.hdr = blob_header(meta.blob)
      meta.dump0 = string.dump(f)
      local a0 = legacy_snapshot()
      local s2a0 = L.entry_stats()
      meta.s1_pre_sem = L.pcall_capture(f, { 10 }, 3)
      local a1 = legacy_snapshot()
      local s2a1 = L.entry_stats()
      meta.s1_pre_ld = legacy_delta(a1, a0)
      meta.s1_pre_s2d = L.stats_delta(s2a1, s2a0)
      local p0 = legacy_snapshot()
      local okp, rp, perr = pcall(L.xi.preload, f, meta.blob)
      meta.preload = { okp = okp, rp = rp, perr = perr }
      local p1 = legacy_snapshot()
      meta.pre_l_d = legacy_delta(p1, p0)
      meta.blob_after, meta.blob_after_err = L.xi.dump(f)
      meta.dump1 = string.dump(f)
      local b0 = legacy_snapshot()
      local s2b0 = L.entry_stats()
      meta.s1_post_sem = L.pcall_capture(f, { 10 }, 3)
      local b1 = legacy_snapshot()
      local s2b1 = L.entry_stats()
      meta.s1_post_ld = legacy_delta(b1, b0)
      meta.s1_post_s2d = L.stats_delta(s2b1, s2b0)
      -- Legacy re-opt-in works, then same-blob preload clears again.
      local r0 = legacy_snapshot()
      local okr, resr, cerrr = pcall(L.legacy_api, f)
      local r1 = legacy_snapshot()
      meta.s1_reopt = { okc = okr, res = resr, cerr = cerrr,
                        delta = legacy_delta(r1, r0) }
      local rr0 = legacy_snapshot()
      meta.s1_re_sem = L.pcall_capture(f, { 0 }, 2)
      local rr1 = legacy_snapshot()
      meta.s1_re_ld = legacy_delta(rr1, rr0)
      local p2 = legacy_snapshot()
      local okp2, rp2, perr2 = pcall(L.xi.preload, f, meta.blob)
      meta.preload2 = { okp = okp2, rp = rp2, perr = perr2 }
      local p3 = legacy_snapshot()
      meta.pre_l2_d = legacy_delta(p3, p2)
      -- Now S2 opt-in on cleared numeric function must work cleanly.
      local c0 = L.entry_stats()
      local ok2, res2, cerr2 = L.compile_entry(f)
      local c1 = L.entry_stats()
      meta.s2_opt = { okc = ok2, res = res2, cerr = cerr2,
                      delta = L.stats_delta(c1, c0) }
      meta.dump_after_s2, meta.err_after_s2 = L.xi.dump(f)
      local s0 = L.entry_stats()
      local sl0 = legacy_snapshot()
      meta.s2_sem = L.pcall_capture(f, { 10 }, 3)
      local s1 = L.entry_stats()
      local sl1 = legacy_snapshot()
      meta.s2_run_d = L.stats_delta(s1, s0)
      meta.s2_run_legacy_d = legacy_delta(sl1, sl0)
      local p4 = legacy_snapshot()
      local s4 = L.entry_stats()
      local okp4, rp4, perr4 = pcall(L.xi.preload, f, meta.blob)
      local p5 = legacy_snapshot()
      local s5 = L.entry_stats()
      meta.preload4 = { okp = okp4, rp = rp4, perr = perr4 }
      meta.pre4_l_d = legacy_delta(p5, p4)
      meta.pre4_s2_d = L.stats_delta(s5, s4)
      local b2 = legacy_snapshot()
      local sb2 = L.entry_stats()
      meta.final_sem = L.pcall_capture(f, { 10 }, 3)
      local b3 = legacy_snapshot()
      local sb3 = L.entry_stats()
      meta.final_ld = legacy_delta(b3, b2)
      meta.final_s2d = L.stats_delta(sb3, sb2)
      meta.blob_final, meta.err_final = L.xi.dump(f)
      meta.hdr_final = blob_header(meta.blob_final)
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "s9_legacy_s1_clear", SRC_S1,
                                s1_runner, prepare)
  L.sem(probe, "legacy_s1_preload_clear_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local h = meta.hdr
  local hdr_ok = hdr_v4(h) and hdr_v4(meta.hdr_final)
  local blob_after_ok = meta.blob_after == meta.blob
  local blob_final_ok = meta.blob_final == meta.blob
  local blob_ok = type(meta.blob) == "string" and meta.blob ~= "" and
                  blob_after_ok and blob_final_ok
  local s1opt = meta.s1_opt or {}
  local active_ok = s1opt.okc == true and s1opt.res == meta.f and
                    (s1opt.delta.compiled or 0) >= 1 and
                    entry_exact(meta.s1_pre_ld or {}, { executed = 1 }) and
                    meta.s1_pre_sem == "OK:n=2:6,13" and
                    entry_zero_all(meta.s1_pre_s2d or {})
  local pre = meta.preload or {}
  local preload_ok = pre.okp == true and pre.rp == true and
                     meta.dump0 == meta.dump1 and
                     entry_zero_all(meta.pre_l_d or {}) and
                     entry_zero_all(meta.s1_post_ld or {}) and
                     entry_zero_all(meta.s1_post_s2d or {}) and
                     meta.s1_post_sem == "OK:n=2:6,13"
  local reopt = meta.s1_reopt or {}
  local s1_reopt_ok = reopt.okc == true and reopt.res == meta.f and
                      entry_exact(reopt.delta or {}, { compiled = 1 }) and
                      entry_exact(meta.s1_re_ld or {}, { executed = 1 }) and
                      meta.s1_re_sem == "OK:n=2:3,2"
  local pre2 = meta.preload2 or {}
  local clear2_ok = pre2.okp == true and pre2.rp == true and
                    entry_zero_all(meta.pre_l2_d or {})
  local s2opt = meta.s2_opt or {}
  local s2_ok = s2opt.okc == true and s2opt.res == meta.f and
                entry_exact(s2opt.delta or {}, { compiled = 1 }) and
                entry_exact(meta.s2_run_d or {}, { executed = 1 }) and
                entry_zero_all(meta.s2_run_legacy_d or {}) and
                meta.s2_sem == "OK:n=2:6,13" and
                type(meta.dump_after_s2) == "string" and
                meta.dump_after_s2 == meta.blob and
                (meta.err_after_s2 == nil or meta.err_after_s2 == "")
  local pre4 = meta.preload4 or {}
  local final_clear = pre4.okp == true and pre4.rp == true and
                      entry_zero_all(meta.pre4_l_d or {}) and
                      entry_zero_all(meta.pre4_s2_d or {}) and
                      entry_zero_all(meta.final_ld or {}) and
                      entry_zero_all(meta.final_s2d or {}) and
                      meta.final_sem == "OK:n=2:6,13" and
                      entry_zero_all(dm.d_run.entry or {})
  local pass = sem_ok and hdr_ok and blob_ok and active_ok and preload_ok and
               s1_reopt_ok and clear2_ok and s2_ok and final_clear
  L.crit(probe, "S9", "same_blob_preload_clears_s1_marker", pass,
    "sem=" .. tostring(sem_ok) .. ";hdr=" .. L.enc(hdr_str(h)) ..
    ";blob=" .. tostring(blob_ok) .. ";blob_after=" .. tostring(blob_after_ok) ..
    ";blob_final=" .. tostring(blob_final_ok) ..
    ";blob_after_err=" .. L.enc(tostring(meta.blob_after_err or "")) ..
    ";err_final=" .. L.enc(tostring(meta.err_final or "")) ..
    ";after_s2_dump_err=" .. L.enc(tostring(meta.err_after_s2 or "")) ..
    ";active=" .. tostring(active_ok) ..
    ";preload=" .. tostring(preload_ok) .. ";s1_reopt=" .. tostring(s1_reopt_ok) ..
    ";clear2=" .. tostring(clear2_ok) .. ";s2=" .. tostring(s2_ok) ..
    ";final=" .. tostring(final_clear) ..
    ";pre4=" .. tostring(pre4.okp) .. "/" .. tostring(pre4.rp) ..
    "/" .. L.enc(tostring(pre4.perr or "")) ..
    ";pre_l=" .. L.fmt_entry(meta.pre_l_d) ..
    ";post_l=" .. L.fmt_entry(meta.s1_post_ld) ..
    ";final_s2=" .. L.fmt_entry(meta.final_s2d))
  L.crit(probe, "P12", "cross_api_after_s1_clear_s2_optin_works",
    pass and s2_ok and final_clear,
    "s2=" .. tostring(s2_ok) .. ";final=" .. tostring(final_clear) ..
    ";s2_d=" .. L.fmt_entry(meta.s2_run_d) ..
    ";s2_legacy_d=" .. L.fmt_entry(meta.s2_run_legacy_d) ..
    ";after_s2_dump_eq=" .. tostring(meta.dump_after_s2 == meta.blob) ..
    ";after_s2_dump_err=" .. L.enc(tostring(meta.err_after_s2 or "")) ..
    ";pre4=" .. tostring(pre4.okp) .. "/" .. tostring(pre4.rp) ..
    "/" .. L.enc(tostring(pre4.perr or "")) ..
    ";err_final=" .. L.enc(tostring(meta.err_final or "")) ..
    ";cerr=" .. tostring(s2opt.cerr))
  L.crit(probe, "S9", "legacy_s1_clear_then_s2_optin_dump_identity",
    sem_ok and s2_ok,
    "sem=" .. tostring(sem_ok) .. ";s2=" .. tostring(s2_ok) ..
    ";after_s2_dump_eq=" .. tostring(meta.dump_after_s2 == meta.blob) ..
    ";after_s2_dump_err=" .. L.enc(tostring(meta.err_after_s2 or "")) ..
    ";cerr=" .. tostring(s2opt.cerr))
  L.crit(probe, "P10", "legacy_s1_preload_clearing_isolated_stats",
    sem_ok and hdr_ok and blob_ok and active_ok and preload_ok and
    s1_reopt_ok and clear2_ok and final_clear and
    entry_zero_all(meta.s1_pre_s2d or {}) and
    entry_zero_all(meta.s1_post_s2d or {}) and
    entry_zero_all(meta.s2_run_legacy_d or {}) and
    entry_zero_all(meta.pre4_l_d or {}) and
    entry_zero_all(meta.pre4_s2_d or {}),
    "preload_ok=" .. tostring(preload_ok) ..
    ";pre2=" .. tostring(clear2_ok) .. ";final=" .. tostring(final_clear) ..
    ";pre4=" .. tostring(pre4.okp) .. "/" .. tostring(pre4.rp) ..
    "/" .. L.enc(tostring(pre4.perr or "")) ..
    ";final_s2d=" .. L.fmt_entry(meta.final_s2d))
  L.sem(probe, "candonly_s1_preload_clear",
    "hdr=" .. L.enc(hdr_str(meta.hdr_final)) ..
    "|s1_pre=" .. tostring((meta.s1_pre_ld or {}).executed or 0) ..
    "|s1_post=" .. tostring((meta.s1_post_ld or {}).executed or 0) ..
    "|s2_opt=" .. tostring(s2_ok) ..
    "|s2_exec=" .. tostring((meta.s2_run_d or {}).executed or 0) ..
    "|final_zero=" .. tostring(final_clear))
end)

-- S9/P10/P12: exact legacy-compatible numeric-loop route (while i <= n with
-- ordered comparison against a parameter) freshly dumped/legacy-preloaded as
-- a zero-flag v4 sidecar, then S2 opt-in; dump and same-blob preload must
-- preserve blob identity and clear the S2 marker/registry, and re-opt-in must
-- attach once cleanly.
L.guard(probe, "s9_legacy_preq_s2_optin", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      local blob, derr = L.xi.dump(f)
      meta.blob = blob; meta.derr = derr
      meta.hdr = blob_header(blob)
      meta.dump0 = string.dump(f)
      local s0 = L.entry_stats()
      local okp0, rp0, perr0 = pcall(L.xi.preload, f, blob)
      local s1 = L.entry_stats()
      meta.pre0 = { okp = okp0, rp = rp0, perr = perr0,
                    delta = L.stats_delta(s1, s0) }
      meta.gdump_after_pre0 = string.dump(f)
      meta.blob_after_pre0, meta.blob_after_pre0_err = L.xi.dump(f)
      local t0 = { 10 }
      local e0 = L.entry_stats()
      meta.r_pre = L.pcall_capture(f, t0, 3)
      local e1 = L.entry_stats()
      meta.st_pre = L.stable(t0, {}, 0)
      meta.pre_run_d = L.stats_delta(e1, e0)
      local o0 = L.entry_stats()
      local okc, res, cerr = L.compile_entry(f)
      local o1 = L.entry_stats()
      meta.opt = { okc = okc, res = res, cerr = cerr,
                   delta = L.stats_delta(o1, o0) }
      local t1 = { 20 }
      local q0 = L.entry_stats()
      meta.r1 = L.pcall_capture(f, t1, 2)
      local q1 = L.entry_stats()
      meta.st1 = L.stable(t1, {}, 0)
      meta.run1_d = L.stats_delta(q1, q0)
      meta.blob_opt, meta.blob_opt_err = L.xi.dump(f)
      local p0 = L.entry_stats()
      local okp1, rp1, perr1 = pcall(L.xi.preload, f, blob)
      local p1 = L.entry_stats()
      meta.clear1 = { okp = okp1, rp = rp1, perr = perr1,
                      delta = L.stats_delta(p1, p0) }
      meta.gdump_after_clear = string.dump(f)
      local t2 = { 30 }
      local a0 = L.entry_stats()
      meta.r2 = L.pcall_capture(f, t2, 2)
      local a1 = L.entry_stats()
      meta.st2 = L.stable(t2, {}, 0)
      meta.run2_d = L.stats_delta(a1, a0)
      meta.blob_final, meta.blob_final_err = L.xi.dump(f)
      local r0 = L.entry_stats()
      local okc2, res2, cerr2 = L.compile_entry(f)
      local r1 = L.entry_stats()
      meta.opt2 = { okc = okc2, res = res2, cerr = cerr2,
                    delta = L.stats_delta(r1, r0) }
      local t3 = { 40 }
      local u0 = L.entry_stats()
      meta.r3 = L.pcall_capture(f, t3, 2)
      local u1 = L.entry_stats()
      meta.st3 = L.stable(t3, {}, 0)
      meta.run3_d = L.stats_delta(u1, u0)
      local z0 = L.entry_stats()
      local okp2, rp2, perr2 = pcall(L.xi.preload, f, blob)
      local z1 = L.entry_stats()
      meta.clear2 = { okp = okp2, rp = rp2, perr = perr2,
                      delta = L.stats_delta(z1, z0) }
      meta.blob_final2, meta.blob_final2_err = L.xi.dump(f)
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "s9_legacy_preq_s2_optin", SRC_V4,
                                v4_runner, prepare)
  L.sem(probe, "legacy_preq_s2_optin_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local h = meta.hdr
  local base_ok = type(meta.blob) == "string" and meta.blob ~= "" and
                  hdr_v4(h) and (meta.derr == nil or meta.derr == "")
  local pre0 = meta.pre0 or {}
  local pre0_ok = pre0.okp == true and pre0.rp == true and
                  entry_zero_all(pre0.delta or {}) and
                  meta.gdump_after_pre0 == meta.dump0 and
                  meta.blob_after_pre0 == meta.blob and
                  (meta.blob_after_pre0_err == nil or meta.blob_after_pre0_err == "")
  local pre_run_ok = entry_zero_all(meta.pre_run_d or {}) and
                     meta.r_pre == "OK:n=3:6,13,4" and meta.st_pre == "{1=13}"
  local opt = meta.opt or {}
  local opt_ok = opt.okc == true and opt.res == meta.f and
                 entry_exact(opt.delta or {}, { compiled = 1 })
  local run1_ok = meta.r1 == "OK:n=3:3,22,3" and meta.st1 == "{1=22}" and
                  entry_exact(meta.run1_d or {}, { executed = 1 })
  local dump_opt_ok = type(meta.blob_opt) == "string" and
                      meta.blob_opt == meta.blob and
                      (meta.blob_opt_err == nil or meta.blob_opt_err == "") and
                      meta.gdump_after_pre0 == meta.dump0
  local clear1 = meta.clear1 or {}
  local clear1_ok = clear1.okp == true and clear1.rp == true and
                    entry_zero_all(clear1.delta or {}) and
                    meta.gdump_after_clear == meta.dump0
  local after_clear_ok = meta.r2 == "OK:n=3:3,32,3" and meta.st2 == "{1=32}" and
                         entry_zero_all(meta.run2_d or {}) and
                         meta.blob_final == meta.blob and
                         (meta.blob_final_err == nil or meta.blob_final_err == "")
  local opt2 = meta.opt2 or {}
  local opt2_ok = opt2.okc == true and opt2.res == meta.f and
                  entry_exact(opt2.delta or {}, { compiled = 1 })
  local run3_ok = meta.r3 == "OK:n=3:3,42,3" and meta.st3 == "{1=42}" and
                  entry_exact(meta.run3_d or {}, { executed = 1 })
  local clear2 = meta.clear2 or {}
  local clear2_ok = clear2.okp == true and clear2.rp == true and
                    entry_zero_all(clear2.delta or {})
  local dump_final_ok = type(meta.blob_final2) == "string" and
                        meta.blob_final2 == meta.blob and
                        (meta.blob_final2_err == nil or meta.blob_final2_err == "") and
                        entry_zero_all(dm.d_run.entry or {})
  local full_ok = sem_ok and base_ok and pre0_ok and pre_run_ok and opt_ok and
                  run1_ok and dump_opt_ok and clear1_ok and after_clear_ok and
                  opt2_ok and run3_ok and clear2_ok and dump_final_ok
  L.crit(probe, "S9", "legacy_preq_s2_optin_dump_preload_identity", full_ok,
    "sem=" .. tostring(sem_ok) .. ";base=" .. tostring(base_ok) ..
    ";pre0=" .. tostring(pre0_ok) .. ";pre_run=" .. tostring(pre_run_ok) ..
    ";opt=" .. tostring(opt_ok) .. ";run1=" .. tostring(run1_ok) ..
    ";dump_opt=" .. tostring(dump_opt_ok) ..
    ";clear1=" .. tostring(clear1_ok) .. ";after_clear=" .. tostring(after_clear_ok) ..
    ";opt2=" .. tostring(opt2_ok) .. ";run3=" .. tostring(run3_ok) ..
    ";clear2=" .. tostring(clear2_ok) .. ";dump_final=" .. tostring(dump_final_ok) ..
    ";hdr=" .. L.enc(hdr_str(h)) ..
    ";pre0_perr=" .. L.enc(tostring(pre0.perr or "")) ..
    ";blob_opt_eq=" .. tostring(meta.blob_opt == meta.blob) ..
    ";blob_opt_err=" .. L.enc(tostring(meta.blob_opt_err or "")) ..
    ";clear1_perr=" .. L.enc(tostring(clear1.perr or "")) ..
    ";clear2_perr=" .. L.enc(tostring(clear2.perr or "")) ..
    ";blob_final_err=" .. L.enc(tostring(meta.blob_final_err or "")) ..
    ";blob_final2_err=" .. L.enc(tostring(meta.blob_final2_err or "")) ..
    ";pre_run_d=" .. L.fmt_entry(meta.pre_run_d) ..
    ";run1_d=" .. L.fmt_entry(meta.run1_d) ..
    ";run2_d=" .. L.fmt_entry(meta.run2_d) ..
    ";run3_d=" .. L.fmt_entry(meta.run3_d) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.crit(probe, "P10", "legacy_preq_fresh_preload_no_entry",
    sem_ok and base_ok and pre0_ok and pre_run_ok,
    "sem=" .. tostring(sem_ok) .. ";base=" .. tostring(base_ok) ..
    ";pre0=" .. tostring(pre0_ok) .. ";pre_run=" .. tostring(pre_run_ok) ..
    ";hdr=" .. L.enc(hdr_str(h)) .. ";pre_err=" .. L.enc(tostring(pre0.perr or "")))
  L.crit(probe, "P12", "legacy_preq_s2_optin_reoptin_clear_clean",
    sem_ok and opt_ok and run1_ok and dump_opt_ok and clear1_ok and
    after_clear_ok and opt2_ok and run3_ok and clear2_ok and dump_final_ok,
    "opt=" .. tostring(opt_ok) .. ";run1=" .. tostring(run1_ok) ..
    ";dump_opt=" .. tostring(dump_opt_ok) .. ";clear1=" .. tostring(clear1_ok) ..
    ";after_clear=" .. tostring(after_clear_ok) .. ";opt2=" .. tostring(opt2_ok) ..
    ";run3=" .. tostring(run3_ok) .. ";clear2=" .. tostring(clear2_ok) ..
    ";dump_final=" .. tostring(dump_final_ok) ..
    ";blob_opt_err=" .. L.enc(tostring(meta.blob_opt_err or "")) ..
    ";clear1_perr=" .. L.enc(tostring(clear1.perr or "")) ..
    ";clear2_perr=" .. L.enc(tostring(clear2.perr or "")))
  L.sem(probe, "candonly_legacy_preq_s2_optin",
    "hdr=" .. L.enc(hdr_str(h)) ..
    "|pre0=" .. tostring(pre0.okp == true and pre0.rp == true) ..
    "|opt=" .. tostring(opt_ok) .. "|dump_opt=" .. tostring(dump_opt_ok) ..
    "|clear1=" .. tostring(clear1_ok) .. "|after_clear=" .. tostring(after_clear_ok) ..
    "|opt2=" .. tostring(opt2_ok) .. "|clear2=" .. tostring(clear2_ok) ..
    "|blob_eq=" .. tostring(meta.blob_final2 == meta.blob) ..
    "|errs=" .. L.enc(tostring(meta.blob_opt_err or "")) .. "/" ..
    L.enc(tostring(meta.blob_final2_err or "")))
end)

-- S9/P9/P10/P12: malformed parameter-guard metadata (conflicting paramreq
-- byte with recomputed valid CRC) must be rejected fail-closed on fresh and
-- active S2 targets without clearing anything; valid same-blob preload still
-- clears the S2 marker cleanly. Also covers a legacy numeric-loop blob whose
-- parameter requirement byte is malformed.
L.guard(probe, "malformed_paramreq_preq", function()
  if L.is_oracle then return end
  local meta = {}
  local function crc_matches(s)
    if type(s) ~= "string" or #s < 48 then return false end
    local plen = u32(s, 12)
    if 48 + plen ~= #s then return false end
    local crc = crc32_bytes(s:sub(49, 48 + plen)) % 4294967296
    return u32(s, 16) == crc
  end
  local f = fresh_fn("p9_badpreq_f", SRC_ADV)
  local blob, derr = L.xi.dump(f)
  meta.blob = blob; meta.derr = derr
  meta.hdr = blob_header(blob)
  meta.crc_ok = crc_matches(blob)
  local poff, nparams = preq_span(blob)
  meta.poff = poff; meta.nparams = nparams
  local old = poff and blob:byte(poff + 1) or nil
  meta.old = old
  local bad = nil
  if poff and nparams and nparams >= 1 then
    local newval = (old == 3) and 1 or 3
    bad, meta.old2, meta.pos = mutate_preq_byte_keep_crc(blob, 1, newval)
    meta.bad_mut = bad ~= nil and bad ~= blob and crc_matches(bad)
  else
    meta.bad_mut = false
  end
  meta.bad = bad
  local g = fresh_fn("p9_badpreq_g", SRC_ADV)
  meta.g = g
  meta.gdump0 = string.dump(g)
  local s0 = L.entry_stats()
  local okp, rp, perr = pcall(L.xi.preload, g, bad or blob)
  local s1 = L.entry_stats()
  meta.fresh = { okp = okp, rp = rp, perr = perr,
                 delta = L.stats_delta(s1, s0) }
  meta.gdump1 = string.dump(g)
  meta.gb, meta.gerr = L.xi.dump(g)
  local q0 = L.entry_stats()
  meta.gsem = L.pcall_capture(g, { foo = 0 })
  local q1 = L.entry_stats()
  meta.grun = L.stats_delta(q1, q0)
  local fresh_rejected = meta.fresh.okp == true and
                         (meta.fresh.rp == nil or meta.fresh.rp == false) and
                         type(meta.fresh.perr) == "string" and #meta.fresh.perr > 0
  local fresh_ok = meta.bad_mut and fresh_rejected and
                   entry_zero_all(meta.fresh.delta or {}) and
                   meta.gdump1 == meta.gdump0 and meta.gb == blob and
                   meta.gsem == "OK:n=1:3" and entry_zero_all(meta.grun or {})
  local v0 = L.entry_stats()
  local vok, vrp = pcall(L.xi.preload, g, blob)
  local v1 = L.entry_stats()
  meta.fresh_valid = { okp = vok, rp = vrp,
                       delta = L.stats_delta(v1, v0) }
  meta.gsem2 = L.pcall_capture(g, { foo = 0 })
  meta.gdump2 = string.dump(g)
  local fresh_valid_ok = vok and (vrp == true or vrp == g) and
                         entry_zero_all(meta.fresh_valid.delta or {}) and
                         meta.gsem2 == "OK:n=1:3" and
                         meta.gdump2 == meta.gdump0
  local h = fresh_fn("p9_badpreq_h", SRC_ADV)
  meta.h = h
  meta.hdump0 = string.dump(h)
  local c0 = L.entry_stats()
  local cok, cres, cerr = L.compile_entry(h)
  local c1 = L.entry_stats()
  meta.comp = { okc = cok, res = cres, cerr = cerr,
                delta = L.stats_delta(c1, c0) }
  local a0 = L.entry_stats()
  local aok, arp, aerr = pcall(L.xi.preload, h, bad or blob)
  local a1 = L.entry_stats()
  meta.active = { okp = aok, rp = arp, perr = aerr,
                  delta = L.stats_delta(a1, a0) }
  local h0 = L.entry_stats()
  meta.hsem = L.pcall_capture(h, { foo = 0 })
  local h1 = L.entry_stats()
  meta.hrun = L.stats_delta(h1, h0)
  meta.hdump, meta.hdump_err = L.xi.dump(h)
  local active_rejected = meta.active.okp == true and
                          (meta.active.rp == nil or meta.active.rp == false) and
                          type(meta.active.perr) == "string" and
                          #meta.active.perr > 0
  local active_ok = meta.bad_mut and active_rejected and
                    entry_zero_all(meta.active.delta or {}) and
                    entry_exact(meta.hrun or {}, { executed = 1 }) and
                    meta.hsem == "OK:n=1:3" and meta.hdump == blob and
                    (meta.hdump_err == nil or meta.hdump_err == "")
  local z0 = L.entry_stats()
  local zok, zrp, zerr = pcall(L.xi.preload, h, blob)
  local z1 = L.entry_stats()
  meta.clear = { okp = zok, rp = zrp, perr = zerr,
                 delta = L.stats_delta(z1, z0) }
  local hz0 = L.entry_stats()
  meta.hclear_sem = L.pcall_capture(h, { foo = 0 })
  local hz1 = L.entry_stats()
  meta.hclear_d = L.stats_delta(hz1, hz0)
  meta.clear_blob, meta.clear_err = L.xi.dump(h)
  local clear_ok = meta.bad_mut and zok and (zrp == true or zrp == h) and
                   entry_zero_all(meta.clear.delta or {}) and
                   meta.hclear_sem == "OK:n=1:3" and
                   entry_zero_all(meta.hclear_d or {}) and
                   meta.clear_blob == blob
  local nf = fresh_fn("p9_badpreq_nf", SRC_V4)
  local nb, nderr = L.xi.dump(nf)
  meta.nb = nb; meta.nderr = nderr
  local noff, nn = preq_span(nb)
  local nbad = nil
  if noff and nn and nn >= 2 then
    nbad = mutate_preq_byte_keep_crc(nb, 2, 3)
  end
  local ng = fresh_fn("p9_badpreq_ng", SRC_V4)
  meta.ng = ng
  meta.ngdump0 = string.dump(ng)
  local n0 = L.entry_stats()
  local nok, nrp, nperr = pcall(L.xi.preload, ng, nbad or nb)
  local n1 = L.entry_stats()
  meta.numeric = { okp = nok, rp = nrp, perr = nperr,
                   delta = L.stats_delta(n1, n0) }
  local nq0 = L.entry_stats()
  meta.ngsem = L.pcall_capture(ng, { 0 }, 3)
  local nq1 = L.entry_stats()
  meta.ngrun = L.stats_delta(nq1, nq0)
  meta.ngdump = string.dump(ng)
  local numeric_ok = nbad ~= nil and nbad ~= nb and crc_matches(nbad) and
                     meta.numeric.okp == true and
                     (meta.numeric.rp == nil or meta.numeric.rp == false) and
                     type(meta.numeric.perr) == "string" and
                     #meta.numeric.perr > 0 and
                     entry_zero_all(meta.numeric.delta or {}) and
                     meta.ngsem == "OK:n=3:6,3,4" and
                     entry_zero_all(meta.ngrun or {}) and
                     meta.ngdump == meta.ngdump0
  local full_ok = meta.crc_ok and meta.bad_mut and fresh_ok and
                  fresh_valid_ok and active_ok and clear_ok and numeric_ok
  L.crit(probe, "S9", "malformed_parameter_metadata_fail_closed", full_ok,
    "crc_ok=" .. tostring(meta.crc_ok) .. ";bad_mut=" .. tostring(meta.bad_mut) ..
    ";fresh_ok=" .. tostring(fresh_ok) .. ";fresh_valid=" .. tostring(fresh_valid_ok) ..
    ";active_ok=" .. tostring(active_ok) .. ";clear_ok=" .. tostring(clear_ok) ..
    ";numeric_ok=" .. tostring(numeric_ok) ..
    ";hdr=" .. L.enc(hdr_str(meta.hdr)) ..
    ";poff=" .. tostring(poff) .. ";nparams=" .. tostring(nparams) ..
    ";old=" .. tostring(meta.old) .. ";pos=" .. tostring(meta.pos) ..
    ";bad_len=" .. tostring(type(bad) == "string" and #bad or -1) ..
    ";fresh_err=" .. L.enc(tostring(meta.fresh.perr or "")) ..
    ";fresh_rp=" .. tostring(meta.fresh.rp) ..
    ";active_err=" .. L.enc(tostring(meta.active.perr or "")) ..
    ";active_rp=" .. tostring(meta.active.rp) ..
    ";clear_err=" .. L.enc(tostring(meta.clear.perr or "")) ..
    ";numeric_err=" .. L.enc(tostring(meta.numeric.perr or "")) ..
    ";numeric_rp=" .. tostring(meta.numeric.rp) ..
    ";fresh_d=" .. L.fmt_entry(meta.fresh.delta) ..
    ";active_d=" .. L.fmt_entry(meta.active.delta) ..
    ";hrun=" .. L.fmt_entry(meta.hrun) ..
    ";numeric_d=" .. L.fmt_entry(meta.numeric.delta))
  L.crit(probe, "P9", "malformed_paramreq_pre_effect_reject",
    meta.crc_ok and meta.bad_mut and fresh_ok and active_ok and numeric_ok,
    "crc_ok=" .. tostring(meta.crc_ok) .. ";bad_mut=" .. tostring(meta.bad_mut) ..
    ";fresh_ok=" .. tostring(fresh_ok) .. ";active_ok=" .. tostring(active_ok) ..
    ";numeric_ok=" .. tostring(numeric_ok) ..
    ";fresh_err=" .. L.enc(tostring(meta.fresh.perr or "")) ..
    ";active_err=" .. L.enc(tostring(meta.active.perr or "")) ..
    ";numeric_err=" .. L.enc(tostring(meta.numeric.perr or "")))
  L.crit(probe, "P10", "malformed_preq_preserves_active_leaves_fresh_untouched",
    meta.crc_ok and meta.bad_mut and fresh_ok and active_ok and clear_ok,
    "fresh_ok=" .. tostring(fresh_ok) .. ";active_ok=" .. tostring(active_ok) ..
    ";clear_ok=" .. tostring(clear_ok) ..
    ";fresh_d=" .. L.fmt_entry(meta.fresh.delta) ..
    ";active_d=" .. L.fmt_entry(meta.active.delta) ..
    ";hrun=" .. L.fmt_entry(meta.hrun) .. ";hclear=" .. L.fmt_entry(meta.hclear_d))
  L.crit(probe, "P12", "malformed_preq_reject_then_valid_clear_clean",
    meta.crc_ok and meta.bad_mut and fresh_valid_ok and clear_ok and numeric_ok,
    "fresh_valid=" .. tostring(fresh_valid_ok) .. ";clear_ok=" .. tostring(clear_ok) ..
    ";numeric_ok=" .. tostring(numeric_ok) ..
    ";clear_err=" .. L.enc(tostring(meta.clear.perr or "")) ..
    ";hclear_d=" .. L.fmt_entry(meta.hclear_d))
  L.sem(probe, "candonly_malformed_preq",
    "crc_ok=" .. tostring(meta.crc_ok) ..
    "|bad_mut=" .. tostring(meta.bad_mut) ..
    "|nparams=" .. tostring(nparams) ..
    "|old=" .. tostring(meta.old) ..
    "|fresh=" .. tostring(fresh_ok) ..
    "|fresh_valid=" .. tostring(fresh_valid_ok) ..
    "|active=" .. tostring(active_ok) ..
    "|clear=" .. tostring(clear_ok) ..
    "|numeric=" .. tostring(numeric_ok) ..
    "|errs=" .. L.enc(tostring(meta.fresh.perr or "")) .. "/" ..
    L.enc(tostring(meta.active.perr or "")) .. "/" ..
    L.enc(tostring(meta.numeric.perr or "")))
end)

-- S9/P10/P12: adversarial metadata/flags/checksum/payload mutations fail
-- closed; on active S2 target failed preloads preserve marker/registry; fresh
-- target untouched; valid same-blob preload clears marker with identity.
L.guard(probe, "adversarial_metadata", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      local c0 = L.entry_stats()
      local okc, res, cerr = L.compile_entry(f)
      local c1 = L.entry_stats()
      meta.okc = okc
      meta.res = res
      meta.cerr = cerr
      meta.d_compile = L.stats_delta(c1, c0)
      meta.blob = select(1, L.xi.dump(f))
      meta.hdr = blob_header(meta.blob)
      local a0 = L.entry_stats()
      meta.pre_sem = L.pcall_capture(f, { foo = 0 })
      local a1 = L.entry_stats()
      meta.pre_d = L.stats_delta(a1, a0)
      local muts = {
        { "trunc1", meta.blob:sub(1, #meta.blob - 1) },
        { "trunc8", meta.blob:sub(1, 8) },
        { "append", meta.blob .. "X" },
        { "magic", "Z" .. meta.blob:sub(2) },
        { "format", meta.blob:sub(1, 4) .. string.char(9, 0, 0, 0) .. meta.blob:sub(9) },
        { "version", meta.blob:sub(1, 8) .. string.char(5, 0, 0, 0) .. meta.blob:sub(13) },
        { "flags1", meta.blob:sub(1, 36) .. string.char(1, 0, 0, 0) .. meta.blob:sub(41) },
        { "flags2", meta.blob:sub(1, 36) .. string.char(2, 0, 0, 0) .. meta.blob:sub(41) },
        { "flags4", meta.blob:sub(1, 36) .. string.char(4, 0, 0, 0) .. meta.blob:sub(41) },
        { "flags8", meta.blob:sub(1, 36) .. string.char(8, 0, 0, 0) .. meta.blob:sub(41) },
        { "flags16", meta.blob:sub(1, 36) .. string.char(16, 0, 0, 0) .. meta.blob:sub(41) },
        { "flags24", meta.blob:sub(1, 36) .. string.char(24, 0, 0, 0) .. meta.blob:sub(41) },
        { "flags255", meta.blob:sub(1, 36) .. string.char(255, 255, 255, 255) .. meta.blob:sub(41) },
        { "plen", meta.blob:sub(1, 12) .. string.char(0, 0, 0, 0) .. meta.blob:sub(17) },
        { "checksum", mutate_byte(meta.blob, 17, 0xFF) },
        { "payload", mutate_byte(meta.blob, 49, 0xFF) },
        { "middle", mutate_byte(meta.blob, math.floor(#meta.blob / 2), 0x55) },
        { "zeros", string.rep("\0", 64) },
      }
      if L.xi_jit and type(L.xi_jit.compile_callframe) == "function" then
        local v5f = fresh_fn("p9_adv_v5", SRC_V5)
        local okv, rv = pcall(L.xi_jit.compile_callframe, v5f)
        if okv and (rv == v5f or rv == true) then
          local v5b = select(1, L.xi.dump(v5f))
          if type(v5b) == "string" then
            muts[#muts + 1] = { "v5blob", v5b }
            meta.v5_included = true
          end
        end
      end
      if not meta.v5_included then meta.v5_included = false end
      local all_rej = true
      local all_flags_rej = true
      local all_active_ok = true
      local all_fresh_ok = true
      local results = {}
      for i = 1, #muts do
        local name, bad = muts[i][1], muts[i][2]
        local g = fresh_fn("p9_adv_g_" .. name, SRC_ADV)
        local gd0 = string.dump(g)
        local gs0 = L.entry_stats()
        local okp, rp, perr = pcall(L.xi.preload, g, bad)
        local gs1 = L.entry_stats()
        local rejected = okp and (rp == nil or rp == false) and
                         type(perr) == "string" and #perr > 0
        local gb = select(1, L.xi.dump(g))
        local gsem = L.pcall_capture(g, { foo = 0 })
        local gs2 = L.entry_stats()
        local fresh_ok = rejected and string.dump(g) == gd0 and
                         gb == meta.blob and
                         entry_zero_all(L.stats_delta(gs1, gs0)) and
                         entry_zero_all(L.stats_delta(gs2, gs1)) and
                         gsem == "OK:n=1:3"
        local vok, vrp = pcall(L.xi.preload, g, meta.blob)
        local valid_after = vok and vrp == true and string.dump(g) == gd0 and
                            L.pcall_capture(g, { foo = 0 }) == "OK:n=1:3" and
                            entry_zero_all(L.stats_delta(L.entry_stats(), gs2))
        -- Active S2 target must reject failed preload and preserve marker.
        local b0 = L.entry_stats()
        local bok, brp, berr = pcall(L.xi.preload, f, bad)
        local b1 = L.entry_stats()
        local rejected2 = bok and (brp == nil or brp == false) and
                          type(berr) == "string" and #berr > 0
        local c0 = L.entry_stats()
        local asem = L.pcall_capture(f, { foo = 0 })
        local c1 = L.entry_stats()
        local active_ok = rejected2 and
                          entry_zero_all(L.stats_delta(b1, b0)) and
                          entry_exact(L.stats_delta(c1, c0), { executed = 1 }) and
                          asem == "OK:n=1:3"
        if not rejected then all_rej = false end
        if name:match("^flags") and not rejected2 then all_flags_rej = false end
        if not fresh_ok or not valid_after then all_fresh_ok = false end
        if not active_ok then all_active_ok = false end
        results[#results + 1] = name .. "=rej:" .. tostring(rejected) ..
          ",fr:" .. tostring(fresh_ok) .. ",act:" .. tostring(active_ok) ..
          ",va:" .. tostring(valid_after)
      end
      meta.all_rej = all_rej
      meta.all_flags_rej = all_flags_rej
      meta.all_active_ok = all_active_ok
      meta.all_fresh_ok = all_fresh_ok
      meta.results = table.concat(results, ";")
      if #meta.results > 1200 then meta.results = meta.results:sub(1, 1200) end
      -- Final valid same-blob preload clears active S2 marker with identity.
      local p0 = L.entry_stats()
      local okp, rp, perr = pcall(L.xi.preload, f, meta.blob)
      local p1 = L.entry_stats()
      meta.final_preload = { okp = okp, rp = rp, perr = perr,
                             delta = L.stats_delta(p1, p0) }
      meta.blob_final = select(1, L.xi.dump(f))
      meta.hdr_final = blob_header(meta.blob_final)
      local f0 = L.entry_stats()
      meta.final_sem = L.pcall_capture(f, { foo = 0 })
      local f1 = L.entry_stats()
      meta.final_d = L.stats_delta(f1, f0)
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "s9_adv_meta", SRC_ADV,
                                adv_runner, prepare)
  L.sem(probe, "adversarial_metadata_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local h = meta.hdr
  local base_ok = meta.okc == true and meta.res == meta.f and
                  hdr_v4(h) and entry_exact(meta.d_compile or {}, { compiled = 1 }) and
                  entry_exact(meta.pre_d or {}, { executed = 1 }) and
                  meta.pre_sem == "OK:n=1:3"
  local pre_final = meta.final_preload or {}
  local final_ok = pre_final.okp == true and pre_final.rp == true and
                   entry_zero_all(pre_final.delta or {}) and
                   entry_zero_all(meta.final_d or {}) and
                   meta.final_sem == "OK:n=1:3" and
                   meta.blob_final == meta.blob and hdr_v4(meta.hdr_final) and
                   entry_zero_all(dm.d_run.entry or {})
  local pass = sem_ok and base_ok and meta.all_rej and meta.all_flags_rej and
               meta.all_active_ok and meta.all_fresh_ok and final_ok and
               meta.v5_included
  L.crit(probe, "S9", "metadata_mutation_fail_closed", pass,
    "sem=" .. tostring(sem_ok) .. ";base=" .. tostring(base_ok) ..
    ";all_rej=" .. tostring(meta.all_rej) ..
    ";all_flags=" .. tostring(meta.all_flags_rej) ..
    ";all_active=" .. tostring(meta.all_active_ok) ..
    ";all_fresh=" .. tostring(meta.all_fresh_ok) ..
    ";final=" .. tostring(final_ok) .. ";v5_included=" .. tostring(meta.v5_included) ..
    ";hdr=" .. L.enc(hdr_str(h)) .. ";err=" .. tostring(meta.cerr))
  L.crit(probe, "P9", "blob_flags_nonzero_rejected_pre_effect",
    pass and meta.all_flags_rej,
    "all_flags=" .. tostring(meta.all_flags_rej) ..
    ";results=" .. L.safe(tostring(meta.results)))
  L.crit(probe, "P10", "failed_preload_preserves_s2_marker",
    pass and meta.all_active_ok and final_ok,
    "all_active=" .. tostring(meta.all_active_ok) ..
    ";final=" .. tostring(final_ok) ..
    ";pre_d=" .. L.fmt_entry(meta.pre_d))
  L.crit(probe, "P12", "metadata_failed_preload_clears_nothing",
    pass and final_ok and meta.all_active_ok,
    "all_active=" .. tostring(meta.all_active_ok) ..
    ";final_zero=" .. tostring(entry_zero_all(meta.final_d or {})))
  L.sem(probe, "candonly_metadata_mutations",
    "all_rej=" .. tostring(meta.all_rej) ..
    "|all_flags=" .. tostring(meta.all_flags_rej) ..
    "|all_active=" .. tostring(meta.all_active_ok) ..
    "|all_fresh=" .. tostring(meta.all_fresh_ok) ..
    "|final=" .. tostring(final_ok) ..
    "|results=" .. L.safe(tostring(meta.results)))
end)

L.finish(probe)
