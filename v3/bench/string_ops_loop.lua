-- LuaJIT v3 x64 benchmark workload: string concatenation and length in a
-- bounded numeric loop. Each iteration builds a short temporary string
-- ("k" .. i .. "!") and adds its length to an integer accumulator; no
-- unbounded string growth, helper call, or table store is present.
-- Deterministic and self-contained. The M2 lowerer rejects the CAT/LEN
-- bytecode ops as unsupported_bytecode_opcode; official LuaJIT 2.1 is the
-- reference semantics.
--
-- Driver use: v3/bench/driver.lua loads this module and calls M.fn(...).
-- Standalone: luajit v3/bench/string_ops_loop.lua [n]

local M = {}
M.name = "string_ops_loop"
M.purpose = "string concat + length in numeric loop (string/CAT/LEN blocker)"
M.smoke_n = 1000
M.bench_n = 100000
local MOD = 1000000007

local function make_args(n)
  return { n }
end

local function fn(n)
  local i = 1
  local acc = 0
  while i <= n do
    local tag = "k" .. i .. "!"
    acc = acc + #tag
    i = i + 1
  end
  return acc % 1000000007
end

-- Number of decimal digits in positive i.
local function ndigits(i)
  local d = 0
  repeat
    d = d + 1
    i = math.floor(i / 10)
  until i == 0
  return d
end

local function expected(n)
  -- tag length = 1 ("k") + digits(i) + 1 ("!") = 2 + digits(i)
  local acc = 2 * n
  local d = 1
  local base = 1
  while base <= n do
    local next_base = base * 10
    local hi = n
    if hi >= next_base then hi = next_base - 1 end
    acc = acc + (hi - base + 1) * d
    d = d + 1
    base = next_base
  end
  return acc % MOD
end

M.make_args = make_args
M.fn = fn
M.expected = expected

if arg and arg[0] and arg[0]:match("string_ops_loop%.lua$") then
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
