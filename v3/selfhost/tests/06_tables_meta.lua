local t = {10, 20, 30, x = 1, ["y"] = 2}
print("table", #t, t[1], t[2], t[3], t.x, t.y, t.z)
local sum = 0
for i = 1, #t do sum = sum + t[i] end
print("arraysum", sum)
local ps = 0
local pn = 0
for k, v in pairs(t) do
  pn = pn + 1
  if type(k) == "number" and type(v) == "number" then ps = ps + v else end
end
print("pairs", pn, ps)
print("ipairs", select("#", ipairs(t)))
local k0, v0 = next({a = 5})
print("next", k0, v0)
print("raw", rawget(t, "x"), rawequal(t, t), rawequal(t, {}))
local idx = {y = 7}
local mt_idx = {__index = idx}
local ti = setmetatable({}, mt_idx)
print("index", ti.y, ti.nope)
local ti2 = setmetatable({}, { __index = function(tb, k) return "missing:" .. k end })
print("indexfn", ti2.foo)
local stored = {}
local ts = setmetatable({}, { __newindex = function(tb, k, v) stored[k] = v end })
ts.z = 9
print("newindex", ts.z, stored.z)
local th = {}
local ts2 = setmetatable({}, { __newindex = th })
ts2.q = 4
print("newindex-tbl", rawget(ts2, "q"), rawget(th, "q"))
local meta = {
  __add = function(a, b) return a.v + b.v end,
  __sub = function(a, b) return a.v - b.v end,
  __mul = function(a, b) return a.v * b.v end,
  __div = function(a, b) return a.v / b.v end,
  __mod = function(a, b) return a.v % b.v end,
  __pow = function(a, b) return a.v ^ b.v end,
  __unm = function(a) return { v = -a.v } end,
  __concat = function(a, b) return "cat" .. a.v .. tostring(b) end,
  __tostring = function(a) return "V(" .. a.v .. ")" end,
}
local va = setmetatable({ v = 10 }, meta)
local vb = setmetatable({ v = 3 }, meta)
print("meta-arith", va + vb, va - vb, va * vb, va / vb, va % vb, va ^ vb)
local vn = -va
print("meta-unm", vn.v, tostring(va), va .. "!")
local eqf = function(a, b) return a.v == b.v end
local meq = { __eq = eqf }
local e1 = setmetatable({ v = 5 }, meq)
local e2 = setmetatable({ v = 5 }, meq)
local e3 = setmetatable({ v = 6 }, meq)
local e4 = setmetatable({ v = 5 }, {})
print("meta-eq", e1 == e2, e1 == e3, e1 == e4)
local mlt = { __lt = function(a, b) return a.v < b.v end }
local l1 = setmetatable({ v = 2 }, mlt)
local l2 = setmetatable({ v = 5 }, mlt)
print("meta-lt", l1 < l2, l1 > l2, l1 <= l2, l1 >= l2)
local mle = { __le = function(a, b) return a.v <= b.v end }
local le1 = setmetatable({ v = 2 }, mle)
local le2 = setmetatable({ v = 2 }, mle)
print("meta-le", le1 <= le2, le2 >= le1)
local callable = setmetatable({ base = 4 }, {
  __call = function(self, x, y) return self.base + x + (y or 0) end
})
print("meta-call", callable(3), callable(3, 5))
print("meta-get", getmetatable(va) == meta)
local locked = setmetatable({}, { __metatable = "locked" })
print("meta-locked", getmetatable(locked), pcall(setmetatable, locked, {}))
