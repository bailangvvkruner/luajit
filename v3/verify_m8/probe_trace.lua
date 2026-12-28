-- Verifier-only development probe: dump raw M8 call_helper_loop trace IR,
-- dynamic SLOAD/UREFC/ULOAD/EQ guard shapes, snapshots, bytecode patch,
-- exact gate checksums, and debug.setupvalue/upvaluejoin/effect-once mutation
-- probes. This is diagnostic evidence, not the acceptance oracle.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")
if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end

local function load_mod()
  local m = assert(loadfile("v3/bench/call_helper_loop.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
local function bc_snap(fn)
  local t = {}
  for pc = 0, 160 do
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
  if trace <= 0 then
    print(tag, "TRACE", 0)
    return false
  end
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
    snap_pos[#snap_pos + 1] = string.format("%d:ref=%d:pos=%d:slots=%d", sn,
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

local function expected_custom(h, n)
  local acc = 0
  for i = 1, n do acc = acc + h((i * 13) % 101) end
  return acc % 1000000007
end
jitmod.off(expected_custom)

-- 1. Gate workload trace + checksums.
local mod = load_mod()
local f = mod.fn
local orig = bc_snap(f)
xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
local w = assert(xi.jit.compile(f))
local built = warm(f, w, mod)
print("M8_PROBE", "STAT", xi.jit.stats().compile_attempts,
      xi.jit.stats().compile_rejections, xi.jit.stats().trace_built,
      xi.jit.stats().trace_aborts, "BUILT", tostring(built))
print("M8_PROBE", "CHECKSUM", w(0), w(1), w(2), w(100), w(101), w(102),
      w(1000), w(500000))
dump_trace("M8_PROBE", f, orig)

-- 2. Dynamic guard mutation probes on fresh modules.
do
  local mm = load_mod()
  local mw = assert(xi.jit.compile(mm.fn))
  if not warm(mm.fn, mw, mm) then error("setupvalue probe trace not built") end
  local newh = function(x) return (x * 3 + 1) % 89 end
  jitmod.off(newh)
  debug.setupvalue(mm.fn, 1, newh)
  print("M8_PROBE", "SETUPVALUE", mw(5), expected_custom(newh, 5),
        mw(100), expected_custom(newh, 100))

  local jm = load_mod()
  local jw = assert(xi.jit.compile(jm.fn))
  if not warm(jm.fn, jw, jm) then error("upvaluejoin probe trace not built") end
  local h2 = function(x) return (x * 5 + 2) % 83 end
  local donor = function() return h2 end
  jitmod.off(h2); jitmod.off(donor)
  debug.upvaluejoin(jm.fn, 1, donor, 1)
  print("M8_PROBE", "UPVALUEJOIN", jw(5), expected_custom(h2, 5),
        jw(100), expected_custom(h2, 100))

  local em = load_mod()
  local ew = assert(xi.jit.compile(em.fn))
  if not warm(em.fn, ew, em) then error("effect probe trace not built") end
  local calls = 0
  local eff_pure = function(x) return (x * 3 + 1) % 89 end
  local effh = function(x)
    calls = calls + 1
    return eff_pure(x)
  end
  jitmod.off(eff_pure); jitmod.off(effh)
  debug.setupvalue(em.fn, 1, effh)
  local c0 = calls
  local r5 = ew(5)
  local c5 = calls - c0
  local c1 = calls
  local r100 = ew(100)
  local c100 = calls - c1
  print("M8_PROBE", "EFFECT_ONCE", r5, expected_custom(eff_pure, 5), c5,
        r100, expected_custom(eff_pure, 100), c100)
end

print("M8_PROBE", "DONE", "built=" .. tostring(built),
      "checksum1000=" .. tostring(w(1000)),
      "checksum500000=" .. tostring(w(500000)))
if built then os.exit(0) else os.exit(1) end
