-- Independent M0c verifier guest: nested closures (3+ levels), mutable
-- captured cells, forwarded parent upvalues, multiple protos/call frames,
-- multi-return from nested functions, and loop PHIs.  No tail calls.
return function(n)
  local total = 0
  local bias = 2
  local function bump(x)
    total = total + 1
    return x + bias + total
  end
  local function outer(k)
    local acc = k
    local function inner(y)
      acc = acc + y
      local r = bump(acc)
      return r
    end
    local function twice(z)
      local a = inner(z)
      local b = inner(z + 1)
      return a + b, acc
    end
    local i = 1
    while i <= 3 do
      local r, s = twice(i + k)
      acc = acc + r + s
      i = i + 1
    end
    return acc
  end
  local i = 1
  local acc = 0
  while i <= n do
    local v = outer(i)
    acc = acc + v + total
    i = i + 1
  end
  return acc
end
