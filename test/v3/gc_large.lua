-- Hardening: huge/overflowing allocation requests must fail cleanly, not crash.
local function check_error(f, what)
  local ok, err = pcall(f)
  if ok then error(what .. " should fail") end
  if not (type(err) == "string" and #err > 0) then
    error(what .. " error type")
  end
  return err
end

-- Huge string requests (length and size multiplication overflow paths).
check_error(function() return string.rep("x", 1e12) end, "string.rep huge")
check_error(function() return string.rep("abc", 2^40) end, "string.rep overflow")
check_error(function() return ("x"):rep(0xffffffff) end, "string.rep huge int")
assert(string.rep("x", -1) == "")
check_error(function() return string.rep("abc", 800000000) end, "string.rep > LJ_MAX_STR")
check_error(function() return "a" .. string.rep("b", 2^31) end, "concat huge")

-- Table allocation overflow and negative-size hardening.
local hasnew, tabnew = pcall(require, "table.new")
if hasnew then
  check_error(function() return tabnew(-1, 0) end, "table.new negative array")
  check_error(function() return tabnew(0, -1) end, "table.new negative hash")
  check_error(function() return tabnew(1e9, 0) end, "table.new huge array")
  check_error(function() return tabnew(0, 1e9) end, "table.new huge hash")
end

-- FFI VLA/cdata size overflow paths, if FFI is available.
local hasffi, ffi = pcall(require, "ffi")
if hasffi then
  check_error(function() return ffi.new("char[?]", 1e12) end, "ffi huge VLA")
  check_error(function() return ffi.new("int[?]", 2^31) end, "ffi huge int VLA")
  check_error(function() return ffi.new("struct { char huge[?]; }", 1e12) end,
              "ffi huge VLS")
end

-- String buffer huge growth path, if available.
local hastab, sb = pcall(require, "string.buffer")
if hastab then
  check_error(function()
    local b = sb.new()
    b:put(string.rep("x", 1000))
    b:resize(2^40)
    return b
  end, "buffer resize huge")
end

-- Deep stack growth must produce a catchable error (limit or stack overflow).
collectgarbage("setallocatorlimit", 0)
local function deep(n)
  if n <= 0 then return 0 end
  return 1 + deep(n - 1)
end
local okdeep, resdeep = pcall(deep, 200000)
assert(type(okdeep) == "boolean")
if okdeep then assert(resdeep == 200000) end

-- Deep allocation chains under a limit must error catchably and recover.
-- Shrink the stack slack left by deep recursion first, then take a baseline
-- that is well above the live set so GC cannot reclaim enough slack to let
-- the allocation chain succeed.
for i = 1, 6 do collectgarbage("collect") end
local base = collectgarbage("allocated")
local function deep_alloc()
  local t = {}
  for i = 1, 500 do t[i] = {i} end
  return t
end
collectgarbage("setallocatorlimit", math.floor(base / 2))
check_error(deep_alloc, "limit during allocation chain")
collectgarbage("setallocatorlimit", 0)
local m = collectgarbage("meminfo")
assert(m.total == m.gc_total + m.aux_total)
assert(m.limit_errors >= 1)

-- Large but valid allocation works and is reclaimed.
local big = string.rep("q", 1000000)
assert(#big == 1000000)
collectgarbage("collect")
big = nil
collectgarbage("collect")
local m2 = collectgarbage("meminfo")
assert(m2.total == m2.gc_total + m2.aux_total)
assert(m2.total < 10000000)

print("gc_large OK")
