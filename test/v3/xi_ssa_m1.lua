-- XI-SSA M1: real values, strings, local/input tables, guards and fallback.
-- Run under default JIT and with -joff.
local xi = require("jit.xi")
local jitmod = require("jit")

local function eq(a, b, msg)
  if a ~= b then
    error((msg or "mismatch") .. ": " .. tostring(a) .. " ~= " .. tostring(b), 2)
  end
end

local function samenum(a, b)
  if a ~= a then return b ~= b end
  if a == 0 and b == 0 then return (1/a) == (1/b) end
  return a == b
end

local function sameval(a, b)
  if type(a) == "number" and type(b) == "number" then return samenum(a, b) end
  return a == b and type(a) == type(b)
end

local function pack(...) return { n = select("#", ...), ... } end

local function call_same(orig, wrap, ...)
  local r1 = pack(orig(...))
  local r2 = pack(wrap(...))
  eq(r2.n, r1.n, "result count")
  for i = 1, r1.n do
    if not sameval(r1[i], r2[i]) then
      error("result mismatch[" .. i .. "]: " .. tostring(r1[i]) ..
	    " vs " .. tostring(r2[i]))
    end
  end
end

local function pcall_same(orig, wrap, ...)
  local ok1, a = pcall(orig, ...)
  local ok2, b = pcall(wrap, ...)
  eq(ok2, ok1, "pcall status")
  if ok1 then
    if not sameval(a, b) then
      error("pcall result mismatch: " .. tostring(a) .. " vs " .. tostring(b))
    end
  else
    eq(type(a), type(b), "error type")
    eq(a, b, "error message")
  end
end

local function compiled(f)
  local w, err = xi.compile(f)
  assert(w, tostring(err))
  return w
end

local function expect_reject(f, name)
  local before = string.dump(f)
  local w, err = xi.compile(f)
  eq(w, nil, name .. ": expected rejection")
  eq(type(err), "string", name .. ": missing error")
  eq(string.dump(f), before, name .. ": dump changed on reject")
end

eq(type(xi), "table")
eq(type(jitmod.xi), "table")
eq(jitmod.xi, xi)
eq(xi._verify_selftest(), true)

-- 1. General TValue passthrough and truthiness.
local function id(a) return a end
local function truth(a) return not not a end
do
  local wid = compiled(id)
  local wt = compiled(truth)
  local vals = {nil, true, false, 0, -0.0, 1, -7.5, 1/0, 0/0,
		"", "abc", "\0x" .. string.rep("y", 20), {}, function() end}
  for i = 1, #vals do
    call_same(id, wid, vals[i])
    call_same(truth, wt, vals[i])
  end
  call_same(id, wid)  -- missing arg -> nil
  local t = { a = 1 }
  eq(wid(t), t, "table identity")
  eq(wt(t), true)
  local f = function() end
  eq(wid(f), f, "function identity")
end

-- 2. String constants, equality and local flow.
local function strret() return "hello" end
local function streq(a) return a == "hello" end
local function strne(a) return a ~= "hello" end
local function strcmp(a, b) return a == b end
do
  local wr = compiled(strret)
  local weq = compiled(streq)
  local wne = compiled(strne)
  local wcmp = compiled(strcmp)
  eq(wr(), "hello")
  for _, v in ipairs{"hello", "hell", "helloo", "", 1, true, false} do
    call_same(streq, weq, v)
    call_same(strne, wne, v)
  end
  call_same(streq, weq)      -- nil
  call_same(streq, weq, {})  -- table
  for _, a in ipairs{"a", "b", ""} do
    for _, b in ipairs{"a", "b", ""} do call_same(strcmp, wcmp, a, b) end
  end
  call_same(strcmp, wcmp, "a", 1)
  call_same(strcmp, wcmp, 1, "a")
end

-- 3. Local tables: TNEW, TDUP, TGETS/TGETB/TGETV, TSETS/TSETB/TSETV.
local function mkfield(a) local t = {}; t.x = a; return t.x end
local function mkconst() local t = {1, 2, x = 3}; return t.x + t[1] end
local function mkbyte() local t = {10, 20, 30}; return t[2] end
local function tgetv_local(k, v)
  local t = {1, 2, 3, zero = 0}
  t[k] = v
  return t[k]
