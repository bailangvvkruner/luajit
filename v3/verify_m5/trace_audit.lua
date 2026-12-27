-- Verifier-only independent trace authenticity / guard / snapshot / lifecycle
-- audit for LuaJIT v3 XI-SSA M5 (acyclic body branch/PHI/short-circuit loops).
-- Run with JIT enabled (default). Prints PASS/FAIL and deterministic checks.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
if not jitmod.status() then
  print("FAIL xi_m5_trace_audit requires JIT enabled")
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
local function fresh(src) return assert(loadstring(src))() end
local function argv(...) return { n = select("#", ...), ... } end
local function pk(...) return { n = select("#", ...), ... } end
local function fmt(v)
  local t = type(v)
  if t == "number" then
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" end
    if v == -math.huge then return "-inf" end
    if v == 0 and 1 / v < 0 then return "-0" end
    return string.format("%.17g", v)
  elseif t == "string" then return string.format("%q", v)
  elseif t == "table" then return "<table>"
  elseif t == "function" then return "<function>"
  end
  return tostring(v)
end
local function capture(fn, args)
  local r = pk(pcall(fn, unpack(args, 1, args.n)))
  local o = {}
  for i = 1, r.n do o[i] = fmt(r[i]) end
  return table.concat(o, "|")
end
local function bc_snap(fn)
  local t = {}
  for pc = 0, 511 do
    local ins = ju.funcbc(fn, pc)
    if ins == nil then break end
    t[pc + 1] = ins
  end
  return t
end
local function bc_op(ins) return bit.band(ins, 0xff) end
local function m2_copy()
  local s = xi.stats()
  return { compiled=s.compiled, rejected=s.rejected, fallbacks=s.fallbacks,
           executed=s.executed, xi_insns=s.xi_insns, reused=s.reused,
           midfallbacks=s.midfallbacks, deopts=s.deopts }
end
local function m2_eq(a, b)
  for k, v in pairs(a) do if b[k] ~= v then return false, k end end
  return true
end
local function allowed_ir()
  local allowed = {}
  for op = 0, 10 do allowed[op] = true end  -- cmp/equality/ABC
  allowed[12] = true                         -- NOP
  allowed[17] = true                         -- LOOP
  allowed[19] = true                         -- PHI
  for op = 22, 30 do allowed[op] = true end  -- constants
  for op = 41, 47 do allowed[op] = true end  -- arithmetic incl NEG
  allowed[52] = true                         -- FPMATH
  allowed[56] = true; allowed[57] = true; allowed[58] = true
  allowed[66] = true; allowed[67] = true     -- ALOAD/HLOAD
  allowed[69] = true                         -- FLOAD
  allowed[71] = true                         -- SLOAD
  allowed[91] = true                         -- CONV
  return allowed
end

jitmod.off(ck); jitmod.off(expect); jitmod.off(fresh)
jitmod.off(argv); jitmod.off(pk); jitmod.off(fmt); jitmod.off(capture)
jitmod.off(bc_snap); jitmod.off(bc_op); jitmod.off(m2_copy); jitmod.off(m2_eq)
jitmod.off(allowed_ir)

local TSRC = [[return function(t,n,a)
  local i=0 local s=0
  while i<n do
    if a>0 then s=s+t.a+t[i]+t[1] else s=s+t.b+t[1] end
    i=i+1
  end
  return s,i
end]]
local TBL = { a=2, b=3,
              [0]=1, [1]=2, [2]=3, [3]=4, [4]=5, [5]=6 }

-- 1. Root restrictions: zero-trip calls must not build non-loop roots/side
-- roots at function entry; no abort/build for zero-trip.
do
  xi.jit.statsreset()
  local f = fresh(TSRC)
  local w = assert(xi.jit.compile(f))
  local c0 = ju.stats().compiled
  local s0 = xi.jit.stats()
  for _ = 1, 800 do assert(capture(w, argv(TBL, 0, 1)) == "true|0|0") end
  expect(ju.stats().compiled, c0, "zero-trip no root trace")
  expect(xi.jit.stats().trace_built, s0.trace_built,
         "zero-trip no XI trace built")
  expect(xi.jit.stats().trace_aborts, s0.trace_aborts,
         "zero-trip no XI abort")
  expect(ju.funcinfo(f).trace, 0, "zero-trip no attached trace")
