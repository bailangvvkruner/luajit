-- Verifier-only development probe: dump raw M9 table_alloc_loop trace IR,
-- snapshots, bytecode patch, exact gate checksums, forced-GC stress, and a
-- guard-exit/original-bytecode parity probe. Diagnostic evidence, not the
-- acceptance oracle (trace_audit.lua/gate_values.txt are the acceptance audit).
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")
if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end

local function load_mod()
  local m = assert(loadfile("v3/bench/table_alloc_loop.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
local function bc_snap(fn)
  local t = {}
  for pc = 0, 200 do
    local ins = ju.funcbc(fn, pc)
    if ins == nil then break end
    t[pc + 1] = ins
  end
  return t
end
local function bc_op(ins) return bit.band(ins, 0xff) end
local function reset_hotcounts() jitmod.off(); jitmod.on() end
jitmod.off(load_mod); jitmod.off(bc_snap); jitmod.off(bc_op)
jitmod.off(reset_hotcounts)

local function dump_trace(tag, f, orig)
  local trace = ju.funcinfo(f).trace
  if trace <= 0 then print(tag, "TRACE", 0); return false end
  local ti = ju.traceinfo(trace)
  print(tag, "TRACE", trace, "NINS", ti.nins, "NK", ti.nk,
        "LINK", ti.link, "NEXIT", ti.nexit, "LINKTYPE", ti.linktype)
  for i = 1, ti.nins do
    local m, ot, op1, op2, prev = ju.traceir(trace, i)
    if type(m) == "number" then
      local op = math.floor(ot / 256)
      local typ = ot % 256
      print(string.format(
        "%s IR %3d m=%3d op=%3d typ=%3d base=%2d guard=%d op1=%s op2=%s prev=%s",
        tag, i, m, op, typ, bit.band(typ, 0x1f),
        bit.band(typ, 0x80) ~= 0 and 1 or 0,
        tostring(op1), tostring(op2), tostring(prev)))
    end
  end
  local snap_pos = {}
  for sn = 0, ti.nexit - 1 do
    local snobj, pos = ju.tracesnap(trace, sn, true)
    snap_pos[#snap_pos + 1] = string.format("%d:ref=%d:pos=%d:nslots=%d", sn,
      type(snobj) == "table" and snobj[0] or -1, pos or -1,
      type(snobj) == "table" and snobj[1] or -1)
  end
  print(tag, "SNAPS", table.concat(snap_pos, " "))
  local changed = {}
  for pc = 1, #orig do
    local cur = ju.funcbc(f, pc - 1)
    if cur ~= orig[pc] then changed[#changed + 1] = pc - 1 end
  end
  for _, pc in ipairs(changed) do
    print(tag, "PATCH", pc, string.format("0x%x", orig[pc + 1] or 0),
          string.format("0x%x", ju.funcbc(f, pc) or 0))
  end
  return true
end
jitmod.off(dump_trace)

local function warm(f, w, mod)
  reset_hotcounts()
  local n = 0
  while n < 4096 and ju.funcinfo(f).trace == 0 do
    local got = w(5)
    if got ~= mod.expected(5) then error("warm checksum mismatch") end
    n = n + 1
  end
  return ju.funcinfo(f).trace > 0
end
jitmod.off(warm)

-- 1. Gate workload trace + checksums.
local mod = load_mod()
local f = mod.fn
local orig = bc_snap(f)
xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
local w = assert(xi.jit.compile(f))
local built = warm(f, w, mod)
local js = xi.jit.stats()
print("M9_PROBE", "STAT", js.compile_attempts, js.compile_rejections,
      js.trace_built, js.trace_aborts, "BUILT", tostring(built))
print("M9_PROBE", "CHECKSUM", w(0), w(1), w(2), w(100), w(101), w(102),
      w(1000), w(200000))
print("M9_PROBE", "EXPECT", mod.expected(0), mod.expected(1), mod.expected(2),
      mod.expected(100), mod.expected(101), mod.expected(102),
      mod.expected(1000), mod.expected(200000))
dump_trace("M9_PROBE", f, orig)

-- 2. Forced-GC stress around accepted trace.
if built then
  local oldpause = collectgarbage("setpause", 100)
  local oldstep = collectgarbage("setstepmul", 400)
  local gc_ok = true
  for round = 1, 8 do
    collectgarbage("collect")
    local n = (round == 1) and 1000 or 3000
    if w(n) ~= mod.expected(n) then gc_ok = false end
    collectgarbage("step", 100)
  end
  collectgarbage("setpause", oldpause or 200)
  collectgarbage("setstepmul", oldstep or 200)
  collectgarbage("collect")
  print("M9_PROBE", "FORCED_GC", tostring(gc_ok),
        "trace=" .. tostring(ju.funcinfo(f).trace),
        "aborts=" .. tostring(xi.jit.stats().trace_aborts))
end

-- 3. Guard-exit / original-bytecode error parity on a fresh module.
do
  local gm = load_mod()
  local gw = assert(xi.jit.compile(gm.fn))
  if warm(gm.fn, gw, gm) then
    local okw, errw = pcall(gw, "bad-n")
    local fresh = load_mod()
    local oko, erro = pcall(fresh.fn, "bad-n")
    print("M9_PROBE", "GUARD_EXIT", tostring(okw), tostring(oko),
          tostring(errw), tostring(erro),
          "trace=" .. tostring(ju.funcinfo(gm.fn).trace),
          "aborts=" .. tostring(xi.jit.stats().trace_aborts))
  else
    print("M9_PROBE", "GUARD_EXIT", "no_trace")
  end
end

-- 4. M2 accepted stats at smoke/timing for the unchanged workload.
do
  local mm = load_mod()
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local mw = assert(xi.compile(mm.fn))
  local r1000 = mw(1000)
  local s1000 = xi.stats()
  local r200000 = mw(200000)
  local s200000 = xi.stats()
  print("M9_PROBE", "M2", "checksum", r1000, r200000,
        "expected", mm.expected(1000), mm.expected(200000))
  print("M9_PROBE", "M2_STATS1000", s1000.compiled, s1000.rejected,
        s1000.fallbacks, s1000.midfallbacks, s1000.deopts,
        s1000.executed, s1000.xi_insns or s1000.insns or -1)
  print("M9_PROBE", "M2_STATS200000", s200000.compiled, s200000.rejected,
        s200000.fallbacks, s200000.midfallbacks, s200000.deopts,
        s200000.executed, s200000.xi_insns or s200000.insns or -1)
end

print("M9_PROBE", "DONE", "built=" .. tostring(built),
      "checksum1000=" .. tostring(w(1000)),
      "checksum200000=" .. tostring(w(200000)))
if built then os.exit(0) else os.exit(1) end
