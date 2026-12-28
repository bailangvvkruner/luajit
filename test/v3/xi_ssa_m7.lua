-- xi_ssa_m7.lua
--
-- W2 M7 implementation tests: official numeric-string arithmetic coercion in
-- the closed XI loop JIT (plus M6 store regression checks). Covers the
-- pre-registered fallback_coercion gate, accepted coercion shapes, exact
-- arithmetic-PC snapshots/guard ordering, post-store effect safety, error/
-- metamethod/GC/weak/lifecycle semantics, preload metadata mutations,
-- rejected shapes, and seeded differential fuzzing. Runs under default JIT
-- and V3_JIT_MODE=off.

local jitmod = require("jit")
local xi = require("jit.xi")
local ju = require("jit.util")
local bitm = require("bit")

local M7_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local PROTO_ERR = "prototype has unsupported flags for M8 JIT"
local unpack_fn = unpack or table.unpack

local fails = {}
local checks = 0
local function check(ok, msg)
  checks = checks + 1
  if not ok then fails[#fails + 1] = msg end
end
local function eq(got, want, msg)
  check(got == want, msg .. ": got " .. tostring(got) ..
                      " want " .. tostring(want))
end
local function fmt(v)
  if type(v) == "string" then return string.format("%q", v) end
  if type(v) == "number" then
    if v ~= v then return "nan" end
    if v == 0 and 1 / v < 0 then return "-0" end
    return string.format("%.17g", v)
  end
  return tostring(v)
end
local function fresh(src)
  local f, err = loadstring(src)
  if not f then error("bad test source: " .. tostring(err), 2) end
  return f()
end
local function A(...)
  local t = { ... }
  t.n = select("#", ...)
  return t
end
local function call_fn(f, a)
  return unpack_fn(a, 1, a.n or #a)
end
local function pack(...)
  return { n = select("#", ...), ... }
end
local function sorted_keys(t)
  local ks = {}
  for k in pairs(t) do ks[#ks + 1] = k end
  table.sort(ks, function(a, b)
    if type(a) == type(b) and (type(a) == "number" or type(a) == "string") then
      return a < b
    end
    return tostring(a) < tostring(b)
  end)
  return ks
end
local function tbl_sig(t, seen)
  if type(t) ~= "table" then return type(t) .. ":" .. fmt(t) end
  seen = seen or {}
  if seen[t] then return "<cycle>" end
  seen[t] = true
  local ks = sorted_keys(t)
  local out = { "table#" .. #ks .. "{" }
  for _, k in ipairs(ks) do
    local v = t[k]
    out[#out + 1] = type(k) .. ":" .. fmt(k) .. "=" ..
      (type(v) == "table" and tbl_sig(v, seen) or fmt(v))
  end
  out[#out + 1] = "}"
  seen[t] = nil
  return table.concat(out, ",")
end
local function same_table_contents(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  return tbl_sig(a) == tbl_sig(b)
end
local function val_sig(v)
  return type(v) == "table" and tbl_sig(v) or fmt(v)
end
local function result_sig(res)
  local out = { tostring(res[1]) }
  for i = 2, res.n do out[#out + 1] = val_sig(res[i]) end
  return table.concat(out, "|")
end
local function args_table_sig(a)
  local out = {}
  for i = 1, a.n or #a do
    local v = a[i]
    if type(v) == "table" then out[#out + 1] = tbl_sig(v) end
  end
  return table.concat(out, "||")
end
local function run_pair(label, w, oracle, mkargs)
  if type(mkargs) == "function" then jitmod.off(mkargs) end
  local a1, a2 = mkargs(), mkargs()
  local r1 = pack(pcall(w, unpack_fn(a1, 1, a1.n or #a1)))
  local r2 = pack(pcall(oracle, unpack_fn(a2, 1, a2.n or #a2)))
  check(r1[1] == r2[1], label .. ": pcall flag " .. tostring(r1[1]) ..
        " vs " .. tostring(r2[1]))
  if r1[1] and r2[1] then
    check(r1.n == r2.n, label .. ": result count " .. r1.n .. " vs " .. r2.n)
    for i = 2, math.min(r1.n, r2.n) do
      check(val_sig(r1[i]) == val_sig(r2[i]),
            label .. ": result[" .. (i - 1) .. "] " .. val_sig(r1[i]) ..
            " vs " .. val_sig(r2[i]))
    end
  else
    check(tostring(r1[2]) == tostring(r2[2]),
          label .. ": error " .. tostring(r1[2]) .. " vs " .. tostring(r2[2]))
  end
  for i = 1, math.min(a1.n or #a1, a2.n or #a2) do
    if type(a1[i]) == "table" and type(a2[i]) == "table" then
      check(tbl_sig(a1[i]) == tbl_sig(a2[i]),
            label .. ": mutated arg[" .. i .. "] differs")
    end
  end
  return r1, r2
end

local jit_on = jitmod.status()
local maininfo = debug.getinfo(1, "f")
local main_fn = maininfo and maininfo.func
if main_fn then jitmod.off(main_fn) end
local function nojit(f) jitmod.off(f); return f end
nojit(nojit)

local function bc_snapshot(f)
  local out = {}
  for pc = 0, 255 do
    local ins = ju.funcbc(f, pc)
    if ins == nil then break end
    out[pc + 1] = ins
  end
  return out
end
local function bc_equal(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end
local function count_jloop_patches(f)
  local bc = bc_snapshot(f)
  local patched, iloop = 0, 0
  for i = 1, #bc do
    local op = bitm.band(bc[i], 0xff)
    if op == 87 then patched = patched + 1 end
    if op == 86 then iloop = iloop + 1 end
  end
  return patched, iloop, bc
end
local function reset_hotcounts()
  if jitmod.status() then
    jitmod.off()
    jitmod.on()
  end
end
local function m2stats_copy()
  local s = xi.stats()
  return {
    compiled = s.compiled, rejected = s.rejected, fallbacks = s.fallbacks,
    executed = s.executed, xi_insns = s.xi_insns, reused = s.reused,
    midfallbacks = s.midfallbacks, deopts = s.deopts
  }
end
local function m2stats_equal(a, b)
  for k, v in pairs(a) do
    if b[k] ~= v then return false, k end
  end
  return true
end
local function jitstats_shape(label)
  local s = xi.jit.stats()
  for _, k in ipairs({ "compile_attempts", "compile_rejections",
                       "trace_built", "trace_aborts" }) do
    check(type(s[k]) == "number", label .. ": jit stats " .. k)
  end
  for k in pairs(s) do
    if type(s[k]) ~= "number" then
      check(false, label .. ": non-number jit stat " .. tostring(k))
    end
  end
  return s
end
local function stats_now() return xi.jit.stats() end
local function stats_delta_reset()
  xi.jit.statsreset()
end
nojit(check); nojit(eq); nojit(fresh); nojit(A); nojit(pack)
nojit(sorted_keys); nojit(tbl_sig); nojit(same_table_contents)

local function u32le(v)
  local b = {}
  for i = 0, 3 do
    b[#b + 1] = string.char(bitm.band(bitm.rshift(v, i * 8), 0xff))
  end
  return table.concat(b)
end
local function get_u32(s, off)
  local a, b, c, d = string.byte(s, off + 1, off + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end
local function put_u32(s, off, v)
  return s:sub(1, off) .. u32le(v) .. s:sub(off + 5)
end
local function crc32(s)
  local crc = 0xffffffff
  for i = 1, #s do
    crc = bitm.bxor(crc, string.byte(s, i))
    for _ = 1, 8 do
      local lsb = bitm.band(crc, 1)
      crc = bitm.rshift(crc, 1)
      if lsb ~= 0 then crc = bitm.bxor(crc, 0xedb88320) end
    end
  end
  return bitm.bxor(crc, 0xffffffff)
end
local function fix_crc(b) return put_u32(b, 16, crc32(b:sub(49))) end
local function sidecar_layout(blob, f)
  local nb = get_u32(blob, 52)
  local ni = get_u32(blob, 56)
  local np = get_u32(blob, 60)
  local na = get_u32(blob, 64)
  local npr = get_u32(blob, 68)
  local nc = get_u32(blob, 72)
  local ndefs = get_u32(blob, 76)
  local nop = get_u32(blob, 80)
  local nds = get_u32(blob, 84)
  local numparams = get_u32(blob, 28)
  local off_blocks = 92
  local off_insns = off_blocks + nb * 44
  local off_phis = off_insns + ni * 28
  local off_args = off_phis + np * 16
  local off_pred = off_args + na * 4
  local off_cons = off_pred + npr * 4
  local off_preq = off_cons + nc * 16 + nop * 4
  local off_dslots = off_preq + numparams
  local off_loops = off_dslots + nds * 8
  return {
    nb = nb, ni = ni, np = np, na = na, npr = npr, nc = nc,
    ndefs = ndefs, nop = nop, nds = nds, numparams = numparams,
    off_blocks = off_blocks, off_insns = off_insns, off_phis = off_phis,
    off_args = off_args, off_pred = off_pred, off_cons = off_cons,
    off_preq = off_preq, off_dslots = off_dslots, off_loops = off_loops,
  }
end
local function find_store_insn(blob, lay)
  for i = 0, lay.ni - 1 do
    local o = lay.off_insns + i * 28
    local op = get_u32(blob, o)
    local def = get_u32(blob, o + 4)
    if op >= 8 and op <= 10 and def == 0xffffffff then
      return o, i
    end
  end
end
local function find_loop_entry(blob, lay)
  local loff = lay.off_loops
  return get_u32(blob, loff + 8), get_u32(blob, loff + 12)
end
nojit(u32le); nojit(get_u32); nojit(put_u32); nojit(crc32); nojit(fix_crc)
nojit(sidecar_layout); nojit(find_store_insn); nojit(find_loop_entry)

-- ---------------------------------------------------------------------------
-- API/selftest/stats isolation

nojit(val_sig); nojit(result_sig); nojit(args_table_sig); nojit(run_pair)
nojit(bc_snapshot); nojit(bc_equal); nojit(count_jloop_patches)
nojit(reset_hotcounts); nojit(m2stats_copy); nojit(m2stats_equal)
nojit(jitstats_shape); nojit(stats_now); nojit(stats_delta_reset)

local function find_insns(blob, lay, pred)
  local out = {}
  for i = 0, lay.ni - 1 do
    local o = lay.off_insns + i * 28
    local op = get_u32(blob, o)
    if pred(op) then
      out[#out + 1] = {
        off = o, idx = i, op = op,
        a = get_u32(blob, o + 8), b = get_u32(blob, o + 12),
        imm = get_u32(blob, o + 16), srcpc = get_u32(blob, o + 20),
      }
    end
  end
  return out
end
local function find_first_arith(blob, lay)
  local xs = find_insns(blob, lay, function(op) return op >= 11 and op <= 15 end)
  return xs[1]
end
local function find_first_read(blob, lay)
  local xs = find_insns(blob, lay, function(op) return op == 5 or op == 6 or op == 7 end)
  return xs[1]
end
local function find_first_store(blob, lay)
  local xs = find_insns(blob, lay, function(op) return op >= 8 and op <= 10 end)
  return xs[1]
end
nojit(find_insns); nojit(find_first_arith); nojit(find_first_read); nojit(find_first_store)

-- M7 trace audit: official STRTO guard, arithmetic consumers, real snapshot
-- PCs, guard/effect ordering, no alloc/call/side-effect IR.
local function trace_m7_audit(label, f, opts)
  opts = opts or {}
  local fi = ju.funcinfo(f)
  local tr = fi.trace
  check(tr ~= 0, label .. ": expected attached trace")
  if tr == 0 then return nil end
  local ti = ju.traceinfo(tr)
  check(ti ~= nil, label .. ": traceinfo nil")
  if not ti then return nil end
  check(ti.linktype == "loop" and ti.link == tr,
        label .. ": expected loop-linked root trace")
  check(ti.nins > 0 and ti.nexit > 0, label .. ": empty trace")
  local nstrto, nstrto_guard, nstore, nalloc, nloopvm, narith = 0, 0, 0, 0, 0, 0
  local strto_idx, arith_idx = {}, {}
  local first_store_idx = nil
  for i = 1, ti.nins do
    local m, ot = ju.traceir(tr, i)
    local op = math.floor(ot / 256)
    local typ = ot % 256
    local isguard = bitm.band(typ, 0x80) ~= 0
    if op == 81 or op == 82 or op == 83 or op == 84 or
       op == 79 or op == 80 or op == 85 or op == 86 or op == 87 or
       op == 95 or op == 96 or op == 97 or op == 98 or op == 99 or
       op == 100 or op == 68 or op == 70 or op == 77 or op == 78 or
       op == 88 or op == 90 then
      nalloc = nalloc + 1
    end
    if op == 94 then
      nstrto = nstrto + 1
      if isguard then nstrto_guard = nstrto_guard + 1 end
      strto_idx[#strto_idx + 1] = i
    end
    if op >= 41 and op <= 45 then
      narith = narith + 1
      arith_idx[#arith_idx + 1] = i
    end
    if op == 74 or op == 75 or op == 88 or op == 15 or op == 16 then
      nstore = nstore + 1
      if first_store_idx == nil then first_store_idx = i end
    end
    if op == 17 then nloopvm = nloopvm + 1 end
  end
  if opts.require_strto ~= false then
    check(nstrto >= 1, label .. ": no IR_STRTO coerce")
    eq(nstrto, nstrto_guard, label .. ": STRTO must be guarded")
    for _, si in ipairs(strto_idx) do
      local found = false
      for _, ai in ipairs(arith_idx) do
        if ai > si then found = true; break end
      end
      check(found, label .. ": STRTO #" .. si .. " has no later arith")
    end
  end
  if opts.require_store then
    check(nstore >= 1, label .. ": no store IR in trace")
  end
  if opts.strto_after_store then
    check(first_store_idx ~= nil, label .. ": no first store index")
    check(#strto_idx >= 1, label .. ": no STRTO index")
    if first_store_idx and strto_idx[1] then
      check(strto_idx[1] > first_store_idx,
            label .. ": STRTO guard emitted before store")
    end
  end
  if opts.no_alloc ~= false then
    eq(nalloc, 0, label .. ": unexpected alloc/call IR")
  end
  check(nloopvm >= 1, label .. ": no IR_LOOP")
  local snap_pcs, nsnap = {}, 0
  for sn = 0, ti.nexit - 1 do
    local s, pos = ju.tracesnap(tr, sn, true)
    check(type(s) == "table", label .. ": bad snapshot " .. sn)
    if type(s) == "table" then
      check(type(pos) == "number" and pos >= 0, label .. ": bad snap pos")
      check(pos < opts.szbc, label .. ": snap pc out of range " .. tostring(pos))
      if opts.loop_pc and pos == opts.loop_pc then
        check(false, label .. ": snapshot at patched loop_pc")
      end
      snap_pcs[pos] = (snap_pcs[pos] or 0) + 1
      nsnap = nsnap + 1
    end
  end
  if opts.entry_pc then
    check(snap_pcs[opts.entry_pc] ~= nil,
          label .. ": missing entry snapshot pc " .. opts.entry_pc)
  end
  if opts.read_pc then
    check(snap_pcs[opts.read_pc] ~= nil,
          label .. ": missing table-read snapshot pc " .. opts.read_pc)
  end
  if opts.arith_pc then
    check(snap_pcs[opts.arith_pc] ~= nil,
          label .. ": missing arithmetic snapshot pc " .. opts.arith_pc)
  end
  if opts.store_pc then
    check(snap_pcs[opts.store_pc] ~= nil,
          label .. ": missing store snapshot pc " .. opts.store_pc)
    local maxp = -1
    for p in pairs(snap_pcs) do if p > maxp then maxp = p end end
    check(maxp > opts.store_pc,
          label .. ": no snapshot pc strictly after store pc " .. opts.store_pc)
  end
  if opts.assert_snap_positions then
    for _, p in ipairs(opts.assert_snap_positions) do
      check(snap_pcs[p] ~= nil, label .. ": expected snap pc " .. p)
    end
  end
  return ti, snap_pcs
end
nojit(trace_m7_audit)


local function compile_warm_m7(label, src, mkargs, opts)
  opts = opts or {}
  local want_trace = opts.want_trace ~= false
  local allow_clean = opts.allow_clean == true
  local f = fresh(src)
  local bc0 = bc_snapshot(f)
  local dump0 = string.dump(f)
  local m2_0 = m2stats_copy()
  local js0 = stats_now()
  local w, cerr = xi.jit.compile(f)
  check(w ~= nil and cerr == nil,
        label .. ": compile accepted expected, got " .. tostring(cerr))
  if not w then return nil end
  local js1 = stats_now()
  eq(js1.compile_attempts, js0.compile_attempts + 1,
     label .. ": compile attempts")
  eq(js1.compile_rejections, js0.compile_rejections,
     label .. ": compile should not reject")
  check(bc_equal(bc_snapshot(f), bc0) and string.dump(f) == dump0,
        label .. ": compile must leave bytecode/dump unchanged")
  do
    local same, why = m2stats_equal(m2stats_copy(), m2_0)
    check(same, label .. ": compile must not touch M2 counters" ..
          (why and (" (" .. why .. ")") or ""))
  end
  local oracle = fresh(src)
  nojit(oracle)
  if type(mkargs) == "function" then jitmod.off(mkargs) end
  if jit_on then
    reset_hotcounts()
    local trig = 0
    local function trig_one()
      local aa = mkargs()
      pcall(w, unpack_fn(aa, 1, aa.n or #aa))
      trig = trig + 1
    end
    nojit(trig_one)
    while trig < 3840 and ju.funcinfo(f).trace == 0 do
      trig_one()
      if allow_clean and not want_trace and
         stats_now().trace_aborts > js0.trace_aborts then
        break
      end
    end
  end
  local ok = true
  local calls = 0
  local function one()
    calls = calls + 1
    local r1, r2 = run_pair(label .. " warm#" .. calls, w, oracle, mkargs)
    if r1[1] ~= r2[1] then ok = false end
  end
  nojit(one)
  for _ = 1, 180 do
    if not ok then break end
    one()
  end
  local extra = 0
  while ok and jit_on and ju.funcinfo(f).trace == 0 and extra < 3840 do
    one()
    extra = extra + 1
    local st = stats_now()
    if allow_clean and not want_trace and
       st.trace_aborts > js0.trace_aborts then
      break
    end
  end
  check(ok, label .. ": differential during warm failed")
  local js2 = stats_now()
  local tr = ju.funcinfo(f).trace
  if jit_on then
    if want_trace then
      check(tr ~= 0, label .. ": expected trace attached")
      check(js2.trace_built > js0.trace_built,
            label .. ": expected trace_built delta")
      eq(js2.trace_aborts, js0.trace_aborts,
         label .. ": deterministic trace must not abort")
      local ti = ju.traceinfo(tr)
      check(ti ~= nil and ti.linktype == "loop" and ti.link == tr,
            label .. ": expected loop-linked root trace")
      local patched, iloop = count_jloop_patches(f)
      eq(patched, 1, label .. ": expected one BC_JLOOP patch")
      eq(iloop, 0, label .. ": unexpected BC_ILOOP patch")
      check(string.dump(f) == dump0, label .. ": dump changed unexpectedly")
      if opts.audit then
        local szbc = ju.funcinfo(f).bytecodes
        local blob = assert(xi.dump(f))
        local lay = sidecar_layout(blob, f)
        local read_insn = find_first_read(blob, lay)
        local arith_insn = find_first_arith(blob, lay)
        local store_insn = find_first_store(blob, lay)
        local loop_pc, entry_pc = find_loop_entry(blob, lay)
        trace_m7_audit(label, f, {
          szbc = szbc, loop_pc = opts.loop_pc or loop_pc,
          entry_pc = opts.entry_pc or entry_pc,
          read_pc = opts.read_pc or (read_insn and read_insn.srcpc),
          arith_pc = opts.arith_pc or (arith_insn and arith_insn.srcpc),
          store_pc = opts.store_pc or (store_insn and store_insn.srcpc),
          require_store = opts.require_store == true,
          strto_after_store = opts.strto_after_store == true,
          assert_snap_positions = opts.assert_snap_positions,
          no_alloc = true,
        })
      end
    elseif allow_clean then
      check(tr == 0, label .. ": expected no trace on clean abort")
      eq(js2.trace_built, js0.trace_built,
         label .. ": clean abort must not build a trace")
      check(js2.trace_aborts > js0.trace_aborts,
            label .. ": expected counted trace abort")
      local patched, iloop = count_jloop_patches(f)
      eq(patched, 0, label .. ": clean abort must not patch BC_JLOOP")
      check(iloop == 0 or iloop == 1,
            label .. ": unexpected penalty patch count")
      check(string.dump(f) == dump0,
            label .. ": clean abort changed dump")
      check(js2.compile_rejections == js1.compile_rejections,
            label .. ": runtime clean abort counted as rejection")
    else
      check(false, label .. ": expected trace but got none")
    end
  else
    check(tr == 0, label .. ": -joff must not attach trace")
    eq(js2.trace_built, js0.trace_built, label .. ": -joff trace_built")
    eq(js2.trace_aborts, js0.trace_aborts, label .. ": -joff trace_aborts")
    local patched, iloop = count_jloop_patches(f)
    eq(patched, 0, label .. ": -joff patched BC_JLOOP")
    eq(iloop, 0, label .. ": -joff BC_ILOOP")
    check(bc_equal(bc_snapshot(f), bc0), label .. ": -joff changed bytecode")
    check(string.dump(f) == dump0, label .. ": -joff changed dump")
  end
  return f, w, oracle, { js0 = js0, js1 = js2, trace = tr, calls = calls }
end
nojit(compile_warm_m7)

-- ---------------------------------------------------------------------------
-- API/selftest/stats isolation
-- ---------------------------------------------------------------------------
do
  check(jitmod.xi == xi, "module identity")
  check(xi.jit and type(xi.jit.compile) == "function", "xi.jit API")
  check(xi._verify_selftest() == true, "M7 verifier selftest")
  xi.jit.statsreset()
  local z = jitstats_shape("reset")
  eq(z.compile_attempts, 0, "reset attempts")
  eq(z.compile_rejections, 0, "reset rejections")
  eq(z.trace_built, 0, "reset trace_built")
  eq(z.trace_aborts, 0, "reset trace_aborts")
end

-- ---------------------------------------------------------------------------
-- Pre-registered M7 gate: v3/bench/fallback_coercion.lua
-- ---------------------------------------------------------------------------
do
  local Mmod = assert(loadfile("v3/bench/fallback_coercion.lua"))()
  local f = Mmod.fn
  nojit(Mmod.make_args); nojit(Mmod.expected)
  eq(Mmod.expected(1000), 500500, "gate expected smoke")
  eq(Mmod.expected(500000), 249125, "gate expected timing")
  eq(Mmod.expected(0), 0, "gate expected n=0")
  eq(Mmod.expected(1), 1, "gate expected n=1")
  eq(Mmod.expected(100), 5050, "gate expected n=100")
  local bc0 = bc_snapshot(f)
  local dump0 = string.dump(f)
  local blob0 = assert(xi.dump(f))
  check(blob0:sub(1, 4) == "XIB1", "gate sidecar magic")
  eq(get_u32(blob0, 4), 2, "gate XIB1 format 2")
  eq(get_u32(blob0, 8), 4, "gate LXIR version 4")
  eq(get_u32(blob0, 36), 0, "gate serialized flags zero")
  eq(xi.dump(f), blob0, "gate sidecar deterministic")
  local lay = sidecar_layout(blob0, f)
  local loop_pc, entry_pc = find_loop_entry(blob0, lay)
  local read_insn = find_first_read(blob0, lay)
  local arith_insn = find_first_arith(blob0, lay)
  check(read_insn ~= nil and arith_insn ~= nil,
        "gate sidecar has TGETV and ADD")
  check(loop_pc < entry_pc, "gate loop metadata order")
  if read_insn and arith_insn then
    check(read_insn.srcpc >= entry_pc, "gate read pc in loop body")
    check(arith_insn.srcpc > read_insn.srcpc, "gate arithmetic follows read")
    check(arith_insn.srcpc < ju.funcinfo(f).bytecodes,
          "gate arithmetic pc in proto range")
  end
  -- M2 gate: numeric-string coercion succeeds with zero fallback/deopt and
  -- genuinely zero default-JIT trace abort/blacklist/penalty counters.
  do
    local m2f = assert(loadfile("v3/bench/fallback_coercion.lua"))().fn
    local m2args = Mmod.make_args(1000)
    xi.statsreset(); xi.jit.statsreset()
    if type(ju.statsreset) == "function" then pcall(ju.statsreset) end
    local m2w, m2err = xi.compile(m2f)
    check(m2w ~= nil and m2err == nil,
          "gate M2 compile accepted: " .. tostring(m2err))
    if m2w then
      eq(m2w(m2args[1], m2args[2]), 500500, "gate M2 smoke checksum")
      local s = xi.stats()
      eq(s.compiled, 1, "gate M2 compiled")
      eq(s.rejected, 0, "gate M2 rejected")
      eq(s.fallbacks, 0, "gate M2 fallbacks")
      eq(s.midfallbacks, 0, "gate M2 midfallbacks")
      eq(s.deopts, 0, "gate M2 deopts")
      eq(s.executed, 1, "gate M2 executed")
      check(s.xi_insns > 14, "gate M2 xi_insns grows beyond M6 baseline")
      local jst = xi.jit.stats()
      eq(jst.trace_aborts, 0, "gate M2 xi.jit trace_aborts")
      if type(ju.stats) == "function" then
        local js = ju.stats()
        if type(js) == "table" then
          if js.aborted ~= nil then eq(js.aborted, 0, "gate M2 jit aborted") end
          if js.blacklisted ~= nil then
            eq(js.blacklisted, 0, "gate M2 jit blacklisted")
          end
          if js.penalties ~= nil then
            eq(js.penalties, 0, "gate M2 jit penalties")
          end
        end
      end
      for _, n in ipairs({ 0, 1, 100 }) do
        local aa = Mmod.make_args(n)
        eq(m2w(aa[1], aa[2]), Mmod.expected(n), "gate M2 n=" .. n)
      end
    end
  end
  local js0 = stats_now()
  if type(ju.statsreset) == "function" then pcall(ju.statsreset) end
  local c0 = type(ju.stats) == "function" and ju.stats().compiled or 0
  local m2_before = m2stats_copy()
  local w, cerr = xi.jit.compile(f)
  check(w ~= nil and cerr == nil, "gate compile accepted: " .. tostring(cerr))
  if w then
    local js1 = stats_now()
    eq(js1.compile_attempts, js0.compile_attempts + 1, "gate compile attempts")
    eq(js1.compile_rejections, js0.compile_rejections, "gate no rejection")
    check(bc_equal(bc_snapshot(f), bc0) and string.dump(f) == dump0,
          "gate compile leaves bytecode/dump")
    local m2ok, m2why = m2stats_equal(m2stats_copy(), m2_before)
    check(m2ok, "gate compile leaves M2 stats" ..
          (m2why and (" (" .. m2why .. ")") or ""))
    local orig = assert(loadfile("v3/bench/fallback_coercion.lua"))().fn
    nojit(orig)
    local t1000 = Mmod.make_args(1000)
    if jit_on then
      reset_hotcounts()
      local trig = 0
      local function gate_one()
        pcall(w, t1000[1], t1000[2])
        trig = trig + 1
      end
      nojit(gate_one)
      while trig < 3840 and ju.funcinfo(f).trace == 0 do gate_one() end
      local tr = ju.funcinfo(f).trace
      check(tr ~= 0, "gate expected attached trace")
      local js2 = stats_now()
      eq(js2.compile_attempts, js0.compile_attempts + 1, "gate final attempts")
      eq(js2.compile_rejections, js0.compile_rejections, "gate final rejections")
      eq(js2.trace_built, js0.trace_built + 1, "gate one trace built")
      eq(js2.trace_aborts, js0.trace_aborts, "gate no trace abort")
      if type(ju.stats) == "function" then
        eq(ju.stats().compiled - c0, 1, "gate exactly one root trace")
      end
      if tr ~= 0 then
        local ti = ju.traceinfo(tr)
        check(ti ~= nil and ti.linktype == "loop" and ti.link == tr,
              "gate link loop root")
        local patched, iloop = count_jloop_patches(f)
        eq(patched, 1, "gate one BC_JLOOP patch")
        eq(iloop, 0, "gate no BC_ILOOP patch")
        check(string.dump(f) == dump0, "gate dump stable after trace")
        trace_m7_audit("gate", f, {
          szbc = ju.funcinfo(f).bytecodes,
          loop_pc = loop_pc, entry_pc = entry_pc,
          read_pc = read_insn and read_insn.srcpc,
          arith_pc = arith_insn and arith_insn.srcpc,
          require_store = false, require_strto = true,
          assert_snap_positions = {
            entry_pc,
            read_insn and read_insn.srcpc,
            arith_insn and arith_insn.srcpc,
          },
          no_alloc = true,
        })
      end
    else
      local js2 = stats_now()
      eq(js2.compile_attempts, js0.compile_attempts + 1, "gate -joff attempts")
      eq(js2.compile_rejections, js0.compile_rejections, "gate -joff rejections")
      eq(js2.trace_built, js0.trace_built, "gate -joff no trace_built")
      eq(js2.trace_aborts, js0.trace_aborts, "gate -joff no trace abort")
      local patched, iloop = count_jloop_patches(f)
      eq(patched, 0, "gate -joff no JLOOP patch")
      eq(iloop, 0, "gate -joff no ILOOP patch")
      check(bc_equal(bc_snapshot(f), bc0), "gate -joff bytecode stable")
      check(string.dump(f) == dump0, "gate -joff dump stable")
    end
    for _, pair in ipairs({ { 0, 0 }, { 1, 1 }, { 100, 5050 },
                            { 1000, 500500 }, { 500000, 249125 } }) do
      local n, want = pair[1], pair[2]
      local aa = Mmod.make_args(n)
      local got = w(aa[1], aa[2])
      check(got == want, "gate XI JIT n=" .. n .. " got " .. tostring(got) ..
            " want " .. tostring(want))
      local ao = Mmod.make_args(n)
      local ogot = orig(ao[1], ao[2])
      check(ogot == want, "gate oracle n=" .. n .. " got " .. tostring(ogot) ..
            " want " .. tostring(want))
    end
    for i = 1, 20 do
      local n = (i % 3 == 0) and 100 or 1000
      local want = Mmod.expected(n)
      local mk = function() return Mmod.make_args(n) end
      jitmod.off(mk)
      local r1, r2 = run_pair("gate diff#" .. i, w, orig, mk)
      check(r1[1] == true and r2[1] == true, "gate differential pcall")
      check(r1[2] == want and r2[2] == want, "gate differential checksum")
    end
    local jsf = stats_now()
    if jit_on then
      eq(jsf.trace_built, js0.trace_built + 1, "gate a single trace total")
      eq(jsf.trace_aborts, js0.trace_aborts, "gate no abort total")
    end
  end
end


local function trace_op_count(f, want_op)
  local tr = ju.funcinfo(f).trace
  if tr == 0 then return -1 end
  local ti = ju.traceinfo(tr)
  local n = 0
  for i = 1, ti.nins do
    local _, ot = ju.traceir(tr, i)
    if math.floor(ot / 256) == want_op then n = n + 1 end
  end
  return n
end
nojit(trace_op_count)

-- ---------------------------------------------------------------------------
-- Accepted M7 numeric-string coercion shapes (all loop traces)
-- ---------------------------------------------------------------------------
local function mk_strings(vals)
  return function()
    local t = {}
    for i = 1, #vals do t[i] = vals[i] end
    return { t, #vals }
  end
end
nojit(mk_strings)
local seq = {}
for i = 1, 8 do seq[i] = tostring(i) end
local seq_mk = mk_strings(seq)

do
  local f, w = compile_warm_m7("m7 add string load", [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t[i] i = i + 1 end
      return acc
    end]], seq_mk, { audit = true })
  if f then
    for i = 1, 20 do run_pair("m7 add diff", w, fresh([[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + t[i] i = i + 1 end
        return acc
      end]]), seq_mk) end
    if jit_on then check(trace_op_count(f, 94) >= 1, "m7 add has STRTO") end
  end
end

do
  local f, w = compile_warm_m7("m7 sub string load", [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc - t[i] i = i + 1 end
      return acc
    end]], seq_mk, { audit = true })
  if f then
    local r, _ = run_pair("m7 sub exact", w, fresh([[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc - t[i] i = i + 1 end
        return acc
      end]]), seq_mk)
    check(r[1] and r[2] == -36, "m7 sub result")
    if jit_on then check(trace_op_count(f, 94) >= 1, "m7 sub has STRTO") end
  end
end

do
  local f, w = compile_warm_m7("m7 mul string load", [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t[i] * 2 i = i + 1 end
      return acc
    end]], seq_mk, { audit = true })
  if f then
    local r, _ = run_pair("m7 mul exact", w, fresh([[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + t[i] * 2 i = i + 1 end
        return acc
      end]]), seq_mk)
    check(r[1] and r[2] == 72, "m7 mul result")
    if jit_on then check(trace_op_count(f, 94) >= 1, "m7 mul has STRTO") end
  end
end

do
  local dmk = mk_strings({ "2", "4", "8" })
  local f, w = compile_warm_m7("m7 div string load", [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t[i] / 2 i = i + 1 end
      return acc
    end]], dmk, { audit = true })
  if f then
    local r, _ = run_pair("m7 div exact", w, fresh([[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + t[i] / 2 i = i + 1 end
        return acc
      end]]), dmk)
    check(r[1] and r[2] == 7, "m7 div result")
    if jit_on then check(trace_op_count(f, 94) >= 1, "m7 div has STRTO") end
  end
end

do
  local mmk = mk_strings({ "7", "8" })
  local f, w = compile_warm_m7("m7 mod string load", [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t[i] % 5 i = i + 1 end
      return acc
    end]], mmk, { audit = true })
  if f then
    local r, _ = run_pair("m7 mod exact", w, fresh([[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + t[i] % 5 i = i + 1 end
        return acc
      end]]), mmk)
    check(r[1] and r[2] == 5, "m7 mod result")
    if jit_on then check(trace_op_count(f, 94) >= 1, "m7 mod has STRTO") end
  end
end

do
  local f, w = compile_warm_m7("m7 mov alias string load", [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do
        local v = t[i]
        local u = v
        acc = acc + u
        i = i + 1
      end
      return acc
    end]], seq_mk, { audit = true })
  if f then
    local r, _ = run_pair("m7 mov alias exact", w, fresh([[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do
          local v = t[i] local u = v
          acc = acc + u i = i + 1
        end
        return acc
      end]]), seq_mk)
    check(r[1] and r[2] == 36, "m7 mov alias result")
    if jit_on then check(trace_op_count(f, 94) >= 1, "m7 mov alias has STRTO") end
  end
end

do
  local tmk = function() return { { x = "2" }, 5 } end
  local f, w = compile_warm_m7("m7 tgets string load", [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t.x i = i + 1 end
      return acc
    end]], tmk, { audit = true })
  if f then
    local r, _ = run_pair("m7 tgets exact", w, fresh([[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + t.x i = i + 1 end
        return acc
      end]]), tmk)
    check(r[1] and r[2] == 10, "m7 tgets result")
    if jit_on then check(trace_op_count(f, 94) >= 1, "m7 tgets has STRTO") end
  end
end

do
  local tmk = function() return { { "4" }, 5 } end
  local f, w = compile_warm_m7("m7 tgetb string load", [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t[1] i = i + 1 end
      return acc
    end]], tmk, { audit = true })
  if f then
    local r, _ = run_pair("m7 tgetb exact", w, fresh([[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + t[1] i = i + 1 end
        return acc
      end]]), tmk)
    check(r[1] and r[2] == 20, "m7 tgetb result")
    if jit_on then check(trace_op_count(f, 94) >= 1, "m7 tgetb has STRTO") end
  end
end

do
  local branch_src = [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do
        if i <= 4 then acc = acc + t[i] end
        i = i + 1
      end
      return acc
    end]]
  local f, w = compile_warm_m7("m7 branch arm string load", branch_src,
    seq_mk)
  if f then
    for i = 1, 12 do
      run_pair("m7 branch arm string diff", w, fresh(branch_src), seq_mk)
    end
  end
end

do
  local both_src = [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do
        local x = t[i]
        if i <= 4 then acc = acc + x else acc = acc - x end
        i = i + 1
      end
      return acc
    end]]
  local f, w = compile_warm_m7("m7 branch both arms string load", both_src,
    seq_mk)
  if f then
    for i = 1, 12 do
      run_pair("m7 branch both arms string diff", w, fresh(both_src), seq_mk)
    end
    if jit_on then
      check(trace_op_count(f, 94) >= 1, "m7 branch both arms has STRTO")
      local blob = assert(xi.dump(f))
      local lay = sidecar_layout(blob, f)
      local loop_pc, entry_pc = find_loop_entry(blob, lay)
      trace_m7_audit("m7 branch both arms audit", f, {
        szbc = ju.funcinfo(f).bytecodes, loop_pc = loop_pc,
        entry_pc = entry_pc, require_strto = true, no_alloc = true,
      })
    end
  end
end

do
  local smk = function()
    local t, u = {}, {}
    for i = 1, 4 do t[i] = tostring(i); u[i] = tostring(i + 10) end
    return { t, u, 4 }
  end
  local f, w = compile_warm_m7("m7 both string load", [[
    return function(t, u, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + (t[i] + u[i]) i = i + 1 end
      return acc
    end]], smk, { audit = true })
  if f then
    local r, _ = run_pair("m7 both exact", w, fresh([[
      return function(t, u, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + (t[i] + u[i]) i = i + 1 end
        return acc
      end]]), smk)
    check(r[1] and r[2] == 60, "m7 both strings result")
    if jit_on then check(trace_op_count(f, 94) >= 2, "m7 both strings STRTO count") end
  end
end

-- Store-then-string-load arithmetic: completed store precedes the coercion
-- guard and all post-store exit snapshots must point strictly after the store.
do
  local stmk = function()
    local t, s = {}, {}
    for i = 1, 8 do s[i] = tostring(i) end
    return { t, s, 8 }
  end
  local src = [[
    return function(t, s, n)
      local i = 1 local acc = 0
      while i <= n do
        t[i] = i
        acc = acc + s[i]
        i = i + 1
      end
      return t, acc
    end]]
  local f, w = compile_warm_m7("m7 store then string", src, stmk,
    { audit = true, require_store = true, strto_after_store = true })
  if f then
    local r, _ = run_pair("m7 store then string exact", w, fresh(src), stmk)
    check(r[1] and type(r[2]) == "table" and r[3] == 36,
          "m7 store then string result")
    check(r[2][1] == 1 and r[2][8] == 8 and #r[2] == 8,
          "m7 store then string table")
    local blob = assert(xi.dump(f))
    local lay = sidecar_layout(blob, f)
    local si = find_first_store(blob, lay)
    local ai = find_first_arith(blob, lay)
    local ri = find_first_read(blob, lay)
    check(si and ai and ri, "m7 store fixture sidecar insns")
    if si and ai then
      check(ai.srcpc > si.srcpc, "m7 post-store arithmetic pc > store pc")
    end
    if jit_on then
      trace_m7_audit("m7 store then string re-audit", f, {
        szbc = ju.funcinfo(f).bytecodes,
        loop_pc = select(1, find_loop_entry(blob, lay)),
        entry_pc = select(2, find_loop_entry(blob, lay)),
        read_pc = ri and ri.srcpc, arith_pc = ai and ai.srcpc,
        store_pc = si and si.srcpc,
        require_store = true, require_strto = true,
        strto_after_store = true, no_alloc = true,
      })
    end
  end
end

-- Numeric table values keep the M6/M4 fast path without STRTO conversion.
do
  local nmk = function()
    local t = {}
    for i = 1, 8 do t[i] = i end
    return { t, 8 }
  end
  local f = fresh([[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t[i] i = i + 1 end
      return acc
    end]])
  local w, cerr = xi.jit.compile(f)
  check(w ~= nil and cerr == nil, "numeric load compile accepted: " .. tostring(cerr))
  if w then
    reset_hotcounts()
    local trig = 0
    local function one()
      local aa = nmk()
      pcall(w, aa[1], aa[2])
      trig = trig + 1
    end
    nojit(one)
    while trig < 3840 and ju.funcinfo(f).trace == 0 do one() end
    check(jit_on and ju.funcinfo(f).trace ~= 0 or not jit_on,
          "numeric load trace parity")
    if jit_on then
      check(trace_op_count(f, 94) == 0, "numeric fast path has no STRTO")
      local r, _ = run_pair("numeric fast path", w, fresh([[
        return function(t, n)
          local i = 1 local acc = 0
          while i <= n do acc = acc + t[i] i = i + 1 end
          return acc
        end]]), nmk)
      check(r[1] and r[2] == 36, "numeric fast path result")
    end
  end
end

-- Mixed numeric/string table values: no strict trace assumption, exact
-- differential under both default JIT and -joff.
do
  local mixed_mk = function()
    local t = { 1, "2", 3, "4", 5 }
    return { t, 5 }
  end
  local src = [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t[i] i = i + 1 end
      return acc
    end]]
  local f = fresh(src)
  local oracle = fresh(src); nojit(oracle)
  local w, cerr = xi.jit.compile(f)
  check(w ~= nil and cerr == nil, "mixed value types compile: " .. tostring(cerr))
  if w then
    for i = 1, 120 do run_pair("mixed value types#" .. i, w, oracle, mixed_mk) end
    local r, _ = run_pair("mixed value types exact", w, oracle, mixed_mk)
    check(r[1] and r[2] == 15, "mixed value types result")
  end
end


-- ---------------------------------------------------------------------------
-- Numeric-string semantics vs original bytecode oracle: errors, metamethods,
-- edge parser corpus, and runtime type/metatable changes after trace build.
-- ---------------------------------------------------------------------------
do
  local read_src = [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t[i] i = i + 1 end
      return acc
    end
  ]]
  local function mk_table(n, repl_idx, repl_val)
    local t = {}
    for i = 1, n do
      if i == repl_idx then t[i] = repl_val else t[i] = tostring(i) end
    end
    return { t, n }
  end
  nojit(mk_table)
  local mkt = function() return mk_table(8) end
  local f, w = compile_warm_m7("m7 runtime read", read_src, mkt, { audit = false })
  if f then
    local orig = fresh(read_src); nojit(orig)
    local tr0 = ju.funcinfo(f).trace
    if jit_on then check(tr0 ~= 0, "runtime read trace built") end
    -- Nonnumeric string: exact original arithmetic error, trace exits at the
    -- arithmetic source PC, table unchanged, completed work is not replayed.
    for _, case in ipairs({ { 3, "abc" }, { 5, "not-a-number" },
                            { 8, " " }, { 1, "" } }) do
      local mk = function() return mk_table(8, case[1], case[2]) end
      local r1, r2 = run_pair("nonnumeric " .. tostring(case[1]), w, orig, mk)
      check(r1[1] == false and r2[1] == false, "nonnumeric errors")
      if not r1[1] and not r2[1] then
        eq(tostring(r1[2]), tostring(r2[2]), "nonnumeric error exact")
      end
    end
    if jit_on then
      eq(ju.funcinfo(f).trace, tr0, "runtime trace survives guard exits")
    end

    -- Numeric-string edge values must match official LuaJIT coercion.
    local edge_vals = {
      "1", "-2", "+3", " 4 ", "05", "1e2", "0x10", "0x1p4",
      "1.5", "-0", "0", "1e309", "nan", "inf", "-inf",
      "1e-3", "-2.5e2", ".", "0x", "1_000",
      "123456789012345678901234567890", "1/2",
    }
    for _, val in ipairs(edge_vals) do
      local mk = function() return mk_table(8, 4, val) end
      run_pair("edge corpus " .. string.format("%q", val), w, orig, mk)
    end

    -- Type changes after trace build: number, boolean, nil, table with
    -- __add metamethod. Trace read guard exits at table-read PC; original
    -- bytecode is oracle.
    local cases = {
      { "number", 3, 3 },
      { "negative", 3, -2 },
      { "fraction", 3, 2.5 },
      { "nil", 3, nil },
      { "boolean", 3, true },
    }
    for _, c in ipairs(cases) do
      local mk = function() return mk_table(8, c[2], c[3]) end
      run_pair("type change " .. c[1], w, orig, mk)
    end
    -- For type-change table value, original __add metamethod is invoked by
    -- the resumed bytecode; use distinct fixtures with matching hits.
    local meta_src = [[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + t[i] i = i + 1 end
        return acc
      end
    ]]
    local mf, mw = compile_warm_m7("m7 meta type change", meta_src, mkt,
                                   { audit = false })
    if mf then
      local mo = fresh(meta_src); nojit(mo)
      local m1, m2 = 0, 0
      local function meta_add_1(a, b) m1 = m1 + 1; return 100 end
      local function meta_add_2(a, b) m2 = m2 + 1; return 100 end
      nojit(meta_add_1); nojit(meta_add_2)
      local function mkmeta(counterfn)
        local t = {}
        for i = 1, 8 do t[i] = tostring(i) end
        t[4] = setmetatable({}, { __add = counterfn })
        return { t, 8 }
      end
      nojit(mkmeta)
      local mk1 = function() return mkmeta(meta_add_1) end
      local mk2 = function() return mkmeta(meta_add_2) end
      jitmod.off(mk1); jitmod.off(mk2)
      local a1, a2 = mk1(), mk2()
      local r1 = pack(pcall(mw, unpack_fn(a1, 1, a1.n or #a1)))
      local r2 = pack(pcall(mo, unpack_fn(a2, 1, a2.n or #a2)))
      check(r1[1] and r2[1], "meta type change pcall")
      check(r1[2] == r2[2], "meta type change result exact " ..
            tostring(r1[2]) .. " vs " .. tostring(r2[2]))
      eq(m1, 1, "meta type change XI metamethod once")
      eq(m2, 1, "meta type change oracle metamethod once")
    end

    -- Metatable added to the read table after trace build: meta guard exits at
    -- read PC and original __index runs exactly n times.
    local mh1, mh2 = 0, 0
    local function idx1(tt, k) mh1 = mh1 + 1; return tostring(k) end
    local function idx2(tt, k) mh2 = mh2 + 1; return tostring(k) end
    nojit(idx1); nojit(idx2)
    local mt1 = { __index = idx1 }
    local mt2 = { __index = idx2 }
    local t1 = setmetatable({}, mt1)
    local t2 = setmetatable({}, mt2)
    local r1 = pack(pcall(w, t1, 9))
    local r2 = pack(pcall(orig, t2, 9))
    check(r1[1] and r2[1], "late table meta pcall")
    check(r1[2] == 45 and r2[2] == 45,
          "late table meta result exact " .. tostring(r1[2]) .. "/" ..
          tostring(r2[2]))
    eq(mh1, 9, "late table meta XI __index count")
    eq(mh2, 9, "late table meta oracle __index count")

    -- String __add metamethod: nonnumeric value exits at arithmetic PC and
    -- original bytecode invokes the string metatable exactly once.
    local smt = getmetatable("")
    check(type(smt) == "table", "string metatable present")
    if type(smt) == "table" then
      local saved = smt.__add
      local sh1, sh2 = 0, 0
      local function string_add(a, b) sh1 = sh1 + 1; return 100 end
      smt.__add = string_add
      local a1 = mk_table(8, 3, "abc")
      local r1 = pack(pcall(w, unpack_fn(a1, 1, a1.n or #a1)))
      local hits_xi = sh1
      local function string_add_oracle(a, b) sh2 = sh2 + 1; return 100 end
      smt.__add = string_add_oracle
      local a2 = mk_table(8, 3, "abc")
      local r2 = pack(pcall(orig, unpack_fn(a2, 1, a2.n or #a2)))
      local hits_oracle = sh2
      smt.__add = saved
      check(r1[1] and r2[1], "string __add pcall")
      check(r1[2] == r2[2], "string __add result " .. tostring(r1[2]) ..
            " vs " .. tostring(r2[2]))
      eq(hits_xi, 1, "string __add XI hits")
      eq(hits_oracle, 1, "string __add oracle hits")
    end

    -- Metatable present at trace build: clean pre-effect abort, exact __index
    -- behavior on every call, no trace.
    local meta_build_src = read_src
    local mbf = fresh(meta_build_src)
    local mbw, mberr = xi.jit.compile(mbf)
    check(mbw ~= nil and mberr == nil,
          "meta build compile accepted: " .. tostring(mberr))
    if mbw then
      local mbo = fresh(meta_build_src); nojit(mbo)
      local js0 = stats_now()
      if jit_on then reset_hotcounts() end
      local hits = 0
      local function mbidx(tt, k) hits = hits + 1; return tostring(k) end
      nojit(mbidx)
      local mt = { __index = mbidx }
      for _ = 1, 180 do
        local t = setmetatable({}, mt)
        local a = A(t, 8)
        check(mbw(a[1], a[2]) == 36, "meta build XI result")
      end
      local js1 = stats_now()
      if jit_on then
        eq(ju.funcinfo(mbf).trace, 0, "meta build no trace")
        eq(js1.trace_built, js0.trace_built, "meta build no trace built")
        check(js1.trace_aborts > js0.trace_aborts, "meta build counted abort")
      else
        eq(js1.trace_built, js0.trace_built, "meta build -joff built")
        eq(js1.trace_aborts, js0.trace_aborts, "meta build -joff abort")
      end
      check(hits == 180 * 8, "meta build __index exact count")
    end
  end
end

-- M2 coercion for all five binary ops + local-table store path.
do
  local ops_src = [[
    return function(t, n)
      local i = 1 local a, b, c, d, e = 0, 0, 0, 0, 0
      while i <= n do
        local v = t[i]
        a = a + v
        b = b - v
        c = c * v
        d = d / v
        e = e % v
        i = i + 1
      end
      return a, b, c, d, e
    end
  ]]
  local f = fresh(ops_src)
  xi.statsreset()
  local w, err = xi.compile(f)
  check(w ~= nil and err == nil, "M2 five-op compile: " .. tostring(err))
  if w then
    local oracle = fresh(ops_src); nojit(oracle)
    local aa = { { "1", "2", "3" }, 3 }
    local bb = { { "1", "2", "3" }, 3 }
    local r1 = pack(w(aa[1], aa[2]))
    local r2 = pack(oracle(bb[1], bb[2]))
    check(r1.n == 5 and r2.n == 5, "M2 five-op result count")
    for i = 1, 5 do
      check(fmt(r1[i]) == fmt(r2[i]),
            "M2 five-op result " .. i .. " " .. fmt(r1[i]) .. " vs " ..
            fmt(r2[i]))
    end
    local st = xi.stats()
    eq(st.fallbacks, 0, "M2 five-op zero fallback")
    eq(st.midfallbacks, 0, "M2 five-op zero midfallback")
    eq(st.deopts, 0, "M2 five-op zero deopt")
    eq(st.executed, 1, "M2 five-op executed")
    local bad = { { "1", "abc", "3" }, 3 }
    local before = xi.stats().fallbacks
    local rr = pack(pcall(w, bad[1], bad[2]))
    check(rr[1] == false, "M2 five-op nonnumeric error")
    check(xi.stats().fallbacks > before, "M2 five-op nonnumeric fallback")
  end

  local lst_src = [[
    return function(s, n)
      local t = {}
      local i = 1 local acc = 0
      while i <= n do
        t[i] = i
        acc = acc + s[i]
        i = i + 1
      end
      return t, acc
    end
  ]]
  local lf = fresh(lst_src)
  xi.statsreset()
  local lw, lerr = xi.compile(lf)
  check(lw ~= nil and lerr == nil, "M2 local store compile: " .. tostring(lerr))
  if lw then
    local lo = fresh(lst_src); nojit(lo)
    local a1 = { { "1", "2", "3" }, 3 }
    local a2 = { { "1", "2", "3" }, 3 }
    local r1 = pack(lw(a1[1], a1[2]))
    local r2 = pack(lo(a2[1], a2[2]))
    check(r1[1] and r2[1], "M2 local store pcall")
    check(tbl_sig(r1[2]) == tbl_sig(r2[2]) and r1[3] == r2[3],
          "M2 local store table/acc exact")
    local st = xi.stats()
    eq(st.fallbacks, 0, "M2 local store numeric zero fallback")
    eq(st.executed, 1, "M2 local store executed")
    local b1 = { { "1", "2", "abc", "4" }, 4 }
    local b2 = { { "1", "2", "abc", "4" }, 4 }
    local e1 = pack(pcall(lw, b1[1], b1[2]))
    local e2 = pack(pcall(lo, b2[1], b2[2]))
    check(e1[1] == false and e2[1] == false,
          "M2 local store nonnumeric error")
    if not e1[1] and not e2[1] then
      eq(tostring(e1[2]), tostring(e2[2]),
         "M2 local store nonnumeric error exact")
    end
  end
end

-- ---------------------------------------------------------------------------
-- Post-store coercion guard exits: exact source-PC resume, completed stores
-- persist once, no whole-call replay / duplicate effects.
-- ---------------------------------------------------------------------------
do
  local store_src = [[
    return function(t, s, n)
      local i = 1 local acc = 0
      while i <= n do
        t[i] = i
        acc = acc + s[i]
        i = i + 1
      end
      return t, acc
    end
  ]]
  local function mk_store(n, repl_idx, repl_val)
    local t, s = {}, {}
    for i = 1, n do
      if i == repl_idx then s[i] = repl_val else s[i] = tostring(i) end
    end
    return { t, s, n }
  end
  nojit(mk_store)
  local smk = function() return mk_store(8) end
  local f, w, orig = compile_warm_m7("m7 post-store runtime", store_src,
                                     smk, { audit = false })
  if f then
    local tr0 = ju.funcinfo(f).trace
    if jit_on then check(tr0 ~= 0, "post-store runtime trace built") end
    local function check_store_pair(label, n, repl_idx, repl_val)
      local a1 = mk_store(n, repl_idx, repl_val)
      local a2 = mk_store(n, repl_idx, repl_val)
      local r1 = pack(pcall(w, unpack_fn(a1, 1, a1.n or #a1)))
      local r2 = pack(pcall(orig, unpack_fn(a2, 1, a2.n or #a2)))
      check(r1[1] == r2[1], label .. ": pcall exact")
      if r1[1] then
        check(r1[3] == r2[3], label .. ": acc exact " .. tostring(r1[3]) ..
              " vs " .. tostring(r2[3]))
      else
        eq(tostring(r1[2]), tostring(r2[2]), label .. ": error exact")
      end
      check(tbl_sig(a1[1]) == tbl_sig(a2[1]),
            label .. ": completed stores persist once")
      return r1, a1
    end
    nojit(check_store_pair)
    -- Nonnumeric string after completed stores: error at arithmetic PC, t
    -- contains exactly stores for iterations before and including failing one.
    for _, c in ipairs({ { 8, 3, "abc" }, { 8, 5, "bad" },
                         { 8, 1, "notnum" } }) do
      local r, a = check_store_pair("post-store nonnumeric n=" .. c[1] ..
                                    " i=" .. c[2], c[1], c[2], c[3])
      check(r[1] == false, "post-store nonnumeric errors")
      if not r[1] then
        local t = a[1]
        check(t[1] == 1, "post-store prior value 1 exact")
        if c[2] >= 2 then
          check(t[2] == 2, "post-store prior value 2 exact")
        end
        check(t[c[2]] == c[2], "post-store current failing store persists")
        eq(#t, c[2], "post-store array length exact")
      end
    end
    -- Post-store type guard exits (read type changes to number/nil/bool).
    local rn, an = check_store_pair("post-store number", 8, 3, 3)
    check(rn[1] == true and rn[3] == 36, "post-store number exact acc")
    check(an[1][1] == 1 and an[1][3] == 3 and an[1][8] == 8 and #an[1] == 8,
          "post-store number table exact")
    for _, c in ipairs({ { "nil", nil }, { "bool", true } }) do
      local r, a = check_store_pair("post-store " .. c[1], 8, 3, c[2])
      check(r[1] == false, "post-store " .. c[1] .. " errors")
      check(a[1][1] == 1 and a[1][2] == 2 and a[1][3] == 3 and #a[1] == 3,
            "post-store " .. c[1] .. " no duplicate store")
    end
    -- Post-store table value __add metamethod: one call per side, stores once.
    local m1, m2 = 0, 0
    local function add1(a, b) m1 = m1 + 1; return 100 end
    local function add2(a, b) m2 = m2 + 1; return 100 end
    nojit(add1); nojit(add2)
    local a1 = mk_store(8, 3, setmetatable({}, { __add = add1 }))
    local a2 = mk_store(8, 3, setmetatable({}, { __add = add2 }))
    local r1 = pack(pcall(w, unpack_fn(a1, 1, a1.n or #a1)))
    local r2 = pack(pcall(orig, unpack_fn(a2, 1, a2.n or #a2)))
    check(r1[1] and r2[1], "post-store meta pcall")
    check(r1[3] == r2[3], "post-store meta acc")
    eq(m1, 1, "post-store meta XI once")
    eq(m2, 1, "post-store meta oracle once")
    check(tbl_sig(a1[1]) == tbl_sig(a2[1]), "post-store meta stores once")
    if jit_on then
      eq(ju.funcinfo(f).trace, tr0, "post-store runtime trace remains")
    end

    -- Late metatable on the read table after trace built: read meta guard exits
    -- at read PC (> store PC), completed stores persist once, __index runs n.
    local h1, h2 = 0, 0
    local function idx1(tt, k) h1 = h1 + 1; return tostring(k) end
    local function idx2(tt, k) h2 = h2 + 1; return tostring(k) end
    nojit(idx1); nojit(idx2)
    local t1, t2 = {}, {}
    local s1 = setmetatable({}, { __index = idx1 })
    local s2 = setmetatable({}, { __index = idx2 })
    local p1 = pack(pcall(w, t1, s1, 9))
    local p2 = pack(pcall(orig, t2, s2, 9))
    check(p1[1] and p2[1], "post-store late meta pcall")
    check(p1[3] == 45 and p2[3] == 45, "post-store late meta acc exact")
    eq(h1, 9, "post-store late meta XI index count")
    eq(h2, 9, "post-store late meta oracle index count")
    check(tbl_sig(t1) == tbl_sig(t2), "post-store late meta stores once")
    check(t1[1] == 1 and t1[9] == 9 and #t1 == 9,
          "post-store late meta table exact")
  end
end

-- ---------------------------------------------------------------------------
-- M2 coercion: zero fallback on numeric strings/edge corpus, no allocation,
-- nonnumeric/metamethod fallback remains exact original bytecode.
-- ---------------------------------------------------------------------------
do
  local src = [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t[i] i = i + 1 end
      return acc
    end
  ]]
  local m2f = fresh(src)
  xi.statsreset()
  local m2w, err = xi.compile(m2f)
  check(m2w ~= nil and err == nil, "M2 coercion compile: " .. tostring(err))
  if m2w then
    local oracle = fresh(src); nojit(oracle)
    local bigmk = function()
      local t = {}
      for i = 1, 1000 do t[i] = string.format("%d", i) end
      return { t, 1000 }
    end
    nojit(bigmk)
    local a = bigmk()
    eq(m2w(a[1], a[2]), 500500, "M2 coercion n=1000 checksum")
    local s = xi.stats()
    eq(s.fallbacks, 0, "M2 coercion numeric zero fallback")
    eq(s.midfallbacks, 0, "M2 coercion numeric zero midfallback")
    eq(s.deopts, 0, "M2 coercion numeric zero deopt")
    eq(s.executed, 1, "M2 coercion executed")
    check(s.xi_insns > 14, "M2 coercion insn growth")
    -- Official parser edge corpus: numeric strings succeed with zero fallback
    -- and exact oracle results. (Nonnumeric values take the unchanged fallback
    -- path below.)
    local numeric_edges = {
      "1", "-2", "+3", " 4 ", "05", "1e2", "0x10", "0x1p4",
      "1.5", "-0", "0", "1e309", "1e-3", "-2.5e2",
    }
    for _, val in ipairs(numeric_edges) do
      local aa = { { val }, 1 }
      local before = xi.stats().fallbacks
      local got = m2w(aa[1], aa[2])
      local aa2 = { { val }, 1 }
      local want = oracle(aa2[1], aa2[2])
      check(fmt(got) == fmt(want),
            "M2 edge " .. string.format("%q", val) .. " got " ..
            fmt(got) .. " want " .. fmt(want))
      eq(xi.stats().fallbacks, before, "M2 edge zero fallback " .. val)
    end
    -- Parser is allocation-free on the numeric-string fast path.
    local aa = bigmk()
    local alloc0 = collectgarbage("allocated")
    local got = m2w(aa[1], aa[2])
    local alloc1 = collectgarbage("allocated")
    eq(got, 500500, "M2 allocation-free checksum")
    eq(alloc1, alloc0, "M2 parser no allocation")
    -- Nonnumeric value: unchanged XI_EXEC_FALLBACK to original bytecode,
    -- exact error and no partial hidden effects.
    local bad = { { "1", "abc", "3" }, 3 }
    local before = xi.stats().fallbacks
    local r1 = pack(pcall(m2w, bad[1], bad[2]))
    local bad2 = { { "1", "abc", "3" }, 3 }
    local r2 = pack(pcall(oracle, bad2[1], bad2[2]))
    check(r1[1] == false and r2[1] == false, "M2 nonnumeric error")
    if not r1[1] and not r2[1] then
      eq(tostring(r1[2]), tostring(r2[2]), "M2 nonnumeric error exact")
    end
    check(xi.stats().fallbacks > before, "M2 nonnumeric uses fallback")
    -- String metatable __add via original fallback: exactly one metamethod call.
    local smt = getmetatable("")
    if type(smt) == "table" then
      local saved = smt.__add
      local hits = 0
      smt.__add = function(a, b) hits = hits + 1; return 100 end
      local mm = { { "1", "2", "abc", "4" }, 4 }
      local mmo = { { "1", "2", "abc", "4" }, 4 }
      local rr = pack(pcall(m2w, mm[1], mm[2]))
      local hits_xi = hits
      hits = 0
      local ro = pack(pcall(oracle, mmo[1], mmo[2]))
      local hits_oracle = hits
      smt.__add = saved
      check(rr[1] and ro[1] and rr[2] == ro[2],
            "M2 string metamethod fallback result")
      eq(hits_xi, 1, "M2 string metamethod XI called once")
      eq(hits_oracle, 1, "M2 string metamethod oracle called once")
    end
  end
end

-- ---------------------------------------------------------------------------
-- Rejected string consumers, proto/API messages, and honest bench rejects
-- ---------------------------------------------------------------------------
do
  local function reject_shape(label, src, want)
    local f = fresh(src)
    local bc0 = bc_snapshot(f)
    local dump0 = string.dump(f)
    local m2_0 = m2stats_copy()
    local js0 = xi.jit.stats()
    local w, err = xi.jit.compile(f)
    check(w == nil, "reject " .. label .. ": no wrapper")
    check(type(err) == "string" and #err > 0,
          "reject " .. label .. ": error string")
    if want then eq(err, want, "reject " .. label .. ": message") end
    local js1 = xi.jit.stats()
    eq(js1.compile_attempts, js0.compile_attempts + 1,
       "reject " .. label .. ": attempts")
    eq(js1.compile_rejections, js0.compile_rejections + 1,
       "reject " .. label .. ": rejections")
    eq(js1.trace_built, js0.trace_built,
       "reject " .. label .. ": no trace built")
    check(bc_equal(bc_snapshot(f), bc0), "reject " .. label .. ": bytecode")
    check(string.dump(f) == dump0, "reject " .. label .. ": dump")
    local m2ok, m2why = m2stats_equal(m2stats_copy(), m2_0)
    check(m2ok, "reject " .. label .. ": M2 stats untouched" ..
          (m2why and (" (" .. m2why .. ")") or ""))
    local function call_rejected()
      for _ = 1, 80 do pcall(f, 2) end
    end
    nojit(call_rejected)
    call_rejected()
    eq(xi.jit.stats().trace_built, js1.trace_built,
       "reject " .. label .. ": no XI trace after calls")
  end
  nojit(reject_shape)
  local rejects = {
    { "string_const_arith", [[return function(n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + "2" i = i + 1 end
      return acc
    end]], "XI verify failed: bad arithmetic operand type" },
    { "string_local_arith", [[return function(n)
      local s = "2" local i = 1 local acc = 0
      while i <= n do acc = acc + s i = i + 1 end
      return acc
    end]], "XI verify failed: bad arithmetic operand type" },
    { "string_upvalue_arith", [[local s = "2" return function(n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + s i = i + 1 end
      return acc
    end]], M7_ERR },
    { "string_branch", [[return function(t, n)
      local i = 1 local acc = 0
      while i <= n do
        if t[i] then acc = acc + 1 end
        i = i + 1
      end
      return acc
    end]], M7_ERR },
    { "string_equality", [[return function(t, n)
      local i = 1 local acc = 0
      while i <= n do
        if t[i] == "1" then acc = acc + i end
        i = i + 1
      end
      return acc
    end]], M7_ERR },
    { "string_variable_key", [[return function(t, n)
      local k = "x" local i = 1 local acc = 0
      while i <= n do acc = acc + t[k] i = i + 1 end
      return acc
    end]], M7_ERR },
    { "string_return", [[return function(t, n)
      local i = 1 local acc = 0
      while i <= n do
        if i == 2 then return t[i] end
        acc = acc + i i = i + 1
      end
      return acc
    end]], M7_ERR },
    { "string_loop_phi", [[return function(t, n)
      local i = 1 local cur = t[1] local acc = 0
      while i <= n do acc = acc + cur cur = t[i] i = i + 1 end
      return acc
    end]], M7_ERR },
    { "string_live_phi", [[return function(t, n)
      local i = 1 local x = t[1]
      while i <= n do x = t[i] i = i + 1 end
      return x
    end]], M7_ERR },
    { "string_cat", [[return function(n)
      local i = 1 local s = ""
      while i <= n do s = s .. "x" i = i + 1 end
      return s
    end]], "unsupported bytecode opcode" },
    { "vararg_proto", [[return function(n, ...)
      local i = 1 local acc = 0
      while i <= n do acc = acc + i i = i + 1 end
      return acc
    end]], PROTO_ERR },
  }
  for _, c in ipairs(rejects) do reject_shape(c[1], c[2], c[3]) end
  -- API non-function message.
  do
    local js0 = xi.jit.stats()
    local w, err = xi.jit.compile(3)
    check(w == nil and err == "expected a Lua function",
          "nonfunction compile message: " .. tostring(err))
    eq(xi.jit.stats().compile_attempts, js0.compile_attempts + 1,
       "nonfunction attempts counted")
    eq(xi.jit.stats().compile_rejections, js0.compile_rejections + 1,
       "nonfunction rejection counted")
  end
  -- String store from load: statically M6-accepted, trace builder aborts
  -- before effect; M2/JIT wrapper executes original exact values.
  do
    local st_src = [[
      return function(t, s, n)
        local i = 1
        while i <= n do t[i] = s[i] i = i + 1 end
        return t
      end
    ]]
    local smk = function()
      local s = {}
      for i = 1, 8 do s[i] = "v" .. i end
      return { {}, s, 8 }
    end
    nojit(smk)
    local f, w = compile_warm_m7("m7 string store abort", st_src, smk,
      { want_trace = false, allow_clean = true })
    if f then
      local r1, r2 = run_pair("m7 string store exact", w, fresh(st_src), smk)
      check(r1[1] and r2[1], "m7 string store pcall")
      check(tbl_sig(r1[2]) == tbl_sig(r2[2]), "m7 string store exact table")
      check(r1[2][1] == "v1" and r1[2][8] == "v8",
            "m7 string store values")
    end
  end
  -- String comparison: not newly accepted (no string-to-number coercion for
  -- comparisons); clean pre-effect trace abort and original LuaJIT comparison
  -- result/error exact (numeric strings are not coerced for <).
  do
    local cmp_src = [[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do
          if t[i] < 5 then acc = acc + i end
          i = i + 1
        end
        return acc
      end
    ]]
    local cmk = function()
      local t = {}
      for i = 1, 6 do t[i] = tostring(i) end
      return { t, 6 }
    end
    nojit(cmk)
    local f, w = compile_warm_m7("m7 compare string abort", cmp_src, cmk,
      { want_trace = false, allow_clean = true })
    if f then
      local r1, r2 = run_pair("m7 compare string exact", w, fresh(cmp_src), cmk)
      check(r1[1] == r2[1], "m7 compare string pcall exact")
    end
  end
  -- Unary minus on string load: not newly accepted; clean trace abort, M2
  -- original fallback exact.
  do
    local um_src = [[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + (-t[i]) i = i + 1 end
        return acc
      end
    ]]
    local umk = function()
      local t = {}
      for i = 1, 6 do t[i] = tostring(i) end
      return { t, 6 }
    end
    nojit(umk)
    local f, w = compile_warm_m7("m7 unary string abort", um_src, umk,
      { want_trace = false, allow_clean = true })
    if f then
      local r1, r2 = run_pair("m7 unary string exact", w, fresh(um_src), umk)
      check(r1[1] and r2[1] and r1[2] == -21 and r2[2] == -21,
            "m7 unary string exact result")
    end
  end
  -- String parameter arithmetic keeps the existing numeric parameter guard
  -- behavior: trace exits to original bytecode (no new param coercion).
  do
    local sp_src = [[
      return function(s, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + s i = i + 1 end
        return acc
      end
    ]]
    local f = fresh(sp_src)
    local w, err = xi.jit.compile(f)
    check(w ~= nil and err == nil, "string param compile: " .. tostring(err))
    if w then
      local orig = fresh(sp_src); nojit(orig)
      if jit_on then reset_hotcounts() end
      for _ = 1, 180 do
        local r1, r2 = run_pair("string param numeric", w, orig,
          function() return { 2, 8 } end)
        check(r1[1] and r2[1] and r1[2] == 16 and r2[2] == 16,
              "string param numeric warm")
      end
      local function spmk(v) return function() return { v, 8 } end end
      nojit(spmk)
      for _, c in ipairs({ { "string numeric", "3", 24 },
                           { "string nonnumeric", "abc", nil } }) do
        local r1, r2 = run_pair("string param " .. c[1], w, orig,
                                spmk(c[2]))
        check(r1[1] == r2[1], "string param " .. c[1] .. " pcall")
        if c[3] then
          check(r1[1] and r1[2] == c[3] and r2[2] == c[3],
                "string param " .. c[1] .. " value")
        else
          check(not r1[1] and not r2[1], "string param error")
          if not r1[1] and not r2[1] then
            eq(tostring(r1[2]), tostring(r2[2]),
               "string param nonnumeric error exact")
          end
        end
      end
    end
  end
  -- Wider workloads remain honestly rejected.
  local mixed = assert(loadfile("v3/bench/mixed_workload.lua"))()
  do
    local js0 = xi.jit.stats()
    local w, err = xi.jit.compile(mixed.fn)
    check(w == nil and type(err) == "string" and #err > 0,
          "mixed_workload rejected")
    check(err ~= M7_ERR and err:find("unsupported bytecode opcode", 1, true),
          "mixed_workload rejects at lowering: " .. tostring(err))
    eq(xi.jit.stats().compile_rejections, js0.compile_rejections + 1,
       "mixed_workload rejection counted")
  end
  do
    local mod = assert(loadfile("v3/bench/string_ops_loop.lua"))()
    local w, err = xi.jit.compile(mod.fn)
    check(w == nil and type(err) == "string" and #err > 0,
          "string_ops_loop remains rejected: " .. tostring(err))
  end
  do
    -- M9 lift: table_alloc_loop moved from historical M7 eligibility reject
    -- to the accepted bounded M9 body-local TNEW slice; M7 coercion coverage
    -- and full M9 gate ownership remain in their own tests.
    local mod = assert(loadfile("v3/bench/table_alloc_loop.lua"))()
    local bc0 = bc_snapshot(mod.fn)
    local dump0 = string.dump(mod.fn)
    local blob0 = xi.dump(mod.fn)
    local js0 = xi.jit.stats()
    local w, err = xi.jit.compile(mod.fn)
    check(w ~= nil and err == nil,
          "table_alloc_loop accepted under M9: " .. tostring(err))
    local js1 = xi.jit.stats()
    eq(js1.compile_attempts, js0.compile_attempts + 1,
       "table_alloc_loop M9 compile attempts")
    eq(js1.compile_rejections, js0.compile_rejections,
       "table_alloc_loop M9 compile rejections unchanged")
    eq(js1.trace_built, js0.trace_built,
       "table_alloc_loop M9 compile builds no trace")
    check(bc_equal(bc_snapshot(mod.fn), bc0),
          "table_alloc_loop M9 bytecode stable at compile")
    check(string.dump(mod.fn) == dump0, "table_alloc_loop M9 dump stable")
    check(xi.dump(mod.fn) == blob0, "table_alloc_loop M9 blob stable")
  end
  do
    local mod = assert(loadfile("v3/bench/call_helper_loop.lua"))()
    local w, err = xi.jit.compile(mod.fn)
    check(w ~= nil and err == nil,
          "call_helper_loop accepted under M8: " .. tostring(err))
  end
end

-- ---------------------------------------------------------------------------
-- Serialization/preload M7 metadata invariants + negative mutations
-- ---------------------------------------------------------------------------
do
  local function base_fn()
    return assert(loadfile("v3/bench/fallback_coercion.lua"))().fn
  end
  nojit(base_fn)
  local blob = assert(xi.dump(base_fn()))
  check(blob:sub(1, 4) == "XIB1", "preload magic")
  eq(get_u32(blob, 4), 2, "preload format 2")
  eq(get_u32(blob, 8), 4, "preload LXIR version 4")
  eq(get_u32(blob, 36), 0, "preload serialized flags 0")
  local lay = sidecar_layout(blob, base_fn())
  local ar = find_first_arith(blob, lay)
  local rd = find_first_read(blob, lay)
  check(ar ~= nil and rd ~= nil, "preload blob has arith/read")
  -- Canonical preload, dump round-trip, JIT trace and M2 zero fallback.
  do
    local pf = base_fn()
    local bc0 = bc_snapshot(pf)
    local dump0 = string.dump(pf)
    eq(xi.preload(pf, blob), true, "preload fresh proto")
    check(bc_equal(bc_snapshot(pf), bc0) and string.dump(pf) == dump0,
          "preload leaves bytecode/dump")
    eq(assert(xi.dump(pf)), blob, "preload canonical dump")
    local pw, perr = xi.jit.compile(pf)
    check(pw ~= nil and perr == nil,
          "preload JIT compile: " .. tostring(perr))
    if pw then
      local targs = assert(loadfile("v3/bench/fallback_coercion.lua"))().make_args(1000)
      if jit_on then reset_hotcounts() end
      for _ = 1, 180 do
        eq(pw(targs[1], targs[2]), 500500, "preloaded gate checksum")
      end
      if jit_on then check(ju.funcinfo(pf).trace ~= 0, "preloaded trace built") end
      eq(assert(xi.dump(pf)), blob, "preloaded dump stable")
    end
    local pf2 = base_fn()
    eq(xi.preload(pf2, blob), true, "preload M2 fresh proto")
    local m2_before = m2stats_copy()
    local pw2 = assert(xi.compile(pf2))
    local a = assert(loadfile("v3/bench/fallback_coercion.lua"))().make_args(1000)
    eq(pw2(a[1], a[2]), 500500, "preloaded M2 checksum")
    local m2_after = m2stats_copy()
    eq(m2_after.fallbacks, m2_before.fallbacks,
       "preloaded M2 zero fallback")
    eq(m2_after.deopts, m2_before.deopts, "preloaded M2 zero deopt")
  end
  -- Negative metadata mutations: invalid arithmetic source PC, table operand
  -- kind, and missing user def must all reject before any effect.
  local function preload_reject(mutated, label)
    local g = base_fn()
    local ok, perr = xi.preload(g, mutated)
    check(ok == nil, "preload reject " .. label)
    check(type(perr) == "string" and #perr > 0,
          "preload reject error " .. label)
    return perr
  end
  nojit(preload_reject)
  local function mutate(off, val)
    return fix_crc(put_u32(blob, off, val))
  end
  nojit(mutate)
  if ar then
    local loop_pc, entry_pc = find_loop_entry(blob, lay)
    preload_reject(mutate(ar.off + 20, loop_pc), "arith srcpc loop_pc")
    preload_reject(mutate(ar.off + 20, 0), "arith srcpc zero")
    local params = find_insns(blob, lay, function(op) return op == 0 end)
    if params[1] then
      local td = get_u32(blob, params[1].off + 4)
      local mutated = fix_crc(put_u32(blob, ar.off + 12, td))
      preload_reject(mutated, "arith operand table def")
    end
    preload_reject(mutate(ar.off + 4, 0xffffffff), "arith def nodef")
    -- Original blob still preloads after rejected mutations.
    eq(xi.preload(base_fn(), blob), true, "original blob remains valid")
  end
end

-- ---------------------------------------------------------------------------
-- Official allocator-limit OOM during post-store string arithmetic: partial
-- stores persist exactly once, error matches oracle, no whole-call replay.
-- ---------------------------------------------------------------------------
do
  local oom_src = [[
    return function(t, s, n)
      local i = 1 local acc = 0
      while i <= n do
        t[i] = acc
        acc = acc + s[i]
        i = i + 1
      end
      return t, acc
    end]]
  local function oom_mkargs()
    local t, s = { 1, 2, 3 }, {}
    for i = 1, 200 do s[i] = tostring(i) end
    return { t, s, 200 }
  end
  nojit(oom_mkargs)
  local f, w, oracle = compile_warm_m7("m7 oom post-store warm",
    oom_src, oom_mkargs,
    { audit = true, require_store = true, strto_after_store = true })
  if w then
    local function partial_count(t)
      local c = 0
      while t[c + 1] ~= nil do c = c + 1 end
      for k = 1, c do if t[k] ~= (k - 1) * k / 2 then return -1 end end
      return c
    end
    nojit(partial_count)
    local function oom_run(fn, t, s, budget)
      collectgarbage("collect")
      local base = collectgarbage("allocated")
      collectgarbage("setallocatorlimit", base + budget)
      local r = pack(pcall(fn, t, s, 200))
      collectgarbage("setallocatorlimit", 0)
      return r
    end
    nojit(oom_run)
    collectgarbage("collect")
    local t1, t2 = { 1, 2, 3 }, { 1, 2, 3 }
    local s1, s2 = {}, {}
    for i = 1, 200 do s1[i] = tostring(i); s2[i] = tostring(i) end
    local r1 = oom_run(w, t1, s1, 1024)
    local r2 = oom_run(oracle, t2, s2, 1024)
    check(not r1[1] and not r2[1], "m7 oom both error")
    if not r1[1] and not r2[1] then
      eq(tostring(r1[2]), tostring(r2[2]), "m7 oom exact error message")
    end
    local c1, c2 = partial_count(t1), partial_count(t2)
    check(c1 > 3 and c1 < 200, "m7 oom partial store count " .. tostring(c1))
    eq(c1, c2, "m7 oom partial count matches oracle")
    check(tbl_sig(t1) == tbl_sig(t2), "m7 oom partial table contents exact")
    collectgarbage("collect")
    local ft, fs = {}, {}
    for i = 1, 200 do fs[i] = tostring(i) end
    local res1 = pack(pcall(w, ft, fs, 200))
    local ot, os = {}, {}
    for i = 1, 200 do os[i] = tostring(i) end
    local res2 = pack(pcall(oracle, ot, os, 200))
    check(res1[1] and res2[1], "m7 oom fresh call after reset")
    if res1[1] and res2[1] then
      check(res1.n == res2.n and tbl_sig(res1[2]) == tbl_sig(res2[2]) and
            res1[3] == res2[3] and tbl_sig(ft) == tbl_sig(ot),
            "m7 oom fresh call exact")
    end
    eq(partial_count(t1), c1,
       "m7 oom old table unchanged after fresh call")
    check(tbl_sig(t1) == tbl_sig(t2),
          "m7 oom old table still equals oracle")
  end
end

-- ---------------------------------------------------------------------------
-- GC/weak tables/hooks/lifecycle for M7 coercion traces
-- ---------------------------------------------------------------------------
do
  local read_src = [[
    return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t[i] i = i + 1 end
      return acc
    end
  ]]
  local function mkargs()
    local t = {}
    for i = 1, 12 do t[i] = string.format("%d", i) end
    return { t, 12 }
  end
  nojit(mkargs)
  local gf, gw, go, ginfo = compile_warm_m7("m7 gc", read_src, mkargs,
                                            { audit = false })
  if gf then
    local pause = collectgarbage("setpause", 0)
    local stepmul = collectgarbage("setstepmul", 1000)
    local gc_ok = true
    for i = 1, 180 do
      collectgarbage("step", 1)
      local aa, bb = mkargs(), mkargs()
      local r1 = pack(pcall(gw, unpack_fn(aa, 1, aa.n or #aa)))
      local r2 = pack(pcall(go, unpack_fn(bb, 1, bb.n or #bb)))
      if r1[1] ~= r2[1] or r1[2] ~= r2[2] or
         tbl_sig(aa[1]) ~= tbl_sig(bb[1]) then
        gc_ok = false
      end
      if i == 1 then
        collectgarbage("collect"); collectgarbage("collect")
      end
    end
    collectgarbage("collect"); collectgarbage("collect")
    local aa, bb = mkargs(), mkargs()
    local r1 = pack(pcall(gw, unpack_fn(aa, 1, aa.n or #aa)))
    local r2 = pack(pcall(go, unpack_fn(bb, 1, bb.n or #bb)))
    if not (r1[1] and r2[1] and r1[2] == 78 and r2[2] == 78) then
      gc_ok = false
    end
    collectgarbage("setpause", pause)
    collectgarbage("setstepmul", stepmul)
    check(gc_ok, "M7 aggressive GC exact results")
    if jit_on then
      check(ju.funcinfo(gf).trace ~= 0, "M7 GC trace built")
      eq(xi.jit.stats().trace_aborts, ginfo.js0.trace_aborts,
         "M7 GC no trace abort")
    end

    -- Weak values table: full GC may collect numeric strings; wrapper and
    -- oracle see identical table state and exact errors/results.
    local wf = fresh(read_src)
    local ww, werr = xi.jit.compile(wf)
    check(ww ~= nil and werr == nil, "M7 weak values compile")
    if ww then
      local wo = fresh(read_src); nojit(wo)
      if jit_on then reset_hotcounts() end
      local strong = mkargs()
      for _ = 1, 180 do ww(strong[1], strong[2]) end
      local function fill_weak()
        local t = setmetatable({}, { __mode = "v" })
        for i = 1, 20 do t[i] = string.format("x%d", i) end
        return t
      end
      nojit(fill_weak)
      local t1, t2 = fill_weak(), fill_weak()
      collectgarbage("collect"); collectgarbage("collect")
      check(tbl_sig(t1) == tbl_sig(t2),
            "M7 weak values tables same after GC")
      local p1 = pack(pcall(ww, t1, 8))
      local p2 = pack(pcall(wo, t2, 8))
      check(p1[1] == p2[1], "M7 weak values pcall exact")
      if p1[1] then
        check(p1[2] == p2[2], "M7 weak values result exact")
      else
        eq(tostring(p1[2]), tostring(p2[2]), "M7 weak values error exact")
      end
      collectgarbage("collect"); collectgarbage("collect")
      check(tbl_sig(t1) == tbl_sig(t2),
            "M7 weak values table stable after call/GC")
    end

    -- Weak keys table with constant string key survival and coercion.
    local key_src = [[
      return function(t, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + t.x i = i + 1 end
        return acc
      end
    ]]
    local kmk = function() return { { x = "2" }, 5 } end
    nojit(kmk)
    local kf, kw, ko = compile_warm_m7("m7 weak keys", key_src, kmk,
                                       { audit = true })
    if kf then
      local t1 = setmetatable({ x = "2" }, { __mode = "k" })
      local t2 = setmetatable({ x = "2" }, { __mode = "k" })
      collectgarbage("collect"); collectgarbage("collect")
      local r1, r2 = run_pair("m7 weak keys exact", kw, ko,
        function() return { t1, 5 } end)
      check(r1[1] and r2[1] and r1[2] == 10 and r2[2] == 10,
            "m7 weak keys string survival result")
      collectgarbage("collect"); collectgarbage("collect")
      check(t1.x == "2" and t2.x == "2", "m7 weak keys value survives")
      check(tbl_sig(t1) == tbl_sig(t2), "m7 weak keys exact contents")
    end

    -- Line hook during coercion/guard execution: exact result and observed lines.
    local hf = fresh(read_src)
    local hw, herr = xi.jit.compile(hf)
    check(hw ~= nil and herr == nil, "M7 hook compile")
    if hw then
      local ho = fresh(read_src); nojit(ho)
      if jit_on then reset_hotcounts() end
      for _ = 1, 180 do
        local aa = mkargs()
        hw(aa[1], aa[2])
      end
      local lines = 0
      local function lh() lines = lines + 1 end
      nojit(lh)
      debug.sethook(lh, "l")
      local a1, a2 = mkargs(), mkargs()
      local r1 = pack(pcall(hw, unpack_fn(a1, 1, a1.n or #a1)))
      local r2 = pack(pcall(ho, unpack_fn(a2, 1, a2.n or #a2)))
      debug.sethook()
      check(r1[1] and r2[1] and r1[2] == 78 and r2[2] == 78,
            "M7 line hook exact result")
      check(lines > 0, "M7 line hook observed lines")
    end

    -- Lifecycle: flush/off/on rebuilds trace with exact coercion semantics.
    local lf = fresh(read_src)
    local lw, lerr = xi.jit.compile(lf)
    check(lw ~= nil and lerr == nil, "M7 lifecycle compile")
    if lw then
      local lo = fresh(read_src); nojit(lo)
      if jit_on then reset_hotcounts() end
      for _ = 1, 180 do
        local aa = mkargs()
        lw(aa[1], aa[2])
      end
      if jit_on then
        check(ju.funcinfo(lf).trace ~= 0, "M7 lifecycle initial trace")
        jitmod.flush(lf)
        eq(ju.funcinfo(lf).trace, 0, "M7 lifecycle flush clears")
        reset_hotcounts()
        for _ = 1, 200 do
          local aa = mkargs()
          run_pair("M7 lifecycle rebuild", lw, lo,
                   function() return aa end)
        end
        check(ju.funcinfo(lf).trace ~= 0, "M7 lifecycle rebuild trace")
        jitmod.off(lf)
        eq(ju.funcinfo(lf).nojit, true, "M7 lifecycle off flags")
        eq(ju.funcinfo(lf).trace, 0, "M7 lifecycle off clears trace")
        local st0 = stats_now()
        for _ = 1, 80 do
          local aa = mkargs()
          run_pair("M7 lifecycle off call", lw, lo,
                   function() return aa end)
        end
        local st1 = stats_now()
        eq(ju.funcinfo(lf).trace, 0, "M7 lifecycle no trace while off")
        eq(st1.trace_built, st0.trace_built, "M7 lifecycle off no build")
        eq(st1.trace_aborts, st0.trace_aborts, "M7 lifecycle off no abort")
        jitmod.on(lf)
        reset_hotcounts()
        for _ = 1, 200 do
          local aa = mkargs()
          run_pair("M7 lifecycle on call", lw, lo,
                   function() return aa end)
        end
        check(ju.funcinfo(lf).trace ~= 0, "M7 lifecycle on rebuilds trace")
      else
        eq(ju.funcinfo(lf).trace, 0, "M7 lifecycle -joff no trace")
        for _ = 1, 20 do
          local aa = mkargs()
          run_pair("M7 lifecycle joff", lw, lo,
                   function() return aa end)
        end
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Seeded differential fuzz (all five ops, numeric/non-numeric/mixed values)
-- ---------------------------------------------------------------------------
do
  local function lcg(seed)
    local s = seed % 2147483647
    if s <= 0 then s = s + 2147483646 end
    return function()
      s = (s * 48271) % 2147483647
      return s
    end
  end
  nojit(lcg)
  local ops = { "+", "-", "*", "/", "%" }
  local fuzz_fails = 0
  for seed = 1, 20 do
    local op = ops[((seed - 1) % #ops) + 1]
    local is_store = (seed % 4 == 0)
    local src
    if is_store then
      src = string.format([[
        return function(t, s, n)
          local i = 1 local acc = %d
          while i <= n do
            t[i] = i
            acc = acc %s s[i]
            i = i + 1
          end
          return t, acc
        end
      ]], seed % 7, op)
    else
      src = string.format([[
        return function(t, n)
          local i = 1 local acc = %d
          while i <= n do
            acc = acc %s t[i]
            i = i + 1
          end
          return acc
        end
      ]], seed % 7, op)
    end
    local f = fresh(src)
    local w, err = xi.jit.compile(f)
    check(w ~= nil and err == nil,
          "M7 fuzz seed " .. seed .. " compile: " .. tostring(err))
    if w then
      local o = fresh(src); nojit(o)
      local rng = lcg(seed * 7919 + 13)
      local function random_mkargs()
        local n = ({ 0, 1, 2, 4, 8 })[(rng() % 5) + 1]
        local vals = {}
        for i = 1, 8 do
          local sel = rng() % 10
          if sel < 5 then
            vals[i] = tostring((rng() % 17) + 1)
          elseif sel < 7 then
            vals[i] = -((rng() % 9) + 1) / 2
          elseif sel == 7 then
            vals[i] = tostring((rng() % 31) - 15) .. "e1"
          elseif sel == 8 then
            vals[i] = " " .. tostring((rng() % 13) + 1) .. " "
          else
            vals[i] = (seed % 3 == 0) and "x" or tostring(rng() % 23)
          end
        end
        if is_store then
          local s = {}
          for i = 1, 8 do s[i] = vals[i] end
          local t = {}
          return function() return { t, s, n } end
        end
        local t = {}
        for i = 1, 8 do t[i] = vals[i] end
        return function() return { t, n } end
      end
      nojit(random_mkargs)
      if jit_on then reset_hotcounts() end
      local ok = true
      for _ = 1, 90 do
        local mk = random_mkargs()
        local r1, r2 = run_pair("M7 fuzz seed " .. seed, w, o, mk)
        if r1[1] ~= r2[1] then ok = false; break end
      end
      for _ = 1, 6 do
        local mk = random_mkargs()
        local r1, r2 = run_pair("M7 fuzz final " .. seed, w, o, mk)
        if r1[1] ~= r2[1] then ok = false; break end
      end
      if not ok then
        fuzz_fails = fuzz_fails + 1
        check(false, "M7 fuzz seed " .. seed .. " differential mismatch")
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Benchmark regression differentials (M4/M5/M6 accepted + M7 gate)
-- ---------------------------------------------------------------------------
do
  local function bench_check(name)
    local mod = assert(loadfile("v3/bench/" .. name .. ".lua"))()
    nojit(mod.make_args); nojit(mod.expected)
    local f = mod.fn
    local bc0 = bc_snapshot(f)
    local dump0 = string.dump(f)
    local js0 = stats_now()
    local w, err = xi.jit.compile(f)
    check(w ~= nil and err == nil,
          "bench " .. name .. " compile: " .. tostring(err))
    if not w then return end
    local n = mod.smoke_n or 1000
    local want = mod.expected(n)
    local a = mod.make_args(n)
    if jit_on then reset_hotcounts() end
    local calls = jit_on and 180 or 8
    for _ = 1, calls do
      local got = w(unpack_fn(a, 1, a.n or #a))
      check(got == want, "bench " .. name .. " checksum got " ..
            tostring(got) .. " want " .. tostring(want))
    end
    local oracle = assert(loadfile("v3/bench/" .. name .. ".lua"))()
    nojit(oracle.make_args); nojit(oracle.expected); nojit(oracle.fn)
    local ao = oracle.make_args(n)
    check(oracle.fn(unpack_fn(ao, 1, ao.n or #ao)) == want,
          "bench " .. name .. " oracle checksum")
    local js = stats_now()
    if jit_on then
      check(ju.funcinfo(f).trace ~= 0, "bench " .. name .. " trace built")
      eq(js.trace_aborts, js0.trace_aborts,
         "bench " .. name .. " no trace abort")
      local patched, iloop = count_jloop_patches(f)
      eq(patched, 1, "bench " .. name .. " one JLOOP patch")
      eq(iloop, 0, "bench " .. name .. " no ILOOP patch")
      local ti = ju.traceinfo(ju.funcinfo(f).trace)
      check(ti and ti.linktype == "loop" and ti.link == ju.funcinfo(f).trace,
            "bench " .. name .. " loop-linked root")
    else
      eq(ju.funcinfo(f).trace, 0, "bench " .. name .. " -joff no trace")
      eq(js.trace_built, js0.trace_built,
         "bench " .. name .. " -joff no build")
      eq(js.trace_aborts, js0.trace_aborts,
         "bench " .. name .. " -joff no abort")
      check(bc_equal(bc_snapshot(f), bc0), "bench " .. name .. " bc stable")
    end
    check(string.dump(f) == dump0, "bench " .. name .. " dump stable")
  end
  nojit(bench_check)
  bench_check("numeric_loop")
  bench_check("table_read_loop")
  bench_check("branch_phi_loop")
  bench_check("table_store_loop")
  bench_check("fallback_coercion")
end

do
  check(xi._verify_selftest() == true, "final M7 verifier selftest")
  jitstats_shape("final")
  check(#fails == 0, "no harness errors")
end

if #fails == 0 then
  print("PASS xi_ssa_m7")
  os.exit(0)
else
  for i = 1, math.min(#fails, 50) do
    print("FAIL: " .. tostring(fails[i]))
  end
  print("FAIL xi_ssa_m7 checks=" .. checks .. " failures=" .. #fails)
  os.exit(1)
end
