-- Verifier-only independent trace authenticity / guard / lifecycle audit for
-- LuaJIT v3 XI-SSA M4 (read-only table loads in XI-built loop traces).
-- Run with JIT enabled (default). Prints PASS/FAIL and deterministic checks.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
if not jitmod.status() then
  print("FAIL xi_m4_trace_audit requires JIT enabled")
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

jitmod.off(ck); jitmod.off(expect); jitmod.off(fresh)
jitmod.off(argv); jitmod.off(pk); jitmod.off(fmt); jitmod.off(capture)
jitmod.off(bc_snap); jitmod.off(bc_op); jitmod.off(m2_copy); jitmod.off(m2_eq)

local TSRC = [[return function(t,n)
  local i=0 local s=0
  while i<n do s=s+t.x+t[1]+t[i] i=i+1 end
  return s
end]]
local TBL = { [0]=1, [1]=2, [2]=3, [3]=4, [4]=5, x=10 }

-- 1. Root restrictions: zero-trip calls must not build at function entry or
-- any non-loop root; side roots must be blocked.
do
  xi.jit.statsreset()
  local f = fresh(TSRC)
  local w = assert(xi.jit.compile(f))
  local c0 = ju.stats().compiled
  local s0 = xi.jit.stats()
  for _ = 1, 800 do assert(w(TBL, 0) == 0) end
  expect(ju.stats().compiled, c0, "zero-trip no root trace")
  expect(xi.jit.stats().trace_built, s0.trace_built,
         "zero-trip no XI trace built")
  expect(xi.jit.stats().trace_aborts, s0.trace_aborts,
         "zero-trip no XI abort")
  expect(ju.funcinfo(f).trace, 0, "zero-trip no attached trace")
  -- Non-loop root on marked proto: call with n=1 only 10 times is not hot;
  -- 800 calls with n=0 already covered hot function entry above.
end

