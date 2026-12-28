-- W2 candidate test for the post-M9 correctness fix candidate: deterministic
-- default-build semantics of XI comparison folding/guards (CORE-03 NaN
-- matrix), plus interpreter-parity mixed string/number fallback cases and
-- safe smoke checks of accepted M8/M9 shapes. Runs identically in default
-- and -joff modes; prints deterministic PASS/status only.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local jit_on = jitmod.status()
local unpack_fn = unpack or table.unpack

if debug.getinfo(1, "f").func then
  jitmod.off(debug.getinfo(1, "f").func)
end
local function nojit(f)
  if type(f) == "function" then pcall(jitmod.off, f) end
  return f
end
nojit(require)
local function reset_hotcounts()
  if jit_on then jitmod.off(); jitmod.on() end
end
nojit(reset_hotcounts)

local checks, failures = 0, 0
local function ck(cond, msg)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL " .. tostring(msg))
  end
  return cond
end
nojit(ck)
local function eq(got, want, msg)
  return ck(got == want, msg .. ": got=" .. tostring(got) ..
                           " want=" .. tostring(want))
end
nojit(eq)

local function fresh(src, name)
  local f, err = loadstring(src, "=" .. (name or "postm9_fix"))
  assert(f, tostring(err))
  return f()
end
nojit(fresh)

local function pack(...)
  return { n = select("#", ...), ... }
end
nojit(pack)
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
nojit(fmt)
local function capture(f, args)
  local p = pack(pcall(f, unpack_fn(args, 1, args.n)))
  local out = {}
  for i = 1, p.n do out[i] = fmt(p[i]) end
  return table.concat(out, "|")
end
nojit(capture)

local function args(...)
  local t = { ... }
  t.n = select("#", ...)
  return t
end
nojit(args)

local NaN = 0 / 0
local INF = math.huge
local NINF = -math.huge

-- Runtime-guard parameter fixtures: comparison in the loop body, chosen arm
-- updates s, so a wrong fold/guard produces an observable result difference.
local param_forms = {
  { kind = "lt",     expr = "a < b" },
  { kind = "le",     expr = "a <= b" },
  { kind = "gt_src", expr = "a > b" },
  { kind = "ge_src", expr = "a >= b" },
  { kind = "gt_xi",  expr = "not (a <= b)" },
  { kind = "ge_xi",  expr = "not (a < b)" },
  { kind = "eq",     expr = "a == b" },
  { kind = "ne",     expr = "a ~= b" },
}

local function expected_bool(kind, a, b)
  if kind == "lt" then return a < b
  elseif kind == "le" then return a <= b
  elseif kind == "gt_src" then return a > b
  elseif kind == "ge_src" then return a >= b
  elseif kind == "gt_xi" then return not (a <= b)
  elseif kind == "ge_xi" then return not (a < b)
  elseif kind == "eq" then return a == b
  else return a ~= b end
end
nojit(expected_bool)

local param_src_t = [[return function(a, b, n)
  local i = 0
  local s = 0
  while i < n do
    if %s then s = s + 1 else s = s + 2 end
    i = i + 1
  end
  return s
end]]
nojit(param_src_t)
local param_src = {}
for _, f in ipairs(param_forms) do
  param_src[f.kind] = string.format(param_src_t, f.expr)
end

local runtime_cases = {
  { "nan_left",   NaN, 1 },
  { "nan_right",  1, NaN },
  { "nan_both",   NaN, NaN },
  { "negzero_pos", -0.0, 0.0 },
  { "pos_negzero", 0.0, -0.0 },
  { "finite_eq",  1, 1 },
  { "finite_lt",  1, 2 },
  { "finite_gt",  2, 1 },
  { "inf_both",   INF, INF },
  { "ninf_inf",   NINF, INF },
  { "inf_finite", INF, 1 },
  { "finite_ninf", 1, NINF },
}

