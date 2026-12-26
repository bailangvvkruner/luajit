-- table.remove fast-function recording and Lua 5.1/LuaJIT semantics.
-- Deterministic default/-joff output; trace assertions apply when JIT is on.
local u = require("jit.util")
local function eq(a, b, msg)
  if a ~= b then
    error((msg or "mismatch") .. ": " .. tostring(a) .. " ~= " .. tostring(b), 2)
  end
end
local function pack(...) return {n = select("#", ...), ...} end
local function render(r)
  local p = {}
  for i = 1, r.n do p[i] = tostring(r[i]) end
  return r.n .. ":" .. table.concat(p, "|")
end
local function call_remove(t, ...)
  local r = pack(pcall(table.remove, t, ...))
  local state = {}
  for i = 1, 8 do state[i] = tostring(rawget(t, i)) end
  state[#state+1] = "#" .. tostring(#t)
  state[#state+1] = "10=" .. tostring(rawget(t, 10))
  return render(r) .. " / " .. table.concat(state, ",")
end

local results = {}
local function case(name, t, ...)
  results[#results+1] = name .. "=" .. call_remove(t, ...)
end
local function errcase(name, t, ...)
  local ok, err = pcall(table.remove, t, ...)
  assert(not ok and tostring(err):match("argument"), name .. " " .. tostring(err))
  results[#results+1] = name .. "=err"
end

-- 2-arg positions: 1, len, len+1, out of range, nil and coercion.
case("p1", {10, 20, 30}, 1)
case("plen", {10, 20, 30}, 3)
case("plen1", {10, 20, 30}, 4)
case("p0", {10, 20, 30}, 0)
case("pneg", {10, 20, 30}, -1)
case("pstr", {10, 20, 30}, "2")
case("pfrac", {10, 20, 30}, 1.9)
case("pnan", {10, 20, 30}, 0/0)
case("pinf", {10, 20, 30}, math.huge)
case("pnil", {10, 20, 30}, nil)
-- 1-arg positions and empty tables.
case("last", {10, 20, 30})
case("last1", {10})
case("empty1", {})
case("empty2", {}, 1)
-- Sparse tables (holes and hash entries stay untouched outside removed range).
local sp = {[1] = 1, [3] = 3, [10] = 10}
case("sparse_last", sp)
local sp2 = {[1] = 1, [3] = 3, [10] = 10}
case("sparse_p1", sp2, 1)
local sp3 = {[1] = 1, [3] = 3, [10] = 10}
case("sparse_oob", sp3, 2)
-- Metamethods are ignored for raw table.remove operations.
local mtlog = 0
local mt = setmetatable({10, 20, 30}, {
  __index = function() mtlog = mtlog + 1; return 99 end,
  __newindex = function() mtlog = mtlog + 1 end,
  __len = function() mtlog = mtlog + 1; return 99 end,
})
case("mt_p1", mt, 1)
eq(mtlog, 0, "metamethods must not run")
-- Errors for wrong table/position types and malformed numeric strings.
errcase("err_tab", 42)
errcase("err_pos", {10, 20, 30}, true)
errcase("err_str", {10, 20, 30}, "not-a-number")
-- Return count: successful and out-of-range paths.
eq(select("#", table.remove({10, 20}, 1)), 1, "valid remove return count")
eq(select("#", table.remove({10, 20}, 9)), 0, "oob remove return count")
eq(select("#", table.remove({})), 0, "empty remove return count")

-- Hot loops using both 2-arg and 1-arg forms, with trace/fallback assertions.
local function hot_remove2(n)
  local t = {1, 2, 3}
  local sum = 0
  for i = 1, n do
    t[#t+1] = i
    t[#t+1] = i + 1
    sum = sum + table.remove(t, 1) + table.remove(t, 1)
  end
  return sum, #t
end
local function hot_remove1(n)
  local t = {}
  local sum = 0
  for i = 1, n do
    t[#t+1] = i
    sum = sum + table.remove(t)
  end
  return sum
end
u.statsreset()
local r21, r22 = hot_remove2(400)
local r1 = hot_remove1(400)
local st = u.stats()
if jit.status() then
  assert(st.started > 0 and st.compiled > 0, "table.remove trace not compiled")
  eq((st.fallback_ff.table_remove or 0), 0, "unexpected table.remove fallback")
  eq((st.abort.NYIBC or 0), 0, "unexpected NYIBC abort")
end

-- Sparse hot loop: correctness must hold across trace exits/deopts.
local function sparse_loop(n)
  local t = {[10] = 1000}
  local sum = 0
  for i = 1, n do
    rawset(t, 1, i)
    rawset(t, 2, i + 1)
    local v = table.remove(t, 1)
    sum = sum + (v or 0) + (rawget(t, 10) or 0)
  end
  return sum, rawget(t, 10), #t
end
local spsum, sp10, splen = sparse_loop(300)
eq(sp10, 1000, "sparse retained hash entry")

-- NaN position must fall back to the interpreter and stay a no-op.
local function hot_nan(n)
  local t = {1, 2, 3}
  local sum = 0
  for i = 1, n do
    sum = sum + (table.remove(t, 0/0) or 0)
  end
  return sum, #t, t[1], t[2], t[3]
end
u.statsreset()
local nsum, nlen, nt1, nt2, nt3 = hot_nan(300)
eq(nsum, 0, "NaN remove result")
eq(nlen, 3, "NaN remove length")
eq(nt1, 1, "NaN remove keeps t1")
eq(nt2, 2, "NaN remove keeps t2")
eq(nt3, 3, "NaN remove keeps t3")
local nst = u.stats()
if jit.status() then
  assert((nst.fallback_ff.table_remove or 0) > 0, "NaN remove fallback")
end

print("OK jit_table_remove", #results, r21, r22, r1, spsum, splen,
      nsum, nlen, results[1], results[8], results[12], results[18])
