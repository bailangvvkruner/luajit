-- Global+ top-level require hoisting, caching and fallback semantics.
-- Run with: luajit --global-plus test/v3/global_plus_require.lua
-- Also intended to pass with -joff.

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

local script = arg[0] or "test/v3/global_plus_require.lua"
local dir = script:match("^(.*)[/\\]") or "."
local old_path = package.path
package.path = dir .. "/fixtures/?.lua;" .. old_path

local function load_src(src, name)
  local f, err = loadstring(src, name or "=gp_require")
  assert(f, err)
  return f
end

local function reset(name)
  package.loaded[name] = nil
end

-- 1. Top-level local require in both call syntaxes is hoisted at load time.
for _, src in ipairs({
  [[ local m = require "gp_mod"; return m ]],
  [[ local m = require("gp_mod"); return m ]],
}) do
  reset("gp_mod")
  local f = load_src(src, "=gp_req_toplevel")
  assert(f)
  assert(package.loaded.gp_mod ~= nil, "eager require loaded module at parse time")
  local m = f()
  assert(m == package.loaded.gp_mod)
  assert(m.calls == 1)
  assert(m.value == 123)
  assert(m.nested.field == "nested")
  assert(m.nested.fn(4) == 8)
  assert(m.add(2, 3) == 5)
  assert(m:method(7) == 130)
  -- Runtime require still runs, but hits the require cache: no second side effect.
  assert(m.calls == 1)
end

-- Repeated compilation of top-level requires reuses the same cached instance.
reset("gp_mod")
local f1 = load_src([[ local m = require "gp_mod"; return m.calls ]], "=gp_cache1")
local f2 = load_src([[ local m = require "gp_mod"; return m.calls ]], "=gp_cache2")
assert(package.loaded.gp_mod.calls == 1)
assert(f1() == 1 and f2() == 1)

-- 2. Bound module field/method reads snapshot the load-time values.
reset("gp_mod")
local snap = load_src([[
  local m = require "gp_mod"
  local function val() return m.value end
  local function add(a, b) return m.add(a, b) end
  local function meth(x) return m:method(x) end
  local function nested() return m.nested.field end
  return val, add, meth, nested
]], "=gp_req_snap")
assert(package.loaded.gp_mod ~= nil)
local mod = package.loaded.gp_mod
local val, add, meth, nested = snap()
assert(val() == 123)
assert(add(2, 3) == 5)
assert(meth(7) == 130)
assert(nested() == "nested")

mod.add = function() return 500 end
mod.method = function() return 600 end
mod.nested.field = "changed"
assert(add(2, 3) == 5, "bound module function stays snapshot")
assert(meth(7) == 130, "bound module method stays snapshot")
assert(nested() == "nested", "nested bound field stays snapshot")
mod.value = 999
assert(val() == 123, "bound module value stays snapshot")
assert(mod.value == 999)
mod.value = 123

-- 3. Reassigned aliases fall back to dynamic lookup.
reset("gp_mod")
local call, set = load_src([[
  local m = require "gp_mod"
  local function call() return m.value end
  local function set(v) m = v end
  return call, set
]], "=gp_req_reassign")()
assert(call() == 123)
local before = package.loaded.gp_mod
set({ value = 456 })
assert(call() == 456)
assert(package.loaded.gp_mod == before and before.calls == 1)

reset("gp_mod")
local r1, r2 = load_src([[
  local m = require "gp_mod"
  m = { value = 77 }
  return m.value, package.loaded.gp_mod.calls
]], "=gp_req_topassign")()
assert(r1 == 77 and r2 == 1)

reset("gp_mod")
local dynmeth = load_src([[
  local m = require "gp_mod"
  m = { method = function(self, x) return x + 100 end }
  return m:method(5)
]], "=gp_req_reassign_method")
assert(dynmeth() == 105)

reset("gp_mod")
local ncall, nset = load_src([[
  local m = require "gp_mod"
  local function nset(v) m = v end
  local function ncall() return m.value end
  return ncall, nset
]], "=gp_req_nested_assign")()
assert(ncall() == 123)
nset({ value = 789 })
assert(ncall() == 789)

-- Assigning through an alias writes the actual module table, while bound reads
-- remain snapshots.
reset("gp_mod")
local setv, getv = load_src([[
  local m = require "gp_mod"
  local function setv(v) m.value = v end
  local function getv() return m.value end
  return setv, getv
]], "=gp_req_fieldwrite")()
local fwmod = package.loaded.gp_mod
assert(getv() == 123)
setv(321)
assert(fwmod.value == 321, "write target updates module table")
assert(getv() == 123, "read stays bound to load-time value")
fwmod.value = 123

