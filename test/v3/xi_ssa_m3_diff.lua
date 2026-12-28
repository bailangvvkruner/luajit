-- Independent deterministic differential/edge harness for LuaJIT v3 XI-SSA M3.
-- Verifier-authored (not derived from test/v3/xi_ssa_m3.lua or the candidate
-- diff harness). Pure Lua 5.1/LuaJIT syntax. Oracle functions are loaded from
-- the same source and have JIT disabled, so they execute the unmodified
-- bytecode interpreter. Output is identical under default JIT and -joff.

local xi = require("jit.xi")
local jitmod = require("jit")
local ju = require("jit.util")
local bit = require("bit")
local unpack_fn = unpack or table.unpack
local jit_on = jitmod.status()

local maininfo = debug.getinfo(1, "f")
if maininfo and maininfo.func then jitmod.off(maininfo.func) end

-- M7 lift: active diagnostics are the M7 coercion/table-store loop messages.
-- Earlier M3/M4/M5/M6 acceptance histories remain covered by positive blocks;
-- all non-widened rejection coverage below is preserved with the active M7
-- error wording (assertion strength unchanged).
local M5_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local M5_PROTO_ERR = "prototype has unsupported flags for M8 JIT"

local checks, failures = 0, 0
local function check(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL " .. tostring(label))
  end
  return cond
end

local function eq(got, want, label)
  return check(got == want, label .. ": got " .. tostring(got) ..
                            ", want " .. tostring(want))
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
  elseif tv == "boolean" or tv == "nil" then
    return tostring(v)
  elseif tv == "table" then
    return "<table>"
  elseif tv == "function" then
    return "<function>"
  end
  return "<" .. tv .. ">"
end

local function capture(fn, args)
  local p = pack(pcall(fn, unpack_fn(args, 1, args.n)))
  local out = {}
  for i = 1, p.n do out[i] = fmt(p[i]) end
  return table.concat(out, "|")
end

local function same_result(label, got_fn, oracle_fn, args)
  local got, want = capture(got_fn, args), capture(oracle_fn, args)
  check(got == want, label .. ": got " .. got .. " want " .. want)
  return got
end

local function bc_snapshot(fn)
  local t = {}
  for pc = 0, 511 do
    local ins = ju.funcbc(fn, pc)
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

local function m2_copy()
  local s = xi.stats()
  local out = {}
  for _, k in ipairs({ "compiled", "rejected", "fallbacks", "executed",
                       "xi_insns", "reused", "midfallbacks", "deopts" }) do
    out[k] = s[k]
  end
  return out
end

local function m2_equal(a, b)
  for k, v in pairs(a) do
    if b[k] ~= v then return false, k end
  end
  return true
end

local function jit_stats()
  local s = xi.jit.stats()
  check(type(s) == "table", "jit.stats table")
  for _, k in ipairs({ "compile_attempts", "compile_rejections",
                       "trace_built", "trace_aborts" }) do
    local v = s[k]
    check(type(v) == "number" and v >= 0 and v == math.floor(v),
          "jit.stats field " .. k)
  end
  return s
end

jitmod.off(check)
jitmod.off(eq)
jitmod.off(fresh)
jitmod.off(fmt)
jitmod.off(capture)
jitmod.off(same_result)
jitmod.off(bc_snapshot)
jitmod.off(bc_equal)
jitmod.off(m2_copy)
jitmod.off(m2_equal)
jitmod.off(jit_stats)

-- ---------------------------------------------------------------------------
-- API identity, stats separation/reset, basic compile/rejection contracts
-- ---------------------------------------------------------------------------
do
  check(type(xi.jit) == "table", "xi.jit table")
  check(type(xi.jit.compile) == "function", "xi.jit.compile function")
  check(type(xi.jit.stats) == "function", "xi.jit.stats function")
  check(type(xi.jit.statsreset) == "function", "xi.jit.statsreset function")
  check(jitmod.xi == xi, "jit.xi identity")
  check(jitmod.xi.jit == xi.jit, "jit.xi.jit identity")
  check(xi._verify_selftest() == true, "verifier selftest")

  xi.statsreset()
  xi.jit.statsreset()
  local z = jit_stats()
  eq(z.compile_attempts, 0, "reset compile_attempts")
  eq(z.compile_rejections, 0, "reset compile_rejections")
  eq(z.trace_built, 0, "reset trace_built")
  eq(z.trace_aborts, 0, "reset trace_aborts")

  local m2before = m2_copy()
  local w1, e1 = xi.jit.compile(17)
  check(w1 == nil and e1 == "expected a Lua function", "reject non-function")
  local w2, e2 = xi.jit.compile(print)
  check(w2 == nil and e2 == "expected a Lua function", "reject C function")
  local w3, e3 = xi.jit.compile()
  check(w3 == nil and e3 == "expected a Lua function", "reject missing arg")
  local s = jit_stats()
  eq(s.compile_attempts, 3, "three API rejections counted")
  eq(s.compile_rejections, 3, "three API rejections rejected")
  eq(s.trace_built, 0, "API rejections build no trace")
  eq(s.trace_aborts, 0, "API rejections abort no trace")
  local same, why = m2_equal(m2_copy(), m2before)
  check(same, "API rejections leave M2 stats unchanged" ..
              (why and (" (" .. why .. ")") or ""))

  -- M2 reset must not clear M3 stats and vice versa.
  xi.jit.statsreset()
  local f = fresh("return function(n) local i=0 local s=0 "
                  .. "while i<n do s=s+i i=i+1 end return s end")
  local w = assert(xi.jit.compile(f))
  xi.statsreset()
  local s2 = jit_stats()
  eq(s2.compile_attempts, 1, "M2 statsreset preserves M3 attempts")
  eq(s2.compile_rejections, 0, "M2 statsreset preserves M3 rejections")
  xi.jit.statsreset()
  local m2z = m2_copy()
  eq(m2z.compiled, 0, "M3 statsreset preserves M2 compiled")
  eq(m2z.rejected, 0, "M3 statsreset preserves M2 rejected")
  eq(w(5), 10, "basic wrapper result")
  same_result("basic wrapper vs oracle", w,
              (function() local o = fresh(
                "return function(n) local i=0 local s=0 "
                .. "while i<n do s=s+i i=i+1 end return s end")
                jitmod.off(o); return o end)(), A(5))
end

-- ---------------------------------------------------------------------------
-- Differential semantics: comparisons, arithmetic, PHIs, header expressions,
-- guard exits, special values, errors, multi-returns, wrapper semantics.
-- ---------------------------------------------------------------------------
local cases = {
  {
    "asc_lt",
    [[return function(n)
      local i=0 local s=0
      while i<n do s=s+i i=i+1 end
      return s,i
    end]],
    A(6),
    { A(0), A(1), A(6), A(50), A(-3), A(3.5), A(0/0),
      A(-math.huge), A(), A(nil), A(true), A("6"), A({}), A(6, 99) }
  },
  {
    "asc_le",
    [[return function(n)
      local i=0 local s=0
      while i<=n do s=s+i i=i+1 end
      return s,i
    end]],
    A(5),
    { A(-1), A(0), A(5), A(3.5), A(0/0), A(-math.huge),
      A("5"), A(false), A() }
  },
  {
    "desc_gt",
    [[return function(n)
      local i=5 local s=0
      while i>n do s=s+i i=i-1 end
      return s,i
    end]],
    A(0),
    { A(5), A(0), A(-5), A(4.5), A(0/0), A(math.huge),
      A("0"), A(true), A() }
  },
  {
    "desc_ge",
    [[return function(n)
      local i=5 local s=0
      while i>=n do s=s+i i=i-1 end
      return s,i
    end]],
    A(0),
    { A(0), A(5), A(-2), A(4.5), A(0/0), A(math.huge),
      A("0"), A(false), A() }
  },
  {
    "eq_while",
    [[return function(n)
      local i=0 local s=0
      while i==n do s=s+i i=i+1 end
      return s,i
    end]],
    A(0),
    { A(0), A(1), A(-1), A(0.5), A(0/0), A("0"), A(false), A(nil), A() }
  },
  {
    "ne_while",
    [[return function(n)
      local i=0 local s=0
      while i~=n do s=s+i i=i+1 end
      return s,i
    end]],
    A(3),
    { A(0), A(3), A(1) }
  },
  {
    "div_mod_unm",
    [[return function(n,a,b)
      local i=0 local s=0
      while i<n do s=s+a/b+a%b-(-a) i=i+1 end
      return s
    end]],
    A(3, 5, 2),
    { A(0,5,2), A(3,5,2), A(3,3,-2), A(3,-3,2), A(3,-3,-2),
      A(3,1,0), A(3,-1,0), A(3,0,0), A(3,5,0.5), A(3,5,-0.5),
      A(3,math.huge,2), A(3,-math.huge,2), A(3,0/0,2),
      A(3,0,0/0), A(3,0,-0), A(3,-0,2), A(3,2147483647,1),
      A(3,-2147483648,-1), A(3,"5","2"), A(3,true,2), A(3,nil,2),
      A(3,{},2) }
  },
  {
    "multi_phi",
    [[return function(n,a,b)
      local i=0 local x=a local y=b local z=0 local w=1
      while i<n do
        w=x-y
        x=x+y
        y=y+1
        z=z+x*y-w
        i=i+1
      end
      return x,y,z,w
    end]],
    A(4,1,2),
    { A(0,1,2), A(1,1,2), A(5,1,2), A(2.5,1,2),
      A(4,0/0,2), A(4,math.huge,-1), A(4,-0,0), A(4,"1",2),
      A(4,1,true), A(), A(4,1,2,3) }
  },
  {
    "step_frac_neg",
    [[return function(start,limit,step)
      local x=start local s=0 local k=0
      while x<limit do s=s+x x=x+step k=k+1 end
      return s,k,x
    end]],
    A(0,2,0.5),
    { A(0,2,0.5), A(-1,1,0.25), A(0,2,2), A(0,1,0/0),
      A(0,1,math.huge), A(1,0,0.5), A(0,1,true), A(), A(2,0,-0.5) }
  },
  {
    "step_desc_neg",
    [[return function(start,limit,step)
      local x=start local s=0 local k=0
      while x>limit do s=s+x x=x+step k=k+1 end
      return s,k,x
    end]],
    A(2,0,-0.5),
    { A(2,0,-0.5), A(1,-1,-0.25), A(2,0,-2), A(0,1,-0.5),
      A(1,0,-0.5), A(2,0,"-0.5"), A(2,0,true), A(), A(2,0,0/0) }
  },
  {
    "header_add_le",
    [[return function(n)
      local i=0 local s=0
      while i+1<=n do s=s+i i=i+1 end
      return s,i
    end]],
    A(5),
    { A(5), A(0), A(-1), A(3.5), A(0/0), A("5"), A() }
  },
  {
    "header_mul_lt",
    [[return function(n)
      local i=1 local s=0
      while i*2<n do s=s+i i=i+1 end
      return s,i
    end]],
    A(8),
    { A(8), A(0), A(7.5), A(-1), A(-math.huge), A(0/0) }
  },
  {
    "header_unm_ge",
    [[return function(n)
      local i=0 local s=0
      while -i>=-n do s=s+i i=i+1 end
      return s,i
    end]],
    A(5),
    { A(5), A(0), A(-2), A(0/0), A(-math.huge), A("5"), A() }
  },
  {
    "header_div_lt",
    [[return function(n)
      local i=0 local s=0
      while i/2<n do s=s+i i=i+1 end
      return s,i
    end]],
    A(3),
    { A(3), A(0), A(1.5), A(-1), A(0/0), A(-math.huge) }
  },
  {
    "header_mod_ne",
    [[return function(n)
      local i=1 local s=0
      while i%3~=0 do s=s+i i=i+1 end
      return s,i
    end]],
    A(1),
    { A(1), A(0), A(0/0), A("1"), A(true) }
  },
  {
    "header_nested_expr",
    [[return function(n)
      local i=0 local s=0
      while (i+1)*2<n do s=s+i i=i+1 end
      return s,i
    end]],
    A(10),
    { A(10), A(0), A(8.5), A(-1), A(0/0), A(-math.huge) }
  },
  {
    "const_header",
    [[return function(x)
      local i=0 local s=0
      while i<12 do s=s+i+x i=i+3 end
      return s,i,x
    end]],
    A(2),
    { A(2), A(-0), A(0/0), A(math.huge), A(-math.huge),
      A("2"), A(true), A(nil), A() }
  },
  {
    "guard_body_operand",
    [[return function(n,a)
      local i=0 local s=0
      while i<n do s=s+a i=i+1 end
      return s
    end]],
    A(3,2),
    { A(3,2), A(3,"2"), A(3,"0x10"), A(3,true), A(3,nil),
      A(3,{}), A(3,0/0), A(3,math.huge), A(3,-math.huge), A(3,-0),
      A(0,"2"), A(-1,"2"), A(), A(3) }
  },
  {
    "guard_body_arith",
    [[return function(n,a)
      local i=0 local s=1
      while i<n do s=s*a+1 i=i+1 end
      return s
    end]],
    A(3,2),
    { A(3,2), A(3,"2"), A(3,false), A(3,nil), A(3,{}),
      A(3,0/0), A(3,math.huge), A(3,-0), A(3,0), A(3,-1),
      A(3,2147483647), A(0,"bad") }
  },
  {
    "loop_local_temp",
    [[return function(n)
      local i=0 local s=0 local t=7
      while i<n do
        local q=i*2
        t=q+s
        s=t+i
        i=i+1
      end
      return s,t
    end]],
    A(4),
    { A(0), A(4), A(1), A(2.5), A(0/0), A("4"), A(true), A() }
  },
  {
    "dead_phi_const_assign",
    [[return function(n)
      local i=0 local x=10 local s=0
      while i<n do
        x=5
        s=s+i
        i=i+1
      end
      return s,x
    end]],
    A(3),
    { A(0), A(3), A(1), A(2.5), A(0/0), A("3"), A(true) }
  },
  {
    "dead_phi_other_assign",
    [[return function(n,a)
      local i=0 local x=10 local s=0
      while i<n do
        x=a
        s=s+i
        i=i+1
      end
      return s,x
    end]],
    A(3,7),
    { A(0,7), A(3,7), A(2,0/0), A(2,"7"), A(2,true), A(2,-0) }
  },
  {
    "self_mov",
    [[return function(n)
      local i=0 local x=3 local s=0
      while i<n do
        x=x
        s=s+x
        i=i+1
      end
      return s,x
    end]],
    A(3),
    { A(0), A(3), A(2.5), A(0/0), A("3"), A(true) }
  },
  {
    "return_multiple",
    [[return function(n)
      local i=0 local s=0
      while i<n do s=s+i i=i+1 end
      return s,i,n
    end]],
    A(4),
    { A(0), A(4), A(3.5), A(-1), A(0/0), A("4"), A(true), A(nil), A() }
  }
}

for _, c in ipairs(cases) do
  local label, src, warmargs, tests = c[1], c[2], c[3], c[4]
  local f = fresh(src)
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil,
        label .. " compile: " .. tostring(err))
  local oracle = fresh(src)
  jitmod.off(oracle)
  if w then
    local okwarm = true
    for _ = 1, 150 do
      local p = pack(pcall(w, unpack_fn(warmargs, 1, warmargs.n)))
      if not p[1] then okwarm = false break end
    end
    check(okwarm, label .. " warmup succeeds")
    for ti, args in ipairs(tests) do
      same_result(label .. "[" .. ti .. "]", w, oracle, args)
    end
    -- Repeated calls after guard-exit/error cases must remain stable.
    for ti = #tests, math.max(1, #tests - 2), -1 do
      same_result(label .. " repeat[" .. ti .. "]", w, oracle, tests[ti])
    end
    same_result(label .. " original", f, oracle, tests[1])
  end
