-- W3 verifier-owned independent pre-S2 dynamic-guard evidence generator.
-- Runs on the exact frozen candidate binary (default JIT) and observes the real
-- official trace IR, snapshots, bytecode patch, runtime upvalue mutation and
-- effect-once behavior. Prints normalized key=value evidence fields only from
-- observed checks; exits nonzero on any mismatch (fail closed).
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")
if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end

local failures = 0
local function fail(msg)
  failures = failures + 1
  io.stderr:write("FAIL " .. msg .. "\n")
end
local function check(ok, msg)
  if not ok then fail(msg) end
  return ok
end
local function reset_hotcounts() jitmod.off(); jitmod.on() end
jitmod.off(reset_hotcounts)

local function load_mod()
  local m = assert(loadfile("v3/bench/call_helper_loop.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
jitmod.off(load_mod)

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
jitmod.off(bc_snap); jitmod.off(bc_op)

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

-- 1. Gate trace IR / snapshot / patch observation.
local mod = load_mod()
local f = mod.fn
local orig = bc_snap(f)
xi.jit.statsreset()
ju.statsreset()
local w = assert(xi.jit.compile(f))
local built = warm(f, w, mod)
local stats = xi.jit.stats()
check(built, "trace not built")
check((stats.trace_built or 0) == 1, "trace_built != 1")
check((stats.trace_aborts or 0) == 0, "trace_aborts != 0")

local tracesnap_ok = true
local trace = ju.funcinfo(f).trace
local ti = ju.traceinfo(trace)
check(type(ti) == "table", "traceinfo missing")
if type(ti) ~= "table" then
  print("source=W3-PRE-S2-PROBE")
  os.exit(1)
end

local ir = {}
local nforbidden = 0
local call_ir, frame_ir, alloc_ir, table_store_ir, constified = 0, 0, 0, 0, 0
local nsload_func, nurefc, nuload, neq_func = 0, 0, 0, 0
local s_load_indices, urefc_indices, uload_indices, eq_indices = {}, {}, {}, {}
local ur_ok, ul_ok, eq_ok = true, true, true
local function allowed_ir(op)
  if op >= 0 and op <= 8 then return true end
  if op == 12 or op == 17 or op == 19 or op == 20 then return true end
  if op >= 22 and op <= 30 then return true end
  if op >= 41 and op <= 47 then return true end
  if op == 52 or op == 61 or op == 68 or op == 71 or op == 91 then
    return true
  end
  return false
end
for i = 1, ti.nins do
  local m, ot, op1, op2, prev = ju.traceir(trace, i)
  local op = math.floor(ot / 256)
  local typ = ot % 256
  local base = bit.band(typ, 0x1f)
  local guard = bit.band(typ, 0x80) ~= 0
  ir[i] = { op = op, base = base, guard = guard, op1 = op1, op2 = op2 }
  if not allowed_ir(op) then nforbidden = nforbidden + 1 end
  if op >= 95 and op <= 100 then call_ir = call_ir + 1 end
  if op == 62 or op == 63 or op == 69 or op == 70 or op == 76 or op == 77
     or op == 85 or op == 89 or op == 92 or op == 93 then
    frame_ir = frame_ir + 1
  end
  if op == 81 or op == 82 then alloc_ir = alloc_ir + 1 end
  if op == 74 or op == 75 then table_store_ir = table_store_ir + 1 end
  if op == 60 then constified = constified + 1 end
  if op == 71 and guard and base == 8 then
    nsload_func = nsload_func + 1
    s_load_indices[#s_load_indices + 1] = i
  end
  if op == 61 then
    nurefc = nurefc + 1
    urefc_indices[#urefc_indices + 1] = i
    if not guard or base ~= 9 then ur_ok = false end
  end
  if op == 68 then
    nuload = nuload + 1
    uload_indices[#uload_indices + 1] = i
    if not guard or base ~= 8 then ul_ok = false end
  end
  if op == 8 and guard and base == 8 then
    neq_func = neq_func + 1
    eq_indices[#eq_indices + 1] = i
  end
end
local function resolve(idx, depth)
  depth = depth or 0
  if depth > 12 or not ir[idx] then return nil end
  if ir[idx].op == 20 then return resolve(ir[idx].op1, depth + 1) end
  return idx
end
for _, ui in ipairs(urefc_indices) do
  local p = resolve(ir[ui].op1)
  if not (p and ir[p] and ir[p].op == 71 and ir[p].base == 8 and
          ir[p].guard and p < ui) then ur_ok = false end
end
for _, ui in ipairs(uload_indices) do
  local p = resolve(ir[ui].op1)
  if not (p and ir[p] and ir[p].op == 61 and ir[p].guard and
          ir[p].base == 9 and p < ui) then ul_ok = false end
end
local function is_const_ref(idx)
  if type(idx) ~= "number" or idx >= 0 then return false end
  local k = ju.tracek(trace, idx)
  return k ~= nil
end
for _, ei in ipairs(eq_indices) do
  local a, b = resolve(ir[ei].op1), resolve(ir[ei].op2)
  local al, bl = ir[a], ir[b]
  local one_uload = (al and al.op == 68 and al.guard and al.base == 8) or
                    (bl and bl.op == 68 and bl.guard and bl.base == 8)
  local other_ref = (al and al.op == 68) and ir[ei].op2 or ir[ei].op1
  local other_const = is_const_ref(other_ref)
  if not (one_uload and other_const) then eq_ok = false end
end
local sload_func_ok = nsload_func >= 1 and
  s_load_indices[1] ~= nil and
  (nurefc == 1 and nuload == 1 and neq_func == 1 and
   urefc_indices[1] < uload_indices[1] and uload_indices[1] < eq_indices[1])

-- Exact GETUPVAL source PC and snapshots.
local getupval_pc = -1
for pc = 0, #orig - 1 do
  if bc_op(orig[pc + 1]) == 45 and getupval_pc < 0 then getupval_pc = pc end
end
local snap_at_getupval = false
local snap_clean = true
for sn = 0, ti.nexit - 1 do
  local so, pos = ju.tracesnap(trace, sn, true)
  if type(so) ~= "table" or type(pos) ~= "number" or pos < 0 or
     pos >= #orig then
    snap_clean = false
  else
    if pos == getupval_pc then snap_at_getupval = true end
  end
end
check(getupval_pc == 6, "GETUPVAL source PC != 6")
check(snap_at_getupval and snap_clean, "GETUPVAL snapshot missing/bad")
check(nforbidden == 0, "forbidden IR present")
check(nsload_func >= 1, "runtime function SLOAD missing")
check(ur_ok, "UREFC not dynamic guarded")
check(ul_ok, "ULOAD guard missing")
check(eq_ok, "closure EQ guard missing")
check(sload_func_ok, "SLOAD->UREFC->ULOAD->EQ ordering missing")
check(call_ir == 0 and frame_ir == 0 and alloc_ir == 0 and
      table_store_ir == 0, "call/frame/alloc/table-store IR present")
check(constified == 0, "static UREFO cell present")

-- 2. setupvalue / upvaluejoin / effect-once runtime probes.
local function fresh_mod()
  local mm = load_mod()
  local mw = assert(xi.jit.compile(mm.fn))
  if not warm(mm.fn, mw, mm) then fail("mutation probe trace not built") end
  return mm, mw
end
local setupvalue_exact, upvaluejoin_exact, effect_once = 0, 0, 0
do
  local mm, mw = fresh_mod()
  local newh = function(x) return (x * 3 + 1) % 89 end
  jitmod.off(newh)
  debug.setupvalue(mm.fn, 1, newh)
  local r5, e5 = mw(5), expected_custom(newh, 5)
  local r100, e100 = mw(100), expected_custom(newh, 100)
  check(r5 == e5 and r100 == e100, "setupvalue mismatch")
  setupvalue_exact = (r5 == e5 and r100 == e100) and 1 or 0
end
do
  local mm, mw = fresh_mod()
  local h2 = function(x) return (x * 5 + 2) % 83 end
  local donor = function() return h2 end
  jitmod.off(h2); jitmod.off(donor)
  debug.upvaluejoin(mm.fn, 1, donor, 1)
  local r5, e5 = mw(5), expected_custom(h2, 5)
  local r100, e100 = mw(100), expected_custom(h2, 100)
  check(r5 == e5 and r100 == e100, "upvaluejoin mismatch")
  upvaluejoin_exact = (r5 == e5 and r100 == e100) and 1 or 0
end
do
  local mm, mw = fresh_mod()
  local calls = 0
  local pure = function(x) return (x * 3 + 1) % 89 end
  local eff = function(x) calls = calls + 1; return pure(x) end
  jitmod.off(pure); jitmod.off(eff)
  debug.setupvalue(mm.fn, 1, eff)
  calls = 0
  local r5 = mw(5); local c5 = calls
  calls = 0
  local r100 = mw(100); local c100 = calls
  local ok = (r5 == expected_custom(pure, 5) and c5 == 5 and
              r100 == expected_custom(pure, 100) and c100 == 100)
  check(ok, "effect_once mismatch/replay")
  effect_once = ok and 1 or 0
end
local replay = (effect_once == 1 and setupvalue_exact == 1 and
                upvaluejoin_exact == 1) and 0 or 1

print("source=W3-PRE-S2-PROBE")
print("runtime_sload_func=" .. (sload_func_ok and 1 or 0))
print("urefc_guarded_dynamic=" .. ((ur_ok and nurefc == 1) and 1 or 0))
print("uload_func_guard=" .. ((ul_ok and nuload == 1) and 1 or 0))
print("closure_eq_guard=" .. ((eq_ok and neq_func == 1) and 1 or 0))
print("getupval_snapshot_pc=" .. tostring(getupval_pc))
print("constified_static_cell=" .. tostring(constified))
print("call_ir=" .. tostring(call_ir))
print("frame_ir=" .. tostring(frame_ir))
print("alloc_ir=" .. tostring(alloc_ir))
print("table_store_ir=" .. tostring(table_store_ir))
print("setupvalue_exact=" .. setupvalue_exact)
print("upvaluejoin_exact=" .. upvaluejoin_exact)
print("effect_count_once=" .. effect_once)
print("replay=" .. replay)
print("trace_built=" .. tostring(stats.trace_built or 0))
print("trace_aborts=" .. tostring(stats.trace_aborts or 0))
if failures ~= 0 then os.exit(1) end
os.exit(0)
