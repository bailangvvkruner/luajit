-- Verifier-only independent LXIR v4 / XIB1 format 2 metadata audit for
-- LuaJIT v3 XI-SSA M7 fallback-coercion slice. Parses canonical blobs
-- directly (little-endian layout from the frozen XIB1 contract), checks
-- block/PHI/instruction/defslot/param-guard/loop metadata consistency,
-- arithmetic/table-load source-PC metadata for the fallback_coercion gate,
-- M6 store metadata regression, CRC/provenance rejection, and preload/JIT
-- round-trip stability. Verifier-authored; not derived from W2 tests.
-- Deterministic stdout.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
local jit_on = jitmod.status()

local checks, failures = 0, 0
local function ck(c, label)
  checks = checks + 1
  if not c then failures = failures + 1; print("FAIL " .. label) end
  return c
end
local function eq(g, w, label)
  return ck(g == w, label .. ": got " .. tostring(g) .. " want " .. tostring(w))
end
local function fresh(src) return assert(loadstring(src))() end
local function read32(s, off)
  local a, b, c, d = string.byte(s, off + 1, off + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end
local function write32(s, off, v)
  v = v % 4294967296
  local b = {}
  for i = 0, 3 do
    b[i + 1] = string.char(bit.band(bit.rshift(v, i * 8), 0xff))
  end
  return s:sub(1, off) .. table.concat(b) .. s:sub(off + 5)
end
local function crc32(s)
  local c = 0xffffffff
  for i = 1, #s do
    c = bit.bxor(c, string.byte(s, i))
    for _ = 1, 8 do
      local lsb = bit.band(c, 1)
      c = bit.rshift(c, 1)
      if lsb ~= 0 then c = bit.bxor(c, 0xedb88320) end
    end
  end
  return bit.bxor(c, 0xffffffff) % 4294967296
end
local function fix_crc(blob)
  return write32(blob, 16, crc32(blob:sub(49)))
end
local function parse(blob)
  local HDR = 48
  local d = {
    magic = read32(blob, 0), format = read32(blob, 4),
    version = read32(blob, 8), payload_len = read32(blob, 12),
    checksum = read32(blob, 16), proto_sizebc = read32(blob, 20),
    proto_sizekgc = read32(blob, 24), numparams = read32(blob, 28),
    framesize = read32(blob, 32), flags = read32(blob, 36)
  }
  local o = HDR
  local function u() local v = read32(blob, o); o = o + 4; return v end
  d.entry = u(); d.nb = u(); d.ni = u(); d.nph = u(); d.npha = u()
  d.npr = u(); d.nc = u(); d.ndefs = u(); d.nop = u(); d.nds = u()
  d.nloops = u()
  d.blocks_off = o; o = o + d.nb * 44
  d.ins_off = o; o = o + d.ni * 28
  d.phi_off = o; o = o + d.nph * 16
  d.phiargs_off = o; o = o + d.npha * 4
  d.preds_off = o; o = o + d.npr * 4
  d.consts_off = o; o = o + d.nc * 16
  d.opargs_off = o; o = o + d.nop * 4
  d.preq_off = o; o = o + d.numparams
  d.defslots_off = o; o = o + d.nds * 8
  d.loops_off = o; o = o + d.nloops * 20
  d.end_off = o
  return d
end
local function block(d, blob, bi)
  local o = d.blocks_off + bi * 44
  local b = {}
  local names = { "first_insn", "ninsns", "first_phi", "nphis",
                  "first_pred", "npreds", "succ0", "succ1",
                  "succ_pred0", "succ_pred1", "nsucc" }
  for i = 1, #names do b[names[i]] = read32(blob, o); o = o + 4 end
  return b
end
local function phi(d, blob, pi)
  local o = d.phi_off + pi * 16
  return { def = read32(blob, o), arg_first = read32(blob, o + 4),
           nargs = read32(blob, o + 8), slot = read32(blob, o + 12) }
end
local function insn(d, blob, ii)
  local o = d.ins_off + ii * 28
  return { op = read32(blob, o), def = read32(blob, o + 4),
           a = read32(blob, o + 8), b = read32(blob, o + 12),
           imm = read32(blob, o + 16), srcpc = read32(blob, o + 20),
           line = read32(blob, o + 24) }
end
local function bc_c(ins)
  return bit.band(bit.rshift(ins, 16), 0xff)
end
local function bc_b(ins)
  return bit.band(bit.rshift(ins, 24), 0xff)
end
local function bc_a(ins)
  return bit.band(bit.rshift(ins, 8), 0xff)
end
local function bc_op(ins)
  return bit.band(ins, 0xff)
end
local function mut_ins(blob, d, ii, field_off, value, crc_fix)
  local out = write32(blob, d.ins_off + ii * 28 + field_off, value)
  if crc_fix ~= false then out = fix_crc(out) end
  return out
end

jitmod.off(ck); jitmod.off(eq); jitmod.off(fresh); jitmod.off(read32)
jitmod.off(write32); jitmod.off(crc32); jitmod.off(fix_crc); jitmod.off(parse)
jitmod.off(block); jitmod.off(phi); jitmod.off(insn)
jitmod.off(bc_c); jitmod.off(bc_b); jitmod.off(bc_a); jitmod.off(mut_ins)

-- Base M5 ops (no store/allocation) for unchanged accepted base fixtures.
local ALLOWED_BASE = {}
for _, op in ipairs({
  0, 1, 2, 5, 6, 7, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22,
  23, 26, 27, 28, 29, 30, 31
}) do ALLOWED_BASE[op] = true end

-- M6 store regression ops include outside-loop local table allocation (TNEW=3,
-- TDUP=4) and raw store opcodes TSETV=8, TSETS=9, TSETB=10; M7 fallback
-- coercion uses only base ops (TGETV/TGETS/TGETB/arithmetic) with no new
-- serialized opcode, field, or format.
local ALLOWED_STORE = {}
for k, v in pairs(ALLOWED_BASE) do ALLOWED_STORE[k] = v end
for _, op in ipairs({ 3, 4, 8, 9, 10 }) do ALLOWED_STORE[op] = true end

local base_cases = {
  { "numeric_baseline", [[return function(n)
    local i=0 local s=0 while i<n do s=s+i i=i+1 end return s,i end]], { 4 } },
  { "branch_diamond", [[return function(t,n,a)
    local i=0 local s=0
    while i<n do
      if a>0 then s=s+t.a+t[i]+t[1] else s=s+t.b+t[1] end
      i=i+1
    end
    return s,i
  end]], { { a=2, b=3, [0]=1, [1]=2, [2]=3, [3]=4, [4]=5 }, 3, 1 } },
  { "boolean_phi", [[return function(t,n,a)
    local i=0 local s=0 local b=true
    while i<n do
      if a>0 then b=true else b=false end
      if b then s=s+1 else s=s-1 end
      i=i+1
    end
    return s,b,i
  end]], { { x=1 }, 3, 1 } },
  { "short_circuit_header", [[return function(n,lim)
    local i=0 local s=0
    while i<n and lim>i do s=s+i i=i+1 end
    return s,i
  end]], { 4, 10 } }
}

local store_cases = {
  { "table_store_loop", "v3/bench/table_store_loop.lua",
    { 1000 }, { TSETV = 1 }, { need_tnew = true, need_tsets = 0,
      need_tsetb = 0, no_tget = false } },
  { "param_rmw", [[return function(t,n)
    local i=1 local s=0
    while i<=n do t[i]=t[i]+1 s=s+t[i] i=i+1 end return s
  end]], { { [1]=10, [2]=20, [3]=30, [4]=40 }, 4 },
    { TSETV = 1, TGETV = 1 }, { need_tnew = false, no_tget = false } },
  { "param_tsets_existing", [[return function(t,n)
    local i=1 local s=0
    while i<=n do t.x=i*3 s=s+t.x i=i+1 end return s
  end]], { { x = 1 }, 4 },
    { TSETS = 1, TGETS = 1 }, { need_tnew = false } },
  { "param_tsetb", [[return function(t,n)
    local i=1 local s=0
    while i<=n do t[1]=i*2 s=s+t[1] i=i+1 end return s
  end]], { { [1]=1 }, 4 },
    { TSETB = 1, TGETB = 1 }, { need_tnew = false } },
  { "local_tdup_store", [[return function(n)
    local t={10,20,x=5} local i=1 local s=0
    while i<=n do t[i]=i+100 s=s+t[i] i=i+1 end return s
  end]], { 4 }, { TSETV = 1, TGETV = 1 },
    { need_tdup = true, no_tget = false } }
}

local function check_blob(label, src, args, allowed, expect, opts)
  opts = opts or {}
  local f = fresh(src)
  local blob = assert(xi.dump(f))
  local blob2 = assert(xi.dump(fresh(src)))
  eq(blob2, blob, label .. " dump deterministic across protos")
  local d = parse(blob)
  eq(d.magic, 0x31424958, label .. " magic XIB1")
  eq(d.format, 2, label .. " format 2")
  eq(d.version, 4, label .. " LXIR version 4")
  eq(d.flags, 0, label .. " serialized flags zero")
  eq(d.payload_len, #blob - 48, label .. " payload length exact")
  eq(d.end_off, #blob, label .. " layout end exact")
  eq(d.checksum, crc32(blob:sub(49)), label .. " header CRC matches payload")
  eq(d.ndefs, d.nds, label .. " defslot count equals defs")
  eq(d.entry, 0, label .. " entry block 0")
  ck(d.nb >= 1 and d.nb <= 2048, label .. " block count bounds")
  ck(d.ni >= 1 and d.ni <= 32768, label .. " insn count bounds")
  ck(d.nph <= 16384 and d.npha <= 131072 and d.npr <= 8192,
     label .. " phi/pred counts bounds")
  ck(d.nc <= 32768 and d.ndefs <= 65536 and d.nop <= 131072,
     label .. " const/def/opargs bounds")
  eq(d.nloops, 1, label .. " exactly one natural loop")

  local succ_sum, pred_sum = 0, 0
  local nphi_blocks, nphi_sum = 0, 0
  local block_ok = true
  for bi = 0, d.nb - 1 do
    local b = block(d, blob, bi)
    if b.first_insn + b.ninsns > d.ni or
       b.first_phi + b.nphis > d.nph or
       b.first_pred + b.npreds > d.npr or
       b.nsucc > 2 or b.ninsns < 1 then
      block_ok = false
    end
    if b.nsucc >= 1 and b.succ0 >= d.nb then block_ok = false end
    if b.nsucc >= 2 and b.succ1 >= d.nb then block_ok = false end
    if b.nphis > 0 then
      nphi_blocks = nphi_blocks + 1
      nphi_sum = nphi_sum + b.nphis
    end
    succ_sum = succ_sum + b.nsucc
    pred_sum = pred_sum + b.npreds
  end
  ck(block_ok, label .. " block ranges/successors valid")
  eq(nphi_sum, d.nph, label .. " block PHIs cover all PHIs")
  eq(pred_sum, succ_sum, label .. " preds/succs edge count match")

  local pred_ok = true
  for pi = 0, d.npr - 1 do
    local v = read32(blob, d.preds_off + pi * 4)
    if v >= d.nb then pred_ok = false end
  end
  ck(pred_ok, label .. " predecessor block ids valid")

  local phi_ok = true
  for pi = 0, d.nph - 1 do
    local p = phi(d, blob, pi)
    if p.def >= d.ndefs or p.slot >= d.framesize or p.nargs < 1 or
       p.arg_first + p.nargs > d.npha then phi_ok = false end
    for ai = 0, p.nargs - 1 do
      local dv = read32(blob, d.phiargs_off + (p.arg_first + ai) * 4)
      if dv >= d.ndefs and dv ~= 0xffffffff then phi_ok = false end
    end
  end
  ck(phi_ok, label .. " PHI defs/args/slots valid")

  local defslots = {}
  local defslot_ok = true
  for di = 0, d.nds - 1 do
    local slot = read32(blob, d.defslots_off + di * 8)
    local ns = read32(blob, d.defslots_off + di * 8 + 4)
    defslots[di] = { slot = slot, ns = ns }
    if slot == 0xffff then
      if ns ~= 0 then defslot_ok = false end
    elseif ns == 0 or slot + ns > d.framesize then
      defslot_ok = false
    end
  end
  ck(defslot_ok, label .. " defslot metadata valid")

  local function def_contains(defid, slot)
    local ds = defslots[defid]
    return ds ~= nil and ds.slot ~= 0xffff and slot >= ds.slot and
           slot < ds.slot + ds.ns
  end

  local lp_off = d.loops_off
  local header = read32(blob, lp_off)
  local latch = read32(blob, lp_off + 4)
  local loop_pc = read32(blob, lp_off + 8)
  local entry_pc = read32(blob, lp_off + 12)
  local lflags = read32(blob, lp_off + 16)
  ck(header < d.nb and latch < d.nb, label .. " loop block ids valid")
  ck(lflags ~= 0 and bit.band(lflags, 0xfffffffc) == 0,
     label .. " only simple/body-CFG loop flag bits")
  eq(entry_pc, loop_pc + 1, label .. " loop entry pc = loop_pc+1")
  ck(loop_pc < d.proto_sizebc and entry_pc < d.proto_sizebc,
     label .. " loop pcs in proto bytecode range")

  local ins_ok, badop, store_meta_ok = true, false, true
  local opcounts = {}
  local store_pcs, store_meta_bad = {}, {}
  local block_ins_sum = 0
  for bi = 0, d.nb - 1 do
    local blk = block(d, blob, bi)
    block_ins_sum = block_ins_sum + blk.ninsns
    for k = 0, blk.ninsns - 1 do
      local ii = blk.first_insn + k
      local ins = insn(d, blob, ii)
      opcounts[ins.op] = (opcounts[ins.op] or 0) + 1
      if ins.op >= 32 then ins_ok = false end
      if not allowed[ins.op] then badop = true end
      if ins.srcpc >= d.proto_sizebc then ins_ok = false end
      if ins.def ~= 0xffffffff and ins.def >= d.ndefs then ins_ok = false end
      if ins.op == 8 or ins.op == 9 or ins.op == 10 then
        local src_bc = ju.funcbc(f, ins.srcpc)
        local ibc = insn(d, blob, ii)
        local is_tset = ins.op == 8 or ins.op == 9 or ins.op == 10
        if is_tset then
          store_pcs[#store_pcs + 1] = ins.srcpc
          if ins.def ~= 0xffffffff then
            store_meta_ok = false
            store_meta_bad[#store_meta_bad + 1] = "store def not NODEF"
          end
          if not src_bc then
            store_meta_ok = false
            store_meta_bad[#store_meta_bad + 1] = "missing source bytecode"
          else
            local want_op = (ins.op == 8 and 60) or
                            (ins.op == 9 and 61) or 62
            if bc_op(src_bc) ~= want_op then
              store_meta_ok = false
              store_meta_bad[#store_meta_bad + 1] = "source opcode mismatch"
            end
            if ins.srcpc < entry_pc then
              store_meta_ok = false
              store_meta_bad[#store_meta_bad + 1] = "store in header/condition"
            end
            if ins.op == 8 then
              if ins.a >= d.ndefs or ins.b >= d.ndefs or
                 ins.imm >= d.ndefs then
                store_meta_ok = false
                store_meta_bad[#store_meta_bad + 1] = "TSETV operand range"
              else
                if not def_contains(ins.a, bc_b(src_bc)) then
                  store_meta_ok = false
                  store_meta_bad[#store_meta_bad + 1] = "TSETV base slot"
                end
                if not def_contains(ins.b, bc_c(src_bc)) then
                  store_meta_ok = false
                  store_meta_bad[#store_meta_bad + 1] = "TSETV key slot"
                end
                if not def_contains(ins.imm, bc_a(src_bc)) then
                  store_meta_ok = false
                  store_meta_bad[#store_meta_bad + 1] = "TSETV value slot"
                end
              end
            elseif ins.op == 9 then
              if ins.a >= d.ndefs or ins.b >= d.ndefs then
                store_meta_ok = false
                store_meta_bad[#store_meta_bad + 1] = "TSETS operand range"
              else
                if not def_contains(ins.a, bc_b(src_bc)) then
                  store_meta_ok = false
                  store_meta_bad[#store_meta_bad + 1] = "TSETS base slot"
                end
                if not def_contains(ins.b, bc_a(src_bc)) then
                  store_meta_ok = false
                  store_meta_bad[#store_meta_bad + 1] = "TSETS value slot"
                end
              end
              if ins.imm ~= bc_c(src_bc) or ins.imm >= d.proto_sizekgc then
                store_meta_ok = false
                store_meta_bad[#store_meta_bad + 1] = "TSETS string key"
              end
            else
              if ins.a >= d.ndefs or ins.b >= d.ndefs then
                store_meta_ok = false
                store_meta_bad[#store_meta_bad + 1] = "TSETB operand range"
              else
                if not def_contains(ins.a, bc_b(src_bc)) then
                  store_meta_ok = false
                  store_meta_bad[#store_meta_bad + 1] = "TSETB base slot"
                end
                if not def_contains(ins.b, bc_a(src_bc)) then
                  store_meta_ok = false
                  store_meta_bad[#store_meta_bad + 1] = "TSETB value slot"
                end
              end
              if ins.imm ~= bc_c(src_bc) or ins.imm > 255 then
                store_meta_ok = false
                store_meta_bad[#store_meta_bad + 1] = "TSETB byte key"
              end
            end
          end
        end
      end
    end
  end
  ck(ins_ok, label .. " instruction metadata ranges valid")
  eq(block_ins_sum, d.ni, label .. " blocks cover all instructions")
  ck(not badop, label .. " accepted blob has only allowed ops")
  if opts.no_store then
    ck((opcounts[8] or 0) + (opcounts[9] or 0) + (opcounts[10] or 0) == 0,
       label .. " base/coercion fixture has no store ops")
    ck((opcounts[3] or 0) + (opcounts[4] or 0) == 0,
       label .. " base/coercion fixture has no TNEW/TDUP ops")
  else
    ck((opcounts[8] or 0) + (opcounts[9] or 0) + (opcounts[10] or 0) >= 1,
       label .. " M6 regression fixture has store ops")
    ck(store_meta_ok, label .. " store source-PC/opcode/operand metadata" ..
       (#store_meta_bad > 0 and (" (" .. table.concat(store_meta_bad, ",") .. ")") or ""))
    ck(#store_pcs >= 1, label .. " store source PCs present")
    for _, pc in ipairs(store_pcs) do
      ck(pc >= entry_pc and pc < d.proto_sizebc,
         label .. " store source PC in body region")
    end
    if expect then
      for opname, n in pairs(expect) do
        local opnum = (opname == "TSETV" and 8) or
                      (opname == "TSETS" and 9) or
                      (opname == "TSETB" and 10) or
                      (opname == "TGETV" and 5) or
                      (opname == "TGETS" and 6) or
                      (opname == "TGETB" and 7) or nil
        if opnum then
          ck((opcounts[opnum] or 0) >= n,
             label .. " expected op count " .. opname)
        end
      end
    end
    if opts.need_tnew then
      ck((opcounts[3] or 0) >= 1, label .. " outside-loop TNEW metadata")
    end
    if opts.need_tdup then
      ck((opcounts[4] or 0) >= 1, label .. " outside-loop TDUP metadata")
    end
  end
  if opts.multi_block then
    ck(d.nb >= 4, label .. " multi-block CFG")
    ck(nphi_blocks >= 2, label .. " at least two PHI merge blocks")
    ck(d.nph >= 3, label .. " branch/PHI merges present")
  end

  local numreq, tabreq, param_ok = 0, 0, true
  for i = 0, d.numparams - 1 do
    local v = string.byte(blob, d.preq_off + i + 1)
    if v > 2 then param_ok = false end
    if v == 1 then numreq = numreq + 1 end
    if v == 2 then tabreq = tabreq + 1 end
  end
  ck(param_ok, label .. " param guard metadata values valid")

  -- Preload round trip and optional JIT compile/warm.
  local g = fresh(src)
  eq(xi.preload(g, blob), true, label .. " preload roundtrip")
  eq(xi.dump(g), blob, label .. " preload dump canonical")
  local w, err = xi.jit.compile(g)
  ck(w ~= nil, label .. " M7 compile after preload: " .. tostring(err))
  if w then
    local ok, res = pcall(w, unpack(args))
    ck(ok, label .. " wrapper call after preload")
    if opts.expected_result ~= nil then
      eq(res, opts.expected_result, label .. " preload wrapper exact result")
    end
  end

  -- Provenance/checksum basics (kept for every case).
  local mut = fix_crc(write32(blob, 12, read32(blob, 12) + 1))
  local h = fresh(src)
  local okp, perr = xi.preload(h, mut)
  ck(okp == nil, label .. " payload length mutation rejected")
  eq(perr, "XI blob payload length mismatch",
     label .. " payload length mutation exact error")
  local badcrc = blob:sub(1, 48) ..
    string.char(bit.bxor(string.byte(blob, 49), 1)) .. blob:sub(50)
  local h2 = fresh(src)
  local okc, cerr = xi.preload(h2, badcrc)
  ck(okc == nil, label .. " checksum mutation rejected")
  eq(cerr, "XI blob checksum mismatch", label .. " checksum exact error")

  -- Negative M6 store metadata mutations regression: valid CRC and
  -- structurally plausible blob must still be rejected on preload.
  if not opts.no_store and d.ni > 0 then
    local ninsn = 0
    local first_tset = nil
    for ii = 0, d.ni - 1 do
      local ins = insn(d, blob, ii)
      if ins.op == 8 or ins.op == 9 or ins.op == 10 then
        if not first_tset then first_tset = ii end
      end
      ninsn = ninsn + 1
    end
    ck(first_tset ~= nil, label .. " store instruction located for mutations")
    if first_tset then
      local si = insn(d, blob, first_tset)
      local function neg(tag, field_off, value)
        local mb = mut_ins(blob, d, first_tset, field_off, value, true)
        local hh = fresh(src)
        local ok, e = xi.preload(hh, mb)
        ck(ok == nil and type(e) == "string" and #e > 0,
           label .. " negative store metadata " .. tag .. " rejected")
        eq(xi.dump(hh), xi.dump(fresh(src)),
           label .. " negative store metadata " .. tag .. " leaves original")
      end
      neg("def-set", 4, 0)
      neg("base-operand-oob", 8, d.ndefs)
      neg("key-or-value-operand-oob", 12, d.ndefs)
      neg("srcpc-oob", 20, d.proto_sizebc)
      neg("srcpc-non-tset", 20, loop_pc)
      if si.op == 8 then
        neg("tsetv-value-operand-oob", 16, d.ndefs)
        neg("tsetv-base-ndef-oob", 8, 0xffffffff)
        neg("tsetv-key-ndef-oob", 12, 0xffffffff)
        neg("tsetv-value-ndef-oob", 16, 0xffffffff)
      elseif si.op == 9 then
        neg("tsets-string-key-oob", 16, d.proto_sizekgc)
      elseif si.op == 10 then
        neg("tsetb-byte-key-oob", 16, 256)
      end
      -- Defslot metadata mutation for the store base def (ins.a).
      if si.a < d.ndefs then
        local mb = write32(blob, d.defslots_off + si.a * 8, 0xffff)
        mb = write32(mb, d.defslots_off + si.a * 8 + 4, 0)
        mb = fix_crc(mb)
        local hh = fresh(src)
        local ok, e = xi.preload(hh, mb)
        ck(ok == nil and type(e) == "string" and #e > 0,
           label .. " negative store base defslot rejected")
      end
    end
  end
end

for _, c in ipairs(base_cases) do
  local opts = {
    no_store = true,
    multi_block = (c[1] == "branch_diamond" or c[1] == "boolean_phi")
  }
  check_blob(c[1], c[2], c[3], ALLOWED_BASE, nil, opts)
end

-- M7 gate shape: fallback_coercion blob must serialize under unchanged
-- LXIR v4 / XIB1 format 2 with official raw TGETV + arithmetic ops, arithmetic
-- source bytecode PCs, no new guard opcode/field, and zero store/alloc/call
-- ops; preload roundtrip and compile/result exact.
do
  local function load_mod()
    local m = assert(loadfile("v3/bench/fallback_coercion.lua"))()
    jitmod.off(m.make_args); jitmod.off(m.expected)
    return m
  end
  jitmod.off(load_mod)
  local bench = load_mod()
  local bench2 = load_mod()
  local blob = assert(xi.dump(bench.fn))
  eq(xi.dump(bench2.fn), blob, "fallback_coercion dump deterministic across loads")
  local d = parse(blob)
  eq(d.magic, 0x31424958, "fallback_coercion magic XIB1")
  eq(d.format, 2, "fallback_coercion format 2")
  eq(d.version, 4, "fallback_coercion LXIR version 4")
  eq(d.flags, 0, "fallback_coercion serialized flags zero")
  eq(d.payload_len, #blob - 48, "fallback_coercion payload length exact")
  eq(d.end_off, #blob, "fallback_coercion layout end exact")
  eq(d.checksum, crc32(blob:sub(49)), "fallback_coercion CRC matches payload")
  eq(d.ndefs, d.nds, "fallback_coercion defslot count equals defs")
  eq(d.nloops, 1, "fallback_coercion exactly one natural loop")
  eq(d.numparams, 2, "fallback_coercion two params")
  local v0 = string.byte(blob, d.preq_off + 1)
  local v1 = string.byte(blob, d.preq_off + 2)
  ck(v0 <= 2 and v1 <= 2, "fallback_coercion param guard metadata valid")
  local tabp, nump = 0, 0
  if v0 == 2 then tabp = tabp + 1 end
  if v1 == 2 then tabp = tabp + 1 end
  if v0 == 1 then nump = nump + 1 end
  if v1 == 1 then nump = nump + 1 end
  eq(tabp, 1, "fallback_coercion exactly one table param guard")
  eq(nump, 1, "fallback_coercion exactly one number param guard")
  local loop_pc = read32(blob, d.loops_off + 8)
  local entry_pc = read32(blob, d.loops_off + 12)
  local lflags = read32(blob, d.loops_off + 16)
  eq(entry_pc, loop_pc + 1, "fallback_coercion loop entry pc")
  ck(lflags ~= 0 and bit.band(lflags, 0xfffffffc) == 0,
     "fallback_coercion loop flag simple/body-cfg")
  ck(loop_pc < d.proto_sizebc and entry_pc < d.proto_sizebc,
     "fallback_coercion loop pcs in bytecode range")
  local opcounts, meta_bad, allowed_ok = {}, {}, true
  local ngetv, nadd, nload, narith = 0, 0, 0, 0
  local function nameop(op)
    if op == 5 then return "TGETV" end
    if op == 11 then return "ADD" end
    return "op" .. tostring(op)
  end
  for ii = 0, d.ni - 1 do
    local ins = insn(d, blob, ii)
    opcounts[ins.op] = (opcounts[ins.op] or 0) + 1
    if ins.op >= 32 or not ALLOWED_BASE[ins.op] then allowed_ok = false end
    if ins.srcpc >= d.proto_sizebc then
      meta_bad[#meta_bad + 1] = "srcpc-oob-" .. tostring(ii)
    end
    if ins.def ~= 0xffffffff and ins.def >= d.ndefs then
      meta_bad[#meta_bad + 1] = "def-oob-" .. tostring(ii)
    end
    local src_bc = ju.funcbc(bench.fn, ins.srcpc)
    if ins.op == 5 or ins.op == 6 or ins.op == 7 then
      nload = nload + 1
      if ins.op == 5 then ngetv = ngetv + 1 end
      if not src_bc or bc_op(src_bc) < 56 or bc_op(src_bc) > 58 or
         ins.srcpc < entry_pc then
        meta_bad[#meta_bad + 1] = nameop(ins.op) .. "-srcpc-" .. tostring(ii)
      end
    elseif ins.op >= 11 and ins.op <= 15 then
      narith = narith + 1
      if ins.op == 11 then nadd = nadd + 1 end
      if not src_bc or bc_op(src_bc) < 22 or bc_op(src_bc) > 36 or
         ins.srcpc < entry_pc then
        meta_bad[#meta_bad + 1] = nameop(ins.op) .. "-srcpc-" .. tostring(ii)
      end
    end
  end
  ck(allowed_ok, "fallback_coercion blob only allowed base ops")
  ck(#meta_bad == 0, "fallback_coercion source-PC/def metadata valid" ..
     (#meta_bad > 0 and (" (" .. table.concat(meta_bad, ",") .. ")") or ""))
  ck(ngetv >= 1, "fallback_coercion TGETV op present")
  ck(nadd >= 1, "fallback_coercion ADD op present")
  ck(nload >= 1 and narith >= 1,
     "fallback_coercion load and arithmetic IR instructions present")
  eq((opcounts[8] or 0) + (opcounts[9] or 0) + (opcounts[10] or 0), 0,
     "fallback_coercion no serialized store ops")
  eq((opcounts[3] or 0) + (opcounts[4] or 0), 0,
     "fallback_coercion no serialized TNEW/TDUP ops")
  eq((opcounts[25] or 0), 0, "fallback_coercion no serialized CALL ops")
  eq((opcounts[24] or 0), 0, "fallback_coercion no serialized GETUPVAL ops")
  ck((opcounts[15] or 0) >= 1,
     "fallback_coercion post-loop MOD op present in IR")
  -- CRC/payload length negative mutations exact as in generic cases.
  local mut = fix_crc(write32(blob, 12, read32(blob, 12) + 1))
  local h = load_mod()
  local okp, perr = xi.preload(h.fn, mut)
  ck(okp == nil, "fallback_coercion payload length mutation rejected")
  eq(perr, "XI blob payload length mismatch",
     "fallback_coercion payload length mutation exact error")
  local badcrc = blob:sub(1, 48) ..
    string.char(bit.bxor(string.byte(blob, 49), 1)) .. blob:sub(50)
  local h2 = load_mod()
  local okc, cerr = xi.preload(h2.fn, badcrc)
  ck(okc == nil, "fallback_coercion checksum mutation rejected")
  eq(cerr, "XI blob checksum mismatch",
     "fallback_coercion checksum exact error")
  -- Preload + compile + exact gate checksums without changing blob identity.
  local g = load_mod()
  local dump0 = string.dump(g.fn)
  eq(xi.preload(g.fn, blob), true, "fallback_coercion preload roundtrip")
  eq(xi.dump(g.fn), blob, "fallback_coercion preload dump canonical")
  eq(string.dump(g.fn), dump0, "fallback_coercion string.dump unchanged by preload")
  local w, werr = xi.jit.compile(g.fn)
  ck(w ~= nil, "fallback_coercion compile after preload: " .. tostring(werr))
  if w then
    local a = g.make_args(1000)
    local got = w(a[1], a[2])
    eq(got, 500500, "fallback_coercion n=1000 exact checksum")
    local a0 = g.make_args(0)
    eq(w(a0[1], a0[2]), 0, "fallback_coercion n=0 exact checksum")
    local a1 = g.make_args(1)
    eq(w(a1[1], a1[2]), 1, "fallback_coercion n=1 exact checksum")
    local a100 = g.make_args(100)
    eq(w(a100[1], a100[2]), 5050, "fallback_coercion n=100 exact checksum")
    local a500k = g.make_args(500000)
    eq(w(a500k[1], a500k[2]), 249125,
       "fallback_coercion n=500000 exact checksum")
  end
  eq(string.dump(g.fn), dump0, "fallback_coercion string.dump unchanged after compile")
end

for _, c in ipairs(store_cases) do
  local label, src, args, expect, opts = c[1], c[2], c[3], c[4], c[5]
  if label == "table_store_loop" then
    local bench = assert(loadfile(src))()
    jitmod.off(bench.make_args); jitmod.off(bench.expected)
    local f = bench.fn
    local blob = assert(xi.dump(f))
    local hsrc = assert(loadfile(src))()
    eq(xi.dump(hsrc.fn), blob, label .. " dump deterministic across module loads")
    local d = parse(blob)
    local expected = 49906
    local g = assert(loadfile(src))()
    jitmod.off(g.make_args); jitmod.off(g.expected)
    eq(xi.preload(g.fn, blob), true, label .. " preload exact fixture")
    eq(xi.dump(g.fn), blob, label .. " preload dump canonical")
    local w, err = xi.jit.compile(g.fn)
    ck(w ~= nil, label .. " compile preloaded bench: " .. tostring(err))
    if w then
      eq(w(1000), expected, label .. " benchmark n=1000 exact checksum")
      eq(w(200000), 9999864, label .. " benchmark n=200000 exact checksum")
    end
    -- Reuse generic audit by invoking it with the bench source path handled
    -- separately; simpler: run a small direct metadata check here.
    eq(d.magic, 0x31424958, label .. " magic XIB1")
    eq(d.format, 2, label .. " format 2")
    eq(d.version, 4, label .. " LXIR version 4")
    eq(d.flags, 0, label .. " serialized flags zero")
    eq(d.nloops, 1, label .. " exactly one loop")
    ck(d.end_off == #blob, label .. " layout end exact")
    eq(d.checksum, crc32(blob:sub(49)), label .. " CRC matches payload")
    eq(d.ndefs, d.nds, label .. " defslot count equals defs")
    local opcounts = {}
    local store_ok = true
    local store_pcs = {}
    local loop_pc = read32(blob, d.loops_off + 8)
    local entry_pc = read32(blob, d.loops_off + 12)
    for ii = 0, d.ni - 1 do
      local ins = insn(d, blob, ii)
      opcounts[ins.op] = (opcounts[ins.op] or 0) + 1
      if ins.op == 8 then
        local src_bc = ju.funcbc(g.fn, ins.srcpc)
        store_pcs[#store_pcs + 1] = ins.srcpc
        if not src_bc or bc_op(src_bc) ~= 60 or ins.def ~= 0xffffffff or
           ins.a >= d.ndefs or ins.b >= d.ndefs or ins.imm >= d.ndefs or
           ins.srcpc < entry_pc then
          store_ok = false
        end
      end
    end
    ck(store_ok, label .. " TSETV source-PC/opcode/operand metadata")
    ck((opcounts[8] or 0) >= 1, label .. " TSETV ops present")
    ck((opcounts[3] or 0) >= 1, label .. " outside TNEW op present")
    ck((opcounts[5] or 0) >= 1, label .. " immediate TGETV readback present")
    ck(#store_pcs >= 1 and store_pcs[1] >= entry_pc,
       label .. " store source PC in body")
    -- Basic negative mutations on this exact benchmark blob too.
    local first_tset = nil
    for ii = 0, d.ni - 1 do
      local ins = insn(d, blob, ii)
      if ins.op == 8 then first_tset = ii break end
    end
    ck(first_tset ~= nil, label .. " bench TSET insn located")
    if first_tset then
      local mb = mut_ins(blob, d, first_tset, 4, 0, true)
      local hh = assert(loadfile(src))()
      local ok, e = xi.preload(hh.fn, mb)
      ck(ok == nil and type(e) == "string" and #e > 0,
         label .. " bench negative store def rejected")
      local mb2 = mut_ins(blob, d, first_tset, 20, loop_pc, true)
      local hh2 = assert(loadfile(src))()
      local ok2, e2 = xi.preload(hh2.fn, mb2)
      ck(ok2 == nil and type(e2) == "string" and #e2 > 0,
         label .. " bench negative store srcpc rejected")
    end
  else
    local exp_result = nil
    if label == "param_rmw" then exp_result = 104 end
    if label == "param_tsets_existing" then exp_result = 30 end
    if label == "param_tsetb" then exp_result = 20 end
    if label == "local_tdup_store" then exp_result = 410 end
    check_blob(label, src, args, ALLOWED_STORE, expect,
      { need_tnew = opts.need_tnew, need_tdup = opts.need_tdup,
        expected_result = exp_result })
  end
end

xi.jit.statsreset()
if failures == 0 then
  print("PASS xi_m7_ir_metadata_audit checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m7_ir_metadata_audit checks=" .. checks ..
        " failures=" .. failures)
  os.exit(1)
end
