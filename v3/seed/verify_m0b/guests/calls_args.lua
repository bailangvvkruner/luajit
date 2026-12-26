-- Independent M0b guest: call argument count adjustment (missing args are
-- nil, extra args ignored), plus multiple returns of nil/mixed values.
return function(n)
  local function collect(a, b, c)
    local r = 0
    if a ~= nil then
      r = r + a
    else
      r = r + 100
    end
    if b ~= nil then
      r = r + b * 2
    else
      r = r + 20
    end
    if c ~= nil then
      r = r + c * 3
    else
      r = r + 300
    end
    return r, a, b, c
  end
  local acc = 0
  local i = 1
  while i <= n do
    local r1, a1, b1, c1 = collect(i)
    local r2, a2, b2, c2 = collect(i, 5, 7, 9, 11)
    local r3, a3, b3, c3 = collect()
    acc = acc + r1 + r2 + r3
    if b1 == nil and c1 == nil then
      acc = acc + 1
    else
      acc = acc + 1000
    end
    if a2 == i and b2 == 5 and c2 == 7 then
      acc = acc + 2
    else
      acc = acc + 1000
    end
    if a3 == nil and b3 == nil and c3 == nil then
      acc = acc + 3
    else
      acc = acc + 1000
    end
    i = i + 1
  end
  return acc
end
