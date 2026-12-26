-- Global+ microbenchmarks: math.abs, string.format, module calls.
-- Run under default (off) and --global-plus; compare checksums and timing.
-- Optional arg[1]: iteration count for abs/module/alt (default 10000000),
-- arg[2]: iteration count for string.format (default 5000000).

local script = arg[0] or "test/v3/global_plus_microbench.lua"
local dir = script:match("^(.*)[/\\]") or "."
local old_path = package.path
package.path = dir .. "/fixtures/?.lua;" .. old_path

local n_abs = tonumber(arg and arg[1]) or 10000000
local n_fmt = tonumber(arg and arg[2]) or 5000000
local n_mod = n_abs

local bench_abs, bench_fmt, bench_mod, bench_alt = assert(loadstring([[
  local m = require "gp_mod"

  local function bench_abs(n)
    local s = 0
    for i = 1, n do
      local x = (i % 17) - 8
      s = s + math.abs(x)
    end
    return s
  end

  local function bench_fmt(n)
    local t = 0
    for i = 1, n do
      t = t + #string.format("%d", i)
    end
    return t
  end

  local function bench_mod(n)
    local s = 0
    for i = 1, n do
      s = s + m:method(i) + m.add(i, 7)
    end
    return s
  end

  local function bench_alt(n)
    local s = 0
    for i = 1, n do
      local x = (i % 17) - 8
      if i % 2 == 0 then
        s = s + math.abs(x)
      else
        s = s + m:method(i)
      end
    end
    return s
  end

  return bench_abs, bench_fmt, bench_mod, bench_alt
]], "=gp_micro"))()

local function measure(fn, n)
  local best = 1e30
  local result = 0
  for _ = 1, 2 do
    local t0 = os.clock()
    result = fn(n)
    local elapsed = (os.clock() - t0) * 1000
    if elapsed < best then best = elapsed end
  end
  return result, best
end

local abs_s, abs_ms = measure(bench_abs, n_abs)
local fmt_s, fmt_ms = measure(bench_fmt, n_fmt)
local mod_s, mod_ms = measure(bench_mod, n_mod)
local alt_s, alt_ms = measure(bench_alt, n_mod)

assert(abs_s >= n_abs * 4, abs_s)
assert(fmt_s > n_fmt, fmt_s)
assert(mod_s == n_mod * n_mod + 131 * n_mod, mod_s)
assert(alt_s > 0, alt_s)

print(string.format(
  "abs n=%d checksum=%d ms=%.2f\nformat n=%d checksum=%d ms=%.2f\nmodule n=%d checksum=%d ms=%.2f\nalt n=%d checksum=%d ms=%.2f",
  n_abs, abs_s, abs_ms, n_fmt, fmt_s, fmt_ms, n_mod, mod_s, mod_ms,
  n_mod, alt_s, alt_ms))
