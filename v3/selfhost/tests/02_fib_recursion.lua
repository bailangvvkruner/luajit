local function fib(n)
  if n < 2 then return n end
  return fib(n - 1) + fib(n - 2)
end
local function fact(n)
  if n <= 1 then return 1 end
  return n * fact(n - 1)
end
print("fib", fib(0), fib(1), fib(5), fib(10), fib(15))
print("fact", fact(0), fact(1), fact(5), fact(8))
local is_even, is_odd
is_even = function(n) if n == 0 then return true end return is_odd(n - 1) end
is_odd = function(n) if n == 0 then return false end return is_even(n - 1) end
print("mutual", is_even(10), is_odd(10), is_even(7), is_odd(7))
local M = {}
function M.calc(n)
  if n <= 1 then return 1 end
  return n + M.calc(n - 1)
end
print("nested", M.calc(6))
local function deep(n)
  if n == 0 then return 0 end
  return 1 + deep(n - 1)
end
print("deep", deep(120))
