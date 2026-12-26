-- Fixture used by Global+ require hoisting tests.
local M = {
  value = 123,
  calls = 0,
  nested = {
    field = "nested",
    fn = function(x) return x * 2 end,
  },
}

function M.add(a, b)
  return a + b
end

function M:method(x)
  return self.value + x
end

M.calls = M.calls + 1
return M
