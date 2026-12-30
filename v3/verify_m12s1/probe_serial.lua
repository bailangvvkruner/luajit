-- Verifier-owned M12-S1 P09/P10/P12 serialization, preload and mutated-v4-blob
-- probe: v4/v5 blobs never activate M12 entry, M12 runtime marker is never
-- serialized (flags zero), same-blob preload clears M12 marker/registry with
-- blob identity preserved, failed/different/v5 preloads clear nothing, fresh
-- preload never activates, re-opt-in works cleanly, and malformed/mutated v4
-- blobs (opcode/PC/constant/table-index/flags/header/payload) fail closed
-- without entry counter movement or marker corruption.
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

local SRC_MIX = [[
local function f(t, x, s)
  local a = { x, x + 1 }
  local b = { 1, 2, 3, s = "q" }
  local c = "cc"
  t.a = a
  t["pk"] = b
  t[x + 10] = c
  t[x + 20] = s
  return a, b, t[x + 10], t[x + 20], t.a, t.pk
end
return f
]]

local function fresh_fn(label, src)
  return L.fresh(probe, label, src)[1]
end

local function u32(s, o)
  local a, b, c, d = s:byte(o + 1, o + 4)
  if not a then return nil end
  return a + b * 256 + c * 65536 + d * 16777216
end

local function put_u32(s, off0, v)
  local b1 = bit.band(v, 0xFF)
  local b2 = bit.band(bit.rshift(v, 8), 0xFF)
  local b3 = bit.band(bit.rshift(v, 16), 0xFF)
  local b4 = bit.band(bit.rshift(v, 24), 0xFF)
  return s:sub(1, off0) .. string.char(b1, b2, b3, b4) .. s:sub(off0 + 5)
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

local function rewrite_payload_u32(s, off0, v)
  local b = put_u32(s, off0, v)
  local plen = u32(b, 12)
  if not plen or 48 + plen ~= #b then return b end
  local crc = crc32_bytes(b:sub(49, 48 + plen))
  return put_u32(b, 16, crc)
end

local function rewrite_header_u32(s, off0, v)
  return put_u32(s, off0, v)
end

local function mutate_byte(s, pos, x)
  if type(s) ~= "string" or pos < 1 or pos > #s then return s end
  local b = s:byte(pos)
  b = (b ~ x) % 256
  return s:sub(1, pos - 1) .. string.char(b) .. s:sub(pos + 1)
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
  return "magic=" .. tostring(h.magic) .. ",fmt=" .. tostring(h.format) ..
         ",ver=" .. tostring(h.version) ..
         ",plen=" .. tostring(h.payload_len) ..
         ",flags=" .. tostring(h.lxflags) .. ",size=" .. tostring(h.size)
end

local function hdr_v4(h)
  return h ~= nil and h.magic == "XIB1" and h.format == 2 and
         h.version == 4 and h.lxflags == 0
end

local function hdr_v5(h)
  return h ~= nil and h.magic == "XIB1" and h.format == 3 and
         h.version == 5 and h.lxflags == 0
end

-- v4 serialized payload layout (unchanged XIB1 format 2 / version 4):
-- 11 count u32, blocks[11 u32], insns[7 u32], phis[4 u32], phiargs u32,
-- preds u32, consts[tag,idx,num64], opargs u32, paramreq bytes,
-- defslots[2 u32], loops[5 u32]. All offsets are zero-based into the blob.
local function payload_info(s)
  if type(s) ~= "string" or #s < 48 or s:sub(1, 4) ~= "XIB1" then
    return nil
  end
  local plen = u32(s, 12)
  if not plen or 48 + plen ~= #s then return nil end
  local base = 48
  local nblocks = u32(s, base + 4)
  local ninsns = u32(s, base + 8)
  local nphis = u32(s, base + 12)
  local nphiargs = u32(s, base + 16)
  local npreds = u32(s, base + 20)
  local nconsts = u32(s, base + 24)
  local ndefs = u32(s, base + 28)
  local nopargs = u32(s, base + 32)
  local ndefslots = u32(s, base + 36)
  local nloops = u32(s, base + 40)
  local blocks_off = base + 44
  local insns_off = blocks_off + nblocks * 44
  local phis_off = insns_off + ninsns * 28
  local phiargs_off = phis_off + nphis * 16
  local preds_off = phiargs_off + nphiargs * 4
  local consts_off = preds_off + npreds * 4
  local opargs_off = consts_off + nconsts * 16
  local paramreq_off = opargs_off + nopargs * 4
  local defslots_off = paramreq_off
  -- paramreq length is not in counts; derive from prototype via u32? It is
  -- encoded as numparams in LXIR header not serialized here; but total
  -- ndefslots/nloops are enough for consts/tagged offsets we use; verify
  -- consts_off within payload.
  if consts_off + nconsts * 16 > 48 + plen then return nil end
  return {
    plen = plen, nblocks = nblocks, ninsns = ninsns, nphis = nphis,
    nphiargs = nphiargs, npreds = npreds, nconsts = nconsts,
    ndefs = ndefs, nopargs = nopargs, ndefslots = ndefslots,
    nloops = nloops, blocks_off = blocks_off, insns_off = insns_off,
    phis_off = phis_off, phiargs_off = phiargs_off,
    preds_off = preds_off, consts_off = consts_off,
    opargs_off = opargs_off, paramreq_off = paramreq_off,
    defslots_off = defslots_off,
  }
