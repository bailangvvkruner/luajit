-- Instrumentation boundary regressions: assert-dump guard reentrancy/reset
-- and vmstats edge cases (no-frame coroutine, disabled object counting).

local u = require("jit.util")
local vmstats = u.vmstats

-- Assert dump hook failure must not poison the recursion guard.
local calls = 0
debug.setassertdump(function(info)
  calls = calls + 1
  if calls == 1 then error("hook-failure") end
end)
local ok, err = pcall(function() assert(false, "outer-one") end)
assert(not ok and tostring(err):match("outer%-one$"))
assert(calls == 1)
ok, err = pcall(function() assert(false, "outer-two") end)
assert(not ok and tostring(err):match("outer%-two$"))
assert(calls == 2, "assertdump guard stuck after hook error")
debug.setassertdump(false)

-- A fresh coroutine has no active frame; vmstats must not read out of bounds.
local co = coroutine.create(function() coroutine.yield(1); return 2 end)
local s = vmstats(co)
assert(s.thread == co)
assert(type(s.current_line) == "number")
assert(type(s.current_source) == "string")
assert(type(s.current_what) == "string")
assert(type(s.stack.frames) == "number")
assert(s.stack.frames >= 0 and s.stack.lua_frames >= 0 and s.stack.c_frames >= 0)
assert(s.stack.frames == s.stack.lua_frames + s.stack.c_frames)
local okr, v = coroutine.resume(co)
assert(okr and v == 1)
s = vmstats(co)
assert(s.thread == co and s.stack.frames >= 1)
assert(coroutine.resume(co) == true and coroutine.status(co) == "dead")
s = vmstats(co)
assert(s.thread == co and s.thread_status == "dead")

-- Disabling object counting zeroes only object/GC fields, keeping settings.
local objs = vmstats({ objects = false })
assert(objs.gc.objects == 0 and objs.gc.tables == 0 and objs.gc.threads == 0)
assert(objs.gc.strings == 0 and objs.gc.functions == 0)
assert(objs.gc.pause == 200)
assert(objs.thread_status == "running")

print("fix_instr_limits OK")
