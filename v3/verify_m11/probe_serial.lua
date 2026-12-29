-- Verifier-owned M11-S1 P9/P10 legacy v4/v5 blob non-activation, malformed/
-- adversarial metadata fail-closed, and serialization byte-compatibility.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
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
