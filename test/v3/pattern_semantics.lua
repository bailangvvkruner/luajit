-- Lua pattern semantics regression suite (Lua 5.1 / LuaJIT compatible).
-- Run with: luajit test/v3/pattern_semantics.lua

local passed, failed = 0, 0
local function repr(v)
  if type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end
local function pack(...)
  return { n = select("#", ...), ... }
end
local function check(name, cond, detail)
  if cond then
    passed = passed + 1
  else
    failed = failed + 1
    io.stderr:write("FAIL: " .. name .. (detail and (" -- " .. detail) or "") .. "\n")
  end
end
local function eq(name, got, want)
  check(name, got == want, "got " .. repr(got) .. ", want " .. repr(want))
end
local function eqpack(name, got, want)
  local n = math.max(got.n, want.n)
  local ok = got.n == want.n
  if ok then
    for i = 1, n do
      if got[i] ~= want[i] then ok = false; break end
    end
  end
  local gs, ws = {}, {}
  for i = 1, got.n do gs[#gs+1] = repr(got[i]) end
  for i = 1, want.n do ws[#ws+1] = repr(want[i]) end
  check(name, ok, "got {" .. table.concat(gs, ",") .. "} want {" .. table.concat(ws, ",") .. "}")
end
local function eqcall(name, want, fn, ...)
  eqpack(name, pack(pcall(fn, ...)), want)
end
local function expect_err(name, fn, needle, ...)
  local r = pack(pcall(fn, ...))
  local ok = not r[1] and type(r[2]) == "string" and
    string.find(r[2], needle, 1, true) ~= nil
  check(name, ok, "got " .. tostring(r[1]) .. ", " .. tostring(r[2]))
end
local function gmatch_pack(s, p, limit)
  local out, f = {}, string.gmatch(s, p)
  limit = limit or 64
  for _ = 1, limit do
    local r = pack(f())
    if r.n == 0 or r[1] == nil then break end
    out[#out+1] = r
  end
  return out
end

-- ----------------------------------------------------------------------
-- Literals, classes, sets, escapes
eqcall("find literal", pack(true, 2, 4), string.find, "abcabc", "bca")
eq("match literal", string.match("abcabc", "bca"), "bca")
eq("classes digits", string.match("x123y", "%d+"), "123")
eq("classes alpha", string.match("x123y", "%a+"), "x")
eq("classes alnum", string.match("---a1!---", "%w+"), "a1")
eq("classes lower", string.match("ABCxyz", "%l+"), "xyz")
eq("classes upper", string.match("abcXYZ", "%u+"), "XYZ")
eq("classes space", string.match("a \t\nb", "%s+"), " \t\n")
eq("classes punct", string.match("a,.?b", "%p+"), ",.?")
eq("classes xdigit", string.match("zz0aFg", "%x+"), "0aF")
eq("classes complement", string.match("abc123", "%D+"), "abc")
eq("classes z", string.match(string.char(0, 97, 0), "%z"), string.char(0))
eq("classes Z", string.match(string.char(0, 97, 0), "%Z+"), "a")
eq("escaped percent", string.match("a%b", "%%"), "%")
eq("escaped dot", string.match("a.b", "%."), ".")
eq("escaped plus", string.match("a+b", "%+"), "+")
eq("dot any", string.match("a" .. string.char(255) .. "b", "a.b"), "a" .. string.char(255) .. "b")
eq("dot newline", string.match("\n", "."), "\n")
eq("set range", string.match("abcdef", "[c-e]+"), "cde")
eq("set list", string.match("xabcx", "[abc]+"), "abc")
eq("set negation", string.match("abc123", "[^%d]+"), "abc")
eq("set close bracket", string.match("a]b", "[]]"), "]")
eq("set caret literal", string.match("a^b", "[a^]+"), "a^")
eq("set escaped class", string.match("a_1-", "[%a_]+"), "a_")
eq("set dash literal", string.match("a-b", "[a-]+"), "a-")
eq("set range edge", string.match("---", "[a-]+"), "---")
eq("set escaped bracket", string.match("a]b", "[%]]"), "]")
eq("set octet complement", string.match(string.char(200), "[^%z]"), string.char(200))
eq("mixed classes", string.match("  foo_bar42!", "[%a_]+%d+"), "foo_bar42")

-- ----------------------------------------------------------------------
-- Quantifiers: greedy, lazy, optional, anchors
eq("star greedy", string.match("aaaa", "a*"), "aaaa")
eq("plus greedy", string.match("aaaa", "a+"), "aaaa")
eq("minus lazy", string.match("aaaa", "a-"), "")
eq("minus finds end", string.match("aaaab", "a-b"), "aaaab")
eq("opt greedy", string.match("ab", "ab?"), "ab")
eq("opt absent", string.match("ac", "ab?"), "a")
eq("class star boundary", string.match("abc 123 def", "[%a]+"), "abc")
eq("star backtrack", string.match("aaaaab", "a*aab"), "aaaaab")
eq("star fail backtrack", string.match("aaab", "a*ab"), "aaab")
eq("plus min", string.match("b", "a+b"), nil)
eq("greedy lazy result", string.match("xaaay", "x.-y"), "xaaay")
eq("lazy cap", string.match("<a><b>", "<(.-)>"), "a")
eq("greedy cap", string.match("<a><b>", "<(.*)>"), "a><b")
eq("dollar anchor", string.match("abc", "abc$"), "abc")
eq("dollar fail", string.match("abcd", "abc$"), nil)
eq("dollar literal mid", string.match("a$b", "a$b"), "a$b")
eqcall("caret anchor miss", pack(true, nil), string.find, "xabc", "^abc")
eqcall("caret anchor match", pack(true, 1, 3), string.find, "abcx", "^abc")
eq("caret literal mid", string.match("a^b", "a^b"), "a^b")
eq("anchor with quant", string.match("aaaabc", "^a*bc"), "aaaabc")

-- ----------------------------------------------------------------------
-- Captures, positions, nesting, backreferences
eqcall("capture full", pack(true, 1, 6, "abc", "123"),
       string.find, "abc123", "(%a+)(%d+)")
eqcall("captures match", pack(true, "hi", "42"),
       string.match, "  hi 42 ", "%s*(%a+)%s+(%d+)%s*")
eqcall("position captures", pack(true, 1, 2, 3),
       string.match, "ab", "()a()b()")
eqcall("nested captures", pack(true, "xy", "x", "y"),
       string.match, "(xy)", "((%a)(%a))")
eqcall("many captures", pack(true, "a", "b", "c", "d", "e", "f", "g", "h", "i"),
       string.match, "abcdefghi", "(%a)(%a)(%a)(%a)(%a)(%a)(%a)(%a)(%a)")
eqcall("backref 1", pack(true, "hello"),
       string.match, "hello hello", "(%a+)%s+%1")
eqcall("backref 2", pack(true, "ab"),
       string.match, "abab", "(ab)%1")
eqcall("backref 9", pack(true, "a","b","c","d","e","f","g","h","i"),
       string.match, "abcdefghii",
       "(%a)(%a)(%a)(%a)(%a)(%a)(%a)(%a)(%a)%9")
eq("backref fail", string.match("abc abd", "(%a+) (%a+) %1"), nil)
eq("position backref is nil", string.match("ab", "()%1"), nil)
eq("capture with lazy", string.match("[abc]", "%[(.-)%]"), "abc")

expect_err("invalid capture index", string.find, "invalid capture index", "a", "%1")
expect_err("invalid capture zero", string.match, "invalid capture index", "a", "%0")
expect_err("unfinished capture", string.match, "unfinished capture", "a", "(a")
expect_err("closing capture error", string.match, "invalid pattern capture", "a", ")")
expect_err("too many captures", string.match, "too many captures",
           string.rep("a", 33), string.rep("()", 33) .. "a")
expect_err("malformed ends percent", string.find, "malformed pattern", "a", "%")
expect_err("malformed bracket", string.find, "malformed pattern", "a", "[a")
expect_err("malformed balance", string.find, "unbalanced pattern", "a", "%b(")
expect_err("malformed frontier", string.find, "missing '['", "a", "%f%a")

-- Delayed errors: invalid syntax after a mismatching token is not raised.
eqcall("delayed bracket miss", pack(true, nil), string.find, "b", "a[")
expect_err("bracket hit raises", string.find, "malformed pattern", "ab", "a[")
eqcall("delayed percent miss", pack(true, nil), string.find, "a", "b%")
expect_err("percent hit raises", string.find, "malformed pattern", "%", "%")
eqcall("delayed capture miss", pack(true, nil), string.find, "a", "b()")
expect_err("backref reached raises", string.find, "invalid capture index", "a%1", "a%1")

-- ----------------------------------------------------------------------
-- %b balanced and %f frontier
eq("balance simple", string.match("a(b(c)d)e", "%b()"), "(b(c)d)")
eqcall("balance position", pack(true, 2, 8), string.find, "a(b(c)d)e", "%b()")
eq("balance unbalanced", string.match("(abc", "%b()"), nil)
eq("balance nested whole", string.match("(()())", "%b()"), "(()())")
eq("balance angle delimiters", string.match("a<x<y>z>e", "%b<>"), "<x<y>z>")
eqcall("frontier gsub words", pack(true, "W W W", 3),
       string.gsub, "the cat sat", "%f[%a]%a+", "W")
eqcall("frontier preset gsub", pack(true, "ab cd", 2),
       string.gsub, "ab cd", "%f[%a]%a+%f[%A]", function(w) return w end)
eqcall("frontier at end", pack(true, 4, 3), string.find, "abc", "%f[%z]")
eqcall("frontier at start", pack(true, 1, 0), string.find, "abc", "%f[%Z]")
eqcall("frontier internal zero", pack(true, 2, 1),
       string.find, "a" .. string.char(0) .. "b", "%f[%z]")

-- ----------------------------------------------------------------------
-- NUL and binary safety
local z = string.char(0)
local bin = "a" .. z .. "b" .. string.char(255) .. "c"
eq("binary length", #bin, 5)
eqcall("binary find capture", pack(true, 1, 3, "a" .. z .. "b"),
       string.find, bin, "(a%zb)")
eq("binary class z", string.match(bin, "%z"), z)
eq("binary set z", string.match(bin, "[%z]"), z)
eqcall("binary gsub class", pack(true, "a_b" .. string.char(255) .. "c", 1),
       string.gsub, bin, "%z", "_")
eqcall("binary captures bytes", pack(true, bin:sub(1, 3), bin:sub(4, 4)),
       string.match, bin, "(a..)(%Z)")
eqcall("pattern NUL truncates", pack(true, 1, 3),
       string.find, "abc" .. z .. "d", "abc" .. z .. "d.", 1, false)
eqcall("empty pattern NUL prefix", pack(true, 1, 0),
       string.find, "abc", z .. "xyz.", 1, false)
eq("gmatch empty NUL prefix", #gmatch_pack("ab", z), 3)
eqcall("match literal NUL truncates", pack(true, "a"),
       string.match, "a" .. z .. "b", "a" .. z .. "b")
eqcall("match trailing magic after NUL", pack(true, ""),
       string.match, "abc", z .. ".")
eqcall("find literal NUL not truncated", pack(true, 1, 3),
       string.find, "a" .. z .. "b", "a" .. z .. "b", 1, false)

-- ----------------------------------------------------------------------
-- string.find / string.match options
eqcall("find plain flag", pack(true, 2, 2), string.find, "a%b", "%", 1, true)
eqcall("find pattern flag", pack(true, 2, 2), string.find, "a%b", "%%", 1, false)
eqcall("find init positive", pack(true, 4, 6), string.find, "abcabc", "abc", 2)
eqcall("find init negative", pack(true, 4, 6), string.find, "abcabc", "abc", -3)
eqcall("find init beyond", pack(true, nil), string.find, "abc", "a", 10)
eqcall("match init", pack(true, "abc"), string.match, "abcabc", "abc", 4)
eqcall("find empty beyond", pack(true, 4, 3), string.find, "abc", "", 10)
eqcall("find single char", pack(true, 2, 2), string.find, "abc", "b")
eqcall("find pattern captures", pack(true, 1, 7, "abc", "123"),
       string.find, "abc=123", "(%a+)=(%d+)")

-- ----------------------------------------------------------------------
-- string.gmatch progress and captures
eq("gmatch words", (function()
  local t = {}; for w in string.gmatch("one two  three", "%a+") do t[#t+1] = w end
  return table.concat(t, ",")
end)(), "one,two,three")
eq("gmatch empty count", #gmatch_pack("abc", ""), 4)
eq("gmatch empty values", (function()
  local all, n = true, 0
  for x in string.gmatch("ab", "") do
    n = n + 1
    if type(x) ~= "string" or #x ~= 0 then all = false end
  end
  return tostring(all) .. ":" .. n
end)(), "true:3")
eq("gmatch optional progress", #gmatch_pack("aaa", "a?"), 4)
eq("gmatch optional values", (function()
  local t = {}; for x in string.gmatch("aaa", "a?") do t[#t+1] = x end
  return table.concat(t, "|")
end)(), "a|a|a|")
eq("gmatch captures", (function()
  local t = {}
  for a, b in string.gmatch("a=1, b=2", "(%a+)=(%d+)") do
    t[#t+1] = a .. ":" .. b
  end
  return table.concat(t, ",")
end)(), "a:1,b:2")
eq("gmatch caret literal", #gmatch_pack("a^b^c", "^"), 2)
eq("gmatch dollar end anchor", #gmatch_pack("a$b$", "$"), 1)
eq("gmatch anchored pattern", #gmatch_pack("abc", "^a"), 0)
eq("gmatch binary non-nul", #gmatch_pack(bin, "[^%z]+"), 2)
eq("gmatch empty backref progress", #gmatch_pack("b", "(a*)%1"), 2)
eq("gmatch empty backref empty source", #gmatch_pack("", "(a*)%1"), 1)

-- ----------------------------------------------------------------------
-- string.gsub replacement semantics
eqcall("gsub literal", pack(true, "XX", 2), string.gsub, "abcabc", "abc", "X")
eqcall("gsub max_s", pack(true, "bbaa", 2), string.gsub, "aaaa", "a", "b", 2)
eqcall("gsub cap replacement", pack(true, "[abc]", 1),
       string.gsub, "abc", "(%a+)", "[%1]")
eqcall("gsub cap swap", pack(true, "bcdefa", 1),
       string.gsub, "abcdef", "(%a)(%a+)", "%2%1")
eqcall("gsub percent zero", pack(true, "a[b]c", 1),
       string.gsub, "abc", "b", "[%0]")
eqcall("gsub percent percent", pack(true, "a%c", 1),
       string.gsub, "abc", "b", "%%")
eqcall("gsub non-digit escape strips pct", pack(true, "axc", 1),
       string.gsub, "abc", "b", "%x")
eqcall("gsub table", pack(true, "A, B", 2),
       string.gsub, "a=1, b=2", "(%a+)=(%d+)", { a = "A", b = "B" })
eqcall("gsub table keeps unlisted", pack(true, "A, b=2", 2),
       string.gsub, "a=1, b=2", "(%a+)=(%d+)", { a = "A" })
eqcall("gsub function", pack(true, "1a2b", 2),
       string.gsub, "a1b2", "(%a)(%d)", function(a, d) return d .. a end)
eqcall("gsub function nil keeps", pack(true, "a1b2", 2),
       string.gsub, "a1b2", "%d", function() return nil end)
eqcall("gsub function false keeps", pack(true, "a1b2", 2),
       string.gsub, "a1b2", "%d", function() return false end)
eqcall("gsub callback reentrant pattern", pack(true, "Ab", 2),
       string.gsub, "ab", "%a", function(x)
         local out = string.gsub(x, "a", "A")
         local _ = string.match("zzz", "a?a?a?a?b")
         return out
       end)
eqcall("gsub number replacement", pack(true, "a9b9", 2),
       string.gsub, "a1b2", "%d", 9)
eqcall("gsub empty matches", pack(true, "-a-b-", 3),
       string.gsub, "ab", "", "-")
eqcall("gsub empty max", pack(true, "-a-b", 2),
       string.gsub, "ab", "", "-", 2)
eqcall("gsub max zero", pack(true, "abc", 0),
       string.gsub, "abc", "a", "X", 0)
eqcall("gsub max negative", pack(true, "abc", 0),
       string.gsub, "abc", "a", "X", -1)
eqcall("gsub anchored", pack(true, "Xaa", 1),
       string.gsub, "aaa", "^a", "X")
eqcall("gsub anchored miss", pack(true, "baa", 0),
       string.gsub, "baa", "^a", "X")
eqcall("gsub binary", pack(true, "a" .. z .. string.char(1) .. "b" .. string.char(255) .. "c", 1),
       string.gsub, bin, "%z", string.char(0, 1))
eqcall("gsub dollar literal mid", pack(true, "X", 1),
       string.gsub, "a$b", "a$b", "X")
expect_err("gsub invalid capture repl", string.gsub, "invalid capture index", "abc", "a", "%2")
expect_err("gsub bad replacement type", string.gsub, "string/function/table", "abc", "a", true)
eqcall("gsub early error not raised", pack(true, "zzz", 0),
       string.gsub, "zzz", "a", "%1")
expect_err("gsub callback bad type", string.gsub, "invalid replacement value",
           "a1", "%d", function() return {} end)

-- ----------------------------------------------------------------------
-- Errors / depth and extreme patterns
expect_err("depth limit", string.match, "pattern too complex",
           string.rep("a", 205) .. "b", string.rep("a*", 200) .. "b")
eq("depth within limit", string.match(string.rep("a", 180) .. "b",
                                     string.rep("a*", 180) .. "b"),
   string.rep("a", 180) .. "b")
eqcall("large literal pattern fallback", pack(true, 1, 303),
       string.find, string.rep("x", 300) .. "abc", string.rep("x", 300) .. "abc", 1, false)
eqcall("long pattern search", pack(true, 401, 406),
       string.find, string.rep("ab", 200) .. "needle", "needle")
eq("long pattern quantifier", string.match(string.rep("x", 250) .. "y",
                                           string.rep("x", 192) .. "x+"),
   string.rep("x", 250))
eq("many sets fallback", (function()
  local p = string.rep("[a-z]", 17)
  local s = string.rep("m", 17)
  return string.match(s, p)
end)(), string.rep("m", 17))
eqcall("long invalid pattern delayed", pack(true, nil),
       string.find, "abc", string.rep("x", 200) .. "[")

-- ----------------------------------------------------------------------
-- Bounded cache eviction / dynamic patterns and reentrancy
do
  local pats = {}
  for i = 1, 80 do pats[i] = "(a+)" .. string.rep("x?", i) .. "%d*()" end
  local src = "aaaaaaaa1234"
  local okall = true
  for round = 1, 4 do
    for i = 1, #pats do
      local ok, s, e, c = pcall(string.find, src, pats[i])
      if not ok or not s then okall = false end
    end
  end
  check("cache churn 80 dynamic patterns", okall)
  collectgarbage("collect")
  eq("cache churn still works", string.find(src, "(aaaaaaaa+)(b?)") ~= nil, true)
end
do
  local depth = 0
  local out = string.gsub("a1 b2 c3", "(%a)(%d)", function(a, d)
    depth = depth + 1
    assert(string.find("xyz", "(%a+)") == 1)
    assert(string.match("q7", "%d") == "7")
    local f = string.gmatch("m1 n2", "(%a)(%d)")
    local x, y = f()
    assert(x == "m" and y == "1")
    assert(string.gsub("zz", "z", "Z") == "ZZ")
    return d .. a
  end)
  eq("reentrant gsub callback", out, "1a 2b 3c")
  eq("reentrant callback calls", depth, 3)
end
do
  for i = 1, 50 do
    local ok = pcall(string.find, "abc", string.rep("a*", 200) .. "b")
    assert(not ok)
  end
  eq("after repeated errors", string.match("abc123", "%d+"), "123")
  collectgarbage("collect")
  eqcall("after gc", pack(true, "a#b#", 2), string.gsub, "a1b2", "%d", "#")
end

print(string.format("pattern_semantics: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