end

local function check_mix_result(f, x, s)
  L.arm_entry_call()
  local ok, a, b, c, d, e, f2 = pcall(f, {}, x, s)
  if not ok then return false, "ERR:" .. L.norm_addr(tostring(a)) end
  local good = type(a) == "table" and type(b) == "table" and
               type(c) == "string" and type(d) == "string" and
               a[1] == x and a[2] == x + 1 and a ~= b and
               b[1] == 1 and b[2] == 2 and b[3] == 3 and b.s == "q" and
               c == "cc" and d == s and e == a and f2 == b
  return good, good and "OK" or "BAD"
end

local function v5_expected(n)
  local i, acc = 1, 0
  while i <= n do
    acc = acc + ((i * 7 + 3) % 97)
    i = i + 1
  end
  return acc, i
end

local function run_v4(f)
  local t1, t2 = { 0 }, { 10 }
  local a1, b1, c1 = f(t1, 4)
  local a2, b2, c2 = f(t2, 7)
  return "a1=" .. tostring(a1) .. "|b1=" .. tostring(b1) ..
         "|c1=" .. tostring(c1) .. "|t1=" .. L.stable(t1, {}, 0) ..
         "|a2=" .. tostring(a2) .. "|b2=" .. tostring(b2) ..
         "|c2=" .. tostring(c2) .. "|t2=" .. L.stable(t2, {}, 0)
end

-- P10/P12: active M12 v4 sidecar header flags zero, bytecode/dump stable,
-- exact opt-in/run counters and oracle semantic parity on a legacy-compatible
-- numeric-loop shape.
L.guard(probe, "m12_v4_sidecar_parity", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals, _o1, dmeta)
      local f = vals[1]
      meta.f = f
      meta.i0 = debug.getinfo(f, "S")
      meta.dump0 = string.dump(f)
      meta.blob_pre = select(1, L.xi.dump(f))
      local c0 = L.entry_stats()
      local okc, res, cerr = L.compile_entry(f)
      local c1 = L.entry_stats()
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      meta.d_compile = L.stats_delta(c1, c0)
      L.record_compile(dmeta, f, okc, res, cerr)
      meta.i1 = debug.getinfo(f, "S")
      meta.dump1 = string.dump(f)
      meta.blob = select(1, L.xi.dump(f))
      meta.hdr = blob_header(meta.blob)
      meta.hdr_pre = blob_header(meta.blob_pre)
      return nil
    end
  end
  local function runner(vals)
    return run_v4(vals[1])
  end
  local o1, o2, dm = L.dual_run(probe, "p10_m12_v4_sidecar", SRC_V4,
                                runner, prepare)
  L.sem(probe, "serial_m12_v4_state", o2)
  if L.is_oracle then return end
  local h = meta.hdr
  local hdr_ok = hdr_v4(h) and hdr_v4(meta.hdr_pre) and
                 type(meta.blob_pre) == "string" and
                 type(meta.blob) == "string" and
                 h and h.lxflags == 0 and
                 meta.hdr_pre and meta.hdr_pre.lxflags == 0
  local ident = meta.okc == true and meta.res == meta.f and
                meta.i0 and meta.i1 and meta.i0.what == "Lua" and
                meta.i1.what == "Lua" and meta.i0.linedefined == meta.i1.linedefined and
                meta.i0.lastlinedefined == meta.i1.lastlinedefined and
                meta.dump0 == meta.dump1
  local comp_ok = meta.d_compile and meta.d_compile.complete == true and
                  meta.d_compile.keys_exact == true and
                  meta.d_compile.compiled == 1 and meta.d_compile.rejected == 0 and
                  meta.d_compile.executed == 0 and meta.d_compile.deopts == 0 and
                  meta.d_compile.guard_failures == 0 and meta.d_compile.declined == 0 and
                  meta.d_compile.postcommit_deopts == 0 and
                  meta.d_compile.alloc_commits == 0 and
                  meta.d_compile.store_commits == 0 and meta.d_compile.replays == 0
  local comp_crit = L.crit_entry_compile(probe, "P10", "serial_v4_optin_compile", dm)
  local run_crit = L.crit_entry_run(probe, "P10", "serial_v4_run_counters", dm, 2, false)
  local drun = dm.d_run.entry or {}
  local run_exact = drun.executed == 2 and drun.deopts == 0 and
                    drun.guard_failures == 0 and drun.declined == 0 and
                    drun.postcommit_deopts == 0 and drun.alloc_commits == 0 and
                    drun.replays == 0 and drun.compiled == 0 and drun.rejected == 0
  local pass = (o1 == o2) and hdr_ok and ident and comp_ok and run_exact and
               comp_crit and run_crit
  local sem_s = "hdr=" .. tostring(hdr_ok) .. "|ident=" .. tostring(ident) ..
                "|comp=" .. tostring(comp_ok) .. "|run=" .. tostring(run_exact) ..
                "|sem=" .. tostring(o1 == o2)
  L.sem(probe, "candonly_serial_v4_sidecar", sem_s)
  L.crit(probe, "P10", "m12_v4_sidecar_flags_zero_dump_stable_state_parity",
    pass, sem_s .. ";h=" .. L.enc(hdr_str(h)) ..
    ";d_comp=" .. L.fmt_entry(meta.d_compile) .. ";d_run=" .. L.fmt_entry(drun))
