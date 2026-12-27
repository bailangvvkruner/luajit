-- Implementation-owned deterministic differential harness for XI-SSA M4.
-- Output is identical under default JIT and -joff (no trace/mode reporting).
-- Pure Lua 5.1/LuaJIT syntax; no timings, file/network access or addresses.
--
-- Ownership note: the independent verifier branch replaces/owns
-- test/v3/xi_ssa_m4_diff.lua (plus v3/verify_m4/* and XI_SSA_M4_PROOF.md);
-- this implementation harness covers the same implementation differential
-- surface and is expected to be superseded by the independent harness.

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
  return cond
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

jitmod.off(check)
jitmod.off(fresh)
jitmod.off(A)
jitmod.off(pack)
jitmod.off(fmt)
jitmod.off(capture)

local M4_ERR = "XI IR is not eligible for M4 numeric/table loop JIT"
local PROTO_ERR = "prototype has unsupported flags for M4 JIT"
local tt = { [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, x = 10 }

local allowed = {
  {
    "tgets",
    [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t.x i=i+1 end return s end]],
    A(tt, 5),
    { A(tt, 5), A(tt, 0), A(tt, 1), A({ x = 2.5 }, 3),
      A({ x = "2" }, 2), A({}, 2), A({ x = nil }, 2), A(tt, "3"),
      A(tt, true), A(nil, 2) }
  },
  {
    "tgetb",
    [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t[0]+t[1]+t[255] i=i+1 end return s end]],
    A({ [0] = 1, [1] = 2, [255] = 3 }, 3),
    { A({ [0] = 1, [1] = 2, [255] = 3 }, 3),
      A({ [0] = 1, [1] = 2, [255] = 3 }, 0),
      A({ [0] = 1, [1] = 2 }, 2),
      A({ [0] = "1", [1] = 2, [255] = 3 }, 1),
      A({}, 2) }
  },
  {
    "tgetv_phi",
    [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t[i] i=i+1 end return s end]],
    A(tt, 5),
    { A(tt, 5), A(tt, 0), A(tt, 3), A({ [0] = 1, [2] = 3 }, 4),
      A({ [0] = "1", [1] = 2 }, 2), A({}, 2), A(tt, "3"),
      A(tt, true), A(nil, 2) }
  },
  {
    "tgetv_const",
    [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t[2] i=i+1 end return s end]],
    A(tt, 5),
    { A(tt, 5), A(tt, 1), A({ [2] = 4.5 }, 2),
      A({ [2] = "bad" }, 2), A({}, 2), A(tt, 0) }
  },
  {
    "tgetv_param_key",
    [[return function(t,n,k) local i=0 local s=0
      while i<n do s=s+t[k] i=i+1 end return s end]],
    A({ [1] = 2, [2] = 3, [1.5] = 4, x = 5 }, 2, 2),
    { A({ [1] = 2, [2] = 3, [1.5] = 4, x = 5 }, 2, 2),
      A({ [1] = 2, [2] = 3, [1.5] = 4, x = 5 }, 2, 1),
      A({ [1] = 2, [2] = 3, [1.5] = 4, x = 5 }, 2, 0),
      A({ [1] = 2, [2] = 3, [1.5] = 4, x = 5 }, 2, -0.0),
      A({ [1] = 2, [2] = 3, [1.5] = 4, x = 5 }, 2, 1.5),
      A({ [1] = 2, [2] = 3, [1.5] = 4, x = 5 }, 2, "x"),
      A({ [1] = 2, [2] = 3, [1.5] = 4, x = 5 }, 2, true),
      A({ x = "7" }, 2, "x"), A({ [2] = 1 }, 2, nil),
      A({ [1] = 2, [2] = 3 }, 2, 0 / 0) }
  },
  {
    "table_alias",
    [[return function(t,n) local u=t local i=0 local s=0
      while i<n do s=s+u[i] i=i+1 end return s end]],
    A(tt, 5),
    { A(tt, 5), A({ [0] = -1, [1] = 2.5 }, 2), A({}, 2), A(nil, 2) }
  },
  {
    "multiple_bases",
    [[return function(a,b,n) local i=0 local s=0
      while i<n do s=s+a[i]+b.x i=i+1 end return s end]],
    A(tt, { x = 7 }, 5),
    { A(tt, { x = 7 }, 5), A({ [0] = 1 }, { x = 2.5 }, 2),
      A(tt, {}, 2), A({}, { x = 7 }, 2), A(tt, { x = "z" }, 2) }
  },
  {
    "header_tgets",
    [[return function(t,n) local i=0 local s=0
      while i<t.n do s=s+i i=i+1 end return s end]],
    A({ n = 5 }, 5),
    { A({ n = 5 }, 5), A({ n = 0 }, 5), A({ n = 2.5 }, 5),
      A({ n = "5" }, 5), A({}, 5), A(nil, 5) }
  },
  {
    "header_tgetv_phi",
    [[return function(t,n) local i=0 local s=0
      while t[i] < t.n do s=s+i i=i+1 end return s end]],
    A({ [0] = 0, [1] = 1, [2] = 2, [3] = 3, [4] = 4, n = 4 }, 4),
    { A({ [0] = 0, [1] = 1, [2] = 2, [3] = 3, [4] = 4, n = 4 }, 4),
      A({ [0] = 4, n = 4 }, 4),
      A({ [0] = "0", [1] = 1, n = 2 }, 2),
      A({}, 4) }
  },
  {
    "header_tgets_gt",
    [[return function(t,n) local i=0 local s=0
      while t.x > i do s=s+i i=i+1 end return s end]],
    A({ x = 5 }, 5),
    { A({ x = 5 }, 5), A({ x = 0 }, 5), A({ x = 3.5 }, 5),
      A({ x = "5" }, 5), A({}, 5) }
  },
  {
    "header_arith_tgetb",
    [[return function(t,n) local i=0 local s=0
      while i+t[1]<n do s=s+i i=i+1 end return s end]],
    A({ [1] = 2 }, 10),
    { A({ [1] = 2 }, 10), A({ [1] = 0 }, 5), A({ [1] = 2.5 }, 10),
      A({ [1] = "2" }, 10), A({}, 5) }
  },
  {
    "header_add",
    [[return function(t,n) local i=0 local s=0
      while i+1<=n do s=s+t.x i=i+1 end return s end]],
    A({ x = 2 }, 5),
    { A({ x = 2 }, 5), A({ x = 0 }, 3), A({ x = 2.5 }, 2),
      A({ x = "2" }, 2), A({}, 2) }
  },
  {
    "arith_add",
    [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t.x i=i+1 end return s end]],
    A({ x = 3 }, 5),
    { A({ x = 3 }, 5), A({ x = -2.5 }, 3), A({ x = 0 / 0 }, 2),
      A({ x = math.huge }, 2), A({ x = -0.0 }, 2), A({ x = "3" }, 2) }
  },
  {
    "arith_sub",
    [[return function(t,n) local i=0 local s=10
      while i<n do s=s-t.x i=i+1 end return s end]],
    A({ x = 3 }, 5),
    { A({ x = 3 }, 5), A({ x = -2.5 }, 3), A({ x = 0 }, 2),
      A({ x = "3" }, 2), A({}, 2) }
  },
  {
    "arith_mul",
    [[return function(t,n) local i=0 local s=1
      while i<n do s=s*t.x i=i+1 end return s end]],
    A({ x = 2 }, 5),
    { A({ x = 2 }, 5), A({ x = -1.5 }, 3), A({ x = 0.5 }, 2),
      A({ x = 0 / 0 }, 2), A({ x = "2" }, 2) }
  },
  {
    "arith_div",
    [[return function(t,n) local i=0 local s=8
      while i<n do s=s/t.x i=i+1 end return s end]],
    A({ x = 2 }, 3),
    { A({ x = 2 }, 3), A({ x = -2 }, 2), A({ x = 0 }, 2),
      A({ x = 0.5 }, 2), A({ x = "2" }, 2) }
  },
  {
    "arith_mod",
    [[return function(t,n) local i=0 local s=10
      while i<n do s=s%t.x i=i+1 end return s end]],
    A({ x = 3 }, 3),
    { A({ x = 3 }, 3), A({ x = -3 }, 3), A({ x = 2.5 }, 3),
      A({ x = 0 }, 2), A({ x = "3" }, 2) }
  },
  {
    "arith_unm",
    [[return function(t,n) local i=0 local s=0
      while i<n do s=s+(-t.x) i=i+1 end return s end]],
    A({ x = 3 }, 3),
    { A({ x = 3 }, 3), A({ x = -2.5 }, 2), A({ x = 0 }, 2),
      A({ x = "3" }, 2) }
  },
  {
    "compare_lt",
    [[return function(t,n) local i=0 local s=0
      while t.x < i do s=s+i i=i+1 end return s end]],
    A({ x = 5 }, 5),
    { A({ x = 5 }, 5), A({ x = 0 }, 5), A({ x = 3.5 }, 5),
      A({ x = 0 / 0 }, 5), A({ x = "5" }, 5) }
  },
  {
    "compare_le",
    [[return function(t,n) local i=0 local s=0
      while t.x <= i do s=s+i i=i+1 end return s end]],
    A({ x = 5 }, 5),
    { A({ x = 5 }, 5), A({ x = 1 }, 5), A({ x = 0.5 }, 5),
      A({ x = 0 / 0 }, 5), A({ x = "5" }, 5) }
  },
  {
    "compare_gt",
    [[return function(t,n) local i=0 local s=0
      while t.x > i do s=s+i i=i+1 end return s end]],
    A({ x = 5 }, 5),
    { A({ x = 5 }, 5), A({ x = 0 }, 5), A({ x = 3.5 }, 5),
      A({ x = 0 / 0 }, 5), A({ x = "5" }, 5) }
  },
  {
    "compare_ge",
    [[return function(t,n) local i=0 local s=0
      while t.x >= i do s=s+i i=i+1 end return s end]],
    A({ x = 5 }, 5),
    { A({ x = 5 }, 5), A({ x = 0 }, 5), A({ x = 3.5 }, 5),
      A({ x = 0 / 0 }, 5), A({ x = "5" }, 5) }
  }
}

for _, c in ipairs(allowed) do
  local label, src, warmargs, tests = c[1], c[2], c[3], c[4]
  local f = fresh(src)
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, label .. " compile: " .. tostring(err))
  if w then
    local ok = true
    for k = 1, 140 do
      local p = pack(pcall(w, unpack_fn(warmargs, 1, warmargs.n)))
      if not p[1] then ok = false break end
    end
    check(ok, label .. " warmup")
    for ti, args in ipairs(tests) do
      local got = capture(w, args)
      local want = capture(fresh(src), args)
      check(got == want, label .. "[" .. ti .. "] " .. got .. " vs " .. want)
      print(label .. "\t" .. ti .. "\t" .. got)
    end
  end
end

-- Metatable-bearing tables / dynamic mutation remain differential via exact
-- interpreter fallback (compile may reject at build/guard, results still match).
do
  local src = [[return function(t,n) local i=0 local s=0
    while i<n do s=s+t.x+t[1] i=i+1 end return s end]]
  local f = fresh(src)
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, "meta_table compile: " .. tostring(err))
  if w then
    local t = { x = 2, [1] = 3 }
    for k = 1, 140 do assert(w(t, 5) == 25) end
    local mcount = 0
    local mm_index = function()
      mcount = mcount + 1
      return 7
    end
    jitmod.off(mm_index)
    setmetatable(t, { __index = mm_index, __newindex = function() end })
    check(w(t, 5) == 25, "meta_table raw keys")
    print("meta_raw\t1\t" .. capture(w, A(t, 5)))
    t.x = nil
    local want_missing = capture(fresh(src), A(t, 5))
    local m0 = mcount
    local got_missing = capture(w, A(t, 5))
    check(got_missing == want_missing, "meta_table missing key differential")
    check(mcount - m0 == 5, "meta_table __index exact count")
    print("meta_missing\t1\t" .. got_missing)
    local c1 = { x = 2, [1] = 3 }
    c1[1] = "s"
    check(capture(w, A(c1, 2)) == capture(fresh(src), A(c1, 2)),
          "meta_table string value differential")
    print("meta_value\t1\t" .. capture(w, A(c1, 2)))
  end
end

local rejects = {
  { "upvalue", [[local u=1
    return function(n) local i=0 local s=0
    while i<n do s=s+u i=i+1 end return s end]], M4_ERR },
  { "call", [[local function id(x) return x end
    return function(n) local i=0 local s=0
    while i<n do s=s+id(i) i=i+1 end return s end]], M4_ERR },
  { "alloc", [[return function(n) local i=0 local t={}
    while i<n do t[1]=i i=i+1 end return i end]], M4_ERR },
  { "not", [[return function(n) local i=0 local b=false
    while i<n do b=not b i=i+1 end return b end]], M4_ERR },
  { "boolean_phi", [[return function(n) local i=0 local b=true
    while i<n do b=(i==0) i=i+1 end return b end]], M4_ERR },
  { "branch_body", [[return function(n) local i=0 local s=0
    while i<n do if i==1 then s=s+1 end i=i+1 end return s end]], M4_ERR },
  { "nested_loop", [[return function(n) local i=0 local s=0
    while i<n do local j=0 while j<2 do s=s+j j=j+1 end i=i+1 end
    return s end]], M4_ERR },
  { "return_in_loop", [[return function(n) local i=0 local s=0
    while i<n do if i==2 then return s end s=s+i i=i+1 end
    return s end]], M4_ERR },
  { "two_loops", [[return function(n) local i=0 local s=0
    while i<n do s=s+i i=i+1 end
    local j=0 while j<n do s=s+j j=j+1 end return s end]], M4_ERR },
  { "short_circuit", [[return function(n) local i=0 local s=0
    while i%4~=0 or i==0 do s=s+i i=i+1 end return s end]], M4_ERR },
  { "local_store", [[return function(t,n) local u={} local i=0 local s=0
    while i<n do u[1]=i s=s+u[1] i=i+1 end return s end]], M4_ERR },
  { "dynamic_key", [[return function(t,n) local i=0 local s=0
    while i<n do s=s+t[i+1] i=i+1 end return s end]], M4_ERR },
  { "tget_as_base", [[return function(t,n) local i=0 local s=0
    while i<n do s=s+t[i][1] i=i+1 end return s end]], M4_ERR },
  { "tget_loop_carried", [[return function(t,n) local i=0 local x=0
    while i<n do x=t[i] i=i+1 end return x end]], M4_ERR },
  { "table_phi", [[return function(a,b,n) local u=a local i=0 local s=0
    while i<n do s=s+u[i] u=b i=i+1 end return s end]], M4_ERR },
  { "string_var_key", [[return function(t,n) local s="x" local i=0 local r=0
    while i<n do r=r+t[s] i=i+1 end return r end]], M4_ERR },
  { "boolean_key", [[return function(t,n) local i=0 local r=0
    while i<n do r=r+t[true] i=i+1 end return r end]], M4_ERR },
  { "tget_equality", [[return function(t,n) local i=0 local r=0
    while t[i] == 1 do r=r+i i=i+1 end return r end]], M4_ERR },
  { "store_param_table", [[return function(t,n) local i=0 local r=0
    while i<n do t[1]=i r=r+t[1] i=i+1 end return r end]], nil },
  { "string_concat", [[return function(n) local i=0 local s=0
    while i<n do s=s.."x" i=i+1 end return s end]], nil },
  { "length", [[return function(t,n) local i=0 local r=0
    while i<n do r=r+#t i=i+1 end return r end]], nil },
  { "for_loop", [[return function(n) local s=0
    for i=1,n do s=s+i end return s end]], nil },
  { "global_read", [[return function(n) local i=0 local s=0
    while i<n do s=s+_G i=i+1 end return s end]], nil },
  { "vararg", [[return function(n,...) local i=0 local s=0
    while i<n do s=s+i i=i+1 end return s end]], PROTO_ERR },
  { "child_proto", [[return function(n)
    local function inner() return n end
    local i=0 local s=0
    while i<n do s=s+i i=i+1 end return s end]], PROTO_ERR }
}

local function reject_calls(f)
  for k = 1, 100 do f(3) end
end
jitmod.off(reject_calls)

for _, c in ipairs(rejects) do
  local label, src, want = c[1], c[2], c[3]
  local f = fresh(src)
  local w, err = xi.jit.compile(f)
  check(w == nil, "reject " .. label .. " no wrapper")
  check(type(err) == "string" and #err > 0, "reject " .. label .. " err")
  if want then check(err == want, "reject " .. label .. " exact msg") end
  pcall(reject_calls, f)
  print("reject\t" .. label .. "\t" .. tostring(w == nil) .. "|" ..
        tostring(want ~= nil and err == want or want == nil and #err > 0))
end

-- Serialization/preload stability and forged-blob rejection surface.
do
  local src = [[return function(t,n)
    local i = 0
    local s = 0
    while i < n do s = s + t.x + t[1] + t[i] i = i + 1 end
    return s
  end]]
  local f1 = fresh(src)
  local f2 = fresh(src)
  local blob = assert(xi.dump(f1))
  local blob2 = assert(xi.dump(f2))
  check(blob:sub(1, 4) == "XIB1", "blob magic")
  check(blob == blob2, "blob deterministic")
  check(xi.preload(f2, blob) == true, "preload accepted")
  local d0 = string.dump(f2)
  local w = assert(xi.jit.compile(f2))
  local t = { [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, x = 10 }
  for k = 1, 140 do assert(w(t, 5) == 75) end
  check(string.dump(f2) == d0, "patched dump stable")
  check(xi.dump(f2) == blob, "patched table dump stable")
  local badf = fresh(src)
  local ok, perr = xi.preload(badf, "XXXX" .. blob:sub(5))
  check(ok == nil and type(perr) == "string" and #perr > 0,
        "preload rejects bad magic")
  print("serial\t1\tok|" .. tostring(blob == blob2) .. "|" ..
        tostring(xi.dump(f2) == blob) .. "|" .. tostring(ok == nil))
end

if failures == 0 then
  print("PASS xi_ssa_m4_diff checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_ssa_m4_diff checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
