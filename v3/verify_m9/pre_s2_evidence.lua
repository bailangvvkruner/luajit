-- Verifier-only W3 independent M9 pre-S2 runtime probe / evidence helper.
--
-- This does NOT replace W2's mandatory recording-only concrete-table pre-S2
-- probe (rooting/abort cleanup/no live-stack mutation/no weak/finalizer/Lua
-- observable effect), which W3 audits via pre_s2_probe_audit.sh plus frozen
-- source audit. This script independently probes the exact frozen binary's
-- table_alloc_loop runtime behavior: accepted trace shape, official TNEW and
-- raw fixed-array IR, exact checksums, exact source-PC snapshots, guard exit
-- parity, forced-GC stress, and no-body-TDUP/no-call/no-forbidden IR.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
if not jitmod.status() then
  print("FAIL xi_m9_pre_s2_runtime_probe requires JIT enabled")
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
local function expect(got, want, label)
  return ck(got == want, label .. ": got " .. tostring(got) ..
                           " want " .. tostring(want))
end
jitmod.off(ck); jitmod.off(expect)

local function load_mod()
  local m = assert(loadfile("v3/bench/table_alloc_loop.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
jitmod.off(load_mod)
local function reset_hotcounts() jitmod.off(); jitmod.on() end
jitmod.off(reset_hotcounts)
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
jitmod.off(bc_snap); jitmod.off(bc_op)

local function load_gate()
  local values, counts = {}, {}
  local p = "v3/verify_m9/gate_values.txt"
  local fh = assert(io.open(p, "r"))
  for line in fh:lines() do
    if line:sub(1, 1) ~= "#" and line ~= "" then
      local k, v = line:match("^([%w_]+)=(.*)$")
      if k then
        values[k] = v
        counts[k] = (counts[k] or 0) + 1
      end
    end
  end
  fh:close()
  return values, counts
end
jitmod.off(load_gate)
local function field_num(g, counts, key)
  local v = g[key]
  if counts[key] ~= 1 or type(v) ~= "string" or v == "PENDING_FREEZE" or
     not v:match("^%-?%d+$") then
    print("FAIL M9_GATE_VALUES_PENDING key=" .. tostring(key) ..
          " value=" .. tostring(v))
    os.exit(1)
  end
  return tonumber(v)
end
jitmod.off(field_num)
local function parse_pcs(v, label)
  if type(v) ~= "string" or v == "PENDING_FREEZE" then
    print("FAIL M9_GATE_VALUES_PENDING key=" .. label .. " value=" .. tostring(v))
    os.exit(1)
  end
  local out = {}
  for part in v:gmatch("[^,]+") do
    local n = tonumber(part)
    if not n then
      print("FAIL malformed gate PC list " .. label .. "=" .. v)
      os.exit(1)
    end
    out[#out + 1] = n
  end
  return out
end
jitmod.off(parse_pcs)

local G, GC = load_gate()
if G.schema ~= "m9-gate-values-v1" or G.status ~= "FROZEN" then
  print("FAIL M9_GATE_VALUES_PENDING status=" .. tostring(G.status))
  os.exit(1)
end
if G.workload ~= "table_alloc_loop" then
  print("FAIL M9_GATE_VALUES_PENDING workload=" .. tostring(G.workload))
  os.exit(1)
end
local EXPECT = {
  loop_patch_pc = field_num(G, GC, "loop_patch_pc"),
  tnew_pc = field_num(G, GC, "tnew_pc"),
  loop_entry_pc = field_num(G, GC, "loop_entry_pc"),
  ir_instructions = field_num(G, GC, "ir_instructions"),
  ir_nk = field_num(G, GC, "ir_nk"),
  mcode_bytes = field_num(G, GC, "mcode_bytes"),
  exit_count = field_num(G, GC, "exit_count"),
  snapshot_count = field_num(G, GC, "snapshot_count"),
  ir_loop = field_num(G, GC, "ir_loop"),
  ir_phi = field_num(G, GC, "ir_phi"),
  ir_tnew = field_num(G, GC, "ir_tnew"),
  ir_aref = field_num(G, GC, "ir_aref"),
  ir_aload = field_num(G, GC, "ir_aload"),
  ir_astore = field_num(G, GC, "ir_astore"),
}
local STORE_PCS = parse_pcs(G.store_pcs, "store_pcs")
local READ_PCS = parse_pcs(G.read_pcs, "read_pcs")

local function snapshots(trace, ti)
  local out = {}
  for sn = 0, ti.nexit - 1 do
    local s, pos = ju.tracesnap(trace, sn, true)
    if type(s) == "table" and type(pos) == "number" then
      out[#out + 1] = { sn = sn, ref = s[0], nslots = s[1], pos = pos,
                        entries = s }
    else
      out[#out + 1] = { sn = sn, bad = true }
    end
  end
  return out
end
jitmod.off(snapshots)
local function snap_pos_set(snaps)
  local a = {}
  for _, s in ipairs(snaps) do
    if type(s.pos) == "number" then a[s.pos] = true end
  end
  return a
end
jitmod.off(snap_pos_set)

local ALLOWED = {}
for op = 0, 8 do ALLOWED[op] = true end
ALLOWED[12] = true -- NOP
ALLOWED[17] = true -- LOOP
ALLOWED[19] = true -- PHI
ALLOWED[20] = true -- RENAME
for op = 22, 30 do ALLOWED[op] = true end
for op = 41, 47 do ALLOWED[op] = true end
ALLOWED[52] = true  -- FPMATH
ALLOWED[56] = true  -- AREF
ALLOWED[66] = true  -- ALOAD
ALLOWED[71] = true  -- SLOAD
ALLOWED[74] = true  -- ASTORE
ALLOWED[81] = true  -- TNEW
ALLOWED[91] = true  -- CONV (numeric conversion only)
jitmod.off(function() end)

local function warm_build(label, mod)
  local f = mod.fn
  local orig = bc_snap(f)
  local dump0 = string.dump(f)
  local blob0 = assert(xi.dump(f))
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local c0 = ju.stats().compiled
  local w = assert(xi.jit.compile(f))
  reset_hotcounts()
  local trig = 0
  local warm_ok = true
  while trig < 4096 and ju.funcinfo(f).trace == 0 do
    if w(5) ~= mod.expected(5) then warm_ok = false break end
    trig = trig + 1
  end
  ck(warm_ok, label .. " warm result exact")
  expect(ju.funcinfo(f).trace > 0, true, label .. " trace built")
  expect(xi.jit.stats().trace_built, 1, label .. " one XI trace built")
  expect(xi.jit.stats().trace_aborts, 0, label .. " zero XI trace aborts")
  expect(ju.stats().compiled, c0 + 1, label .. " one compiled root trace")
  expect(string.dump(f), dump0, label .. " string.dump stable")
  expect(xi.dump(f), blob0, label .. " xi.dump stable")
  return f, w, orig, dump0, blob0
end
jitmod.off(warm_build)

local function audit_trace(label, f, orig)
  local trace = ju.funcinfo(f).trace
  local ti = assert(ju.traceinfo(trace))
  local mcode, _, loopoff = ju.tracemc(trace)
  local ir = {}
  local nbad, nforbid, nloop, nphi, ntnew, ntdpub = 0, 0, 0, 0, 0, 0
  local ntdup, naref, naload, nastore, nbarrier = 0, 0, 0, 0, 0
  local tnew_idx, tnew_pc_from_ir = nil, nil
  for i = 1, ti.nins do
    local m, ot, op1, op2, prev = ju.traceir(trace, i)
    if type(m) ~= "number" then
      nbad = nbad + 1
    else
      local op = math.floor(ot / 256)
      local typ = ot % 256
      local base = bit.band(typ, 0x1f)
      local guard = bit.band(typ, 0x80) ~= 0
      ir[i] = { m = m, ot = ot, op = op, typ = typ, base = base,
                guard = guard, op1 = op1, op2 = op2, prev = prev }
      if not ALLOWED[op] then nforbid = nforbid + 1 end
      if op == 17 then nloop = nloop + 1 end
      if op == 19 then nphi = nphi + 1 end
      if op == 81 then ntnew = ntnew + 1; tnew_idx = tnew_idx or i end
      if op == 82 then ntdup = ntdup + 1 end
      if op == 56 then naref = naref + 1 end
      if op == 66 then naload = naload + 1 end
      if op == 74 then nastore = nastore + 1 end
      if op == 88 then nbarrier = nbarrier + 1 end
    end
  end
  ck(nbad == 0, label .. " all traceir rows valid")
  expect(nforbid, 0, label .. " no forbidden call/frame/string/coercion/hash/TDUP IR")
  expect(ntdup, 0, label .. " no IR_TDUP in accepted trace")
  expect(nbarrier, 0, label .. " no write-barrier IR")
  expect(nloop, EXPECT.ir_loop, label .. " IR_LOOP exact count")
  expect(nphi, EXPECT.ir_phi, label .. " IR_PHI exact count")
  expect(ntnew, EXPECT.ir_tnew, label .. " IR_TNEW exact count")
  expect(naref, EXPECT.ir_aref, label .. " IR_AREF exact count")
  expect(naload, EXPECT.ir_aload, label .. " IR_ALOAD exact count")
  expect(nastore, EXPECT.ir_astore, label .. " IR_ASTORE exact count")
  if EXPECT.ir_tnew == 0 then
    print("M9_PRE_S2 " .. label .. " TNEW_SUNK official_sink_materialization_audited=required")
  else
    ck(ntnew >= 1, label .. " official IR_TNEW present")
  end
  expect(ti.nins, EXPECT.ir_instructions, label .. " trace nins exact")
  expect(ti.nk, EXPECT.ir_nk, label .. " trace nk exact")
  expect(#mcode, EXPECT.mcode_bytes, label .. " mcode bytes exact")
  expect(ti.nexit, EXPECT.exit_count, label .. " trace exits exact")
  expect(ti.linktype, "loop", label .. " root linktype loop")
  expect(ti.link, trace, label .. " root self-linked")

  local changed = {}
  for pc = 1, #orig do
    if ju.funcbc(f, pc - 1) ~= orig[pc] then changed[#changed + 1] = pc - 1 end
  end
  expect(#changed, 1, label .. " exactly one bytecode patch")
  local loop_pc = changed[1] or -1
  expect(loop_pc, EXPECT.loop_patch_pc, label .. " loop patch PC exact")
  if loop_pc >= 0 then
    expect(bc_op(orig[loop_pc + 1]), 85, label .. " patch old BC_LOOP")
    expect(bc_op(ju.funcbc(f, loop_pc)), 87, label .. " patch new BC_JLOOP")
  end

  local snaps = snapshots(trace, ti)
  expect(#snaps, EXPECT.snapshot_count, label .. " snapshot count exact")
  local pos = snap_pos_set(snaps)
  local snap_bad = 0
  for _, s in ipairs(snaps) do
    if s.bad or type(s.ref) ~= "number" or s.ref < 0 or
       type(s.pos) ~= "number" or s.pos < 0 or s.pos >= #orig then
      snap_bad = snap_bad + 1
    end
    if s.pos == loop_pc then snap_bad = snap_bad + 1 end
  end
  expect(snap_bad, 0, label .. " snapshot refs/PCs valid and no snapshot at loop PC")
  ck(pos[EXPECT.tnew_pc] == true, label .. " exact TNEW source-PC snapshot present")
  ck(pos[EXPECT.loop_entry_pc] == true,
     label .. " exact loop-entry source-PC snapshot present")
  for _, pc in ipairs(STORE_PCS) do
    ck(pos[pc] == true, label .. " exact store snapshot PC " .. pc)
  end
  for _, pc in ipairs(READ_PCS) do
    ck(pos[pc] == true, label .. " exact read/forwarded snapshot PC " .. pc)
  end
  if tnew_idx then
    local sorted = {}
    for _, s in ipairs(snaps) do sorted[#sorted + 1] = s end
    table.sort(sorted, function(a, b)
      if a.ref ~= b.ref then return a.ref < b.ref end
      return a.sn < b.sn
    end)
    local post_ok = true
    for gi = 1, ti.nins do
      if ir[gi] and ir[gi].guard and gi > tnew_idx then
        local latest = nil
        for _, s in ipairs(sorted) do
          if type(s.ref) == "number" and s.ref <= gi then latest = s end
        end
        if not (latest and latest.pos > EXPECT.tnew_pc) then
          post_ok = false
        end
      end
    end
    ck(post_ok, label .. " post-TNEW guard exits advance strictly later than TNEW PC")
  end
  return {
    ntnew = ntnew, ntdup = ntdup, naref = naref, naload = naload,
    nastore = nastore, nsnap = #snaps, loop_pc = loop_pc,
  }
end
jitmod.off(audit_trace)

-- 1. Main accepted workload trace + checksum matrix.
local mod = load_mod()
local f, w, orig = warm_build("main", mod)
local a = audit_trace("main", f, orig)
local exp = { [0] = 0, [1] = 0, [2] = 0, [100] = 0, [101] = 0, [102] = 0,
              [1000] = 1501500, [200000] = 299580 }
-- Fill small exact formula results from the immutable workload oracle.
for _, n in ipairs({0, 1, 2, 100, 101, 102}) do
  exp[n] = mod.expected(n)
end
for _, n in ipairs({0, 1, 2, 100, 101, 102, 1000, 200000}) do
  expect(w(n), exp[n], "main exact checksum n=" .. n)
  expect(w(n), mod.expected(n), "main formula parity n=" .. n)
end
print(string.format(
  "M9_PRE_S2 main tnew=%d tdup=%d aref=%d aload=%d astore=%d loop_pc=%d nsnap=%d",
  a.ntnew, a.ntdup, a.naref, a.naload, a.nastore, a.loop_pc, a.nsnap))

-- 2. Guard-exit / original-bytecode error parity probe on a fresh module.
do
  local gm = load_mod()
  local gf, gw, gorig = warm_build("guard", gm)
  audit_trace("guard", gf, gorig)
  expect(gw(0), 0, "guard probe n=0 exact")
  expect(gw(-1), 0, "guard probe n=-1 exact")
  local okw, errw = pcall(gw, "bad-n")
  local fresh = load_mod()
  local oko, erro = pcall(fresh.fn, "bad-n")
  expect(okw, oko, "guard invalid-type pcall status parity")
  ck(not okw, "guard invalid-type call fails on both paths")
  expect(tostring(errw), tostring(erro), "guard invalid-type error parity")
  local before = ju.funcinfo(gf).trace
  expect(before > 0, true, "guard probe trace stays attached")
  print("M9_PRE_S2 guard status_parity=" .. tostring(okw == oko) ..
        " error=" .. tostring(errw))
end

-- 3. Forced-GC stress around the accepted accepted trace.
do
  local cm = load_mod()
  local cf, cw, corig = warm_build("gc", cm)
  audit_trace("gc", cf, corig)
  local oldpause = collectgarbage("setpause", 100)
  local oldstep = collectgarbage("setstepmul", 400)
  local gc_ok = true
  for round = 1, 6 do
    collectgarbage("collect")
    local n = (round == 1) and 1000 or 2000
    local got = cw(n)
    if got ~= cm.expected(n) then gc_ok = false end
    collectgarbage("step", 100)
  end
  collectgarbage("setpause", oldpause or 200)
  collectgarbage("setstepmul", oldstep or 200)
  collectgarbage("collect")
  ck(gc_ok, "forced-GC stress exact checksums around accepted trace")
  expect(ju.funcinfo(cf).trace > 0, true, "forced-GC trace remains attached")
  expect(xi.jit.stats().trace_aborts, 0, "forced-GC zero XI trace aborts")
  print("M9_PRE_S2 gc_ok=" .. tostring(gc_ok))
end

if failures == 0 then
  print("PASS xi_m9_pre_s2_runtime_probe checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m9_pre_s2_runtime_probe checks=" .. checks ..
        " failures=" .. failures)
  os.exit(1)
end