local const_cases = {
  lt = {
    { "1<2", "1 < 2", true },
    { "2<1", "2 < 1", false },
    { "1<1", "1 < 1", false },
    { "nan_l", "0/0 < 1", false },
    { "nan_r", "1 < 0/0", false },
    { "nan_b", "0/0 < 0/0", false },
    { "negzero", "-0.0 < 0.0", false },
    { "pos_negzero", "0.0 < -0.0", false },
    { "ninf", "-1/0 < 0", true },
    { "inf", "0 < 1/0", true },
    { "inf_ninf", "1/0 < -1/0", false },
  },
  le = {
    { "1<=1", "1 <= 1", true },
    { "1<=2", "1 <= 2", true },
    { "2<=1", "2 <= 1", false },
    { "nan_l", "0/0 <= 1", false },
    { "nan_r", "1 <= 0/0", false },
    { "nan_b", "0/0 <= 0/0", false },
    { "negzero", "-0.0 <= 0.0", true },
    { "pos_negzero", "0.0 <= -0.0", true },
    { "ninf_eq", "-1/0 <= -1/0", true },
    { "inf_eq", "1/0 <= 1/0", true },
  },
  gt_xi = {
    { "not_1le2", "not (1 <= 2)", false },
    { "not_2le1", "not (2 <= 1)", true },
    { "not_1le1", "not (1 <= 1)", false },
    { "nan_l", "not (0/0 <= 1)", true },
    { "nan_r", "not (1 <= 0/0)", true },
    { "nan_b", "not (0/0 <= 0/0)", true },
    { "negzero", "not (-0.0 <= 0.0)", false },
    { "negzero2", "not (0.0 <= -0.0)", false },
    { "inf_ninf", "not (1/0 <= -1/0)", true },
    { "ninf_inf", "not (-1/0 <= 1/0)", false },
  },
  ge_xi = {
    { "not_1lt2", "not (1 < 2)", false },
    { "not_2lt1", "not (2 < 1)", true },
    { "not_1lt1", "not (1 < 1)", true },
    { "nan_l", "not (0/0 < 1)", true },
    { "nan_r", "not (1 < 0/0)", true },
    { "nan_b", "not (0/0 < 0/0)", true },
    { "negzero", "not (-0.0 < 0.0)", true },
    { "negzero2", "not (0.0 < -0.0)", true },
    { "inf_ninf", "not (1/0 < -1/0)", true },
    { "ninf_inf", "not (-1/0 < 1/0)", false },
  },
}

-- 1. Runtime-guard parameter matrix: trace built with NaN/edge args at
-- recording time, exact result, no abort; -joff uses the same fixtures and
-- must produce identical final output.
for _, form in ipairs(param_forms) do
  local src = param_src[form.kind]
  for _, c in ipairs(runtime_cases) do
    local name = form.kind .. "_" .. c[1]
    local f = fresh(src, "postm9_rt_" .. name)
    local oracle = fresh(src, "postm9_rt_oracle_" .. name)
    jitmod.off(oracle)
    local n = 5
    local want = expected_bool(form.kind, c[2], c[3]) and n or (2 * n)
    eq(oracle(c[2], c[3], n), want, name .. " oracle predicate")
    xi.jit.statsreset(); ju.statsreset()
    local w, err = xi.jit.compile(f)
    ck(w ~= nil and err == nil, name .. " compile accepted: " .. tostring(err))
    if w then
      if jit_on then
        reset_hotcounts()
        local trig = 0
        local got
        repeat
          got = w(c[2], c[3], n)
          trig = trig + 1
        until ju.funcinfo(f).trace ~= 0 or trig >= 4096
        ck(ju.funcinfo(f).trace ~= 0, name .. " trace attached")
        eq(xi.jit.stats().trace_built, 1, name .. " trace_built=1")
        eq(xi.jit.stats().trace_aborts, 0, name .. " trace_aborts=0")
        eq(ju.stats().aborted, 0, name .. " default aborted=0")
        eq(ju.stats().blacklisted, 0, name .. " default blacklisted=0")
        eq(ju.stats().penalties, 0, name .. " default penalties=0")
        eq(got, want, name .. " warm result exact")
        eq(w(c[2], c[3], n), want, name .. " traced result exact")
      else
        local js = xi.jit.stats()
        eq(js.compile_attempts, 1, name .. " joff attempts=1")
        eq(js.compile_rejections, 0, name .. " joff rejections=0")
        eq(js.trace_built, 0, name .. " joff trace_built=0")
        eq(js.trace_aborts, 0, name .. " joff trace_aborts=0")
        eq(w(c[2], c[3], n), want, name .. " joff result exact")
        eq(ju.funcinfo(f).trace, 0, name .. " joff no trace")
      end
      eq(capture(w, args(c[2], c[3], n)),
         capture(oracle, args(c[2], c[3], n)), name .. " differential capture")
    end
  end
