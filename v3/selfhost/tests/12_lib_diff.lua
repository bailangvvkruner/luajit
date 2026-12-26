-- Differential tests for SH-04/SH-07/SH-08:
-- table.remove/maxn/sort boundaries, string.format alignment, and guest
-- error/assert/pcall formatting without leaking host library paths.
local function has(s, needle)
  return string.find(s, needle, 1, true) ~= nil
end
local function tail(e)
  local s = tostring(e)
  local bp = string.find(s, "bad argument", 1, true)
  if bp ~= nil then
    local lp = string.find(s, "(", bp, true)
    if lp ~= nil then return "bad argument " .. string.sub(s, lp) end
  end
  local marks = { "invalid option", "bad argument", "invalid order",
                  "invalid value", "unfinished", "cmpboom", "boom",
                  "attempt to", "assertion failed" }
  for i = 1, #marks do
    local p = string.find(s, marks[i], 1, true)
    if p ~= nil then return string.sub(s, p) end
  end
  return s
end
local function dump(t)
  local o = {}
  for i = 1, #t do o[i] = tostring(t[i]) end
  return table.concat(o, ",")
end
local function cbytes(s)
  local o = {}
  for i = 1, #s do o[i] = tostring(string.byte(s, i)) end
  return table.concat(o, ",")
end

-- table.remove invalid indices must leave the table intact and return nil.
for _, pos in ipairs({ -2, -1, 0, 1, 2, 3, 4, 5 }) do
  local t = { 10, 20, 30 }
  local ok, r = pcall(table.remove, t, pos)
  print("remove", pos, ok, tostring(r), dump(t), #t)
end
do
  local t = {}
  print("remove-empty", table.remove(t), table.remove(t, 0),
        table.remove(t, 1), #t)
  local ok, e = pcall(table.remove, {}, "x")
  print("remove-type", ok, tail(e), has(tostring(e), "lib.lua"))
  local a = { 1, 2 }
  table.insert(a, 2, 9)
  table.insert(a, 4)
  local oki, ei = pcall(table.insert, a, "x", 1)
  print("insert", dump(a), #a, oki, tail(ei))
end

-- table.maxn: numeric keys only (string keys ignored), no integer floor,
-- negative/zero/empty/fractional/huge boundaries.
local mx = { ["10"] = true, [1.5] = true, [2] = true, [4.9] = true,
             [-3] = true, [0] = true }
print("maxn", table.maxn(mx), table.maxn({}), table.maxn({ [-5] = 1 }),
      table.maxn({ ["5"] = 1, [6] = 1 }), table.maxn({ [3] = 1, [3.9] = 1 }),
      table.maxn({ [1.5] = 1 }))
print("maxn-huge", table.maxn({ [-math.huge] = 1 }),
      table.maxn({ [math.huge] = 1 }))

-- table.sort: valid ordering, custom comparator, invalid comparator errors.
local function sort_res(t, comp)
  local ok, e = pcall(table.sort, t, comp)
  if not ok then return "ERR:" .. tail(e) end
  return dump(t)
end
print("sort-num", sort_res({ 3, 1, 2, 5, 4 }))
print("sort-str", sort_res({ "c", "a", "b" }))
print("sort-cmp", sort_res({ 1, 5, 2, 4, 3 }, function(a, b)
  return a > b
end))
print("sort-empty", sort_res({}))
print("sort-invalid", sort_res({ 1, 2, 3, 4, 5, 6, 7, 8 }, function(a, b)
  return a < b or b < a
end))
print("sort-cb-error", sort_res({ 3, 1, 2, 4 }, function(a, b)
  error("cmpboom")
end))
local okst, est = pcall(table.sort, { 1, 2 }, "notfn")
print("sort-type", okst, tail(est), has(tostring(est), "lib.lua"))

-- string.format: all required conversions, flags, width, precision,
-- negative values, large values, NaN/Inf/-0 and quoting.
local vals = { 0, -0.0, 1, -1, 255, 65, 3.14159, 1e20, 1e-7,
               0 / 0, math.huge, -math.huge }
local fmts = { "%d", "%i", "%u", "%o", "%x", "%X", "%c", "%e", "%E",
               "%f", "%g", "%G", "%5.2d", "%05d", "%+d", "% d", "%#x",
               "%#o", "%-5d|", "%5s", "%.2s", "%10.2f", "%5c", "%.0f",
               "%#.0f" }
for fi = 1, #fmts do
  local fmt = fmts[fi]
  local out = {}
  for vi = 1, #vals do
    local ok, r = pcall(string.format, fmt, vals[vi])
    out[vi] = ok and r or ("ERR:" .. tail(r))
  end
  print("fmt", fmt, table.concat(out, " ~ "))
end
do
  local strs = { "hello", "a\tb", 'q"\\x', "line\nend" }
  for i = 1, #strs do
    print("fmt-s", i, string.format("%s|%5s|%.2s|%q", strs[i], strs[i],
      strs[i], strs[i]))
    print("fmt-qbytes", i, cbytes(string.format("%q", strs[i])))
  end
  print("fmt-misc", string.format("%s|%c|%d|%x|%o|%e|%g|%G",
    "ok", 65, -3, -255, -255, 1.5, 1e20, 1e20))
  print("fmt-num", string.format("%d", 1e20), string.format("%u", -1),
        string.format("%x", -1))
end
-- format errors: unsupported/malformed options and bad/missing args.
local badfmts = { { "%z", 1 }, { "%d", "x" }, { "%d", true },
                  { "%d", nil }, { "%d" }, { "%" }, { "%5" }, { "%5." },
                  { "%c", "x" } }
for i = 1, #badfmts do
  local b = badfmts[i]
  local ok, e = pcall(string.format, b[1], b[2])
  print("fmt-bad", i, ok, tail(e), has(tostring(e), "lib.lua"))
end

-- Error/assert/pcall/xpcall core formatting and error objects.
local errs = {}
local function capture(tag, fn, marker)
  local ok, e = pcall(fn)
  local s = tostring(e)
  local p = string.find(s, "12_lib_diff.lua", 1, true)
  local loc = p ~= nil and string.sub(s, p) or s
  if marker ~= nil then loc = tostring(has(s, marker))
  elseif p ~= nil then loc = string.sub(s, p) end
  local haslib = has(s, "lib.lua")
  errs[#errs + 1] = tag .. ":" .. tostring(ok) .. ":" ..
    tostring(haslib) .. ":" .. tail(e)
  print("errfmt", tag, ok, haslib, loc)
end
capture("error-default", function() error("boom") end)
capture("error-level0", function() error("boom", 0) end)
capture("error-level2", function() error("boom", 2) end)
capture("assert-false", function() assert(false and true, "bad-assert") end)
capture("assert-plain", function() assert(false) end)
capture("runtime-index", function() local x; return x.y end, "attempt to index")
capture("runtime-call", function() local f = 3; return f() end, "attempt to call")
capture("format-error", function() return string.format("%z", 1) end)
local okx, hx = xpcall(function() error("H", 0) end,
  function(e) return "handled:" .. tostring(e) end)
print("xpcall-err", okx, hx)
local obj = {}
local oko, eo = pcall(function() error(obj, 0) end)
print("err-object", oko, type(eo), eo == obj)
print("errors-count", #errs)
