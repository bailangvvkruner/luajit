-- v3/seed/guest.lua
-- Guest function for the selfhost standalone seed M0a vertical slice.
--
-- Contract: this chunk returns exactly one non-vararg function taking one
-- numeric parameter `n`.  It stays inside the documented selfhost SSA subset
-- compiled by v3/selfhost/compiler.lua and lowered to standalone C by
-- v3/seed/ssa2c.lua.  The stock LuaJIT reference runner (guest_ref.lua) loads
-- the same source directly for `-joff` differential checks.
--
-- The body deliberately mixes numeric loop/control flow (while/if, `%`,
-- arithmetic, comparisons, loop-carried PHIs) with heap allocation (one
-- temporary table per iteration, string concatenation, array/string-key
-- table stores, lengths, string equality) so kernel GC and rooting are
-- exercised on every run.
return function(n)
  local t = {}
  local acc = 0
  local i = 1
  while i <= n do
    local tmp = {}
    tmp["i"] = i
    local s
    if i % 2 == 0 then
      s = "even:" .. "tag"
    else
      s = "odd:" .. "tag"
    end
    if i % 3 == 0 then
      s = s .. "!"
    end
    tmp["s"] = s
    t[i] = tmp["s"]
    acc = acc + #s + tmp["i"]
    i = i + 1
  end
  local j = 1
  local total = 0
  while j <= #t do
    local v = t[j]
    if v == "odd:tag" then
      total = total + j
    else
      total = total + #v
    end
    j = j + 1
  end
  return acc + total
end