end

-- 2. Const-known comparison matrix: both operands fold to concrete numeric
-- constants (including folded NaN from 0/0) so xi_cmp_known drives the arm
-- selection and the constant guard-fold path. Explicit expected predicates
-- encode GT = !(a<=b), GE = !(a<b) unordered NaN semantics.
local const_src_t = [[return function(n)
  local i = 0
  local s = 0
  while i < n do
    if %s then s = s + 1 else s = s + 2 end
    i = i + 1
  end
  return s
end]]
nojit(const_src_t)
for _, kind in ipairs({ "lt", "le", "gt_xi", "ge_xi" }) do
  for _, c in ipairs(const_cases[kind]) do
    local name = "const_" .. kind .. "_" .. c[1]
    local src = string.format(const_src_t, c[2])
    local f = fresh(src, "postm9_" .. name)
    local oracle_src = "return function(n) local i=0 local s=0 " ..
      "while i<n do if " .. c[2] .. " then s=s+1 else s=s+2 end i=i+1 end " ..
      "return s end"
    local oracle = fresh(oracle_src, "postm9_oracle_" .. name)
    jitmod.off(oracle)
    local n = 5
    local want = c[3] and n or (2 * n)
    eq(oracle(n), want, name .. " oracle predicate")
    xi.jit.statsreset(); ju.statsreset()
    local w, err = xi.jit.compile(f)
    ck(w ~= nil and err == nil, name .. " compile accepted: " .. tostring(err))
    if w then
      if jit_on then
        reset_hotcounts()
        local trig = 0
        local got
        repeat
          got = w(n)
          trig = trig + 1
        until ju.funcinfo(f).trace ~= 0 or trig >= 4096
        ck(ju.funcinfo(f).trace ~= 0, name .. " trace attached")
        eq(xi.jit.stats().trace_built, 1, name .. " trace_built=1")
        eq(xi.jit.stats().trace_aborts, 0, name .. " trace_aborts=0")
        eq(ju.stats().aborted, 0, name .. " default aborted=0")
        eq(ju.stats().blacklisted, 0, name .. " default blacklisted=0")
        eq(ju.stats().penalties, 0, name .. " default penalties=0")
        eq(got, want, name .. " warm result exact")
        eq(w(n), want, name .. " traced result exact")
      else
        local js = xi.jit.stats()
        eq(js.trace_built, 0, name .. " joff trace_built=0")
        eq(js.trace_aborts, 0, name .. " joff trace_aborts=0")
        eq(w(n), want, name .. " joff result exact")
        eq(ju.funcinfo(f).trace, 0, name .. " joff no trace")
      end
      eq(want, oracle(n), name .. " wrapper/oracle exact")
    end
  end
end

-- 3. Injectable numeric mutation matrix through runtime-arm parameters:
-- after a stable numeric trace, switch args to NaN/edge values and compare
-- wrapper results with a non-JIT oracle; fixes must not abort or misbranch.
local mutate_src = param_src_t:format("not (a <= b)")
do
  local f = fresh(mutate_src, "postm9_mutate_gt")
  local oracle = fresh(mutate_src, "postm9_mutate_gt_oracle")
  jitmod.off(oracle)
  xi.jit.statsreset(); ju.statsreset()
  local w, err = xi.jit.compile(f)
  ck(w ~= nil and err == nil, "mutate GT compile accepted: " .. tostring(err))
  if w then
    if jit_on then
      reset_hotcounts()
      local trig = 0
      repeat
        w(1, 2, 5)
        trig = trig + 1
      until ju.funcinfo(f).trace ~= 0 or trig >= 4096
      ck(ju.funcinfo(f).trace ~= 0, "mutate GT trace attached")
    end
    for _, c in ipairs(runtime_cases) do
      local got = w(c[2], c[3], 5)
      local want = oracle(c[2], c[3], 5)
      eq(got, want, "mutate GT " .. c[1] .. " exact")
      eq(capture(w, args(c[2], c[3], 5)),
         capture(oracle, args(c[2], c[3], 5)),
         "mutate GT " .. c[1] .. " capture")
    end
    eq(xi.jit.stats().trace_aborts, 0, "mutate GT no trace abort")
  end
