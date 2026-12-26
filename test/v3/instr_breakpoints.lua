-- Fast source-line breakpoint tests. Run with and without -joff.
local u = require("jit.util")
local vmstats = u.vmstats

local src =
  "local function target(n)\n" ..         -- 1
  "  local s = 0\n" ..                    -- 2
  "  for i = 1, n do\n" ..                -- 3
  "    s = s + i\n" ..                     -- 4
  "  end\n" ..                            -- 5
  "  return s\n" ..                        -- 6
  "end\n" ..                               -- 7
  "local function tailfun(n)\n" ..         -- 8
  "  return target(n)\n" ..                -- 9
  "end\n" ..                               -- 10
  "local function withyield(v)\n" ..       -- 11
  "  local a = v + 1\n" ..                 -- 12
  "  coroutine.yield(a)\n" ..              -- 13
  "  local b = a + 2\n" ..                 -- 14
  "  return b\n" ..                        -- 15
  "end\n" ..                               -- 16
  "return target, tailfun, withyield\n"    -- 17
local chunk = assert(loadstring(src, "=instr_bp"))
local target, tailfun, withyield = chunk()
assert(type(target) == "function" and type(tailfun) == "function" and
       type(withyield) == "function")

-- Initial introspection fields and empty breakpoint state.
local fi = u.funcinfo(target)
assert(fi.linedefined == 1 and fi.lastlinedefined == 7)
assert(fi.nojit == false and fi.hasbreakpoints == false)
assert(type(fi.trace) == "number")
assert(debug.getbreakpoint(target, 4) == nil)
assert(next(debug.getbreakpoints(target)) == nil)
assert(debug.clearbreakpoints(target) == 0)

-- Argument validation.
assert(pcall(debug.setbreakpoint, target, 0, function() end) == false)
assert(pcall(debug.setbreakpoint, target, -1, function() end) == false)
assert(pcall(debug.setbreakpoint, target, 4, 123) == false)
assert(pcall(debug.setbreakpoint, print, 1, function() end) == false)
assert(pcall(debug.getbreakpoint, target, 0) == false)
assert(pcall(debug.getbreakpoint, print, 1) == false)
assert(pcall(debug.getbreakpoints, print) == false)
assert(pcall(debug.clearbreakpoints, print) == false)
assert(debug.setbreakpoint(target, 4, nil) == nil)
assert(debug.clearbreakpoints(target) == 0)

-- Warm up JIT on target, so the breakpoint installation has traces to flush.
if jit.status() then
  jit.flush()
  local acc = 0
  for i = 1, 300 do acc = acc + target(10) end
  assert(acc == 300 * 55)
  assert(vmstats({objects = false}).jit.trace_count > 0)
  assert(fi.nojit == false)
end

