-- XI-SSA M0 differential, rejection, dump/lifetime and JIT harness tests.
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

local function pack(...)
  return { n = select("#", ...), ... }
end

local function call_same(orig, wrap, ...)
  local r1 = pack(orig(...))
  local r2 = pack(wrap(...))
  eq(r2.n, r1.n, "result count")
  for i = 1, r1.n do
    if not sameval(r1[i], r2[i]) then
      error("result mismatch[" .. i .. "]: " .. tostring(r1[i]) .. " vs " .. tostring(r2[i]), 2)
    end
  end
end

local function pcall_same(orig, wrap, ...)
  local ok1, a = pcall(orig, ...)
  local ok2, b = pcall(wrap, ...)
  eq(ok2, ok1, "pcall status")
  if ok1 then
    if not sameval(a, b) then
      error("pcall result mismatch: " .. tostring(a) .. " vs " .. tostring(b), 2)
    end
  else
    eq(type(a), type(b), "error type")
    eq(a, b, "error message")
  end
end

eq(type(xi), "table")
eq(type(xi.compile), "function")
eq(type(xi.stats), "function")
eq(type(xi.statsreset), "function")
eq(type(xi._verify_selftest), "function")
eq(type(jitmod.xi), "table")
eq(jitmod.xi, xi, "jit.xi field shares require result")

-- Verifier negative selftest.
eq(xi._verify_selftest(), true)

-- 1. Accepted numeric/boolean functions, differential checks.
local function add(a, b) return a + b end
local function sub(a, b) return a - b end
local function mul(a, b) return a * b end
local function div(a, b) return a / b end
local function modf(a, b) return a % b end
local function unm(a) return -a end
local function eqf(a, b) return a == b end
local function nef(a, b) return a ~= b end
local function ltf(a, b) return a < b end
local function lef(a, b) return a <= b end
local function gtf(a, b) return a > b end
local function gef(a, b) return a >= b end
local function notf(a) return not a end
local function branch(a, b, c)
  local x = a * b
  if x < c then
    x = x + 1
  elseif x == c then
    x = -x
  else
    x = x - 1
  end
  return x
end
local function loop_sum(n)
  local s = 0
  local i = 0
  while i < n do
    s = s + i
    i = i + 1
  end
  return s
end
local function bool_local(a)
  local ok = true
  if a < 0 then ok = false end
  return ok
end
local function eqnil(a) return a == nil end
local function eqtrue(a) return a == true end
local function ret0() return end
local function noargs_num() return 42 end

local nan, inf = 0/0, 1/0
local numvals = {0, -0.0, 1, -1, 2, -2, 0.5, -0.5, 3.25, -7.5,
                 1e15, -1e15, 2^53, inf, -inf, nan, 1e-300, -1e-300}
local binfuncs = {add, sub, mul, div, modf, eqf, nef, ltf, lef, gtf, gef}
local binwraps = {}
for i = 1, #binfuncs do
  local w, err = xi.compile(binfuncs[i])
  assert(w, err)
  binwraps[i] = w
end
for i = 1, #binfuncs do
  local f, w = binfuncs[i], binwraps[i]
  for ai = 1, #numvals do
    for bi = 1, #numvals do
      call_same(f, w, numvals[ai], numvals[bi])
    end
  end
  -- extra args are ignored by both fixed-arg functions
  call_same(f, w, 7, -3, "extra", {})
  -- missing/non-number fixed args take fallback path; errors match original
  pcall_same(f, w, 1, "2")
  pcall_same(f, w, true, 2)
  pcall_same(f, w, 1, nil)
  pcall_same(f, w, 1)
end

do
  local w = assert(xi.compile(unm))
  for i = 1, #numvals do call_same(unm, w, numvals[i]) end
  call_same(unm, w, 2.5, 99, "x")
  pcall_same(unm, w, "2")
  pcall_same(unm, w)
end
do
  local w = assert(xi.compile(notf))
  for i = 1, #numvals do call_same(notf, w, numvals[i]) end
  pcall_same(notf, w, {})
end
do
  local w = assert(xi.compile(branch))
  call_same(branch, w, 2, 3, 6)
  call_same(branch, w, 2, 3, 5)
  call_same(branch, w, 2, 3, 7)
  call_same(branch, w, nan, 3, 6)
  call_same(branch, w, inf, 0, 6)
  pcall_same(branch, w, 2, "3", 6)
end
do
  local w = assert(xi.compile(loop_sum))
  for _, n in ipairs{0, 1, 2, 10, 100, -1, -5, 0.5, nan} do
    call_same(loop_sum, w, n)
  end
  call_same(loop_sum, w, 10, "extra")
  pcall_same(loop_sum, w, "10")
  pcall_same(loop_sum, w)
end
do
  local w = assert(xi.compile(bool_local))
  for _, a in ipairs{-1, 0, 1, -inf, inf, nan} do call_same(bool_local, w, a) end
  pcall_same(bool_local, w, "x")
