-- Verifier-only independent LXIR v4 / XIB1 format 2 metadata, body-local TNEW
-- fixed-array shape, preload-provenance, and mutation audit for LuaJIT v3
-- XI-SSA M9. Parses canonical blobs directly (little-endian layout from the
-- unchanged XIB1 format 2 contract), checks table_alloc_loop outer metadata,
-- fixed in-capacity array accesses on the single TNEW base, no escape/PHI/
-- dynamic key/TDUP/string/call/upvalue, deterministic preload/revalidation,
-- negative metadata mutations, and M6/M7/M8 regression blobs. Verifier-authored;
-- not derived from W2 implementation tests. Deterministic stdout.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
local checks, failures = 0, 0
local function ck(c, label)
  checks = checks + 1
  if not c then failures = failures + 1; print("FAIL " .. label) end
  return c
end
local function eq(g, w, label)
  return ck(g == w, label .. ": got " .. tostring(g) .. " want " .. tostring(w))
end
local function read32(s, off)
  local a, b, c, d = string.byte(s, off + 1, off + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end
local function write32(s, off, v)
  v = v % 4294967296
  local b = {}
  for i = 0, 3 do b[i + 1] = string.char(bit.band(bit.rshift(v, i * 8), 0xff)) end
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
local function fix_crc(blob) return write32(blob, 16, crc32(blob:sub(49))) end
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
local function loop(d, blob, li)
  local o = d.loops_off + li * 20
  return { header = read32(blob, o), latch = read32(blob, o + 4),
           loop_pc = read32(blob, o + 8), entry_pc = read32(blob, o + 12),
           flags = read32(blob, o + 16) }
end
local function const_tag(blob, d, ci)
  if ci < 0 or ci >= d.nc then return -1 end
  return string.byte(blob, d.consts_off + ci * 16 + 1)
end
local function const_num(blob, d, ci)
  if const_tag(blob, d, ci) ~= 3 then return nil end
  local off = d.consts_off + ci * 16 + 8
  local b1, b2, b3, b4, b5, b6, b7, b8 =
    string.byte(blob, off + 1, off + 8)
  local sign = (b8 >= 128) and -1 or 1
  local exp = (b8 % 128) * 16 + math.floor(b7 / 16)
  local mant = (b7 % 16) * 281474976710656 + b6 * 1099511627776 +
               b5 * 4294967296 + b4 * 16777216 + b3 * 65536 +
               b2 * 256 + b1
  if exp == 0 then
    if mant == 0 then return sign * 0 end
    return sign * mant * 2 ^ (-1022 - 52)
  elseif exp == 2047 then
    return nil
  end
  return sign * (1 + mant / 4503599627370496) * 2 ^ (exp - 1023)
end
local function mut_ins(blob, d, ii, field_off, value, crc_fix)
  local out = write32(blob, d.ins_off + ii * 28 + field_off, value)
  if crc_fix ~= false then out = fix_crc(out) end
  return out
end
local function bc_op(ins) return bit.band(ins, 0xff) end
local function tnew_asize(imm)
  local a = bit.band(imm, 0x7ff)
  if a == 0x7ff then return 0x801 end
  return a
end
local function tnew_hbits(imm) return math.floor(imm / 2048) end

jitmod.off(ck); jitmod.off(eq); jitmod.off(read32); jitmod.off(write32)
jitmod.off(crc32); jitmod.off(fix_crc); jitmod.off(parse); jitmod.off(block)
jitmod.off(phi); jitmod.off(insn); jitmod.off(loop); jitmod.off(const_tag)
jitmod.off(const_num); jitmod.off(mut_ins); jitmod.off(bc_op)
jitmod.off(tnew_asize); jitmod.off(tnew_hbits)

local ALLOWED_OUTER = {}
for _, op in ipairs({ 0, 1, 2, 3, 5, 7, 8, 10, 11, 12, 13, 14, 15, 16,
                      17, 18, 19, 20, 21, 22, 23, 27, 28, 29, 30, 31 }) do
  ALLOWED_OUTER[op] = true
end
local NUM_OPS = {}
for _, op in ipairs({ 1, 11, 12, 13, 14, 15, 16 }) do NUM_OPS[op] = true end

local function common_meta(label, blob, d)
  eq(d.magic, 0x31424958, label .. " magic XIB1")
  eq(d.format, 2, label .. " format 2")
  eq(d.version, 4, label .. " LXIR version 4")
  eq(d.flags, 0, label .. " serialized flags zero")
  eq(d.payload_len, #blob - 48, label .. " payload length exact")
  eq(d.end_off, #blob, label .. " layout end exact")
  eq(d.checksum, crc32(blob:sub(49)), label .. " CRC matches payload")
  eq(d.ndefs, d.nds, label .. " defslot count equals defs")
  eq(d.entry, 0, label .. " entry block 0")
  ck(d.nb >= 1 and d.nb <= 2048, label .. " block bounds")
  ck(d.ni >= 1 and d.ni <= 32768, label .. " insn bounds")
  ck(d.nph <= 16384 and d.npha <= 131072 and d.npr <= 8192,
     label .. " phi/pred bounds")
  ck(d.nc <= 32768 and d.ndefs <= 65536 and d.nop <= 131072,
     label .. " const/def/opargs bounds")
  local succ_sum, pred_sum = 0, 0
  local block_ok = true
  for bi = 0, d.nb - 1 do
    local b = block(d, blob, bi)
    if b.first_insn + b.ninsns > d.ni or b.first_phi + b.nphis > d.nph or
       b.first_pred + b.npreds > d.npr or b.nsucc > 2 or b.ninsns < 1 then
      block_ok = false
    end
    if b.nsucc >= 1 and b.succ0 >= d.nb then block_ok = false end
    if b.nsucc >= 2 and b.succ1 >= d.nb then block_ok = false end
    succ_sum = succ_sum + b.nsucc; pred_sum = pred_sum + b.npreds
  end
  ck(block_ok, label .. " block ranges/successors valid")
  eq(pred_sum, succ_sum, label .. " preds/succs edge count match")
  local pred_ok = true
  for pi = 0, d.npr - 1 do
    if read32(blob, d.preds_off + pi * 4) >= d.nb then pred_ok = false end
  end
  ck(pred_ok, label .. " predecessor ids valid")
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
  local defslots, defslot_ok = {}, true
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
  return defslots
end

local function check_ops(label, f, d, blob, allowed)
  local opcounts, insns = {}, {}
  local ins_ok = true
  local block_ins_sum = 0
  for bi = 0, d.nb - 1 do
    local b = block(d, blob, bi)
    block_ins_sum = block_ins_sum + b.ninsns
    for k = 0, b.ninsns - 1 do
      local ii = b.first_insn + k
      local ins = insn(d, blob, ii)
      insns[ii] = ins
      opcounts[ins.op] = (opcounts[ins.op] or 0) + 1
      local bad = ""
      if not allowed[ins.op] then
        ins_ok = false; bad = bad .. " op_not_allowed=" .. tostring(ins.op)
      end
      if ins.srcpc >= d.proto_sizebc then
        ins_ok = false; bad = bad .. " srcpc_ge=" .. tostring(ins.srcpc) ..
                                  "/" .. tostring(d.proto_sizebc)
      end
      if ins.def ~= 0xffffffff and ins.def >= d.ndefs then
        ins_ok = false; bad = bad .. " def_ge=" .. tostring(ins.def) ..
                                  "/" .. tostring(d.ndefs)
      end
      if ins.op == 25 and ins.b + ins.imm > d.nop then
        ins_ok = false; bad = bad .. " callopargs"
      end
      local src_bc = ju.funcbc(f, ins.srcpc)
      if not src_bc then ins_ok = false; bad = bad .. " no_srcbc" end
      if bad ~= "" then print("IR_META_BAD " .. label .. " ins=" .. ii .. bad) end
    end
  end
  eq(block_ins_sum, d.ni, label .. " blocks cover all instructions")
  ck(ins_ok, label .. " instruction metadata/op allowlist valid")
  return opcounts, insns
end

local function load_bench(name)
  local m = assert(loadfile("v3/bench/" .. name .. ".lua"))()
  if m.make_args then jitmod.off(m.make_args) end
  if m.expected then jitmod.off(m.expected) end
  return m
end
jitmod.off(load_bench)

local function dump_meta(label, f, expected_loop, expected_params)
  local blob = assert(xi.dump(f))
  local d = parse(blob)
  local defslots = common_meta(label, blob, d)
  eq(d.nloops, 1, label .. " exactly one natural loop")
  eq(d.numparams, expected_params or 1, label .. " param count exact")
  local l = loop(d, blob, 0)
  ck(l.header < d.nb and l.latch < d.nb, label .. " loop block ids valid")
  eq(l.entry_pc, l.loop_pc + 1, label .. " loop entry pc = loop_pc + 1")
  ck(l.flags ~= 0 and bit.band(l.flags, 0xfffffffc) == 0,
     label .. " loop flags only simple/body-CFG")
  if expected_loop then eq(l.loop_pc, expected_loop, label .. " loop_pc exact") end
  eq(bc_op(ju.funcbc(f, l.loop_pc)), 85, label .. " loop_pc is BC_LOOP")
  return blob, d, defslots, l
end
jitmod.off(dump_meta)

-- 1. table_alloc_loop M9 LXIR metadata + body-local TNEW fixed-array shape.
do
  local mod = load_bench("table_alloc_loop")
  local mod2 = load_bench("table_alloc_loop")
  local f = mod.fn
  local dump0 = string.dump(f)
  local blob0, d, defslots, l = dump_meta("table_alloc_loop", f, nil)
  eq(xi.dump(mod2.fn), blob0, "table_alloc dump deterministic across loads")
  local opcounts, insns = check_ops("table_alloc_loop", f, d, blob0, ALLOWED_OUTER)
  eq(opcounts[4] or 0, 0, "table_alloc no TDUP serialized")
  eq((opcounts[6] or 0) + (opcounts[9] or 0), 0,
     "table_alloc no TGETS/TSETS string-key ops")
  eq((opcounts[24] or 0) + (opcounts[25] or 0), 0,
     "table_alloc no GETUPVAL/CALL serialized")
  eq(opcounts[3] or 0, 1, "table_alloc exactly one body-local TNEW")
  local maxkey = 0
  local nstr = 0
  for ci = 0, d.nc - 1 do
    if const_tag(blob0, d, ci) == 4 then nstr = nstr + 1 end
  end
  eq(nstr, 0, "table_alloc no string constants")

  local owner, phi_by_def, tnew_def, tnew_i, tnew = {}, {}, nil, nil, nil
  for pi = 0, d.nph - 1 do
    local p = phi(d, blob0, pi)
    ck(phi_by_def[p.def] == nil, "table_alloc unique PHI def owner " .. p.def)
    phi_by_def[p.def] = pi
  end
  for ii = 0, d.ni - 1 do
    local ins = insns[ii]
    if ins.def ~= 0xffffffff then
      ck(owner[ins.def] == nil, "table_alloc unique SSA def owner " .. ins.def)
      owner[ins.def] = ii
    end
    if ins.op == 3 then
      tnew_def = ins.def; tnew_i = ii; tnew = ins
    end
  end
  ck(tnew ~= nil, "table_alloc TNEW instruction located")
  if tnew then
    local asize = tnew_asize(tnew.imm)
    local hbits = tnew_hbits(tnew.imm)
    ck(tnew.imm <= 0xffff, "TNEW imm 16-bit encoded")
    eq(hbits, 0, "TNEW hbits=0 (fixed array, no hash growth)")
    ck(asize >= 2 and asize <= 0x801, "TNEW asize capacity valid")
    ck(tnew.def < d.ndefs and owner[tnew.def] == tnew_i,
       "TNEW def valid and owned")
    local ds = defslots[tnew.def]
    ck(ds ~= nil and ds.slot ~= 0xffff and ds.ns >= 1 and
       ds.slot + ds.ns <= d.framesize,
       "TNEW defslot maps to real local slot")
    ck(tnew.srcpc >= l.entry_pc and tnew.srcpc < d.proto_sizebc,
       "TNEW source PC inside loop body")
    -- Resolve MOV aliases for provenance/base/key/value checks.
    local function resolve(dv, depth)
      depth = depth or 0
      if depth > 16 or type(dv) ~= "number" or dv >= d.ndefs then return nil end
      local ii = owner[dv]
      if not ii then return nil end
      local ins = insns[ii]
      if ins.op == 2 then return resolve(ins.a, depth + 1) end
      return dv
    end
    jitmod.off(resolve)
    local function value_is_numeric(dv, depth, seen)
      depth = depth or 0
      seen = seen or {}
      if depth > 32 or type(dv) ~= "number" or dv >= d.ndefs then return false end
      if seen[dv] then return true end -- coinductive numeric loop-PHI cycle
      local ii = owner[dv]
      if not ii then
        local pi = phi_by_def[dv]
        if not pi then return false end
        local p = phi(d, blob0, pi)
        seen[dv] = true
        local ok = p.nargs >= 1
        for ai = 0, p.nargs - 1 do
          local arg = read32(blob0, d.phiargs_off + (p.arg_first + ai) * 4)
          if not value_is_numeric(arg, depth + 1, seen) then ok = false end
        end
        return ok
      end
      local ins = insns[ii]
      if ins.op == 2 then return value_is_numeric(ins.a, depth + 1, seen) end
      if ins.op == 1 then
        return const_tag(blob0, d, ins.imm) == 3
      end
      if NUM_OPS[ins.op] and ins.op ~= 1 then
        if ins.op == 16 then return value_is_numeric(ins.a, depth + 1, seen) end
        return value_is_numeric(ins.a, depth + 1, seen) and
               value_is_numeric(ins.b, depth + 1, seen)
      end
      if ins.op == 7 or ins.op == 5 then
        -- read result of a numeric stored field on the same fresh table
        return true
      end
      if ins.op == 0 or ins.op == 17 or ins.op == 18 or ins.op == 19 or
         ins.op == 20 or ins.op == 21 or ins.op == 22 then
        return true -- numeric loop parameter/comparison results
      end
      return false
    end
    jitmod.off(value_is_numeric)
    local seen_store, naccess, nstore, nread = {}, 0, 0, 0
    local maxstorekey = 0
    local bad_use, escape = 0, 0
    for ii = 0, d.ni - 1 do
      local ins = insns[ii]
      local is_access = (ins.op == 5 or ins.op == 7 or
                         ins.op == 8 or ins.op == 10)
      if is_access then
        naccess = naccess + 1
        local rb = resolve(ins.a)
        if rb ~= tnew_def then
          print("IR_META_BAD table access base not TNEW def ins=" .. ii)
          escape = escape + 1
        end
        local key, valdef
        if ins.op == 7 or ins.op == 10 then -- TGETB / TSETB
          key = ins.imm
          valdef = (ins.op == 10) and ins.b or nil
        else -- TGETV / TSETV
          local kd = resolve(ins.b)
          if not kd then
            print("IR_META_BAD dynamic V key ins=" .. ii)
            escape = escape + 1
          else
            local ki = owner[kd]
            local kins = ki and insns[ki]
            if not (kins and kins.op == 1 and
                    const_tag(blob0, d, kins.imm) == 3) then
              print("IR_META_BAD nonconstant V key ins=" .. ii)
              escape = escape + 1
            else
              key = const_num(blob0, d, kins.imm)
              if not key or key ~= math.floor(key) then
                print("IR_META_BAD noninteger V key ins=" .. ii)
                escape = escape + 1
              end
            end
          end
          valdef = (ins.op == 8) and ins.imm or nil
        end
        if key then
          key = math.floor(key)
          ck(key >= 1 and key <= 255, "fixed array key range ins=" .. ii)
          ck(key <= asize, "fixed array key in TNEW capacity ins=" .. ii)
          if key > maxkey then maxkey = key end
        end
        local isstore = (ins.op == 8 or ins.op == 10)
        if isstore then
          nstore = nstore + 1
          if not valdef or not value_is_numeric(valdef) then
            print("IR_META_BAD nonnumeric/GC store value ins=" .. ii)
            escape = escape + 1
          end
          if valdef and resolve(valdef) == tnew_def then
            print("IR_META_BAD table self-store ins=" .. ii)
            escape = escape + 1
          end
          if key then
            seen_store[math.floor(key)] = true
            if key > maxstorekey then maxstorekey = key end
          end
        else
          nread = nread + 1
          if not key or not seen_store[math.floor(key)] then
            print("IR_META_BAD read without preceding same-key store ins=" .. ii)
            escape = escape + 1
          end
        end
        ck(ins.srcpc > tnew.srcpc and ins.srcpc < d.proto_sizebc,
           "table access srcpc after TNEW and real ins=" .. ii)
      else
        -- Any operand use of the fresh TNEW def must be only as the base of
        -- an allowed fixed-key raw access (or a MOV alias), never return,
        -- call, upvalue, phi, branch, key/value, or other table base.
        if ins.op == 2 and ins.a == tnew_def then
          -- MOV alias allowed; uses checked through resolve at access sites.
        elseif ins.op ~= 3 and ins.def ~= tnew_def then
          local uses = false
          local field = ""
          if ins.op == 0 or ins.op == 1 then uses = false
          elseif ins.op == 6 or ins.op == 9 or ins.op == 17 or ins.op == 18 or
                 ins.op == 19 or ins.op == 20 or ins.op == 21 or ins.op == 22 or
                 ins.op == 23 or ins.op == 11 or ins.op == 12 or ins.op == 13 or
                 ins.op == 14 or ins.op == 15 or ins.op == 16 or ins.op == 28 or
                 ins.op == 29 or ins.op == 30 or ins.op == 31 or ins.op == 27 or
                 ins.op == 24 or ins.op == 25 or ins.op == 26 then
            if ins.a == tnew_def then uses = true; field = "a" end
            if ins.b == tnew_def then uses = true; field = "b" end
            if (ins.op == 8 or ins.op == 9 or ins.op == 10 or
                ins.op == 26) and ins.imm == tnew_def then
              uses = true; field = "imm"
            end
          end
          if uses then
            print("IR_META_BAD TNEW escape use ins=" .. ii .. " field=" .. field)
            escape = escape + 1
          end
        end
      end
    end
    -- The unchanged lowerer emits one dead header frame-slot PHI whose
    -- latch argument is the fresh TNEW def (slot matches the TNEW defslot;
    -- header nargs/preds=2; latch argument index exact). Only that dead PHI
    -- shape is allowed; any other PHI use of TNEW is an escape defect.
    local hb = block(d, blob0, l.header)
    local lpred = nil
    for qi = 0, hb.npreds - 1 do
      if read32(blob0, d.preds_off + (hb.first_pred + qi) * 4) == l.latch then
        if lpred ~= nil then lpred = -1 else lpred = qi end
      end
    end
    local allowed_phi_tnew = 0
    for pi = 0, d.nph - 1 do
      local p = phi(d, blob0, pi)
      local in_header = (pi >= hb.first_phi and
                         pi < hb.first_phi + hb.nphis)
      for ai = 0, p.nargs - 1 do
        local dv = read32(blob0, d.phiargs_off + (p.arg_first + ai) * 4)
        if dv == tnew_def then
          local other_ok = false
          if p.nargs == 2 and ai >= 0 and ai < 2 then
            local oarg = read32(blob0, d.phiargs_off +
                                (p.arg_first + (1 - ai)) * 4)
            local oi = owner[oarg]
            local oins = oi and insns[oi]
            other_ok = oins ~= nil and oins.op == 1 and
                       const_tag(blob0, d, oins.imm) == 0
          end
          local exact_dead = in_header and
            p.slot == defslots[tnew_def].slot and
            p.nargs == hb.npreds and p.nargs == 2 and
            lpred ~= nil and lpred >= 0 and ai == lpred and
            other_ok and allowed_phi_tnew == 0
          if exact_dead then
            allowed_phi_tnew = allowed_phi_tnew + 1
          else
            print("IR_META_BAD TNEW phi escape phi=" .. pi ..
                  " arg=" .. ai .. " header=" .. tostring(in_header) ..
                  " slot=" .. p.slot .. " nargs=" .. p.nargs ..
                  " hnpreds=" .. hb.npreds .. " lpred=" .. tostring(lpred) ..
                  " other_nil=" .. tostring(other_ok))
            escape = escape + 1
          end
        end
      end
    end
    eq(allowed_phi_tnew, 1,
       "table_alloc exact single dead header TNEW PHI tolerated")
    eq(escape, 0, "table_alloc TNEW no escape/nonfixed-key/nonnumeric store")
    ck(naccess >= 4, "table_alloc fixed array accesses present")
    ck(nstore >= 2 and nread >= 2, "table_alloc stores and forwarded reads present")
    ck(maxkey >= 2 and maxkey <= 255, "table_alloc fixed keys cover workload")
    print(string.format(
      "M9_IR_META table_alloc TNEW_op=%d asize=%d hbits=%d maxkey=%d " ..
      "store=%d read=%d access=%d", tnew.op, asize, hbits, maxkey, nstore,
      nread, naccess))
  end
  -- Compile attaches via existing proto->xi; dump/bytecode unchanged.
  xi.statsreset(); xi.jit.statsreset()
  local w, werr = xi.jit.compile(f)
  ck(w ~= nil, "table_alloc compile accepted: " .. tostring(werr))
  local js = xi.jit.stats()
  eq(js.compile_attempts, 1, "table_alloc compile attempts=1")
  eq(js.compile_rejections, 0, "table_alloc compile rejections=0")
  eq(string.dump(f), dump0, "table_alloc string.dump unchanged after compile")
  eq(xi.dump(f), blob0, "table_alloc xi.dump unchanged after compile")
  if w then
    eq(w(0), mod.expected(0), "table_alloc compiled n=0 exact")
    eq(w(1), mod.expected(1), "table_alloc compiled n=1 exact")
    eq(w(2), mod.expected(2), "table_alloc compiled n=2 exact")
    eq(w(1000), 1501500, "table_alloc compiled n=1000 checksum 1501500")
  end
  -- Preload positive roundtrip + recompile exact checksum.
  local g = load_bench("table_alloc_loop")
  local gdump0 = string.dump(g.fn)
  eq(xi.preload(g.fn, blob0), true, "table_alloc preload roundtrip")
  eq(xi.dump(g.fn), blob0, "table_alloc preloaded dump canonical")
  eq(string.dump(g.fn), gdump0, "table_alloc preloaded string.dump unchanged")
  local wg, gerr = xi.jit.compile(g.fn)
  ck(wg ~= nil, "table_alloc preloaded compile accepted: " .. tostring(gerr))
  if wg then
    eq(wg(1000), 1501500, "table_alloc preloaded n=1000 exact")
    eq(wg(0), 0, "table_alloc preloaded n=0 exact")
  end

  -- Negative preload provenance / shape / escape / key / TNEW size mutations.
  local exact_elig = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
  local exact_proto = "prototype has unsupported flags for M8 JIT"
  local function expect_preload_reject(label, mut_blob)
    local h = load_bench("table_alloc_loop")
    local gd = string.dump(h.fn); local sb = xi.dump(h.fn)
    xi.jit.statsreset()
    local okp, res, perr = pcall(xi.preload, h.fn, mut_blob)
    ck(okp == true, label .. " preload call completed got_ok=" .. tostring(okp))
    ck(res == nil, label .. " preload rejected (returned nil) got=" .. tostring(res) ..
       " err=" .. tostring(perr))
    ck(type(perr) == "string" and #perr > 0,
       label .. " preload error message present err=" .. tostring(perr))
    eq(string.dump(h.fn), gd, label .. " target string.dump unchanged")
    eq(xi.dump(h.fn), sb, label .. " target xi.dump unchanged")
    -- The unchanged baseline target remains valid after the rejected preload.
    local wp, we = xi.jit.compile(h.fn)
    ck(wp ~= nil, label .. " baseline target still compiles after reject; err=" ..
       tostring(we))
    local js = xi.jit.stats()
    eq(js.compile_attempts, 1, label .. " baseline compile attempts=1")
    eq(js.compile_rejections, 0, label .. " baseline compile rejections=0")
    if wp then eq(wp(1000), 1501500, label .. " baseline compile n=1000 exact") end
  end
  jitmod.off(expect_preload_reject)

  local mut_len = fix_crc(write32(blob0, 12, read32(blob0, 12) + 1))
  expect_preload_reject("M9 preload payload length mutation", mut_len)
  -- Replace one payload byte without fixing CRC (header followed by payload).
  local badcrc = blob0:sub(1, 48) ..
    string.char(bit.bxor(string.byte(blob0, 49), 1)) .. blob0:sub(50)
  expect_preload_reject("M9 preload CRC mutation", badcrc)
  if tnew_i and tnew then
    expect_preload_reject("M9 preload TNEW bad size encoding",
      mut_ins(blob0, d, tnew_i, 16, 0xffffffff, true))
    expect_preload_reject("M9 preload TNEW bad source PC loop",
      mut_ins(blob0, d, tnew_i, 20, l.loop_pc, true))
    -- TDUP in loop is out of the accepted M9 slice.
    local mut_tdup = write32(blob0, d.ins_off + tnew_i * 28, 4)
    mut_tdup = fix_crc(mut_tdup)
    expect_preload_reject("M9 preload body TDUP out-of-scope", mut_tdup)
    -- Hash growth hbits=1 on TNEW.
    local mut_hbits = mut_ins(blob0, d, tnew_i, 16,
      bit.bor(2048, tnew_asize(tnew.imm)), true)
    expect_preload_reject("M9 preload TNEW hash-growth hbits", mut_hbits)
    -- Remove/forge fixed key capacity: mutate first TSETB/TGETB key to 255.
    local access_i, access_op = nil, nil
    for ii = 0, d.ni - 1 do
      if insns[ii].op == 10 or insns[ii].op == 7 then
        access_i = ii; access_op = insns[ii].op; break
      end
    end
    if access_i then
      expect_preload_reject("M9 preload out-of-capacity fixed key",
        mut_ins(blob0, d, access_i, 16, 255, true))
    else
      ck(false, "table_alloc B-key access found for key mutation")
    end
    -- Escape: return the fresh TNEW table.
    local ret_i = nil
    for ii = 0, d.ni - 1 do
      if insns[ii].op == 31 then ret_i = ii end
    end
    if ret_i and tnew.def then
      expect_preload_reject("M9 preload TNEW returned (escape)",
        mut_ins(blob0, d, ret_i, 8, tnew.def, true))
    else
      ck(false, "table_alloc RET1 instruction found for escape mutation")
    end
  end
end

-- 2. M6/M7/M8 regression canonical blobs remain v4/format 2 exact.
do
  local cases = {
    { name = "table_store_loop", n = 1000, want = 49906, loop_pc = nil,
      params = 1 },
    { name = "fallback_coercion", n = 1000, want = 500500, loop_pc = nil,
      params = 2 },
    { name = "call_helper_loop", n = 1000, want = 46686, loop_pc = 5,
      params = 1 },
  }
  for _, c in ipairs(cases) do
    local m = load_bench(c.name)
    local blob, d = dump_meta(c.name, m.fn, c.loop_pc, c.params)
    ck(blob ~= nil, c.name .. " canonical blob present")
    local g = load_bench(c.name)
    eq(xi.preload(g.fn, blob), true, c.name .. " regression preload roundtrip")
    local w, err = xi.jit.compile(g.fn)
    ck(w ~= nil, c.name .. " regression compile after preload: " .. tostring(err))
    if w then
      local a = g.make_args(c.n)
      if c.name == "fallback_coercion" then
        eq(w(a[1], a[2]), c.want, c.name .. " regression n=1000 exact checksum")
      else
        eq(w(a[1]), c.want, c.name .. " regression n=1000 exact checksum")
      end
    end
  end
end

if failures == 0 then
  print("PASS xi_m9_ir_metadata_audit checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m9_ir_metadata_audit checks=" .. checks ..
        " failures=" .. failures)
  os.exit(1)
end