end
local function twoval(a, b)
  local t = {}
  t.x = a
  t.y = b
  return t.x, t.y
end
do
  local wfield = compiled(mkfield)
  for _, v in ipairs{1, -1.5, "s", true, false, {}} do call_same(mkfield, wfield, v) end
  call_same(mkfield, wfield)  -- missing -> t.x = nil -> returns nil
  local wconst = compiled(mkconst)
  call_same(mkconst, wconst)
  local wbyte = compiled(mkbyte)
  call_same(mkbyte, wbyte)
  local wval = compiled(mkfield)
  eq(wval("abc"), "abc")
  local wgetv = compiled(tgetv_local)
  for _, k in ipairs{1, 2, 3, "zero", "other"} do
    for _, v in ipairs{0, 5, -2, "x", true, false} do
      call_same(tgetv_local, wgetv, k, v)
    end
  end
  -- twoval has multiple returns: M1 rejects multi-return functions.
  local w2, e2 = xi.compile(twoval)
  eq(w2, nil); eq(type(e2), "string")
  -- local table with non-number arithmetic result falls back mid-run.
  local function tbl_arith(a, k)
    local t = {}
    t[k] = a
    return t[1] + 1
  end
  local wa = compiled(tbl_arith)
  call_same(tbl_arith, wa, 4, 1)
  pcall_same(tbl_arith, wa, "4", 1)
  pcall_same(tbl_arith, wa, {}, 1)
end

-- 4. Local table loops and PHI over local tables.
local function fill_sum(n)
  local t = {}
  local i = 1
  while i <= n do
    t[i] = i
    i = i + 1
  end
  local s = 0
  i = 1
  while i <= n do
    s = s + t[i]
    i = i + 1
  end
  return s
end
do
  local w = compiled(fill_sum)
  for _, n in ipairs{0, 1, 2, 5, 20} do call_same(fill_sum, w, n) end
end

local function phitab(flag, a, b)
  local t
  if flag then
    t = {}
  else
    t = {x = 9}
  end
  t.x = a
  return t.x + (flag and 1 or 0)
end
-- phitab uses and/or constants; still supported test fallback if rejected.
do
  local w, err = xi.compile(phitab)
  -- and/or with numeric constants should compile in M0/M1.
  assert(w, tostring(err))
  call_same(phitab, w, true, 4)
  call_same(phitab, w, false, 5)
end

-- 5. Input table reads: raw, no metatable; metatable/no table fallback.
local function in_get(t, k) return t[k] end
local function in_gets(t) return t.x end
local function in_getb(t) return t[2] end
do
  local wg = compiled(in_get)
  local ws = compiled(in_gets)
  local wb = compiled(in_getb)
  local plain = {x = 11, [2] = 22, [5] = 55}
  eq(wg(plain, "x"), 11)
  eq(wg(plain, 2), 22)
  eq(wg(plain, 5), 55)
  eq(wg(plain, 9), nil)
  eq(ws(plain), 11)
  eq(wb(plain), 22)
  pcall_same(in_get, wg, plain, nil)
  pcall_same(in_get, wg, plain, 0/0)
  pcall_same(in_get, wg, 12, 1)
  pcall_same(in_get, wg, nil, 1)
  -- table with metatable must fall back (raw result vs metamethod result).
  local mt = { __index = function(t, k) return 99 end }
  local meta = setmetatable({x = 1}, mt)
  eq(wg(meta, "x"), 1)        -- raw existing field guard: fallback returns raw 1 too
  pcall_same(in_get, wg, meta, "missing")
  pcall_same(in_gets, ws, meta)
  pcall_same(in_getb, wb, setmetatable({}, mt))
  -- caller-supplied key uses runtime key guard and fallback for unsupported keys.
  pcall_same(in_get, wg, plain, true)
  pcall_same(in_get, wg, plain, false)
end

