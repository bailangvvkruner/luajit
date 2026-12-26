-- Allocator limit enforcement, emergency GC, recovery and counters.
local function reset_limit()
  collectgarbage("setallocatorlimit", 0)
end

local function check_consistent()
  local m = collectgarbage("meminfo")
  assert(m.total == m.gc_total + m.aux_total)
  local sum = 0
  for _, t in pairs(m.types) do sum = sum + t.bytes end
  assert(sum == m.gc_total)
  local asum = 0
  for _, v in pairs(m.aux) do asum = asum + v end
  assert(asum == m.aux_total)
  return m
end

assert(collectgarbage("setallocatorlimit", 0) == collectgarbage("getallocatorlimit"))
reset_limit()

-- A limit below the current live set must still trigger GC first, then raise
-- a catchable "not enough memory" error.
collectgarbage("collect")
local m0 = check_consistent()
local base = collectgarbage("allocated")
assert(base > 1000)
local function fail_work()
  local t = {}
  for i = 1, 5000 do
    t[i] = {i, string.rep("x", 80)}
  end
  return t
end
collectgarbage("setallocatorlimit", math.floor(base / 2))
local ok, err = pcall(fail_work)
reset_limit()
assert(not ok, "expected memory limit error")
assert(type(err) == "string" and err:find("not enough memory", 1, true) ~= nil)
local m1 = check_consistent()
assert(m1.limit == 0)
assert(m1.limit_hits > m0.limit_hits)
assert(m1.limit_errors > m0.limit_errors)
assert(m1.emergency_gc > m0.emergency_gc or m1.cycles > m0.cycles)

-- Recovery after clearing the limit: normal allocations still work.
local recovered = {}
for i = 1, 2000 do
  recovered[i] = {i, string.rep("r", 32)}
end
for i = 1, 2000 do
  assert(recovered[i][1] == i and #recovered[i][2] == 32)
end
recovered = nil
collectgarbage("collect")
check_consistent()

-- Exceeding the limit during ordinary garbage allocation must run GC before
-- reporting failure and must clear weak references when reclaiming garbage.
collectgarbage("collect")
local weak = setmetatable({}, {__mode = "v"})
local keep = {}
for i = 1, 1500 do
  keep[i] = {i, tostring(i)}
  weak[i] = keep[i]
end
local current = collectgarbage("allocated")
local pre = check_consistent()
local function gc_work()
  local sum = 0
  for i = 1, 3000 do
    local t = {i, "v" .. i}
    sum = sum + t[1]
  end
  return sum
end
local function str2000() return string.rep("a", 2000) end
local function str20000() return string.rep("z", 20000) end
local function empty_table() return {} end
collectgarbage("setallocatorlimit", current + 4096)
keep = nil
local ok2, res2 = pcall(gc_work)
reset_limit()
local post = check_consistent()
assert(post.limit_hits > pre.limit_hits)
assert(post.emergency_gc > pre.emergency_gc or post.cycles > pre.cycles)
if ok2 then
  assert(res2 == 3000 * 3001 / 2)
else
  assert(type(res2) == "string")
end
local nweak = 0
for _ in pairs(weak) do nweak = nweak + 1 end
assert(nweak == 0, "weak values should be reclaimed by limit-triggered GC")

-- Boundary: allocation that fits under headroom succeeds, one that does not
-- fails cleanly; after reset the process recovers.
collectgarbage("collect")
local base2 = collectgarbage("allocated")
collectgarbage("setallocatorlimit", base2 + 12000)
local ok3, str3 = pcall(str2000)
reset_limit()
assert(ok3 and #str3 == 2000)

collectgarbage("collect")
local base3 = collectgarbage("allocated")
local pre3 = check_consistent()
collectgarbage("setallocatorlimit", base3 + 2048)
local ok4, err4 = pcall(str20000)
reset_limit()
assert(not ok4)
assert(type(err4) == "string" and err4:find("not enough memory", 1, true) ~= nil)
local post3 = check_consistent()
assert(post3.limit_hits > pre3.limit_hits)
assert(post3.limit_errors > pre3.limit_errors)
local check = string.rep("ok", 1000)
assert(#check == 2000)

-- Stopped collector: a limit error must not deadlock or corrupt stop state.
collectgarbage("stop")
reset_limit()
collectgarbage("setallocatorlimit", 1)
local ok5, err5 = pcall(empty_table)
reset_limit()
assert(not ok5 and type(err5) == "string")
collectgarbage("restart")
assert(collectgarbage("isrunning") == true)
collectgarbage("collect")
check_consistent()

print("gc_limit OK")
