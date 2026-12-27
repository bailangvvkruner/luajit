-- Independent verifier-owned semantic oracle for M0c seed guest programs.
-- Runs under stock host LuaJIT (with or without -joff).  Usage:
--   luajit [-joff] oracle_ref.lua <guest.lua> <n>
-- The guest chunk must return one function; the function is called with the
-- numeric argument n and all return values are printed with stock LuaJIT
-- print() formatting (tabs between values, one trailing newline; zero values
-- print an empty line), matching the standalone seed CLI scalar-output contract.
local guest_file = arg[1]
local n_text = arg[2]
if not guest_file or not n_text then
  io.stderr:write("oracle_ref: usage: oracle_ref.lua <guest.lua> <n>\n")
  os.exit(2)
end
local n = tonumber(n_text)
if n == nil then
  io.stderr:write("oracle_ref: invalid numeric argument\n")
  os.exit(2)
end
local chunk, load_err = loadfile(guest_file)
if not chunk then
  io.stderr:write("oracle_ref: cannot load guest: " .. tostring(load_err) .. "\n")
  os.exit(2)
end
local ok_chunk, guest = pcall(chunk)
if not ok_chunk then
  io.stderr:write("oracle_ref: guest chunk failed: " .. tostring(guest) .. "\n")
  os.exit(2)
end
if type(guest) ~= "function" then
  io.stderr:write("oracle_ref: guest chunk did not return a function\n")
  os.exit(2)
end
local function pack(...)
  return { n = select("#", ...), ... }
end
local r = pack(pcall(guest, n))
local ok_call = r[1]
if not ok_call then
  io.stderr:write("oracle_ref: guest call failed: " .. tostring(r[2]) .. "\n")
  os.exit(3)
end
local nres = r.n - 1
local vals = {}
for i = 1, nres do
  vals[i] = r[i + 1]
end
local unpack_fn = table.unpack or unpack
print(unpack_fn(vals, 1, nres))