-- 6. Entry and mid-run guard fallback + stats.
do
  xi.statsreset()
  local function num_add(a, b) return a + b end
  local w = compiled(num_add)
  eq(w(2, 3), 5)
  local s = xi.stats()
  eq(s.executed, 1); eq(s.fallbacks, 0)
  eq(s.xi_insns > 0, true)
  local insns = s.xi_insns
  pcall_same(num_add, w, "2", 3)
  local s2 = xi.stats()
  eq(s2.executed, 1); eq(s2.fallbacks, 1)
  eq(s2.xi_insns, insns, "entry fallback runs no XI insns")
  eq(type(s2.midfallbacks), "number")
  eq(type(s2.deopts), "number")

  local function mid_guard(a, k)
    local t = {}
    t[k] = a
    return t[1] + 1
  end
  local wm = compiled(mid_guard)
  eq(wm(4, 1), 5)
  local before = xi.stats()
  local ok, res = pcall(wm, "4", 1)
  eq(ok, true); eq(res, 5)
  local after = xi.stats()
  eq(after.midfallbacks, before.midfallbacks + 1)
  eq(after.fallbacks, before.fallbacks + 1)
  eq(after.executed, before.executed)
  eq(after.xi_insns > before.xi_insns, true)

  local function only_num(a) return a + 1 end
  local wn = compiled(only_num)
  pcall_same(only_num, wn, nil)
  eq(wn(3), 4)
  local ws = compiled(in_get)
  local ok3, res3 = pcall(ws, setmetatable({x = 1}, {__index = function() return 7 end}), "x")
  eq(ok3, true); eq(res3, 1)
end

-- 7. Effect-safety rejections: no external writes, calls, globals, upvalues.
local upval = 1
local function bad_set_param(t, v) t.x = v; return v end
local function bad_set_nested(t, v) local x = t; x.y = v; return v end
local function bad_call(a) return math.abs(a) end
local function bad_global(a) return a + XI_M1_GLOBAL end
local function bad_upval(a) return a + upval end
local function bad_method(t) return t:m() end
local function bad_len(t) return #t end
local function bad_concat(a, b) return a .. b end
local function bad_for(t) local s = 0; for i = 1, t.n do s = s + i end; return s end
expect_reject(bad_set_param, "set to input table")
expect_reject(bad_set_nested, "set through MOV input table")
expect_reject(bad_call, "call")
expect_reject(bad_global, "global")
expect_reject(bad_upval, "upvalue")
expect_reject(bad_method, "method call")
expect_reject(bad_len, "length")
expect_reject(bad_concat, "concat")
expect_reject(bad_for, "numeric for")
XI_M1_GLOBAL = 5
eq(bad_call(-2), 2)
eq(bad_global(1), 6)
eq(bad_upval(1), 2)
eq(bad_set_param({}, 3), 3)

-- 8. Dump compatibility and GC/lifetime stress.
do
  local function dumpme(t, k) return t[k] .. "!" end  -- concat rejected
  local before = string.dump(dumpme)
  local w, err = xi.compile(dumpme)
  eq(w, nil); assert(err)
  eq(string.dump(dumpme), before)

  local function dumpok(t, k) return t[k] end
  local d0 = string.dump(dumpok)
  local wd = compiled(dumpok)
  eq(string.dump(dumpok), d0, "dump changed after M1 compile")
  local r = assert(loadstring(d0))
  eq(r({a = "ok"}, "a"), "ok")
  local wr = compiled(r)
  eq(wr({a = "ok"}, "a"), "ok")
  eq(string.dump(r), d0, "dump changed after reload compile")
end

do
  collectgarbage("collect")
  local function stress_ok(a, k)
    local t = {}
    t[k] = a
    t.y = "pad"
    return t[k]
  end
  local w = compiled(stress_ok)
  for i = 1, 300 do
    local v = (i % 3 == 0) and ("s" .. i) or i
    eq(w(v, (i % 2 == 0) and 1 or "x"), v)
    if i % 50 == 0 then collectgarbage("collect") end
  end
  collectgarbage("collect")
  eq(w(42, 7), 42)
  eq(w("z", "k"), "z")
end

print("PASS xi_ssa_m1")
