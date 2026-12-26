-- Independent differential/corpus harness for LuaJIT v3 XI-SSA M0.
-- Pure Lua 5.1/LuaJIT compatible (uses loadstring/unpack/string.dump).
-- Does NOT rely on the implementation's own tests. Deterministic output; no
-- timings; must pass under default JIT and -joff with identical output.
-- Protocol/provenance: v3/docs/XI_SSA_PROOF.md.
-- M2 amendment (see v3/docs/XI_SSA_M2_PROOF.md): read-only upvalues, strict
-- nested fixed CALL, fixed 2/4 multiple returns are accepted M2 shapes. Four
-- old M1 negative probes (upvalue_add/upvalue_bool/multi_ret/multi_ret_nil)
-- were replaced with genuine M2 rejects (SETUPVAL/CALLT/multi-result CALL/
-- CALLM/RETM/FNEW) and positive M2 differential/stats/dump probes added; all
-- M0 numeric/fallback/stats and M1 table/guard/GC checks are preserved.

local unpack_fn = unpack or table.unpack
local loadstring_fn = loadstring or function(s, n) return load(s, n) end

-- ---------------------------------------------------------------------------
-- Deterministic check runner
-- ---------------------------------------------------------------------------
local checks, failures = 0, 0
local printed_failures = 0
local MAX_FAILURES = 40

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
  elseif tv == "function" then
    return "<function>"
  elseif tv == "table" then
    return "<table>"
  end
  return "<" .. tv .. ">"
end

-- Value equality with LuaJIT numeric semantics: all NaNs compare equal, and
-- +0/-0 are distinguished by sign (1/x). Recursive for table values though the
-- supported M0 subset only produces numbers, booleans and nil.
local function value_eq(a, b, depth)
  if type(a) ~= type(b) then return false end
  local t = type(a)
  if t == "number" then
    if a ~= a then return b ~= b end
    if b ~= b then return false end
    if a == 0 and b == 0 then return (1 / a) == (1 / b) end
    return a == b
  elseif t == "table" then
    if a == b then return true end
    depth = (depth or 0) + 1
    if depth > 8 then return false end
    for k, v in pairs(a) do
      if not value_eq(v, b[k], depth) then return false end
    end
    for k in pairs(b) do
      if a[k] == nil then return false end
    end
    return true
  end
  return a == b
end

local function pack(...)
  return { n = select("#", ...), ... }
end

-- Capture success/error and all return values (including count and trailing nil).
local function run(f, args)
  args = args or { n = 0 }
  local p = pack(pcall(f, unpack_fn(args, 1, args.n)))
  if p[1] then
    local res = { n = p.n - 1 }
    for i = 2, p.n do res[i - 1] = p[i] end
    return { ok = true, res = res }
  end
  return { ok = false, err = p[2] }
end

local function results_equal(a, b)
  if a.ok ~= b.ok then
    return false, "ok " .. tostring(a.ok) .. " vs " .. tostring(b.ok)
  end
  if not a.ok then
    if value_eq(a.err, b.err) then return true end
    return false, "error " .. fmt(a.err) .. " vs " .. fmt(b.err)
  end
  if a.res.n ~= b.res.n then
    return false, "result count " .. a.res.n .. " vs " .. b.res.n
  end
  for i = 1, a.res.n do
    if not value_eq(a.res[i], b.res[i]) then
      return false, "result[" .. i .. "] " .. fmt(a.res[i]) ..
                       " vs " .. fmt(b.res[i])
    end
  end
  return true
end