end
do
  local w = assert(xi.compile(eqnil))
  call_same(eqnil, w, 0)
  call_same(eqnil, w, nan)
  pcall_same(eqnil, w, false)
end
do
  local w = assert(xi.compile(eqtrue))
  call_same(eqtrue, w, 1)
  call_same(eqtrue, w, 0)
  pcall_same(eqtrue, w, "true")
end
do
  local w = assert(xi.compile(ret0))
  eq(w(), nil)
  eq(w(1, 2, 3), nil)
end
do
  local w = assert(xi.compile(noargs_num))
  call_same(noargs_num, w)
  call_same(noargs_num, w, "ignored", {})
end

-- Stats: numeric-only calls execute XI with no fallback; non-number falls back.
do
  xi.statsreset()
  local s0 = xi.stats()
  eq(s0.compiled, 0); eq(s0.rejected, 0); eq(s0.fallbacks, 0)
  eq(s0.executed, 0); eq(s0.xi_insns, 0)
  local w = assert(xi.compile(add))
  local s1 = xi.stats()
  eq(s1.compiled, 1)
  eq(s1.executed, 0)
  eq(s1.fallbacks, 0)
  eq(w(2, 3), 5)
  local s2 = xi.stats()
  eq(s2.executed, 1)
  eq(s2.fallbacks, 0)
  eq(s2.xi_insns > 0, true)
  local insns = s2.xi_insns
  -- String "3" is non-number to the wrapper: fallback to original coercion.
  local ok, res = pcall(w, 2, "3")
  eq(ok, true); eq(res, 5)
  local s3 = xi.stats()
  eq(s3.executed, 1)
  eq(s3.fallbacks, 1)
  eq(s3.xi_insns, insns)
  -- Fallback errors match original and do not execute XI instructions.
  local ok2 = pcall(w, 2, {})
  eq(ok2, false)
  local s3b = xi.stats()
  eq(s3b.executed, 1); eq(s3b.fallbacks, 2); eq(s3b.xi_insns, insns)
  eq(w(4, 5), 9)
  local s4 = xi.stats()
  eq(s4.executed, 2)
  eq(s4.fallbacks, 2)
  xi.statsreset()
  local sr = xi.stats()
  eq(sr.compiled, 0); eq(sr.rejected, 0); eq(sr.fallbacks, 0)
  eq(sr.executed, 0); eq(sr.xi_insns, 0)
end

-- Repeated compile reuses attached immutable IR safely.
do
  xi.statsreset()
  local w1 = assert(xi.compile(mul))
  local w2 = assert(xi.compile(mul))
  eq(w1(6, 7), 42)
  eq(w2(-3, 5), -15)
  local s = xi.stats()
  eq(s.compiled, 2)
  eq(s.reused >= 1, true)
  -- original remains callable
  eq(mul(4, 8), 32)
end

-- 2. Conservative whitelist rejection corpus; original/dump unaffected.
local function expect_reject(f, name)
  local before = string.dump(f)
  local w, err = xi.compile(f)
  eq(w, nil, name .. ": compile should return nil")
  eq(type(err), "string", name .. ": missing error string")
  eq(string.dump(f), before, name .. ": dump changed on rejection")
  return err
end

XI_TEST_GLOBAL = 7
local up = 3
local function reject_call(a) return math.abs(a) end
local function reject_table(a) local t = {1, 2}; return a + #t end
local function reject_string(a) local s = "xy"; return a + #s end
local function reject_global(a) return a + XI_TEST_GLOBAL end
local function reject_upval(a) up = a; return a + up end
local function reject_vararg(...) return 1 end
local function pair(a, b) return a + b, a - b end
local function reject_multi(a, b) local x, y = pair(a, b); return x, y end
local reject_for = function(n) local s = 0; for i = 1, n do s = s + i end; return s end
local function reject_upclosure(a)
  local function inner(x) return x + 1 end
  return inner(a)
end

expect_reject(reject_call, "call")
expect_reject(reject_table, "table")
expect_reject(reject_string, "string")
expect_reject(reject_global, "global")
expect_reject(reject_upval, "upvalue write")
expect_reject(reject_vararg, "vararg")
expect_reject(reject_multi, "multiple call results")
expect_reject(reject_for, "for loop")
expect_reject(reject_upclosure, "child/closure")
eq(reject_call(-2), 2)
eq(reject_table(4), 6)
eq(reject_string(3), 5)
eq(reject_global(1), 8)
eq(reject_upval(1), 2)
eq(reject_vararg(9, 8, 7), 1)
local ma, mb = reject_multi(5, 2); eq(ma, 7); eq(mb, 3)
eq(reject_for(4), 10)
eq(reject_upclosure(9), 10)
-- non-function inputs return nil,error and do not throw
for _, v in ipairs{42, "x", {}, true} do
  local w, err = xi.compile(v)
  eq(w, nil); eq(type(err), "string")
end
local w, err = xi.compile(nil)
eq(w, nil); eq(type(err), "string")

