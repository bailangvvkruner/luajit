-- One addition per bytecode, with no line breaks for the parser to rely on.
local util = require("jit.util")
local function pad(n) return string.rep("x=x+1 ", n) end
local function compile(body)
  return assert(loadstring("return function(c,...) local x=0 " .. body ..
                           " end", "@island.lua"))()
end
local function check(f, test)
  test(f)
  test(assert(loadstring(string.dump(f))))
  test(assert(loadstring(string.dump(f, true))))
end
local function length(f) return util.funcinfo(f).bytecodes end
local function opcode(f, pc) return util.funcbc(f, pc) % 256 end
local function marked(f)
  return bit.band(string.dump(f, true):byte(5), 0x20) ~= 0
end

-- The largest positive J must stay a direct branch.
local function branch(n)
  return compile("if c then " .. pad(n) .. "end return x")
end
local short, wide = branch(32767), branch(32768)
assert(not marked(short) and marked(wide))
assert(length(wide) == length(short) + 3)
assert(short(false) == 0 and short(true) == 32767)
check(wide, function(f) assert(f(false) == 0 and f(true) == 32768) end)

-- At 32767 additions FORI overflows first. Its relay makes FORL overflow too.
for _, n in ipairs({32767, 50000, 131072}) do
  local f = compile("for i=1,c do " .. pad(n) .. "end return x")
  if n == 50000 then
    local small = compile("for i=1,c do x=x+1 end return x")
    assert(length(f) == length(small) + n - 1 + 3)
  end
  check(f, function(g)
    assert(g(0) == 0 and g(1) == n and g(3) == 3*n)
  end)
end

local large = pad(50000)
local factory = compile("return function(b) local x=0 if b then " ..
                        large .. "end return x end")
assert(marked(factory))
check(factory, function(f) assert(f()(true) == 50000) end)

for _, loop in ipairs({
  "while x<100000 do " .. large .. "end",
  "repeat " .. large .. "until x>=100000",
  "for i=3,1,-1 do if i==2 then continue end " .. large .. "end",
  "for k,v in ipairs({1,2}) do " .. large .. "end",
  "for k,v in pairs({a=1,b=2}) do " .. large .. "end",
  "local pairs=ipairs for k,v in pairs({1,2}) do " .. large .. "end",
}) do
  check(compile(loop .. " return x"), function(f) assert(f() == 100000) end)
end

-- Closing a captured local on a long goto, then reusing its slot.
check(compile("local get do local v=17 get=function() return v end " ..
              "if c then goto done end " .. large .. "end " ..
              "::done:: local v=42 return get()+x+v"), function(f)
  assert(f(true) == 59 and f(false) == 50059)
end)

-- An early open return gets moved to the end by the first closure. Count
-- hooks must preserve *all* results across UCLO and each intermediate JMP.
check(compile("if c then return 42,... end " .. pad(110000) ..
              "local function get() return x end return get()"), function(f)
  local function hook() local a,b,c,d,e,f = 1,2,3,4,5,6 end
  debug.sethook(hook, "", 1)
  local t = {f(true, 1,2,3,4,5,6,7,8,9,10,11,12)}
  debug.sethook()
  assert(#t == 13 and t[1] == 42)
  for i=1,12 do assert(t[i+1] == i) end
  assert(f(false) == 110000)
end)

-- Both parent and child use the lexer stack while a wide jump is pending.
local nested = compile("if c then " .. large .. "end " ..
  "local function g(b) local x=0 if b then " .. large ..
  "end return x end return g(not c)+x")
check(nested, function(f) assert(f(false) == 50000 and f(true) == 50000) end)
assert(not loadstring("local x=0 if x then " .. large .. "end x=1 local ="))

if jit.status() then
  jit.opt.start("hotloop=5")
  -- FORL, IFORL and JFORL are consecutive. Compare against an unrun loop
  -- instead of depending on a specific opcode number or trace number.
  local function tail(f) return opcode(f, length(f)-2) end
  local forl = tail(compile("for i=1,10 do x=x+1 end return x"))
  local function hot(n)
    return compile("for i=1,1000 do if c then " .. pad(n) ..
                   "end x=x+1 end return x")
  end
  check(hot(50000), function(f)
    jit.on(f, true)
    assert(f(false) == 1000 and tail(f) == forl+1)
    jit.flush(f)
    jit.on(f)
    assert(tail(f) == forl+1)
  end)
  local parent = compile("if c then " .. large .. "end return function() " ..
                         "local y=0 for i=1,1000 do y=y+i end return y end")
  check(parent, function(f)
    local child = f(false)
    assert(child() == 500500 and tail(child) == forl+2)
  end)
  local normal = compile(large .. "for i=1,1000 do x=x+1 end return x")
  jit.off(normal)
  assert(not marked(normal))
  jit.on(normal)
  assert(normal(false) == 51000 and tail(normal) == forl+2)
end
