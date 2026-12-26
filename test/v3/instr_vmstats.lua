-- VM introspection API tests. Run with and without -joff.
local u = require("jit.util")
local vmstats = u.vmstats
local vmstate = debug.vmstate

local function keys(t)
  local out = {}
  for k in pairs(t) do out[#out+1] = k end
  table.sort(out)
  return table.concat(out, ",")
end

local function hasfields(t, fields, label)
  assert(type(t) == "table", label .. ": not a table")
  for _, k in ipairs(fields) do
    assert(t[k] ~= nil, label .. ": missing field " .. k)
  end
end

assert(type(vmstats) == "function", "jit.util.vmstats missing")
assert(type(debug.vmstats) == "function", "debug.vmstats missing")
assert(type(vmstate) == "function", "debug.vmstate missing")

local st = vmstats()
assert(type(st) == "table")
hasfields(st, {
  "abi", "arch", "build", "current", "current_func", "current_line",
  "current_name", "current_rawsource", "current_source", "current_what",
  "gc", "jit", "lua_version", "lua_version_num", "os", "stack",
  "thread", "thread_status", "thread_status_id", "version", "version_num",
  "vmstate", "vmstate_id", "vmstate_trace"
}, "top")
assert(st.abi == 1)
assert(type(st.version) == "string" and #st.version > 0)
assert(type(st.version_num) == "number" and st.version_num > 0)
assert(type(st.arch) == "string" and #st.arch > 0)
assert(type(st.os) == "string" and #st.os > 0)
assert(st.lua_version == "Lua 5.1" and st.lua_version_num == 501)

hasfields(st.build, {"jit", "ffi", "profile", "gc64", "dualnum", "fpu",
  "buffer", "flags"}, "build")
local flags = st.build.flags
assert(type(flags) == "number" and flags >= 0)
local function bit(v, n) return math.floor(v / 2^n) % 2 == 1 end
assert(bit(flags, 0) == st.build.jit)
assert(bit(flags, 1) == st.build.ffi)
assert(bit(flags, 2) == st.build.profile)
assert(bit(flags, 3) == st.build.gc64)
assert(bit(flags, 4) == st.build.dualnum)
assert(bit(flags, 5) == st.build.fpu)
assert(bit(flags, 6) == st.build.buffer)

hasfields(st.gc, {"state", "state_id", "total", "threshold", "estimate",
  "debt", "pause", "stepmul", "objects", "tables", "functions", "strings",
  "protos", "threads", "cdata", "udata", "upvalues", "traces",
  "strings_interned"}, "gc")
local gcs = {pause=0, propagate=1, atomic=2, sweepstring=3, sweep=4, finalize=5}
assert(gcs[st.gc.state] == st.gc.state_id,
  "gc state id mismatch: " .. tostring(st.gc.state))
assert(st.gc.total >= 0 and st.gc.threshold >= 0)
assert(st.gc.pause == 200 and st.gc.stepmul == 200)
assert(st.gc.objects > 0 and st.gc.tables > 0 and st.gc.functions > 0)
assert(st.gc.strings > 0 and st.gc.strings_interned > 0)
assert(st.gc.protos > 0)
assert(st.gc.threads >= 1)
local sum = st.gc.tables + st.gc.functions + st.gc.strings + st.gc.protos +
  st.gc.threads + st.gc.cdata + st.gc.udata + st.gc.upvalues + st.gc.traces
assert(sum == st.gc.objects, "gc object type counts don't sum")

hasfields(st.jit, {"compiled", "on", "flags", "state", "state_id", "pending",
  "current_trace", "parent_trace", "trace_count", "trace_limit",
  "ir_instructions", "ir_constants", "mcode_bytes", "mcode_alloc",
  "mcode_limit", "abort_count", "blacklist_count", "penalty_active",
  "hotloop", "hotexit", "maxrecord", "maxside", "maxmcode"}, "jit")
assert(st.jit.compiled == true, "JIT should be compiled into this build")
assert(st.jit.on == jit.status(), "jit.on differs from jit.status()")
assert(type(st.jit.state) == "string")
assert(st.jit.state == "idle" and st.jit.pending == false)
assert(st.jit.trace_count >= 0 and st.jit.trace_limit > 0)
assert(st.jit.ir_instructions >= 0 and st.jit.ir_constants >= 0)
assert(st.jit.mcode_bytes >= 0 and st.jit.mcode_alloc >= 0)
assert(st.jit.mcode_limit > 0)
assert(st.jit.abort_count >= 0 and st.jit.blacklist_count >= 0)
assert(st.jit.penalty_active >= 0)
assert(st.jit.hotloop > 0 and st.jit.hotexit > 0)
assert(st.jit.maxrecord > 0 and st.jit.maxside > 0 and st.jit.maxmcode > 0)

hasfields(st.stack, {"frames", "lua_frames", "c_frames", "depth", "slots",
  "size"}, "stack")
assert(st.stack.frames >= 0 and st.stack.lua_frames >= 0)
assert(st.stack.c_frames >= 0)
assert(st.stack.frames == st.stack.lua_frames + st.stack.c_frames)
assert(st.stack.depth >= 0 and st.stack.slots == st.stack.depth)
assert(st.stack.size >= st.stack.depth)

assert(type(st.thread) == "thread")
assert(st.thread_status == "running" and st.thread_status_id == 0)
assert(type(st.vmstate) == "string" and st.vmstate_id ~= 0)
assert(type(st.vmstate_trace) == "number")

-- Current frame info and aliases.
local function current_probe()
  local info = debug.getinfo(1, "Slnf"); local s = vmstats({objects=false})
  return s, info
end
local cs, ci = current_probe()
assert(cs.current.line == ci.currentline,
  "current line mismatch: " .. tostring(cs.current.line) .. " vs " ..
  tostring(ci.currentline))
assert(cs.current_line == ci.currentline)
assert(cs.current.what == "Lua" and cs.current_what == "Lua")
assert(cs.current.short_src == ci.short_src)
assert(cs.current_func == ci.func)
assert(cs.current.source == ci.source and cs.current_rawsource == ci.source)
assert(cs.current_line >= 0 and cs.current.nups >= 0 and cs.current.nparams >= 0)
hasfields(cs.current, {"source", "short_src", "line", "linedefined",
  "lastlinedefined", "what", "name", "namewhat", "nups", "nparams",
  "isvararg", "func"}, "current")

-- Stack frame counting under recursion.
local function rec(n)
  if n == 0 then return vmstats({objects=false}) end
  local r = rec(n - 1)
  return r
end
local rs = rec(30)
assert(rs.stack.lua_frames >= 30, "too few Lua frames: " .. rs.stack.lua_frames)
assert(rs.stack.frames >= 31)
assert(rs.stack.frames == rs.stack.lua_frames + rs.stack.c_frames)
assert(rs.stack.depth > 0 and rs.stack.size >= rs.stack.depth)

-- GC object growth/shrink and objects=false option.
local g1 = vmstats()
local tmp = {}
for i = 1, 200 do tmp[i] = {} end
local g2 = vmstats()
assert(g2.gc.objects > g1.gc.objects, "GC object count did not grow")
tmp = nil
collectgarbage("collect"); collectgarbage("collect")
local g3 = vmstats()
assert(g3.gc.objects < g2.gc.objects, "GC object count did not shrink")
local g4 = vmstats({objects = false})
assert(g4.gc.objects == 0 and g4.gc.tables == 0 and g4.gc.threads == 0)
assert(g4.gc.total >= 0 and g4.gc.pause == 200)
assert(type(g4.gc.state) == "string")

-- Coroutine thread introspection.
local co = coroutine.create(function()
  local x = 42
  coroutine.yield(x)
  return x + 1
end)
assert(coroutine.resume(co) == true)
local co_st = vmstats(co)
assert(co_st.thread == co)
assert(co_st.thread_status == "suspended" and co_st.thread_status_id == 1)
assert(co_st.current.what == "Lua")
local co_st2 = vmstats({thread = co, objects = false})
assert(co_st2.thread == co and co_st2.gc.objects == 0)
local co_vs = vmstate(co)
assert(co_vs.thread == co and co_vs.thread_status == "suspended")
assert(coroutine.resume(co) == true)
assert(coroutine.status(co) == "dead")
local dead_st = vmstats(co)
assert(dead_st.thread == co and dead_st.thread_status == "dead" and
       dead_st.thread_status_id == 3)

-- vmstate() and vmstats() share schema.
assert(keys(vmstate()) == keys(vmstats({objects = false})))
assert(type(vmstate()) == "table")
assert(type(vmstats(true)) == "table")

-- Query is callable from pcall and reports argument errors safely.
local ok, res = pcall(function() return vmstats({objects = false}) end)
assert(ok and type(res) == "table")
assert(pcall(vmstats, 123) == false)
assert(pcall(vmstate, 123) == false)
assert(pcall(vmstats, "bad") == false)

-- No side effects on JIT state/query safety.
local s1 = vmstats({objects = false})
local s2 = vmstats({objects = false})
assert(s1.jit.trace_count == s2.jit.trace_count)
assert(s1.jit.abort_count == s2.jit.abort_count)
assert(s1.jit.blacklist_count == s2.jit.blacklist_count)
assert(s1.jit.on == s2.jit.on)
assert(s1.jit.state == "idle")

-- Trace statistics and abort counter monotonicity.
local function hot(n)
  local sum = 0
  for i = 1, n do sum = sum + i end
  return sum
end
jit.flush()
for i = 1, 200 do assert(hot(100) == 5050) end
local w = vmstats({objects = false})
if jit.status() then
  assert(w.jit.trace_count > 0, "expected compiled traces after hot loop")
  assert(w.jit.mcode_bytes > 0 and w.jit.ir_instructions > 0)
else
  assert(w.jit.trace_count == 0, "-joff should not produce traces")
end
local a1 = vmstats({objects = false}).jit.abort_count
for i = 1, 300 do
  local c = coroutine.create(function() return i end)
end
local a2 = vmstats({objects = false}).jit.abort_count
assert(a2 >= a1, "abort_count is not monotonic")
if jit.status() then
  assert(a2 > a1, "expected trace aborts from coroutine.create loop")
end
local a3 = vmstats({objects = false}).jit.abort_count
assert(a3 >= a2)

print("instr_vmstats OK")
