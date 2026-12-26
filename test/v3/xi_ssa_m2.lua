local xi = require("jit.xi")
local jitmod = require("jit")

local function fmt(v)
  if type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end

local function sameval(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) == "number" and a ~= a and b ~= b then return true end
  return a == b
end

local function eq(a, b, msg)
  if not sameval(a, b) then
    error(tostring(msg or "eq") .. ": " .. fmt(a) .. " ~= " .. fmt(b), 2)
  end
end

local function pack(...)
  return { n = select("#", ...), ... }
end

local function samepack(pa, pb, msg)
  eq(pa.n, pb.n, tostring(msg or "samepack") .. " result count")
  for i = 1, pa.n do
    if not sameval(pa[i], pb[i]) then
      error(tostring(msg or "samepack") .. " result[" .. i .. "]: " ..
        fmt(pa[i]) .. " ~= " .. fmt(pb[i]), 2)
    end
  end
end

local function pcall_same(f, w, ...)
  local a = pack(pcall(f, ...))
  local b = pack(pcall(w, ...))
  eq(a[1], b[1], "pcall status")
  if a[1] then
    local pa = { n = a.n - 1 }
    local pb = { n = b.n - 1 }
    for i = 2, a.n do pa[i - 1] = a[i] end
    for i = 2, b.n do pb[i - 1] = b[i] end
    samepack(pa, pb, "pcall results")
  else
    eq(a[2], b[2], "pcall error message")
  end
end

local function call_same(f, w, ...)
  samepack(pack(f(...)), pack(w(...)), "call results")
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
  eq(type(err), "string", name .. ": missing error string")
  eq(string.dump(f), before, name .. ": dump changed after reject")
  return err
end

eq(type(xi), "table")
eq(jitmod.xi, xi)
eq(xi._verify_selftest(), true, "M2 verifier selftest")

-- 1. Read-only upvalues: closed/open cells, ordering, live mutation and
-- non-local provenance rejection for upvalue table writes and assignments.
do
  xi.statsreset()
  local x = 10
  local function getx() return x end
  local wx = compiled(getx)
  eq(wx(), 10)
  x = 20; eq(wx(), 20)
  x = "str"; eq(wx(), "str")
  x = false; eq(wx(), false)
  x = nil; eq(wx(), nil)
  local t = { id = 1 }
  x = t; eq(wx(), t)
  eq(getx(), t, "original after XI compile")
  local st = xi.stats()
  eq(st.fallbacks, 0)
  eq(st.midfallbacks, 0)
  eq(st.deopts, 0)
  eq(st.executed, 6)
end

do
  local a, b, c = 1, 2, 3
  local function mix() return a * 100 + b * 10 + c end
  local wmix = compiled(mix)
  eq(wmix(), 123)
  a, b, c = 4, 5, 6
  eq(wmix(), 456)
  a, b, c = 7, 0, 9
  eq(wmix(), 709)
  eq(mix(), 709)
end

do
  local n, fl = nil, false
  local function readtwo() return n, fl end
  local wread = compiled(readtwo)
  local p = pack(wread())
  eq(p.n, 2)
  eq(p[1], nil); eq(p[2], false)
  n, fl = 7, true
  p = pack(wread())
  eq(p.n, 2); eq(p[1], 7); eq(p[2], true)
  local function plus() return n + 1 end
  local wplus = compiled(plus)
  eq(wplus(), 8)
  n = 41; eq(wplus(), 42)
end

do
  -- Open upvalue: the cell points into the live maker frame, then closes.
  local function maker(v)
    local x = v + 1
    local function get() return x end
    local w = compiled(get)
    local a = w()
    x = x + 10
    local b = w()
    collectgarbage("collect")
    local c = w()
    return a, b, c, w
  end
  local a, b, c, w = maker(5)
  eq(a, 6); eq(b, 16); eq(c, 16)
  collectgarbage("collect")
  eq(w(), 16)
  local a2, b2, c2, w2 = maker(100)
  eq(a2, 101); eq(b2, 111); eq(c2, 111); eq(w2(), 111)
  eq(w(), 16, "independent closed upvalue")
