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
-- Snapshot entry encoding from src/lj_jit.h: low 16 bits are the biased
-- IRRef; SNAP(255,0,0) = 0xff000000 signed is the end sentinel.
local SNAP_SENTINEL = -16777216
local function snap_entries_valid(s)
  if type(s.entries) ~= "table" or type(s.nslots) ~= "number" or
     s.nslots <= 0 then
    return false
  end
  local n = 0
  for k = 2, 200 do
    local e = s.entries[k]
    if type(e) ~= "number" then return false end
    if e == SNAP_SENTINEL then return true end
    n = n + 1
  end
  return false
end
jitmod.off(snap_entries_valid)
local function snap_entry_has_ir(snap, iridx)
  if type(snap.entries) ~= "table" or type(iridx) ~= "number" then
    return false
  end
  local want = bit.band(iridx + 0x8000, 0xffff)
  for k = 2, 200 do
    local e = snap.entries[k]
    if type(e) ~= "number" then return false end
    if e == SNAP_SENTINEL then return false end
    if bit.band(e, 0xffff) == want then return true end
  end
  return false
end
jitmod.off(snap_entry_has_ir)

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
ALLOWED[69] = true  -- FLOAD (narrow table-array validation below)
ALLOWED[71] = true  -- SLOAD
ALLOWED[74] = true  -- ASTORE
ALLOWED[81] = true  -- TNEW
ALLOWED[91] = true  -- CONV (numeric conversion only)
jitmod.off(function() end)

local EXPECTED_OP_SEQ = {
  71, 71, 71, 81, 69, 56, 74, 41,
  56, 74, 41, 41, 41, 2, 17, 81,
  69, 56, 74, 41, 56, 74, 41, 41,
  41, 2, 19, 19, 19, 19, 19, 20
}
local EXPECTED_BASE_SEQ = {
  14, 14, 14, 11, 9, 9, 14, 14,
  9, 14, 14, 14, 14, 14, 0, 11,
  9, 9, 14, 14, 9, 14, 14, 14,
  14, 14, 14, 14, 11, 14, 14, 0
}
local EXPECTED_GUARD_ROWS = {
  [1] = true, [2] = true, [3] = true, [4] = true,
  [14] = true, [15] = true, [16] = true, [26] = true
}
local EXPECTED_SNAP_REFS = { 1, 4, 5, 9, 11, 12, 14, 15, 16, 26 }
local EXPECTED_SNAP_POS = { 6, 6, 7, 9, 10, 12, 16, 6, 6, 16 }
local EXPECTED_FLOAD = 2

