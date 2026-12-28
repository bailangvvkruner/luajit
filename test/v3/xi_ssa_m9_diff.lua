-- Independent verifier-authored deterministic differential / effect-safety
-- harness for LuaJIT v3 XI-SSA M9 (bounded body-local TNEW fixed-array loop
-- slice). Not derived from test/v3/xi_ssa_m9.lua or implementation helpers.
-- Pure Lua 5.1/LuaJIT syntax. Every semantic target has a separately loaded
-- JIT-disabled oracle; output is deterministic and identical under default
-- JIT and -joff (PASS line has no mode-dependent counters). Covers: #4 shape
-- metadata, accepted fixed-key variants, main gate trace/IR/snapshots/guards,
-- no-replay/GC/weak/finalizer/abort probes, negative shapes, preload/mutation
-- negatives, M8 rev-1/rev-2 effect safety, M5-M8 regression, and honest
-- rejects. Verifier-owned; lead owns final merge/push acceptance.

local xi = require("jit.xi")
local jitmod = require("jit")
local ju = require("jit.util")
local bit = require("bit")
local unpack_fn = unpack or table.unpack

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func, true) end
local jit_on = jitmod.status()

local M8_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local PROTO_ERR = "prototype has unsupported flags for M8 JIT"
local BC_LOOP, BC_ILOOP, BC_JLOOP = 85, 86, 87
local IR_LOOP, IR_PHI, IR_RENAME = 17, 19, 20
local IR_ADD, IR_AREF, IR_FLOAD, IR_SLOAD = 41, 56, 69, 71
local IR_ASTORE, IR_TNEW, IR_TDUP = 74, 81, 82
local SNAP_SENTINEL = -16777216
local ALLOWED_IR = {
  [2] = true, [17] = true, [19] = true, [20] = true, [41] = true,
  [56] = true, [68] = true, [69] = true, [71] = true, [74] = true,
  [81] = true
}
local EXPECT_OP_SEQ = {
  71, 71, 71, 81, 69, 56, 74, 41,
  56, 74, 41, 41, 41, 2, 17, 81,
  69, 56, 74, 41, 56, 74, 41, 41,
  41, 2, 19, 19, 19, 19, 19, 20
}
local EXPECT_BASE_SEQ = {
  14, 14, 14, 11, 9, 9, 14, 14,
  9, 14, 14, 14, 14, 14, 0, 11,
  9, 9, 14, 14, 9, 14, 14, 14,
  14, 14, 14, 14, 11, 14, 14, 0
}
local EXPECT_GUARD_ROWS = {
  [1] = true, [2] = true, [3] = true, [4] = true,
  [14] = true, [15] = true, [16] = true, [26] = true
}
local EXPECT_SNAP_REF = { 1, 4, 5, 9, 11, 12, 14, 15, 16, 26 }
local EXPECT_SNAP_POS = { 6, 6, 7, 9, 10, 12, 16, 6, 6, 16 }

