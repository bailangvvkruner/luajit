-- Global+ hardening regressions: eager-require rollback on parse failure,
-- nested-require guard cleanup, and path-length overflow safety.

local function shquote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end
local function find_exe()
  for i = -1, -12, -1 do
    local a = arg[i]
    if a and not a:match("^%-") and a:match("luajit") then return a end
  end
  return "./src/luajit"
end
local function gp_active()
  _G.__gp_probe = 5
  local f = loadstring("return __gp_probe")
  local ok = f and f() == 5
  _G.__gp_probe = 7
  local bound = f and f() == 5
  _G.__gp_probe = nil
  return ok and bound
end
if not gp_active() then
  local r = os.execute(shquote(find_exe()) .. " --global-plus " .. shquote(arg[0]))
  os.exit(type(r) == "number" and r ~= 0 and (r >= 256 and math.floor(r/256) % 256 or 1) or
          (r == nil or r == false) and 1 or 0)
end

local script = arg[0] or "test/v3/fix_global_plus.lua"
local dir = script:match("^(.*)[/\\]") or "."
package.path = dir .. "/fixtures/?.lua;" .. package.path

-- 1. Parse failure after an eager require rolls back package.loaded.
package.loaded.gp_mod = nil
local f, err = loadstring([[
  local m = require "gp_mod"
  local broken = (
]], "=gp_rollback_syntax")
assert(f == nil and type(err) == "string")
assert(package.loaded.gp_mod == nil, "package.loaded leaked after syntax error")

-- 2. Successful parse keeps package.loaded and eager-binding semantics.
package.loaded.gp_mod = nil
local okf, okerr = loadstring([[
  local m = require "gp_mod"
  return m.value
]], "=gp_rollback_ok")
assert(okf, okerr)
assert(package.loaded.gp_mod ~= nil)
assert(okf() == 123)
package.loaded.gp_mod = nil

-- 3. Path overflow is rejected safely instead of reading out of bounds.
local long = "return _G" .. string.rep(".x", 70000)
local lf, lerr = loadstring(long, "=gp_long_path")
assert(lf == nil and type(lerr) == "string", "overflow path compiled unexpectedly")

-- 4. Repeated nested loads/cycles leave no active require guard behind.
package.loaded.gp_cycle_a = nil
package.loaded.gp_cycle_b = nil
local cf, cerr = loadstring([[
  local a = require "gp_cycle_a"
  return a
]], "=gp_guard_cycle")
assert(cf and cerr == nil)
local cok, cmsg = pcall(cf)
assert(not cok and tostring(cmsg) ~= "")
package.loaded.gp_cycle_a = nil
package.loaded.gp_cycle_b = nil
local postf = assert(loadstring([[local m = require "gp_mod"; return m.value]], "=gp_guard_post"))
assert(postf() == 123)
package.loaded.gp_mod = nil

print("fix_global_plus OK")
