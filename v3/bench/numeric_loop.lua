-- LuaJIT v3 x64 benchmark workload: pure numeric while-loop.
-- Deterministic and self-contained. Intended to be statically eligible for
-- the XI-SSA M2 interpreter and the closed M4 numeric-loop XI JIT path, and
-- usable by official LuaJIT 2.1 as a baseline workload.
--
-- Driver use: v3/bench/driver.lua loads this module and calls M.fn(...).
-- Standalone: luajit v3/bench/numeric_loop.lua [n]

local M = {}
M.name = "numeric_loop"
M.purpose = "numeric loop-carried PHIs/arithmetic (XI M2/M4 eligible)"
M.smoke_n = 1000
M.bench_n = 5000000
local MOD = 1000000007

local function make_args(n)
  return { n }
end

local function fn(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + i * 3 - (i % 7)
    i = i + 1
  end
  return acc % 1000000007
end

local function expected(n)
  local q = math.floor(n / 7)
  local r = n - q * 7
  local sum_i = n * (n + 1) / 2
  local sum_mod = q * 21 + r * (r + 1) / 2
  local v = 3 * sum_i - sum_mod
  return v % MOD
end

M.make_args = make_args
M.fn = fn
M.expected = expected

if arg and arg[0] and arg[0]:match("numeric_loop%.lua$") then
  local n = tonumber(arg[1]) or M.smoke_n
  local got = fn(n)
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
