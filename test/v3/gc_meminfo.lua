-- Profiler consistency and per-category accounting.
local function check(m, where)
  assert(type(m) == "table", where)
  assert(m.total == m.gc_total + m.aux_total, where .. ": total mismatch")
  local sum = 0
  local ntypes = 0
  for _, k in ipairs({"string","table","function","thread","proto",
                       "upvalue","userdata","cdata","trace"}) do
    local t = m.types[k]
    assert(type(t) == "table" and type(t.count) == "number" and
           type(t.bytes) == "number" and t.count >= 0 and t.bytes >= 0, where .. ": " .. k)
    sum = sum + t.bytes
    ntypes = ntypes + 1
  end
  assert(ntypes == 9, where)
  assert(sum == m.gc_total, where .. ": types bytes mismatch")
  assert(m.types_total == sum, where .. ": types_total mismatch")
  local asum = 0
  local naux = 0
  for _, k in ipairs({"stack","table","strbuf","strtab","ctype",
                       "jit","mcode","gcstate","other"}) do
    local v = m.aux[k]
    assert(type(v) == "number" and v >= 0, where .. ": aux " .. k)
    asum = asum + v
    naux = naux + 1
  end
  assert(naux == 9, where)
  assert(asum == m.aux_total, where .. ": aux bytes mismatch")
  assert(m.peak >= m.total, where .. ": peak < total")
  assert(type(m.cycles) == "number" and m.cycles >= 0, where)
  assert(type(m.gc.cycles) == "number" and m.gc.cycles >= 0, where)
  assert(type(m.gc.state) == "string", where)
  return m
end

collectgarbage("collect")
local m0 = check(collectgarbage("meminfo"), "initial")
assert(m0.types.string.count > 0)
assert(m0.types.table.count > 0)
assert(m0.types.thread.count >= 1)
assert(m0.types.proto.count > 0)
assert(m0.aux.stack > 0)
assert(m0.aux.strtab > 0)
assert(m0.aux.gcstate > 0)

-- Allocate a heap full of assorted GC objects.
local strings, tables, funcs = {}, {}, {}
for i = 1, 300 do
  strings[i] = string.rep("s", 40) .. i
  tables[i] = {i, strings[i]}
  local a = i
  funcs[i] = function(x) return a + x end
end
local upvalue_holder = funcs[1]
local co = coroutine.create(function()
  local a = 1
  return function() return a end
end)
local fn = coroutine.resume(co) and select(2, coroutine.resume(co)) or nil
local bufmod = pcall(require, "string.buffer")
local bufs = nil
if bufmod then
  local sb = require("string.buffer").new(512)
  sb:put(string.rep("buffer", 100))
  bufs = sb
end
local hasffi, ffi = pcall(require, "ffi")
local cdata = nil
if hasffi then
  ffi.cdef[[ typedef struct { int x; double y; } gc_api_test_s; ]]
  cdata = ffi.new("gc_api_test_s", 1, 2.0)
  local carr = ffi.new("int[256]")
  cdata = {cdata, carr}
end

-- Execute a JIT-able loop to create trace/mcode memory when the JIT is on.
local function hot(n)
  local x = 0
  for i = 1, n do
    x = x + (i % 7) * 3
  end
  return x
end
local hotres = 0
for i = 1, 100 do hotres = hotres + hot(i) end
assert(hotres > 0)

collectgarbage("collect")
local m1 = check(collectgarbage("meminfo"), "after alloc")
assert(m1.types.string.count > m0.types.string.count)
assert(m1.types.table.count > m0.types.table.count)
assert(m1.types["function"].count > m0.types["function"].count)
assert(m1.types.proto.count >= m0.types.proto.count)
assert(m1.types.thread.count > m0.types.thread.count)
if hasffi then
  assert(m1.types.cdata.count > 0)
  assert(m1.aux.ctype > 0)
end
if bufmod then
  assert(m1.aux.strbuf > 0)
end
assert(m1.aux.table > m0.aux.table)
assert(m1.peak >= m1.total)
assert(m1.cycles >= m0.cycles)

-- Dropping references and collecting must reduce live objects/bytes.
strings, tables, funcs, upvalue_holder, co, fn, bufs, cdata = nil, nil, nil, nil, nil, nil, nil, nil
collectgarbage("collect")
collectgarbage("collect")
local m2 = check(collectgarbage("meminfo"), "after collect")
assert(m2.types.table.count < m1.types.table.count)
assert(m2.types.string.count < m1.types.string.count)
assert(m2.cycles > m1.cycles)
assert(m2.types.trace.count >= 0)

-- limit field mirrors getallocatorlimit and meminfo still works under limit.
local oldlim = collectgarbage("setallocatorlimit", 2^40)
local m3 = check(collectgarbage("meminfo"), "under limit")
assert(m3.limit == (2^40))
collectgarbage("setallocatorlimit", oldlim)
check(collectgarbage("memprofile"), "memprofile")
assert(collectgarbage("allocated") > 0)
assert(collectgarbage("count") > 0)

print("gc_meminfo OK")
