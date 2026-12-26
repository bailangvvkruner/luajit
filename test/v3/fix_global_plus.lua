-- Global+ hardening regressions: eager-require rollback on parse failure,
-- nested-require guard cleanup, and path-length overflow safety.

local function shquote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end
local function jit_is_on() return jit.status() and true or false end
local function expect_jit_mode()
  local m = os.getenv("V3_JIT_MODE")
  if m == "off" then assert(not jit_is_on(), "V3_JIT_MODE=off but JIT is on")
  elseif m == "on" then assert(jit_is_on(), "V3_JIT_MODE=on but JIT is off") end
end
local function find_exe()
  local env = os.getenv("V3_LUAJIT_BIN")
  if env and env ~= "" then return env end
  if arg then
    for i = -1, -12, -1 do
      local a = arg[i]
      if not a then break end
      if not a:match("^%-") then return a end
    end
  end
  return "./src/luajit"
end
local function extra_args()
  local parts = {}
  local n = arg and #arg or 0
  for i = 1, n do parts[#parts+1] = shquote(arg[i]) end
  return table.concat(parts, " ")
end
expect_jit_mode()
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
  local jit_on = jit_is_on()
  local cmd = "V3_JIT_MODE=" .. (jit_on and "on" or "off") .. " " ..
              shquote(find_exe()) .. (jit_on and "" or " -joff") ..
              " --global-plus " .. shquote(arg[0])
  local extra = extra_args()
  if extra ~= "" then cmd = cmd .. " " .. extra end
  local r = os.execute(cmd)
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
