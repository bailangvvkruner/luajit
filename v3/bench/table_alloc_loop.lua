-- LuaJIT v3 x64 benchmark workload: per-iteration local table allocation,
-- with a two-element local table read back in the same iteration. No helper
-- call or string operation is present. Deterministic and self-contained. This
-- distinguishes per-iteration allocation from the store-to-existing-table
-- shape in table_store_loop; the M2 sidecar interpreter supports TNEW/TSET in
-- a loop, while the closed M5 XI JIT loop subset rejects allocation inside
-- the loop.
--
-- Driver use: v3/bench/driver.lua loads this module and calls M.fn(...).
-- Standalone: luajit v3/bench/table_alloc_loop.lua [n]

local M = {}
M.name = "table_alloc_loop"
M.purpose = "per-iteration local table allocation and reads (alloc blocker)"
M.smoke_n = 1000
M.bench_n = 200000
local MOD = 1000000007

local function make_args(n)
  return { n }
end

local function fn(n)
  local i = 1
  local acc = 0
  while i <= n do
    local t = { i, i * 2 }
    acc = acc + t[1] + t[2]
    i = i + 1
  end
  return acc % 1000000007
end

local function expected(n)
  -- t[1] + t[2] = i + 2*i = 3*i
  return (3 * (n * (n + 1) / 2)) % MOD
end

M.make_args = make_args
M.fn = fn
M.expected = expected

if arg and arg[0] and arg[0]:match("table_alloc_loop%.lua$") then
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
