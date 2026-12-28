-- CP3 verifier-owned deterministic fuzz/differential generator for the
-- current post-M9-fix tree. Covers M6 table stores, M7 numeric-string
-- coercion, M8 pure-helper calls, M9 fixed-array allocation loops, slice
-- eligibility rejections, and general call/alloc/CAT/LEN negative shapes.
-- Pure Lua 5.1/LuaJIT syntax; no dependency on historical test helpers.
local M = {}

local function rng(seed)
  local s = seed % 2147483647
  if s <= 0 then s = s + 2147483646 end
  return function(n)
    s = (s * 16807) % 2147483647
    return (s % n) + 1
  end
end

local function tbl_args(vals, n)
  local t = {}
  for i = 1, n do t[i] = vals[i] end
  return { t, n }
end

local function m6_source(r, idx)
  local a, b, mod = r(9), r(11) - 1, 17 + r(191)
  local src = string.format([[
return function(n)
  local t = {}
  local i = 1
  local s = 0
  while i <= n do
    t[i] = (i * %d + %d) %% %d
    s = s + t[i]
    i = i + 1
  end
  return s, t
end]], a, b, mod)
  return {
    id = string.format("gen_%03d_m6_table_store", idx),
    family = "m6_table_store", expect = "accept", src = src,
    variants = { 0, 1, 3, 6 },
    make_args = function(n) return { n } end,
    inspect_args = false,
    meta = string.format("a=%d,b=%d,mod=%d", a, b, mod),
  }
end

local function m7_source(r, idx)
  local ops = { "add", "sub", "mul", "div", "mod" }
  local opname = ops[r(5)]
  local sym = { add = "+", sub = "-", mul = "*", div = "/", mod = "%" }
  local init = (opname == "mul" or opname == "div") and 1 or 0
  if opname == "mod" then init = 1000 end
  local vals = {}
  for i = 1, 8 do
    local v = (i % 5) + 2
    if opname == "add" and i % 2 == 0 then v = -v end
    vals[i] = tostring(v)
  end
  local src = string.format([[
return function(t, n)
  local i = 1
  local acc = %d
  while i <= n do
    acc = acc %s t[i]
    i = i + 1
  end
  return acc
end]], init, sym[opname])
  return {
    id = string.format("gen_%03d_m7_coercion", idx),
    family = "m7_coercion", expect = "accept", src = src,
    variants = { 0, 1, 2, 5 },
    make_args = function(n) return tbl_args(vals, n) end,
    inspect_args = false,
    meta = "op=" .. opname,
  }
end