end)

-- P10/P12: fresh legacy v4 preload never activates M12 entry; direct call and
-- fresh preload execute bytecode only; M12 re-opt-in then attaches cleanly and
-- blob remains identical with flags zero.
L.guard(probe, "legacy_v4_preload_no_m12", function()
  if L.is_oracle then return end
  if not (L.entry_api and L.xi and type(L.xi.preload) == "function" and
          type(L.xi.dump) == "function") then
    L.crit(probe, "P10", "legacy_v4_fresh_preload_no_m12_activation",
      false, "required_api_missing")
    return
  end
  L.reset()
  local ref = fresh_fn("p10_v4_ref", SRC_V4)
  local blob = select(1, L.xi.dump(ref))
  local h = blob_header(blob)
  local g = fresh_fn("p10_v4_fresh_g", SRC_V4)
  local gd0 = string.dump(g)
  local s0 = L.entry_stats()
  local okp, rp, perr = pcall(L.xi.preload, g, blob)
  local s1 = L.entry_stats()
  local dpre = L.stats_delta(s1, s0)
  local gd1 = string.dump(g)
  local gsem = run_v4(g)
  local s2 = L.entry_stats()
  local drun = L.stats_delta(s2, s1)
  local gblob = select(1, L.xi.dump(g))
  local o0 = L.entry_stats()
  local okc, res, cerr = L.compile_entry(g)
  local o1 = L.entry_stats()
  local dopt = L.stats_delta(o1, o0)
  local gsem2 = run_v4(g)
  local o2 = L.entry_stats()
  local dopt_run = L.stats_delta(o2, o1)
  local gblob2 = select(1, L.xi.dump(g))
  local preload_ok = okp and rp == true
  local fresh_no_entry = dpre.complete == true and dpre.keys_exact == true and
                         L.entry_zero_all(dpre) and
                         drun.complete == true and drun.keys_exact == true and
                         L.entry_zero_all(drun)
  local unchanged = gblob == blob and gblob2 == blob and gd0 == gd1
  local opt_ok = okc and res == g and dopt.complete == true and
                  dopt.keys_exact == true and dopt.compiled == 1 and
                  dopt.rejected == 0 and dopt.executed == 0 and
                  dopt.deopts == 0 and dopt.declined == 0 and
                  dopt.replays == 0 and
                  dopt_run.complete == true and dopt_run.executed >= 1 and
                  dopt_run.replays == 0 and gsem == gsem2
  local pass = hdr_v4(h) and preload_ok and fresh_no_entry and unchanged and
               opt_ok
  local sem_s = "hdr=" .. tostring(hdr_v4(h)) .. "|pre=" .. tostring(preload_ok) ..
                "|fresh=" .. tostring(fresh_no_entry) ..
                "|same=" .. tostring(unchanged) .. "|opt=" .. tostring(opt_ok)
  L.sem(probe, "candonly_serial_v4_fresh", sem_s)
  L.crit(probe, "P10", "legacy_v4_fresh_preload_no_m12_activation",
    pass, sem_s .. ";h=" .. L.enc(hdr_str(h)) ..
    ";dpre=" .. L.fmt_entry(dpre) .. ";drun=" .. L.fmt_entry(drun) ..
    ";dopt=" .. L.fmt_entry(dopt) .. ";perr=" .. L.enc(tostring(perr or "")))
end)

