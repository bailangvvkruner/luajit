-- Verifier-only independent trace authenticity / lifecycle audit for M3.
-- Run with JIT enabled (default). Prints PASS/FAIL and deterministic counts.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")

local maininfo = debug.getinfo(1, "f")
if maininfo and maininfo.func then jitmod.off(maininfo.func) end

local checks, failures = 0, 0
local function check(c, label)
  checks = checks + 1
  if not c then failures = failures + 1; print("FAIL " .. label) end
  return c
end
local function eq(g, w, label)
  return check(g == w, label .. ": got " .. tostring(g) ..
                            " want " .. tostring(w))
end
local function fresh(src) return assert(loadstring(src))() end
local function bc_snap(f)
  local t = {}
  for pc = 0, 255 do
    local ins = ju.funcbc(f, pc)
    if ins == nil then break end
    t[pc + 1] = ins
  end
  return t
end
jitmod.off(check)
jitmod.off(eq)
jitmod.off(fresh)
jitmod.off(bc_snap)

local SRC = [[return function(n)
  local i=0 local s=0
  while i<n do s=s+i i=i+1 end
  return s
end]]

-- 1. Root restriction: hot function entry / zero-trip calls must not create a
-- root trace at BC_FUNCF or any non-BC_LOOP entry on a marked proto.
do
  xi.jit.statsreset()
  local f = fresh(SRC)
  local w = assert(xi.jit.compile(f))
  local st0 = ju.stats()
  local built0 = xi.jit.stats().trace_built
  for _ = 1, 800 do assert(w(0) == 0) end
  eq(ju.stats().compiled, st0.compiled, "no root trace on marked zero-trip calls")
  eq(xi.jit.stats().trace_built, built0, "no XI trace on marked zero-trip calls")
  eq(ju.funcinfo(f).trace, 0, "no trace attached after zero-trip calls")
  eq(xi.jit.stats().trace_aborts, 0, "no abort on blocked zero-trip calls")
end

