-- Lua pattern performance benchmark (works with stock LuaJIT / baseline too).
-- Run with: luajit test/v3/pattern_bench.lua
--        or: luajit -joff test/v3/pattern_bench.lua
-- Prints best of 3 rounds (wall/CPU seconds) for each case.

io.stdout:setvbuf("no")

local function minbench(name, n, fn)
  local best = 1e9
  for _ = 1, 3 do
    collectgarbage("collect")
    local t0 = os.clock()
    for i = 1, n do fn(i) end
    local dt = os.clock() - t0
    if dt < best then best = dt end
  end
  print(string.format("%-24s %10.6f", name, best))
end

local text = string.rep("The quick brown fox jumps over the lazy dog 12345.67 ", 1000)
local word = "lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor"

minbench("find_plain", 2000, function() string.find(text, "lazy dog") end)
minbench("find_literal_pattern", 2000, function() string.find(text, "lazy%d") end)
minbench("find_class", 2000, function() string.find(text, "%d+%.%d+") end)
minbench("find_span", 1000, function() string.find(text, "The%s+quick") end)
minbench("match_capture", 2000, function() string.match(text, "(%a+)%s+(%a+)") end)
minbench("match_anchored", 2000, function() string.match(text, "^The%s+%a+") end)

minbench("gsub_words", 20, function() string.gsub(text, "%a+", "X") end)
minbench("gsub_digits", 20, function() string.gsub(text, "%d+", "#") end)
minbench("gsub_caps", 20, function() string.gsub(text, "(%a)(%a+)", "%2%1") end)
minbench("gmatch_words", 20, function()
  local n = 0
  for _ in string.gmatch(text, "%a+") do n = n + 1 end
  return n
end)
minbench("gmatch_caps", 20, function()
  local n = 0
  for a, b in string.gmatch(text, "(%a+)%s+(%a+)") do n = n + 1 end
  return n
end)

local pats = {}
for i = 1, 100 do pats[i] = "%a+" .. string.rep("a*", i % 3) end
minbench("dynamic_same", 2000, function(i)
  local p = pats[(i % 100) + 1]
  string.find(text, p)
end)
minbench("dynamic_unique", 1000, function(i)
  local p = "The%s+" .. i
  string.find(text, p)
end)
minbench("cache_churn", 1000, function(i)
  -- Bounded cache cycles through more distinct patterns than entries.
  string.find("aaaaaaaa123456", "(a+)" .. string.rep("x?", i % 80) .. "%d*()")
end)
minbench("unmatch_class", 500, function() string.find(text, "%d+%a+Z") end)
minbench("backref", 500, function() string.find(text, "(%a+)%s+%1") end)
minbench("nested_caps", 1000, function() string.find(text, "((%a+)(%s+))(%a+)") end)
minbench("empty_gmatch", 100, function()
  local n = 0
  for _ in string.gmatch(word, "") do n = n + 1 end
  return n
end)
minbench("frontier", 500, function() string.gsub(word, "%f[%a]%a+", "W") end)
minbench("balanced", 1000, function()
  local s = string.rep("(abc)", 100)
  string.find(s, "%b()")
end)
minbench("long_pattern", 500, function()
  local s = string.rep("x", 300) .. "abc"
  local p = string.rep("x", 300) .. "abc"
  string.match(s, p)
end)
minbench("binary_pattern", 1000, function()
  local s = "a\0b\255c\0d\255e"
  string.gsub(s, "[%z\255]+", "_")
end)
