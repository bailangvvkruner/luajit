-- v3/seed/guest.lua
-- Primary guest for the selfhost standalone seed M0b generic VM engine.
--
-- Contract: this chunk returns exactly one non-vararg, upvalue-free function
-- taking one numeric parameter `n` and returning one number.  It stays inside
-- the documented M0b SSA subset (no for loops, pow/bitwise ops, globals,
-- varargs, tailcalls, table/list multi-expansion).  The stock LuaJIT
-- reference runner (guest_ref.lua) loads this same source for differential
-- checks.
--
-- The body deliberately exercises:
--   * numeric while/if/elseif/PHIs and arithmetic/comparisons,
--   * tables with string and positive-integer keys, string concat/len/eq,
--   * multiple guest functions via local closures (pair/tri/store/rec/add_bias),
--   * upvalue cells (captured bias and recursive local function self-cell),
--   * non-tail recursive calls with a bounded depth,
--   * 0-return (store), 1-return, 2-return (pair/rec) and 3-return via
--     RETURN fixed values + multi expansion (tri), consumed with CALLM/
--     TUPLEGET and CALL0/1/M forms.
return function(n)
  local bias = 3

  local function add_bias(x)
    return x + bias
  end

  local function store(t, k, v)
    t[k] = v
  end

  local function pair(x)
    return x + 1, x * 2
  end

  local function tri(x)
    if x <= 0 then
      return 0, 0, 0
    end
    return x, pair(x)
  end

  local function rec(k, x)
    if k <= 0 then
      return x, x + 1
    end
    local a, b = rec(k - 1, x + k)
    return a + b, a - b
  end

  local t = {}
  local acc = 0
  local i = 1
  while i <= n do
    local tmp = {}
    local s
    if i % 2 == 0 then
      s = "even:" .. "tag"
    else
      s = "odd:" .. "tag"
    end
    if i % 3 == 0 then
      s = s .. "!"
    end
    store(tmp, "s", s)
    store(tmp, "i", i)
    t[i] = tmp

    local a, b = pair(i)
    local x1, x2, x3 = tri(i)
    local depth = 1 + (i % 5)
    local r1, r2 = rec(depth, i)
    local c = add_bias(a + b + x1 + x2 + x3 + r1 + r2)
    acc = acc + #s + tmp["i"] + c
    i = i + 1
  end

  local j = 1
  local total = 0
  while j <= #t do
    local v = t[j]
    local sv = v["s"]
    local iv = v["i"]
    if sv == "odd:tag" then
      total = total + j + iv
    elseif sv == "even:tag" then
      total = total + #sv + iv
    else
      total = total + #sv + 1
    end
    j = j + 1
  end
  return acc + total
end