end

-- 4. Mixed string/number runtime cases: parameter preconditions require
-- numbers, so non-number arguments must match interpreter error/fallback
-- behavior exactly (including string/string returns and number/string errors).
do
  local src = param_src_t:format("a < b")
  local f = fresh(src, "postm9_mixed")
  local oracle = fresh(src, "postm9_mixed")
  jitmod.off(oracle)
  xi.jit.statsreset(); ju.statsreset()
  local w, err = xi.jit.compile(f)
  ck(w ~= nil and err == nil, "mixed compile accepted: " .. tostring(err))
  if w then
    if jit_on then
      reset_hotcounts()
      local trig = 0
      repeat
        w(1, 2, 5)
        trig = trig + 1
      until ju.funcinfo(f).trace ~= 0 or trig >= 4096
      ck(ju.funcinfo(f).trace ~= 0, "mixed numeric trace attached")
    end
    local mixed = {
      args("2", 1), args(1, "2"), args("2", "1"), args("bad", "2"),
      args(true, 1), args(nil, 1), args("nan", 0 / 0),
    }
    for i = 1, #mixed do
      local a_v, b_v = mixed[i][1], mixed[i][2]
      local ca = capture(oracle, args(a_v, b_v, 5))
      local cw = capture(w, args(a_v, b_v, 5))
      eq(cw, ca, "mixed[" .. i .. "] interpreter parity")
    end
    eq(xi.jit.stats().trace_aborts, 0, "mixed no trace abort")
  end
end

-- 5. Safe M8/M9 accepted-shape smoke: exact deterministic checksums and trace
-- status; no performance claim.
local function load_bench(name)
  local m = assert(loadfile("v3/bench/" .. name .. ".lua"),
                   "load bench " .. name)()
  if m.make_args then nojit(m.make_args) end
  if m.expected then nojit(m.expected) end
  return m
end
nojit(load_bench)
for _, r in ipairs({
  { name = "call_helper_loop", n = 1000, want = 46686 },
  { name = "table_alloc_loop", n = 1000, want = 1501500 },
}) do
  local m = load_bench(r.name)
  local f = m.fn
  local oracle = load_bench(r.name)
  local ma = oracle.make_args(r.n)
  local want = oracle.expected(r.n)
  eq(want, r.want, r.name .. " bench expected exact")
  local want_res = oracle.fn(unpack_fn(ma, 1, #ma))
  eq(want_res, r.want, r.name .. " oracle checksum exact")
  xi.jit.statsreset(); ju.statsreset()
  local w, err = xi.jit.compile(f)
  ck(w ~= nil and err == nil, r.name .. " compile accepted: " .. tostring(err))
  if w then
    local a = m.make_args(r.n)
    if jit_on then
      reset_hotcounts()
      local trig = 0
      local got
      repeat
        got = w(unpack_fn(a, 1, #a))
        trig = trig + 1
      until ju.funcinfo(f).trace ~= 0 or trig >= 4096
      ck(ju.funcinfo(f).trace ~= 0, r.name .. " trace attached")
      eq(xi.jit.stats().trace_built, 1, r.name .. " trace_built=1")
      eq(xi.jit.stats().trace_aborts, 0, r.name .. " trace_aborts=0")
      eq(got, want, r.name .. " warm checksum exact")
      eq(w(unpack_fn(a, 1, #a)), want, r.name .. " traced checksum exact")
    else
      eq(xi.jit.stats().trace_built, 0, r.name .. " joff trace_built=0")
      eq(xi.jit.stats().trace_aborts, 0, r.name .. " joff trace_aborts=0")
      eq(w(unpack_fn(a, 1, #a)), want, r.name .. " joff checksum exact")
      eq(ju.funcinfo(f).trace, 0, r.name .. " joff no trace")
    end
  end
end

if failures == 0 then
  print("PASS xi_ssa_postm9_fix")
else
  print(string.format("FAIL xi_ssa_postm9_fix checks=%d failures=%d",
                      checks, failures))
  os.exit(1)
end
