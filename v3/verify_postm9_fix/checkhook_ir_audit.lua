-- Verifier-owned checkhook IR audit for the accepted post-M9 XI loop trace.
-- Requires frozen gate_values and a LUAJIT_ENABLE_CHECKHOOK build. Verifies the
-- shared hookmask guard is emitted as volatile U8 XLOAD of &G(J)->hookmask,
-- BAND with LUA_MASKLINE|LUA_MASKCOUNT (12), and guarded EQ zero before any
-- XI loop SLOAD/TNEW/ASTORE effect in trace order. Does not claim hook-aware
-- XI mcode instrumentation.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
if not jitmod.status() then
  print("FAIL xi_postm9_fix_checkhook_ir_audit requires JIT enabled")
  os.exit(1)
end
local checks, failures = 0, 0
local function ck(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL " .. tostring(label))
  end
  return cond
end
jitmod.off(ck)

local function load_gate()
  local values, counts = {}, {}
  local fh = assert(io.open("v3/verify_postm9_fix/gate_values.txt", "r"))
  for line in fh:lines() do
    if line:sub(1, 1) ~= "#" and line ~= "" then
      local k, v = line:match("^([%w_]+)=(.*)$")
      if k then values[k] = v; counts[k] = (counts[k] or 0) + 1 end
    end
  end
  fh:close()
  return values, counts
end
jitmod.off(load_gate)
local function field_num(g, counts, key)
  local v = g[key]
  if counts[key] ~= 1 or type(v) ~= "string" or v == "PENDING_FREEZE" or
     v == "PENDING" or not v:match("^%-?%d+$") then
    print("FAIL POSTM9_GATE_VALUES_PENDING key=" .. tostring(key) ..
          " value=" .. tostring(v))
    os.exit(1)
  end
  return tonumber(v)
end
jitmod.off(field_num)
local G, GC = load_gate()
if G.schema ~= "postm9-fix-gate-values-v1" or G.status ~= "FROZEN" then
  print("FAIL POSTM9_GATE_VALUES_PENDING schema=" .. tostring(G.schema) ..
        " status=" .. tostring(G.status))
  os.exit(1)
end
local EXPECT_XLOAD = field_num(G, GC, "checkhook_xload_count")
local EXPECT_MASK = field_num(G, GC, "checkhook_band_mask")
local EXPECT_EQ = field_num(G, GC, "checkhook_eq_guard_count")
local EXPECT_SNAP_POS = field_num(G, GC, "checkhook_snapshot_pos")
local EXPECT_SNAP_NSLOTS = field_num(G, GC, "checkhook_snapshot_nslots")

local function load_bench()
  local m = assert(loadfile("v3/bench/table_alloc_loop.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
jitmod.off(load_bench)
local function reset_hotcounts() jitmod.off(); jitmod.on() end
jitmod.off(reset_hotcounts)
local m = load_bench()
local f = m.fn
local w = assert(xi.jit.compile(f))
reset_hotcounts()
local trig = 0
while trig < 4096 and ju.funcinfo(f).trace == 0 do
  local a = m.make_args(5)
  local got = w(a[1])
  ck(got == m.expected(5), "warm checksum exact")
  trig = trig + 1
end
local trace = ju.funcinfo(f).trace
ck(trace ~= 0, "root trace attached")
local ti = ju.traceinfo(trace)
ck(type(ti) == "table", "traceinfo available")
if trace == 0 or type(ti) ~= "table" then
  print(string.format("FAIL xi_postm9_fix_checkhook_ir_audit checks=%d failures=%d",
                      checks, failures))
  os.exit(1)
end
local ir = {}
local nbad, nxload, nband, neq = 0, 0, 0, 0
local xloads, bands, eqs = {}, {}, {}
for i = 1, ti.nins do
  local mm, ot, op1, op2, prev = ju.traceir(trace, i)
  if type(mm) ~= "number" then
    nbad = nbad + 1
  else
    local op = math.floor(ot / 256)
    local typ = ot % 256
    local base = bit.band(typ, 0x1f)
    local guard = bit.band(typ, 0x80) ~= 0
    ir[i] = { m = mm, ot = ot, op = op, typ = typ, base = base,
              guard = guard, op1 = op1, op2 = op2, prev = prev }
    if op == 70 then
      nxload = nxload + 1
      if base == 16 and op2 == 2 then xloads[#xloads + 1] = i end
    elseif op == 33 then
      nband = nband + 1
      bands[#bands + 1] = i
    elseif op == 8 and guard then
      neq = neq + 1
      eqs[#eqs + 1] = i
    end
  end
end
ck(nbad == 0, "valid traceir rows")
ck(nxload >= EXPECT_XLOAD and #xloads >= 1,
   "volatile hookmask U8 XLOAD present count=" .. #xloads)
ck(nband >= 1, "hookmask BAND present")
ck(neq >= EXPECT_EQ and #eqs >= 1, "guarded hookmask EQ present")
local found_band = nil
for _, bi in ipairs(bands) do
  local r = ir[bi]
  local xref, kref = r.op1, r.op2
  if xref and xref < 0 and kref and kref >= 0 then xref, kref = kref, xref end
  local k, kt = nil, nil
  if kref and kref < 0 then k, kt = ju.tracek(trace, kref) end
  if k == EXPECT_MASK and xref and ir[xref] and ir[xref].op == 70 and
     ir[xref].base == 16 then
    found_band = bi
    ck(ir[xref].op2 == 2, "hookmask XLOAD volatile flag=2")
    break
  end
end
ck(found_band ~= nil, "BAND uses volatile hookmask XLOAD and mask=" ..
   tostring(EXPECT_MASK))
local found_eq = nil
if found_band then
  for _, ei in ipairs(eqs) do
    local r = ir[ei]
    local a, b = r.op1, r.op2
    if a == found_band or b == found_band then
      local kref = (a == found_band) and b or a
      local k = nil
      if kref and kref < 0 then k = ju.tracek(trace, kref) end
      if k == 0 then found_eq = ei; break end
    end
  end
end
ck(found_eq ~= nil, "guarded EQ compares BAND result with zero")
local first_effect = nil
for i = 1, ti.nins do
  local op = ir[i] and ir[i].op
  if op == 71 or op == 81 or op == 74 or op == 66 then
    first_effect = i; break
  end
end
if found_eq and first_effect then
  ck(found_eq < first_effect, "hook guard EQ precedes first SLOAD/TNEW/ALOAD/ASTORE effect")
else
  ck(false, "found guard before first loop effect")
end
-- Verify entry snapshot contains the guard exit at expected position/slots.
local found_snap = false
for sn = 0, ti.nexit - 1 do
  local s, pos = ju.tracesnap(trace, sn, true)
  if type(s) == "table" and pos == EXPECT_SNAP_POS and
     s[1] == EXPECT_SNAP_NSLOTS then
    found_snap = true
  end
end
ck(found_snap, "entry hook guard snapshot pos/slots match frozen gate values")
ck(ti.nins > 0, "trace has IR instructions")
if failures == 0 then
  print(string.format("PASS xi_postm9_fix_checkhook_ir_audit checks=%d failures=0",
                      checks))
  os.exit(0)
else
  print(string.format("FAIL xi_postm9_fix_checkhook_ir_audit checks=%d failures=%d",
                      checks, failures))
  os.exit(1)
end