-- P10/P09/P12: M12 active marker is never serialized; failed/different preload
-- clears nothing; same-blob preload clears marker with blob identity; after
-- clear no inert activation; re-opt-in/idempotence/clear cycle clean.
L.guard(probe, "m12_marker_preload_clear", function()
  if L.is_oracle then return end
  if not (L.entry_api and L.xi and type(L.xi.preload) == "function" and
          type(L.xi.dump) == "function") then
    L.crit(probe, "P10", "m12_marker_not_serialized_same_blob_preload_clears",
      false, "required_api_missing")
    return
  end
  L.reset()
  local f = fresh_fn("p10_clear_m12_f", SRC_V4)
  local i0 = debug.getinfo(f, "S")
  local d0 = string.dump(f)
  local blob_pre = select(1, L.xi.dump(f))
  local c0 = L.entry_stats()
  local okc, res, cerr = L.compile_entry(f)
  local c1 = L.entry_stats()
  local dcomp = L.stats_delta(c1, c0)
  local blob = select(1, L.xi.dump(f))
  local h = blob_header(blob)
  local i1 = debug.getinfo(f, "S")
  local d1 = string.dump(f)
  local pre_sem = run_v4(f)
  local c2 = L.entry_stats()
  local drun_pre = L.stats_delta(c2, c1)
  -- Failed truncated preload must preserve active marker and blob.
  local bad = blob:sub(1, #blob - 1)
  local p0 = L.entry_stats()
  local bok, brp, berr = pcall(L.xi.preload, f, bad)
  local p1 = L.entry_stats()
  local d_bad = L.stats_delta(p1, p0)
  local blob_after_bad = select(1, L.xi.dump(f))
  local e0 = L.entry_stats()
  local after_bad_sem = run_v4(f)
  local e1 = L.entry_stats()
  local d_after_bad = L.stats_delta(e1, e0)
  local bad_rej = bok and (brp == nil or brp == false) and
                  type(berr) == "string" and #berr > 0
  local bad_preserves = bad_rej and L.entry_zero_all(d_bad) and
                        blob_after_bad == blob and
                        d_after_bad.complete == true and
                        d_after_bad.executed == 2 and
                        d_after_bad.deopts == 0 and d_after_bad.replays == 0 and
                        after_bad_sem == pre_sem
  -- Same-blob preload clears marker and registry.
  local q0 = L.entry_stats()
  local qok, qrp, qerr = pcall(L.xi.preload, f, blob)
  local q1 = L.entry_stats()
  local d_clear = L.stats_delta(q1, q0)
  local blob_after_clear = select(1, L.xi.dump(f))
  local z0 = L.entry_stats()
  local post_sem = run_v4(f)
  local z1 = L.entry_stats()
  local d_post = L.stats_delta(z1, z0)
  local clear_ok = qok and qrp == true and L.entry_zero_all(d_clear) and
                   blob_after_clear == blob and
                   L.entry_zero_all(d_post) and post_sem == pre_sem
  -- Re-opt-in works once, then idempotent, then clears again.
  local r0 = L.entry_stats()
  local rok, rres, rerr = L.compile_entry(f)
  local r1 = L.entry_stats()
  local d_reopt = L.stats_delta(r1, r0)
  local r2 = L.entry_stats()
  local iok, ires, ierr = L.compile_entry(f)
  local r3 = L.entry_stats()
  local d_idem = L.stats_delta(r3, r2)
  local e20 = L.entry_stats()
  local re_sem = run_v4(f)
  local e21 = L.entry_stats()
  local d_runs = L.stats_delta(e21, e20)
  local p20 = L.entry_stats()
  local p2ok, p2rp, p2err = pcall(L.xi.preload, f, blob)
  local p21 = L.entry_stats()
  local d_clear2 = L.stats_delta(p21, p20)
  local b0 = L.entry_stats()
  local post2_sem = run_v4(f)
  local b1 = L.entry_stats()
  local d_post2 = L.stats_delta(b1, b0)
  local reopt_ok = rok and rres == f and d_reopt.complete == true and
                   d_reopt.compiled == 1 and d_reopt.rejected == 0 and
                   d_reopt.executed == 0 and d_reopt.replays == 0 and
                   iok and ires == f and L.entry_zero_all(d_idem) and
                   d_runs.complete == true and d_runs.executed >= 1 and
                   d_runs.replays == 0 and re_sem == pre_sem and
                   p2ok and p2rp == true and L.entry_zero_all(d_clear2) and
                   L.entry_zero_all(d_post2) and post2_sem == pre_sem and
                   select(1, L.xi.dump(f)) == blob
  -- Fresh target preload of v4 blob can succeed legacy-only or reject, but
  -- never activates M12; re-opt-in clean after either outcome.
  local g = fresh_fn("p10_clear_m12_g", SRC_V4)
  local gd0 = string.dump(g)
  local gs0 = L.entry_stats()
  local gokp, grp, gperr = pcall(L.xi.preload, g, blob)
  local gs1 = L.entry_stats()
  local gpre_d = L.stats_delta(gs1, gs0)
  local gsem = run_v4(g)
  local gs2 = L.entry_stats()
  local gpre_run = L.stats_delta(gs2, gs1)
  local g_opt0 = L.entry_stats()
  local gokc, gres, gcerr = L.compile_entry(g)
  local g_opt1 = L.entry_stats()
  local gopt_d = L.stats_delta(g_opt1, g_opt0)
  local gsem2 = run_v4(g)
  local g_opt2 = L.entry_stats()
  local gopt_run = L.stats_delta(g_opt2, g_opt1)
  local gblob = select(1, L.xi.dump(g))
  local fresh_pre_ok = gokp and (grp == true or grp == nil or grp == false)
  local fresh_no_entry = fresh_pre_ok and
                         L.entry_zero_all(gpre_d) and
                         L.entry_zero_all(gpre_run) and
                         string.dump(g) == gd0 and gsem == pre_sem
  local fresh_reopt_ok = gokc and gres == g and gopt_d.complete == true and
                         gopt_d.compiled == 1 and gopt_d.rejected == 0 and
                         gopt_run.complete == true and gopt_run.executed >= 1 and
                         gopt_run.replays == 0 and gsem2 == pre_sem and
                         gblob == blob
  local hpre = blob_header(blob_pre)
  local ser_hdr = hdr_v4(h) and hdr_v4(hpre) and h.lxflags == 0 and
                  hpre.lxflags == 0 and h.magic == "XIB1" and
                  hpre.magic == "XIB1"
  local marker_not_serialized = ser_hdr and
                                i0.what == "Lua" and i1.what == "Lua" and
                                d0 == d1 and okc and res == f and
                                dcomp.complete == true and dcomp.compiled == 1 and
                                dcomp.rejected == 0 and dcomp.executed == 0 and
                                dcomp.replays == 0
  local pass = marker_not_serialized and drun_pre.complete == true and
               drun_pre.executed == 2 and drun_pre.replays == 0 and
               bad_preserves and clear_ok and reopt_ok and fresh_no_entry and
               fresh_reopt_ok
  local sem_s = "ser=" .. tostring(marker_not_serialized) ..
                "|hdr=" .. tostring(ser_hdr) ..
                "|id=" .. tostring(i0.what == "Lua" and i1.what == "Lua") ..
                "|dump=" .. tostring(d0 == d1) ..
                "|bad=" .. tostring(bad_preserves) ..
                "|clear=" .. tostring(clear_ok) ..
                "|reopt=" .. tostring(reopt_ok) ..
                "|fresh=" .. tostring(fresh_no_entry) ..
                "|freopt=" .. tostring(fresh_reopt_ok) .. "|sem=" .. tostring(post_sem)
  L.sem(probe, "candonly_serial_m12_clear", sem_s)
  L.crit(probe, "P10", "m12_marker_not_serialized_same_blob_preload_clears",
    pass, sem_s .. ";h=" .. L.enc(hdr_str(h)) ..
    ";dcomp=" .. L.fmt_entry(dcomp) ..
    ";dpre=" .. L.fmt_entry(drun_pre) ..
    ";dbad=" .. L.fmt_entry(d_bad) ..
    ";dpost=" .. L.fmt_entry(d_post) ..
    ";gpre=" .. L.fmt_entry(gpre_d) ..
    ";gopt=" .. L.fmt_entry(gopt_d) ..
    ";gerr=" .. L.enc(tostring(cerr or "") .. "/" .. tostring(gperr or "") ..
                     "/" .. tostring(gcerr or "")))
  L.crit(probe, "P09", "failed_preload_preserves_active_marker_and_blob",
    bad_preserves and clear_ok,
    "bad=" .. tostring(bad_preserves) .. ";clear=" .. tostring(clear_ok) ..
    ";dbad=" .. L.fmt_entry(d_bad))
  L.crit(probe, "P12", "preload_clear_and_reoptin_counter_isolation",
    marker_not_serialized and clear_ok and reopt_ok and fresh_no_entry and
    fresh_reopt_ok and bad_preserves,
    "ser=" .. tostring(marker_not_serialized) .. ";clear=" .. tostring(clear_ok) ..
    ";reopt=" .. tostring(reopt_ok) .. ";post=" .. L.fmt_entry(d_post) ..
    ";idem=" .. L.fmt_entry(d_idem))
end)

-- P09/P10/P12: legacy v5 callframe blob cannot activate M12 entry; legacy
-- preload rejects v5; xi.jit.preload_callframe attaches legacy-only; M12
-- opt-in on v5-callframe sidecar rejects fail-closed with no attachment/effect
-- and sidecar bytes unchanged.
L.guard(probe, "v5_callframe_no_m12", function()
  if L.is_oracle then return end
  if not (L.entry_api and L.xi and L.xi_jit and
          type(L.xi_jit.compile_callframe) == "function" and
          type(L.xi_jit.preload_callframe) == "function") then
    L.crit(probe, "P09", "v5_callframe_blob_and_optin_denied", false,
      "xi_jit_callframe_api_missing")
    L.crit(probe, "P10", "v5_blob_flags_zero_no_m12_activation", false,
      "xi_jit_callframe_api_missing")
    return
  end
  L.reset()
  local src = fresh_fn("p09_v5_src", SRC_V5)
  local okcf, rcf, ecf = pcall(L.xi_jit.compile_callframe, src)
  local compile_ok = okcf and (rcf == src or rcf == true)
  local blob = select(1, L.xi.dump(src))
  local h = blob_header(blob)
  local g = fresh_fn("p09_v5_fresh", SRC_V5)
  local gd0 = string.dump(g)
  local a0 = L.entry_stats()
  local okp, rp, perr = pcall(L.xi.preload, g, blob)
  local a1 = L.entry_stats()
  local pre10_d = L.stats_delta(a1, a0)
  local legacy_preload_rejects = okp and (rp == nil or rp == false) and
                                 type(perr) == "string" and #perr > 0
  local b0 = L.entry_stats()
  local okjp, rjp, jperr = pcall(L.xi_jit.preload_callframe, g, blob)
  local b1 = L.entry_stats()
  local jit_pre_d = L.stats_delta(b1, b0)
  local jp_ok = okjp and (rjp == true or rjp == g)
  local exp_acc10, exp_i10 = v5_expected(10)
  local gsem = L.pcall_capture(g, 10)
  local b2 = L.entry_stats()
  local g_run_d = L.stats_delta(b2, b1)
  local blob_g = select(1, L.xi.dump(g))
  local c0 = L.entry_stats()
  local okc, res, cerr = L.compile_entry(g)
  local c1 = L.entry_stats()
  local opt_d = L.stats_delta(c1, c0)
  local d_g = string.dump(g)
  local blob_after_opt = select(1, L.xi.dump(g))
  local d0 = L.entry_stats()
  local gsem2 = L.pcall_capture(g, 10)
  local d1 = L.entry_stats()
  local run_after_d = L.stats_delta(d1, d0)
  local opt_reject = okc == false and res == nil and L.is_reject_error(cerr) and
                     opt_d.complete == true and opt_d.keys_exact == true and
                     (opt_d.rejected or 0) >= 1 and opt_d.compiled == 0 and
                     opt_d.executed == 0 and opt_d.deopts == 0 and
                     opt_d.guard_failures == 0 and opt_d.declined == 0 and
                     opt_d.postcommit_deopts == 0 and opt_d.alloc_commits == 0 and
                     opt_d.store_commits == 0 and opt_d.replays == 0
  local v5_no_entry = L.entry_zero_all(pre10_d) and L.entry_zero_all(jit_pre_d) and
                      L.entry_zero_all(g_run_d) and L.entry_zero_all(run_after_d)
  local unchanged = gd0 == d_g and blob_g == blob and blob_after_opt == blob
  local sem_ok = gsem == ("OK:n=2:" .. tostring(exp_acc10) .. "," ..
                          tostring(exp_i10)) and gsem == gsem2
  local pass = compile_ok and hdr_v5(h) and legacy_preload_rejects and
               jp_ok and gsem and sem_ok and opt_reject and v5_no_entry and
               unchanged
  local sem_s = "compile=" .. tostring(compile_ok) ..
                "|hdr=" .. tostring(hdr_v5(h)) ..
                "|pre_rej=" .. tostring(legacy_preload_rejects) ..
                "|jp=" .. tostring(jp_ok) .. "|sem=" .. tostring(sem_ok) ..
                "|optrej=" .. tostring(opt_reject) ..
                "|zero=" .. tostring(v5_no_entry) ..
                "|same=" .. tostring(unchanged)
  L.sem(probe, "candonly_serial_v5_no_m12", sem_s)
  L.crit(probe, "P09", "v5_callframe_blob_and_optin_denied", pass,
    sem_s .. ";h=" .. L.enc(hdr_str(h)) ..
    ";opt_d=" .. L.fmt_entry(opt_d) .. ";cerr=" .. L.enc(tostring(cerr or "")) ..
    ";perr=" .. L.enc(tostring(perr or "") .. "/" .. tostring(jperr or "")))
  L.crit(probe, "P10", "v5_blob_flags_zero_no_m12_activation",
    pass and hdr_v5(h) and v5_no_entry and unchanged,
    "hdr=" .. tostring(hdr_v5(h)) .. ";zero=" .. tostring(v5_no_entry) ..
    ";same=" .. tostring(unchanged) .. ";d=" .. L.fmt_entry(g_run_d))
end)

-- P09/P10/P12: adversarial header/checksum/payload and targeted LXIR payload
-- mutations (opcode/PC/constant/table-index/flags) with valid CRC must fail
-- closed on fresh targets, leave bytecode/semantics untouched, never activate
-- entry, and failed preload on an active M12 target must preserve marker,
-- blob identity and exact single execution counters.
L.guard(probe, "blob_mutation_fail_closed", function()
  if L.is_oracle then return end
  if not (L.entry_api and L.xi and type(L.xi.preload) == "function" and
          type(L.xi.dump) == "function") then
    L.crit(probe, "P09", "mutated_v4_blobs_opcode_pc_const_table_flags_rejected",
      false, "required_api_missing")
    return
  end
  L.reset()
  if type(collectgarbage) == "function" then
    pcall(collectgarbage, "collect")
    pcall(collectgarbage, "stop")
  end
  local active = fresh_fn("p09_mut_active", SRC_MIX)
  local c0 = L.entry_stats()
  local okc, res, cerr = L.compile_entry(active)
  local c1 = L.entry_stats()
  local dcomp = L.stats_delta(c1, c0)
  local blob = select(1, L.xi.dump(active))
  local h0 = blob_header(blob)
  local pi = payload_info(blob)
  local muts = {}
  local function add(name, bad) muts[#muts + 1] = { name, bad } end
  add("trunc1", blob:sub(1, #blob - 1))
  add("trunc8", blob:sub(1, 8))
  add("append", blob .. "X")
  add("magic", "Z" .. blob:sub(2))
  add("format", rewrite_header_u32(blob, 4, 9))
  add("version", rewrite_header_u32(blob, 8, 5))
  add("plen0", rewrite_header_u32(blob, 12, 0))
  add("checksum", mutate_byte(blob, 17, 0xFF))
  add("payload", mutate_byte(blob, 49, 0xFF))
  add("middle", mutate_byte(blob, math.floor(#blob / 2), 0x55))
  add("zeros", string.rep("\0", 64))
  local flag_vals = { 1, 2, 4, 8, 16, 24, 32, 64, 127, 255 }
  for i = 1, #flag_vals do
    local fv = flag_vals[i]
    add("flags" .. tostring(fv), rewrite_header_u32(blob, 36, fv))
  end
  local tnew_idx, tdup_idx, const_idx = nil, nil, nil
  if pi then
    for i = 0, pi.ninsns - 1 do
      local o = u32(blob, pi.insns_off + i * 28)
      if o == 3 and not tnew_idx then tnew_idx = i end
      if o == 4 and not tdup_idx then tdup_idx = i end
      if o == 1 and not const_idx then const_idx = i end
    end
    if tnew_idx then
      add("opcode_tnew",
        rewrite_payload_u32(blob, pi.insns_off + tnew_idx * 28, 255))
      add("pc_tnew",
        rewrite_payload_u32(blob, pi.insns_off + tnew_idx * 28 + 20, 0xffff))
    end
    if tdup_idx then
      add("table_index_tdup",
        rewrite_payload_u32(blob, pi.insns_off + tdup_idx * 28 + 16, 0xffffffff))
    end
    if const_idx then
      add("const_index",
        rewrite_payload_u32(blob, pi.insns_off + const_idx * 28 + 16,
                            pi.nconsts + 3))
    elseif pi.nconsts > 0 then
      add("const_index",
        rewrite_payload_u32(blob, pi.consts_off + 4, 0xffffffff))
    end
    if pi.nconsts > 0 then
      add("const_tag", rewrite_payload_u32(blob, pi.consts_off, 99))
    end
  end
  local all_rej = true
  local all_fresh = true
  local all_active = true
  local results = {}
  for i = 1, #muts do
    local name, bad = muts[i][1], muts[i][2]
    -- Fresh target must reject cleanly with no sidecar/semantics/counter change.
    local g = fresh_fn("p09_mut_g_" .. i, SRC_MIX)
    local gd0 = string.dump(g)
    local gs0 = L.entry_stats()
    local okp, rp, perr = pcall(L.xi.preload, g, bad)
    local gs1 = L.entry_stats()
    local mixed, mstat = check_mix_result(g, 3, "v")
    local gs2 = L.entry_stats()
    local refused = okp and (rp == nil or rp == false) and
                    type(perr) == "string" and #perr > 0
    local fresh_ok = refused and string.dump(g) == gd0 and mixed and
                     L.entry_zero_all(L.stats_delta(gs1, gs0)) and
                     L.entry_zero_all(L.stats_delta(gs2, gs1))
    -- Active target must reject failed preload and preserve M12 marker.
    local b0 = L.entry_stats()
    local bok, brp, berr = pcall(L.xi.preload, active, bad)
    local b1 = L.entry_stats()
    local brej = bok and (brp == nil or brp == false) and
                 type(berr) == "string" and #berr > 0
    local as0 = L.entry_stats()
    local amix, astat = check_mix_result(active, 3, "v")
    local as1 = L.entry_stats()
    local ad = L.stats_delta(as1, as0)
    local active_ok = brej and L.entry_zero_all(L.stats_delta(b1, b0)) and
                      amix and ad.complete == true and ad.keys_exact == true and
                      ad.executed == 1 and ad.deopts == 0 and
                      ad.guard_failures == 0 and ad.declined == 0 and
                      ad.postcommit_deopts == 0 and ad.replays == 0 and
                      ad.compiled == 0 and ad.rejected == 0 and
                      select(1, L.xi.dump(active)) == blob
    if not refused then all_rej = false end
    if not fresh_ok then all_fresh = false end
    if not active_ok then all_active = false end
    results[#results + 1] = name .. "=" .. tostring(refused) .. "," ..
                            tostring(fresh_ok) .. "," .. tostring(active_ok)
  end
  if type(collectgarbage) == "function" then
    pcall(collectgarbage, "restart")
    pcall(collectgarbage, "collect")
  end
  local all_flags = true
  for i = 1, #results do
    local name = results[i]:match("^([^=]+)=")
    if name and name:match("^flags") then
      if results[i]:find("=true,true,true", 1, true) == nil then
        all_flags = false
      end
    end
  end
  local target_fields = pi ~= nil and tnew_idx ~= nil and tdup_idx ~= nil and
                        (const_idx ~= nil or pi.nconsts > 0)
  local headers_ok = hdr_v4(h0) and okc and res == active and
                     dcomp.complete == true and dcomp.keys_exact == true and
                     dcomp.compiled == 1 and dcomp.rejected == 0 and
                     dcomp.executed == 0 and dcomp.replays == 0
  local pass = headers_ok and target_fields and all_rej and all_fresh and
               all_active and all_flags
  local res_s = table.concat(results, ";")
  if #res_s > 1200 then res_s = res_s:sub(1, 1200) end
  local sem_s = "hdr=" .. tostring(hdr_v4(h0)) ..
                "|target=" .. tostring(target_fields) ..
                "|all_rej=" .. tostring(all_rej) ..
                "|fresh=" .. tostring(all_fresh) ..
                "|active=" .. tostring(all_active) ..
                "|flags=" .. tostring(all_flags) ..
                "|results=" .. L.safe(res_s)
  L.sem(probe, "candonly_serial_mutations", sem_s)
  L.crit(probe, "P09", "mutated_v4_blobs_opcode_pc_const_table_flags_rejected",
    pass, sem_s .. ";h=" .. L.enc(hdr_str(h0)) ..
    ";dcomp=" .. L.fmt_entry(dcomp) .. ";cerr=" .. L.enc(tostring(cerr or "")))
  L.crit(probe, "P10", "failed_mutated_preload_clears_nothing_on_active",
    pass and all_active and all_fresh and all_flags,
    "active=" .. tostring(all_active) .. ";fresh=" .. tostring(all_fresh) ..
    ";flags=" .. tostring(all_flags) ..
    ";results=" .. L.safe(res_s))
  L.crit(probe, "P12", "mutated_blob_preload_entry_counters_stay_zero",
    pass and all_fresh and all_active,
    "fresh=" .. tostring(all_fresh) .. ";active=" .. tostring(all_active) ..
    ";dcomp=" .. L.fmt_entry(dcomp))
end)

L.exit(probe)