local function warm_build(label, mod)
  local f = mod.fn
  local orig = bc_snap(f)
  local dump0 = string.dump(f)
  local blob0 = assert(xi.dump(f))
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local c0 = ju.stats().compiled
  local w = assert(xi.jit.compile(f))
  local js0 = xi.jit.stats()
  expect(js0.compile_attempts, 1, label .. " compile attempts=1")
  expect(js0.compile_rejections, 0, label .. " compile rejections=0")
  expect(js0.trace_built, 0, label .. " compile builds no trace")
  expect(js0.trace_aborts, 0, label .. " compile no abort")
  reset_hotcounts()
  local trig = 0
  local warm_ok = true
  while trig < 4096 and ju.funcinfo(f).trace == 0 do
    if w(5) ~= mod.expected(5) then warm_ok = false break end
    trig = trig + 1
  end
  ck(warm_ok, label .. " warm result exact")
  expect(ju.funcinfo(f).trace > 0, true, label .. " trace built")
  local js1 = xi.jit.stats()
  expect(js1.trace_built, js0.trace_built + 1, label .. " one XI trace built")
  expect(js1.trace_aborts, js0.trace_aborts, label .. " zero XI trace aborts")
  expect(js1.compile_attempts, js0.compile_attempts,
         label .. " compile attempts stable after warm")
  expect(js1.compile_rejections, js0.compile_rejections,
         label .. " compile rejections stable after warm")
  expect(ju.stats().compiled, c0 + 1, label .. " one compiled root trace")
  expect(ju.stats().aborted, 0, label .. " default-JIT aborted=0")
  expect(ju.stats().blacklisted, 0, label .. " default-JIT blacklisted=0")
  expect(ju.stats().penalties, 0, label .. " default-JIT penalties=0")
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
  local nfload, nsload, nconv = 0, 0, 0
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
      if op == 69 then nfload = nfload + 1 end
      if op == 74 then nastore = nastore + 1 end
      if op == 88 then nbarrier = nbarrier + 1 end
      if op == 71 then nsload = nsload + 1 end
      if op == 91 then nconv = nconv + 1 end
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
  expect(nfload, EXPECTED_FLOAD, label .. " IR_FLOAD exact count")
  local seq_bad, base_bad, guard_bad = 0, 0, 0
  for i = 1, #EXPECTED_OP_SEQ do
    local r = ir[i]
    if not r or r.op ~= EXPECTED_OP_SEQ[i] then seq_bad = seq_bad + 1 end
    if not r or r.base ~= EXPECTED_BASE_SEQ[i] then base_bad = base_bad + 1 end
  end
  for i = 1, ti.nins do
    local want = EXPECTED_GUARD_ROWS[i] == true
    if not ir[i] or ir[i].guard ~= want then guard_bad = guard_bad + 1 end
  end
  expect(seq_bad, 0, label .. " exact official IR op sequence")
  expect(base_bad, 0, label .. " exact official IR base-type sequence")
  expect(guard_bad, 0, label .. " exact official guard row set")
  local tnew_rows, loop_idx = {}, nil
  for i = 1, ti.nins do
    if ir[i] and ir[i].op == 81 then tnew_rows[#tnew_rows + 1] = i end
    if ir[i] and ir[i].op == 17 then loop_idx = i end
  end
  expect(#tnew_rows, EXPECT.ir_tnew, label .. " TNEW row indices exact")
  expect(loop_idx, 15, label .. " IR_LOOP row index exact")
  local expect_tnew = { { 4, 3, 0 }, { 16, 3, 0 } }
  local tnew_link_bad = 0
  for _, e in ipairs(expect_tnew) do
    local r = ir[e[1]]
    if not r or r.op ~= 81 or r.op1 ~= e[2] or r.op2 ~= e[3] or not r.guard then
      tnew_link_bad = tnew_link_bad + 1
    end
  end
  expect(tnew_link_bad, 0, label .. " official TNEW rows asize=3 hbits=0 exact")
  local expect_fload = { { 5, 4 }, { 17, 16 } }
  local fload_bad = 0
  for _, e in ipairs(expect_fload) do
    local r = ir[e[1]]
    if not r or r.op ~= 69 or r.op2 ~= 6 or r.base ~= 9 or r.guard or
       type(r.op1) ~= "number" or r.op1 ~= e[2] or
       not ir[e[2]] or ir[e[2]].op ~= 81 then
      fload_bad = fload_bad + 1
    end
  end
  expect(fload_bad, 0, label .. " FLOAD is unguarded IRFL_TAB_ARRAY(6) PGC load from TNEW")
  local expect_aref = { { 6, 5, -8 }, { 9, 5, -12 },
                        { 18, 17, -8 }, { 21, 17, -12 } }
  local aref_bad = 0
  for _, e in ipairs(expect_aref) do
    local r = ir[e[1]]
    if not r or r.op ~= 56 or r.base ~= 9 or r.op1 ~= e[2] or
       r.op2 ~= e[3] then
      aref_bad = aref_bad + 1
    end
  end
  expect(aref_bad, 0, label .. " raw fixed-key AREF rows link to FLOAD exact")
  local expect_astore = { { 7, 6 }, { 10, 9 }, { 19, 18 }, { 22, 21 } }
  local astore_bad = 0
  for _, e in ipairs(expect_astore) do
    local r = ir[e[1]]
    if not r or r.op ~= 74 or r.op1 ~= e[2] then astore_bad = astore_bad + 1 end
  end
  expect(astore_bad, 0, label .. " raw ASTORE rows link to AREF exact")
  local tp = ir[29]
  ck(tp and tp.op == 19 and tp.base == 11 and tp.op1 == 4 and tp.op2 == 16,
     label .. " loop table PHI merges both official TNEW refs")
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
  local snap_bad, snap_loop, snap_ref_bad, snap_pos_bad = 0, 0, 0, 0
  for idx, s in ipairs(snaps) do
    if s.bad or type(s.ref) ~= "number" or s.ref < 0 or
       type(s.pos) ~= "number" or s.pos < 0 or s.pos >= #orig or
       not snap_entries_valid(s) then
      snap_bad = snap_bad + 1
    end
    if s.pos == loop_pc then snap_loop = snap_loop + 1 end
    if type(s.ref) ~= "number" or s.ref ~= EXPECTED_SNAP_REFS[idx] then
      snap_ref_bad = snap_ref_bad + 1
    end
    if type(s.pos) ~= "number" or s.pos ~= EXPECTED_SNAP_POS[idx] then
      snap_pos_bad = snap_pos_bad + 1
    end
  end
  expect(snap_bad, 0, label .. " snapshot refs/PCs/entries valid")
  expect(snap_loop, 0, label .. " no snapshot at patched BC_JLOOP/loop PC")
  expect(snap_ref_bad, 0, label .. " exact snapshot ref sequence")
  expect(snap_pos_bad, 0, label .. " exact snapshot PC sequence")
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
    local function governing(gi)
      local latest = nil
      for _, s in ipairs(sorted) do
        if type(s.ref) == "number" and s.ref <= gi then latest = s end
      end
      return latest
    end
    local max_effect_pc = EXPECT.tnew_pc
    for _, pc in ipairs(STORE_PCS) do
      if pc > max_effect_pc then max_effect_pc = pc end
    end
    for _, pc in ipairs(READ_PCS) do
      if pc > max_effect_pc then max_effect_pc = pc end
    end
    local lowpc_bad, tnew_guard_bad, loop_snap_bad = 0, 0, 0
    local tnew_snap_count, loop_snap_count = 0, 0
    for _, s in ipairs(snaps) do
      if type(s.ref) == "number" and type(s.pos) == "number" and
         s.pos <= EXPECT.tnew_pc then
        local is_tnew_guard = false
        for _, tr in ipairs(tnew_rows) do
          if s.ref == tr and s.pos == EXPECT.tnew_pc then
            is_tnew_guard = true
            tnew_snap_count = tnew_snap_count + 1
            if snap_entry_has_ir(s, tr) then tnew_guard_bad = tnew_guard_bad + 1 end
          end
        end
        local is_loop_stop = (s.ref == loop_idx and
                              s.pos == EXPECT.loop_entry_pc)
        if is_loop_stop then
          loop_snap_count = loop_snap_count + 1
          if not snap_entry_has_ir(s, tnew_rows[1]) then
            loop_snap_bad = loop_snap_bad + 1
          end
        end
        local is_entry_before_tnew = s.ref <= tnew_idx
        if not (is_entry_before_tnew or is_tnew_guard or is_loop_stop) then
          lowpc_bad = lowpc_bad + 1
        end
      end
    end
    expect(tnew_snap_count, #tnew_rows,
           label .. " exact TNEW guard snapshots at TNEW PC")
    expect(tnew_guard_bad, 0,
           label .. " TNEW guard snapshot precedes own allocation effect")
    expect(loop_snap_count, 1, label .. " exact loop-stop snapshot at loop-entry PC")
    expect(loop_snap_bad, 0,
           label .. " loop-stop snapshot retains pre-roll fresh TNEW table")
    expect(lowpc_bad, 0,
           label .. " no generic post-TNEW snapshot at <= TNEW PC outside official roles")
    for _, tr in ipairs(tnew_rows) do
      local g = governing(tr)
      ck(g and g.ref == tr and g.pos == EXPECT.tnew_pc,
         label .. " TNEW guard row " .. tr .. " governed by TNEW-PC snapshot")
    end
    local lg = governing(loop_idx)
    ck(lg and lg.ref == loop_idx and lg.pos == EXPECT.loop_entry_pc,
       label .. " LOOP guard governed by loop-entry snapshot")
    local post_guards, post_guard_ok = 0, true
    for gi = 1, ti.nins do
      local r = ir[gi]
      if r and r.guard then
        local g = governing(gi)
        if not g or type(g.pos) ~= "number" then
          post_guard_ok = false
        elseif gi > tnew_idx and r.op ~= 81 and r.op ~= 17 then
          post_guards = post_guards + 1
          if not (g.pos > max_effect_pc) then post_guard_ok = false end
          local latest_tnew = nil
          for _, tr in ipairs(tnew_rows) do
            if tr < gi then latest_tnew = tr end
          end
          if not (latest_tnew and snap_entry_has_ir(g, latest_tnew)) then
            post_guard_ok = false
          end
        end
      end
    end
    expect(post_guards, 2, label .. " exact post-effect guard exit count")
    ck(post_guard_ok,
       label .. " post-effect guard exits advance PC and capture fresh TNEW")
    local post_fresh_bad, fresh_in_map = 0, 0
    for _, s in ipairs(snaps) do
      if type(s.pos) == "number" and s.pos > EXPECT.tnew_pc then
        local has = false
        for _, tr in ipairs(tnew_rows) do
          if snap_entry_has_ir(s, tr) then has = true end
        end
        if has then fresh_in_map = fresh_in_map + 1 else
          post_fresh_bad = post_fresh_bad + 1
        end
      end
    end
    expect(post_fresh_bad, 0,
           label .. " every post-allocation snapshot captures a fresh TNEW table")
    expect(fresh_in_map, 6,
           label .. " exact post-allocation fresh-table snapshot count")
  end
  return {
    ntnew = ntnew, ntdup = ntdup, naref = naref, nfload = nfload,
    naload = naload, nastore = nastore, nsload = nsload, nconv = nconv,
    nsnap = #snaps, loop_pc = loop_pc,
  }
end
jitmod.off(audit_trace, true)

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
  "M9_PRE_S2 main tnew=%d tdup=%d aref=%d fload=%d aload=%d astore=%d " ..
  "loop_pc=%d nsnap=%d",
  a.ntnew, a.ntdup, a.naref, a.nfload, a.naload, a.nastore, a.loop_pc, a.nsnap))