end

do
  -- Upvalue table reads are allowed; metatable reads take safe mid-run
  -- fallback and execute the original code (with metamethod) exactly once.
  local ut = { v = 5 }
  local function readup(k) return ut[k] end
  local wreadup = compiled(readup)
  eq(wreadup("v"), 5)
  ut.v = 7
  eq(wreadup("v"), 7)
  eq(readup("v"), 7)
  local meta_hits = 0
  ut = setmetatable({}, {
    __index = function(_, k)
      meta_hits = meta_hits + 1
      return "meta:" .. k
    end
  })
  eq(wreadup("z"), "meta:z")
  eq(meta_hits, 1, "upvalue metatable fallback invoked once")
  eq(readup("z"), "meta:z")
  eq(meta_hits, 2)
end

do
  local up_t = {}
  local function bad_upwrite(k, v) up_t[k] = v; return up_t[k] end
  expect_reject(bad_upwrite, "write through upvalue table")
  eq(bad_upwrite("a", 1), 1)
  eq(up_t.a, 1)

  local ux = 1
  local function bad_upval_set(v) ux = v; return ux end
  expect_reject(bad_upval_set, "upvalue assignment")
  eq(bad_upval_set(9), 9)
  eq(ux, 9)
end

-- 2. Fixed-count multiple returns: counts, nil padding/truncation, local
-- tables and GC stress.
do
  local function ret2(a, b) return a, b end
  local function ret3(a, b, c) return a, b, c end
  local function retnil(a) return nil, a, nil end
  local w2 = compiled(ret2)
  local w3 = compiled(ret3)
  local wnil = compiled(retnil)

  local vals = { true, false, 0, 1, -3.5, "", "abc", { k = 1 }, function() end }
  for i = 1, #vals do
    for j = 1, #vals do
      call_same(ret2, w2, vals[i], vals[j])
    end
  end
  samepack(pack(ret2()), pack(w2()), "missing args ret2")
  samepack(pack(ret2(nil, nil)), pack(w2(nil, nil)), "nil args ret2")
  call_same(ret3, w3, 1, "x", false)
  call_same(ret3, w3, nil, {}, 2)
  samepack(pack(retnil(5)), pack(wnil(5)), "retnil")
  eq(select("#", w2(1, 2)), 2)
  eq(select("#", w3(1, 2, 3)), 3)
  eq(select("#", wnil(8)), 3)

  local function expect3(f)
    local a, b, c, d = f(8)
    return pack(a, b, c, d)
  end
  samepack(expect3(ret2), expect3(w2), "2 returns into 4 slots")
  samepack(expect3(ret3), expect3(w3), "3 returns into 4 slots")
  samepack(expect3(retnil), expect3(wnil), "3 nil-padded returns into 4 slots")

  local function retlocal(a)
    local t = {}
    t.x = a
    return t, a
  end
  local wlocal = compiled(retlocal)
  local t1, a1 = wlocal("v")
  eq(type(t1), "table"); eq(t1.x, "v"); eq(a1, "v")
  local t2, a2, b2 = wlocal("w")
  eq(t2.x, "w"); eq(a2, "w"); eq(b2, nil)
  collectgarbage("collect")
  eq(t1.x, "v"); eq(t2.x, "w")

  local function retgc(a)
    local t = {}
    local u = {}
    t.x = a
    u.y = a
    return t, u, a
  end
  local wgc = compiled(retgc)
  for i = 1, 100 do
    local rt, ru, ra = wgc(i)
    if i % 10 == 0 then collectgarbage("collect") end
    eq(rt.x, i); eq(ru.y, i); eq(ra, i)
  end
  collectgarbage("collect")
end

