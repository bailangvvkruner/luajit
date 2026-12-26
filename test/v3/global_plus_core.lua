-- Global+ core binding and fallback semantics.
-- Run with: luajit --global-plus test/v3/global_plus_core.lua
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

local function load_src(src, name)
  local f, err = loadstring(src, name or "=gp_core")
  assert(f, err)
  return f
end

-- 1. Load-time snapshots of global paths and functions.
_G.gp_global = {
  x = 10,
  y = { z = 20 },
  f = function(a) return a + 1 end,
  arr = { 1, 2, 3 },
}

local readx, readz, callf, readarr = load_src([[
  local function readx() return gp_global.x end
  local function readz() return gp_global.y.z end
  local function callf(v) return gp_global.f(v) end
  local function readarr(i) return gp_global.arr[i] end
  return readx, readz, callf, readarr
]])()
assert(readx() == 10)
assert(readz() == 20)
assert(callf(5) == 6)
assert(readarr(2) == 2)

-- Mutating and even replacing the global table must not change bound copies.
_G.gp_global.x = 100
_G.gp_global.y.z = 200
_G.gp_global.f = function() return -1 end
_G.gp_global = { x = 999, y = { z = 999 }, f = function() return -2 end, arr = {} }
assert(readx() == 10)
assert(readz() == 20)
assert(callf(5) == 6)
assert(readarr(2) == 2)

-- 2. Assignment targets still write the real global/module table.
_G.gp_target = { x = 1 }
local orig_abs = math.abs
local before, after_bound, rawx, abs_bound, abs_raw =
  load_src([[
    local before = gp_target.x
    gp_target.x = 42
    local after_bound = gp_target.x
    local rawx = rawget(gp_target, "x")
    math.abs = function(x) return 99 + x end
    local abs_bound = math.abs(-5)
    local abs_raw = rawget(math, "abs")(0)
    return before, after_bound, rawx, abs_bound, abs_raw
  ]], "=gp_assign")()
math.abs = orig_abs
assert(before == 1)
assert(after_bound == 1, "bound read captured load-time value")
assert(rawx == 42, "assignment target wrote actual table")
assert(abs_bound == 5)
assert(abs_raw == 99)

-- Plain global variable snapshot and reassignment.
_G.gp_var = 5
local getv = load_src("return gp_var", "=gp_var")
assert(getv() == 5)
_G.gp_var = 77
assert(getv() == 5)
assert(rawget(_G, "gp_var") == 77)

-- Compound assignment and function/method definitions keep lvalues dynamic.
_G.gp_lv = {}
local ca, addres, methres, rawb =
  load_src([[
    gp_lv.a, gp_lv.b = 1, 2
    function gp_lv.add(x) return x + 3 end
    function gp_lv:method(x) return self.a + self.b + x end
    gp_lv.a += 4
    return rawget(gp_lv, "a"), gp_lv.add(4), gp_lv:method(5), rawget(gp_lv, "b")
  ]], "=gp_lvalue")()
assert(ca == 5)
assert(addres == 7)
assert(methres == 12)
assert(rawb == 2)

-- 3. math.pi and nested standard module paths, captured at load time.
local orig_pi = math.pi
local pi2, pi1 = load_src("return math.pi * 2, math.pi", "=gp_pi")()
math.pi = 3
assert(pi2 == orig_pi * 2)
assert(pi1 == orig_pi)
assert(rawget(math, "pi") == 3)
math.pi = orig_pi
assert(math.sqrt(16) == 4)
assert(string.format("%s:%d", "gp", 7) == "gp:7")
local orig_insert = table.insert
local inserted = {}
-- table.insert was bound to the original function; the array argument is runtime
-- state stored in a global table.
_G.gp_arr_target = inserted
local insert_check = load_src([[
  table.insert(gp_arr_target, "a")
  return #gp_arr_target
]], "=gp_insert2")()
assert(insert_check == 1 and inserted[1] == "a")
assert(table.insert == orig_insert)

