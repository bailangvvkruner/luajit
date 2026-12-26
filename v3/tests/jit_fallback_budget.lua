-- Per-state fallback budget gate for newly recorded JIT operations.
-- Deterministic default/-joff output; trace/fallback assertions when JIT is on.
local u = require("jit.util")
local function eq(a, b, msg)
  if a ~= b then
    error((msg or "mismatch") .. ": " .. tostring(a) .. " ~= " .. tostring(b), 2)
  end
end
assert(type(u.stats) == "function" and type(u.statsreset) == "function",
       "jit.util.stats telemetry unavailable")

local function hot_cat(n)
  local s = "x"
  for i = 1, n do s ..= "y" end
  return #s
end
local function hot_remove2(n)
  local t = {1, 2, 3}
  local sum = 0
  for i = 1, n do
    t[#t+1] = i
    t[#t+1] = i + 1
    sum = sum + table.remove(t, 1) + table.remove(t, 1)
  end
  return sum, #t
end
local function hot_remove1(n)
  local t = {}
  local sum = 0
  for i = 1, n do
    t[#t+1] = i
    sum = sum + table.remove(t)
  end
  return sum
end
local function hot_tonumber(n)
  local sum = 0
  for i = 1, n do
    sum = sum + tonumber("ff", 16) + tonumber("101", 2 + (i % 3))
  end
  return sum
end

-- Budget phase: valid hot loops must compile without NYI/fallback aborts.
u.statsreset()
local catlen = hot_cat(400)
local r2, r2len = hot_remove2(400)
local r1 = hot_remove1(400)
local tn = hot_tonumber(300)
local st = u.stats()
eq(catlen, 401, "concat length")
eq(r2, 159605, "remove2 sum")
eq(r2len, 3, "remove2 final length")
eq(r1, 80200, "remove1 sum")
eq(tn, (255 * 300) + ((10 + 17 + 5) * 100), "tonumber base sum")
if jit.status() then
  assert(st.started > 0 and st.compiled > 0, "budget traces not compiled")
  eq(st.aborted, 0, "unexpected trace abort")
  eq((st.abort.NYIBC or 0), 0, "unexpected NYIBC abort")
  eq((st.nyi_bytecode.COMPOUND or 0), 0, "COMPOUND NYI bytecode")
  eq((st.nyi_bytecode.CAT or 0), 0, "CAT NYI bytecode")
  eq((st.fallback_ff.table_remove or 0), 0, "table.remove fallback")
  eq((st.fallback_ff.tonumber or 0), 0, "tonumber fallback")
  local links = 0
  for _, v in pairs(st.links) do links = links + v end
  assert(links > 0, "budget traces did not link")
end

-- Edge phase: expected fallback edges must be accounted per state.
local function hot_nan_remove(n)
  local t = {1, 2, 3}
  local sum = 0
  for i = 1, n do sum = sum + (table.remove(t, 0/0) or 0) end
  return sum, #t
end
local function hot_num_tonumber(n)
  local sum = 0
  for i = 1, n do sum = sum + tonumber(10, 16) end
  return sum
end
u.statsreset()
local ns, nlen = hot_nan_remove(250)
local nt = hot_num_tonumber(250)
eq(ns, 0, "NaN remove sum")
eq(nlen, 3, "NaN remove keeps table")
eq(nt, 16 * 250, "non-string tonumber result")
local est = u.stats()
if jit.status() then
  assert((est.fallback_ff.table_remove or 0) > 0, "NaN fallback accounting")
  assert((est.fallback_ff.tonumber or 0) > 0, "non-string fallback accounting")
  eq((est.abort.NYIBC or 0), 0, "edge NYIBC abort")
end

-- Reset must clear all budget/fallback counters; rerun stays clean.
u.statsreset()
local z = u.stats()
assert(z.started == 0 and z.compiled == 0 and z.aborted == 0, "reset counts")
assert(next(z.abort) == nil and next(z.fallback_ff) == nil, "reset details")
local catlen2 = hot_cat(400)
eq(catlen2, 401, "post-reset concat")
local st2 = u.stats()
if jit.status() then
  eq(st2.aborted, 0, "post-reset unexpected abort")
  eq((st2.fallback_ff.table_remove or 0), 0, "post-reset remove fallback")
  eq((st2.fallback_ff.tonumber or 0), 0, "post-reset tonumber fallback")
end

print("OK jit_fallback_budget", catlen, r2, r1, tn, ns, nt, catlen2)