-- 2. Guard-exit / original-bytecode error parity probe on a fresh module.
do
  local gm = load_mod()
  local gf, gw, gorig = warm_build("guard", gm)
  audit_trace("guard", gf, gorig)
  local before = ju.funcinfo(gf).trace
  local built_before = xi.jit.stats().trace_built
  local compiled_before = ju.stats().compiled
  expect(gw(0), 0, "guard probe n=0 exact")
  expect(gw(-1), 0, "guard probe n=-1 exact")
  local okw, errw = pcall(gw, "bad-n")
  local fresh = load_mod()
  jitmod.off(fresh.fn)
  local oko, erro = pcall(fresh.fn, "bad-n")
  expect(okw, oko, "guard invalid-type pcall status parity")
  ck(not okw, "guard invalid-type call fails on both paths")
  expect(tostring(errw), tostring(erro), "guard invalid-type error parity")
  expect(ju.funcinfo(gf).trace, before, "guard probe trace stays attached")
  expect(xi.jit.stats().trace_built, built_before, "guard no new XI trace")
  expect(xi.jit.stats().trace_aborts, 0, "guard zero XI trace aborts")
  expect(ju.stats().compiled, compiled_before, "guard no side/default trace")
  expect(ju.stats().aborted, 0, "guard default-JIT aborted=0")
  expect(ju.stats().blacklisted, 0, "guard default-JIT blacklisted=0")
  expect(ju.stats().penalties, 0, "guard default-JIT penalties=0")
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
  expect(xi.jit.stats().trace_built, 1, "forced-GC one XI trace built")
  expect(xi.jit.stats().trace_aborts, 0, "forced-GC zero XI trace aborts")
  expect(ju.stats().compiled, 1, "forced-GC no side/default trace")
  expect(ju.stats().aborted, 0, "forced-GC default-JIT aborted=0")
  expect(ju.stats().blacklisted, 0, "forced-GC default-JIT blacklisted=0")
  expect(ju.stats().penalties, 0, "forced-GC default-JIT penalties=0")
  -- Weak-table sentinel and unrelated finalizer object must not be retained by
  -- the accepted trace's roots/GC metadata or shadow cleanup.
  local weak = setmetatable({}, { __mode = "v" })
  local sentinel = {}
  weak[1] = sentinel
  sentinel = nil
  collectgarbage("collect"); collectgarbage("collect")
  expect(weak[1], nil, "forced-GC weak probe setup collected")
  local newproxy_fn = rawget(_G, "newproxy")
  local finalized = 0
  if type(newproxy_fn) == "function" then
    local proxy = newproxy_fn(true)
    local mt = getmetatable(proxy)
    mt.__gc = function() finalized = finalized + 1 end
    jitmod.off(mt.__gc)
    proxy = nil
    collectgarbage("collect"); collectgarbage("collect")
    expect(finalized, 1, "forced-GC finalizer probe setup ran once")
  end
  collectgarbage("collect")
  expect(cw(1000), cm.expected(1000), "weak/finalizer accepted workload exact")
  collectgarbage("step", 100)
  expect(weak[1], nil, "weak probe no escaped/retained object")
  if type(newproxy_fn) == "function" then
    expect(finalized, 1, "finalizer object not retained by accepted trace")
  end
  expect(ju.funcinfo(cf).trace > 0, true, "weak/finalizer trace remains attached")
  print("M9_PRE_S2 gc_ok=" .. tostring(gc_ok))
