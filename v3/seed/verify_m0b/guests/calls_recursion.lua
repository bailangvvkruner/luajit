-- Independent M0b guest: nested function calls, multiple arguments, return
-- values, recursive factorial and non-tail recursive sum, all inside loops.
return function(n)
  local function addmul(a, b, c)
    local v = a * 2 + b - c
    return v
  end
  local function fact(k)
    if k <= 1 then
      return 1
    end
    local r = k * fact(k - 1)
    return r
  end
  local function sumdown(k, acc)
    if k <= 0 then
      return acc
    end
    local r = sumdown(k - 1, acc + k)
    return r
  end
  local acc = 0
  local i = 1
  while i <= n do
    acc = acc + addmul(i, i % 5, i / 4)
    if i <= 8 then
      acc = acc + fact(i)
    end
    i = i + 1
  end
  local d = 0
  if n > 0 and n <= 40 then
    d = sumdown(n, 0)
  end
  return acc + d
end