-- 4. Nested paths with tables/functions and truthiness.
_G.gp_chain = { a = { b = { c = 7, f = function(x) return x * 3 end } } }
local chainf = load_src([[
  local function c() return gp_chain.a.b.c end
  local function f(x) return gp_chain.a.b.f(x) end
  local function truth() return gp_chain and true, not gp_chain end
  return c, f, truth
]], "=gp_chain")
local c, f, truth = chainf()
assert(c() == 7 and f(4) == 12)
local t1, t2 = truth()
assert(t1 == true and t2 == false)
_G.gp_chain.a.b.c = 99
_G.gp_chain.a.b.f = function() return 0 end
assert(c() == 7 and f(4) == 12)

-- 5. Non-table, missing and metatable-backed paths fall back safely.
local late = load_src("return _G.gp_late.x", "=gp_late")
_G.gp_late = { x = 5 }
assert(late() == 5)

local late_bad = load_src("return _G.gp_late_bad.x", "=gp_late_bad")
_G.gp_late_bad = 5
local okbad, errbad = pcall(late_bad)
assert(not okbad and tostring(errbad):match("number"))

_G.gp_mt = setmetatable({}, {
  __index = function(_, key)
    if key == "late" then return 11 end
    return nil
  end,
})
local mtf = load_src("return _G.gp_mt.late", "=gp_mt")
assert(mtf() == 11)

-- Bound table/string/function/boolean/number/ cdata constants.
_G.gp_build = {
  tbl = { 4, 5 },
  str = "hello",
  flag = true,
  num = 3.5,
}
local okffi, ffi = pcall(require, "ffi")
if okffi then
  _G.gp_build.cd = ffi.new("int64_t", 7)
end
local builder = load_src([[
  local function t() return gp_build.tbl[2] end
  local function s() return gp_build.str end
  local function n() return not gp_build.flag, gp_build.num end
  local function cd() return gp_build.cd end
  return t, s, n, cd
]], "=gp_values")
local bt, bs, bn, bcd = builder()
assert(bt() == 5 and bs() == "hello")
local nflag, nnum = bn()
assert(nflag == false and nnum == 3.5)
if okffi then
  assert(tonumber(bcd()) == 7)
  _G.gp_build.cd = ffi.new("int64_t", 99)
  assert(tonumber(bcd()) == 7)
end

-- 6. Global definition assignments and nested writes.
_G.gp_ns = {}
local n1, n2, n3 = load_src([[
  function gp_ns.f(a) return a * 2 end
  function gp_ns:g(a) return self.f(a) + 1 end
  gp_ns.h = function(a) return a + 10 end
  return gp_ns.f(3), gp_ns:g(3), gp_ns.h(3)
]], "=gp_ns")()
assert(n1 == 6 and n2 == 7 and n3 == 13)

-- 7. No-capture / unavailable environment fallback.
_G.gp_noenv = { x = 12 }
local old_env = _G
setfenv(0, {})
local noenv_f, noenv_err = loadstring("return math.abs", "=gp_noenv")
setfenv(0, old_env)
assert(noenv_f and noenv_err == nil)
local ok_env, err_env = pcall(noenv_f)
assert(not ok_env and err_env ~= nil)

-- 8. GC stress while loading chunks with bound constants.
_G.gp_gc = { v = 1, f = function(x) return x + 2 end }
for i = 1, 200 do
  local fn = load_src("return gp_gc.v + gp_gc.f(" .. i .. ")", "=gp_gc_" .. i)
  assert(fn() == 1 + i + 2)
  if i % 10 == 0 then collectgarbage() end
end
collectgarbage("collect")
assert(readx() == 10)

-- 9. JIT-friendly hot loops exercise bound constants and method paths.
_G.gp_hot = { n = 3, f = math.abs }
local hot = load_src([[
  local function run(n)
    local s = 0
    for i = 1, n do
      s = s + math.abs(-i) + gp_hot.f(-i) + math.floor(i / 2)
    end
    return s
  end
  local function fmt(n)
    local t = 0
    for i = 1, n do
      local s = string.format("%d:%s", i, "x")
      t = t + #s
    end
    return t
  end
  return run, fmt
]], "=gp_hot")
local run, fmt = hot()
local hs = run(2000)
local hf = fmt(500)
assert(hs == 5002000)
assert(hf == 2392)
assert(run(2000) == hs and fmt(500) == hf)
_G.gp_hot.f = function() return 0 end
assert(run(2000) == hs, "hot function binding stays snapshot")

print("global_plus_core: ok")