-- 2. Genuine XI table trace evidence (typed IR, guards, raw loads, snapshots,
-- mcode, single BC_LOOP->BC_JLOOP patch, no forbidden IR/side traces).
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
  for _ = 1, 260 do assert(w(TBL, 5) == 75) end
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
  ck(trace > 0, "root trace attached to original table function")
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
    local tget_pcs, entry_pc, exit_pc = {}, loop_pc + 1, nil
    for pc = 0, #orig_bc - 1 do
      local op = bc_op(orig_bc[pc + 1])
      if op == 56 or op == 57 or op == 58 then tget_pcs[#tget_pcs + 1] = pc end
      if op == 74 or op == 75 or op == 76 then exit_pc = pc end
    end
    expect(#tget_pcs, 3, "three table source PCs in loop body")

    -- Allowed IR op set for this closed numeric/read-only-table trace.
    local allowed = {}
    for op = 0, 10 do allowed[op] = true end
    allowed[12] = true
    allowed[17] = true
    allowed[19] = true
    for op = 22, 30 do allowed[op] = true end
    for op = 41, 47 do allowed[op] = true end
    allowed[52] = true
    allowed[56] = true; allowed[57] = true; allowed[58] = true
    allowed[66] = true; allowed[67] = true
    allowed[69] = true; allowed[71] = true
    allowed[91] = true

    local nbad, nloop, nphi = 0, 0, 0
    local nsload_num, nsload_tab, nfload_meta, nmeta_eq = 0, 0, 0, 0
    local naref, naload, nhrefk, nhref, nhload, nabc, nconv = 0, 0, 0, 0, 0, 0, 0
    local narith, ncmpguard = 0, 0
    local nstore, nalloc, ncall, nuref, nmmop = 0, 0, 0, 0, 0
    local meta_refs = {}
    local ir = {}
    for i = 1, ti.nins do
      local m, ot, op1, op2, prev = ju.traceir(trace, i)
      local op = math.floor(ot / 256)
      local typ = ot % 256
      local base = bit.band(typ, 0x1f)
      local guard = bit.band(typ, 0x80) ~= 0
      ir[i] = { op = op, ot = ot, typ = typ, base = base,
                guard = guard, op1 = op1, op2 = op2, prev = prev }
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
      if op == 69 and op2 == 5 then nmmop = nmmop + 0 end
    end
    expect(nbad, 0, "only allowed closed table/numeric IR ops")
    expect(nloop, 1, "exactly one IR_LOOP")
    ck(nphi >= 2, "loop-carried PHIs present")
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
    ck(ncmpguard >= 1, "numeric comparison guard present")
    expect(nstore, 0, "no store/allocation-reference ops")
    expect(nalloc, 0, "no allocation ops")
    expect(ncall, 0, "no call ops")
    expect(nuref, 0, "no upvalue/method ops")

    local mc, addr, mcloop = ju.tracemc(trace)
    ck(type(mc) == "string" and #mc > 0, "non-empty machine code")
    ck(type(addr) == "number" and addr ~= 0, "non-zero mcode address")
    ck(type(mcloop) == "number" and mcloop > 0, "non-zero loop mcode offset")

    -- Snapshots: loop entry, every table source PC, exit; never BC_JLOOP.
    local snaps, seen_pos, entry_seen, exit_seen = 0, {}, false, false
    for sn = 0, ti.nexit - 1 do
      local s, pos = ju.tracesnap(trace, sn, true)
      if type(s) == "table" then
        snaps = snaps + 1
        ck(type(pos) == "number" and pos >= 0 and pos < #orig_bc,
           "snapshot PC in bytecode range")
        ck(pos ~= loop_pc, "snapshot PC not patched BC_JLOOP")
        seen_pos[pos] = true
        if pos == entry_pc then entry_seen = true end
        if exit_pc and pos == exit_pc then exit_seen = true end
      end
    end
    ck(snaps >= 5, "enough snapshots for entry/table/exit")
    ck(entry_seen, "loop entry snapshot present")
    for i = 1, #tget_pcs do
      ck(seen_pos[tget_pcs[i]] == true,
         "snapshot at table source PC " .. tget_pcs[i])
    end
    ck(exit_pc ~= nil and exit_seen, "exit snapshot present")

    -- 3. Guard exits: metatable added after build, missing key; exact once.
    local mmc = 0
    local function mm_idx(tt, k) mmc = mmc + 1 return 7 end
    jitmod.off(mm_idx)
    local mt = { __index = mm_idx }
    local t = { [0]=1, [1]=2, [2]=3, [3]=4, [4]=5, x=nil }
    setmetatable(t, mt)
    local oracle = fresh(TSRC); jitmod.off(oracle)
    local want = capture(oracle, argv(t, 5))
    local before = mmc
    local got = capture(w, argv(t, 5))
    expect(got, want, "metatable guard exit differential")
    expect(mmc - before, 5, "metatable __index once per read on exit")
    local built0 = xi.jit.stats().trace_built
    local ab0 = xi.jit.stats().trace_aborts
    local cst0 = ju.stats().compiled
    for _ = 1, 300 do
      ck(capture(w, argv(t, 5)) == want, "metatable exit repeat result")
    end
    expect(xi.jit.stats().trace_built, built0, "metatable exits no XI build")
    expect(xi.jit.stats().trace_aborts, ab0, "metatable exits no XI abort")
    expect(ju.stats().compiled, cst0, "metatable exits no side trace")
    expect(ju.funcinfo(f).trace, trace, "metatable root trace attached")
    local tim = ju.traceinfo(trace)
    ck(type(tim) == "table" and tim.linktype == "loop" and tim.link == trace,
       "metatable root trace stays loop-linked")

    -- 4. Zero-trip exits after build: no side trace, progress.
    local zc = ju.stats().compiled
    for _ = 1, 500 do ck(w(TBL, 0) == 0, "zero-trip exit result") end
    expect(ju.stats().compiled, zc, "zero-trip exits no side trace")
    expect(xi.jit.stats().trace_built, built0, "zero-trip exits no XI build")
    expect(ju.funcinfo(f).trace, trace, "zero-trip root trace attached")
  end
end

-- 5. Shape/value mutation on a traced table: guard exits progress, no side
-- traces, no duplicate effects.
do
  local f = fresh(TSRC)
  local w = assert(xi.jit.compile(f))
  for _ = 1, 220 do assert(w(TBL, 5) == 75) end
  local trace = ju.funcinfo(f).trace
  ck(trace > 0, "morph trace attached")
  local oracle = fresh(TSRC); jitmod.off(oracle)
  local built0 = xi.jit.stats().trace_built
  local ab0 = xi.jit.stats().trace_aborts
  local c0 = ju.stats().compiled
  local cases = {
    { "value_num", { [0]=1,[1]=2,[2]=30,[3]=4,[4]=5,x=10 }, 5 },
    { "value_str_num", { [0]=1,[1]=2,[2]="30",[3]=4,[4]=5,x=10 }, 5 },
    { "value_str_bad", { [0]=1,[1]=2,[2]="bad",[3]=4,[4]=5,x=10 }, 5 },
    { "value_nil", { [0]=1,[1]=2,[2]=nil,[3]=4,[4]=5,x=10 }, 5 },
    { "hash_missing", { [0]=1,[1]=2,[2]=3,[3]=4,[4]=5 }, 5 },
    { "hash_str", { [0]=1,[1]=2,[2]=3,[3]=4,[4]=5,x="2.5" }, 5 },
    { "hash_bool", { [0]=1,[1]=2,[2]=3,[3]=4,[4]=5,x=true }, 5 },
    { "array_grow", { [0]=1,[1]=2,[2]=3,[3]=4,[4]=5,[20]=9,x=10 }, 5 },
    { "empty", {}, 3 }
  }
  local function morph_cases()
    for _, c in ipairs(cases) do
      local want = capture(oracle, argv(c[2], c[3]))
      local got = capture(w, argv(c[2], c[3]))
      expect(got, want, "morph " .. c[1])
      for _ = 1, 80 do
        if capture(w, argv(c[2], c[3])) ~= want then
          ck(false, "morph repeat " .. c[1])
          break
        end
      end
    end
  end
  jitmod.off(morph_cases)
  morph_cases()
  local t3 = { [0]=1,[1]=2,[2]=3,[3]=4,[4]=5,x=10 }
  for k = 1, 60 do t3["key" .. k] = k end
  local want3 = capture(oracle, argv(t3, 5))
  expect(capture(w, argv(t3, 5)), want3, "morph hash rehash")
  expect(xi.jit.stats().trace_built, built0, "morph no XI build")
  expect(xi.jit.stats().trace_aborts, ab0, "morph no XI abort")
  expect(ju.stats().compiled, c0, "morph no side trace")
  expect(ju.funcinfo(f).trace, trace, "morph root trace attached")
end

-- 6. Parameter-key guard exits (nonnumeric runtime key) and header table load
-- trace snapshot/exit, plus line hook resume.
do
  local ksrc = [[return function(t,n,k)
    local i=0 local s=0
    while i<n do s=s+t[k] i=i+1 end
    return s
  end]]
  local kf = fresh(ksrc)
  local kw = assert(xi.jit.compile(kf))
  for _ = 1, 220 do assert(kw({ [2]=3, x=7 }, 4, 2) == 12) end
  local ktrace = ju.funcinfo(kf).trace
  ck(ktrace > 0, "param key trace attached")
  local ko = fresh(ksrc); jitmod.off(ko)
  local built0, ab0, c0 = xi.jit.stats().trace_built,
                          xi.jit.stats().trace_aborts, ju.stats().compiled
  local wantk = capture(ko, argv({ [2]=3, x=7 }, 4, "x"))
  expect(capture(kw, argv({ [2]=3, x=7 }, 4, "x")), wantk,
         "param key string guard exit differential")
  for _ = 1, 200 do
    ck(capture(kw, argv({ [2]=3, x=7 }, 4, "x")) == wantk,
       "param key guard exit repeat")
  end
  expect(xi.jit.stats().trace_built, built0, "param key exits no XI build")
  expect(xi.jit.stats().trace_aborts, ab0, "param key exits no XI abort")
  expect(ju.stats().compiled, c0, "param key exits no side trace")
  expect(ju.funcinfo(kf).trace, ktrace, "param key trace attached after exit")

  local hsrc = [[return function(t,n)
    local i=0 local s=0
    while t.n > i do s=s+i i=i+1 end
    return s,i
  end]]
  local hf = fresh(hsrc)
  local hw = assert(xi.jit.compile(hf))
  for _ = 1, 220 do assert(hw({ n = 5 }, 5) == 10) end
  local htrace = ju.funcinfo(hf).trace
  ck(htrace > 0, "header table trace attached")
  local hti = ju.traceinfo(htrace)
  ck(type(hti) == "table" and hti.linktype == "loop", "header trace loop")
  local ho = fresh(hsrc); jitmod.off(ho)
  local hb0, ha0, hc0 = xi.jit.stats().trace_built,
                        xi.jit.stats().trace_aborts, ju.stats().compiled
  local want_h = capture(ho, argv({ n = "3" }, 5))
  expect(capture(hw, argv({ n = "3" }, 5)), want_h,
         "header table guard exit differential")
  for _ = 1, 200 do
    ck(capture(hw, argv({ n = "3" }, 5)) == want_h,
       "header table guard exit repeat")
  end
  expect(xi.jit.stats().trace_built, hb0, "header exits no XI build")
  expect(xi.jit.stats().trace_aborts, ha0, "header exits no XI abort")
  expect(ju.stats().compiled, hc0, "header exits no side trace")
  expect(ju.funcinfo(hf).trace, htrace, "header trace attached after exit")

  -- Line hooks resume on guard exit with exact metamethod count.
  local lsrc = [[return function(t,n)
    local i=0
    local s=0
    while i<n do
      s=s+t.x
      i=i+1
    end
    return s
  end]]
  local lf = fresh(lsrc)
  local lw = assert(xi.jit.compile(lf))
  for _ = 1, 220 do assert(lw({ x=2 }, 3) == 6) end
  local mmc = 0
  local function lmm(tt, k) mmc = mmc + 1 return 5 end
  jitmod.off(lmm)
  local lt = setmetatable({}, { __index = lmm })
  local lines = 0
  local function hookfn() lines = lines + 1 end
  jitmod.off(hookfn)
  debug.sethook(hookfn, "l")
  local okh, rh = pcall(lw, lt, 3)
  debug.sethook()
  ck(okh and rh == 15, "line hook guard exit result")
  ck(lines > 0, "line hook resumed")
  expect(mmc, 3, "line hook metamethod count exact")
end

-- 7. Lifecycle: flush/off/on, GC, dump/loadstring, deep stack, wide frame.
do
  xi.jit.statsreset()
  local f = fresh(TSRC)
  local w = assert(xi.jit.compile(f))
  for _ = 1, 220 do assert(w(TBL, 5) == 75) end
  local t1 = ju.funcinfo(f).trace
  ck(t1 > 0, "lifecycle initial trace")
  local built1 = xi.jit.stats().trace_built
  local ab1 = xi.jit.stats().trace_aborts
  jitmod.flush(f)
  expect(ju.funcinfo(f).trace, 0, "flush detaches trace")
  ck(w(TBL, 5) == 75, "flush wrapper result")
  for _ = 1, 220 do assert(w(TBL, 5) == 75) end
  local t2 = ju.funcinfo(f).trace
  ck(t2 > 0, "flush rebuilds trace")
  ck(xi.jit.stats().trace_built > built1, "rebuild increments trace_built")
  local ti2 = ju.traceinfo(t2)
  ck(type(ti2) == "table" and ti2.linktype == "loop" and ti2.link == t2,
     "rebuilt trace loop-linked")

  jitmod.off(f)
  expect(ju.funcinfo(f).nojit, true, "jit.off sets nojit")
  expect(ju.funcinfo(f).trace, 0, "jit.off clears trace")
  local built2 = xi.jit.stats().trace_built
  for _ = 1, 150 do assert(w(TBL, 5) == 75) end
  expect(ju.funcinfo(f).trace, 0, "no trace while off")
  expect(xi.jit.stats().trace_built, built2, "no build while off")
  jitmod.on(f)
  for _ = 1, 220 do assert(w(TBL, 5) == 75) end
  ck(ju.funcinfo(f).trace > 0, "jit.on rebuilds trace")

  collectgarbage("collect"); collectgarbage("collect")
  ck(w(TBL, 5) == 75, "GC wrapper result")
  ck(ju.funcinfo(f).trace > 0, "GC retains trace")

  -- Weak-table (has metatable): no trace, exact result, GC safe.
  local weak = setmetatable({ [0]=1,[1]=2,[2]=3,[3]=4,[4]=5,x=10 },
                            { __mode = "v" })
  ck(w(weak, 5) == 75, "weak table result")
  collectgarbage("collect"); collectgarbage("collect")
  ck(w(weak, 5) == 75, "weak table GC result")

  local d = string.dump(f)
  local g = assert(loadstring(d))
  local wg = assert(xi.jit.compile(g))
  for _ = 1, 220 do assert(wg(TBL, 5) == 75) end
  ck(ju.funcinfo(g).trace > 0, "dumped function builds table trace")
  expect(string.dump(g), d, "dumped function dump stable")

  local function deep(n)
    if n <= 0 then return w(TBL, 2) end
    return deep(n - 1) + 0
  end
  jitmod.off(deep)
  expect(deep(70), 27, "deep stack table wrapper result")

  local decl = { "return function(t,n)" }
  for i = 1, 180 do decl[#decl + 1] = "local v" .. i .. "=" .. i end
  decl[#decl + 1] = [[
    local i=0 local s=0
    while i<n do s=s+t.x+t[1]+t[i] i=i+1 end
    return s+v180
  ]]
  decl[#decl + 1] = "end"
  local wsrc = table.concat(decl, "\n")
  local wf = fresh(wsrc)
  local ww, werr = xi.jit.compile(wf)
  ck(ww ~= nil, "wide frame table compile: " .. tostring(werr))
  if ww then
    for _ = 1, 200 do assert(ww(TBL, 5) == 75 + 180) end
    ck(ju.funcinfo(wf).trace > 0, "wide frame table trace built")
    local wo = fresh(wsrc); jitmod.off(wo)
    expect(capture(ww, argv(TBL, 5)), capture(wo, argv(TBL, 5)),
           "wide frame table result differential")
  end
  expect(xi.jit.stats().trace_aborts, ab1,
         "lifecycle plain table paths abort no traces")
end

if failures == 0 then
  print("PASS xi_m4_trace_audit checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m4_trace_audit checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
