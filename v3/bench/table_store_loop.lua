-- LuaJIT v3 x64 benchmark workload: local table stores inside a numeric loop,
-- with an immediate read-back so the checksum depends on every stored value.
-- The table is allocated once before the loop; there is no per-iteration
-- allocation, helper call, or string operation. Deterministic and
-- self-contained. This isolates the table-store shape: the M2 sidecar
-- interpreter supports local TNEW/TSETV and executes it, while the closed
-- M5 XI JIT loop subset rejects stores inside the loop.
--
-- Driver use: v3/bench/driver.lua loads this module and calls M.fn(...).
-- Standalone: luajit v3/bench/table_store_loop.lua [n]

local M = {}
M.name = "table_store_loop"
M.purpose = "local table stores in numeric loop (store blocker; no per-iteration alloc)"
M.smoke_n = 1000
M.bench_n = 200000
local MOD = 1000000007

local function make_args(n)
  return { n }
end

local function fn(n)
  local t = {}
  local i = 1
  local acc = 0
  while i <= n do
    local v = (i * 7) % 101
    t[i] = v
    acc = acc + t[i]
    i = i + 1
  end
  return acc % 1000000007
end

local function expected(n)
  -- (i*7) mod 101 has period 101 over i=1..101:
  -- residues 1..100 plus zero at i=101, summing to 5050 per full cycle.
  local q = math.floor(n / 101)
  local r = n - q * 101
  local acc = q * 5050
  local i = 1
  while i <= r do
    acc = acc + (i * 7) % 101
    i = i + 1
  end
  return acc % MOD
end

M.make_args = make_args
M.fn = fn
M.expected = expected

if arg and arg[0] and arg[0]:match("table_store_loop%.lua$") then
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
