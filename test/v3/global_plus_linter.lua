-- Global+ non-strict linter behavior: warnings do not block compilation.
-- Run with: luajit --global-plus test/v3/global_plus_linter.lua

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
local exe = find_exe()
if loadstring("return math.abz") == nil then
  local jit_on = jit_is_on()
  local cmd = "V3_JIT_MODE=" .. (jit_on and "on" or "off") .. " " ..
              shquote(exe) .. (jit_on and "" or " -joff") ..
              " --global-plus " .. shquote(arg[0])
  local extra = extra_args()
  if extra ~= "" then cmd = cmd .. " " .. extra end
  local r = os.execute(cmd)
  os.exit(type(r) == "number" and r ~= 0 and (r >= 256 and math.floor(r/256) % 256 or 1) or
          (r == nil or r == false) and 1 or 0)
end

local function run_child(code, flags, env)
  local jit_on = jit_is_on()
  local mode = jit_on and "on" or "off"
  local guard = jit_on and
    "assert(jit.status() == true, 'child JIT expected on'); " or
    "assert(jit.status() == false, 'child JIT expected off'); "
  code = guard .. code
  local cmd = "V3_JIT_MODE=" .. mode .. " "
  if env then cmd = cmd .. "LUAJIT_GLOBAL_PLUS=" .. shquote(env) .. " " end
  cmd = cmd .. shquote(exe) .. (jit_on and "" or " -joff") .. " " ..
        (flags or "") .. " -e " .. shquote(code)
  cmd = cmd .. " 2>&1; printf '\\n__STATUS:%d__' $?"
  local p = io.popen(cmd, "r")
  local out = p:read("*a") or ""
  p:close()
  local status = tonumber(out:match("__STATUS:(%-?%d+)__")) or -1
  out = out:gsub("\n?__STATUS:%-?%d+__$", "")
  return status, out
end

-- Normal mode only warns; loadstring still returns a function.
local f, err = loadstring("return math.abz", "=gp_lint_normal")
assert(f and err == nil)
assert(f() == nil)
f, err = loadstring("return string.formt", "=gp_lint_normal2")
assert(f and err == nil)
assert(f() == nil)
f, err = loadstring("return gp_lint_unknown_xyz", "=gp_lint_normal3")
assert(f and err == nil)
assert(f() == nil)

-- Runtime dynamic fallbacks remain valid.
f = assert(loadstring("return _G.gp_lint_dyn and 1 or 2", "=gp_lint_normal4"))
assert(f() == 2)

-- Warnings are emitted to stderr, but the process still succeeds.
local st, out = run_child("return math.abz", "--global-plus")
assert(st == 0, "normal mode should not fail: " .. out)
assert(out:match("Global%+: missing field 'math%.abz'"), "warning missing: " .. out)

st, out = run_child("return gp_lint_unknown_xyz", "--global-plus")
assert(st == 0, "normal mode unknown global should not fail: " .. out)
assert(out:match("Global%+: unknown global 'gp_lint_unknown_xyz'"), "warning missing: " .. out)

-- Standard globals, metatable-backed paths and non-table intermediates do not warn.
st, out = run_child(
  "local x = arg, _G, gcinfo, math.pi; io.stderr:write('')",
  "--global-plus")
assert(st == 0, out)
assert(not out:match("Global%+"), "unexpected warning: " .. out)

st, out = run_child(
  'local f, e = loadstring("return math.pi.x"); if not f then error(e) end; print(type(f))',
  "--global-plus")
assert(st == 0, out)
assert(out == "function\n", "unexpected output/warning: " .. out)

-- Verify a spawned child really observes the parent's JIT mode.
if not jit_is_on() then
  local cst, cout = run_child("print(jit.status() == false)")
  assert(cst == 0 and cout == "true\n", "child lost -joff: " .. cst .. " " .. cout)
else
  local cst, cout = run_child("print(jit.status() == true)")
  assert(cst == 0 and cout == "true\n", "child lost default JIT: " .. cst .. " " .. cout)
end

-- Strict mode blocks on the same diagnostics (also covered in strict/cli tests).
st, out = run_child("return math.abz", "--global-plus-strict")
assert(st ~= 0, "strict mode should fail")
assert(out:match("Global%+: missing field 'math%.abz'"), out)

print("global_plus_linter: ok")
