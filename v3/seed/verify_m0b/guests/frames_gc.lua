-- Independent M0b guest: recursion with multiple return values, allocations
-- in caller/callee frames, arguments/locals/results held across further
-- allocations, returned strings/tables must survive GC stress.
return function(n)
  local function mix(k, t, s)
    local local_str = "x" .. s
    local new_t = {}
    new_t[1] = t[1] + #local_str
    new_t["s"] = local_str
    local burn = {}
    local j = 1
    while j <= 4 do
      burn[j] = "y" .. "z"
      j = j + 1
    end
    if k <= 0 then
      return new_t, local_str, t[1]
    end
    local rt, rs, rn = mix(k - 1, new_t, local_str)
    if rt["s"] ~= nil then
      rn = rn + #rt["s"]
    end
    return rt, rs .. "q", rn + new_t[1]
  end
  local seed = {}
  seed[1] = 3
  local acc = 0
  local i = 1
  while i <= n do
    local depth = i % 7
    local tt, ss, nn = mix(depth, seed, "ab")
    local burn = {}
    local j = 1
    while j <= 5 do
      burn[j] = "k" .. "m"
      j = j + 1
    end
    if tt["s"] == "xab" then
      acc = acc + 1
    else
      acc = acc + 1000
    end
    if #ss >= 2 then
      acc = acc + #ss
    else
      acc = acc + 1000
    end
    if nn == seed[1] then
      acc = acc + 2
    else
      acc = acc + 3
    end
    i = i + 1
  end
  return acc
end
