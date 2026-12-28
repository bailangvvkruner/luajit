-- W2 candidate test for XI-SSA M9: bounded #4 body-local TNEW fixed-array
-- raw-access loop JIT slice. Default and -joff modes are designed to execute
-- the same deterministic checks and print identical stdout on success.
--
-- Scope: unchanged table_alloc_loop (TNEW body-local fixed array keys, raw
-- TSETB/TGETB and constant-key TSETV/TGETV, pending forwarding, no escape,
-- no TDUP/dynamic/string/hash keys, no replay), M2 zero-fallback preservation,
-- official IR_TNEW/AREF/ASTORE trace with exact source-PC snapshots, guard
-- exits, forced GC/weak/finalizer/abort cleanup, negative shapes, preload
-- mutation negatives, M5-M8 regressions, and retained M8 revision-2 entry
-- effect safety. This is a W2 implementation test, not an independent proof.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")
local jit_on = jitmod.status()
local LEGACY = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local PROTO_ERR = "prototype has unsupported flags for M8 JIT"

if debug.getinfo(1, "f").func then
  jitmod.off(debug.getinfo(1, "f").func)
end
local function nojit(f)
  if type(f) == "function" then pcall(jitmod.off, f) end
  return f
end
nojit(require)
local function reset_hotcounts()
  if jit_on then jitmod.off(); jitmod.on() end
end
nojit(reset_hotcounts)

local checks, failures = 0, 0
local function ck(cond, msg)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL " .. tostring(msg))
  end
  return cond
end
nojit(ck)
local function eq(got, want, msg)
  return ck(got == want, msg .. ": got=" .. tostring(got) ..
                           " want=" .. tostring(want))
end
nojit(eq)

local function load_bench(name)
  local m = assert(loadfile("v3/bench/" .. name .. ".lua"), "load bench " .. name)()
  if m.make_args then nojit(m.make_args) end
  if m.expected then nojit(m.expected) end
  return m
end
nojit(load_bench)

local function fresh(src, name)
  local f, err = loadstring(src, "=" .. (name or "m9_fixture"))
  assert(f, tostring(err))
  return f()
end
nojit(fresh)

local function bc_snap(fn)
  local t = {}
  local n = ju.funcinfo(fn).bytecodes
  for pc = 0, n - 1 do t[pc + 1] = ju.funcbc(fn, pc) end
  return t
