-- Test named vararg parameter ...name.
local function eq(a, b, msg)
  if a ~= b then error((msg or "mismatch")..": "..tostring(a).." ~= "..tostring(b), 2) end
end
local function fails(code, pat)
  local f, e = loadstring(code, "=")
  if f then error("unexpected success: "..code, 2) end
  if pat and not e:match(pat) then
    error("expected "..pat..", got "..e, 2)
  end
end

-- Basic usage with fixed parameters and nil arguments.
local function f(a, b, ...va)
  return a, b, va.n, va[1], va[2], va[3]
end
local a, b, n, x, y, z = f("A", "B", "c", nil, "e")
eq(a, "A"); eq(b, "B"); eq(n, 3); eq(x, "c"); eq(y, nil); eq(z, "e")
local a, b, n, x, y, z = f(1, 2, nil, nil)
eq(n, 2); eq(x, nil); eq(y, nil); eq(z, nil)
local a, b, n, x = f(1)  -- fewer fixed params than declared.
eq(a, 1); eq(b, nil); eq(n, 0); eq(x, nil)
local _, _, n0 = f(); eq(n0, 0)

-- Lambda form and nil count vs #.
eq((|...va| -> va.n)(nil, nil), 2)
eq((|...va| -> #va)(nil, nil), 0)
eq((|...va| -> va[2])(nil, "two"), "two")
eq((|...va| -> va.n)(), 0)

-- Plain ... still works alongside named vararg.
local function both(...va)
  local c1, c2, c3 = ...
  return va.n, c1, c2, c3, select("#", ...)
end
local n, c1, c2, c3, raw = both(1, nil, 3)
eq(n, 3); eq(c1, 1); eq(c2, nil); eq(c3, 3); eq(raw, 3)
local function retboth(...va) return va.n, ... end
local n, x, y = retboth("a", nil)
eq(n, 2); eq(x, "a"); eq(y, nil)

-- Table is per-call and mutable; binding is const.
local function mutate(...va)
  va[1] = "changed"
  return va.n, va[1]
end
local n1, v1 = mutate(1); eq(n1, 1); eq(v1, "changed")
local function fresh(...va)
  va[1] = (va[1] or 0) + 1
  return va[1]
end
eq(fresh(0), 1); eq(fresh(0), 1)

-- Nested function captures named vararg as const upvalue.
local function outer(...va)
  local function inner() return va.n, va[2] end
  return inner()
end
local n, v = outer("a", nil, "c"); eq(n, 3); eq(v, nil)

-- Vararg function with method self.
local obj = {}
function obj:m(x, ...va)
  return self == obj, x, va.n, va[1]
end
local ok, x, n, v = obj:m("x", 42, 43)
eq(ok, true); eq(x, "x"); eq(n, 2); eq(v, 42)

-- Tailcall and recursion with plain ... forwarding.
local function tailcall(n, ...va)
  if n == 0 then return va.n, va[1], va[2], va[3] end
  return tailcall(n-1, ...)
end
local n, x, y, z = tailcall(3, "a", nil, "c")
eq(n, 3); eq(x, "a"); eq(y, nil); eq(z, "c")

-- Const errors and syntax errors.
fails("local function f(...va) va = 1 end", "assign to const")
fails("local function f(...va) va += 1 end", "assign to const")
fails("local function f(...va) local va = 1 end", "declare const")
fails("local function f(...va) const va = 1 end", "declare const")
fails("local function f(...va) return function() va = 1 end end", "assign to const")
fails("const z = 1; local function f(...z) end", "declare const")
fails("local function f(...va, x) end", "near")
fails("local function f(...va, ...vb) end", "near")
fails("local function f(...1) end", "near")
fails("local function f(...end) end", "near")
fails("local x = ...va")

-- Bytecode dump/load preserves named vararg.
local fn = function(...va) return va.n, va[1], va[2] end
local fn2 = assert(loadstring(string.dump(fn)))
local n, x, y = fn2(7, nil)
eq(n, 2); eq(x, 7); eq(y, nil)

-- GC safety and JIT/-joff consistency in loops.
local function loop(n)
  local sum = 0
  for i = 1, n do
    local function g(...va)
      return (va.n or 0) + (va[1] or 0)
    end
    sum += g(i, i+1)
  end
  return sum
end
local r = loop(1000)
eq(r, 1000*1001/2 + 2000)

print("test_namedvararg ok")