-- 3. Strict XI-to-XI nested calls and abort-to-original semantics.
do
  local function add2(a, b) return a + b end
  local wadd = compiled(add2)
  local callee = wadd
  local function caller_up(a) return (callee(a, 7)) end
  local wcaller = compiled(caller_up)
  xi.statsreset()
  eq(wcaller(5), 12)
  local st = xi.stats()
  eq(st.fallbacks, 0, "strict nested success fallbacks")
  eq(st.midfallbacks, 0)
  eq(st.deopts, 0)
  eq(st.executed, 1)
  assert(st.xi_insns > 0)
  for _, v in ipairs{0, 1, -3.5, 1e6} do
    eq(wcaller(v), caller_up(v))
  end
  pcall_same(caller_up, wcaller, "5")
  pcall_same(caller_up, wcaller, {})
end

do
  local function add2(a, b) return a + b end
  local wadd = compiled(add2)
  local function call2(f, a, b) return (f(a, b)) end
  local wcall2 = compiled(call2)
  xi.statsreset()
  eq(wcall2(wadd, 3, 4), 7)
  local st = xi.stats()
  eq(st.fallbacks, 0)
  eq(st.midfallbacks, 0)
  eq(st.deopts, 0)
  eq(st.executed, 1)
  eq(wcall2(wadd, 3, 4, 99), 7, "extra CALL args ignored")

  local target_calls = 0
  local function target(a, b)
    target_calls = target_calls + 1
    return a * b
  end
  xi.statsreset()
  eq(wcall2(target, 3, 4), 12)
  st = xi.stats()
  eq(target_calls, 1, "non-wrapper target called once")
  eq(st.fallbacks, 1)
  eq(st.midfallbacks, 1)
  eq(st.deopts, 1)
  eq(st.executed, 0)

  -- Non-wrapper C/fast function target.
  xi.statsreset()
  eq(wcall2(math.abs, -9, 0), 9)
  st = xi.stats()
  eq(st.fallbacks, 1)
  eq(st.midfallbacks, 1)
  eq(st.deopts, 1)
  eq(st.executed, 0)

  -- Non-wrapper original Lua function target.
  xi.statsreset()
  eq(wcall2(add2, 5, 6), 11)
  st = xi.stats()
  eq(st.fallbacks, 1)
  eq(st.midfallbacks, 1)
  eq(st.deopts, 1)
  eq(st.executed, 0)

  -- Non-wrapper error target: strict abort must not call it before fallback.
  local boom_calls = 0
  local function boom(x)
    boom_calls = boom_calls + 1
    error("boom:" .. tostring(x))
  end
  local function call1(f, a) return (f(a)) end
  local wcall1 = compiled(call1)
  boom_calls = 0
  local ok1, e1 = pcall(wcall1, boom, 7)
  local c1 = boom_calls
  boom_calls = 0
  local ok2, e2 = pcall(call1, boom, 7)
  local c2 = boom_calls
  eq(ok1, false); eq(ok2, false)
  eq(e1, e2, "non-wrapper error parity")
  eq(c1, 1, "non-wrapper error target called once by fallback")
  eq(c2, 1)

  -- Missing argument to a parameter-any callee produces nil.
  local function id(a) return a end
  local wid = compiled(id)
  local function callid(f) return (f()) end
  local wcallid = compiled(callid)
  eq(wcallid(wid), nil)
end

do
  -- Abort from scratch after local work: target runs once and the original
  -- caller's multi-return result is preserved.
  local function outer(f, a)
    local t = {}
    t.x = a
    local y = (f(a))
    t.y = y
    return t.x, t.y
  end
  local wouter = compiled(outer)
  local calls = 0
  local function target(a)
    calls = calls + 1
    return a * 3
  end
  xi.statsreset()
  local x1, x2 = wouter(target, 4)
  eq(x1, 4); eq(x2, 12); eq(calls, 1)
  local st = xi.stats()
  eq(st.fallbacks, 1)
  eq(st.midfallbacks, 1)
  eq(st.deopts, 1)
  eq(st.executed, 0)

  local ecalls = 0
  local function eraise(a)
    ecalls = ecalls + 1
    error("eraise:" .. a)
  end
  ecalls = 0
  local ok1, em1 = pcall(wouter, eraise, 5)
  local ec1 = ecalls
  ecalls = 0
  local ok2, em2 = pcall(outer, eraise, 5)
  local ec2 = ecalls
  eq(ok1, false); eq(ok2, false)
  eq(em1, em2, "fallback error parity")
  eq(ec1, 1); eq(ec2, 1)

  calls = 0
  local o1, o2 = outer(target, 4)
  eq(o1, x1); eq(o2, x2); eq(calls, 1)
