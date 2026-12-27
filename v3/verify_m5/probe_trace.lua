-- Verifier-only development probe: dump raw M5 branch/PHI trace IR/snapshots.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")
if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
local function fresh(src) return assert(loadstring(src))() end
jitmod.off(fresh)

local SRC = [[return function(t,n,a)
  local i=0 local s=0
  while i<n do
    if a>0 then s=s+t.a+t[i]+t[1] else s=s+t.b+t[1] end
    i=i+1
  end
  return s,i
end]]
local tt = { [0]=1,[1]=2,[2]=3,[3]=4,[4]=5, a=2, b=3 }
local f = fresh(SRC)
local orig = {}
for pc=0,200 do local ins=ju.funcbc(f,pc); if not ins then break end; orig[pc+1]=ins end
local w = assert(xi.jit.compile(f))
for k=1,220 do assert(w(tt,5,1)==35) end
local trace = ju.funcinfo(f).trace
print("TRACE", trace, "STATS", xi.jit.stats().trace_built, xi.jit.stats().trace_aborts)
if trace > 0 then
  local ti = ju.traceinfo(trace)
  for k,v in pairs(ti) do if type(v)~="table" then print("TI", k, tostring(v)) end end
  print("NINS", ti.nins, "NEXIT", ti.nexit)
  for i=1,ti.nins do
    local m, ot, op1, op2, prev = ju.traceir(trace, i)
    local op = math.floor(ot/256)
    local typ = ot % 256
    print(string.format("IR %3d m=%3d op=%3d typ=%3d base=%2d guard=%d op1=%s op2=%s prev=%s",
      i, m, op, typ, bit.band(typ,0x1f), bit.band(typ,0x80)~=0 and 1 or 0,
      tostring(op1), tostring(op2), tostring(prev)))
    if op >= 22 and op <= 30 then
      local kv, kt = ju.tracek(trace, i)
      if kv ~= nil or kt ~= nil then print("   K", i, tostring(kv), tostring(kt)) end
    end
  end
  local changed = {}
  for pc=1,#orig do local ins=ju.funcbc(f,pc-1); if ins ~= orig[pc] then changed[#changed+1]=pc-1 end end
  for _,pc in ipairs(changed) do print("PATCH", pc, string.format("0x%x", orig[pc+1] or 0), string.format("0x%x", ju.funcbc(f,pc) or 0)) end
  for pc=0,#orig-1 do
    local ins=ju.funcbc(f,pc)
    local op = ins and bit.band(ins,0xff) or -1
    if op==56 or op==57 or op==58 or op==85 then print("BC", pc, op) end
  end
  local snap_pos = {}
  for sn=0,ti.nexit-1 do
    local s, pos = ju.tracesnap(trace, sn, true)
    snap_pos[#snap_pos+1] = tostring(sn) .. ":" .. tostring(pos)
  end
  print("SNAPS", table.concat(snap_pos, " "))
end