local function m8_source(r, idx)
  local a, b, mod = 1 + r(11), r(17), 17 + r(113)
  local c, d, e = 3 + r(19), r(23), 37 + r(61)
  local src = string.format([[
local helper = function(x) return (x * %d + %d) %% %d end
return function(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper((i * %d + %d) %% %d)
    i = i + 1
  end
  return acc %% 1000000007
end]], a, b, mod, c, d, e)
  return {
    id = string.format("gen_%03d_m8_helper", idx),
    family = "m8_helper", expect = "accept", src = src,
    variants = { 0, 1, 3, 5 },
    make_args = function(n) return { n } end,
    inspect_args = false,
    meta = string.format("a=%d,b=%d,m=%d,c=%d,d=%d,e=%d", a, b, mod, c, d, e),
  }
end

local function m9_source(r, idx)
  local nf = 1 + r(3)
  local parts, reads = {}, {}
  for k = 1, nf do
    parts[k] = string.format("i * %d + %d", 2 + r(11), r(13))
    reads[k] = "t[" .. k .. "]"
  end
  local a, b = 2 + r(13), r(17)
  local mode = r(3)
  local rewrite = ""
  if mode == 1 then
    rewrite = string.format("t[1] = i * %d + %d\n", a, b)
  elseif mode == 2 then
    rewrite = string.format("local k = 1\nt[k] = i * %d + %d\n", a, b)
  end
  local src = string.format([[
return function(n)
  local i = 1
  local acc = 0
  while i <= n do
    local t = {%s}
    %sacc = acc + %s
    i = i + 1
  end
  return acc %% 1000000007
end]], table.concat(parts, ", "), rewrite, table.concat(reads, " + "))
  return {
    id = string.format("gen_%03d_m9_alloc", idx),
    family = "m9_alloc", expect = "accept", src = src,
    variants = { 0, 1, 3, 8 },
    make_args = function(n) return { n } end,
    inspect_args = false,
    meta = string.format("nf=%d,mode=%d", nf, mode),
  }
end

local M9_NEG = {
  { "dynamic_key", [[return function(n)
    local i = 1 local acc = 0
    while i <= n do
      local t = {i}
      local k = (i % 2) + 1
      t[k] = i
      acc = acc + t[1]
      i = i + 1
    end
    return acc % 1000000007
  end]] },
  { "string_key", [[return function(n)
    local i = 1 local acc = 0
    while i <= n do
      local t = {i}
      t.x = i
      acc = acc + t.x
      i = i + 1
    end
    return acc % 1000000007
  end]] },
  { "escape_return", [[return function(n)
    local i = 1 local acc = 0
    while i <= n do
      local t = {i}
      acc = acc + t[1]
      if i == n then return t end
      i = i + 1
    end
    return acc % 1000000007
  end]] },
  { "multi_tnew", [[return function(n)
    local i = 1 local acc = 0
    while i <= n do
      local t = {i}
      local u = {i * 2}
      acc = acc + t[1] + u[1]
      i = i + 1
    end
    return acc % 1000000007
  end]] },
}

local function m9_neg_source(r, idx)
  local item = M9_NEG[r(#M9_NEG)]
  return {
    id = string.format("gen_%03d_m9_eligibility_%s", idx, item[1]),
    family = "m9_eligibility_reject", expect = "reject_jit",
    src = item[2], variants = { 0, 1, 3, 5 },
    make_args = function(n) return { n } end, inspect_args = false,
    meta = "shape=" .. item[1],
  }
end

local function gen_call_source(r, idx)
  local a, b = 2 + r(13), r(17)
  local src = string.format([[
local aux = {1, 2, 3, 4, 5}
local helper = function(x)
  aux[(x %% 5) + 1] = x
  return x * %d + %d
end
return function(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc %% 1000000007
end]], a, b)
  return {
    id = string.format("gen_%03d_general_call", idx),
    family = "general_call", expect = "reject_jit", src = src,
    variants = { 0, 1, 3, 5 },
    make_args = function(n) return { n } end, inspect_args = false,
    meta = string.format("a=%d,b=%d", a, b),
  }
end

local function gen_alloc_source(r, idx)
  local a, b, mod = 2 + r(13), r(17), 19 + r(97)
  local src = string.format([[
return function(out, n)
  local i = 1
  local acc = 0
  while i <= n do
    local t = {i * %d + %d, (i + %d) %% %d}
    out[i] = t
    acc = acc + t[1]
    i = i + 1
  end
  return acc %% 1000000007
end]], a, b, a, mod)
  return {
    id = string.format("gen_%03d_general_alloc", idx),
    family = "general_alloc", expect = "reject_jit", src = src,
    variants = { 0, 1, 3, 5 },
    make_args = function(n) return { {}, n } end, inspect_args = true,
    meta = string.format("a=%d,b=%d,m=%d", a, b, mod),
  }
end

local function gen_string_source(r, idx)
  local kind = r(2)
  local a = 2 + r(13)
  local src
  if kind == 1 then
    src = string.format([[
return function(n)
  local i = 1
  local acc = 0
  local s = ""
  while i <= n do
    s = "k" .. (i * %d) .. "!"
    acc = acc + #s
    i = i + 1
  end
  return acc %% 1000000007
end]], a)
  else
    src = string.format([[
return function(n)
  local i = 1
  local acc = 0
  local s = "k%d"
  while i <= n do
    acc = acc + #s
    i = i + 1
  end
  return acc %% 1000000007
end]], a)
  end
  return {
    id = string.format("gen_%03d_general_%s", idx,
                       kind == 1 and "cat" or "len"),
    family = "general_string", expect = "reject_m2", src = src,
    reject_substr = "unsupported bytecode opcode",
    variants = { 0, 1, 3 }, make_args = function(n) return { n } end,
    inspect_args = false,
    meta = kind == 1 and "CAT" or "LEN",
  }
end

local FIXED = {
  {
    id = "fixed_m6_local_readback", family = "m6_table_store",
    expect = "accept", variants = { 0, 1, 4, 8 },
    src = [[return function(n)
      local t = {} local i = 1 local s = 0
      while i <= n do t[i] = i * 3 s = s + t[i] i = i + 1 end
      return s, t
    end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_m6_param_growth", family = "m6_table_store",
    expect = "accept", variants = { 0, 1, 4, 8 },
    src = [[return function(t, n)
      local i = 1
      while i <= n do t[i] = i * 2 i = i + 1 end
      return t
    end]], make_args = function(n) return { {}, n } end,
    inspect_args = true,
  },
  {
    id = "fixed_m7_table_add", family = "m7_coercion",
    expect = "accept", variants = { 0, 1, 3, 6 },
    src = [[return function(t, n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + t[i] i = i + 1 end
      return acc
    end]], make_args = function(n)
      local t = {}
      for i = 1, 6 do t[i] = tostring((i % 5) + 2) end
      return { t, n }
    end, inspect_args = false,
  },
  {
    id = "fixed_m7_table_both", family = "m7_coercion",
    expect = "accept", variants = { 0, 1, 2, 4 },
    src = [[return function(t, n)
      local i = 1 local acc = 0
      while i <= n do local tmp = t.a + t.b acc = acc + tmp i = i + 1 end
      return acc
    end]], make_args = function(n) return { { a = "2", b = "3" }, n } end,
    inspect_args = false,
  },
  {
    id = "fixed_m8_pure_helper", family = "m8_helper",
    expect = "accept", variants = { 0, 1, 3, 7 },
    src = [[local helper = function(x) return (x * 7 + 3) % 97 end
      return function(n)
        local i = 1 local acc = 0
        while i <= n do
          acc = acc + helper((i * 13) % 101)
          i = i + 1
        end
        return acc % 1000000007
      end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_m9_three_reorder", family = "m9_alloc",
    expect = "accept", variants = { 0, 1, 5, 20 },
    src = [[return function(n)
      local i = 1 local acc = 0
      while i <= n do
        local t = {i, i * 2, i * 3}
        acc = acc + t[3] + t[1] + t[2]
        i = i + 1
      end
      return acc % 1000000007
    end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_m9_constant_keys", family = "m9_alloc",
    expect = "accept", variants = { 0, 1, 5, 20 },
    src = [[return function(n)
      local i = 1 local acc = 0
      while i <= n do
        local t = {i, i * 2}
        local k = 1 local j = 2
        t[k] = i * 3
        acc = acc + t[k] + t[j]
        i = i + 1
      end
      return acc % 1000000007
    end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_m9_single_slot", family = "m9_alloc",
    expect = "accept", variants = { 0, 1, 5, 20 },
    src = [[return function(n)
      local i = 1 local acc = 0
      while i <= n do local t = {i} acc = acc + t[1] i = i + 1 end
      return acc % 1000000007
    end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_m7_reject_string_compare", family = "slice_eligibility_reject",
    expect = "reject_jit", variants = { 0, 1, 3 },
    src = [[return function(t, n)
      local i = 1 local r = 0
      while i <= n do
        if t[i] == "1" then r = r + 1 end
        i = i + 1
      end
      return r
    end]], make_args = function(n)
      return { { [1] = "1", [2] = "2", [3] = "1" }, n }
    end, inspect_args = false,
  },
  {
    id = "fixed_m8_reject_impure_helper", family = "slice_eligibility_reject",
    expect = "reject_jit", variants = { 0, 1, 3 },
    src = [[local count = 0
      local helper = function(x) count = count + 1 return (x * 7 + 3) % 97 end
      return function(n)
        local i = 1 local acc = 0
        while i <= n do
          acc = acc + helper((i * 13) % 101)
          i = i + 1
        end
        return acc % 1000000007, count
      end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_m9_reject_string_key", family = "slice_eligibility_reject",
    expect = "reject_jit", variants = { 0, 1, 3 },
    src = [[return function(n)
      local i = 1 local acc = 0
      while i <= n do
        local t = {i}
        t.x = i
        acc = acc + t.x
        i = i + 1
      end
      return acc % 1000000007
    end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_m9_reject_escape", family = "slice_eligibility_reject",
    expect = "reject_jit", variants = { 0, 1, 3 },
    src = [[return function(n)
      local i = 1 local acc = 0
      while i <= n do
        local t = {i}
        acc = acc + t[1]
        if i == n then return t end
        i = i + 1
      end
      return acc % 1000000007
    end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_m9_reject_dynamic_key", family = "slice_eligibility_reject",
    expect = "reject_jit", variants = { 0, 1, 3 },
    src = [[return function(n)
      local i = 1 local acc = 0
      while i <= n do
        local t = {i}
        local k = (i % 2) + 1
        t[k] = i
        acc = acc + t[1]
        i = i + 1
      end
      return acc % 1000000007
    end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_m9_reject_string_coercion", family = "slice_eligibility_reject",
    expect = "reject_m2", reject_substr = "bad arithmetic operand type",
    variants = { 0, 1, 3 },
    src = [[return function(n)
      local i = 1 local acc = 0
      while i <= n do
        local t = {i}
        acc = acc + t[1] + "1"
        i = i + 1
      end
      return acc % 1000000007
    end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_general_call_param", family = "general_call",
    expect = "reject_jit", variants = { 0, 1, 3, 5 },
    src = [[local helper = function(x, out) out[1] = x return x end
      return function(out, n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + helper(i, out) i = i + 1 end
        return acc
      end]], make_args = function(n) return { {}, n } end,
    inspect_args = true,
    inspect_arg_index = 1,
  },
  {
    id = "fixed_general_call_nested", family = "general_call",
    expect = "reject_jit", variants = { 0, 1, 3, 5 },
    src = [[local inner = function(x) return x + 1 end
      local helper = function(x) return inner(x) * 2 end
      return function(n)
        local i = 1 local acc = 0
        while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc % 1000000007
      end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_general_alloc_param", family = "general_alloc",
    expect = "reject_jit", variants = { 0, 1, 3, 5 },
    src = [[return function(out, n)
      local i = 1 local acc = 0
      while i <= n do
        local t = {i}
        out[1] = t
        acc = acc + t[1]
        i = i + 1
      end
      return acc % 1000000007
    end]], make_args = function(n) return { {}, n } end,
    inspect_args = true,
    inspect_arg_index = 1,
  },
  {
    id = "fixed_general_cat_only", family = "general_string",
    expect = "reject_m2", reject_substr = "unsupported bytecode opcode",
    variants = { 0, 1, 3 },
    src = [[return function(n)
      local i = 1 local acc = 0 local s = ""
      while i <= n do s = "k" .. i acc = acc + i i = i + 1 end
      return acc % 1000000007, s
    end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_general_len_only", family = "general_string",
    expect = "reject_m2", reject_substr = "unsupported bytecode opcode",
    variants = { 0, 1, 3 },
    src = [[return function(n)
      local i = 1 local acc = 0 local s = "k"
      while i <= n do acc = acc + #s i = i + 1 end
      return acc % 1000000007
    end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_general_string_literal_arith", family = "general_string",
    expect = "reject_m2", reject_substr = "bad arithmetic operand type",
    variants = { 0, 1, 3 },
    src = [[return function(n)
      local i = 1 local acc = 0
      while i <= n do acc = acc + "3" i = i + 1 end
      return acc
    end]], make_args = function(n) return { n } end,
    inspect_args = false,
  },
  {
    id = "fixed_bench_mixed_workload", family = "general_call_alloc_string",
    bench = "mixed_workload", expect = "reject_m2",
    reject_substr = "unsupported bytecode opcode", variants = { 0, 3, 10 },
    inspect_args = false,
  },
  {
    id = "fixed_bench_string_ops_loop", family = "general_call_alloc_string",
    bench = "string_ops_loop", expect = "reject_m2",
    reject_substr = "unsupported bytecode opcode", variants = { 0, 3, 10 },
    inspect_args = false,
  },
}

function M.generate(seed, ngen)
  local r = rng(seed)
  local out = {}
  for i = 1, #FIXED do out[#out + 1] = FIXED[i] end
  ngen = tonumber(ngen) or 0
  for i = 1, ngen do
    local kind = (i - 1) % 8
    local c
    if kind == 0 then c = m6_source(r, i)
    elseif kind == 1 then c = m7_source(r, i)
    elseif kind == 2 then c = m8_source(r, i)
    elseif kind == 3 then c = m9_source(r, i)
    elseif kind == 4 then c = m9_neg_source(r, i)
    elseif kind == 5 then c = gen_call_source(r, i)
    elseif kind == 6 then c = gen_alloc_source(r, i)
    else c = gen_string_source(r, i) end
    out[#out + 1] = c
  end
  return out, #FIXED, ngen
end

return M
