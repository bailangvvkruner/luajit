-- LuaJIT v3 XI-SSA M5: branch/PHI control flow in XI-built numeric-loop
-- root traces. Covers API/stats isolation, accepted branch/PHI/short-circuit
-- shapes, exact M5 rejection messages, genuine branch/table trace evidence,
-- guard exits and bytecode-PC snapshots, boolean/table clean aborts,
-- serialization/preload metadata, lifecycle and -joff. Deterministic stdout
-- (PASS/FAIL only). Pure Lua 5.1/LuaJIT syntax.

local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")
local unpack_fn = unpack or table.unpack

local maininfo = debug.getinfo(1, "f")
local mainfn = maininfo and maininfo.func
if mainfn then jitmod.off(mainfn) end
local jit_on = jitmod.status()

local M5_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local PROTO_ERR = "prototype has unsupported flags for M8 JIT"

local checks, failures = 0, 0
local MAX_FAIL_PRINT = 80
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
-- API, selftest and v4 stats shape
-- ---------------------------------------------------------------------------
do
  eq(type(xi.jit), "table", "xi.jit table")
  eq(type(xi.jit.compile), "function", "xi.jit.compile")
  eq(type(xi.jit.stats), "function", "xi.jit.stats")
  eq(type(xi.jit.statsreset), "function", "xi.jit.statsreset")
  check(jitmod.xi == xi, "jit.xi module identity")
  check(jitmod.xi.jit == xi.jit, "jit.xi.jit table identity")
  check(xi._verify_selftest() == true, "M5 verifier selftest")
  jitstats_shape("initial")
  xi.jit.statsreset()
  local z = jitstats_shape("reset")
  eq(z.compile_attempts, 0, "reset attempts")
  eq(z.compile_rejections, 0, "reset rejections")
  eq(z.trace_built, 0, "reset trace_built")
  eq(z.trace_aborts, 0, "reset trace_aborts")

  local a = xi.jit.compile(42)
  local b, e = xi.jit.compile(print)
  local c, d = xi.jit.compile()
  check(a == nil and e == "expected a Lua function" and c == nil and
        d == "expected a Lua function", "non-function rejection")
  local s = xi.jit.stats()
  eq(s.compile_attempts, 3, "non-function attempts")
  eq(s.compile_rejections, 3, "non-function rejections")
end

-- ---------------------------------------------------------------------------
-- Accepted M5 shapes: compile, warm to a real root trace and differential
-- ---------------------------------------------------------------------------
-- Test-side isolation for LuaJIT's global 64-slot hashed hotcount table.
-- jit.flush()/jit.mod.flush() clear traces and penalty entries but not the
-- hotcount array, so fresh prototypes can inherit an inflated penalty
-- hotcount and miss a trace attempt inside a short warm window. An engine
-- off->on transition resets the hotcount array (lj_dispatch_init_hotcount)
-- without touching production code or each prototype's JIT mode.
local function reset_hotcounts()
  if jit_on then
    jitmod.off()
    jitmod.on()
  end
  check(jitmod.status() == jit_on, "hotcount reset preserves JIT mode")
end
jitmod.off(reset_hotcounts)

