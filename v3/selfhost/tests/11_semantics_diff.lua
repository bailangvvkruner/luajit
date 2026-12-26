-- Runtime semantics differential tests for SH-01/02/03/05/06:
-- assignment evaluation order, vararg contexts, numeric-for boundaries,
-- comparison metamethod rules, and legal return/break block forms.
local log = {}
local function note(x)
  log[#log + 1] = tostring(x)
  return x
end
local function reset() log = {} end
local function show(tag)
  print(tag, table.concat(log, ","))
  reset()
end
local function err_tail(e)
  local s = tostring(e)
  local marks = { "attempt to", "'for' initial", "'for' limit", "'for' step",
                  "bad argument", "test error" }
  for i = 1, #marks do
    local p = string.find(s, marks[i], 1, true)
    if p ~= nil then return string.sub(s, p) end
  end
  return s
end

-- SH-01: LHS targets fixed left-to-right before RHS, stores right-to-left.
local a = { 10, 20, 30 }
local i = 1
local function f()
  note("f")
  return 99
end
a[i], i = f(), note("rhs")
show("assign-old-index")
print("assign-old-index-values", a[1], a[2], a[3], i)

reset()
local kk = 1
local arr = { 0, 0, 0 }
arr[kk], kk, arr[kk] = note("A"), note("B"), note("C")
show("assign-multi-order")
print("assign-multi-values", arr[1], arr[2], arr[3], kk)

reset()
local mt = {
  __newindex = function(t, k, v)
    note("ni:" .. tostring(k) .. "=" .. tostring(v))
    rawset(t, k, v)
  end,
}
local inner = setmetatable({}, mt)
local outer = { base = inner }
local j = 1
outer[note("base")][note("key")], j = note("r1"), note("r2")
show("assign-lhs-rhs-store")
print("assign-metatable", rawget(inner, "key"), j)

reset()
local x1 = setmetatable({}, mt)
local x2 = setmetatable({}, mt)
x1[1], x2[1] = note("one"), note("two")
show("assign-two-metatables")

reset()
local alt = {}
local t3 = setmetatable({}, {
  __newindex = function(t, k, v)
    note("ni3")
    rawset(alt, k, v)
  end,
})
t3[1], t3 = note("v"), alt
show("assign-fix-target-identity")
print("assign-fixed-target", t3 == alt, rawget(alt, 1))

reset()
local z = 0
z, z = note("z1"), note("z2")
show("assign-same-local")
print("assign-same-local-value", z)

reset()
gx = 0
gx, gx = note("g1"), note("g2")
show("assign-same-global")
print("assign-same-global-value", gx)

-- SH-02: legal vararg contexts (top-level, nested, method, anonymous).
print("vararg-top-allowed", select("#", ...) >= 0)
local function va_plain(...)
  return select("#", ...), ...
end
local function va_nested(a, ...)
  local function inner(...)
    return select("#", ...), ...
  end
  return a, inner(...)
end
local vobj = {}
function vobj:method(a, ...)
  return self == vobj, a, select("#", ...)
end
local va_anon = function(...) return select("#", ...) end
print("vararg-fns", va_plain(1, nil, 3))
print("vararg-nested", va_nested("a", "b", "c"))
print("vararg-method", vobj:method("x", 1, 2, 3))
print("vararg-anon", va_anon(), va_anon(1, 2))
local function va_pack(...)
  local t = { ... }
  return #t, select("#", ...), t[1], t[#t]
end
print("vararg-pack", va_pack("p", nil, "q"))

-- SH-03: numeric for step 0/negative/float/NaN/infinity/overflow.
local function for_trace(tag, s, e, st)
  local out = {}
  local ok, err = pcall(function()
    for x = s, e, st do
      out[#out + 1] = x
      if #out >= 4 then break end
    end
  end)
  print(tag, ok, ok and #out or err_tail(err),
        out[1], out[2], out[3], out[4])
end
for_trace("for-step0-enter", 1, 5, 0)
for_trace("for-step0-skip", 5, 1, 0)
for_trace("for-step0-equal", 3, 3, 0)
for_trace("for-negzero-skip", 1, 5, -0.0)
for_trace("for-negzero-enter", 5, 1, -0.0)
for_trace("for-negstep", 10, 1, -2)
for_trace("for-float-pos", 1.5, 3.5, 0.5)
for_trace("for-float-neg", 3.5, 1.5, -0.5)
for_trace("for-nan-step-skip", 1, 5, 0 / 0)
for_trace("for-nan-step-enter", 5, 1, 0 / 0)
for_trace("for-nan-limit", 1, 0 / 0, 1)
for_trace("for-nan-init", 0 / 0, 5, 1)
for_trace("for-inf-step", 1, 5, math.huge)
for_trace("for-neginf-step", 10, 1, -math.huge)
for_trace("for-inf-limit", 1, math.huge, math.huge)
for_trace("for-overflow", 1e308, math.huge, 1e308)
local ok_ferr, err_ferr = pcall(function()
  for q = "bad", 5 do end
end)
print("for-bad-init", ok_ferr, err_tail(err_ferr))
local ok_sco, err_sco = pcall(function()
  for q = "1", "3" do
    if q == 3 then return end
  end
end)
print("for-string-coerce", ok_sco, err_tail(err_sco))

-- SH-05: comparison metamethods require handlers on both operands and fallback.
local function cmp(tag, a, b)
  local ok1, r1 = pcall(function() return a < b end)
  local ok2, r2 = pcall(function() return a <= b end)
  local ok3, r3 = pcall(function() return a > b end)
  local ok4, r4 = pcall(function() return a >= b end)
  print(tag, ok1, ok1 and r1 or err_tail(r1),
        ok2, ok2 and r2 or err_tail(r2),
        ok3, ok3 and r3 or err_tail(r3),
        ok4, ok4 and r4 or err_tail(r4))
end
local mlt = { __lt = function(u, v) return u.v < v.v end }
local mle = { __le = function(u, v) return u.v <= v.v end }
local l1 = setmetatable({ v = 2 }, mlt)
local l2 = setmetatable({ v = 5 }, mlt)
cmp("cmp-lt-both", l1, l2)
cmp("cmp-lt-rev", l2, l1)
local e1 = setmetatable({ v = 2 }, mle)
local e2 = setmetatable({ v = 2 }, mle)
cmp("cmp-le-only", e1, e2)
local one = setmetatable({ v = 2 }, mlt)
local plain = { v = 5 }
cmp("cmp-one-lt", one, plain)
cmp("cmp-one-lt-rev", plain, one)
local onele = setmetatable({ v = 2 }, mle)
cmp("cmp-one-le", onele, plain)
local samefn_a = setmetatable({ v = 3 }, { __lt = mlt.__lt })
local samefn_b = setmetatable({ v = 4 }, { __lt = mlt.__lt })
cmp("cmp-samefn-diffmt", samefn_a, samefn_b)
local nilr = { __lt = function() return nil end }
local n1 = setmetatable({}, nilr)
local n2 = setmetatable({}, { __lt = nilr.__lt })
cmp("cmp-lt-nil-ret", n1, n2)
local truthy = { __lt = function() return 0 end }
local t1 = setmetatable({}, truthy)
local t2 = setmetatable({}, { __lt = truthy.__lt })
cmp("cmp-lt-truthy-ret", t1, t2)
local diff1 = setmetatable({}, { __lt = function() return true end })
local diff2 = setmetatable({}, { __lt = function() return true end })
cmp("cmp-diff-handlers", diff1, diff2)
cmp("cmp-mixed-num-str", 1, "x")
cmp("cmp-two-tables", {}, {})
cmp("cmp-two-nil", nil, nil)
cmp("cmp-bool", true, false)
local ok_loc, err_loc = pcall(function() return ({} < {}) end)
print("runtime-location-prefix",
      string.find(tostring(err_loc), ": attempt to compare", 1, true) ~= nil)

-- SH-06: valid block-ending forms (trailing statements are negative cases in
-- the host-side compiler harness and bootstrap negative checks).
local function early(x)
  if x then
    return "yes"
  else
    return "no"
  end
end
local function multi_semi()
  return 7;;
end
local function loop_end()
  local s = 0
  for q = 1, 5 do
    if q == 3 then break end
    s = s + q
  end
  return s
end
print("term-forms", early(true), early(false), multi_semi(), loop_end())
do
  local q = 0
  repeat
    q = q + 1
    if q == 2 then break end
  until q > 10
  print("term-repeat-break", q)
end
