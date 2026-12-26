-- v3/seed/guest_alt.lua
-- Alternate guest for proving the M0b engine is generic: the same compiled
-- engine/main execution path runs this different program solely by swapping
-- generated guest data.  Uses recursive local functions, closures/upvalues,
-- multi-return, tables and strings within the documented subset.
return function(n)
  local scale = 2

  local function pair(a, b)
    return a + b, a - b
  end

  local function mix(k, v)
    if k <= 0 then
      return v, k
    end
    local p, q = pair(v, k)
    local r, s = mix(k - 1, p + q)
    return r, s + k
  end

  local function add_scale(x)
    return x + scale
  end

  local t = {}
  local acc = 0
  local i = 1
  while i <= n do
    local k = i % 4
    local a, b = mix(k, i)
    t["key"] = a
    t[i] = b
    local s = "alt" .. "ernate"
    if s == "alternate" then
      acc = acc + t["key"] + #s
    else
      acc = acc + t[i]
    end
    acc = acc + add_scale(i)
    i = i + 1
  end
  return acc
end
