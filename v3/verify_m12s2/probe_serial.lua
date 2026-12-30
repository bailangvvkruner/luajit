-- W3 independent M12-S2 serialization format/version/mutation probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_serial"
L.header(probe)

local bit = require("bit")

local function u32le(s, o)
  local a, b, c, d = s:byte(o + 1, o + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end

local function put_u32le(s, o, v)
  local out = {}
  for i = 0, 3 do out[#out + 1] = string.char(bit.band(bit.rshift(v, i * 8), 0xff)) end
  return s:sub(1, o) .. table.concat(out) .. s:sub(o + 5)
end

local function crc32(s)
  local crc = 0xffffffff
  for i = 1, #s do
    crc = bit.bxor(crc, s:byte(i))
    for _ = 1, 8 do
      local lsb = bit.band(crc, 1)
      crc = bit.rshift(crc, 1)
      if lsb ~= 0 then crc = bit.bxor(crc, 0xedb88320) end
    end
  end
  return bit.bxor(crc, 0xffffffff)
end

local function fix_crc(blob)
  local c = crc32(blob:sub(49))
  if c < 0 then c = c + 4294967296 end
  return put_u32le(blob, 16, c)
end

local function hdr(blob)
  if type(blob) ~= "string" or #blob < 48 or blob:sub(1, 4) ~= "XIB1" then
    return nil
  end
  return {
    format = u32le(blob, 4), version = u32le(blob, 8),
    payload_len = u32le(blob, 12), checksum = u32le(blob, 16),
    sizebc = u32le(blob, 20), sizekgc = u32le(blob, 24),
    numparams = u32le(blob, 28), framesize = u32le(blob, 32),
    flags = u32le(blob, 36), hash_lo = u32le(blob, 40),
    hash_hi = u32le(blob, 44),
  }
end

local function payload_layout(blob, fmt, ver)
  local h = hdr(blob)
  if not h then return nil end
  local ncount = (fmt == 3) and 12 or 11
  local p = 48
  local c = {}
  for i = 1, ncount do c[i] = u32le(blob, p + (i - 1) * 4) end
  local pos = p + ncount * 4
  local lay = { h = h, fmt = fmt, ver = ver, c = c,
    nblocks = c[2], ninsns = c[3], nphis = c[4], nphiargs = c[5],
    npreds = c[6], nconsts = c[7], ndefs = c[8], nopargs = c[9],
    ndefslots = c[10], nloops = c[11], ncallsites = (fmt == 3) and c[12] or 0 }
  lay.blocks = pos; pos = pos + lay.nblocks * 44
  lay.insns = pos; pos = pos + lay.ninsns * 28
  lay.phis = pos; pos = pos + lay.nphis * 16
  lay.phiargs = pos; pos = pos + lay.nphiargs * 4
  lay.preds = pos; pos = pos + lay.npreds * 4
  lay.consts = pos; pos = pos + lay.nconsts * 16
  lay.opargs = pos; pos = pos + lay.nopargs * 4
  lay.paramreq = pos; pos = pos + h.numparams
  lay.defslots = pos; pos = pos + lay.ndefslots * 8
  lay.loops = pos; pos = pos + lay.nloops * 20
  lay.callsites = pos
  if fmt == 3 then pos = pos + lay.ncallsites * 68 end
  lay.endpos = pos
  return lay
end

local function find_insn(blob, lay, op)
  for i = 0, lay.ninsns - 1 do
    local off = lay.insns + i * 28
    if u32le(blob, off) == op then return off, i end
  end
  return nil
end

local function dump_f(f)
  local ok, res, err = pcall(L.xi.dump, f)
  if ok and type(res) == "string" then return true, res, nil end
  if ok then return false, nil, tostring(err or "nil") end
  return false, nil, tostring(res)
end

local function preload_f(f, blob)
  local ok, res, err = pcall(L.xi.preload, f, blob)
  return ok, res, err
end

local function optin_f(f)
  return L.optin(f)
end

local SRC6 = [[
local function f(x, y) return #x .. y end
return f
]]
local SRC_ADD = [[
local function f(x) return x + 1 end
return f
]]
local SRC_CAT = [[
local function f(a, b) return a .. b end
return f
]]
local SRC_LEN = [[
local function f(x) return #x end
return f
]]

local function fresh6(label)
  return L.fresh(label or "m12s2_serial_src6", SRC6)[1]
end

local function stat_snap()
  local s = L.entry_stats()
  return { compiled = s.compiled, rejected = s.rejected, executed = s.executed,
    deopts = s.deopts, declined = s.declined, replays = s.replays,
    complete = s.complete, keys_exact = s.keys_exact }
end

local function stat_same(a, b)
  return a.complete and b.complete and a.keys_exact and b.keys_exact and
    a.compiled == b.compiled and a.rejected == b.rejected and
    a.executed == b.executed and a.deopts == b.deopts and
    a.declined == b.declined and a.replays == b.replays
end

L.run(probe, function()
  if not L.is_candidate then return end
  if type(L.xi) ~= "table" or
     type(L.xi.dump) ~= "function" or type(L.xi.preload) ~= "function" then
    L.crit(probe, "P09", "serial_requires_candidate_xi_api",
      false, "xi api unavailable on candidate lane")
    return
  end

  local details = {}
  local function note(k, v) details[#details + 1] = k .. "=" .. tostring(v) end

  -- ---------------- V4 legacy format 2 / version 4 / flags 0 --------------
  local f_v4 = L.fresh("m12s2_serial_v4", SRC_ADD)[1]
  local ok4, r4, e4 = pcall(L.m11.optin, f_v4)
  local v4_ok = ok4 and r4 == f_v4
  local v4blob, v4err = nil, nil
  if v4_ok then
    local okd, blob, derr = dump_f(f_v4)
    v4blob = blob
    v4_ok = okd and type(blob) == "string"
    v4err = derr
  end
  local v4_lay = nil
  if v4_ok then
    local h = hdr(v4blob)
    v4_ok = h ~= nil and h.format == 2 and h.version == 4 and h.flags == 0 and
      h.payload_len == #v4blob - 48 and #v4blob >= 48 + 44
    if v4_ok then
      local c = crc32(v4blob:sub(49))
      if c < 0 then c = c + 4294967296 end
      v4_ok = h.checksum == c
      v4_lay = payload_layout(v4blob, 2, 4)
      v4_ok = v4_ok and v4_lay ~= nil and v4_lay.endpos == #v4blob and
        v4_lay.nblocks >= 1 and v4_lay.ninsns >= 1 and
        v4_lay.ndefslots == v4_lay.ndefs
    end
  end
  local v4_dump2_ok, v4_dump3_ok = false, false
  if v4_ok then
    local d2, b2 = dump_f(f_v4)
    local d3, b3 = dump_f(f_v4)
    v4_dump2_ok = d2 and b2 == v4blob
    v4_dump3_ok = d3 and b3 == v4blob
  end
  local g_v4 = L.fresh("m12s2_serial_v4_fresh", SRC_ADD)[1]
  local v4_pre_ok, v4_pre_d1 = false, false
  if v4_ok then
    local pk, pr, pe = preload_f(g_v4, v4blob)
    v4_pre_ok = pk and pr == true
    local d1, b1 = dump_f(g_v4)
    v4_pre_d1 = d1 and b1 == v4blob
  end
  local v4_call = L.call(f_v4, 5)
  local v4_call2 = L.call(g_v4, 6)
  local v4_okall = v4_ok and v4_dump2_ok and v4_dump3_ok and v4_pre_ok and
    v4_pre_d1 and v4_call == "OK:6" and v4_call2 == "OK:7"
  note("v4_ok", v4_okall)

  -- M12-S2 must reject existing V4 sidecar and preserve V4 dump/code.
  local v4_rej_ok = false
  if v4_okall then
    local sb = stat_snap()
    local rr, rres, re = optin_f(f_v4)
    local sa = stat_snap()
    local d1, b1 = dump_f(f_v4)
    v4_rej_ok = rr == false and rres == nil and type(re) == "string" and #re > 0 and
      sa.rejected == sb.rejected + 1 and sa.compiled == sb.compiled and
      d1 and b1 == v4blob and L.call(f_v4, 7) == "OK:8"
  end
  note("v4_rej", v4_rej_ok)

  -- ---------------- V5 callframe format 3 / version 5 / flags 0 ------------
  local v5_avail, v5_ok, v5_blob, v5_skip = false, true, nil, true
  if type(L.xi.jit) == "table" and type(L.xi.jit.compile_callframe) == "function" then
    local f_v5 = L.fresh("m12s2_serial_v5", SRC_ADD)[1]
    local okc, cv = pcall(L.xi.jit.compile_callframe, f_v5)
    if okc and cv == f_v5 then
      v5_avail = true
      v5_skip = false
      local okd, blob = dump_f(f_v5)
      v5_blob = blob
      v5_ok = okd and type(blob) == "string"
      if v5_ok then
        local h = hdr(blob)
        v5_ok = h ~= nil and h.format == 3 and h.version == 5 and h.flags == 0 and
          h.payload_len == #blob - 48 and #blob >= 48 + 48
        if v5_ok then
          local c = crc32(blob:sub(49))
          if c < 0 then c = c + 4294967296 end
          v5_ok = c == h.checksum
          local lay = payload_layout(blob, 3, 5)
          v5_ok = v5_ok and lay ~= nil and lay.endpos == #blob and
            lay.nblocks >= 1 and lay.ninsns >= 1 and
            lay.ndefslots == lay.ndefs
          if v5_ok then
            local d2, b2 = dump_f(f_v5)
            local d3, b3 = dump_f(f_v5)
            v5_ok = d2 and d3 and b2 == blob and b3 == blob
          end
        end
      end
      if v5_ok then
        -- Legacy preload rejects V5 callframe sidecar atomically; M12-S2
        -- opt-in rejects existing V5 and preserves dump.
        local pk, pr, pe = preload_f(f_v5, v5_blob)
        local flush_rej = pk and pr == nil and type(pe) == "string" and #pe > 0
        local sb = stat_snap()
        local rr, rres, re = optin_f(f_v5)
        local sa = stat_snap()
        local d1, b1 = dump_f(f_v5)
        v5_ok = flush_rej and rr == false and rres == nil and
          type(re) == "string" and #re > 0 and
          sa.rejected == sb.rejected + 1 and d1 and b1 == v5_blob and
          L.call(f_v5, 9) == "OK:10"
        note("v5_pre_rej", flush_rej)
        note("v5_m12_rej", rr == false)
      end
      note("v5_layout", v5_ok)
    end
  end
  note("v5_avail", v5_avail)

  -- ---------------- V6 format 4 / version 6 / flags 0 ---------------------
  local f6 = fresh6("m12s2_serial_v6")
  local okopt, ropt, eropt = optin_f(f6)
  local v6_ok = okopt and ropt == f6
  local blob = nil
  if v6_ok then
    local okd, b, de = dump_f(f6)
    blob = b
    v6_ok = okd and type(b) == "string"
  end
  local lay = nil
  local lenoff, catoff = nil, nil
  if v6_ok then
    local h = hdr(blob)
    v6_ok = h ~= nil and h.format == 4 and h.version == 6 and h.flags == 0 and
      h.payload_len == #blob - 48 and #blob >= 48 + 44 + 2 * 4
    if v6_ok then
      local c = crc32(blob:sub(49))
      if c < 0 then c = c + 4294967296 end
      v6_ok = c == h.checksum
      lay = payload_layout(blob, 4, 6)
      v6_ok = v6_ok and lay ~= nil and lay.endpos == #blob and
        lay.nblocks >= 1 and lay.ninsns >= 2 and lay.ndefs >= 2 and
        lay.ndefslots == lay.ndefs and lay.nopargs >= 2 and
        lay.nloops <= lay.nblocks * 2 and
        h.numparams == 2 and h.framesize >= 2 and h.sizebc >= 2 and
        h.sizekgc >= 0
      lenoff = find_insn(blob, lay, 33)
      catoff = find_insn(blob, lay, 34)
      v6_ok = v6_ok and lenoff ~= nil and catoff ~= nil
    end
  end
  note("v6_layout", v6_ok)

  -- Dump stability and no activation on xi.dump.
  v6_ok = v6_ok and L.entry_stats().complete and L.entry_stats().keys_exact
  local dump_stable_ok = false
  if v6_ok then
    L.statsreset()
    local b0 = stat_snap()
    local d1, b1 = dump_f(f6)
    local d2, b2 = dump_f(f6)
    local d3, b3 = dump_f(f6)
    local a0 = stat_snap()
    local rsnap = stat_same(b0, a0) and b0.executed == 0 and b0.compiled == 0
    dump_stable_ok = d1 and d2 and d3 and b1 == blob and b2 == blob and b3 == blob and rsnap
  end
  note("v6_dump_stable", dump_stable_ok)

  -- Accepted call after dump uses entry exactly once.
  local call_ok = false
  local call_reason = ""
  if v6_ok then
    collectgarbage("collect")
    L.statsreset()
    local b0 = L.entry_stats()
    local rr = L.call(f6, "ab", "z")
    local a0 = L.entry_stats()
    local d = L.stats_delta(a0, b0)
    call_ok = rr == "OK:2z" and d.complete and d.keys_exact and d.executed == 1 and
      d.len_commits == 1 and d.cat_commits == 1 and d.deopts == 0 and d.replays == 0
    call_reason = rr .. " " .. L.fmt_entry(d)
  end
  note("v6_call", call_ok)

  -- Mutation fail-closed: fresh target must reject and stay bytecode-clean.
  local mut_total, mut_pass, mut_fail = 0, 0, {}
  local function mut_reject(label, mblob, needle)
    mut_total = mut_total + 1
    local g = fresh6("m12s2_serial_mut_" .. label)
    local sb = stat_snap()
    local okp, res, err = preload_f(g, mblob)
    local sa = stat_snap()
    local pass = okp and res == nil and type(err) == "string" and #err > 0 and
      stat_same(sb, sa)
    if pass and needle then pass = err:find(needle, 1, true) ~= nil end
    local cr = L.call(g, "ab", "z")
    if pass and cr ~= "OK:2z" then pass = false end
    local sc = stat_snap()
    if pass and (sc.executed ~= sa.executed or sc.cat_commits ~= sa.cat_commits) then
      pass = false
    end
    if pass then mut_pass = mut_pass + 1
    else mut_fail[#mut_fail + 1] = label .. ":" .. tostring(res) .. ":" .. tostring(err) .. ":" .. tostring(cr) end
  end

  if v6_ok then
    mut_reject("short_header", blob:sub(1, 24))
    mut_reject("magic", put_u32le(blob, 0, 0x31424959), "bad XI blob magic")
    for _, fmt in ipairs({ 0, 1, 5, 99 }) do
      mut_reject("fmt" .. fmt, put_u32le(blob, 4, fmt), "unsupported XI blob format")
    end
    for _, ver in ipairs({ 0, 3, 7, 99 }) do
      mut_reject("ver" .. ver, put_u32le(blob, 8, ver))
    end
    local pairs_bad = {
      {2,4},{2,5},{2,6},{3,4},{3,5},{3,6},{4,4},{4,5},
    }
    for _, p in ipairs(pairs_bad) do
      mut_reject("fmt" .. p[1] .. "ver" .. p[2],
        put_u32le(put_u32le(blob, 4, p[1]), 8, p[2]))
    end
    mut_reject("fmt2ver4_v6payload",
      put_u32le(put_u32le(blob, 4, 2), 8, 4))
    mut_reject("fmt3ver5_v6payload",
      put_u32le(put_u32le(blob, 4, 3), 8, 5))
    mut_reject("payload_len_m1", put_u32le(blob, 12, lay.h.payload_len - 1))
    mut_reject("payload_len_p1", put_u32le(blob, 12, lay.h.payload_len + 1))
    mut_reject("bad_crc", put_u32le(blob, 16, bit.bxor(lay.h.checksum, 1)),
      "checksum mismatch")
    mut_reject("flags1", put_u32le(blob, 36, 1), "bad XI blob flags")
    mut_reject("flags_unknown", put_u32le(blob, 36, 0x100), "bad XI blob flags")
    mut_reject("sizebc", put_u32le(blob, 20, lay.h.sizebc + 1))
    mut_reject("sizekgc", put_u32le(blob, 24, lay.h.sizekgc + 1))
    mut_reject("numparams", put_u32le(blob, 28, lay.h.numparams + 1))
    mut_reject("framesize", put_u32le(blob, 32, lay.h.framesize + 1))
    mut_reject("fingerprint", put_u32le(blob, 40, lay.h.hash_lo + 1),
      "fingerprint mismatch")
    local trail = blob .. "\0"
    trail = fix_crc(put_u32le(trail, 12, lay.h.payload_len + 1))
    mut_reject("trailing_payload", trail)
    local insertpos = 48 + 44
    local callcount = blob:sub(1, insertpos) .. "\0\0\0\0" .. blob:sub(insertpos + 1)
    callcount = fix_crc(put_u32le(callcount, 12, lay.h.payload_len + 4))
    mut_reject("format4_callcount", callcount)
    local function pm(off, val) return fix_crc(put_u32le(blob, off, val)) end
    mut_reject("nblocks_overflow", pm(48 + 4, lay.nblocks + 1))
    mut_reject("ninsns_overflow", pm(48 + 8, 0xffffffff))
    mut_reject("ndefslots_mismatch", pm(48 + 36, lay.ndefslots + 1))
    mut_reject("truncated_payload", blob:sub(1, #blob - 1))
    local first_insn = lay.insns
    mut_reject("opcode99", pm(first_insn, 99))
    mut_reject("opcode31_call", pm(first_insn, 31))
    mut_reject("opcode35", pm(first_insn, 35))
    -- LEN field mutations: imm, b range, source PC 0/out.
    mut_reject("len_imm1", pm(lenoff + 4 * 4, 1))
    mut_reject("len_b255", pm(lenoff + 3 * 4, 255))
    mut_reject("len_srcpc0", pm(lenoff + 5 * 4, 0))
    mut_reject("len_srcpc_out", pm(lenoff + 5 * 4, lay.h.sizebc))
    -- CAT field mutations: n<2, B/C range, A out, source PC 0/out.
    mut_reject("cat_n1", pm(catoff + 4 * 4, 1))
    mut_reject("cat_b_out", pm(catoff + 3 * 4, lay.nopargs + 7))
    mut_reject("cat_a_out", pm(catoff + 2 * 4, lay.nopargs + 1))
    mut_reject("cat_srcpc0", pm(catoff + 5 * 4, 0))
    mut_reject("cat_srcpc_out", pm(catoff + 5 * 4, lay.h.sizebc))
    local cat_a = u32le(blob, catoff + 2 * 4)
    local cat_def = u32le(blob, catoff + 4)
    if cat_a < lay.nopargs then
      mut_reject("cat_oparg_range", fix_crc(put_u32le(blob, lay.opargs + cat_a * 4, lay.ndefs)))
    end
    if cat_def < lay.ndefs then
      mut_reject("cat_defslot_range", fix_crc(put_u32le(blob, lay.defslots + cat_def * 8, 255)))
      mut_reject("cat_defslot_nslots0", fix_crc(put_u32le(blob, lay.defslots + cat_def * 8 + 4, 0)))
    end
  end
  local mutations_ok = v6_ok and mut_total >= 50 and mut_pass == mut_total
  note("mutations", mut_pass .. "/" .. mut_total .. " fail=" .. table.concat(mut_fail, ";"))

  -- Failed mutation on an active V6 sidecar preserves active marker/dump.
  local active_ok = false
  if v6_ok then
    local active = fresh6("m12s2_serial_active")
    local ao, ar, ae = optin_f(active)
    local okd, activeblob = dump_f(active)
    active_ok = ao and ar == active and okd and type(activeblob) == "string" and
      activeblob == blob
    if active_ok then
      local muts = {
        put_u32le(activeblob, 0, 0x31424959),
        put_u32le(activeblob, 36, 1),
        put_u32le(activeblob, 16, bit.bxor(lay.h.checksum, 1)),
        fix_crc(put_u32le(activeblob, lay.insns, 99)),
        put_u32le(activeblob, 40, lay.h.hash_lo + 1),
      }
      local active_any_commit = false
      for i = 1, #muts do
        local pk, pr, pe = preload_f(active, muts[i])
        local d1, b1 = dump_f(active)
        if not (pk and pr == nil and type(pe) == "string" and #pe > 0 and
                d1 and b1 == activeblob) then
          active_ok = false
          note("active_mut_" .. i, tostring(pr) .. ":" .. tostring(pe))
        end
        collectgarbage("collect")
        L.statsreset()
        local sb = L.entry_stats()
        local cr = L.call(active, "ab", "q")
        local sa = L.entry_stats()
        local dd = L.stats_delta(sa, sb)
        local accepted = dd.complete and dd.keys_exact and dd.executed == 1 and
          dd.len_commits == 1 and dd.cat_commits == 1 and dd.deopts == 0 and
          dd.declined == 0 and dd.replays == 0
        if cr == "OK:2q" and accepted then
          active_any_commit = true
        else
          active_ok = false
          note("active_call_" .. i, L.fmt_entry(dd))
        end
      end
      if not active_any_commit then
        active_ok = false
        note("active_any_commit", false)
      end
    end
  end
  note("active_preserved", active_ok)

  -- Same-blob preload clears active marker (inert), fresh preload inert;
  -- re-optin attaches once; dump identity preserved throughout.
  local clear_ok, inert_ok = false, false
  if v6_ok then
    clear_ok = true
    local fc = fresh6("m12s2_serial_clear")
    local o1, r1 = optin_f(fc)
    clear_ok = o1 and r1 == fc
    if clear_ok then
      local d0, b0 = dump_f(fc)
      clear_ok = d0 and b0 == blob
      local pk0, pr0 = preload_f(fc, blob)
      clear_ok = clear_ok and pk0 and pr0 == true
      collectgarbage("collect")
      L.statsreset()
      local sb = L.entry_stats()
      local cr = L.call(fc, "xy", "z")
      local sa = L.entry_stats()
      local dd = L.stats_delta(sa, sb)
      clear_ok = clear_ok and cr == "OK:2z" and dd.executed == 0 and
        dd.cat_commits == 0 and dd.len_commits == 0
      local d1, b1 = dump_f(fc)
      clear_ok = clear_ok and d1 and b1 == blob
      local o2, r2 = optin_f(fc)
      local o3, r3 = optin_f(fc)
      clear_ok = clear_ok and o2 and r2 == fc and o3 and r3 == fc
      local d2, b2 = dump_f(fc)
      clear_ok = clear_ok and d2 and b2 == blob
      collectgarbage("collect")
      L.statsreset()
      local sb2 = L.entry_stats()
      local cr2 = L.call(fc, "ab", "c")
      local sa2 = L.entry_stats()
      local dd2 = L.stats_delta(sa2, sb2)
      clear_ok = clear_ok and cr2 == "OK:2c" and dd2.executed == 1 and
        dd2.len_commits == 1 and dd2.cat_commits == 1 and dd2.replays == 0
    end
    local fi = fresh6("m12s2_serial_inert")
    local pk, pr = preload_f(fi, blob)
    local inert_preload = pk and pr == true
    collectgarbage("collect")
    L.statsreset()
    local sb = L.entry_stats()
    local cr = L.call(fi, "ab", "c")
    local sa = L.entry_stats()
    local dd = L.stats_delta(sa, sb)
    local inert_call1 = cr == "OK:2c" and dd.executed == 0 and
      dd.cat_commits == 0 and dd.len_commits == 0
    local d0, b0 = dump_f(fi)
    local inert_dump0 = d0 and b0 == blob
    local o1, r1 = optin_f(fi)
    local inert_optin = o1 and r1 == fi
    local d1, b1 = dump_f(fi)
    local inert_dump1 = d1 and b1 == blob
    collectgarbage("collect")
    L.statsreset()
    local sc = L.entry_stats()
    local cr2 = L.call(fi, "abc", "!")
    local sd = L.entry_stats()
    local dd2 = L.stats_delta(sd, sc)
    local inert_call2 = cr2 == "OK:3!" and dd2.executed == 1 and
      dd2.len_commits == 1 and dd2.cat_commits == 1 and dd2.replays == 0
    inert_ok = inert_preload and inert_call1 and inert_dump0 and
      inert_optin and inert_dump1 and inert_call2
    note("inert_preload", inert_preload)
    note("inert_call1", inert_call1)
    note("inert_dump0", inert_dump0)
    note("inert_optin", inert_optin)
    note("inert_dump1", inert_dump1)
    note("inert_call2", tostring(inert_call2) .. ":" .. L.fmt_entry(dd2))
  end
  note("clear_reoptin", clear_ok)
  note("fresh_inert", inert_ok)

  -- Mismatched prototype preload rejection; legacy compile/dump rejection on
  -- no-sidecar CAT/LEN; legacy compile on active V6 rejected.
  local mismatch_ok, legacy_reject_ok = false, false
  if v6_ok then
    local gm = L.fresh("m12s2_serial_other", SRC_CAT)[1]
    local pk, pr, pe = preload_f(gm, blob)
    mismatch_ok = pk and pr == nil and type(pe) == "string" and #pe > 0 and
      L.call(gm, "a", "b") == "OK:ab"
    local o1, r1 = optin_f(gm)
    local okd, gb = dump_f(gm)
    mismatch_ok = mismatch_ok and o1 and r1 == gm and okd and hdr(gb) and
      hdr(gb).format == 4

    local lcat = L.fresh("m12s2_serial_lcat", SRC_CAT)[1]
    local lc_ok, lc_res, lc_err = pcall(L.xi.compile, lcat)
    local ld_ok, ld_res, ld_err = dump_f(lcat)
    local lcat_call = L.call(lcat, "a", "b")
    local lo_ok, lo_res = optin_f(lcat)
    local lod, lob = dump_f(lcat)
    local llen = L.fresh("m12s2_serial_llen", SRC_LEN)[1]
    local lc2_ok, lc2_res, lc2_err = pcall(L.xi.compile, llen)
    local ld2_ok, ld2_res, ld2_err = dump_f(llen)
    local llen_call = L.call(llen, "abc")
    local lo2_ok, lo2_res = optin_f(llen)
    local lod2, lob2 = dump_f(llen)
    legacy_reject_ok = lc_ok and lc_res == nil and type(lc_err) == "string" and
      not ld_ok and type(ld_err) == "string" and lcat_call == "OK:ab" and
      lo_ok and lo_res == lcat and lod and hdr(lob) and hdr(lob).format == 4 and
      lc2_ok and lc2_res == nil and type(lc2_err) == "string" and
      not ld2_ok and type(ld2_err) == "string" and llen_call == "OK:3" and
      lo2_ok and lo2_res == llen and lod2 and hdr(lob2) and hdr(lob2).format == 4

    -- Legacy xi.compile on existing active V6 sidecar rejects, dump and entry preserved.
    local f_lc = fresh6("m12s2_serial_legacy_compile")
    optin_f(f_lc)
    local okb, lb = dump_f(f_lc)
    local sb = stat_snap()
    local cok, cres, cerr = pcall(L.xi.compile, f_lc)
    local sa = stat_snap()
    local d1, b1 = dump_f(f_lc)
    local cr = L.call(f_lc, "ab", "z")
    legacy_reject_ok = legacy_reject_ok and okb and cok and cres == nil and
      type(cerr) == "string" and cerr:find("v6 sidecar rejected", 1, true) ~= nil and
      d1 and b1 == lb and stat_same(sb, sa) and cr == "OK:2z"
  end
  note("mismatch", mismatch_ok)
  note("legacy_reject", legacy_reject_ok)

  -- V4/V5 opcode gating mutations (opcodes 33/34 rejected in legacy blobs).
  local v4_op_ok, v5_op_ok = true, true
  if v4_okall and v4_lay then
    local insns4 = 48 + 44 + v4_lay.nblocks * 44
    for _, op in ipairs({ 33, 34 }) do
      local mut = fix_crc(put_u32le(v4blob, insns4, op))
      local g = L.fresh("m12s2_serial_v4_op_" .. op, SRC_ADD)[1]
      local pk, pr, pe = preload_f(g, mut)
      if not (pk and pr == nil and type(pe) == "string" and #pe > 0 and
              L.call(g, 3) == "OK:4") then
        v4_op_ok = false
        note("v4_op_" .. op, tostring(pr) .. ":" .. tostring(pe))
      end
    end
  else
    v4_op_ok = false
  end
  if v5_avail and v5_ok and v5_blob then
    local v5_lay = payload_layout(v5_blob, 3, 5)
    if v5_lay and v5_lay.nblocks >= 1 and v5_lay.ninsns >= 1 then
      local insns5 = 48 + 48 + v5_lay.nblocks * 44
      for _, op in ipairs({ 33, 34 }) do
        local mut = fix_crc(put_u32le(v5_blob, insns5, op))
        local g = L.fresh("m12s2_serial_v5_op_" .. op, SRC_ADD)[1]
        local pk, pr, pe = preload_f(g, mut)
        if not (pk and pr == nil and type(pe) == "string" and #pe > 0 and
                L.call(g, 4) == "OK:5") then
          v5_op_ok = false
          note("v5_op_" .. op, tostring(pr) .. ":" .. tostring(pe))
        end
      end
    end
  elseif v5_avail and not v5_ok then
    v5_op_ok = false
  end
  note("v4_op_gating", v4_op_ok)
  note("v5_op_gating", v5_op_ok)

  local final = L.entry_stats()
  local replays_ok = final.complete and final.keys_exact and
    final.raw.entry_replays == 0

  L.crit(probe, "P09", "serial_v4_legacy_identity",
    v4_okall and v4_rej_ok,
    table.concat(details, ";"))
  L.crit(probe, "P09", "serial_v5_callframe_format3",
    (not v5_avail) or v5_ok,
    "avail=" .. tostring(v5_avail) .. " ok=" .. tostring(v5_ok))
  L.crit(probe, "P09", "serial_v6_format4_layout_crc", v6_ok,
    table.concat(details, ";"))
  L.crit(probe, "P09", "serial_v6_dump_stable_no_activation",
    dump_stable_ok and call_ok,
    "dump=" .. tostring(dump_stable_ok) .. " call=" .. tostring(call_reason))
  L.crit(probe, "P09", "serial_v6_mutations_fail_closed",
    mutations_ok,
    "pass=" .. tostring(mut_pass) .. "/" .. tostring(mut_total) ..
    " fail=" .. table.concat(mut_fail, ";"))
  L.crit(probe, "P09", "serial_v6_active_preserved_on_mutation",
    active_ok, "active=" .. tostring(active_ok))
  L.crit(probe, "P09", "serial_v6_preload_inert_clear_reoptin",
    clear_ok and inert_ok,
    "clear=" .. tostring(clear_ok) .. " inert=" .. tostring(inert_ok))
  L.crit(probe, "P09", "serial_v6_mismatch_and_legacy_reject",
    mismatch_ok and legacy_reject_ok,
    "mismatch=" .. tostring(mismatch_ok) .. " legacy=" .. tostring(legacy_reject_ok))
  L.crit(probe, "P09", "serial_v4_v5_opcode_gating",
    v4_op_ok and v5_op_ok,
    "v4=" .. tostring(v4_op_ok) .. " v5=" .. tostring(v5_op_ok) ..
    " avail5=" .. tostring(v5_avail))
  L.crit(probe, "P09", "serial_probe_replays_zero", replays_ok,
    L.fmt_entry(final))
  local overall = v4_okall and v4_rej_ok and ((not v5_avail) or v5_ok) and
    v6_ok and dump_stable_ok and call_ok and mutations_ok and active_ok and
    clear_ok and inert_ok and mismatch_ok and legacy_reject_ok and
    v4_op_ok and v5_op_ok and replays_ok
  L.sem(probe, "candonly_serial_ok", overall and "serial_ok" or "serial_bad")
end)