end

do
  -- Strict nested callee entry guard failure: outer abort falls back once;
  -- its original caller calls the callee wrapper, whose own entry fallback
  -- invokes the original callee; metamethod side effect happens exactly once.
  local function readk(t, k) return t[k] end
  local wreader = compiled(readk)
  local function call2(f, a, b) return (f(a, b)) end
  local wcall2 = compiled(call2)
  local meta_hits = 0
  local mt = {
    __index = function(_, k)
      meta_hits = meta_hits + 1
      return "got:" .. tostring(k)
    end
  }
  local tab = setmetatable({}, mt)
  xi.statsreset()
  eq(wcall2(wreader, tab, "x"), "got:x")
  eq(meta_hits, 1, "metamethod invoked exactly once")
  local st = xi.stats()
  eq(st.fallbacks, 2, "outer fallback plus callee entry fallback")
  eq(st.midfallbacks, 1, "strict abort counted once")
  eq(st.deopts, 1)
  eq(st.executed, 0)
  assert(st.xi_insns > 0)
  meta_hits = 0
  eq(call2(readk, tab, "x"), "got:x")
  eq(meta_hits, 1)
end

do
  -- Strict nested callee mid-run guard failure propagates to outer abort and
  -- exact fallback/error semantics; post-call guard in caller also aborts.
  local function guarded(a)
    local t = {}
    t.x = a
    return t.x + 1
  end
  local wguarded = compiled(guarded)
  local function call1(f, a) return (f(a)) end
  local wcall1 = compiled(call1)
  xi.statsreset()
  eq(wcall1(wguarded, 10), 11)
  local st = xi.stats()
  eq(st.fallbacks, 0)
  eq(st.midfallbacks, 0)
  eq(st.executed, 1)
  local ok1, e1 = pcall(call1, guarded, "bad")
  local ok2, e2 = pcall(wcall1, wguarded, "bad")
  eq(ok1, false); eq(ok2, false)
  eq(e1, e2, "nested mid-run error parity")

  local function echo(a) return a end
  local wecho = compiled(echo)
  local function callplus(f, a) return (f(a)) + 1 end
  local wcallplus = compiled(callplus)
  eq(wcallplus(wecho, 5), 6)
  local ok3, e3 = pcall(callplus, echo, "x")
  local ok4, e4 = pcall(wcallplus, wecho, "x")
  eq(ok3, false); eq(ok4, false)
  eq(e3, e4, "caller post-call guard error parity")
end

do
  -- Three-level strict nested call plus GC stress.
  local function leaf(a) return a * 2 end
  local wleaf = compiled(leaf)
  local leaf_ref = wleaf
  local function mid(a) return (leaf_ref(a)) + 1 end
  local wmid = compiled(mid)
  local mid_ref = wmid
  local function top(a) return (mid_ref(a)) * 3 end
  local wtop = compiled(top)
  xi.statsreset()
  eq(wtop(4), 27)
  local st = xi.stats()
  eq(st.fallbacks, 0)
  eq(st.midfallbacks, 0)
  eq(st.deopts, 0)
  eq(st.executed, 1)
  assert(st.xi_insns > 0)
  eq(wtop(-2), -9)
  for i = 1, 50 do
    eq(wtop(i), (i * 2 + 1) * 3)
    if i % 10 == 0 then collectgarbage("collect") end
  end
  collectgarbage("collect")
