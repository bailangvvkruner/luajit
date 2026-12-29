-- M11-S1 implementation test: VM-mediated whole-function entry in the
-- original Lua frame, exact-PC pre/post-effect deopt, and fail-closed rejects.
local ffi_ok, ffi = pcall(require, "ffi")
if ffi_ok and ffi.os == "Windows" and ffi.arch == "x64" then
  -- Still exercise the interpreter path on Windows x64 (no OS-specific code).
end
local xi = require("jit.xi")
assert(type(xi) == "table")
assert(type(xi.m11) == "table")
assert(type(xi.m11.optin) == "function")
assert(type(xi.m11.stats) == "function")
assert(type(xi.m11.statsreset) == "function")

local function fresh(src)
  local chunk = assert(loadstring(src))
  return chunk()
end

local function stats()
  return xi.m11.stats()
end

local function check_reject(src, label)
  local f = fresh(src)
  local before = stats()
  local ok, res, err = pcall(xi.m11.optin, f)
  local after = stats()
  assert(ok, label .. ": optin threw: " .. tostring(err))
  assert(res == nil and type(err) == "string" and #err > 0,
         label .. ": expected nil+error, got " .. tostring(res) .. "/" .. tostring(err))
  assert(after.entry_rejected == before.entry_rejected + 1,
         label .. ": rejected counter did not increment")
  assert(after.entry_compiled == before.entry_compiled,
         label .. ": rejection counted as compiled")
  assert(after.entry_executed == before.entry_executed and
         after.entry_replays == 0,
         label .. ": rejection executed/replayed")
  return err
end

-- P1: opt-in returns the exact Lua function object; no wrapper; counters.
local f_end = fresh([[
local function f(t, x)
  t[1] = t[1] + x
  return t[1], x + 1
end
return f
]])
local e0 = stats()
local r_end, e_err = xi.m11.optin(f_end)
assert(r_end == f_end, "optin must return identity function: " .. tostring(e_err))
assert(type(debug.getinfo(f_end, "S").what) == "string" and
       debug.getinfo(f_end, "S").what == "Lua", "wrapper frame must not replace Lua identity")
local e1 = stats()
assert(e1.entry_compiled == e0.entry_compiled + 1, "compile counter")
assert(e1.entry_executed == 0, "no execution at opt-in")
local t_end = { 10, 0 }
local a1, b1 = f_end(t_end, 2)
assert(a1 == 12 and b1 == 3 and t_end[1] == 12, "endpoint semantics")
local e2 = stats()
assert(e2.entry_executed >= 1, "entry executed counter")
assert(e2.entry_replays == 0, "no replay")
assert(e2.entry_compiled == e1.entry_compiled, "no recompile on run")

-- P6: whole-function branches/returns, not a loop-only pattern.
local f_branch = fresh([[
local function f(a, b)
  local x = a + b
  if x > 10 then return x - 1, x + 2 else return x, x * 2 end
end
return f
]])
local wrap = xi.m11.optin(f_branch)
assert(wrap == f_branch, "branch identity")
local br1, br2 = f_branch(7, 8)
assert(br1 == 14 and br2 == 17, "true branch")
local br3, br4 = f_branch(2, 3)
assert(br3 == 5 and br4 == 10, "false branch")

-- P2/P5: post-committed-effect guard deopt resumes at exact later PC,
-- preserves committed heap state once, never replays whole call.
local f_resume = fresh([[
local function f(t, x, y)
  local a = x + 1
  t[1] = t[1] + 1
  local b = a * 2 + y
  t[2] = t[2] + b
  return a, b, t[1], t[2]
end
return f
]])
wrap = xi.m11.optin(f_resume)
assert(wrap == f_resume, "resume identity")
local tr = { 1, 2 }
local ra, rb, rc, rd = f_resume(tr, 3, 4)
assert(ra == 4 and rb == 12 and rc == 2 and rd == 14, "resume warm semantics")
xi.m11.statsreset()
local tr2 = { 1, 2 }
local ok_bad, err_bad = pcall(f_resume, tr2, 3, "bad")
assert(not ok_bad and type(err_bad) == "string", "non-number string must error after effect")
assert(tr2[1] == 2 and tr2[2] == 2,
       "committed store once; later store not reached: t1=" .. tostring(tr2[1]) ..
       " t2=" .. tostring(tr2[2]))
local s_bad = stats()
assert(s_bad.entry_deopts >= 1 and s_bad.entry_replays == 0,
       "deopt counter/no replay")
assert(s_bad.entry_guard_failures >= 1, "post-commit guard failure recorded")
local tr3 = { 1, 2 }
local a3, b3, c3, d3 = f_resume(tr3, 3, "4")
assert(a3 == 4 and b3 == 12 and c3 == 2 and d3 == 14,
       "numeric string resumes original bytecode arithmetic")
assert(tr3[1] == 2 and tr3[2] == 14, "bytecode finishes remaining store once")
local s_num = stats()
assert(s_num.entry_replays == 0 and s_num.entry_guard_failures >= 1,
       "post-commit numeric-string deopt/no replay")

-- P2/P5: metatable mutation after warm guards before effect and resumes at
-- the exact table-read source PC; no partial M11 store, no replay.
local f_pre = fresh([[
local function f(t, x)
  t[1] = t[1] + x
  return t[1]
end
return f
]])
wrap = xi.m11.optin(f_pre)
local tp = { 10 }
assert(f_pre(tp, 2) == 12 and tp[1] == 12, "pre warm")
xi.m11.statsreset()
setmetatable(tp, {
  __index = function() return 100 end,
  __newindex = function(tt, k, v) rawset(tt, k, v) end,
})
local rp = f_pre(tp, 5)
assert(rp == 17 and tp[1] == 17, "metatable guard deopt parity")
local s_pre = stats()
assert(s_pre.entry_replays == 0 and s_pre.entry_deopts >= 1,
       "pre-effect deopt recorded")
assert(s_pre.entry_guard_failures >= 1, "pre-commit guard failure recorded")

-- P9/P10: negative constructs reject pre-effect with non-empty reasons.
local n0 = stats().entry_rejected
check_reject([[
local function helper(x) return x + 1 end
local function f(t, x) return helper(x), t[1] end
return f
]], "call")
check_reject([[
local function f(t, ...) return t, ... end
return f
]], "vararg")
check_reject([[
local function f(t, x) t.foo = x; return t.foo end
return f
]], "string-key")
check_reject([[
local function f(t, x) local a = { x }; t[1] = a[1]; return t[1] end
return f
]], "allocation")
check_reject([[
local up = 1
local function f(t, x) up = up + x; return up end
return f
]], "upvalue-write")
assert(stats().entry_rejected >= n0 + 5, "all rejects counted")
assert(stats().entry_replays == 0, "no replay after rejects")

-- Legacy v4/v5 APIs and -joff/default modes remain operational.
local lfun = fresh([[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, t[1]
end
return f
]])
local w, werr = xi.compile(lfun)
assert(type(w) == "function", "legacy compile intact: " .. tostring(werr))
local lt = { 0 }
local wa, wb = w(lt, 5)
assert(type(wa) == "number" and wb == 5 and lt[1] == 5, "legacy wrapper semantics")
print("M11_OK executed=" .. tostring(stats().entry_executed) ..
      " deopts=" .. tostring(stats().entry_deopts) ..
      " rejected=" .. tostring(stats().entry_rejected) ..
      " replays=" .. tostring(stats().entry_replays))
