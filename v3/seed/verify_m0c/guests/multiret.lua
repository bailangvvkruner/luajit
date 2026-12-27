-- Independent M0c verifier guest: 0/1/2/3/4 return values, nil/boolean/string/
-- number values, call result expansion/truncation, multiple assignment with
-- fixed+multi values, forwarding and nested tuple consumption.
return function(n)
  local function zero()
  end
  local function one(x)
    return x + 1
  end
  local function three(x)
    return x, x + 2, x * 3
  end
  local function mixed(x)
    if x == 0 then
      return nil, false, "z"
    end
    return x, true, x + 5, "k"
  end
  local function forward(x)
    local a, b, c = three(x)
    return a, b, c
  end
  local acc = 0
  local i = 1
  while i <= n do
    local z1, z2 = zero()
    if z1 == nil and z2 == nil then
      acc = acc + 1
    end
    local a, b, c = three(i)
    acc = acc + a + b + c
    local d, e, f, g = mixed(i % 2)
    if i % 2 == 0 then
      if d == nil and e == false and f == "z" and g == nil then
        acc = acc + 7
      end
    else
      if d == i and e == true and f == i + 5 and g == "k" then
        acc = acc + d + f + 3
      end
    end
    local x, y, z = forward(i + 1)
    acc = acc + x + y + z
    local p, q, r = 1, three(i)
    acc = acc + p + q + r
    local s, t = (three(i))
    if t == nil then
      acc = acc + s
    else
      acc = acc + s + t
    end
    local u, v = one(i), one(i + 1)
    acc = acc + u + v
    local m1, m2, m3, m4 = mixed(i % 2)
    if m4 == nil then
      acc = acc + 1
    elseif m4 == "k" then
      acc = acc + 3
    else
      acc = acc + 100
    end
    local n1 = mixed(i % 2)
    if i % 2 == 0 then
      if n1 == nil then
        acc = acc + 2
      end
    else
      if n1 == i then
        acc = acc + 2
      end
    end
    i = i + 1
  end
  return acc
end
