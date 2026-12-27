-- Independent M0c verifier guest: tables (integer/string/nested keys,
-- missing keys, identity), strings (concat/len/eq), and heavy temporary
-- table/string/cell allocations in loops for stop-the-world GC stress.
return function(n)
  local function make(k)
    local t = {}
    t[1] = k
    t[2] = k + 1
    local name = "no" .. "de"
    local tag = "ta" .. "g"
    t["name"] = name
    t["tag"] = tag
    local u = {}
    u["inner"] = t
    u[1] = "x" .. "y"
    return u, t
  end
  local acc = 0
  local keep = {}
  local i = 1
  while i <= n do
    local u, t = make(i)
    local j = 1
    local tmp = {}
    while j <= 3 do
      tmp[j] = "s" .. "x"
      j = j + 1
    end
    local s = t["name"] .. ":" .. t["tag"]
    if s == "node:tag" then
      acc = acc + #s + t[1] + t[2] + #u[1]
    else
      acc = acc + 1000
    end
    if u["inner"] == t and u["missing"] == nil then
      acc = acc + 5
    else
      acc = acc + 1000
    end
    if #tmp == 3 and tmp[2] == "sx" then
      acc = acc + #t["name"]
    else
      acc = acc + 1000
    end
    keep[i] = t
    i = i + 1
  end
  local j = 1
  local total = 0
  while j <= #keep do
    local v = keep[j]
    total = total + v[1] + v[2] + #v["name"]
    j = j + 1
  end
  return acc + total
end
