-- Verifier-only development probe: dump raw M7 fallback_coercion trace IR,
-- STRTO guard / arithmetic / snapshot / patch state and exact gate checksums.
-- Also probes store-then-string-arithmetic trace snapshot ordering.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")
if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
local function fresh(src) return assert(loadstring(src))() end
local function bcsnap(fn)
  local t = {}
  for pc = 0, 160 do
    local ins = ju.funcbc(fn, pc)
    if ins == nil then break end
    t[pc + 1] = ins
  end
  return t
end
local function bcop(ins) return bit.band(ins, 0xff) end
local function strarr(n)
  local t = {}
  for i = 1, n do t[i] = tostring(i) end
  return t
end
local function preout()
  local t = {}
  for i = 1, 8 do t[i] = 0 end
  return t
end
jitmod.off(fresh); jitmod.off(bcsnap); jitmod.off(bcop)
jitmod.off(strarr); jitmod.off(preout)

local function dump_trace(tag, f, orig)
  local trace = ju.funcinfo(f).trace
  if trace <= 0 then
    print(tag, "TRACE", 0)
    return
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
      if op >= 22 and op <= 30 then
        local kv, kt = ju.tracek(trace, i)
        if kv ~= nil or kt ~= nil then
          print(tag, "   K", i, tostring(kv), tostring(kt))
        end
      end
    end
  end
  local snap_pos = {}
  for sn = 0, ti.nexit - 1 do
    local snobj, pos = ju.tracesnap(trace, sn, true)
    snap_pos[#snap_pos + 1] = string.format("%d:ref=%d:pos=%d", sn,
      type(snobj) == "table" and snobj[0] or -1, pos or -1)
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
  for pc = 0, #orig - 1 do
    local ins = ju.funcbc(f, pc)
    local op = ins and bcop(ins) or -1
    if (op >= 22 and op <= 36) or (op >= 56 and op <= 62) or
       op == 85 or op == 87 or op == 94 then
      print(tag, "BC", pc, op)
    end
  end
end
jitmod.off(dump_trace)

-- 1. Gate fallback_coercion.
do
  local bench = assert(loadfile("v3/bench/fallback_coercion.lua"))()
  jitmod.off(bench.make_args); jitmod.off(bench.expected)
  local f = bench.fn
  local orig = bcsnap(f)
  local w = assert(xi.jit.compile(f))
  local function trig()
    local a = bench.make_args(5)
    local r = w(a[1], a[2])
    if r ~= bench.expected(5) then error("warm checksum mismatch") end
  end
  jitmod.off(trig)
  local n = 0
  while n < 3840 and ju.funcinfo(f).trace == 0 do trig(); n = n + 1 end
  local s = xi.jit.stats()
  print("FALLBACK STATS", s.compile_attempts, s.compile_rejections,
        s.trace_built, s.trace_aborts)
  local a1000 = bench.make_args(1000)
  local a500k = bench.make_args(500000)
  print("FALLBACK CHECKSUM", w(a1000[1], a1000[2]),
        w(a500k[1], a500k[2]))
  dump_trace("FALLBACK", f, orig)
end

-- 2. Store-then-string-load arithmetic fixture.
do
  local SRC = [[return function(out, vals, n)
    local i = 1
    local acc = 0
    while i <= n do
      out[i] = i * 7
      acc = acc + vals[i]
      i = i + 1
    end
    return acc
  end]]
  local f = fresh(SRC)
  local orig = bcsnap(f)
  local w = assert(xi.jit.compile(f))
  local function trig()
    local out, vals, n = preout(), strarr(4), 4
    local r = w(out, vals, n)
    if r ~= 10 or out[1] ~= 7 or out[4] ~= 28 then
      error("store-string warm mismatch")
    end
  end
  jitmod.off(trig)
  local n = 0
  while n < 3840 and ju.funcinfo(f).trace == 0 do trig(); n = n + 1 end
  local s = xi.jit.stats()
  print("STORE_STRING STATS", s.compile_attempts, s.compile_rejections,
        s.trace_built, s.trace_aborts)
  local out, vals = preout(), strarr(4)
  print("STORE_STRING CHECKSUM", w(out, vals, 4), out[1], out[2],
        out[3], out[4])
  dump_trace("STORE_STRING", f, orig)
end
