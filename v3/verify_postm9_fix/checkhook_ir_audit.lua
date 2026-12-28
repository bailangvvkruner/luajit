-- Verifier-owned checkhook IR audit for ordinary and XI table_alloc_loop
-- traces under LUAJIT_ENABLE_CHECKHOOK. Requires frozen gate_values. Verifies
-- volatile U8 XLOAD of &G(J)->hookmask, BAND +12, guarded EQ 0 and that the EQ
-- guard precedes first loop/body effect. Does not claim hook-aware XI mcode.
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
  if not cond then failures = failures + 1; print("FAIL " .. tostring(label)) end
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
    print("FAIL POSTM9_GATE_VALUES_PENDING key=" .. tostring(key) .. " value=" .. tostring(v))
    os.exit(1)
  end
  return tonumber(v)
end
jitmod.off(field_num)
local G, GC = load_gate()
if G.schema ~= "postm9-fix-gate-values-v1" or G.status ~= "FROZEN" then
  print("FAIL POSTM9_GATE_VALUES_PENDING schema=" .. tostring(G.schema) .. " status=" .. tostring(G.status))
  os.exit(1)
end
local EXPECT_XLOAD = field_num(G, GC, "checkhook_xload_count")
local EXPECT_MASK = field_num(G, GC, "checkhook_band_mask")
local EXPECT_EQ = field_num(G, GC, "checkhook_eq_guard_count")
local EXPECT_LOOP_ENTRY = field_num(G, GC, "loop_entry_pc")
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

local function audit_trace(trace, label, require_entry_snap)
  local ti = ju.traceinfo(trace)
  ck(type(ti) == "table", label .. " traceinfo available")
  if type(ti) == "table" then
    print(string.format("POSTM9_CHECKHOOK_TRACE %s nins=%d nk=%d nexit=%d",
                        label, ti.nins, ti.nk, ti.nexit))
  end
  if type(ti) ~= "table" then return end
  local rows = {}
  local nbad, nxload, nband, neq = 0, 0, 0, 0
  for i = 1, ti.nins do
    local m, ot, op1, op2, prev = ju.traceir(trace, i)
    if type(m) ~= "number" then nbad = nbad + 1
    else
      local op = math.floor(ot / 256)
      local typ = ot % 256
      local base = bit.band(typ, 0x1f)
      local guard = bit.band(typ, 0x80) ~= 0
      rows[i] = { m = m, ot = ot, op = op, base = base, guard = guard,
                  op1 = op1, op2 = op2, prev = prev }
      if op == 70 then nxload = nxload + 1
      elseif op == 33 then nband = nband + 1
      elseif op == 8 and guard then neq = neq + 1 end

    end
  end
  ck(nbad == 0, label .. " valid traceir rows")
  ck(nxload == EXPECT_XLOAD, label .. " XLOAD count=" .. nxload .. " want=" .. EXPECT_XLOAD)
  ck(nband >= 1, label .. " BAND count=" .. nband)
  ck(neq == EXPECT_EQ, label .. " guarded EQ count=" .. neq .. " want=" .. EXPECT_EQ)
  local xload_i, band_i, eq_i = nil, nil, nil
  for i = 1, ti.nins do
    local r = rows[i]
    if r then
      if r.op == 70 and r.op2 == 2 and not xload_i then
        xload_i = i
      elseif r.op == 33 and xload_i and r.op1 == xload_i then
        local k = ju.tracek(trace, r.op2)
        if k == EXPECT_MASK and not band_i then
          band_i = i
        end
      elseif r.op == 8 and r.guard and band_i and r.op1 == band_i then
        local k = ju.tracek(trace, r.op2)
        if k == 0 and not eq_i then eq_i = i end
      end
    end
  end
  ck(xload_i ~= nil, label .. " volatile U8 hookmask XLOAD present")
  ck(band_i ~= nil, label .. " BAND uses XLOAD and mask=" .. EXPECT_MASK)
  ck(eq_i ~= nil, label .. " guarded EQ compares BAND with zero")
  local chains, px, pb = 0, nil, nil
  for i = 1, ti.nins do
    local r = rows[i]
    if r then
      if r.op == 70 and r.op2 == 2 and px == nil then
        px = i
      elseif r.op == 33 and px ~= nil and r.op1 == px and pb == nil and
             ju.tracek(trace, r.op2) == EXPECT_MASK then
        pb = i
      elseif r.op == 8 and r.guard and pb ~= nil and r.op1 == pb and
             ju.tracek(trace, r.op2) == 0 then
        chains = chains + 1; px = nil; pb = nil
      end
    end
  end
  ck(chains == EXPECT_XLOAD and chains == EXPECT_EQ,
     label .. " complete guard chains=" .. chains .. " want=" .. EXPECT_EQ)
  local first_effect = nil
  for i = 1, ti.nins do
    local op = rows[i] and rows[i].op
    if op == 71 or op == 74 or op == 66 or op == 81 or op == 56 then
      first_effect = i; break
    end
  end
  ck(eq_i ~= nil and first_effect ~= nil and eq_i < first_effect,
     label .. " guard EQ precedes first SLOAD/effect index")
  print(string.format("POSTM9_CHECKHOOK_IR %s XLOAD@%s BAND@%s EQ@%s first_effect=%s",
                      label, tostring(xload_i), tostring(band_i), tostring(eq_i),
                      tostring(first_effect)))
  if require_entry_snap then
    local s0, pos0 = ju.tracesnap(trace, 0, true)
    ck(type(s0) == "table" and pos0 == EXPECT_SNAP_POS and
       pos0 == EXPECT_LOOP_ENTRY and s0[1] == EXPECT_SNAP_NSLOTS,
       label .. " snapshot #0 hook guard pos=" .. tostring(pos0) ..
       " nslots=" .. tostring(s0 and s0[1]))
  end
end
jitmod.off(audit_trace)

-- Ordinary JIT trace for table_alloc_loop.
local mo = load_bench()
reset_hotcounts()
local f_o = mo.fn
for _ = 1, 400 do
  local a = mo.make_args(100)
  f_o(a[1])
end
local tr_o = ju.funcinfo(f_o).trace
ck(tr_o ~= 0, "ordinary table_alloc_loop trace attached")
if tr_o ~= 0 then audit_trace(tr_o, "ordinary_table_alloc_loop", false) end

-- XI JIT loop trace for table_alloc_loop.
local mi = load_bench()
reset_hotcounts()
local f_i = mi.fn
local w = assert(xi.jit.compile(f_i))
local trig = 0
while trig < 4096 and ju.funcinfo(f_i).trace == 0 do
  local a = mi.make_args(5)
  local got = w(a[1])
  ck(got == mi.expected(5), "XI warm checksum exact")
  trig = trig + 1
end
local tr_i = ju.funcinfo(f_i).trace
ck(tr_i ~= 0, "XI table_alloc_loop trace attached")
if tr_i ~= 0 then audit_trace(tr_i, "xi_table_alloc_loop", true) end
if failures == 0 then
  print(string.format("PASS xi_postm9_fix_checkhook_ir_audit checks=%d failures=0", checks))
  os.exit(0)
else
  print(string.format("FAIL xi_postm9_fix_checkhook_ir_audit checks=%d failures=%d", checks, failures))
  os.exit(1)
end
