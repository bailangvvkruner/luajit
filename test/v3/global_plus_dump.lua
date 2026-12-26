-- Global+ bytecode dump/undump behavior.
-- Run with: luajit --global-plus test/v3/global_plus_dump.lua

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
  local f, err = loadstring(src, name or "=gp_dump")
  assert(f, err)
  return f
end

-- Numeric constants (including folded math.pi) are dumpable.
local fpi = load_src("return math.pi * 2 + 1", "=gp_dump_num")
local dpi1 = string.dump(fpi, "d")
local dpi2 = string.dump(fpi, "d")
assert(dpi1 == dpi2, "deterministic dump for numeric constants")
local fpi2 = load_src(dpi1, "=gp_dump_num_loaded")
assert(fpi() == fpi2())
assert(fpi2() == math.pi * 2 + 1)

-- Bound string constants are dumpable.
_G.gp_dump_str = "dumped-string"
local fstr = load_src("return gp_dump_str", "=gp_dump_str")
local dstr = string.dump(fstr, "d")
local fstr2 = load_src(dstr, "=gp_dump_str_loaded")
assert(fstr() == "dumped-string" and fstr2() == "dumped-string")
_G.gp_dump_str = "changed"
assert(fstr() == "dumped-string" and fstr2() == "dumped-string")

-- Bound table/function constants cannot be serialized; fail gracefully.
_G.gp_dump_tbl = { x = 11 }
local ftbl = load_src("return gp_dump_tbl", "=gp_dump_tbl")
assert(ftbl().x == 11)
local oktbl, errtbl = pcall(string.dump, ftbl, "d")
assert(not oktbl and tostring(errtbl):match("unable to dump"), tostring(errtbl))

local ffun = load_src("return math.abs", "=gp_dump_fun")
assert(ffun() == math.abs)
local okfun, errfun = pcall(string.dump, ffun, "d")
assert(not okfun and tostring(errfun):match("unable to dump"), tostring(errfun))

-- Child prototypes are scanned recursively.
local fchild = load_src("return function() return math.abs end", "=gp_dump_child")
assert(fchild()() == math.abs)
local okchild, errchild = pcall(string.dump, fchild, "d")
assert(not okchild and tostring(errchild):match("unable to dump"), tostring(errchild))

-- A function with no bound GC constants remains dumpable under Global+.
local fplain = load_src("local a, b = 2, 3; return a * b", "=gp_dump_plain")
local dplain = string.dump(fplain, "d")
local fplain2 = load_src(dplain, "=gp_dump_plain_loaded")
assert(fplain() == 6 and fplain2() == 6)

-- Supported FFI numeric cdata constants still dump and undump.
local okffi, ffi = pcall(require, "ffi")
if okffi then
  _G.gp_dump_cd = ffi.new("int64_t", 7)
  local fcd = load_src("return gp_dump_cd", "=gp_dump_cd")
  local dcd = string.dump(fcd, "d")
  local fcd2 = load_src(dcd, "=gp_dump_cd_loaded")
  assert(tonumber(fcd()) == 7 and tonumber(fcd2()) == 7)
  _G.gp_dump_cd = ffi.new("int64_t", 9)
  assert(tonumber(fcd()) == 7 and tonumber(fcd2()) == 7)

  _G.gp_dump_cd2 = ffi.new("uint64_t", 8)
  local fcd3 = load_src("return gp_dump_cd2", "=gp_dump_cd3")
  local dcd3 = string.dump(fcd3, "d")
  local fcd4 = load_src(dcd3, "=gp_dump_cd4")
  assert(tonumber(fcd3()) == 8 and tonumber(fcd4()) == 8)
end

-- Error state remains healthy after repeated failed dumps.
for i = 1, 20 do
  local ok, err = pcall(string.dump, ffun, "d")
  assert(not ok and tostring(err):match("unable to dump"))
  if i % 5 == 0 then collectgarbage() end
end
assert(load_src("return math.sqrt(9)", "=gp_dump_after")() == 3)

print("global_plus_dump: ok")
