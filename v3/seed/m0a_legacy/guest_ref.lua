-- v3/seed/guest_ref.lua
-- Stock LuaJIT reference runner for the M0a seed differential checks.
-- Usage: luajit -joff v3/seed/guest_ref.lua <guest.lua> <n>
local guest_path = arg[1]
local arg_n = arg[2]
if guest_path == nil or arg_n == nil then
  io.stderr:write("usage: guest_ref.lua <guest.lua> <n>\n")
  os.exit(2)
end
local n = tonumber(arg_n)
if n == nil then
  io.stderr:write("guest_ref.lua: invalid number\n")
  os.exit(2)
end
local chunk, err = loadfile(guest_path)
if not chunk then
  io.stderr:write("guest_ref.lua: " .. tostring(err) .. "\n")
  os.exit(2)
end
local guest = chunk()
if type(guest) ~= "function" then
  io.stderr:write("guest_ref.lua: guest chunk did not return a function\n")
  os.exit(2)
end
print(guest(n))
