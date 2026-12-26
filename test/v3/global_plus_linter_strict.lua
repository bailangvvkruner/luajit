-- Global+ strict linter checks.
-- Run with: luajit --global-plus-strict test/v3/global_plus_linter_strict.lua
-- Also intended to pass with --global-plus-strict -joff.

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
if loadstring("return math.abz") ~= nil then
  local jit_on = jit_is_on()
  local cmd = "V3_JIT_MODE=" .. (jit_on and "on" or "off") .. " " ..
              shquote(find_exe()) .. (jit_on and "" or " -joff") ..
              " --global-plus-strict " .. shquote(arg[0])
  local extra = extra_args()
  if extra ~= "" then cmd = cmd .. " " .. extra end
  local r = os.execute(cmd)
  os.exit(type(r) == "number" and r ~= 0 and (r >= 256 and math.floor(r/256) % 256 or 1) or
          (r == nil or r == false) and 1 or 0)
end

local script = arg[0] or "test/v3/global_plus_linter_strict.lua"
local dir = script:match("^(.*)[/\\]") or "."
local old_path = package.path
package.path = dir .. "/fixtures/?.lua;" .. old_path

local function expect_err(src, pat, name)
  local f, err = loadstring(src, name or "=gp_lint")
  assert(not f, "expected Global+ diagnostic for: " .. src)
  assert(err and tostring(err):match(pat),
         "unexpected error for " .. src .. ": " .. tostring(err))
end

local function load_ok(src, name)
  local f, err = loadstring(src, name or "=gp_lint_ok")
  assert(f and err == nil,
         "unexpected Global+ diagnostic for " .. src .. ": " .. tostring(err))
  return f
end

-- 1. Definitely-known module paths with missing fields are errors.
expect_err("return math.abz", "Global%+: missing field 'math%.abz'", "=gp_lint_math")
expect_err("return string.formt", "Global%+: missing field 'string%.formt'", "=gp_lint_str")
expect_err("return table.inset", "Global%+: missing field 'table%.inset'", "=gp_lint_tab")

-- Non-table intermediates simply fall back; no linter false positive.
local f = load_ok("return math.pi.x", "=gp_lint_non_table")
local ok = pcall(f)
assert(not ok)

-- Valid standard fields are accepted.
f = load_ok("return math.sqrt(16), string.format('%d', 7), table.insert", "=gp_lint_valid")
local r1, r2, r3 = f()
assert(r1 == 4 and r2 == "7" and type(r3) == "function")

-- 2. Unknown ordinary globals are errors unless the chunk assigns them.
expect_err("return nope_xyz", "Global%+: unknown global 'nope_xyz'", "=gp_lint_unknown")
expect_err("local x = nope_xyz2", "Global%+: unknown global 'nope_xyz2'", "=gp_lint_unknown2")
expect_err("nope_xyz3()", "Global%+: unknown global 'nope_xyz3'", "=gp_lint_unknown3")

f = load_ok("gp_sa = 1; return gp_sa", "=gp_lint_assign")
assert(f() == 1)
f = load_ok("function gp_sf() return 2 end; return gp_sf()", "=gp_lint_funcassign")
assert(f() == 2)
f = load_ok("_G.gp_sg = 3; return gp_sg", "=gp_lint_gassign")
assert(f() == 3)
f = load_ok("local x = gp_order; gp_order = 5; return x", "=gp_lint_order")
assert(f() == nil)
f = load_ok("gp_inc = (gp_inc or 0) + 1; return gp_inc", "=gp_lint_inc")
assert(f() == 1)
assert(f() == 2)

-- 3. Locals/parameters shadow globals and never trigger unknown diagnostics.
f = load_ok("local shadow = 4; return shadow", "=gp_lint_local")
assert(f() == 4)
f = load_ok("local function f(x) return x end; return f(5)", "=gp_lint_param")
assert(f() == 5)
f = load_ok("for i = 1, 1 do local y = i; return y end", "=gp_lint_for")
assert(f() == 1)

-- 4. Statically assigned module paths suppress missing-field diagnostics.
f = load_ok("math.abz = 41; return math.abz + 1", "=gp_lint_fieldassign")
assert(f() == 42)
math.abz = nil

-- 5. Resolved require aliases get the same checks.
package.loaded.gp_mod = nil
f = load_ok([[
  local m = require "gp_mod"
  return m.value, m.add(2, 3), m:method(4)
]], "=gp_lint_mod_ok")
local mv, ma, mm = f()
assert(mv == 123 and ma == 5 and mm == 127)

package.loaded.gp_mod = nil
expect_err([[
  local m = require "gp_mod"
  return m.nope
]], "missing field.*nope", "=gp_lint_mod_bad")

package.loaded.gp_mod_mt = nil
f = load_ok([[
  local m = require "gp_mod_mt"
  return m.value, m.dynamic, m.missing
]], "=gp_lint_mod_mt")
local mtv, mtd, mtx = f()
assert(mtv == 321 and mtd == 654 and mtx == nil)

-- 6. package.loaded dynamic fields and standard globals are not false positives.
f = load_ok("return package.loaded.nope_xyz, package.loaded.math", "=gp_lint_pkg")
local px, pm = f()
assert(px == nil and pm == math)

load_ok([[
  return arg, _G, gcinfo, assert, collectgarbage, dofile, error, getfenv,
    getmetatable, ipairs, load, loadfile, loadstring, newproxy, next, pairs,
    pcall, print, rawequal, rawget, rawlen, rawset, require, select, setfenv,
    setmetatable, tonumber, tostring, type, unpack, xpcall, _VERSION, math,
    string, table, bit, io, os, debug, coroutine, package, jit, ffi
]], "=gp_lint_std")

-- Dynamic code using tables and _G indexing is not flagged.
f = load_ok([[
  local t = {}
  t.x = 1
  return t.x, _G[string.char(109, 97, 116, 104)].abs(-2)
]], "=gp_lint_dynamic")
local dx, da = f()
assert(dx == 1 and da == 2)

f = load_ok([[ return io.stderr:write("") ]], "=gp_lint_iostderr")
assert(pcall(f))

-- 7. State is clean after strict diagnostics (GC/error paths).
for i = 1, 50 do
  expect_err("return nope_gc_" .. i, "unknown global", "=gp_lint_gc_" .. i)
end
collectgarbage("collect")
load_ok("return math.abs(-1)", "=gp_lint_after_gc")
assert(math.abs(-1) == 1)

print("global_plus_linter_strict: ok")
