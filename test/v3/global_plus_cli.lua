-- Global+ CLI/env switch tests.
-- Run with: luajit --global-plus test/v3/global_plus_cli.lua
-- (The test itself does not depend on its own mode.)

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
expect_jit_mode()
local exe = find_exe()

local function run_child(code, flags, env)
  local jit_on = jit_is_on()
  local mode = jit_on and "on" or "off"
  local guard = jit_on and
    "assert(jit.status() == true, 'child JIT expected on'); " or
    "assert(jit.status() == false, 'child JIT expected off'); "
  code = guard .. code
  local cmd = "V3_JIT_MODE=" .. mode .. " "
  if env ~= nil then
    cmd = cmd .. "LUAJIT_GLOBAL_PLUS=" .. shquote(env) .. " "
  end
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

local reference = "local p=math.abs; math.abs=function() return 9 end; print(math.abs(1), p(1))"
local function check_dynamic(st, out, label)
  assert(st == 0 and out == "9\t1\n", label .. ": " .. st .. " " .. out)
end
local function check_bound(st, out, label)
  assert(st == 0 and out == "1\t1\n", label .. ": " .. st .. " " .. out)
end
local function check_missing_strict(st, out, label)
  assert(st ~= 0 and out:match("Global%+: missing field 'math%.abz'"),
         label .. ": " .. st .. " " .. out)
end
local function check_unknown_strict(st, out, label)
  assert(st ~= 0 and out:match("Global%+: unknown global 'nope_xyz'"),
         label .. ": " .. st .. " " .. out)
end
local function check_warning(st, out, pat, label)
  assert(st == 0 and out:match(pat), label .. ": " .. st .. " " .. out)
end

-- Default off: dynamic global lookup and no linter diagnostics.
local st, out = run_child(reference)
check_dynamic(st, out, "default-off")

-- Explicit CLI modes.
st, out = run_child(reference, "--global-plus")
check_bound(st, out, "--global-plus")
st, out = run_child(reference, "--global-plus=on")
check_bound(st, out, "--global-plus=on")
st, out = run_child(reference, "--global-plus=1")
check_bound(st, out, "--global-plus=1")
st, out = run_child(reference, "--global-plus=off")
check_dynamic(st, out, "--global-plus=off")
st, out = run_child(reference, "--global-plus=0")
check_dynamic(st, out, "--global-plus=0")

st, out = run_child("return math.abz", "--global-plus")
check_warning(st, out, "Global%+: missing field 'math%.abz'", "--global-plus warning")
st, out = run_child("return nope_xyz", "--global-plus")
check_warning(st, out, "Global%+: unknown global 'nope_xyz'", "--global-plus unknown warning")

st, out = run_child("return math.abz", "--global-plus-strict")
check_missing_strict(st, out, "--global-plus-strict")
st, out = run_child("return math.abz", "--global-plus=strict")
check_missing_strict(st, out, "--global-plus=strict")
st, out = run_child("return math.abz", "--global-plus=2")
check_missing_strict(st, out, "--global-plus=2")
st, out = run_child("return nope_xyz", "--global-plus-strict")
check_unknown_strict(st, out, "--global-plus-strict unknown")

-- Environment switch and precedence.
st, out = run_child(reference, nil, "1")
check_bound(st, out, "env=1")
st, out = run_child(reference, nil, "on")
check_bound(st, out, "env=on")
st, out = run_child(reference, nil, "strict")
-- In strict mode this chunk is clean and still takes the bound path.
check_bound(st, out, "env=strict")

st, out = run_child("return math.abz", nil, "strict")
check_missing_strict(st, out, "env=strict missing")
st, out = run_child("return nope_xyz", nil, "strict")
check_unknown_strict(st, out, "env=strict unknown")
st, out = run_child("return math.abz", nil, "2")
check_missing_strict(st, out, "env=2 missing")

st, out = run_child(reference, nil, "0")
check_dynamic(st, out, "env=0")
st, out = run_child(reference, nil, "off")
check_dynamic(st, out, "env=off")
st, out = run_child(reference, nil, "no")
check_dynamic(st, out, "env=no")
st, out = run_child(reference, nil, "")
check_dynamic(st, out, "env=empty")

-- CLI flags override environment (including -E disabling env).
st, out = run_child(reference, "--global-plus=off", "1")
check_dynamic(st, out, "--global-plus=off overrides env")
st, out = run_child("return nope_xyz", "--global-plus=off", "strict")
assert(st == 0 and not out:match("Global%+"), "off overrides strict env: " .. st .. " " .. out)
st, out = run_child(reference, "-E", "1")
check_dynamic(st, out, "-E disables env")
st, out = run_child(reference, "--global-plus -E", "0")
check_bound(st, out, "CLI --global-plus with -E")
st, out = run_child("return nope_xyz", "--global-plus", "strict")
check_warning(st, out, "Global%+: unknown global 'nope_xyz'", "normal CLI overrides strict env")
st, out = run_child("return nope_xyz", "--global-plus-strict", "0")
check_unknown_strict(st, out, "strict CLI overrides env=0")
st, out = run_child("return nope_xyz", "--global-plus-strict", "1")
check_unknown_strict(st, out, "strict CLI overrides env=1")

-- Last CLI switch wins.
st, out = run_child(reference, "--global-plus --global-plus=off")
check_dynamic(st, out, "on then off")
st, out = run_child(reference, "--global-plus=off --global-plus")
check_bound(st, out, "off then on")
st, out = run_child("return nope_xyz", "--global-plus-strict --global-plus")
check_warning(st, out, "Global%+: unknown global 'nope_xyz'", "strict then normal")
st, out = run_child("return nope_xyz", "--global-plus --global-plus-strict")
check_unknown_strict(st, out, "normal then strict")
st, out = run_child(reference, "--global-plus-strict --global-plus=off")
check_dynamic(st, out, "strict then off")

-- Verify a spawned child really observes the parent's JIT mode.
if not jit_is_on() then
  local cst, cout = run_child("print(jit.status() == false)")
  assert(cst == 0 and cout == "true\n", "child lost -joff: " .. cst .. " " .. cout)
else
  local cst, cout = run_child("print(jit.status() == true)")
  assert(cst == 0 and cout == "true\n", "child lost default JIT: " .. cst .. " " .. cout)
end

-- Usage text mentions the switches.
local p = io.popen(shquote(exe) .. (jit_is_on() and "" or " -joff") .. " -h 2>&1; true", "r")
local help = p:read("*a") or ""
p:close()
assert(help:match("%-%-global%-plus") and help:match("%-%-global%-plus%-strict"),
       "usage text missing Global+ flags: " .. help)

print("global_plus_cli: ok")
