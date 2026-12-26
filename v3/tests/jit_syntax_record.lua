-- New v3 syntax JIT recording: //, //=, numeric/bit compound assignment.
local u = require("jit.util")
local function eq(a, b, msg)
  if a ~= b then error((msg or "mismatch") .. ": " .. tostring(a) .. " ~= " .. tostring(b), 2) end
end
local function rep(x)
  if x ~= x then return "nan" end
  if x == math.huge then return "+inf" end
  if x == -math.huge then return "-inf" end
  local s = string.format("%.17g", x)
  if x == 0 then s = s .. (1/x < 0 and "(-0)" or "(+0)") end
  return s
end
do
  local f = assert(loadstring("return function(a,b) return a//b end"))()
  local g = assert(loadstring("return function() local x=1; x//=2; x+=3; x&=7; return x end"))()
  local h = assert(loadstring("local function h(...va) return va.n end; return h"))()
  local op = assert(loadstring("return function(a) return a & 1 end"))()
  eq(u.funcinfo(f).nojit, false, "idiv nojit")
  eq(u.funcinfo(g).nojit, false, "compound nojit")
  eq(u.funcinfo(h).nojit, true, "named vararg nojit")
  eq(u.funcinfo(op).nojit, false, "bitop nojit")
end
u.statsreset()
local function hot_idiv(n)
  local s = 0
  for i = 1, n do s = s + (i * 7) // 3 end
  return s
end
local function hot_comp(n)
  local s = 1
  for i = 1, n do
    local x = i
    x //= 3; x += 2; x *= 3; x %= 7
    x &= 15; x |= 8; x ~= 3; x <<= 1; x >>= 1; x ~>>= 1
    s = s + x
  end
  return s
end
local function hot_cat(n)
  local s = "x"
  for i = 1, n do s ..= "y" end
  return s
end
local r1, r2, rc = hot_idiv(20000), hot_comp(20000), hot_cat(500)
eq(#rc, 501, "concat length")
if jit.status() then
  eq(r1, 466683333, "idiv result")
  local st = u.stats()
  assert(st.started > 0 and st.compiled >= 2, "idiv/compound not compiled")
  assert(st.abort.NYIBC == nil or st.abort.NYIBC == 0, "unexpected NYIBC abort")
  assert(st.nyi_bytecode.IDIV == nil, "IDIV NYI")
  assert(st.nyi_bytecode.COMPOUND == nil, "COMPOUND NYI")
  print("OK jit_syntax_record", st.started, st.compiled, r1, r2)
else
  print("OK jit_syntax_record joff", r1, r2, #rc)
end
-- Floor-division edge values (NaN, +/-0, Inf, overflow) vs expected.
for _, pair in ipairs({{0,1},{-0.0,1},{1,0},{-1,0},{0/0,1},{math.huge,2},
                       {-math.huge,2},{1e308,1e-308},{2^52+1,1},{-7,2},{7,-2}}) do
  local r = hot_idiv(1) -- keep trace warm; direct calls below use interpreter path too
  local v = pair[1] // pair[2]
  if pair[1] ~= pair[1] or pair[2] == 0 or pair[1] == math.huge or pair[1] == -math.huge then
    assert(v ~= v or v == math.huge or v == -math.huge, "special idiv")
  else
    local want = rep(math.floor(pair[1] / pair[2]))
    eq(rep(v), want, "idiv edge " .. tostring(pair[1]) .. "/" .. tostring(pair[2]))
  end
end
-- Compound metamethod third argument true in a hot loop.
do
  local n, third = 0, nil
  local mt = {}
  for _, name in ipairs{"add","sub","mul","div","idiv","mod",
                        "band","bor","bxor","shl","shr","sar"} do
    mt["__" .. name] = function(a, b, c)
      assert(c == true and select("#", a, b, c) == 3, "third arg")
      n = n + 1; third = c; return a
    end
  end
  local a = setmetatable({}, mt)
  for _ = 1, 1000 do
    a = setmetatable({}, mt)
    a += 1; a -= 1; a *= 2; a /= 2; a //= 2; a %= 2
    a &= 3; a |= 4; a ~= 5; a <<= 1; a >>= 1; a ~>>= 1
  end
  eq(n, 12000, "compound mm count")
  eq(third, true, "compound mm third")
end
print("OK jit_syntax_record_mm")