-- Install breakpoint: disables JIT on the function, returns old handler.
local hits = {}
local function handler(line, fn)
  hits[#hits+1] = { line, fn }
end
assert(debug.setbreakpoint(target, 4, handler) == nil)
assert(debug.getbreakpoint(target, 4) == handler)
local all = debug.getbreakpoints(target)
local nall = 0
for k, v in pairs(all) do nall = nall + 1; assert(k == 4 and v == handler) end
assert(nall == 1)
fi = u.funcinfo(target)
assert(fi.nojit == true and fi.hasbreakpoints == true)
if jit.status() then
  assert(vmstats({ objects = false }).jit.trace_count == 0,
    "installing breakpoint did not flush traces")
end
hits = {}
assert(target(5) == 15)
assert(#hits == 5, "loop breakpoint hit count: " .. #hits)
for _, h in ipairs(hits) do
  assert(h[1] == 4 and h[2] == target)
end

-- Multiple breakpoints on the same function.
local h2calls = 0
local function h2(line, fn)
  assert(line == 6 and fn == target)
  h2calls = h2calls + 1
end
assert(debug.setbreakpoint(target, 6, h2) == nil)
all = debug.getbreakpoints(target)
assert(all[4] == handler and all[6] == h2)
nall = 0; for _ in pairs(all) do nall = nall + 1 end
assert(nall == 2)
hits = {}; h2calls = 0
assert(target(4) == 10)
assert(#hits == 4 and h2calls == 1)
-- Returned table is a copy.
all[4] = nil
assert(debug.getbreakpoint(target, 4) == handler)

-- Replace handler: old handler returned, new handler runs.
local replacement_calls = 0
local function replacement(line, fn)
  assert(line == 4 and fn == target)
  replacement_calls = replacement_calls + 1
end
local prev = debug.setbreakpoint(target, 4, replacement)
assert(prev == handler)
assert(debug.getbreakpoint(target, 4) == replacement)
hits = {}; h2calls = 0; replacement_calls = 0
assert(target(1) == 1)
assert(#hits == 0 and replacement_calls == 1 and h2calls == 1)

-- Remove one breakpoint with nil; keep the other.
prev = debug.setbreakpoint(target, 4, nil)
assert(prev == replacement)
assert(debug.getbreakpoint(target, 4) == nil)
all = debug.getbreakpoints(target)
assert(all[6] == h2)
nall = 0; for _ in pairs(all) do nall = nall + 1 end
assert(nall == 1)
replacement_calls = 0; h2calls = 0
assert(target(3) == 6)
assert(replacement_calls == 0 and h2calls == 1)

-- Clear returns the removed count and re-enables JIT if we disabled it.
prev = debug.setbreakpoint(target, 6, nil)
assert(prev == h2)
assert(debug.getbreakpoint(target, 6) == nil)
assert(next(debug.getbreakpoints(target)) == nil)
assert(debug.clearbreakpoints(target) == 0)
fi = u.funcinfo(target)
assert(fi.nojit == false and fi.hasbreakpoints == false)
if jit.status() then
  jit.flush()
  local acc = 0
  for i = 1, 300 do acc = acc + target(10) end
  assert(acc == 300 * 55)
  assert(vmstats({ objects = false }).jit.trace_count > 0,
    "JIT was not restored after clearing breakpoints")
end

-- Clearing multiple breakpoints returns count.
debug.setbreakpoint(target, 2, function() end)
debug.setbreakpoint(target, 4, function() end)
debug.setbreakpoint(target, 6, function() end)
assert(debug.clearbreakpoints(target) == 3)
assert(next(debug.getbreakpoints(target)) == nil)
assert(debug.clearbreakpoints(target) == 0)

-- Explicit jit.off state must be preserved across breakpoint removal.
jit.off(target)
assert(u.funcinfo(target).nojit == true)
debug.setbreakpoint(target, 4, function() end)
assert(debug.setbreakpoint(target, 4, nil) ~= nil)
assert(u.funcinfo(target).nojit == true)
jit.on(target)
assert(u.funcinfo(target).nojit == false)

-- Explicit jit.off while breakpoint is installed sticks after clearing.
debug.setbreakpoint(target, 4, function() end)
jit.off(target)
assert(debug.setbreakpoint(target, 4, nil) ~= nil)
assert(u.funcinfo(target).nojit == true)
jit.on(target)
assert(u.funcinfo(target).nojit == false)

-- Hot function with breakpoint stays in interpreter and still hits.
local hotcalls = 0
debug.setbreakpoint(target, 4, function(line, fn)
  assert(line == 4 and fn == target)
  hotcalls = hotcalls + 1
end)
local acc = 0
for i = 1, 200 do acc = acc + target(10) end
assert(acc == 200 * 55)
assert(hotcalls == 2000, "hot breakpoint hits: " .. hotcalls)
assert(u.funcinfo(target).nojit == true)
assert(u.funcinfo(target).trace == 0)
assert(debug.clearbreakpoints(target) == 1)
assert(u.funcinfo(target).nojit == false)

-- Tail call reaches the breakpoint in the callee.
local tailhits = 0
debug.setbreakpoint(target, 6, function(line, fn)
  assert(line == 6 and fn == target)
  tailhits = tailhits + 1
end)
assert(tailfun(4) == 10 and tailhits == 1)
assert(debug.setbreakpoint(target, 6, nil) ~= nil)

-- Coroutine: hit after yield/resume, with coroutine frame args.
local yhits = 0
debug.setbreakpoint(withyield, 14, function(line, fn)
  assert(line == 14 and fn == withyield)
  yhits = yhits + 1
end)
local co = coroutine.create(withyield)
local ok, a = coroutine.resume(co, 5)
assert(ok and a == 6 and yhits == 0)
assert(coroutine.status(co) == "suspended")
local ok2, b = coroutine.resume(co)
assert(ok2 and b == 8 and yhits == 1)
assert(coroutine.status(co) == "dead")
assert(debug.clearbreakpoints(withyield) == 1)
assert(yhits == 1)

-- Error in handler propagates as normal error; state recovers.
local errcalls = 0
debug.setbreakpoint(target, 4, function(line, fn)
  errcalls = errcalls + 1
  error("bp-handler-error")
end)
local ok3, e = pcall(target, 3)
assert(not ok3 and tostring(e):match("bp%-handler%-error"))
assert(errcalls == 1)
local recover_hits = 0
local ok4, res = pcall(function()
  debug.setbreakpoint(target, 4, function() recover_hits = recover_hits + 1 end)
  return target(2)
end)
assert(ok4 and res == 3 and recover_hits == 2)
assert(debug.clearbreakpoints(target) == 1)
-- Error in handler inside coroutine also recovers.
debug.setbreakpoint(target, 6, function() error("co-bp-error") end)
local co2 = coroutine.create(function() return target(2) end)
local cok, cerr = coroutine.resume(co2)
assert(not cok and tostring(cerr):match("co%-bp%-error"))
assert(coroutine.status(co2) == "dead")
assert(debug.clearbreakpoints(target) == 1)
local co3 = coroutine.create(function() return target(3) end)
local cok3, cres = coroutine.resume(co3)
assert(cok3 and cres == 6)

-- Multiple functions have independent breakpoints.
local f_hits, g_hits = 0, 0
local function fh() f_hits = f_hits + 1 end
local function gh() g_hits = g_hits + 1 end
debug.setbreakpoint(target, 4, fh)
debug.setbreakpoint(withyield, 14, gh)
target(1)
assert(f_hits == 1 and g_hits == 0)
local c4 = coroutine.create(withyield)
assert(coroutine.resume(c4, 1))
assert(f_hits == 1 and g_hits == 0)
assert(coroutine.resume(c4))
assert(f_hits == 1 and g_hits == 1)
assert(debug.clearbreakpoints(target) == 1)
target(1)
assert(f_hits == 1)
local c5 = coroutine.create(withyield)
assert(coroutine.resume(c5, 1)); assert(coroutine.resume(c5))
assert(g_hits == 2)
assert(debug.clearbreakpoints(withyield) == 1)

-- Coexistence with debug.sethook: user hook/mask preserved, no fake hook.
debug.sethook()
assert(debug.gethook() == nil)
local linehook_calls = 0
local function linehook(event, line)
  if event == "line" then linehook_calls = linehook_calls + 1 end
end
debug.sethook(linehook, "l", 0)
local bph = 0
debug.setbreakpoint(target, 4, function() bph = bph + 1 end)
target(3)
assert(bph == 3 and linehook_calls > 0)
local hf, hm, hc = debug.gethook()
assert(hf == linehook and hm == "l" and hc == 0)
assert(debug.clearbreakpoints(target) == 1)
local before_lc = linehook_calls
target(2)
assert(linehook_calls > before_lc, "user line hook stopped after breakpoints")
debug.sethook()
assert(debug.gethook() == nil)
-- Breakpoints alone do not create a user hook.
debug.setbreakpoint(target, 4, function() end)
assert(debug.gethook() == nil)
assert(debug.clearbreakpoints(target) == 1)
assert(debug.gethook() == nil)

-- Introspection fields remain available with breakpoints active.
debug.setbreakpoint(target, 4, function() end)
local st = vmstats({ objects = false })
assert(st.jit.compiled == true and st.jit.on == jit.status())
assert(u.funcinfo(target).hasbreakpoints == true)
assert(debug.clearbreakpoints(target) == 1)

print("instr_breakpoints OK")
