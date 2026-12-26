-- v3/ctfe/examples/pure_chunk.lua
-- Pure CTFE example chunk (read-only source for ctfe.evalfile).
-- Contains no io/os/debug/ffi/require/load/collectgarbage access and only
-- local state, pure functions, loops, tables, string/table/math/bit helpers.
-- Evaluate with:
--   luajit v3/ctfe/ctfe.lua -f v3/ctfe/examples/pure_chunk.lua

local function fib(n)
  if n < 2 then return n end
  return fib(n - 1) + fib(n - 2)
end

local words = { "compile", "time", "eval" }
local total = 0
for i = 1, #words do
  total = total + #words[i]
end

local t = {
  fib10 = fib(10),
  total = total,
  joined = table.concat(words, "-"),
}

return t, string.format("fib(10)=%d", t.fib10), 7 // 2, 5 & 3
