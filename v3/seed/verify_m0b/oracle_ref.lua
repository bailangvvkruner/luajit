-- Verifier-owned stock LuaJIT semantic oracle for M0b guest programs.
-- Independent of implementation guest_ref/tests and expected constants.
-- Usage: luajit [-joff] oracle_ref.lua <guest.lua> <n>
-- Loads guest chunk, obtains returned function, calls guest(n), and prints
-- all returned values with stock Lua print formatting (tabs between scalar
-- results, one trailing newline; zero returns print an empty line), matching
-- the documented M0b standalone CLI scalar-print contract.
local guest_path = arg[1]
local n_arg = arg[2]
if guest_path == nil or n_arg == nil then
  io.stderr:write("oracle_ref: usage: oracle_ref.lua <guest.lua> <n>\n")
  os.exit(2)
end
local n = tonumber(n_arg)
if n == nil then
  io.stderr:write("oracle_ref: invalid number\n")
  os.exit(2)
end
local chunk, err = loadfile(guest_path)
if not chunk then
  io.stderr:write("oracle_ref: load error: " .. tostring(err) .. "\n")
  os.exit(2)
end
local ok, guest = pcall(chunk)
if not ok then
  io.stderr:write("oracle_ref: chunk error: " .. tostring(guest) .. "\n")
  os.exit(2)
end
if type(guest) ~= "function" then
  io.stderr:write("oracle_ref: guest chunk did not return a function\n")
  os.exit(2)
end
-- Capture all return values without relying on table.pack (Lua 5.1).
local function run(...)
  local nres = select("#", ...)
  local out = {}
  for i = 1, nres do
    out[i] = select(i, ...)
  end
  return out, nres
end
local callres = { pcall(function() return run(guest(n)) end) }
if not callres[1] then
  io.stderr:write("oracle_ref: guest error: " .. tostring(callres[2]) .. "\n")
  os.exit(3)
end
local vals = callres[2]
local nres = callres[3]
-- stock print() formats all results exactly like guest_ref.lua / CLI contract
print(unpack(vals, 1, nres))
