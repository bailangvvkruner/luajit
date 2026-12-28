-- Independent verifier-authored deterministic differential/edge harness for
-- LuaJIT v3 XI-SSA M5 (acyclic body control flow, branch diamonds/PHI merges,
-- short-circuit scalar conditions, numeric/boolean scalars, read-only raw
-- table loads). Not derived from test/v3/xi_ssa_m5.lua or any implementation
-- helper. Pure Lua 5.1/LuaJIT syntax. Every semantic target is loaded twice
-- from the same source string: wrapper via xi.jit.compile, oracle via jit.off.
-- Output is deterministic and identical under default JIT and -joff.
--
-- M7 lift: verifier-owned active API message constants are updated to the
-- M7 contract (coord/x64/m7_plan.md sections 2/5/6). Old M5/M6 widened shapes
-- remain exercised positively below; all remaining rejection/differential
-- coverage is preserved, with the initial loaded-string arithmetic outcome
-- lifted to the pre-registered M7 accepted-trace gate.

local xi = require("jit.xi")
local jitmod = require("jit")
local ju = require("jit.util")
local bit = require("bit")
local unpack_fn = unpack or table.unpack

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
local jit_on = jitmod.status()

local M5_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local PROTO_ERR = "prototype has unsupported flags for M8 JIT"