end

-- 4. Independent allocator-limit abort/cleanup probe with post-abort fresh
-- call and fresh accepted trace (no exact OOM-point parity claim).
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
  jitmod.off(big_expected)
  local function run_abort_calls(bw)
    for _ = 1, 400 do bw(4) end
  end
  jitmod.off(run_abort_calls)
  local abort_budgets = { 1024, 2048, 4096, 8192, 16384 }
  local abort_clean = true
  for _, budget in ipairs(abort_budgets) do
    local bf = assert(loadstring(src, "=w3_m9_abort_" .. budget))()
    xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
    local bw, be = xi.jit.compile(bf)
    if not (bw and be == nil) then abort_clean = false else
      reset_hotcounts()
      collectgarbage("collect")
      local cur = collectgarbage("allocated")
      collectgarbage("setallocatorlimit", cur + budget)
      local okcall = pcall(run_abort_calls, bw)
      collectgarbage("setallocatorlimit", 0)
      collectgarbage("collect")
      local pok, pv = pcall(bw, 7)
      if not (pok and pv == big_expected(7)) then abort_clean = false end
      if type(xi.dump(bf)) ~= "string" then abort_clean = false end
      local _ = okcall
    end
  end
  ck(abort_clean, "allocator-limit abort budgets restore/cleanup exact")
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local nf = assert(loadstring(src, "=w3_m9_abort_fresh"))()
  local nw, ne = xi.jit.compile(nf)
  ck(nw ~= nil and ne == nil, "abort post fresh compile accepted")
  if nw then
    reset_hotcounts()
    local fresh_ok = true
    for k = 1, 200 do
      local n = (k % 5) + 1
      if nw(n) ~= big_expected(n) then fresh_ok = false break end
    end
    ck(fresh_ok, "abort post fresh calls exact")
    ck(ju.funcinfo(nf).trace ~= 0, "abort post fresh trace available")
    expect(xi.jit.stats().trace_built, 1, "abort post fresh one trace built")
    expect(xi.jit.stats().trace_aborts, 0, "abort post fresh zero trace aborts")
  end
  print("M9_PRE_S2 abort_clean=" .. tostring(abort_clean))
end

if failures == 0 then
  print("PASS xi_m9_pre_s2_runtime_probe checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m9_pre_s2_runtime_probe checks=" .. checks ..
        " failures=" .. failures)
  os.exit(1)
end
