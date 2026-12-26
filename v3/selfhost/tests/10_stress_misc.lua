local function sum_to(n)
  local s = 0
  for i = 1, n do
    s = s + i
  end
  return s
end
print("sums", sum_to(0), sum_to(10), sum_to(100))
local function arr_ops(n)
  local a = {}
  for i = 1, n do a[i] = (i * 7) % 13 end
  local total = 0
  for i = 1, #a do
    if a[i] == 0 then total = total + 100 elseif a[i] > 5 then total = total + a[i] * 2 else total = total + a[i] end
  end
  return #a, total
end
print("arr", arr_ops(1), arr_ops(10), arr_ops(50))
-- Pcall/error inside loops with closures capturing loop locals.
local errs = {}
for i = 1, 6 do
  local ok = pcall(function()
    if i % 2 == 0 then error("even:" .. tostring(i), 0) end
    return i
  end)
  errs[i] = ok
end
local es = ""
for i = 1, 6 do es = es .. tostring(errs[i]) .. "," end
print("loop-pcall", es)
local fs = {}
for i = 1, 5 do
  fs[i] = function(x) return i * 10 + x end
end
local fsum = 0
for i = 1, 5 do fsum = fsum + fs[i](i) end
print("loop-closures", fsum)
-- vararg + table + globals mixed
local function packargs(...)
  local t = { ... }
  return #t, table.concat(t, "-")
end
print("pack", packargs("a", "b", "c"))
local function apply_n(f, n, ...)
  local out = {}
  for i = 1, n do out[i] = f(i, ...) end
  return table.concat(out, ",")
end
print("apply", apply_n(function(i, mul) return i * mul end, 4, 3))
