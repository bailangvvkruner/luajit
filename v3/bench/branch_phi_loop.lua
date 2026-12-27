-- LuaJIT v3 x64 benchmark workload: numeric loop with an acyclic branch
-- diamond and a merged scalar PHI. Deterministic and self-contained. The
-- branch condition is loop-invariant (mode=1 from make_args), so the M5 XI JIT
-- path can build a stable root loop trace while the verified IR still contains
-- the branch/merge PHI shape covered by M5. Official LuaJIT 2.1 is the
-- reference semantics.
--
-- Driver use: v3/bench/driver.lua loads this module and calls M.fn(...).
-- Standalone: luajit v3/bench/branch_phi_loop.lua [n]

local M = {}
M.name = "branch_phi_loop"
M.purpose = "numeric loop with branch diamond and merged scalar PHI (XI M5 eligible)"
M.smoke_n = 1000
M.bench_n = 1000000
local MOD = 1000000007

local function make_args(n)
  -- mode > 0 selects the first diamond arm; both arms are present statically.
  return { 1, n }
end

local function fn(mode, n)
  local i = 1
  local acc = 0
  while i <= n do
    local x
    if mode > 0 then
      x = i * 3 + 1
    else
      x = i * 2 - 1
    end
    acc = acc + x
    i = i + 1
  end
  return acc % 1000000007
end

local function expected(n)
  -- mode=1 arm: sum_{i=1..n} (3*i + 1) = 3*n*(n+1)/2 + n
  local sum_i = n * (n + 1) / 2
  return (3 * sum_i + n) % MOD
end

M.make_args = make_args
M.fn = fn
M.expected = expected

if arg and arg[0] and arg[0]:match("branch_phi_loop%.lua$") then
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
