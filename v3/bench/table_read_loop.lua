-- LuaJIT v3 x64 benchmark workload: read-only raw numeric table loop.
-- Deterministic and self-contained. Intended to be statically eligible for
-- the XI-SSA M2 interpreter and the closed M4 read-only table-load XI JIT
-- path (TGETV with an outside-loop table base and numeric-key PHI).
--
-- Driver use: v3/bench/driver.lua loads this module and calls M.fn(...).
-- Standalone: luajit v3/bench/table_read_loop.lua [n]

local M = {}
M.name = "table_read_loop"
M.purpose = "read-only numeric table loads in loop (XI M2/M4 eligible)"
M.smoke_n = 1000
M.bench_n = 1000000
local MOD = 1000000007

local function make_args(n)
  local t = {}
  local i = 1
  while i <= n do
    t[i] = i * 2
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
  return (n * (n + 1)) % MOD
end

M.make_args = make_args
M.fn = fn
M.expected = expected

if arg and arg[0] and arg[0]:match("table_read_loop%.lua$") then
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
