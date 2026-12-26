-- Independent M0b guest: allocations in loop, tables/strings returned across
-- calls and held across further allocations, hash/array/nested keys, missing
-- keys, string concat/len/equality, table identity.
return function(n)
  local function make(k)
    local s = "ab" .. "cd"
    local t = {}
    t[1] = k * 2
    t["key"] = s
    local nested = {}
    nested[1] = k + 1
    t["nested"] = nested
    return t, s .. "x"
  end
  local function burn(k)
    local t = {}
    local i = 1
    while i <= k do
      t[i] = "s" .. "t"
      i = i + 1
    end
    return #t
  end
  local root = {}
  local r, s = make(1)
  root[1] = r
  root["s"] = s
  local acc = 0
  local i = 1
  while i <= n do
    local t, str = make(i)
    acc = acc + burn(8)
    local old = root[1]
    if old["key"] == "abcd" then
      acc = acc + old[1]
    else
      acc = acc + 1000
    end
    if root["s"] == "abcdx" then
      acc = acc + #root["s"]
    else
      acc = acc + 1000
    end
    if old["nested"][1] == 2 then
      acc = acc + 1
    else
      acc = acc + 1000
    end
    if t["nested"][1] == i + 1 then
      acc = acc + 2
    else
      acc = acc + 1000
    end
    if str == "abcdx" then
      acc = acc + 3
    else
      acc = acc + 1000
    end
    if t["missing"] == nil then
      acc = acc + 4
    else
      acc = acc + 1000
    end
    if t == old then
      acc = acc + 500
    else
      acc = acc + 5
    end
    if old == root[1] then
      acc = acc + 6
    else
      acc = acc + 1000
    end
    i = i + 1
  end
  return acc
end
