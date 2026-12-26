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

-- 1b. General TValue flow through logical and/or and PHI.
local function logic_or(a, b) return a or b end
local function logic_and(a, b) return a and b end
do
  local wo = compiled(logic_or)
  local wa = compiled(logic_and)
  local vals = {nil, false, true, 0, -0.0, 1, "x", "", {}, function() end}
  for i = 1, #vals do
    for j = 1, #vals do
      call_same(logic_or, wo, vals[i], vals[j])
      call_same(logic_and, wa, vals[i], vals[j])
    end
  end
  call_same(logic_or, wo)
  call_same(logic_and, wa, nil)
  call_same(logic_or, wo, false, "fallback-value")
  call_same(logic_and, wa, true, "kept-value")
end

-- 1c. General TValue PHI selection and function/thread values in tables.
local function choose(cond, a, b)
  local x
  if cond then x = a else x = b end
  return x
end
do
  local wc = compiled(choose)
  local fn = function() return 1 end
  local co = coroutine.create(function() end)
  local vals = {nil, true, false, 0, 1.5, "s", {}, fn, co}
  for i = 1, #vals do
    for j = 1, #vals do
      for _, c in ipairs{true, false, nil, 0} do
        local r1, r2 = choose(c, vals[i], vals[j]), wc(c, vals[i], vals[j])
        if type(r1) == "number" then sameval(r2, r1); eq(r2, r1)
        else eq(r2, r1, "PHI TValue selection") end
      end
    end
  end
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
  local keys = {1, 2, 3, 0, -2, 1.5, 1.0, "zero", "other", true, false}
  local vals = {0, 5, -2, "x", true, false, {}}
  for ki = 1, #keys do
    for vi = 1, #vals do
      local r1 = pack(tgetv_local(keys[ki], vals[vi]))
      local r2 = pack(wgetv(keys[ki], vals[vi]))
      eq(r2.n, r1.n)
      if type(vals[vi]) == "table" then
        eq(r2[1], vals[vi], "table key/value identity")
        eq(r1[1], vals[vi], "original table key/value identity")
      else
        call_same(tgetv_local, wgetv, keys[ki], vals[vi])
      end
    end
  end
  -- nil and NaN keys are unsupported by the key guard -> exact fallback.
  pcall_same(tgetv_local, wgetv, nil, 5)
  pcall_same(tgetv_local, wgetv, 0/0, 5)
  local fkey = function() end
  call_same(tgetv_local, wgetv, fkey, 9)

  -- Nested local tables, TDUP templates with strings/nil markers, returns.
  local function nested()
    local t = {{1, 4}, {2, 5}}
    return t[2][1] + t[1][2]
  end
  local wn = compiled(nested)
  call_same(nested, wn)
  local function constmix()
    local t = {nil, 2, x = "str", [4] = true, ["k"] = 7}
    return (t[2] or 0) + t["k"] + (t.x == "str" and 1 or 0) + (t[4] and 1 or 0)
  end
  -- constmix itself uses and/or with values; exact compare.
  local wcm = compiled(constmix)
  call_same(constmix, wcm)
  local function makeret(a, k)
    local t = {}
    t[k] = a
    t.x = "pad"
    return t
  end
  local wmr = compiled(makeret)
  for _, kv in ipairs{{1, 10}, {"x", "s"}, {true, false}, {"k", {id = 1}}} do
    local r1 = makeret(kv[2], kv[1])
    local r2 = wmr(kv[2], kv[1])
    eq(type(r2), "table")
    eq(r2[1], r1[1], "returned table array slot")
    eq(r2.x, "pad", "returned table string slot")
    if type(kv[2]) == "table" then eq(r2[kv[1]], kv[2]) end
  end
  -- twoval has fixed multiple returns: accepted since M2 (single-result
  -- callers truncate, Lua callers receive both values).
  local w2 = compiled(twoval)
  for i = 1, 3 do
    local a = i * 2
    local b = "b" .. i
    local o1, o2 = twoval(a, b)
    local x1, x2 = w2(a, b)
    eq(x1, o1); eq(x2, o2)
  end
  eq(select("#", w2(1, 2)), 2)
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

-- 5b. Equality guard fallback, metatable __eq, nested table read guards.
local function eq_any(a, b) return a == b end
local function eq_loaded(a, b)
  local t = {}
  t[1] = a
  return t[1] == b
