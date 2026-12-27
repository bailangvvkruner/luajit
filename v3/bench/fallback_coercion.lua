-- LuaJIT v3 x64 benchmark workload: read-only table loads with string values
-- consumed by numeric arithmetic. Deterministic and self-contained.
-- Intended to exercise safe fallback/guard behavior: the XI M2 interpreter
-- sees non-number loaded values mid-run and falls back to the original
-- function, while the M4 XI JIT trace builder cleanly aborts on the nonnumeric
-- load type and leaves the original bytecode as exact oracle. Official
-- LuaJIT 2.1 arithmetic string coercion is the reference semantics.
--
-- Driver use: v3/bench/driver.lua loads this module and calls M.fn(...).
-- Standalone: luajit v3/bench/fallback_coercion.lua [n]

local M = {}
M.name = "fallback_coercion"
M.purpose = "nonnumeric table loads + arithmetic coercion fallback/deopt"
M.smoke_n = 1000
M.bench_n = 500000
local MOD = 1000000007

local function make_args(n)
  local t = {}
  local i = 1
  while i <= n do
    t[i] = string.format("%d", i)
    i = i + 1
  end
  return { t, n }
end

local function fn(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + t[i]
    i = i + 1
  end
  return acc % 1000000007
end

local function expected(n)
  return (n * (n + 1) / 2) % MOD
end

M.make_args = make_args
M.fn = fn
M.expected = expected

if arg and arg[0] and arg[0]:match("fallback_coercion%.lua$") then
  local n = tonumber(arg[1]) or M.smoke_n
  local args = make_args(n)
  local got = fn(args[1], args[2])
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