-- 2. Eligible loop builds one XI-shaped root loop trace.
do
  xi.jit.statsreset()
  local f = fresh(SRC)
  local bc0 = bc_snap(f)
  local m2 = xi.stats()
  local m2n = { compiled=m2.compiled, rejected=m2.rejected,
                fallbacks=m2.fallbacks, executed=m2.executed,
                xi_insns=m2.xi_insns, reused=m2.reused,
                midfallbacks=m2.midfallbacks, deopts=m2.deopts }
  local w = assert(xi.jit.compile(f))
  local jst0 = ju.stats()
  local js0 = xi.jit.stats()
  for _ = 1, 300 do assert(w(5) == 10) end
  local js1 = xi.jit.stats()
  eq(js1.compile_attempts, js0.compile_attempts, "trace audit compile attempts unchanged")
  eq(js1.compile_rejections, js0.compile_rejections, "trace audit compile rejections unchanged")
  eq(js1.trace_built, js0.trace_built + 1, "exactly one XI trace built")
  eq(js1.trace_aborts, js0.trace_aborts, "no XI trace aborts")
  check(ju.stats().compiled >= jst0.compiled + 1, "JIT compiled count increased")
  local m2b = xi.stats()
  eq(m2b.compiled, m2n.compiled, "M3 warmup leaves M2 compiled")
  eq(m2b.rejected, m2n.rejected, "M3 warmup leaves M2 rejected")
  eq(m2b.executed, m2n.executed, "M3 warmup leaves M2 executed")
  eq(m2b.fallbacks, m2n.fallbacks, "M3 warmup leaves M2 fallbacks")
  eq(m2b.xi_insns, m2n.xi_insns, "M3 warmup leaves M2 xi_insns")

  local trace = ju.funcinfo(f).trace
  check(trace > 0, "root trace attached to original function")
  local ti = ju.traceinfo(trace)
  check(type(ti) == "table", "traceinfo available")
  if type(ti) == "table" then
    eq(ti.linktype, "loop", "trace linktype loop")
    eq(ti.link, trace, "trace self-linked")
    check(ti.nins > 0, "trace has instructions")
    check(ti.nexit >= 2, "trace has entry and exit snapshots")

    -- Locate the single bytecode patch site (BC_LOOP -> BC_JLOOP).
    local bc1 = bc_snap(f)
    local changed = {}
    for pc = 1, #bc0 do
      if bc0[pc] ~= bc1[pc] then changed[#changed + 1] = pc - 1 end
    end
    eq(#changed, 1, "exactly one bytecode patch site")
    local loop_pc = changed[1] or -1
    check(loop_pc >= 0, "loop PC located")

    -- Allowed IR ops for a pure numeric-loop XI trace:
    -- comparisons 0..9, NOP 12, LOOP 17, PHI 19, arithmetic 41..45,47,
    -- FPMATH 52 (mod floor), FLOAD 69 (if emitted), SLOAD 71.
    local allowed = {
      [0]=1,[1]=1,[2]=1,[3]=1,[4]=1,[5]=1,[6]=1,[7]=1,[8]=1,[9]=1,
      [12]=1,[17]=1,[19]=1,[41]=1,[42]=1,[43]=1,[44]=1,[45]=1,[47]=1,
      [52]=1,[69]=1,[71]=1
    }
    local nloop, nphi, nsload, ncmp, nbad = 0, 0, 0, 0, 0
    for i = 1, ti.nins do
      local m, ot, op1, op2, prev = ju.traceir(trace, i)
      local op = math.floor(ot / 256)
      local typ = ot % 256
      local base = bit.band(typ, 0x1f)
      if not allowed[op] then
        nbad = nbad + 1
        print("BAD_IR_OP " .. tostring(i) .. " op=" .. tostring(op))
      end
      if op == 17 then nloop = nloop + 1 end
      if op == 19 then nphi = nphi + 1 end
      if op == 71 then
        nsload = nsload + 1
        check(base == 14, "SLOAD numeric type")
      end
      if op >= 41 and op <= 45 or op == 47 then
        check(base == 14, "arithmetic numeric type")
      end
      if op >= 0 and op <= 9 then
        ncmp = ncmp + 1
        check(bit.band(typ, 0x80) ~= 0, "comparison is a guard")
      end
    end
    eq(nbad, 0, "only allowed numeric-loop IR ops")
    eq(nloop, 1, "exactly one IR_LOOP")
    check(nphi >= 2, "loop-carried PHIs present")
    check(nsload >= 2, "numeric SLOADs present")
    check(ncmp >= 1, "comparison guard present")

    local mc, addr, mcloop = ju.tracemc(trace)
    check(type(mc) == "string" and #mc > 0, "non-empty machine code")
    check(type(addr) == "number" and addr ~= 0, "non-zero machine code address")
    check(type(mcloop) == "number" and mcloop > 0, "loop machine code offset")

    local snaps, entry_seen, exit_seen = 0, false, false
    for sn = 0, ti.nexit - 1 do
      local s, pos = ju.tracesnap(trace, sn, true)
      if type(s) == "table" then
        snaps = snaps + 1
        check(type(pos) == "number" and pos >= 0 and pos < #bc0,
              "snapshot PC in bytecode range")
        check(pos ~= loop_pc, "snapshot PC is not patched BC_JLOOP")
        if pos == loop_pc + 1 then entry_seen = true else exit_seen = true end
      end
    end
    check(snaps >= 2, "valid snapshots present")
    check(entry_seen, "loop entry snapshot present")
    check(exit_seen, "exit snapshot present")

    -- Guard exits (zero-trip, coercion, error) must not create side traces or
    -- new XI traces; the root trace remains attached.
    local stx = ju.stats()
    local jsx = xi.jit.stats()
    for _ = 1, 500 do assert(w(0) == 0) end
    eq(ju.stats().compiled, stx.compiled, "zero-trip exits create no side trace")
    eq(xi.jit.stats().trace_built, jsx.trace_built,
       "zero-trip exits build no new XI trace")
    eq(xi.jit.stats().trace_aborts, jsx.trace_aborts,
       "zero-trip exits abort no trace")
    eq(ju.funcinfo(f).trace, trace, "root trace stays attached after exits")

    -- Body operand guard exit: compile a second marked loop with parameter a.
    local src2 = [[return function(n,a)
      local i=0 local s=0
      while i<n do s=s+a i=i+1 end
      return s
    end]]
    local g = fresh(src2)
    local wg = assert(xi.jit.compile(g))
    for _ = 1, 200 do assert(wg(3, 2) == 6) end
    local tg = ju.funcinfo(g).trace
    check(tg > 0, "operand loop root trace built")
    local stg = ju.stats()
    local jsg = xi.jit.stats()
    for _ = 1, 300 do
      local ok, r = pcall(wg, 3, "2")
      check(ok and r == 6, "guard-exit string coercion result")
      local ok2, e2 = pcall(wg, 3, true)
      check(not ok2 and type(e2) == "string", "guard-exit boolean error")
    end
    if ju.stats().compiled ~= stg.compiled then
      local ss = ju.stats()
      print("DBG compiled=" .. tostring(ss.compiled) ..
            " started=" .. tostring(ss.started) ..
            " aborted=" .. tostring(ss.aborted))
      for k, v in pairs(ss.links or {}) do
        print("DBG link " .. tostring(k) .. "=" .. tostring(v))
      end
      for tr = 1, 12 do
        local ti = ju.traceinfo(tr)
        if type(ti) == "table" then
          print("DBG trace " .. tr .. " nins=" .. tostring(ti.nins) ..
                " linktype=" .. tostring(ti.linktype) ..
                " link=" .. tostring(ti.link))
        end
      end
    end
    eq(ju.stats().compiled, stg.compiled,
       "operand guard exits create no side trace")
    eq(xi.jit.stats().trace_built, jsg.trace_built,
       "operand guard exits build no XI trace")
    eq(xi.jit.stats().trace_aborts, jsg.trace_aborts,
       "operand guard exits abort no trace")
    eq(ju.funcinfo(g).trace, tg, "operand root trace remains attached")
  end
end

-- 3. Lifecycle: flush/rebuild, jit.off/on, GC, dump/loadstring, deep stack.
do
  xi.jit.statsreset()
  local f = fresh(SRC)
  local w = assert(xi.jit.compile(f))
  for _ = 1, 200 do assert(w(5) == 10) end
  local t1 = ju.funcinfo(f).trace
  check(t1 > 0, "lifecycle initial trace")
  local built1 = xi.jit.stats().trace_built
  jitmod.flush(f)
  eq(ju.funcinfo(f).trace, 0, "flush detaches trace")
  assert(w(5) == 10)
  for _ = 1, 200 do assert(w(5) == 10) end
  check(ju.funcinfo(f).trace > 0, "flush rebuilds trace")
  check(xi.jit.stats().trace_built > built1, "rebuild increments XI trace_built")
  local t2 = ju.funcinfo(f).trace
  jitmod.off(f)
  eq(ju.funcinfo(f).nojit, true, "jit.off sets nojit")
  eq(ju.funcinfo(f).trace, 0, "jit.off clears trace")
  local built2 = xi.jit.stats().trace_built
  for _ = 1, 150 do assert(w(5) == 10) end
  eq(ju.funcinfo(f).trace, 0, "no trace while jit.off")
  eq(xi.jit.stats().trace_built, built2, "no build while jit.off")
  jitmod.on(f)
  for _ = 1, 200 do assert(w(5) == 10) end
  check(ju.funcinfo(f).trace > 0, "jit.on rebuilds trace")
  collectgarbage("collect"); collectgarbage("collect")
  eq(w(5), 10, "GC wrapper result")
  check(ju.funcinfo(f).trace > 0, "GC retains trace")
  local d = string.dump(f)
  local g = assert(loadstring(d))
  local wg = assert(xi.jit.compile(g))
  for _ = 1, 200 do assert(wg(5) == 10) end
  check(ju.funcinfo(g).trace > 0, "dumped function builds trace")
  eq(string.dump(g), d, "dumped function dump stable")
  local function deep(n, fn, wrap)
    if n <= 0 then return wrap(4) end
    return deep(n - 1, fn, wrap) + 0
  end
  jitmod.off(deep)
  eq(deep(60, f, w), 6, "deep stack wrapper result")
  check(xi.jit.stats().trace_aborts == 0, "no trace aborts during lifecycle")
end

if failures == 0 then
  print("PASS xi_m3_trace_audit checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m3_trace_audit checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
