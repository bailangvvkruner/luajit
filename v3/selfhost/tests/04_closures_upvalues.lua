local function counter(start, step)
  local x = start
  return function(d)
    x = x + (d or step)
    return x
  end
end
local c1 = counter(0, 2)
local c2 = counter(100, 5)
print("counters", c1(), c1(), c1(10), c2(), c2(), c1())
local function pair()
  local v = 0
  local function get() return v end
  local function set(x) v = x; return v end
  return get, set
end
local get, set = pair()
print("shared", get(), set(7), get(), set(9), get())
local function outer()
  local a = 1
  local function middle()
    local b = 10
    return function(c)
      a = a + c
      b = b + c
      return a, b
    end
  end
  return middle
end
local mid = outer()
local f1, f2 = mid(), mid()
local x1, y1 = f1(2)
local x2, y2 = f2(3)
local x3, y3 = f1(4)
print("nested", x1, y1, x2, y2, x3, y3)
local fs = {}
for i = 1, 3 do
  fs[i] = function() return i end
end
print("loopcap", fs[1](), fs[2](), fs[3]())
local ws = {}
local k = 1
while k <= 3 do
  local kk = k * 10
  ws[k] = function() return kk end
  k = k + 1
end
print("whilecap", ws[1](), ws[2](), ws[3]())
local outerx = 5
local function modify()
  local outerx = 99
  return function() outerx = outerx + 1; return outerx end
end
local mf = modify()
print("shadow", outerx, mf(), mf(), outerx)
local function recur(n)
  if n <= 0 then return 0 end
  return n + recur(n - 1)
end
print("localrec", recur(6))
local function make_adders()
  local t = {}
  for i = 1, 3 do
    local base = i * 100
    t[i] = function(v) base = base + v; return base end
  end
  return t
end
local adders = make_adders()
print("captured-tbl", adders[1](1), adders[1](2), adders[2](3), adders[3](4))
