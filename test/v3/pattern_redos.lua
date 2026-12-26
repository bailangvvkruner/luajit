-- Lua pattern ReDoS / complexity-bound regression suite.
-- Run with: luajit test/v3/pattern_redos.lua
--        or: luajit -joff test/v3/pattern_redos.lua
--
-- Each case checks semantics and a generous wall/CPU bound. Typical time is
-- milliseconds; the bound leaves ample headroom for slow/CI machines while
-- still failing on exponential/backtracking blowups.

local function pack(...)
  return { n = select("#", ...), ... }
end
local passed, failed = 0, 0
local function check(name, cond, detail)
  if cond then passed = passed + 1
  else
    failed = failed + 1
    io.stderr:write("FAIL: " .. name .. (detail and (" -- " .. detail) or "") .. "\n")
  end
end
local function timed(name, limit, fn, verify)
  collectgarbage("collect")
  local t0 = os.clock()
  local r = pack(pcall(fn))
  local dt = os.clock() - t0
  local okcall = r[1]
  local okverify = verify(r)
  local ok = okverify and dt <= limit
  check(name, ok, string.format("dt=%.4fs okcall=%s verify=%s result=%s",
        dt, tostring(okcall), tostring(okverify), tostring(r[2])))
  print(string.format("%-42s %8.4fs  %s", name, dt, ok and "ok" or "FAIL"))
  return r, dt
end
local function is_nil_ok(r)
  return r[1] and r[2] == nil
end
local function is_error(r, needle)
  return (not r[1]) and type(r[2]) == "string" and
         string.find(r[2], needle, 1, true) ~= nil
end

local s50k = string.rep("a", 50000)
local s200k = string.rep("a", 200000)
local s50kb = s50k .. "b"
local s5000b = string.rep("a", 5000) .. "b"

-- Classic mandatory-literal failures (mandatory literal prefilter path).
timed("star-chain missing b (50k)", 1.0, function()
  return string.find(s50k, "a*a*a*a*a*a*a*b")
end, is_nil_ok)
timed("question-chain missing x (50k)", 1.0, function()
  return string.find(s50k, "a?a?a?a?a?a?a?a?a?a?a?a?x")
end, is_nil_ok)
timed("lazy-chain missing b (50k)", 1.0, function()
  return string.find(s50k, "a-a-a-a-a-a-a-a-b")
end, is_nil_ok)
timed("class-chain missing digit (50k)", 1.0, function()
  return string.find(s50k, "[%a]*[%a]*[%a]*[%a]*[%a]*[%a]*[%a]*%d")
end, is_nil_ok)
timed("captures class fail (50k)", 1.0, function()
  return string.find(s50k, "([%a]*)[%a]*[%a]*[%a]*[%a]*%d")
end, is_nil_ok)
timed("anchored star-chain missing digit", 1.0, function()
  return string.find(s50k, "^a*a*a*a*a*a*a*a*%d")
end, is_nil_ok)
timed("200k star-chain missing b", 1.0, function()
  return string.find(s200k, "a*a*a*a*a*a*a*b")
end, is_nil_ok)

-- Mandatory literals absent from the source but patterns with captures/anchors.
timed("capture + star-chain missing digit", 1.0, function()
  return string.find(s50k, "(a*)a*a*a*a*a*%d")
end, is_nil_ok)
timed("anchored question-chain missing digit", 1.0, function()
  return string.find(s50k, "^a?a?a?a?a?a?a?a?a?a?a?a?%d")
end, is_nil_ok)

-- Dense memoization path without any mandatory literal (class/dot/lazy endings).
timed("class-star chain ending %d (50k)", 1.0, function()
  return string.find(s50k, "[%a]*[%a]*[%a]*[%a]*[%a]*[%a]*[%a]*%d")
end, is_nil_ok)
timed("dot-star chain ending %d (50k)", 1.0, function()
  return string.find(s50k, ".*.*.*.*.*.*.*.*%d")
end, is_nil_ok)
timed("lazy chain ending %d (50k)", 1.0, function()
  return string.find(s50k, "a-a-a-a-a-a-a-a-%d")
end, is_nil_ok)
timed("plus chain ending %d (50k)", 1.0, function()
  return string.find(s50k, "a+a+a+a+a+a+a+a+%d")
end, is_nil_ok)
timed("question chain ending %d (50k)", 1.0, function()
  return string.find(s50k, "a?a?a?a?a?a?a?a?a?a?a?a?%d")
end, is_nil_ok)
timed("nested captures ending %d (50k)", 1.0, function()
  return string.find(s50k, "(a*)(a*)(a*)(a*)(a*)(a*)(a*)%d")
end, is_nil_ok)

