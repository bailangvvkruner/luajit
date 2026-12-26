-- Global+ hot loops for JIT vs -joff equivalence.
-- Run with: luajit --global-plus test/v3/global_plus_jit.lua
-- and compare output with: luajit --global-plus -joff test/v3/global_plus_jit.lua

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

local script = arg[0] or "test/v3/global_plus_jit.lua"
local dir = script:match("^(.*)[/\\]") or "."
local old_path = package.path
package.path = dir .. "/fixtures/?.lua;" .. dir .. "/../../src/?.lua;" .. old_path

local function load_src(src, name)
  local f, err = loadstring(src, name or "=gp_jit")
  assert(f, err)
  return f
end

local hot = load_src([[
  local m = require "gp_mod"

  local function arith(n)
    local s = 0
    for i = 1, n do
      s = s + math.abs(-i) + math.floor(i / 2)
    end
    return s
  end

  local function fmt(n)
    local t = 0
    for i = 1, n do
      t = t + #string.format("%d:%s", i, "abc")
    end
    return t
  end

  local function mod(n)
    local s = 0
    for i = 1, n do
      s = s + m:method(i) + m.add(i, 7)
    end
    return s
  end

  local function insert(n)
    local t = {}
    for i = 1, n do
      table.insert(t, i)
    end
    local s = #t
    for i = 1, n do
      s = s + t[i]
    end
    return s
  end

  return arith, fmt, mod, insert
]], "=gp_jit_hot")
assert(package.loaded.gp_mod ~= nil)
local mod = package.loaded.gp_mod
local arith, fmt, modfn, insert = hot()

local N1 = 200000
local N2 = 50000
local N3 = 10000
local a = arith(N1)
local f = fmt(N2)
local m = modfn(N1)
local t = insert(N3)

-- Closed-form checks shared by interpreter and JIT.
-- arith: sum abs(i) + floor(i/2), N even.
local expect_a = N1 * (N1 + 1) / 2 + (N1 / 2) * (N1 / 2)
assert(a == expect_a)
-- module: (123 + i) + (i + 7) = 130 + 2i.
local expect_m = N1 * N1 + 131 * N1
assert(m == expect_m)
-- format: digits(i) + 4 for each i.
local expect_f = 0
for i = 1, N2 do
  local x = i
  local d = 0
  repeat
    d = d + 1
    x = math.floor(x / 10)
  until x == 0
  expect_f = expect_f + d + 4
end
assert(f == expect_f)
assert(t == N3 + N3 * (N3 + 1) / 2)

-- Mutating module fields after load must not affect the bound hot call sites.
mod.add = function() return 0 end
mod.method = function() return 0 end
assert(modfn(N1) == expect_m)
assert(arith(N1) == expect_a)
assert(fmt(N2) == expect_f)

print(string.format("global_plus_jit: ok %d %d %d %d", a, f, m, t))
