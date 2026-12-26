-- GC allocator-limit regressions: tight-limit JIT recording, threshold restore,
-- recent-list reuse/dedup, and catchable OOM recovery.

-- 1. Tight limit during JIT trace recording must yield a catchable OOM and
-- leave the VM healthy after the limit is cleared.
local function dup()
  local n = 0
  for i = 1, 5000 do
    local s = string.sub("abcdef", 1, 3)
    if s == "abc" then n = n + 1 end
  end
  return n
end
collectgarbage("collect")
local pre = collectgarbage("meminfo")
local base = collectgarbage("allocated")
local lim = base + 1024
collectgarbage("setallocatorlimit", lim)
local ok, err = pcall(dup)
collectgarbage("setallocatorlimit", 0)
local post = collectgarbage("meminfo")
assert(ok == true or (ok == false and tostring(err):match("not enough memory")),
       "unexpected tight-limit result: "..tostring(ok).." "..tostring(err))
assert(post.total == post.gc_total + post.aux_total, "meminfo total mismatch")
assert(post.limit == 0, "limit not cleared")
assert(post.peak >= post.total, "bad peak")

-- 2. Setting a low limit caps threshold; clearing restores the saved threshold.
local before = collectgarbage("meminfo")
local cur = collectgarbage("allocated")
collectgarbage("setallocatorlimit", cur + 1)
local capped = collectgarbage("meminfo")
if before.gc.threshold ~= 9007199254740992 then
  assert(capped.gc.threshold <= cur + 1, "threshold not capped to limit")
end
collectgarbage("setallocatorlimit", 0)
local restored = collectgarbage("meminfo")
assert(restored.gc.threshold == before.gc.threshold,
       "threshold not restored: "..tostring(before.gc.threshold).." -> "..
       tostring(restored.gc.threshold))

-- 3. Repeated interned-string hits must not overflow the recent list and
-- permanently disable emergency GC.
collectgarbage("collect")
base = collectgarbage("allocated")
lim = base + 65536
collectgarbage("setallocatorlimit", lim)
local reused = 0
for i = 1, 20000 do
  local s = ("abcdef"):sub(1, 3)
  if s == "abc" then reused = reused + 1 end
end
assert(reused == 20000)
collectgarbage("setallocatorlimit", 0)
local t = {}
for i = 1, 500 do t[i] = string.rep("x", 100) end
assert(#t == 500)

print("fix_gc_limits OK")
