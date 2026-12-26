-- Independent verifier M0a guest: arithmetic, negative modulo/div, comparisons,
-- unary/bool/nil, loops and PHIs. Must stay within the documented seed subset.
return function(n)
  local i = -5
  local acc = 0
  while i <= 5 do
    local m = i % 3
    local d = -2
    local q = i % d
    acc = acc + m * 2 + q - (i / 4)
    i = i + 1
  end
  local j = 1
  while j <= n do
    local v = j * 3 - 7
    if v > 0 then
      acc = acc + v / 2
    else
      acc = acc - v
    end
    if v == 0 then
      acc = acc + 100
    end
    j = j + 1
  end
  local a = -n
  local b = not (a > 10)
  if b then
    acc = acc + 1
  else
    acc = acc + 2
  end
  if n == nil then
    acc = acc + 1000
  end
  return acc
end