local checks, failures = 0, 0
local printed_fail = 0
local function verify(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    if printed_fail < 120 then
      printed_fail = printed_fail + 1
      print("FAIL " .. tostring(label))
    end
  end
  return cond
end

local function same(got, want, label)
  return verify(got == want, label .. " (got " .. tostring(got) ..
                                 ", want " .. tostring(want) .. ")")
end

local function load_fresh(src)
  return assert(loadstring(src))()
end

local function arglist(...)
  return { n = select("#", ...), ... }
end

local function packret(...)
  return { n = select("#", ...), ... }
end

local function repr(v)
  local t = type(v)
  if t == "number" then
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" end
    if v == -math.huge then return "-inf" end
    if v == 0 and 1 / v < 0 then return "-0" end
    return string.format("%.17g", v)
  elseif t == "string" then
    return string.format("%q", v)
  elseif t == "table" then
    return "<table>"
  elseif t == "function" then
    return "<function>"
  elseif t == "nil" or t == "boolean" then
    return tostring(v)
  end
  return "<" .. t .. ">"
end

local function invoke_capture(fn, args)
  local r = packret(pcall(fn, unpack_fn(args, 1, args.n)))
  local parts = {}
  for i = 1, r.n do parts[i] = repr(r[i]) end
  return table.concat(parts, "|")
end

local function dump_bytes(fn)
  return string.dump(fn)
end

local function bc_list(fn)
  local out = {}
  for pc = 0, 511 do
    local ins = ju.funcbc(fn, pc)
    if ins == nil then break end
    out[pc + 1] = ins
  end
  return out
end

local function bc_op(ins)
  return ins and bit.band(ins, 0xff) or -1
end

local function bc_same(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end

local function m2_snapshot()
  local s = xi.stats()
  return { compiled = s.compiled, rejected = s.rejected,
           fallbacks = s.fallbacks, executed = s.executed,
           xi_insns = s.xi_insns, reused = s.reused,
           midfallbacks = s.midfallbacks, deopts = s.deopts }
end

local function m2_same(a, b)
  for k, v in pairs(a) do
    if b[k] ~= v then return false, k end
  end
  return true
end

local function jit_snapshot()
  local s = xi.jit.stats()
  verify(type(s) == "table", "jit.stats table")
  for _, k in ipairs({ "compile_attempts", "compile_rejections",
                       "trace_built", "trace_aborts" }) do
    local v = s[k]
    verify(type(v) == "number" and v >= 0 and v == math.floor(v),
           "jit.stats field " .. k)
  end
  return { compile_attempts = s.compile_attempts,
           compile_rejections = s.compile_rejections,
           trace_built = s.trace_built, trace_aborts = s.trace_aborts }
end

local function trace_link_check(fn, label, want_trace, allow_clean)
  local trace = ju.funcinfo(fn).trace
  if want_trace then
    if jit_on then
      if allow_clean then
        -- trace == 0 is a clean no-trace candidate; later stats/patch checks
        -- verify that it was an abort/blacklist (or bytecode-stable) path.
        verify(type(trace) == "number" and trace >= 0,
               label .. " trace id nonnegative or clean no-trace")
        local link_ok = (trace == 0)
        if trace > 0 then
          local ti = ju.traceinfo(trace)
          link_ok = type(ti) == "table" and ti.linktype == "loop" and
                    ti.link == trace
        end
        verify(link_ok, label .. " loop-linked root trace if built")
      else
        verify(trace > 0, label .. " root trace attached")
        local link_ok = false
        if trace > 0 then
          local ti = ju.traceinfo(trace)
          link_ok = type(ti) == "table" and ti.linktype == "loop" and
                    ti.link == trace
        end
        verify(link_ok, label .. " loop-linked root trace")
      end
    else
      same(trace, 0, label .. " -joff no trace")
      verify(not jit_on, label .. " -joff mode")
    end
  else
    verify(type(trace) == "number", label .. " trace id numeric")
    verify(trace >= 0, label .. " trace id nonnegative")
  end
  return trace
end

jitmod.off(verify)
jitmod.off(same)
jitmod.off(load_fresh)
jitmod.off(arglist)
jitmod.off(packret)
jitmod.off(repr)
jitmod.off(invoke_capture)
jitmod.off(dump_bytes)
jitmod.off(bc_list)
jitmod.off(bc_op)
jitmod.off(bc_same)
jitmod.off(m2_snapshot)
jitmod.off(m2_same)
jitmod.off(jit_snapshot)
jitmod.off(trace_link_check)

local function check_patch(fn, bc_before, label, trace, expect_trace, allow_clean)
  local after = bc_list(fn)
  if jit_on and trace == 0 and allow_clean then
    -- Clean no-trace path for dynamic boolean carry: no trace is attached and
    -- the only permitted bytecode mutation is LuaJIT's standard penalty
    -- blacklist BC_LOOP -> BC_ILOOP (never BC_JLOOP).
    local changed = {}
    for i = 1, #bc_before do
      if after[i] ~= bc_before[i] then changed[#changed + 1] = i end
    end
    local clean_ok = false
    if #changed == 0 then
      clean_ok = bc_same(after, bc_before)
    elseif #changed == 1 and #after == #bc_before then
      local oldop = bc_op(bc_before[changed[1]])
      local newop = bc_op(after[changed[1]])
      clean_ok = oldop == 85 and newop == 86 and
                 #after > 0 and after[#after] == bc_before[#after]
    end
    verify(#changed <= 1, label .. " clean no-trace at most one patch")
    verify(#changed == 0 or
           (bc_op(bc_before[changed[1]]) == 85 and
            bc_op(after[changed[1]]) == 86),
           label .. " clean no-trace patch if any is BC_LOOP->BC_ILOOP")
    verify(clean_ok, label .. " clean no-trace bytecode state valid")
  elseif jit_on and (trace > 0 or expect_trace) then
    local changed = {}
    for i = 1, #bc_before do
      if after[i] ~= bc_before[i] then changed[#changed + 1] = i end
    end
    verify(#changed == 1, label .. " exactly one bytecode patch")
    if #changed == 1 then
      local oldop = bc_op(bc_before[changed[1]])
      local newop = bc_op(after[changed[1]])
      same(oldop, 85, label .. " patch old op BC_LOOP")
      same(newop, 87, label .. " patch new op BC_JLOOP")
    else
      verify(false, label .. " patch old op BC_LOOP")
      verify(false, label .. " patch new op BC_JLOOP")
    end
  else
    verify(bc_same(after, bc_before), label .. " bytecode unchanged")
    verify(#after == #bc_before, label .. " bytecode length unchanged")
    verify(#after > 0 and after[#after] == bc_before[#after],
           label .. " last bytecode unchanged")
  end
end
jitmod.off(check_patch)

local function warm_until(fn, w, args, min_calls, expect_trace)
  local limit = (jit_on and expect_trace) and 12000 or min_calls
  for i = 1, limit do
    local r = packret(pcall(w, unpack_fn(args, 1, args.n)))
    if not r[1] then return false, r[2] end
    if jit_on and expect_trace and i >= min_calls and i % 20 == 0 and
       ju.funcinfo(fn).trace > 0 then
      return true
    end
  end
  return true
end
jitmod.off(warm_until)

local function compile_checked(f, label, j0, m2_0, bc0, dump0)
  local w, err = xi.jit.compile(f)
  verify(w ~= nil and err == nil, label .. " compile: " .. tostring(err))
  if not w then return nil end
  same(jit_snapshot().compile_attempts, j0.compile_attempts + 1,
       label .. " compile attempts")
  same(jit_snapshot().compile_rejections, j0.compile_rejections,
       label .. " compile not rejected")
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, label .. " compile leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
  verify(bc_same(bc_list(f), bc0), label .. " compile bytecode untouched")
  verify(dump_bytes(f) == dump0, label .. " compile dump stable")
  return w
end
jitmod.off(compile_checked)

local function run_family(label, src, warm_args, tests, expect_trace, allow_clean)
  local f = load_fresh(src)
  local bc0, dump0 = bc_list(f), dump_bytes(f)
  local m2_0 = m2_snapshot()
  local j0 = jit_snapshot()
  local w = compile_checked(f, label, j0, m2_0, bc0, dump0)
  if not w then return end
  local oracle = load_fresh(src)
  jitmod.off(oracle)
  local warmed, werr = warm_until(f, w, warm_args, 150, expect_trace)
  verify(warmed, label .. " warmup succeeds" ..
                (werr and (" (" .. tostring(werr) .. ")") or ""))
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, label .. " warming leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
  verify(dump_bytes(f) == dump0, label .. " string.dump stable before trace")
  local trace = trace_link_check(f, label, expect_trace, allow_clean)
  check_patch(f, bc0, label, trace, expect_trace, allow_clean)
  if jit_on and expect_trace then
    if allow_clean then
      local js1 = jit_snapshot()
      local stats_ok
      if trace > 0 then
        stats_ok = js1.trace_built > j0.trace_built and
                   js1.trace_aborts >= j0.trace_aborts
      else
        stats_ok = js1.trace_built == j0.trace_built and
                   js1.trace_aborts > j0.trace_aborts
      end
      verify(stats_ok, label .. " XI trace stats truthful")
    else
      verify(jit_snapshot().trace_built > j0.trace_built,
             label .. " XI trace build counted")
    end
  end
  if not jit_on and expect_trace then
    same(jit_snapshot().trace_built, j0.trace_built,
         label .. " -joff no XI trace built")
  end
  for i = 1, #tests do
    local got = invoke_capture(w, tests[i])
    local want = invoke_capture(oracle, tests[i])
    verify(got == want, label .. "[" .. i .. "] got " .. got ..
                        " want " .. want)
    print("CASE\t" .. label .. "\t" .. i .. "\t" .. got)
  end
  for i = #tests, math.max(1, #tests - 2), -1 do
    local got = invoke_capture(w, tests[i])
    local want = invoke_capture(oracle, tests[i])
    verify(got == want, label .. " repeat[" .. i .. "] got " .. got ..
                        " want " .. want)
  end
end
jitmod.off(run_family)

-- ---------------------------------------------------------------------------
-- 1. API/selftest/stats isolation and exact basic rejection contract
-- ---------------------------------------------------------------------------
do
  verify(type(xi.jit) == "table", "xi.jit table")
  verify(type(xi.jit.compile) == "function", "xi.jit.compile function")
  verify(type(xi.jit.stats) == "function", "xi.jit.stats function")
  verify(type(xi.jit.statsreset) == "function", "xi.jit.statsreset function")
  verify(jitmod.xi == xi and jitmod.xi.jit == xi.jit, "jit.xi identity")
  verify(xi._verify_selftest() == true, "verifier selftest")

  xi.statsreset()
  xi.jit.statsreset()
  local z = jit_snapshot()
  same(z.compile_attempts, 0, "reset attempts")
  same(z.compile_rejections, 0, "reset rejections")
  same(z.trace_built, 0, "reset trace_built")
  same(z.trace_aborts, 0, "reset trace_aborts")

  local m2_0 = m2_snapshot()
  local bad = {
    { xi.jit.compile(42), "expected a Lua function", "number arg" },
    { xi.jit.compile(print), "expected a Lua function", "C function arg" },
    { xi.jit.compile(), "expected a Lua function", "missing arg" }
  }
  for _, c in ipairs(bad) do
    local w, err = c[1], c[2]
    verify(w == nil, "API reject " .. c[3] .. " nil")
    same(err, c[2], "API reject " .. c[3] .. " message")
  end
  local s0 = jit_snapshot()
  same(s0.compile_attempts, 3, "API rejection attempts")
  same(s0.compile_rejections, 3, "API rejection count")
  same(s0.trace_built, 0, "API rejection no build")
  same(s0.trace_aborts, 0, "API rejection no abort")
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, "API rejection leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))

  xi.jit.statsreset()
  local f = load_fresh([[return function(n) local i=0 local s=0
    while i<n do s=s+i i=i+1 end return s end]])
  local w = assert(xi.jit.compile(f))
  xi.statsreset()
  same(jit_snapshot().compile_attempts, 1, "M2 reset preserves jit attempts")
  xi.jit.statsreset()
  same(m2_snapshot().compiled, 0, "JIT reset preserves M2 compiled")
  same(m2_snapshot().rejected, 0, "JIT reset preserves M2 rejected")
  same(w(4), 6, "numeric baseline result")
end

-- ---------------------------------------------------------------------------
-- 2. Accepted M5 families: numeric baseline, branch diamonds/PHI merges,
-- boolean scalars/PHIs/NOT, short-circuit header/body, nested/sequential CFG
-- ---------------------------------------------------------------------------
local function mk(over, nils)
  local t = { a = 2, b = 3, x = 2, y = 3, z = 4,
              [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, [5] = 6 }
  if over then for k, v in pairs(over) do t[k] = v end end
  if nils then for _, k in ipairs(nils) do t[k] = nil end end
  return t
end
jitmod.off(mk)
do
  local src = [[return function(n)
    local i = 0 local s = 0
    while i < n do s = s + i i = i + 1 end
    return s, i, n
  end]]
  run_family("numeric_baseline", src, arglist(5), {
    arglist(0), arglist(1), arglist(6), arglist(3.5), arglist(-3),
    arglist(0 / 0), arglist("5"), arglist(true), arglist(nil), arglist(),
    arglist(6, 99, "extra")
  }, true)

  local dsrc = [[return function(t, n, a, c)
    local i = 0
    local s = 0
    while i < n do
      local x
      if a > 0 then
        x = t.a + t[i] + t[1]
      else
        x = t.b * t[1] + c
      end
      s = s + x
      i = i + 1
    end
    return s, i
  end]]
  run_family("body_diamond_numeric_phi", dsrc,
    arglist(mk(), 4, 1, 5), {
      arglist(mk(), 4, 1, 5),
      arglist(mk(), 0, 1, 5),
      arglist(mk(), 1, 1, 5),
      arglist(mk(), 5, 1, 5),
      arglist(mk(), 3.5, 1, 5),
      arglist(mk(), -2, 1, 5),
      arglist(mk(), "4", 1, 5),
      arglist(mk(), true, 1, 5),
      arglist(mk(), nil, 1, 5),
      arglist(mk(), 4, 1, 5, 99, "extra"),
      arglist(mk(), 4, 0, 5),
      arglist(mk(), 4, -5, 5),
      arglist(mk(), 4, 0 / 0, 5),
      arglist(mk(), 4, -0.0, 5),
      arglist(mk(), 4, "2", 5),
      arglist(mk(), 4, true, 5),
      arglist(mk(), 4, nil, 5),
      arglist(mk(), 4, 1, 0 / 0),
      arglist(mk(), 4, 1, math.huge),
      arglist(mk(), 4, 1, -0.0),
      arglist(mk(), 4, 1, "5"),
      arglist(mk(), 4, 1, "bad"),
      arglist(mk(), 4, 1, nil),
      arglist(mk(), 4, 1, true),
      arglist(mk(), 4, 1, {}),
      arglist(mk({ a = 0 / 0 }), 4, 1, 5),
      arglist(mk({ a = math.huge }), 4, -1, 5),
      arglist(mk({ a = -0.0 }), 4, 1, 5),
      arglist(mk({ a = "2" }), 4, 1, 5),
      arglist(mk({ a = "bad" }), 4, 1, 5),
      arglist(mk({ a = nil }), 4, 1, 5),
      arglist(mk({ a = true }), 4, 1, 5),
      arglist(mk({ a = {} }), 4, 1, 5),
      arglist(mk({ b = "2" }), 4, -1, 5),
      arglist(mk({ b = "bad" }), 4, -1, 5),
      arglist(mk({ b = 0 / 0 }), 4, -1, 5),
      arglist(mk({ b = math.huge }), 4, -1, 5),
      arglist(mk({ b = -math.huge }), 4, -1, 5),
      arglist(mk({ b = -0.0 }), 4, -1, 5),
      arglist(mk({ b = nil }), 4, -1, 5),
      arglist(mk({ b = true }), 4, -1, 5),
      arglist(mk({ b = {} }), 4, -1, 5),
      arglist(mk({ [1] = "2" }), 4, 1, 5),
      arglist(mk({ [1] = "bad" }), 4, 1, 5),
      arglist(mk({ [1] = nil }), 4, 1, 5),
      arglist(mk({ [1] = 0 / 0 }), 4, 1, 5),
      arglist(mk({ [1] = math.huge }), 4, 1, 5),
      arglist(mk({ [1] = -0.0 }), 4, 1, 5),
      arglist(mk({ [1] = true }), 4, 1, 5),
      arglist(mk({ [1] = {} }), 4, 1, 5),
      arglist(nil, 4, 1, 5)
    }, true)

  local ssrc = [[return function(t, n, a)
    local i = 0
    local s = 0
    while i < n do
      local x = i
      if a > 0 then x = x + t[1] end
      s = s + x
      i = i + 1
    end
    return s, i
  end]]
  run_family("single_arm_phi", ssrc,
    arglist(mk(), 4, 1), {
      arglist(mk(), 4, 1), arglist(mk(), 0, 1),
      arglist(mk(), 1, 1), arglist(mk(), 3.5, 1),
      arglist(mk(), -1, 1), arglist(mk(), "4", 1),
      arglist(mk(), nil, 1), arglist(mk(), true, 1),
      arglist(mk(), 4, 0), arglist(mk(), 4, -1),
      arglist(mk(), 4, 0.5), arglist(mk(), 4, 0 / 0),
      arglist(mk(), 4, "1"), arglist(mk(), 4, "bad"),
      arglist(mk(), 4, nil), arglist(mk(), 4, true),
      arglist(mk(), 4, {}), arglist(mk({ [1] = "2" }), 3, 1),
      arglist(mk({ [1] = "bad" }), 3, 1),
      arglist(mk({ [1] = nil }), 3, 1),
      arglist(mk({ [1] = 0 / 0 }), 3, 1),
      arglist(mk({ [1] = math.huge }), 3, 1),
      arglist(mk({ [1] = true }), 3, 1),
      arglist({ [1] = 2 }, 3, 1), arglist(nil, 3, 1)
    }, true)

  local bsrc = [[return function(t, n, a)
    local i = 0
    local hits = 0
    local b = true
    while i < n do
      if a > 0 then
        b = true
      else
        b = false
      end
      if b then
        hits = hits + t.x + t[1]
      else
        hits = hits - 1
      end
      i = i + 1
    end
    return hits, b, i
  end]]
  run_family("boolean_phi_diamond", bsrc,
    arglist(mk(), 4, 1), {
      arglist(mk(), 4, 1),
      arglist(mk(), 0, 1),
      arglist(mk(), 4, 0),
      arglist(mk(), 4, -1),
      arglist(mk(), 4, 0 / 0),
      arglist(mk(), 4, -0.0),
      arglist(mk(), 4, "1"),
      arglist(mk(), 4, true),
      arglist(mk(), 4, nil),
      arglist(mk({ x = 0 / 0 }), 4, 1),
      arglist(mk({ x = math.huge }), 4, 1),
      arglist(mk({ x = -0.0 }), 4, 1),
      arglist(mk({ x = "2" }), 4, 1),
      arglist(mk({ x = "bad" }), 4, 1),
      arglist(mk({ x = nil }), 4, 1),
      arglist(mk({ x = true }), 4, 1),
      arglist(mk({ x = {} }), 4, 1),
      arglist(mk({ [1] = "bad" }), 4, 1),
      arglist(mk({ [1] = nil }), 4, 1),
      arglist({ x = 2 }, 4, 1), arglist(nil, 4, 1),
      arglist(mk(), "4", 1), arglist(mk(), true, 1)
    }, true)

  local nsrc = [[return function(t, n, a)
    local i = 0
    local s = 0
    local b = true
    while i < n do
      if a > 0 then b = true else b = false end
      if not b then
        s = s + t[1]
      else
        s = s - t[1]
      end
      i = i + 1
    end
    return s, b, i
  end]]
  run_family("boolean_not_phi_branch", nsrc, arglist(mk(), 4, 1), {
    arglist(mk(), 0, 1), arglist(mk(), 1, 1), arglist(mk(), 2, 1),
    arglist(mk(), 5, 1), arglist(mk(), 3.5, 1), arglist(mk(), -1, 1),
    arglist(mk(), 0 / 0, 1), arglist(mk(), "4", 1),
    arglist(mk(), true, 1), arglist(mk(), nil, 1),
    arglist(mk(), 5, 0), arglist(mk(), 3, -1),
    arglist(mk(), 3, 0 / 0), arglist(mk(), 3, "1"),
    arglist(mk(), 3, "bad"), arglist(mk(), 3, nil),
    arglist(mk(), 3, true), arglist(mk(), 3, {}),
    arglist(mk({ [1] = "2" }), 3, 1),
    arglist(mk({ [1] = "bad" }), 3, 1),
    arglist(mk({ [1] = 0 / 0 }), 3, 1),
    arglist(mk({ [1] = nil }), 3, 1),
    arglist({ [1] = 2 }, 3, 1), arglist(nil, 3, 1)
  }, true)

  local hasrc = [[return function(n, lim)
    local i = 0
    local s = 0
    while i < n and lim > i do
      s = s + i
      i = i + 1
    end
    return s, i
  end]]
  run_family("header_short_circuit_and", hasrc,
    arglist(6, 10), {
      arglist(6, 10), arglist(0, 10), arglist(1, 10),
      arglist(3.5, 10), arglist(-2, 10), arglist(0 / 0, 10),
      arglist(6, 6), arglist(6, 3), arglist(6, 0), arglist(6, -1),
      arglist(6, 3.5), arglist(6, 0 / 0), arglist(6, -math.huge),
      arglist(6, "4"), arglist(6, true), arglist(6, nil),
      arglist(6), arglist(nil, 10),
      arglist("6", 10), arglist(true, 10), arglist(nil, 10)
    }, true)

  local horsrc = [[return function(n, lim)
    local i = 0
    local s = 0
    while i < n or i < lim do
      s = s + i
      i = i + 1
    end
    return s, i
  end]]
  run_family("header_short_circuit_or", horsrc, arglist(2, 5), {
    arglist(2, 5), arglist(5, 2), arglist(0, 0), arglist(0, 5),
    arglist(3.5, 2), arglist(-2, -5), arglist(0 / 0, 0 / 0),
    arglist(0 / 0, 3), arglist(3, -math.huge), arglist(2, 4),
    arglist(2, 0 / 0), arglist("3", 5), arglist(true, 5),
    arglist(3, "5"), arglist(3, nil), arglist(3, true),
    arglist(nil, 3), arglist(3, 4, 88)
  }, true)

  local hbsrc = [[return function(t, n, a, b, c)
    local i = 0
    local s = 0
    while i < n do
      local x
      if a > 0 and b > 0 then
        x = t.a + t[1] + t[i]
      elseif c > 0 or a > 0 then
        x = t.b - t[1]
      else
        x = t.z * t[1]
      end
      s = s + x
      i = i + 1
    end
    return s, i
  end]]
  run_family("body_short_circuit_and_or", hbsrc,
    arglist(mk(), 4, 1, 1, 0), {
      arglist(mk(), 4, 1, 1, 0),
      arglist(mk(), 0, 1, 1, 0),
      arglist(mk(), 4, 0, 1, 0),
      arglist(mk(), 4, 1, 0, 0),
      arglist(mk(), 4, 0, 0, 0),
      arglist(mk(), 4, -1, 0, 1),
      arglist(mk(), 4, -1, 0, -1),
      arglist(mk(), 4, 0 / 0, 1, 0),
      arglist(mk(), 4, 1, 0 / 0, 0),
      arglist(mk(), 4, 1, 1, 0 / 0),
      arglist(mk(), 4, 0 / 0, 0 / 0, 0 / 0),
      arglist(mk(), 4, "1", 1, 0),
      arglist(mk(), 4, 1, "1", 0),
      arglist(mk(), 4, 1, 1, nil),
      arglist(mk({ a = 0 / 0 }), 4, 1, 1, 0),
      arglist(mk({ b = math.huge }), 4, 1, 1, 0),
      arglist(mk({ z = -0.0 }), 4, -1, 0, -1),
      arglist(mk({ a = "2" }), 4, 1, 1, 0),
      arglist(mk({ a = "bad" }), 4, 1, 1, 0),
      arglist(mk({ b = nil }), 4, 1, 1, 0),
      arglist(mk({ z = true }), 4, -1, 0, -1),
      arglist(mk({ [1] = "2" }), 4, 1, 1, 0),
      arglist(mk({ [1] = "bad" }), 4, 1, 1, 0),
      arglist(mk({ [1] = nil }), 4, 1, 1, 0),
      arglist({ a = 2, b = 3, z = 4, [0] = 1, [1] = 2 }, 3, -1, 0, -1),
      arglist(nil, 4, 1, 1, 0),
      arglist(mk(), "4", 1, 1, 0)
    }, true)

  local ndsrc = [[return function(t, n, a, b)
    local i = 0
    local s = 0
    while i < n do
      local x
      if a > 0 then
        if b > 0 then
          x = t.x + t[1]
        else
          x = t.y - t[1]
        end
      else
        x = t.z * t[1]
      end
      s = s + x
      i = i + 1
    end
    return s, i
  end]]
  run_family("nested_diamond_phi", ndsrc,
    arglist(mk(), 4, 1, 1), {
      arglist(mk(), 4, 1, 1),
      arglist(mk(), 0, 1, 1),
      arglist(mk(), 4, 1, -1),
      arglist(mk(), 4, 0, 1),
      arglist(mk(), 4, -1, 1),
      arglist(mk(), 4, 0 / 0, 1),
      arglist(mk(), 4, 1, 0 / 0),
      arglist(mk(), 4, "1", 1),
      arglist(mk(), 4, 1, nil),
      arglist(mk(), 4, true, 1),
      arglist(mk(), 4, 1, true),
      arglist(mk({ x = "2" }), 4, 1, 1),
      arglist(mk({ y = "bad" }), 4, 1, -1),
      arglist(mk({ z = 0 / 0 }), 4, -1, 1),
      arglist(mk({ [1] = "bad" }), 4, -1, 1),
      arglist(mk({ [1] = nil }), 4, 1, 1),
      arglist(nil, 4, 1, 1),
      arglist(mk(), 3.5, 1, 1),
      arglist(mk(), "4", 1, 1)
    }, true)

  local tlsrc = [[return function(t, n, a)
    local i = 0
    local s = 0
    while i < n do
      if a > 0 then
        s = s + t.a + t[1]
      else
        s = s + t.b + t[1]
      end
      i = i + 1
    end
    return s, i
  end]]
  run_family("table_loads_in_arms", tlsrc,
    arglist(mk(), 4, 1), {
      arglist(mk(), 4, 1),
      arglist(mk(), 0, 1),
      arglist(mk(), 4, -1),
      arglist(mk({ b = 0 / 0 }), 4, -1),
      arglist(mk({ a = 0 / 0 }), 4, 1),
      arglist(mk({ a = math.huge }), 4, 1),
      arglist(mk({ a = -0.0 }), 4, 1),
      arglist(mk({ a = "2" }), 4, 1),
      arglist(mk({ a = "bad" }), 4, 1),
      arglist(mk({ a = nil }), 4, 1),
      arglist(mk({ a = true }), 4, 1),
      arglist(mk({ a = {} }), 4, 1),
      arglist(mk({ b = "bad" }), 4, -1),
      arglist(mk({ b = nil }), 4, -1),
      arglist(mk({ [1] = "bad" }), 4, 1),
      arglist(mk({ [1] = nil }), 4, 1),
      arglist({ a = 2, b = 3, [1] = 2 }, 3, 1),
      arglist({ a = 2, b = 3, [1] = 2 }, 3, -1),
      arglist(nil, 4, 1),
      arglist(mk(), "4", 1)
    }, true)

  -- Dynamic loop-carried boolean b changes on some iterations; M5 contract
  -- allows either a valid loop trace or a clean abort/penalty no-trace path
  -- (standard LuaJIT blacklist may patch BC_LOOP -> BC_ILOOP, never JLOOP).
  local eqsrc = [[return function(t, n, lim, cut)
    local i = 0
    local s = 0
    local b = false
    while i < n do
      if i == lim then
        b = true
        s = s + t.x + t[1]
      elseif i < cut then
        b = false
        s = s + t.y + t[1]
      else
        b = false
        s = s - t.z + t[1]
      end
      i = i + 1
    end
    return s, b, i
  end]]
  run_family("equality_lt_branch_phi", eqsrc,
    arglist(mk(), 4, 2, 1), {
      arglist(mk(), 4, 2, 1),
      arglist(mk(), 0, 2, 1),
      arglist(mk(), 4, 0, 1),
      arglist(mk(), 4, 2, 0),
      arglist(mk(), 4, 2, 5),
      arglist(mk(), 4, 2.5, 1.5),
      arglist(mk(), 4, -1, -2),
      arglist(mk(), 4, 0 / 0, 1),
      arglist(mk(), 4, 2, 0 / 0),
      arglist(mk(), 4, "2", 1),
      arglist(mk(), 4, 2, "1"),
      arglist(mk(), 4, true, 1),
      arglist(mk(), 4, 2, nil),
      arglist(mk({ x = "2" }), 4, 0, 1),
      arglist(mk({ y = "bad" }), 4, -1, 2),
      arglist(mk({ [1] = "bad" }), 4, 2, 1),
      arglist({ x = 2, y = 3, z = 4, [1] = 2 }, 3, 1, 1),
      arglist(nil, 4, 2, 1),
      arglist(mk(), "4", 2, 1)
    }, true, true)

  local scsrc = [[return function(t, n, a, b, c)
    local i = 0
    local s = 0
    local bval = false
    while i < n do
      if a > 0 and b > 0 then
        bval = true
        s = s + t.x + t[1]
      elseif c > 0 or a < 0 then
        bval = false
        s = s - t.y + t[1]
      else
        bval = false
        s = s + t.z + t[1]
      end
      i = i + 1
    end
    return s, bval, i
  end]]
  run_family("short_circuit_branch_phi", scsrc,
    arglist(mk(), 4, 0, 0, 0), {
      arglist(mk(), 4, 1, 1, 0),
      arglist(mk(), 0, 1, 1, 0),
      arglist(mk(), 4, 1, 0, 0),
      arglist(mk(), 4, 0, 1, 0),
      arglist(mk(), 4, 0, 0, 0),
      arglist(mk(), 4, -1, 0, 0),
      arglist(mk(), 4, 0, 0, 1),
      arglist(mk(), 4, 0 / 0, 1, 0),
      arglist(mk(), 4, 1, 0 / 0, 0),
      arglist(mk(), 4, 1, 1, 0 / 0),
      arglist(mk(), 4, "1", 1, 0),
      arglist(mk(), 4, 1, "1", 0),
      arglist(mk(), 4, 1, 1, nil),
      arglist(mk({ x = "2" }), 4, 1, 1, 0),
      arglist(mk({ y = "bad" }), 4, -1, 0, 0),
      arglist(mk({ z = 0 / 0 }), 4, 0, 0, 0),
      arglist(mk({ [1] = "bad" }), 4, 1, 1, 0),
      arglist({ x = 2, y = 3, z = 4, [1] = 2 }, 3, 0, 0, 1),
      arglist(nil, 4, 1, 1, 0),
      arglist(mk(), "4", 1, 1, 0)
    }, true)

  local toggsrc = [[return function(t, n, a)
    local i = 0
    local s = 0
    local b = false
    while i < n do
      b = not b
      if b then
        s = s + t[1]
      else
        s = s - t[1]
      end
      i = i + 1
    end
    return s, b, i
  end]]
  run_family("boolean_toggle_carry", toggsrc,
    arglist(mk(), 4, 1), {
      arglist(mk(), 0, 1), arglist(mk(), 1, 1),
      arglist(mk(), 2, 1), arglist(mk(), 4, 1),
      arglist(mk(), 3.5, 1), arglist(mk(), -1, 1),
      arglist(mk(), 0 / 0, 1), arglist(mk(), "4", 1),
      arglist(mk(), true, 1), arglist(mk(), nil, 1),
      arglist(mk(), 4, 0), arglist(mk(), 4, "1"),
      arglist(mk({ [1] = "2" }), 3, 1),
      arglist(mk({ [1] = "bad" }), 2, 1),
      arglist(mk({ [1] = 0 / 0 }), 3, 1),
      arglist(mk({ [1] = math.huge }), 3, 1),
      arglist(mk({ [1] = nil }), 2, 1),
      arglist({ [1] = 2 }, 3, 1), arglist(nil, 2, 1)
    }, false)

  local alsrc = [[return function(a, b, n, flag, k)
    local u = a
    local i = 0
    local s = 0
    while i < n do
      if flag > 0 then
        s = s + u[k] + u[1]
      else
        s = s + b.x + b[1]
      end
      i = i + 1
    end
    return s, i
  end]]
  run_family("branch_table_alias_multi", alsrc,
    arglist(mk({ x = 10, [2] = 3 }), mk({ x = 5 }), 4, 1, 2), {
      arglist(mk({ x = 10, [2] = 3 }), mk({ x = 5 }), 4, 1, 2),
      arglist(mk({ x = 10, [2] = 3 }), mk({ x = 5 }), 0, 1, 2),
      arglist(mk({ x = 10, [2] = 3 }), mk({ x = 5 }), 4, -1, 2),
      arglist(mk({ x = 10, [2] = 3 }), mk({ x = 5 }), 4, 0, 2),
      arglist(mk({ x = 7 }), mk({ x = 5 }), 4, 1, "x"),
      arglist(mk({ [2] = "4" }), mk({ x = 5 }), 4, 1, 2),
      arglist(mk({ [2] = nil }), mk({ x = 5 }), 4, 1, 2),
      arglist(mk({ x = true }), mk({ x = 5 }), 4, 1, "x"),
      arglist(mk({ x = 10, [2] = 3 }), mk({ x = "bad" }), 3, -1, 2),
      arglist(nil, mk({ x = 5 }), 3, 1, 2),
      arglist(mk({ x = 10, [2] = 3 }), nil, 3, -1, 2),
      arglist(mk({ x = 10, [2] = 3 }), mk({ x = 5 }), "4", 1, 2),
      arglist(mk({ x = 10, [2] = 3 }), mk({ x = 5 }), 4, "1", 2),
      arglist(mk({ x = 10, [2] = 3 }), mk({ x = 5 }), 4, 1, true),
      arglist(mk({ x = 10, [2] = 3 }), mk({ x = 5 }), 4, 1, nil)
    }, true)
end

-- ---------------------------------------------------------------------------
-- 3. Guard exits, snapshots/table-PC, metatable/mutation fallback, hooks,
-- repeated exits/progress
-- ---------------------------------------------------------------------------
do
  local GSRC = [[return function(t, n, a)
    local i = 0
    local s = 0
    while i < n do
      if a > 0 then
        s = s + t.a + t[1]
      else
        s = s + t.b + t[1]
      end
      i = i + 1
    end
    return s, i
  end]]
  local base = mk()
  local f = load_fresh(GSRC)
  local bc0 = bc_list(f)
  local w = assert(xi.jit.compile(f))
  local m2_0 = m2_snapshot()
  local js_pre = xi.jit.stats()
  local ju0 = ju.stats()
  local dump0 = dump_bytes(f)
  assert(warm_until(f, w, arglist(base, 5, 1), 150, true))
  same(w(base, 5, 1), 20, "guard warm result")
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, "guard table warm leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
  local trace = trace_link_check(f, "guard branch table", true)
  check_patch(f, bc0, "guard branch table", trace, true)
  if jit_on then
    local ti = ju.traceinfo(trace)
    verify(type(ti) == "table", "guard traceinfo available")
    if type(ti) == "table" then
      verify(ti.nins > 0, "guard trace has IR")
      verify(ti.nexit >= 2, "guard trace has snapshots")
      local orig_bc = bc0
      local loop_pc = -1
      for pc = 0, #orig_bc - 1 do
        local op = bc_op(orig_bc[pc + 1])
        if op == 85 then loop_pc = pc end
      end
      verify(loop_pc >= 0, "guard loop BC_LOOP located")
      if loop_pc >= 0 then
        verify(loop_pc < #orig_bc, "guard loop PC range")
        local changed = {}
        local cur_bc = bc_list(f)
        for i = 1, #orig_bc do
          if cur_bc[i] ~= orig_bc[i] then changed[#changed + 1] = i - 1 end
        end
        same(#changed, 1, "guard one patch site")
        if #changed == 1 then
          same(changed[1], loop_pc, "guard patch at BC_LOOP")
          same(bc_op(orig_bc[loop_pc + 1]), 85, "guard old op LOOP")
          same(bc_op(cur_bc[loop_pc + 1]), 87, "guard new op JLOOP")
        end
        local entry_pc = loop_pc + 1
        local table_pcs, ret_pc = {}, nil
        for pc = 0, #orig_bc - 1 do
          local op = bc_op(orig_bc[pc + 1])
          if op == 56 or op == 57 or op == 58 then
            table_pcs[#table_pcs + 1] = pc
          end
          if op == 73 or op == 74 or op == 75 or op == 76 then
            ret_pc = pc
          end
        end
        local ret_start = ret_pc
        while ret_start and ret_start > 0 do
          local rop = bc_op(orig_bc[ret_start])
          if rop == 18 or rop == 44 then ret_start = ret_start - 1
          else break end
        end
        verify(#table_pcs >= 3, "guard function has >=3 table source PCs")
        local snaps, seen_pos, entry_seen, exit_seen = 0, {}, false, false
        local table_seen = 0
        for sn = 0, ti.nexit - 1 do
          local s, pos = ju.tracesnap(trace, sn, true)
          if type(s) == "table" then
            snaps = snaps + 1
            verify(type(pos) == "number" and pos >= 0 and pos < #orig_bc,
                   "guard snapshot PC in bytecode range")
            verify(pos ~= loop_pc, "guard snapshot PC not patched BC_JLOOP")
            seen_pos[pos] = true
            if pos == entry_pc then entry_seen = true end
            if ret_pc and pos >= ret_start and pos <= ret_pc then
              exit_seen = true
            end
          end
        end
        verify(snaps >= 4, "guard trace has entry/table/exit snapshots")
        verify(entry_seen, "guard loop entry snapshot present")
        for i = 1, #table_pcs do
          if seen_pos[table_pcs[i]] then table_seen = table_seen + 1 end
        end
        verify(table_seen >= 2, "guard snapshots at table source PCs")
        if ret_pc then
          verify(exit_seen, "guard exit/return snapshot present")
        end
      end
    end
  else
    same(ju.funcinfo(f).trace, 0, "-joff guard trace zero")
    verify(not jit_on, "-joff guard mode")
    local after = bc_list(f)
    local changed, jloop_count, loop_count, table_pcs = {}, 0, 0, {}
    local loop_pc, ret_pc = -1, nil
    for pc = 0, #bc0 - 1 do
      local oldop = bc_op(bc0[pc + 1])
      if oldop == 85 then
        loop_pc = pc
        loop_count = loop_count + 1
      end
      if oldop == 56 or oldop == 57 or oldop == 58 then
        table_pcs[#table_pcs + 1] = pc
      end
      if oldop == 73 or oldop == 74 or oldop == 75 or oldop == 76 then
        ret_pc = pc
      end
      if after[pc + 1] ~= bc0[pc + 1] then
        changed[#changed + 1] = pc
      end
      if bc_op(after[pc + 1]) == 87 then
        jloop_count = jloop_count + 1
      end
    end
    local lp_ok = loop_pc >= 0 and loop_pc < #bc0
    local entry_pc = loop_pc + 1
    local lpi = lp_ok and loop_pc or 0
    local old_loop_op = lp_ok and bc_op(bc0[lpi + 1]) or -1
    local new_loop_op = lp_ok and bc_op(after[lpi + 1]) or -1
    local ret_ok = ret_pc ~= nil and ret_pc >= 0 and ret_pc < #bc0
    local rpi = ret_ok and ret_pc or 0
    local old_ret_op = ret_ok and bc_op(bc0[rpi + 1]) or -1
    local new_ret_op = ret_ok and bc_op(after[rpi + 1]) or -1
    local ret_start = ret_pc
    while ret_start and ret_start > 0 do
      local rop = bc_op(bc0[ret_start])
      if rop == 18 or rop == 44 then ret_start = ret_start - 1
      else break end
    end
    local fresh = load_fresh(GSRC)
    local fresh_bc = bc_list(fresh)
    local fresh_dump = dump_bytes(fresh)
    local cur_dump = dump_bytes(f)
    local cur_js = xi.jit.stats()
    local cur_ju = ju.stats()
    -- Bytecode/no-patch state between interpreted and JIT-disabled modes.
    verify(#after == #bc0, "-joff guard bytecode length unchanged")
    verify(bc_same(after, bc0), "-joff guard bytecode unchanged")
    verify(#changed == 0, "-joff guard zero patch sites")
    verify(loop_pc >= 0, "-joff guard BC_LOOP located")
    verify(lp_ok, "-joff guard loop PC in range")
    verify(old_loop_op == 85, "-joff guard original loop op BC_LOOP")
    verify(new_loop_op == 85, "-joff guard loop op remains BC_LOOP")
    verify(new_loop_op ~= 87, "-joff guard no BC_JLOOP patch")
    verify(jloop_count == 0, "-joff guard no BC_JLOOP anywhere")
    verify(loop_count == 1, "-joff guard single BC_LOOP backedge")
    verify(#table_pcs >= 3, "-joff guard table source PCs preserved")
    verify(ret_pc ~= nil, "-joff guard return PC located")
    verify(ret_ok, "-joff guard return PC in range")
    verify(old_ret_op == new_ret_op,
           "-joff guard return opcode unchanged")
    verify(ret_start ~= nil and ret_start >= 0 and ret_start < #bc0,
           "-joff guard return-prep region preserved")
    verify(entry_pc >= 0 and entry_pc < #bc0,
           "-joff guard loop entry PC in range")
    -- Stats/negative trace state in -joff.
    verify(cur_js.trace_built == js_pre.trace_built,
           "-joff guard no XI trace built")
    verify(cur_js.trace_aborts == js_pre.trace_aborts,
           "-joff guard no XI trace abort")
    verify(cur_js.compile_attempts == js_pre.compile_attempts,
           "-joff guard no new compile attempt")
    verify(cur_js.compile_rejections == js_pre.compile_rejections,
           "-joff guard no new compile rejection")
    verify(cur_ju.compiled == ju0.compiled,
           "-joff guard no side trace compiled")
    -- Dump and bytecode baseline integrity.
    verify(cur_dump == dump0, "-joff guard dump stable after warm")
    verify(#dump0 > 0, "-joff guard dump nonempty")
    verify(fresh_dump == dump0, "-joff guard dump matches fresh source")
    verify(bc_same(fresh_bc, bc0), "-joff guard bytecode matches fresh source")
    verify(w(base, 5, 1) == f(base, 5, 1),
           "-joff guard wrapper matches direct interpreter call")
  end

  local oracle = load_fresh(GSRC)
  jitmod.off(oracle)
  local function diff_call(label, t, n, a)
    local got = invoke_capture(w, arglist(t, n, a))
    local want = invoke_capture(oracle, arglist(t, n, a))
    verify(got == want, label .. " got " .. got .. " want " .. want)
    print("MORPH\t" .. label .. "\t" .. got)
    return got
  end
  jitmod.off(diff_call)

  local js0 = jit_snapshot()
  local st0 = ju.stats()

  -- Branch guard exit: opposite condition arm and repeated progress.
  local want_else = diff_call("branch_else_guard_exit", base, 4, -1)
  same(want_else, "true|20|4", "branch else oracle shape")
  local okrep = true
  for _ = 1, 300 do
    local r = invoke_capture(w, arglist(base, 4, -1))
    if r ~= want_else then okrep = false break end
  end
  verify(okrep, "branch guard exit repeated progress")
  same(jit_snapshot().trace_built, js0.trace_built,
       "branch exits build no XI traces")
  same(jit_snapshot().trace_aborts, js0.trace_aborts,
       "branch exits abort no traces")
  if jit_on then
    same(ju.stats().compiled, st0.compiled, "branch exits no side traces")
    same(ju.funcinfo(f).trace, trace, "branch root trace attached after exit")
    local tim = ju.traceinfo(trace)
    verify(type(tim) == "table" and tim.linktype == "loop" and
           tim.link == trace, "branch root trace stays loop-linked")
  else
    same(ju.funcinfo(f).trace, 0, "-joff branch exits no trace")
    same(ju.stats().compiled, st0.compiled, "-joff branch exits no side traces")
    verify(bc_same(bc_list(f), bc0),
           "-joff branch exits bytecode unchanged/no patch")
  end

  -- Scalar/table value/shape mutations and errors.
  local mutcases = {
    { "value_num", mk({ a = 30 }), 5, 1 },
    { "value_str_num", mk({ a = "2" }), 5, 1 },
    { "value_str_bad", mk({ a = "bad" }), 5, 1 },
    { "value_nil", mk({ a = nil }), 5, 1 },
    { "value_bool", mk({ a = true }), 5, 1 },
    { "value_table", mk({ a = {} }), 5, 1 },
    { "else_num", mk({ b = 30 }), 5, -1 },
    { "else_str_num", mk({ b = "2" }), 5, -1 },
    { "else_str_bad", mk({ b = "bad" }), 5, -1 },
    { "else_nan", mk({ b = 0 / 0 }), 5, -1 },
    { "else_inf", mk({ b = math.huge }), 5, -1 },
    { "else_negzero", mk({ b = -0.0 }), 5, -1 },
    { "else_nil", mk({ b = nil }), 5, -1 },
    { "else_bool", mk({ b = true }), 5, -1 },
    { "arr_str_num", mk({ [1] = "2" }), 5, 1 },
    { "arr_str_bad", mk({ [1] = "bad" }), 5, 1 },
    { "arr_nil", mk({ [1] = nil }), 5, 1 },
    { "arr_bool", mk({ [1] = true }), 5, 1 },
    { "scalar_nan", mk(), 5, 0 / 0 },
    { "scalar_inf", mk(), 5, math.huge },
    { "scalar_negzero", mk(), 5, -0.0 },
    { "scalar_str", mk(), 5, "2" },
    { "scalar_badstr", mk(), 5, "bad" },
    { "scalar_true", mk(), 5, true },
    { "scalar_nil", mk(), 5, nil },
    { "scalar_table", mk(), 5, {} }
  }
  for _, c in ipairs(mutcases) do
    local want = diff_call("guard_morph_" .. c[1], c[2], c[3], c[4])
    local okm = true
    for _ = 1, 80 do
      if invoke_capture(w, arglist(c[2], c[3], c[4])) ~= want then
        okm = false
        break
      end
    end
    verify(okm, "guard morph repeated " .. c[1])
  end
  local grown = mk({ [10] = 11, [200] = 22 })
  diff_call("guard_shape_grow", grown, 5, 1)
  local hash = mk()
  for k = 1, 60 do hash["key" .. k] = k end
  diff_call("guard_hash_rehash", hash, 5, 1)

  -- Repeated bad-value guard exits progress without side traces.
  local bad_t = mk({ a = "bad" })
  local want_bad = invoke_capture(oracle, arglist(bad_t, 5, 1))
  local okbad = true
  for _ = 1, 220 do
    local r = invoke_capture(w, arglist(bad_t, 5, 1))
    if r ~= want_bad then okbad = false break end
  end
  verify(okbad, "repeated bad value guard exits progress")
  same(jit_snapshot().trace_built, js0.trace_built,
       "bad value exits build no XI traces")
  same(jit_snapshot().trace_aborts, js0.trace_aborts,
       "bad value exits abort no traces")
  if jit_on then
    same(ju.stats().compiled, st0.compiled, "bad value exits no side traces")
    same(ju.funcinfo(f).trace, trace, "bad value root trace attached")
  else
    same(ju.funcinfo(f).trace, 0, "-joff bad value no trace")
    verify(bc_same(bc_list(f), bc0),
           "-joff bad value exits bytecode unchanged/no patch")
  end

  -- Metatable added after build: null-metatable guard exits before raw read;
  -- missing field invokes __index exactly once per read.
  local mmc = 0
  local function mm_idx(tt, k) mmc = mmc + 1 return 7 end
  jitmod.off(mm_idx)
  local mt = { __index = mm_idx }
  local tmeta = mk({ b = 3, [1] = 2 })
  setmetatable(tmeta, mt)
  local want_meta = invoke_capture(oracle, arglist(tmeta, 5, 1))
  mmc = 0
  local got_meta = invoke_capture(w, arglist(tmeta, 5, 1))
  same(got_meta, want_meta, "metatable present raw keys differential")
  same(mmc, 0, "metatable present no __index invocation")
  tmeta.a = nil
  local om = load_fresh(GSRC); jitmod.off(om)
  local ometa = setmetatable(mk({ b = 3, [1] = 2 }), mt)
  ometa.a = nil
  mmc = 0
  local want_miss = invoke_capture(om, arglist(ometa, 4, 1))
  local want_cnt = mmc
  mmc = 0
  local got_miss = invoke_capture(w, arglist(tmeta, 4, 1))
  same(got_miss, want_miss, "metatable missing field differential")
  same(mmc, want_cnt, "metatable missing field __index exact count")
  same(mmc, 4, "metatable __index once per read")
  same(want_cnt, 4, "oracle __index once per read")
  -- Repeated guard exits with metatable.
  mmc = 0
  for _ = 1, 200 do
    if invoke_capture(w, arglist(tmeta, 4, 1)) ~= want_miss then
      verify(false, "metatable repeated exit progress")
      break
    end
  end
  same(mmc, 200 * 4, "metatable repeated exits __index exact")
  same(jit_snapshot().trace_built, js0.trace_built,
       "metatable exits build no XI traces")
  same(jit_snapshot().trace_aborts, js0.trace_aborts,
       "metatable exits abort no traces")
  if jit_on then
    same(ju.stats().compiled, st0.compiled, "metatable exits no side traces")
    same(ju.funcinfo(f).trace, trace, "metatable root trace attached")
  else
    same(ju.funcinfo(f).trace, 0, "-joff metatable no trace")
    verify(bc_same(bc_list(f), bc0),
           "-joff metatable exits bytecode unchanged/no patch")
  end
  local tchain = setmetatable({ [1] = 2 },
                             { __index = { a = 9 } })
  same(invoke_capture(w, arglist(tchain, 3, 1)),
       invoke_capture(om, arglist(tchain, 3, 1)),
       "metatable table __index chain differential")

  -- Line hooks resume on branch guard exit.
  local hook_lines = 0
  local function lhook(ev, line) hook_lines = hook_lines + 1 end
  jitmod.off(lhook)
  debug.sethook(lhook, "l")
  local okh, line_res = pcall(w, base, 3, -1)
  debug.sethook()
  verify(okh and line_res == 15, "line hook branch guard exit result")
  verify(hook_lines > 0, "line hook resumes after branch guard exit")

  -- Zero-trip repeated exits.
  local okz = true
  for _ = 1, 300 do
    local r = packret(pcall(w, base, 0, 1))
    if not r[1] or r[2] ~= 0 then okz = false break end
  end
  verify(okz, "zero-trip repeated exits progress")
  same(jit_snapshot().trace_built, js0.trace_built,
       "zero-trip exits build no XI traces")
  if jit_on then
    same(ju.stats().compiled, st0.compiled, "zero-trip exits no side traces")
    same(ju.funcinfo(f).trace, trace, "zero-trip root trace attached")
  else
    same(ju.funcinfo(f).trace, 0, "-joff zero-trip no trace")
    verify(bc_same(bc_list(f), bc0),
           "-joff zero-trip exits bytecode unchanged/no patch")
  end
end

-- ---------------------------------------------------------------------------
-- 4. Clean build aborts: nonnumeric dead load, nonnumeric arm value,
-- nonnumeric param key, initial metatable table
-- ---------------------------------------------------------------------------
do
  jitmod.flush()
  local m2_0 = m2_snapshot()

  local dead_src = [[return function(t, n, a)
    local i = 0
    local s = 0
    while i < n do
      local ignored = t.bad
      if a > 0 then s = s + i else s = s - 1 end
      i = i + 1
    end
    return s
  end]]
  local df = load_fresh(dead_src)
  local d_dump = dump_bytes(df)
  local dw, derr = xi.jit.compile(df)
  verify(dw ~= nil and derr == nil, "dead branch load compiles: " ..
         tostring(derr))
  local jd0 = jit_snapshot()
  local big_n = 40000
  local r = packret(pcall(dw, { bad = "str" }, big_n, 1))
  verify(r[1] and r[2] == big_n * (big_n - 1) / 2,
         "dead nonnumeric branch load interpreter result")
  same(dump_bytes(df), d_dump, "dead branch load dump stable")
  local jd1 = jit_snapshot()
  if jit_on then
    verify(jd1.trace_aborts > jd0.trace_aborts,
           "dead nonnumeric load abort counted")
    same(jd1.trace_built, jd0.trace_built,
         "dead nonnumeric load no trace built")
    same(ju.funcinfo(df).trace, 0, "dead nonnumeric load no trace attached")
  else
    same(jd1.trace_aborts, jd0.trace_aborts,
         "-joff dead load no abort")
    same(jd1.trace_built, jd0.trace_built, "-joff dead load no build")
    same(ju.funcinfo(df).trace, 0, "-joff dead load no trace attached")
  end
  local do_ = load_fresh(dead_src); jitmod.off(do_)
  same(invoke_capture(dw, arglist({ bad = "str" }, 3, 1)),
       invoke_capture(do_, arglist({ bad = "str" }, 3, 1)),
       "dead nonnumeric load differential")
  same(invoke_capture(dw, arglist({ bad = true }, 3, -1)),
       invoke_capture(do_, arglist({ bad = true }, 3, -1)),
       "dead boolean load differential")

  local init_src = [[return function(t, n, a)
    local i = 0
    local s = 0
    while i < n do
      if a > 0 then
        s = s + t.a + t[1]
      else
        s = s + t.b + t[1]
      end
      i = i + 1
    end
    return s
  end]]
  local sf = load_fresh(init_src)
  local sw, serr = xi.jit.compile(sf)
  verify(sw ~= nil and serr == nil, "nonnumeric arm compiles: " ..
         tostring(serr))
  local js0 = jit_snapshot()
  local tstr = { a = "2", b = 3, [1] = 2 }
  local r2 = packret(pcall(sw, tstr, big_n, 1))
  verify(r2[1] and r2[2] == 4 * big_n,
         "initial nonnumeric arm interpreter result")
  local js1 = jit_snapshot()
  if jit_on then
    verify(js1.trace_built > js0.trace_built,
           "M7 lift initial arm string coercion trace built")
    same(js1.trace_aborts, js0.trace_aborts,
         "M7 lift initial arm string coercion no abort")
    verify(ju.funcinfo(sf).trace > 0,
           "M7 lift initial arm string coercion trace attached")
  else
    same(js1.trace_aborts, js0.trace_aborts,
         "-joff initial arm string coercion no abort")
    same(js1.trace_built, js0.trace_built,
         "-joff initial arm string coercion no build")
    same(ju.funcinfo(sf).trace, 0, "-joff initial arm string coercion no trace")
  end
  local iso = load_fresh(init_src); jitmod.off(iso)
  same(invoke_capture(sw, arglist({ a = "2", b = 3, [1] = 2 }, 3, 1)),
       invoke_capture(iso, arglist({ a = "2", b = 3, [1] = 2 }, 3, 1)),
       "initial nonnumeric arm coercion differential")
  same(invoke_capture(sw, arglist({ a = "bad", b = 3, [1] = 2 }, 3, 1)),
       invoke_capture(iso, arglist({ a = "bad", b = 3, [1] = 2 }, 3, 1)),
       "initial nonnumeric arm error differential")

  local key_src = [[return function(t, n, k, a)
    local i = 0
    local s = 0
    while i < n do
      if a > 0 then s = s + t[k] + t[1] else s = s + t.x end
      i = i + 1
    end
    return s, i
  end]]
  local kf = load_fresh(key_src)
  local kw, kerr = xi.jit.compile(kf)
  verify(kw ~= nil and kerr == nil, "branch param key compiles: " ..
         tostring(kerr))
  local jk0 = jit_snapshot()
  local rk = packret(pcall(kw, { x = 7, [1] = 2 }, big_n, "x", 1))
  verify(rk[1] and rk[2] == 9 * big_n,
         "initial string branch key interpreter result")
  local jk1 = jit_snapshot()
  if jit_on then
    verify(jk1.trace_aborts > jk0.trace_aborts,
           "initial nonnumeric branch key abort counted")
    same(jk1.trace_built, jk0.trace_built,
         "initial nonnumeric branch key no trace built")
    same(ju.funcinfo(kf).trace, 0,
         "initial nonnumeric branch key no trace attached")
  else
    same(jk1.trace_aborts, jk0.trace_aborts,
         "-joff initial branch key no abort")
    same(jk1.trace_built, jk0.trace_built,
         "-joff initial branch key no build")
    same(ju.funcinfo(kf).trace, 0, "-joff initial branch key no trace")
  end
  local ko = load_fresh(key_src); jitmod.off(ko)
  same(invoke_capture(kw, arglist({ x = 7, [1] = 2 }, 3, "x", 1)),
       invoke_capture(ko, arglist({ x = 7, [1] = 2 }, 3, "x", 1)),
       "initial string branch key differential")
  same(invoke_capture(kw, arglist({ x = 7, [1] = 2 }, 3, true, 1)),
       invoke_capture(ko, arglist({ x = 7, [1] = 2 }, 3, true, 1)),
       "initial bool branch key error differential")

  local init_count = 0
  local function init_mm(tt, k) init_count = init_count + 1 return 7 end
  jitmod.off(init_mm)
  local init_t = setmetatable({ b = 3, [1] = 2 },
                              { __index = init_mm })
  local mf = load_fresh(init_src)
  local mw, merr = xi.jit.compile(mf)
  verify(mw ~= nil and merr == nil, "initial metatable branch compiles: " ..
         tostring(merr))
  local jm0 = jit_snapshot()
  local big_n2 = 40000
  local rm = packret(pcall(mw, init_t, big_n2, 1))
  verify(rm[1] and rm[2] == 9 * big_n2,
         "initial metatable branch interpreter result")
  same(init_count, big_n2, "initial metatable branch __index exact count")
  local jm1 = jit_snapshot()
  if jit_on then
    verify(jm1.trace_aborts > jm0.trace_aborts,
           "initial metatable branch abort counted")
    same(jm1.trace_built, jm0.trace_built,
         "initial metatable branch no trace built")
    same(ju.funcinfo(mf).trace, 0,
         "initial metatable branch no trace attached")
  else
    same(jm1.trace_aborts, jm0.trace_aborts,
         "-joff initial metatable branch no abort")
    same(jm1.trace_built, jm0.trace_built,
         "-joff initial metatable branch no build")
    same(ju.funcinfo(mf).trace, 0, "-joff initial metatable branch no trace")
  end
  local mo = load_fresh(init_src); jitmod.off(mo)
  init_count = 0
  local want_init = invoke_capture(mo, arglist(init_t, 5, 1))
  local want_init_cnt = init_count
  init_count = 0
  same(invoke_capture(mw, arglist(init_t, 5, 1)), want_init,
       "initial metatable branch differential")
  same(init_count, want_init_cnt,
       "initial metatable branch wrapper/oracle count match")

  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, "abort section leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
end

-- ---------------------------------------------------------------------------
-- 5. Unsupported shape rejection matrix and API isolation
-- ---------------------------------------------------------------------------
do
  local rejects = {
    { "upvalue", [[local u=1 return function(n)
      local i=0 local s=0 while i<n do s=s+u i=i+1 end return s end]], M5_ERR },
    { "call", [[local function id(x) return x end return function(n)
      local i=0 local s=0 while i<n do s=s+id(i) i=i+1 end return s end]], M5_ERR },
    { "branch_with_call", [[local function id(x) return x end
      return function(n) local i=0 local s=0
      while i<n do if i%2==0 then s=s+id(i) else s=s-1 end i=i+1 end
      return s end]], M5_ERR },
    { "alloc_tnew", [[return function(n) local i=0
      while i<n do local t={} i=i+1 end return i end]], M5_ERR },
    { "alloc_tdup", [[return function(n) local i=0
      while i<n do local t={1,2} i=i+1 end return i end]], M5_ERR },
    { "branch_with_alloc", [[return function(n) local i=0
      while i<n do if i%2==0 then local t={} end i=i+1 end return i end]], M5_ERR },
    -- M6 lift: `table_store_local`, `branch_with_store`, and
    -- `table_store_param` are accepted and exercised positively in the
    -- M6-lift block below.
    { "table_phi_loop", [[return function(a,b,n) local u=a local i=0 local s=0
      while i<n do s=s+u[i] u=b i=i+1 end return s end]], M5_ERR },
    { "tget_result_base", [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t[i][1] i=i+1 end return s end]], M5_ERR },
    { "tget_result_carried", [[return function(t,n) local i=0 local x=0
      while i<n do x=t[i] i=i+1 end return x end]], M5_ERR },
    { "dynamic_key_expr", [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t[i+1] i=i+1 end return s end]], M5_ERR },
    { "string_variable_key", [[return function(t,n) local k="x" local i=0 local r=0
      while i<n do r=r+t[k] i=i+1 end return r end]], M5_ERR },
    { "boolean_key", [[return function(t,n) local i=0 local r=0
      while i<n do r=r+t[true] i=i+1 end return r end]], M5_ERR },
    { "nil_key", [[return function(t,n) local i=0 local r=0
      while i<n do r=r+t[nil] i=i+1 end return r end]], M5_ERR },
    { "nested_loop", [[return function(n) local i=0 local s=0
      while i<n do local j=0 while j<2 do s=s+j j=j+1 end i=i+1 end
      return s end]], M5_ERR },
    { "two_loops", [[return function(n) local i=0 local s=0
      while i<n do s=s+i i=i+1 end
      local j=0 while j<n do s=s+j j=j+1 end return s end]], M5_ERR },
    { "return_in_loop", [[return function(n) local i=0 local s=0
      while i<n do if i==2 then return s end s=s+i i=i+1 end
      return s end]], M5_ERR },
    { "string_concat", [[return function(n) local i=0 local s=""
      while i<n do s=s.."x" i=i+1 end return s end]], nil },
    { "length", [[return function(t,n) local i=0 local r=0
      while i<n do r=r+#t i=i+1 end return r end]], nil },
    { "for_loop", [[return function(n) local s=0
      for i=1,n do s=s+i end return s end]], nil },
    { "global_read", [[return function(n) local i=0 local s=0
      while i<n do s=s+_G i=i+1 end return s end]], nil },
    { "vararg", [[return function(n,...) local i=0 local s=0
      while i<n do s=s+i i=i+1 end return s end]], PROTO_ERR },
    { "child_proto", [[return function(n)
      local function inner() return n end
      local i=0 local s=0 while i<n do s=s+i i=i+1 end return s end]],
      PROTO_ERR }
  }
  local function hit_loop(fn) for _ = 1, 120 do pcall(fn, 3) end end
  jitmod.off(hit_loop)
  local m2_0 = m2_snapshot()
  for _, c in ipairs(rejects) do
    local label, src, want = c[1], c[2], c[3]
    local f = load_fresh(src)
    local bc0, dump0 = bc_list(f), dump_bytes(f)
    local j0 = jit_snapshot()
    local w, err = xi.jit.compile(f)
    verify(w == nil, "reject " .. label .. " no wrapper")
    verify(type(err) == "string" and #err > 0,
           "reject " .. label .. " error string")
    if want then same(err, want, "reject " .. label .. " exact message") end
    verify(not (type(err) == "string" and
                (err:find("M3", 1, true) ~= nil or
                 err:find("M4", 1, true) ~= nil)),
           "reject " .. label .. " no stale M3/M4 error")
    local j1 = jit_snapshot()
    same(j1.compile_attempts, j0.compile_attempts + 1,
         "reject " .. label .. " attempts")
    same(j1.compile_rejections, j0.compile_rejections + 1,
         "reject " .. label .. " rejections")
    same(j1.trace_built, j0.trace_built, "reject " .. label .. " no build")
    same(j1.trace_aborts, j0.trace_aborts, "reject " .. label .. " no abort")
    verify(bc_same(bc_list(f), bc0), "reject " .. label .. " bytecode stable")
    same(dump_bytes(f), dump0, "reject " .. label .. " dump stable")
    hit_loop(f)
    same(jit_snapshot().trace_built, j1.trace_built,
         "reject " .. label .. " calls build no trace")
    local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
    verify(m2ok, "reject " .. label .. " M2 stats isolated" ..
                  (m2why and (" (" .. m2why .. ")") or ""))
    print("REJECT\t" .. label .. "\t" .. tostring(w == nil) .. "|" ..
          tostring(want ~= nil and err == want or want == nil and #err > 0))
  end

  local f = load_fresh([[return function(a,b) return a+b end]])
  local mw = assert(xi.compile(f))
  local bc0, dump0 = bc_list(f), dump_bytes(f)
  local j0 = jit_snapshot()
  local w, err = xi.jit.compile(f)
  verify(w == nil, "M2 nonloop JIT reject nil")
  same(err, M5_ERR, "M2 nonloop JIT reject exact M7 message")
  verify(bc_same(bc_list(f), bc0), "M2 nonloop reject bytecode stable")
  same(dump_bytes(f), dump0, "M2 nonloop reject dump stable")
  same(mw(2, 3), 5, "M2 wrapper survives JIT rejection")
  same(jit_snapshot().compile_attempts, j0.compile_attempts + 1,
       "M2 nonloop reject attempts")
end

-- ---------------------------------------------------------------------------
-- 5b. M6-lift accepted store shapes: previously M5 rejections, accepted by
-- M6 effect-safe table-store loop slice. Preserve exact differentials and
-- trace-or-clean/-joff contract; never silently drop rejection-matrix entries.
-- ---------------------------------------------------------------------------
do
  local function m6_reset()
    if jitmod.status() then jitmod.off(); jitmod.on() end
  end
  jitmod.off(m6_reset)
  local function m6_lift(label, src, warm_n, test_ns)
    local f = load_fresh(src)
    local bc0, dump0 = bc_list(f), dump_bytes(f)
    local m2_0, j0 = m2_snapshot(), jit_snapshot()
    local w, err = xi.jit.compile(f)
    verify(w ~= nil and err == nil, "M6 lift " .. label ..
                                    " compile accepted: " .. tostring(err))
    local j1 = jit_snapshot()
    same(j1.compile_attempts, j0.compile_attempts + 1,
         "M6 lift " .. label .. " attempts")
    same(j1.compile_rejections, j0.compile_rejections,
         "M6 lift " .. label .. " rejections")
    verify(j1.trace_built == j0.trace_built and
           j1.trace_aborts == j0.trace_aborts,
           "M6 lift " .. label .. " compile trace/abort stable")
    local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
    verify(m2ok, "M6 lift " .. label .. " M2 unchanged" ..
                  (m2why and (" (" .. m2why .. ")") or ""))
    verify(bc_same(bc_list(f), bc0), "M6 lift " .. label .. " compile bc stable")
    same(dump_bytes(f), dump0, "M6 lift " .. label .. " compile dump stable")
    local oracle = load_fresh(src)
    jitmod.off(oracle)
    m6_reset()
    local want_warm = invoke_capture(oracle, arglist({}, warm_n))
    local warm_ok = true
    for i = 1, 320 do
      if w then
        local got = invoke_capture(w, arglist({}, warm_n))
        if got ~= want_warm then warm_ok = false break end
      end
      if i >= 160 and ((not jit_on) or ju.funcinfo(f).trace > 0) then break end
    end
    verify(w ~= nil and warm_ok, "M6 lift " .. label .. " warm differential")
    local trace = ju.funcinfo(f).trace
    local link_ok = trace == 0 or
      (type(ju.traceinfo(trace)) == "table" and
       ju.traceinfo(trace).linktype == "loop" and
       ju.traceinfo(trace).link == trace)
    local js = jit_snapshot()
    local after = bc_list(f)
    local patch_ok = #after == #bc0
    local changed = 0
    local oldop = -1
    local newop = -1
    if patch_ok then
      for i = 1, #bc0 do
        if after[i] ~= bc0[i] then
          changed = changed + 1
          oldop = bc_op(bc0[i])
          newop = bc_op(after[i])
        end
      end
      patch_ok = changed <= 1 and
        (changed == 0 or (oldop == 85 and (newop == 86 or newop == 87)))
    end
    local outer_ok
    if jit_on then
      if trace > 0 then
        outer_ok = link_ok and patch_ok and changed == 1 and newop == 87 and
          js.trace_built > j0.trace_built and
          js.trace_aborts >= j0.trace_aborts
      else
        outer_ok = patch_ok and
          js.trace_built == j0.trace_built and
          js.trace_aborts >= j0.trace_aborts
      end
    else
      outer_ok = trace == 0 and bc_same(after, bc0) and
        js.trace_built == j0.trace_built and
        js.trace_aborts == j0.trace_aborts
    end
    verify(outer_ok, "M6 lift " .. label .. " trace-or-clean contract")
    same(dump_bytes(f), dump0, "M6 lift " .. label .. " string.dump stable")
    for i = 1, #test_ns do
      local n = test_ns[i]
      local got = w and invoke_capture(w, arglist({}, n)) or "<no wrapper>"
      local want = invoke_capture(oracle, arglist({}, n))
      verify(got == want, "M6 lift " .. label .. " differential[" .. i ..
                          "] got=" .. got .. " want=" .. want)
    end
    print("M6_LIFT\t" .. label .. "\tok=" .. tostring(w ~= nil))
  end
  jitmod.off(m6_lift)
  m6_lift("table_store_local", [[return function(t,n) local u={} local i=0 local s=0
    while i<n do u[1]=i s=s+u[1] i=i+1 end return s end]], 5, {0, 1, 5})
  m6_lift("branch_with_store", [[return function(t,n) local u={} local i=0 local s=0
    while i<n do if i%2==0 then u[1]=i end s=s+i i=i+1 end return s end]],
    5, {0, 1, 5})
  m6_lift("table_store_param", [[return function(t,n) local i=0 local r=0
    while i<n do t[1]=i r=r+t[1] i=i+1 end return r end]], 5, {0, 1, 5})
end

-- ---------------------------------------------------------------------------
-- 6. Serialization/preload v4/format 2, exact checksum/error strings,
-- negative verifier metadata mutations, JIT-patched dump normalization
-- ---------------------------------------------------------------------------
do
  local function read32(s, off)
    local a, b, c, d = string.byte(s, off + 1, off + 4)
    return a + b * 256 + c * 65536 + d * 16777216
  end
  local function write32(s, off, v)
    local b = {}
    for i = 0, 3 do
      b[i + 1] = string.char(bit.band(bit.rshift(v, i * 8), 0xff))
    end
    return s:sub(1, off) .. table.concat(b) .. s:sub(off + 5)
  end
  local function write8(s, off, v)
    return s:sub(1, off) .. string.char(v) .. s:sub(off + 2)
  end
  local function crc32(s)
    local c = 0xffffffff
    for i = 1, #s do
      c = bit.bxor(c, string.byte(s, i))
      for _ = 1, 8 do
        local lsb = bit.band(c, 1)
        c = bit.rshift(c, 1)
        if lsb ~= 0 then c = bit.bxor(c, 0xedb88320) end
      end
    end
    return bit.bxor(c, 0xffffffff) % 4294967296
  end
  local function fix_crc(blob)
    return write32(blob, 16, crc32(blob:sub(49)))
  end
  local function blob_layout(blob)
    local HDR = 48
    local nb = read32(blob, HDR + 4)
    local ni = read32(blob, HDR + 8)
    local nph = read32(blob, HDR + 12)
    local npha = read32(blob, HDR + 16)
    local npr = read32(blob, HDR + 20)
    local nc = read32(blob, HDR + 24)
    local ndefs = read32(blob, HDR + 28)
    local nop = read32(blob, HDR + 32)
    local nds = read32(blob, HDR + 36)
    local nloops = read32(blob, HDR + 40)
    local blocks_off = HDR + 44
    local ins_off = blocks_off + nb * 44
    local phi_off = ins_off + ni * 28
    local phiargs_off = phi_off + nph * 16
    local preds_off = phiargs_off + npha * 4
    local consts_off = preds_off + npr * 4
    local opargs_off = consts_off + nc * 16
    local numparams = read32(blob, 28)
    local framesize = read32(blob, 32)
    local preq_off = opargs_off + nop * 4
    local defslots_off = preq_off + numparams
    local loops_off = defslots_off + nds * 8
    local total = loops_off + nloops * 20
    return {
      nb = nb, ni = ni, nph = nph, npha = npha, npr = npr, nc = nc,
      ndefs = ndefs, nop = nop, nds = nds, nloops = nloops,
      numparams = numparams, framesize = framesize,
      blocks_off = blocks_off, ins_off = ins_off, phi_off = phi_off,
      phiargs_off = phiargs_off, preds_off = preds_off,
      consts_off = consts_off, opargs_off = opargs_off,
      preq_off = preq_off, defslots_off = defslots_off,
      loops_off = loops_off, total = total
    }
  end
  jitmod.off(read32)
  jitmod.off(write32)
  jitmod.off(write8)
  jitmod.off(crc32)
  jitmod.off(fix_crc)
  jitmod.off(blob_layout)

  local src = [[return function(t, n, a)
    local i = 0
    local s = 0
    while i < n do
      local x = i
      if a > 0 then x = x + t[1] end
      s = s + x
      i = i + 1
    end
    return s, i
  end]]
  local f = load_fresh(src)
  local blob = assert(xi.dump(f))
  local blob2 = assert(xi.dump(load_fresh(src)))
  same(blob:sub(1, 4), "XIB1", "blob magic")
  same(read32(blob, 4), 2, "blob format 2")
  same(read32(blob, 8), 4, "blob LXIR version 4")
  same(read32(blob, 36), 0, "blob serialized flags zero")
  same(blob, blob2, "blob deterministic across protos")
  local lay = blob_layout(blob)
  same(lay.total, #blob, "blob layout length exact")
  same(lay.ndefs, lay.nds, "blob defslots count matches defs")
  verify(lay.nb >= 4, "branch/PHI blob has >=4 blocks")
  verify(lay.nph >= 3, "branch/PHI blob has >=3 PHIs")
  same(lay.nloops, 1, "branch/PHI blob has one loop")

  local t = { [1] = 2 }
  local w = assert(xi.jit.compile(f))
  for _ = 1, 200 do assert(w(t, 5, 1) == 20) end
  same(xi.dump(f), blob, "dump stable after branch JIT patch")
  same(string.dump(f), string.dump(f), "string.dump callable after patch")

  local pf = load_fresh(src)
  local m2_0 = m2_snapshot()
  same(xi.preload(pf, blob), true, "preload branch blob accepted")
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, "preload leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
  local pw = assert(xi.jit.compile(pf))
  for _ = 1, 180 do assert(pw(t, 5, 1) == 20) end
  same(xi.dump(pf), blob, "preloaded branch dump stable")
  local mf = load_fresh(src)
  same(xi.preload(mf, blob), true, "preload for M2 wrapper accepted")
  local mw = assert(xi.compile(mf))
  same(mw(t, 5, 1), 20, "preloaded M2 wrapper branch result")

  local function expect_reject(blob_mut, label, want_err)
    local g = load_fresh(src)
    local mb = m2_snapshot()
    local ok, err = xi.preload(g, blob_mut)
    verify(ok == nil, "preload rejects " .. label)
    verify(type(err) == "string" and #err > 0,
           "preload reject " .. label .. " error string")
    if want_err then same(err, want_err, "preload reject " .. label ..
                                             " exact error") end
    if not want_err then
      verify(err:find("does not match prototype lowering", 1, true) ~= nil,
             "preload reject " .. label .. " provenance diagnostic")
    end
    local mbok, mbwhy = m2_same(m2_snapshot(), mb)
    verify(mbok, "reject " .. label .. " leaves M2 stats untouched" ..
                  (mbwhy and (" (" .. mbwhy .. ")") or ""))
    local ok2, err2 = xi.preload(g, blob)
    same(ok2, true, "target clean after rejected " .. label ..
                    ": " .. tostring(err2))
    return err
  end
  jitmod.off(expect_reject)

  expect_reject(write32(blob, 0, 0xdeadbeef), "bad magic",
                "bad XI blob magic")
  expect_reject(write32(blob, 4, 3), "bad format",
                "unsupported XI blob format")
  expect_reject(write32(blob, 8, 3), "bad LXIR version",
                "XI blob LXIR version mismatch")
  expect_reject(write32(blob, 36, 1), "forged serialized flags",
                "bad XI blob flags")
  expect_reject(blob:sub(1, 20), "truncated header",
                "truncated XI serialized blob")
  expect_reject(blob:sub(1, #blob - 1), "truncated payload",
                "XI blob payload length mismatch")
  local badcrc = blob:sub(1, 48) ..
    string.char(bit.bxor(string.byte(blob, 49), 1)) .. blob:sub(50)
  expect_reject(badcrc, "bad CRC", "XI blob checksum mismatch")
  expect_reject(write32(blob, 20, read32(blob, 20) + 1),
                "forged proto bytecode size",
                "XI blob prototype metadata mismatch")
  local other = load_fresh(src:gsub("a > 0", "a > 5"))
  local other_blob = assert(xi.dump(other))
  expect_reject(other_blob, "wrong prototype",
                "XI blob prototype fingerprint mismatch")

  -- Forged numeric constant payload with valid CRC: provenance reject.
  local numoff
  for i = 0, lay.nc - 1 do
    local o = lay.consts_off + i * 16
    if read32(blob, o) == 3 then numoff = o break end
  end
  verify(numoff ~= nil, "branch blob contains numeric constant")
  if numoff then
    local b = string.byte(blob, numoff + 9)
    local mut = fix_crc(write8(blob, numoff + 8, bit.bxor(b, 1)))
    expect_reject(mut, "forged numeric CONST payload", nil)
  end

  -- Negative verifier metadata mutations on branch/PHI sidecar.
  local function find_phi_block(info)
    for bi = 0, info.nb - 1 do
      local bo = info.blocks_off + bi * 44
      local nphis = read32(blob, bo + 12)
      local npreds = read32(blob, bo + 20)
      if nphis >= 2 then return bi, bo, nphis, npreds end
    end
    return nil
  end
  local fbi, fbo, fnph, fnpred = find_phi_block(lay)
  verify(fbi ~= nil, "branch blob has multi-PHI block")
  if fbi ~= nil then
    local p0 = lay.phi_off + read32(blob, fbo + 8) * 16
    local p1 = p0 + 16
    local p0def = read32(blob, p0)
    local p0slot = read32(blob, p0 + 12)
    local p0args = read32(blob, p0 + 8)
    local p1slot = read32(blob, p1 + 12)

    -- duplicate PHI slot
    expect_reject(fix_crc(write32(blob, p1 + 12, p0slot)),
                  "metadata duplicate PHI slot",
                  "duplicate PHI slot")
    -- PHI slot out of range
    expect_reject(fix_crc(write32(blob, p0 + 12, lay.framesize + 1)),
                  "metadata PHI slot out of range",
                  "PHI slot out of range")
    -- PHI arity mismatch (mutate first PHI of block with phis)
    local want_nargs = (fnpred or 1) + 1
    if want_nargs == p0args then want_nargs = want_nargs + 1 end
    expect_reject(fix_crc(write32(blob, p0 + 8, want_nargs)),
                  "metadata PHI arity mismatch",
                  "PHI arity mismatch")
    -- PHI arg def out of range
    local argoff = lay.phiargs_off + read32(blob, p0 + 4) * 4
    expect_reject(fix_crc(write32(blob, argoff, lay.ndefs + 5)),
                  "metadata PHI arg out of range",
                  "PHI arg out of range")
    -- bad PHI defslot metadata
    if p0def < lay.ndefs then
      local dso = lay.defslots_off + p0def * 8
      local new_slot = (p0slot == 0) and 1 or 0
      if new_slot >= lay.framesize then new_slot = 0 end
      if new_slot == p0slot then new_slot = p0slot + 1 end
      expect_reject(fix_crc(write32(blob, dso, new_slot)),
                    "metadata bad PHI defslot",
                    "bad PHI def slot metadata")
    end
    -- need two distinct slots sanity
    verify(p0slot ~= p1slot, "multi-PHI block has distinct slots")
  end

  -- bad loop metadata flags
  local lp = lay.loops_off
  local loopflags = read32(blob, lp + 16)
  expect_reject(fix_crc(write32(blob, lp + 16, bit.bxor(loopflags, 2))),
                "metadata bad loop flags", "bad loop metadata")
  local loopentry = read32(blob, lp + 12)
  expect_reject(fix_crc(write32(blob, lp + 12, loopentry + 1)),
                "metadata bad loop entry", "bad loop metadata")
  local looppc = read32(blob, lp + 8)
  expect_reject(fix_crc(write32(blob, lp + 8, looppc + 1)),
                "metadata bad loop pc", "bad loop metadata")

  -- bad parameter guard metadata
  local preq_off = lay.preq_off
  local flip_off = nil
  for i = 0, lay.numparams - 1 do
    local v = string.byte(blob, preq_off + i + 1)
    if v == 1 or v == 2 then
      flip_off = preq_off + i
      local nv = (v == 1) and 2 or 1
      expect_reject(fix_crc(write8(blob, flip_off, nv)),
                    "metadata bad paramreq",
                    "bad parameter guard metadata")
      break
    end
  end
  verify(flip_off ~= nil, "branch blob has numeric/table paramreq byte")
  -- bad defslot metadata (PARAM def slot changed; PHIs precede PARAM)
  local pdef = nil
  for ii = 0, lay.ni - 1 do
    local io = lay.ins_off + ii * 28
    if read32(blob, io) == 0 then pdef = read32(blob, io + 4) break end
  end
  verify(pdef ~= nil and pdef < lay.ndefs, "branch blob has PARAM def")
  if pdef ~= nil then
    local dso = lay.defslots_off + pdef * 8
    local ds0 = read32(blob, dso)
    expect_reject(fix_crc(write32(blob, dso, ds0 + 1)),
                  "metadata bad defslot", "def slot metadata mismatch")
  end

  -- Debug line-only mutation remains accepted.
  local line_mut = fix_crc(write32(blob, lay.ins_off + 24, 777))
  local lf = load_fresh(src)
  same(xi.preload(lf, line_mut), true, "line metadata mutation accepted")
  local lw = assert(xi.jit.compile(lf))
  for _ = 1, 180 do assert(lw(t, 5, 1) == 20) end
  verify(xi.dump(lf) ~= nil, "line-mutated dump readable")

  -- JIT-patched dump normalization on unmarked function.
  local h = load_fresh(src)
  for _ = 1, 300 do assert(h(t, 5, 1) == 20) end
  local hblob, herr = xi.dump(h)
  verify(hblob ~= nil, "dump JIT-patched unmarked branch: " .. tostring(herr))
  if hblob then same(hblob, blob, "patched branch dump matches canonical blob") end
  local h2 = load_fresh(src)
  for _ = 1, 300 do assert(h2(t, 5, 1) == 20) end
  local okp, ep = xi.preload(h2, blob)
  verify(okp == true, "preload onto JIT-patched unmarked branch: " ..
         tostring(ep))
  local h3 = load_fresh(src)
  for _ = 1, 300 do assert(h3(t, 5, 1) == 20) end
  local hw, he = xi.jit.compile(h3)
  verify(hw ~= nil, "M5 compile JIT-patched unmarked branch: " .. tostring(he))
  if hw then
    for _ = 1, 180 do assert(hw(t, 5, 1) == 20) end
  end
end

-- ---------------------------------------------------------------------------
-- 7. 55-cycle compile/warm/morph repeat robustness (branch/PHI shapes)
-- ---------------------------------------------------------------------------
do
  local cycle_srcs = {
    [[return function(t,n,a) local i=0 local s=0
      while i<n do
        if a>0 then s=s+t.x+t[1] else s=s+t.y+t[1] end
        i=i+1 end return s,i end]],
    [[return function(t,n,a,b) local i=0 local s=0
      while i<n do
        if a>0 and b>0 then s=s+t.x+t[1] else s=s+t.y+t[1] end
        i=i+1 end return s,i end]],
    [[return function(t,n,a) local i=0 local s=0 local b=true
      while i<n do
        if a>0 then b=true else b=false end
        if b then s=s+t.x+t[1] else s=s+t.y+t[1] end
        i=i+1 end return s,b,i end]],
    [[return function(t,n,a,b,lim,c) local i=0 local s=0 local b=true
      while i<n do
        if a>0 and i<lim or c>0 then b=true else b=false end
        if b then s=s+t.x+t[1] else s=s+t.y+t[1] end
        i=i+1 end return s,b,i end]]
  }
  local function t1() return mk() end
  jitmod.off(t1)
  local okcycles = true
  for cycle = 1, 55 do
    local which = (cycle - 1) % 4 + 1
    local src = cycle_srcs[which]
    local f = load_fresh(src)
    local w, err = xi.jit.compile(f)
    if not w then okcycles = false; print("CYCLE_FAIL " .. cycle .. " " ..
                                          tostring(err)); break end
    local tv = t1()
    for k = 1, 130 do
      local r = packret(pcall(w, tv, 4, 1, 1, 10, 0))
      if not r[1] then
        okcycles = false; print("CYCLE_WARM_FAIL " .. cycle); break
      end
    end
    if not okcycles then break end
    if cycle % 7 == 0 then
      setmetatable(tv, { __index = function() return 1 end })
    end
    local oracle = load_fresh(src); jitmod.off(oracle)
    local a = invoke_capture(w, arglist(tv, 4, 1, 1, 10, 0))
    local b = invoke_capture(oracle, arglist(tv, 4, 1, 1, 10, 0))
    if a ~= b then
      okcycles = false; print("CYCLE_DIFF " .. cycle .. " " .. a .. " vs " .. b)
      break
    end
  end
  verify(okcycles, "55-cycle branch/PHI compile/warm/morph repeat")
  print("REPEAT\t55\t" .. tostring(okcycles))
end

if failures == 0 then
  print("PASS xi_ssa_m5_diff checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_ssa_m5_diff checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
