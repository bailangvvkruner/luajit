-- LuaJIT v3 x64 benchmark workload: general Lua loop with local table
-- allocation/writes, a Lua helper call, and string concatenation. Deterministic
-- and self-contained. This shape is intentionally outside the closed XI M2/M4
-- sidecar subset: the XI paths should report an honest SKIP/rejection while
-- default JIT and -joff run the exact same Lua semantics with trace/fallback
-- statistics.
--
-- Driver use: v3/bench/driver.lua loads this module and calls M.fn(...).
-- Standalone: luajit v3/bench/mixed_workload.lua [n]

local M = {}
M.name = "mixed_workload"
M.purpose = "table writes + call + concat (general path; XI expected reject)"
M.smoke_n = 200
M.bench_n = 100000
local MOD = 1000000007

local function helper(x)
  return (x * 7 + 3) % 97
end

local function make_args(n)
  return { n }
end

local function fn(n)
  local t = {}
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = (i * 13) % 101
    local tag = "v" .. i
    acc = acc + helper(t[i]) + #tag
    i = i + 1
  end
  return acc % 1000000007
end

local function ndigits(i)
  local d = 0
  repeat
    d = d + 1
    i = math.floor(i / 10)
  until i == 0
  return d
end

local function expected(n)
  local q = math.floor(n / 101)
  local r = n - q * 101
  local cycle, i = 0, 1
  while i <= 101 do
    cycle = cycle + helper((i * 13) % 101)
    i = i + 1
  end
  local acc = cycle * q
  i = 1
  while i <= r do
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  local digits = 0
  local d = 1
  local base = 1
  while base <= n do
    local next_base = base * 10
    local hi = n
    if hi >= next_base then hi = next_base - 1 end
    digits = digits + (hi - base + 1) * d
    d = d + 1
    base = next_base
  end
  acc = acc + n + digits  -- "#tag" = 1 ("v") + decimal digits of i
  return acc % MOD
end

M.make_args = make_args
M.fn = fn
M.expected = expected

if arg and arg[0] and arg[0]:match("mixed_workload%.lua$") then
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