end

do
  -- Passing a caller-local table to a strict callee: callee may read it,
  -- caller keeps local provenance, returned table keeps the callee result.
  local function readfield(t, k) return t[k] end
  local wreadfield = compiled(readfield)
  local function call_with_local(f, a)
    local t = {}
    t.x = a
    return (f(t, "x"))
  end
  local wcall_local = compiled(call_with_local)
  local vals = { 1, -2.5, "s", true, false, { tag = 1 } }
  for i = 1, #vals do
    local v = vals[i]
    local r2 = wcall_local(wreadfield, v)
    local r1 = call_with_local(readfield, v)
    if type(v) == "table" then eq(r2, v); eq(r1, v)
    else sameval(r2, r1) end
  end

  local function maket(a)
    local t = {}
    t.x = a
    return t
  end
  local wmaket = compiled(maket)
  local function passthru(f, a) return (f(a)) end
  local wpass = compiled(passthru)
  local t = wpass(wmaket, "z")
  eq(type(t), "table"); eq(t.x, "z")

  local function bad_ret_write(f)
    local t = (f())
    t.x = "mut"
    return t
  end
  expect_reject(bad_ret_write, "write through CALL-returned table")
end

do
  -- Zero/one/many/nil-first callee results truncated by nested CALL to the
  -- first result (or nil for zero results); statement call drops all results.
  local function zero(a) local t = {}; t.x = a end
  local function one(a) return a end
  local function many(a) return a, a, a end
  local function nilfirst(a) return nil, a end
  local wzero = compiled(zero)
  local wone = compiled(one)
  local wmany = compiled(many)
  local wnilfirst = compiled(nilfirst)
  local function firstcall(f, a) return (f(a)) end
  local wfirst = compiled(firstcall)
  local vals = { 42, -1, "s", true, false, { q = 2 } }
  for i = 1, #vals do
    local v = vals[i]
    local function cmp(fo, fw)
      local o = firstcall(fo, v)
      local w = wfirst(fw, v)
      eq(w, o, "nested CALL truncated result")
    end
    cmp(zero, wzero)
    cmp(one, wone)
    cmp(many, wmany)
    cmp(nilfirst, wnilfirst)
  end

  local function callstmt(f, a)
    local t = {}
    t.x = a
    f(a)
    return t.x
  end
  local wstmt = compiled(callstmt)
  for i = 1, #vals do
    local v = vals[i]
    local o = callstmt(zero, v)
    local w = wstmt(wzero, v)
    eq(w, o, "statement CALL zero result")
    o = callstmt(one, v); w = wstmt(wone, v)
    eq(w, o, "statement CALL one result")
  end
end

do
  -- Nested call with multiple args and zero args; call via upvalue chain.
  local function add2(a, b) return a + b end
  local wadd = compiled(add2)
  local function call3(f, a, b, c) return (f(a, b, c)) end
  local wcall3 = compiled(call3)
  eq(wcall3(wadd, 2, 3, 99), 5)
  local function noargs() return 5 end
  local wnoargs = compiled(noargs)
  local function callnoarg(f) return (f()) end
  local wcallnoarg = compiled(callnoarg)
  eq(wcallnoarg(wnoargs), 5)
end

do
  -- Recursion through the wrapper upvalue hits the depth cap, aborts to the
  -- original caller, and still computes the exact result.
  local rec_ref
  local function rec(n)
    if n <= 0 then return 0 end
    return (rec_ref(n - 1)) + 1
  end
  local wrec = compiled(rec)
  rec_ref = wrec
  xi.statsreset()
  eq(wrec(20), 20)
  local st = xi.stats()
  eq(st.fallbacks, 0)
  eq(st.midfallbacks, 0)
  eq(st.deopts, 0)
  eq(st.executed, 1)
  eq(rec(20), 20)
  xi.statsreset()
  local ok, res = pcall(wrec, 200)
  eq(ok, true); eq(res, 200)
  st = xi.stats()
  assert(st.fallbacks > 0, "depth cap must abort/fallback")
  local ok2, res2 = pcall(rec, 200)
  eq(ok2, true); eq(res2, 200)
