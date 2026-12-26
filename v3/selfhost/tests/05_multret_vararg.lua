local function three() return 1, 2, 3 end
local function none() end
local function pass() return three() end
local function extra() return 10, 20, 30, 40 end
local a, b, c = three()
print("assign3", a, b, c)
local x, y = three()
print("assign2", x, y)
local p, q, r, s = 1, three()
print("expand", p, q, r, s)
local u, v = three(), 9
print("trunc", u, v)
local w1, w2, w3 = (three())
print("paren", w1, w2, w3)
print("pass", pass())
print("none", none())
local function count(...)
  local n = select("#", ...)
  local t = {...}
  return n, t[1], t[2], t[3], t[n]
end
print("vararg", count())
print("vararg2", count(1, nil, 3, nil))
local function sum(...)
  local s = 0
  local n = select("#", ...)
  for i = 1, n do
    local v = select(i, ...)
    if v ~= nil then s = s + v end
  end
  return s
end
print("sum", sum(1, 2, 3), sum(), sum(1, nil, 5))
local function tailargs(a, ...)
  local t = {a, ...}
  return #t, t[1], t[2], t[3]
end
print("tailargs", tailargs("a", "b", "c", "d"))
local function callmulti(f, ...)
  return f(0, ...)
end
print("callmulti", callmulti(function(...) return select("#", ...), ... end, "x", "y", "z"))
local function retnone()
  local t = {1, 2, three()}
  return #t, t[1], t[2], t[3], t[4], t[5]
end
print("tblexpand", retnone())