end
nojit(bc_snap)
local function bc_op(ins) return bit.band(ins, 0xff) end
nojit(bc_op)
local function bc_changed(fn, orig)
  local out = {}
  for pc = 0, #orig - 1 do
    if ju.funcbc(fn, pc) ~= orig[pc + 1] then out[#out + 1] = pc end
  end
  return out
end
nojit(bc_changed)

local function u32(s, o)
  local a, b, c, d = s:byte(o + 1, o + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end
nojit(u32)
local function wr32(s, o, v)
  v = v % 4294967296
  local b = {}
  for i = 0, 3 do
    b[i + 1] = string.char(bit.band(bit.rshift(v, i * 8), 0xff))
  end
  return s:sub(1, o) .. table.concat(b) .. s:sub(o + 5)
end
nojit(wr32)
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
nojit(crc32)
local function fix_crc(blob) return wr32(blob, 16, crc32(blob:sub(49))) end
nojit(fix_crc)
local function parse_blob(blob)
  local d = {
    magic = u32(blob, 0), format = u32(blob, 4), version = u32(blob, 8),
    payload_len = u32(blob, 12), checksum = u32(blob, 16),
    proto_sizebc = u32(blob, 20), proto_sizekgc = u32(blob, 24),
    numparams = u32(blob, 28), framesize = u32(blob, 32), flags = u32(blob, 36)
  }
  local o = 48
  d.entry = u32(blob, o); o = o + 4
  d.nb = u32(blob, o); o = o + 4
  d.ni = u32(blob, o); o = o + 4
  d.nph = u32(blob, o); o = o + 4
  d.npha = u32(blob, o); o = o + 4
  d.npr = u32(blob, o); o = o + 4
  d.nc = u32(blob, o); o = o + 4
  d.ndefs = u32(blob, o); o = o + 4
  d.nop = u32(blob, o); o = o + 4
  d.nds = u32(blob, o); o = o + 4
  d.nloops = u32(blob, o); o = o + 4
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
nojit(parse_blob)
local function blob_insn(blob, d, ii)
  local o = d.ins_off + ii * 28
  return {
    op = u32(blob, o), def = u32(blob, o + 4), a = u32(blob, o + 8),
    b = u32(blob, o + 12), imm = u32(blob, o + 16),
    srcpc = u32(blob, o + 20), line = u32(blob, o + 24)
  }
end
nojit(blob_insn)
local function blob_loop(blob, d, li)
  local o = d.loops_off + li * 20
  return {
    header = u32(blob, o), latch = u32(blob, o + 4),
    loop_pc = u32(blob, o + 8), entry_pc = u32(blob, o + 12),
    flags = u32(blob, o + 16)
  }
end
nojit(blob_loop)
local function mut_ins(blob, d, ii, field_off, value)
  return fix_crc(wr32(blob, d.ins_off + ii * 28 + field_off, value))
end
nojit(mut_ins)

local function find_ins(blob, d, tst)
  local out = {}
  for ii = 0, d.ni - 1 do
    local ins = blob_insn(blob, d, ii)
    if tst(ins) then out[#out + 1] = ii end
  end
  return out
end
nojit(find_ins)

local function snapshots(trace, ti)
  local out = {}
  for sn = 0, ti.nexit - 1 do
    local s, pos = ju.tracesnap(trace, sn, true)
    out[#out + 1] = { sn = sn, ref = s and s[0], pos = pos,
                      entries = s, nslots = s and s[1] }
  end
  return out
end
nojit(snapshots)
local function snap_entry_has_ir(snap, iridx)
  if type(snap.entries) ~= "table" or type(iridx) ~= "number" then
    return false
  end
  local low_ref = (iridx + 0x8000) % 65536
  for k = 2, 200 do
    local e = snap.entries[k]
    if type(e) ~= "number" then break end
    if e == -2147483648 then break end
    local low = e % 65536
    if low == low_ref or low == (iridx % 65536) then return true end
  end
  return false
end
nojit(snap_entry_has_ir)

local function call_w(mod, w, n)
  local a = mod.make_args(n)
  return w(a[1], a[2])
end
nojit(call_w)

local function expect_table_alloc_trace_audit(f, trace, ti, orig, label)
  eq(ti.linktype, "loop", label .. " linktype loop")
  eq(ti.link, trace, label .. " self-linked loop trace")
  eq(ti.nins, 32, label .. " trace nins exact")
  eq(ti.nk, 12, label .. " trace nk exact")
  eq(ti.nexit, 10, label .. " trace nexit exact")
  local mcode = ju.tracemc(trace)
  eq(type(mcode), "string", label .. " mcode string")
  if type(mcode) == "string" then
    eq(#mcode, 410, label .. " mcode bytes exact")
  end
  local counts, forbidden, tnew_idx = {}, {}, nil
  local bad_rows = 0
  local ALLOWED = {
    [2] = true, [17] = true, [19] = true, [20] = true,
    [41] = true, [56] = true, [69] = true, [71] = true,
    [74] = true, [81] = true
  }
  for i = 1, ti.nins do
    local m, ot, op1, op2, prev = ju.traceir(trace, i)
    if type(m) ~= "number" then
      bad_rows = bad_rows + 1
    else
      local op = math.floor(ot / 256)
      counts[op] = (counts[op] or 0) + 1
      if not ALLOWED[op] then forbidden[#forbidden + 1] = op end
      if op == 81 and not tnew_idx then tnew_idx = i end
      -- Explicitly reject call/frame/string/coercion/hash/TDUP/barrier IR.
      if op == 82 or (op >= 88 and op <= 94) or (op >= 95 and op <= 100) then
        forbidden[#forbidden + 1] = op
      end
    end
  end
  eq(bad_rows, 0, label .. " valid traceir rows")
  eq(#forbidden, 0, label .. " no forbidden IR in accepted trace")
  -- Exact measured official trace op histogram (including official FLOAD
  -- table-array pointer emitted by lj_record_idx and loop-optimizer pre-roll).
  eq(counts[81] or 0, 2, label .. " IR_TNEW exact count")
  eq(counts[56] or 0, 4, label .. " IR_AREF exact count")
  eq(counts[66] or 0, 0, label .. " IR_ALOAD exact count")
  eq(counts[74] or 0, 4, label .. " IR_ASTORE exact count")
  eq(counts[69] or 0, 2, label .. " official IR_FLOAD count")
  eq(counts[17] or 0, 1, label .. " IR_LOOP exact count")
  eq(counts[19] or 0, 5, label .. " IR_PHI exact count")
  eq(counts[71] or 0, 3, label .. " IR_SLOAD exact count")
  eq(counts[41] or 0, 8, label .. " IR_ADD exact count")
  eq(counts[20] or 0, 1, label .. " IR_RENAME exact count")
  eq(counts[2] or 0, 2, label .. " IR_LE exact count")
  eq(tnew_idx, 4, label .. " first IR_TNEW index exact")

  local snaps = snapshots(trace, ti)
  eq(#snaps, 10, label .. " snapshot count exact")
  local pos_counts, snap_bad = {}, 0
  for _, s in ipairs(snaps) do
    if type(s.ref) ~= "number" or type(s.pos) ~= "number" or
       s.pos < 0 or s.pos >= #orig then
      snap_bad = snap_bad + 1
    else
      pos_counts[s.pos] = (pos_counts[s.pos] or 0) + 1
    end
  end
  eq(snap_bad, 0, label .. " snapshot refs/PCs valid")
  eq(pos_counts[5], nil, label .. " no snapshot at patched loop PC")
  eq(pos_counts[6], 4, label .. " snapshot PC6 count exact")
  eq(pos_counts[7], 1, label .. " snapshot store PC7 exact")
  eq(pos_counts[9], 1, label .. " snapshot store PC9 exact")
  eq(pos_counts[10], 1, label .. " snapshot read PC10 exact")
  eq(pos_counts[12], 1, label .. " snapshot read PC12 exact")
  eq(pos_counts[16], 2, label .. " snapshot exit PC16 exact")
  local refs_expected = { 1, 4, 5, 9, 11, 12, 14, 15, 16, 26 }
  for i, s in ipairs(snaps) do
    eq(s.ref, refs_expected[i], label .. " snapshot ref exact sn=" .. (i - 1))
  end
  local fresh_in_map = 0
  for _, s in ipairs(snaps) do
    if type(s.ref) == "number" and s.ref > tnew_idx and
       snap_entry_has_ir(s, tnew_idx) then
      fresh_in_map = fresh_in_map + 1
    end
  end
  ck(fresh_in_map >= 1, label .. " post-TNEW snapshot captures fresh table")

  local changed = bc_changed(f, orig)
  eq(#changed, 1, label .. " exactly one bytecode patch")
  if #changed == 1 then
    eq(changed[1], 5, label .. " patch PC exact")
    eq(bc_op(orig[6]), 85, label .. " old loop opcode BC_LOOP")
    eq(bc_op(ju.funcbc(f, 5)), 87, label .. " new loop opcode BC_JLOOP")
  end
  for pc = 0, #orig - 1 do
    if pc ~= 5 then
      if bc_op(ju.funcbc(f, pc)) == 86 or
         bc_op(ju.funcbc(f, pc)) == 87 then
        ck(false, label .. " unexpected ILOOP/JLOOP patch at PC" .. pc)
      end
    end
  end
end
nojit(expect_table_alloc_trace_audit)

-- 1. Baseline canonical LXIR metadata for unchanged table_alloc_loop.
do
  local m = load_bench("table_alloc_loop")
  local m2 = load_bench("table_alloc_loop")
  local dump0 = string.dump(m.fn)
  local blob = assert(xi.dump(m.fn))
  eq(blob:sub(1, 4), "XIB1", "baseline blob magic XIB1")
  eq(#blob, 1381, "baseline canonical blob length")
  eq(xi.dump(m2.fn), blob, "baseline blob deterministic across loads")
  eq(string.dump(m2.fn), dump0, "baseline string.dump deterministic")
  local d = parse_blob(blob)
  eq(d.magic, 0x31424958, "baseline XIB1 magic field")
  eq(d.format, 2, "baseline XIB1 format 2")
  eq(d.version, 4, "baseline LXIR_VERSION=4")
  eq(d.flags, 0, "baseline serialized flags zero")
  eq(d.payload_len, #blob - 48, "baseline payload length")
  eq(d.end_off, #blob, "baseline layout exact end")
  eq(d.checksum, crc32(blob:sub(49)), "baseline CRC")
  eq(d.nb, 5, "baseline nblocks")
  eq(d.ni, 23, "baseline ninsns")
  eq(d.ndefs, 21, "baseline ndefs")
  eq(d.nloops, 1, "baseline one natural loop")
  eq(d.numparams, 1, "baseline one param")
  local tnew, ntsetb, ntgetb, ntsetv, ntgetv, ntdub = nil, 0, 0, 0, 0, 0
  local ntgets, ntsets, ncall, ngetuv, ntsetm = 0, 0, 0, 0, 0
  local access_pcs = {}
  for ii = 0, d.ni - 1 do
    local ins = blob_insn(blob, d, ii)
    if ins.op == 3 then tnew = ins
    elseif ins.op == 4 then ntdub = ntdub + 1
    elseif ins.op == 10 then ntsetb = ntsetb + 1; access_pcs[#access_pcs+1] = ins.srcpc
    elseif ins.op == 7 then ntgetb = ntgetb + 1; access_pcs[#access_pcs+1] = ins.srcpc
    elseif ins.op == 8 then ntsetv = ntsetv + 1
    elseif ins.op == 5 then ntgetv = ntgetv + 1
    elseif ins.op == 6 then ntgets = ntgets + 1
    elseif ins.op == 9 then ntsets = ntsets + 1
    elseif ins.op == 25 then ncall = ncall + 1
    elseif ins.op == 24 then ngetuv = ngetuv + 1
    elseif ins.op == 26 then ntsetm = ntsetm + 1 end
  end
  ck(tnew ~= nil, "baseline TNEW present")
  if tnew then
    eq(tnew.imm, 3, "baseline TNEW raw encoding asize3 hbits0")
    eq(tnew.srcpc, 6, "baseline TNEW source PC6")
    eq(tnew.def, 12, "baseline TNEW def12")
  end
  eq(ntsetb, 2, "baseline two TSETB stores")
  eq(ntgetb, 2, "baseline two TGETB forwarded reads")
  eq(ntsetv + ntgetv, 0, "baseline no V-key accesses")
  eq(ntdub, 0, "baseline no body TDUP")
  eq(ntgets + ntsets, 0, "baseline no string-key table ops")
  eq(ncall + ngetuv + ntsetm, 0, "baseline no calls/upvalues/TSETM")
  eq(#access_pcs, 4, "baseline four fixed array accesses")
  if #access_pcs == 4 then
    eq(access_pcs[1], 7, "baseline first store PC7")
    eq(access_pcs[2], 9, "baseline second store PC9")
    eq(access_pcs[3], 10, "baseline first read PC10")
    eq(access_pcs[4], 12, "baseline second read PC12")
  end
  local lp = blob_loop(blob, d, 0)
  eq(lp.loop_pc, 5, "baseline loop_pc5")
  eq(lp.entry_pc, 6, "baseline entry_pc6")
  eq(lp.flags, 1, "baseline loop flags XI_LOOP_SIMPLE")
  eq(blob_loop(blob, d, 0).header ~= blob_loop(blob, d, 0).latch, true,
     "baseline header/latch distinct")
end

-- 2. Unchanged table_alloc_loop M2 gate: zero fallback/deopt and exact
-- executed=1/xi_insns/checksums at n=0,1000,200000.
do
  local m0 = load_bench("table_alloc_loop")
  local d0 = string.dump(m0.fn)
  local b0 = xi.dump(m0.fn)
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local w0, e0 = xi.compile(m0.fn)
  ck(w0 ~= nil and e0 == nil, "M2 compile accepted: " .. tostring(e0))
  if w0 then
    eq(w0(0), 0, "M2 table_alloc n=0 exact")
    local s0 = xi.stats()
    eq(s0.fallbacks, 0, "M2 n=0 zero fallback")
    eq(s0.midfallbacks, 0, "M2 n=0 zero midfallback")
    eq(s0.deopts, 0, "M2 n=0 zero deopt")
    eq(s0.executed, 1, "M2 n=0 executed=1")
  end

  local m1 = load_bench("table_alloc_loop")
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local w1 = assert(xi.compile(m1.fn))
  eq(w1(1000), 1501500, "M2 table_alloc n=1000 checksum 1501500")
  local s1 = xi.stats()
  eq(s1.compiled, 1, "M2 n=1000 compiled=1")
  eq(s1.rejected, 0, "M2 n=1000 rejected=0")
  eq(s1.fallbacks, 0, "M2 n=1000 zero fallback")
  eq(s1.midfallbacks, 0, "M2 n=1000 zero midfallback")
  eq(s1.deopts, 0, "M2 n=1000 zero deopt")
  eq(s1.executed, 1, "M2 n=1000 executed=1")
  eq(s1.xi_insns, 19016, "M2 n=1000 xi_insns=19016")
  eq(ju.funcinfo(m1.fn).trace, 0, "M2 wrapper creates no JIT trace")

  local m2 = load_bench("table_alloc_loop")
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local w2 = assert(xi.compile(m2.fn))
  eq(w2(200000), 299580, "M2 table_alloc n=200000 checksum 299580")
  local s2 = xi.stats()
  eq(s2.fallbacks, 0, "M2 n=200000 zero fallback")
  eq(s2.midfallbacks, 0, "M2 n=200000 zero midfallback")
  eq(s2.deopts, 0, "M2 n=200000 zero deopt")
  eq(s2.executed, 1, "M2 n=200000 executed=1")
  eq(s2.xi_insns, 3800016, "M2 n=200000 xi_insns=3800016")
  eq(string.dump(m2.fn), d0, "M2 wrapper string.dump stable")
  eq(xi.dump(m2.fn), b0, "M2 wrapper xi.dump stable")

  for _, pt in ipairs({
      { 0, 0 }, { 1, 3 }, { 2, 9 }, { 100, 15150 }, { 101, 15150 + 303 },
      { 102, 15759 }, { 1000, 1501500 } }) do
    local mm = load_bench("table_alloc_loop")
    local ww = assert(xi.compile(mm.fn))
    eq(ww(pt[1]), pt[2], "M2 table_alloc point n=" .. pt[1])
  end
end

-- 3. Canonical preload positive roundtrip and metadata stability.
do
  local m = load_bench("table_alloc_loop")
  local blob = assert(xi.dump(m.fn))
  local dump0 = string.dump(m.fn)
  local g = load_bench("table_alloc_loop")
  local gd0 = string.dump(g.fn)
  local okp, pres = pcall(xi.preload, g.fn, blob)
  ck(okp == true and pres == true, "M9 preload positive roundtrip")
  eq(xi.dump(g.fn), blob, "M9 preloaded canonical dump exact")
  eq(string.dump(g.fn), gd0, "M9 preloaded string.dump unchanged")
  xi.jit.statsreset()
  local w, werr = xi.jit.compile(g.fn)
  ck(w ~= nil and werr == nil, "M9 preloaded compile accepted: " .. tostring(werr))
  local js = xi.jit.stats()
  eq(js.compile_attempts, 1, "M9 preload compile attempts=1")
  eq(js.compile_rejections, 0, "M9 preload compile rejections=0")
  eq(xi.dump(g.fn), blob, "M9 preload blob unchanged after compile")
  eq(string.dump(g.fn), dump0, "M9 preload string.dump unchanged after compile")
  if w then
    if jit_on then
      reset_hotcounts()
      local trig = 0
      while trig < 4096 and ju.funcinfo(g.fn).trace == 0 do
        eq(w(5), 45, "M9 preloaded warm result")
        trig = trig + 1
      end
      local js2 = xi.jit.stats()
      eq(js2.trace_built, 1, "M9 preloaded trace built=1")
      eq(js2.trace_aborts, 0, "M9 preloaded trace aborts=0")
      eq(w(1000), 1501500, "M9 preloaded n=1000 checksum")
    else
      eq(w(1000), 1501500, "M9 preloaded joff n=1000 checksum")
      eq(xi.jit.stats().trace_built, 0, "M9 preloaded joff trace_built=0")
      eq(ju.funcinfo(g.fn).trace, 0, "M9 preloaded joff no trace")
    end
  end
end

-- 4. Accepted shape variants: fixed array keys, reordered reads, same-key
-- rewrite, and constant numeric V-key accesses (KSHORT/TSETV/TGETV path).
do
  local variants = {
    { name = "three_reorder",
      body = "local t={i,i*2,i*3}; acc=acc+t[3]+t[1]+t[2]",
      n = 100, want = 30300 },
    { name = "same_key_rewrite",
      body = "local t={i}; t[1]=i*2; acc=acc+t[1]",
      n = 100, want = 10100 },
    { name = "kshort_mixed_vb",
      body = "local t={i,i*2}; local k=1; local j=2; t[k]=i*3; acc=acc+t[k]+t[j]",
      n = 100, want = 25250 },
  }
  for _, v in ipairs(variants) do
    local src = "return function(n)\nlocal i=1\nlocal acc=0\n" ..
      "while i<=n do\n" .. v.body .. "\ni=i+1\nend\nreturn acc % 1000000007\nend"
    local f = fresh(src, "m9_" .. v.name)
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
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local w, err = xi.jit.compile(f)
    ck(w ~= nil and err == nil, v.name .. " compile accepted: " .. tostring(err))
    if w then
      if jit_on then
        reset_hotcounts()
        local trig = 0
        while trig < 4096 and ju.funcinfo(f).trace == 0 do
          local got = w(5)
          ck(type(got) == "number", v.name .. " warm result numeric")
          trig = trig + 1
        end
        local js = xi.jit.stats()
        eq(js.trace_built, 1, v.name .. " one trace built")
        eq(js.trace_aborts, 0, v.name .. " zero trace aborts")
        eq(w(v.n), v.want, v.name .. " exact checksum")
        eq(ju.stats().aborted, 0, v.name .. " default JIT abort 0")
        eq(ju.stats().blacklisted, 0, v.name .. " default JIT blacklisted 0")
      else
        eq(w(v.n), v.want, v.name .. " joff exact checksum")
        eq(xi.jit.stats().trace_built, 0, v.name .. " joff no trace built")
        eq(ju.funcinfo(f).trace, 0, v.name .. " joff no trace attached")
      end
    end
  end
end

-- 5. Main XI JIT gate trace and -joff mode contract.
do
  local m = load_bench("table_alloc_loop")
  local f = m.fn
  local orig = bc_snap(f)
  local dump0 = string.dump(f)
  local blob0 = xi.dump(f)
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local c0 = ju.stats().compiled
  local w, err = xi.jit.compile(f)
  ck(w ~= nil and err == nil, "M9 JIT compile accepted: " .. tostring(err))
  local js0 = xi.jit.stats()
  eq(js0.compile_attempts, 1, "M9 compile attempts=1")
  eq(js0.compile_rejections, 0, "M9 compile rejections=0")
  eq(js0.trace_built, 0, "M9 compile builds no trace")
  eq(js0.trace_aborts, 0, "M9 compile no abort")
  eq(string.dump(f), dump0, "M9 string.dump stable after compile")
  eq(xi.dump(f), blob0, "M9 xi.dump stable after compile")
  if w then
    if jit_on then
      reset_hotcounts()
      local trig = 0
      while trig < 4096 and ju.funcinfo(f).trace == 0 do
        eq(w(5), 45, "M9 warm n=5 exact")
        trig = trig + 1
      end
      local tr = ju.funcinfo(f).trace
      ck(tr ~= 0, "M9 warm built root trace")
      local js1 = xi.jit.stats()
      eq(js1.trace_built, 1, "M9 trace_built=1")
      eq(js1.trace_aborts, 0, "M9 trace_aborts=0")
      eq(js1.compile_attempts, 1, "M9 attempts stable")
      eq(js1.compile_rejections, 0, "M9 rejections stable")
      eq(ju.stats().compiled, c0 + 1, "M9 exactly one compiled trace")
      eq(ju.stats().aborted, 0, "M9 default JIT aborted=0")
      eq(ju.stats().blacklisted, 0, "M9 default JIT blacklisted=0")
      eq(ju.stats().penalties, 0, "M9 default JIT penalties=0")
      local ti = ju.traceinfo(tr)
      ck(type(ti) == "table", "M9 traceinfo available")
      if type(ti) == "table" then
        expect_table_alloc_trace_audit(f, tr, ti, orig, "table_alloc")
      end
      local vms = ju.vmstats({ objects = false })
      ck((vms.jit.trace_count or 0) >= 1, "M9 vmstats trace_count present")
      ck((vms.jit.ir_instructions or 0) >= 32, "M9 vmstats ir present")
      ck((vms.jit.mcode_bytes or 0) >= 410, "M9 vmstats mcode present")
      local points = {
        { 0, 0 }, { 1, 3 }, { 2, 9 }, { 100, 15150 }, { 101, 15453 },
        { 102, 15759 }, { 1000, 1501500 }, { 200000, 299580 }
      }
      for _, pt in ipairs(points) do
        eq(w(pt[1]), pt[2], "M9 runtime point n=" .. pt[1])
        eq(w(pt[1]), m.expected(pt[1]), "M9 formula n=" .. pt[1])
      end
      local js2 = xi.jit.stats()
      eq(js2.trace_built, 1, "M9 big calls no new trace")
      eq(js2.trace_aborts, 0, "M9 big calls no abort")
      eq(ju.stats().compiled, c0 + 1, "M9 big calls no side trace")
      eq(ju.funcinfo(f).trace, tr, "M9 root trace stays attached")
      eq(ju.stats().aborted, 0, "M9 big calls default aborted=0")
      eq(ju.stats().blacklisted, 0, "M9 big calls default blacklisted=0")
      eq(ju.stats().penalties, 0, "M9 big calls default penalties=0")
      eq(string.dump(f), dump0, "M9 string.dump stable after trace")
      eq(xi.dump(f), blob0, "M9 xi.dump stable after trace")
    else
      local points = {
        { 0, 0 }, { 1, 3 }, { 2, 9 }, { 100, 15150 }, { 101, 15453 },
        { 102, 15759 }, { 1000, 1501500 }, { 200000, 299580 }
      }
      for _, pt in ipairs(points) do
        eq(w(pt[1]), pt[2], "M9 joff point n=" .. pt[1])
      end
      local js = xi.jit.stats()
      eq(js.compile_attempts, 1, "M9 joff compile attempts=1")
      eq(js.compile_rejections, 0, "M9 joff compile rejections=0")
      eq(js.trace_built, 0, "M9 joff trace_built=0")
      eq(js.trace_aborts, 0, "M9 joff trace_aborts=0")
      eq(ju.funcinfo(f).trace, 0, "M9 joff no trace attached")
      eq(ju.stats().compiled, c0, "M9 joff compiled counter unchanged")
      local changed = bc_changed(f, orig)
      eq(#changed, 0, "M9 joff no bytecode patch")
      for pc = 0, #orig - 1 do
        eq(bc_op(ju.funcbc(f, pc)), bc_op(orig[pc + 1]),
           "M9 joff opcode stable pc=" .. pc)
      end
      eq(string.dump(f), dump0, "M9 joff string.dump stable")
      eq(xi.dump(f), blob0, "M9 joff xi.dump stable")
    end
  end
end

-- 6. Guard exits, line hooks, forced GC, weak/finalizer checks, flush/rebuild,
-- and abort-shadow cleanup on the accepted workload family.
if jit_on then
  -- 6a. Guard exit parity (invalid loop-bound type) and no replay/side trace.
  do
    local m = load_bench("table_alloc_loop")
    local f = m.fn
    local orig = bc_snap(f)
    local dump0 = string.dump(f)
    local blob0 = xi.dump(f)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local w = assert(xi.jit.compile(f))
    reset_hotcounts()
    local trig = 0
    while trig < 4096 and ju.funcinfo(f).trace == 0 do
      eq(w(5), 45, "guard_exit warm")
      trig = trig + 1
    end
    local tr = ju.funcinfo(f).trace
    ck(tr ~= 0, "guard_exit trace attached")
    eq(w(0), 0, "guard_exit n=0")
    eq(w(-1), 0, "guard_exit n=-1")
    local oracle = load_bench("table_alloc_loop")
    nojit(oracle.fn)
    local okw, errw = pcall(w, "bad-n")
    local oko, erro = pcall(oracle.fn, "bad-n")
    eq(okw, oko, "guard_exit invalid status parity")
    eq(tostring(errw), tostring(erro), "guard_exit invalid error parity")
    local js = xi.jit.stats()
    eq(js.trace_built, 1, "guard_exit no new trace")
    eq(js.trace_aborts, 0, "guard_exit zero trace abort")
    eq(ju.stats().compiled, 1, "guard_exit no compiled side trace")
    eq(ju.stats().aborted, 0, "guard_exit default aborted=0")
    eq(ju.stats().blacklisted, 0, "guard_exit default blacklisted=0")
    eq(ju.stats().penalties, 0, "guard_exit default penalties=0")
    eq(ju.funcinfo(f).trace, tr, "guard_exit trace stays attached")
    eq(string.dump(f), dump0, "guard_exit dump stable")
    eq(xi.dump(f), blob0, "guard_exit blob stable")
    local changed = bc_changed(f, orig)
    eq(#changed, 1, "guard_exit single loop patch")
  end

  -- 6b. Debug line hook forces post-allocation/store guard exits/materialize.
  do
    local m = load_bench("table_alloc_loop")
    local f = m.fn
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local w = assert(xi.jit.compile(f))
    reset_hotcounts()
    local trig = 0
    while trig < 4096 and ju.funcinfo(f).trace == 0 do
      eq(w(5), 45, "line_hook warm")
      trig = trig + 1
    end
    local lines = 0
    local function hook() lines = lines + 1 end
    nojit(hook)
    debug.sethook(hook, "l")
    local ok1, v1 = pcall(w, 5)
    local ok2, v2 = pcall(w, 5)
    debug.sethook()
    ck(ok1 and ok2, "line_hook calls complete")
    eq(v1, 45, "line_hook first exit result")
    eq(v2, 45, "line_hook second exit result")
    ck(lines > 0, "line_hook triggered")
    eq(xi.jit.stats().trace_built, 1, "line_hook no new trace")
    eq(xi.jit.stats().trace_aborts, 0, "line_hook no abort")
    eq(ju.stats().aborted, 0, "line_hook default aborted=0")
    eq(ju.stats().penalties, 0, "line_hook default penalties=0")
    ck(ju.funcinfo(f).trace ~= 0, "line_hook trace remains")
  end

  -- 6c. Forced GC stress around accepted trace.
  do
    local m = load_bench("table_alloc_loop")
    local f = m.fn
    local dump0 = string.dump(f)
    local blob0 = xi.dump(f)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local w = assert(xi.jit.compile(f))
    reset_hotcounts()
    local trig = 0
    while trig < 4096 and ju.funcinfo(f).trace == 0 do
      eq(w(5), 45, "forced_gc warm")
      trig = trig + 1
    end
    local tr = ju.funcinfo(f).trace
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
    ck(gc_ok, "forced_gc exact checksums")
    eq(ju.funcinfo(f).trace, tr, "forced_gc trace stays attached")
    eq(xi.jit.stats().trace_aborts, 0, "forced_gc zero trace abort")
    eq(xi.jit.stats().trace_built, 1, "forced_gc one trace built")
    eq(ju.stats().compiled, 1, "forced_gc no side trace")
    eq(ju.stats().aborted, 0, "forced_gc default aborted=0")
    eq(ju.stats().blacklisted, 0, "forced_gc default blacklisted=0")
    eq(string.dump(f), dump0, "forced_gc dump stable")
    eq(xi.dump(f), blob0, "forced_gc blob stable")

    -- Weak-table/finalizer non-escape probe: no accepted local table escapes.
    local weak = setmetatable({}, { __mode = "v" })
    local sentinel = {}
    weak[1] = sentinel
    sentinel = nil
    collectgarbage("collect"); collectgarbage("collect")
    eq(weak[1], nil, "weak probe setup collected")
    local newproxy_fn = rawget(_G, "newproxy")
    local finalized = 0
    if type(newproxy_fn) == "function" then
      local proxy = newproxy_fn(true)
      local mt = getmetatable(proxy)
      mt.__gc = function() finalized = finalized + 1 end
      nojit(mt.__gc)
      proxy = nil
      collectgarbage("collect"); collectgarbage("collect")
      eq(finalized, 1, "finalizer probe setup ran once")
    end
    collectgarbage("collect")
    eq(w(1000), 1501500, "weak/finalizer accepted workload exact")
    collectgarbage("step", 100)
    eq(weak[1], nil, "weak probe no escaped fresh table")
    if type(newproxy_fn) == "function" then
      eq(finalized, 1, "finalizer not retained by accepted trace")
    end
    eq(ju.funcinfo(f).trace, tr, "weak/finalizer trace remains")
  end

  -- 6d. Flush/rebuild determinism and exact metadata.
  do
    local m = load_bench("table_alloc_loop")
    local f = m.fn
    local orig = bc_snap(f)
    local dump0 = string.dump(f)
    local blob0 = xi.dump(f)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local w = assert(xi.jit.compile(f))
    reset_hotcounts()
    local trig = 0
    while trig < 4096 and ju.funcinfo(f).trace == 0 do
      eq(w(5), 45, "rebuild warm1")
      trig = trig + 1
    end
    local tr1 = ju.funcinfo(f).trace
    ck(tr1 ~= 0, "rebuild first trace built")
    jitmod.flush(f)
    eq(ju.funcinfo(f).trace, 0, "rebuild flush clears trace")
    reset_hotcounts()
    trig = 0
    while trig < 4096 and ju.funcinfo(f).trace == 0 do
      eq(w(5), 45, "rebuild warm2")
      trig = trig + 1
    end
    local tr2 = ju.funcinfo(f).trace
    ck(tr2 ~= 0 and tr2 ~= tr1, "rebuild creates fresh trace")
    eq(xi.jit.stats().trace_built, 2, "rebuild trace_built=2")
    eq(xi.jit.stats().trace_aborts, 0, "rebuild zero abort")
    local ti = ju.traceinfo(tr2)
    if type(ti) == "table" then
      expect_table_alloc_trace_audit(f, tr2, ti, orig, "rebuild")
    end
    eq(w(1000), 1501500, "rebuild n=1000 exact")
    eq(string.dump(f), dump0, "rebuild dump stable")
    eq(xi.dump(f), blob0, "rebuild blob stable")
    eq(xi.jit.stats().trace_aborts, 0, "rebuild post-run zero abort")
    eq(ju.stats().aborted, 0, "rebuild default aborted=0")
    eq(ju.stats().blacklisted, 0, "rebuild default blacklisted=0")
  end

  -- 6e. Allocator-limit abort/shadow cleanup probe with post-abort fresh run.
  do
    local parts, reads = {}, {}
    for k = 1, 16 do parts[#parts + 1] = "i+" .. (k - 1) end
    for k = 1, 16 do reads[#reads + 1] = "t[" .. k .. "]" end
    local src = "return function(n)\n" ..
      " local i=1 local acc=0\n" ..
      " while i<=n do\n" ..
      "  local t={" .. table.concat(parts, ",") .. "}\n" ..
      "  acc=acc+" .. table.concat(reads, "+") .. "\n" ..
      "  i=i+1\n" ..
      " end\n" ..
      " return acc % 1000000007\n" ..
      "end"
    local function big_expected(n)
      local sum = 0
      for q = 1, n do
        for r = 0, 15 do sum = sum + q + r end
      end
      return sum % 1000000007
    end
    nojit(big_expected)
    for _, budget in ipairs({ 1024, 2048, 4096, 8192, 16384 }) do
      local bf = assert(loadstring(src, "=m9_abort_" .. budget))()
      xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
      local bw, be = xi.jit.compile(bf)
      ck(bw ~= nil and be == nil, "abort fixture compile accepted budget=" .. budget)
      if bw then
        reset_hotcounts()
        collectgarbage("collect")
        local cur = collectgarbage("allocated")
        collectgarbage("setallocatorlimit", cur + budget)
        local ok, _ = pcall(function()
          for _ = 1, 400 do bw(4) end
        end)
        collectgarbage("setallocatorlimit", 0)
        collectgarbage("collect")
        local pok, pv = pcall(bw, 7)
        ck(pok, "abort budget post-run ok budget=" .. budget)
        eq(pv, big_expected(7), "abort budget post-run exact budget=" .. budget)
        local _ = ok
        ck(type(xi.dump(bf)) == "string", "abort fixture blob readable budget=" .. budget)
      end
    end
    local nf = assert(loadstring(src, "=m9_abort_fresh"))()
    local nw, ne = xi.jit.compile(nf)
    ck(nw ~= nil and ne == nil, "abort post fresh compile accepted")
    if nw then
      reset_hotcounts()
      for k = 1, 200 do
        local n = (k % 5) + 1
        eq(nw(n), big_expected(n), "abort post fresh exact k=" .. k)
      end
      ck(ju.funcinfo(nf).trace ~= 0, "abort post fresh trace available")
    end
  end
end

-- 7. Negative shape fixtures: all reject pre-effect with retained legacy M8
-- eligibility literal (or exact lowerer/verifier error for coercion mix), no
-- trace, and M2 wrapper keeps original oracle semantics without duplicate
-- parameter-table store effects.
do
  local fixtures = {
    { name = "empty_ctor",
      body = "local t={}; t[1]=i; t[2]=i*2; acc=acc+t[1]+t[2]", bad = true },
    { name = "tdup_body",
      body = "local t={1,2}; acc=acc+t[1]+t[2]+i", bad = true },
    { name = "hash_ctor",
      body = "local t={x=i}; acc=acc+t.x", bad = true },
    { name = "string_key",
      body = "local t={i}; t.x=i; acc=acc+t.x", bad = true },
    { name = "dynamic_key",
      body = "local t={i}; local k=(i%2)+1; t[k]=i; acc=acc+t[k]", bad = true },
    { name = "escape_return",
      body = "local t={i}; acc=acc+t[1]; if i==n then return t end", bad = true },
    { name = "escape_param_store",
      body = "local t={i}; acc=acc+t[1]; out[1]=t", bad = true,
      out = { 0 }, need_out = true },
    { name = "table_value_store",
      body = "local t={i}; t[2]=t; acc=acc+t[1]", bad = true },
    { name = "branch_alloc",
      body = "local t={i}; if flag then acc=acc+t[1] else acc=acc+t[1] end",
      bad = true, flag = true },
    { name = "multi_tnew",
      body = "local t={i}; local u={i*2}; acc=acc+t[1]+u[1]", bad = true },
    { name = "nested_table",
      body = "local t={{i}}; acc=acc+t[1][1]", bad = true },
    { name = "untouched_read_nil",
      body = "local t={i,nil}; acc=acc+t[1]+t[2]", bad = true },
    { name = "v_ctor_hbits",
      body = "local t={[1.0]=i,[2.0]=i*2}; acc=acc+t[1.0]+t[2.0]",
      bad = true },
    { name = "param_store_with_tnew",
      body = "local t={i}; acc=acc+t[1]; out[1]=out[1]+1", bad = true,
      out = { 0 }, need_out = true },
    { name = "tnew_plus_string_coercion",
      body = "local t={i}; acc=acc+t[1] + \"1\"", bad = true,
      verifier_err = true },
  }
  for _, c in ipairs(fixtures) do
    local src = "return function(n,out,flag)\nlocal i=1\nlocal acc=0\n" ..
      "while i<=n do\n" .. c.body .. "\ni=i+1\nend\nreturn acc % 1000000007\nend"
    local f = fresh(src, "m9_neg_" .. c.name)
    local d0 = string.dump(f)
    local b0 = xi.dump(f)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local okc, w, err = pcall(xi.jit.compile, f)
    ck(okc and w == nil, c.name .. " compile rejected cleanly")
    ck(type(err) == "string" and #err > 0, c.name .. " error present")
    if c.verifier_err then
      ck(type(err) == "string" and err:match("^XI verify failed: bad arithmetic"),
         c.name .. " exact verifier arithmetic reject got=" .. tostring(err))
    else
      eq(err, LEGACY, c.name .. " exact retained M8 eligibility literal")
    end
    local js = xi.jit.stats()
    eq(js.compile_attempts, 1, c.name .. " attempts=1")
    eq(js.compile_rejections, 1, c.name .. " rejection counted")
    eq(js.trace_built, 0, c.name .. " no trace built")
    eq(js.trace_aborts, 0, c.name .. " no trace abort")
    eq(ju.funcinfo(f).trace, 0, c.name .. " no trace attached")
    eq(string.dump(f), d0, c.name .. " dump unchanged on reject")
    eq(xi.dump(f), b0, c.name .. " blob unchanged on reject")

    -- M2 wrapper must preserve oracle observables exactly once.
    local g = fresh(src, "m9_neg_m2_" .. c.name)
    local oracle = fresh(src, "m9_neg_oracle_" .. c.name)
    nojit(oracle)
    local out1 = c.out and { 0 } or nil
    local out2 = c.out and { 0 } or nil
    local flag = c.flag and 1 or 0
    local n = 5
    local ok_o, ro = pcall(oracle, n, out2, flag)
    xi.statsreset(); xi.jit.statsreset()
    local mw, me = xi.compile(g)
    if c.verifier_err and mw == nil then
      ck(me ~= nil, c.name .. " M2 compile also fails verifier shape")
    else
      ck(mw ~= nil and me == nil, c.name .. " M2 wrapper compile: " .. tostring(me))
      if mw then
        local ok_g, rg = pcall(mw, n, out1, flag)
        eq(ok_g, ok_o, c.name .. " M2 wrapper/oracle call status parity")
        if ok_o and ok_g then
          if type(ro) == "table" then
            ck(type(rg) == "table", c.name .. " returned table parity")
            if type(rg) == "table" then
              eq(rg[1], ro[1], c.name .. " returned table content parity")
              eq(rg[1], n, c.name .. " returned table value exact once")
            end
          else
            eq(rg, ro, c.name .. " M2 wrapper/oracle result parity")
          end
        else
          local function errnorm(e)
            return (tostring(e):gsub("^[^:]+:%d+: ", ""))
          end
          eq(errnorm(rg), errnorm(ro), c.name .. " M2 error parity")
        end
        if c.out then
          if ok_o and type(out2[1]) == "table" then
            ck(ok_g and type(out1[1]) == "table",
               c.name .. " out table value present")
            if ok_g and type(out1[1]) == "table" then
              eq(out1[1][1], out2[1][1], c.name .. " out table content parity")
              eq(out1[1][1], n, c.name .. " out table final field exact once")
            end
          else
            eq(out1[1], out2[1], c.name .. " out scalar effect exact once")
          end
        end
        eq(ju.funcinfo(g).trace, 0, c.name .. " M2 wrapper no JIT trace")
      end
    end
  end
end

-- 8. M8 revision-2 tracked effect-replay reproducer remains strictly entry
-- fallback with zero XI effects (call+parameter-table store noneligible shape).
do
  local src = [=[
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
  local oracle = assert(loadstring(src, "=m9_m8_oracle"))()
  nojit(oracle)
  local t2 = { 0, 0, 0, 0, 0 }
  local ro = oracle(t2, 5)
  local f = assert(loadstring(src, "=m9_m8_repro"))()
  local okj, jw, jerr = pcall(xi.jit.compile, f)
  ck(okj and jw == nil, "M8 repro jit.compile rejected")
  eq(jerr, LEGACY, "M8 repro exact retained eligibility literal")
  local before = xi.stats()
  local w, cerr = xi.compile(f)
  ck(w ~= nil and cerr == nil, "M8 repro xi.compile wrapper")
  if w then
    local t1 = { 0, 0, 0, 0, 0 }
    local res = w(t1, 5)
    eq(res, ro, "M8 repro result parity")
    eq(table.concat(t1, ","), table.concat(t2, ","),
       "M8 repro no duplicate store replay")
    eq(table.concat(t1, ","), "1,1,1,1,1", "M8 repro exact table")
    local s = xi.stats()
    eq((s.fallbacks or 0) - (before.fallbacks or 0), 1,
       "M8 repro fallbacks delta=1")
    eq((s.midfallbacks or 0) - (before.midfallbacks or 0), 0,
       "M8 repro midfallbacks delta=0")
    eq((s.deopts or 0) - (before.deopts or 0), 0,
       "M8 repro deopts delta=0")
    eq((s.executed or 0) - (before.executed or 0), 0,
       "M8 repro executed delta=0")
    eq((s.xi_insns or 0) - (before.xi_insns or 0), 0,
       "M8 repro xi_insns delta=0")
  end
end

-- 9. M6/M7/M8 and M5 regression checks: exact checksums, M2 zero fallback,
-- and accepted XI JIT trace/mcode preservation in the appropriate mode.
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
    -- M2 zero-fallback smoke.
    local mm = load_bench(r.name)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local mw, me = xi.compile(mm.fn)
    ck(mw ~= nil and me == nil, r.name .. " M2 compile accepted")
    if mw then
      local a = mm.make_args(r.n)
      local res = mw(a[1], a[2])
      eq(res, r.want, r.name .. " M2 checksum exact")
      local s = xi.stats()
      eq(s.fallbacks, 0, r.name .. " M2 zero fallback")
      eq(s.midfallbacks, 0, r.name .. " M2 zero midfallback")
      eq(s.deopts, 0, r.name .. " M2 zero deopt")
      eq(s.executed, 1, r.name .. " M2 executed=1")
      eq(s.xi_insns, r.m2_ins, r.name .. " M2 xi_insns exact")
      eq(ju.funcinfo(mm.fn).trace, 0, r.name .. " M2 wrapper no trace")
    end

    -- XI JIT acceptance and trace/mcode preservation.
    local mj = load_bench(r.name)
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local jw, je = xi.jit.compile(mj.fn)
    ck(jw ~= nil and je == nil, r.name .. " XI JIT compile accepted: " ..
       tostring(je))
    local js0 = xi.jit.stats()
    eq(js0.compile_attempts, 1, r.name .. " compile attempts=1")
    eq(js0.compile_rejections, 0, r.name .. " compile rejections=0")
    eq(js0.trace_built, 0, r.name .. " compile no trace")
    if jw then
      if jit_on then
        reset_hotcounts()
        local a = mj.make_args(r.n)
        local trig = 0
        while trig < 4096 and ju.funcinfo(mj.fn).trace == 0 do
          local got = jw(a[1], a[2])
          eq(got, r.want, r.name .. " M9 JIT warm checksum")
          trig = trig + 1
        end
        local tr = ju.funcinfo(mj.fn).trace
        ck(tr ~= 0, r.name .. " trace attached")
        local js = xi.jit.stats()
        eq(js.trace_built, 1, r.name .. " trace_built=1")
        eq(js.trace_aborts, 0, r.name .. " trace_aborts=0")
        if tr ~= 0 then
          local ti = ju.traceinfo(tr)
          if type(ti) == "table" then
            eq(ti.nins, r.ir, r.name .. " trace ir nins exact")
            eq(ti.linktype, "loop", r.name .. " trace loop link")
            eq(ti.link, tr, r.name .. " trace self link")
            local mcode = ju.tracemc(tr)
            if type(mcode) == "string" then
              eq(#mcode, r.mcode, r.name .. " trace mcode bytes exact")
            end
          else
            ck(false, r.name .. " traceinfo available")
          end
        end
        local a2 = mj.make_args(r.n)
        eq(jw(a2[1], a2[2]), r.want, r.name .. " traced checksum exact")
        eq(ju.stats().aborted, 0, r.name .. " default aborted=0")
        eq(ju.stats().blacklisted, 0, r.name .. " default blacklisted=0")
        eq(ju.stats().penalties, 0, r.name .. " default penalties=0")
        eq(xi.jit.stats().trace_built, 1, r.name .. " no side trace built")
        eq(xi.jit.stats().trace_aborts, 0, r.name .. " no trace abort")
      else
        local a = mj.make_args(r.n)
        eq(jw(a[1], a[2]), r.want, r.name .. " joff checksum exact")
        eq(xi.jit.stats().trace_built, 0, r.name .. " joff trace_built=0")
        eq(xi.jit.stats().trace_aborts, 0, r.name .. " joff abort=0")
        eq(ju.funcinfo(mj.fn).trace, 0, r.name .. " joff no trace")
        eq(ju.stats().compiled, 0, r.name .. " joff compiled=0")
      end
    end
  end
end

-- 10. Honest rejects and proto-flag rejects remain unchanged.
do
  local function reject_kind(name, want_substr)
    local m = load_bench(name)
    local d0 = string.dump(m.fn)
    local b0 = xi.dump(m.fn)
    xi.statsreset(); xi.jit.statsreset()
    local okc, w, err = pcall(xi.jit.compile, m.fn)
    ck(okc and w == nil, name .. " remains rejected")
    ck(type(err) == "string" and #err > 0, name .. " reject message present")
    if want_substr then
      ck(type(err) == "string" and err:find(want_substr, 1, true) ~= nil,
         name .. " reject reason exact got=" .. tostring(err))
    end
    local js = xi.jit.stats()
    eq(js.compile_attempts, 1, name .. " attempts=1")
    eq(js.compile_rejections, 1, name .. " rejections=1")
    eq(js.trace_built, 0, name .. " no trace built")
    eq(js.trace_aborts, 0, name .. " no abort")
    eq(ju.funcinfo(m.fn).trace, 0, name .. " no trace attached")
    eq(string.dump(m.fn), d0, name .. " dump unchanged")
    eq(xi.dump(m.fn), b0, name .. " blob unchanged")
  end
  reject_kind("string_ops_loop", "unsupported bytecode opcode")
  reject_kind("mixed_workload", "unsupported bytecode opcode")

  -- Proto flags (vararg) retain M8 proto rejection literal.
  local vararg_f = fresh("return function(n, ...)\nlocal i=1 local acc=0\nwhile i<=n do local t={i}; acc=acc+t[1]; i=i+1 end\nreturn acc\nend", "m9_vararg")
  xi.jit.statsreset()
  local okp, wp, perr = pcall(xi.jit.compile, vararg_f)
  ck(okp and wp == nil, "vararg proto rejected")
  eq(perr, PROTO_ERR, "vararg exact proto rejection literal")
  eq(xi.jit.stats().compile_rejections, 1, "vararg rejection counted")
  eq(xi.jit.stats().trace_built, 0, "vararg no trace")
end

-- 11. Preload/sidecar mutation negatives: malformed/forged body TNEW/key/
-- escape/TDUP must never attach into an accepted JIT trace.
do
  local m = load_bench("table_alloc_loop")
  local blob0 = assert(xi.dump(m.fn))
  local d = parse_blob(blob0)
  local tnew_i = find_ins(blob0, d, function(ins) return ins.op == 3 end)[1]
  local tdup_i = find_ins(blob0, d, function(ins) return ins.op == 4 end)[1]
  local ret_i = find_ins(blob0, d, function(ins) return ins.op == 31 end)[#find_ins(blob0, d, function(ins) return ins.op == 31 end)]
  local access_i = find_ins(blob0, d, function(ins)
    return ins.op == 10 or ins.op == 7
  end)[1]
  ck(tnew_i ~= nil, "mutation baseline TNEW instruction found")
  ck(access_i ~= nil, "mutation baseline B access found")
  ck(ret_i ~= nil, "mutation baseline RET1 found")

  local function expect_mut_reject(label, mut_blob)
    local g = load_bench("table_alloc_loop")
    local gd0 = string.dump(g.fn)
    local sb0 = xi.dump(g.fn)
    local okp, res, err = pcall(xi.preload, g.fn, mut_blob)
    if not okp or res ~= true then
      -- Preload rejected the malformed/forged blob: target remains baseline.
      ck(err ~= nil or res == nil, label .. " preload rejected cleanly")
      ck(type(err) == "string" and #err > 0, label .. " preload error present")
      eq(string.dump(g.fn), gd0, label .. " dump unchanged on reject")
      eq(xi.dump(g.fn), sb0, label .. " blob unchanged on reject")
      eq(ju.funcinfo(g.fn).trace, 0, label .. " no trace on preload reject")
    else
      -- Preload attached the mutated sidecar; JIT compile must reject it.
      eq(string.dump(g.fn), gd0, label .. " dump unchanged on sidecar attach")
      xi.jit.statsreset(); ju.statsreset()
      local okc, w, cerr = pcall(xi.jit.compile, g.fn)
      ck(okc and w == nil, label .. " compile rejected after preload attach")
      ck(type(cerr) == "string" and #cerr > 0, label .. " compile error present")
      eq(xi.jit.stats().trace_built, 0, label .. " no trace built")
      eq(ju.funcinfo(g.fn).trace, 0, label .. " no trace attached")
    end
  end
  nojit(expect_mut_reject)

  -- Payload length / CRC mutations must fail preload.
  local mut_len = fix_crc(wr32(blob0, 12, d.payload_len + 1))
  expect_mut_reject("M9 mut payload length", mut_len)
  local badcrc = blob0:sub(1, 48) ..
    string.char(bit.bxor(string.byte(blob0, 49), 1)) .. blob0:sub(50)
  expect_mut_reject("M9 mut CRC", badcrc)

  if tnew_i and access_i and ret_i then
    local tnew = blob_insn(blob0, d, tnew_i)
    local ret = blob_insn(blob0, d, ret_i)
    expect_mut_reject("M9 mut TNEW bad size 0xffffffff",
      mut_ins(blob0, d, tnew_i, 16, 0xffffffff))
    expect_mut_reject("M9 mut TNEW source PC loop",
      mut_ins(blob0, d, tnew_i, 20, blob_loop(blob0, d, 0).loop_pc))
    expect_mut_reject("M9 mut TNEW hbits=1 hash growth",
      mut_ins(blob0, d, tnew_i, 16, bit.bor(2048, 3)))
    expect_mut_reject("M9 mut out-of-capacity fixed key",
      mut_ins(blob0, d, access_i, 16, 255))
    expect_mut_reject("M9 mut TNEW returned escape",
      mut_ins(blob0, d, ret_i, 8, tnew.def))
    -- Body TNEW -> TDUP mutation with fixed CRC.
    local mut_tdup = fix_crc(wr32(blob0, d.ins_off + tnew_i * 28, 4))
    expect_mut_reject("M9 mut body TDUP", mut_tdup)
    local _ = ret
  end
  if tdup_i then
    ck(false, "unexpected baseline body TDUP instruction")
  end
end

-- 12. Seeded differential/property checks over accepted fixed-array shapes.
do
  for seed = 1, 5 do
    local nf = 2 + (seed % 5)
    local parts, reads = {}, {}
    for k = 1, nf do
      parts[#parts + 1] = string.format("i*%d+%d", seed + k, k)
    end
    for k = 1, nf do reads[#reads + 1] = "t[" .. k .. "]" end
    local rewrite = ""
    if seed % 2 == 1 then
      rewrite = string.format("t[2]=i*%d; ", seed + 13)
    elseif seed == 2 then
      rewrite = "local k=2; t[k]=i*17; "
    end
    local src = "return function(n)\nlocal i=1 local acc=0\n" ..
      "while i<=n do\n local t={" .. table.concat(parts, ",") .. "}\n " ..
      rewrite .. "acc=acc+" .. table.concat(reads, "+") .. "\n i=i+1\nend\n" ..
      "return acc % 1000000007\nend"
    local oracle = fresh(src, "m9_prop_oracle_" .. seed)
    nojit(oracle)
    local dut = fresh(src, "m9_prop_dut_" .. seed)
    local m2f = fresh(src, "m9_prop_m2_" .. seed)
    local want17 = oracle(17)
    local want100 = oracle(100)
    eq(oracle(17), want17, "prop oracle deterministic seed=" .. seed)

    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local mw, me = xi.compile(m2f)
    ck(mw ~= nil and me == nil, "prop M2 compile seed=" .. seed)
    if mw then
      eq(mw(17), want17, "prop M2 seed=" .. seed .. " n=17 exact")
      xi.statsreset(); xi.jit.statsreset()
      eq(mw(100), want100, "prop M2 seed=" .. seed .. " n=100 exact")
      local s = xi.stats()
      eq(s.fallbacks, 0, "prop M2 seed=" .. seed .. " zero fallback")
      eq(s.midfallbacks, 0, "prop M2 seed=" .. seed .. " zero midfallback")
      eq(s.deopts, 0, "prop M2 seed=" .. seed .. " zero deopt")
      eq(s.executed, 1, "prop M2 seed=" .. seed .. " executed=1")
    end

    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local jw, je = xi.jit.compile(dut)
    ck(jw ~= nil and je == nil, "prop JIT compile seed=" .. seed ..
       " err=" .. tostring(je))
    if jw then
      if jit_on then
        reset_hotcounts()
        local trig = 0
        while trig < 4096 and ju.funcinfo(dut).trace == 0 do
          local g5 = jw(5)
          ck(type(g5) == "number", "prop warm seed=" .. seed)
          trig = trig + 1
        end
        ck(ju.funcinfo(dut).trace ~= 0, "prop trace built seed=" .. seed)
        eq(jw(17), want17, "prop JIT seed=" .. seed .. " n=17 exact")
        eq(jw(100), want100, "prop JIT seed=" .. seed .. " n=100 exact")
        local js = xi.jit.stats()
        eq(js.trace_built, 1, "prop one trace seed=" .. seed)
        eq(js.trace_aborts, 0, "prop zero abort seed=" .. seed)
        eq(js.compile_rejections, 0, "prop zero reject seed=" .. seed)
        eq(ju.stats().aborted, 0, "prop default aborted=0 seed=" .. seed)
        eq(ju.stats().blacklisted, 0, "prop default blacklisted=0 seed=" .. seed)
      else
        eq(jw(17), want17, "prop joff seed=" .. seed .. " n=17 exact")
        eq(jw(100), want100, "prop joff seed=" .. seed .. " n=100 exact")
        eq(xi.jit.stats().trace_built, 0, "prop joff no trace seed=" .. seed)
        eq(ju.funcinfo(dut).trace, 0, "prop joff no trace attached seed=" .. seed)
      end
    end
  end
end

if failures == 0 then
  print("PASS xi_ssa_m9")
else
  print(string.format("FAIL xi_ssa_m9 checks=%d failures=%d", checks, failures))
  os.exit(1)
end