end

-- 4. M2 conservative rejection corpus: staged shapes outside the accepted
-- subset remain cleanly rejected without changing dumps.
do
  local function pair(a, b) return a + b, a - b end
  local function call_multi(f, a, b)
    local x, y = f(a, b)
    return x + y
  end
  expect_reject(call_multi, "CALL with fixed multiple results")
  eq(call_multi(pair, 5, 2), 10)

  local function callm(f, g, a)
    return (f(g(a)))
  end
  expect_reject(callm, "CALLM nested multiple-result argument")
  local function id(a) return a end
  local function plus1(a) return a + 1 end
  eq(callm(plus1, id, 4), 5)

  local function tailcall(f, a) return f(a) end
  expect_reject(tailcall, "tail call")
  eq(tailcall(plus1, 4), 5)

  local function callvar(f, ...) return f(...) end
  expect_reject(callvar, "vararg/tail call")

  local function bad_child(a)
    local function inner(x) return x + a end
    return inner(1)
  end
  expect_reject(bad_child, "child closure")
  eq(bad_child(2), 3)
end

-- 5. Dump compatibility with new upvalue and RETN shapes; verified IR is
-- never serialized into string.dump.
do
  local function ret2(a, b) return a, b end
  local d0 = string.dump(ret2)
  local wd = compiled(ret2)
  eq(string.dump(ret2), d0)
  local p = pack(wd(5, 6))
  eq(p.n, 2); eq(p[1], 5); eq(p[2], 6)
  local ld = assert(loadstring(d0))
  eq(string.dump(ld), d0)
  local wld = compiled(ld)
  local q = pack(wld(7, 8))
  eq(q.n, 2); eq(q[1], 7); eq(q[2], 8)
  eq(string.dump(ld), d0)

  local upv = 3
  local function upfn(a) return a + upv end
  local d1 = string.dump(upfn)
  local wu = compiled(upfn)
  eq(wu(4), 7)
  upv = 10
  eq(wu(4), 14)
  eq(string.dump(upfn), d1)

  -- Reloaded closures have nil upvalue cells; compile/read/fallback must stay
  -- safe, and debug.setupvalue updates the live cell read by GETUPVAL.
  local uval = 10
  local function upf(a) return a + uval end
  local d2 = string.dump(upf)
  local wupf = compiled(upf)
  eq(wupf(2), 12)
  eq(string.dump(upf), d2)
  local lu = assert(loadstring(d2))
  eq(string.dump(lu), d2)
  local wlu = compiled(lu)
  local ok1, e1 = pcall(lu, 2)
  local ok2, e2 = pcall(wlu, 2)
  eq(ok1, false); eq(ok2, false)
  eq(e1, e2, "loaded upvalue fallback error parity")
  assert(debug.setupvalue(lu, 1, 10))
  eq(lu(2), 12)
  eq(wlu(2), 12)
  eq(string.dump(lu), d2)
end

-- 6. Upvalue/GC lifetime under wrapper retention and incremental GC.
do
  collectgarbage("collect")
  local function maker(s)
    local val = { s }
    local function read() return val end
    local w = compiled(read)
    collectgarbage("collect")
    local r1 = w()
    eq(r1, val); eq(r1[1], s)
    val = { s .. "!" }
    collectgarbage("collect")
    local r2 = w()
    eq(r2[1], s .. "!")
    return w, val
  end
  local w, t = maker("a")
  for i = 1, 60 do
    collectgarbage("step")
    local r = w()
    eq(r, t)
    eq(r[1], "a!")
  end
  collectgarbage("collect")
  eq(w(), t)
end