-- Matching (not just failing) long runs stays linear.
timed("matching greedy stars (50k)", 1.0, function()
  return string.find(s50k, "a*a*a*a*a")
end, function(r)
  return r[1] and r[2] == 1 and r[3] == 50000
end)

-- Mandatory literal present at the end, but pattern still has to fail/backtrack.
timed("question chain fail with b present", 1.0, function()
  return string.find(s50kb, "^a?a?a?a?a?a?a?a?a?a?a?a?c")
end, is_nil_ok)
timed("unanchored ? chain reaches trailing b", 1.0, function()
  return string.find(s5000b, "a?a?a?a?a?a?a?a?a?a?a?a?b")
end, function(r) return r[1] and r[2] ~= nil and r[3] ~= nil end)

-- %b and %f are linear.
local balanced = string.rep("(", 20000) .. string.rep(")", 20000)
timed("balanced 40k nested parens", 1.0, function()
  return string.find(balanced, "%b()")
end, function(r) return r[1] and r[2] == 1 and r[3] == 40000 end)
local words = string.rep("alpha beta gamma delta ", 5000)
timed("frontier gsub 100k source", 1.0, function()
  return string.gsub(words, "%f[%a]%a+", "W")
end, function(r)
  return r[1] and r[3] == 20000 and r[2]:sub(1, 8) == "W W W W " and
         #r[2] == 40000
end)

-- Backreferences: small/moderate exact, huge work bounded by complexity error.
timed("backref simple missing b (50k)", 1.0, function()
  return string.find(s50k, "(%a+)b%1")
end, is_nil_ok)
timed("backref moderate exact (1000)", 1.0, function()
  return string.find(string.rep("a", 1000) .. "b", "(%a+)b%1")
end, is_nil_ok)
timed("backref adversarial bounded (5000)", 1.0, function()
  return string.find(s5000b, "(%a+)b%1")
end, function(r)
  if r[1] then return r[2] == nil end
  return type(r[2]) == "string" and
         string.find(r[2], "pattern too complex", 1, true) ~= nil
end)

-- gsub / gmatch must also be bounded.
timed("gsub chain missing digit (20k)", 1.0, function()
  local s = string.rep("a", 20000)
  local out, n = string.gsub(s, "a*a*a*a*a*%d", "X")
  return out, n, #out
end, function(r)
  return r[1] and r[2] == string.rep("a", 20000) and r[3] == 0 and
         r[4] == 20000
end)
timed("gsub callback repeated memo", 1.0, function()
  local seg = string.rep("a", 50) .. "b"
  local src = string.rep(seg, 20)
  local out, n = string.gsub(src, "a?a?a?a?a?a?a?a?a?a?a?a?b", "X")
  return out, n
end, function(r)
  return r[1] and r[3] == 20 and r[2] == string.rep(string.rep("a", 38) .. "X", 20)
end)
timed("gmatch chain missing b (50k)", 1.0, function()
  local f = string.gmatch(s50k, "a*a*a*a*a*a*a*b")
  local x = f()
  return x
end, function(r) return r[1] and r[2] == nil end)

-- Nested/large patterns and errors do not overflow the C stack.
timed("deep quantifier depth error", 1.0, function()
  return string.find(string.rep("a", 500), string.rep("a*", 500) .. "b")
end, function(r) return is_error(r, "pattern too complex") end)
timed("many captures error", 1.0, function()
  local p = string.rep("(", 500) .. "a" .. string.rep(")", 500)
  return string.match("a", p)
end, function(r) return is_error(r, "too many captures") end)
timed("malformed pattern after long prefix", 1.0, function()
  local p = string.rep("a*", 199) .. "["
  return string.find(string.rep("a", 500), p)
end, function(r) return is_error(r, "malformed pattern") end)

-- Repeated memo allocation/free cycles should remain stable and bounded.
timed("repeat 30 memoized failures (5k)", 2.0, function()
  local s = string.rep("a", 5000)
  local p = "a*a*a*a*a*a*a*a*%d"
  for _ = 1, 30 do
    if string.find(s, p) ~= nil then return false end
  end
  return true
end, function(r) return r[1] and r[2] == true end)

print(string.format("pattern_redos: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
