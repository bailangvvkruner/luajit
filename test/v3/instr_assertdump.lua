-- Assertion diagnostics tests: compatibility, hooks, options, format.
local function fail_x() assert(false, "x") end
local function fail_nomsg() assert(false) end
local function fail_num() assert(false, 12345) end

local function info_of(f)
  local i = debug.getinfo(f, "S")
  return i.short_src .. ":" .. i.linedefined
end

-- Disable for the compatibility checks, overriding any ambient env setting.
debug.setassertdump(false)
assert(debug.getassertdump() == false)

local ok, e = pcall(fail_x)
assert(not ok and e == info_of(fail_x) .. ": x", "bad assert message: " .. tostring(e))
ok, e = pcall(fail_nomsg)
assert(not ok and e == info_of(fail_nomsg) .. ": assertion failed!",
  "bad no-message assert: " .. tostring(e))
ok, e = pcall(fail_num)
assert(not ok and e == info_of(fail_num) .. ": 12345",
  "bad numeric assert: " .. tostring(e))

local obj = {tag = "preserved"}
ok, e = pcall(function() assert(false, obj) end)
assert(not ok and e == obj, "non-string error object not preserved")
local nilmsg = false
ok, e = pcall(function() nilmsg = true; assert(false, nil) end)
assert(not ok and nilmsg, "assert(false,nil) failed unexpectedly")

-- Hook capture and structured fields.
local captured, calls = nil, 0
local function hook(info)
  calls = calls + 1
  captured = info
end
debug.setassertdump(hook)
assert(debug.getassertdump() == hook)

local upval = "UPVAL_VALUE"
local function fail_dump()
  local localvar = "LOCAL_VALUE"
  local function inner()
    assert(false, "dump-msg")
  end
  inner()
  return localvar .. upval
end

