-- Extra edge-case coverage for floor division, compound metamethods and named varargs.
local function eq(a, b, msg)
  if a ~= b then
    error((msg or "mismatch")..": "..tostring(a).." ~= "..tostring(b), 2)
  end
end

-- Floor division coercion and normal metamethod argument count.
do
  eq("7" // "2", 3); eq(7 // "2", 3); eq("-7" // "2", -4)
  local nargs, a, b
  local t = setmetatable({}, {
    __idiv = function(...)
      nargs = select("#", ...); a = select(1, ...); b = select(2, ...)
      return 42
    end
  })
  eq(t // 1, 42)
  eq(nargs, 2); eq(a, t); eq(b, 1)
end

-- Compound assignment with metamethod only on the right-hand side.
do
  local got
  local mt = {}
  for _, name in ipairs{"add", "sub", "mul", "div", "idiv", "mod",
                       "band", "bor", "bxor", "shl", "shr", "sar", "concat"} do
    mt["__"..name] = function(...)
      got = {name, select("#", ...), select(3, ...)}
      return 77
    end
  end
  local R = setmetatable({}, mt)
  local function chk(src, op)
    local f = assert(loadstring("return function(R) "..src.." end"))()
    local x = f(R)
    eq(x, 77, op)
    eq(got[1], op, op.." mm")
    eq(got[2], 3, op.." nargs")
    eq(got[3], true, op.." third arg")
  end
  chk("local x=1; x += R; return x", "add")
  chk("local x=1; x -= R; return x", "sub")
  chk("local x=1; x *= R; return x", "mul")
  chk("local x=1; x /= R; return x", "div")
  chk("local x=1; x //= R; return x", "idiv")
  chk("local x=1; x %= R; return x", "mod")
  chk("local x=1; x &= R; return x", "band")
  chk("local x=1; x |= R; return x", "bor")
  chk("local x=1; x ~= R; return x", "bxor")
  chk("local x=1; x <<= R; return x", "shl")
  chk("local x=1; x >>= R; return x", "shr")
  chk("local x=1; x ~>>= R; return x", "sar")
  chk("local x='s'; x ..= R; return x", "concat")
end

-- Compound with cdata RHS, globals, upvalues, const and evaluation order.
do
  local ffi_ok, ffi = pcall(require, "ffi")
  if not ffi_ok then
    print("SKIP test_syntax_edges: FFI cdata compound cases (FFI disabled)")
  else
    local run_ffi = assert(loadstring([[
      return function(ffi, eq)
        local n = 1; n += 2LL; eq(tostring(n), tostring(3LL))
        local u = 5; u &= 3ULL; eq(tostring(u), tostring(1ULL))
      end
    ]], "=test_syntax_edges_ffi"))()
    run_ffi(ffi, eq)
  end

  G_COMPOUND_V3 = 2; G_COMPOUND_V3 += 3; eq(G_COMPOUND_V3, 5)
  local upv = 2
  local function setu() upv *= 4 end
  setu(); eq(upv, 8)

  local f, e = loadstring("const cx=1; cx += 1")
  eq(f, nil); eq(e:match("assign to const") ~= nil, true)

  local log = {}
  local function mark(x) log[#log+1] = x; return x end
  local proxy = setmetatable({}, {
    __index = function(_, k) mark("get:"..k); return 10 end,
    __newindex = function(_, k, v) mark("set:"..k.."="..v); rawset(_, k, v) end,
  })
  local function idx() return mark("index") end
  local function rv() log[#log+1] = "rhs"; return 2 end
  proxy[idx()] += rv()
  eq(table.concat(log, ","), "index,get:index,rhs,set:index=12")

  -- Compiling many compound statements must not leak temporary registers.
  local parts = {}
  for _ = 1, 200 do parts[#parts+1] = "x += 1; t.q //= 2;" end
  local f2 = assert(loadstring("local x=0; local t={q=1024}; "..
                               table.concat(parts).." return x,t.q"))
  local rx, rq = f2(); eq(rx, 200); eq(rq, 0)

  -- Compound metamethod can yield (continuation frame carries third arg).
  local co = coroutine.create(function()
    local a = setmetatable({}, {
      __add = function(_, _, c)
        eq(c, true)
        coroutine.yield("yielded")
        return 5
      end
    })
    a += 2
    return a
  end)
  local ok, y = coroutine.resume(co); eq(ok, true); eq(y, "yielded")
  local ok2, v = coroutine.resume(co); eq(ok2, true); eq(v, 5)
end

-- Named vararg: fixed params missing/extra, 300 args, GC stress, debug info.
do
  local function wide(a, b, c, d, e, f, ...va)
    local localx, localy = a or "A", f or "F"
    return va.n, va[1], va[2], va[3], localx, localy, ...
  end
  local n, x1, x2, x3, lx, ly, p1, p2 = wide(1, 2, 3, 4, 5)
  eq(n, 0); eq(x1, nil); eq(lx, 1); eq(ly, "F"); eq(p1, nil); eq(p2, nil)
  n, x1, x2, x3, lx, ly, p1, p2 = wide(1, 2, 3, 4, 5, 6, "u", nil, "w")
  eq(n, 3); eq(x1, "u"); eq(x2, nil); eq(x3, "w")
  eq(lx, 1); eq(ly, 6); eq(p1, "u"); eq(p2, nil)

  local function vahead(...va) return va.n, va[1], va[2] end
  eq(vahead(), 0); eq(select(2, vahead()), nil)

  local big = {}
  for i = 1, 300 do big[i] = i end
  local function bigv(...va) return va.n, va[1], va[150], va[300] end
  local bn, b1, b150, b300 = bigv(unpack(big))
  eq(bn, 300); eq(b1, 1); eq(b150, 150); eq(b300, 300)

  eq((|a, ...va| -> a + va.n + (va[1] or 0))(10, 20, nil), 32)

  collectgarbage()
  for i = 1, 500 do
    local function g(...va)
      local t = {1, 2, 3}
      local s = va.n + (va[1] or 0) + #t
      s //= 2
      s += (va[2] or 0)
      return s
    end
    local r = g(i, i+1, nil)
    eq(r, math.floor((i+6)/2) + i + 1)
  end
end

-- Dump/load nested prototypes containing compound + named vararg.
do
  local function outer()
    local function inner(a, b, ...va)
      local x = a // b
      x += va.n
      return x, va[1]
    end
    return inner(7, 2, 5, 6)
  end
  local d = string.dump(outer)
  local f = assert(loadstring(d))
  local x, y = f(); eq(x, 5); eq(y, 5)
  local d2 = string.dump(outer, true)
  local f2 = assert(loadstring(d2))
  local x2, y2 = f2(); eq(x2, 5); eq(y2, 5)
end

-- Debug metadata for named vararg local.
do
  local function dvg(x, ...va) return va end
  local di = debug.getinfo(dvg); eq(di.isvararg, true)
  local nm = debug.getlocal(dvg, 2); eq(nm, "va")
end

print("test_syntax_edges ok")
