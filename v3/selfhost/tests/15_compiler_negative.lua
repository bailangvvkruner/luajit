-- Host-side compiler parser negative/regression tests (SH-02/SH-06).
-- Compares compiler.lua diagnostics against host LuaJIT loadstring and
-- verifies valid trailing-semicolon/loop forms execute identically.
local function script_base()
  local a0 = arg and arg[0] or "tests/15_compiler_negative.lua"
  local last = nil
  for i = 1, #a0 do
    if string.sub(a0, i, i) == "/" then last = i end
  end
  if not last then return "." end
  if last == 1 then return "/" end
  return string.sub(a0, 1, last - 1)
end
local base = script_base() .. "/.."
local function load_module(name)
  local fn, err = loadfile(base .. "/" .. name .. ".lua")
  if not fn then error("cannot load " .. name .. ": " .. tostring(err)) end
  return fn()
end
local ops = load_module("opcodes")
local ir = load_module("ir")
local comp = load_module("compiler")
local vmmod = load_module("vm")
local libmod = load_module("lib")
local O = ops.O
local vm = vmmod.new(libmod, ops)

local pass_count = 0
local function norm_err(e)
  return (string.gsub(tostring(e), " %(to close '[^']*' at line %d+%)", ""))
end
local invalid = {
  "local function f() return ... end",
  "local function f()\n  return\n    ...\nend",
  "local t = {}\nfunction t:m()\n  return ...\nend",
  "local function f(a, ...)\n  local g = function()\n    return ...\n  end\nend",
  "local f = function()\n  local x = ...\nend",
  "return ...", -- top-level chunk is vararg: valid, checked separately
  "return 1 print(2)",
  "return 1; print(2)",
  "do return 1 print(2) end",
  "while true do\n  return 1\n  print(2)\nend",
  "function f()\n  return 1\n  print(2)\nend",
  "while true do break print(1) end",
  "do break print(2) end",
  "break",
  "if true then break end",
  "local function f()\n  break\nend",
  "return 1;;", -- valid
  -- v3 syntax: ^= is rejected, compounds require adjacent '=', named vararg
  -- bindings are const and cannot be assigned or redeclared.
  "x ^= 1",
  "x + = 1",
  "local function f(...va) va = 1 end",
  "local function f(...va) va += 1 end",
  "local function f(...va) local va = 1 end",
  "local function f(...va) return function() va = 1 end end",
  "local function f(...va, x) end",
  "local function f(...va, ...vb) end",
  "local function f(...1) end",
  "local function f(...end) end",
}
for i = 1, #invalid do
  local src = invalid[i]
  local host_fn, host_err = loadstring(src, "@chunk.lua")
  local ok, proto = pcall(function() return comp.compile(src, "chunk.lua", O) end)
  if src == "return ..." or src == "return 1;;" then
    if host_fn == nil then error("host rejected valid: " .. src) end
    if not ok then error("compiler rejected valid: " .. src .. ": " .. tostring(proto)) end
    local vok, verr = ir.verify(proto, ops)
    if not vok then error("compiler IR invalid for " .. src .. ": " .. tostring(verr)) end
    print("PASS valid", src)
  else
    if host_fn ~= nil then error("host unexpectedly accepted: " .. src) end
    if ok then error("compiler accepted invalid: " .. src) end
    if norm_err(proto) ~= norm_err(host_err) then
      error("diagnostic mismatch for [" .. src .. "]\n host: " ..
            tostring(host_err) .. "\n ours: " .. tostring(proto))
    end
    print("PASS invalid", src, proto)
  end
  pass_count = pass_count + 1
end

-- Valid forms: trailing semicolons, loop break, return in every branch.
local valid = {
  "return 1;;",
  "do return 1; end",
  "while true do break end return 2",
  "local x = 0; for i = 1, 5 do if i == 3 then break end x = x + i end; return x",
  "local function f(x) if x then return 1;; else return 2 end end return f(true)",
  "local x = 7; x //= 2; x &= 3; x |= 8; x ~= 1; return x",
  "local f = |a, ...va| -> a + va.n + (va[1] or 0); return f(10, 20, nil)",
}
for i = 1, #valid do
  local src = valid[i]
  local host_fn, host_err = loadstring(src, "@chunk.lua")
  if host_fn == nil then error("host rejected valid: " .. src .. ": " .. tostring(host_err)) end
  local ok, proto = pcall(function() return comp.compile(src, "chunk.lua", O) end)
  if not ok then error("compiler rejected valid: " .. src .. ": " .. tostring(proto)) end
  local vok, verr = ir.verify(proto, ops)
  if not vok then error("compiler IR invalid for " .. src .. ": " .. tostring(verr)) end
  local host_res = { host_fn() }
  local guest_res = vm:call_proto(proto, { n = 0 })
  if host_res[1] ~= guest_res[1] then
    error("valid result mismatch for " .. src .. ": host=" ..
          tostring(host_res[1]) .. " guest=" .. tostring(guest_res[1]))
  end
  print("PASS valid-run", src, host_res[1])
  pass_count = pass_count + 1
end

-- SH-07 minimal runtime location metadata: VM errors carry chunk:line prefix.
local loc_cases = {
  {
    "index",
    "local function f()\n  local t = nil\n  return t.x\nend\nreturn pcall(f)\n",
    3, "attempt to index",
  },
  {
    "arith",
    "local function f()\n  return 1 + {}\nend\nreturn pcall(f)\n",
    2, "attempt to perform arithmetic",
  },
  {
    "compare",
    "local function f()\n  return {} < {}\nend\nreturn pcall(f)\n",
    2, "attempt to compare",
  },
  {
    "for-init",
    "local function f()\n  for i = 'x', 3 do end\nend\nreturn pcall(f)\n",
    2, "'for' initial value",
  },
}
for i = 1, #loc_cases do
  local name = loc_cases[i][1]
  local src = loc_cases[i][2]
  local line = loc_cases[i][3]
  local verb = loc_cases[i][4]
  local host_fn, host_err = loadstring(src, "@loc.lua")
  if host_fn == nil then error("host rejected location case: " .. tostring(host_err)) end
  local hres = { host_fn() }
  local hmsg = tostring(hres[2])
  local prefix = "loc.lua:" .. tostring(line) .. ": " .. verb
  if string.find(hmsg, prefix, 1, true) == nil then
    error("host location mismatch for " .. name .. ": " .. hmsg)
  end
  local proto = comp.compile(src, "loc.lua", O)
  local vok, verr = ir.verify(proto, ops)
  if not vok then error("location IR invalid: " .. tostring(verr)) end
  local gres = vm:call_proto(proto, { n = 0 })
  local gmsg = tostring(gres[2])
  if gres[1] ~= false or string.find(gmsg, prefix, 1, true) == nil then
    error("guest location mismatch for " .. name .. ": " .. tostring(gres[1]) ..
          " " .. gmsg)
  end
  print("PASS runtime-location", name, gmsg)
  pass_count = pass_count + 1
end

print("ALL COMPILER NEGATIVE TESTS PASSED", pass_count)
