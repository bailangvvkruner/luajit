-- LuaJIT v3 x64 benchmark workload: numeric loop calling a local Lua helper
-- (read through an upvalue). Deterministic and self-contained; no table
-- stores/allocations or string operations are present. This isolates the
-- helper-call shape: the M2 sidecar interpreter compiles the call and falls
-- back/deopts when the helper is not an XI wrapper, while the closed M5 XI JIT
-- loop subset rejects calls inside the loop.
--
-- Driver use: v3/bench/driver.lua loads this module and calls M.fn(...).
-- Standalone: luajit v3/bench/call_helper_loop.lua [n]

local M = {}
M.name = "call_helper_loop"
M.purpose = "local Lua helper call in numeric loop (call blocker)"
M.smoke_n = 1000
M.bench_n = 500000
local MOD = 1000000007

local function helper(x)
  return (x * 7 + 3) % 97
end

local function make_args(n)
  return { n }
end

local function fn(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007
end

local function expected(n)
  -- (i*13) mod 101 has period 101; helper((i*13) mod 101) is periodic too.
  local q = math.floor(n / 101)
  local r = n - q * 101
  local cycle = 0
  local i = 1
  while i <= 101 do
    cycle = cycle + helper((i * 13) % 101)
    i = i + 1
  end
  local acc = q * cycle
  i = 1
  while i <= r do
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % MOD
end

M.make_args = make_args
M.fn = fn
M.expected = expected

if arg and arg[0] and arg[0]:match("call_helper_loop%.lua$") then
  local n = tonumber(arg[1]) or M.smoke_n
  local args = make_args(n)
  local got = fn(args[1])
  local want = expected(n)
  if got == want then
    print(string.format("PASS %s n=%d checksum=%d", M.name, n, got))
  else
    print(string.format("FAIL %s n=%d got=%s want=%s",
                        M.name, n, tostring(got), tostring(want)))
    os.exit(1)
  end
end

return M