end

-- ---------------------------------------------------------------------------
-- Rejection shapes and side-effect preservation
-- ---------------------------------------------------------------------------
local rejects = {
  { "string_concat", [[return function(n)
      local i=0 local s=""
      while i<n do s=s.."x" i=i+1 end return s
    end]], nil },
  { "upvalue", [[local u=1
    return function(n) local i=0 local s=0
      while i<n do s=s+u i=i+1 end return s end]], nil },
  { "call", [[local function id(x) return x end
    return function(n) local i=0 local s=0
      while i<n do s=s+id(i) i=i+1 end return s end]], nil },
  { "alloc", [[return function(n)
      local i=0 while i<n do local t={} i=i+1 end return i
    end]], M5_ERR },
  -- M5-accepted shapes `not`, `boolean_phi`, `branch_body`, and
  -- `short_circuit` are positively covered in the M5-lift block below.
  { "nested_loop", [[return function(n)
      local i=0 local s=0
      while i<n do local j=0
        while j<2 do s=s+j j=j+1 end
        i=i+1
      end return s
    end]], M5_ERR },
  { "return_in_loop", [[return function(n)
      local i=0 local s=0
      while i<n do if i==2 then return s end s=s+i i=i+1 end
      return s
    end]], M5_ERR },
  { "for_loop", [[return function(n)
      local s=0 for i=1,n do s=s+i end return s
    end]], nil },
  { "two_loops", [[return function(n)
      local i=0 local s=0
      while i<n do s=s+i i=i+1 end
      local j=0 while j<n do s=s+j j=j+1 end
      return s
    end]], M5_ERR },
  { "vararg", [[return function(n,...)
      local i=0 local s=0
      while i<n do s=s+i i=i+1 end return s
    end]], M5_PROTO_ERR },
  { "child_proto", [[return function(n)
      local function inner() return n end
      local i=0 local s=0
      while i<n do s=s+i i=i+1 end return s
    end]], M5_PROTO_ERR },
  { "m2_nonloop", [[return function(a,b) return a+b end]], M5_ERR },
}

