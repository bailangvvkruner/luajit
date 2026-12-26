-- Fixture with a metatable behind a require alias.
local M = { value = 321 }
return setmetatable(M, {
  __index = function(_, key)
    if key == "dynamic" then return 654 end
    return nil
  end,
})