-- 7. Additional accepted shapes: upvalues/calls through loops and PHIs,
-- branches with dynamic return counts, chained CALL-result callees, and
-- wrappers with distinct captured closures.
do
  xi.statsreset()
  local up = 1
  local function accum(n)
    local s = 0
    local i = 1
    while i <= n do
      s = s + up
      i = i + 1
    end
    return s
  end
  local wacc = compiled(accum)
  eq(wacc(4), 4)
  up = 3
  eq(wacc(4), 12)
  local st = xi.stats()
  eq(st.fallbacks, 0)
  eq(st.executed, 2)
  pcall_same(accum, wacc, "4")
  pcall_same(accum, wacc, {})

  up = "x"
  local ok1, e1 = pcall(accum, 3)
  local ok2, e2 = pcall(wacc, 3)
  eq(ok1, false); eq(ok2, false)
  eq(e1, e2, "upvalue loop arithmetic error parity")
end

do
  local function add2(a, b) return a + b end
  local wadd = compiled(add2)
  local function sumcall(f, n)
    local s = 0
    local i = 1
    while i <= n do
      s = s + (f(i, 1))
      i = i + 1
    end
    return s
  end
  local wsum = compiled(sumcall)
  xi.statsreset()
  eq(wsum(wadd, 4), 14) -- sum(i+1, i=1..4) = 14
  local st = xi.stats()
  eq(st.fallbacks, 0)
  eq(st.executed, 1)
  assert(st.xi_insns > 0)
  eq(wsum(wadd, 0), 0)

  local calls = 0
  local function target(a, b)
    calls = calls + 1
    return a + b
  end
  xi.statsreset()
  eq(wsum(target, 3), 9) -- non-wrapper abort on first loop iteration
  eq(calls, 3, "non-wrapper called once per original loop iteration")
  st = xi.stats()
  eq(st.fallbacks, 1)
  eq(st.midfallbacks, 1)
  eq(st.deopts, 1)
  eq(st.executed, 0)
end

do
  local function posit(a) return -a end
  local function negat(a) return a end
  local wp = compiled(posit)
  local wn = compiled(negat)
  local function choose(f, g, c, a)
    if c > 0 then
      return (f(a))
    else
      return (g(a))
    end
  end
  local wch = compiled(choose)
  eq(wch(wp, wn, 1, 5), -5)
  eq(wch(wp, wn, -1, 5), 5)
  eq(wch(wp, wn, 0, 7), 7)

  local function branchret(c, a, b)
    if c > 0 then
      return
    elseif c == 0 then
      return a
    else
      return a, b, a
    end
  end
  local wbr = compiled(branchret)
  local p = pack(wbr(1, 10, 20)); eq(p.n, 0)
  p = pack(wbr(0, 10, 20)); eq(p.n, 1); eq(p[1], 10)
  p = pack(wbr(-1, 10, 20)); eq(p.n, 3); eq(p[1], 10); eq(p[2], 20); eq(p[3], 10)
  samepack(pack(branchret(1, 10, 20)), pack(wbr(1, 10, 20)), "branch ret0")
  samepack(pack(branchret(0, 10, 20)), pack(wbr(0, 10, 20)), "branch ret1")
  samepack(pack(branchret(-1, 10, 20)), pack(wbr(-1, 10, 20)), "branch retn")
end

do
  -- A compiled function returning a wrapper through GETUPVAL, then chained
  -- CALL using that result as callee.
  local function add5(x) return x + 5 end
  local wadd5 = compiled(add5)
  local retslot = wadd5
  local function getwrap() return retslot end
  local wget = compiled(getwrap)
  local function callchain(getf, a)
    local f = (getf())
    return (f(a))
  end
  local wchain = compiled(callchain)
  xi.statsreset()
  eq(wchain(wget, 10), 15)
  local st = xi.stats()
  eq(st.fallbacks, 0)
  eq(st.executed, 1)
  assert(st.xi_insns > 0)

  local function gettwo() return retslot, 99 end
  local wgettwo = compiled(gettwo)
  local function callchain2(getf, a)
    local f = (getf())
    return (f(a))
  end
  local wchain2 = compiled(callchain2)
  eq(wchain2(wgettwo, 20), 25)