local function check(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    if printed_failures < MAX_FAILURES then
      printed_failures = printed_failures + 1
      print("FAIL " .. label)
    elseif printed_failures == MAX_FAILURES then
      printed_failures = printed_failures + 1
      print("FAIL ... additional failures suppressed")
    end
  end
  return cond
end

local function check_results(label, expected, actual)
  local ok, why = results_equal(expected, actual)
  return check(ok, label .. (why and (": " .. why) or ""))
end

local function A(...)
  return { n = select("#", ...), ... }
end

local function U(vals)
  local out = {}
  for i = 1, #vals do out[i] = A(vals[i]) end
  return out
end

local function C2(xs, ys)
  local out = {}
  local k = 0
  for i = 1, #xs do
    for j = 1, #ys do
      k = k + 1
      out[k] = A(xs[i], ys[j])
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Module/API availability (clean hard failure if jit.xi is absent)
-- ---------------------------------------------------------------------------
local ok_mod, xi = pcall(require, "jit.xi")
if not ok_mod or type(xi) ~= "table" then
  print("FAIL xi_ssa_diff: require('jit.xi') unavailable: " .. fmt(xi))
  print("FAIL xi_ssa_diff checks=1 failures=1")
  os.exit(1)
end

check(type(xi.compile) == "function", "API: xi.compile is a function")
check(type(xi.stats) == "function", "API: xi.stats is a function")
check(type(xi.statsreset) == "function", "API: xi.statsreset is a function")
check(type(xi._verify_selftest) == "function",
      "API: xi._verify_selftest is a function")

local STAT_FIELDS = { "compiled", "rejected", "fallbacks", "executed", "xi_insns" }

local function stats_reset(label)
  local ok, err = pcall(xi.statsreset)
  check(ok, label .. ": xi.statsreset() did not throw (" .. fmt(err) .. ")")
end

local function stats_get(label)
  local ok, s = pcall(xi.stats)
  if not check(ok and type(s) == "table",
               label .. ": xi.stats() returns a table (" .. fmt(s) .. ")") then
    return { compiled = 0, rejected = 0, fallbacks = 0, executed = 0,
             xi_insns = 0 }
  end
  -- Snapshot fields in case an implementation returns a live internal table.
  return {
    compiled = s.compiled,
    rejected = s.rejected,
    fallbacks = s.fallbacks,
    executed = s.executed,
    xi_insns = s.xi_insns,
  }
end

local function stats_shape(s, label)
  for _, k in ipairs(STAT_FIELDS) do
    local v = s[k]
    check(type(v) == "number", label .. ": stats." .. k .. " is number")
    if type(v) == "number" then
      check(v == v and v ~= math.huge and v >= 0 and v == math.floor(v),
            label .. ": stats." .. k .. " is nonnegative finite integer")
    end
  end
end

local function stats_zero(s, label)
  for _, k in ipairs(STAT_FIELDS) do
    check(s[k] == 0,
          label .. ": stats." .. k .. " reset to 0 (got " .. fmt(s[k]) .. ")")
  end
end

local function expect_stat(s, field, expected, label)
  check(s[field] == expected,
        label .. ": stats." .. field .. " expected " .. fmt(expected) ..
        " got " .. fmt(s[field]))
end

local function load_expr(name, src)
  local chunk, err = loadstring_fn("return " .. src, "=xi_" .. name)
  if not chunk then
    check(false, "harness load " .. name .. ": " .. fmt(err))
    return nil
  end
  local ok, fn = pcall(chunk)
  if not ok or type(fn) ~= "function" then
    check(false, "harness load " .. name .. " callable: " .. fmt(fn))
    return nil
  end
  return fn
end

local function load_chunk(name, code)
  local chunk, err = loadstring_fn(code, "=xi_" .. name)
  if not chunk then
    check(false, "harness load chunk " .. name .. ": " .. fmt(err))
    return nil
  end
  local ok, fn = pcall(chunk)
  if not ok or type(fn) ~= "function" then
    check(false, "harness load chunk " .. name .. " callable: " .. fmt(fn))
    return nil
  end
  return fn
end

local function safe_dump(fn, label)
  local ok, d = pcall(string.dump, fn)
  if not check(ok and type(d) == "string" and #d > 0,
               label .. ": string.dump succeeded") then
    return nil
  end
  return d
end

-- Deterministic dump mode ('d' extension) canonicalizes hash-template
-- serialization. Default dump mode may write hash-template nodes in physical
-- slot order, which can differ after reload; byte-identity is checked in
-- deterministic mode, while default dump compile invariance is checked too.
local function safe_dump_det(fn, label)
  local ok, d = pcall(string.dump, fn, "d")
  if not check(ok and type(d) == "string" and #d > 0,
               label .. ": deterministic string.dump succeeded") then
    return nil
  end
  return d
end

local function compile_supported(fn, label)
  local ok, w, err = pcall(xi.compile, fn)
  if not check(ok, label .. ": xi.compile did not throw (" .. fmt(w) .. ")") then
    return nil
  end
  if not check(type(w) == "function",
               label .. ": xi.compile returns wrapper (err=" .. fmt(err) .. ")") then
    return nil
  end
  return w
end

-- ---------------------------------------------------------------------------
-- Selftest + stats reset baseline
-- ---------------------------------------------------------------------------
do
  local ok, res = pcall(xi._verify_selftest)
  check(ok and res == true,
        "selftest: xi._verify_selftest() returns true (ok=" .. tostring(ok) ..
        ", res=" .. fmt(res) .. ")")
end

stats_reset("baseline")
local base_stats = stats_get("baseline")
stats_shape(base_stats, "baseline")
stats_zero(base_stats, "baseline")

-- ---------------------------------------------------------------------------
-- Numeric edge anchors (explicit semantics independent of wrapper/original
-- both being wrong; differential oracle checks everything else).
-- ---------------------------------------------------------------------------
local NAN = 0 / 0
local NEG_ZERO = -1 / math.huge
local POS_ZERO = 0
local INF = math.huge
local NEG_INF = -math.huge
check(NAN ~= NAN, "harness: 0/0 is NaN")
check(1 / NEG_ZERO == NEG_INF, "harness: generated -0")
check(1 / POS_ZERO == INF, "harness: positive zero")

local function known_fn(name, src)
  local fn = load_expr(name, src)
  if not fn then return nil end
  return compile_supported(fn, name)
end

local function known_check(label, w, a, expected)
  if not w then return end
  local r = run(w, a)
  if check(r.ok, label .. ": call ok") and
     check(r.res.n == 1, label .. ": single result") then
    check(value_eq(r.res[1], expected),
          label .. ": expected " .. fmt(expected) .. " got " .. fmt(r.res[1]))
  end
end

stats_reset("known semantics start")
do
  local w_mod = known_fn("known_mod", "function(a, b) return a % b end")
  known_check("known mod -7 % 3", w_mod, A(-7, 3), 2)
  known_check("known mod 7 % -3", w_mod, A(7, -3), -2)
  known_check("known mod -7 % -3", w_mod, A(-7, -3), -1)
  known_check("known mod 7 % 3", w_mod, A(7, 3), 1)

  local w_div = known_fn("known_div", "function(a, b) return a / b end")
  known_check("known div 1/0", w_div, A(1, 0), INF)
  known_check("known div -1/0", w_div, A(-1, 0), NEG_INF)
  known_check("known div 1/-0", w_div, A(1, NEG_ZERO), NEG_INF)
  known_check("known div 0/0", w_div, A(0, 0), NAN)

  local w_unm = known_fn("known_unm", "function(a) return -a end")
  known_check("known unm(0) is -0", w_unm, A(0), NEG_ZERO)
  known_check("known unm(-0) is +0", w_unm, A(NEG_ZERO), POS_ZERO)
  known_check("known unm(-7)", w_unm, A(-7), 7)

  local w_add = known_fn("known_add", "function(a, b) return a + b end")
  known_check("known add inf + -inf is nan", w_add, A(INF, NEG_INF), NAN)
  known_check("known add -0 + -0 is -0", w_add, A(NEG_ZERO, NEG_ZERO), NEG_ZERO)
  known_check("known add -0 + 0 is +0", w_add, A(NEG_ZERO, POS_ZERO), POS_ZERO)

  local w_lt = known_fn("known_lt", "function(a, b) return a < b end")
  known_check("known lt nan < 1 false", w_lt, A(NAN, 1), false)
  known_check("known lt nan < nan false", w_lt, A(NAN, NAN), false)
  known_check("known lt -0 < 0 false", w_lt, A(NEG_ZERO, POS_ZERO), false)
  known_check("known lt -1 < 1 true", w_lt, A(-1, 1), true)

  local w_eq = known_fn("known_eq", "function(a, b) return a == b end")
  known_check("known eq -0 == 0 true", w_eq, A(NEG_ZERO, POS_ZERO), true)
  known_check("known eq nan == nan false", w_eq, A(NAN, NAN), false)

  local w_ne = known_fn("known_ne", "function(a, b) return a ~= b end")
  known_check("known ne nan ~= nan true", w_ne, A(NAN, NAN), true)
end

-- ---------------------------------------------------------------------------
-- Basic instrumentation assertions
-- ---------------------------------------------------------------------------
do
  stats_reset("basic stats start")
  local fn = load_expr("basic_stats", "function(x) return x + 1 end")
  if fn then
    local d0 = safe_dump(fn, "basic_stats original")
    local before_compile = stats_get("basic pre-compile")
    local w = compile_supported(fn, "basic_stats")
    if w then
      local after_compile = stats_get("basic post-compile")
      expect_stat(after_compile, "compiled", before_compile.compiled + 1,
                  "basic compile increments compiled")
      expect_stat(after_compile, "rejected", before_compile.rejected,
                  "basic compile leaves rejected")
      expect_stat(after_compile, "fallbacks", before_compile.fallbacks,
                  "basic compile leaves fallbacks")
      expect_stat(after_compile, "executed", before_compile.executed,
                  "basic compile leaves executed")
      check(after_compile.xi_insns >= before_compile.xi_insns,
            "basic compile: xi_insns nondecreasing")

      local r1 = run(w, A(41))
      check_results("basic accepted call 41", run(fn, A(41)), r1)
      local after_call1 = stats_get("basic post-call1")
      expect_stat(after_call1, "executed", after_compile.executed + 1,
                  "accepted call increments executed")
      expect_stat(after_call1, "fallbacks", after_compile.fallbacks,
                  "accepted call does not increment fallbacks")
      expect_stat(after_call1, "compiled", after_compile.compiled,
                  "accepted call does not increment compiled")
      expect_stat(after_call1, "rejected", after_compile.rejected,
                  "accepted call does not increment rejected")
      check(after_call1.xi_insns > before_compile.xi_insns,
            "compile+accepted call strictly increases xi_insns (" ..
            fmt(before_compile.xi_insns) .. " -> " .. fmt(after_call1.xi_insns) .. ")")

      local r2 = run(w, A(1.5))
      check_results("basic accepted call 1.5", run(fn, A(1.5)), r2)
      local after_call2 = stats_get("basic post-call2")
      expect_stat(after_call2, "executed", after_call1.executed + 1,
                  "second accepted call increments executed")
      check(after_call2.xi_insns >= after_call1.xi_insns,
            "second accepted call: xi_insns nondecreasing")

      local r3 = run(w, A("7"))
      check_results("basic fallback numeric string", run(fn, A("7")), r3)
      local after_fb = stats_get("basic post-fallback")
      expect_stat(after_fb, "fallbacks", after_call2.fallbacks + 1,
                  "non-number fixed arg increments fallbacks")
      expect_stat(after_fb, "executed", after_call2.executed,
                  "fallback does not increment executed")
      expect_stat(after_fb, "compiled", after_call2.compiled,
                  "fallback does not increment compiled")
      expect_stat(after_fb, "rejected", after_call2.rejected,
                  "fallback does not increment rejected")
      expect_stat(after_fb, "xi_insns", after_call2.xi_insns,
                  "fallback executes zero XI instructions")

      if d0 then
        local d1 = safe_dump(fn, "basic_stats after compile/calls")
        check(d0 == d1, "basic_stats: dump unchanged after compile/calls")
      end
    end
  end

  stats_reset("basic stats end reset")
  local z = stats_get("basic postreset")
  stats_shape(z, "basic postreset")
  stats_zero(z, "basic postreset")
end

-- ---------------------------------------------------------------------------
-- Positive differential corpus: arithmetic, comparisons, if/while, RET0/RET1
-- ---------------------------------------------------------------------------
local EDGE_NUMS = {
  0, NEG_ZERO, 1, -1, 2, -2, 0.5, -0.5, 3.5, -3.5, 7, -7,
  1e300, -1e300, 1.5e308, -1.5e308, 1e-300, -1e-300,
  INF, NEG_INF, NAN,
}
local U_EDGE = U(EDGE_NUMS)
local C2_EDGE = C2(EDGE_NUMS, EDGE_NUMS)

local TRIPLES = {
  A(0, 0, 0), A(1, 2, 3), A(-7, 3, 2), A(NAN, 1, 2), A(INF, 1, 2),
  A(NEG_INF, -1, 0), A(NEG_ZERO, 0, -1), A(1e300, 1e300, 1),
  A(0.5, -0.5, 2.5), A(-3.5, 7, -2), A(-2, -3, -4), A(1.5, 0, NAN),
  A(INF, NEG_INF, NAN), A(7, -7, 3.5), A(1e-300, 1e300, -1e300),
}

local QUADS = {
  A(0, 0, 0, 0), A(1, 2, 3, 4), A(-7, 3, 2, -1), A(NAN, 1, 2, 3),
  A(INF, 1, 2, 3), A(1e300, -1e300, 1, -1), A(NEG_ZERO, 0, 0, 1),
  A(0.5, -0.5, 2.5, -3), A(3.5, -3.5, 0, 0),
}

local LOOP_N = { -5, -1, NEG_ZERO, 0, 0.5, 1, 2, 2.5, 3, 5, 10, NAN }
local LOOP_SUM_NS = { -3, 0, 1, 2, 3, 5, 10, 2.5 }

local pos_compiled_expected = 0
local pos_exec_expected = 0

local function diff_case(name, src, arg_list)
  local fn = load_expr(name, src)
  if not fn then return end

  local d0 = safe_dump(fn, name .. " original")
  pos_compiled_expected = pos_compiled_expected + 1
  local w = compile_supported(fn, name)
  if not w then return end

  if d0 then
    local d1 = safe_dump(fn, name .. " after compile")
    check(d0 == d1, name .. ": dump identical before/after accepted compile")
  end

  local loaded, w2
  if d0 then
    local ok_ld, f2 = pcall(loadstring_fn, d0)
    if check(ok_ld and type(f2) == "function",
             name .. ": loadstring(dump) returns function") then
      loaded = f2
      local d2 = safe_dump(loaded, name .. " reloaded")
      if d2 then check(d2 == d0, name .. ": dump after reload identical") end
      pos_compiled_expected = pos_compiled_expected + 1
      w2 = compile_supported(loaded, name .. " reloaded")
      if w2 then
        local d3 = safe_dump(loaded, name .. " reloaded after compile")
        if d3 then
          check(d3 == d0, name .. ": dump unchanged after recompile")
        end
      end
    end
  end

  for i, a in ipairs(arg_list) do
    local ro = run(fn, a)
    local rw = run(w, a)
    check_results(name .. " wrapper #" .. i, ro, rw)
    if loaded and i == 1 then
      check_results(name .. " reloaded original #1", ro, run(loaded, a))
    end
    if w2 and i == 1 then
      check_results(name .. " reloaded wrapper #1", ro, run(w2, a))
      pos_exec_expected = pos_exec_expected + 1
    end
    pos_exec_expected = pos_exec_expected + 1
  end
end

stats_reset("positive corpus start")

-- Arithmetic on full edge Cartesian product.
diff_case("add", "function(a, b) return a + b end", C2_EDGE)
diff_case("sub", "function(a, b) return a - b end", C2_EDGE)
diff_case("mul", "function(a, b) return a * b end", C2_EDGE)
diff_case("div", "function(a, b) return a / b end", C2_EDGE)
diff_case("mod", "function(a, b) return a % b end", C2_EDGE)
diff_case("unm", "function(a) return -a end", U_EDGE)

diff_case("mixed_expr",
  "function(a, b) local d = -a local e = a % b " ..
  "return (a + b) * d - e / (b + 0.25) end", C2_EDGE)
diff_case("mov_chain",
  "function(a, b) local x = a local y = x local z = b " ..
  "local tmp = y y = z z = tmp return (y - z) + (z * 3) - y / 2 end",
  C2_EDGE)
diff_case("swap",
  "function(a, b) local x, y = a, b x, y = y, x " ..
  "return x * 2 - y end", C2_EDGE)
diff_case("nested_arith",
  "function(a, b, c) return -(a + b) * (a - c) / (b % (c + 1)) end", TRIPLES)
diff_case("four_params",
  "function(a, b, c, d) return ((a + b) * (c - d)) / (a % c + b) end", QUADS)

-- Numeric comparisons (including NaN and +/-0).
diff_case("cmp_lt", "function(a, b) return a < b end", C2_EDGE)
diff_case("cmp_le", "function(a, b) return a <= b end", C2_EDGE)
diff_case("cmp_gt", "function(a, b) return a > b end", C2_EDGE)
diff_case("cmp_ge", "function(a, b) return a >= b end", C2_EDGE)
diff_case("cmp_eq", "function(a, b) return a == b end", C2_EDGE)
diff_case("cmp_ne", "function(a, b) return a ~= b end", C2_EDGE)

-- Boolean locals/constants/NOT/TEST.
diff_case("not_num", "function(a) return not a end", U_EDGE)
diff_case("not_cmp", "function(a, b) return not (a < b) end", C2_EDGE)
diff_case("bool_local", "function(a) local b = a > 0 local z = not b return z end",
  U_EDGE)
diff_case("bool_consts",
  "function(a) local t = true local f = false " ..
  "if a < 0 then return t else return f end end", U_EDGE)
diff_case("bool_branch_test",
  "function(a, b) local c = a < b if not c then return a else return b end end",
  C2_EDGE)

-- Nested if/else and PHI merges.
diff_case("nested_if",
  "function(a, b) if a < b then if a == 0 then return 1 else return 2 end " ..
  "else if b == 0 then return 3 else return 4 end end end", C2_EDGE)
diff_case("nested_if_phi",
  "function(a, b) local r = 0 if a < 0 then r = a + b " ..
  "else if a == 0 then r = b else r = a - b end end return r end", C2_EDGE)
diff_case("if_return_bool",
  "function(a, b) if a <= b then return true else return false end end",
  C2_EDGE)
diff_case("deep_nested_if",
  "function(a, b, c) local r = 0 " ..
  "if a < 0 then if b < 0 then if c < 0 then r = 1 else r = 2 end " ..
  "else r = 3 end elseif b == 0 then r = 4 " ..
  "elseif c > 0 then r = 5 else r = 6 end return r end", TRIPLES)

-- While loops: zero-trip, loop-carried PHIs, nested if in while, early return.
diff_case("while_sum",
  "function(n) local i = 0 local s = 0 while i < n do " ..
  "s = s + i i = i + 1 end return s end", U(LOOP_N))
diff_case("while_product",
  "function(n, a) local i = 1 local p = a while i <= n do " ..
  "p = p * i i = i + 1 end return p end",
  C2({ -1, 0, 1, 2, 2.5, 5, 10 }, { 0, NEG_ZERO, 1, -1, 0.5, NAN, INF, NEG_INF }))
diff_case("while_if_nested",
  "function(n) local i = 0 local s = 0 while i < n do " ..
  "if i % 2 == 0 then s = s + i else s = s - i end " ..
  "i = i + 1 end return s end", U(LOOP_SUM_NS))
diff_case("while_phi_bool",
  "function(n, a) local i = 0 local neg = false local s = a " ..
  "while i < n do if a < 0 then neg = true else neg = false end " ..
  "s = s + i i = i + 1 end if neg then return -s else return s end end",
  C2({ 0, 1, 3, 5 }, { -2, 0, 2.5, NAN }))
diff_case("while_early_return",
  "function(n, a) local i = 0 while i < n do " ..
  "if i == a then return i * 2 end i = i + 1 end return -1 end",
  C2({ 0, 1, 5, 10 }, { -1, 0, 2, 4, 7, 2.5 }))
diff_case("while_zero_trip",
  "function(n, a) local s = a while n < 0 do " ..
  "s = s + 1 n = n + 1 end return s end",
  C2({ -5, -1, NEG_ZERO, 0, 1 }, { 0, 1, -1, NAN }))
diff_case("while_not_cond",
  "function(n) local i = 0 local s = 0 while not (i >= n) do " ..
  "s = s + i i = i + 1 end return s end",
  U({ -5, -1, NEG_ZERO, 0, 0.5, 1, 2, 2.5, 3, 5, 10 }))
diff_case("nested_while",
  "function(n, m) local i = 0 local s = 0 while i < n do " ..
  "local j = 0 while j < m do s = s + 1 j = j + 1 end " ..
  "i = i + 1 end return s end",
  C2({ 0, 1, 2, 3 }, { 0, 1, 2, 3 }))
diff_case("while_fib_phi",
  "function(n) local a = 0 local b = 1 local i = 0 while i < n do " ..
  "local t = a + b a = b b = t i = i + 1 end return a end",
  U({ 0, 1, 2, 5, 10, 20, -3 }))
diff_case("while_swap_phi",
  "function(n) local a = 1 local b = 2 local c = 3 local i = 0 " ..
  "while i < n do local t = a a = b b = c c = t i = i + 1 end " ..
  "return a * 10000 + b * 100 + c end",
  U({ 0, 1, 2, 3, 5, 7 }))
diff_case("while_flag_phi",
  "function(n) local flag = true local i = 0 while flag do " ..
  "i = i + 1 if i >= n then flag = false end end return i end",
  U({ 0, 1, 2, 5, -1 }))

-- RET0/RET1, booleans/nil, identity, zero-arg functions (extra args ignored).
diff_case("identity", "function(a) return a end", U_EDGE)
diff_case("ret0", "function(a) return end", U_EDGE)
diff_case("ret0_implicit", "function(a) if a > 0 then return a end end", U_EDGE)
diff_case("ret_nil", "function(a) return nil end", U_EDGE)
diff_case("ret_nil_cond",
  "function(a) if a < 0 then return nil end return a end", U_EDGE)
diff_case("ret_true", "function(a) return true end", U_EDGE)
diff_case("ret_false", "function(a) return false end", U_EDGE)
diff_case("zero_param", "function() return 42 end",
  { A(), A(1), A("ignored"), A(nil, {}) })

do
  local st = stats_get("positive corpus end")
  stats_shape(st, "positive corpus end")
  expect_stat(st, "compiled", pos_compiled_expected,
              "positive corpus compiled count")
  expect_stat(st, "rejected", 0, "positive corpus rejected count")
  expect_stat(st, "fallbacks", 0, "positive corpus fallback count")
  expect_stat(st, "executed", pos_exec_expected,
              "positive corpus executed count")
  check(st.xi_insns > 0, "positive corpus: xi_insns > 0")
end

-- ---------------------------------------------------------------------------
-- Type fallback / coercion paths (success and error message differential)
-- ---------------------------------------------------------------------------
local bad_table = { 1, 2, 3 }
local bad_func = function() end

local function fallback_case(name, src, arity, vectors, numeric_required)
  if numeric_required == nil then numeric_required = true end
  local fn = load_expr(name, src)
  if not fn then return end
  local d0 = safe_dump(fn, name .. " original")
  local w = compile_supported(fn, name)
  if not w then return end
  if d0 then
    local d1 = safe_dump(fn, name .. " after compile")
    check(d0 == d1, name .. ": dump unchanged after accepted compile")
  end

  for i, a in ipairs(vectors) do
    local cls = "acc"
    if numeric_required then
      for j = 1, arity do
        if type(a[j]) ~= "number" then
          cls = "fb"
          break
        end
      end
    end
    local s_before = stats_get(name .. " vector " .. i .. " before")
    local ro = run(fn, a)
    local rw = run(w, a)
    check_results(name .. " vector " .. i .. " [" .. cls .. "]", ro, rw)
    local s_after = stats_get(name .. " vector " .. i .. " after")
    local lbl = name .. " vector " .. i
    if cls == "acc" then
      expect_stat(s_after, "executed", s_before.executed + 1, lbl)
      expect_stat(s_after, "fallbacks", s_before.fallbacks, lbl)
      expect_stat(s_after, "compiled", s_before.compiled, lbl)
      expect_stat(s_after, "rejected", s_before.rejected, lbl)
    else
      expect_stat(s_after, "fallbacks", s_before.fallbacks + 1, lbl)
      expect_stat(s_after, "executed", s_before.executed, lbl)
      expect_stat(s_after, "compiled", s_before.compiled, lbl)
      expect_stat(s_after, "rejected", s_before.rejected, lbl)
      expect_stat(s_after, "xi_insns", s_before.xi_insns,
                  lbl .. " fallback must not execute XI")
    end
  end
end

stats_reset("fallback corpus start")

fallback_case("fb_add1", "function(x) return x + 1 end", 1, {
  A(0), A(NEG_ZERO), A(NAN), A(INF), A(-7), A(3.5),
  A(5, "ignored"), A(5, nil, bad_table),
  A("7"), A("-2.5"), A("5", "ignored"), A(" 3 "),
  A(nil), A(), A(true), A(false), A("abc"), A(""), A(bad_table), A(bad_func),
})

fallback_case("fb_mul2", "function(x, y) return x * y end", 2, {
  A(3, 4), A(NEG_ZERO, 5), A(NAN, 2), A(INF, 0), A(1e300, 1e300),
  A(2.5, -4),
  A(3, 4, "ignored"), A(3, 4, nil, bad_table),
  A("3", 4), A(3, "4"), A("3", "4"), A("x", 4),
  A(3), A(nil, 4), A(), A(3, true), A(false, 2), A(3, nil, "extra"),
  A(3, bad_table), A(bad_table, 3),
})

fallback_case("fb_cond",
  "function(x) if x < 0 then return -x end return x * 2 end", 1, {
  A(-5), A(NEG_ZERO), A(0), A(2.5), A(NAN), A(INF), A(NEG_INF),
  A("5"), A("-5"), A("abc"), A(nil), A(true), A(false), A(bad_table),
  A(3, "extra"),
})

-- M1: NOT/identity accept general TValue params on the XI path.
fallback_case("fb_not", "function(x) return not x end", 1, {
  A(0), A(NEG_ZERO), A(1), A(NAN), A(INF), A(-1),
  A(""), A("x"), A(nil), A(true), A(false), A(bad_table), A(bad_func),
  A(5, "extra"), A(),
}, false)

fallback_case("fb_bool",
  "function(x) local b = x > 0 return b end", 1, {
  A(-1), A(0), A(1), A(NAN), A(INF), A(NEG_INF),
  A("5"), A(nil), A(true), A(bad_table), A(2, "extra"),
})

fallback_case("fb_modcond",
  "function(a, b) if a % b < 0 then return -1 else return 1 end end", 2, {
  A(7, 3), A(-7, 3), A(7, 0), A(NAN, 1),
  A("7", 3), A(7, "3"), A("x", 3), A(7, nil), A(true, 2), A(7, 3, "extra"),
})

-- Zero fixed params: extra non-number args must NOT trigger fallback.
fallback_case("fb_zero", "function() return 42 end", 0, {
  A(), A(1), A("x"), A(nil), A(bad_table), A(1, 2, 3),
})

fallback_case("fb_identity", "function(x) return x end", 1, {
  A(0), A(NEG_ZERO), A(NAN), A(INF), A("x"), A(true), A(false), A(nil),
  A(bad_table), A(bad_func), A(), A(7, "extra"), A("7", "extra"),
}, false)

-- ---------------------------------------------------------------------------
-- Whitelist negative corpus: clean rejection, original works, dump unchanged
-- ---------------------------------------------------------------------------
local function negative_case(name, code, probe_args, cleanup, no_reload_call)
  local fn = load_chunk(name, code)
  if not fn then return end
  local d0 = safe_dump(fn, "neg " .. name)
  local before = run(fn, probe_args)
  check(before.ok, "neg " .. name .. ": original works before reject (" ..
        fmt(before.err) .. ")")

  local s0 = stats_get("neg " .. name .. " before")
  local ok, w, err = pcall(xi.compile, fn)
  check(ok, "neg " .. name .. ": xi.compile did not throw (" .. fmt(w) .. ")")
  if ok then
    check(w == nil, "neg " .. name .. ": reject returns nil (got " .. fmt(w) .. ")")
    check(type(err) == "string" and #err > 0,
          "neg " .. name .. ": reject returns non-empty error string")
  end
  local s1 = stats_get("neg " .. name .. " after")
  expect_stat(s1, "rejected", s0.rejected + 1, "neg " .. name)
  expect_stat(s1, "compiled", s0.compiled, "neg " .. name)
  expect_stat(s1, "fallbacks", s0.fallbacks, "neg " .. name)
  expect_stat(s1, "executed", s0.executed, "neg " .. name)

  if d0 then
    local d1 = safe_dump(fn, "neg " .. name .. " after")
    check(d1 == d0, "neg " .. name .. ": dump unchanged after rejected compile")
    local ok_ld, loaded = pcall(loadstring_fn, d0)
    if check(ok_ld and type(loaded) == "function",
             "neg " .. name .. ": reload dump returns function") then
      local d2 = safe_dump(loaded, "neg " .. name .. " loaded")
      if d2 then check(d2 == d0, "neg " .. name .. ": loaded dump identical") end
      -- A dumped closure does not preserve its upvalue bindings (LuaJIT loads
      -- it with nil upvalues), so behavioral equality is expected only for
      -- functions without upvalues.
      if not no_reload_call then
        check_results("neg " .. name .. ": loaded original works", before,
                      run(loaded, probe_args))
      end
    end
  end
  local after = run(fn, probe_args)
  check_results("neg " .. name .. ": original works after reject", before, after)
  if cleanup then pcall(cleanup) end
end

stats_reset("negative corpus start")
local neg_expected_rejected = 0
local function negative_case_required(name, code, probe_args, cleanup, no_reload_call)
  neg_expected_rejected = neg_expected_rejected + 1
  negative_case(name, code, probe_args, cleanup, no_reload_call)
end

negative_case_required("call_global", "return function(x) return math.abs(x) end", A(-5))
negative_case_required("call_local",
  "return function(x) local function h(y) return y + 1 end return h(x) end",
  A(5))
negative_case_required("global_read",
  "return function(x) if xi_verify_missing_global then return x end " ..
  "return -x end", A(5))
negative_case_required("global_write",
  "return function(x) XI_VERIFY_GLOBAL_PROBE = x return x end", A(5),
  function() XI_VERIFY_GLOBAL_PROBE = nil end)
negative_case_required("string_concat",
  "return function(x) return x .. \"!\" end", A(5))
negative_case_required("store_input_table",
  "return function(t, v) t.x = v return v end", A({ a = 1 }, 9))
negative_case_required("store_loaded_table",
  "return function(t, v) local u = t.inner u.x = v return v end",
  A({ inner = {} }, 9))
negative_case_required("upvalue_setupval",
  "local up = 0 return function(x) up = x return x end", A(5), nil, true)
negative_case_required("upvalue_setupval_compound",
  "local up = 1 return function(x) up = up + x return x end", A(5), nil, true)
negative_case_required("vararg_only", "return function(...) return 1 end", A(5))
negative_case_required("vararg_fixed", "return function(x, ...) return x end", A(5))
negative_case_required("call_tail",
  "return function(c, x) return c(x) end",
  A(function(x) return x * 2 end, 5))
negative_case_required("call_multi_result",
  "return function(c, x) local a, b = c(x) return a end",
  A(function(x) return x, x + 1 end, 5))
negative_case_required("call_multret_args",
  "return function(c, g, x) local r = c(g(x)) return r end",
  A(function(a) return a end, function(x) return x + 1 end, 5))
negative_case_required("ret_multret_call",
  "return function(c, x) return 1, c(x) end",
  A(function(x) return x, x + 1 end, 5))
negative_case_required("fnew_child_explicit",
  "return function(x) local h = function() return x end return x end", A(5))
negative_case_required("closure_inline",
  "return function(x) local h = function(y) return y end " ..
  "if x < 0 then return h(x) end return x end", A(5))
negative_case_required("closure_nested_proto",
  "return function(x) local h = function(y) return y + 1 end " ..
  "if x < 0 then return h(x) end return x end", A(5))
negative_case_required("tailcall_string",
  "return function(x) return tostring(x) end", A(5))
negative_case_required("metamethod_table",
  "return function(x) local t = setmetatable({}, { __add = function() " ..
  "return x end }) return t + 1 end", A(5))
negative_case_required("numeric_for",
  "return function(x) local s = 0 for i = 1, 3 do s = s + i end " ..
  "return s + x end", A(5))
negative_case_required("pow_op", "return function(x) return x ^ 2 end", A(3))
negative_case_required("idiv_op", "return function(x) return x // 2 end", A(7))
negative_case_required("bitop_op", "return function(x) return x & 1 end", A(7))

do
  local st = stats_get("negative corpus end")
  stats_shape(st, "negative corpus end")
  expect_stat(st, "compiled", 0, "negative corpus compiled")
  expect_stat(st, "fallbacks", 0, "negative corpus fallbacks")
  expect_stat(st, "executed", 0, "negative corpus executed")
  expect_stat(st, "rejected", neg_expected_rejected,
              "negative corpus rejected count")
end

-- ---------------------------------------------------------------------------
-- M1 expanded accepted shapes: string constants, local TNEW table, metatable-
-- free input table reads, general TValue identity/NOT. These were M0 rejects
-- (or implicitly numeric-only) and are required accepted M1 shapes.
-- ---------------------------------------------------------------------------
stats_reset("m1 expanded start")
local function m1_snapshot(t)
  local keys, vals = {}, {}
  for k, v in pairs(t) do
    keys[#keys + 1] = k
    vals[#vals + 1] = v
  end
  return { keys = keys, vals = vals, mt = getmetatable(t) }
end

-- Official jit.util.funck audit helper for TDUP template table constants.
local m1_jit_util = nil
do
  local ok, ju = pcall(require, "jit.util")
  if ok and type(ju) == "table" then m1_jit_util = ju end
end
local function m1_td_templates(fn)
  local out = {}
  if not m1_jit_util or type(m1_jit_util.funck) ~= "function" then
    return out
  end
  for idx = 1, 24 do
    local ok, v = pcall(m1_jit_util.funck, fn, -idx)
    if not ok then break end
    if type(v) == "table" then out[#out + 1] = v end
  end
  return out
end
local function m1_expect_td_templates(fn, label, mincount)
  check(m1_jit_util ~= nil and type(m1_jit_util.funck) == "function",
        label .. ": jit.util.funck available for template audit")
  local ts = m1_td_templates(fn)
  check(#ts >= (mincount or 1),
        label .. ": TDUP template constant present (found " .. fmt(#ts) .. ")")
  return ts
end

local function m1_unchanged(t, snap)
  local n = 0
  if getmetatable(t) ~= snap.mt then return false end
  for k, v in pairs(t) do
    n = n + 1
    if t[k] ~= v then return false end
  end
  if n ~= #snap.keys then return false end
  for i = 1, #snap.keys do
    local k = snap.keys[i]
    if t[k] ~= snap.vals[i] then return false end
  end
  return true
end

local function m1_expanded_case(name, src, arg_list, input_arg_idx,
                                deterministic_dump)
  local fn = load_expr(name, src)
  if not fn then return end
  local d0_def = safe_dump(fn, name .. " original")
  local d0 = deterministic_dump and
    safe_dump_det(fn, name .. " original deterministic") or d0_def
  local s0 = stats_get(name .. " before compile")
  local w = compile_supported(fn, name)
  if not w then return end
  local s1 = stats_get(name .. " after compile")
  expect_stat(s1, "compiled", s0.compiled + 1, name .. " compile")
  expect_stat(s1, "rejected", s0.rejected, name .. " compile")
  expect_stat(s1, "fallbacks", s0.fallbacks, name .. " compile")
  expect_stat(s1, "executed", s0.executed, name .. " compile")
  if d0 then
    local d1_def = safe_dump(fn, name .. " after compile")
    check(d1_def == d0_def, name .. ": dump identical after accepted compile")
    if deterministic_dump then
      local d1_det = safe_dump_det(fn, name .. " after compile deterministic")
      check(d1_det == d0,
            name .. ": deterministic dump identical after accepted compile")
    end
  end
  local loaded, w2
  if d0 then
    local ok_ld, f2 = pcall(loadstring_fn, d0)
    if check(ok_ld and type(f2) == "function",
             name .. ": loadstring(dump) returns function") then
      loaded = f2
      local d2 = deterministic_dump and
        safe_dump_det(loaded, name .. " reloaded deterministic") or
        safe_dump(loaded, name .. " reloaded")
      if d2 then check(d2 == d0, name .. ": dump after reload identical") end
      w2 = compile_supported(loaded, name .. " reloaded")
      if w2 then
        local d3 = deterministic_dump and
          safe_dump_det(loaded, name .. " reloaded after compile deterministic") or
          safe_dump(loaded, name .. " reloaded after compile")
        if d3 then check(d3 == d0, name .. ": dump unchanged after recompile") end
      end
    end
  end
  for i, a in ipairs(arg_list) do
    local snap = nil
    if input_arg_idx and type(a[input_arg_idx]) == "table" then
      snap = m1_snapshot(a[input_arg_idx])
    end
    local before = stats_get(name .. " vector " .. i .. " before")
    local ro = run(fn, a)
    local rw = run(w, a)
    check_results(name .. " vector #" .. i, ro, rw)
    local after = stats_get(name .. " vector " .. i .. " after")
    expect_stat(after, "executed", before.executed + 1,
                name .. " vector #" .. i)
    expect_stat(after, "fallbacks", before.fallbacks,
                name .. " vector #" .. i)
    expect_stat(after, "compiled", before.compiled,
                name .. " vector #" .. i)
    expect_stat(after, "rejected", before.rejected,
                name .. " vector #" .. i)
    if snap then
      check(m1_unchanged(a[input_arg_idx], snap),
            name .. " vector #" .. i .. ": input table unchanged")
    end
    if loaded and i == 1 then
      check_results(name .. " reloaded original #1", ro, run(loaded, a))
    end
    if w2 and i == 1 then
      local b2 = stats_get(name .. " reloaded wrapper before")
      local rw2 = run(w2, a)
      check_results(name .. " reloaded wrapper #1", ro, rw2)
      local a2 = stats_get(name .. " reloaded wrapper after")
      expect_stat(a2, "executed", b2.executed + 1,
                  name .. " reloaded wrapper #1")
      expect_stat(a2, "fallbacks", b2.fallbacks,
                  name .. " reloaded wrapper #1")
    end
  end
end

m1_expanded_case("m1_string_const",
  "function(x) return \"abc\" end",
  { A(5), A("s"), A({}), A(nil), A(true) })
m1_expanded_case("m1_string_cmp",
  "function(x) if x == \"0\" then return 1 else return 2 end end",
  { A(0), A("0"), A(1), A(nil), A(true), A(false), A("x") })
m1_expanded_case("m1_table_ctor",
  "function(x) local t = {x} return t[1] end",
  { A(5), A("s"), A(nil), A(true), A({}) })
m1_expanded_case("m1_table_param",
  "function(x, t) return t[x] end",
  { A(1, { 10, 20 }), A("k", { k = "v" }), A("miss", {}),
    A(2, { [2] = "two" }) }, 2)
m1_expanded_case("m1_identity_any",
  "function(x) return x end",
  { A("str"), A({}), A(nil), A(true), A(false), A(function() end) })
m1_expanded_case("m1_not_any",
  "function(x) return not x end",
  { A(""), A("x"), A(nil), A(true), A(false), A({}), A(0), A(1) })
m1_expanded_case("m1_local_table_mixed",
  "function(x) local t = {} t.a = x t[1] = \"s\" t[true] = false " ..
  "return t end",
  { A(5), A("str"), A(nil), A(true), A({ a = 1 }) })
m1_expanded_case("m1_read_input_plain",
  "function(t, k) return t[k] end",
  { A({ a = 1 }, "a"), A({ [2] = "two", [1] = 10 }, 2),
    A({}, "miss"), A({ a = false }, "a") }, 1)
-- M1 lead contract amendment: BC_TDUP/template tables are accepted positive
-- shapes with proto-KGc templates and fresh local lj_tab_dup copies.
m1_expanded_case("m1_tdup_array",
  "function() local t = {1, 2, 3, \"three\", true} return t end",
  { A(), A(1), A("extra") }, nil, true)
m1_expanded_case("m1_tdup_hash",
  "function(x) local t = {a = 1, b = \"two\", q = nil, c = x} " ..
  "t.d = x return t end",
  { A(10), A("str"), A(false), A(nil), A({}) }, nil, true)
m1_expanded_case("m1_tdup_mixed",
  "function(x, k, v) local t = {1, 2, \"arr\", s = \"str\", q = nil} " ..
  "t[1] = x t[k] = v return t end",
  { A(10, 3, "three"), A("X", "kk", true), A(nil, 4, false),
    A({ a = 1 }, "new", nil) }, nil, true)
m1_expanded_case("m1_tdup_nested",
  "function(a, b) local t = {{1, a}, {2, b}} return t end",
  { A(10, 20), A("x", "y"), A({}, false), A(nil, true) }, nil, true)
stats_reset("m1 expanded end")

-- TDUP template semantics in the adapted M0 harness: template audit, fresh
-- copies, immutability, alias/branch store, compile reuse, dump/reload and
-- input-table interaction.
stats_reset("m1 tdup start")
do
  local sf = load_expr("m1_tdup_shared",
    "function(v) local t = {1, 2, a = \"const\", b = nil, c = v} " ..
    "t.d = v return t end")
  local ts = sf and m1_expect_td_templates(sf, "m1_tdup_shared", 1) or {}
  local tmpl = ts[1]
  local snap = tmpl and m1_snapshot(tmpl) or nil
  local d0_def = sf and safe_dump(sf, "m1_tdup_shared")
  local d0 = sf and safe_dump_det(sf, "m1_tdup_shared deterministic")
  local w = sf and compile_supported(sf, "m1_tdup_shared")
  if sf and w and tmpl and snap then
    local b1 = stats_get("m1_tdup_shared call1 before")
    local ro1 = run(sf, A(10))
    local rw1 = run(w, A(10))
    check_results("m1_tdup_shared call1", ro1, rw1)
    local a1 = stats_get("m1_tdup_shared call1 after")
    expect_stat(a1, "executed", b1.executed + 1, "m1_tdup_shared call1")
    expect_stat(a1, "fallbacks", b1.fallbacks, "m1_tdup_shared call1")
    check(rw1.ok and type(rw1.res[1]) == "table" and rw1.res[1] ~= tmpl,
          "m1_tdup_shared: returned table is fresh copy")
    if rw1.ok and type(rw1.res[1]) == "table" then
      local t = rw1.res[1]
      check(t[1] == 1 and t[2] == 2 and t.a == "const" and t.b == nil and
            t.c == 10 and t.d == 10, "m1_tdup_shared: template fields")
      t[1] = "mut"; t.a = "mut"; t.extra = {}
    end
    check(m1_unchanged(tmpl, snap),
          "m1_tdup_shared: template immutable after result mutation")
    collectgarbage("collect")
    check(m1_unchanged(tmpl, snap),
          "m1_tdup_shared: template unchanged after GC")

    local b2 = stats_get("m1_tdup_shared call2 before")
    local ro2 = run(sf, A(false))
    local rw2 = run(w, A(false))
    check_results("m1_tdup_shared call2", ro2, rw2)
    local a2 = stats_get("m1_tdup_shared call2 after")
    expect_stat(a2, "executed", b2.executed + 1, "m1_tdup_shared call2")
    expect_stat(a2, "fallbacks", b2.fallbacks, "m1_tdup_shared call2")
    check(rw2.ok and type(rw2.res[1]) == "table" and rw2.res[1] ~= tmpl and
          (not rw1.ok or rw2.res[1] ~= rw1.res[1]),
          "m1_tdup_shared: per-call fresh copy")
    if rw2.ok and type(rw2.res[1]) == "table" then
      local t = rw2.res[1]
      check(t[1] == 1 and t[2] == 2 and t.a == "const" and t.b == nil and
            t.c == false and t.d == false,
            "m1_tdup_shared: fresh fields after mutation/GC")
    end
    check(m1_unchanged(tmpl, snap),
          "m1_tdup_shared: template unchanged after second call")

    -- Same function recompilation reuses proto/template and stays fresh.
    local bc = stats_get("m1_tdup_shared reuse before")
    local w2 = compile_supported(sf, "m1_tdup_shared reuse")
    local ac = stats_get("m1_tdup_shared reuse after")
    if w2 then
      expect_stat(ac, "compiled", bc.compiled + 1,
                  "m1_tdup_shared reuse compiled")
      expect_stat(ac, "rejected", bc.rejected, "m1_tdup_shared reuse rejected")
      local ro3 = run(sf, A("s"))
      local rw3 = run(w2, A("s"))
      check_results("m1_tdup_shared reuse wrapper", ro3, rw3)
      check(rw3.ok and type(rw3.res[1]) == "table" and
            rw3.res[1] ~= tmpl and rw3.res[1][1] == 1 and
            rw3.res[1].c == "s", "m1_tdup_shared reuse: fresh fields")
      check(m1_unchanged(tmpl, snap),
            "m1_tdup_shared reuse: template unchanged")
      local d1_def = safe_dump(sf, "m1_tdup_shared after reuse")
      if d0_def and d1_def then
        check(d1_def == d0_def, "m1_tdup_shared reuse: default dump unchanged")
      end
      local d1 = safe_dump_det(sf, "m1_tdup_shared reuse deterministic")
      if d0 and d1 then
        check(d1 == d0, "m1_tdup_shared reuse: deterministic dump unchanged")
      end
    end

    -- Dump/reload preserves template semantics and fresh copies.
    if d0 then
      local ok_ld, f2 = pcall(loadstring_fn, d0)
      if check(ok_ld and type(f2) == "function",
               "m1_tdup_shared reload: loadstring") then
        local d2 = safe_dump_det(f2, "m1_tdup_shared reloaded deterministic")
        if d2 then
          check(d2 == d0,
                "m1_tdup_shared reload: deterministic dump identical")
        end
        local ts2 = m1_expect_td_templates(f2, "m1_tdup_shared reloaded", 1)
        local tmpl2 = ts2[1]
        local snap2 = tmpl2 and m1_snapshot(tmpl2) or nil
        local w3 = compile_supported(f2, "m1_tdup_shared reloaded")
        if w3 then
          local ro4 = run(f2, A(20))
          local rw4 = run(w3, A(20))
          check_results("m1_tdup_shared reloaded wrapper", ro4, rw4)
          check(rw4.ok and type(rw4.res[1]) == "table" and
                rw4.res[1] ~= tmpl2 and rw4.res[1][1] == 1 and
                rw4.res[1][2] == 2 and rw4.res[1].a == "const" and
                rw4.res[1].b == nil and rw4.res[1].c == 20 and
                rw4.res[1].d == 20,
                "m1_tdup_shared reloaded: fresh template fields")
          check(tmpl2 and snap2 and m1_unchanged(tmpl2, snap2),
                "m1_tdup_shared reloaded: template unchanged")
        end
      end
    end
  end

  -- Alias/MOV branch store into one TDUP local table.
  local af = load_expr("m1_tdup_alias",
    "function(flag, v) local t = {1, 2, a = \"const\"} local u = t " ..
    "if flag then u.x = v else u[3] = v end return u end")
  local ats = af and m1_expect_td_templates(af, "m1_tdup_alias", 1) or {}
  local atmpl = ats[1]
  local asnap = atmpl and m1_snapshot(atmpl) or nil
  local aw = af and compile_supported(af, "m1_tdup_alias")
  if af and aw and atmpl and asnap then
    local ra = run(aw, A(true, 10))
    check_results("m1_tdup_alias true", run(af, A(true, 10)), ra)
    check(ra.ok and type(ra.res[1]) == "table" and ra.res[1] ~= atmpl and
          ra.res[1][1] == 1 and ra.res[1][2] == 2 and
          ra.res[1].a == "const" and ra.res[1].x == 10 and
          ra.res[1][3] == nil, "m1_tdup_alias: alias MOV fields")
    local rb = run(aw, A(false, "z"))
    check_results("m1_tdup_alias false", run(af, A(false, "z")), rb)
    check(rb.ok and type(rb.res[1]) == "table" and rb.res[1] ~= atmpl and
          (not ra.ok or rb.res[1] ~= ra.res[1]) and rb.res[1][1] == 1 and
          rb.res[1][2] == 2 and rb.res[1].a == "const" and
          rb.res[1][3] == "z" and rb.res[1].x == nil,
          "m1_tdup_alias: branch store fields")
    check(m1_unchanged(atmpl, asnap), "m1_tdup_alias: template unchanged")
    collectgarbage("collect")
    check(m1_unchanged(atmpl, asnap),
          "m1_tdup_alias: template unchanged after GC")
  end

  -- Input table copied into local TDUP table; input and template unchanged.
  local ifn = load_expr("m1_tdup_input",
    "function(t, k, v) local u = {1, 2, s = \"pad\", q = nil} " ..
    "u.x = t.x u[k] = v u.nested = t return u end")
  local its = ifn and m1_expect_td_templates(ifn, "m1_tdup_input", 1) or {}
  local itmpl = its[1]
  local isnapl = itmpl and m1_snapshot(itmpl) or nil
  local iw = ifn and compile_supported(ifn, "m1_tdup_input")
  if ifn and iw and itmpl and isnapl then
    local input = { x = 77, [1] = "in-array", nested = {} }
    local insnap = m1_snapshot(input)
    local ro = run(ifn, A(input, "key", "val"))
    local rw = run(iw, A(input, "key", "val"))
    check_results("m1_tdup_input wrapper", ro, rw)
    check(m1_unchanged(input, insnap), "m1_tdup_input: input unchanged")
    check(m1_unchanged(itmpl, isnapl), "m1_tdup_input: template unchanged")
    check(rw.ok and type(rw.res[1]) == "table" and rw.res[1] ~= itmpl and
          rw.res[1][1] == 1 and rw.res[1][2] == 2 and
          rw.res[1].s == "pad" and rw.res[1].q == nil and
          rw.res[1].x == 77 and rw.res[1].key == "val" and
          rw.res[1].nested == input,
          "m1_tdup_input: returned template copy fields")
    collectgarbage("collect")
    check(m1_unchanged(input, insnap),
          "m1_tdup_input: input unchanged after GC")
    check(m1_unchanged(itmpl, isnapl),
          "m1_tdup_input: template unchanged after GC")
  end
end
stats_reset("m1 tdup end")

-- ---------------------------------------------------------------------------
-- M2 expanded accepted shapes (read-only upvalues, strict nested fixed CALL,
-- fixed multiple returns). Added by verifier for M2.
-- ---------------------------------------------------------------------------
stats_reset("m2 expanded start")
do
  local uvchunk = load_chunk("m2_diff_uv_factory", [[
    return function(xi)
      local up = 3
      local s = "m2-up-str"
      local t = { a = 7, [2] = "two" }
      local function add(x) return x + up end
      local function eqs(x) return x == s end
      local function gett(k) return t[k] end
      local w_add, e1 = xi.compile(add)
      if not w_add then return nil, e1 end
      local w_eqs, e2 = xi.compile(eqs)
      if not w_eqs then return nil, e2 end
      local w_gett, e3 = xi.compile(gett)
      if not w_gett then return nil, e3 end
      return { add = add, w_add = w_add, eqs = eqs, w_eqs = w_eqs,
               gett = gett, w_gett = w_gett, t = t }
    end
  ]])
  local uvr = type(uvchunk) == "function" and uvchunk(xi) or nil
  if check(type(uvr) == "table", "m2 expanded: upvalue fixtures compile") then
    local function poscall(label, w, fn, args)
      local ro = run(fn, args)
      local b = stats_get(label .. " before")
      local rw = run(w, args)
      local a = stats_get(label .. " after")
      check_results(label, ro, rw)
      expect_stat(a, "compiled", b.compiled, label)
      expect_stat(a, "rejected", b.rejected, label)
      expect_stat(a, "fallbacks", b.fallbacks, label)
      expect_stat(a, "executed", b.executed + 1, label)
      check(a.xi_insns >= b.xi_insns,
            label .. ": xi_insns nondecreasing across accepted call")
      return ro, rw
    end
    local ro, rw = poscall("m2 upvalue add", uvr.w_add, uvr.add, A(5))
    check(rw.ok and rw.res[1] == 8, "m2 upvalue add result 8")
    ro, rw = poscall("m2 upvalue eqs", uvr.w_eqs, uvr.eqs, A("m2-up-str"))
    check(rw.ok and rw.res[1] == true, "m2 upvalue eqs true")
    ro, rw = poscall("m2 upvalue gett", uvr.w_gett, uvr.gett, A("a"))
    check(rw.ok and rw.res[1] == 7, "m2 upvalue gett result 7")
    local d0 = safe_dump(uvr.add, "m2 upvalue add dump")
    local ok_ld, loaded = pcall(loadstring_fn, d0 or "")
    if check(ok_ld and type(loaded) == "function", "m2 upvalue reload") then
      local wl = compile_supported(loaded, "m2 upvalue reload compile")
      if wl then
        check_results("m2 upvalue reloaded nil differential",
          run(loaded, A(2)), run(wl, A(2)))
      end
    end
  end

  local cfn = load_expr("m2_cal_add1", "function(x) return x + 1 end")
  local wc = cfn and compile_supported(cfn, "m2_cal_add1")
  local kfn = load_expr("m2_call1",
    "function(callee, x) local r = callee(x) return r end")
  local wk = kfn and compile_supported(kfn, "m2_call1")
  if check(cfn and wc and kfn and wk, "m2 expanded nested call compiles") then
    local ro = run(kfn, A(wc, 4))
    local b = stats_get("m2 nested call before")
    local rw = run(wk, A(wc, 4))
    local a = stats_get("m2 nested call after")
    check_results("m2 nested call differential", ro, rw)
    check(rw.ok and rw.res.n == 1 and rw.res[1] == 5,
          "m2 nested call explicit result 5/count 1")
    expect_stat(a, "fallbacks", b.fallbacks, "m2 nested call fallbacks")
    expect_stat(a, "executed", b.executed + 1, "m2 nested call executed")
    expect_stat(a, "compiled", b.compiled, "m2 nested call compiled")
    expect_stat(a, "rejected", b.rejected, "m2 nested call rejected")
    check(a.xi_insns >= b.xi_insns, "m2 nested call xi_insns nondecreasing")
    check(a.xi_insns > 0 or b.xi_insns > 0, "m2 nested call xi_insns nonzero")
    local d0 = safe_dump(kfn, "m2 nested call dump")
    local ok_ld, loaded = pcall(loadstring_fn, d0 or "")
    if check(ok_ld and type(loaded) == "function", "m2 nested call reload") then
      local wl = compile_supported(loaded, "m2 nested call reload compile")
      if wl then
        check(safe_dump(loaded, "m2 nested call reload dump") == d0,
              "m2 nested call reloaded dump identical")
        check_results("m2 nested call reloaded differential",
          run(loaded, A(wc, 4)), run(wl, A(wc, 4)))
      end
    end
  end

  local r4fn = load_expr("m2_ret4",
    "function(x) local t = {} t[1] = x return x, \"s\", t, nil end")
  local wr4 = r4fn and compile_supported(r4fn, "m2_ret4")
  if check(r4fn and wr4, "m2 expanded ret4 compiles") then
    local ro = run(r4fn, A(7))
    local b = stats_get("m2 ret4 before")
    local rw = run(wr4, A(7))
    local a = stats_get("m2 ret4 after")
    check_results("m2 ret4 differential", ro, rw)
    check(rw.ok and rw.res.n == 4 and rw.res[1] == 7 and
          rw.res[2] == "s" and type(rw.res[3]) == "table" and
          rw.res[4] == nil, "m2 ret4 explicit count 4/trailing nil")
    expect_stat(a, "fallbacks", b.fallbacks, "m2 ret4 fallbacks")
    expect_stat(a, "executed", b.executed + 1, "m2 ret4 executed")
    check(a.xi_insns >= b.xi_insns, "m2 ret4 xi_insns nondecreasing")
    local d0 = safe_dump(r4fn, "m2 ret4 dump")
    local ok_ld, loaded = pcall(loadstring_fn, d0 or "")
    if check(ok_ld and type(loaded) == "function", "m2 ret4 reload") then
      local wl = compile_supported(loaded, "m2 ret4 reload compile")
      if wl then
        check_results("m2 ret4 reloaded differential",
          run(loaded, A(3)), run(wl, A(3)))
      end
    end
  end
end

-- Optional extension: repeat/until falls out of the generic CFG/PHI lowering
-- even though the strict M0 subset names only if/while. Either clean rejection
-- or semantically equivalent acceptance is acceptable; verify the observed
-- path (including dump invariance and differential behavior).
local function optional_extension_case(name, src, arg_list)
  local fn = load_expr(name, src)
  if not fn then return end
  local d0 = safe_dump(fn, name .. " original")
  local ok, w, err = pcall(xi.compile, fn)
  check(ok, name .. ": xi.compile did not throw (" .. fmt(w) .. ")")
  if not ok then return end
  if w == nil then
    check(type(err) == "string" and #err > 0,
          name .. ": clean rejection error string")
    if d0 then
      local d1 = safe_dump(fn, name .. " after reject")
      check(d1 == d0, name .. ": dump unchanged after reject")
    end
    return
  end
  if not check(type(w) == "function", name .. ": accepted wrapper") then
    return
  end
  if d0 then
    local d1 = safe_dump(fn, name .. " after accept")
    check(d1 == d0, name .. ": dump unchanged after accept")
  end
  for i, a in ipairs(arg_list) do
    check_results(name .. " wrapper #" .. i, run(fn, a), run(w, a))
  end
end

optional_extension_case("repeat_basic",
  "function(x) local i = 0 repeat i = i + 1 until i >= x return i end",
  { A(0), A(1), A(3), A(3.5), A(2.5), A(-5) })
optional_extension_case("repeat_if",
  "function(n) local i = 0 local s = 0 repeat " ..
  "if i % 2 == 0 then s = s + i else s = s - i end " ..
  "i = i + 1 until i >= n return s end",
  { A(0), A(1), A(2), A(5), A(10), A(2.5) })

-- Repeated rejection of the same function must remain stable.
stats_reset("repeat reject start")
do
  local fn = load_chunk("repeat_reject",
    "return function(t, v) t.x = v return v end")
  if fn then
    local d0 = safe_dump(fn, "repeat_reject")
    for i = 1, 3 do
      local ok, w, err = pcall(xi.compile, fn)
      check(ok, "repeat reject #" .. i .. ": no throw (" .. fmt(w) .. ")")
      if ok then
        check(w == nil and type(err) == "string" and #err > 0,
              "repeat reject #" .. i .. ": nil,err")
      end
      if d0 then
        local d = safe_dump(fn, "repeat_reject #" .. i)
        check(d == d0, "repeat reject #" .. i .. ": dump unchanged")
      end
    end
    local st = stats_get("repeat reject end")
    expect_stat(st, "rejected", 3, "repeat reject rejected")
    expect_stat(st, "compiled", 0, "repeat reject compiled")
    expect_stat(st, "executed", 0, "repeat reject executed")
  end
end

-- Non-function compile must reject cleanly, not raise.
do
  local bad = A(nil, true, false, 0, "function", {}, math.floor)
  for i = 1, bad.n do
    local ok, w, err = pcall(xi.compile, bad[i])
    if check(ok, "non-function compile #" .. i .. ": no throw (" ..
             fmt(w) .. ")") then
      check(w == nil, "non-function compile #" .. i .. ": returns nil")
      check(type(err) == "string" and #err > 0,
            "non-function compile #" .. i .. ": error string")
    end
  end
  local ok, w, err = pcall(xi.compile)
  check(ok, "non-function compile missing arg: no throw (" .. fmt(w) .. ")")
  if ok then
    check(w == nil and type(err) == "string" and #err > 0,
          "non-function compile missing arg: nil,err")
  end

  -- Module remains usable after invalid compile calls.
  local fn = load_expr("after_bad_compile", "function(x) return x + 2 end")
  if fn then
    local w2 = compile_supported(fn, "after_bad_compile")
    if w2 then
      check_results("after_bad_compile works", run(fn, A(3)), run(w2, A(3)))
    end
  end
end

-- ---------------------------------------------------------------------------
-- GC / lifetime / compile-drop stress
-- ---------------------------------------------------------------------------
local function compile_keep_wrapper()
  local f = load_expr("gc_keep_inner", "function(x) return x * 3 - 1 end")
  if not f then return nil end
  return compile_supported(f, "gc_keep_inner")
end

stats_reset("gc stress start")
collectgarbage("collect")
do
  -- Dropping original while keeping wrapper must keep fallback functional.
  local kept_w = compile_keep_wrapper()
  collectgarbage("collect")
  collectgarbage("collect")
  if kept_w then
    local r1 = run(kept_w, A(7))
    check(r1.ok and value_eq(r1.res[1], 20),
          "GC: kept wrapper accepted call after full GC")
    local r2 = run(kept_w, A("7"))
    check(r2.ok and value_eq(r2.res[1], 20),
          "GC: kept wrapper fallback coercion after full GC")
    local r3 = run(kept_w, A("bad"))
    check(not r3.ok and type(r3.err) == "string",
          "GC: kept wrapper fallback still errors after full GC")
  end

  -- TDUP template lifetime: dropping original while keeping wrappers, GC
  -- rooting of template/string constants, fresh copies and weak keys.
  do
    local kept_td = {}
    for i = 1, 24 do
      local src = "function(v, k) local t = {1, 2, s = \"td-k-" .. i ..
        "\", q = nil} t[3] = v t[k] = v return t end"
      local f = load_expr("gc_tdup_" .. i, src)
      if f then
        local ts = m1_expect_td_templates(f, "gc_tdup_" .. i, 1)
        local tmpl = ts[1]
        local snap = tmpl and m1_snapshot(tmpl) or nil
        local d0 = safe_dump(f, "gc_tdup_" .. i)
        local w = compile_supported(f, "gc_tdup_" .. i)
        if w then
          local ro = run(f, A("v" .. i, "k" .. i))
          local rw = run(w, A("v" .. i, "k" .. i))
          check_results("gc_tdup call #" .. i, ro, rw)
          check(rw.ok and type(rw.res[1]) == "table" and
                (not tmpl or rw.res[1] ~= tmpl) and
                rw.res[1][1] == 1 and rw.res[1][2] == 2 and
                rw.res[1][3] == "v" .. i and
                rw.res[1]["k" .. i] == "v" .. i and
                rw.res[1].s == "td-k-" .. i and rw.res[1].q == nil,
                "gc_tdup #" .. i .. ": template/overlay fields")
          check(tmpl and snap and m1_unchanged(tmpl, snap),
                "gc_tdup #" .. i .. ": template unchanged")
          if i % 6 == 0 then kept_td[#kept_td + 1] = { w = w, i = i } end
        end
        if d0 then
          check(safe_dump(f, "gc_tdup_" .. i .. " after") == d0,
                "gc_tdup #" .. i .. ": dump unchanged")
        end
      end
      if i % 8 == 0 then collectgarbage("collect") end
    end
    collectgarbage("collect")
    for _, e in ipairs(kept_td) do
      local r = run(e.w, A("after" .. e.i, "kk" .. e.i))
      check(r.ok and type(r.res[1]) == "table",
            "gc_tdup kept wrapper #" .. e.i .. ": call ok")
      if r.ok and type(r.res[1]) == "table" then
        local t = r.res[1]
        check(t[1] == 1 and t[2] == 2 and t[3] == "after" .. e.i and
              t["kk" .. e.i] == "after" .. e.i and
              t.s == "td-k-" .. e.i and t.q == nil,
              "gc_tdup kept wrapper #" .. e.i .. ": fields after GC")
      end
      if debug and type(debug.getupvalue) == "function" then
        local okg, _name, orig = pcall(debug.getupvalue, e.w, 1)
        if okg and type(orig) == "function" then
          local kts = m1_expect_td_templates(orig,
            "gc_tdup kept #" .. e.i, 1)
          local kt = kts[1]
          check(kt ~= nil and kt[1] == 1 and kt[2] == 2 and
                kt.s == "td-k-" .. e.i,
                "gc_tdup kept #" .. e.i .. ": template constants intact")
        end
      end
    end
    kept_td = nil
    collectgarbage("collect")

    -- TDUP result copies as weak keys clear after strong refs drop.
    local wf = load_expr("gc_tdup_weak",
      "function(x) local t = {1, 2, s = \"td-weak\"} t[1] = x return t end")
    local ww = wf and compile_supported(wf, "gc_tdup_weak")
    if wf and ww then
      local weak
      local function td_weak_phase()
        local wk = setmetatable({}, { __mode = "k" })
        local strong = {}
        for i = 1, 40 do
          local r = run(ww, A(i))
          if check(r.ok and type(r.res[1]) == "table" and
                   r.res[1][1] == i and r.res[1][2] == 2 and
                   r.res[1].s == "td-weak",
                   "gc_tdup_weak fields #" .. i) then
            if i % 8 == 0 then
              wk[r.res[1]] = "weak-td-" .. i
              strong[#strong + 1] = r.res[1]
            end
          end
          if i % 10 == 0 then collectgarbage("collect") end
        end
        collectgarbage("collect")
        for i, obj in ipairs(strong) do
          check(obj[1] == i * 8 and wk[obj] ~= nil,
                "gc_tdup_weak strong #" .. i .. " intact")
        end
        return wk
      end
      weak = td_weak_phase()
      collectgarbage("collect")
      collectgarbage("collect")
      local rem = 0
      for _ in pairs(weak) do rem = rem + 1 end
      check(rem == 0,
            "gc_tdup_weak cleared after dropping strong refs (" .. fmt(rem) .. ")")
    end
    collectgarbage("collect")
  end

  -- Dynamic supported functions: compile, execute, fallback occasionally, drop.
  for i = 1, 120 do
    local src = "function(x) return x * " .. ((i % 5) + 2) ..
                " + " .. (i % 3) .. " end"
    local f = load_expr("gc_gen_" .. i, src)
    if f then
      local d0 = safe_dump(f, "gc_gen_" .. i)
      local w = compile_supported(f, "gc_gen_" .. i)
      if w then
        local x = (i % 17) - 8 + 0.25
        check_results("GC gen accepted #" .. i, run(f, A(x)), run(w, A(x)))
        if i % 37 == 0 then
          local xs = tostring(i)
          check_results("GC gen fallback #" .. i, run(f, A(xs)),
                        run(w, A(xs)))
        end
      end
      if d0 then
        local d1 = safe_dump(f, "gc_gen_" .. i .. " after")
        check(d1 == d0, "GC gen #" .. i .. ": dump unchanged")
      end
    end
    if i % 12 == 0 then collectgarbage("collect") end
  end
  collectgarbage("collect")

  -- Unsupported functions: reject, drop, GC, original still works.
  for i = 1, 60 do
    local chunk = loadstring_fn(
      "return function(t, v) t.x = v return v end",
      "=xi_gc_neg_" .. i)
    local okc, f = pcall(chunk)
    if check(okc and type(f) == "function",
             "GC neg load #" .. i .. " (" .. fmt(f) .. ")") then
      local d0 = safe_dump(f, "gc_neg_" .. i)
      local ok, w, err = pcall(xi.compile, f)
      check(ok and w == nil and type(err) == "string" and #err > 0,
            "GC neg reject #" .. i .. " (" .. fmt(err) .. ")")
      if d0 then
        local d1 = safe_dump(f, "gc_neg_" .. i .. " after")
        check(d1 == d0, "GC neg #" .. i .. ": dump unchanged")
      end
      local r = run(f, A({}, i))
      check(r.ok and r.res.n == 1 and r.res[1] == i,
            "GC neg original works #" .. i)
    end
    if i % 15 == 0 then collectgarbage("collect") end
  end
  collectgarbage("collect")

  -- Dropping wrapper while keeping original: original/dump/recompile still work.
  local f_orig = load_expr("gc_drop_orig", "function(x) return x + 5 end")
  if f_orig then
    local d0 = safe_dump(f_orig, "gc_drop_orig")
    local expected = run(f_orig, A(2))
    local function make_and_drop(f)
      local w = compile_supported(f, "gc_drop_wrapper")
      if w then
        check_results("GC drop wrapper call", expected, run(w, A(2)))
      end
    end
    make_and_drop(f_orig)
    collectgarbage("collect")
    collectgarbage("collect")
    check_results("GC original works after wrapper dropped", expected,
                  run(f_orig, A(2)))
    if d0 then
      local d1 = safe_dump(f_orig, "gc_drop_orig after")
      check(d1 == d0, "GC original dump unchanged after wrapper dropped")
    end
    local w2 = compile_supported(f_orig, "gc_drop_orig recompile")
    if w2 then
      check_results("GC original recompiles after wrapper dropped", expected,
                    run(w2, A(2)))
    end
  end

  -- Compiling the same function many times, keeping wrappers alive across GC.
  local f_dup = load_expr("gc_dup", "function(x) return x + 7 end")
  if f_dup then
    local expected = run(f_dup, A(1))
    local ws = {}
    for i = 1, 48 do
      local w = compile_supported(f_dup, "gc_dup #" .. i)
      if w then ws[#ws + 1] = w end
      if i % 12 == 0 then collectgarbage("collect") end
    end
    if ws[1] then
      check_results("GC dup first wrapper", expected, run(ws[1], A(1)))
    end
    if ws[#ws] then
      check_results("GC dup last wrapper", expected, run(ws[#ws], A(1)))
    end
    ws = nil
    collectgarbage("collect")
    collectgarbage("collect")
    check_results("GC dup original after wrappers dropped", expected,
                  run(f_dup, A(1)))
    local w_after = compile_supported(f_dup, "gc_dup after")
    if w_after then
      check_results("GC dup recompile after GC", expected, run(w_after, A(1)))
    end
  end
  collectgarbage("collect")
end

-- ---------------------------------------------------------------------------
-- Hot trace loop safety and exact accepted/fallback counters
-- ---------------------------------------------------------------------------
local function hotcall(n, f)
  local s = 0
  for i = 1, n do
    s = s + f(i * 0.5)
  end
  return s
end

local function hotmix(n, f)
  local s = 0
  for i = 1, n do
    if i % 4 == 0 then
      s = s + f("5")
    else
      s = s + f(i)
    end
  end
  return s
end

stats_reset("hot loop start")
do
  local fn = load_expr("hot_loop", "function(x) return x + 1 end")
  if fn then
    local ok, w, err = pcall(xi.compile, fn)
    if check(ok and type(w) == "function",
             "hot loop compile (" .. fmt(err) .. ")") then
      local s0 = stats_get("hot loop post-compile")

      local orig_hot = hotcall(20000, fn)
      local wrap_hot = hotcall(20000, w)
      check(value_eq(orig_hot, wrap_hot),
            "hot loop: wrapper matches original (got " .. fmt(wrap_hot) ..
            " vs " .. fmt(orig_hot) .. ")")
      local expected_hot = 100025000
      check(value_eq(wrap_hot, expected_hot),
            "hot loop: explicit expected sum " .. fmt(expected_hot) ..
            " got " .. fmt(wrap_hot))
      local s1 = stats_get("hot loop post-hotcall")
      expect_stat(s1, "executed", s0.executed + 20000,
                  "hot loop accepted executed count")
      expect_stat(s1, "fallbacks", s0.fallbacks, "hot loop accepted fallbacks")
      expect_stat(s1, "compiled", s0.compiled, "hot loop accepted compiled")
      -- xi_insns may be a static lowered-instruction count (increases on
      -- compile) or a dynamic executed-instruction count (increases on calls).
      -- Accept either, but require consistency and non-zero compiled code.
      local dynamic_insns = s1.xi_insns > s0.xi_insns
      check(s1.xi_insns >= s0.xi_insns and s1.xi_insns > 0,
            "hot loop accepted calls: xi_insns nondecreasing and > 0 (" ..
            fmt(s0.xi_insns) .. " -> " .. fmt(s1.xi_insns) .. ")")

      local orig_mix = hotmix(4000, fn)
      local wrap_mix = hotmix(4000, w)
      check(value_eq(orig_mix, wrap_mix),
            "hot mix: wrapper matches original (got " .. fmt(wrap_mix) ..
            " vs " .. fmt(orig_mix) .. ")")
      check(value_eq(wrap_mix, 6009000),
            "hot mix: explicit expected sum 6009000 got " .. fmt(wrap_mix))
      local s2 = stats_get("hot loop post-hotmix")
      expect_stat(s2, "executed", s1.executed + 3000,
                  "hot mix accepted executed count")
      expect_stat(s2, "fallbacks", s1.fallbacks + 1000,
                  "hot mix fallback count")
      expect_stat(s2, "compiled", s1.compiled, "hot mix compiled")
      if dynamic_insns then
        check(s2.xi_insns > s1.xi_insns,
              "hot mix: execution-counted xi_insns increases on accepted calls (" ..
              fmt(s1.xi_insns) .. " -> " .. fmt(s2.xi_insns) .. ")")
      else
        check(s2.xi_insns == s1.xi_insns,
              "hot mix: static xi_insns stays constant across calls (" ..
              fmt(s1.xi_insns) .. " -> " .. fmt(s2.xi_insns) .. ")")
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Hook probe: accepted path must execute zero original Lua bytecode, while
-- fallback must execute the original bytecode. Uses line hooks with JIT off.
-- ---------------------------------------------------------------------------
stats_reset("hook probe start")
do
  local src_name = "=xi_hook_probe"
  local chunk, err = loadstring_fn("return function(a, b) return a + b end",
                                   src_name)
  if check(type(chunk) == "function", "hook probe: load chunk (" ..
           fmt(err) .. ")") then
    local fn = chunk()
    local w = compile_supported(fn, "hook probe")
    if w then
      local target = debug.getinfo(fn, "S").source
      local hits = 0
      local function line_hook()
        for lvl = 1, 4 do
          local info = debug.getinfo(lvl, "S")
          if info and info.source == target then
            hits = hits + 1
            break
          end
        end
      end

      local jit_ok, jitmod = pcall(require, "jit")
      local was_on = false
      if jit_ok and type(jitmod) == "table" and type(jitmod.status) == "function" then
        was_on = jitmod.status() and true or false
        if was_on and type(jitmod.off) == "function" then jitmod.off() end
      end

      local s_before = stats_get("hook probe pre-calls")
      local hook_ok, hook_err = pcall(debug.sethook, line_hook, "l")
      check(hook_ok, "hook probe: debug.sethook enabled (" .. fmt(hook_err) .. ")")
      local r_acc, r_fb, r_bad
      if hook_ok then
        local ok_block, block_err = pcall(function()
          hits = 0
          r_acc = run(w, A(2, 3))
          local acc_hits = hits
          hits = 0
          r_fb = run(w, A("2", 3))
          local fb_hits = hits
          hits = 0
          r_bad = run(w, A("bad", 3))
          local bad_hits = hits
          check(acc_hits == 0,
                "hook probe: accepted numeric call executes no original " ..
                "bytecode (hits=" .. acc_hits .. ")")
          check(fb_hits > 0,
                "hook probe: string fallback executes original bytecode " ..
                "(hits=" .. fb_hits .. ")")
          check(bad_hits > 0,
                "hook probe: erroring fallback executes original bytecode " ..
                "(hits=" .. bad_hits .. ")")
        end)
        pcall(debug.sethook)
        check(ok_block, "hook probe: block completed (" .. fmt(block_err) .. ")")
      end

      if was_on and jitmod and type(jitmod.on) == "function" then jitmod.on() end

      if r_acc then
        check_results("hook probe accepted result", run(fn, A(2, 3)), r_acc)
      end
      if r_fb then
        check_results("hook probe fallback result", run(fn, A("2", 3)), r_fb)
      end
      if r_bad then
        check(not r_bad.ok and type(r_bad.err) == "string",
              "hook probe: invalid fallback errors")
      end

      local s_after = stats_get("hook probe post-calls")
      expect_stat(s_after, "compiled", s_before.compiled, "hook probe compiled")
      expect_stat(s_after, "executed", s_before.executed + 1,
                  "hook probe executed count")
      expect_stat(s_after, "fallbacks", s_before.fallbacks + 2,
                  "hook probe fallbacks count")
      expect_stat(s_after, "rejected", s_before.rejected, "hook probe rejected")
      check(s_after.xi_insns >= s_before.xi_insns and s_after.xi_insns > 0,
            "hook probe: xi_insns nondecreasing and > 0")
    end
  end
end

-- ---------------------------------------------------------------------------
-- Final selftest + PASS/FAIL summary
-- ---------------------------------------------------------------------------
do
  local ok, res = pcall(xi._verify_selftest)
  check(ok and res == true,
        "final selftest: xi._verify_selftest() returns true (ok=" ..
        tostring(ok) .. ", res=" .. fmt(res) .. ")")
end

if failures == 0 then
  print("PASS xi_ssa_diff checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_ssa_diff checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