local checks, failures, printed = 0, 0, 0
local function verify(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    if printed < 160 then
      printed = printed + 1
      print("FAIL xi_ssa_m9_diff: " .. tostring(label))
    end
  end
  return cond
end
local function eq(got, want, label)
  return verify(got == want, label .. " got=" .. tostring(got) ..
                " want=" .. tostring(want))
end
local function near(got, want, eps, label)
  return verify(type(got) == "number" and type(want) == "number" and
                math.abs(got - want) <= eps,
                label .. " got=" .. tostring(got) .. " want=" .. tostring(want))
end
local function nojit(f) if type(f) == "function" then pcall(jitmod.off, f) end end
local function reset_hotcounts()
  if not jit_on then return end
  jitmod.off(); jitmod.on()
end
local function pack(...) return { n = select("#", ...), ... } end
local function unpack_args(a, i, j)
  return unpack_fn(a, i or 1, j or a.n or #a)
end
local function norm_err(e)
  return (tostring(e):gsub("^[^:]*:%d+: ", ""))
end
local function fmt_num(v)
  if v ~= v then return "nan" end
  if v == math.huge then return "inf" end
  if v == -math.huge then return "-inf" end
  if v == 0 then return (1 / v < 0) and "-0" or "0" end
  return string.format("%.17g", v)
end
local function key_repr(k)
  local t = type(k)
  if t == "number" then return "n:" .. fmt_num(k) end
  if t == "string" then return "s:" .. k end
  if t == "boolean" then return k and "b:1" or "b:0" end
  return "x:" .. tostring(k)
end
local function val_repr(v, seen)
  local t = type(v)
  if t == "number" then return fmt_num(v) end
  if t == "string" then return string.format("%q", v) end
  if t == "boolean" or t == "nil" then return tostring(v) end
  if t == "function" then return "<function>" end
  if t ~= "table" then return "<" .. t .. ">" end
  if seen[v] then return "<cycle>" end
  seen[v] = true
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return key_repr(a) < key_repr(b) end)
  local parts = {}
  for i = 1, #keys do
    local k = keys[i]
    parts[#parts + 1] = key_repr(k) .. "=" .. val_repr(v[k], seen)
  end
  seen[v] = nil
  return "{" .. table.concat(parts, ",") .. "}"
end
local function dump_table(t) return val_repr(t, {}) end
local function call_signature(fn, args)
  local r = pack(pcall(fn, unpack_args(args)))
  if not r[1] then return "err:" .. norm_err(r[2]) end
  local parts = {}
  for i = 2, r.n do parts[#parts + 1] = val_repr(r[i], {}) end
  return "ok:" .. table.concat(parts, "|")
end
local function fresh(src, tag)
  return assert(loadstring(src, "=" .. (tag or "m9_diff")))()
end
local function oracle(src, tag)
  local f = fresh(src, tag)
  nojit(f)
  return f
end
local function bench(name)
  local m = assert(loadfile("v3/bench/" .. name .. ".lua"))()
  if m.make_args then nojit(m.make_args) end
  if m.expected then nojit(m.expected) end
  return m
end
local function call_bench(w, m, n)
  local a = m.make_args(n)
  return w(a[1], a[2])
end
local function m2_snap()
  local s = xi.stats()
  return {
    compiled = s.compiled or 0, rejected = s.rejected or 0,
    fallbacks = s.fallbacks or 0, midfallbacks = s.midfallbacks or 0,
    deopts = s.deopts or 0, executed = s.executed or 0,
    xi_insns = s.xi_insns or 0, reused = s.reused or 0,
  }
end
local function m2_delta(a, b)
  local d = {}
  for k, v in pairs(a) do d[k] = v - (b[k] or 0) end
  return d
end
local function jit_snap()
  local s = xi.jit.stats()
  return {
    compile_attempts = s.compile_attempts or 0,
    compile_rejections = s.compile_rejections or 0,
    trace_built = s.trace_built or 0,
    trace_aborts = s.trace_aborts or 0,
  }
end
local function jit_delta(a, b)
  local d = {}
  for k, v in pairs(a) do d[k] = v - (b[k] or 0) end
  return d
end
local function bc_list(fn)
  local fi = ju.funcinfo(fn)
  local n = fi.bytecodes or 0
  local out = {}
  for pc = 0, n - 1 do out[pc + 1] = ju.funcbc(fn, pc) end
  return out
end
local function bc_op(ins) return ins and bit.band(ins, 0xff) or -1 end
local function bc_changed(fn, orig)
  local after = bc_list(fn)
  local changed = {}
  if #after ~= #orig then return changed, #orig, #after end
  for i = 1, #orig do
    if after[i] ~= orig[i] then changed[#changed + 1] = i - 1 end
  end
  return changed
end
local function has_lifted_loop(fn)
  local b = bc_list(fn)
  local n = 0
  for i = 1, #b do
    local op = bc_op(b[i])
    if op == BC_ILOOP or op == BC_JLOOP then n = n + 1 end
  end
  return n
end

-- LXIR v4 / XIB1 format 2 canonical blob accessors (unchanged contract).
local function rd32(s, o)
  local a, b, c, d = string.byte(s, o + 1, o + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end
local function wr32(s, o, v)
  v = v % 4294967296
  local b = {}
  for i = 0, 3 do b[i + 1] = string.char(bit.band(bit.rshift(v, i * 8), 0xff)) end
  return s:sub(1, o) .. table.concat(b) .. s:sub(o + 5)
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
local function fix_crc(blob) return wr32(blob, 16, crc32(blob:sub(49))) end
local function parse_blob(blob)
  local d = {
    magic = rd32(blob, 0), format = rd32(blob, 4), version = rd32(blob, 8),
    payload_len = rd32(blob, 12), checksum = rd32(blob, 16),
    proto_sizebc = rd32(blob, 20), proto_sizekgc = rd32(blob, 24),
    numparams = rd32(blob, 28), framesize = rd32(blob, 32), flags = rd32(blob, 36)
  }
  local o = 48
  local function u() local v = rd32(blob, o); o = o + 4; return v end
  d.entry, d.nb, d.ni, d.nph, d.npha = u(), u(), u(), u(), u()
  d.npr, d.nc, d.ndefs, d.nop, d.nds, d.nloops =
    u(), u(), u(), u(), u(), u()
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
local function blob_block(blob, d, bi)
  local o = d.blocks_off + bi * 44
  local names = { "first_insn", "ninsns", "first_phi", "nphis",
                  "first_pred", "npreds", "succ0", "succ1",
                  "succ_pred0", "succ_pred1", "nsucc" }
  local b = {}
  for i = 1, #names do b[names[i]] = rd32(blob, o); o = o + 4 end
  return b
end
local function blob_insn(blob, d, ii)
  local o = d.ins_off + ii * 28
  return { op = rd32(blob, o), def = rd32(blob, o + 4),
           a = rd32(blob, o + 8), b = rd32(blob, o + 12),
           imm = rd32(blob, o + 16), srcpc = rd32(blob, o + 20),
           line = rd32(blob, o + 24) }
end
local function blob_phi(blob, d, pi)
  local o = d.phi_off + pi * 16
  return { def = rd32(blob, o), arg_first = rd32(blob, o + 4),
           nargs = rd32(blob, o + 8), slot = rd32(blob, o + 12) }
end
local function blob_loop(blob, d, li)
  local o = d.loops_off + li * 20
  return { header = rd32(blob, o), latch = rd32(blob, o + 4),
           loop_pc = rd32(blob, o + 8), entry_pc = rd32(blob, o + 12),
           flags = rd32(blob, o + 16) }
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
  elseif exp == 2047 then return nil end
  return sign * (1 + mant / 4503599627370496) * 2 ^ (exp - 1023)
end
local function mut_ins(blob, d, ii, foff, val, nofix)
  local o = wr32(blob, d.ins_off + ii * 28 + foff, val)
  if not nofix then o = fix_crc(o) end
  return o
end
local function parse_gate_file(path)
  local g = {}
  local fh = assert(io.open(path, "r"))
  for line in fh:lines() do
    line = line:gsub("%s*#.*$", "")
    local k, v = line:match("^%s*([A-Za-z0-9_]+)%s*=%s*([^%s]+)%s*$")
    if k then g[k] = v end
  end
  fh:close()
  return g
end

local function expect_preload_reject(label, mut_blob)
  local g = bench("table_alloc_loop")
  local f = g.fn
  local gd0, sb0 = string.dump(f), xi.dump(f)
  local okp, res, perr = pcall(xi.preload, f, mut_blob)
  verify(okp == true, label .. " preload call completed ok=" .. tostring(okp))
  verify(res == nil, label .. " preload rejected nil return got=" .. tostring(res))
  verify(type(perr) == "string" and #perr > 0,
         label .. " preload error string got=" .. tostring(perr))
  eq(string.dump(f), gd0, label .. " rejected preload string.dump unchanged")
  eq(xi.dump(f), sb0, label .. " rejected preload xi.dump unchanged")
  eq(ju.funcinfo(f).trace, 0, label .. " rejected preload leaves no trace")
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local w, err = xi.jit.compile(f)
  verify(w ~= nil and err == nil,
         label .. " unchanged baseline compiles after reject err=" .. tostring(err))
  local js = jit_snap()
  eq(js.compile_attempts, 1, label .. " baseline compile attempts=1")
  eq(js.compile_rejections, 0, label .. " baseline compile rejections=0")
  if w then
    eq(call_bench(w, g, 1000), 1501500, label .. " baseline checksum exact")
  end
end

local function expect_jit_reject(label, f, matcher)
  local d0, b0 = string.dump(f), xi.dump(f)
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local okc, a, b = pcall(xi.jit.compile, f)
  local w, err
  if okc then w, err = a, b else w, err = nil, a end
  verify(okc and w == nil, label .. " jit.compile rejected cleanly ok=" ..
         tostring(okc) .. " err=" .. tostring(err))
  verify(type(err) == "string" and #err > 0,
         label .. " rejection error present got=" .. tostring(err))
  if matcher then
    verify(matcher(err), label .. " exact rejection message got=" .. tostring(err))
  end
  local js = jit_snap()
  eq(js.compile_attempts, 1, label .. " compile attempts=1")
  eq(js.compile_rejections, 1, label .. " compile rejections=1")
  eq(js.trace_built, 0, label .. " no trace built on reject")
  eq(js.trace_aborts, 0, label .. " no trace abort on reject")
  eq(ju.funcinfo(f).trace, 0, label .. " no trace attached on reject")
  eq(string.dump(f), d0, label .. " string.dump unchanged on reject")
  if b0 ~= nil then eq(xi.dump(f), b0, label .. " blob unchanged on reject")
  else verify(xi.dump(f) == nil, label .. " blob stays nil on reject") end
  return err
end

local function snapshots(trace, ti)
  local out = {}
  for sn = 0, ti.nexit - 1 do
    local s, pos = ju.tracesnap(trace, sn, true)
    out[#out + 1] = {
      sn = sn, ref = (type(s) == "table") and s[0] or nil,
      nslots = (type(s) == "table") and s[1] or nil,
      pos = pos, entries = s
    }
  end
  return out
end
local function snap_entries_valid(s)
  if type(s.entries) ~= "table" or type(s.nslots) ~= "number" or
     s.nslots <= 0 then return false end
  local n = 0
  for k = 2, 200 do
    local e = s.entries[k]
    if type(e) ~= "number" then return false end
    if e == SNAP_SENTINEL then return true end
    n = n + 1
  end
  return false
end
local function snap_has_ir(s, iridx)
  if type(s.entries) ~= "table" or type(iridx) ~= "number" then return false end
  local want = bit.band(iridx + 0x8000, 0xffff)
  for k = 2, 200 do
    local e = s.entries[k]
    if type(e) ~= "number" then return false end
    if e == SNAP_SENTINEL then return false end
    if bit.band(e, 0xffff) == want then return true end
  end
  return false
end

local function audit_main_trace(label, f, trace, ti, orig)
  -- Independent expected values measured from the frozen official trace;
  -- verifier trace_audit.lua separately cross-checks gate_values.txt.
  eq(ti.linktype, "loop", label .. " trace linktype loop")
  eq(ti.link, trace, label .. " trace self link")
  eq(ti.nins, 32, label .. " trace nins=32")
  eq(ti.nk, 12, label .. " trace nk=12")
  eq(ti.nexit, 10, label .. " trace nexit=10")
  local mc = ju.tracemc(trace)
  eq(type(mc), "string", label .. " tracemc string")
  if type(mc) == "string" then eq(#mc, 410, label .. " mcode bytes=410") end

  local ir, nbad, nforbid = {}, 0, 0
  local counts = {}
  for i = 1, ti.nins do
    local m, ot, op1, op2, prev = ju.traceir(trace, i)
    if type(m) ~= "number" then nbad = nbad + 1 else
      local op = math.floor(ot / 256)
      local typ = ot % 256
      ir[i] = { m = m, op = op, typ = typ, base = bit.band(typ, 0x1f),
                guard = bit.band(typ, 0x80) ~= 0,
                op1 = op1, op2 = op2, prev = prev }
      counts[op] = (counts[op] or 0) + 1
      if not ALLOWED_IR[op] then
        nforbid = nforbid + 1
        print("BAD_IR " .. label .. " row=" .. i .. " op=" .. tostring(op))
      end
      if op == IR_TDUP or (op >= 88 and op <= 100) then
        nforbid = nforbid + 1
      end
    end
  end
  eq(nbad, 0, label .. " all traceir rows numeric")
  eq(nforbid, 0, label .. " no forbidden IR op in accepted trace")
  for i = 1, #EXPECT_OP_SEQ do
    eq(ir[i] and ir[i].op, EXPECT_OP_SEQ[i], label .. " exact op row=" .. i)
    eq(ir[i] and ir[i].base, EXPECT_BASE_SEQ[i], label .. " exact base row=" .. i)
  end
  for i = 1, ti.nins do
    eq(ir[i] and ir[i].guard, EXPECT_GUARD_ROWS[i] == true,
       label .. " exact guard role row=" .. i)
  end
  eq(counts[IR_TNEW] or 0, 2, label .. " IR_TNEW count=2")
  eq(counts[IR_AREF] or 0, 4, label .. " IR_AREF count=4")
  eq(counts[IR_FLOAD] or 0, 2, label .. " IR_FLOAD count=2")
  eq(counts[IR_ASTORE] or 0, 4, label .. " IR_ASTORE count=4")
  eq(counts[66] or 0, 0, label .. " IR_ALOAD count=0")
  eq(counts[IR_LOOP] or 0, 1, label .. " IR_LOOP count=1")
  eq(counts[IR_PHI] or 0, 5, label .. " IR_PHI count=5")
  eq(counts[IR_SLOAD] or 0, 3, label .. " IR_SLOAD count=3")
  eq(counts[IR_ADD] or 0, 8, label .. " IR_ADD count=8")
  eq(counts[IR_RENAME] or 0, 1, label .. " IR_RENAME count=1")
  eq(ir[4].op, IR_TNEW, label .. " first TNEW row4")
  eq(ir[4].op1, 3, label .. " first TNEW asize3")
  eq(ir[4].op2, 0, label .. " first TNEW hbits0")
  verify(ir[4].guard, label .. " first TNEW guarded")
  eq(ir[16].op, IR_TNEW, label .. " second TNEW row16")
  eq(ir[16].op1, 3, label .. " second TNEW asize3")
  eq(ir[16].op2, 0, label .. " second TNEW hbits0")
  verify(ir[16].guard, label .. " second TNEW guarded")
  eq(ir[5].op, IR_FLOAD, label .. " FLOAD row5 op")
  eq(ir[5].base, 9, label .. " FLOAD row5 PGC base")
  eq(ir[5].op1, 4, label .. " FLOAD row5 from TNEW4")
  eq(ir[5].op2, 6, label .. " FLOAD row5 tab-array field")
  verify(not ir[5].guard, label .. " FLOAD row5 unguarded")
  eq(ir[17].op, IR_FLOAD, label .. " FLOAD row17 op")
  eq(ir[17].op1, 16, label .. " FLOAD row17 from TNEW16")
  eq(ir[17].op2, 6, label .. " FLOAD row17 tab-array field")
  verify(not ir[17].guard, label .. " FLOAD row17 unguarded")
  for _, row in ipairs({{6,5,-8}, {9,5,-12}, {18,17,-8}, {21,17,-12}}) do
    local r = ir[row[1]]
    eq(r.op, IR_AREF, label .. " AREF row" .. row[1] .. " op")
    eq(r.base, 9, label .. " AREF row" .. row[1] .. " base")
    eq(r.op1, row[2], label .. " AREF row" .. row[1] .. " arr")
    eq(r.op2, row[3], label .. " AREF row" .. row[1] .. " offset")
  end
  for _, row in ipairs({{7,6}, {10,9}, {19,18}, {22,21}}) do
    local r = ir[row[1]]
    eq(r.op, IR_ASTORE, label .. " ASTORE row" .. row[1] .. " op")
    eq(r.op1, row[2], label .. " ASTORE row" .. row[1] .. " aref")
  end
  eq(ir[29].op, IR_PHI, label .. " loop table PHI at row29")
  eq(ir[29].base, 11, label .. " loop table PHI base table")
  eq(ir[29].op1, 4, label .. " loop table PHI merges first TNEW")
  eq(ir[29].op2, 16, label .. " loop table PHI merges second TNEW")

  local snaps = snapshots(trace, ti)
  eq(#snaps, 10, label .. " snapshot count=10")
  local pos_count = {}
  for i, s in ipairs(snaps) do
    verify(type(s.ref) == "number" and type(s.pos) == "number",
           label .. " snapshot metadata numeric sn=" .. (i - 1))
    verify(type(s.pos) == "number" and s.pos >= 0 and s.pos < #orig,
           label .. " snapshot pos real bytecode sn=" .. (i - 1))
    verify(snap_entries_valid(s), label .. " snapshot entries sentinel sn=" ..
           (i - 1))
    eq(s.ref, EXPECT_SNAP_REF[i], label .. " snapshot ref exact sn=" .. (i - 1))
    eq(s.pos, EXPECT_SNAP_POS[i], label .. " snapshot PC exact sn=" .. (i - 1))
    if type(s.pos) == "number" then
      pos_count[s.pos] = (pos_count[s.pos] or 0) + 1
    end
  end
  eq(pos_count[5], nil, label .. " no snapshot at patched loop PC5")
  eq(pos_count[6], 4, label .. " snapshot PC6 count=4")
  eq(pos_count[7], 1, label .. " snapshot PC7 count=1")
  eq(pos_count[9], 1, label .. " snapshot PC9 count=1")
  eq(pos_count[10], 1, label .. " snapshot PC10 count=1")
  eq(pos_count[12], 1, label .. " snapshot PC12 count=1")
  eq(pos_count[16], 2, label .. " snapshot PC16 count=2")
  -- Official guard-before-effect/loop-stop roles and fresh-table slot map.
  verify(not snap_has_ir(snaps[2], 4),
         label .. " first TNEW guard snapshot precedes own allocation")
  verify(not snap_has_ir(snaps[9], 16),
         label .. " second TNEW guard snapshot precedes own allocation")
  for i = 3, 6 do
    verify(snap_has_ir(snaps[i], 4) or snap_has_ir(snaps[i], 16),
           label .. " post-TNEW snapshot captures fresh table sn=" .. (i - 1))
  end
  verify(snap_has_ir(snaps[7], 4), label .. " exit PC16 snapshot captures TNEW4")
  verify(snap_has_ir(snaps[8], 4),
         label .. " loop-stop snapshot retains pre-roll TNEW4")
  verify(snap_has_ir(snaps[10], 16),
         label .. " post-effect guard snapshot captures body TNEW16")
  local post_total, post_fresh = 0, 0
  for _, s in ipairs(snaps) do
    if type(s.pos) == "number" and s.pos > 6 then
      post_total = post_total + 1
      if snap_has_ir(s, 4) or snap_has_ir(s, 16) then
        post_fresh = post_fresh + 1
      end
    end
  end
  eq(post_total, 6, label .. " six post-allocation snapshots")
  eq(post_fresh, 6, label .. " all post-allocation snapshots capture fresh TNEW")
  -- Exact official post-effect guard exits: rows 14 and 26 are governed by a
  -- strictly later source PC snapshot carrying the latest fresh table.
  verify(ir[14].guard and ir[14].op ~= 81 and ir[14].op ~= 17,
         label .. " guard row14 is post-effect exit")
  verify(ir[26].guard and ir[26].op ~= 81 and ir[26].op ~= 17,
         label .. " guard row26 is post-effect exit")
  verify(snaps[7].pos > 12 and snap_has_ir(snaps[7], 4),
         label .. " guard row14 snapshot advances PC and captures fresh table")
  verify(snaps[10].pos > 12 and snap_has_ir(snaps[10], 16),
         label .. " guard row26 snapshot advances PC and captures fresh table")
  eq(ir[15].op, IR_LOOP, label .. " loop-stop row15 op")
  eq(ir[15].guard, true, label .. " loop-stop row15 guarded")
  -- Exactly one bytecode patch at PC5 BC_LOOP -> BC_JLOOP; no other lift.
  local changed = bc_changed(f, orig)
  eq(#changed, 1, label .. " exactly one bytecode patch")
  if #changed == 1 then
    eq(changed[1], 5, label .. " patch PC=5")
    eq(bc_op(orig[6]), BC_LOOP, label .. " old opcode BC_LOOP")
    eq(bc_op(ju.funcbc(f, 5)), BC_JLOOP, label .. " new opcode BC_JLOOP")
  end
  local b = bc_list(f)
  for i = 1, #b do
    local op = bc_op(b[i])
    if (i - 1) ~= 5 then
      verify(op ~= BC_ILOOP and op ~= BC_JLOOP,
             label .. " no ILOOP/JLOOP outside PC5 at PC" .. (i - 1))
    end
  end
end

local function compile_warm(label, mod)
  local f = mod.fn
  local orig = bc_list(f)
  local dump0, blob0 = string.dump(f), xi.dump(f)
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local c0 = ju.stats().compiled
  local okc, w, err = pcall(xi.jit.compile, f)
  verify(okc and w ~= nil and err == nil,
         label .. " jit.compile accepted err=" .. tostring(err))
  local js0 = jit_snap()
  eq(js0.compile_attempts, 1, label .. " compile attempts=1")
  eq(js0.compile_rejections, 0, label .. " compile rejections=0")
  eq(js0.trace_built, 0, label .. " compile builds no trace")
  eq(js0.trace_aborts, 0, label .. " compile no abort")
  eq(string.dump(f), dump0, label .. " compile string.dump stable")
  eq(xi.dump(f), blob0, label .. " compile blob stable")
  local tr, ti, warm_ok, trig = 0, nil, true, 0
  if jit_on and w then
    reset_hotcounts()
    while trig < 4096 and ju.funcinfo(f).trace == 0 do
      local n = 5
      local a = mod.make_args(n)
      local got = w(a[1], a[2])
      local want = mod.expected and mod.expected(n)
      if want ~= nil and got ~= want then warm_ok = false break end
      trig = trig + 1
    end
    tr = ju.funcinfo(f).trace
    verify(warm_ok, label .. " warm result exact")
    verify(tr ~= 0, label .. " root trace attached")
    local js1 = jit_snap()
    eq(js1.trace_built, 1, label .. " one XI trace built")
    eq(js1.trace_aborts, 0, label .. " zero XI trace abort")
    eq(js1.compile_attempts, 1, label .. " attempts stable after warm")
    eq(js1.compile_rejections, 0, label .. " rejections stable after warm")
    eq(ju.stats().compiled, c0 + 1, label .. " exactly one compiled trace")
    eq(ju.stats().aborted, 0, label .. " default aborted=0 after warm")
    eq(ju.stats().blacklisted, 0, label .. " default blacklisted=0 after warm")
    eq(ju.stats().penalties, 0, label .. " default penalties=0 after warm")
    if tr ~= 0 then ti = ju.traceinfo(tr) end
    verify(type(ti) == "table", label .. " traceinfo available")
    eq(string.dump(f), dump0, label .. " string.dump stable after trace")
    eq(xi.dump(f), blob0, label .. " blob stable after trace")
  end
  return f, w, tr, ti, orig, dump0, blob0, c0
end

-- 1. Baseline canonical #4 metadata and M2 zero-fallback gate.
do
  local m = bench("table_alloc_loop")
  local f = m.fn
  local dump0 = string.dump(f)
  local blob0 = assert(xi.dump(f))
  eq(#blob0, 1381, "baseline canonical blob length 1381")
  eq(xi.dump(bench("table_alloc_loop").fn), blob0,
     "baseline blob deterministic across fresh loads")
  eq(string.dump(bench("table_alloc_loop").fn), dump0,
     "baseline string.dump deterministic across fresh loads")
  local d = parse_blob(blob0)
  eq(d.magic, 0x31424958, "baseline magic XIB1")
  eq(d.format, 2, "baseline format 2")
  eq(d.version, 4, "baseline LXIR version 4")
  eq(d.flags, 0, "baseline flags 0")
  eq(d.payload_len, #blob0 - 48, "baseline payload length")
  eq(d.end_off, #blob0, "baseline layout exact end")
  eq(d.checksum, crc32(blob0:sub(49)), "baseline CRC exact")
  eq(d.nb, 5, "baseline blocks=5")
  eq(d.ni, 23, "baseline insns=23")
  eq(d.nph, 5, "baseline phis=5")
  eq(d.ndefs, 21, "baseline defs=21")
  eq(d.nc, 6, "baseline consts=6")
  eq(d.nloops, 1, "baseline one loop")
  eq(d.numparams, 1, "baseline one param")
  local tnew, ntnew, ntd, ntsetb, ntgetb, ntsetv, ntgetv = nil, 0, 0, 0, 0, 0, 0
  local access_pcs = {}
  for ii = 0, d.ni - 1 do
    local ins = blob_insn(blob0, d, ii)
    if ins.op == 3 then tnew = ins; ntnew = ntnew + 1
    elseif ins.op == 4 then ntd = ntd + 1
    elseif ins.op == 10 then ntsetb = ntsetb + 1; access_pcs[#access_pcs + 1] = ins.srcpc
    elseif ins.op == 7 then ntgetb = ntgetb + 1; access_pcs[#access_pcs + 1] = ins.srcpc
    elseif ins.op == 8 then ntsetv = ntsetv + 1
    elseif ins.op == 5 then ntgetv = ntgetv + 1
    elseif ins.op >= 24 and ins.op <= 26 then
      verify(false, "baseline has no call/upvalue/TSETM op=" .. ins.op)
    end
  end
  eq(ntnew, 1, "baseline exactly one TNEW")
  eq(ntd, 0, "baseline no TDUP")
  eq(ntsetv + ntgetv, 0, "baseline no V-key accesses")
  eq(ntsetb, 2, "baseline two TSETB stores")
  eq(ntgetb, 2, "baseline two TGETB reads")
  eq(#access_pcs, 4, "baseline four raw accesses")
  if tnew then
    eq(tnew.srcpc, 6, "baseline TNEW PC6")
    eq(tnew.def, 12, "baseline TNEW def12")
    eq(tnew.imm, 3, "baseline TNEW raw imm3 asize3 hbits0")
  end
  local l = blob_loop(blob0, d, 0)
  eq(l.header, 2, "baseline loop header2")
  eq(l.latch, 4, "baseline loop latch4")
  eq(l.loop_pc, 5, "baseline loop_pc5")
  eq(l.entry_pc, 6, "baseline entry_pc6")
  eq(l.flags, 1, "baseline loop flags simple")
  eq(blob_block(blob0, d, 4).ninsns, 12, "baseline latch block has 12 insns")
  -- Exact dead header TNEW PHI tolerated by M9 precheck.
  local p2 = blob_phi(blob0, d, 2)
  eq(p2.slot, 3, "baseline dead TNEW PHI slot3")
  eq(p2.nargs, 2, "baseline dead TNEW PHI nargs2")
  eq(rd32(blob0, d.phiargs_off + (p2.arg_first + 1) * 4), 12,
     "baseline dead TNEW PHI latch arg TNEW def12")

  -- M2 unchanged table_alloc_loop gate: zero fallback/mid/deopt, executed=1.
  for _, pt in ipairs({{0, 0}, {1, 3}, {2, 9}, {100, 15150},
                       {101, 15453}, {102, 15759}, {1000, 1501500}}) do
    local mm = bench("table_alloc_loop")
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local mw, me = xi.compile(mm.fn)
    verify(mw ~= nil and me == nil, "M2 table_alloc compile n=" .. pt[1] ..
           " err=" .. tostring(me))
    if mw then
      eq(call_bench(mw, mm, pt[1]), pt[2], "M2 table_alloc exact n=" .. pt[1])
      local s = m2_snap()
      eq(s.compiled, 1, "M2 compiled=1 n=" .. pt[1])
      eq(s.rejected, 0, "M2 rejected=0 n=" .. pt[1])
      eq(s.fallbacks, 0, "M2 fallbacks=0 n=" .. pt[1])
      eq(s.midfallbacks, 0, "M2 midfallbacks=0 n=" .. pt[1])
      eq(s.deopts, 0, "M2 deopts=0 n=" .. pt[1])
      eq(s.executed, 1, "M2 executed=1 n=" .. pt[1])
      if pt[1] == 1000 then eq(s.xi_insns, 19016, "M2 xi_insns=19016") end
      eq(ju.funcinfo(mm.fn).trace, 0, "M2 wrapper no trace n=" .. pt[1])
    end
  end
  do
    local mm = bench("table_alloc_loop")
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local mw = assert(xi.compile(mm.fn))
    eq(call_bench(mw, mm, 200000), 299580, "M2 table_alloc n=200000 checksum")
    local s = m2_snap()
    eq(s.fallbacks, 0, "M2 n=200000 fallbacks=0")
    eq(s.midfallbacks, 0, "M2 n=200000 midfallbacks=0")
    eq(s.deopts, 0, "M2 n=200000 deopts=0")
    eq(s.executed, 1, "M2 n=200000 executed=1")
    eq(s.xi_insns, 3800016, "M2 n=200000 xi_insns=3800016")
  end
end

-- 2. Preload positive roundtrip and malformed/mutated blob negatives.
do
  local m = bench("table_alloc_loop")
  local blob0, dump0 = assert(xi.dump(m.fn)), string.dump(m.fn)
  local d = parse_blob(blob0)
  local g = bench("table_alloc_loop")
  local gd0, gb0 = string.dump(g.fn), xi.dump(g.fn)
  local okp, pres, perr = pcall(xi.preload, g.fn, blob0)
  verify(okp and pres == true and perr == nil,
         "positive preload roundtrip result=" .. tostring(pres) ..
         " err=" .. tostring(perr))
  eq(xi.dump(g.fn), blob0, "positive preload canonical blob exact")
  eq(string.dump(g.fn), gd0, "positive preload string.dump unchanged")
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local gw, gerr = xi.jit.compile(g.fn)
  verify(gw ~= nil and gerr == nil,
         "positive preload compile accepted err=" .. tostring(gerr))
  local js = jit_snap()
  eq(js.compile_attempts, 1, "positive preload compile attempts=1")
  eq(js.compile_rejections, 0, "positive preload compile rejections=0")
  eq(xi.dump(g.fn), gb0, "positive preload blob stable after compile")
  eq(string.dump(g.fn), gd0, "positive preload string.dump stable after compile")

  local tnew_i, access_i, ret_i = nil, nil, nil
  for ii = 0, d.ni - 1 do
    local ins = blob_insn(blob0, d, ii)
    if ins.op == 3 then tnew_i = ii end
    if (ins.op == 10 or ins.op == 7) and not access_i then access_i = ii end
    if ins.op == 31 then ret_i = ii end
  end
  verify(tnew_i ~= nil, "mutation baseline TNEW found")
  verify(access_i ~= nil, "mutation baseline access found")
  verify(ret_i ~= nil, "mutation baseline RET1 found")
  local tnew = blob_insn(blob0, d, tnew_i)
  expect_preload_reject("preload payload length mutation",
    fix_crc(wr32(blob0, 12, d.payload_len + 1)))
  expect_preload_reject("preload CRC mutation",
    blob0:sub(1, 48) ..
    string.char(bit.bxor(string.byte(blob0, 49), 1)) .. blob0:sub(50))
  if tnew_i and access_i and ret_i and tnew then
    expect_preload_reject("preload TNEW bad size encoding",
      mut_ins(blob0, d, tnew_i, 16, 0xffffffff))
    expect_preload_reject("preload TNEW source PC loop",
      mut_ins(blob0, d, tnew_i, 20, blob_loop(blob0, d, 0).loop_pc))
    expect_preload_reject("preload TNEW hbits=1 hash growth",
      mut_ins(blob0, d, tnew_i, 16, bit.bor(2048, 3)))
    expect_preload_reject("preload out-of-capacity fixed key",
      mut_ins(blob0, d, access_i, 16, 255))
    expect_preload_reject("preload TNEW returned escape",
      mut_ins(blob0, d, ret_i, 8, tnew.def))
    expect_preload_reject("preload body TDUP out-of-scope",
      fix_crc(wr32(blob0, d.ins_off + tnew_i * 28, 4)))
  end
end

-- 3. Accepted fixed-array shape variants and seeded differential properties.
do
  local variants = {
    { name = "three_reorder",
      body = "local t={i,i*2,i*3}; acc=acc+t[3]+t[1]+t[2]",
      n = 100, want = 30300 },
    { name = "same_key_rewrite",
      body = "local t={i}; t[1]=i*2; acc=acc+t[1]",
      n = 100, want = 10100 },
    { name = "constant_v_keys",
      body = "local t={i,i*2}; local k=1; local j=2; t[k]=i*3; acc=acc+t[k]+t[j]",
      n = 100, want = 25250 },
    { name = "single_slot",
      body = "local t={i}; acc=acc+t[1]",
      n = 100, want = 5050 },
  }
  for _, v in ipairs(variants) do
    local src = "return function(n)\nlocal i=1\nlocal acc=0\n" ..
      "while i<=n do\n" .. v.body .. "\ni=i+1\nend\n" ..
      "return acc % 1000000007\nend"
    local f = fresh(src, "m9_var_" .. v.name)
    local o = oracle(src, "m9_var_o_" .. v.name)
    local blob = assert(xi.dump(f))
    local d = parse_blob(blob)
    local ntnew, ntd = 0, 0
    for ii = 0, d.ni - 1 do
      local ins = blob_insn(blob, d, ii)
      if ins.op == 3 then ntnew = ntnew + 1 end
      if ins.op == 4 then ntd = ntd + 1 end
    end
    eq(ntnew, 1, v.name .. " one TNEW")
    eq(ntd, 0, v.name .. " no TDUP")
    local want = o(v.n)
    eq(want, v.want, v.name .. " oracle checksum exact")
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local mw, me = xi.compile(fresh(src, "m9_var_m2_" .. v.name))
    verify(mw ~= nil and me == nil, v.name .. " M2 compile err=" .. tostring(me))
    if mw then
      eq(mw(v.n), want, v.name .. " M2 checksum exact")
      local s = m2_snap()
      eq(s.fallbacks, 0, v.name .. " M2 fallback=0")
      eq(s.midfallbacks, 0, v.name .. " M2 midfallback=0")
      eq(s.deopts, 0, v.name .. " M2 deopt=0")
      eq(s.executed, 1, v.name .. " M2 executed=1")
    end
    local jf = fresh(src, "m9_var_j_" .. v.name)
    local orig, dump0, blob0 = bc_list(jf), string.dump(jf), xi.dump(jf)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local c0 = ju.stats().compiled
    local jw, je = xi.jit.compile(jf)
    verify(jw ~= nil and je == nil, v.name .. " JIT compile err=" .. tostring(je))
    if jw then
      if jit_on then
        reset_hotcounts()
        local trig = 0
        while trig < 4096 and ju.funcinfo(jf).trace == 0 do
          jw(5); trig = trig + 1
        end
        verify(ju.funcinfo(jf).trace ~= 0, v.name .. " trace attached")
        local jsn = jit_snap()
        eq(jsn.trace_built, 1, v.name .. " trace_built=1")
        eq(jsn.trace_aborts, 0, v.name .. " trace_aborts=0")
        eq(ju.stats().compiled, c0 + 1, v.name .. " one compiled trace")
        eq(ju.stats().aborted, 0, v.name .. " default aborted=0")
        eq(ju.stats().blacklisted, 0, v.name .. " default blacklisted=0")
        eq(jw(v.n), want, v.name .. " JIT checksum exact")
      else
        eq(jw(v.n), want, v.name .. " joff checksum exact")
        eq(jit_snap().trace_built, 0, v.name .. " joff no trace built")
        eq(ju.funcinfo(jf).trace, 0, v.name .. " joff no trace attached")
        eq(ju.stats().compiled, c0, v.name .. " joff no compiled trace")
      end
      eq(string.dump(jf), dump0, v.name .. " dump stable")
      eq(xi.dump(jf), blob0, v.name .. " blob stable")
      eq(#bc_changed(jf, orig), jit_on and 1 or 0,
         v.name .. " bytecode patch count")
    end
  end

  -- Seeded deterministic property generation (no PRNG state).
  for seed = 1, 4 do
    local nf = 2 + (seed % 3)
    local parts, reads = {}, {}
    for k = 1, nf do
      parts[#parts + 1] = string.format("i*%d+%d", seed + k, k)
    end
    for k = 1, nf do reads[#reads + 1] = "t[" .. k .. "]" end
    local rewrite = ""
    if seed % 2 == 1 then
      rewrite = string.format("t[2]=i*%d; ", seed + 11)
    else
      rewrite = "local k=2; t[k]=i*17; "
    end
    local src = "return function(n)\nlocal i=1 local acc=0\n" ..
      "while i<=n do\n local t={" .. table.concat(parts, ",") .. "}\n " ..
      rewrite .. "acc=acc+" .. table.concat(reads, "+") .. "\n i=i+1\nend\n" ..
      "return acc % 1000000007\nend"
    local of = oracle(src, "m9_prop_o_" .. seed)
    local w17, w100 = of(17), of(100)
    local mf = fresh(src, "m9_prop_m2_" .. seed)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local mw, me = xi.compile(mf)
    verify(mw ~= nil and me == nil, "prop seed=" .. seed .. " M2 compile")
    if mw then
      eq(mw(17), w17, "prop seed=" .. seed .. " M2 n=17 exact")
      xi.statsreset()
      eq(mw(100), w100, "prop seed=" .. seed .. " M2 n=100 exact")
      local s = m2_snap()
      eq(s.fallbacks, 0, "prop seed=" .. seed .. " M2 fallback=0")
      eq(s.midfallbacks, 0, "prop seed=" .. seed .. " M2 midfallback=0")
      eq(s.deopts, 0, "prop seed=" .. seed .. " M2 deopt=0")
      eq(s.executed, 1, "prop seed=" .. seed .. " M2 executed=1")
    end
    local jf = fresh(src, "m9_prop_j_" .. seed)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local jw, je = xi.jit.compile(jf)
    verify(jw ~= nil and je == nil, "prop seed=" .. seed .. " JIT compile err=" ..
           tostring(je))
    if jw then
      if jit_on then
        reset_hotcounts()
        local trig = 0
        while trig < 4096 and ju.funcinfo(jf).trace == 0 do
          jw(5); trig = trig + 1
        end
        verify(ju.funcinfo(jf).trace ~= 0, "prop seed=" .. seed .. " trace")
        eq(jw(17), w17, "prop seed=" .. seed .. " JIT n=17 exact")
        eq(jw(100), w100, "prop seed=" .. seed .. " JIT n=100 exact")
        local jsn = jit_snap()
        eq(jsn.trace_built, 1, "prop seed=" .. seed .. " trace_built=1")
        eq(jsn.trace_aborts, 0, "prop seed=" .. seed .. " trace_aborts=0")
        eq(ju.stats().aborted, 0, "prop seed=" .. seed .. " aborted=0")
        eq(ju.stats().blacklisted, 0, "prop seed=" .. seed .. " blacklisted=0")
      else
        eq(jw(17), w17, "prop seed=" .. seed .. " joff n=17 exact")
        eq(jw(100), w100, "prop seed=" .. seed .. " joff n=100 exact")
        eq(jit_snap().trace_built, 0, "prop seed=" .. seed .. " joff no trace")
        eq(ju.funcinfo(jf).trace, 0, "prop seed=" .. seed .. " joff trace0")
      end
    end
  end
end

-- 4. Main gate trace/IR/snapshot/guard/no-replay audit and -joff contract.
do
  local m = bench("table_alloc_loop")
  local f, w, tr, ti, orig, dump0, blob0, c0 = compile_warm("gate", m)
  if jit_on then
    audit_main_trace("gate", f, tr, ti, orig)
    local pts = {
      {0, 0}, {1, 3}, {2, 9}, {100, 15150}, {101, 15453},
      {102, 15759}, {1000, 1501500}, {200000, 299580}
    }
    for _, pt in ipairs(pts) do
      eq(w(pt[1]), pt[2], "gate runtime checksum n=" .. pt[1])
      eq(w(pt[1]), m.expected(pt[1]), "gate formula n=" .. pt[1])
    end
    local js = jit_snap()
    eq(js.trace_built, 1, "gate no new trace after big calls")
    eq(js.trace_aborts, 0, "gate no trace abort after big calls")
    eq(ju.stats().compiled, c0 + 1, "gate no side trace after big calls")
    eq(ju.funcinfo(f).trace, tr, "gate root trace remains attached")
    eq(ju.stats().aborted, 0, "gate default aborted=0 after big calls")
    eq(ju.stats().blacklisted, 0, "gate default blacklisted=0 after big calls")
    eq(ju.stats().penalties, 0, "gate default penalties=0 after big calls")
    eq(string.dump(f), dump0, "gate string.dump stable after big calls")
    eq(xi.dump(f), blob0, "gate blob stable after big calls")
  else
    local pts = {
      {0, 0}, {1, 3}, {2, 9}, {100, 15150}, {101, 15453},
      {102, 15759}, {1000, 1501500}, {200000, 299580}
    }
    for _, pt in ipairs(pts) do
      eq(w(pt[1]), pt[2], "gate joff checksum n=" .. pt[1])
    end
    local js = jit_snap()
    eq(js.compile_attempts, 1, "gate joff attempts=1")
    eq(js.compile_rejections, 0, "gate joff rejections=0")
    eq(js.trace_built, 0, "gate joff trace_built=0")
    eq(js.trace_aborts, 0, "gate joff trace_aborts=0")
    eq(ju.funcinfo(f).trace, 0, "gate joff no trace attached")
    eq(ju.stats().compiled, c0, "gate joff compiled counter unchanged")
    eq(#bc_changed(f, orig), 0, "gate joff no bytecode patch")
    eq(has_lifted_loop(f), 0, "gate joff no lifted loops")
    eq(string.dump(f), dump0, "gate joff string.dump stable")
    eq(xi.dump(f), blob0, "gate joff blob stable")
  end
end

-- 5. Guard exit, line hook, forced GC, weak/finalizer, flush/rebuild, abort.
if jit_on then
  do -- guard exit invalid-type parity and no replay/side trace
    local m = bench("table_alloc_loop")
    local f, w, tr, ti, orig, dump0, blob0, c0 = compile_warm("guard", m)
    audit_main_trace("guard", f, tr, ti, orig)
    eq(w(0), 0, "guard exit n=0 exact")
    eq(w(-1), 0, "guard exit n=-1 exact")
    local om = bench("table_alloc_loop"); nojit(om.fn)
    local okw, errw = pcall(w, "bad-n")
    local oko, erro = pcall(om.fn, "bad-n")
    eq(okw, oko, "guard exit status parity")
    verify(not okw, "guard exit invalid type fails")
    eq(tostring(errw), tostring(erro), "guard exit error exact parity")
    local js = jit_snap()
    eq(js.trace_built, 1, "guard exit no new trace")
    eq(js.trace_aborts, 0, "guard exit no trace abort")
    eq(ju.stats().compiled, c0 + 1, "guard exit no compiled side trace")
    eq(ju.stats().aborted, 0, "guard exit default aborted=0")
    eq(ju.stats().blacklisted, 0, "guard exit default blacklisted=0")
    eq(ju.stats().penalties, 0, "guard exit default penalties=0")
    eq(ju.funcinfo(f).trace, tr, "guard exit trace stays attached")
    eq(string.dump(f), dump0, "guard exit dump stable")
    eq(xi.dump(f), blob0, "guard exit blob stable")
    local ch = bc_changed(f, orig)
    eq(#ch, 1, "guard exit single loop patch")
    if #ch == 1 then eq(ch[1], 5, "guard exit patch PC5") end
  end

  do -- debug line hook forces guard exits/materialize once
    local m = bench("table_alloc_loop")
    local f, w, tr = compile_warm("line_hook", m)
    local lines = 0
    local function hook() lines = lines + 1 end
    nojit(hook)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    debug.sethook(hook, "l")
    local ok1, v1 = pcall(w, 5)
    local ok2, v2 = pcall(w, 5)
    debug.sethook()
    verify(ok1 and ok2, "line hook calls complete")
    eq(v1, 45, "line hook first result exact")
    eq(v2, 45, "line hook second result exact")
    verify(lines > 0, "line hook triggered")
    eq(xi.jit.stats().trace_built, 0, "line hook no new trace since stats reset")
    eq(xi.jit.stats().trace_aborts, 0, "line hook no abort")
    eq(ju.stats().compiled, 0, "line hook no side trace since stats reset")
    eq(ju.stats().aborted, 0, "line hook default aborted=0")
    eq(ju.stats().penalties, 0, "line hook default penalties=0")
    eq(ju.funcinfo(f).trace, tr, "line hook trace remains")
  end

  do -- forced GC + weak/finalizer non-escape
    local m = bench("table_alloc_loop")
    local f, w, tr, ti, orig, dump0, blob0, c0 = compile_warm("forced_gc", m)
    local oldpause = collectgarbage("setpause", 100)
    local oldstep = collectgarbage("setstepmul", 400)
    local gc_ok = true
    for round = 1, 8 do
      collectgarbage("collect")
      local n = (round == 1) and 1000 or 3000
      if w(n) ~= m.expected(n) then gc_ok = false end
      collectgarbage("step", 100)
    end
    collectgarbage("setpause", oldpause or 200)
    collectgarbage("setstepmul", oldstep or 200)
    collectgarbage("collect")
    verify(gc_ok, "forced GC exact checksums")
    eq(ju.funcinfo(f).trace, tr, "forced GC trace remains attached")
    local js = jit_snap()
    eq(js.trace_built, 1, "forced GC one trace built")
    eq(js.trace_aborts, 0, "forced GC zero trace abort")
    eq(ju.stats().compiled, c0 + 1, "forced GC no side trace")
    eq(ju.stats().aborted, 0, "forced GC default aborted=0")
    eq(ju.stats().blacklisted, 0, "forced GC default blacklisted=0")
    eq(string.dump(f), dump0, "forced GC dump stable")
    eq(xi.dump(f), blob0, "forced GC blob stable")

    local weak = setmetatable({}, { __mode = "v" })
    local sentinel = {}
    weak[1] = sentinel; sentinel = nil
    collectgarbage("collect"); collectgarbage("collect")
    eq(weak[1], nil, "weak probe sentinel collected before run")
    local newproxy_fn = rawget(_G, "newproxy")
    local finalized = 0
    if type(newproxy_fn) == "function" then
      local proxy = newproxy_fn(true)
      local mt = getmetatable(proxy)
      mt.__gc = function() finalized = finalized + 1 end
      nojit(mt.__gc)
      proxy = nil
      collectgarbage("collect"); collectgarbage("collect")
      eq(finalized, 1, "finalizer probe ran once before run")
    end
    collectgarbage("collect")
    eq(w(1000), 1501500, "weak/finalizer accepted workload exact")
    collectgarbage("step", 100)
    eq(weak[1], nil, "weak probe no fresh table escape")
    if type(newproxy_fn) == "function" then
      eq(finalized, 1, "finalizer not retained by accepted trace")
    end
    eq(ju.funcinfo(f).trace, tr, "weak/finalizer trace remains")
  end

  do -- flush/rebuild deterministic exact metadata
    local m = bench("table_alloc_loop")
    local f, w, tr1, ti, orig, dump0, blob0 = compile_warm("rebuild1", m)
    jitmod.flush(f)
    eq(ju.funcinfo(f).trace, 0, "rebuild flush clears trace")
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    reset_hotcounts()
    local trig = 0
    while trig < 4096 and ju.funcinfo(f).trace == 0 do
      eq(w(5), 45, "rebuild warm exact")
      trig = trig + 1
    end
    local tr2 = ju.funcinfo(f).trace
    verify(tr2 ~= 0 and tr2 ~= tr1, "rebuild creates fresh trace")
    local js = jit_snap()
    eq(js.trace_built, 1, "rebuild trace_built=1 since reset")
    eq(js.trace_aborts, 0, "rebuild zero abort")
    local ti2 = tr2 ~= 0 and ju.traceinfo(tr2) or nil
    if type(ti2) == "table" then
      eq(ti2.nins, 32, "rebuild trace nins=32")
      eq(ti2.linktype, "loop", "rebuild trace linktype loop")
      local mc = ju.tracemc(tr2)
      eq(type(mc) == "string" and #mc == 410, true, "rebuild mcode=410")
      audit_main_trace("rebuild", f, tr2, ti2, orig)
    else
      verify(false, "rebuild traceinfo available")
    end
    eq(w(1000), 1501500, "rebuild n=1000 exact")
    eq(string.dump(f), dump0, "rebuild dump stable")
    eq(xi.dump(f), blob0, "rebuild blob stable")
    eq(xi.jit.stats().trace_aborts, 0, "rebuild post-run zero abort")
    eq(ju.stats().aborted, 0, "rebuild default aborted=0")
    eq(ju.stats().blacklisted, 0, "rebuild default blacklisted=0")
  end

  do -- allocator-limit abort/shadow cleanup and post-abort fresh run
    local parts, reads = {}, {}
    for k = 1, 16 do parts[#parts + 1] = "i+" .. (k - 1) end
    for k = 1, 16 do reads[#reads + 1] = "t[" .. k .. "]" end
    local src = "return function(n)\n local i=1 local acc=0\n" ..
      " while i<=n do\n  local t={" .. table.concat(parts, ",") .. "}\n" ..
      "  acc=acc+" .. table.concat(reads, "+") .. "\n  i=i+1\n end\n" ..
      " return acc % 1000000007\nend"
    local function big_expected(n)
      local sum = 0
      for q = 1, n do for r = 0, 15 do sum = sum + q + r end end
      return sum % 1000000007
    end
    nojit(big_expected)
    for _, budget in ipairs({ 2048, 8192 }) do
      local bf = fresh(src, "m9_abort_" .. budget)
      xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
      local bw, be = xi.jit.compile(bf)
      verify(bw ~= nil and be == nil,
             "abort fixture compile accepted budget=" .. budget ..
             " err=" .. tostring(be))
      if bw then
        reset_hotcounts()
        collectgarbage("collect")
        local cur = collectgarbage("allocated")
        collectgarbage("setallocatorlimit", cur + budget)
        local ok = pcall(function()
          for _ = 1, 80 do bw(4) end
        end)
        collectgarbage("setallocatorlimit", 0)
        collectgarbage("collect")
        local pok, pv = pcall(bw, 7)
        verify(pok, "abort budget post-run ok budget=" .. budget ..
               " loopok=" .. tostring(ok))
        eq(pv, big_expected(7), "abort budget post-run exact budget=" .. budget)
        verify(type(xi.dump(bf)) == "string",
               "abort fixture blob readable budget=" .. budget)
      end
    end
    local nf = fresh(src, "m9_abort_fresh")
    local nw, ne = xi.jit.compile(nf)
    verify(nw ~= nil and ne == nil,
           "abort fresh compile accepted err=" .. tostring(ne))
    if nw then
      reset_hotcounts()
      for k = 1, 80 do
        local n = (k % 5) + 1
        eq(nw(n), big_expected(n), "abort fresh exact k=" .. k)
      end
      verify(ju.funcinfo(nf).trace ~= 0, "abort fresh trace available")
    end
  end
end
if not jit_on then
  do -- -joff guard/error parity and no trace/no patch
    local m = bench("table_alloc_loop")
    local f = m.fn
    local orig, dump0, blob0 = bc_list(f), string.dump(f), xi.dump(f)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local w, err = xi.jit.compile(f)
    verify(w ~= nil and err == nil, "joff compile accepted err=" .. tostring(err))
    if w then
      local om = bench("table_alloc_loop"); nojit(om.fn)
      local okw, errw = pcall(w, "bad-n")
      local oko, erro = pcall(om.fn, "bad-n")
      eq(okw, oko, "joff guard exit status parity")
      verify(not okw, "joff guard exit invalid type fails")
      eq(tostring(errw), tostring(erro), "joff guard exit error parity")
      eq(w(1000), 1501500, "joff wrapper n=1000 exact after error")
    end
    eq(xi.jit.stats().trace_built, 0, "joff trace_built=0")
    eq(xi.jit.stats().trace_aborts, 0, "joff trace_aborts=0")
    eq(ju.funcinfo(f).trace, 0, "joff no trace attached")
    eq(#bc_changed(f, orig), 0, "joff no bytecode patch")
    eq(string.dump(f), dump0, "joff dump stable")
    eq(xi.dump(f), blob0, "joff blob stable")
  end
end

-- 6. Negative M9 shapes: honest retained-M8/verifier rejects, no trace,
-- M2 oracle parity and exact-once effects.
do
  local fixtures = {
    { name = "empty_ctor",
      body = "local t={}; t[1]=i; t[2]=i*2; acc=acc+t[1]+t[2]" },
    { name = "tdup_body",
      body = "local t={1,2}; acc=acc+t[1]+t[2]+i" },
    { name = "hash_ctor",
      body = "local t={x=i}; acc=acc+t.x" },
    { name = "string_key",
      body = "local t={i}; t.x=i; acc=acc+t.x" },
    { name = "dynamic_key",
      body = "local t={i}; local k=(i%2)+1; t[k]=i; acc=acc+t[k]" },
    { name = "escape_return",
      body = "local t={i}; acc=acc+t[1]; if i==n then return t end" },
    { name = "escape_param_store",
      body = "local t={i}; acc=acc+t[1]; out[1]=t", need_out = true,
      out_kind = "table" },
    { name = "table_value_store",
      body = "local t={i}; t[2]=t; acc=acc+t[1]" },
    { name = "branch_alloc",
      body = "local t={i}; if flag then acc=acc+t[1] else acc=acc+t[1] end",
      flag = true },
    { name = "multi_tnew",
      body = "local t={i}; local u={i*2}; acc=acc+t[1]+u[1]" },
    { name = "nested_table",
      body = "local t={{i}}; acc=acc+t[1][1]" },
    { name = "untouched_read_nil",
      body = "local t={i,nil}; acc=acc+t[1]+t[2]" },
    { name = "v_ctor_hbits",
      body = "local t={[1.0]=i,[2.0]=i*2}; acc=acc+t[1.0]+t[2.0]" },
    { name = "param_store_with_tnew",
      body = "local t={i}; acc=acc+t[1]; out[1]=out[1]+1",
      need_out = true, out_kind = "scalar" },
    { name = "out_of_capacity_key",
      body = "local t={i}; local k=4; t[k]=i; acc=acc+t[k]" },
    { name = "tnew_plus_string_coercion",
      body = "local t={i}; acc=acc+t[1] + \"1\"", verifier_err = true },
  }
  for _, c in ipairs(fixtures) do
    local src = "return function(n,out,flag)\nlocal i=1\nlocal acc=0\n" ..
      "while i<=n do\n" .. c.body .. "\ni=i+1\nend\n" ..
      "return acc % 1000000007\nend"
    local f = fresh(src, "m9_neg_" .. c.name)
    local err = expect_jit_reject("neg_" .. c.name, f, function(e)
      if c.verifier_err then
        return type(e) == "string" and e:match("^XI verify failed: bad arithmetic") ~= nil
      end
      return e == M8_ERR
    end)
    if not c.verifier_err then eq(err, M8_ERR, c.name .. " exact M8 literal") end

    local g = fresh(src, "m9_neg_m2_" .. c.name)
    local of = oracle(src, "m9_neg_oracle_" .. c.name)
    local n, flag = 5, c.flag and 1 or 0
    local out2 = c.need_out and { 0 } or nil
    local ok_o, ro = pcall(of, n, out2, flag)
    local out1 = c.need_out and { 0 } or nil
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local okm, mw, me = pcall(xi.compile, g)
    if c.verifier_err and (not okm or mw == nil) then
      verify(not okm or (mw == nil and type(me) == "string" and #me > 0),
             c.name .. " M2 verifier rejection message present")
    else
      verify(okm and mw ~= nil and me == nil,
             c.name .. " M2 wrapper compile err=" .. tostring(me))
      if mw then
        local ok_g, rg = pcall(mw, n, out1, flag)
        eq(ok_g, ok_o, c.name .. " M2 call status parity")
        if ok_o and ok_g then
          if type(ro) == "table" then
            verify(type(rg) == "table", c.name .. " returned table type")
            if type(rg) == "table" then
              eq(dump_table(rg), dump_table(ro), c.name .. " returned table parity")
              if c.name == "escape_return" then
                eq(rg[1], 5, c.name .. " returned table slot exact")
              end
            end
          else
            eq(rg, ro, c.name .. " returned value parity")
          end
        elseif not ok_o and not ok_g then
          eq(norm_err(rg), norm_err(ro), c.name .. " error parity")
        end
        if c.need_out then
          eq(dump_table(out1), dump_table(out2), c.name .. " out effect parity")
          if c.out_kind == "table" then
            verify(type(out1[1]) == "table" and out1[1][1] == n,
                   c.name .. " out table exact-once value")
          else
            eq(out1[1], n, c.name .. " out scalar exact-once value")
          end
        end
        eq(ju.funcinfo(g).trace, 0, c.name .. " M2 wrapper no trace")
      end
    end
  end
end

-- 7. M8 rev-1 (W3 exact reproducer) and rev-2 (call-before-store active
-- helper count) entry-effect safety remain exact-once and no-replay.
do
  local src1 = [=[
local helper = function(x) return (x * 7 + 3) % 97 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = t[i] + 1
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007
end
return f
]=]
  local o1 = oracle(src1, "m9_m8_rev1_oracle")
  local ot = { 0, 0, 0, 0, 0 }
  local ro = o1(ot, 5)
  eq(ro, 410, "M8 rev1 oracle result 410")
  eq(table.concat(ot, ","), "1,1,1,1,1", "M8 rev1 oracle table ones")
  local f1 = fresh(src1, "m9_m8_rev1_dut")
  local f1dump0 = string.dump(f1)
  local err1 = expect_jit_reject("m8_rev1", f1, function(e) return e == M8_ERR end)
  eq(err1, M8_ERR, "M8 rev1 exact M8 literal")
  local blob1 = xi.dump(f1)
  local g1 = fresh(src1, "m9_m8_rev1_pre")
  local g1d, g1b = string.dump(g1), xi.dump(g1)
  local okp1, res1, perr1 = pcall(xi.preload, g1, blob1)
  verify(okp1 and res1 == nil, "M8 rev1 preload rejected")
  eq(perr1, M8_ERR, "M8 rev1 preload exact M8 literal")
  eq(string.dump(g1), g1d, "M8 rev1 preload string.dump unchanged")
  eq(xi.dump(g1), g1b, "M8 rev1 preload blob unchanged")
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local before = m2_snap()
  local w1, werr1 = xi.compile(f1)
  verify(w1 ~= nil and werr1 == nil, "M8 rev1 M2 compile err=" ..
         tostring(werr1))
  if w1 then
    local t1 = { 0, 0, 0, 0, 0 }
    eq(w1(t1, 5), ro, "M8 rev1 result parity")
    eq(table.concat(t1, ","), "1,1,1,1,1", "M8 rev1 table ones (no replay)")
    local s1 = m2_snap()
    local d1 = m2_delta(s1, before)
    eq(d1.fallbacks, 1, "M8 rev1 entry fallbacks delta=1")
    eq(d1.midfallbacks, 0, "M8 rev1 midfallbacks delta=0")
    eq(d1.deopts, 0, "M8 rev1 deopts delta=0")
    eq(d1.executed, 0, "M8 rev1 executed delta=0")
    eq(d1.xi_insns, 0, "M8 rev1 xi_insns delta=0")
    eq(string.dump(f1), f1dump0, "M8 rev1 string.dump stable after fallback")
  end

  local src2 = [=[
local calls = 0
local function helper(x)
  calls = calls + 1
  return (x * 7 + 3) % 97
end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper((i * 13) % 101)
    t[i] = t[i] + 1
    i = i + 1
  end
  return acc % 1000000007
end
return f, function() return calls end
]=]
  local of2, oget2 = fresh(src2, "m9_m8_rev2_oracle")
  nojit(of2); nojit(oget2)
  local ot2 = { 0, 0, 0, 0, 0 }
  local ro2 = of2(ot2, 5)
  eq(ro2, 410, "M8 rev2 oracle result 410")
  eq(oget2(), 5, "M8 rev2 oracle helper calls=5")
  eq(table.concat(ot2, ","), "1,1,1,1,1", "M8 rev2 oracle table ones")
  local f2, get2 = fresh(src2, "m9_m8_rev2_dut")
  local err2 = expect_jit_reject("m8_rev2", f2, function(e) return e == M8_ERR end)
  eq(err2, M8_ERR, "M8 rev2 exact M8 literal")
  eq(get2(), 0, "M8 rev2 compile/record made no helper call")
  local blob2 = xi.dump(f2)
  local g2 = fresh(src2, "m9_m8_rev2_pre")
  local okp2, res2, perr2 = pcall(xi.preload, g2, blob2)
  verify(okp2 and res2 == nil, "M8 rev2 preload rejected")
  eq(perr2, M8_ERR, "M8 rev2 preload exact M8 literal")
  eq(xi.dump(g2), blob2, "M8 rev2 preload leaves target blob unchanged")
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local before2 = m2_snap()
  local w2, werr2 = xi.compile(f2)
  verify(w2 ~= nil and werr2 == nil, "M8 rev2 M2 compile err=" ..
         tostring(werr2))
  if w2 then
    local t2 = { 0, 0, 0, 0, 0 }
    local cbefore = get2()
    eq(w2(t2, 5), ro2, "M8 rev2 result parity")
    eq(get2() - cbefore, 5, "M8 rev2 wrapper helper calls exactly 5")
    eq(table.concat(t2, ","), "1,1,1,1,1", "M8 rev2 table ones (no replay)")
    local s2 = m2_snap()
    local d2 = m2_delta(s2, before2)
    eq(d2.fallbacks, 1, "M8 rev2 entry fallbacks delta=1")
    eq(d2.midfallbacks, 0, "M8 rev2 midfallbacks delta=0")
    eq(d2.deopts, 0, "M8 rev2 deopts delta=0")
    eq(d2.executed, 0, "M8 rev2 executed delta=0")
    eq(d2.xi_insns, 0, "M8 rev2 xi_insns delta=0")
  end
end

-- 8. M5-M8 regression: exact checksums, M2 zero fallback, trace/mcode shape.
do
  local regs = {
    { name = "numeric_loop", n = 1000, want = 1498497,
      m2_ins = 15015, ir = 27, mcode = 205 },
    { name = "table_read_loop", n = 1000, want = 1001000,
      m2_ins = 10015, ir = 27, mcode = 260 },
    { name = "branch_phi_loop", n = 1000, want = 1502500,
      m2_ins = 21016, ir = 21, mcode = 180 },
    { name = "table_store_loop", n = 1000, want = 49906,
      m2_ins = 16016, ir = 37, mcode = 313 },
    { name = "fallback_coercion", n = 1000, want = 500500,
      m2_ins = 10015, ir = 29, mcode = 401 },
    { name = "call_helper_loop", n = 1000, want = 46686,
      m2_ins = 26015, ir = 41, mcode = 368 },
  }
  for _, r in ipairs(regs) do
    local mm = bench(r.name)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local mw, me = xi.compile(mm.fn)
    verify(mw ~= nil and me == nil, r.name .. " M2 compile err=" .. tostring(me))
    if mw then
      eq(call_bench(mw, mm, r.n), r.want, r.name .. " M2 checksum exact")
      local s = m2_snap()
      eq(s.fallbacks, 0, r.name .. " M2 fallback=0")
      eq(s.midfallbacks, 0, r.name .. " M2 midfallback=0")
      eq(s.deopts, 0, r.name .. " M2 deopt=0")
      eq(s.executed, 1, r.name .. " M2 executed=1")
      eq(s.xi_insns, r.m2_ins, r.name .. " M2 xi_insns exact")
      eq(ju.funcinfo(mm.fn).trace, 0, r.name .. " M2 wrapper no trace")
    end
    local mj = bench(r.name)
    local orig, dump0, blob0 = bc_list(mj.fn), string.dump(mj.fn), xi.dump(mj.fn)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local c0 = ju.stats().compiled
    local jw, je = xi.jit.compile(mj.fn)
    verify(jw ~= nil and je == nil, r.name .. " JIT compile err=" .. tostring(je))
    local js0 = jit_snap()
    eq(js0.compile_attempts, 1, r.name .. " compile attempts=1")
    eq(js0.compile_rejections, 0, r.name .. " compile rejections=0")
    eq(js0.trace_built, 0, r.name .. " compile no trace")
    if jw then
      if jit_on then
        reset_hotcounts()
        local trig = 0
        while trig < 4096 and ju.funcinfo(mj.fn).trace == 0 do
          local a = mj.make_args(r.n)
          eq(jw(a[1], a[2]), r.want, r.name .. " warm checksum exact")
          trig = trig + 1
        end
        local tr = ju.funcinfo(mj.fn).trace
        verify(tr ~= 0, r.name .. " trace attached")
        local js = jit_snap()
        eq(js.trace_built, 1, r.name .. " trace_built=1")
        eq(js.trace_aborts, 0, r.name .. " trace_aborts=0")
        if tr ~= 0 then
          local ti = ju.traceinfo(tr)
          verify(type(ti) == "table", r.name .. " traceinfo available")
          if type(ti) == "table" then
            eq(ti.nins, r.ir, r.name .. " trace nins exact")
            eq(ti.linktype, "loop", r.name .. " trace linktype loop")
            eq(ti.link, tr, r.name .. " trace self link")
            local mc = ju.tracemc(tr)
            eq(type(mc) == "string", true, r.name .. " tracemc string")
            if type(mc) == "string" then
              eq(#mc, r.mcode, r.name .. " trace mcode exact")
            end
          end
        end
        local a2 = mj.make_args(r.n)
        eq(jw(a2[1], a2[2]), r.want, r.name .. " traced checksum exact")
        eq(ju.stats().compiled, c0 + 1, r.name .. " one compiled trace")
        eq(ju.stats().aborted, 0, r.name .. " default aborted=0")
        eq(ju.stats().blacklisted, 0, r.name .. " default blacklisted=0")
        eq(ju.stats().penalties, 0, r.name .. " default penalties=0")
        eq(xi.jit.stats().trace_built, 1, r.name .. " no side trace built")
        eq(xi.jit.stats().trace_aborts, 0, r.name .. " no trace abort")
      else
        local a = mj.make_args(r.n)
        eq(jw(a[1], a[2]), r.want, r.name .. " joff checksum exact")
        eq(xi.jit.stats().trace_built, 0, r.name .. " joff trace_built=0")
        eq(xi.jit.stats().trace_aborts, 0, r.name .. " joff trace_aborts=0")
        eq(ju.funcinfo(mj.fn).trace, 0, r.name .. " joff no trace")
        eq(ju.stats().compiled, c0, r.name .. " joff compiled unchanged")
      end
      eq(string.dump(mj.fn), dump0, r.name .. " dump stable")
      eq(xi.dump(mj.fn), blob0, r.name .. " blob stable")
      if not jit_on then eq(#bc_changed(mj.fn, orig), 0,
                           r.name .. " joff no bytecode patch") end
    end
  end
end

-- 9. Honest rejects and proto-flag rejects remain exact and counted.
do
  local function reject_contains(name, needle)
    local m = bench(name)
    local f = m.fn
    expect_jit_reject("honest_" .. name, f, function(e)
      return type(e) == "string" and e:find(needle, 1, true) ~= nil
    end)
  end
  reject_contains("string_ops_loop", "unsupported bytecode opcode")
  reject_contains("mixed_workload", "unsupported bytecode opcode")
  expect_jit_reject("honest_nonloop",
    fresh("return function(a,b) return a+b end", "m9_nonloop"),
    function(e) return e == M8_ERR end)
  expect_jit_reject("honest_vararg",
    fresh("return function(n, ...)\nlocal i=1 local acc=0\n" ..
          "while i<=n do local t={i}; acc=acc+t[1]; i=i+1 end\n" ..
          "return acc\nend", "m9_vararg"),
    function(e) return e == PROTO_ERR end)
  expect_jit_reject("honest_child_proto",
    fresh("return function(n)\nlocal function inner() return n end\n" ..
          "local i=1 local acc=0\nwhile i<=n do acc=acc+i; i=i+1 end\n" ..
          "return acc + inner()\nend", "m9_child"),
    function(e) return e == PROTO_ERR end)
end

if failures == 0 then
  print("PASS xi_ssa_m9_diff")
  os.exit(0)
else
  print(string.format("FAIL xi_ssa_m9_diff checks=%d failures=%d", checks,
                      failures))
  os.exit(1)
end
