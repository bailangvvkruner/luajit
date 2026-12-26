-- Regression tests for the existing collectgarbage options.
assert(type(collectgarbage("count")) == "number")
assert(collectgarbage("count") >= 0)
assert(type(gcinfo()) == "number")
assert(gcinfo() >= 0)

local oldpause = collectgarbage("setpause", 150)
assert(type(oldpause) == "number")
assert(collectgarbage("setpause", oldpause) == 150)
local oldmul = collectgarbage("setstepmul", 250)
assert(type(oldmul) == "number")
assert(collectgarbage("setstepmul", oldmul) == 250)

assert(collectgarbage("isrunning") == true)
collectgarbage("stop")
assert(collectgarbage("isrunning") == false)
collectgarbage("restart")
assert(collectgarbage("isrunning") == true)
assert(collectgarbage("isrunning") == true)

assert(type(collectgarbage("step", 0)) == "boolean")
assert(type(collectgarbage("step", 100)) == "boolean")
assert(type(collectgarbage("collect")) == "number")

-- count is in KiB, while allocated is in bytes and tracks it approximately.
collectgarbage("collect")
local c0 = collectgarbage("count")
local a0 = collectgarbage("allocated")
assert(math.abs(c0 * 1024 - a0) / a0 < 0.05)
local big = string.rep("m", 1000000)
local c1 = collectgarbage("count")
assert(c1 - c0 > 500 and c1 - c0 < 5000)
big = nil
collectgarbage("collect")
assert(collectgarbage("count") < c1)

-- Weak tables and finalizers still work through a normal full collection.
local finalized = false
do
  local u = newproxy(true)
  getmetatable(u).__gc = function() finalized = true end
  assert(u ~= nil)
end
local weak = setmetatable({}, {__mode = "v"})
do
  local v = {1, 2, 3}
  weak[1] = v
end
collectgarbage("collect")
collectgarbage("collect")
assert(finalized == true)
assert(weak[1] == nil)

-- Invalid options still raise a Lua argument error.
local ok, err = pcall(collectgarbage, "not-an-option")
assert(not ok and type(err) == "string")
local ok2, err2 = pcall(collectgarbage, "setallocatorlimit", "bogus")
assert(not ok2 and type(err2) == "string")

print("gc_options OK")