do
  xi.statsreset()
  xi.jit.statsreset()
  local m2 = m2_copy()
  for _, r in ipairs(rejects) do
    local label, src, want = r[1], r[2], r[3]
    local f = fresh(src)
    local bc0 = bc_snapshot(f)
    local dump0 = string.dump(f)
    local js0 = jit_stats()
    local w, err = xi.jit.compile(f)
    check(w == nil, "reject " .. label .. " returns nil")
    check(type(err) == "string" and #err > 0,
          "reject " .. label .. " returns error string")
    if want then eq(err, want, "reject " .. label .. " message") end
    local js1 = jit_stats()
    eq(js1.compile_attempts, js0.compile_attempts + 1,
       "reject " .. label .. " attempts")
    eq(js1.compile_rejections, js0.compile_rejections + 1,
       "reject " .. label .. " rejections")
    check(bc_equal(bc_snapshot(f), bc0),
          "reject " .. label .. " bytecode unchanged")
    eq(string.dump(f), dump0, "reject " .. label .. " dump unchanged")
    local same, why = m2_equal(m2_copy(), m2)
    check(same, "reject " .. label .. " M2 stats unchanged" ..
                (why and (" (" .. why .. ")") or ""))
    eq(js1.trace_built, js0.trace_built,
       "reject " .. label .. " trace_built unchanged")
    eq(js1.trace_aborts, js0.trace_aborts,
       "reject " .. label .. " trace_aborts unchanged")
  end
  -- M2 wrapper attached before M3 rejection must remain functional.
  local f = fresh("return function(a,b) return a+b end")
  local mw = assert(xi.compile(f))
  local bc0, dump0 = bc_snapshot(f), string.dump(f)
  local w, err = xi.jit.compile(f)
  check(w == nil and err == M5_ERR,
        "M2-attached nonloop rejected by M5")
  check(bc_equal(bc_snapshot(f), bc0), "M2-attached rejection bytecode stable")
  eq(string.dump(f), dump0, "M2-attached rejection dump stable")
  eq(mw(2, 3), 5, "M2 wrapper survives M3 rejection")
