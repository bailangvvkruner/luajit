-- Test compound assignment and third metamethod argument true.
local function eq(a, b, msg)
  if a ~= b then error((msg or "mismatch")..": "..tostring(a).." ~= "..tostring(b), 2) end
end

-- All compound operators on plain values.
do
  local a = 3; a += 2; eq(a, 5)
  local a = 3; a -= 2; eq(a, 1)
  local a = 3; a *= 2; eq(a, 6)
  local a = 3; a /= 2; eq(a, 1.5)
  local a = 7; a //= 2; eq(a, 3)
  local a = 7; a %= 4; eq(a, 3)
  local a = 3; a &= 2; eq(a, 2)
  local a = 1; a |= 2; eq(a, 3)
  local a = 3; a ~= 2; eq(a, 1)
  local a = 3; a <<= 2; eq(a, 12)
  local a = 8; a >>= 1; eq(a, 4)
  local a = -3; a ~>>= 1; eq(a, -2)
  local s = "x"; s ..= "y"; eq(s, "xy")
  local n = 2; n ..= 3; eq(n, "23")
end
-- Indexed, global-ish and upvalue targets.
do
  local t = {x = 2, [1] = 5}; t.x += 3; t[1] //= 2
  eq(t.x, 5); eq(t[1], 2)
  local u = 4
  local function f() u += 6 end
  f(); eq(u, 10)
end

-- All metamethods receive a third argument equal to true only for compounds.
do
  local log = {}
  local mt = {}
  for _, name in ipairs{"add", "sub", "mul", "div", "idiv", "mod",
                       "band", "bor", "bxor", "shl", "shr", "sar", "concat"} do
    mt["__"..name] = function(a, b, c)
      log[#log+1] = name..":"..tostring(c)..":"..select("#", a, b, c)
      return 99
    end
  end
  local function T() return setmetatable({}, mt) end
  local a
  a = T(); a += 2; eq(a, 99)
  a = T(); a -= 2; eq(a, 99)
  a = T(); a *= 2; eq(a, 99)
  a = T(); a /= 2; eq(a, 99)
  a = T(); a //= 2; eq(a, 99)
  a = T(); a %= 2; eq(a, 99)
  a = T(); a &= 2; eq(a, 99)
  a = T(); a |= 2; eq(a, 99)
  a = T(); a ~= 2; eq(a, 99)
  a = T(); a <<= 2; eq(a, 99)
  a = T(); a >>= 2; eq(a, 99)
  a = T(); a ~>>= 2; eq(a, 99)
  a = T(); a ..= "x"; eq(a, 99)
  for i, v in ipairs(log) do
    local name, flag, n = v:match("^(%w+):(%w+):(%d+)$")
    eq(flag, "true", "op "..name)
    eq(n, "3", "nargs "..name)
  end
  eq(#log, 13)
  -- Normal operators must not pass true (2 args only).
  local a, b = T(), T()
  local x = a + b
  eq(log[14], "add:nil:3") -- select("#", a,b,c) sees 3 params, but c is nil.
  -- Better check actual vararg count:
  -- (defined below with a precise vararg receiver)
end
-- Precise arg count check for normal binary vs compound.
do
  local count_normal, count_compound, third
  local function rec(...)
    local n = select("#", ...)
    third = select(3, ...)
    return n
  end
  local mt = {__add = function(...) return rec(...) end}
  local a, b = setmetatable({}, mt), setmetatable({}, mt)
  count_normal = a + b
  eq(count_normal, 2); eq(third, nil)
  count_compound = nil
  local c = setmetatable({}, {__add = function(...) count_compound = rec(...); return 7 end})
  c += 1
  eq(count_compound, 3); eq(third, true); eq(c, 7)
end
-- FFI cdata compound; custom struct metamethod gets third arg true.
-- Skipped cleanly in no-FFI builds; LL/ULL tokens live only in a loadstring
-- chunk so a no-FFI lexer never parses them at file load time.
do
  local ffi_ok, ffi = pcall(require, "ffi")
  if not ffi_ok then
    print("SKIP test_compound3: FFI cdata cases (FFI disabled)")
  else
    local run_ffi = assert(loadstring([[
      return function(ffi, eq)
        local a = ffi.new("int64_t", 7); a += 3LL
        eq(tostring(a), "10LL")
        a //= 2LL; eq(tostring(a), "5LL")
        local b = ffi.new("uint64_t", 5); b |= 2ULL; eq(tostring(b), "7ULL")
        ffi.cdef("struct C3 { int x; };")
        local S = ffi.metatype("struct C3", {
          __add = function(x, y, c) return "add:"..tostring(c)..":"..select("#", x, y, c) end,
          __idiv = function(x, y, c) return "idiv:"..tostring(c) end,
          __band = function(x, y, c) return "band:"..tostring(c) end,
          __concat = function(x, y, c) return "concat:"..tostring(c) end,
        })
        local s = S(1)
        local r = s; r += 2; eq(r, "add:true:3")
        r = s; r //= 2; eq(r, "idiv:true")
        r = s; r &= 3; eq(r, "band:true")
        r = s; r ..= "x"; eq(r, "concat:true")
        -- Normal arithmetic still passes no third arg.
        local z = s + 2; eq(z, "add:nil:3")
      end
    ]], "=test_compound3_ffi"))()
    run_ffi(ffi, eq)
  end
end
-- Safe navigation compound assignment.
do
  local t = {x = 1}
  t?.x += 4
  eq(t.x, 5)
  local n = nil
  n?.x += 4  -- must be a no-op
  eq(n, nil)
end
-- Syntax errors remain rejected.
do
  local function bad(s)
    local f, e = loadstring(s)
    if f then error("unexpected success: "..s) end
    if not e:match("near") then error("missing error: "..s) end
  end
  bad("x ^= 1")
  bad("x + = 1")
  bad("x, y += 1")
end
print("test_compound3 ok")