end
local function read_loaded(a, k)
  local t = {}
  t.x = a
  return t.x[k]
end
do
  local we = compiled(eq_any)
  local wel = compiled(eq_loaded)
  local wrl = compiled(read_loaded)
  local same1, same2 = {}, {}
  for _, pair in ipairs{{1, 1}, {1, "1"}, {nil, false}, {"a", "a"},
			{true, true}, {same1, same1}, {same1, same2}} do
    pcall_same(eq_any, we, pair[1], pair[2])
  end
  -- Tables with matching __eq metamethod must execute it via fallback.
  local mt = { __eq = function(x, y) return x.v == y.v end }
  local ta = setmetatable({v = 1, name = "ta"}, mt)
  local tb = setmetatable({v = 2, name = "tb"}, mt)
  eq(eq_any(ta, tb), false)
  eq(we(ta, tb), false)
  eq(we(ta, ta), true)
  eq(wel(ta, tb), false)
  -- Non-primitive equality goes through mid-run guard fallback.
  local before = xi.stats()
  local ok, res = pcall(we, ta, tb)
  eq(ok, true); eq(res, false)
  local after = xi.stats()
  eq(after.midfallbacks > before.midfallbacks, true)
  eq(after.executed, before.executed)

  -- Input table with metatable: direct read entry guard falls back before XI.
  local meta = setmetatable({x = 11, [2] = 22}, {
    __index = function(t, k) return 99 end
  })
  local wt = compiled(in_gets)
  before = xi.stats()
  eq(wt(meta), 11)
  local mid = xi.stats()
  eq(mid.executed, before.executed)
  eq(mid.fallbacks, before.fallbacks + 1)
  eq(mid.xi_insns, before.xi_insns)

  -- Local table read yielding an input table: runtime guard sees metatable
  -- only after XI has executed; fallback must reproduce raw/metamethod result.
  local plain = {7, 8}
  eq(wrl(plain, 2), 8)
  call_same(read_loaded, wrl, meta, "x")
  call_same(read_loaded, wrl, plain, 1)
  call_same(read_loaded, wrl, meta, nil)
  call_same(read_loaded, wrl, plain, 0/0)
  call_same(read_loaded, wrl, {}, 1)
  before = xi.stats()
  local okm, resm = pcall(wrl, meta, "missing")
  eq(okm, true); eq(resm, 99)
  local afterm = xi.stats()
  eq(afterm.midfallbacks, before.midfallbacks + 1)
end

-- 5c. More unsupported key and mid-run guard fallback checks.
do
  local wg = compiled(in_get)
  local plain = {x = 1, [2] = 2}
  local keys = {{}, function() end, coroutine.create(function() end)}
  for _, k in ipairs(keys) do
    local before = xi.stats()
    local ok, r = pcall(wg, plain, k)
    eq(ok, true); eq(r, nil)
    local after = xi.stats()
    eq(after.midfallbacks > before.midfallbacks, true)
  end
  pcall_same(in_get, wg, plain, nil)
  pcall_same(in_get, wg, plain, 0/0)
  local function cmp_mid(a, k)
    local t = {}
    t[k] = a
    return t[1] < 2
  end
  local wcm = compiled(cmp_mid)
  call_same(cmp_mid, wcm, 1, 1)
  pcall_same(cmp_mid, wcm, "1", 1)
  pcall_same(cmp_mid, wcm, {}, 1)
  local function add_mid(a)
    local t = {}
    t[1] = a
    return t[1] + 1
  end
  local wam = compiled(add_mid)
  call_same(add_mid, wam, 2)
  pcall_same(add_mid, wam, "3")
  pcall_same(add_mid, wam, false)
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
local function bad_upval(a) upval = a; return a + upval end
local function bad_method(t) return t:m() end
local function bad_len(t) return #t end
local function bad_concat(a, b) return a .. b end
local function bad_for(t) local s = 0; for i = 1, t.n do s = s + i end; return s end
expect_reject(bad_set_param, "set to input table")
expect_reject(bad_set_nested, "set through MOV input table")
expect_reject(bad_call, "call")
expect_reject(bad_global, "global")
expect_reject(bad_upval, "upvalue write")
expect_reject(bad_method, "method call")
expect_reject(bad_len, "length")
expect_reject(bad_concat, "concat")
expect_reject(bad_for, "numeric for")
XI_M1_GLOBAL = 5
eq(bad_call(-2), 2)
eq(bad_global(1), 6)
eq(bad_upval(1), 2)
eq(bad_set_param({}, 3), 3)

