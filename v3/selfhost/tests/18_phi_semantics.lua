-- SSA PHI cleanup/semantics differential test: dead and trivial PHIs, swap
-- cycles, nested control flow, closures over loop variables, parallel
-- assignment, break/return, generic/numeric loops, and varargs/multi-return.
local function out(...)
  print(...)
end
local function sum_list(t)
  local s = 0
  for i = 1, #t do s = s + t[i] end
  return s
end

-- Invariant/trivial PHIs around loops (alive, dead, and unassigned locals).
do
  local base = 7
  local acc = 0
  local unused = 1
  local dead = 2
  local i = 0
  while i < 6 do
    local keep = base
    unused = unused + 1
    dead = dead + i
    acc = acc + keep + i
    i = i + 1
  end
  out("invariant-while", acc, base, i)
end

do
  local v = 10
  local s = 0
  for i = 1, 7 do
    -- Local that is set but never read in the loop; header PHI is dead.
    local only_set = i * 2
    if i % 2 == 0 then
      s = s + v
    else
      s = s + i
    end
  end
  out("dead-local-for", s, v)
end

do
  local flag = false
  local x = 1
  for i = 1, 5 do
    if i == 3 then flag = true end
    if flag then x = x * 2 else x = x + 1 end
  end
  out("trivial-merge-flag", flag, x)
end

-- Parallel-copy PHIs: 2/3-cycles, table swaps, and a sequence in while/for.
do
  local a, b = 1, 2
  for i = 1, 9 do a, b = b, a + b end
  out("swap-fib2", a, b)
  local x, y, z = 1, 2, 3
  local n = 0
  while n < 5 do
    x, y, z = z, x, y
    n = n + 1
  end
  out("swap-cycle3", x, y, z, n)
end

do
  local t = { 10, 20, 30, 40, 50 }
  local i, j = 1, #t
  while i < j do
    t[i], t[j] = t[j], t[i]
    i, j = i + 1, j - 1
  end
  out("table-swap", table.concat(t, ","))
  local k = 2
  local a = { 0, 0, 0 }
  a[k], k, a[k] = 9, 3, 8
  out("parallel-same-target", a[1], a[2], a[3], k)
  local p, q = 5, 6
  p, q, p = q, p, q + p
  out("parallel-dup-local", p, q)
end

-- Nested loops/ifs with short-circuit merges and break/continue-by-guard.
do
  local log = {}
  local total = 0
  for i = 1, 6 do
    for j = 1, 5 do
      if i == 4 and j == 2 then break end
      if j ~= 3 then
        local v = (i < 3) and (j + total) or (i > j and i or j)
        if v % 2 == 0 then total = total + v else total = total + v * 2 end
        log[#log + 1] = i .. ":" .. j .. ":" .. v
      end
      if i == 2 and j == 4 then break end
    end
  end
  out("nested-guard", total, #log, log[1], log[#log])
end

do
  local n = 0
  repeat
    local old = n
    n = n + 1
    if n == 4 then
      n = n + 2
    end
  until old >= 6 or n >= 8
  out("repeat-break-ish", n)
  local rsum = 0
  local k = 0
  repeat
    k = k + 1
    if k % 2 == 1 then rsum = rsum + k end
  until k >= 9
  out("repeat-sum", k, rsum)
end

-- Closures capturing loop variables/cells (per-iteration cells).
do
  local fs = {}
  for i = 10, 13 do
    fs[#fs + 1] = function() return i * i end
  end
  local out1 = {}
  for i = 1, #fs do out1[i] = fs[i]() end
  out("closure-fornum", table.concat(out1, ","))

  local ws = {}
  local w = 1
  while w <= 3 do
    local self = w
    local bump = 10 * w
    ws[#ws + 1] = function(x) self = self + x; return self + bump end
    w = w + 1
  end
  local r = {}
  for i = 1, #ws do
    r[#r + 1] = ws[i](2)
    r[#r + 1] = ws[i](3)
  end
  out("closure-while", table.concat(r, ","))

  local gs = {}
  for idx, val in ipairs({ 4, 5, 6 }) do
    gs[#gs + 1] = function() return idx * 100 + val end
  end
  local gr = {}
  for i = 1, #gs do gr[i] = gs[i]() end
  out("closure-generic", table.concat(gr, ","))
end

-- Multiple returns, varargs, and loops interacting with tuple/params.
do
  local function multi(a, ...)
    local t = { ... }
    local n = select("#", ...)
    local s = 0
    for i = 1, n do
      if t[i] ~= nil then s = s + t[i] end
    end
    return a + s, n, a, (t[1] or -1), ...
  end
  local function pairsum(...)
    local x, y, z = ...
    local s = 0
    for i = 1, select("#", ...) do
      local v = select(i, ...)
      if type(v) == "number" then s = s + v end
    end
    return s, x, y, z
  end
  local a, b, c, d, e, f = multi(3, 4, nil, 11)
  out("multi-vararg", a, b, c, d, e, f)
  local s, x, y, z = pairsum(8, 9, 10, 11)
  out("vararg-pairsum", s, x, y, z)
  local function loopret(n, ...)
    local acc = 0
    for i = 1, n do
      local fx, fy = multi(i, ...)
      acc = acc + fx + fy
      if i == 4 then return acc, i, ... end
    end
    return acc, n
  end
  local lr1, lr2, lr3, lr4 = loopret(6, 2, 5)
  out("loop-return-multi", lr1, lr2, lr3, lr4)
  local packed = { loopret(3, 7, nil) }
  out("table-multi", #packed, packed[1], packed[2], packed[3], packed[4])
end

-- Return from nested loops / every branch, plus recursive accumulation.
do
  local function find_pair(limit)
    for i = 1, limit do
      for j = 1, limit do
        if i * j == 12 and i < j then
          return i, j
        end
      end
    end
    return nil, nil
  end
  out("nested-return", find_pair(10))
  local function branchy(x)
    if x == 0 then
      return 100
    elseif x == 1 then
      x = x + 4
      return x
    else
      local acc = 1
      local i = 1
      while i <= x do
        acc = acc * i
        i = i + 1
      end
      return acc
    end
  end
  out("branchy", branchy(0), branchy(1), branchy(5))
end

-- Generic-for with custom stateless iterator and nested closure/state.
do
  local function range(n)
    local function it(max, cur)
      cur = cur + 1
      if cur <= max then return cur, cur * 2 end
      return nil
    end
    return it, n, 0
  end
  local total = 0
  local fns = {}
  for i, v in range(4) do
    total = total + v
    fns[#fns + 1] = function() return i + v end
  end
  local vals = {}
  for i = 1, #fns do vals[i] = fns[i]() end
  out("generic-custom", total, table.concat(vals, ","))
end
