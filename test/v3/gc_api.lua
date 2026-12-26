-- GC allocator/limit API types and boundary checks.
local function is_intnum(x)
  return type(x) == "number" and x == math.floor(x) and x == x and
         x ~= math.huge and x ~= -math.huge
end

local function check_meminfo(m)
  assert(type(m) == "table")
  assert(type(m.total) == "number" and m.total >= 0)
  assert(type(m.peak) == "number" and m.peak >= m.total)
  assert(type(m.limit) == "number" and m.limit == collectgarbage("getallocatorlimit"))
  assert(type(m.allocated) == "number" and m.allocated == m.total)
  assert(type(m.kb) == "number" and m.kb == m.total / 1024.0)
  assert(type(m.gc_total) == "number" and type(m.aux_total) == "number")
  assert(m.total == m.gc_total + m.aux_total)
  assert(math.abs(m.types_total - m.gc_total) < 1e-9)
  assert(math.abs(m.aux_total - m.types_total) >= 0) -- category total present
  assert(type(m.cycles) == "number" and m.cycles >= 0)
  assert(type(m.limit_hits) == "number" and m.limit_hits >= 0)
  assert(type(m.emergency_gc) == "number" and m.emergency_gc >= 0)
  assert(type(m.limit_errors) == "number" and m.limit_errors >= 0)
  assert(type(m.running) == "boolean" and type(m.paused) == "boolean")
  assert(m.running ~= m.paused)
  for _, name in ipairs({"string","table","function","thread","proto",
                          "upvalue","userdata","cdata","trace"}) do
    local t = m.types[name]
    assert(type(t) == "table")
    assert(type(t.count) == "number" and t.count >= 0 and t.count == math.floor(t.count))
    assert(type(t.bytes) == "number" and t.bytes >= 0)
  end
  for _, name in ipairs({"stack","table","strbuf","strtab","ctype",
                          "jit","mcode","gcstate","other"}) do
    assert(type(m.aux[name]) == "number" and m.aux[name] >= 0)
  end
  assert(type(m.gc) == "table")
  assert(type(m.gc.cycles) == "number")
  assert(type(m.gc.collections) == "number")
  assert(type(m.gc.pause) == "number")
  assert(type(m.gc.stepmul) == "number")
  assert(type(m.gc.state) == "string")
  assert(type(m.gc.running) == "boolean" and type(m.gc.paused) == "boolean")
  assert(type(m.gc.limit_hits) == "number")
  assert(type(m.gc.emergency_gc) == "number")
  assert(type(m.gc.limit_errors) == "number")
end

-- Basic getters and option defaults.
assert(type(collectgarbage("allocated")) == "number")
assert(collectgarbage("allocated") > 0 and is_intnum(collectgarbage("allocated")))
assert(collectgarbage("getallocatorlimit") == 0)
assert(type(collectgarbage("count")) == "number" and collectgarbage("count") > 0)

-- Set/get and old-value return.
local old = collectgarbage("setallocatorlimit", 123456)
assert(old == 0)
assert(collectgarbage("getallocatorlimit") == 123456)
local old2 = collectgarbage("setallocatorlimit", 0)
assert(old2 == 123456)
assert(collectgarbage("getallocatorlimit") == 0)

-- Large but exact finite limits are accepted on 64-bit builds.
if 1e50 > 0 then
  local old3 = collectgarbage("setallocatorlimit", 2^50)
  assert(old3 == 0)
  assert(collectgarbage("getallocatorlimit") == 2^50)
  collectgarbage("setallocatorlimit", 0)
end

-- Invalid limits are Lua errors and leave the limit unchanged.
for _, bad in ipairs({-1, math.huge, -math.huge, 0/0, 1.5}) do
  local ok, err = pcall(collectgarbage, "setallocatorlimit", bad)
  assert(not ok)
  assert(type(err) == "string" and err:find("number out of range", 1, true) ~= nil)
  assert(collectgarbage("getallocatorlimit") == 0)
end
do
  local ok, err = pcall(collectgarbage, "setallocatorlimit", "notanumber")
  assert(not ok and type(err) == "string")
  assert(collectgarbage("getallocatorlimit") == 0)
end

-- meminfo/memprofile shape and self-consistency.
local m = collectgarbage("meminfo")
check_meminfo(m)
local mp = collectgarbage("memprofile")
check_meminfo(mp)
assert(type(collectgarbage("meminfo")) == "table")

-- Existing pause/stepmul options and running state are reflected in meminfo.
local oldpause = collectgarbage("setpause", 175)
assert(type(oldpause) == "number")
m = collectgarbage("meminfo")
assert(m.gc.pause == 175)
collectgarbage("setpause", oldpause)
local oldmul = collectgarbage("setstepmul", 321)
assert(type(oldmul) == "number")
m = collectgarbage("meminfo")
assert(m.gc.stepmul == 321)
collectgarbage("setstepmul", oldmul)
assert(collectgarbage("isrunning") == true)
collectgarbage("stop")
assert(collectgarbage("isrunning") == false)
collectgarbage("restart")
assert(collectgarbage("isrunning") == true)

print("gc_api OK")