ok, e = pcall(fail_dump)
assert(not ok and e:match("dump%-msg$"), "error message changed: " .. tostring(e))
assert(calls == 1 and type(captured) == "table", "hook not called once")
local info = captured
assert(info.event == "assert")
assert(info.message == e, "hook message not equal to returned error: " .. tostring(info.message))
assert(info.error_type == "string")
assert(type(info.thread) == "thread")
assert(type(info.source) == "string" and #info.source > 0)
assert(type(info.short_src) == "string" and #info.short_src > 0)
assert(type(info.line) == "number" and info.line > 0)
assert(info.what == "Lua")
assert(type(info.func) == "function")
assert(type(info.nups) == "number" and type(info.nparams) == "number")
assert(type(info.stack_frames) == "number" and info.stack_frames >= 1)
assert(type(info.stack_lua_frames) == "number" and info.stack_lua_frames >= 1)
assert(type(info.stack_depth) == "number" and info.stack_depth > 0)
assert(type(info.frames) == "table" and type(info.frame_count) == "number")
assert(info.frame_count == #info.frames and info.frame_count >= 1)
assert(info.frame_count <= 16, "default maxframes not applied")
assert(type(info.traceback) == "string" and
       info.traceback:find("stack traceback:", 1, true) ~= nil)
assert(type(info.gc) == "table" and type(info.gc.state) == "string")
assert(type(info.gc.objects) == "number" and info.gc.objects > 0)
assert(type(info.gc.total) == "number")
assert(type(info.jit) == "table" and info.jit.compiled == true)
assert(type(info.jit.on) == "boolean" and type(info.jit.state) == "string")
assert(type(info.jit.trace_count) == "number" and
       type(info.jit.abort_count) == "number")
assert(type(info.stats) == "table" and info.stats.abi == 1)
assert(info.stats.gc == info.gc and info.stats.jit == info.jit)

-- Locals and upvalues summary (scan all captured frames).
local f1 = info.frames[1]
assert(f1 and type(f1) == "table")
assert(type(f1.locals) == "table" and type(f1.upvalues) == "table")
local found_local, found_upval = false, false
for _, fr in ipairs(info.frames) do
  for _, lv in ipairs(fr.locals or {}) do
    if lv.name == "localvar" and lv.value == "LOCAL_VALUE" then
      found_local = true
      assert(lv.type == "string" and lv.repr:find('"LOCAL_VALUE"', 1, true))
    end
  end
  for _, uv in ipairs(fr.upvalues or {}) do
    if uv.value == "UPVAL_VALUE" then found_upval = true end
  end
end
assert(found_local, "local summary missing localvar")
assert(found_upval, "upvalue summary missing UPVAL_VALUE")

-- Non-string error object diagnostics.
local seen_obj = nil
debug.setassertdump(function(i) seen_obj = i end)
local errobj = {}
ok, e = pcall(function() assert(false, errobj) end)
assert(not ok and e == errobj)
assert(seen_obj and seen_obj.error_type == "table")
assert(seen_obj.message == "(non-string error object: table)")

-- Hook errors and recursive assert in hook must not replace outer assert.
local hook_entered = 0
debug.setassertdump(function(i)
  hook_entered = hook_entered + 1
  if hook_entered == 1 then assert(false, "inner-hook") end
  error("hook failure")
end)
ok, e = pcall(function() assert(false, "outer-msg") end)
assert(not ok and e:match("outer%-msg$"), "hook error replaced assert error")
assert(hook_entered == 1, "recursive assert dump was not suppressed")

-- Coroutine thread and frames.
local co_captured = nil
debug.setassertdump(function(i) co_captured = i end)
local co = coroutine.create(function(a)
  local colocal = a + 1
  assert(false, "co-msg")
end)
local rok, rerr = coroutine.resume(co, 7)
assert(not rok and tostring(rerr):match("co%-msg$"))
assert(co_captured and co_captured.thread == co)
assert(co_captured.error_type == "string")
local has_colocal = false
for _, fr in ipairs(co_captured.frames) do
  for _, lv in ipairs(fr.locals or {}) do
    if lv.name == "colocal" and lv.value == 8 then has_colocal = true end
  end
end
assert(has_colocal, "coroutine local not captured")

-- Deep stack, bounded frames.
local deep_calls = 0
debug.setassertdump({stream = "none", maxframes = 4, traceback = true,
  locals = false, upvalues = false})
local function deep(n)
  if n == 0 then assert(false, "deep-msg") end
  local r = deep(n - 1)
  return r
end
ok, e = pcall(deep, 200)
assert(not ok and e:match("deep%-msg$"))

-- Options: hook-only compressed table, no locals/upvalues, truncation.
local opt_captured, opt_calls = nil, 0
local function opt_hook(i) opt_calls = opt_calls + 1; opt_captured = i end
local cfg = {
  hook = opt_hook, stream = "none", traceback = true,
  locals = false, upvalues = false, maxframes = 2, maxlocals = 0,
  maxupvalues = 0, maxvalue = 8, enabled = true
}
debug.setassertdump(cfg)
local gotcfg = debug.getassertdump()
assert(type(gotcfg) == "table" and gotcfg.hook == opt_hook)
assert(gotcfg.stream == "none" and gotcfg.maxframes == 2 and
       gotcfg.maxvalue == 8 and gotcfg.locals == false)
local function outer2() local function inner2() assert(false, "opt-msg") end; inner2() end
ok, e = pcall(outer2)
assert(not ok and e:match("opt%-msg$") and opt_calls == 1)
assert(opt_captured.frame_count <= 2 and #opt_captured.frames <= 2)
assert(opt_captured.locals == nil and opt_captured.upvalues == nil)
for _, fr in ipairs(opt_captured.frames) do
  assert(fr.locals == nil and fr.upvalues == nil)
end
assert(type(opt_captured.traceback) == "string" and
       opt_captured.traceback:find("stack traceback:", 1, true))

-- Truncated string summary with local enabled and small limits.
local trunc_captured = nil
debug.setassertdump(function(i) trunc_captured = i end)
local function fail_trunc()
  local longstring = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
  assert(false, "trunc-msg")
end
ok, e = pcall(fail_trunc)
assert(not ok)
assert(trunc_captured.frame_count >= 1)
-- The second config below exercises maxvalue on a string.
debug.setassertdump({hook = function(i) trunc_captured = i end, stream = "none",
  maxframes = 4, maxlocals = 4, maxupvalues = 4, maxvalue = 8})
ok, e = pcall(fail_trunc)
local found_trunc = false
for _, lv in ipairs(trunc_captured.frames[1].locals or {}) do
  if lv.name == "longstring" then
    found_trunc = true
    assert(lv.truncated == true, "long string not marked truncated")
    assert(#lv.value <= 8, "truncated value exceeds maxvalue")
    assert(lv.repr:find("...", 1, true), "truncated repr lacks ellipsis")
  end
end
assert(found_trunc, "longstring local missing")

-- Disabled table option suppresses hook.
local disabled_calls = 0
debug.setassertdump({enabled = false, stream = "none",
  hook = function() disabled_calls = disabled_calls + 1 end})
local disabled_cfg = debug.getassertdump()
assert(type(disabled_cfg) == "table" and disabled_cfg.enabled == false)
ok, e = pcall(function() assert(false, "disabled-msg") end)
assert(not ok and e:match("disabled%-msg$") and disabled_calls == 0)

-- Stripped/non-debug bytecode safe.
local stripped_src = function() assert(false, "strip-msg") end
local stripped = assert(loadstring(string.dump(stripped_src, true)))
local strip_captured = nil
debug.setassertdump(function(i) strip_captured = i end)
ok, e = pcall(stripped)
assert(not ok and tostring(e):match("strip%-msg$"))
assert(strip_captured and type(strip_captured.line) == "number")
assert(type(strip_captured.traceback) == "string")

-- Invalid arguments fail cleanly and do not corrupt config.
debug.setassertdump(false)
assert(pcall(debug.setassertdump, "bogus") == false)
assert(pcall(debug.setassertdump, 123) == false)
assert(pcall(debug.setassertdump, {stream = "bogus"}) == false)
assert(pcall(debug.setassertdump, {hook = 123}) == false)
assert(debug.getassertdump() == false)

-- 'env' / 'default' clears override.
debug.setassertdump(hook)
debug.setassertdump("env")
local envcfg = debug.getassertdump()
assert(type(envcfg) == "boolean" or type(envcfg) == "table")
debug.setassertdump("default")
envcfg = debug.getassertdump()
assert(type(envcfg) == "boolean" or type(envcfg) == "table")
debug.setassertdump(false)

-- Structured text format via child interpreter (env and table stdout).
local function jit_is_on() return jit.status() and true or false end
local function expect_jit_mode()
  local m = os.getenv("V3_JIT_MODE")
  if m == "off" then assert(not jit_is_on(), "V3_JIT_MODE=off but JIT is on")
  elseif m == "on" then assert(jit_is_on(), "V3_JIT_MODE=on but JIT is off") end
end
expect_jit_mode()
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
  return "luajit"
end
local exe = find_exe()
local function shq(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end
local tmp = os.tmpname()
local function run_child(envprefix, script_text)
  local jit_on = jit_is_on()
  local mode = jit_on and "on" or "off"
  local guard = jit_on and
    "assert(jit.status() == true, 'child JIT expected on')\n" or
    "assert(jit.status() == false, 'child JIT expected off')\n"
  script_text = guard .. script_text
  local wf = assert(io.open(tmp, "w"))
  wf:write(script_text)
  wf:close()
  local cmd = "V3_JIT_MODE=" .. mode .. " " .. (envprefix or "") ..
              shq(exe) .. (jit_on and "" or " -joff") .. " " ..
              shq(tmp) .. " 2>&1"
  local p = assert(io.popen(cmd, "r"))
  local out = p:read("*a")
  p:close()
  return out
end
local envout = run_child("LUAJIT_ASSERT_DUMP=1 ", nil or [[
local ok, e = pcall(function() assert(false, "fmt-msg") end)
io.write("RESULT:" .. tostring(ok) .. ":" .. tostring(e) .. "\n")
]])
assert(envout:find("===== LuaJIT assertion dump =====", 1, true),
  "env dump header missing: " .. envout)
assert(envout:find("===== end assertion dump =====", 1, true),
  "env dump footer missing")
assert(envout:find("message: .*fmt%-msg"), "env dump message missing")
assert(envout:find("location: "), "env dump location missing")
assert(envout:find("traceback:"), "env dump traceback missing")
assert(envout:find("frames:"), "env dump frames missing")
assert(envout:find("gc: state="), "env dump gc missing")
assert(envout:find("jit: compiled="), "env dump jit missing")
assert(envout:find("RESULT:false:"), "child result missing")
assert(envout:find("fmt%-msg$") or envout:find("fmt%-msg\n"), "result message missing")

local stdoutout = run_child("LUAJIT_ASSERT_DUMP=0 ", [[
debug.setassertdump({ stream = "stdout" })
local ok, e = pcall(function() assert(false, "stdout-msg") end)
io.write("RESULT:" .. tostring(ok) .. ":" .. tostring(e) .. "\n")
]])
assert(stdoutout:find("===== LuaJIT assertion dump =====", 1, true))
assert(stdoutout:find("===== end assertion dump =====", 1, true))
assert(stdoutout:find("stdout%-msg"), "stdout dump message missing")
assert(stdoutout:find("RESULT:false:"), "stdout child result missing")
os.remove(tmp)

print("instr_assertdump OK")
