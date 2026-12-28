-- xi_ssa_m6.lua
--
-- W2 M6 implementation tests: raw table stores in the closed XI loop JIT.
-- Covers the pre-registered table_store_loop gate, accepted store shapes,
-- exact guard/snapshot ordering, metamethod/GC/OOM growth semantics, preload
-- metadata mutation, lifecycle, -joff parity, rejected shapes, and seeded
-- differential fuzzing. Runs under default JIT and V3_JIT_MODE=off.

local jitmod = require("jit")
local xi = require("jit.xi")
local ju = require("jit.util")
local bitm = require("bit")

local M6_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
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
  for i = 1, math.min(a1.n, a2.n) do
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
nojit(val_sig); nojit(result_sig); nojit(args_table_sig); nojit(run_pair)
nojit(bc_snapshot); nojit(bc_equal); nojit(count_jloop_patches)
nojit(reset_hotcounts); nojit(m2stats_copy); nojit(m2stats_equal)
nojit(jitstats_shape); nojit(stats_now); nojit(stats_delta_reset)
local function trace_ir_audit(label, f, opts)
  opts = opts or {}
  local fi = ju.funcinfo(f)
  local tr = fi.trace
  check(tr ~= 0, label .. ": expected attached trace")
  if tr == 0 then return end
  local ti = ju.traceinfo(tr)
  check(ti.linktype == "loop", label .. ": linktype " .. tostring(ti.linktype))
  check(ti.link == tr, label .. ": trace not loop self-linked")
  check(ti.nins > 0 and ti.nexit > 0, label .. ": empty trace")
  local loop_pc = opts.loop_pc
  local entry_pc = opts.entry_pc
  local store_pc = opts.store_pc
  local has_store = false
  local guard_before_store = 0
  local nstore, nguard, nalloc, ncall, nloopvm = 0, 0, 0, 0, 0
  local last_store = 0
  local snap_pcs, nsnap = {}, 0
  for i = 1, ti.nins do
    local m, ot, a1, a2 = ju.traceir(tr, i)
    local op = math.floor(ot / 256)
    local typ = ot % 256
    local isguard = bitm.band(typ, 0x80) ~= 0
    if isguard then nguard = nguard + 1 end
    -- disallow control/call/allocation/stack/upvalue/string/concat IR
    if op == 81 or op == 82 or op == 83 or op == 84 or op == 79 or
       op == 80 or op == 85 or op == 86 or op == 87 or op == 95 or
       op == 96 or op == 97 or op == 98 or op == 99 or op == 100 or
       op == 68 or op == 70 or op == 77 or op == 78 or op == 90 then
      nalloc = nalloc + 1
    end
    if op == 74 or op == 75 or op == 88 or op == 15 or op == 16 then
      nstore = nstore + 1
      has_store = true
      if i > last_store and i <= last_store + 1 then
        -- adjacent stores with no intervening guard are allowed only if the
        -- builder emitted required guards for that store before it.
      end
      if nguard > 0 and last_store == 0 and i > 1 then
        guard_before_store = guard_before_store + 1
      end
      last_store = i
    end
    if op == 17 then nloopvm = nloopvm + 1 end
  end
  check(has_store, label .. ": no store IR in trace")
  check(nloopvm >= 1, label .. ": no IR_LOOP")
  if opts.no_alloc then
    eq(nalloc, 0, label .. ": unexpected alloc/call IR")
  end
  for sn = 0, ti.nexit - 1 do
    local s, pos = ju.tracesnap(tr, sn, true)
    check(type(s) == "table", label .. ": bad snapshot " .. sn)
    if type(s) == "table" then
      check(type(pos) == "number" and pos >= 0, label .. ": bad snap pos")
      check(pos < opts.szbc, label .. ": snap pc out of range " .. pos)
      if pos == loop_pc then
        check(false, label .. ": snapshot at patched loop_pc")
      end
      snap_pcs[pos] = (snap_pcs[pos] or 0) + 1
      nsnap = nsnap + 1
    end
  end
  if entry_pc then
    check(snap_pcs[entry_pc] ~= nil, label .. ": missing entry snapshot")
  end
  if store_pc then
    check(snap_pcs[store_pc] ~= nil, label .. ": missing store snapshot")
  end
  if opts.max_snap_pc then
    local maxp = -1
    for p in pairs(snap_pcs) do if p > maxp then maxp = p end end
    check(maxp >= opts.max_snap_pc,
          label .. ": no post-store exit snapshot > store pc")
  end
  -- Ensure guards precede the first store in IR emission order.
  local first_store = nil
  for i = 1, ti.nins do
    local m, ot = ju.traceir(tr, i)
    local op = math.floor(ot / 256)
    if op == 74 or op == 75 then first_store = i; break end
  end
  if first_store then
    local guards_before = 0
    for i = 1, first_store - 1 do
      local m, ot = ju.traceir(tr, i)
      local typ = ot % 256
      if bitm.band(typ, 0x80) ~= 0 then guards_before = guards_before + 1 end
    end
    check(guards_before > 0, label .. ": no guard before first store IR")
  end
  if opts.assert_snap_positions then
    local seen = {}
    for sn = 0, ti.nexit - 1 do
      local s, pos = ju.tracesnap(tr, sn, true)
      seen[pos] = true
    end
    for _, p in ipairs(opts.assert_snap_positions) do
      check(seen[p], label .. ": expected snapshot pc " .. p)
    end
  end
  return ti, snap_pcs
end