-- A separately loaded chunk sees the mutated module table, while the older
-- compiled chunk keeps its load-time snapshot.
reset("gp_mod")
local oldadd = load_src([[
  local m = require "gp_mod"
  return function(a, b) return m.add(a, b) end
]], "=gp_req_oldadd")()
local live = package.loaded.gp_mod
assert(oldadd(1, 2) == 3)
live.add = function() return 999 end
assert(oldadd(1, 2) == 3)
local newadd = load_src([[
  local m = require "gp_mod"
  return function(a, b) return m.add(a, b) end
]], "=gp_req_newadd")()
assert(newadd(1, 2) == 999)
reset("gp_mod")

-- 4. Non-top-level requires are not hoisted and stay dynamic.
reset("gp_mod")
local make = load_src([[
  local function get()
    local m = require "gp_mod"
    return m.value, m.calls
  end
  return get
]], "=gp_req_nontop")
assert(package.loaded.gp_mod == nil)
local get = make()
assert(package.loaded.gp_mod == nil)
local v, c = get()
assert(v == 123 and c == 1 and package.loaded.gp_mod ~= nil)
package.loaded.gp_mod.value = 555
local v2 = get()
assert(v2 == 555)

reset("gp_mod")
local dof = load_src([[ do local m = require "gp_mod"; return m.value end ]], "=gp_req_do")
assert(package.loaded.gp_mod == nil)
assert(dof() == 123 and package.loaded.gp_mod ~= nil)

reset("gp_mod")
local multif = load_src([[ local a, b = require "gp_mod", 1; return a.value, b ]], "=gp_req_multi")
assert(package.loaded.gp_mod == nil)
local ma, mb = multif()
assert(ma == 123 and mb == 1 and package.loaded.gp_mod ~= nil)

reset("gp_mod")
local dynname = load_src([[ local m = require("gp_" .. "mod"); return m.value ]], "=gp_req_dynname")
assert(package.loaded.gp_mod == nil)
assert(dynname() == 123)

-- 5. Non-table module results still use runtime require/cache.
reset("gp_mod_func")
local fnf = load_src([[
  local m = require "gp_mod_func"
  return function(x) return m(x) end
]], "=gp_req_func")
assert(package.loaded.gp_mod_func ~= nil)
local fmod = package.loaded.gp_mod_func
assert(type(fmod) == "function")
assert(fnf()(3) == 4)
assert(package.loaded.gp_mod_func == fmod)

-- Metatable-backed module fields fall back through __index, with no missing-field
-- diagnostics in normal mode.
reset("gp_mod_mt")
local mtf, mterr = loadstring([[
  local m = require "gp_mod_mt"
  return m.value, m.dynamic, m.missing
]], "=gp_req_mt")
assert(mtf, mterr)
local mv, md, mm = mtf()
assert(mv == 321 and md == 654 and mm == nil)

-- 6. Missing/erroring/cyclic modules fail safely and preserve existing state.
reset("gp_nosuch_xyz")
local missf, misserr = loadstring([[
  local m = require "gp_nosuch_xyz"
  return m
]], "=gp_req_missing")
assert(missf and misserr == nil)
assert(package.loaded.gp_nosuch_xyz == nil)
local missok, missmsg = pcall(missf)
assert(not missok and tostring(missmsg):match("not found"))
reset("gp_nosuch_xyz")

reset("gp_bad")
local badf, baderr = loadstring([[
  local m = require "gp_bad"
  return m
]], "=gp_req_bad")
assert(badf and baderr == nil)
assert(package.loaded.gp_bad == nil, "failed eager require rolls back package.loaded")
local badok, badmsg = pcall(badf)
assert(not badok and tostring(badmsg):match("gp_bad boom"))
reset("gp_bad")

reset("gp_cycle_a")
reset("gp_cycle_b")
local cycf, cycerr = loadstring([[
  local a = require "gp_cycle_a"
  return a
]], "=gp_req_cycle")
assert(cycf and cycerr == nil)
local cycok, cycmsg = pcall(cycf)
assert(not cycok and tostring(cycmsg) ~= "")
reset("gp_cycle_a")
reset("gp_cycle_b")

assert(package.loaded.gp_mod == nil or package.loaded.gp_mod.calls == 1)
print("global_plus_require: ok")
