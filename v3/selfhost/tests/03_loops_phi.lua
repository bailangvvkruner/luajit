local s = 0
local i = 1
while i <= 10 do
  s = s + i
  i = i + 1
end
print("while", s)
local n = 0
repeat n = n + 1 until n >= 5
print("repeat", n)
local r = 0
repeat
  local x = r
  r = r + 2
until x >= 8
print("repeat2", r)
local fsum = 0
for i = 1, 10 do fsum = fsum + i end
print("for", fsum)
local ds = ""
for i = 10, 1, -2 do ds = ds .. i .. "," end
print("forneg", ds)
local bs = 0
for i = 1, 100 do
  if i == 7 then break end
  bs = bs + i
end
print("break", bs)
local nested = 0
for a = 1, 4 do
  for b = 1, 4 do
    if b == 3 then break end
    nested = nested + a * b
  end
end
print("nested", nested)
local wb = 0
local j = 0
while true do
  j = j + 1
  if j % 2 == 0 then
    wb = wb + j
  elseif j > 10 then
    break
  end
end
print("whilebreak", wb, j)
-- Parallel-copy / loop-carried PHI swap cycle.
local pa, pb = 1, 2
for k = 1, 7 do
  pa, pb = pb, pa + pb
end
print("phi-swap", pa, pb)
-- Branch merges and short-circuit expressions (if/and/or).
local function pick(a, b, c)
  local x
  if a then
    x = b and c or 42
  else
    x = b or 7
  end
  return x
end
print("pick", pick(true, 1, 9), pick(true, false, 9), pick(false, nil, 9), pick(false, 3, 9))
