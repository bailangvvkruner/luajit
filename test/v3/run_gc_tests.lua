-- Run all GC tests in this directory.
local names = {
  "gc_api",
  "gc_limit",
  "gc_meminfo",
  "gc_large",
  "gc_options",
}
local dir = (arg and arg[0] and arg[0]:match("^(.*[/\\])")) or "./"
local passed, failed = 0, 0
for _, name in ipairs(names) do
  local ok, err = pcall(dofile, dir .. name .. ".lua")
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    print("FAIL " .. name .. ": " .. tostring(err))
  end
end
print(string.format("gc tests: %d passed, %d failed", passed, failed))
if failed ~= 0 then os.exit(1) end
