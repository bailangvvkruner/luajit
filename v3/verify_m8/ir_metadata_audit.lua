-- Verifier-only independent LXIR v4 / XIB1 format 2 metadata, pure-helper
-- sidecar, preload-provenance, and dump-payload audit for LuaJIT v3 XI-SSA M8.
-- Parses canonical blobs directly (little-endian layout from the unchanged
-- XIB1 format 2 contract), checks call_helper_loop outer GETUPVAL/CALL
-- metadata, helper pure sidecar shape, no helper payload in outer dump,
-- deterministic preload/revalidation, negative metadata mutations, and M7
-- fallback_coercion regression. Verifier-authored; not derived from W2 tests.
-- Deterministic stdout.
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
local function bc_op(ins) return bit.band(ins, 0xff) end
local function mut_ins(blob, d, ii, field_off, value, crc_fix)
  local out = write32(blob, d.ins_off + ii * 28 + field_off, value)
  if crc_fix ~= false then out = fix_crc(out) end
  return out
end

jitmod.off(ck); jitmod.off(eq); jitmod.off(read32); jitmod.off(write32)
jitmod.off(crc32); jitmod.off(fix_crc); jitmod.off(parse); jitmod.off(block)
jitmod.off(phi); jitmod.off(insn); jitmod.off(bc_op); jitmod.off(mut_ins)

-- Serialized XI op numbers (unchanged lj_xi.h enum; no M8 opcode added).
local ALLOWED_OUTER = {}
for _, op in ipairs({ 0, 1, 2, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21,
                      22, 24, 25, 27, 28, 29, 31 }) do
  ALLOWED_OUTER[op] = true
end
local ALLOWED_HELPER = {}
for _, op in ipairs({ 0, 1, 2, 11, 12, 13, 14, 15, 16, 27, 31 }) do
  ALLOWED_HELPER[op] = true
end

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
    if b.first_insn + b.ninsns > d.ni or
       b.first_phi + b.nphis > d.nph or
       b.first_pred + b.npreds > d.npr or
       b.nsucc > 2 or b.ninsns < 1 then block_ok = false end
    if b.nsucc >= 1 and b.succ0 >= d.nb then block_ok = false end
    if b.nsucc >= 2 and b.succ1 >= d.nb then block_ok = false end
    succ_sum = succ_sum + b.nsucc
    pred_sum = pred_sum + b.npreds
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

local function check_ops(label, f, d, blob, allowed, expect_ops)
  local opcounts = {}
  local ins_ok = true
  local block_ins_sum = 0
  for bi = 0, d.nb - 1 do
    local b = block(d, blob, bi)
    block_ins_sum = block_ins_sum + b.ninsns
    for k = 0, b.ninsns - 1 do
      local ii = b.first_insn + k
      local ins = insn(d, blob, ii)
      opcounts[ins.op] = (opcounts[ins.op] or 0) + 1
      local bad = ""
      if not allowed[ins.op] then ins_ok = false; bad = bad .. " op_not_allowed=" .. tostring(ins.op) end
      if ins.srcpc >= d.proto_sizebc then ins_ok = false; bad = bad .. " srcpc_ge=" .. tostring(ins.srcpc) .. "/" .. tostring(d.proto_sizebc) end
      if ins.def ~= 0xffffffff and ins.def >= d.ndefs then ins_ok = false; bad = bad .. " def_ge=" .. tostring(ins.def) .. "/" .. tostring(d.ndefs) end
      if ins.op == 25 then
        if ins.b + ins.imm > d.nop then ins_ok = false; bad = bad .. " callopargs" end
      end
      local src_bc = ju.funcbc(f, ins.srcpc)
      if not src_bc then ins_ok = false; bad = bad .. " no_srcbc" end
      if bad ~= "" then print("IR_META_BAD " .. label .. " ins=" .. ii .. bad) end
    end
  end
  eq(block_ins_sum, d.ni, label .. " blocks cover all instructions")
  ck(ins_ok, label .. " instruction metadata/op allowlist valid")
  if expect_ops then
    for op, n in pairs(expect_ops) do
      ck((opcounts[op] or 0) >= n, label .. " expected op " .. op)
    end
  end
  return opcounts
end

