-- Deterministic Lua-subset fuzz generator for LuaJIT v3 XI-SSA C2.
--
-- Pure Lua 5.1/LuaJIT syntax, no production/test-v3 dependencies. The
-- generator returns small valid Lua functions/programs in the documented
-- M0-M5 supported subsets plus a small explicit negative corpus classified
-- as SKIP (expected clean rejection). Fixed-seed corpus + generated cases are
-- deterministic for the same (seed, generated_count) pair.
--
-- Supported positive families:
--   scalar_loop, body_diamond_loop, nested_diamond_loop, table_diamond_loop,
--   table_loop, table_branch_loop, table_header_loop, short_circuit_loop,
--   boolean_loop            -> M0-M5 numeric/boolean/table subsets
--   local_table, string_scalar, upvalue, nested_call, multi_return
--                           -> M1/M2 interpreter subsets (M5 JIT may reject
--                              cleanly; runner counts as expected SKIP)
-- Explicit negative families (expect_xi=reject, expect_jit=reject):
--   numeric_for, pow, global_read, param_table_store, upvalue_write, vararg
--
-- Arguments are supplied as packs { n = select("#", ...), ... } generated
-- fresh per call so table mutations/GC cannot leak between invocations.

local M = {}

local A = 2147483647
local floor = math.floor

local function new_rng(seed)
  local s = tonumber(seed) or 20261227
  s = floor(s) % A
  if s <= 0 then s = s + A - 1 end
  return function(n)
    s = (s * 16807) % A
    if n then return (s % n) + 1 end
    return s
  end
end