-- 8. Dump compatibility (including TDUP/string constants) and GC stress.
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

  -- Function with constant table template (TDUP) and string constants.
  local function dumpconst(a)
    local t = {1, 2, x = "str", [4] = true, ["k"] = nil}
    t.x = a
    return t.x == a and t.x or nil
  end
  local dc0 = string.dump(dumpconst, "d")
  local wc = compiled(dumpconst)
  eq(string.dump(dumpconst, "d"), dc0, "dump changed after TDUP compile")
  eq(wc("z"), "z")
  local lc = assert(loadstring(dc0))
  eq(lc("q"), "q")
  local wlc = compiled(lc)
  eq(string.dump(lc, "d"), dc0, "dump changed after TDUP reload compile")
  eq(wlc("r"), "r")
  local argt = {}
  eq(lc(argt), argt)
  eq(wlc(argt), argt)
end

-- 9. String constant index above 255 exercises KSTR/wide constant paths.
do
  local parts = {"return function(a)"}
  for i = 1, 300 do
    parts[#parts + 1] = string.format("do local x = %q end",
      "wide_const_" .. string.rep("z", i % 7) .. "_" .. i)
  end
  parts[#parts + 1] = [[
    local s = "wide_const_zzzzzzz_299"
    local t = {}
    t[s] = a
    return t[s]
  ]]
  parts[#parts + 1] = "end"
  local src = table.concat(parts, "\n")
  local factory, lerr = loadstring(src)
  assert(factory, lerr)
  local f = factory()
  local w, cerr = xi.compile(f)
  -- It must at least not crash; reject is acceptable only if clearly reported.
  assert(w, cerr)
  for _, v in ipairs{0, 1, "v", true, false, {}} do
    local r1 = f(v)
    local r2 = w(v)
    if type(v) == "table" then eq(r2, v); eq(r1, v)
    else sameval(r2, r1); eq(r2, r1) end
  end
end

-- 10. GC/write-barrier stress: values stored into black tables, incremental GC.
do
  collectgarbage("collect")
  local oldpause = collectgarbage("setpause", 100)
  local oldstep = collectgarbage("setstepmul", 1000)
  local function barrier_keep(a, k)
    local t = {}
    local u = {}
    t[k] = a
    local v = {}
    return t
  end
  local w = compiled(barrier_keep)
  for i = 1, 400 do
    local s = string.rep("s", 1 + (i % 5)) .. i
    local val = (i % 3 == 0) and s or ("str_" .. i .. "_" .. string.rep("q", i % 11))
    local kept = w(val, (i % 2 == 0) and 1 or "key")
    if (i % 2 == 0) then
      eq(kept[1], val, "barrier array slot")
    else
      eq(kept.key, val, "barrier hash slot")
    end
    if i % 25 == 0 then
      collectgarbage("step")
      collectgarbage("step")
    end
  end
  collectgarbage("setstepmul", oldstep)
  collectgarbage("setpause", oldpause)
  collectgarbage("collect")

  -- XI loop that allocates many local tables must drive GC steps safely.
  local function alloc_loop(n)
    local i = 0
    local last = nil
    while i < n do
      local t = {}
      t[i] = i
      last = t[i]
      i = i + 1
    end
    return last
  end
  local wal = compiled(alloc_loop)
  eq(wal(5000), 4999)
  collectgarbage("collect")

  -- Wrapper lifetime stress with reloaded functions and mixed tables/strings.
  for i = 1, 120 do
    local f = assert(loadstring(
      "return function(t, k) local x = {a = 1}; x[k] = t[k]; return x[k] end"))()
    local wf = compiled(f)
    local arg = {[1] = "v" .. i, z = i}
    local k = (i % 2 == 0) and 1 or "z"
    eq(wf(arg, k), f(arg, k))
    if i % 30 == 0 then collectgarbage("collect") end
  end
  collectgarbage("collect")
end

print("PASS xi_ssa_m1")