local function load_bench()
  local m = assert(loadfile("v3/bench/call_helper_loop.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
jitmod.off(load_bench)
local function helper_of(f)
  local name, h = debug.getupvalue(f, 1)
  return name, h
end
jitmod.off(helper_of)

-- 1. call_helper_loop outer M8 LXIR metadata + helper pure sidecar + preload.
do
  local mod = load_bench()
  local mod2 = load_bench()
  local f = mod.fn
  local dump0 = string.dump(f)
  local blob0 = assert(xi.dump(f))
  eq(xi.dump(mod2.fn), blob0, "call_helper outer dump deterministic across loads")
  local d = parse(blob0)
  local defslots = common_meta("outer", blob0, d)
  eq(d.nloops, 1, "outer exactly one natural loop")
  eq(d.numparams, 1, "outer one param")
  local p0 = string.byte(blob0, d.preq_off + 1)
  eq(p0, 1, "outer param metadata requires numeric n")
  local lheader = read32(blob0, d.loops_off)
  local llatch = read32(blob0, d.loops_off + 4)
  local loop_pc = read32(blob0, d.loops_off + 8)
  local entry_pc = read32(blob0, d.loops_off + 12)
  local lflags = read32(blob0, d.loops_off + 16)
  ck(lheader < d.nb and llatch < d.nb, "outer loop block ids valid")
  eq(entry_pc, loop_pc + 1, "outer loop entry pc = loop_pc + 1")
  eq(loop_pc, 5, "outer loop_pc bytecode BC_LOOP pc5")
  eq(entry_pc, 6, "outer loop entry pc6")
  ck(lflags ~= 0 and bit.band(lflags, 0xfffffffc) == 0,
     "outer loop flags only simple/body-CFG")
  local opcounts = check_ops("outer", f, d, blob0, ALLOWED_OUTER,
    { [24] = 1, [25] = 1 })
  eq((opcounts[3] or 0) + (opcounts[4] or 0), 0, "outer no TNEW/TDUP serialized")
  eq((opcounts[5] or 0) + (opcounts[6] or 0) + (opcounts[7] or 0), 0,
     "outer no table load serialized")
  eq((opcounts[8] or 0) + (opcounts[9] or 0) + (opcounts[10] or 0), 0,
     "outer no store serialized")
  local getu, calli = nil, nil
  for ii = 0, d.ni - 1 do
    local ins = insn(d, blob0, ii)
    if ins.op == 24 then getu = ins end
    if ins.op == 25 then calli = ins end
  end
  ck(getu ~= nil and calli ~= nil, "outer GETUPVAL and CALL instructions found")
  if getu and calli then
    eq(getu.srcpc, 6, "outer GETUPVAL srcpc=6")
    eq(bc_op(ju.funcbc(f, 6)), 45, "outer GETUPVAL source bytecode BC_UGET")
    eq(getu.imm, 0, "outer GETUPVAL upvalue index 0")
    eq(calli.srcpc, 9, "outer CALL srcpc=9")
    eq(bc_op(ju.funcbc(f, 9)), 66, "outer CALL source bytecode BC_CALL")
    eq(calli.a, getu.def, "outer CALL callee operand is GETUPVAL def")
    eq(calli.imm, 1, "outer CALL one argument")
    eq(calli.def ~= 0xffffffff, true, "outer CALL has result def")
    ck(calli.b + calli.imm <= d.nop, "outer CALL opargs range valid")
    local argdef = read32(blob0, d.opargs_off + calli.b * 4)
    ck(argdef < d.ndefs, "outer CALL argument def valid")
    local ds = defslots[calli.def]
    ck(ds ~= nil and ds.slot ~= 0xffff and ds.ns >= 1 and
       ds.slot + ds.ns <= d.framesize,
       "outer CALL result defslot maps to local slot")
  end
  -- Compile attaches helper sidecar through existing proto->xi; outer dump
  -- must not gain helper payload or change bytes.
  xi.statsreset(); xi.jit.statsreset()
  local w, werr = xi.jit.compile(f)
  ck(w ~= nil, "outer compile accepted: " .. tostring(werr))
  local js = xi.jit.stats()
  eq(js.compile_attempts, 1, "outer compile attempts=1")
  eq(js.compile_rejections, 0, "outer compile rejections=0")
  eq(string.dump(f), dump0, "outer string.dump unchanged after compile")
  eq(xi.dump(f), blob0, "outer xi.dump unchanged after helper sidecar compile")
  local hname, helper = helper_of(f)
  ck(hname == "helper" and type(helper) == "function",
     "outer helper upvalue live Lua closure")
  local hi = debug.getinfo(helper, "u")
  ck(hi ~= nil and hi.nups == 0, "helper closure has zero upvalues")
  local okh, hblob = pcall(xi.dump, helper)
  ck(okh and type(hblob) == "string", "helper proto sidecar dump available: " ..
     tostring(hblob))
  if okh and type(hblob) == "string" then
    local hd = parse(hblob)
    common_meta("helper", hblob, hd)
    eq(hd.nloops, 0, "helper straight-line no loops")
    eq(hd.nph, 0, "helper no PHIs")
    eq(hd.numparams, 1, "helper one param")
    eq(string.byte(hblob, hd.preq_off + 1), 1,
       "helper param metadata requires numeric arg")
    ck(hd.proto_sizebc == 5, "helper proto_sizebc matches 4-insn helper")
    local hop = check_ops("helper", helper, hd, hblob, ALLOWED_HELPER,
      { [13] = 1, [11] = 1, [15] = 1, [31] = 1 })
    eq((hop[28] or 0) + (hop[29] or 0), 0,
       "helper no conditional branches")
    eq((hop[25] or 0), 0, "helper no serialized CALL")
    eq((hop[24] or 0), 0, "helper no serialized GETUPVAL")
    eq((hop[3] or 0) + (hop[4] or 0) + (hop[5] or 0) + (hop[6] or 0) +
       (hop[7] or 0) + (hop[8] or 0) + (hop[9] or 0) + (hop[10] or 0), 0,
       "helper no table/alloc/store serialized ops")
    -- Deterministic helper sidecar across independent module load/compile.
    local mod3 = load_bench()
    local w3 = assert(xi.jit.compile(mod3.fn))
    ck(w3 ~= nil, "second module compile accepted")
    local _, h3 = helper_of(mod3.fn)
    local ok3, hb3 = pcall(xi.dump, h3)
    ck(ok3 and hb3 == hblob, "helper sidecar deterministic across compiles")
    -- Outer dump still has no helper payload after sidecars exist.
    eq(xi.dump(f), blob0, "outer dump still helper-payload-free")
    if w then
      local exp = { [0] = 0, [1] = 94, [2] = 182, [100] = 4707,
                    [1000] = 46686 }
      for _, n in ipairs({0, 1, 2, 100, 1000}) do
        local got = w(n)
        eq(got, mod.expected(n), "compiled outer exact n=" .. n)
        eq(got, exp[n], "compiled outer formula n=" .. n)
      end
    end
  end
  -- Preload outer blob (no helper payload) into a fresh module and revalidate
  -- live helper closure/sidecar; dump/string.dump and checksums exact.
  local g = load_bench()
  local gdump0 = string.dump(g.fn)
  eq(xi.preload(g.fn, blob0), true, "outer preload roundtrip")
  eq(xi.dump(g.fn), blob0, "preloaded outer dump canonical")
  eq(string.dump(g.fn), gdump0, "preloaded outer string.dump unchanged")
  local wg, gerr = xi.jit.compile(g.fn)
  ck(wg ~= nil, "preloaded outer compile accepted: " .. tostring(gerr))
  if wg then
    eq(wg(1000), 46686, "preloaded outer n=1000 exact checksum")
    eq(wg(0), 0, "preloaded outer n=0 exact checksum")
  end
  -- Mutated/stale/nonpure live helper after preload: clean compile rejection
  -- OR safe original-bytecode fallback with effect once/no replay; must never
  -- inline/accept an effectful helper silently.
  local g2 = load_bench()
  eq(xi.preload(g2.fn, blob0), true, "mutated-helper preload roundtrip")
  local calls = 0
  local effh = function(x)
    calls = calls + 1
    return (x * 3 + 1) % 89
  end
  local eff_pure = function(x) return (x * 3 + 1) % 89 end
  jitmod.off(eff_pure); jitmod.off(effh)
  debug.setupvalue(g2.fn, 1, effh)
  xi.jit.statsreset()
  local w2, e2 = xi.jit.compile(g2.fn)
  if w2 == nil then
    ck(type(e2) == "string" and #e2 > 0,
       "nonpure mutated helper clean compile rejection message")
    local js2 = xi.jit.stats()
    eq(js2.compile_rejections, 1, "nonpure mutated helper rejection counted")
    ck(ju.funcinfo(g2.fn).trace == 0, "nonpure mutated helper builds no trace")
    print("MUTATED_HELPER_PRELOAD\tcompile=rejected")
  else
    local before = calls
    local got = w2(5)
    local want = 0
    for i = 1, 5 do want = want + eff_pure((i * 13) % 101) end
    want = want % 1000000007
    eq(got, want, "accepted mutated-helper fallback exact result")
    eq(calls - before, 5,
       "accepted mutated-helper executes original helper exactly n times")
    print("MUTATED_HELPER_PRELOAD\tcompile=accepted_fallback_safe")
  end

  -- Negative preload provenance/metadata mutations fail closed and leave the
  -- target proto's original dump intact.
  local mut_len = fix_crc(write32(blob0, 12, read32(blob0, 12) + 1))
  local hh = load_bench()
  local okp, perr = xi.preload(hh.fn, mut_len)
  ck(okp == nil and type(perr) == "string",
     "outer payload length mutation rejected")
  local badcrc = blob0:sub(1, 48) ..
    string.char(bit.bxor(string.byte(blob0, 49), 1)) .. blob0:sub(50)
  local hc = load_bench()
  local okc, cerr = xi.preload(hc.fn, badcrc)
  ck(okc == nil and type(cerr) == "string", "outer checksum mutation rejected")
  local getu_i, call_i = nil, nil
  for ii = 0, d.ni - 1 do
    local ins = insn(d, blob0, ii)
    if ins.op == 24 then getu_i = ii end
    if ins.op == 25 then call_i = ii end
  end
  ck(getu_i ~= nil and call_i ~= nil, "negative mutation target insns found")
  if getu_i and call_i then
    local m1 = mut_ins(blob0, d, getu_i, 16, 1, true) -- upvalue index 1 OOB
    local hm1 = load_bench()
    local ok1, e1 = xi.preload(hm1.fn, m1)
    ck(ok1 == nil and type(e1) == "string",
       "outer GETUPVAL bad upvalue index rejected")
    local m2 = mut_ins(blob0, d, call_i, 20, loop_pc, true) -- CALL srcpc->loop
    local hm2 = load_bench()
    local ok2, e2b = xi.preload(hm2.fn, m2)
    ck(ok2 == nil and type(e2b) == "string",
       "outer CALL bad source PC rejected")
    local m3 = mut_ins(blob0, d, call_i, 16, 0, true) -- CALL nargs 0
    local hm3 = load_bench()
    local ok3b, e3b = xi.preload(hm3.fn, m3)
    ck(ok3b == nil and type(e3b) == "string",
       "outer CALL wrong arity metadata rejected")
  end
end

-- 2. M7 fallback_coercion regression remains canonical v4/format 2 exact.
do
  local m = assert(loadfile("v3/bench/fallback_coercion.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  local blob = assert(xi.dump(m.fn))
  local d = parse(blob)
  common_meta("fallback_coercion", blob, d)
  eq(d.nloops, 1, "fallback_coercion one loop")
  local g = assert(loadfile("v3/bench/fallback_coercion.lua"))()
  jitmod.off(g.make_args); jitmod.off(g.expected)
  eq(xi.preload(g.fn, blob), true, "fallback_coercion preload roundtrip")
  local w, err = xi.jit.compile(g.fn)
  ck(w ~= nil, "fallback_coercion compile after preload: " .. tostring(err))
  if w then
    local a = g.make_args(1000)
    eq(w(a[1], a[2]), 500500, "fallback_coercion n=1000 checksum 500500")
  end
end

xi.jit.statsreset()
if failures == 0 then
  print("PASS xi_m8_ir_metadata_audit checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m8_ir_metadata_audit checks=" .. checks ..
        " failures=" .. failures)
  os.exit(1)
end
