-- Verifier-owned M11-S1 P9/P10 legacy v4/v5 blob non-activation, malformed/
-- adversarial metadata fail-closed, and serialization byte-compatibility.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_serial"
L.header(probe)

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

local function pcall_capture(f, ...)
  local r = L.pack(pcall(f, ...))
  if r[1] then
    local parts = {}
    for i = 2, r.n do parts[#parts + 1] = L.stable(r[i], {}, 0) end
    return "OK:" .. table.concat(parts, ",")
  end
  return "ERR:" .. L.norm_addr(r[2])
end

local ENTRY_KEYS = {
  "compiled", "rejected", "executed", "deopts",
  "guard_failures", "replays", "declined",
}

local function entry_zero_all(d)
  for _, k in ipairs(ENTRY_KEYS) do
    if (d[k] or 0) ~= 0 then return false end
  end
  return true
end

local function entry_exact(d, want)
  for _, k in ipairs(ENTRY_KEYS) do
    if (d[k] or 0) ~= (want[k] or 0) then return false end
  end
  return true
end

local function entry_fields(d)
  local parts = {}
  for _, k in ipairs(ENTRY_KEYS) do
    parts[#parts + 1] = k .. "=" .. tostring(d[k] or 0)
  end
  return table.concat(parts, ",")
end

local function mutate_byte(s, pos, x)
  if type(s) ~= "string" or pos < 1 or pos > #s then return s end
  local b = s:byte(pos)
  b = (b ~ x) % 256
  return s:sub(1, pos - 1) .. string.char(b) .. s:sub(pos + 1)
end

local function fresh_fn(label, src)
  local vals = L.fresh(probe, label, src)
  return vals[1]
end

-- Legacy v4 blob produced by legacy xi.compile must remain byte-compatible,
-- preload onto a fresh function as legacy-only and never activate M11 entry.
L.guard(probe, "legacy_v4_blob", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      meta.dump0 = string.dump(f)
      if not L.xi or type(L.xi.compile) ~= "function" then
        meta.err = "xi.compile missing"
        return nil
      end
      local okw, wrap, werr = pcall(L.xi.compile, f)
      meta.wrap_ok = okw and type(wrap) == "function"
      meta.wrap_err = werr
      local blob, derr = L.xi.dump(f)
      meta.blob = blob
      meta.derr = derr
      local blob2 = L.xi.dump(f)
      meta.blob2 = blob2
      meta.hdr = blob_header(blob)
      local g = fresh_fn("p10_v4_g", SRC_V4)
      meta.g = g
      meta.gdump0 = string.dump(g)
      local okp, rp, perr = pcall(L.xi.preload, g, blob)
      meta.okp = okp; meta.rp = rp; meta.perr = perr
      meta.gdump1 = string.dump(g)
      local gblob = select(1, L.xi.dump(g))
      meta.gblob = gblob
      -- Legacy wrapper path still works and matches known semantics.
      if meta.wrap_ok and type(wrap) == "function" then
        local wt = { 5 }
        local wa, wb, wc = wrap(wt, 3)
        meta.wrap_sem = tostring(wa) .. "," .. tostring(wb) .. "," ..
                        tostring(wc) .. "/" .. tostring(wt[1])
      else
        meta.wrap_sem = "NOWRAP"
      end
      if okp and rp == true then
        return L.copy_vals_with(vals, 1, g)
      end
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p10_v4_blob", SRC_V4, v4_runner,
                                prepare)
  L.sem(probe, "legacy_v4_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local h = meta.hdr
  local hdr_ok = h ~= nil and h.magic == "XIB1" and h.format == 2 and
                 h.version == 4 and h.lxflags == 0
  local blob_ok = type(meta.blob) == "string" and #meta.blob > 48 and
                  meta.blob == meta.blob2 and
                  meta.gblob == meta.blob
  local preload_ok = meta.okp == true and meta.rp == true
  local bytecode_ok = meta.dump0 == string.dump(meta.f) and
                      meta.gdump0 == meta.gdump1
  local d = dm.d_run.entry
  local no_entry = d.executed == 0 and d.compiled == 0 and d.replays == 0
  local pass = sem_ok and hdr_ok and blob_ok and preload_ok and bytecode_ok and
               no_entry and meta.wrap_ok and meta.wrap_sem == "6,8,4/8"
  L.crit(probe, "P9", "legacy_v4_blob_no_entry_activation", pass,
    "sem=" .. tostring(sem_ok) .. ";hdr=" .. L.enc(hdr_str(h)) ..
    ";blob=" .. tostring(blob_ok) .. ";preload=" .. tostring(preload_ok) ..
    ";bytecode=" .. tostring(bytecode_ok) ..
    ";d_run=" .. L.fmt_entry(d) .. ";wrap=" .. tostring(meta.wrap_sem) ..
    ";derr=" .. tostring(meta.derr) .. ";perr=" .. tostring(meta.perr))
  L.sem(probe, "candonly_v4_header",
    hdr_str(h) .. "|det=" .. tostring(meta.blob == meta.blob2) ..
    "|preload=" .. tostring(meta.rp) .. "|gdump_eq=" .. tostring(meta.gblob == meta.blob) ..
    "|entry_exec=" .. tostring(d.executed))
  L.info(probe, "legacy_v4_run", L.fmt_entry(d))
end)

-- M11 opt-in entry attachment followed by xi.dump: serialized blob is still
-- legacy format-2/version-4 and preload onto a fresh function cannot carry
-- the runtime-only entry opt-in marker.
L.guard(probe, "entry_dump_no_activation", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals, _o1, dmeta)
      local f = vals[1]
      meta.f = f
      local okc, res, cerr = L.compile_entry(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      L.record_compile(dmeta, f, okc, res, cerr)
      local blob, derr = L.xi.dump(f)
      meta.blob = blob; meta.derr = derr
      meta.hdr = blob_header(blob)
      local g = fresh_fn("p10_entry_dump_g", SRC_V4)
      meta.g = g
      meta.gdump0 = string.dump(g)
      local okp, rp, perr = pcall(L.xi.preload, g, blob)
      meta.okp = okp; meta.rp = rp; meta.perr = perr
      meta.gdump1 = string.dump(g)
      if okp and rp == true then
        return L.copy_vals_with(vals, 1, g)
      end
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p10_entry_dump", SRC_V4, v4_runner,
                                prepare)
  L.sem(probe, "entry_dump_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local h = meta.hdr
  local hdr_ok = h ~= nil and h.magic == "XIB1" and h.format == 2 and
                 h.version == 4 and h.lxflags == 0
  local d = dm.d_run.entry
  local no_entry = d.executed == 0 and d.compiled == 0 and d.replays == 0
  local pass = dm.okc == true and dm.res == dm.f and sem_ok and hdr_ok and
               meta.okp == true and meta.rp == true and
               meta.gdump0 == meta.gdump1 and no_entry
  L.crit(probe, "P9", "entry_dump_runtime_marker_not_serialized", pass,
    "okc=" .. tostring(dm.okc) .. ";sem=" .. tostring(sem_ok) ..
    ";hdr=" .. L.enc(hdr_str(h)) .. ";preload=" .. tostring(meta.rp) ..
    ";d_run=" .. L.fmt_entry(d) .. ";cerr=" .. tostring(meta.cerr) ..
    ";perr=" .. tostring(meta.perr))
  L.sem(probe, "candonly_entry_dump_header",
    hdr_str(h) .. "|preload=" .. tostring(meta.rp) ..
    "|entry_exec=" .. tostring(d.executed))
end)

-- Plan section 4.4 boundary probe: same legacy v4 blob preload onto a
-- function that was already runtime-opted. The plan wording says the
-- runtime-only marker is cleared on deserialize/preload; fresh preload must
-- never activate. Record both facts explicitly instead of assuming wording.
L.guard(probe, "same_blob_preload_boundary", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals, _o1, dmeta)
      local f = vals[1]
      meta.f = f
      local okc, res, cerr = L.compile_entry(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      L.record_compile(dmeta, f, okc, res, cerr)
      local blob, derr = L.xi.dump(f)
      meta.blob = blob; meta.derr = derr
      meta.hdr = blob_header(blob)
      -- Confirm target is actively running M11 entry before the same-blob preload.
      local tp = { 5 }
      local e0 = L.entry_stats()
      meta.pre_sem = pcall_capture(f, tp, 3)
      local e1 = L.entry_stats()
      local de = L.stats_delta(e1, e0)
      meta.pre_exec = de.executed or 0
      -- Same-blob legacy v4 preload on the already-opted function.
      local okp, rp, perr = pcall(L.xi.preload, f, blob)
      meta.okp = okp; meta.rp = rp; meta.perr = perr
      local blob2, derr2 = L.xi.dump(f)
      meta.blob2 = blob2; meta.derr2 = derr2
      meta.hdr2 = blob_header(blob2)
      -- Immediately verify legacy original bytecode runs with zero entry deltas.
      local e2 = L.entry_stats()
      meta.post_sem = pcall_capture(f, { 5 }, 2)
      local e3 = L.entry_stats()
      meta.post_d = L.stats_delta(e3, e2)
      -- Fresh function preload must not activate entry.
      local g = fresh_fn("p10_same_blob_fresh", SRC_V4)
      meta.g = g
      local okgp, rgp, gperr = pcall(L.xi.preload, g, blob)
      meta.okgp = okgp; meta.rgp = rgp; meta.gperr = gperr
      local tg = { 7 }
      local eg0 = L.entry_stats()
      meta.fresh_sem = pcall_capture(g, tg, 4)
      local eg1 = L.entry_stats()
      local deg = L.stats_delta(eg1, eg0)
      meta.fresh_d = deg
      meta.fresh_exec = deg.executed or 0
      meta.fresh_compiled = deg.compiled or 0
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p10_same_blob_preload", SRC_V4,
                                v4_runner, prepare)
  L.sem(probe, "same_blob_preload_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local h = meta.hdr
  local hdr_ok = h ~= nil and h.magic == "XIB1" and h.format == 2 and
                 h.version == 4 and h.lxflags == 0
  local h2 = meta.hdr2
  local hdr2_ok = h2 ~= nil and h2.magic == "XIB1" and h2.format == 2 and
                  h2.version == 4 and h2.lxflags == 0
  local preload_ok = meta.okp == true and meta.rp == true
  local blob_unchanged = type(meta.blob) == "string" and
                         meta.blob2 == meta.blob
  local post_sem_ok = meta.post_sem == "OK:3,7,3"
  local post_zero = entry_zero_all(meta.post_d or {})
  local fresh_ok = meta.okgp == true and meta.rgp == true and
                   entry_zero_all(meta.fresh_d or {}) and
                   meta.fresh_sem == "OK:10,11,5"
  local d = dm.d_run.entry
  local d_zero = entry_zero_all(d)
  local marker_retained = not d_zero or (d.executed or 0) > 0
  local marker_cleared = d_zero
  local core_ok = dm.okc == true and dm.res == dm.f and sem_ok and hdr_ok and
                  hdr2_ok and preload_ok and blob_unchanged and fresh_ok and
                  post_sem_ok and post_zero and
                  meta.pre_exec == 1 and meta.pre_sem == "OK:6,8,4"
  L.crit(probe, "P9", "same_blob_preload_fresh_no_activation", core_ok,
    "okc=" .. tostring(dm.okc) .. ";sem=" .. tostring(sem_ok) ..
    ";hdr=" .. L.enc(hdr_str(h)) .. ";preload_ok=" .. tostring(preload_ok) ..
    ";blob_unchanged=" .. tostring(blob_unchanged) ..
    ";fresh_no_activation=" .. tostring(fresh_ok) ..
    ";pre_exec=" .. tostring(meta.pre_exec) ..
    ";fresh_exec=" .. tostring(meta.fresh_exec) ..
    ";fresh_compiled=" .. tostring(meta.fresh_compiled) ..
    ";fresh_d=" .. entry_fields(meta.fresh_d or {}) ..
    ";perr=" .. tostring(meta.perr) .. ";gperr=" .. tostring(meta.gperr))
  L.crit(probe, "P9", "same_blob_preload_clears_existing_marker",
    core_ok and marker_cleared,
    "plan_4_4_cleared_on_preload=" .. tostring(core_ok and marker_cleared) ..
    ";marker_cleared=" .. tostring(marker_cleared) ..
    ";marker_retained=" .. tostring(marker_retained) ..
    ";pre_exec=" .. tostring(meta.pre_exec) ..
    ";post_preload_exec=" .. tostring(d.executed or 0) ..
    ";post_d_run=" .. entry_fields(d) ..
    ";post_sem=" .. tostring(meta.post_sem) ..
    ";post_sem_zero=" .. tostring(post_zero) ..
    ";hdr2=" .. L.enc(hdr_str(h2)) ..
    ";post_blob_eq=" .. tostring(blob_unchanged) ..
    ";fresh_exec=" .. tostring(meta.fresh_exec) ..
    ";preload_ok=" .. tostring(preload_ok) .. ";sem=" .. tostring(sem_ok))
  L.sem(probe, "candonly_same_blob_preload",
    "preload_ok=" .. tostring(preload_ok) ..
    "|rp=" .. tostring(meta.rp) ..
    "|blob_eq=" .. tostring(blob_unchanged) ..
    "|hdr2=" .. L.enc(hdr_str(h2)) ..
    "|pre_exec=" .. tostring(meta.pre_exec) ..
    "|post_exec=" .. tostring(d.executed or 0) ..
    "|post_zero=" .. tostring(d_zero) ..
    "|post_sem=" .. L.enc(tostring(meta.post_sem)) ..
    "|marker_retained=" .. tostring(marker_retained) ..
    "|fresh_preload=" .. tostring(meta.rgp) ..
    "|fresh_exec=" .. tostring(meta.fresh_exec) ..
    "|fresh_compiled=" .. tostring(meta.fresh_compiled))
end)

-- Adversarial M11 verifier-provenance bit checks:
-- * serialized lxflags stays zero; mutated flags 8/16/24 cannot set bits;
-- * VERIFIED alone never activates entry through direct/pcall/xpcall/coroutine
--   or legacy compile/dump/selftest paths;
-- * failed/truncated/mutated/v5 preloads preserve an existing active marker
--   and registry (next call still executes exactly once, no declines);
-- * re-opt-in after clear works once, is idempotent while active, and repeated
--   clear/re-opt-in cycles do not expose stale markers or counter drift.
L.guard(probe, "verified_bit_adversarial", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals, _o1, dmeta)
      local f = vals[1]
      meta.f = f
      local okc, res, cerr = L.compile_entry(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      L.record_compile(dmeta, f, okc, res, cerr)
      local blob, derr = L.xi.dump(f)
      meta.blob = blob; meta.derr = derr
      meta.hdr = blob_header(blob)
      if L.jit and type(L.jit.flush) == "function" then pcall(L.jit.flush) end
      -- Confirm initial active marker and idempotent repeat opt-in.
      local s0 = L.entry_stats()
      local okci0, resci0, cerci0 = L.compile_entry(f)
      local s1 = L.entry_stats()
      meta.init_idem = okci0 and resci0 == f and
                       entry_zero_all(L.stats_delta(s1, s0))
      local c0 = L.entry_stats()
      local init_sem = pcall_capture(f, { 5 }, 2)
      local c1 = L.entry_stats()
      local init_d = L.stats_delta(c1, c0)
      meta.init_sem = init_sem
      meta.init_active = entry_exact(init_d, { executed = 1 }) and
                         init_sem == "OK:3,7,3"
      -- Header mutations on a fresh target: lxflags 8, 16, 24 must reject,
      -- leave bytecode/semantics untouched, and never activate M11 counters.
      local hdr8 = blob:sub(1, 36) .. string.char(8, 0, 0, 0) .. blob:sub(41)
      local hdr16 = blob:sub(1, 36) .. string.char(16, 0, 0, 0) .. blob:sub(41)
      local hdr24 = blob:sub(1, 36) .. string.char(24, 0, 0, 0) .. blob:sub(41)
      local hdr_muts = {
        { "flags8", hdr8 },
        { "flags16", hdr16 },
        { "flags24", hdr24 },
      }
      local flags_fresh_ok = true
      local flags_results = {}
      for i = 1, #hdr_muts do
        local name, bad = hdr_muts[i][1], hdr_muts[i][2]
        local g = fresh_fn("p9_verified_flags_" .. name, SRC_V4)
        local gd0 = string.dump(g)
        local f0 = L.entry_stats()
        local okp, rp, perr = pcall(L.xi.preload, g, bad)
        local f1 = L.entry_stats()
        local rejected = okp and (rp == nil or rp == false) and
                         type(perr) == "string" and #perr > 0
        local gd1 = string.dump(g)
        local sem_bad = pcall_capture(g, { 5 }, 2)
        local f2 = L.entry_stats()
        local no_act = entry_zero_all(L.stats_delta(f1, f0)) and
                       entry_zero_all(L.stats_delta(f2, f1))
        local vok, vrp = pcall(L.xi.preload, g, blob)
        local gd2 = string.dump(g)
        local sem_valid = pcall_capture(g, { 5 }, 2)
        local f3 = L.entry_stats()
        local valid_ok = vok and vrp == true and gd2 == gd0 and
                         entry_zero_all(L.stats_delta(f3, f2)) and
                         sem_valid == "OK:3,7,3"
        local ok_case = rejected and gd1 == gd0 and no_act and
                        sem_bad == "OK:3,7,3" and valid_ok
        if not ok_case then flags_fresh_ok = false end
        flags_results[#flags_results + 1] = name .. "=" .. tostring(ok_case) ..
          "(" .. L.safe(L.norm_addr(tostring(perr or rp or ""))) .. ")"
      end
      meta.flags_fresh_ok = flags_fresh_ok
      meta.flags_results = table.concat(flags_results, ";")
      -- Failed/truncated/mutated/v5 preload onto active f must reject and
      -- preserve the existing marker + registry: the next call executes M11
      -- exactly once with no decline/deopt/reject/replay counters.
      local v5f = fresh_fn("p9_verified_v5", SRC_V5)
      local v5ok = false
      local v5blob = nil
      if L.xi_jit and type(L.xi_jit.compile_callframe) == "function" then
        local oka, ra, ea = pcall(L.xi_jit.compile_callframe, v5f)
        v5ok = oka and (ra == v5f or ra == true)
        v5blob = select(1, L.xi.dump(v5f))
      end
      local failed = {
        { "trunc", blob:sub(1, #blob - 1) },
        { "mutbyte", mutate_byte(blob, 49, 0xFF) },
        { "flags8", hdr8 },
        { "flags16", hdr16 },
        { "flags24", hdr24 },
        { "zeros", string.rep("\0", 64) },
      }
      if v5ok and type(v5blob) == "string" then
        failed[#failed + 1] = { "v5", v5blob }
      end
      local preserve_ok = v5ok and type(v5blob) == "string"
      local preserve_results = {}
      for i = 1, #failed do
        local name, bad = failed[i][1], failed[i][2]
        local b0 = L.entry_stats()
        local okp, rp, perr = pcall(L.xi.preload, f, bad)
        local b1 = L.entry_stats()
        local rejected = okp and (rp == nil or rp == false) and
                         type(perr) == "string" and #perr > 0
        local preload_zero = entry_zero_all(L.stats_delta(b1, b0))
        local c0 = L.entry_stats()
        local sem = pcall_capture(f, { 5 }, 2)
        local c1 = L.entry_stats()
        local de = L.stats_delta(c1, c0)
        local still_active = entry_exact(de, { executed = 1 }) and
                             sem == "OK:3,7,3"
        local ok_case = rejected and preload_zero and still_active
        if not ok_case then preserve_ok = false end
        preserve_results[#preserve_results + 1] = name .. "=" ..
          tostring(ok_case) ..
          "(" .. L.safe(L.norm_addr(tostring(perr or rp or ""))) .. ")"
      end
      meta.preserve_ok = preserve_ok
      meta.preserve_results = table.concat(preserve_results, ";")
      -- Same-blob preload now clears active marker/registry; re-dump stays
      -- byte-identical with serialized flags zero.
      local sb0 = L.entry_stats()
      local oksb, rsb, esb = pcall(L.xi.preload, f, blob)
      local sb1 = L.entry_stats()
      local sem_after = pcall_capture(f, { 5 }, 2)
      local sb2 = L.entry_stats()
      local after_blob = select(1, L.xi.dump(f))
      local after_h = blob_header(after_blob)
      meta.clear_ok = oksb and rsb == true and
        entry_zero_all(L.stats_delta(sb1, sb0)) and
        entry_zero_all(L.stats_delta(sb2, sb1)) and
        sem_after == "OK:3,7,3" and after_blob == blob and
        after_h ~= nil and after_h.lxflags == 0
      meta.clear_err = esb
      meta.after_hdr = after_h
      -- Repeated clear/re-opt-in cycles. f starts cleared here.
      local cycles = 4
      local cycles_ok = true
      local cycle_detail = {}
      for cyc = 1, cycles do
        local o0 = L.entry_stats()
        local okco, resco, cerco = L.compile_entry(f)
        local o1 = L.entry_stats()
        local opt_once = okco and resco == f and
                         entry_exact(L.stats_delta(o1, o0), { compiled = 1 })
        local r0 = L.entry_stats()
        local sem_act = pcall_capture(f, { 5 }, 2)
        local r1 = L.entry_stats()
        local act_ok = entry_exact(L.stats_delta(r1, r0), { executed = 1 }) and
                       sem_act == "OK:3,7,3"
        local i0 = L.entry_stats()
        local okci, resci, cerci = L.compile_entry(f)
        local i1 = L.entry_stats()
        local idem_ok = okci and resci == f and
                        entry_zero_all(L.stats_delta(i1, i0))
        local blob_pre, derr_pre = L.xi.dump(f)
        local hpre = blob_header(blob_pre)
        local p0 = L.entry_stats()
        local okp, rp, perr = pcall(L.xi.preload, f, blob)
        local p1 = L.entry_stats()
        local blob_post, derr_post = L.xi.dump(f)
        local hpost = blob_header(blob_post)
        -- VERIFIED alone retained in memory: direct/pcall/xpcall/coroutine
        -- must execute legacy original bytecode with zero entry deltas.
        local z0 = L.entry_stats()
        local sd = pcall_capture(f, { 5 }, 2)
        local sp = pcall_capture(f, { 5 }, 4)
        local sx_ok, sx_a, sx_b, sx_c = xpcall(function()
          return f({ 5 }, 2)
        end, function(e) return e end)
        local co = coroutine.create(f)
        local cok, ca, cb, cc = coroutine.resume(co, { 5 }, 2)
        local z1 = L.entry_stats()
        local clear_ok = okp and rp == true and
          entry_zero_all(L.stats_delta(p1, p0)) and
          blob_post == blob and hpre ~= nil and hpre.lxflags == 0 and
          hpost ~= nil and hpost.lxflags == 0 and
          sd == "OK:3,7,3" and sp == "OK:10,9,5" and
          sx_ok and sx_a == 3 and sx_b == 7 and sx_c == 3 and
          cok and ca == 3 and cb == 7 and cc == 3 and
          entry_zero_all(L.stats_delta(z1, z0))
        local cyc_ok = opt_once and act_ok and idem_ok and clear_ok
        if not cyc_ok then cycles_ok = false end
        cycle_detail[#cycle_detail + 1] = "c" .. cyc .. "=" ..
          tostring(cyc_ok) .. "(o=" .. tostring(opt_once) ..
          ",a=" .. tostring(act_ok) .. ",i=" .. tostring(idem_ok) ..
          ",cl=" .. tostring(clear_ok) .. ")"
        if L.jit and type(L.jit.flush) == "function" then pcall(L.jit.flush) end
      end
      meta.cycles_ok = cycles_ok
      meta.cycle_detail = table.concat(cycle_detail, ";")
      -- f is left cleared after the last cycle. Legacy compile/dump/selftest
      -- paths must still work without activating M11 entry counters.
      local l0 = L.entry_stats()
      local okw, wrap, werr = pcall(L.xi.compile, f)
      local wrap_sem = "NOWRAP"
      if okw and type(wrap) == "function" then
        local wt = { 5 }
        local wa, wb, wc = wrap(wt, 2)
        wrap_sem = tostring(wa) .. "," .. tostring(wb) .. "," ..
                   tostring(wc) .. "/" .. tostring(wt[1])
      end
      local okdump, d2, derr3 = pcall(L.xi.dump, f)
      local sel = false
      if type(L.xi._verify_selftest) == "function" then
        local oks, sv = pcall(L.xi._verify_selftest)
        sel = oks and sv == true
      end
      local l1 = L.entry_stats()
      local legacy_ok = okw and type(wrap) == "function" and
                         wrap_sem == "3,7,3/7" and okdump and d2 == blob and
                         sel and entry_zero_all(L.stats_delta(l1, l0))
      meta.legacy_ok = legacy_ok
      meta.legacy_sem = wrap_sem
      meta.legacy_selftest = sel
      meta.legacy_err = werr or derr3
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p9_verified_bit_adversarial", SRC_V4,
                                v4_runner, prepare)
  L.sem(probe, "verified_bit_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local h = meta.hdr
  local hdr_ok = h ~= nil and h.magic == "XIB1" and h.format == 2 and
                 h.version == 4 and h.lxflags == 0
  local d = dm.d_run.entry
  local d_zero = entry_zero_all(d)
  local base_ok = dm.okc == true and dm.res == dm.f and dm.cerr == "identity" and
                  sem_ok and hdr_ok and meta.init_idem and meta.init_active
  L.crit(probe, "P9", "verified_bit_blob_flags_rejected",
    base_ok and meta.flags_fresh_ok,
    "base_ok=" .. tostring(base_ok) .. ";flags_fresh=" ..
    tostring(meta.flags_fresh_ok) .. ";hdr=" .. L.enc(hdr_str(h)) ..
    ";flags_results=" .. L.safe(tostring(meta.flags_results)) ..
    ";err=" .. tostring(meta.cerr))
  L.crit(probe, "P9", "verified_bit_failed_preload_preserves_marker",
    base_ok and meta.preserve_ok,
    "base_ok=" .. tostring(base_ok) .. ";preserve=" ..
    tostring(meta.preserve_ok) .. ";results=" ..
    L.safe(tostring(meta.preserve_results)) ..
    ";init_sem=" .. tostring(meta.init_sem))
  L.crit(probe, "P9", "verified_bit_cycles_legacy_no_entry",
    base_ok and meta.clear_ok and meta.cycles_ok and meta.legacy_ok and
    d_zero and sem_ok,
    "base_ok=" .. tostring(base_ok) ..
    ";clear=" .. tostring(meta.clear_ok) ..
    ";cycles=" .. tostring(meta.cycles_ok) ..
    ";legacy=" .. tostring(meta.legacy_ok) ..
    ";d_run_zero=" .. tostring(d_zero) ..
    ";d_run=" .. entry_fields(d) ..
    ";after_hdr=" .. L.enc(hdr_str(meta.after_hdr)) ..
    ";cycle_detail=" .. L.safe(tostring(meta.cycle_detail)) ..
    ";legacy_sem=" .. L.safe(tostring(meta.legacy_sem)) ..
    ";legacy_selftest=" .. tostring(meta.legacy_selftest) ..
    ";clear_err=" .. tostring(meta.clear_err) ..
    ";legacy_err=" .. tostring(meta.legacy_err))
  L.sem(probe, "candonly_verified_bit",
    "flags_fresh=" .. tostring(meta.flags_fresh_ok) ..
    "|preserve=" .. tostring(meta.preserve_ok) ..
    "|clear=" .. tostring(meta.clear_ok) ..
    "|cycles=" .. tostring(meta.cycles_ok) ..
    "|legacy=" .. tostring(meta.legacy_ok) ..
    "|d_run_zero=" .. tostring(d_zero) ..
    "|hdr=" .. L.enc(hdr_str(meta.after_hdr)))
end)

-- Legacy v5 callframe blob (M10) remains byte-compatible format-3/version-5
-- and cannot activate M11 entry.
L.guard(probe, "legacy_v5_blob", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      if not (L.xi and L.xi_jit and type(L.xi_jit.compile_callframe) == "function") then
        meta.err = "compile_callframe missing"
        return nil
      end
      local okc, res, cerr = pcall(L.xi_jit.compile_callframe, f)
      meta.okc = okc and (res == f or res == true)
      meta.cerr = cerr
      local blob, derr = L.xi.dump(f)
      meta.blob = blob; meta.derr = derr
      meta.hdr = blob_header(blob)
      local g = fresh_fn("p10_v5_g", SRC_V5)
      meta.g = g
      meta.gdump0 = string.dump(g)
      local okp, rp, perr = pcall(L.xi_jit.preload_callframe, g, blob)
      meta.okp = okp; meta.rp = rp; meta.perr = perr
      meta.gdump1 = string.dump(g)
      if okp and (rp == true or rp == g) then
        return L.copy_vals_with(vals, 1, g)
      end
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p10_v5_blob", SRC_V5, v5_runner,
                                prepare)
  L.sem(probe, "legacy_v5_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local h = meta.hdr
  local hdr_ok = h ~= nil and h.magic == "XIB1" and h.format == 3 and
                 h.version == 5 and h.lxflags == 0
  local d = dm.d_run.entry
  local no_entry = d.executed == 0 and d.compiled == 0 and d.replays == 0
  local pass = meta.okc == true and sem_ok and hdr_ok and meta.okp == true and
               (meta.rp == true or meta.rp == meta.g) and
               meta.gdump0 == meta.gdump1 and no_entry
  L.crit(probe, "P9", "legacy_v5_blob_no_entry_activation", pass,
    "okc=" .. tostring(meta.okc) .. ";sem=" .. tostring(sem_ok) ..
    ";hdr=" .. L.enc(hdr_str(h)) .. ";preload=" .. tostring(meta.rp) ..
    ";d_run=" .. L.fmt_entry(d) .. ";cerr=" .. tostring(meta.cerr) ..
    ";perr=" .. tostring(meta.perr))
  L.sem(probe, "candonly_v5_header",
    hdr_str(h) .. "|preload=" .. tostring(meta.rp == true or meta.rp == meta.g) ..
    "|entry_exec=" .. tostring(d.executed))
end)

-- Malformed/adversarial metadata: truncation, extension, magic/format/
-- version/flags/length/checksum/payload mutations must reject cleanly, leave
-- target function bytecode/semantics untouched, and never activate entry.
L.guard(probe, "malformed_metadata", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals)
      local f = vals[1]
      meta.f = f
      if not L.xi or type(L.xi.compile) ~= "function" then
        meta.err = "xi.compile missing"
        return nil
      end
      local okw, wrap = pcall(L.xi.compile, f)
      local blob, derr = L.xi.dump(f)
      meta.blob = blob; meta.derr = derr
      local h = blob_header(blob)
      meta.hdr0 = h
      local muts = {
        { "trunc1", blob:sub(1, #blob - 1) },
        { "trunc8", blob:sub(1, 8) },
        { "append", blob .. "X" },
        { "magic", "Z" .. blob:sub(2) },
        { "format", blob:sub(1, 4) .. string.char(9, 0, 0, 0) .. blob:sub(9) },
        { "version", blob:sub(1, 8) .. string.char(5, 0, 0, 0) .. blob:sub(13) },
        { "flags", blob:sub(1, 36) .. string.char(1, 0, 0, 0) .. blob:sub(41) },
        { "plen", blob:sub(1, 12) .. string.char(0, 0, 0, 0) .. blob:sub(17) },
        { "checksum", mutate_byte(blob, 17, 0xFF) },
        { "payload", mutate_byte(blob, 49, 0xFF) },
        { "middle", mutate_byte(blob, math.floor(#blob / 2), 0x55) },
        { "zeros", string.rep("\0", 64) },
      }
      local results = {}
      local all_rejected = true
      local all_sem_ok = true
      local all_dump_ok = true
      for i = 1, #muts do
        local name, bad = muts[i][1], muts[i][2]
        local g = fresh_fn("p10_bad_" .. name, SRC_V4)
        local d0 = string.dump(g)
        local okp, rp, perr = pcall(L.xi.preload, g, bad)
        local rejected = okp and (rp == nil or rp == false) and
                         type(perr) == "string" and #perr > 0
        if not rejected then all_rejected = false end
        if string.dump(g) ~= d0 then all_dump_ok = false end
        local cap = pcall_capture(g, { 0 }, 3)
        local want = pcall_capture(fresh_fn("p10_bad_ref", SRC_V4),
                                   { 0 }, 3)
        if cap ~= want then all_sem_ok = false end
        -- rejected target must not gain any serialized sidecar that differs
        local gb = select(1, L.xi.dump(g))
        if gb ~= blob then all_dump_ok = false end
        -- A valid preload must still succeed afterwards, proving the failed
        -- malformed preload attached nothing/left no corrupt sidecar marker.
        local ok2, rp2 = pcall(L.xi.preload, g, blob)
        if not (ok2 and rp2 == true) then all_dump_ok = false end
        results[#results + 1] = name .. "=" .. tostring(rejected) ..
          "(" .. L.safe(L.norm_addr(tostring(perr or rp or ""))) .. ")"
      end
      meta.all_rejected = all_rejected
      meta.all_sem_ok = all_sem_ok
      meta.all_dump_ok = all_dump_ok
      meta.results = table.concat(results, ";")
      meta.wrap_ok = okw and type(wrap) == "function"
      -- Keep runner on original f (not attached, not corrupted).
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p10_malformed", SRC_V4, v4_runner,
                                prepare)
  L.sem(probe, "malformed_runner", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local d = dm.d_run.entry
  local no_entry = d.executed == 0 and d.compiled == 0 and d.replays == 0
  local h = meta.hdr0
  local hdr_ok = h ~= nil and h.magic == "XIB1" and h.format == 2 and
                 h.version == 4 and h.lxflags == 0
  local pass = sem_ok and hdr_ok and meta.all_rejected and meta.all_sem_ok and
               meta.all_dump_ok and no_entry and meta.wrap_ok
  L.crit(probe, "P9", "malformed_metadata_fail_closed", pass,
    "sem=" .. tostring(sem_ok) .. ";hdr=" .. L.enc(hdr_str(h)) ..
    ";rejected=" .. tostring(meta.all_rejected) ..
    ";targetsem=" .. tostring(meta.all_sem_ok) ..
    ";targetdump=" .. tostring(meta.all_dump_ok) ..
    ";d_run=" .. L.fmt_entry(d) .. ";err=" .. tostring(meta.err))
  L.crit(probe, "P10", "malformed_metadata_no_entry_promotion", no_entry and
    sem_ok, "d_run=" .. L.fmt_entry(d) .. ";sem=" .. tostring(sem_ok))
  L.sem(probe, "candonly_malformed_results",
    "all_rej=" .. tostring(meta.all_rejected) ..
    "|all_sem=" .. tostring(meta.all_sem_ok) ..
    "|all_dump=" .. tostring(meta.all_dump_ok) ..
    "|entry_exec=" .. tostring(d.executed) .. "|" .. tostring(meta.results))
  L.info(probe, "malformed_results", L.safe(tostring(meta.results)))
  L.info(probe, "malformed_run", L.fmt_entry(d))
end)

L.finish(probe)
