-- Compile and run the C multi-lua_State JIT stats smoke test.
-- Works from the repository root (as invoked by test/v3/run.sh and gate.sh).
-- Skips cleanly when no C compiler is available.

local function shquote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function okstatus(r)
  return r == true or r == 0
end

local src = debug.getinfo(1, "S").source:sub(1, 1) == "@" and
            debug.getinfo(1, "S").source:sub(2) or
            debug.getinfo(1, "S").source
local root = src:match("^(.*)v3/tests/jit_stats_multistate%.lua$") or "./"
if root == "" then root = "./" end

local cc = os.getenv("V3_TEST_CC") or os.getenv("CC") or "cc"
local cflags = os.getenv("V3_TEST_CFLAGS") or ""
local cc_ok = okstatus(os.execute(shquote(cc) .. " --version >/dev/null 2>&1"))
if not cc_ok then
  print("SKIP jit_stats_multistate: no C compiler")
  return
end

math.randomseed(os.time())
local tmpdir = os.getenv("TMPDIR") or "/tmp"
local tmp = tmpdir .. "/luajit_jit_stats_multistate_" ..
            tostring(os.time()) .. "_" .. tostring(math.random(1000000))
local exe = tmp
local log = tmp .. ".log"
os.remove(exe)
os.remove(log)

local cmd = string.format(
  "cd %s && %s -O0 -g %s -I src %s src/libluajit.a -lm -ldl -o %s " ..
  "&& timeout 30 %s >%s 2>&1",
  shquote(root), shquote(cc), cflags,
  shquote(root .. "v3/tests/jit_stats_multistate.c"),
  shquote(exe), shquote(exe), shquote(log))
local rc = os.execute(cmd)
local out = ""
local f = io.open(log, "rb")
if f then out = f:read("*a"); f:close() end
os.remove(exe)
os.remove(log)
if not okstatus(rc) then
  error("jit_stats_multistate C smoke failed rc=" .. tostring(rc) ..
        "\n" .. out)
end
if not out:find("OK jit_stats_multistate", 1, true) then
  error("jit_stats_multistate missing OK marker:\n" .. out)
end
-- LUAJIT_JITSTATS is enabled by the C test before teardown; each state
-- must emit its own report.
local _, count = out:gsub("%[JITSTATS%]", "")
assert(count >= 2, "expected per-state LUAJIT_JITSTATS reports, got " .. count)
print("OK jit_stats_multistate_c")
