-- Independent verifier M0a guest: nested tables, string/int keys, hash table
-- growth, string concat/len/equality, missing-key nil reads, table identity,
-- loop allocations for GC/root stress. Keys stay in the documented subset.
return function(n)
  local t = {}
  local m = {}
  local i = 1
  local total = 0
  while i <= n do
    local k = "k" .. "ey"
    local v = i * 2
    m[k] = v
    t[i] = m[k]
    if i == 1 then
      t[i] = t[i] + #k
    else
      t[i] = t[i] + #m
    end
    total = total + t[i] + #k
    i = i + 1
  end
  local j = 1
  while j <= #t do
    local s = "ab" .. "cd"
    if s == "abcd" then
      total = total + t[j]
    else
      total = total + 100
    end
    if t[j + 1] == nil then
      total = total + 7
    end
    j = j + 1
  end
  if t == t then
    total = total + 3
  else
    total = total + 5
  end
  if t == m then
    total = total + 11
  else
    total = total + 13
  end
  local z = nil
  if z == nil then
    total = total + 1
  end
  return total
end
