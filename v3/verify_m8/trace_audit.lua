-- Verifier-only independent trace authenticity / dynamic-guard / snapshot /
-- pure-helper audit for LuaJIT v3 XI-SSA M8. Run with JIT enabled (default);
-- -joff acceptance is checked by the differential harness and remote aux
-- matrix. Verifier-authored from coord/x64/m8_plan.md section 9 and the
-- revised M8 verification plan; not derived from W2 implementation tests.
-- Deterministic stdout.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
if not jitmod.status() then
  print("FAIL xi_m8_trace_audit requires JIT enabled")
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
-- Verifier harness helpers must never enter default-JIT traces; otherwise
-- repeated expect() calls can compile an unrelated return trace and violate
-- the audit's own "only the M8 root loop trace" expectation.
jitmod.off(ck); jitmod.off(expect)
local function load_mod()
  local m = assert(loadfile("v3/bench/call_helper_loop.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
jitmod.off(load_mod)
local function reset_hotcounts()
  jitmod.off()
  jitmod.on()
end
jitmod.off(reset_hotcounts)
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
local function bc_same(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end
local function snapshots(trace, ti)
  local out = {}
  for sn = 0, ti.nexit - 1 do
    local s, pos = ju.tracesnap(trace, sn, true)
    if type(s) == "table" then
      out[#out + 1] = { sn = sn, ref = s[0], nslots = s[1],
                        pos = pos, entries = s }
    else
      out[#out + 1] = { sn = sn, ref = nil, nslots = nil,
                        pos = pos, entries = nil, bad = true }
    end
  end
  return out
end
local function expected_custom(h, n)
  local acc = 0
  for i = 1, n do acc = acc + h((i * 13) % 101) end
  return acc % 1000000007
end
jitmod.off(bc_snap); jitmod.off(bc_op); jitmod.off(bc_same)
jitmod.off(snapshots); jitmod.off(expected_custom)

-- Allowed IR for the accepted strictly effect-free pure-helper M8 slice:
-- guards/comparisons, loop/PHI/rename, constants, official arithmetic/conv,
-- guarded runtime SLOAD + guarded UREFC + guarded ULOAD + function EQ guard.
-- No calls/returns/frames, allocations, table/string/store/coercion IR,
-- buffer/GC barriers, or helper/temporary frames.
local function allowed_ir()
  local a = {}
  for op = 0, 8 do a[op] = true end       -- LT/GE/LE/GT/ULT/UGE/ULE/UGT/EQ
  a[12] = true                            -- NOP
  a[17] = true                            -- LOOP
  a[19] = true                            -- PHI
  a[20] = true                            -- RENAME (official asm marker)
  for op = 22, 30 do a[op] = true end     -- constants (KPRI..KSLOT)
  for op = 41, 47 do a[op] = true end     -- ADD SUB MUL DIV MOD POW NEG
  a[52] = true                            -- FPMATH
  a[61] = true                            -- guarded UREFC
  a[68] = true                            -- guarded ULOAD
  a[71] = true                            -- guarded SLOAD
  a[91] = true                            -- CONV (numeric conversion only)
  return a
end
jitmod.off(allowed_ir)

local function patch_and_trace_check(f, orig_bc, label)
  local trace = ju.funcinfo(f).trace
  ck(trace > 0, label .. " root trace attached")
  local ti = ju.traceinfo(trace)
  ck(type(ti) == "table", label .. " traceinfo available")
  if type(ti) ~= "table" then return trace, nil, -1 end
  expect(ti.linktype, "loop", label .. " root linktype loop")
  expect(ti.link, trace, label .. " root trace self-linked")
  local cur_bc = bc_snap(f)
  local changed = {}
  for pc = 1, #orig_bc do
    if cur_bc[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc - 1 end
  end
  expect(#changed, 1, label .. " exactly one bytecode patch")
  local loop_pc = changed[1] or -1
  ck(loop_pc >= 0, label .. " loop patch PC located")
  if loop_pc >= 0 then
    expect(bc_op(orig_bc[loop_pc + 1]), 85, label .. " patch old BC_LOOP")
    expect(bc_op(cur_bc[loop_pc + 1]), 87, label .. " patch new BC_JLOOP")
  end
  return trace, ti, loop_pc
end
jitmod.off(patch_and_trace_check)

local function audit_m8_trace(f, trace, ti, orig_bc, loop_pc, label)
  local allowed = allowed_ir()
  local ir = {}
  local nbad, nloop, nphi, ncmpguard, narith = 0, 0, 0, 0, 0
  local nsload_func, nsload_num, nsload_bad, nurefc, nuload, neq_func = 0, 0, 0, 0, 0, 0
  local s_load_type_ok, urefc_ok, uload_ok, eq_ok = true, true, true, true
  local s_load_indices, urefc_indices, uload_indices, eq_indices = {}, {}, {}, {}
  local nforbidden = 0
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
      if not allowed[op] then
        nforbidden = nforbidden + 1
      end
      if op == 17 then nloop = nloop + 1 end
      if op == 19 then nphi = nphi + 1 end
      if op >= 0 and op <= 8 and guard then ncmpguard = ncmpguard + 1 end
      if op >= 41 and op <= 47 then narith = narith + 1 end
      if op == 71 then
        if guard and base == 8 then
          nsload_func = nsload_func + 1
          s_load_indices[#s_load_indices + 1] = i
        elseif guard and base == 14 then
          nsload_num = nsload_num + 1
        else
          nsload_bad = nsload_bad + 1
          s_load_type_ok = false
        end
      end
      if op == 61 then
        nurefc = nurefc + 1
        urefc_indices[#urefc_indices + 1] = i
        if not guard or base ~= 9 then urefc_ok = false end
      end
      if op == 68 then
        nuload = nuload + 1
        uload_indices[#uload_indices + 1] = i
        if not guard or base ~= 8 then uload_ok = false end
      end
      if op == 8 and guard and base == 8 then
        neq_func = neq_func + 1
        eq_indices[#eq_indices + 1] = i
      end
    end
  end
  local function resolve(idx, depth)
    depth = depth or 0
    if depth > 12 or not ir[idx] then return nil end
    if ir[idx].op == 20 then return resolve(ir[idx].op1, depth + 1) end
    return idx
  end
  jitmod.off(resolve)
  ck(nbad == 0, label .. " valid traceir rows")
  expect(nforbidden, 0,
       label .. " only allowed effect-free pure-helper IR ops (no call/frame/alloc/table/string/store)")
  expect(nloop, 1, label .. " exactly one IR_LOOP")
  ck(nphi >= 2, label .. " loop-carried PHIs present")
  ck(ncmpguard >= 1, label .. " loop/condition comparison guards present")
  ck(narith >= 5, label .. " outer + inlined helper numeric arithmetic present")
  ck(nsload_func >= 1, label .. " runtime function SLOAD (IRT_FUNC) present")
  ck(nsload_bad == 0 and s_load_type_ok,
     label .. " SLOADs are guarded FUNC/NUM loads (no table/other runtime load)")
  ck(nurefc == 1, label .. " exactly one guarded UREFC")
  ck(nuload == 1, label .. " exactly one guarded ULOAD")
  ck(neq_func == 1, label .. " exactly one helper-closure EQ guard")

  -- Dynamic UREFC must consume the runtime function SLOAD, never a constant
  -- function/static upvalue cell.
  for _, ui in ipairs(urefc_indices) do
    local p = resolve(ir[ui].op1)
    if not (p and ir[p] and ir[p].op == 71 and ir[p].base == 8 and
            ir[p].guard and p < ui) then
      urefc_ok = false
    end
  end
  ck(urefc_ok, label .. " UREFC consumes runtime guarded function SLOAD (not constified)")
  for _, ui in ipairs(uload_indices) do
    local p = resolve(ir[ui].op1)
    if not (p and ir[p] and ir[p].op == 61 and ir[p].guard and
            ir[p].base == 9 and p < ui) then
      uload_ok = false
    end
  end
  ck(uload_ok, label .. " ULOAD consumes guarded UREFC")
  local function is_const_ref(idx)
    if type(idx) ~= "number" or idx >= 0 then return false end
    local k = ju.tracek(trace, idx)
    return k ~= nil
  end
  for _, ei in ipairs(eq_indices) do
    local a, b = resolve(ir[ei].op1), resolve(ir[ei].op2)
    local al = a and ir[a]
    local bl = b and ir[b]
    local one_uload = (al and al.op == 68 and al.guard and al.base == 8) or
                      (bl and bl.op == 68 and bl.guard and bl.base == 8)
    local other_ref = (al and al.op == 68) and ir[ei].op2 or ir[ei].op1
    local other_const = is_const_ref(other_ref)
    if not (one_uload and other_const) then eq_ok = false end
  end
  ck(eq_ok, label .. " EQ guard compares runtime ULOAD closure with kfunc constant")
  ck(nurefc == 1 and nuload == 1 and neq_func == 1 and
     urefc_indices[1] < uload_indices[1] and
     uload_indices[1] < eq_indices[1],
     label .. " SLOAD -> UREFC -> ULOAD -> EQ guard chain ordered")
  local arith_after_eq = 0
  if eq_indices[1] then
    for i = eq_indices[1] + 1, ti.nins do
      if ir[i] and ir[i].op >= 41 and ir[i].op <= 47 then
        arith_after_eq = arith_after_eq + 1
      end
    end
  end
  ck(arith_after_eq >= 3,
     label .. " inline helper arithmetic emitted after dynamic guard chain")

  -- Exact GETUPVAL source PC (pc6 in call_helper_loop; real source PC).
  local getupval_pc, call_pc = -1, -1
  for pc = 0, #orig_bc - 1 do
    local op = bc_op(orig_bc[pc + 1])
    if op == 45 and getupval_pc < 0 then getupval_pc = pc end -- BC_UGET=45
    if op == 66 and call_pc < 0 then call_pc = pc end -- BC_CALL=66
  end
  -- Use bytecode source positions directly for the immutable workload fixture:
  -- -bl line 0006 UGET => pc6; line 0009 CALL => pc9; line 0005 LOOP => pc5.
  expect(getupval_pc, 6, label .. " target GETUPVAL source PC")
  expect(call_pc, 9, label .. " target CALL source PC")
  expect(loop_pc, 5, label .. " target BC_LOOP patch PC")

  local snaps = snapshots(trace, ti)
  local snap_bad, snap_loop_bad, snap_at_getupval = 0, 0, false
  local snap_sorted = {}
  for _, sn in ipairs(snaps) do
    if sn.bad or type(sn.ref) ~= "number" or sn.ref < 0 then
      snap_bad = snap_bad + 1
    end
    if type(sn.pos) ~= "number" or sn.pos < 0 or sn.pos >= #orig_bc then
      snap_bad = snap_bad + 1
    end
    if sn.pos == loop_pc then snap_loop_bad = snap_loop_bad + 1 end
    if sn.pos == getupval_pc then snap_at_getupval = true end
    snap_sorted[#snap_sorted + 1] = sn
  end
  table.sort(snap_sorted, function(a, b)
    if a.ref ~= b.ref then return a.ref < b.ref end
    return a.sn < b.sn
  end)
  jitmod.off(function(a, b)
    if a.ref ~= b.ref then return a.ref < b.ref end
    return a.sn < b.sn
  end)
  expect(snap_bad, 0, label .. " snapshot refs/PCs valid real bytecode")
  expect(snap_loop_bad, 0, label .. " no snapshot at patched BC_JLOOP/loop PC")
  ck(snap_at_getupval, label .. " exact GETUPVAL source-PC snapshot present")
  local guard_snap_ok = true
  for _, gi in ipairs(urefc_indices) do
    local latest = nil
    for _, sn in ipairs(snap_sorted) do
      if type(sn.ref) == "number" and sn.ref <= gi then latest = sn end
    end
    if not (latest and latest.pos == getupval_pc) then guard_snap_ok = false end
  end
  for _, gi in ipairs(uload_indices) do
    local latest = nil
    for _, sn in ipairs(snap_sorted) do
      if type(sn.ref) == "number" and sn.ref <= gi then latest = sn end
    end
    if not (latest and latest.pos == getupval_pc) then guard_snap_ok = false end
  end
  for _, gi in ipairs(eq_indices) do
    local latest = nil
    for _, sn in ipairs(snap_sorted) do
      if type(sn.ref) == "number" and sn.ref <= gi then latest = sn end
    end
    if not (latest and latest.pos == getupval_pc) then guard_snap_ok = false end
  end
  ck(guard_snap_ok,
     label .. " all dynamic guard failures exit via exact GETUPVAL-PC snapshot")
  return {
    getupval_pc = getupval_pc, call_pc = call_pc, loop_pc = loop_pc,
    nsload_func = nsload_func, nurefc = nurefc, nuload = nuload,
    neq_func = neq_func, nsnap = #snaps
  }
end
jitmod.off(audit_m8_trace)

local function warm_build(label)
  local mod = load_mod()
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
  expect(string.dump(f), dump0, label .. " dump stable after compile")
  expect(xi.dump(f), blob0, label .. " XI dump stable after compile")
  reset_hotcounts()
  local warm_ok = true
  local trig = 0
  while trig < 4096 and ju.funcinfo(f).trace == 0 do
    local r = w(5)
    if r ~= mod.expected(5) then warm_ok = false break end
    trig = trig + 1
  end
  ck(warm_ok, label .. " warm trigger result exact")
  local js1 = xi.jit.stats()
  expect(js1.trace_built, js0.trace_built + 1,
         label .. " exactly one XI trace built")
  expect(js1.trace_aborts, js0.trace_aborts, label .. " zero XI trace aborts")
  expect(js1.compile_attempts, js0.compile_attempts,
         label .. " compile attempts stable after warm")
  expect(js1.compile_rejections, js0.compile_rejections,
         label .. " compile rejections stable after warm")
  expect(ju.stats().compiled, c0 + 1,
         label .. " exactly one compiled root trace")
  local jst = ju.stats()
  expect(jst.aborted, 0, label .. " default-JIT aborted=0")
  expect(jst.blacklisted, 0, label .. " default-JIT blacklisted=0")
  expect(jst.penalties, 0, label .. " default-JIT penalties=0")
  expect(string.dump(f), dump0, label .. " dump stable after trace build")
  local trace, ti, loop_pc = patch_and_trace_check(f, orig, label)
  return mod, f, w, orig, dump0, blob0, trace, ti, loop_pc, c0
end
jitmod.off(warm_build)

-- 1. Main gate workload: exact pure-helper accepted root loop trace.
do
  local mod, f, w, orig, dump0, blob0, trace, ti, loop_pc, c0 =
    warm_build("call_helper")
  if type(ti) == "table" then
    local a = audit_m8_trace(f, trace, ti, orig, loop_pc, "call_helper")
    local audit_summary = string.format(
      "TRACE_AUDIT\tgetupval_pc=%d\tcall_pc=%d\tloop_pc=%d\t" ..
      "sload_func=%d\turefc=%d\tuload=%d\teq=%d\tnsnap=%d",
      a.getupval_pc, a.call_pc, a.loop_pc, a.nsload_func, a.nurefc,
      a.nuload, a.neq_func, a.nsnap)
    print(audit_summary)
  end
  local exp = { [0] = 0, [1] = 94, [2] = 182, [100] = 4707,
                [101] = 4710, [102] = 4804, [1000] = 46686,
                [500000] = 23316951 }
  for _, n in ipairs({0, 1, 2, 100, 101, 102, 1000, 500000}) do
    expect(w(n), exp[n], "call_helper exact checksum n=" .. n)
    expect(mod.expected(n), exp[n], "call_helper formula n=" .. n)
  end
  local js = xi.jit.stats()
  expect(js.trace_built, 1, "call_helper one trace built")
  expect(js.trace_aborts, 0, "call_helper zero trace aborts")
  expect(ju.stats().compiled, c0 + 1,
         "call_helper no side/new traces after big calls")
  expect(ju.funcinfo(f).trace, trace,
         "call_helper root trace stays attached")
  expect(string.dump(f), dump0, "call_helper dump stable after big calls")
  expect(xi.dump(f), blob0, "call_helper XI dump stable after big calls")
  expect(ju.stats().aborted, 0, "call_helper default-JIT aborted=0")
  expect(ju.stats().blacklisted, 0, "call_helper default-JIT blacklisted=0")
  expect(ju.stats().penalties, 0, "call_helper default-JIT penalties=0")
end

-- 2. Runtime upvalue/closure mutation via debug.setupvalue/upvaluejoin must
-- hit the dynamic guard and resume exact original bytecode once; an effectful
-- replacement helper must execute exactly n times (no whole-call replay).
do
  local mod, f, w = warm_build("setupvalue_probe")
  local newh = function(x) return (x * 3 + 1) % 89 end
  jitmod.off(newh)
  debug.setupvalue(f, 1, newh)
  expect(w(5), expected_custom(newh, 5),
         "setupvalue pure helper exact after target swap")
  expect(w(100), expected_custom(newh, 100),
         "setupvalue pure helper larger n exact")

  local joinmod, joinf, joinw = warm_build("upvaluejoin_probe")
  local h2 = function(x) return (x * 5 + 2) % 83 end
  local donor = function() return h2 end
  jitmod.off(h2); jitmod.off(donor)
  local dname, dval = debug.getupvalue(donor, 1)
  ck(dname == "h2" and dval == h2,
     "donor closure exposes h2 upvalue for upvaluejoin")
  debug.upvaluejoin(joinf, 1, donor, 1)
  expect(joinw(5), expected_custom(h2, 5),
         "upvaluejoin pure helper exact after cell swap")
  expect(joinw(100), expected_custom(h2, 100),
         "upvaluejoin pure helper larger n exact")

  local effmod, efff, effw = warm_build("effect_probe")
  local calls = 0
  local eff_result = function(x) return (x * 3 + 1) % 89 end
  local effh = function(x)
    calls = calls + 1
    return eff_result(x)
  end
  jitmod.off(eff_result); jitmod.off(effh)
  debug.setupvalue(efff, 1, effh)
  local before = calls
  expect(effw(5), expected_custom(eff_result, 5),
         "effectful mutated helper exact result once")
  expect(calls - before, 5,
         "effectful mutated helper called exactly n times (no replay)")
  before = calls
  expect(effw(100), expected_custom(eff_result, 100),
         "effectful mutated helper larger n exact")
  expect(calls - before, 100,
         "effectful mutated helper larger n called exactly n times")
end

if failures == 0 then
  print("PASS xi_m8_trace_audit checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m8_trace_audit checks=" .. checks ..
        " failures=" .. failures)
  os.exit(1)
end
