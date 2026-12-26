-- JIT recording for compound concatenation (..=) and dump/load fallback.
-- Deterministic default/-joff output; trace assertions apply when JIT is on.
local u = require("jit.util")
local function eq(a, b, msg)
  if a ~= b then
    error((msg or "mismatch") .. ": " .. tostring(a) .. " ~= " .. tostring(b), 2)
  end
end

local function cat_str(n)
  local s = "x"
  for i = 1, n do s ..= "y" end
  return s
end

local function cat_num(n)
  local s = ""
  for i = 1, n do s ..= i end
  return s
end

local function cat_mm(n)
  local calls = 0
  local R = setmetatable({}, {
    __concat = function(a, b, c)
      eq(c, true, "concat mm third arg")
      calls = calls + 1
      return 41
    end,
  })
  local x = 1
  for i = 1, n do x ..= R end
  return x, calls
end

-- Hot loops, default vs -joff parity; stats captured before mm loop.
u.statsreset()
local s1 = cat_str(500)
local s2 = cat_num(200)
local st = u.stats()
eq(#s1, 501, "string concat length")
eq(s1:sub(1, 4), "xyyy", "string concat prefix")
eq(#s2, 492, "numeric concat length")
eq(s2:sub(1, 6), "123456", "numeric concat prefix")
eq(s2:sub(-3), "200", "numeric concat suffix")
if jit.status() then
  eq(u.funcinfo(cat_str).nojit, false, "..= nojit flag")
  eq(u.funcinfo(cat_num).nojit, false, "..= nojit flag numeric")
  assert(st.started > 0 and st.compiled > 0, "..= trace not compiled")
  eq((st.nyi_bytecode.COMPOUND or 0), 0, "..= COMPOUND NYI")
  eq((st.abort.NYIBC or 0), 0, "..= NYIBC abort")
end
local mv, mc = cat_mm(300)
eq(mv, 41, "concat metamethod result")
eq(mc, 300, "concat metamethod count")

-- Dump/load preserves JIT-able cat bytecode and never serializes NOJIT.
local chunk = assert(loadstring([[return function(n)
  local s = "x"
  for i = 1, n do s ..= "y" end
  return s
end]]))
local cat_src = chunk()
local cat_loaded = assert(loadstring(string.dump(cat_src)))
eq(u.funcinfo(cat_loaded).nojit, false, "loaded ..= nojit flag")
u.statsreset()
local loaded_res = cat_loaded(500)
eq(#loaded_res, 501, "loaded ..= result")
local lst = u.stats()
if jit.status() then
  assert(lst.started > 0 and lst.compiled > 0, "loaded ..= trace not compiled")
  eq((lst.nyi_bytecode.COMPOUND or 0), 0, "loaded COMPOUND NYI")
  eq((lst.abort.NYIBC or 0), 0, "loaded NYIBC abort")
end

-- Non-string / non-concatenable values still fail like the interpreter.
local ok1, err1 = pcall(function() local x = 1; x ..= {} end)
assert(not ok1 and tostring(err1):match("concatenate"), "bad concat error")
local ok2, err2 = pcall(function() local x = {}; x ..= "s" end)
assert(not ok2 and tostring(err2):match("concatenate"), "bad concat error lhs")
local function bad_loop(n)
  local ok, err = true, nil
  local x = 1
  for i = 1, n do
    ok, err = pcall(function() local y = x; y ..= {} end)
    if ok then break end
  end
  return ok, tostring(err)
end
local bok, berr = bad_loop(100)
eq(bok, false, "bad concat hot")
assert(berr:match("concatenate"), "bad concat hot error")

print("OK jit_concat_compound", #s1, #s2, mv, mc, bok, #loaded_res)
