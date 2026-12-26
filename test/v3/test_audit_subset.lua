-- Audit already-backported v3 syntax subset: !=, empty statements, line directives.
local function eq(a, b, msg)
  if a ~= b then error((msg or "mismatch")..": "..tostring(a).." ~= "..tostring(b), 2) end
end

-- Customary != exactly matches ~= (including type semantics and NaN).
eq(1 != 2, true); eq(1 != 1, false)
eq("a" != "b", true); eq(nil != false, true); eq(nil != nil, false)
local nan = 0/0
eq(nan != nan, true); eq(nan ~= nan, true)
eq(1 != "1", true)
local t1, t2 = {}, {}
eq(t1 != t1, false); eq(t1 != t2, true)
do
  -- short-circuited outside of condition
  local x = false
  local y = (x != true) && 5 || 6
  eq(y, 5)
end

-- Empty statements anywhere.
local chunks = {
  ";;;",
  ";;;local x = 1;;; x += 2;;; return x",
  "do ;;; end",
  "if true then ; end",
  "if true then ;;; else ;;; end",
  "while false do ;;; break;;; end",
  "repeat ;;; until true",
  "for i=1,3 do ;;; end",
  "local function f() ;;; return 1;;; end; return f()",
  "local function f() return;;; end; return f()",
  "local function f() ; return function() return 2 end end; return f()()",
  "local x = 1; ; ; ;",
}
for _, src in ipairs(chunks) do
  local f, e = loadstring(src, "=empty")
  if not f then error("empty stmt compile failed: "..src..": "..tostring(e), 2) end
  local ok, err = pcall(f)
  if not ok then error("empty stmt run failed: "..src..": "..tostring(err), 2) end
end
do
  local f = assert(loadstring("do local x = 1; return x end", "=empty"))
  eq(f(), 1)
  local f2 = assert(loadstring(";;;return 42;;;", "=empty"))
  eq(f2(), 42)
end

-- Line number directives: chunk name + line number.
do
  local src = table.concat({
    "# 123 \"input.file\"",
    "error('one')",
    "error('two')",
  }, "\n")
  local f = assert(loadstring(src, "=orig"))
  local ok, err = pcall(f)
  eq(ok, false)
  eq(tostring(err):match("^(.-):123:"), "input.file")
  local f2 = assert(loadstring("#456\nassert(false)", "=orig"))
  local ok3, err3 = pcall(f2)
  eq(ok3, false)
  eq(tostring(err3):match("^(.-):456:"), "orig") -- no chunk name in directive: keeps orig
end
do
  -- Chunk name quoting/escapes and formatting variants.
  local f = assert(loadstring('#10"foo.lua"\nerror("x")', "=orig"))
  local ok, err = pcall(f); eq(ok, false)
  eq(tostring(err):match("^(.-):10:"), "foo.lua")
  local f2 = assert(loadstring('# 21\t"@bar.lua"\nerror("y")', "=orig"))
  local ok2, err2 = pcall(f2); eq(ok2, false)
  eq(tostring(err2):match("^(.-):21:"), "bar.lua")
  local f3 = assert(loadstring('# 7 "=chunk"\nerror("z")', "=orig"))
  local ok3, err3 = pcall(f3); eq(ok3, false)
  eq(tostring(err3):match("^(.-):7:"), "chunk")
  -- Backslash escapes in name are allowed.
  local f4 = assert(loadstring('# 1 "a\\\\b"\nerror("q")', "=orig"))
  local ok4, err4 = pcall(f4); eq(ok4, false)
  eq(tostring(err4):match("^(.-):1:"), "a\\b")
  -- Malformed directives.
  local _, e1 = loadstring('# 1 "foo\\z\nbar"', "=orig")
  eq(e1 ~= nil, true)
  local _, e2 = loadstring("# " .. tostring(1) .. "x", "=orig")
  -- "# 1x" is malformed line directive (or syntax error in directive line)
  eq(e2 ~= nil, true)
  local _, e3 = loadstring("#notanumber", "=orig")
  eq(e3 ~= nil, true)
end
-- '#' not in first column still means length/error, not a directive.
do
  local f = assert(loadstring("local s='abc'; return #s", "=orig"))
  eq(f(), 3)
  local _, err = loadstring(" # 10 \"foo\"\nreturn 1", "=orig")
  eq(err ~= nil, true)
end

print("test_audit_subset ok")