end

do
  -- Distinct wrapper closures with different upvalue cells passed as values.
  local function maker(k)
    local function f(a) return a * k end
    return compiled(f)
  end
  local w3 = maker(3)
  local w7 = maker(7)
  local function call2(f, a, b) return (f(a, b)) end
  local wcall2 = compiled(call2)
  local function call1(f, a) return (f(a)) end
  local wcall1 = compiled(call1)
  eq(wcall1(w3, 5), 15)
  eq(wcall1(w7, 5), 35)
  eq(wcall1(w3, 2), 6)
  eq(wcall1(w7, 2), 14)

  -- Callee upvalue read inside strict nested call.
  local k = 2
  local function scale(a) return a * k end
  local wscale = compiled(scale)
  local function callf(f, a) return (f(a)) end
  local wcallf = compiled(callf)
  eq(wcallf(wscale, 6), 12)
  k = 5
  eq(wcallf(wscale, 6), 30)
end

do
  -- Entry fallback of the outer caller precedes nested calls and keeps
  -- entry-fallback counter semantics (no midfallbacks/deopts/instructions).
  local function add2(a, b) return a + b end
  local wadd = compiled(add2)
  local function outer(f, a)
    local x = (f(a, 1))
    return x + a
  end
  local wouter = compiled(outer)
  xi.statsreset()
  eq(wouter(wadd, 2), 5)
  local st = xi.stats()
  eq(st.fallbacks, 0); eq(st.midfallbacks, 0); eq(st.executed, 1)
  xi.statsreset()
  pcall_same(outer, wouter, "x")
  local after = xi.stats()
  eq(after.fallbacks, 1, "outer entry fallback")
  eq(after.midfallbacks, 0)
  eq(after.deopts, 0)
  eq(after.executed, 0)
  eq(after.xi_insns, 0)
end


do
  -- Wide fixed RETN counts, including one repeated SSA value (exercises
  -- result-slot reservation beyond ndefs).
  local consts = {}
  for i = 1, 64 do consts[#consts + 1] = tostring(i) end
  local fc = assert(loadstring(
    "return function() return " .. table.concat(consts, ",") .. " end"))()
  local wfc = compiled(fc)
  local pc = pack(wfc())
  eq(pc.n, 64, "64 constant returns count")
  for i = 1, 64 do eq(pc[i], i, "64 constant return value") end
  samepack(pack(fc()), pack(wfc()), "64 constant returns")

  local reps = {}
  for i = 1, 64 do reps[i] = "a" end
  local fr = assert(loadstring(
    "return function(a) return " .. table.concat(reps, ",") .. " end"))()
  local wfr = compiled(fr)
  local v = { tag = 1 }
  local pr = pack(wfr(v))
  eq(pr.n, 64, "64 repeated returns count")
  for i = 1, 64 do eq(pr[i], v, "64 repeated return identity") end
end

do
  -- Fixed multi-return combining a strict nested one-result CALL with a
  -- normal value, plus live upvalue values in multiple returns.
  local function id(a) return a end
  local wid = compiled(id)
  local function retcall(f, a, b)
    return (f(a)), b
  end
  local wretcall = compiled(retcall)
  local p = pack(wretcall(wid, 5, "tail"))
  eq(p.n, 2); eq(p[1], 5); eq(p[2], "tail")
  samepack(pack(retcall(id, 5, "tail")), pack(wretcall(wid, 5, "tail")), "ret call")

  local u1, u2 = 11, 22
  local function retup() return u1, u2 end
  local wretup = compiled(retup)
  local q = pack(wretup())
  eq(q.n, 2); eq(q[1], 11); eq(q[2], 22)
  u1, u2 = "a", { z = 1 }
  q = pack(wretup())
  eq(q.n, 2); eq(q[1], "a"); eq(q[2], u2)
end
print("PASS xi_ssa_m2")