local function compile_and_warm(label, src, args, expected, allow_clean)
  local f = fresh(src)
  local bc0 = bc_snapshot(f)
  local dump0 = string.dump(f)
  local m2_0 = m2stats_copy()
  local js0 = xi.jit.stats()
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, label .. " accepted compile: " .. tostring(err))
  if not w then return nil, nil end
  check(type(w) == "function" and w ~= f, label .. " C wrapper")
  local ok, calls = true, 0
  local function one_call()
    local p = pack(pcall(w, unpack_fn(args, 1, args.n)))
    calls = calls + 1
    return p[1] and p[2] == expected
  end
  if jit_on then reset_hotcounts() end
  for k = 1, 160 do
    if not one_call() then ok = false break end
  end
  if jit_on and ok then
    local extra = 0
    local function settled()
      if ju.funcinfo(f).trace > 0 then return true end
      if allow_clean and xi.jit.stats().trace_aborts > js0.trace_aborts then
        return true
      end
      return false
    end
    while not settled() and extra < 3840 do
      if not one_call() then ok = false break end
      extra = extra + 1
    end
  end
  check(ok, label .. " warm result")
  check(calls >= 160, label .. " warm call count")
  local m2ok, m2why = m2stats_equal(m2stats_copy(), m2_0)
  check(m2ok, label .. " M2 stats untouched" ..
               (m2why and (" (" .. m2why .. ")") or ""))
  local trace = ju.funcinfo(f).trace
  local js1 = xi.jit.stats()
  if jit_on then
    local nb = bc_snapshot(f)
    local changed = {}
    for pc = 1, #bc0 do
      if nb[pc] ~= bc0[pc] then changed[#changed + 1] = pc end
    end
    check(#nb == #bc0, label .. " bytecode length stable")
    check(#changed <= 1, label .. " at most one bytecode patch")
    if trace > 0 then
      local ti = ju.traceinfo(trace)
      check(type(ti) == "table" and ti.linktype == "loop" and
            ti.link == trace, label .. " trace loop-linked")
      check(js1.trace_built > js0.trace_built,
            label .. " trace_built counted")
      eq(#changed, 1, label .. " trace one patch site")
      if #changed == 1 then
        eq(bit.band(bc0[changed[1]], 0xff), 85,
           label .. " patch old BC_LOOP")
        eq(bit.band(nb[changed[1]], 0xff), 87,
           label .. " patch new BC_JLOOP")
      end
      check(string.dump(f) == dump0, label .. " dump stable after trace")
    elseif allow_clean then
      eq(trace, 0, label .. " clean no-trace attached zero")
      check(js1.trace_aborts > js0.trace_aborts,
            label .. " clean abort counted")
      eq(js1.trace_built, js0.trace_built,
         label .. " clean no trace built")
      if #changed == 0 then
        check(bc_equal(nb, bc0), label .. " clean bytecode unchanged")
      else
        eq(#changed, 1, label .. " clean one patch site")
        if #changed == 1 then
          eq(bit.band(bc0[changed[1]], 0xff), 85,
             label .. " clean patch old BC_LOOP")
          eq(bit.band(nb[changed[1]], 0xff), 86,
             label .. " clean patch new BC_ILOOP")
        end
      end
      check(string.dump(f) == dump0, label .. " clean dump stable")
    else
      check(false, label .. " trace built")
    end
  else
    eq(trace, 0, label .. " -joff trace zero")
    eq(js1.trace_built, js0.trace_built,
       label .. " -joff trace_built no delta")
    eq(js1.trace_aborts, js0.trace_aborts,
       label .. " -joff trace_aborts no delta")
    check(bc_equal(bc_snapshot(f), bc0), label .. " -joff bytecode unchanged")
    check(string.dump(f) == dump0, label .. " -joff dump stable")
  end
  if ok then
    local oracle = fresh(src)
    jitmod.off(oracle)
    same_result(label .. " differential", w, oracle, args)
  end
  return f, w
end
jitmod.off(compile_and_warm)

do
  xi.statsreset()
  xi.jit.statsreset()
  local tt = { a = 2, b = 3, x = 2, y = 3, z = 4,
               [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, [5] = 6 }
  local tkey = { x = 10, [1] = 2, [2] = 7 }
  local accepted = {
    { "numeric_baseline",
      [[return function(n) local i=0 local s=0
        while i<n do s=s+i i=i+1 end return s end]],
      A(10), 45 },
    { "single_arm_phi",
      [[return function(t,n,a) local i=0 local s=0
        while i<n do local x=i
          if a>0 then x=x+t[1] end
          s=s+x i=i+1 end return s end]],
      A(tt, 4, 1), 14 },
    { "body_diamond_numeric_phi",
      [[return function(t,n,a,c) local i=0 local s=0
        while i<n do local x
          if a>0 then x=t.a+t[i]+t[1] else x=t.b*t[1]+c end
          s=s+x i=i+1 end return s end]],
      A(tt, 4, 1, 5), 26 },
    { "nested_diamond_phi",
      [[return function(t,n,a,b) local i=0 local s=0
        while i<n do local x
          if a>0 then
            if b>0 then x=t.x+t[1] else x=t.y-t[1] end
          else x=t.z*t[1] end
          s=s+x i=i+1 end return s end]],
      A(tt, 3, 1, 1), 12 },
    { "boolean_phi",
      [[return function(n) local i=0 local b=true
        while i<n do b=(i==0) i=i+1 end return b end]],
      A(5), false },
    { "boolean_phi_diamond",
      [[return function(t,n,a) local i=0 local hits=0 local b=true
        while i<n do
          if a>0 then b=true else b=false end
          if b then hits=hits+t.x+t[1] else hits=hits-1 end
          i=i+1
        end return hits,b,i end]],
      A(tt, 4, 1), 16 },
    { "boolean_not_phi_branch",
      [[return function(t,n,a) local i=0 local s=0 local b=true
        while i<n do
          if a>0 then b=true else b=false end
          if not b then s=s+t[1] else s=s-t[1] end
          i=i+1
        end return s,b,i end]],
      A(tt, 4, 1), -8 },
    { "header_short_circuit_and",
      [[return function(n,lim) local i=0 local s=0
        while i<n and lim>i do s=s+i i=i+1 end return s end]],
      A(6, 10), 15 },
    { "header_short_circuit_and_arith",
      [[return function(n) local i=0 local s=0
        while i<n and s<n*n do s=s+i i=i+1 end return s end]],
      A(10), 45 },
    { "header_short_circuit_or",
      [[return function(n,lim) local i=0 local s=0
        while i<n or i<lim do s=s+i i=i+1 end return s end]],
      A(2, 5), 10 },
    { "body_short_circuit_and_or",
      [[return function(t,n,a,b,c) local i=0 local s=0
        while i<n do local x
          if a>0 and b>0 then x=t.a+t[1]+t[i]
          elseif c>0 or a>0 then x=t.b-t[1]
          else x=t.z*t[1] end
          s=s+x i=i+1
        end return s end]],
      A(tt, 4, 1, 1, 0), 26 },
    { "table_loads_in_arms",
      [[return function(t,n,a) local i=0 local s=0
        while i<n do
          if a>0 then s=s+t.a+t[1] else s=s+t.b+t[1] end
          i=i+1
        end return s end]],
      A(tt, 4, 1), 16 },
    { "equality_lt_branch_phi",
      [[return function(t,n,lim,cut) local i=0 local s=0 local b=false
        while i<n do
          if i==lim then b=true s=s+t.x+t[1]
          elseif i<cut then b=false s=s+t.y+t[1]
          else b=false s=s-t.z+t[1] end
          i=i+1
        end return s,b,i end]],
      A(tt, 4, 2, 1), 5, true },
    { "short_circuit_branch_phi",
      [[return function(t,n,a,b,c) local i=0 local s=0 local bval=false
        while i<n do
          if a>0 and b>0 then bval=true s=s+t.x+t[1]
          elseif c>0 or a<0 then bval=false s=s-t.y+t[1]
          else bval=false s=s+t.z+t[1] end
          i=i+1
        end return s,bval,i end]],
      A(tt, 4, 0, 0, 0), 24 },
    { "branch_table_alias_multi",
      [[return function(a,b,n,flag,k) local u=a local i=0 local s=0
        while i<n do
          if flag>0 then s=s+u[k]+u[1] else s=s+b.x+b[1] end
          i=i+1
        end return s,i end]],
      A({ x=10, [1]=2, [2]=7 }, { x=5, [1]=2 }, 4, 1, 2), 36 },
    { "table_phi_multi_alias",
      [[return function(t,n) local u=t local i=0 local s=0
        while i<n do
          if i%2==0 then s=s+u[i] else s=s+t[i] end
          i=i+1
        end return s end]],
      A({ [0]=1, [1]=2, [2]=3, [3]=4 }, 4), 10 },
  }
  for _, c in ipairs(accepted) do
    compile_and_warm(c[1], c[2], c[3], c[4], c[5])
  end
  local st = xi.stats()
  eq(st.compiled, 0, "M5 accepted compile leaves M2 compiled zero")
  eq(st.executed, 0, "M5 accepted warm leaves M2 executed zero")
  eq(st.fallbacks, 0, "M5 accepted warm leaves M2 fallbacks zero")
end

-- Differential edge inputs on a traced branch shape (arithmetic/comparison/
-- coercion/table errors). Runs the wrapper hot, then mutates inputs.
do
  local src = [[return function(t,n,a,c)
    local i=0 local s=0
    while i<n do
      local x
      if a>0 then x=t.a+t[i]+t[1] else x=t.b*t[1]+c end
      s=s+x i=i+1
    end
    return s,i
  end]]
  local f = fresh(src)
  local w = assert(xi.jit.compile(f))
  local base = { a=2, b=3, [0]=1, [1]=2, [2]=3, [3]=4 }
  reset_hotcounts()
  for k = 1, 180 do assert(w(base, 4, 1, 5) == 26) end
  if jit_on then check(ju.funcinfo(f).trace > 0, "edge branch trace built") end
  local oracle = fresh(src)
  jitmod.off(oracle)
  local cases = {
    A(base, 0, 1, 5), A(base, 1, 1, 5), A(base, 4, -1, 5),
    A(base, 4, 0/0, 5), A(base, 4, -0.0, 5), A(base, 4, 1, -0.0),
    A(base, 4, 1, math.huge), A(base, 4, 1, 0/0),
    A(base, 4, 1, "5"), A(base, 4, 1, "bad"), A(base, 4, 1, nil),
    A(base, 4, "2", 5), A(base, 4, true, 5), A(base, 4, nil, 5),
    A({ a=0/0, b=3, [0]=1, [1]=2 }, 3, 1, 5),
    A({ a=-0.0, b=3, [0]=1, [1]=2 }, 3, 1, 5),
    A({ a="2", b=3, [0]=1, [1]=2 }, 3, 1, 5),
    A({ a="bad", b=3, [0]=1, [1]=2 }, 3, 1, 5),
    A({ a=true, b=3, [0]=1, [1]=2 }, 3, 1, 5),
    A({ a=2, b="2", [0]=1, [1]=2 }, 3, -1, 5),
    A({ a=2, b="bad", [0]=1, [1]=2 }, 3, -1, 5),
    A({ a=2, b=nil, [0]=1, [1]=2 }, 3, -1, 5),
    A({ a=2, b=3, [0]=1, [1]="2" }, 3, 1, 5),
    A({ a=2, b=3, [0]=1, [1]=nil }, 3, 1, 5),
    A(nil, 3, 1, 5), A(base, "4", 1, 5), A(base, true, 1, 5),
    A(base, nil, 1, 5)
  }
  for i = 1, #cases do
    same_result("branch edge[" .. i .. "]", w, oracle, cases[i])
  end
  local sw = capture(w, cases[#cases])
  check(sw == capture(oracle, cases[#cases]),
        "branch edge final repeat differential")
end

-- Boolean toggle loop carry: accepted compile, exact differential, clean
-- trace behavior without forcing trace creation.
do
  local src = [[return function(t,n)
    local i=0 local s=0 local b=false
    while i<n do
      b=not b
      if b then s=s+t[1] else s=s-t[1] end
      i=i+1
    end
    return s,b,i
  end]]
  local f = fresh(src)
  local orig_bc = bc_snapshot(f)
  local orig_dump = string.dump(f)
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, "boolean toggle accepted compile: " ..
                                   tostring(err))
  if w then
    local t = { [1] = 2 }
    local oracle = fresh(src)
    jitmod.off(oracle)
    local js_t0 = xi.jit.stats()
    reset_hotcounts()
    for k = 1, 140 do
      same_result("boolean toggle warm[" .. k .. "]", w, oracle, A(t, 4))
    end
    local tr = ju.funcinfo(f).trace
    local js_t1 = xi.jit.stats()
    if jit_on and tr > 0 then
      check(js_t1.trace_built > js_t0.trace_built,
            "boolean toggle trace_built counted")
      local nb = bc_snapshot(f)
      local changed = {}
      for pc = 1, #orig_bc do
        if nb[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc end
      end
      eq(#changed, 1, "boolean toggle one patch site")
      if #changed == 1 then
        eq(bit.band(orig_bc[changed[1]], 0xff), 85,
           "boolean toggle patch old BC_LOOP")
        eq(bit.band(nb[changed[1]], 0xff), 87,
           "boolean toggle patch new BC_JLOOP")
      end
      for _, args in ipairs({
        A(t, 0), A(t, 1), A(t, 2), A(t, 4), A(t, 5), A(t, 3.5),
        A(t, -1), A(t, 0/0), A(t, "4"), A(t, true), A(t, nil),
        A({ [1] = "2" }, 3), A({ [1] = nil }, 2), A(nil, 2)
      }) do
        same_result("boolean toggle traced differential", w, oracle, args)
      end
    else
      check(bc_equal(bc_snapshot(f), orig_bc),
            "boolean toggle clean abort bytecode unchanged")
      check(string.dump(f) == orig_dump,
            "boolean toggle clean abort dump unchanged")
      eq(tr, 0, "boolean toggle clean abort trace zero")
      if jit_on then
        check(js_t1.trace_aborts > js_t0.trace_aborts,
              "boolean toggle clean abort counted")
        eq(js_t1.trace_built, js_t0.trace_built,
           "boolean toggle clean no trace built")
      end
      for _, args in ipairs({ A(t, 0), A(t, 1), A(t, 4), A(t, 5),
                              A(t, "4"), A(t, true), A(nil, 2) }) do
        same_result("boolean toggle abort differential", w, oracle, args)
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Rejected shapes, exact M5 message, stats/bytecode/dump/M2 isolation
-- ---------------------------------------------------------------------------
do
  local rejects = {
    { "upvalue",
      [[local u=1 return function(n) local i=0 local s=0
        while i<n do s=s+u i=i+1 end return s end]], M5_ERR },
    { "call",
      [[local function id(x) return x end
        return function(n) local i=0 local s=0
        while i<n do s=s+id(i) i=i+1 end return s end]], M5_ERR },
    { "branch_with_call",
      [[local function id(x) return x end
        return function(n,a) local i=0 local s=0
        while i<n do if a>0 then s=s+id(i) else s=s+i end i=i+1 end
        return s end]], M5_ERR },
    { "alloc_tnew",
      [[return function(n) local i=0
        while i<n do local t={} i=i+1 end return i end]], M5_ERR },
    { "alloc_tdup",
      [[return function(n) local i=0
        while i<n do local t={1,2} i=i+1 end return i end]], M5_ERR },
    { "branch_with_alloc",
      [[return function(n,a) local i=0
        while i<n do if a>0 then local t={} end i=i+1 end
        return i end]], M5_ERR },
    { "store_value_string",
      [[return function(n) local u={} local i=0
        while i<n do u[1]="x" i=i+1 end return u end]], M5_ERR },
    { "store_value_table",
      [[return function(n) local u={} local i=0
        while i<n do u[1]={} i=i+1 end return u end]], M5_ERR },
    { "store_dynamic_key",
      [[return function(t,n) local i=0 local s=0
        while i<n do t[i+1]=i s=s+i i=i+1 end return s end]], M5_ERR },
    { "table_phi_loop",
      [[return function(a,b,n) local u=a local i=0 local s=0
        while i<n do s=s+u[i] u=b i=i+1 end return s end]], M5_ERR },
    { "tget_result_base",
      [[return function(t,n) local i=0 local s=0
        while i<n do s=s+t[i][1] i=i+1 end return s end]], M5_ERR },
    { "tget_result_carried",
      [[return function(t,n) local i=0 local x=0
        while i<n do x=t[i] i=i+1 end return x end]], M5_ERR },
    { "dynamic_key_expr",
      [[return function(t,n) local i=0 local s=0
        while i<n do s=s+t[i+1] i=i+1 end return s end]], M5_ERR },
    { "string_variable_key",
      [[return function(t,n) local s="x" local i=0 local r=0
        while i<n do r=r+t[s] i=i+1 end return r end]], M5_ERR },
    { "boolean_key",
      [[return function(t,n) local i=0 local r=0
        while i<n do r=r+t[true] i=i+1 end return r end]], M5_ERR },
    { "nil_key",
      [[return function(t,n) local i=0 local r=0
        while i<n do r=r+t[nil] i=i+1 end return r end]], M5_ERR },
    { "tget_result_equality",
      [[return function(t,n) local i=0 local r=0
        while t[i] == 1 do r=r+i i=i+1 end return r end]], M5_ERR },
    { "nested_loop",
      [[return function(n) local i=0 local s=0
        while i<n do local j=0 while j<2 do s=s+j j=j+1 end i=i+1 end
        return s end]], M5_ERR },
    { "nested_loop_in_branch",
      [[return function(n,a) local i=0 local s=0
        while i<n do if a>0 then local j=0
          while j<2 do s=s+j j=j+1 end end i=i+1 end return s end]],
      M5_ERR },
    { "two_loops",
      [[return function(n) local i=0 local s=0
        while i<n do s=s+i i=i+1 end
        local j=0 while j<n do s=s+j j=j+1 end return s end]], M5_ERR },
    { "return_in_loop",
      [[return function(n) local i=0 local s=0
        while i<n do if i==2 then return s end s=s+i i=i+1 end
        return s end]], M5_ERR },
    { "string_concat",
      [[return function(n) local i=0 local s=0
        while i<n do s=s.."x" i=i+1 end return s end]], nil },
    { "length",
      [[return function(t,n) local i=0 local r=0
        while i<n do r=r+#t i=i+1 end return r end]], nil },
    { "for_loop",
      [[return function(n) local s=0
        for i=1,n do s=s+i end return s end]], nil },
    { "global_read",
      [[return function(n) local i=0 local s=0
        while i<n do s=s+_G i=i+1 end return s end]], nil },
    { "vararg",
      [[return function(n,...) local i=0 local s=0
        while i<n do s=s+i i=i+1 end return s end]], PROTO_ERR },
    { "child_proto",
      [[return function(n)
        local function inner() return n end
        local i=0 local s=0
        while i<n do s=s+i i=i+1 end return s end]], PROTO_ERR },
  }
  local function reject_loop_body(f)
    for k = 1, 120 do pcall(f, 3) end
  end
  jitmod.off(reject_loop_body)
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
    eq(js1.trace_built, js0.trace_built,
       "reject " .. label .. ": no trace built")
    check(bc_equal(bc_snapshot(f), orig_bc),
          "reject " .. label .. ": bytecode untouched")
    check(string.dump(f) == orig_dump,
          "reject " .. label .. ": dump untouched")
    local same, why = m2stats_equal(m2stats_copy(), m2before)
    check(same, "reject " .. label .. ": M2 stats untouched" ..
                 (why and (" (" .. why .. ")") or ""))
    reject_loop_body(f)
    eq(xi.jit.stats().trace_built, js1.trace_built,
       "reject " .. label .. ": no XI trace built after calls")
  end

  -- M6 accepts raw stores to outside-loop local/parameter tables.
  do
    local accepted = {
      { "table_store_local", [[return function(t,n) local u={} local i=0 local s=0
        while i<n do u[1]=i s=s+u[1] i=i+1 end return s end]], A(10) },
      { "table_store_param", [[return function(t,n) local i=0 local r=0
        while i<n do t[1]=i r=r+t[1] i=i+1 end return r end]], A({}, 10) },
      { "branch_with_store", [[return function(t,n,a) local u={} local i=0 local s=0
        while i<n do if a>0 then u[1]=i end s=s+i i=i+1 end
        return s end]], A({}, 10, 1) },
    }
    for _, c in ipairs(accepted) do
      local label, src, args = c[1], c[2], c[3]
      local f = fresh(src)
      local bc0 = bc_snapshot(f)
      local dump0 = string.dump(f)
      local m2_0 = m2stats_copy()
      local js0 = xi.jit.stats()
      local w, err = xi.jit.compile(f)
      check(w ~= nil and err == nil,
            "M6 accepted " .. label .. ": " .. tostring(err))
      local js1 = xi.jit.stats()
      eq(js1.compile_attempts, js0.compile_attempts + 1,
         "M6 accepted " .. label .. " attempts")
      eq(js1.compile_rejections, js0.compile_rejections,
         "M6 accepted " .. label .. " no rejection")
      check(bc_equal(bc_snapshot(f), bc0) and string.dump(f) == dump0,
            "M6 accepted " .. label .. " compile leaves bytecode/dump")
      local same, why = m2stats_equal(m2stats_copy(), m2_0)
      check(same, "M6 accepted " .. label .. " M2 stats untouched" ..
                   (why and (" (" .. why .. ")") or ""))
      if w then
        local oracle = fresh(src)
        jitmod.off(oracle)
        same_result("M6 accepted " .. label .. " differential",
                    w, oracle, args)
      end
    end
  end

  local f = fresh([[return function(a,b) return a+b end]])
  local mw = assert(xi.compile(f))
  local before_bc = bc_snapshot(f)
  local before_dump = string.dump(f)
  local m2before = m2stats_copy()
  local w, err = xi.jit.compile(f)
  check(w == nil and err == M5_ERR, "M2 non-loop shape rejected")
  check(bc_equal(bc_snapshot(f), before_bc) and
        string.dump(f) == before_dump,
        "M2 shape rejection leaves bytecode/dump untouched")
  local same, why = m2stats_equal(m2stats_copy(), m2before)
  check(same, "M2 shape rejection leaves M2 stats untouched" ..
               (why and (" (" .. why .. ")") or ""))
  eq(mw(2, 3), 5, "M2 wrapper still works after JIT rejection")
end

-- ---------------------------------------------------------------------------
-- Genuine XI branch/table trace evidence, snapshots and guard exits
-- ---------------------------------------------------------------------------
local TRACE_SRC = [[return function(t,n,a)
  local i=0 local s=0
  while i<n do
    if a>0 then s=s+t.a+t[i]+t[1] else s=s+t.b+t[1] end
    i=i+1
  end
  return s
end]]
local TRACE_T = { a=2, b=3, [0]=1, [1]=2, [2]=3, [3]=4, [4]=5, [5]=6 }

do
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
  allowed[69] = true; allowed[71] = true; allowed[91] = true
  jitmod.off(function() end)

  xi.statsreset()
  xi.jit.statsreset()
  local f = fresh(TRACE_SRC)
  local orig_bc = bc_snapshot(f)
  local orig_dump = string.dump(f)
  local m2before = m2stats_copy()
  local w = assert(xi.jit.compile(f))
  local ok = true
  reset_hotcounts()
  for k = 1, 220 do
    if w(TRACE_T, 5, 1) ~= 35 then ok = false break end
  end
  check(ok, "trace evidence warm result")
  local js = jitstats_shape("trace evidence")
  eq(js.compile_attempts, 1, "trace evidence attempts")
  eq(js.compile_rejections, 0, "trace evidence rejections")
  if jit_on then
    eq(js.trace_built, 1, "trace evidence trace_built")
    eq(js.trace_aborts, 0, "trace evidence trace_aborts")
  else
    eq(js.trace_built, 0, "-joff trace evidence built zero")
    eq(js.trace_aborts, 0, "-joff trace evidence aborts zero")
  end
  local same, why = m2stats_equal(m2stats_copy(), m2before)
  check(same, "trace evidence M2 stats untouched" ..
               (why and (" (" .. why .. ")") or ""))
  local trace = ju.funcinfo(f).trace
  if jit_on then
    check(trace > 0, "XI branch trace number")
    local changed = {}
    local new_bc = bc_snapshot(f)
    for pc = 1, #orig_bc do
      if new_bc[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc end
    end
    eq(#changed, 1, "exactly one bytecode patch site")
    local loop_pc = #changed == 1 and (changed[1] - 1) or -1
    check(loop_pc >= 0, "patched loop PC located")
    if loop_pc >= 0 then
      eq(bit.band(orig_bc[loop_pc + 1], 0xff), 85,
         "original patch site is BC_LOOP")
      eq(bit.band(new_bc[loop_pc + 1], 0xff), 87,
         "patched site is BC_JLOOP")
    end
    local ti = ju.traceinfo(trace)
    check(type(ti) == "table", "traceinfo table")
    if type(ti) == "table" then
      eq(ti.linktype, "loop", "branch root trace linktype loop")
      eq(ti.link, trace, "branch root trace self-link")
      check(ti.nins > 0, "branch trace has IR instructions")
      check(ti.nexit >= 5, "branch trace has entry/table/branch/exit snapshots")
      local nloop, nphi, ncmpguard = 0, 0, 0
      local nsload_num, nsload_tab, nfload_meta, nmeta_eq = 0, 0, 0, 0
      local naref, naload, nhrefk, nhref, nhload, nabc, nconv = 0, 0, 0, 0, 0, 0, 0
      local narith = 0
      local bad = 0
      local meta_refs = {}
      for i = 1, ti.nins do
        local m, ot, op1, op2 = ju.traceir(trace, i)
        local op = math.floor(ot / 256)
        local typ = ot % 256
        local base = bit.band(typ, 0x1f)
        local guard = bit.band(typ, 0x80) ~= 0
        if not allowed[op] then bad = bad + 1 end
        if op == 17 then nloop = nloop + 1 end
        if op == 19 then nphi = nphi + 1 end
        if op == 71 then
          check(guard, "branch trace SLOAD guard at IR " .. i)
          if base == 14 then nsload_num = nsload_num + 1 end
          if base == 11 then nsload_tab = nsload_tab + 1 end
        elseif op == 69 and op2 == 5 then
          nfload_meta = nfload_meta + 1
          meta_refs[i] = true
          eq(base, 11, "branch trace FLOAD TAB_META typed TAB")
        elseif op == 8 and guard and base == 11 then
          if meta_refs[op1] or meta_refs[op2] then nmeta_eq = nmeta_eq + 1 end
        elseif op == 56 then naref = naref + 1
        elseif op == 66 then
          naload = naload + 1
          check(guard, "branch trace ALOAD guarded at IR " .. i)
        elseif op == 57 then nhrefk = nhrefk + 1
        elseif op == 58 then nhref = nhref + 1
        elseif op == 67 then
          nhload = nhload + 1
          check(guard, "branch trace HLOAD guarded at IR " .. i)
        elseif op == 10 then
          nabc = nabc + 1
          check(guard, "branch trace ABC guard at IR " .. i)
        elseif op == 91 then nconv = nconv + 1
        elseif op >= 41 and op <= 47 then narith = narith + 1
        end
        if op >= 0 and op <= 9 and guard then ncmpguard = ncmpguard + 1 end
      end
      eq(bad, 0, "branch trace only allowed IR ops")
      eq(nloop, 1, "branch trace exactly one IR_LOOP")
      check(nphi >= 2, "branch trace loop-carried PHIs")
      check(ncmpguard >= 2, "branch trace header+branch comparison guards")
      check(nsload_num >= 2, "branch trace typed numeric SLOADs")
      check(nsload_tab >= 1, "branch trace typed TAB SLOAD")
      check(nfload_meta >= 1, "branch trace FLOAD TAB_META guard")
      check(nmeta_eq >= 1, "branch trace EQ null metatable guard")
      check(naref >= 1 and naload >= 1, "branch trace raw AREF/ALOAD")
      check((nhrefk >= 1 or nhref >= 1) and nhload >= 1,
            "branch trace raw HREFK/HREF/HLOAD")
      check(nabc >= 1, "branch trace ABC bounds guard")
      check(nconv >= 1, "branch trace numeric index conversion")
      check(narith >= 1, "branch trace numeric arithmetic")
      local mc = ju.tracemc(trace)
      check(type(mc) == "string" and #mc > 0, "non-empty branch mcode")

      local table_pcs, ret_pc = {}, nil
      for pc = 0, #orig_bc - 1 do
        local op = bit.band(orig_bc[pc + 1], 0xff)
        if op == 56 or op == 57 or op == 58 then
          table_pcs[#table_pcs + 1] = pc
        end
        if op == 73 or op == 74 or op == 75 or op == 76 then ret_pc = pc end
      end
      check(#table_pcs >= 3, "located branch table source PCs")
      local snap_pos, snaps, entry_seen, exit_seen = {}, 0, false, false
      local table_seen = 0
      for sn = 0, ti.nexit - 1 do
        local s, pos = ju.tracesnap(trace, sn, true)
        if type(s) == "table" then
          snaps = snaps + 1
          check(type(pos) == "number" and pos >= 0 and pos < #orig_bc,
                "branch snapshot PC in bytecode range")
          check(pos ~= loop_pc, "branch snapshot PC not patched BC_JLOOP")
          snap_pos[pos] = true
          if pos == loop_pc + 1 then entry_seen = true end
          if ret_pc and pos == ret_pc then exit_seen = true end
        end
      end
      check(snaps >= 5, "multiple valid branch snapshots")
      check(entry_seen, "branch loop-entry snapshot present")
      for _, pc in ipairs(table_pcs) do
        if snap_pos[pc] then table_seen = table_seen + 1 end
      end
      check(table_seen >= 3, "branch snapshots at traced-arm table PCs")
      if ret_pc then check(exit_seen, "branch exit/return snapshot present") end
    end
    check(string.dump(f) == orig_dump, "branch dump stable after trace build")

    -- Zero-trip calls must not build traces or side traces.
    local fz = fresh(TRACE_SRC)
    local wz = assert(xi.jit.compile(fz))
    local c0 = ju.stats().compiled
    local zb = xi.jit.stats().trace_built
    local za = xi.jit.stats().trace_aborts
    for k = 1, 500 do assert(wz(TRACE_T, 0, 1) == 0) end
    eq(ju.stats().compiled, c0, "branch zero-trip no side/root traces")
    eq(xi.jit.stats().trace_built, zb, "branch zero-trip no XI built")
    eq(xi.jit.stats().trace_aborts, za, "branch zero-trip no XI aborts")
    eq(ju.funcinfo(fz).trace, 0, "branch zero-trip no attached trace")

    -- Branch guard exit: opposite arm and repeated progress.
    local oracle = fresh(TRACE_SRC)
    jitmod.off(oracle)
    local want_else = capture(oracle, A(TRACE_T, 4, -1))
    local js0 = xi.jit.stats()
    local st0 = ju.stats()
    local okrep = true
    for k = 1, 260 do
      if capture(w, A(TRACE_T, 4, -1)) ~= want_else then
        okrep = false break
      end
    end
    check(okrep, "branch guard exit repeated progress")
    eq(xi.jit.stats().trace_built, js0.trace_built,
       "branch guard exits build no XI traces")
    eq(xi.jit.stats().trace_aborts, js0.trace_aborts,
       "branch guard exits abort no XI traces")
    eq(ju.stats().compiled, st0.compiled,
       "branch guard exits build no side traces")
    eq(ju.funcinfo(f).trace, trace, "branch root trace stays attached")
    local tim = ju.traceinfo(trace)
    check(type(tim) == "table" and tim.linktype == "loop" and tim.link == trace,
          "branch root trace stays loop-linked")
  else
    eq(trace, 0, "-joff branch trace zero")
    for k = 1, 120 do
      if w(TRACE_T, 5, 1) ~= 35 then check(false, "-joff branch warm") break end
    end
    eq(xi.jit.stats().trace_built, 0, "-joff branch no trace built")
    eq(xi.jit.stats().trace_aborts, 0, "-joff branch no trace aborts")
  end
end

-- ---------------------------------------------------------------------------
-- Boolean/short-circuit trace evidence
-- ---------------------------------------------------------------------------
do
  local bsrc = [[return function(t,n,a)
    local i=0 local s=0 local b=true
    while i<n do
      if a>0 then b=true else b=false end
      if b then s=s+t.x else s=s-1 end
      i=i+1
    end
    return s,b,i
  end]]
  local bf = fresh(bsrc)
  local bw = assert(xi.jit.compile(bf))
  reset_hotcounts()
  for k = 1, 200 do assert(bw({ x=2 }, 4, 1) == 8) end
  local hsrc = [[return function(n,lim)
    local i=0 local s=0
    while i<n and lim>i do s=s+i i=i+1 end
    return s,i
  end]]
  local hf = fresh(hsrc)
  local hw = assert(xi.jit.compile(hf))
  reset_hotcounts()
  for k = 1, 200 do assert(hw(6, 10) == 15) end
  if jit_on then
    local btrace = ju.funcinfo(bf).trace
    check(btrace > 0, "boolean PHI branch trace attached")
    local bti = ju.traceinfo(btrace)
    check(type(bti) == "table" and bti.linktype == "loop" and
          bti.link == btrace, "boolean PHI branch trace loop-linked")
    if type(bti) == "table" then
      local nloop = 0
      for i = 1, bti.nins do
        local m, ot = ju.traceir(btrace, i)
        if math.floor(ot / 256) == 17 then nloop = nloop + 1 end
      end
      eq(nloop, 1, "boolean PHI trace one IR_LOOP")
    end
    local htrace = ju.funcinfo(hf).trace
    check(htrace > 0, "short-circuit header trace attached")
    local hti = ju.traceinfo(htrace)
    check(type(hti) == "table" and hti.linktype == "loop" and
          hti.link == htrace, "short-circuit header trace loop-linked")
    if type(hti) == "table" then
      local nloop, ncmp = 0, 0
      for i = 1, hti.nins do
        local m, ot = ju.traceir(htrace, i)
        local op = math.floor(ot / 256)
        local typ = ot % 256
        local guard = bit.band(typ, 0x80) ~= 0
        if op == 17 then nloop = nloop + 1 end
        if op >= 0 and op <= 9 and guard then ncmp = ncmp + 1 end
      end
      eq(nloop, 1, "short-circuit trace one IR_LOOP")
      check(ncmp >= 2, "short-circuit trace comparison guards")
      local mc = ju.tracemc(htrace)
      check(type(mc) == "string" and #mc > 0,
            "short-circuit trace non-empty mcode")
    end
  else
    eq(ju.funcinfo(bf).trace, 0, "-joff boolean PHI trace zero")
    eq(ju.funcinfo(hf).trace, 0, "-joff short-circuit trace zero")
    eq(xi.jit.stats().trace_aborts, 0, "-joff short-circuit no abort")
  end
end

-- ---------------------------------------------------------------------------
-- Exact metatable fallback, __index counts, line hooks, mutation progress
-- ---------------------------------------------------------------------------
do
  local mt_src = [[return function(t,n,a)
    local i=0 local s=0
    while i<n do
      if a>0 then s=s+t.a+t[1] else s=s+t.b+t[1] end
      i=i+1
    end
    return s
  end]]
  local function base_tbl() return { a=2, b=3, [1]=2 } end
  jitmod.off(base_tbl)
  local f = fresh(mt_src)
  local w = assert(xi.jit.compile(f))
  local b0t = base_tbl()
  reset_hotcounts()
  for k = 1, 200 do assert(w(b0t, 4, 1) == 16) end
  local trace = ju.funcinfo(f).trace
  if jit_on then check(trace > 0, "meta branch trace built") end
  local js0 = xi.jit.stats()
  local mm, mmnew = 0, 0
  local mm_index = function(tt, k) mm = mm + 1 return 7 end
  local mm_newindex = function(tt, k, v) mmnew = mmnew + 1 rawset(tt, k, v) end
  jitmod.off(mm_index)
  jitmod.off(mm_newindex)
  local t = base_tbl()
  setmetatable(t, { __index = mm_index, __newindex = mm_newindex })
  local nochange_mm = mm
  eq(capture(w, A(t, 4, 1)), capture(fresh(mt_src), A(t, 4, 1)),
     "meta present raw differential")
  eq(mm - nochange_mm, 0, "meta present raw keys no __index")
  same_result("meta guard present differential", w, fresh(mt_src), A(t, 4, 1))

  t.a = nil
  local before = mm
  local got = capture(w, A(t, 4, 1))
  eq(mm - before, 4, "meta missing field __index once per iteration")
  eq(mmnew, 0, "meta missing field no __newindex")
  same_result("meta guard missing differential", w, fresh(mt_src), A(t, 4, 1))

  local lines = 0
  local linehook = function() lines = lines + 1 end
  jitmod.off(linehook)
  debug.sethook(linehook, "l")
  local okh, rh = pcall(w, t, 4, 1)
  debug.sethook()
  check(okh and rh == 36, "branch meta exit line-hook result")
  check(lines > 0, "line hook resumes after branch guard exit")

  local okrep = true
  for k = 1, 300 do
    if capture(w, A(t, 4, 1)) ~= got then okrep = false break end
  end
  check(okrep, "meta repeated branch exits progress")
  eq(xi.jit.stats().trace_built, js0.trace_built,
     "meta branch exits no XI build")
  eq(xi.jit.stats().trace_aborts, js0.trace_aborts,
     "meta branch exits no XI abort")
  if jit_on then
    eq(ju.funcinfo(f).trace, trace, "meta branch trace attached")
    local ti = ju.traceinfo(trace)
    check(type(ti) == "table" and ti.linktype == "loop" and ti.link == trace,
          "meta branch trace stays loop-linked")
  end

  -- Value/type/shape morphs on traced branch shape.
  local mf = fresh(mt_src)
  local mw = assert(xi.jit.compile(mf))
  reset_hotcounts()
  for k = 1, 180 do assert(mw(base_tbl(), 4, 1) == 16) end
  if jit_on then check(ju.funcinfo(mf).trace > 0, "morph branch trace built") end
  local mtr = ju.funcinfo(mf).trace
  local sb = xi.jit.stats().trace_built
  local oracle = fresh(mt_src)
  jitmod.off(oracle)
  local c1 = base_tbl(); c1[1] = 30
  check(mw(c1, 4, 1) == 4 * (2 + 30), "morph branch numeric value")
  same_result("morph branch numeric differential", mw, oracle, A(c1, 4, 1))
  c1.a = "bad"
  same_result("morph branch string error", mw, oracle, A(c1, 4, 1))
  c1.a = nil
  same_result("morph branch nil error", mw, oracle, A(c1, 4, 1))
  c1.a = true
  same_result("morph branch bool error", mw, oracle, A(c1, 4, 1))
  c1.a = {}
  same_result("morph branch table error", mw, oracle, A(c1, 4, 1))
  c1.a = 0/0
  same_result("morph branch nan edge", mw, oracle, A(c1, 4, 1))
  c1.a = math.huge
  same_result("morph branch inf edge", mw, oracle, A(c1, 4, 1))
  c1.a = 2
  c1[1] = nil
  same_result("morph branch missing key error", mw, oracle, A(c1, 4, 1))
  local hash = { a=2, b=3, [1]=2 }
  for k = 2, 40 do hash[k] = k end
  c1[1] = 2
  for k = 1, 220 do
    if capture(mw, A(hash, 5, -1)) ~= capture(oracle, A(hash, 5, -1)) then
      check(false, "morph branch repeated exit differential")
      break
    end
  end
  eq(xi.jit.stats().trace_built, sb, "morph branch exits build no XI trace")
  if jit_on then
    eq(ju.funcinfo(mf).trace, mtr, "morph branch root trace remains")
    local ti2 = ju.traceinfo(mtr)
    check(type(ti2) == "table" and ti2.linktype == "loop" and
          ti2.link == mtr, "morph branch root remains loop-linked")
  end
end

-- ---------------------------------------------------------------------------
-- Clean trace-build aborts for runtime nonnumeric/meta shapes (no effects)
-- ---------------------------------------------------------------------------
do
  jitmod.flush()
  reset_hotcounts()
  xi.jit.statsreset()
  -- Dead nonnumeric load in a branch arm still aborts trace build cleanly.
  local dead = [[return function(t,n)
    local i=0 local s=0
    while i<n do
      if i%2==0 then local a=t.bad else local b=t.bad end
      s=s+i i=i+1
    end
    return s
  end]]
  local df = fresh(dead)
  local dbc = bc_snapshot(df)
  local ddump = string.dump(df)
  local dw, derr = xi.jit.compile(df)
  check(dw ~= nil and derr == nil, "dead branch load accepted compile")
  if dw then
    local ok = true
    reset_hotcounts()
    for k = 1, 140 do
      if dw({ bad = "str" }, 5) ~= 10 then ok = false break end
    end
    check(ok, "dead branch load result")
    eq(ju.funcinfo(df).trace, 0, "dead branch load no trace")
    check(bc_equal(bc_snapshot(df), dbc), "dead branch load bytecode stable")
    check(string.dump(df) == ddump, "dead branch load dump stable")
    if jit_on then
      check(xi.jit.stats().trace_aborts > 0, "dead branch load abort counted")
      eq(xi.jit.stats().trace_built, 0, "dead branch load no trace built")
    else
      eq(xi.jit.stats().trace_aborts, 0, "-joff dead load no abort")
    end
    same_result("dead branch load differential", dw, fresh(dead),
                A({ bad = "str" }, 5))
  end

  -- Initial nonnumeric arm value: trace build aborts exactly, interpreter errors.
  local badarm = [[return function(t,n,a)
    local i=0 local s=0
    while i<n do
      if a>0 then s=s+t.x else s=s+t.y end
      i=i+1
    end
    return s
  end]]
  local bf = fresh(badarm)
  local bbc = bc_snapshot(bf)
  local bdump = string.dump(bf)
  local bw = assert(xi.jit.compile(bf))
  local bt = { x = "bad", y = 2 }
  local jsb = xi.jit.stats()
  local m2b = m2stats_copy()
  reset_hotcounts()
  for k = 1, 150 do pcall(bw, bt, 4, 1) end
  if jit_on then
    check(xi.jit.stats().trace_aborts > jsb.trace_aborts,
          "initial bad arm abort counted")
    eq(xi.jit.stats().trace_built, jsb.trace_built,
       "initial bad arm no trace built")
    eq(ju.funcinfo(bf).trace, 0, "initial bad arm no trace attached")
  else
    eq(xi.jit.stats().trace_aborts, jsb.trace_aborts,
       "-joff initial bad arm no abort")
    eq(ju.funcinfo(bf).trace, 0, "-joff initial bad arm no trace")
  end
  check(bc_equal(bc_snapshot(bf), bbc), "initial bad arm bytecode stable")
  check(string.dump(bf) == bdump, "initial bad arm dump stable")
  local m2ok, m2why = m2stats_equal(m2stats_copy(), m2b)
  check(m2ok, "initial bad arm M2 stats untouched" ..
               (m2why and (" (" .. m2why .. ")") or ""))
  same_result("initial bad arm differential", bw, fresh(badarm),
              A(bt, 4, 1))

  -- Initial nonnumeric branch table key: trace build aborts cleanly.
  local badkey = [[return function(t,n,k)
    local i=0 local s=0
    while i<n do
      if i%2==0 then s=s+t[k] else s=s+t[1] end
      i=i+1
    end
    return s
  end]]
  local kf = fresh(badkey)
  local kbc = bc_snapshot(kf)
  local kdump = string.dump(kf)
  local kw = assert(xi.jit.compile(kf))
  local kt = { bad = "str", [1] = 2 }
  local jsk = xi.jit.stats()
  reset_hotcounts()
  for k = 1, 140 do pcall(kw, kt, 4, "bad") end
  if jit_on then
    check(xi.jit.stats().trace_aborts > jsk.trace_aborts,
          "initial bad key abort counted")
    eq(xi.jit.stats().trace_built, jsk.trace_built,
       "initial bad key no trace built")
    eq(ju.funcinfo(kf).trace, 0, "initial bad key no trace attached")
  else
    eq(xi.jit.stats().trace_aborts, jsk.trace_aborts,
       "-joff initial bad key no abort")
    eq(ju.funcinfo(kf).trace, 0, "-joff initial bad key no trace")
  end
  check(bc_equal(bc_snapshot(kf), kbc), "initial bad key bytecode stable")
  check(string.dump(kf) == kdump, "initial bad key dump stable")
  same_result("initial bad key differential", kw, fresh(badkey),
              A(kt, 4, "bad"))
  same_result("initial bad key error differential", kw, fresh(badkey),
              A(kt, 4, "bad"))

  -- Initial metatable table: clean abort, __index exact once per missing read.
  local mcount = 0
  local mm = function(tt, k) mcount = mcount + 1 return 3 end
  jitmod.off(mm)
  local mt = { __index = mm }
  local sparse = setmetatable({}, mt)
  local mfsrc = [[return function(t,n,a)
    local i=0 local s=0
    while i<n do
      if a>0 then s=s+t.a else s=s+t.b end
      i=i+1
    end
    return s
  end]]
  local mf = fresh(mfsrc)
  local mbc = bc_snapshot(mf)
  local mdump = string.dump(mf)
  local mw = assert(xi.jit.compile(mf))
  local jsm = xi.jit.stats()
  local mbefore = mcount
  reset_hotcounts()
  for k = 1, 140 do
    local p = pack(pcall(mw, sparse, 4, -1))
    if not p[1] or p[2] ~= 12 then check(false, "initial meta result") break end
  end
  local after = mcount - mbefore
  eq(after, 140 * 4, "initial meta __index exact count")
  if jit_on then
    check(xi.jit.stats().trace_aborts > jsm.trace_aborts,
          "initial meta abort counted")
    eq(xi.jit.stats().trace_built, jsm.trace_built,
       "initial meta no trace built")
    eq(ju.funcinfo(mf).trace, 0, "initial meta no trace attached")
  else
    eq(xi.jit.stats().trace_aborts, jsm.trace_aborts,
       "-joff initial meta no abort")
    eq(ju.funcinfo(mf).trace, 0, "-joff initial meta no trace")
  end
  check(bc_equal(bc_snapshot(mf), mbc), "initial meta bytecode stable")
  check(string.dump(mf) == mdump, "initial meta dump stable")
  same_result("initial meta differential", mw, fresh(mfsrc),
              A(sparse, 4, -1))
end

-- ---------------------------------------------------------------------------
-- Serialization/preload: v4 format 2 branch blob, metadata invariants,
-- negative mutations, line-only mutation accepted
-- ---------------------------------------------------------------------------
do
  local function u32le(v)
    local b = {}
    for i = 0, 3 do
      b[#b + 1] = string.char(bit.band(bit.rshift(v, i * 8), 0xff))
    end
    return table.concat(b)
  end
  jitmod.off(u32le)
  local function get_u32(s, off)
    local a, b, c, d = string.byte(s, off + 1, off + 4)
    return a + b * 256 + c * 65536 + d * 16777216
  end
  jitmod.off(get_u32)
  local function put_u32(s, off, v)
    return s:sub(1, off) .. u32le(v) .. s:sub(off + 5)
  end
  jitmod.off(put_u32)
  local function put_u8(s, off, v)
    return s:sub(1, off) .. string.char(v) .. s:sub(off + 2)
  end
  jitmod.off(put_u8)
  local function crc32(s)
    local crc = 0xffffffff
    for i = 1, #s do
      crc = bit.bxor(crc, string.byte(s, i))
      for _ = 1, 8 do
        local lsb = bit.band(crc, 1)
        crc = bit.rshift(crc, 1)
        if lsb ~= 0 then crc = bit.bxor(crc, 0xedb88320) end
      end
    end
    return bit.bxor(crc, 0xffffffff)
  end
  local function fix_crc(blob)
    return put_u32(blob, 16, crc32(blob:sub(49)))
  end
  jitmod.off(crc32)
  jitmod.off(fix_crc)
  local function preload_reject(f, blob, label, want_substr)
    local ok, perr = xi.preload(f, blob)
    check(ok == nil, "preload reject " .. label)
    check(type(perr) == "string" and #perr > 0,
          "preload reject error string " .. label)
    if want_substr then
      check(perr:find(want_substr, 1, true) ~= nil,
            "preload reject " .. label .. " mentions " .. want_substr ..
            " (got " .. tostring(perr) .. ")")
    end
    return perr
  end
  jitmod.off(preload_reject)

  local code = TRACE_SRC
  local sf = fresh(code)
  local blob = assert(xi.dump(sf))
  eq(blob:sub(1, 4), "XIB1", "branch blob magic")
  eq(get_u32(blob, 4), 2, "branch blob format 2")
  eq(get_u32(blob, 8), 4, "branch blob LXIR version 4")
  eq(get_u32(blob, 36), 0, "branch blob serialized flags zero")
  eq(blob, assert(xi.dump(fresh(code))), "branch blob deterministic")
  eq(assert(xi.dump(sf)), blob, "branch blob repeated dump stable")

  local nb = get_u32(blob, 48 + 4)
  local ni = get_u32(blob, 48 + 8)
  local np = get_u32(blob, 48 + 12)
  local na = get_u32(blob, 48 + 16)
  local npr = get_u32(blob, 48 + 20)
  local nc = get_u32(blob, 48 + 24)
  local ndefs = get_u32(blob, 48 + 28)
  local nop = get_u32(blob, 48 + 32)
  local nds = get_u32(blob, 48 + 36)
  local numparams = get_u32(blob, 28)
  local framesize = get_u32(blob, 32)
  local blocks_off = 48 + 44
  local ioff = blocks_off + nb * 44
  local poff = ioff + ni * 28
  local paoff = poff + np * 16
  local proff = paoff + na * 4
  local coff = proff + npr * 4
  local preq_off = coff + nc * 16 + nop * 4
  local dsoff = preq_off + numparams
  local loff = dsoff + nds * 8
  check(nb >= 4, "branch blob has >=4 blocks")
  check(np >= 3, "branch blob has >=3 PHIs")
  eq(nds, ndefs, "branch blob defslots count equals defs")
  local loopflags = get_u32(blob, loff + 16)
  local looppc = get_u32(blob, loff + 8)
  local entrypc = get_u32(blob, loff + 12)
  check(loopflags ~= 0 and bit.band(loopflags, 0xfffffffc) == 0,
        "branch blob loop flags known bits only")
  check(bit.band(loopflags, 2) ~= 0, "branch blob BODY_CFG loop flag")
  eq(entrypc, looppc + 1, "branch blob entry_pc = loop_pc+1")
  local numeric = fresh([[return function(n) local i=0 local s=0
    while i<n do s=s+i i=i+1 end return s end]])
  local nblob = assert(xi.dump(numeric))
  local nb2 = get_u32(nblob, 48 + 4)
  local ni2 = get_u32(nblob, 48 + 8)
  local np2 = get_u32(nblob, 48 + 12)
  local na2 = get_u32(nblob, 48 + 16)
  local npr2 = get_u32(nblob, 48 + 20)
  local nc2 = get_u32(nblob, 48 + 24)
  local ndefs2 = get_u32(nblob, 48 + 28)
  local nop2 = get_u32(nblob, 48 + 32)
  local nds2 = get_u32(nblob, 48 + 36)
  local npar2 = get_u32(nblob, 28)
  local nlo = 48 + 44 + nb2 * 44 + ni2 * 28 + np2 * 16 + na2 * 4 +
             npr2 * 4 + nc2 * 16 + nop2 * 4 + npar2 + nds2 * 8
  eq(get_u32(nblob, nlo + 16), 1, "numeric blob SIMPLE loop flag")

  -- Preload/JIT compile/dump stability for a branch blob.
  local m2before = m2stats_copy()
  local pf = fresh(code)
  eq(xi.preload(pf, blob), true, "branch preload fresh proto")
  local same, why = m2stats_equal(m2stats_copy(), m2before)
  check(same, "branch preload leaves M2 stats untouched" ..
               (why and (" (" .. why .. ")") or ""))
  local pw = assert(xi.jit.compile(pf))
  reset_hotcounts()
  for k = 1, 180 do assert(pw(TRACE_T, 5, 1) == 35) end
  if jit_on then
    check(ju.funcinfo(pf).trace > 0, "preloaded branch trace built")
  else
    eq(ju.funcinfo(pf).trace, 0, "-joff preloaded branch trace zero")
  end
  eq(assert(xi.dump(pf)), blob, "JIT-patched branch dump stable")
  local pg = fresh(code)
  eq(xi.preload(pg, blob), true, "branch preload second fresh proto")
  local m2w = assert(xi.compile(pg))
  eq(m2w(TRACE_T, 5, 1), 35, "preloaded branch M2 wrapper result")

  -- Negative metadata mutations on branch/PHI sidecar.
  local fbi, fbo, fnph = nil, nil, nil
  for bi = 0, nb - 1 do
    local bo = blocks_off + bi * 44
    local nphis = get_u32(blob, bo + 12)
    if nphis >= 2 then fbi, fbo, fnph = bi, bo, nphis break end
  end
  check(fbi ~= nil, "branch blob has multi-PHI block")
  if fbi ~= nil then
    local p0 = poff + get_u32(blob, fbo + 8) * 16
    local p1 = p0 + 16
    local p0def = get_u32(blob, p0)
    local p0slot = get_u32(blob, p0 + 12)
    local p0args = get_u32(blob, p0 + 8)
    local p1slot = get_u32(blob, p1 + 12)
    check(p0slot ~= p1slot, "multi-PHI block has distinct slots")
    preload_reject(fresh(code), fix_crc(put_u32(blob, p1 + 12, p0slot)),
                   "duplicate PHI slot", "duplicate PHI slot")
    preload_reject(fresh(code),
                   fix_crc(put_u32(blob, p0 + 12, framesize + 1)),
                   "PHI slot out of range", "PHI slot out of range")
    local want_nargs = (get_u32(blob, fbo + 20) or 1) + 1
    if want_nargs == p0args then want_nargs = want_nargs + 1 end
    preload_reject(fresh(code), fix_crc(put_u32(blob, p0 + 8, want_nargs)),
                   "PHI arity mismatch", "PHI arity mismatch")
    local argoff = paoff + get_u32(blob, p0 + 4) * 4
    preload_reject(fresh(code),
                   fix_crc(put_u32(blob, argoff, ndefs + 5)),
                   "PHI arg out of range", "PHI arg out of range")
    if p0def < ndefs then
      local dso = dsoff + p0def * 8
      local newslot = (p0slot == 0) and 1 or 0
      if newslot >= framesize then newslot = 0 end
      if newslot == p0slot then newslot = p0slot + 1 end
      preload_reject(fresh(code), fix_crc(put_u32(blob, dso, newslot)),
                     "bad PHI defslot", "def slot metadata")
    end
  end
  preload_reject(fresh(code),
                 fix_crc(put_u32(blob, loff + 16, bit.bxor(loopflags, 2))),
                 "bad loop flags", "bad loop metadata")
  preload_reject(fresh(code),
                 fix_crc(put_u32(blob, loff + 12, entrypc + 1)),
                 "bad loop entry", "bad loop metadata")
  preload_reject(fresh(code),
                 fix_crc(put_u32(blob, loff + 8, looppc + 1)),
                 "bad loop pc", "bad loop metadata")

  local flip = nil
  for i = 0, numparams - 1 do
    local v = string.byte(blob, preq_off + i + 1)
    if v == 1 or v == 2 then
      flip = preq_off + i
      local nv = (v == 1) and 2 or 1
      preload_reject(fresh(code), fix_crc(put_u8(blob, flip, nv)),
                     "bad param guard metadata", "parameter guard metadata")
      break
    end
  end
  check(flip ~= nil, "branch blob has numeric/table paramreq byte")

  -- Forged serialized flags reject in header.
  preload_reject(fresh(code), put_u32(blob, 36, 1),
                 "forged serialized flags", "flags")

  -- Debug line-only metadata mutation remains accepted.
  local line_blob = fix_crc(put_u32(blob, ioff + 24, 777))
  local lf = fresh(code)
  eq(xi.preload(lf, line_blob), true, "branch line mutation accepted")
  local lw = assert(xi.jit.compile(lf))
  for k = 1, 160 do assert(lw(TRACE_T, 5, 1) == 35) end
  check(xi.dump(lf) ~= nil, "line-mutated branch dump readable")

  -- Failed preload target remains reusable and untouched.
  local tf = fresh(code)
  eq(xi.preload(tf, blob), true, "failed-preload target clean preload")
  local tw = assert(xi.jit.compile(tf))
  eq(tw(TRACE_T, 5, 1), 35, "failed-preload target wrapper result")
end

-- ---------------------------------------------------------------------------
-- Lifecycle, GC, deep/wide frames, -joff
-- ---------------------------------------------------------------------------
do
  local src = TRACE_SRC
  local t = TRACE_T
  xi.jit.statsreset()
  local f = fresh(src)
  local w = assert(xi.jit.compile(f))
  reset_hotcounts()
  for k = 1, 200 do assert(w(t, 5, 1) == 35) end
  local orig_dump = string.dump(f)
  if jit_on then
    local tr = ju.funcinfo(f).trace
    check(tr > 0, "lifecycle initial branch trace")
    local built = xi.jit.stats().trace_built
    jitmod.flush(f)
    eq(ju.funcinfo(f).trace, 0, "jit.flush clears branch trace")
    check(w(t, 5, 1) == 35, "jit.flush branch wrapper result")
    reset_hotcounts()
    for k = 1, 200 do assert(w(t, 5, 1) == 35) end
    check(ju.funcinfo(f).trace > 0, "jit.flush rebuilds branch trace")
    check(xi.jit.stats().trace_built > built, "jit.flush rebuild counted")

    jitmod.off(f)
    eq(ju.funcinfo(f).nojit, true, "jit.off branch nojit")
    eq(ju.funcinfo(f).trace, 0, "jit.off clears branch trace")
    local built2 = xi.jit.stats().trace_built
    for k = 1, 140 do assert(w(t, 5, 1) == 35) end
    eq(ju.funcinfo(f).trace, 0, "no branch trace while jit.off")
    eq(xi.jit.stats().trace_built, built2, "no branch build while jit.off")
    jitmod.on(f)
    reset_hotcounts()
    for k = 1, 200 do assert(w(t, 5, 1) == 35) end
    check(ju.funcinfo(f).trace > 0, "jit.on rebuilds branch trace")

    collectgarbage("collect")
    collectgarbage("collect")
    check(w(t, 5, 1) == 35, "GC branch wrapper result")
    check(ju.funcinfo(f).trace > 0, "GC retains branch trace")

    local weak = setmetatable({ a=2, b=3, [0]=1, [1]=2, [2]=3, [3]=4,
                                [4]=5, [5]=6 }, { __mode = "v" })
    for k = 1, 180 do assert(w(weak, 5, 1) == 35) end
    collectgarbage("collect")
    collectgarbage("collect")
    check(w(weak, 5, 1) == 35, "weak branch table GC result")

    local d = string.dump(f)
    local g = assert(loadstring(d))
    local wg = assert(xi.jit.compile(g))
    reset_hotcounts()
    for k = 1, 200 do assert(wg(t, 5, 1) == 35) end
    check(ju.funcinfo(g).trace > 0, "dumped branch trace built")
    check(string.dump(g) == d, "dumped branch dump stable")

    local function deep(n)
      if n <= 0 then return w(t, 2, 1) end
      return deep(n - 1) + 0
    end
    jitmod.off(deep)
    eq(deep(70), 11, "deep stack branch wrapper result")

    local decl = { "return function(t,n,a)" }
    for i = 1, 180 do decl[#decl + 1] = "local v" .. i .. "=" .. i end
    decl[#decl + 1] = [[
      local i=0 local s=0
      while i<n do
        if a>0 then s=s+t.a+t[i]+t[1] else s=s+t.b+t[1] end
        i=i+1
      end
      return s+v180 end
    ]]
    local wide_src = table.concat(decl, "\n")
    local wf = fresh(wide_src)
    local ww, we = xi.jit.compile(wf)
    check(ww ~= nil, "near-limit branch frame compile: " .. tostring(we))
    if ww then
      reset_hotcounts()
      for k = 1, 180 do assert(ww(t, 5, 1) == 215) end
      check(ju.funcinfo(wf).trace > 0, "near-limit branch frame trace built")
      same_result("near-limit branch frame result", ww, fresh(wide_src),
                  A(t, 5, 1))
    end
  else
    eq(ju.funcinfo(f).trace, 0, "-joff lifecycle branch trace zero")
    eq(xi.jit.stats().trace_built, 0, "-joff lifecycle branch built zero")
    for k = 1, 140 do assert(w(t, 5, 1) == 35) end
    eq(xi.jit.stats().trace_built, 0, "-joff lifecycle branch no build")
    eq(xi.jit.stats().trace_aborts, 0, "-joff lifecycle branch no aborts")
    eq(ju.funcinfo(f).trace, 0, "-joff lifecycle branch trace zero after")
    collectgarbage("collect")
    eq(w(t, 5, 1), 35, "-joff GC branch wrapper result")
    local d = string.dump(f)
    check(d == orig_dump, "-joff branch dump stable")
    local g = assert(loadstring(d))
    local wg = assert(xi.jit.compile(g))
    eq(wg(t, 5, 1), 35, "-joff dumped branch wrapper result")
    check(string.dump(g) == d, "-joff dumped branch dump stable")
    eq(ju.funcinfo(g).trace, 0, "-joff dumped branch no trace")
  end
end

do
  check(xi._verify_selftest() == true, "final M5 verifier selftest")
  jitstats_shape("final")
end

if failures == 0 then
  print("PASS xi_ssa_m5")
  os.exit(0)
else
  print("FAIL xi_ssa_m5 checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
