-- Verifier-owned stock LuaJIT semantic oracle for M0a guests.
-- Independent of implementation's guest_ref.lua.
-- Usage: luajit -joff oracle_ref.lua <guest.lua> <n>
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
local callok, result = pcall(guest, n)
if not callok then
  io.stderr:write("oracle_ref: guest error: " .. tostring(result) .. "\n")
  os.exit(3)
end
print(result)
