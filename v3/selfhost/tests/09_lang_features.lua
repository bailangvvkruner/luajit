local obj = { n = 10 }
function obj:add(x)
  self.n = self.n + x
  return self.n
end
print("method", obj:add(5), obj:add(7), obj.n)
local a, b, c = 1, 2, 3
a, b, c = c, a, b
print("multiassign", a, b, c)
local gv = 0
local function bump()
  gv = gv + 1
  return gv
end
print("bump", bump(), bump(), bump())
print("logic2", false or nil, false and error("never", 0), true and "yes", "a" and "b" or "c")
local side = 0
local function touch(v) side = side + 1; return v end
local r = touch(false) and touch("no") or touch("yes")
print("shortcircuit", side, r)
local function classify(x)
  if x < 0 then return "neg"
  elseif x == 0 then return "zero"
  elseif x < 10 then return "small"
  else return "big" end
end
print("classify", classify(-1), classify(0), classify(3), classify(20))
local function repeater(n)
  local acc = 0
  repeat
    local cur = n
    n = n - 1
    acc = acc + cur
  until n <= 0
  return acc
end
print("repeater", repeater(0), repeater(1), repeater(5))
local t = {3, 1, 4, 1, 5, 9, 2, 6}
table.sort(t)
print("sort", table.concat(t, ","))
table.sort(t, function(x, y) return x > y end)
print("sortdesc", table.concat(t, ","))
table.insert(t, 100)
table.insert(t, 1, 50)
print("insert", table.concat(t, ","))
print("remove", table.remove(t), table.remove(t, 1), table.concat(t, ","))
print("math", math.floor(2.9), math.ceil(2.1), math.abs(-4), math.sqrt(9))
print("minmax", math.min(5, 2, 9, -1), math.max(5, 2, 9, -1), math.fmod(7, 3))
go_dat = "global-value"
print("global", go_dat, type(go_dat), tonumber("0x10"))