local function pick(r, t)
  return t[r(#t)]
end

local function P(...)
  return { n = select("#", ...), ... }
end

local NAN = 0 / 0
local INF = math.huge

local function base_table(over, nils)
  local t = {
    a = 2, b = 3, x = 2, y = 3, z = 4,
    lim = 5, lo = 2, k = 2, q = 1.5,
    [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, [5] = 6,
    [1.5] = 7, [255] = 3,
  }
  if over then
    for k, v in pairs(over) do t[k] = v end
  end
  if nils then
    for _, k in ipairs(nils) do t[k] = nil end
  end
  return t
end

-- Metatable table variant: raw reads must trigger safe fallback to original
-- bytecode; __index is pure and returns numeric values for all keys used.
local function meta_table()
  return setmetatable({}, {
    __index = function(_, k)
      if k == "a" or k == "x" then return 3
      elseif k == "b" or k == "y" then return 4
      elseif k == "z" or k == "q" then return 5
      elseif k == "lim" then return 4
      elseif k == "lo" then return 3
      elseif type(k) == "number" then return 2
      else return 1 end
    end
  })
end

local function scalar_argsets()
  return {
    function() return P(4, 2, 3, 2) end,
    function() return P(0, 2, 3, 2) end,
    function() return P(1, 2, 3, 2) end,
    function() return P(-2, 2, 3, 2) end,
    function() return P(3.5, 2, 3, 2) end,
    function() return P(4, NAN, 3, 2) end,
    function() return P(4, INF, -2.5, 0) end,
    function() return P(4, -0.0, 3, -1) end,
    function() return P(4, "2", 3, 2) end,
    function() return P(4, "bad", 3, 2) end,
    function() return P(4, true, 3, 2) end,
    function() return P(4, nil, 3, 2) end,
    function() return P("4", 2, 3, 2) end,
    function() return P(NAN, 2, 3, 2) end,
    function() return P(true, 2, 3, 2) end,
    function() return P(nil, 2, 3, 2) end,
    function() return P("bad", 2, 3, 2) end,
    function() return P(4, 2, 3, 2, 99, "extra") end,
  }
end

-- Bounded pair for OR short-circuit header; both bounds are finite/small or
-- type-error/zero-trip so random inputs can never create an unbounded loop.
local function bounded_pair_argsets()
  return {
    function() return P(2, 5) end,
    function() return P(5, 2) end,
    function() return P(0, 0) end,
    function() return P(0, 5) end,
    function() return P(4, 2) end,
    function() return P(2, 4) end,
    function() return P(3.5, 2) end,
    function() return P(-1, -2) end,
    function() return P(NAN, 2) end,
    function() return P(2, NAN) end,
    function() return P("3", 5) end,
    function() return P(3, "5") end,
    function() return P(true, 2) end,
    function() return P(2, true) end,
    function() return P(nil, 2) end,
    function() return P(2, nil) end,
    function() return P(2, 4, 99) end,
  }
end

local function table_argsets()
  local B = base_table
  return {
    function() return P(B(), 4, 2, 3, 2) end,
    function() return P(B(), 0, 2, 3, 2) end,
    function() return P(B(), 1, 2, 3, 2) end,
    function() return P(B(), 5, 2, 3, 2) end,
    function() return P(B(), NAN, 2, 3, 2) end,
    function() return P(B(), 4, NAN, 3, 2) end,
    function() return P(B(), 4, "2", 3, 2) end,
    function() return P(B(), 4, "bad", 3, 2) end,
    function() return P(B(), 4, true, 3, 2) end,
    function() return P(B(), 4, nil, 3, 2) end,
    function() return P(B({ a = NAN }), 4, 2, 3, 2) end,
    function() return P(B({ a = INF }), 4, 2, 3, 2) end,
    function() return P(B({ a = -0.0 }), 4, 2, 3, 2) end,
    function() return P(B({ a = "bad" }), 4, 2, 3, 2) end,
    function() return P(B({ [1] = NAN }), 4, 2, 3, 2) end,
    function() return P(B({ [1] = "bad" }), 4, 2, 3, 2) end,
    function() return P(B(nil, { "a" }), 4, 2, 3, 2) end,
    function() return P(B(nil, { 1 }), 4, 2, 3, 2) end,
    function() return P(B({ x = NAN, y = INF, z = -0.0 }), 4, 2, 3, 2) end,
    function() return P(B({ lim = 0 }), 4, 2, 3, 2) end,
    function() return P(B({ lim = 2.5 }), 4, 2, 3, 2) end,
    function() return P(B({ lim = NAN }), 4, 2, 3, 2) end,
    function() return P(B({ lim = -1 }), 4, 2, 3, 2) end,
    function() return P(B({ lim = "3" }), 4, 2, 3, 2) end,
    function() return P(B(nil, { "lim" }), 4, 2, 3, 2) end,
    function() return P(meta_table(), 4, 2, 3, 2) end,
    function() return P(nil, 4, 2, 3, 2) end,
    function() return P(B(), "4", 2, 3, 2) end,
    function() return P(B(), 4, 2, 3, "x") end,
    function() return P(B(), 4, 2, 3, -1) end,
    function() return P(B(), 4, 2, 3, NAN) end,
    function() return P(B(), 4, 2, 3, 1.5) end,
    function() return P(B(), 4, 2, 3, true) end,
    function() return P(B(), 4, 2, 3, nil) end,
    function() return P(B(), 4, 2, 3, 2, 99, "extra") end,
  }
end

local function string_argsets()
  return {
    function() return P("alpha", "beta") end,
    function() return P("beta", "alpha") end,
    function() return P("alpha", "alpha") end,
    function() return P("beta", "beta") end,
    function() return P("gamma", "delta") end,
    function() return P(1, "alpha") end,
    function() return P(true, "beta") end,
    function() return P(nil, "alpha") end,
    function() return P("alpha", nil) end,
    function() return P("alpha", 1) end,
    function() return P(-0.0, "alpha") end,
    function() return P(NAN, "beta") end,
    function() return P("alpha", "beta", 99, "extra") end,
  }
end

local function call_argsets()
  return {
    function() return P(4, 2, 3) end,
    function() return P(0, 2, 3) end,
    function() return P(1, 2, 3) end,
    function() return P(-2, 2, 3) end,
    function() return P(NAN, 2, 3) end,
    function() return P(INF, -2.5, 0) end,
    function() return P(-0.0, 3, -1) end,
    function() return P("2", 3, 2) end,
    function() return P("bad", 3, 2) end,
    function() return P(true, 3, 2) end,
    function() return P(nil, 3, 2) end,
    function() return P(4, 2, 3, 99, "extra") end,
  }
end

local arg_builders = {
  scalar = scalar_argsets,
  bounded_pair = bounded_pair_argsets,
  table = table_argsets,
  string = string_argsets,
  call = call_argsets,
}

function M.argsets(kind)
  local b = arg_builders[kind]
  if not b then error("unknown args kind: " .. tostring(kind)) end
  return b()
end

-- Numeric/boolean expression generator (bounded depth, no GC/unsupported
-- operators). Table loads are only emitted inside arithmetic expressions so
-- M5 trace PHIs receive numeric op results, never raw load defs.
local function gen_num_expr(r, depth, opts)
  opts = opts or {}
  if depth <= 0 then
    local atoms = { "1", "2", "3", "4", "0.5", "-1", "2.5", "8", "a", "b", "c" }
    if opts.allow_i then atoms[#atoms + 1] = "i" end
    if opts.table then
      atoms[#atoms + 1] = "t.a"
      atoms[#atoms + 1] = "t.b"
      atoms[#atoms + 1] = "t.x"
      atoms[#atoms + 1] = "t.y"
      atoms[#atoms + 1] = "t.z"
      atoms[#atoms + 1] = "t[0]"
      atoms[#atoms + 1] = "t[1]"
      atoms[#atoms + 1] = "t[2]"
      atoms[#atoms + 1] = "t[3]"
      if opts.allow_i then atoms[#atoms + 1] = "t[i]" end
      if opts.key then atoms[#atoms + 1] = "t[c]" end
    end
    return pick(r, atoms)
  end
  local ch = r(5)
  if ch == 1 then
    return "(- " .. gen_num_expr(r, depth - 1, opts) .. ")"
  elseif ch <= 4 then
    local op = pick(r, { "+", "-", "*", "/", "%" })
    return "(" .. gen_num_expr(r, depth - 1, opts) .. " " .. op .. " " ..
           gen_num_expr(r, depth - 1, opts) .. ")"
  else
    return gen_num_expr(r, 0, opts)
  end
end

local function gen_cond(r, allow_i)
  local conds = {
    "a > 0", "a < b", "a >= c", "b <= c", "c ~= 0",
    "a == 1", "a ~= b", "a > 2.5", "b < -1",
    "a > 0 and b > 0", "a > 0 or c < 0", "not (a > b)",
  }
  if allow_i then
    conds[#conds + 1] = "i % 2 == 0"
    conds[#conds + 1] = "i < c"
    conds[#conds + 1] = "i == 2"
    conds[#conds + 1] = "i ~= 0"
  end
  return "(" .. pick(r, conds) .. ")"
end

-- Header conjuncts true on the base scalar arguments (n=4,a=2,b=3,c=2,i=0)
-- so known-trace shapes actually enter the loop during base warmup; runtime
-- variants still exercise false/error/zero-trip paths.
local function gen_header_cond(r)
  return pick(r, {
    "(a > 0)", "(a < b)", "(a >= c)", "(c ~= 0)", "(a ~= b)",
    "(a > 0 and b > 0)", "(i % 2 == 0)", "(i < c)",
  })
end

local function gen_scalar_loop(r, k)
  local head
  local h = r(3)
  if h == 1 then
    head = "while i < n do"
  elseif h == 2 then
    head = "while i < n and " .. gen_header_cond(r) .. " do"
  else
    head = "while i < n and " .. gen_header_cond(r) .. " do"
  end
  local expr = gen_num_expr(r, 1 + r(2), { allow_i = true })
  local stmt = pick(r, {
    "s = s + " .. expr,
    "s = s + (" .. expr .. ") * 0.5",
    "s = s - " .. expr,
  })
  local ret = pick(r, { "return s, i", "return s, i, n" })
  return "return function(n, a, b, c)\n" ..
         "  local i = 0\n  local s = 0\n" ..
         "  " .. head .. "\n    " .. stmt .. "\n    i = i + 1\n  end\n" ..
         "  " .. ret .. "\nend"
end

local function gen_diamond_loop(r, k, nested, use_table)
  local opts = { allow_i = true, table = use_table, key = use_table }
  local cond1 = gen_cond(r, true)
  local depths = use_table and 1 or 0
  local function arm_expr()
    if use_table then
      -- Force root arithmetic op so merged PHI operand kind is NUM, not a
      -- raw table-load def (M5 rejects load PHIs).
      local e = gen_num_expr(r, 1 + r(1), { allow_i = true, table = true, key = r(4) == 1 })
      if not e:find("[%+%-%*/%%]") then e = "(" .. e .. " + 1)" end
      return e
    end
    return gen_num_expr(r, 1 + r(1), { allow_i = true })
  end
  local e1, e2, e3 = arm_expr(), arm_expr(), arm_expr()
  local body
  if nested then
    body = "    local x\n" ..
           "    if " .. cond1 .. " then\n" ..
           "      if " .. gen_cond(r, true) .. " then\n" ..
           "        x = " .. e1 .. "\n" ..
           "      else\n" ..
           "        x = " .. e2 .. "\n" ..
           "      end\n" ..
           "    else\n" ..
           "      x = " .. e3 .. "\n" ..
           "    end\n"
  else
    body = "    local x\n" ..
           "    if " .. cond1 .. " then\n" ..
           "      x = " .. e1 .. "\n" ..
           "    else\n" ..
           "      x = " .. e2 .. "\n" ..
           "    end\n"
  end
  return "return function(t, n, a, b, c)\n" ..
         "  local i = 0\n  local s = 0\n" ..
         "  while i < n do\n" .. body ..
         "    s = s + x\n    i = i + 1\n  end\n" ..
         "  return s, i\nend"
end

local function gen_single_arm_loop(r, k)
  local opts = { allow_i = true, table = true, key = r(3) == 1 }
  local e1 = gen_num_expr(r, 1 + r(1), opts)
  if not e1:find("[%+%-%*/%%]") then e1 = "(" .. e1 .. " + 1)" end
  local base = pick(r, { "i", "a", "b" })
  return "return function(t, n, a, b, c)\n" ..
         "  local i = 0\n  local s = 0\n" ..
         "  while i < n do\n" ..
         "    local x = " .. base .. "\n" ..
         "    if " .. gen_cond(r, true) .. " then x = x + " .. e1 .. " end\n" ..
         "    s = s + x\n    i = i + 1\n  end\n" ..
         "  return s, i\nend"
end

local function gen_table_loop(r, k, branch)
  local opts = { allow_i = true, table = true, key = r(3) == 1 }
  local e1 = gen_num_expr(r, 1 + r(2), opts)
  if not e1:find("t%[") and not e1:find("t%.") then
    e1 = "(t.a + " .. e1 .. ")"
  end
  local body
  if branch then
    local e2 = gen_num_expr(r, 1 + r(1), opts)
    if not e2:find("t%[") and not e2:find("t%.") then
      e2 = "(t.b + " .. e2 .. ")"
    end
    body = "    if " .. gen_cond(r, true) .. " then\n" ..
           "      s = s + " .. e1 .. "\n" ..
           "    else\n" ..
           "      s = s + " .. e2 .. "\n" ..
           "    end\n" ..
           "    i = i + 1\n"
  else
    body = "    s = s + " .. e1 .. "\n    i = i + 1\n"
  end
  return "return function(t, n, a, b, c)\n" ..
         "  local i = 0\n  local s = 0\n" ..
         "  while i < n do\n" .. body ..
         "  end\n  return s, i\nend"
end

local function gen_table_header_loop(r, k)
  local opts = { allow_i = true, table = true, key = r(2) == 1 }
  local e1 = gen_num_expr(r, 1 + r(1), opts)
  if not e1:find("t%[") and not e1:find("t%.") then
    e1 = "(t.x + " .. e1 .. ")"
  end
  local head = pick(r, {
    "while i < t.lim do",
    "while i + t[1] < n do",
    "while t.lo > i do",
  })
  return "return function(t, n, a, b, c)\n" ..
         "  local i = 0\n  local s = 0\n" ..
         "  " .. head .. "\n" ..
         "    s = s + " .. e1 .. "\n    i = i + 1\n  end\n" ..
         "  return s, i\nend"
end

local function gen_circuit_loop(r, k)
  local e1 = gen_num_expr(r, 1, { allow_i = true })
  local e2 = gen_num_expr(r, 1, { allow_i = true })
  local e3 = gen_num_expr(r, 1, { allow_i = true })
  return "return function(t, n, a, b, c)\n" ..
         "  local i = 0\n  local s = 0\n  local bv = false\n" ..
         "  while i < n do\n" ..
         "    if " .. gen_cond(r, true) .. " and " .. gen_cond(r, true) .. " then\n" ..
         "      bv = true\n      s = s + " .. e1 .. "\n" ..
         "    elseif " .. gen_cond(r, true) .. " or " .. gen_cond(r, true) .. " then\n" ..
         "      bv = false\n      s = s - " .. e2 .. "\n" ..
         "    else\n" ..
         "      bv = false\n      s = s + " .. e3 .. "\n" ..
         "    end\n" ..
         "    i = i + 1\n  end\n" ..
         "  return s, bv, i\nend"
end

local function gen_boolean_loop(r, k)
  local e1 = gen_num_expr(r, 1, { allow_i = true })
  local e2 = gen_num_expr(r, 1, { allow_i = true })
  local cond = pick(r, { "a > 0", "a > c", "i % 2 == 0", "b <= c", "a ~= 0" })
  return "return function(n, a, b, c)\n" ..
         "  local i = 0\n  local s = 0\n  local bf = true\n" ..
         "  while i < n do\n" ..
         "    if " .. cond .. " then bf = true else bf = false end\n" ..
         "    if bf then s = s + " .. e1 .. " else s = s - " .. e2 .. " end\n" ..
         "    i = i + 1\n  end\n" ..
         "  return s, bf, i\nend"
end

local function gen_local_table(r, k)
  local tdup = (r(2) == 1)
  local op = pick(r, { "+", "-" })
  if tdup then
    return "return function(t, n, a, b, c)\n" ..
           "  local i = 0\n  local s = 0\n  local u = {1, 2, 3}\n" ..
           "  while i < n do\n" ..
           "    u[1] = u[1] " .. op .. " a\n" ..
           "    u[2] = u[1] * 2\n" ..
           "    s = s + u[1] - u[2] + u[3]\n" ..
           "    i = i + 1\n  end\n" ..
           "  return s, u[1], u[2]\nend"
  else
    return "return function(t, n, a, b, c)\n" ..
           "  local i = 0\n  local s = 0\n  local u = {}\n" ..
           "  u[1] = a\n  u.x = b\n" ..
           "  while i < n do\n" ..
           "    u[1] = u[1] + 1\n" ..
           "    u.x = u.x " .. op .. " a\n" ..
           "    s = s + u[1] + u.x\n" ..
           "    i = i + 1\n  end\n" ..
           "  return s, u[1], u.x\nend"
  end
end

local function gen_string_scalar(r, k)
  local tag = pick(r, { "alpha", "beta", "gamma" })
  local ret = pick(r, { "return \"hit\"", "return tag", "return 1, tag" })
  return "return function(x, s)\n" ..
         "  local tag = \"" .. tag .. "\"\n" ..
         "  if x == tag then return \"hit\" end\n" ..
         "  if s == \"beta\" or x == nil then return tag end\n" ..
         "  if x ~= s then " .. ret .. " end\n" ..
         "  return x\nend"
end

local function gen_upvalue(r, k)
  local init = pick(r, { "7", "2", "-3", "1.5" })
  local op = pick(r, { "+", "-", "*" })
  local lit = pick(r, { "1", "2", "3", "0.5" })
  if r(2) == 1 then
    return "return (function()\n" ..
           "  local u = " .. init .. "\n" ..
           "  local function get(x)\n" ..
           "    return (u " .. op .. " x) + " .. lit .. "\n" ..
           "  end\n" ..
           "  local function set(v) u = v end\n" ..
           "  return get, set\n" ..
           "end)()"
  else
    return "return (function()\n" ..
           "  local u = " .. init .. "\n" ..
           "  local function get(x)\n" ..
           "    return u, (u == x), (u ~= nil)\n" ..
           "  end\n" ..
           "  local function set(v) u = v end\n" ..
           "  return get, set\n" ..
           "end)()"
  end
end

local function gen_nested_call(r, k)
  local cop = pick(r, { "+", "-", "*" })
  local clit = pick(r, { "1", "2", "3" })
  local callee = "return function(x, a)\n" ..
                 "  local y = (x " .. cop .. " a) + " .. clit .. "\n" ..
                 "  return y\n" ..
                 "end"
  local sop = pick(r, { "+", "-", "*" })
  local slit = pick(r, { "1", "2" })
  local caller = "return function(f, x, a, b)\n" ..
                 "  local y = (f(x, a))\n" ..
                 "  local z = (y " .. sop .. " b) + " .. slit .. "\n" ..
                 "  return z\n" ..
                 "end"
  return caller, callee
end

local function gen_multi_return(r, k)
  local op = pick(r, { "+", "*" })
  return "return function(n, a, b, c)\n" ..
         "  local x = (a " .. op .. " b) + c\n" ..
         "  local y = x - a\n" ..
         "  return x, y, a, b, c\n" ..
         "end"
end

local function gen_fixed_cases()
  local c = {}
  local function add(id, family, kind, args_kind, source, extra)
    local d = {
      id = id, family = family, kind = kind, args_kind = args_kind,
      source = source, expect_xi = "accept", expect_jit = "auto",
    }
    if extra then
      for k, v in pairs(extra) do d[k] = v end
    end
    c[#c + 1] = d
  end

  add("fixed_001_numeric_loop", "scalar_loop", "fn", "scalar",
    "return function(n, a, b, c)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < n do s = s + (a % 2) * i - b / 2 i = i + 1 end\n" ..
    "  return s, i\nend", { expect_jit = "trace" })

  add("fixed_002_body_diamond", "body_diamond_loop", "fn", "scalar",
    "return function(n, a, b, c)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < n do\n" ..
    "    local x\n" ..
    "    if a > 0 then x = a * i + b else x = a * i - c end\n" ..
    "    s = s + x i = i + 1\n" ..
    "  end\n  return s, i\nend", { expect_jit = "trace" })

  add("fixed_003_nested_diamond", "nested_diamond_loop", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < n do\n" ..
    "    local x\n" ..
    "    if a > 0 then\n" ..
    "      if b > 0 then x = t.x + t[1] else x = t.y - t[1] end\n" ..
    "    else\n" ..
    "      x = t.z * t[1]\n" ..
    "    end\n" ..
    "    s = s + x i = i + 1\n" ..
    "  end\n  return s, i\nend", { expect_jit = "trace" })

  add("fixed_004_single_arm_phi", "body_diamond_loop", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < n do\n" ..
    "    local x = i\n" ..
    "    if a > 0 then x = x + t[1] end\n" ..
    "    s = s + x i = i + 1\n" ..
    "  end\n  return s, i\nend", { expect_jit = "trace" })

  add("fixed_005_boolean_phi_diamond", "boolean_loop", "fn", "scalar",
    "return function(n, a, b, c)\n" ..
    "  local i = 0 local hits = 0 local bf = true\n" ..
    "  while i < n do\n" ..
    "    if a > 0 then bf = true else bf = false end\n" ..
    "    if bf then hits = hits + i + 2 else hits = hits - 1 end\n" ..
    "    i = i + 1\n" ..
    "  end\n  return hits, bf, i\nend", { expect_jit = "trace" })

  add("fixed_006_header_short_and", "short_circuit_loop", "fn", "bounded_pair",
    "return function(n, lim)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < n and lim > i do s = s + i i = i + 1 end\n" ..
    "  return s, i\nend", { expect_jit = "trace" })

  add("fixed_007_header_short_or", "short_circuit_loop", "fn", "bounded_pair",
    "return function(n, lim)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < n or i < lim do s = s + i i = i + 1 end\n" ..
    "  return s, i\nend", { expect_jit = "trace" })

  add("fixed_008_body_short_circuit", "short_circuit_loop", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < n do\n" ..
    "    local x\n" ..
    "    if a > 0 and b > 0 then\n" ..
    "      x = t.a + t[1] + t[i]\n" ..
    "    elseif c > 0 or a > 0 then\n" ..
    "      x = t.b - t[1]\n" ..
    "    else\n" ..
    "      x = t.z * t[1]\n" ..
    "    end\n" ..
    "    s = s + x i = i + 1\n" ..
    "  end\n  return s, i\nend", { expect_jit = "trace" })

  add("fixed_009_boolean_not_phi", "boolean_loop", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0 local bf = true\n" ..
    "  while i < n do\n" ..
    "    if a > 0 then bf = true else bf = false end\n" ..
    "    if not bf then s = s + t[1] else s = s - t[1] end\n" ..
    "    i = i + 1\n" ..
    "  end\n  return s, bf, i\nend", { expect_jit = "trace" })

  add("fixed_010_table_tgets_latch", "table_loop", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < n do s = s + t.x i = i + 1 end\n" ..
    "  return s, i\nend", { expect_jit = "trace" })

  add("fixed_011_table_tgetb_consts", "table_loop", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < n do s = s + t[0] + t[1] + t[255] i = i + 1 end\n" ..
    "  return s, i\nend", { expect_jit = "trace" })

  add("fixed_012_table_tgetv_loopkey", "table_loop", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < n do s = s + t[i] i = i + 1 end\n" ..
    "  return s, i\nend", { expect_jit = "trace" })

  add("fixed_013_table_tgetv_outside_key", "table_loop", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < n do s = s + t[c] i = i + 1 end\n" ..
    "  return s, i\nend", { expect_jit = "trace" })

  add("fixed_014_table_alias_multi", "table_branch_loop", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local u = t local i = 0 local s = 0\n" ..
    "  while i < n do\n" ..
    "    if a > 0 then s = s + u[c] + u[1] else s = s + t.a + t.b end\n" ..
    "    i = i + 1\n" ..
    "  end\n  return s, i\nend", { expect_jit = "trace" })

  add("fixed_015_header_table_bound", "table_header_loop", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i < t.lim do s = s + i i = i + 1 end\n" ..
    "  return s, i\nend", { expect_jit = "trace" })

  add("fixed_016_header_table_tgetb", "table_header_loop", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0\n" ..
    "  while i + t[1] < n do s = s + i i = i + 1 end\n" ..
    "  return s, i\nend", { expect_jit = "trace" })

  add("fixed_017_string_equality", "string_scalar", "fn", "string",
    "return function(x, s)\n" ..
    "  local tag = \"alpha\"\n" ..
    "  if x == tag then return \"hit\" end\n" ..
    "  if s == \"beta\" or x == nil then return tag end\n" ..
    "  if x ~= s then return 1, tag end\n" ..
    "  return x\nend")

  add("fixed_018_upvalue_live", "upvalue", "upvalue", "upvalue",
    "return (function()\n" ..
    "  local u = 10\n" ..
    "  local function get(x) return u, (u == x) end\n" ..
    "  local function set(v) u = v end\n" ..
    "  return get, set\n" ..
    "end)()")

  add("fixed_019_local_table_tdup", "local_table", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0 local u = {1, 2, 3}\n" ..
    "  while i < n do\n" ..
    "    u[1] = u[1] + a\n    u[2] = u[1] * 2\n" ..
    "    s = s + u[1] - u[2] + u[3]\n    i = i + 1\n" ..
    "  end\n  return s, u[1], u[2]\nend")

  add("fixed_020_local_table_tnew", "local_table", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  local i = 0 local s = 0 local u = {}\n" ..
    "  u[1] = a u.x = b\n" ..
    "  while i < n do\n" ..
    "    u[1] = u[1] + 1 u.x = u.x + a\n" ..
    "    s = s + u[1] + u.x\n    i = i + 1\n" ..
    "  end\n  return s, u[1], u.x\nend")

  add("fixed_021_multi_return", "multi_return", "fn", "scalar",
    "return function(n, a, b, c)\n" ..
    "  local x = (a + b) * c\n  local y = x - a\n" ..
    "  return x, y, a, b, c\nend")

  add("fixed_022_nested_call", "nested_call", "call", "call",
    "return function(f, x, a, b)\n" ..
    "  local y = (f(x, a))\n" ..
    "  local z = (y + b) * 2\n" ..
    "  return z\nend",
    { callee = "return function(x, a)\n  local y = x * 2 + a\n  return y\nend" })

  add("fixed_023_scalar_no_loop", "scalar_branch", "fn", "scalar",
    "return function(n, a, b, c)\n" ..
    "  local x = a + b * c\n" ..
    "  if x > n and not (a == b) then x = x - c else x = x + a end\n" ..
    "  if x < 0 or b ~= 0 then return x, false end\n" ..
    "  return x, true\nend")

  add("fixed_024_boolean_no_loop", "scalar_branch", "fn", "scalar",
    "return function(n, a, b, c)\n" ..
    "  local t = (a < b) and (b <= c)\n" ..
    "  local f = (a == n) or (c ~= 0)\n" ..
    "  return t, f, not t\nend")

  -- Explicit negative corpus: expected clean XI rejection (SKIP), original
  -- semantics still must match oracle and dump/bytecode must stay stable.
  add("fixed_025_neg_numeric_for", "negative_unsupported", "fn", "scalar",
    "return function(n, a, b, c)\n" ..
    "  local s = 0\n" ..
    "  for i = 1, n do s = s + i + a end\n" ..
    "  return s\nend", { expect_xi = "reject", expect_jit = "reject" })

  add("fixed_026_neg_pow", "negative_unsupported", "fn", "scalar",
    "return function(n, a, b, c)\n" ..
    "  return (a ^ n) + b\nend",
    { expect_xi = "reject", expect_jit = "reject" })

  add("fixed_027_neg_global", "negative_unsupported", "fn", "scalar",
    "return function(n, a, b, c)\n" ..
    "  return some_undefined_global or n\nend",
    { expect_xi = "reject", expect_jit = "reject" })

  add("fixed_028_neg_param_table_store", "negative_unsupported", "fn", "table",
    "return function(t, n, a, b, c)\n" ..
    "  t[1] = a\n  return t[1] + n\nend",
    { expect_xi = "reject", expect_jit = "reject" })

  add("fixed_029_neg_upvalue_write", "negative_unsupported", "fn", "scalar",
    "local u = 0\n" ..
    "return function(x)\n  u = x\n  return u\nend",
    { expect_xi = "reject", expect_jit = "reject" })

  add("fixed_030_neg_vararg", "negative_unsupported", "fn", "scalar",
    "return function(...)\n  return ...\nend",
    { expect_xi = "reject", expect_jit = "reject" })

  return c
end

-- generated family sequence for a requested generated count
local function family_plan(count)
  local result = {}
  local specs = {
    { "scalar_loop", 100 },
    { "body_diamond_loop", 65 },
    { "table_loop", 45 },
    { "short_circuit_loop", 20 },
    { "boolean_loop", 15 },
    { "local_table", 13 },
    { "string_scalar", 8 },
    { "upvalue", 8 },
    { "nested_call", 8 },
    { "table_header_loop", 10 },
    { "multi_return", 8 },
  }
  local remaining = count
  for _, sp in ipairs(specs) do
    local n = sp[2]
    if n > remaining then n = remaining end
    for _ = 1, n do result[#result + 1] = sp[1] end
    remaining = remaining - n
    if remaining <= 0 then break end
  end
  if remaining > 0 then
    for _ = 1, remaining do result[#result + 1] = "scalar_loop" end
  end
  return result
end

local function gen_case(family, idx, r)
  local id = string.format("gen_%03d_%s", idx, family)
  local d = {
    id = id, family = family, kind = "fn", args_kind = "scalar",
    -- Closed generated loop shapes must be statically accepted, but a
    -- dynamic branch/PHI path may either attach a verified root trace or
    -- cleanly abort/penalize (M5 contract). Interpreter-only families below
    -- override this to "auto" (static rejection is counted SKIP).
    expect_xi = "accept", expect_jit = "trace_clean",
  }
  if family == "scalar_loop" then
    d.source = gen_scalar_loop(r, idx)
  elseif family == "body_diamond_loop" then
    if r(3) == 1 then
      d.family = "single_arm_loop"
      d.args_kind = "table"
      d.source = gen_single_arm_loop(r, idx)
    elseif r(4) == 1 then
      d.family = "nested_diamond_loop"
      d.args_kind = "table"
      d.source = gen_diamond_loop(r, idx, true, true)
    else
      d.args_kind = "table"
      d.source = gen_diamond_loop(r, idx, false, true)
    end
  elseif family == "nested_diamond_loop" then
    d.args_kind = "table"
    d.source = gen_diamond_loop(r, idx, true, true)
  elseif family == "table_loop" then
    d.args_kind = "table"
    d.source = gen_table_loop(r, idx, r(3) == 1)
    if d.source:find("if ", 1, true) then d.family = "table_branch_loop" end
  elseif family == "table_header_loop" then
    d.args_kind = "table"
    d.source = gen_table_header_loop(r, idx)
  elseif family == "short_circuit_loop" then
    if r(2) == 1 then
      d.args_kind = "table"
      d.source = gen_circuit_loop(r, idx)
    else
      local expr = gen_num_expr(r, 1, { allow_i = true })
      d.source = "return function(n, a, b, c)\n" ..
                 "  local i = 0 local s = 0\n" ..
                 "  while i < n and " .. gen_header_cond(r) .. " do\n" ..
                 "    s = s + " .. expr .. " i = i + 1\n" ..
                 "  end\n  return s, i\nend"
    end
  elseif family == "boolean_loop" then
    d.source = gen_boolean_loop(r, idx)
  elseif family == "local_table" then
    d.args_kind = "table"
    d.expect_jit = "auto"
    d.source = gen_local_table(r, idx)
  elseif family == "string_scalar" then
    d.args_kind = "string"
    d.expect_jit = "auto"
    d.source = gen_string_scalar(r, idx)
  elseif family == "upvalue" then
    d.kind = "upvalue"
    d.args_kind = "upvalue"
    d.expect_jit = "auto"
    d.source = gen_upvalue(r, idx)
  elseif family == "nested_call" then
    d.kind = "call"
    d.args_kind = "call"
    d.expect_jit = "auto"
    d.source, d.callee = gen_nested_call(r, idx)
  elseif family == "multi_return" then
    d.expect_jit = "auto"
    d.source = gen_multi_return(r, idx)
  else
    error("unknown family " .. tostring(family))
  end
  return d
end

function M.cases(seed, generated_count, include_fixed)
  seed = seed or 20261227
  generated_count = generated_count or 300
  local r = new_rng(seed)
  local out = {}
  if include_fixed ~= false then
    for _, c in ipairs(gen_fixed_cases()) do out[#out + 1] = c end
  end
  local plan = family_plan(generated_count)
  -- deterministic Fisher-Yates shuffle so family order varies with seed
  for i = #plan, 2, -1 do
    local j = r(i)
    plan[i], plan[j] = plan[j], plan[i]
  end
  for i = 1, #plan do
    out[#out + 1] = gen_case(plan[i], i, r)
  end
  return out, #plan
end

function M.rng(seed)
  return new_rng(seed)
end

-- Keep generator support code off the target JIT so it cannot create
-- harness traces during differential measurement.
do
  local ok, jm = pcall(require, "jit")
  if ok and type(jm) == "table" and type(jm.off) == "function" then
    local fns = {
      new_rng, pick, P, base_table, meta_table,
      scalar_argsets, bounded_pair_argsets, table_argsets,
      string_argsets, call_argsets, gen_num_expr, gen_cond,
      gen_scalar_loop, gen_diamond_loop, gen_single_arm_loop,
      gen_table_loop, gen_table_header_loop, gen_circuit_loop,
      gen_boolean_loop, gen_local_table, gen_string_scalar, gen_upvalue,
      gen_nested_call, gen_multi_return, gen_fixed_cases, family_plan,
      gen_case, M.argsets, M.cases, M.rng,
    }
    for _, f in ipairs(fns) do pcall(jm.off, f) end
  end
end

return M
