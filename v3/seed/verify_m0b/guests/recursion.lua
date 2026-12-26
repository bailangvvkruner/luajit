-- Independent M0b guest: non-tail recursion depth via n + small Fibonacci.
return function(n)
  local function down(k, acc)
    if k <= 0 then
      return acc
    end
    local r = down(k - 1, acc + k)
    return r + 1
  end
  local function fib(k)
    if k < 2 then
      return k
    end
    local a = fib(k - 1)
    local b = fib(k - 2)
    return a + b
  end
  local d = 0
  if n > 0 and n <= 5000 then
    d = down(n, 0)
  end
  local f = 0
  if n >= 0 and n <= 12 then
    f = fib(n)
  else
    f = fib(6)
  end
  return d + f
end
