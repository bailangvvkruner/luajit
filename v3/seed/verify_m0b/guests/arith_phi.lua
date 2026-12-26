-- Independent M0b guest: arithmetic/negative modulo/division/comparisons/
-- unary/boolean/nil + loop PHI swap cycles and nested branch merges.
return function(n)
  local a = 1
  local b = 2
  local c = 3
  local i = 1
  local acc = 0
  while i <= n do
    local t1 = a
    local t2 = b
    local t3 = c
    a = t3
    b = t1
    c = t2
    local m = i % 5
    local q = i % -3
    local v = (i * 3 - 7) / 4
    if v > 0 then
      acc = acc + v + m - q
    else
      acc = acc - v * 2
    end
    if i % 4 == 0 then
      acc = acc + a - b + c
    else
      acc = acc + b - c
    end
    i = i + 1
  end
  local x = -n
  local neg = not (x > 10)
  if neg then
    acc = acc + 1.5
  else
    acc = acc + 2.5
  end
  if n == nil then
    acc = acc + 1000
  elseif n < 0 then
    acc = acc + 11
  end
  return acc
end
