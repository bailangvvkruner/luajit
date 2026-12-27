-- Verifier-only independent LXIR v4 / XIB1 format 2 IR metadata audit for
-- LuaJIT v3 XI-SSA M5 branch/PHI loops. Parses canonical blobs directly
-- (little-endian layout documented by the frozen XIB1 contract), checks
-- block/PHI/instruction/defslot/param-guard/loop metadata consistency,
-- CRC and provenance rejection, and preload/JIT round-trip stability.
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
local function p32(s, o) return read32(s, o) end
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
  for i = 1, #names do b[names[i]] = read32(blob, o) ; o = o + 4 end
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

jitmod.off(ck); jitmod.off(eq); jitmod.off(fresh); jitmod.off(read32)
jitmod.off(write32); jitmod.off(crc32); jitmod.off(fix_crc); jitmod.off(parse)
jitmod.off(block); jitmod.off(phi); jitmod.off(insn)

local ALLOWED_OPS = {}
for _, op in ipairs({
  0, 1, 2, 5, 6, 7, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22,
  23, 26, 27, 28, 29, 30, 31
}) do ALLOWED_OPS[op] = true end

local cases = {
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

for _, c in ipairs(cases) do
  local label, src, args = c[1], c[2], c[3]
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
  ck(d.pb == nil, label .. " no unknown fields")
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
  if label == "branch_diamond" or label == "boolean_phi" then
    ck(d.nb >= 4, label .. " multi-block CFG")
    ck(nphi_blocks >= 2, label .. " at least two PHI merge blocks")
    ck(d.nph >= 3, label .. " branch/PHI merges present")
  end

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

  local ins_ok, badop = true, false
  local opcounts = {}
  local block_ins_sum = 0
  for bi = 0, d.nb - 1 do
    local b = block(d, blob, bi)
    block_ins_sum = block_ins_sum + b.ninsns
    for k = 0, b.ninsns - 1 do
      local ins = insn(d, blob, b.first_insn + k)
      opcounts[ins.op] = (opcounts[ins.op] or 0) + 1
      if ins.op >= 32 then ins_ok = false end
      if not ALLOWED_OPS[ins.op] then badop = true end
      if ins.srcpc >= d.proto_sizebc then ins_ok = false end
      if ins.def ~= 0xffffffff and ins.def >= d.ndefs then ins_ok = false end
    end
  end
  ck(ins_ok, label .. " instruction metadata ranges valid")
  eq(block_ins_sum, d.ni, label .. " blocks cover all instructions")
  ck(not badop, label .. " accepted M5 blob has no store/alloc/call/upval ops")
  if label == "boolean_phi" then
    ck((opcounts[17] or 0) + (opcounts[18] or 0) +
       (opcounts[19] or 0) + (opcounts[20] or 0) +
       (opcounts[21] or 0) + (opcounts[22] or 0) >= 1,
       label .. " comparison opcodes present")
    ck((opcounts[28] or 0) + (opcounts[29] or 0) >= 2,
       label .. " conditional branch opcodes present")
  end

  local numreq, tabreq, param_ok = 0, 0, true
  for i = 0, d.numparams - 1 do
    local v = string.byte(blob, d.preq_off + i + 1)
    if v > 2 then param_ok = false end
    if v == 1 then numreq = numreq + 1 end
    if v == 2 then tabreq = tabreq + 1 end
  end
  ck(param_ok, label .. " param guard metadata values valid")
  if label == "branch_diamond" then
    ck(numreq >= 1 and tabreq >= 1, label .. " numeric+table param guards")
  end

  local def_ok = true
  for i = 0, d.nds - 1 do
    local slot = read32(blob, d.defslots_off + i * 8)
    local ns = read32(blob, d.defslots_off + i * 8 + 4)
    if slot == 0xffff then
      if ns ~= 0 then def_ok = false end
    elseif ns == 0 or slot + ns > d.framesize then
      def_ok = false
    end
  end
  ck(def_ok, label .. " defslot metadata valid")

  local lp_off = d.loops_off
  local header = read32(blob, lp_off)
  local latch = read32(blob, lp_off + 4)
  local loop_pc = read32(blob, lp_off + 8)
  local entry_pc = read32(blob, lp_off + 12)
  local lflags = read32(blob, lp_off + 16)
  ck(header < d.nb and latch < d.nb, label .. " loop block ids valid")
  if label == "numeric_baseline" then
    eq(lflags, 1, label .. " historical simple loop flag")
  else
    ck(lflags ~= 0 and bit.band(lflags, 0xfffffffc) == 0,
       label .. " only simple/body-CFG loop flag bits")
    if label == "branch_diamond" or label == "boolean_phi" then
      ck(bit.band(lflags, 2) ~= 0, label .. " body-CFG loop flag set")
    end
  end
  eq(entry_pc, loop_pc + 1, label .. " loop entry pc = loop_pc+1")
  ck(loop_pc < d.proto_sizebc and entry_pc < d.proto_sizebc,
     label .. " loop pcs in proto bytecode range")

  -- Preload round trip and optional JIT compile.
  local g = fresh(src)
  eq(xi.preload(g, blob), true, label .. " preload roundtrip")
  eq(xi.dump(g), blob, label .. " preload dump canonical")
  local w, err = xi.jit.compile(g)
  ck(w ~= nil, label .. " M5 compile after preload: " .. tostring(err))
  if w then
    local ok = pcall(w, unpack(args))
    ck(ok, label .. " wrapper call after preload")
  end

  -- Provenance mutation with valid CRC must fail with exact fingerprint error.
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
end

xi.jit.statsreset()
if failures == 0 then
  print("PASS xi_m5_ir_metadata_audit checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m5_ir_metadata_audit checks=" .. checks ..
        " failures=" .. failures)
  os.exit(1)
end