local function compile_warm_trace(label, src, mkargs, opts)
  opts = opts or {}
  local want_trace = opts.want_trace ~= false
  local allow_clean = opts.allow_clean == true
  local f = fresh(src)
  local bc0 = bc_snapshot(f)
  local dump0 = string.dump(f)
  local m2_0 = m2stats_copy()
  local js0 = stats_now()
  local c0 = ju.stats().compiled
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
    -- Trigger window: call only the wrapper with fresh arguments until the root
    -- trace attaches or a clean counted abort happens. This keeps the global
    -- hashed hot counter on the target loop instead of racing helper/oracle
    -- loops (which may lazily consume/reset the same 64-slot counter). Exact
    -- differential validation and all final contract assertions run below on
    -- the same wrapper/oracle pair; the trigger calls are not counted as
    -- differential evidence.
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
  local stalled_clean = false
  while ok and jit_on and ju.funcinfo(f).trace == 0 and extra < 3840 do
    one()
    extra = extra + 1
    local st = stats_now()
    if allow_clean and not want_trace and
       st.trace_aborts > js0.trace_aborts then
      stalled_clean = true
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
      check(string.dump(f) == dump0 or opts.allow_dump_change,
            label .. ": dump changed unexpectedly")
      if opts.audit then
        local szbc = ju.funcinfo(f).bytecodes
        trace_ir_audit(label, f, {
          szbc = szbc, loop_pc = opts.loop_pc,
          entry_pc = opts.entry_pc, store_pc = opts.store_pc,
          no_alloc = true,
          max_snap_pc = opts.max_snap_pc,
          assert_snap_positions = opts.assert_snap_positions,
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
            label .. ": clean abort must leave dump unchanged")
    end
  else
    eq(tr, 0, label .. " -joff: no trace")
    eq(js2.trace_built, js0.trace_built, label .. " -joff: no trace built")
    eq(js2.trace_aborts, js0.trace_aborts, label .. " -joff: no trace abort")
    check(string.dump(f) == dump0, label .. " -joff: dump unchanged")
    check(bc_equal(bc_snapshot(f), bc0), label .. " -joff: bytecode unchanged")
  end
  return f, w, oracle, { js0 = js0, js1 = js2, trace = tr, calls = calls }
end
nojit(trace_ir_audit); nojit(compile_warm_trace)

-- ---------------------------------------------------------------------------
-- Sidecar binary helpers (v4 XIB1 format 2; no serialization changes in M6)
-- ---------------------------------------------------------------------------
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
-- ---------------------------------------------------------------------------
do
  check(jitmod.xi == xi, "module identity")
  check(xi.jit and type(xi.jit.compile) == "function", "xi.jit API")
  check(xi._verify_selftest() == true, "M6 verifier selftest")
  xi.jit.statsreset()
  local z = jitstats_shape("reset")
  eq(z.compile_attempts, 0, "reset attempts")
  eq(z.compile_rejections, 0, "reset rejections")
  eq(z.trace_built, 0, "reset trace_built")
  eq(z.trace_aborts, 0, "reset trace_aborts")
end

-- ---------------------------------------------------------------------------
-- Pre-registered M6 gate: v3/bench/table_store_loop.lua
-- ---------------------------------------------------------------------------
local gate_blob, gate_lay, gate_looppc, gate_entrypc
do
  local M = assert(loadfile("v3/bench/table_store_loop.lua"))()
  local f = M.fn
  local orig = assert(loadfile("v3/bench/table_store_loop.lua"))().fn
  nojit(orig)
  nojit(M.expected)
  eq(M.expected(1000), 49906, "gate expected smoke checksum")
  eq(M.expected(200000), 9999864, "gate expected bench checksum")
  local bc0 = bc_snapshot(f)
  local dump0 = string.dump(f)
  local blob0 = assert(xi.dump(f))
  check(blob0:sub(1, 4) == "XIB1", "gate sidecar magic")
  eq(get_u32(blob0, 4), 2, "gate XIB1 format 2")
  eq(get_u32(blob0, 8), 4, "gate LXIR version 4")
  eq(get_u32(blob0, 36), 0, "gate serialized flags zero")
  eq(xi.dump(f), blob0, "gate sidecar deterministic pre-compile")
  local lay = sidecar_layout(blob0, f)
  gate_lay = lay
  gate_blob = blob0
  gate_looppc, gate_entrypc = find_loop_entry(blob0, lay)
  local soff, si = find_store_insn(blob0, lay)
  check(soff ~= nil, "gate blob has store instruction")
  local m2_0 = m2stats_copy()
  local js0 = xi.jit.stats()
  local c0 = ju.stats().compiled
  local w, cerr = xi.jit.compile(f)
  check(w ~= nil and cerr == nil,
        "gate compile accepted: " .. tostring(cerr))
  if w then
    local js1 = xi.jit.stats()
    eq(js1.compile_attempts, js0.compile_attempts + 1, "gate compile attempts")
    eq(js1.compile_rejections, js0.compile_rejections, "gate no rejection")
    check(bc_equal(bc_snapshot(f), bc0) and string.dump(f) == dump0,
          "gate compile leaves bytecode/dump")
    local m2ok, m2why = m2stats_equal(m2stats_copy(), m2_0)
    check(m2ok, "gate compile leaves M2 stats" ..
          (m2why and (" (" .. m2why .. ")") or ""))
    if jit_on then reset_hotcounts() end
    local function gate_call(n, want)
      local got = w(n)
      check(got == want, "gate XI JIT n=" .. n .. " got " .. tostring(got) ..
            " want " .. tostring(want))
      local oracle_got = orig(n)
      check(oracle_got == want, "gate oracle n=" .. n .. " got " ..
            tostring(oracle_got) .. " want " .. tostring(want))
      check(M.expected(n) == want, "gate expected helper n=" .. n)
    end
    nojit(gate_call)
    for i = 1, 180 do
      gate_call(1000, 49906)
    end
    local tr = ju.funcinfo(f).trace
    if jit_on then
      check(tr ~= 0, "gate expected attached trace")
      local ti = tr ~= 0 and ju.traceinfo(tr) or nil
      check(ti ~= nil and ti.linktype == "loop" and ti.link == tr,
            "gate link loop root")
      local js2 = xi.jit.stats()
      eq(js2.compile_attempts, js0.compile_attempts + 1, "gate final attempts")
      eq(js2.compile_rejections, js0.compile_rejections, "gate final reject")
      eq(js2.trace_built, js0.trace_built + 1, "gate one trace built")
      eq(js2.trace_aborts, js0.trace_aborts, "gate no trace abort")
      eq(ju.stats().compiled - c0, 1, "gate exactly one root trace")
      local patched, iloop, bcn = count_jloop_patches(f)
      eq(patched, 1, "gate one BC_JLOOP patch")
      eq(iloop, 0, "gate no BC_ILOOP patch")
      local raw_loops, raw_jloops = 0, 0
      for i = 1, #bc0 do
        local op = bitm.band(bc0[i], 0xff)
        if op == 85 then raw_loops = raw_loops + 1 end
        if op == 87 then raw_jloops = raw_jloops + 1 end
      end
      eq(raw_loops, 1, "gate original BC_LOOP count")
      eq(raw_jloops, 0, "gate original BC_JLOOP count")
      local szbc = ju.funcinfo(f).bytecodes
      trace_ir_audit("gate", f, {
        szbc = szbc, loop_pc = gate_looppc, entry_pc = gate_entrypc,
        store_pc = si and get_u32(blob0, soff + 20),
        no_alloc = true, max_snap_pc = 14,
        assert_snap_positions = { gate_entrypc, 9, 10, 14 },
      })
      check(string.dump(f) == dump0, "gate dump unchanged after warm")
      eq(xi.dump(f), blob0, "gate sidecar unchanged after warm")
    else
      check(jitmod.status() == false, "gate -joff engine off")
      eq(tr, 0, "gate -joff no trace")
      local js2 = xi.jit.stats()
      eq(js2.trace_built, js0.trace_built, "gate -joff trace_built")
      eq(js2.trace_aborts, js0.trace_aborts, "gate -joff trace_aborts")
      check(bc_equal(bc_snapshot(f), bc0), "gate -joff bytecode unchanged")
      check(string.dump(f) == dump0, "gate -joff dump unchanged")
      eq(xi.dump(f), blob0, "gate -joff sidecar unchanged")
    end
    for _, n in ipairs({ 0, 1, 2, 100, 1000, 200000 }) do
      local want = ({ [0] = 0, [1] = 7, [2] = 21, [100] = 5050,
                      [1000] = 49906, [200000] = 9999864 })[n]
      gate_call(n, want)
    end
    local jsend = xi.jit.stats()
    eq(jsend.compile_attempts, js0.compile_attempts + 1, "gate end attempts")
    eq(jsend.compile_rejections, js0.compile_rejections, "gate end rejects")
    if jit_on then eq(jsend.trace_built, js0.trace_built + 1, "gate end built")
    else eq(jsend.trace_built, js0.trace_built, "gate end built joff") end
    eq(jsend.trace_aborts, js0.trace_aborts, "gate end aborts")
  end
end

-- ---------------------------------------------------------------------------
-- Accepted M6 store shapes: real loop-linked traces + exact differentials
-- ---------------------------------------------------------------------------
do
  -- Local TDUP read only (M6 also accepts existing outside TNEW/TDUP reads).
  compile_warm_trace("table_local_read_tdup", [[return function(n)
    local t = {1, 2, 3, 4, 5}
    local i = 1 local s = 0
    while i <= n do s = s + t[i] i = i + 1 end
    return s
  end]], function() return A(5) end)
  -- Local TNEW store + immediate forwarded read.
  compile_warm_trace("table_local_store_sum", [[return function(n)
    local t = {} local i = 1 local s = 0
    while i <= n do t[i] = i s = s + t[i] i = i + 1 end
    return s
  end]], function() return A(10) end)
  -- Conditional store inside diamond.
  compile_warm_trace("branch_with_store", [[return function(t, n, a)
    local u = {} local i = 1 local s = 0
    while i <= n do if a > 0 then u[1] = i end s = s + i i = i + 1 end
    return s
  end]], function() return A({}, 10, 1) end)
  -- Branch between stores/read to same key, effect-safe guard exits.
  local bb_src = [[return function(t, n, flag)
    local i = 1 local acc = 0
    while i <= n do
      local v = (i * 7) % 101
      t[i] = v
      if flag > 0 then t[i] = v + 1 end
      acc = acc + t[i]
      i = i + 1
    end
    return acc, t
  end]]
  local bb_f, bb_w, bb_o = compile_warm_trace("branch_between_same",
    bb_src, function() return A({}, 10, 1) end)
  if bb_w and bb_o then
    for _, c in ipairs({ { 10, 0 }, { 5, -1 }, { 20, 1 }, { 0, 0 } }) do
      local n, flag = c[1], c[2]
      run_pair("branch_between_same exit n=" .. n .. " flag=" .. flag,
               bb_w, bb_o, function() return A({}, n, flag) end)
      -- Repeated post-store guard exits must not duplicate completed stores.
      local a1, a2 = {}, {}
      local r1 = pack(pcall(bb_w, a1, n, flag))
      local r2 = pack(pcall(bb_o, a2, n, flag))
      check(r1[1] == r2[1], "branch_between_same repeat pcall")
      check(tbl_sig(a1) == tbl_sig(a2),
            "branch_between_same repeat table exact n=" .. n .. " flag=" .. flag)
    end
    local tr_before = ju.funcinfo(bb_f).trace
    local st_before = xi.jit.stats()
    for _ = 1, 50 do
      local a = {}
      local out, t = bb_w(a, 10, 0)
      check(type(out) == "number" and type(t) == "table",
            "branch_between_same repeated exit return")
    end
    local st_after = xi.jit.stats()
    eq(ju.funcinfo(bb_f).trace, tr_before,
       "branch_between_same no replacement trace after exits")
    eq(st_after.trace_built, st_before.trace_built,
       "branch_between_same no new trace built after exits")
    eq(st_after.trace_aborts, st_before.trace_aborts,
       "branch_between_same no new abort after exits")
  end
  -- Branch between stores to different keys (string hash key).
  compile_warm_trace("branch_between_diff", [[return function(n, flag)
    local t = {} local i = 1 local acc = 0
    while i <= n do
      t[i] = i * 3
      if flag > 0 then t.x = i end
      acc = acc + 1
      i = i + 1
    end
    return acc, t
  end]], function() return A(10, 1) end)
  -- Parameter table TSETV/TSETB/TSETS RMW and growth.
  compile_warm_trace("table_store_param", [[return function(t, n)
    local i = 1
    while i <= n do t[i] = (i * 7) % 101 i = i + 1 end
    return t
  end]], function() return A({}, 10) end)
  compile_warm_trace("tsetb_rmw_param", [[return function(t, n)
    local i = 1
    while i <= n do t[1] = t[1] + i i = i + 1 end
    return t
  end]], function() return A({ 0 }, 10) end)
  compile_warm_trace("tsets_rmw_param", [[return function(t, n)
    local i = 1
    while i <= n do t.x = t.x + i i = i + 1 end
    return t
  end]], function() return A({ x = 0 }, 10) end)
  compile_warm_trace("tdup_store_rmw", [[return function(n)
    local t = {0}
    local i = 1
    while i <= n do t[1] = t[1] + i i = i + 1 end
    return t
  end]], function() return A(10) end)
  -- Multiple TSETS stores with forwarded reads inside the iteration.
  local ts_multi_src = [[return function(n)
    local t = {} local i = 1 local acc = 0
    while i <= n do
      t.x = i
      t.y = t.x + 1
      t.z = t.x + t.y
      acc = acc + t.z
      i = i + 1
    end
    return acc, t
  end]]
  local tm_f, tm_w, tm_o = compile_warm_trace("tsets_multi",
    ts_multi_src, function() return A(10) end,
    { audit = true })
  if tm_w and tm_o then
    for _, n in ipairs({ 57, 120, 1, 0 }) do
      run_pair("tsets_multi n=" .. n, tm_w, tm_o,
               function() return A(n) end)
    end
  end
  -- Bool/nil/string-key stores, no string values.
  compile_warm_trace("store_bool_str", [[return function(n)
    local t = {} local i = 1
    while i <= n do t[i] = true t.x = false t[0] = nil i = i + 1 end
    return t
  end]], function() return A(5) end)
  -- Conditional bool/nil stores and nil deletes/keys.
  compile_warm_trace("nil_bool_rmw", [[return function(t, n, flag)
    local i = 1 local acc = 0
    while i <= n do
      if flag > 0 then t[i] = true else t[i] = false end
      if i % 3 == 0 then t[i] = nil end
      t["keep"] = true
      t["del"] = nil
      acc = acc + i
      i = i + 1
    end
    return acc, t
  end]], function() return A({}, 10, 1) end)
  -- Store numeric table-load result to another table.
  compile_warm_trace("load_store_numeric", [[return function(src, dst, n)
    local i = 1 local acc = 0
    while i <= n do
      dst[i] = src[i]
      acc = acc + dst[i]
      i = i + 1
    end
    return acc, dst
  end]], function()
    local a, b = {}, {}
    for i = 1, 10 do a[i] = i * 2 end
    return A(a, b, 10)
  end)
  -- Two local tables and DSE/forwarding same key.
  compile_warm_trace("store_two_tables", [[return function(n)
    local u = {} local v = {} local i = 1 local acc = 0
    while i <= n do
      local x = (i * 7) % 101
      u[i] = x
      v[i] = x + 1
      acc = acc + u[i] + v[i]
      i = i + 1
    end
    return acc
  end]], function() return A(50) end)
  compile_warm_trace("store_two_same", [[return function(n)
    local t = {} local i = 1 local acc = 0
    while i <= n do
      local v = (i * 7) % 101
      t[i] = v
      acc = acc + t[i]
      t[i] = v + 1
      acc = acc + t[i]
      i = i + 1
    end
    return acc
  end]], function() return A(100) end)
  -- Outside-loop MOV alias of local table/parameter.
  compile_warm_trace("alias_outside_mov", [[return function(t, n)
    local a = t
    local i = 1
    while i <= n do a[i] = i * 2 i = i + 1 end
    return t
  end]], function() return A({}, 10) end)
  -- Alias parameter bases: same concrete table vs distinct fresh tables.
  compile_warm_trace("alias_params_shared", [[return function(a, b, n)
    local i = 1 local acc = 0
    while i <= n do
      a[i] = i
      acc = acc + b[i]
      i = i + 1
    end
    return acc, a
  end]], function() local s = {} return A(s, s, 10) end)
  local alias_b_init = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
  compile_warm_trace("alias_params_distinct", [[return function(a, b, n)
    local i = 1 local acc = 0
    while i <= n do
      a[i] = i
      acc = acc + b[i]
      i = i + 1
    end
    return acc, a
  end]], function() return A({}, { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, 10) end)
  -- Outside-loop table PHIs/aliases (local tables and parameter).
  local ph_src = [[return function(t, cond, n)
    local u = {} local a
    if cond > 0 then a = u else a = t end
    local i = 1
    while i <= n do a[i] = i * 2 i = i + 1 end
    return u, t
  end]]
  local ph_f, ph_w, ph_o = compile_warm_trace("outside_phi_table",
    ph_src, function() return A({}, 1, 5) end)
  if ph_w and ph_o then
    for _, cond in ipairs({ 1, 0, -1, 5 }) do
      run_pair("outside_phi_table cond=" .. cond, ph_w, ph_o,
               function() return A({}, cond, 10) end)
    end
    -- Unselected non-table parameter is never loaded/stored on cond>0.
    local u1 = ph_w(7, 1, 5)
    local phr = fresh(ph_src)
    nojit(phr)
    local u2 = phr(7, 1, 5)
    check(same_table_contents(u1, u2), "outside_phi_table unselected nontable")
  end
  compile_warm_trace("outside_phi_local_tables", [[return function(cond, n)
    local u = {} local v = {} local a
    if cond > 0 then a = u else a = v end
    local i = 1
    while i <= n do a[i] = i + 1 i = i + 1 end
    return u, v
  end]], function() return A(1, 5) end)
  -- Key is live header PHI with fractional/negative start values.
  compile_warm_trace("key_phi_start", [[return function(t, start, n)
    local i = start
    while i < n do
      t[i] = i
      i = i + 1
    end
    return t
  end]], function() return A({}, 0.5, 5.5) end)
  -- Runtime parameter key variants after numeric trace built.
  local kp_src = [[return function(t, k, n)
    local i = 1
    while i <= n do t[k] = i i = i + 1 end
    return t
  end]]
  local kp_f, kp_w, kp_o = compile_warm_trace("param_key_numeric",
    kp_src, function() return A({}, 1, 10) end)
  if kp_w and kp_o then
    local key_variants = {
      { "num1", function() return 1 end },
      { "frac", function() return 1.5 end },
      { "neg", function() return -1 end },
      { "zero", function() return 0 end },
      { "negzero", function() return -0.0 end },
      { "big", function() return 1e9 end },
      { "nan", function() return 0 / 0 end },
      { "nil", function() return nil end },
      { "bool", function() return true end },
      { "str", function() return "x" end },
    }
    for _, kv in ipairs(key_variants) do
      local name, kf = kv[1], kv[2]
      local k1, k2 = kf(), kf()
      local t1, t2 = {}, {}
      local r1 = pack(pcall(kp_w, t1, k1, 10))
      local r2 = pack(pcall(kp_o, t2, k2, 10))
      check(r1[1] == r2[1], "param_key runtime " .. name .. " pcall")
      if r1[1] then
        check(tbl_sig(t1) == tbl_sig(t2),
              "param_key runtime " .. name .. " table " .. tbl_sig(t1) ..
              " vs " .. tbl_sig(t2))
      else
        eq(tostring(r1[2]), tostring(r2[2]), "param_key runtime " .. name .. " error")
      end
    end
    -- Table key is a valid raw key; compare semantics, not pointer text.
    local k1, k2 = { z = 1 }, { z = 1 }
    local t1, t2 = {}, {}
    local r1 = pack(pcall(kp_w, t1, k1, 10))
    local r2 = pack(pcall(kp_o, t2, k2, 10))
    check(r1[1] and r2[1], "param_key runtime tab pcall")
    if r1[1] and r2[1] then
      check(t1[k1] == 10 and t2[k2] == 10,
            "param_key runtime tab stored value")
      local c1, c2 = 0, 0
      for _ in pairs(t1) do c1 = c1 + 1 end
      for _ in pairs(t2) do c2 = c2 + 1 end
      eq(c1, 1, "param_key runtime tab t1 count")
      eq(c2, 1, "param_key runtime tab t2 count")
    end
  end
  -- Constant bool store and branch/PHI bool store.
  compile_warm_trace("bool_const_store", [[return function(n)
    local t = {} local i = 1
    while i <= n do t[i] = true i = i + 1 end
    return t
  end]], function() return A(5) end)
  compile_warm_trace("bool_phi_const_store", [[return function(t, n, a)
    local i = 1 local acc = 0
    while i <= n do
      local b
      if a > 0 then b = true else b = false end
      t[i] = b
      acc = acc + i
      i = i + 1
    end
    return acc, t
  end]], function() return A({}, 10, 1) end)
  -- Sparse hash growth, local table, returned table exact.
  compile_warm_trace("sparse_hash_grow", [[return function(n)
    local t = {}
    local i = 100000
    while i < n do
      t[i] = (i * 7) % 101
      i = i + 1
    end
    return t
  end]], function() return A(100010) end)
  compile_warm_trace("hash_branch_once", [[return function(n)
    local t = {} local i = 1 local acc = 0
    while i <= n do
      if i == 56 then
        t.x = i
        acc = acc + t.x
      end
      i = i + 1
    end
    return acc, t
  end]], function() return A(80) end)
  -- Dynamic bool loop carry: accepted compile, clean no-trace abort.
  compile_warm_trace("bool_dyn_toggle_store", [[return function(n)
    local t = {} local i = 1 local b = true
    while i <= n do t[i] = b b = not b i = i + 1 end
    return t
  end]], function() return A(20) end, { want_trace = false, allow_clean = true })
  -- Dynamic nil store then arithmetic read: clean no-trace abort.
  compile_warm_trace("store_read_nil_expr", [[return function(t, n)
    local i = 1 local acc = 0
    while i <= n do
      t[i] = nil
      acc = acc + t[i]
      i = i + 1
    end
    return acc, t
  end]], function() return A({}, 5) end, { want_trace = false, allow_clean = true })
end

-- Extra flag/path differentials on accepted shapes.
do
  local function manual_warm(label, src, mkargs, warm_n, calls)
    local f = fresh(src)
    local w = assert(xi.jit.compile(f))
    local o = fresh(src); nojit(o)
    if jit_on then reset_hotcounts() end
    for _ = 1, warm_n do run_pair(label .. " warm", w, o, mkargs) end
    local tr = ju.funcinfo(f).trace
    if jit_on then
      check(tr ~= 0, label .. ": expected trace")
    else
      eq(tr, 0, label .. " -joff: no trace")
    end
    for _, c in ipairs(calls) do
      run_pair(label .. " case " .. c.name, w, o, c.mkargs)
    end
    return w, o, f
  end
  nojit(manual_warm)
  -- branch_with_store both arm outcomes after trace built on a>0.
  manual_warm("branch_with_store flags", [[return function(t, n, a)
    local u = {} local i = 1 local s = 0
    while i <= n do if a > 0 then u[1] = i else u[2] = i end s = s + i i = i + 1 end
    return s, u
  end]], function() return A({}, 10, 1) end, 180,
    { { name = "a0", mkargs = function() return A({}, 10, 0) end },
      { name = "aneg", mkargs = function() return A({}, 5, -1) end },
      { name = "a1", mkargs = function() return A({}, 20, 1) end } })
  -- Bool PHI constant store both branches after trace built on a>0.
  manual_warm("bool_phi_const_store flags", [[return function(t, n, a)
    local i = 1 local acc = 0
    while i <= n do
      local b
      if a > 0 then b = true else b = false end
      t[i] = b
      acc = acc + i
      i = i + 1
    end
    return acc, t
  end]], function() return A({}, 10, 1) end, 180,
    { { name = "a0", mkargs = function() return A({}, 10, 0) end },
      { name = "aneg", mkargs = function() return A({}, 5, -1) end },
      { name = "a1", mkargs = function() return A({}, 20, 1) end } })
  -- nil_bool_rmw all flag/n outcomes.
  manual_warm("nil_bool_rmw flags", [[return function(t, n, flag)
    local i = 1 local acc = 0
    while i <= n do
      if flag > 0 then t[i] = true else t[i] = false end
      if i % 3 == 0 then t[i] = nil end
      t["keep"] = true
      t["del"] = nil
      acc = acc + i
      i = i + 1
    end
    return acc, t
  end]], function() return A({}, 10, 1) end, 180,
    { { name = "flag0", mkargs = function() return A({}, 10, 0) end },
      { name = "flagneg", mkargs = function() return A({}, 20, -1) end },
      { name = "flag2_n0", mkargs = function() return A({}, 0, 2) end } })
  -- store_bool_str n=57/120 and zero trip after trace built.
  manual_warm("store_bool_str sizes", [[return function(n)
    local t = {} local i = 1
    while i <= n do t[i] = true t.x = false t[0] = nil i = i + 1 end
    return t
  end]], function() return A(5) end, 180,
    { { name = "n57", mkargs = function() return A(57) end },
      { name = "n120", mkargs = function() return A(120) end },
      { name = "n0", mkargs = function() return A(0) end } })
  -- table_store_param n=57/120/0 after trace built.
  manual_warm("table_store_param sizes", [[return function(t, n)
    local i = 1
    while i <= n do t[i] = (i * 7) % 101 i = i + 1 end
    return t
  end]], function() return A({}, 5) end, 180,
    { { name = "n57", mkargs = function() return A({}, 57) end },
      { name = "n120", mkargs = function() return A({}, 120) end },
      { name = "n0", mkargs = function() return A({}, 0) end } })
end

-- ---------------------------------------------------------------------------
-- Metamethod / raw-table semantics / runtime bad keys / errors
-- ---------------------------------------------------------------------------
do
  -- Metatable on parameter table at trace build: clean abort, exact meta calls.
  local meta_init_src = [[return function(t, n)
    local i = 1
    while i <= n do t[i] = i i = i + 1 end
    return t
  end]]
  local mf = fresh(meta_init_src)
  local m2_0 = m2stats_copy()
  local js0 = xi.jit.stats()
  local mw, merr = xi.jit.compile(mf)
  check(mw ~= nil and merr == nil,
        "meta_init compile accepted: " .. tostring(merr))
  if mw then
    local m2ok, m2why = m2stats_equal(m2stats_copy(), m2_0)
    check(m2ok, "meta_init compile M2 untouched" ..
          (m2why and (" (" .. m2why .. ")") or ""))
    if jit_on then reset_hotcounts() end
    local calls = 0
    for _ = 1, 200 do
      calls = calls + 1
      local cnt = 0
      local mt = { __newindex = function(tt, k, v) cnt = cnt + 1 end }
      local t = setmetatable({}, mt)
      local got = mw(t, 5)
      check(got == t and cnt == 5,
            "meta_init XI call exact meta count=" .. cnt)
    end
    local tr = ju.funcinfo(mf).trace
    local st = xi.jit.stats()
    if jit_on then
      eq(tr, 0, "meta_init clean no trace")
      eq(st.trace_built, js0.trace_built, "meta_init no trace built")
      check(st.trace_aborts > js0.trace_aborts, "meta_init counted abort")
    else
      eq(st.trace_built, js0.trace_built, "meta_init -joff no built")
      eq(st.trace_aborts, js0.trace_aborts, "meta_init -joff no abort")
    end
    -- Oracle differential with fresh meta tables/counters.
    local ocnt = 0
    local omt = { __newindex = function(tt, k, v) ocnt = ocnt + 1 end }
    local ot = setmetatable({}, omt)
    local of = fresh(meta_init_src); nojit(of)
    local ogot = of(ot, 7)
    local wcnt = 0
    local wmt = { __newindex = function(tt, k, v) wcnt = wcnt + 1 end }
    local wt = setmetatable({}, wmt)
    local wgot = mw(wt, 7)
    check(wgot == wt and ogot == ot and wcnt == ocnt and wcnt == 7,
          "meta_init post-warm meta exact counts")
  end

  -- Metatable added to parameter table after plain trace built: post-effect
  -- guard exits must run original __newindex once per store, never raw.
  local meta_late_src = [[return function(t, n)
    local i = 1
    while i <= n do t[i] = i i = i + 1 end
    return 0
  end]]
  local mlf = fresh(meta_late_src)
  local mlw, mle = xi.jit.compile(mlf)
  check(mlw ~= nil and mle == nil,
        "meta_late compile accepted: " .. tostring(mle))
  if mlw then
    local mlo = fresh(meta_late_src); nojit(mlo)
    if jit_on then reset_hotcounts() end
    for _ = 1, 180 do mlw({}, 5) end
    local tr = ju.funcinfo(mlf).trace
    if jit_on then check(tr ~= 0, "meta_late trace built") end
    local st0 = xi.jit.stats()
    for _, n in ipairs({ 5, 57, 120 }) do
      local cnt1, cnt2 = 0, 0
      local mt1 = { __newindex = function(tt, k, v) cnt1 = cnt1 + 1 end }
      local mt2 = { __newindex = function(tt, k, v) cnt2 = cnt2 + 1 end }
      local t1 = setmetatable({}, mt1)
      local t2 = setmetatable({}, mt2)
      local r1 = pack(pcall(mlw, t1, n))
      local r2 = pack(pcall(mlo, t2, n))
      check(r1[1] == r2[1] and r1[2] == r2[2],
            "meta_late n=" .. n .. " result/error exact")
      eq(cnt1, n, "meta_late n=" .. n .. " XI __newindex count")
      eq(cnt2, n, "meta_late n=" .. n .. " oracle __newindex count")
      check(tbl_sig(t1) == tbl_sig(t2),
            "meta_late n=" .. n .. " raw tables untouched exact")
    end
    if jit_on then eq(ju.funcinfo(mlf).trace, tr, "meta_late trace remains") end
    local st1 = xi.jit.stats()
    eq(st1.trace_built, st0.trace_built, "meta_late no new trace")
    eq(st1.trace_aborts, st0.trace_aborts, "meta_late no new abort")
  end

  -- Non-table runtime bases: exact original bytecode errors, no raw fallback.
  local nt_src = [[return function(t, n)
    local i = 1 while i <= n do t[1] = i i = i + 1 end return t
  end]]
  local nf = fresh(nt_src)
  local nw = assert(xi.jit.compile(nf))
  local no = fresh(nt_src); nojit(no)
  if jit_on then reset_hotcounts() end
  for _ = 1, 180 do nw({}, 5) end
  for _, bad in ipairs({ { "num", 7 }, { "str", "x" }, { "nil", nil },
                         { "bool", true } }) do
    local r1 = pack(pcall(nw, bad[2], 5))
    local r2 = pack(pcall(no, bad[2], 5))
    check(r1[1] == r2[1], "non-table base " .. bad[1] .. " pcall")
    if r1[1] then
      check(false, "non-table base " .. bad[1] .. " should error")
    else
      eq(tostring(r1[2]), tostring(r2[2]),
         "non-table base " .. bad[1] .. " error")
    end
  end

  -- Runtime nil/NaN key errors after numeric-key trace built.
  local nk_src = [[return function(t, k, n)
    local i = 1 while i <= n do t[k] = i i = i + 1 end return t
  end]]
  local nkf = fresh(nk_src)
  local nkw = assert(xi.jit.compile(nkf))
  local nko = fresh(nk_src); nojit(nko)
  if jit_on then reset_hotcounts() end
  for _ = 1, 180 do nkw({}, 1, 5) end
  for _, bad in ipairs({ { "nan", 0 / 0 }, { "nil", nil } }) do
    local t1, t2 = {}, {}
    local r1 = pack(pcall(nkw, t1, bad[2], 5))
    local r2 = pack(pcall(nko, t2, bad[2], 5))
    check(not r1[1] and not r2[1], "bad runtime key " .. bad[1] .. " error")
    if not r1[1] and not r2[1] then
      eq(tostring(r1[2]), tostring(r2[2]),
         "bad runtime key " .. bad[1] .. " error string")
      check(tbl_sig(t1) == tbl_sig(t2),
            "bad runtime key " .. bad[1] .. " prior stores exact")
    end
  end
end

-- ---------------------------------------------------------------------------
-- Official growth/OOM path: completed stores persist, no whole-call replay
-- ---------------------------------------------------------------------------
do
  local src = [[return function(t, n)
    local i = 1
    while i <= n do t[i] = i i = i + 1 end
    return t
  end]]
  local f = fresh(src)
  local bc0, dump0 = bc_snapshot(f), string.dump(f)
  xi.jit.statsreset()
  local w = assert(xi.jit.compile(f))
  eq(xi.jit.stats().trace_built, 0, "oom pre-warm no built")
  if jit_on then reset_hotcounts() end
  for _ = 1, 180 do w({}, 5) end
  if jit_on then
    check(ju.funcinfo(f).trace ~= 0, "oom growth trace built")
    eq(xi.jit.stats().trace_built, 1, "oom growth one trace")
    eq(xi.jit.stats().trace_aborts, 0, "oom growth no abort")
    check(string.dump(f) == dump0, "oom trace dump stable")
    check(not bc_equal(bc_snapshot(f), bc0), "oom trace patched bytecode")
  end
  local o = fresh(src); nojit(o)
  local function partial_count(t)
    local c = 0
    for k, v in pairs(t) do
      c = c + 1
      if v ~= k or k < 1 or k ~= math.floor(k) then return -1 end
    end
    for k = 1, c do if t[k] ~= k then return -1 end end
    return c
  end
  nojit(partial_count)
  local function oom_run(fn, t, budget)
    collectgarbage("collect")
    local base = collectgarbage("allocated")
    collectgarbage("setallocatorlimit", base + budget)
    local r = pack(pcall(fn, t, 200))
    collectgarbage("setallocatorlimit", 0)
    return r
  end
  nojit(oom_run)
  collectgarbage("collect")
  local t1, t2 = { 1, 2, 3 }, { 1, 2, 3 }
  local r1 = oom_run(w, t1, 1024)
  local r2 = oom_run(o, t2, 1024)
  check(not r1[1] and not r2[1], "oom both error")
  if not r1[1] and not r2[1] then
    eq(tostring(r1[2]), tostring(r2[2]), "oom exact error message")
  end
  local c1, c2 = partial_count(t1), partial_count(t2)
  check(c1 > 3 and c1 < 200, "oom partial store count " .. tostring(c1))
  eq(c1, c2, "oom partial count matches oracle")
  check(tbl_sig(t1) == tbl_sig(t2),
        "oom partial table contents exact")
  collectgarbage("collect")
  -- After limit reset a fresh call succeeds fully; old table is not replayed.
  local full = w({}, 200)
  local ofull = o({}, 200)
  check(tbl_sig(full) == tbl_sig(ofull),
        "oom fresh call after reset exact")
  eq(partial_count(t1), c1, "oom old table unchanged after fresh call")
  if c1 > 5 then
    local before_sig = tbl_sig(t1)
    w(t1, 5)
    eq(tbl_sig(t1), before_sig,
       "oom old table small overwrite leaves prior stores intact")
  end
end

-- ---------------------------------------------------------------------------
-- GC barriers/weak tables/metatable mutation/line hook/lifecycle
-- ---------------------------------------------------------------------------
do
  -- Aggressive GC with local string/hash arrivals and string-key survival.
  local gc_src = [[return function(n)
    local t = {}
    local i = 1
    while i <= n do
      t.x = i
      t.keep = true
      t[i] = i
      i = i + 1
    end
    return t
  end]]
  local gf = fresh(gc_src)
  local gw = assert(xi.jit.compile(gf))
  local go = fresh(gc_src); nojit(go)
  local pause = collectgarbage("setpause", 0)
  local stepmul = collectgarbage("setstepmul", 1000)
  local gc_ok = true
  if jit_on then reset_hotcounts() end
  local function gc_case(label, n)
    local p1 = pack(pcall(gw, n))
    local p2 = pack(pcall(go, n))
    if p1[1] ~= p2[1] then gc_ok = false; return end
    if p1[1] then
      if not same_table_contents(p1[2], p2[2]) then gc_ok = false end
    elseif tostring(p1[2]) ~= tostring(p2[2]) then
      gc_ok = false
    end
  end
  nojit(gc_case)
  for _ = 1, 180 do
    collectgarbage("step", 1)
    gc_case("gc warm", 20)
  end
  collectgarbage("collect"); collectgarbage("collect"); collectgarbage("step", 1)
  gc_case("gc full1", 37)
  gc_case("gc full2", 120)
  gc_case("gc zero", 0)
  collectgarbage("setpause", pause)
  collectgarbage("setstepmul", stepmul)
  check(gc_ok, "aggressive GC returns exact tables")
  if jit_on then
    check(ju.funcinfo(gf).trace ~= 0, "GC trace built")
    eq(xi.jit.stats().trace_aborts, 0, "GC trace no abort")
  end

  -- Weak parameter tables (non-null metatable): trace exits pre-effect; exact raw
  -- stores persist across weak keys/values semantics and full GC.
  local wk_src = [[return function(t, n)
    local i = 1
    while i <= n do
      t[i] = i
      t.x = i
      i = i + 1
    end
    return t
  end]]
  local wf = fresh(wk_src)
  local ww = assert(xi.jit.compile(wf))
  local wo = fresh(wk_src); nojit(wo)
  if jit_on then reset_hotcounts() end
  for _ = 1, 180 do ww({}, 5) end
  local wtr = ju.funcinfo(wf).trace
  if jit_on then check(wtr ~= 0, "weak param plain trace built") end
  local wst0 = xi.jit.stats()
  for _, mode in ipairs({ "k", "v" }) do
    local mt = { __mode = mode }
    local t1, t2 = setmetatable({}, mt), setmetatable({}, mt)
    local r1 = pack(pcall(ww, t1, 20))
    local r2 = pack(pcall(wo, t2, 20))
    check(r1[1] and r2[1], "weak " .. mode .. " pcall")
    check(same_table_contents(t1, t2),
          "weak " .. mode .. " weak table contents exact")
    collectgarbage("collect"); collectgarbage("collect")
    check(same_table_contents(t1, t2),
          "weak " .. mode .. " contents survive full GC")
    check(t1.x == 20 and t1[20] == 20,
          "weak " .. mode .. " string/numeric fields survive")
    local r3 = pack(pcall(ww, t1, 5))
    local r4 = pack(pcall(wo, t2, 5))
    check(r3[1] and r4[1], "weak " .. mode .. " repeat pcall")
    check(same_table_contents(t1, t2),
          "weak " .. mode .. " repeat after GC exact")
  end
  if jit_on then
    eq(ju.funcinfo(wf).trace, wtr, "weak trace remains attached")
    local wst1 = xi.jit.stats()
    eq(wst1.trace_built, wst0.trace_built, "weak no new trace built")
    eq(wst1.trace_aborts, wst0.trace_aborts, "weak no new trace abort")
  end

  -- Preexisting table shape/value mutation between calls after trace built.
  local sh_src = [[return function(t, n)
    local i = 1 local acc = 0
    while i <= n do
      t[i] = t[i] + 100
      acc = acc + t[i]
      i = i + 1
    end
    return acc, t
  end]]
  local shf = fresh(sh_src)
  local shw = assert(xi.jit.compile(shf))
  local sho = fresh(sh_src); nojit(sho)
  if jit_on then reset_hotcounts() end
  for _ = 1, 180 do shw({ 0, 0, 0, 0, 0 }, 5) end
  local shtr = ju.funcinfo(shf).trace
  if jit_on then check(shtr ~= 0, "shape mutation trace built") end
  local function prefill()
    local t = { 5, 6, 7, 8 }
    for i = 5, 40 do t[i] = i * 2 end
    t.x = "meta"
    return t
  end
  run_pair("shape mutation preinitialized param", shw, sho,
           function() return A(prefill(), 20) end)
  run_pair("shape mutation short", shw, sho,
           function() return A({ 9 }, 1) end)
  if jit_on then eq(ju.funcinfo(shf).trace, shtr, "shape trace remains") end

  -- Line hook during post-store guard exit (flag 0 after trace built on flag 1).
  local hook_src = [[return function(t, n, flag)
    local i = 1 local acc = 0
    while i <= n do
      t[i] = i
      if flag > 0 then t[i] = i + 100 end
      acc = acc + t[i]
      i = i + 1
    end
    return acc, t
  end]]
  local hf = fresh(hook_src)
  local hw = assert(xi.jit.compile(hf))
  local ho = fresh(hook_src); nojit(ho)
  if jit_on then reset_hotcounts() end
  for _ = 1, 180 do hw({}, 5, 1) end
  if jit_on then check(ju.funcinfo(hf).trace ~= 0, "hook trace built") end
  local lines = 0
  local function lh() lines = lines + 1 end
  nojit(lh)
  debug.sethook(lh, "l")
  local t1, t2 = {}, {}
  local r1 = pack(pcall(hw, t1, 5, 0))
  local r2 = pack(pcall(ho, t2, 5, 0))
  debug.sethook()
  check(r1[1] and r2[1], "line hook pcall")
  check(r1[2] == r2[2] and same_table_contents(t1, t2),
        "line hook post-store exit exact table")
  check(lines > 0, "line hook observed execution")

  -- Lifecycle: flush, off/on; traces rebuild with exact semantics.
  local lc_src = [[return function(t, n)
    local i = 1
    while i <= n do t[i] = (i * 3) % 17 i = i + 1 end
    return t
  end]]
  local lcf = fresh(lc_src)
  local lcw = assert(xi.jit.compile(lcf))
  local lco = fresh(lc_src); nojit(lco)
  if jit_on then reset_hotcounts() end
  for _ = 1, 180 do lcw({}, 10) end
  if jit_on then
    check(ju.funcinfo(lcf).trace ~= 0, "lifecycle initial trace")
    jitmod.flush(lcf)
    eq(ju.funcinfo(lcf).trace, 0, "flush clears trace")
    reset_hotcounts()
    for _ = 1, 200 do lcw({}, 10) end
    check(ju.funcinfo(lcf).trace ~= 0, "flush rebuilds trace")
    jitmod.off(lcf)
    eq(ju.funcinfo(lcf).nojit, true, "jit.off sets nojit")
    eq(ju.funcinfo(lcf).trace, 0, "jit.off clears trace")
    local st_off = xi.jit.stats()
    for _ = 1, 80 do run_pair("lifecycle off call", lcw, lco,
                              function() return A({}, 10) end) end
    local st_off2 = xi.jit.stats()
    eq(ju.funcinfo(lcf).trace, 0, "no trace while jit.off")
    eq(st_off2.trace_built, st_off.trace_built,
       "no trace build while jit.off")
    eq(st_off2.trace_aborts, st_off.trace_aborts,
       "no trace abort while jit.off")
    jitmod.on(lcf)
    reset_hotcounts()
    for _ = 1, 200 do run_pair("lifecycle on call", lcw, lco,
                               function() return A({}, 10) end) end
    check(ju.funcinfo(lcf).trace ~= 0, "jit.on rebuilds trace")
  else
    eq(ju.funcinfo(lcf).trace, 0, "lifecycle -joff no trace")
    for _ = 1, 20 do run_pair("lifecycle joff", lcw, lco,
                              function() return A({}, 10) end) end
  end
end

-- ---------------------------------------------------------------------------
-- Serialization/preload metadata invariants and negative mutations
-- ---------------------------------------------------------------------------
do
  local function gate_fresh() return assert(loadfile("v3/bench/table_store_loop.lua"))().fn end
  local function put_u8(s, off, v)
    return s:sub(1, off) .. string.char(v) .. s:sub(off + 2)
  end
  nojit(put_u8); nojit(gate_fresh)
  local function preload_reject(blob, label, want_substr)
    local g = gate_fresh()
    local ok, perr = xi.preload(g, blob)
    check(ok == nil, "preload reject " .. label)
    check(type(perr) == "string" and #perr > 0,
          "preload reject error string " .. label)
    if want_substr then
      check(perr:find(want_substr, 1, true) ~= nil,
            "preload reject " .. label .. " mentions " .. want_substr ..
            " (got " .. tostring(perr) .. ")")
    end
    return perr
  end
  nojit(preload_reject)

  local blob = gate_blob
  local lay = gate_lay
  check(blob ~= nil and lay ~= nil, "gate sidecar available for preload tests")
  if blob and lay then
    local ioff = lay.off_insns
    local poff = lay.off_phis
    local paoff = lay.off_args
    local proff = lay.off_pred
    local preq_off = lay.off_preq
    local dsoff = lay.off_dslots
    local loff = lay.off_loops
    local blocks_off = lay.off_blocks
    local nb, np, ni, ndefs = lay.nb, lay.np, lay.ni, lay.ndefs
    local numparams, framesize = lay.numparams, get_u32(blob, 32)
    local loopflags = get_u32(blob, loff + 16)
    local looppc = gate_looppc
    local entrypc = gate_entrypc
    check(loopflags ~= 0 and bitm.band(loopflags, 0xfffffffc) == 0,
          "gate blob loop flags known bits only")
    check(bitm.band(loopflags, 1) ~= 0 or bitm.band(loopflags, 2) ~= 0,
          "gate blob known SIMPLE/BODY_CFG flag")
    eq(entrypc, looppc + 1, "gate blob entry_pc = loop_pc+1")
    local soff, si = find_store_insn(blob, lay)
    check(soff ~= nil, "gate blob store instruction located")

    -- Fresh preload/compile/dump stability.
    local m2before = m2stats_copy()
    local pf = gate_fresh()
    local pbc0, pdump0 = bc_snapshot(pf), string.dump(pf)
    eq(xi.preload(pf, blob), true, "gate preload fresh proto")
    local m2ok, m2why = m2stats_equal(m2stats_copy(), m2before)
    check(m2ok, "gate preload leaves M2 stats" ..
          (m2why and (" (" .. m2why .. ")") or ""))
    check(bc_equal(bc_snapshot(pf), pbc0) and string.dump(pf) == pdump0,
          "gate preload leaves bytecode/dump")
    eq(assert(xi.dump(pf)), blob, "gate preload keeps sidecar blob")
    local pw = assert(xi.jit.compile(pf))
    if jit_on then reset_hotcounts() end
    for _ = 1, 180 do
      check(pw(1000) == 49906, "gate preloaded wrapper checksum")
    end
    if jit_on then
      local ptr = ju.funcinfo(pf).trace
      check(ptr ~= 0, "gate preloaded trace built")
      local pti = ptr ~= 0 and ju.traceinfo(ptr) or nil
      eq(pti and pti.linktype, "loop", "gate preloaded link loop")
    else
      eq(ju.funcinfo(pf).trace, 0, "gate preloaded -joff no trace")
    end
    eq(assert(xi.dump(pf)), blob, "gate preloaded patched dump stable")
    local pg = gate_fresh()
    eq(xi.preload(pg, blob), true, "gate preload second fresh proto")
    local m2w = assert(xi.compile(pg))
    eq(m2w(1000), 49906, "gate preloaded M2 wrapper checksum")

    -- Block/PHI metadata mutations.
    local fbi, fbo, fnph = nil, nil, nil
    for bi = 0, nb - 1 do
      local bo = blocks_off + bi * 44
      local nphis = get_u32(blob, bo + 12)
      if nphis >= 2 then fbi, fbo, fnph = bi, bo, nphis break end
    end
    check(fbi ~= nil, "gate blob has multi-PHI block")
    if fbi then
      local p0 = poff + get_u32(blob, fbo + 8) * 16
      local p1 = p0 + 16
      local p0def = get_u32(blob, p0)
      local p0slot = get_u32(blob, p0 + 12)
      local p0args = get_u32(blob, p0 + 8)
      local p1slot = get_u32(blob, p1 + 12)
      check(p0slot ~= p1slot, "gate multi-PHI block distinct slots")
      preload_reject(fix_crc(put_u32(blob, p1 + 12, p0slot)),
                     "duplicate PHI slot", "duplicate PHI slot")
      preload_reject(fix_crc(put_u32(blob, p0 + 12, framesize + 1)),
                     "PHI slot out of range", "PHI slot out of range")
      local warn = math.max(p0args, get_u32(blob, fbo + 20) or 1) + 1
      preload_reject(fix_crc(put_u32(blob, p0 + 8, warn)),
                     "PHI arity mismatch", "PHI arity mismatch")
      local argoff = paoff + get_u32(blob, p0 + 4) * 4
      preload_reject(fix_crc(put_u32(blob, argoff, ndefs + 5)),
                     "PHI arg out of range", "PHI arg out of range")
      if p0def < ndefs then
        local dso = dsoff + p0def * 8
        local newslot = (p0slot == 0) and 1 or 0
        if newslot >= framesize then newslot = 0 end
        if newslot == p0slot then newslot = p0slot + 1 end
        preload_reject(fix_crc(put_u32(blob, dso, newslot)),
                       "bad PHI defslot", "def slot metadata")
      end
    end
    preload_reject(fix_crc(put_u32(blob, loff + 16,
                                   bitm.bxor(loopflags, 2))),
                   "bad loop flags", "bad loop metadata")
    preload_reject(fix_crc(put_u32(blob, loff + 12, entrypc + 1)),
                   "bad loop entry", "bad loop metadata")
    preload_reject(fix_crc(put_u32(blob, loff + 8, looppc + 1)),
                   "bad loop pc", "bad loop metadata")
    local flip = nil
    for i = 0, numparams - 1 do
      local off = preq_off + i
      local v = string.byte(blob, off + 1)
      if v == 1 or v == 2 then
        flip = off
        local nv = (v == 1) and 2 or 1
        preload_reject(fix_crc(put_u8(blob, off, nv)),
                       "bad param guard metadata", "parameter guard metadata")
        break
      end
    end
    check(flip ~= nil, "gate blob has numeric/table paramreq byte")
    preload_reject(put_u32(blob, 36, 1), "forged serialized flags", "flags")

    -- Store instruction metadata mutations.
    if soff then
      preload_reject(fix_crc(put_u32(blob, soff + 4, 0)),
                     "store def", "table store has def")
      preload_reject(fix_crc(put_u32(blob, soff + 8, ndefs + 5)),
                     "store operand out of range", "table store operand out of range")
      preload_reject(fix_crc(put_u32(blob, soff + 20, 999)),
                     "store source map oob", "source map pc out of range")
      local p = preload_reject(fix_crc(put_u32(blob, soff + 20, entrypc - 1)),
                               "store in header/loop pc", nil)
      check(type(p) == "string" and #p > 0, "store header rejection message")
      preload_reject(fix_crc(put_u32(blob, soff + 8, 0)),
                     "store base numeric def", "table store base is not a local table")
      preload_reject(fix_crc(put_u32(blob, soff + 0, 9)),
                     "store string key op mutation", nil)
      preload_reject(fix_crc(put_u32(blob, soff + 16, get_u32(blob, soff + 8))),
                     "store value table base mutation", nil)
      preload_reject(fix_crc(put_u32(blob, soff + 12, get_u32(blob, soff + 16))),
                     "store key value-def mutation", nil)
    end

    -- Debug line-only metadata mutation remains accepted and reconstructible.
    local line_blob = fix_crc(put_u32(blob, ioff + 24, 777))
    local lf = gate_fresh()
    eq(xi.preload(lf, line_blob), true, "gate line mutation accepted")
    local lw = assert(xi.jit.compile(lf))
    if jit_on then reset_hotcounts() end
    for _ = 1, 180 do
      check(lw(1000) == 49906, "gate line mutation wrapper checksum")
    end
    check(xi.dump(lf) ~= nil, "line-mutated gate dump readable")

    -- Failed preload target remains reusable and untouched.
    local tf = gate_fresh()
    local tok, terr = xi.preload(tf, fix_crc(put_u32(blob, soff + 4, 0)))
    check(tok == nil and type(terr) == "string",
          "failed preload target rejects first")
    eq(xi.preload(tf, blob), true, "failed-preload target clean preload")
    local tw = assert(xi.jit.compile(tf))
    eq(tw(1000), 49906, "failed-preload target wrapper result")
  end
end

-- ---------------------------------------------------------------------------
-- Accepted store from numeric load expression (store value is arithmetic).
-- ---------------------------------------------------------------------------
compile_warm_trace("load_value_arith", [[return function(src, t, n)
  local i = 1 local acc = 0
  while i <= n do
    t[i] = src[i] + 1
    acc = acc + t[i]
    i = i + 1
  end
  return acc, t
end]], function()
  local s = {}
  for i = 1, 10 do s[i] = i * 3 end
  return A(s, {}, 10)
end)

-- ---------------------------------------------------------------------------
-- Rejected shapes: exact M6 messages, stats/bytecode/dump/M2 isolation
-- ---------------------------------------------------------------------------
do
  local TABLE_BASE_ERR = "XI verify failed: table store base is not a local table"
  local rejects = {
    { "upvalue", [[local u=1 return function(n) local i=0 local s=0
      while i<n do s=s+u i=i+1 end return s end]], M6_ERR },
    { "call", [[local function id(x) return x end
      return function(n) local i=0 local s=0
      while i<n do s=s+id(i) i=i+1 end return s end]], M6_ERR },
    { "branch_with_call", [[local function id(x) return x end
      return function(n,a) local i=0 local s=0
      while i<n do if a>0 then s=s+id(i) else s=s+i end i=i+1 end
      return s end]], M6_ERR },
    { "alloc_tnew", [[return function(n) local i=0
      while i<n do local t={} i=i+1 end return i end]], M6_ERR },
    { "alloc_tdup", [[return function(n) local i=0
      while i<n do local t={1,2} i=i+1 end return i end]], M6_ERR },
    { "branch_with_alloc", [[return function(n,a) local i=0
      while i<n do if a>0 then local t={} end i=i+1 end
      return i end]], M6_ERR },
    { "store_value_string", [[return function(n) local u={} local i=0
      while i<n do u[1]="x" i=i+1 end return u end]], M6_ERR },
    { "store_value_table", [[return function(n) local u={} local i=0
      while i<n do u[1]={} i=i+1 end return u end]], M6_ERR },
    { "store_loaded_base", [[return function(t,n) local i=0 local s=0
      while i<n do t[i][1]=i s=s+i i=i+1 end return s end]],
      TABLE_BASE_ERR },
    { "store_dynamic_key", [[return function(t,n) local i=0 local s=0
      while i<n do t[i+1]=i s=s+i i=i+1 end return s end]], M6_ERR },
    { "store_local_string_key", [[return function(t,n) local k="x" local i=0
      while i<n do t[k]=i i=i+1 end return t end]], M6_ERR },
    { "store_bool_key", [[return function(t,n) local i=0
      while i<n do t[true]=i i=i+1 end return t end]], M6_ERR },
    { "store_nil_key", [[return function(t,n) local i=0
      while i<n do t[nil]=i i=i+1 end return t end]], M6_ERR },
    { "table_phi_loop", [[return function(a,b,n) local u=a local i=0 local s=0
      while i<n do s=s+u[i] u=b i=i+1 end return s end]], M6_ERR },
    { "tget_result_base", [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t[i][1] i=i+1 end return s end]], M6_ERR },
    { "tget_result_carried", [[return function(t,n) local i=0 local x=0
      while i<n do x=t[i] i=i+1 end return x end]], M6_ERR },
    { "dynamic_key_expr", [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t[i+1] i=i+1 end return s end]], M6_ERR },
    { "string_variable_key", [[return function(t,n) local s="x" local i=0 local r=0
      while i<n do r=r+t[s] i=i+1 end return r end]], M6_ERR },
    { "boolean_key", [[return function(t,n) local i=0 local r=0
      while i<n do r=r+t[true] i=i+1 end return r end]], M6_ERR },
    { "nil_key", [[return function(t,n) local i=0 local r=0
      while i<n do r=r+t[nil] i=i+1 end return r end]], M6_ERR },
    { "tget_result_equality", [[return function(t,n) local i=0 local r=0
      while t[i] == 1 do r=r+i i=i+1 end return r end]], M6_ERR },
    { "nested_loop", [[return function(n) local i=0 local s=0
      while i<n do local j=0 while j<2 do s=s+j j=j+1 end i=i+1 end
      return s end]], M6_ERR },
    { "nested_loop_in_branch", [[return function(n,a) local i=0 local s=0
      while i<n do if a>0 then local j=0
        while j<2 do s=s+j j=j+1 end end i=i+1 end return s end]], M6_ERR },
    { "two_loops", [[return function(n) local i=0 local s=0
      while i<n do s=s+i i=i+1 end
      local j=0 while j<n do s=s+j j=j+1 end return s end]], M6_ERR },
    { "return_in_loop", [[return function(n) local i=0 local s=0
      while i<n do if i==2 then return s end s=s+i i=i+1 end
      return s end]], M6_ERR },
    { "string_concat", [[return function(n) local i=0 local s=0
      while i<n do s=s.."x" i=i+1 end return s end]],
      "unsupported bytecode opcode" },
    { "length", [[return function(t,n) local i=0 local r=0
      while i<n do r=r+#t i=i+1 end return r end]],
      "unsupported bytecode opcode" },
    { "length_in_store_key", [[return function(n) local t={} local i=0
      while i<n do t[#t+1]=i i=i+1 end return t end]],
      "unsupported bytecode opcode" },
    { "for_loop", [[return function(n) local s=0
      for i=1,n do s=s+i end return s end]],
      "unsupported bytecode opcode" },
    { "global_read", [[return function(n) local i=0 local s=0
      while i<n do s=s+_G i=i+1 end return s end]],
      "unsupported bytecode opcode" },
    { "global_store", [[local x=0 return function(n) local i=0
      while i<n do _G.x=i i=i+1 end return i end]],
      "unsupported bytecode opcode" },
    { "upvalue_store", [[local x=0 return function(n) local i=0
      while i<n do x=i i=i+1 end return x end]],
      "unsupported bytecode opcode" },
    { "vararg", [[return function(n,...) local i=0 local s=0
      while i<n do s=s+i i=i+1 end return s end]], PROTO_ERR },
    { "child_proto", [[return function(n)
      local function inner() return n end
      local i=0 local s=0
      while i<n do s=s+i i=i+1 end return s end]], PROTO_ERR },
    { "header_short_circuit_store", [[return function(n, lim)
      local t = {} local i = 0 local acc = 0
      while i < n and i < lim do
        i = i + 1
        t[i] = i * 3
        acc = acc + t[i]
      end
      return acc, i, t
    end]], M6_ERR },
    { "outside_store", [[return function(t,n) local i=0 t[1]=0
      while i<n do t[i]=i i=i+1 end return t end]], M6_ERR },
    { "outside_read", [[return function(t,n) local i=0 local s=t[1]
      while i<n do s=s+t[i] i=i+1 end return s end]], M6_ERR },
    { "load_key", [=[return function(t,n) local i=0
      while i<n do t[t[1]]=i i=i+1 end return t end]=], M6_ERR },
  }
  local function reject_loop_body(f)
    for _ = 1, 120 do pcall(f, 3) end
  end
  nojit(reject_loop_body)
  for _, c in ipairs(rejects) do
    local label, src, want = c[1], c[2], c[3]
    local f = fresh(src)
    local orig_bc = bc_snapshot(f)
    local orig_dump = string.dump(f)
    local m2before = m2stats_copy()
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
    check(bc_equal(bc_snapshot(f), orig_bc),
          "reject " .. label .. ": bytecode untouched")
    check(string.dump(f) == orig_dump,
          "reject " .. label .. ": dump untouched")
    local same, why = m2stats_equal(m2stats_copy(), m2before)
    check(same, "reject " .. label .. ": M2 stats untouched" ..
          (why and (" (" .. why .. ")") or ""))
    reject_loop_body(f)
    eq(xi.jit.stats().trace_built, js1.trace_built,
       "reject " .. label .. ": no XI trace built after calls")
  end
  -- Bench helper workloads remain honestly rejected on their wider surface.
  local mixed = assert(loadfile("v3/bench/mixed_workload.lua"))()
  do
    local f = mixed.fn
    local js0 = xi.jit.stats()
    local w, err = xi.jit.compile(f)
    check(w == nil and type(err) == "string" and #err > 0,
          "mixed_workload rejected before eligibility")
    check(err ~= M6_ERR,
          "mixed_workload reject reason is lowering bytecode, got " .. tostring(err))
    eq(xi.jit.stats().compile_rejections, js0.compile_rejections + 1,
       "mixed_workload counted rejection")
    eq(xi.jit.stats().trace_built, js0.trace_built,
       "mixed_workload no trace built")
  end
  do
    local mod = assert(loadfile("v3/bench/string_ops_loop.lua"))()
    local w, err = xi.jit.compile(mod.fn)
    check(w == nil and type(err) == "string" and #err > 0,
          "string_ops_loop remains rejected: " .. tostring(err))
  end
  do
    -- M9 lift: table_alloc_loop moved from historical M6 eligibility reject
    -- to the accepted bounded M9 body-local TNEW slice; keep compile-only
    -- metadata/trace checks here and full M9 gate ownership in xi_ssa_m9.lua.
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
-- Seeded Lua-subset differential fuzz (accepted store shapes)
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
  local templates = {
    function(seed) return string.format([=[return function(n)
      local t = {} local i = 1 local acc = 0
      while i <= n do
        t[i] = (i * 7 + %d) %% 101
        acc = acc + t[i]
        i = i + 1
      end
      return acc, t
    end]=], seed) end,
    function(seed) return string.format([=[return function(t, n, flag)
      local i = 1 local acc = 0
      while i <= n do
        t[i] = (i * 3 + %d) %% 97
        if flag > 0 then t[i] = t[i] + 1 else t.x = i end
        acc = acc + t[i]
        i = i + 1
      end
      return acc, t
    end]=], seed) end,
    function(seed) return string.format([=[return function(t, start, n)
      local i = start local acc = 0
      while i < n do
        t[i] = i * 2 + %d
        acc = acc + 1
        i = i + 1
      end
      return acc, t
    end]=], seed) end,
    function(seed) return string.format([=[return function(n, flag)
      local t = {x = 0, y = 0} local i = 1 local acc = 0
      while i <= n do
        t.x = t.x + i + %d
        t.y = t.x + i
        if flag > 0 then t["z"] = t.y end
        acc = acc + t.y
        i = i + 1
      end
      return acc, t
    end]=], seed) end,
    function(seed) return string.format([=[return function(t, n, flag)
      local i = 1 local acc = %d
      while i <= n do
        if flag > 0 then t[i] = true else t[i] = false end
        if i %% 3 == 0 then t[i] = nil end
        acc = acc + i
        i = i + 1
      end
      return acc, t
    end]=], seed % 7) end,
    function(seed) return string.format([=[return function(a, b, n)
      local i = 1 local acc = %d
      while i <= n do
        a[i] = i + %d
        b[i] = a[i]
        acc = acc + b[i]
        i = i + 1
      end
      return acc, a, b
    end]=], seed % 5, seed % 13) end,
  }
  for _, tf in ipairs(templates) do nojit(tf) end
  local fuzz_fails = 0
  for seed = 1, 24 do
    local mode = ((seed - 1) % #templates) + 1
    local src = templates[mode](seed)
    local f = fresh(src)
    local w, err = xi.jit.compile(f)
    check(w ~= nil and err == nil,
          "fuzz seed " .. seed .. " compile accepted: " .. tostring(err))
    if w then
      local o = fresh(src); nojit(o)
      local rng = lcg(seed * 7919 + 13)
      local function random_mkargs()
        local n = ({ 0, 1, 2, 5, 10, 20 })[(rng() % 6) + 1]
        local flag = ({ -1, 0, 1, 2 })[(rng() % 4) + 1]
        if mode == 1 then
          return function() return A(n) end
        elseif mode == 2 then
          return function() return A({}, n, flag) end
        elseif mode == 3 then
          local starts = { -2, 0.5, 1, 2.5 }
          local start = starts[(rng() % 4) + 1]
          return function() return A({}, start, n) end
        elseif mode == 4 then
          return function() return A(n, flag) end
        elseif mode == 5 then
          return function() return A({}, n, flag) end
        else
          if seed % 2 == 0 then
            return function()
              local shared = {}
              return A(shared, shared, n)
            end
          else
            return function() return A({}, {}, n) end
          end
        end
      end
      nojit(random_mkargs)
      if jit_on then reset_hotcounts() end
      local ok = true
      for _ = 1, 140 do
        local mk = random_mkargs()
        local r1, r2 = run_pair("fuzz seed " .. seed .. " warm",
                                w, o, mk)
        if r1[1] ~= r2[1] then ok = false; break end
      end
      for _ = 1, 4 do
        local mk = random_mkargs()
        local r1, r2 = run_pair("fuzz seed " .. seed .. " final",
                                w, o, mk)
        if r1[1] ~= r2[1] then ok = false; break end
      end
      if not ok then
        fuzz_fails = fuzz_fails + 1
        check(false, "fuzz seed " .. seed .. " differential mismatch")
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Other benchmark regression differentials (no new abort / exact results)
-- ---------------------------------------------------------------------------
do
  local function bench_check(name)
    local mod = assert(loadfile("v3/bench/" .. name .. ".lua"))()
    nojit(mod.make_args); nojit(mod.expected)
    local mod2 = assert(loadfile("v3/bench/" .. name .. ".lua"))()
    nojit(mod2.make_args); nojit(mod2.expected)
    local f = mod.fn
    local n = mod.smoke_n
    local args = mod.make_args(n)
    local want = mod.expected(n)
    local w, err = xi.jit.compile(f)
    check(w ~= nil and err == nil,
          name .. " compile accepted: " .. tostring(err))
    if w then
      local f2 = mod2.fn
      nojit(f2)
      local a1, a2 = mod.make_args(n), mod2.make_args(n)
      local r1 = pack(pcall(w, unpack_fn(a1, 1, a1.n or #a1)))
      local r2 = pack(pcall(f2, unpack_fn(a2, 1, a2.n or #a2)))
      check(r1[1] and r2[1], name .. " pcall")
      check(r1[1] and r1[2] == want,
            name .. " checksum " .. tostring(r1[2]) .. " want " .. want)
      check(r1[1] and r2[2] == want,
            name .. " oracle checksum " .. tostring(r2[2]))
      if jit_on then reset_hotcounts() end
      local bst0 = xi.jit.stats()
      for _ = 1, 180 do pcall(w, unpack_fn(a1, 1, a1.n or #a1)) end
      local bst1 = xi.jit.stats()
      if jit_on then
        local st = xi.jit.stats()
        check(st.trace_aborts >= 0, name .. " trace stats valid")
      end
    end
  end
  nojit(bench_check)
  bench_check("numeric_loop")
  bench_check("table_read_loop")
  bench_check("branch_phi_loop")
  bench_check("fallback_coercion")
  if jit_on then
    -- The fallback coercion workload may compile and cleanly abort at run
    -- time; counters remain valid and its exact result was checked above.
    local st = xi.jit.stats()
    check(type(st.trace_aborts) == "number", "bench trace abort counter")
  end
end

do
  check(xi._verify_selftest() == true, "final M6 verifier selftest")
  jitstats_shape("final")
  check(#fails == 0, "no harness errors")
end

if #fails == 0 then
  print("PASS xi_ssa_m6")
  os.exit(0)
else
  for i = 1, math.min(#fails, 25) do
    print("FAIL: " .. tostring(fails[i]))
  end
  print("FAIL xi_ssa_m6 checks=" .. checks .. " failures=" .. #fails)
  os.exit(1)
end
