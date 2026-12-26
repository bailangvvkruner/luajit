-- Differential tests for SH-09: balanced/frontier/backref captures,
-- anchors/init, nested/position/empty captures, gmatch/gsub (string/table/
-- function/metatable/errors), explicit malformed-pattern errors, and bounded
-- ReDoS behavior.
local function has(s, needle)
  return string.find(s, needle, 1, true) ~= nil
end
local function tail(e)
  local s = tostring(e)
  local bp = string.find(s, "bad argument", 1, true)
  if bp ~= nil then
    local lp = string.find(s, "(", bp, true)
    if lp ~= nil then return "bad argument " .. string.sub(s, lp) end
  end
  local marks = { "malformed", "unbalanced", "missing '[", "invalid capture",
                  "invalid pattern", "unfinished capture", "too many captures",
                  "pattern too complex", "gsubboom", "bad argument",
                  "invalid replacement", "invalid order" }
  for i = 1, #marks do
    local p = string.find(s, marks[i], 1, true)
    if p ~= nil then return string.sub(s, p) end
  end
  return s
end
local function res(tag, fn)
  local ok, a, b, c, d = pcall(fn)
  if not ok then
    print(tag, false, tail(a), has(tostring(a), "lib.lua"))
  else
    print(tag, true, tostring(a), tostring(b), tostring(c), tostring(d))
  end
end

res("balanced", function() return string.match("(abc)def", "%b()") end)
res("balanced-find", function() return string.find("xx(a(b)c)yy", "%b()") end)
res("balanced-nested", function() return string.match("a[b[c]d]e", "%b[]") end)
res("balanced-simple", function() return string.match("(abc)", "%b()") end)
res("frontier-a", function() return string.find("cat dog", "%f[%a]%a+") end)
res("frontier-space", function() return string.find("cat dog", "%f[%s]") end)
res("frontier-end", function() return string.find("abc", "%f[%z]") end)
res("frontier-neg", function() return string.find("a1b2", "%f[^%d]%a") end)
res("backref", function() return string.match("abcabc", "(a%a)%1") end)
res("backref-ok", function() return string.find("xxabab", "(ab)%1") end)
res("backref2", function() return string.find("xxabcabc", "(%a)%1") end)
res("backref-nested", function() return string.match("abcabc", "((a)(b)c)%1") end)
res("backref-nomatch", function() return string.match("abcabd", "(a%a)%1") end)
res("anchor-init", function() return string.find("abc", "^b", 2) end)
res("anchor-init2", function() return string.find("abc", "^a", 2) end)
res("anchor-end", function() return string.find("abc", "^abc$") end)
res("dollar", function() return string.find("abc", "c$") end)
res("dollar-alone", function() return string.find("abc", "$") end)
res("dollar-mid", function() return string.find("abc", "a$") end)
res("empty-cap", function() return string.find("abc", "()") end)
res("empty-cap-match", function() return string.match("abc", "()") end)
res("empty-star", function() return string.match("abc", "(a*)") end)
res("empty-star-b", function() return string.find("abc", "(a*)b") end)
res("nested-caps", function() return string.find("abc", "((a)(b))") end)
res("nested-miss", function() return string.match("abc", "((a)(x))") end)
res("init-neg", function() return string.find("abcabc", "bc", -3) end)
res("init-zero", function() return string.find("abc", "a", 0) end)
res("init-past", function() return string.find("abc", "a", 5) end)
res("empty-pat-init", function() return string.find("abc", "", 4) end)

local function gather(s, pat)
  local o = {}
  for a in string.gmatch(s, pat) do o[#o + 1] = tostring(a) end
  return table.concat(o, ",")
end
print("gmatch-basic", gather("one two three", "%a+"))
print("gmatch-cap", gather("k=v k2=v2", "(%w+)=(%w+)"))
print("gmatch-empty", gather("abc", ""))
print("gmatch-anchor", gather("aaa", "^a"))
res("gsub-str", function() return string.gsub("a1b2", "(%d)", "[%1]") end)
res("gsub-empty", function() return string.gsub("abc", "", "-") end)
res("gsub-star", function() return string.gsub("abc", "a*", "X") end)
res("gsub-anchor", function() return string.gsub("aaa", "^a", "X") end)
res("gsub-max", function() return string.gsub("aaa", "a", "b", 2) end)
res("gsub-max0", function() return string.gsub("aaaa", "a", "b", 0) end)
res("gsub-tail", function() return string.gsub("abc", "x", "Y") end)
res("gsub-pct", function() return string.gsub("abc", "(a)", "%%%1%%") end)
res("gsub-unk", function() return string.gsub("abc", "a", "%x") end)
res("gsub-fn", function()
  return string.gsub("hello world", "%a+", function(w) return string.upper(w) end)
end)
res("gsub-fn-false", function()
  return string.gsub("abc", "%a", function() return false end)
end)
res("gsub-fn-bad", function()
  return string.gsub("abc", "a", function() return {} end)
end)
res("gsub-fn-err", function()
  return string.gsub("abc", "a", function() error("gsubboom") end)
end)
res("gsub-table", function()
  return string.gsub("cat and dog", "%a+", { cat = "meow", dog = "woof" })
end)
res("gsub-table-meta", function()
  local mt = { __index = function(t, k) return "F" end }
  return string.gsub("abc", "a", setmetatable({}, mt))
end)
res("gsub-table-num", function()
  return string.gsub("abc", "a", { a = 42 })
end)

-- Malformed/unsupported constructs must fail explicitly, never return
-- silently wrong values or leak lib.lua.
local bad = { "%f%a", "%b", "%ba", "(a", "%1", "%0", "[a", "%" }
for i = 1, #bad do
  res("pat-bad-" .. i, function()
    return string.find("abc", bad[i])
  end)
end
res("gsub-bad-cap", function() return string.gsub("abc", "(a)", "%2") end)
res("gsub-bad-type", function() return string.gsub("abc", "a", true) end)

-- ReDoS: naive backtracking patterns must hit the guest work bound quickly
-- (host returns normally; both runs must finish within the timeout).
pcall(string.match, string.rep("a", 22) .. "c", string.rep("a*", 6) .. "b")
pcall(string.match, string.rep("ab", 12) .. "x", string.rep(".-", 5) .. "y")
pcall(string.gsub, string.rep("a", 40), "a*a*a*a*b", "x")
print("redos-bounded")
