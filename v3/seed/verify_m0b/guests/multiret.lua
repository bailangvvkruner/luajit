-- Independent M0b guest: fixed multiple returns, nil holes, empty return,
-- call expansion/truncation, forwarding and multi-return assignment.
-- Top-level still returns one number so documented scalar CLI applies.
return function(n)
  local function three(x)
    return x, x + 1, x + 2
  end
  local function mixed(x)
    if x == 0 then
      return 0, nil, x + 5
    end
    return x - 1, nil, x * 2
  end
  local function none()
  end
  local function fwd(x)
    local a, b, c = three(x)
    return a, b, c
  end
  local function pair()
    return 7, 9
  end
  local acc = 0
  local i = 1
  while i <= n do
    local a, b, c = three(i)
    acc = acc + a + b * 2 + c * 3
    local d, e = three(i + 1)
    acc = acc + d - e
    local p, q, r, s = 1, three(i)
    acc = acc + p + q + r + s
    local m1, m2, m3 = (three(i))
    if m2 == nil and m3 == nil then
      acc = acc + 4
    end
    local x, y, z = mixed(i % 2)
    if y == nil then
      acc = acc + 1
    end
    if z == 0 then
      acc = acc + 2
    end
    local t1, t2, t3, t4 = fwd(i)
    acc = acc + t1 + t2 + t3
    if t4 == nil then
      acc = acc + 5
    end
    local n1, n2 = none()
    if n1 == nil and n2 == nil then
      acc = acc + 6
    end
    local u, v = pair()
    acc = acc + u * v
    i = i + 1
  end
  return acc
end