end

-- 2. Genuine XI branch/PHI trace evidence: typed IR, guards, raw table loads,
-- entry/table/exit snapshots, mcode, single BC_LOOP->BC_JLOOP patch, no
-- forbidden IR or side traces.
do
  xi.statsreset()
  xi.jit.statsreset()
  local f = fresh(TSRC)
  local orig_bc = bc_snap(f)
  local orig_dump = string.dump(f)
  local m2_0 = m2_copy()
  local w = assert(xi.jit.compile(f))
  local js0 = xi.jit.stats()
  local c0 = ju.stats().compiled
  for _ = 1, 260 do assert(capture(w, argv(TBL, 5, 1)) == "true|35|5") end
  local js1 = xi.jit.stats()
  expect(js1.compile_attempts, js0.compile_attempts, "trace attempts stable")
  expect(js1.compile_rejections, js0.compile_rejections,
         "trace rejections stable")
  expect(js1.trace_built, js0.trace_built + 1, "exactly one XI trace built")
  expect(js1.trace_aborts, js0.trace_aborts, "no XI trace aborts")
  ck(ju.stats().compiled >= c0 + 1, "JIT compiled count increased")
  local m2ok, m2why = m2_eq(m2_copy(), m2_0)
  ck(m2ok, "trace warmup leaves M2 stats unchanged" ..
           (m2why and (" (" .. m2why .. ")") or ""))
  expect(string.dump(f), orig_dump, "string.dump stable after trace build")

  local trace = ju.funcinfo(f).trace
  ck(trace > 0, "root trace attached to branch table function")
  local ti = ju.traceinfo(trace)
  ck(type(ti) == "table", "traceinfo available")
  if type(ti) == "table" then
    expect(ti.linktype, "loop", "root linktype loop")
    expect(ti.link, trace, "root trace self-linked")
    ck(ti.nins > 0, "trace has IR instructions")
    ck(ti.nexit >= 2, "trace has snapshots")

    local cur_bc = bc_snap(f)
    local changed = {}
    for pc = 1, #orig_bc do
      if cur_bc[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc - 1 end
    end
    expect(#changed, 1, "exactly one bytecode patch site")
    local loop_pc = changed[1] ~= nil and changed[1] or -1
    ck(loop_pc >= 0, "patched loop PC located")
    if loop_pc >= 0 then
      expect(bc_op(orig_bc[loop_pc + 1]), 85, "patch old op is BC_LOOP")
      expect(bc_op(cur_bc[loop_pc + 1]), 87, "patch new op is BC_JLOOP")
    end
    local table_pcs, entry_pc, ret_pc = {}, loop_pc + 1, nil
    for pc = 0, #orig_bc - 1 do
      local op = bc_op(orig_bc[pc + 1])
      if op == 56 or op == 57 or op == 58 then
        table_pcs[#table_pcs + 1] = pc
      end
      if op == 73 or op == 74 or op == 75 or op == 76 then ret_pc = pc end
    end
    local ret_start = ret_pc
    while ret_start and ret_start > 0 do
      local rop = bc_op(orig_bc[ret_start])
      if rop == 18 or rop == 44 then ret_start = ret_start - 1
      else break end
    end
    expect(#table_pcs, 5, "five table source PCs in branch function")

    local allowed = allowed_ir()
    local nbad, nloop, nphi = 0, 0, 0
    local nsload_num, nsload_tab, nfload_meta, nmeta_eq = 0, 0, 0, 0
    local naref, naload, nhrefk, nhref, nhload, nabc, nconv = 0, 0, 0, 0, 0, 0, 0
    local narith, ncmpguard = 0, 0
    local nstore, nalloc, ncall, nuref = 0, 0, 0, 0
    local meta_refs = {}
    for i = 1, ti.nins do
      local m, ot, op1, op2, prev = ju.traceir(trace, i)
      local op = math.floor(ot / 256)
      local typ = ot % 256
      local base = bit.band(typ, 0x1f)
      local guard = bit.band(typ, 0x80) ~= 0
      if not allowed[op] then
        nbad = nbad + 1
        print("BAD_IR_OP " .. tostring(i) .. " op=" .. tostring(op))
      end
      if op == 17 then nloop = nloop + 1 end
      if op == 19 then nphi = nphi + 1 end
      if op == 71 then
        ck(guard, "SLOAD has typecheck guard at IR " .. i)
        if base == 14 then nsload_num = nsload_num + 1 end
        if base == 11 then nsload_tab = nsload_tab + 1 end
      end
      if op == 69 and op2 == 5 then
        nfload_meta = nfload_meta + 1
        meta_refs[i] = true
        expect(base, 11, "FLOAD TAB_META typed TAB")
      end
      if op == 8 and guard and base == 11 then
        if meta_refs[op1] or meta_refs[op2] then nmeta_eq = nmeta_eq + 1 end
      end
      if op == 56 then naref = naref + 1 end
      if op == 66 then
        naload = naload + 1
        ck(guard, "ALOAD guarded at IR " .. i)
        ck(base == 14 or base == 19, "ALOAD numeric/result type at IR " .. i)
      end
      if op == 57 then nhrefk = nhrefk + 1 end
      if op == 58 then nhref = nhref + 1 end
      if op == 67 then
        nhload = nhload + 1
        ck(guard, "HLOAD guarded at IR " .. i)
        ck(base == 14 or base == 19, "HLOAD numeric/result type at IR " .. i)
      end
      if op == 10 then
        nabc = nabc + 1
        ck(guard, "ABC is a guard at IR " .. i)
      end
      if op == 91 then nconv = nconv + 1 end
      if op >= 41 and op <= 47 then narith = narith + 1 end
      if op >= 0 and op <= 9 and guard then ncmpguard = ncmpguard + 1 end
      if (op >= 74 and op <= 78) or op == 59 or op == 81 or op == 82 then
        nstore = nstore + 1
      end
      if op >= 79 and op <= 84 then nalloc = nalloc + 1 end
      if op >= 95 and op <= 100 then ncall = ncall + 1 end
      if op == 60 or op == 61 or op == 68 then nuref = nuref + 1 end
    end
    expect(nbad, 0, "only allowed branch/table/numeric IR ops")
    expect(nloop, 1, "exactly one IR_LOOP")
    ck(nphi >= 2, "loop-carried PHIs present")
    ck(ncmpguard >= 2, "header+branch comparison guards present")
    ck(nsload_num >= 2, "typed numeric SLOADs present")
    ck(nsload_tab >= 1, "typed TAB SLOAD present")
    ck(nfload_meta >= 1, "FLOAD TAB_META metatable guard present")
    ck(nmeta_eq >= 1, "EQ null metatable guard present")
    ck(naref >= 1 and naload >= 1, "raw array AREF/ALOAD present")
    ck((nhrefk >= 1 or nhref >= 1) and nhload >= 1,
       "raw hash HREFK/HREF/HLOAD present")
    ck(nabc >= 1, "ABC bounds guard present")
    ck(nconv >= 1, "numeric index conversion guard present")
    ck(narith >= 1, "numeric arithmetic present")
    expect(nstore, 0, "no store/allocation-reference ops")
    expect(nalloc, 0, "no allocation ops")
    expect(ncall, 0, "no call ops")
    expect(nuref, 0, "no upvalue/method ops")

    local mc, addr, mcloop = ju.tracemc(trace)
    ck(type(mc) == "string" and #mc > 0, "non-empty machine code")
    ck(type(addr) == "number" and addr ~= 0, "non-zero mcode address")
    ck(type(mcloop) == "number" and mcloop > 0, "non-zero loop mcode offset")

    local snaps, seen_pos, entry_seen, exit_seen = 0, {}, false, false
    local table_seen = 0
    for sn = 0, ti.nexit - 1 do
      local s, pos = ju.tracesnap(trace, sn, true)
      if type(s) == "table" then
        snaps = snaps + 1
        ck(type(pos) == "number" and pos >= 0 and pos < #orig_bc,
           "snapshot PC in bytecode range")
        ck(pos ~= loop_pc, "snapshot PC not patched BC_JLOOP")
        seen_pos[pos] = true
        if pos == entry_pc then entry_seen = true end
        if ret_pc and pos >= ret_start and pos <= ret_pc then
          exit_seen = true
        end
      end
    end
    ck(snaps >= 5, "enough snapshots for entry/table/branch/exit")
    ck(entry_seen, "loop entry snapshot present")
    for i = 1, #table_pcs do
      if seen_pos[table_pcs[i]] then table_seen = table_seen + 1 end
    end
    ck(table_seen >= 3, "snapshots at table source PCs on traced arm")
    ck(ret_pc ~= nil and exit_seen, "exit/return snapshot present")

    -- 3. Branch guard exits: opposite arm, metatable, missing key, repeated
    -- progress, no side traces/rebuilds, root stays attached.
    local okrep = true
    local telse = { a=2, b=3, [1]=2 }
    local want_else = capture(fresh(TSRC), argv(telse, 4, -1))
    for _ = 1, 300 do
      if capture(w, argv(telse, 4, -1)) ~= want_else then
        okrep = false break
      end
    end
    ck(okrep, "branch guard exit repeated progress")
    local built0 = xi.jit.stats().trace_built
    local ab0 = xi.jit.stats().trace_aborts
    local cst0 = ju.stats().compiled
    expect(xi.jit.stats().trace_built, built0, "branch exits no XI build")
    expect(xi.jit.stats().trace_aborts, ab0, "branch exits no XI abort")
    expect(ju.stats().compiled, cst0, "branch exits no side trace")
    expect(ju.funcinfo(f).trace, trace, "branch root trace stays attached")
    local tim = ju.traceinfo(trace)
    ck(type(tim) == "table" and tim.linktype == "loop" and tim.link == trace,
       "branch root trace stays loop-linked")

    local mmc = 0
    local function mm_idx(tt, k) mmc = mmc + 1 return 7 end
    jitmod.off(mm_idx)
    local mt = { __index = mm_idx }
    local t = { a=2, b=3,
                [0]=1, [1]=2, [2]=3, [3]=4, [4]=5, [5]=6 }
    setmetatable(t, mt)
    local oracle = fresh(TSRC); jitmod.off(oracle)
    local before = mmc
    expect(capture(w, argv(t, 5, 1)), capture(oracle, argv(t, 5, 1)),
           "metatable guard exit differential")
    expect(mmc - before, 0, "metatable present raw keys no __index")
    t.a = nil
    local want_miss = capture(oracle, argv(t, 4, 1))
    mmc = 0
    local got_miss = capture(w, argv(t, 4, 1))
    expect(got_miss, want_miss, "metatable missing field exit differential")
    expect(mmc, 4, "metatable missing field __index once per read")
    mmc = 0
    for _ = 1, 250 do
      ck(capture(w, argv(t, 4, 1)) == want_miss, "metatable exit repeat result")
    end
    expect(mmc, 250 * 4, "metatable repeated exits __index exact")
    expect(xi.jit.stats().trace_built, built0, "metatable exits no XI build")
    expect(xi.jit.stats().trace_aborts, ab0, "metatable exits no XI abort")
    expect(ju.stats().compiled, cst0, "metatable exits no side trace")
    expect(ju.funcinfo(f).trace, trace, "metatable root trace attached")

    -- Zero-trip exits after build.
    local zc = ju.stats().compiled
    for _ = 1, 500 do ck(w(TBL, 0, 1) == 0, "zero-trip exit result") end
    expect(ju.stats().compiled, zc, "zero-trip exits no side trace")
    expect(xi.jit.stats().trace_built, built0, "zero-trip exits no XI build")
    expect(ju.funcinfo(f).trace, trace, "zero-trip root trace attached")

    -- Line hooks resume after branch guard exit.
    local lines = 0
    local function hookfn() lines = lines + 1 end
    jitmod.off(hookfn)
    debug.sethook(hookfn, "l")
    local okh, rh = pcall(w, { a=2, b=3, [1]=2 }, 3, -1)
    debug.sethook()
    ck(okh and rh == 15, "line hook branch guard exit result")
    ck(lines > 0, "line hook resumes after branch guard exit")
  end
end

-- 4. Other-path trace (else arm) genuine table/PHI evidence.
do
  local f = fresh(TSRC)
  local w = assert(xi.jit.compile(f))
  for _ = 1, 220 do assert(capture(w, argv({ a=2, b=3, [1]=2 }, 4, -1)) == "true|20|4") end
  local trace = ju.funcinfo(f).trace
  ck(trace > 0, "else-arm trace attached")
  local ti = ju.traceinfo(trace)
  ck(type(ti) == "table" and ti.linktype == "loop" and ti.link == trace,
     "else-arm trace loop-linked")
  if type(ti) == "table" then
    local allowed = allowed_ir()
    local nbad = 0
    for i = 1, ti.nins do
      local m, ot = ju.traceir(trace, i)
      local op = math.floor(ot / 256)
      if not allowed[op] then nbad = nbad + 1 end
    end
    expect(nbad, 0, "else-arm trace only allowed IR ops")
    local mc, addr, mcloop = ju.tracemc(trace)
    ck(type(mc) == "string" and #mc > 0, "else-arm non-empty mcode")
    ck(type(addr) == "number" and addr ~= 0, "else-arm mcode address")
    ck(type(mcloop) == "number" and mcloop > 0, "else-arm loop mcode offset")
  end
end

-- 5. Boolean PHI / short-circuit header/body genuine trace evidence.
do
  local BSRC = [[return function(t,n,a)
    local i=0 local s=0 local b=true
    while i<n do
      if a > 0 then b=true else b=false end
      if b then s=s+t.x else s=s-1 end
      i=i+1
    end
    return s,b,i
  end]]
  local f = fresh(BSRC)
  local w = assert(xi.jit.compile(f))
  for _ = 1, 220 do
    assert(capture(w, argv({ x=2 }, 4, 1)) == "true|8|true|4")
  end
  local trace = ju.funcinfo(f).trace
  ck(trace > 0, "boolean PHI trace attached")
  local ti = ju.traceinfo(trace)
  ck(type(ti) == "table" and ti.linktype == "loop" and ti.link == trace,
     "boolean PHI trace loop-linked")
  if type(ti) == "table" then
    local allowed = allowed_ir()
    local nbad, nloop = 0, 0
    for i = 1, ti.nins do
      local m, ot = ju.traceir(trace, i)
      local op = math.floor(ot / 256)
      if not allowed[op] then nbad = nbad + 1 end
      if op == 17 then nloop = nloop + 1 end
    end
    expect(nbad, 0, "boolean PHI trace only allowed IR ops")
    expect(nloop, 1, "boolean PHI trace one IR_LOOP")
  end

  local HSRC = [[return function(n,lim)
    local i=0 local s=0
    while i<n and lim>i do s=s+i i=i+1 end
    return s,i
  end]]
  local hf = fresh(HSRC)
  local hw = assert(xi.jit.compile(hf))
  for _ = 1, 220 do assert(capture(hw, argv(6, 10)) == "true|15|6") end
  local htrace = ju.funcinfo(hf).trace
  ck(htrace > 0, "short-circuit header trace attached")
  local hti = ju.traceinfo(htrace)
  ck(type(hti) == "table" and hti.linktype == "loop" and hti.link == htrace,
     "short-circuit header trace loop-linked")
  if type(hti) == "table" then
    local mc, addr, mcloop = ju.tracemc(htrace)
    ck(type(mc) == "string" and #mc > 0, "header trace non-empty mcode")
    ck(type(addr) == "number" and addr ~= 0, "header trace mcode address")
    ck(type(mcloop) == "number" and mcloop > 0, "header trace loop offset")
  end
end

-- 6. Shape/value mutation on a traced branch table: guard exits progress,
-- no side traces, no duplicate effects.
do
  local f = fresh(TSRC)
  local w = assert(xi.jit.compile(f))
  for _ = 1, 220 do assert(capture(w, argv(TBL, 5, 1)) == "true|35|5") end
  local trace = ju.funcinfo(f).trace
  ck(trace > 0, "morph trace attached")
  local oracle = fresh(TSRC); jitmod.off(oracle)
  local built0 = xi.jit.stats().trace_built
  local ab0 = xi.jit.stats().trace_aborts
  local c0 = ju.stats().compiled
  local function mt(over)
    local t = { a=2, b=3, [0]=1, [1]=2, [2]=3, [3]=4, [4]=5 }
    if over then for k, v in pairs(over) do t[k] = v end end
    return t
  end
  jitmod.off(mt)
  local cases = {
    { "branch_else", mt(), 5, -1 },
    { "value_num", mt({ a=30 }), 5, 1 },
    { "value_str_num", mt({ a="30" }), 5, 1 },
    { "value_str_bad", mt({ a="bad" }), 5, 1 },
    { "value_nil", mt(), 5, 1 },
    { "value_bool", mt({ a=true }), 5, 1 },
    { "scalar_nan", mt(), 5, 0 / 0 },
    { "scalar_str_bad", mt(), 5, "bad" },
    { "zero_trip", TBL, 0, 1 },
    { "empty", {}, 3, 1 }
  }
  cases[5][2].a = nil
  local function morph_cases()
    for _, c in ipairs(cases) do
      local want = capture(oracle, argv(c[2], c[3], c[4]))
      expect(capture(w, argv(c[2], c[3], c[4])), want, "morph " .. c[1])
      for _ = 1, 80 do
        if capture(w, argv(c[2], c[3], c[4])) ~= want then
          ck(false, "morph repeat " .. c[1])
          break
        end
      end
    end
  end
  jitmod.off(morph_cases)
  morph_cases()
  local t3 = { a=2, b=3,
               [0]=1, [1]=2, [2]=3, [3]=4, [4]=5, [5]=6 }
  for k = 1, 60 do t3["key" .. k] = k end
  expect(capture(w, argv(t3, 5, 1)), capture(oracle, argv(t3, 5, 1)),
         "morph hash rehash")
  expect(xi.jit.stats().trace_built, built0, "morph no XI build")
  expect(xi.jit.stats().trace_aborts, ab0, "morph no XI abort")
  expect(ju.stats().compiled, c0, "morph no side trace")
  expect(ju.funcinfo(f).trace, trace, "morph root trace attached")
end

-- 7. Lifecycle: flush/off/on, GC, dump/loadstring, deep stack, wide frame.
do
  xi.jit.statsreset()
  local f = fresh(TSRC)
  local w = assert(xi.jit.compile(f))
  for _ = 1, 220 do assert(capture(w, argv(TBL, 5, 1)) == "true|35|5") end
  local t1 = ju.funcinfo(f).trace
  ck(t1 > 0, "lifecycle initial branch trace")
  local built1 = xi.jit.stats().trace_built
  local ab1 = xi.jit.stats().trace_aborts
  jitmod.flush(f)
  expect(ju.funcinfo(f).trace, 0, "flush detaches branch trace")
  ck(capture(w, argv(TBL, 5, 1)) == "true|35|5", "flush wrapper result")
  for _ = 1, 220 do assert(capture(w, argv(TBL, 5, 1)) == "true|35|5") end
  local t2 = ju.funcinfo(f).trace
  ck(t2 > 0, "flush rebuilds branch trace")
  ck(xi.jit.stats().trace_built > built1, "rebuild increments trace_built")
  local ti2 = ju.traceinfo(t2)
  ck(type(ti2) == "table" and ti2.linktype == "loop" and ti2.link == t2,
     "rebuilt branch trace loop-linked")

  jitmod.off(f)
  expect(ju.funcinfo(f).nojit, true, "jit.off sets nojit")
  expect(ju.funcinfo(f).trace, 0, "jit.off clears trace")
  local built2 = xi.jit.stats().trace_built
  for _ = 1, 150 do assert(capture(w, argv(TBL, 5, 1)) == "true|35|5") end
  expect(ju.funcinfo(f).trace, 0, "no trace while off")
  expect(xi.jit.stats().trace_built, built2, "no build while off")
  jitmod.on(f)
  for _ = 1, 220 do assert(capture(w, argv(TBL, 5, 1)) == "true|35|5") end
  ck(ju.funcinfo(f).trace > 0, "jit.on rebuilds branch trace")

  collectgarbage("collect"); collectgarbage("collect")
  ck(capture(w, argv(TBL, 5, 1)) == "true|35|5", "GC wrapper result")
  ck(ju.funcinfo(f).trace > 0, "GC retains branch trace")

  local weak = setmetatable({ a=2, b=3,
                [0]=1, [1]=2, [2]=3, [3]=4, [4]=5, [5]=6 }, { __mode = "v" })
  ck(capture(w, argv(weak, 5, 1)) == "true|35|5", "weak branch table result")
  collectgarbage("collect"); collectgarbage("collect")
  ck(capture(w, argv(weak, 5, 1)) == "true|35|5", "weak branch table GC result")

  local d = string.dump(f)
  local g = assert(loadstring(d))
  local wg = assert(xi.jit.compile(g))
  for _ = 1, 220 do assert(capture(wg, argv(TBL, 5, 1)) == "true|35|5") end
  ck(ju.funcinfo(g).trace > 0, "dumped function builds branch trace")
  expect(string.dump(g), d, "dumped function dump stable")

  local function deep(n)
    if n <= 0 then return w(TBL, 2, 1) end
    return deep(n - 1) + 0
  end
  jitmod.off(deep)
  expect(deep(70), 11, "deep stack branch wrapper result")

  local decl = { "return function(t,n,a)" }
  for i = 1, 180 do decl[#decl + 1] = "local v" .. i .. "=" .. i end
  decl[#decl + 1] = [[
    local i=0 local s=0
    while i<n do
      if a>0 then s=s+t.a+t[i]+t[1] else s=s+t.b+t[1] end
      i=i+1
    end
    return s+v180,i
  ]]
  decl[#decl + 1] = "end"
  local wsrc = table.concat(decl, "\n")
  local wf = fresh(wsrc)
  local ww, werr = xi.jit.compile(wf)
  ck(ww ~= nil, "wide frame branch compile: " .. tostring(werr))
  if ww then
    for _ = 1, 200 do assert(capture(ww, argv(TBL, 5, 1)) == "true|215|5") end
    ck(ju.funcinfo(wf).trace > 0, "wide frame branch trace built")
    local wo = fresh(wsrc); jitmod.off(wo)
    expect(capture(ww, argv(TBL, 5, 1)), capture(wo, argv(TBL, 5, 1)),
           "wide frame branch result differential")
  end
  expect(xi.jit.stats().trace_aborts, ab1,
         "lifecycle plain branch paths abort no traces")
end

if failures == 0 then
  print("PASS xi_m5_trace_audit checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m5_trace_audit checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