-- 3. string.dump identical before/after compile; reload and compile reloaded.
do
  local function dumpfn(a, b) return a * b + 1 end
  local d0 = string.dump(dumpfn)
  local w = assert(xi.compile(dumpfn))
  local d1 = string.dump(dumpfn)
  eq(d1, d0, "dump changed after XI attach")
  local r = assert(loadstring(d0))
  eq(r(3, 4), 13)
  local wr = assert(xi.compile(r))
  eq(wr(5, 6), 31)
  eq(w(2, 2), 5)
  eq(string.dump(r), d0, "dump stable after reload compile")
end

-- 4. Fallback errors, pcall, GC/lifetime stress.
do
  local function addf(a, b) return a + b end
  local w = assert(xi.compile(addf))
  pcall_same(addf, w, 1, nil)
  pcall_same(addf, w, {}, 1)
  local ok, res = pcall(function() return w(10, 20) end)
  eq(ok, true); eq(res, 30)
  local ok2, e2 = pcall(function() return w(10, "x") end)
  eq(ok2, false); eq(type(e2), "string")
  -- wrapper survives pcall/error unwinds
  eq(w(11, 22), 33)
end
do
  collectgarbage("collect")
  local function stress(a) return a + 1 end
  for i = 1, 200 do
    local w = assert(xi.compile(stress))
    eq(w(i), i + 1)
    if i % 25 == 0 then collectgarbage("collect") end
  end
  for i = 1, 80 do
    local f = assert(loadstring("return function(a) return a + 1 end"))()
    local w = assert(xi.compile(f))
    eq(w(i), i + 1)
    if i % 20 == 0 then collectgarbage("collect") end
  end
  collectgarbage("collect")
  local function stable(a) return a % 3 end
  local w1 = assert(xi.compile(stable))
  local w2 = assert(xi.compile(stable))
  for i = -20, 20 do sameval(w1(i), w2(i)) end
  collectgarbage("collect")
  eq(w2(-7), stable(-7))
end

-- 5. Hot callers with wrapper under JIT-on and -joff must match.
do
  local function hot_math(a, b)
    local x = a * 2
    if x < b then
      x = x + b
    else
      x = x - b
    end
    local i = 0
    while i < 3 do
      x = x + i
      i = i + 1
    end
    return x
  end
  local hw = assert(xi.compile(hot_math))
  local function drive(f, n)
    local acc = 0
    for i = 1, n do
      acc = acc + f(i, i * 3 + 1)
    end
    return acc
  end
  local a = drive(hot_math, 20000)
  local b = drive(hw, 20000)
  if not samenum(a, b) then
    error("hot wrapper mismatch: " .. tostring(a) .. " vs " .. tostring(b))
  end
  local function drive_orig(n)
    local acc = 0
    for i = 1, n do acc = acc + hot_math(i, i * 3 + 1) end
    return acc
  end
  local function drive_wrap(n)
    local acc = 0
    for i = 1, n do acc = acc + hw(i, i * 3 + 1) end
    return acc
  end
  local a2 = drive_orig(20000)
  local b2 = drive_wrap(20000)
  if not samenum(a2, b2) then
    error("direct hot wrapper mismatch: " .. tostring(a2) .. " vs " .. tostring(b2))
  end
  -- fallback inside a hot caller
  local function drive_mixed(f, n)
    local acc = 0
    for i = 1, n do
      acc = acc + f(i, (i % 5 == 0) and "bad" or (i * 2 + 1))
    end
    return acc
  end
  xi.statsreset()
  local ok1, m1 = pcall(drive_mixed, hot_math, 5000)
  local ok2, m2 = pcall(drive_mixed, hw, 5000)
  eq(ok2, ok1)
  if ok1 then
    if not sameval(m1, m2) then
      error("mixed hot mismatch: " .. tostring(m1) .. " vs " .. tostring(m2))
    end
  else
    eq(m2, m1, "mixed hot error message")
  end
  local st = xi.stats()
  eq(st.fallbacks > 0, true)
  eq(st.executed > 0, true)
end

-- Dual-number mixed integer/constant arithmetic (ARM64 LJ_DUALNUM): proto
-- numeric constants that fit int32 are integer TValues; preserving that
-- subtype in XI keeps sign-of-zero and integer arithmetic identical to VM.
do
  local function c_mul_neg1(a) return a * -1 end
  local function c_mul_zero(a) return a * 0 end
  local function c_mod_neg1(a) return a % -1 end
  local function c_unm(a) return -a end
  local function c_add1(a) return a + 1 end
  local function c_sub2(a) return a - 2 end
  local fns = {c_mul_neg1, c_mul_zero, c_mod_neg1, c_unm, c_add1, c_sub2}
  local vals = {0, 1, -1, 2147483647, -2147483648, -0.0, 0.5}
  for _, fn in ipairs(fns) do
    local w = assert(xi.compile(fn))
    for _, v in ipairs(vals) do
      call_same(fn, w, v)
    end
  end
end

print("PASS xi_ssa_m0")
