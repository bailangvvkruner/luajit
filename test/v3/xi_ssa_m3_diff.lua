-- Independent deterministic differential harness for LuaJIT v3 XI-SSA M3.
-- Output is identical under default JIT and -joff (no trace/mode reporting).
-- Pure Lua 5.1/LuaJIT syntax; no timings.

local xi = require("jit.xi")
local jitmod = require("jit")
local unpack_fn = unpack or table.unpack

local maininfo = debug.getinfo(1, "f")
if maininfo and maininfo.func then jitmod.off(maininfo.func) end

local checks, failures = 0, 0
local function check(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL " .. label)
  end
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

local cases = {
  {
    "ascending",
    [[return function(n) local i=0 local s=0
      while i<n do s=s+i i=i+1 end return s end]],
    A(5),
    { A(0), A(5), A(100), A(-3), A(3.5), A(0 / 0), A(), A("5"),
      A(true) }
  },
  {
    "descending",
    [[return function(i,n) local s=0
      while i>n do s=s+i i=i-1 end return s end]],
    A(5, 0),
    { A(5, 0), A(0, 0), A(5, -5), A(3.5, 0.5), A("5", 0) }
  },
  {
    "comparisons",
    [[return function(n) local i=0 local s=0
      while i<=n do s=s+i i=i+1 end return s end]],
    A(5),
    { A(0), A(5), A(-1), A(3.5), A(0 / 0), A(-math.huge), A("3") }
  },
  {
    "ge_loop",
    [[return function(i,n) local s=0
      while i>=n do s=s+i i=i-1 end return s end]],
    A(5, 0),
    { A(0, 0), A(5, 0), A(-1, -3), A(3.5, 0.5), A(5, false) }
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
    { A(0), A(5), A(-1), A(0.5), A(0 / 0), A("0") }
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
      A(0, 1, true) }
  },
  {
    "negative_step",
    [[return function(start,limit,step)
      local x=start local s=0 local k=0
      while x>limit do s=s+x x=x+step k=k+1 end
      return s,k end]],
    A(2, 0, -0.5),
    { A(2, 0, -0.5), A(1, -1, -0.25), A(2, 0, -2),
      A(0, 1, -0.5), A(1, 0, -0.5), A(2, 0, "x") }
  },
  {
    "header_exprs",
    [[return function(n) local i=0 local s=0
      while i+1<=n do s=s+i i=i+1 end return s end]],
    A(5),
    { A(5), A(0), A(-1), A(3.5), A(0 / 0), A("5") }
  },
  {
    "header_mul_expr",
    [[return function(n) local i=1 local s=0
      while i*2<n do s=s+i i=i+1 end return s end]],
    A(8),
    { A(8), A(0), A(7.5), A(-1), A(-math.huge) }
  },
  {
    "header_unm_expr",
    [[return function(n) local i=0 local s=0
      while -i>=-n do s=s+i i=i+1 end return s end]],
    A(5),
    { A(5), A(0), A(-2), A(0 / 0), A("5") }
  },
  {
    "header_const",
    [[return function() local i=0 local s=0
      while i<12 do s=s+i i=i+3 end return s end]],
    A(),
    { A(), A(99) }
  },
  {
    "guard_exit_operand",
    [[return function(n,a) local i=0 local s=0
      while i<n do s=s+a i=i+1 end return s end]],
    A(3, 2),
    { A(3, 2), A(3, "2"), A(3, true), A(3, nil), A(3, 0 / 0),
      A(3, math.huge), A(3, -0), A(0, 2), A() }
  }
}

for _, c in ipairs(cases) do
  local label, src, warmargs, tests = c[1], c[2], c[3], c[4]
  local f = fresh(src)
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, label .. " compile: " .. tostring(err))
  if w then
    for k = 1, 120 do
      local p = pack(pcall(w, unpack_fn(warmargs, 1, warmargs.n)))
      check(p[1], label .. " warmup error")
      if not p[1] then break end
    end
    for ti, args in ipairs(tests) do
      local got = capture(w, args)
      local want = capture(fresh(src), args)
      check(got == want, label .. "[" .. ti .. "] " .. got .. " vs " .. want)
      print(label .. "\t" .. ti .. "\t" .. got)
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
