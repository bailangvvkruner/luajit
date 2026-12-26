-- Global+ non-strict linter behavior: warnings do not block compilation.
-- Run with: luajit --global-plus test/v3/global_plus_linter.lua

local function shquote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function find_exe()
  local i
  for i = -1, -12, -1 do
    local a = arg[i]
    if a and not a:match("^%-") and a:match("luajit") then return a end
  end
  return "./src/luajit"
end
local exe = find_exe()
if loadstring("return math.abz") == nil then
  local r = os.execute(shquote(exe) .. " --global-plus " .. shquote(arg[0]))
  os.exit(type(r) == "number" and r ~= 0 and (r >= 256 and math.floor(r/256) % 256 or 1) or
          (r == nil or r == false) and 1 or 0)
end

local function run_child(code, flags, env)
  local cmd = ""
  if env then cmd = "LUAJIT_GLOBAL_PLUS=" .. shquote(env) .. " " end
  cmd = cmd .. shquote(exe) .. " " .. (flags or "") .. " -e " .. shquote(code)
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

-- Strict mode blocks on the same diagnostics (also covered in strict/cli tests).
st, out = run_child("return math.abz", "--global-plus-strict")
assert(st ~= 0, "strict mode should fail")
assert(out:match("Global%+: missing field 'math%.abz'"), out)

print("global_plus_linter: ok")