end

-- ---------------------------------------------------------------------------
-- M6-lift positive coverage: local TNEW outside-loop table read shape was an
-- M3 rejection and is accepted under M6's outside-table extension. Keep exact
-- differential/error and trace-or-clean coverage; -joff has zero trace.
-- ---------------------------------------------------------------------------
do
  local src = [[return function(n)
    local t={} local i=0 local s=0
    while i<n do s=s+t[i] i=i+1 end return s
  end]]
  local f = fresh(src)
  local bc0 = bc_snapshot(f)
  local dump0 = string.dump(f)
  local m2_0 = m2_copy()
  local j0 = jit_stats()
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, "M6 lift table compile accepted: " ..
                                  tostring(err))
  local j1 = jit_stats()
  eq(j1.compile_attempts, j0.compile_attempts + 1,
     "M6 lift table attempts")
  eq(j1.compile_rejections, j0.compile_rejections,
     "M6 lift table not rejected")
  check(j1.trace_built == j0.trace_built and
        j1.trace_aborts == j0.trace_aborts,
        "M6 lift table compile builds no trace/abort")
  local m2ok, m2why = m2_equal(m2_copy(), m2_0)
  check(m2ok, "M6 lift table M2 stats untouched" ..
               (m2why and (" (" .. m2why .. ")") or ""))
  check(bc_equal(bc_snapshot(f), bc0), "M6 lift table compile bc stable")
  eq(string.dump(f), dump0, "M6 lift table compile dump stable")
  local oracle = fresh(src)
  jitmod.off(oracle)
  local was = jitmod.status()
  if was then jitmod.off(); jitmod.on() end
  for i = 1, 160 do
    if w then pcall(w, i == 1 and 0 or 1) end
    if i >= 120 and ((not jit_on) or ju.funcinfo(f).trace > 0) then break end
  end
  local trace = ju.funcinfo(f).trace
  local link_ok = trace == 0 or
    (type(ju.traceinfo(trace)) == "table" and
     ju.traceinfo(trace).linktype == "loop" and
     ju.traceinfo(trace).link == trace)
  local js = jit_stats()
  local bc_now = bc_snapshot(f)
  local clean_bc = true
  local changed = 0
  if #bc_now ~= #bc0 then clean_bc = false end
  if clean_bc then
    for i = 1, #bc0 do
      if bc_now[i] ~= bc0[i] then
        changed = changed + 1
        local oldop = bit.band(bc0[i], 0xff)
        local newop = bit.band(bc_now[i], 0xff)
        if not ((oldop == 85 and (newop == 86 or newop == 87))) then
          clean_bc = false
        end
      end
    end
  end
  local outer_ok
  if jit_on then
    if trace > 0 then
      outer_ok = link_ok and changed == 1 and
        bit.band(bc_now[#bc_now], 0xff) == bit.band(bc0[#bc0], 0xff) and
        js.trace_built > j0.trace_built and
        js.trace_aborts >= j0.trace_aborts
    else
      outer_ok = clean_bc and changed <= 1 and
        js.trace_built == j0.trace_built and
        js.trace_aborts >= j0.trace_aborts
    end
  else
    outer_ok = trace == 0 and bc_equal(bc_now, bc0) and
      js.trace_built == j0.trace_built and
      js.trace_aborts == j0.trace_aborts
  end
  check(outer_ok, "M6 lift table trace-or-clean contract")
  eq(string.dump(f), dump0, "M6 lift table string.dump stable")
  for ti, args in ipairs({ A(0), A(1), A(5) }) do
    local got = w and capture(w, args) or "<no wrapper>"
    local want = capture(oracle, args)
    check(got == want, "M6 lift table differential[" .. ti .. "]: " ..
                       got .. " want " .. want)
  end
  print("M6_LIFT\ttable\tok=" .. tostring(w ~= nil))
end

-- ---------------------------------------------------------------------------
-- Accepted compile side effects, wrapper identity, reset behavior
-- ---------------------------------------------------------------------------
do
  local src = [[return function(n)
    local i=0 local s=0
    while i<n do s=s+i i=i+1 end
    return s
  end]]
  local f = fresh(src)
  local bc0, dump0 = bc_snapshot(f), string.dump(f)
  xi.statsreset()
  xi.jit.statsreset()
  local m2 = m2_copy()
  local js0 = jit_stats()
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, "eligible compile accepted")
  local js1 = jit_stats()
  eq(js1.compile_attempts, js0.compile_attempts + 1,
     "eligible compile attempts")
  eq(js1.compile_rejections, js0.compile_rejections,
     "eligible compile no rejection")
  eq(js1.trace_built, 0, "eligible compile no immediate trace")
  eq(js1.trace_aborts, 0, "eligible compile no abort")
  check(bc_equal(bc_snapshot(f), bc0),
        "eligible compile bytecode untouched")
  eq(string.dump(f), dump0, "eligible compile dump untouched")
  local same, why = m2_equal(m2_copy(), m2)
  check(same, "eligible compile M2 stats untouched" ..
              (why and (" (" .. why .. ")") or ""))
  if w then
    for _ = 1, 150 do
      check(w(5) == 10, "eligible wrapper warm result")
    end
    local same2, why2 = m2_equal(m2_copy(), m2)
    check(same2, "warming XI wrapper leaves M2 stats untouched" ..
                 (why2 and (" (" .. why2 .. ")") or ""))
    check(debug.getinfo(w, "S").what == "C",
          "M3 wrapper is C closure")
    eq(w(0), 0, "eligible wrapper zero-trip")
    local ok, e = pcall(w, true)
    check(not ok and type(e) == "string", "eligible wrapper error propagates")
    -- original function and wrapper still agree
    same_result("accepted wrapper vs original", w, f, A(7))
  end
end

-- ---------------------------------------------------------------------------
-- Preload format/version + provenance smoke (independent, no implementation
-- test helpers): roundtrip, bad header, forged numeric constant with fixed
-- CRC, metadata mutation, and JIT-patched bytecode normalization.
-- ---------------------------------------------------------------------------
do
  local bit = require("bit")
  local function u32(v)
    local b = {}
    for i = 0, 3 do b[i + 1] = string.char(bit.band(bit.rshift(v, i * 8), 0xff)) end
    return table.concat(b)
  end
  local function get32(s, o)
    local a, b, c, d = string.byte(s, o + 1, o + 4)
    return a + b * 256 + c * 65536 + d * 16777216
  end
  local function put32(s, o, v)
    return s:sub(1, o) .. u32(v) .. s:sub(o + 5)
  end
  local function crc32(s)
    local c = 0xffffffff
    for i = 1, #s do
      c = bit.bxor(c, string.byte(s, i))
      for _ = 1, 8 do
        local lsb = bit.band(c, 1)
        c = bit.rshift(c, 1)
        if lsb ~= 0 then c = bit.bxor(c, 0xedb88320) end
      end
    end
    return bit.bxor(c, 0xffffffff)
  end
  local function fixcrc(b)
    return put32(b, 16, crc32(b:sub(49)))
  end
  local function pld_off(b)
    local nb = get32(b, 48 + 4)
    local ni = get32(b, 48 + 8)
    local np = get32(b, 48 + 12)
    local na = get32(b, 48 + 16)
    local npr = get32(b, 48 + 20)
    local nc = get32(b, 48 + 24)
    local nop = get32(b, 48 + 28)
    local nprm = get32(b, 48 + 36)
    local nds = get32(b, 48 + 40)
    local nloops = get32(b, 48 + 44)
    return 48 + 44 + nb*44 + ni*28 + np*16 + na*4 + npr*4 + nc*16 +
           nop*4 + nprm + nds*8 + nloops*20, nc, npr, nloops
  end
  local src = [[return function(a) return a + 1 end]]
  local f = fresh(src)
  local blob = assert(xi.dump(f))
  check(blob:sub(1, 4) == "XIB1", "preload magic XIB1")
  eq(get32(blob, 4), 2, "preload format 2")
  eq(get32(blob, 8), 4, "preload LXIR version 4")
  local g = fresh(src)
  eq(xi.preload(g, blob), true, "preload roundtrip accepted")
  eq(xi.preload(g, blob), true, "preload same blob idempotent")
  local wg = assert(xi.compile(g))
  eq(wg(5), 6, "preloaded function M2 wrapper result")
  local g2 = fresh(src)
  local ok, err = xi.preload(g2, fixcrc(put32(blob, 0, 0xdeadbeef)))
  check(ok == nil and type(err) == "string" and #err > 0,
        "preload bad magic rejected")
  local g3 = fresh(src)
  local trunc = blob:sub(1, #blob - 1)
  ok, err = xi.preload(g3, trunc)
  check(ok == nil and type(err) == "string", "preload truncated rejected")
  local g3b = fresh(src)
  local badcrc = blob:sub(1, 48) .. string.char(
    bit.bxor(string.byte(blob, 49), 1)) .. blob:sub(50)
  ok, err = xi.preload(g3b, badcrc)
  check(ok == nil and type(err) == "string" and
        err:find("checksum", 1, true) ~= nil,
        "preload bad CRC rejected: " .. tostring(err))
  local g3c = fresh(src)
  local badver = put32(blob, 8, 3)
  ok, err = xi.preload(g3c, badver)
  check(ok == nil and type(err) == "string", "preload bad LXIR version rejected")
  local g3d = fresh(src)
  -- Same-shape different prototype blob must fail fingerprint/provenance.
  local other = fresh([[return function(a) return a + 2 end]])
  local otherblob = assert(xi.dump(other))
  ok, err = xi.preload(g3d, otherblob)
  check(ok == nil and type(err) == "string",
        "preload wrong prototype rejected: " .. tostring(err))
  -- A rejected preload must leave no sidecar: the valid blob still attaches.
  ok, err = xi.preload(g3d, blob)
  check(ok == true, "valid preload after rejection attaches: " .. tostring(err))

  -- Forge numeric CONST value with a valid CRC; integrated provenance must
  -- reject because lowering of the prototype has the original constant.
  local f4 = fresh(src)
  local b4 = assert(xi.dump(f4))
  local coff = 48 + 44
  local nc = get32(b4, 48 + 24)
  local nb = get32(b4, 48 + 4)
  local ni = get32(b4, 48 + 8)
  local nph = get32(b4, 48 + 12)
  local npa = get32(b4, 48 + 16)
  local npr = get32(b4, 48 + 20)
  coff = 48 + 44 + nb*44 + ni*28 + nph*16 + npa*4 + npr*4
  local forged = nil
  for i = 0, nc - 1 do
    local o = coff + i * 16
    if get32(b4, o) == 3 then
      local two = string.char(0,0,0,0,0,0,0,0x40)
      local mut = b4:sub(1, o + 8) .. two .. b4:sub(o + 17)
      forged = fixcrc(mut)
      break
    end
  end
  assert(forged, "numeric constant for provenance mutation")
  local g4 = fresh(src)
  ok, err = xi.preload(g4, forged)
  check(ok == nil and type(err) == "string" and
        err:find("does not match prototype lowering", 1, true) ~= nil,
        "forged CONST provenance rejected: " .. tostring(err))
  -- v4 defslot metadata mutation (last defslot entry) must also be rejected.
  local f5 = fresh(src)
  local b5 = assert(xi.dump(f5))
  local endoff, _, _, _ = pld_off(b5)
  local nds = get32(b5, 48 + 40)
  local nloops = get32(b5, 48 + 44)
  local dsoff = endoff - nloops * 20 - nds * 8
  local mut5 = put32(b5, dsoff, 7)
  local g5 = fresh(src)
  ok, err = xi.preload(g5, fixcrc(mut5))
  check(ok == nil and type(err) == "string",
        "forged defslot metadata rejected: " .. tostring(err))
  -- Debug line metadata is excluded from provenance equality; mutating a
  -- line field in the instruction array must remain accepted.
  local insoff = 48 + 44 + nb * 44
  local mutline = put32(b5, insoff + 24, 999)
  local g6 = fresh(src)
  ok, err = xi.preload(g6, fixcrc(mutline))
  check(ok == true, "line metadata mutation accepted: " .. tostring(err))

  -- JIT-patched bytecode normalization: warm the original loop, then dump
  -- and preload the same function. Must not fail with missing BC_LOOP.
  local loop_src = [[return function(n)
    local i=0 local s=0
    while i<n do s=s+i i=i+1 end
    return s
  end]]
  local h = fresh(loop_src)
  local before = assert(xi.dump(h))
  local wh = assert(xi.jit.compile(h))
  for _ = 1, 200 do assert(wh(5) == 10) end
  local after, derr = xi.dump(h)
  check(after ~= nil, "dump after JIT patch succeeds: " .. tostring(derr))
  if after then eq(after, before, "dump stable after JIT patch") end
  -- Warm a fresh unmarked function with the normal bytecode JIT so its
  -- BC_LOOP is patched in place, then dump/preload/compile it.
  local h3 = fresh(loop_src)
  for _ = 1, 300 do assert(h3(5) == 10) end
  local h3blob, h3err = xi.dump(h3)
  check(h3blob ~= nil, "dump JIT-patched unmarked function: " .. tostring(h3err))
  if h3blob then eq(h3blob, before, "patched dump matches canonical blob") end
  local h4 = fresh(loop_src)
  for _ = 1, 300 do assert(h4(5) == 10) end
  local okp, ep = xi.preload(h4, before)
  check(okp == true, "preload onto JIT-patched unmarked function: " .. tostring(ep))
  local h5 = fresh(loop_src)
  for _ = 1, 300 do assert(h5(5) == 10) end
  local hw5, he5 = xi.jit.compile(h5)
  check(hw5 ~= nil, "M3 compile JIT-patched unmarked function: " .. tostring(he5))
  if hw5 then
    for _ = 1, 200 do assert(hw5(5) == 10) end
  end
end

-- ---------------------------------------------------------------------------
-- M4-lift checks layered on the substantive M3 numeric-loop coverage above.
-- M3 numeric semantics and rejections are unchanged; table reads from
-- outside-loop parameter tables are now the M4 extension.
-- ---------------------------------------------------------------------------
do
  local lift_src = [[return function(t,n)
    local i=0 local s=0
    while i<n do s=s+t.x+t[1]+t[i] i=i+1 end
    return s
  end]]
  local lf = fresh(lift_src)
  local lw, lerr = xi.jit.compile(lf)
  check(lw ~= nil and lerr == nil,
        "M4 lift: table loop accepted: " .. tostring(lerr))
  if lw then
    local oracle = fresh(lift_src)
    jitmod.off(oracle)
    local lt = { [0]=1,[1]=2,[2]=3,[3]=4,[4]=5,x=10 }
    local okt = true
    for _ = 1, 160 do
      local p = { pcall(lw, lt, 5) }
      if not p[1] or p[2] ~= 75 then okt = false break end
    end
    check(okt, "M4 lift: table loop warm result")
    if jitmod.status() then
      local tr = ju.funcinfo(lf).trace
      check(tr > 0, "M4 lift: table root trace built")
      if tr > 0 then
        local ti = ju.traceinfo(tr)
        check(type(ti) == "table" and ti.linktype == "loop" and
              ti.link == tr, "M4 lift: table root loop-linked")
      end
    else
      eq(ju.funcinfo(lf).trace, 0, "M4 lift: -joff table trace zero")
      check(not jitmod.status(), "M4 lift: -joff mode active")
    end
    same_result("M4 lift: table differential", lw, oracle, A(lt, 5))
    same_result("M4 lift: table missing field differential", lw, oracle,
                A({ [0]=1,[1]=2 }, 2))
    same_result("M4 lift: table string value differential", lw, oracle,
                A({ [0]=1,[1]="2",[2]=3,x="4" }, 2))
  end
  local rb = fresh([[return function(t,n)
    local i=0 local s=0
    while i<n do s=s+t[i][1] i=i+1 end
    return s
  end]])
  local btw, bterr = xi.jit.compile(rb)
  check(btw == nil, "M5 lift: tget-result base still rejected")
  eq(bterr, M5_ERR,
     "M5 lift: tget-result base rejection message")
end

-- ---------------------------------------------------------------------------
-- M5-lift accepted shapes: these were M4 rejections and are intentionally
-- accepted by M5 (boolean carry/not, branch/PHI body, header short-circuit).
-- Keep substantive differential/compile/trace coverage rather than dropping
-- the former rejection entries. For dynamic boolean loop-carried PHIs the M5
-- contract allows either a valid loop-linked trace or a clean no-trace path
-- (clean abort, or deferred trace start when LuaJIT's 64-slot hashed hotcount
-- was left high by earlier corpus cases) without mutating bytecode or results;
-- all paths must preserve exact differential results and truthful stats.
-- ---------------------------------------------------------------------------
do
  local accepts = {
    { "not", [[return function(n)
      local i=0 local b=false
      while i<n do b=not b i=i+1 end return b
    end]], A(3) },
    { "boolean_phi", [[return function(n)
      local i=0 local b=true
      while i<n do b=(i==0) i=i+1 end return b
    end]], A(3) },
    { "branch_body", [[return function(n)
      local i=0 local s=0
      while i<n do if i==1 then s=s+1 end i=i+1 end return s
    end]], A(3) },
    { "short_circuit", [[return function(n)
      local i=0 local s=0
      while i%4~=0 or i==0 do s=s+i i=i+1 end return s
    end]], A(3) },
  }
  for _, c in ipairs(accepts) do
    local label, src, args = c[1], c[2], c[3]
    local f = fresh(src)
    local oracle = fresh(src); jitmod.off(oracle)
    local bc0, dump0 = bc_snapshot(f), string.dump(f)
    local m2_0 = m2_copy()
    local js0 = jit_stats()
    local w, err = xi.jit.compile(f)
    check(w ~= nil and err == nil,
          "M5 lift accept " .. label .. " compile")
    local js1 = jit_stats()
    eq(js1.compile_attempts, js0.compile_attempts + 1,
       "M5 lift accept " .. label .. " attempts")
    eq(js1.compile_rejections, js0.compile_rejections,
       "M5 lift accept " .. label .. " not rejected")
    check(bc_equal(bc_snapshot(f), bc0),
          "M5 lift accept " .. label .. " bytecode untouched at compile")
    eq(string.dump(f), dump0,
       "M5 lift accept " .. label .. " dump untouched at compile")
    local m2ok, m2why = m2_equal(m2_copy(), m2_0)
    check(m2ok, "M5 lift accept " .. label .. " M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
    if w then
      local want = capture(oracle, args)
      local warmok = true
      for _ = 1, 180 do
        if capture(w, args) ~= want then warmok = false break end
      end
      check(warmok, "M5 lift accept " .. label .. " warm differential")
      same_result("M5 lift accept " .. label .. " cold differential",
                  w, oracle, args)
      local m2ok2, m2why2 = m2_equal(m2_copy(), m2_0)
      check(m2ok2, "M5 lift accept " .. label .. " warm M2 stats untouched" ..
                   (m2why2 and (" (" .. m2why2 .. ")") or ""))
      if label == "boolean_phi" then
        if jitmod.status() then
          local tr = ju.funcinfo(f).trace
          local js2 = xi.jit.stats()
          local trace_path = tr > 0
          local stats_ok, artifact_ok
          if trace_path then
            local ti = ju.traceinfo(tr)
            local link_ok = type(ti) == "table" and ti.linktype == "loop" and
                            ti.link == tr
            local after = bc_snapshot(f)
            local changed = {}
            for pc = 1, #bc0 do
              if after[pc] ~= bc0[pc] then changed[#changed + 1] = pc end
            end
            local patch_ok = (#changed == 1 and
                              bit.band(bc0[changed[1]], 0xff) == 85 and
                              bit.band(after[changed[1]], 0xff) == 87)
            stats_ok = js2.trace_built > js1.trace_built and
                       js2.trace_aborts >= js1.trace_aborts
            artifact_ok = link_ok and patch_ok
          else
            stats_ok = js2.trace_built == js1.trace_built and
                       js2.trace_aborts >= js1.trace_aborts
            artifact_ok = bc_equal(bc_snapshot(f), bc0) and
                          string.dump(f) == dump0
          end
          check(stats_ok,
                "M5 lift accept boolean_phi trace-or-clean stats")
          check(artifact_ok,
                "M5 lift accept boolean_phi valid trace or clean no-trace artifacts")
        else
          eq(ju.funcinfo(f).trace, 0,
             "M5 lift accept boolean_phi -joff no trace")
          check(not jitmod.status(),
                "M5 lift accept boolean_phi -joff mode active")
        end
      elseif label == "short_circuit" then
        if jitmod.status() then
          local tr = ju.funcinfo(f).trace
          check(tr > 0, "M5 lift accept short_circuit root trace built")
          if tr > 0 then
            local ti = ju.traceinfo(tr)
            check(type(ti) == "table" and ti.linktype == "loop" and
                  ti.link == tr,
                  "M5 lift accept short_circuit root trace loop-linked")
          end
        else
          eq(ju.funcinfo(f).trace, 0,
             "M5 lift accept short_circuit -joff no trace")
          check(not jitmod.status(),
                "M5 lift accept short_circuit -joff mode active")
        end
      end
    end
  end
end

if failures == 0 then
  print("PASS xi_ssa_m3_diff checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_ssa_m3_diff checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
