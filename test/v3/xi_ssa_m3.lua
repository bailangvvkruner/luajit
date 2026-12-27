-- LuaJIT v3 XI-SSA M3: v4 metadata/verifier, opt-in JIT API, XI-built
-- numeric-loop trace evidence, guard/deopt differential, lifecycle and -joff.
-- Pure Lua 5.1/LuaJIT syntax. Deterministic stdout (PASS/FAIL only).

local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")
local unpack_fn = unpack or table.unpack

local maininfo = debug.getinfo(1, "f")
local mainfn = maininfo and maininfo.func
if mainfn then jitmod.off(mainfn) end
local jit_on = jitmod.status()

local checks, failures = 0, 0
local MAX_FAIL_PRINT = 60
local printed = 0

local function check(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    if printed < MAX_FAIL_PRINT then
      printed = printed + 1
      print("FAIL " .. tostring(label))
    end
  end
  return cond
end

local function eq(got, want, label)
  return check(got == want, label .. " (got " .. tostring(got) ..
                            ", want " .. tostring(want) .. ")")
end

local function fresh(src)
  return assert(loadstring(src))()
end

local function A(...)
  return { n = select("#", ...), ... }
end

local function pack(...)
  return { n = select("#", ...), ... }
end

local function fmt(v)
  local tv = type(v)
  if tv == "number" then
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" end
    if v == -math.huge then return "-inf" end
    if v == 0 and 1 / v < 0 then return "-0" end
    return string.format("%.17g", v)
  elseif tv == "string" then
    return string.format("%q", v)
  elseif tv == "nil" or tv == "boolean" then
    return tostring(v)
  elseif tv == "table" then
    return "<table>"
  elseif tv == "function" then
    return "<function>"
  end
  return "<" .. tv .. ">"
end

local function capture(f, args)
  args = args or A()
  local p = pack(pcall(f, unpack_fn(args, 1, args.n)))
  local out = {}
  for i = 1, p.n do out[i] = fmt(p[i]) end
  return table.concat(out, "|")
end

local function same_result(label, a, b, args)
  local ca, cb = capture(a, args), capture(b, args)
  check(ca == cb, label .. ": " .. ca .. " vs " .. cb)
  return ca
end

local function jitstats_shape(label)
  local s = xi.jit.stats()
  check(type(s) == "table", label .. ": stats table")
  local keys = { "compile_attempts", "compile_rejections",
                 "trace_built", "trace_aborts" }
  for _, k in ipairs(keys) do
    local v = s[k]
    check(type(v) == "number" and v >= 0 and v == math.floor(v),
          label .. ": stats field " .. k)
  end
  return s
end

local function m2stats_copy()
  local s = xi.stats()
  return {
    compiled = s.compiled, rejected = s.rejected, fallbacks = s.fallbacks,
    executed = s.executed, xi_insns = s.xi_insns, reused = s.reused,
    midfallbacks = s.midfallbacks, deopts = s.deopts
  }
end

local function m2stats_equal(a, b)
  for k, v in pairs(a) do
    if b[k] ~= v then return false, k end
  end
  return true
end

local function bc_snapshot(f)
  local t = {}
  for pc = 0, 255 do
    local ins = ju.funcbc(f, pc)
    if ins == nil then break end
    t[pc + 1] = ins
  end
  return t
end

local function bc_equal(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

-- Keep test-driver helpers (loops/hot-call prototypes) out of global JIT
-- stats so trace assertions only observe target prototypes.
jitmod.off(check)
jitmod.off(eq)
jitmod.off(fresh)
jitmod.off(A)
jitmod.off(pack)
jitmod.off(fmt)
jitmod.off(capture)
jitmod.off(same_result)
jitmod.off(jitstats_shape)
jitmod.off(m2stats_copy)
jitmod.off(m2stats_equal)
jitmod.off(bc_snapshot)
jitmod.off(bc_equal)

-- ---------------------------------------------------------------------------
-- API, selftest and v4 metadata basics
-- ---------------------------------------------------------------------------
do
  eq(type(xi.jit), "table", "xi.jit table")
  eq(type(xi.jit.compile), "function", "xi.jit.compile")
  eq(type(xi.jit.stats), "function", "xi.jit.stats")
  eq(type(xi.jit.statsreset), "function", "xi.jit.statsreset")
  check(jitmod.xi == xi, "jit.xi module identity")
  check(jitmod.xi.jit == xi.jit, "jit.xi.jit table identity")
  eq(type(jitmod.xi.jit.compile), "function", "jit.xi.jit.compile")
  check(xi._verify_selftest() == true, "v4 verifier selftest")
  jitstats_shape("initial")
end

local GOOD_LOOP = [[return function(n)
  local i = 0
  local s = 0
  while i < n do
    s = s + i
    i = i + 1
  end
  return s
end]]

local GOOD_OPERAND = [[return function(n, a)
  local i = 0
  local s = 0
  while i < n do
    s = s + a
    i = i + 1
  end
  return s
end]]

-- ---------------------------------------------------------------------------
-- Eligibility, rejection, M2 isolation and bytecode/sidecar safety
-- ---------------------------------------------------------------------------
do
  xi.statsreset()
  xi.jit.statsreset()
  local f = fresh(GOOD_LOOP)
  local orig_bc = bc_snapshot(f)
  local orig_dump = string.dump(f)
  local m2before = m2stats_copy()
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, "eligible numeric loop accepted")
  check(bc_equal(bc_snapshot(f), orig_bc), "compile leaves bytecode untouched")
  check(string.dump(f) == orig_dump, "compile leaves dump untouched")
  local same, why = m2stats_equal(m2stats_copy(), m2before)
  check(same, "compile leaves M2 stats untouched" ..
               (why and (" (" .. why .. ")") or ""))
  local js = jitstats_shape("eligible compile")
  eq(js.compile_attempts, 1, "eligible compile attempts")
  eq(js.compile_rejections, 0, "eligible compile rejections")
  eq(js.trace_built, 0, "eligible compile trace_built before warmup")
  eq(js.trace_aborts, 0, "eligible compile trace_aborts")
  if w then
    eq(w(5), 10, "eligible wrapper result")
    eq(f(5), 10, "original result")
  end
  -- M2 wrapper and JIT wrapper share the same verified v4 sidecar.
  local mw = assert(xi.compile(f))
  eq(mw(5), 10, "M2 wrapper after JIT eligibility")
  local f2 = fresh(GOOD_LOOP)
  local mw2 = assert(xi.compile(f2))
  eq(mw2(5), 10, "M2 wrapper before JIT compile")
  local w2, err2 = xi.jit.compile(f2)
  check(w2 ~= nil and err2 == nil, "JIT compile reusing M2 sidecar")
  if w2 then eq(w2(5), 10, "reused-sidecar JIT wrapper result") end
end

do
  -- Non-function and C-function rejections.
  local js0 = xi.jit.stats()
  local w1, e1 = xi.jit.compile(42)
  check(w1 == nil and e1 == "expected a Lua function",
        "non-function rejection message")
  local w2, e2 = xi.jit.compile(print)
  check(w2 == nil and e2 == "expected a Lua function",
        "C-function rejection message")
  local w3, e3 = xi.jit.compile()
  check(w3 == nil and e3 == "expected a Lua function",
        "missing-arg rejection message")
  local js1 = xi.jit.stats()
  eq(js1.compile_attempts, js0.compile_attempts + 3,
     "non-function attempts counted")
  eq(js1.compile_rejections, js0.compile_rejections + 3,
     "non-function rejections counted")
end

do
  local rejects = {
    { "table",
      [[return function(n) local t={} local i=0 local s=0
        while i<n do s=s+t[i] i=i+1 end return s end]], nil },
    { "string",
      [[return function(n) local i=0 local s=0
        while i<n do s=s.."x" i=i+1 end return s end]], nil },
    { "upvalue",
      [[local u=1
        return function(n) local i=0 local s=0
        while i<n do s=s+u i=i+1 end return s end]],
      "XI IR is not eligible for M4 numeric/table loop JIT" },
    { "call",
      [[local function id(x) return x end
        return function(n) local i=0 local s=0
        while i<n do s=s+id(i) i=i+1 end return s end]], nil },
    { "alloc",
      [[return function(n) local i=0
        while i<n do local t={} i=i+1 end return i end]],
      "XI IR is not eligible for M4 numeric/table loop JIT" },
    { "not",
      [[return function(n) local i=0 local b=false
        while i<n do b=not b i=i+1 end return b end]],
      "XI IR is not eligible for M4 numeric/table loop JIT" },
    { "boolean_phi",
      [[return function(n) local i=0 local b=true
        while i<n do b=(i==0) i=i+1 end return b end]],
      "XI IR is not eligible for M4 numeric/table loop JIT" },
    { "branch_body",
      [[return function(n) local i=0 local s=0
        while i<n do if i==1 then s=s+1 end i=i+1 end return s end]],
      "XI IR is not eligible for M4 numeric/table loop JIT" },
    { "nested_loop",
      [[return function(n) local i=0 local s=0
        while i<n do local j=0
          while j<2 do s=s+j j=j+1 end
          i=i+1
        end return s end]],
      "XI IR is not eligible for M4 numeric/table loop JIT" },
    { "return_in_loop",
      [[return function(n) local i=0 local s=0
        while i<n do if i==2 then return s end
          s=s+i i=i+1
        end return s end]],
      "XI IR is not eligible for M4 numeric/table loop JIT" },
    { "for_loop",
      [[return function(n) local s=0
        for i=1,n do s=s+i end return s end]], nil },
    { "two_loops",
      [[return function(n) local i=0 local s=0
        while i<n do s=s+i i=i+1 end
        local j=0 while j<n do s=s+j j=j+1 end
        return s end]],
      "XI IR is not eligible for M4 numeric/table loop JIT" },
    { "short_circuit_header",
      [[return function(n) local i=0 local s=0
        while i%4~=0 or i==0 do s=s+i i=i+1 end return s end]],
      "XI IR is not eligible for M4 numeric/table loop JIT" },
    { "vararg",
      [[return function(n,...) local i=0 local s=0
        while i<n do s=s+i i=i+1 end return s end]],
      "prototype has unsupported flags for M4 JIT" },
    { "child_proto",
      [[return function(n)
        local function inner() return n end
        local i=0 local s=0
        while i<n do s=s+i i=i+1 end return s end]],
      "prototype has unsupported flags for M4 JIT" },
  }
  local function reject_loop_body(f)
    for k = 1, 100 do f(3) end
  end
  local function reject_call_loop(f)
    pcall(reject_loop_body, f)
  end
  jitmod.off(reject_loop_body)
  jitmod.off(reject_call_loop)
  for _, c in ipairs(rejects) do
    local label, src, want = c[1], c[2], c[3]
    local f = fresh(src)
    local orig_bc = bc_snapshot(f)
    local orig_dump = string.dump(f)
    local m2before = m2stats_copy()
    local js0 = xi.jit.stats()
    local w, err = xi.jit.compile(f)
    check(w == nil, "reject " .. label .. ": no wrapper")
    check(type(err) == "string" and #err > 0,
          "reject " .. label .. ": error string")
    if want then eq(err, want, "reject " .. label .. ": message") end
    local js1 = xi.jit.stats()
    eq(js1.compile_attempts, js0.compile_attempts + 1,
       "reject " .. label .. ": attempts")
    eq(js1.compile_rejections, js0.compile_rejections + 1,
       "reject " .. label .. ": rejections")
    check(bc_equal(bc_snapshot(f), orig_bc),
          "reject " .. label .. ": bytecode untouched")
    check(string.dump(f) == orig_dump,
          "reject " .. label .. ": dump untouched")
    local same, why = m2stats_equal(m2stats_copy(), m2before)
    check(same, "reject " .. label .. ": M2 stats untouched" ..
                 (why and (" (" .. why .. ")") or ""))
    reject_call_loop(f)
    eq(xi.jit.stats().trace_built, js1.trace_built,
       "reject " .. label .. ": no XI trace built")
  end
end

do
  -- M2-accepted non-loop shape is cleanly rejected by xi.jit.compile.
  local f = fresh([[return function(a,b) return a+b end]])
  local mw = assert(xi.compile(f))
  local before_bc = bc_snapshot(f)
  local before_dump = string.dump(f)
  local w, err = xi.jit.compile(f)
  check(w == nil and err == "XI IR is not eligible for M4 numeric/table loop JIT",
        "M2 non-loop shape rejected")
  check(bc_equal(bc_snapshot(f), before_bc) and
        string.dump(f) == before_dump,
        "M2 shape rejection leaves bytecode/dump untouched")
  eq(mw(2, 3), 5, "M2 wrapper still works after JIT rejection")
end

-- ---------------------------------------------------------------------------
-- Genuinely XI-built root trace evidence, guard exits and side-trace blocking
-- ---------------------------------------------------------------------------
do
  xi.statsreset()
  xi.jit.statsreset()
  local f = fresh(GOOD_LOOP)
  local orig_bc = bc_snapshot(f)
  local orig_dump = string.dump(f)
  local m2before = m2stats_copy()
  local w = assert(xi.jit.compile(f))
  local jst_before = ju.stats()
  local warmed = true
  for k = 1, 200 do
    if w(5) ~= 10 then warmed = false end
  end
  check(warmed, "trace warmup wrapper results")
  local info = ju.funcinfo(f)
  local trace = info.trace
  local js = jitstats_shape("trace evidence")
  eq(js.compile_attempts, 1, "trace evidence compile attempts")
  eq(js.compile_rejections, 0, "trace evidence compile rejections")
  eq(js.trace_built, jit_on and 1 or 0, "trace evidence trace_built")
  eq(js.trace_aborts, 0, "trace evidence trace_aborts")
  local same, why = m2stats_equal(m2stats_copy(), m2before)
  check(same, "trace evidence M2 stats untouched" ..
               (why and (" (" .. why .. ")") or ""))

  if jit_on then
    check(trace > 0, "XI trace number")
    check(ju.stats().compiled >= jst_before.compiled + 1,
          "jit.util.stats compiled incremented")
    local new_bc = bc_snapshot(f)
    local changed = {}
    for pc = 1, #orig_bc do
      if new_bc[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc end
    end
    eq(#changed, 1, "exactly one bytecode patch site")
    local loop_pc = #changed == 1 and (changed[1] - 1) or -1
    check(loop_pc >= 0, "patched loop PC located")
    local ti = ju.traceinfo(trace)
    check(type(ti) == "table", "traceinfo table")
    if type(ti) == "table" then
      eq(ti.linktype, "loop", "root trace linktype loop")
      eq(ti.link, trace, "root trace self-link")
      check(ti.nins > 0, "trace has IR instructions")
      check(ti.nexit >= 2, "trace has snapshots")
      local allowed = {
        [0] = true, [1] = true, [2] = true, [3] = true,
        [4] = true, [5] = true, [6] = true, [7] = true,
        [8] = true, [9] = true, [12] = true, [17] = true,
        [19] = true, [41] = true, [42] = true, [43] = true,
        [44] = true, [45] = true, [47] = true, [52] = true,
        [69] = true, [71] = true
      }
      local nloop, nsload, nadd, nphi, ncmp = 0, 0, 0, 0, 0
      for i = 1, ti.nins do
        local m, ot, op1, op2, prev = ju.traceir(trace, i)
        local op = math.floor(ot / 256)
        local typ = ot % 256
        local base = bit.band(typ, 0x1f)
        check(allowed[op] == true, "XI trace allowed IR op " .. tostring(op))
        if op == 71 then
          nsload = nsload + 1
          check(base == 14, "SLOAD numeric type")
        elseif op >= 41 and op <= 47 then
          check(base == 14, "arithmetic numeric type")
        elseif op >= 0 and op <= 9 then
          ncmp = ncmp + 1
          check(bit.band(typ, 0x80) ~= 0, "comparison is a guard")
        end
        if op == 41 then nadd = nadd + 1 end
        if op == 17 then nloop = nloop + 1 end
        if op == 19 then nphi = nphi + 1 end
      end
      eq(nloop, 1, "exactly one IR_LOOP")
      check(nsload >= 3, "numeric SLOAD count")
      check(nadd >= 2, "numeric ADD count")
      check(ncmp >= 1, "comparison guard count")
      eq(nphi, 2, "loop-carried PHI count")
      local mc = ju.tracemc(trace)
      check(type(mc) == "string" and #mc > 0, "non-empty mcode")
      local snaps, entry_seen, other_seen = 0, false, false
      for sn = 0, ti.nexit - 1 do
        local s, pos = ju.tracesnap(trace, sn, true)
        if type(s) == "table" then
          snaps = snaps + 1
          check(type(pos) == "number" and pos >= 0 and pos < #orig_bc,
                "snapshot PC in bytecode range")
          check(type(s[0]) == "number", "snapshot ref field")
          check(type(s[1]) == "number" and s[1] >= 1 and s[1] <= 255,
                "snapshot slot count field")
          check(pos ~= loop_pc, "snapshot never points at patched loop PC")
          if pos == loop_pc + 1 then entry_seen = true else other_seen = true end
        end
      end
      check(snaps >= 2, "valid snapshots present")
      check(entry_seen, "loop-entry snapshot present")
      check(other_seen, "exit snapshot present")
    end
    check(string.dump(f) == orig_dump, "dump stable after trace built")

    -- Repeated exit-guard executions must not create side traces or spin.
    local st_exit = ju.stats()
    local js_exit = xi.jit.stats()
    for k = 1, 500 do
      if w(0) ~= 0 then check(false, "zero-trip result") break end
    end
    eq(ju.stats().compiled, st_exit.compiled,
       "zero-trip exits do not compile traces")
    eq(xi.jit.stats().trace_built, js_exit.trace_built,
       "zero-trip exits do not build XI traces")
    eq(ju.funcinfo(f).trace, trace, "root trace remains attached")

    -- Guard exit on a non-number body operand resumes interpreter exactly.
    local src = GOOD_OPERAND
    local g = fresh(src)
    local wg = assert(xi.jit.compile(g))
    for k = 1, 200 do assert(wg(3, 2) == 6) end
    local tg = ju.funcinfo(g).trace
    check(tg > 0, "operand trace built")
    local st_g = ju.stats()
    local js_g = xi.jit.stats()
    for k = 1, 500 do
      if wg(3, "2") ~= 6 then check(false, "coercion guard-exit result") break end
    end
    eq(ju.stats().compiled, st_g.compiled,
       "guard exits do not compile side traces")
    eq(xi.jit.stats().trace_built, js_g.trace_built,
       "guard exits do not build new XI traces")
    eq(ju.funcinfo(g).trace, tg, "operand root trace remains attached")
    same_result("guard-exit coercion", wg, fresh(src), A(3, "2"))
    same_result("guard-exit boolean error", wg, fresh(src), A(3, true))
    same_result("guard-exit nil error", wg, fresh(src), A(3, nil))
    same_result("guard-exit table error", wg, fresh(src), A(3, {}))
    same_result("guard-exit NaN", wg, fresh(src), A(3, 0 / 0))
    same_result("guard-exit inf", wg, fresh(src), A(3, math.huge))
    local st_err = ju.stats()
    for k = 1, 500 do
      local ok, err = pcall(wg, 3, true)
      if ok or type(err) ~= "string" then
        check(false, "repeated guard-exit error")
        break
      end
    end
    eq(ju.stats().compiled, st_err.compiled,
       "repeated error exits do not compile side traces")
    check(xi.jit.stats().trace_aborts == 0,
          "no XI trace aborts during guard exits")
  else
    eq(trace, 0, "-joff trace number zero")
    eq(xi.jit.stats().trace_built, 0, "-joff trace_built zero")
    local before = ju.stats().compiled
    for k = 1, 200 do
      if w(5) ~= 10 then check(false, "-joff warm wrapper result") break end
    end
    eq(xi.jit.stats().trace_built, 0, "-joff no trace built after warmup")
    eq(xi.jit.stats().trace_aborts, 0, "-joff no trace aborts")
    eq(ju.funcinfo(f).trace, 0, "-joff no attached trace")
    eq(ju.stats().compiled, before, "-joff no JIT trace compiled")
    same_result("-joff wrapper differential", w, fresh(GOOD_LOOP), A(5))
  end
end

-- ---------------------------------------------------------------------------
-- Numeric-loop differential: ops, PHIs, header conditions, errors, NaN/inf/-0
-- ---------------------------------------------------------------------------
local function compile_and_warm(label, src, warmargs)
  local f = fresh(src)
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, label .. " compile: " .. tostring(err))
  if not w then return nil, nil end
  local ok = true
  for k = 1, 120 do
    local p = pack(pcall(w, unpack_fn(warmargs, 1, warmargs.n)))
    if not p[1] then ok = false break end
  end
  check(ok, label .. " warmup")
  if jit_on then
    check(ju.funcinfo(f).trace > 0, label .. " trace built")
  end
  return f, w
end
jitmod.off(compile_and_warm)

local differential = {
  {
    "ascending_lt",
    [[return function(n) local i=0 local s=0
      while i<n do s=s+i i=i+1 end return s end]],
    A(5),
    { A(0), A(1), A(5), A(100), A(-3), A(3.5), A(), A(5, "extra"),
      A(true), A("5"), A(0 / 0), A(-math.huge) }
  },
  {
    "descending_gt",
    [[return function(i,n) local s=0
      while i>n do s=s+i i=i-1 end return s end]],
    A(5, 0),
    { A(5, 0), A(0, 0), A(5, 5), A(5, -5), A(3.5, 0.5), A(5, 5.5),
      A("5", 0), A(5, true), A() }
  },
  {
    "le_loop",
    [[return function(n) local i=0 local s=0
      while i<=n do s=s+i i=i+1 end return s end]],
    A(5),
    { A(0), A(5), A(-1), A(3.5), A(0 / 0), A(-math.huge),
      A("3"), A(nil) }
  },
  {
    "ge_loop",
    [[return function(i,n) local s=0
      while i>=n do s=s+i i=i-1 end return s end]],
    A(5, 0),
    { A(0, 0), A(5, 0), A(-1, -3), A(3.5, 0.5), A(5, 5.5),
      A(5, "0"), A(5, false) }
  },
  {
    "ne_loop",
    [[return function(n) local i=0 local s=0
      while i~=n do s=s+i i=i+1 end return s end]],
    A(3),
    { A(0), A(3), A(5) }
  },
  {
    "eq_loop",
    [[return function(n) local i=0 local s=0
      while i==n do s=s+i i=i+1 end return s end]],
    A(0),
    { A(0), A(5), A(-1), A(0.5), A(0 / 0), A("0"), A(false) }
  },
  {
    "div_mod_unm",
    [[return function(n,a,b) local i=0 local s=0
      while i<n do s=s+a/b+a%b-(-a) i=i+1 end return s end]],
    A(3, 5, 2),
    { A(3, 5, 2), A(3, 3, -2), A(3, -3, 2), A(3, -3, -2),
      A(3, 1, 0), A(3, -1, 0), A(3, 0, 0), A(3, 5, 0.5),
      A(3, math.huge, 2), A(3, 0 / 0, 2), A(3, -0, 2),
      A(0, 5, 2), A(3, true, 2) }
  },
  {
    "multi_phi",
    [[return function(n,a,b)
      local i=0 local x=a local y=b local z=0
      while i<n do x=x+y y=y+1 z=z+x*y i=i+1 end
      return x,y,z end]],
    A(4, 1, 2),
    { A(0, 1, 2), A(1, 1, 2), A(5, 1, 2), A(2.5, 1, 2),
      A(4, 0 / 0, 2), A(4, math.huge, -1), A(4, -0, 0),
      A(4, "1", 2), A() }
  },
  {
    "fractional_step",
    [[return function(start,limit,step)
      local x=start local s=0 local k=0
      while x<limit do s=s+x x=x+step k=k+1 end
      return s,k end]],
    A(0, 2, 0.5),
    { A(0, 2, 0.5), A(-1, 1, 0.25), A(0, 2, 2),
      A(0, 1, 0 / 0), A(0, 1, math.huge), A(1, 0, 0.5),
      A(0, 1, true), A() }
  },
  {
    "negative_step",
    [[return function(start,limit,step)
      local x=start local s=0 local k=0
      while x>limit do s=s+x x=x+step k=k+1 end
      return s,k end]],
    A(2, 0, -0.5),
    { A(2, 0, -0.5), A(1, -1, -0.25), A(2, 0, -2),
      A(0, 1, -0.5), A(1, 0, -0.5),
      A(2, 0, "x"), A() }
  },
  {
    "header_add",
    [[return function(n) local i=0 local s=0
      while i+1<=n do s=s+i i=i+1 end return s end]],
    A(5),
    { A(5), A(0), A(-1), A(3.5), A(0 / 0), A("5") }
  },
  {
    "header_mul",
    [[return function(n) local i=1 local s=0
      while i*2<n do s=s+i i=i+1 end return s end]],
    A(8),
    { A(8), A(0), A(7.5), A(-1), A(-math.huge) }
  },
  {
    "header_unm",
    [[return function(n) local i=0 local s=0
      while -i>=-n do s=s+i i=i+1 end return s end]],
    A(5),
    { A(5), A(0), A(-2), A(0 / 0), A("5") }
  },
  {
    "header_div",
    [[return function(n) local i=0 local s=0
      while i/2<n do s=s+i i=i+1 end return s end]],
    A(3),
    { A(3), A(0), A(1.5), A(-1), A(0 / 0) }
  },
  {
    "header_const",
    [[return function() local i=0 local s=0
      while i<12 do s=s+i i=i+3 end return s end]],
    A(),
    { A(), A(99) }
  },
  {
    "header_nested_expr",
    [[return function(n) local i=0 local s=0
      while (i+1)*2<n do s=s+i i=i+1 end return s end]],
    A(10),
    { A(10), A(0), A(8.5), A(-1) }
  }
}

for _, c in ipairs(differential) do
  local label, src, warmargs, tests = c[1], c[2], c[3], c[4]
  local f, w = compile_and_warm(label, src, warmargs)
  if w then
    if jit_on then
      local trace = ju.funcinfo(f).trace
      local ti = ju.traceinfo(trace)
      check(type(ti) == "table" and ti.linktype == "loop" and ti.link == trace,
            label .. " trace is loop-linked")
    end
    for _, args in ipairs(tests) do
      same_result(label, w, fresh(src), args)
    end
  end
end

-- Missing/bad argument errors on the base loop after trace build.
do
  local f = fresh(GOOD_LOOP)
  local w = assert(xi.jit.compile(f))
  for k = 1, 200 do assert(w(5) == 10) end
  for _, args in ipairs({ A(), A(true), A("5"), A({}), A(nil), A(5, 6) }) do
    same_result("loop_sum argument differential", w, fresh(GOOD_LOOP), args)
  end
end

-- ---------------------------------------------------------------------------
-- Loop optimizer/lifecycle: flush, jit.off/on, GC, dump, deep/wide frames
-- ---------------------------------------------------------------------------
do
  xi.jit.statsreset()
  local f = fresh(GOOD_LOOP)
  local w = assert(xi.jit.compile(f))
  for k = 1, 200 do assert(w(5) == 10) end
  if jit_on then
    local t = ju.funcinfo(f).trace
    check(t > 0, "lifecycle initial trace")
    local built = xi.jit.stats().trace_built
    jitmod.flush(f)
    eq(ju.funcinfo(f).trace, 0, "jit.flush clears trace")
    eq(w(5), 10, "jit.flush wrapper result")
    for k = 1, 200 do assert(w(5) == 10) end
    check(ju.funcinfo(f).trace > 0, "jit.flush rebuilds trace")
    check(xi.jit.stats().trace_built > built, "jit.flush rebuild counted")

    local t2 = ju.funcinfo(f).trace
    jitmod.off(f)
    eq(ju.funcinfo(f).nojit, true, "jit.off sets nojit")
    eq(ju.funcinfo(f).trace, 0, "jit.off clears trace")
    local built2 = xi.jit.stats().trace_built
    for k = 1, 120 do assert(w(5) == 10) end
    eq(ju.funcinfo(f).trace, 0, "no trace while jit.off")
    eq(xi.jit.stats().trace_built, built2, "no build while jit.off")
    jitmod.on(f)
    for k = 1, 200 do assert(w(5) == 10) end
    check(ju.funcinfo(f).trace > 0, "jit.on rebuilds trace")

    local tg = ju.funcinfo(f).trace
    jitmod.off()
    check(jitmod.status() == false, "global jit.off status")
    eq(w(5), 10, "global jit.off wrapper result")
    for k = 1, 120 do assert(w(5) == 10) end
    check(ju.funcinfo(f).trace == tg or ju.funcinfo(f).trace > 0,
          "global jit.off retains existing trace")
    jitmod.on()
    check(jitmod.status() == true, "global jit.on status")
    eq(w(5), 10, "global jit.on wrapper result")

    collectgarbage("collect")
    collectgarbage("collect")
    eq(w(5), 10, "GC wrapper result")
    check(ju.funcinfo(f).trace > 0, "GC retains trace")

    local d = string.dump(f)
    local g = assert(loadstring(d))
    local wg = assert(xi.jit.compile(g))
    for k = 1, 200 do assert(wg(5) == 10) end
    check(ju.funcinfo(g).trace > 0, "dumped function trace built")
    check(string.dump(g) == d, "dumped function dump stable")

    local function deep(n, fn, wrap)
      if n <= 0 then return wrap(4) end
      return deep(n - 1, fn, wrap) + 0
    end
    jitmod.off(deep)
    eq(deep(80, f, w), 6, "deep stack wrapper result")

    local decl = { "return function(n)" }
    for i = 1, 190 do decl[#decl + 1] = "local v" .. i .. "=" .. i end
    decl[#decl + 1] =
      "local i=0 local s=0 while i<n do s=s+i+v190 i=i+1 end return s end"
    local wide_src = table.concat(decl, "\n")
    local fw = fresh(wide_src)
    local ww, ew = xi.jit.compile(fw)
    check(ww ~= nil, "near-limit frame compile: " .. tostring(ew))
    if ww then
      for k = 1, 200 do assert(ww(3) == 3 + 190 * 3) end
      check(ju.funcinfo(fw).trace > 0, "near-limit frame trace built")
      same_result("near-limit frame result", ww, fresh(wide_src), A(3))
    end
  else
    eq(ju.funcinfo(f).trace, 0, "-joff lifecycle trace zero")
    eq(xi.jit.stats().trace_built, 0, "-joff lifecycle trace_built zero")
    for k = 1, 120 do assert(w(5) == 10) end
    eq(xi.jit.stats().trace_built, 0, "-joff lifecycle no build")
    eq(xi.jit.stats().trace_aborts, 0, "-joff lifecycle no aborts")
    eq(ju.funcinfo(f).trace, 0, "-joff lifecycle no attached trace")
    collectgarbage("collect")
    eq(w(5), 10, "-joff GC wrapper result")
    local d = string.dump(f)
    local g = assert(loadstring(d))
    local wg = assert(xi.jit.compile(g))
    eq(wg(5), 10, "-joff dumped wrapper result")
    check(string.dump(g) == d, "-joff dumped dump stable")
    eq(ju.funcinfo(g).trace, 0, "-joff dumped no trace")
  end
end

do
  check(xi._verify_selftest() == true, "final v4 verifier selftest")
  local js = jitstats_shape("final")
  check(js.trace_aborts == 0, "final trace_aborts zero")
end

if failures == 0 then
  print("PASS xi_ssa_m3")
  os.exit(0)
else
  print("FAIL xi_ssa_m3 checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
