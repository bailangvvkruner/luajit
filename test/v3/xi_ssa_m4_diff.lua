-- Independent verifier-authored deterministic differential/edge harness for
-- LuaJIT v3 XI-SSA M4 (read-only table loads in XI-built loop traces).
-- Not derived from test/v3/xi_ssa_m4.lua or any implementation helper.
-- Pure Lua 5.1/LuaJIT syntax. Every semantic target is loaded twice from the
-- same source string: wrapper via xi.jit.compile, oracle via jit.off. Output
-- is deterministic and identical under default JIT and -joff.

local xi = require("jit.xi")
local jitmod = require("jit")
local ju = require("jit.util")
local bit = require("bit")
local unpack_fn = unpack or table.unpack

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
local jit_on = jitmod.status()

-- M7 lift: active M7 diagnostics replace historical M4/M5/M6 strings. M7
-- widens only numeric-string arithmetic coercion from accepted raw table loads;
-- all non-widened assertions below keep their substantive coverage, the
-- historic positive blocks remain intact, and the initial string-load
-- arithmetic outcome is lifted to the pre-registered M7 accepted-trace gate.
local M5_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local PROTO_ERR = "prototype has unsupported flags for M8 JIT"

local checks, failures = 0, 0
local printed_fail = 0
local function verify(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    if printed_fail < 100 then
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

local function trace_link_check(fn, label, want_trace)
  local trace = ju.funcinfo(fn).trace
  if want_trace then
    if jit_on then
      verify(trace > 0, label .. " root trace attached")
      local link_ok = false
      if trace > 0 then
        local ti = ju.traceinfo(trace)
        link_ok = type(ti) == "table" and ti.linktype == "loop" and
                  ti.link == trace
      end
      verify(link_ok, label .. " loop-linked root trace")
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

-- Disable JIT on every driver/helper closure so only tested targets can
-- create traces or side traces.
jitmod.off(verify)
jitmod.off(same)
jitmod.off(load_fresh)
jitmod.off(arglist)
jitmod.off(packret)
jitmod.off(repr)
jitmod.off(invoke_capture)
jitmod.off(dump_bytes)
jitmod.off(bc_list)
jitmod.off(bc_same)
jitmod.off(m2_snapshot)
jitmod.off(m2_same)
jitmod.off(jit_snapshot)
jitmod.off(trace_link_check)

local function check_patch(fn, bc_before, label, trace, expect_trace)
  local after = bc_list(fn)
  if jit_on and (trace > 0 or expect_trace) then
    local changed = {}
    for i = 1, #bc_before do
      if after[i] ~= bc_before[i] then changed[#changed + 1] = i end
    end
    verify(#changed == 1, label .. " exactly one bytecode patch")
    if #changed == 1 then
      local oldop = bit.band(bc_before[changed[1]], 0xff)
      local newop = bit.band(after[changed[1]], 0xff)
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

-- Warm a target until its trace is attached (bounded by enough loop
-- iterations to overcome any hashed hotcounter collision), or for exactly
-- min_calls iterations when tracing is disabled or not expected.
local function warm_until(fn, w, args, min_calls, expect_trace)
  local limit = (jit_on and expect_trace) and 15000 or min_calls
  for i = 1, limit do
    local r = packret(pcall(w, unpack_fn(args, 1, args.n)))
    if not r[1] then return false end
    if jit_on and expect_trace and i >= min_calls and i % 20 == 0 and
       ju.funcinfo(fn).trace > 0 then
      return true
    end
  end
  return true
end
jitmod.off(warm_until)

-- ---------------------------------------------------------------------------
-- API/selftest/stats isolation and rejection contract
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
  same(s0.trace_aborts, 3 * 0, "API rejection no abort")
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, "API rejection leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))

  -- M2 reset and JIT reset counters stay independent.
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
-- Accepted M4 table-load differential families
-- ---------------------------------------------------------------------------
local function run_family(label, src, warm_args, tests, expect_trace)
  local f = load_fresh(src)
  local bc0, dump0 = bc_list(f), dump_bytes(f)
  local m2_0 = m2_snapshot()
  local j0 = jit_snapshot()
  local w, err = xi.jit.compile(f)
  verify(w ~= nil and err == nil, label .. " compile: " .. tostring(err))
  if not w then return end
  same(jit_snapshot().compile_attempts, j0.compile_attempts + 1,
       label .. " compile attempts")
  same(jit_snapshot().compile_rejections, j0.compile_rejections,
       label .. " compile not rejected")
  local oracle = load_fresh(src)
  jitmod.off(oracle)
  local warmed = warm_until(f, w, warm_args, 180, expect_trace)
  verify(warmed, label .. " warmup result")
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, label .. " warming leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
  verify(dump_bytes(f) == dump0, label .. " string.dump stable")
  local trace = trace_link_check(f, label, expect_trace)
  check_patch(f, bc0, label, trace, expect_trace)
  for i = 1, #tests do
    local got = invoke_capture(w, tests[i])
    local want = invoke_capture(oracle, tests[i])
    verify(got == want, label .. "[" .. i .. "] got " .. got ..
                        " want " .. want)
    print("CASE\t" .. label .. "\t" .. i .. "\t" .. got)
  end
  -- Repeated final sample after guard exits must stay stable.
  for i = #tests, math.max(1, #tests - 2), -1 do
    local got = invoke_capture(w, tests[i])
    local want = invoke_capture(oracle, tests[i])
    verify(got == want, label .. " repeat[" .. i .. "] got " .. got ..
                        " want " .. want)
  end
end
jitmod.off(run_family)

do
  local tbl = { [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, [5] = 6,
                [10] = 11, [255] = 7, [-1] = -3, [1.5] = 2.5,
                [1e10] = 9, x = 10, y = 20, n = 5 }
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

  local ops = {
    { "add", "s = s + t.x" },
    { "sub", "s = s - t.x" },
    { "mul", "s = s * t.x" },
    { "div", "s = s / t.x" },
    { "mod", "s = s % t.x" },
    { "unm", "s = s + (-t.x)" }
  }
  for _, op in ipairs(ops) do
    local s = [[return function(t,n)
      local i = 0 local s = 8
      while i < n do ]] .. op[2] .. [[ i = i + 1 end
      return s, i
    end]]
    run_family("op_" .. op[1], s, arglist({ x = 2 }, 4), {
      arglist({ x = 2 }, 4), arglist({ x = 3.5 }, 3),
      arglist({ x = -2.5 }, 2), arglist({ x = 0 }, 3),
      arglist({ x = -0.0 }, 2), arglist({ x = 0 / 0 }, 2),
      arglist({ x = math.huge }, 2), arglist({ x = -math.huge }, 2),
      arglist({ x = "2" }, 3), arglist({ x = "bad" }, 2),
      arglist({ x = nil }, 2), arglist({ x = true }, 2),
      arglist({ x = false }, 2), arglist({ x = {} }, 2),
      arglist({ x = 1e308 }, 3), arglist({ x = 1e-320 }, 2),
      arglist({}, 2), arglist(nil, 2), arglist({ x = 2 }, "3")
    }, true)
  end

  run_family("tgets_latch", [[return function(t,n)
    local i = 0 local s = 0
    while i < n do s = s + t.x i = i + 1 end
    return s end]], arglist({ x = 10 }, 4), {
    arglist({ x = 10 }, 4), arglist({ x = 10 }, 0),
    arglist({ x = 10 }, 1), arglist({ x = 2.5 }, 3),
    arglist({ x = -0.0 }, 2), arglist({ x = 0 / 0 }, 2),
    arglist({ x = math.huge }, 2), arglist({ x = "2" }, 2),
    arglist({}, 2), arglist({ x = 10 }, "2"),
    arglist({ x = 10 }, true), arglist(nil, 2)
  }, true)

  run_family("tgetb_consts", [[return function(t,n)
    local i = 0 local s = 0
    while i < n do s = s + t[0] + t[1] + t[255] i = i + 1 end
    return s end]], arglist(tbl, 4), {
    arglist(tbl, 4), arglist(tbl, 0), arglist(tbl, 1),
    arglist({ [0] = 1, [1] = 2, [255] = 3 }, 3),
    arglist({ [0] = 1, [1] = 2 }, 2),
    arglist({ [0] = 1, [1] = "2", [255] = 3 }, 2),
    arglist({ [0] = 1, [1] = nil, [255] = 3 }, 2),
    arglist({ [0] = 1, [1] = true, [255] = 3 }, 2),
    arglist({}, 2), arglist(nil, 2), arglist(tbl, "2")
  }, true)

  run_family("tgetv_header_phi", [[return function(t,n)
    local i = 1 local s = 0
    while i <= n do s = s + t[i] i = i + 1 end
    return s end]], arglist(tbl, 5), {
    arglist(tbl, 5), arglist(tbl, 0), arglist(tbl, 3),
    arglist({ [1] = 1, [2] = 2.5, [3] = -0.0 }, 3),
    arglist({ [1] = 1, [2] = 0 / 0, [3] = 4 }, 3),
    arglist({ [1] = "2", [2] = 3 }, 2),
    arglist({ [1] = 1, [2] = nil, [3] = 4 }, 3),
    arglist({ [1] = 1, [2] = true }, 2),
    arglist({}, 2), arglist(nil, 2),
    arglist(tbl, "3"), arglist(tbl, true), arglist(tbl, 0 / 0),
    arglist(tbl, -math.huge)
  }, true)

  run_family("tgetv_constant_keys", [[return function(t,n)
    local i = 0 local s = 0
    while i < n do
      s = s + t[2] + t[-1] + t[1.5] + t[0] + t[1e10]
      i = i + 1
    end
    return s end]], arglist(tbl, 3), {
    arglist(tbl, 3), arglist(tbl, 0),
    arglist({ [2] = 1, [-1] = 2, [1.5] = 3, [0] = 4, [1e10] = 5 }, 2),
    arglist({ [2] = 1, [-1] = 2, [1.5] = 3, [0] = 4 }, 2),
    arglist({ [2] = "1", [-1] = 2, [1.5] = 3, [0] = 4, [1e10] = 5 }, 2),
    arglist({ [2] = 0 / 0, [-1] = 2, [1.5] = 3, [0] = 4, [1e10] = 5 }, 2),
    arglist({}, 2), arglist(nil, 2), arglist(tbl, "2")
  }, true)

  run_family("tgetv_outside_key", [[return function(t,n,k)
    local i = 0 local s = 0
    while i < n do s = s + t[k] i = i + 1 end
    return s end]], arglist(tbl, 4, 2), {
    arglist(tbl, 4, 2), arglist(tbl, 4, 1), arglist(tbl, 4, -1),
    arglist(tbl, 4, 1.5), arglist(tbl, 4, 1e10), arglist(tbl, 4, 0),
    arglist(tbl, 4, -0.0), arglist(tbl, 4, 0 / 0),
    arglist(tbl, 4, "x"), arglist(tbl, 4, true), arglist(tbl, 4, nil),
    arglist({ x = 7 }, 3, "x"), arglist({ [2] = 3 }, 3, 2),
    arglist({ [2] = "4" }, 3, 2), arglist({ [2] = nil }, 2, 2),
    arglist(nil, 2, 2), arglist(tbl, "2", 2)
  }, true)

  run_family("table_alias_mov", [[return function(t,n)
    local u = t local i = 0 local s = 0
    while i < n do s = s + u[i] + u.x i = i + 1 end
    return s end]], arglist(tbl, 4), {
    arglist(tbl, 4), arglist({ [0] = 1, [1] = 2, x = 5 }, 2),
    arglist({ [0] = 1, [1] = 2 }, 2), arglist({}, 2), arglist(nil, 2)
  }, true)

  run_family("multiple_table_bases", [[return function(a,b,n)
    local i = 0 local s = 0
    while i < n do s = s + a[i] + b.x + a[1] i = i + 1 end
    return s end]], arglist(tbl, { x = 7 }, 4), {
    arglist(tbl, { x = 7 }, 4),
    arglist({ [0] = 1, [1] = 2 }, { x = 2.5 }, 2),
    arglist(tbl, {}, 2), arglist({}, { x = 7 }, 2),
    arglist(tbl, { x = "3" }, 2), arglist(tbl, { x = nil }, 2),
    arglist(nil, { x = 1 }, 2), arglist(tbl, nil, 2)
  }, true)

  run_family("header_tgets_right_lt", [[return function(t,n)
    local i = 0 local s = 0
    while i < t.lim do s = s + i i = i + 1 end
    return s, i end]], arglist({ lim = 5 }, 5), {
    arglist({ lim = 5 }, 5), arglist({ lim = 0 }, 5),
    arglist({ lim = 1 }, 5), arglist({ lim = 3.5 }, 5),
    arglist({ lim = -1 }, 5), arglist({ lim = 0 / 0 }, 5),
    arglist({ lim = -math.huge }, 5), arglist({ lim = "4" }, 5),
    arglist({ lim = true }, 5), arglist({}, 5), arglist(nil, 5)
  }, true)

  run_family("header_tgets_right_le", [[return function(t,n)
    local i = 0 local s = 0
    while i <= t.lim do s = s + i i = i + 1 end
    return s, i end]], arglist({ lim = 4 }, 4), {
    arglist({ lim = 4 }, 4), arglist({ lim = 0 }, 4),
    arglist({ lim = 2.5 }, 4), arglist({ lim = -1 }, 4),
    arglist({ lim = 0 / 0 }, 4), arglist({ lim = "3" }, 4),
    arglist({ lim = false }, 4), arglist({}, 4)
  }, true)

  run_family("header_tgets_left_gt", [[return function(t,n)
    local i = 0 local s = 0
    while t.lo > i do s = s + i i = i + 1 end
    return s, i end]], arglist({ lo = 5 }, 5), {
    arglist({ lo = 5 }, 5), arglist({ lo = 0 }, 5),
    arglist({ lo = 3.5 }, 5), arglist({ lo = -1 }, 5),
    arglist({ lo = 0 / 0 }, 5), arglist({ lo = -math.huge }, 5),
    arglist({ lo = "5" }, 5), arglist({ lo = true }, 5), arglist({}, 5)
  }, true)

  run_family("header_tgets_left_ge", [[return function(t,n)
    local i = 0 local s = 0
    while t.lo >= i do s = s + i i = i + 1 end
    return s, i end]], arglist({ lo = 4 }, 4), {
    arglist({ lo = 4 }, 4), arglist({ lo = 0 }, 4),
    arglist({ lo = 2.5 }, 4), arglist({ lo = -1 }, 4),
    arglist({ lo = 0 / 0 }, 4), arglist({ lo = "3" }, 4),
    arglist({ lo = false }, 4), arglist({}, 4)
  }, true)

  run_family("header_tgetv_phi_compare", [[return function(t,n)
    local i = 0 local s = 0
    while t[i] < t.lim do s = s + i i = i + 1 end
    return s, i end]],
    arglist({ [0] = 0, [1] = 1, [2] = 2, [3] = 3, [4] = 4, lim = 4 }, 4), {
    arglist({ [0] = 0, [1] = 1, [2] = 2, [3] = 3, [4] = 4, lim = 4 }, 4),
    arglist({ [0] = 10, lim = 4 }, 4),
    arglist({ [0] = 0 / 0, lim = 4 }, 4),
    arglist({ [0] = -1, [1] = 0, [2] = 1, lim = 3 }, 3),
    arglist({ [0] = 0, [1] = "1", lim = 3 }, 3),
    arglist({ [0] = 0, [1] = nil, lim = 3 }, 3),
    arglist({ [0] = 0, lim = "2" }, 3),
    arglist({}, 3)
  }, true)

  run_family("header_tgetb_arith", [[return function(t,n)
    local i = 0 local s = 0
    while i + t[1] < n do s = s + i i = i + 1 end
    return s, i end]], arglist({ [1] = 2 }, 8), {
    arglist({ [1] = 2 }, 8), arglist({ [1] = 0 }, 5),
    arglist({ [1] = 2.5 }, 8), arglist({ [1] = 0 / 0 }, 8),
    arglist({ [1] = math.huge }, 8), arglist({ [1] = "2" }, 8),
    arglist({ [1] = "bad" }, 8), arglist({ [1] = true }, 8),
    arglist({}, 8), arglist({ [1] = 2 }, "8")
  }, true)

  local htbl = { [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, x = 5 }
  run_family("header_plus_latch_reads", [[return function(t,n)
    local i = 0 local s = 0
    while t.x > i do s = s + t.x + t[1] + t[i] i = i + 1 end
    return s, i end]], arglist(htbl, 5), {
    arglist(htbl, 5), arglist(htbl, 0), arglist(htbl, 2),
    arglist({ [0] = 1, [1] = 2, [2] = 3, x = 3 }, 5),
    arglist({ [0] = 1, [1] = 2, [2] = 3, x = 2.5 }, 5),
    arglist({ [0] = 1, [1] = 2, [2] = 3, x = "3" }, 5),
    arglist({ [0] = 1, [1] = 2, [2] = 3, x = nil }, 5),
    arglist({ [0] = 1, [1] = 2, [2] = 3, x = 0 / 0 }, 5),
    arglist({ [0] = 1, [1] = 2, [2] = 3, x = -1 }, 5)
  }, true)

  run_family("mov_table_result", [[return function(t,n)
    local i = 0 local s = 0
    while i < n do
      local u = t.x
      local v = u
      s = s + v
      i = i + 1
    end
    return s end]], arglist({ x = 3 }, 4), {
    arglist({ x = 3 }, 4), arglist({ x = 2.5 }, 3),
    arglist({ x = "4" }, 2), arglist({ x = nil }, 2), arglist({}, 2)
  }, true)

  run_family("dead_and_live_numeric_phi", [[return function(t,n)
    local i = 0 local s = 0 local d = 7
    while i < n do s = s + t.x + i d = d i = i + 1 end
    return s, d end]], arglist({ x = 2 }, 4), {
    arglist({ x = 2 }, 4), arglist({ x = 2 }, 0),
    arglist({ x = 2.5 }, 3), arglist({ x = "2" }, 2),
    arglist({ x = nil }, 2), arglist({}, 2)
  }, true)

  run_family("multi_return_and_args", [[return function(t,n)
    local i = 0 local s = 0
    while i < n do s = s + t.x i = i + 1 end
    return s, i, n end]], arglist({ x = 5 }, 3), {
    arglist({ x = 5 }, 3), arglist({ x = 5 }, 0),
    arglist({ x = 5 }, "3"), arglist({ x = 5 }, nil),
    arglist({ x = 5 }, 3, 99), arglist({ x = "2" }, 3),
    arglist({ x = nil }, 2), arglist({}, 2)
  }, true)
end

-- Fractional/non-array and negative-start TGETV edge shapes (semantics always
-- exact; trace may be built or cleanly aborted depending on table layout).
do
  local frac_src = [[return function(t,n)
    local i = 0.5 local s = 0
    while i < n do s = s + t[i] i = i + 1 end
    return s end]]
  run_family("tgetv_frac_hash_keys", frac_src,
    arglist({ [0.5] = 1, [1.5] = 2, [2.5] = 3, x = 9 }, 2.5), {
      arglist({ [0.5] = 1, [1.5] = 2, [2.5] = 3, x = 9 }, 2.5),
      arglist({ [0.5] = 1.5, [1.5] = -2.5, [2.5] = 0 }, 3),
      arglist({ [0.5] = 1, [1.5] = "2", [2.5] = 3 }, 2),
      arglist({ [0.5] = 1, [1.5] = nil, [2.5] = 3 }, 2),
      arglist({}, 1.5), arglist(nil, 2)
    }, false)

  local neg_src = [[return function(t,n)
    local i = -2 local s = 0
    while i < n do s = s + t[i] i = i + 1 end
    return s end]]
  run_family("tgetv_neg_start", neg_src,
    arglist({ [-2] = 1, [-1] = 2, [0] = 3, x = 9 }, 1), {
      arglist({ [-2] = 1, [-1] = 2, x = 9 }, 1),
      arglist({ [-2] = 1, [-1] = 2, [0] = 3, x = 9 }, 1),
      arglist({ [-2] = 1, [-1] = "2", [0] = 3 }, 0),
      arglist({ [-2] = nil, [-1] = 2 }, 0),
      arglist({}, 0), arglist(nil, 0)
    }, false)
end

-- ---------------------------------------------------------------------------
-- Metatable exact fallback, metamethod-once, and guard exit progress
-- ---------------------------------------------------------------------------
do
  local mt_src = [[return function(t,n)
    local i = 0 local s = 0
    while i < n do s = s + t.x + t[1] + t[i] i = i + 1 end
    return s end]]
  local function mt_table()
    return { [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, x = 10 }
  end
  jitmod.off(mt_table)

  -- Warm plain table trace, then attach metatable: guard must exit safely.
  local f = load_fresh(mt_src)
  local w = assert(xi.jit.compile(f))
  local mtwarm = mt_table()
  assert(warm_until(f, w, arglist(mtwarm, 4), 180, true))
  assert(w(mtwarm, 4) == 4 * (10 + 2) + 10)
  local trace = trace_link_check(f, "meta warm", true)

  local mm_count, new_count = 0, 0
  local function idx_mm(tt, k) mm_count = mm_count + 1 return 7 end
  local function ni_mm(tt, k, v) new_count = new_count + 1 rawset(tt, k, v) end
  jitmod.off(idx_mm)
  jitmod.off(ni_mm)
  local mt = { __index = idx_mm, __newindex = ni_mm }
  local t = mt_table()
  setmetatable(t, mt)
  local before = mm_count
  local got = invoke_capture(w, arglist(t, 4))
  same(got, invoke_capture(load_fresh(mt_src), arglist(t, 4)),
       "meta present raw keys differential")
  same(mm_count - before, 0, "meta present raw keys no __index")
  same(new_count, 0, "meta present no __newindex")

  -- Missing key goes through __index exactly once per read; no duplicates.
  t.x = nil
  local oracle = load_fresh(mt_src); jitmod.off(oracle)
  local want = invoke_capture(oracle, arglist(t, 4))
  before = mm_count
  got = invoke_capture(w, arglist(t, 4))
  same(got, want, "meta missing field differential")
  same(mm_count - before, 4, "meta __index invoked once per missing read")
  same(new_count, 0, "meta missing field no __newindex")

  -- Missing array key also invokes __index once per read: x missing (3),
  -- t[1] missing (3), and t[i] missing at i=1 (1) = 7 per call.
  t[1] = nil
  want = invoke_capture(oracle, arglist(t, 3))
  before = mm_count
  got = invoke_capture(w, arglist(t, 3))
  same(got, want, "meta missing array differential")
  same(mm_count - before, 7, "meta array __index exact count")
  same(new_count, 0, "meta array no __newindex")

  -- Repeated exits make progress and never create new XI traces/side traces.
  local j0 = jit_snapshot()
  local st0 = ju.stats()
  local okrep = true
  local want_rep = invoke_capture(oracle, arglist(t, 4))
  for _ = 1, 250 do
    local r = invoke_capture(w, arglist(t, 4))
    if r ~= want_rep then okrep = false break end
  end
  verify(okrep, "meta repeated guard exits progress")
  same(jit_snapshot().trace_built, j0.trace_built,
       "meta exits build no XI traces")
  same(jit_snapshot().trace_aborts, j0.trace_aborts,
       "meta exits abort no traces")
  if jit_on then
    same(ju.stats().compiled, st0.compiled, "meta exits build no side traces")
    same(ju.funcinfo(f).trace, trace, "meta root trace remains attached")
    local ti = ju.traceinfo(trace)
    verify(type(ti) == "table" and ti.linktype == "loop" and ti.link == trace,
           "meta root trace stays loop-linked")
  else
    same(ju.funcinfo(f).trace, 0, "-joff meta no trace")
    same(ju.stats().compiled, st0.compiled, "-joff meta no side traces")
    verify(not jit_on, "-joff meta mode")
  end

  -- Table-valued __index chain.
  local t2 = mt_table()
  t2.x = nil
  setmetatable(t2, { __index = { x = 9 } })
  same(invoke_capture(w, arglist(t2, 3)),
       invoke_capture(oracle, arglist(t2, 3)),
       "meta table __index chain differential")

  -- Clear global penalty/blacklist state before fresh-proto abort checks so
  -- earlier abort penalties cannot suppress attempts via bytecode address reuse.
  jitmod.flush()

  -- Initial metatable table: clean build abort/no trace, exact fallback once.
  local init_count = 0
  local function init_mm(tt, k) init_count = init_count + 1 return 3 end
  jitmod.off(init_mm)
  local init_t = setmetatable({ [0] = 1, [1] = 2, [2] = 3 }, { __index = init_mm })
  local mf = load_fresh([[return function(t,n)
    local i = 0 local r = 0
    while i < n do r = r + t[i] i = i + 1 end return r end]])
  local mw = assert(xi.jit.compile(mf))
  local js0 = jit_snapshot()
  local m2_0 = m2_snapshot()
  local big_n = 40000
  local r = packret(pcall(mw, init_t, big_n))
  local okinit = r[1] and r[2] == 3 * big_n - 3
  verify(okinit, "initial metatable interpreter result")
  same(init_count, big_n - 3, "initial metatable __index exact count")
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, "initial metatable leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
  local js1 = jit_snapshot()
  if jit_on then
    verify(js1.trace_aborts > js0.trace_aborts,
           "initial metatable abort counted")
    same(js1.trace_built, js0.trace_built,
         "initial metatable no trace built")
    same(ju.funcinfo(mf).trace, 0, "initial metatable no attached trace")
  else
    same(js1.trace_aborts, js0.trace_aborts,
         "-joff initial metatable no abort")
    same(js1.trace_built, js0.trace_built,
         "-joff initial metatable no build")
    same(ju.funcinfo(mf).trace, 0, "-joff initial metatable no trace")
  end
  local mo = load_fresh([[return function(t,n)
    local i = 0 local r = 0
    while i < n do r = r + t[i] i = i + 1 end return r end]])
  jitmod.off(mo)
  init_count = 0
  local want_init = invoke_capture(mo, arglist(init_t, 5))
  same(invoke_capture(mw, arglist(init_t, 5)), want_init,
       "initial metatable differential")
end

-- ---------------------------------------------------------------------------
-- Table mutation / shape / value / type changes and progress
-- ---------------------------------------------------------------------------
do
  local mut_src = [[return function(t,n)
    local i = 0 local s = 0
    while i < n do s = s + t.x + t[1] + t[i] i = i + 1 end
    return s end]]
  local function base_tbl()
    return { [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, x = 10 }
  end
  jitmod.off(base_tbl)
  local f = load_fresh(mut_src)
  local w = assert(xi.jit.compile(f))
  local mbase = base_tbl()
  assert(warm_until(f, w, arglist(mbase, 5), 180, true))
  assert(w(mbase, 5) == 75)
  local trace = trace_link_check(f, "morph trace", true)
  local oracle = load_fresh(mut_src); jitmod.off(oracle)
  local js0 = jit_snapshot()
  local st0 = ju.stats()

  local function diff(label, t, n)
    local got = invoke_capture(w, arglist(t, n))
    local want = invoke_capture(oracle, arglist(t, n))
    verify(got == want, label .. ": got " .. got .. " want " .. want)
    print("MORPH\t" .. label .. "\t" .. got)
    return got
  end
  jitmod.off(diff)

  local t = base_tbl(); t[2] = 30
  diff("numeric value change", t, 5)
  t[2] = "3"
  diff("numeric string value", t, 5)
  t[2] = "bad"
  diff("nonnumeric string error", t, 5)
  t[2] = nil
  diff("missing array key error", t, 5)
  t[2] = true
  diff("boolean value error", t, 5)
  t[2] = {}
  diff("table value error", t, 5)
  t[2] = 0 / 0
  diff("nan value", t, 5)
  t[2] = math.huge
  diff("inf value", t, 5)
  t[2] = -0.0
  diff("negzero value", t, 5)
  t[2] = 3
  t.x = nil
  diff("missing hash key error", t, 5)
  t.x = "2.5"
  diff("hash string coercion", t, 5)
  t.x = {}
  diff("hash table error", t, 5)
  t.x = 10

  -- Shape mutations: resize array, add hash entries, clear table.
  local t2 = base_tbl(); t2[10] = 11; t2[200] = 22; t2[1e6] = 33
  diff("array growth shape", t2, 5)
  local t3 = base_tbl(); for k = 1, 60 do t3["k" .. k] = k end
  diff("hash rehash shape", t3, 5)
  local t4 = {}
  diff("empty table error", t4, 3)
  local t5 = { x = 10, [1] = 2 }
  diff("hash-only table", t5, 3)

  -- Repeated guard-exit errors must progress and not create side traces.
  local okrep = true
  local bad_t = base_tbl(); bad_t[2] = "bad"
  for _ = 1, 200 do
    local ok, v = pcall(w, bad_t, 5)
    if ok or type(v) ~= "string" then okrep = false break end
  end
  verify(okrep, "repeated HLOAD guard exits error progress")
  same(jit_snapshot().trace_built, js0.trace_built,
       "morph exits build no XI traces")
  same(jit_snapshot().trace_aborts, js0.trace_aborts,
       "morph exits abort no traces")
  if jit_on then
    same(ju.stats().compiled, st0.compiled, "morph exits build no side traces")
    same(ju.funcinfo(f).trace, trace, "morph root trace remains attached")
  else
    same(ju.funcinfo(f).trace, 0, "-joff morph no trace")
    same(ju.stats().compiled, st0.compiled, "-joff morph no side traces")
  end

  -- Zero-trip guard exits after trace build.
  local okz = true
  for _ = 1, 300 do
    if w(base_tbl(), 0) ~= 0 then okz = false break end
  end
  verify(okz, "zero-trip repeated exits progress")
  same(jit_snapshot().trace_built, js0.trace_built,
       "zero-trip exits build no XI traces")
  if jit_on then
    same(ju.stats().compiled, st0.compiled, "zero-trip exits no side traces")
    same(ju.funcinfo(f).trace, trace, "zero-trip root trace attached")
  else
    same(ju.funcinfo(f).trace, 0, "-joff zero-trip no trace")
    verify(not jit_on, "-joff zero-trip mode")
  end
end

-- ---------------------------------------------------------------------------
-- Parameter-key guard exits, nonnumeric runtime keys, and line hooks
-- ---------------------------------------------------------------------------
do
  local key_src = [[return function(t,n,k)
    local i = 0 local s = 0
    while i < n do s = s + t[k] i = i + 1 end
    return s end]]
  local f = load_fresh(key_src)
  local w = assert(xi.jit.compile(f))
  local kwarm = { [2] = 3, x = 7 }
  assert(warm_until(f, w, arglist(kwarm, 4, 2), 180, true))
  assert(w(kwarm, 4, 2) == 12)
  local trace = trace_link_check(f, "param key trace", true)
  local oracle = load_fresh(key_src); jitmod.off(oracle)
  local js0 = jit_snapshot()
  local st0 = ju.stats()
  local function diff(label, t, n, k)
    local got = invoke_capture(w, arglist(t, n, k))
    local want = invoke_capture(oracle, arglist(t, n, k))
    verify(got == want, label .. ": got " .. got .. " want " .. want)
    print("KEY\t" .. label .. "\t" .. got)
    return got
  end
  jitmod.off(diff)

  diff("numeric key", { [2] = 3 }, 4, 2)
  diff("string key existing", { [2] = 3, x = 7 }, 4, "x")
  diff("string key missing", { [2] = 3 }, 4, "x")
  diff("bool key missing", { [2] = 3 }, 3, true)
  diff("nil key error", { [2] = 3 }, 3, nil)
  diff("nan key error", { [2] = 3 }, 3, 0 / 0)
  diff("table key error", { [2] = 3 }, 3, {})
  diff("string value coercion", { [2] = "4" }, 3, 2)
  diff("missing value error", { [2] = nil }, 3, 2)
  diff("string key value", { x = "5" }, 2, "x")

  local okrep = true
  local kt = { [2] = 3, x = 7 }
  for _ = 1, 220 do
    if w(kt, 4, "x") ~= 28 then okrep = false break end
  end
  verify(okrep, "repeated key guard exits progress")
  same(jit_snapshot().trace_built, js0.trace_built,
       "key exits build no XI traces")
  same(jit_snapshot().trace_aborts, js0.trace_aborts,
       "key exits abort no traces")
  if jit_on then
    same(ju.stats().compiled, st0.compiled, "key exits build no side traces")
    same(ju.funcinfo(f).trace, trace, "key trace remains attached")
  else
    same(ju.funcinfo(f).trace, 0, "-joff key exits no trace")
    verify(not jit_on, "-joff key exits mode")
  end

  -- Line hooks resume after a metatable guard exit.
  local hook_src = [[return function(t,n)
    local i = 0
    local s = 0
    while i < n do
      s = s + t.x
      i = i + 1
    end
    return s
  end]]
  local hf = load_fresh(hook_src)
  local hw = assert(xi.jit.compile(hf))
  assert(warm_until(hf, hw, arglist({ x = 2 }, 3), 180, true))
  local ht = { x = 2 }
  local mmc = 0
  local function hmm(tt, k) mmc = mmc + 1 return 5 end
  jitmod.off(hmm)
  setmetatable(ht, { __index = hmm })
  ht.x = nil
  local hook_lines = 0
  local function lhook(ev, line) hook_lines = hook_lines + 1 end
  jitmod.off(lhook)
  debug.sethook(lhook, "l")
  local okh, rh = pcall(hw, ht, 3)
  debug.sethook()
  verify(okh and rh == 15, "line hook guard exit result")
  verify(hook_lines > 0, "line hook resumes after table guard exit")
  same(mmc, 3, "line hook metamethod count exact")
  print("HOOK\t" .. invoke_capture(hw, arglist({ x = 2 }, 3)))
end

-- ---------------------------------------------------------------------------
-- Clean build aborts for nonnumeric loaded value / key; dead load
-- ---------------------------------------------------------------------------
do
  jitmod.flush()  -- clear stale abort penalty PC cache before fresh protos
  local m2_0 = m2_snapshot()

  local dead_src = [[return function(t,n)
    local i = 0 local s = 0
    while i < n do
      local ignored = t.bad
      s = s + i
      i = i + 1
    end
    return s end]]
  local df = load_fresh(dead_src)
  local d_dump = dump_bytes(df)
  local dw, derr = xi.jit.compile(df)
  verify(dw ~= nil and derr == nil, "dead load compiles: " .. tostring(derr))
  local jd0 = jit_snapshot()
  local big_n = 40000
  local r = packret(pcall(dw, { bad = "str" }, big_n))
  local okd = r[1] and r[2] == big_n * (big_n - 1) / 2
  verify(okd, "dead nonnumeric load interpreter result")
  same(dump_bytes(df), d_dump, "dead load dump stable")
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
  same(invoke_capture(dw, arglist({ bad = "str" }, 3)),
       invoke_capture(do_, arglist({ bad = "str" }, 3)),
       "dead nonnumeric load differential")
  same(invoke_capture(dw, arglist({ bad = true }, 3)),
       invoke_capture(do_, arglist({ bad = true }, 3)),
       "dead boolean load differential")

  local init_src = [[return function(t,n)
    local i = 0 local s = 0
    while i < n do s = s + t.x i = i + 1 end
    return s end]]
  local sf = load_fresh(init_src)
  local sw, serr = xi.jit.compile(sf)
  verify(sw ~= nil and serr == nil, "string load compiles: " .. tostring(serr))
  local js0 = jit_snapshot()
  local big_n = 40000
  local r = packret(pcall(sw, { x = "2" }, big_n))
  local oks = r[1] and r[2] == 2 * big_n
  verify(oks, "initial string coercion result")
  local js1 = jit_snapshot()
  if jit_on then
    verify(js1.trace_built > js0.trace_built,
           "M7 lift initial string coercion trace built")
    same(js1.trace_aborts, js0.trace_aborts,
         "M7 lift initial string coercion no abort")
    verify(ju.funcinfo(sf).trace > 0,
           "M7 lift initial string coercion trace attached")
  else
    same(js1.trace_aborts, js0.trace_aborts,
         "-joff initial string coercion no abort")
    same(js1.trace_built, js0.trace_built,
         "-joff initial string coercion no build")
    same(ju.funcinfo(sf).trace, 0, "-joff initial string coercion no trace")
  end
  same(invoke_capture(sw, arglist({ x = "2" }, 3)),
       invoke_capture(load_fresh(init_src), arglist({ x = "2" }, 3)),
       "initial string coercion differential")
  same(invoke_capture(sw, arglist({ x = "bad" }, 3)),
       invoke_capture(load_fresh(init_src), arglist({ x = "bad" }, 3)),
       "initial nonnumeric string error differential")
  same(invoke_capture(sw, arglist({ x = {} }, 3)),
       invoke_capture(load_fresh(init_src), arglist({ x = {} }, 3)),
       "initial table value error differential")

  local init_key_src = [[return function(t,n,k)
    local i = 0 local s = 0
    while i < n do s = s + t[k] i = i + 1 end
    return s end]]
  local kf = load_fresh(init_key_src)
  local kw, kerr = xi.jit.compile(kf)
  verify(kw ~= nil and kerr == nil, "string key compiles: " .. tostring(kerr))
  local jk0 = jit_snapshot()
  local big_n = 40000
  local r = packret(pcall(kw, { x = 7 }, big_n, "x"))
  local okk = r[1] and r[2] == 7 * big_n
  verify(okk, "initial string key interpreter result")
  local jk1 = jit_snapshot()
  if jit_on then
    verify(jk1.trace_aborts > jk0.trace_aborts,
           "initial nonnumeric key abort counted")
    same(jk1.trace_built, jk0.trace_built,
         "initial nonnumeric key no trace built")
    same(ju.funcinfo(kf).trace, 0, "initial nonnumeric key no trace attached")
  else
    same(jk1.trace_aborts, jk0.trace_aborts,
         "-joff initial nonnumeric key no abort")
    same(jk1.trace_built, jk0.trace_built,
         "-joff initial nonnumeric key no build")
    same(ju.funcinfo(kf).trace, 0, "-joff initial nonnumeric key no trace")
  end
  same(invoke_capture(kw, arglist({ x = 7 }, 3, "x")),
       invoke_capture(load_fresh(init_key_src), arglist({ x = 7 }, 3, "x")),
       "initial string key differential")
  same(invoke_capture(kw, arglist({ x = 7 }, 3, true)),
       invoke_capture(load_fresh(init_key_src), arglist({ x = 7 }, 3, true)),
       "initial bool key error differential")
  same(invoke_capture(kw, arglist({ x = "4" }, 3, "x")),
       invoke_capture(load_fresh(init_key_src), arglist({ x = "4" }, 3, "x")),
       "initial string key value coercion differential")

  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, "abort section leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
end

-- ---------------------------------------------------------------------------
-- Negative eligibility / API isolation matrix
-- ---------------------------------------------------------------------------
do
  local rejects = {
    { "upvalue", [[local u=1 return function(n)
      local i=0 local s=0 while i<n do s=s+u i=i+1 end return s end]], M5_ERR },
    { "call", [[local function id(x) return x end return function(n)
      local i=0 local s=0 while i<n do s=s+id(i) i=i+1 end return s end]], M5_ERR },
    { "alloc_tnew", [[return function(n) local i=0
      while i<n do local t={} i=i+1 end return i end]], M5_ERR },
    -- M6 lift: `table_store_local` and `table_store_param` are accepted and
    -- exercised positively in the M6-lift block below.
    -- M5 lift: `not`, `boolean_phi`, `branch_body`, and
    -- `short_circuit_header` are accepted under M5 and covered positively in
    -- the M5 accepted-shape block below.
    { "nested_loop", [[return function(n) local i=0 local s=0
      while i<n do local j=0 while j<2 do s=s+j j=j+1 end i=i+1 end
      return s end]], M5_ERR },
    { "return_in_loop", [[return function(n) local i=0 local s=0
      while i<n do if i==2 then return s end s=s+i i=i+1 end
      return s end]], M5_ERR },
    { "two_loops", [[return function(n) local i=0 local s=0
      while i<n do s=s+i i=i+1 end
      local j=0 while j<n do s=s+j j=j+1 end return s end]], M5_ERR },
    { "dynamic_key_expr", [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t[i+1] i=i+1 end return s end]], M5_ERR },
    { "tget_result_base", [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t[i][1] i=i+1 end return s end]], M5_ERR },
    { "tget_result_carried", [[return function(t,n) local i=0 local x=0
      while i<n do x=t[i] i=i+1 end return x end]], M5_ERR },
    { "tget_result_equality", [[return function(t,n) local i=0 local r=0
      while t[i] == 1 do r=r+i i=i+1 end return r end]], M5_ERR },
    { "table_phi_loop", [[return function(a,b,n) local u=a local i=0 local s=0
      while i<n do s=s+u[i] u=b i=i+1 end return s end]], M5_ERR },
    { "string_variable_key", [[return function(t,n) local k="x" local i=0 local r=0
      while i<n do r=r+t[k] i=i+1 end return r end]], M5_ERR },
    { "boolean_key", [[return function(t,n) local i=0 local r=0
      while i<n do r=r+t[true] i=i+1 end return r end]], M5_ERR },
    { "nil_key", [[return function(t,n) local i=0 local r=0
      while i<n do r=r+t[nil] i=i+1 end return r end]], M5_ERR },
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
                err:find("M3", 1, true) ~= nil),
           "reject " .. label .. " no stale M3 error")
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

  -- M2 unit wrapper surviving JIT rejection.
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
-- M6-lift accepted shapes: table_store_local and table_store_param were M4
-- rejections and are accepted under M6 raw-store loop slicing. Keep exact
-- differential, returned/effect semantics, and trace-or-clean/-joff checks.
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
    local warm_ok = true
    local want_warm = invoke_capture(oracle, arglist({}, warm_n))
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
    local newop = -1
    local oldop = -1
    if patch_ok then
      for i = 1, #bc0 do
        if after[i] ~= bc0[i] then
          changed = changed + 1
          oldop = bit.band(bc0[i], 0xff)
          newop = bit.band(after[i], 0xff)
        end
      end
      patch_ok = (changed <= 1) and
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
  m6_lift("table_store_param", [[return function(t,n) local i=0 local r=0
    while i<n do t[1]=i r=r+t[1] i=i+1 end return r end]], 5, {0, 1, 5})
end

-- ---------------------------------------------------------------------------
-- M5-lift accepted shapes: previously M4 rejections, now accepted by M5.
-- Retain substantive compile/differential/trace coverage instead of silently
-- dropping those rejection-matrix entries. Dynamic boolean loop-carried PHIs
-- may either build a valid loop trace or take a clean no-trace path (clean
-- abort, or deferred trace start when LuaJIT's 64-slot hashed hotcount was
-- left high by earlier corpus cases) with no bytecode mutation; all paths
-- must preserve exact differential results and truthful stats.
-- ---------------------------------------------------------------------------
do
  local accepts = {
    { "not", [[return function(n) local i=0 local b=false
      while i<n do b=not b i=i+1 end return b end]], arglist(3) },
    { "boolean_phi", [[return function(n) local i=0 local b=true
      while i<n do b=(i==0) i=i+1 end return b end]], arglist(3) },
    { "branch_body", [[return function(n) local i=0 local s=0
      while i<n do if i==1 then s=s+1 end i=i+1 end return s end]],
      arglist(3) },
    { "short_circuit_header", [[return function(n) local i=0 local s=0
      while i%4~=0 or i==0 do s=s+i i=i+1 end return s end]], arglist(3) },
  }
  for _, c in ipairs(accepts) do
    local label, src, args = c[1], c[2], c[3]
    local f = load_fresh(src)
    local oracle = load_fresh(src); jitmod.off(oracle)
    local bc0, dump0 = bc_list(f), dump_bytes(f)
    local m2_0 = m2_snapshot()
    local j0 = jit_snapshot()
    local w, err = xi.jit.compile(f)
    verify(w ~= nil and err == nil,
           "M5 lift accept " .. label .. " compile: " .. tostring(err))
    local j1 = jit_snapshot()
    same(j1.compile_attempts, j0.compile_attempts + 1,
         "M5 lift accept " .. label .. " attempts")
    same(j1.compile_rejections, j0.compile_rejections,
         "M5 lift accept " .. label .. " not rejected")
    verify(bc_same(bc_list(f), bc0),
           "M5 lift accept " .. label .. " bytecode stable at compile")
    same(dump_bytes(f), dump0,
         "M5 lift accept " .. label .. " dump stable at compile")
    local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
    verify(m2ok, "M5 lift accept " .. label .. " M2 stats isolated" ..
                  (m2why and (" (" .. m2why .. ")") or ""))
    if w then
      local want = invoke_capture(oracle, args)
      local warmok = true
      for _ = 1, 220 do
        if invoke_capture(w, args) ~= want then warmok = false break end
      end
      verify(warmok, "M5 lift accept " .. label .. " warm differential")
      same(invoke_capture(w, args), want,
           "M5 lift accept " .. label .. " post-warm differential")
      local m2ok2, m2why2 = m2_same(m2_snapshot(), m2_0)
      verify(m2ok2, "M5 lift accept " .. label .. " warm M2 stats isolated" ..
                   (m2why2 and (" (" .. m2why2 .. ")") or ""))
      local j2 = jit_snapshot()
      if jit_on then
        if label == "boolean_phi" then
          local tr = ju.funcinfo(f).trace
          local trace_path = tr > 0
          local stats_ok, link_ok, artifact_ok
          if trace_path then
            local ti = ju.traceinfo(tr)
            link_ok = type(ti) == "table" and ti.linktype == "loop" and
                      ti.link == tr
            local after = bc_list(f)
            local changed = {}
            for i = 1, #bc0 do
              if after[i] ~= bc0[i] then changed[#changed + 1] = i end
            end
            local patch_ok = (#changed == 1 and
                              bit.band(bc0[changed[1]], 0xff) == 85 and
                              bit.band(after[changed[1]], 0xff) == 87)
            stats_ok = j2.trace_built > j1.trace_built and
                       j2.trace_aborts >= j1.trace_aborts
            artifact_ok = patch_ok
          else
            link_ok = true
            stats_ok = j2.trace_built == j1.trace_built and
                       j2.trace_aborts >= j1.trace_aborts
            artifact_ok = bc_same(bc_list(f), bc0) and
                          dump_bytes(f) == dump0
          end
          verify(stats_ok,
                 "M5 lift accept boolean_phi trace-or-clean stats")
          verify(link_ok,
                 "M5 lift accept boolean_phi loop-linked trace if built")
          verify(artifact_ok,
                 "M5 lift accept boolean_phi trace patch or clean no-trace state")
        elseif label == "short_circuit_header" then
          verify(j2.trace_built > j1.trace_built,
                 "M5 lift accept short_circuit_header trace built")
          local tr = ju.funcinfo(f).trace
          verify(tr > 0,
                 "M5 lift accept short_circuit_header root trace attached")
          if tr > 0 then
            local ti = ju.traceinfo(tr)
            verify(type(ti) == "table" and ti.linktype == "loop" and
                   ti.link == tr,
                   "M5 lift accept short_circuit_header root trace loop-linked")
          else
            verify(false,
                   "M5 lift accept short_circuit_header root trace loop-linked")
          end
        else
          verify(j2.trace_built >= j1.trace_built and
                 j2.trace_aborts >= j1.trace_aborts,
                 "M5 lift accept " .. label .. " stats monotonic")
        end
      else
        same(ju.funcinfo(f).trace, 0,
             "M5 lift accept " .. label .. " -joff no trace")
        verify(not jit_on, "-joff mode")
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Serialization / preload provenance, dump stability before/after patch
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
    return bit.bxor(c, 0xffffffff)
  end
  local function fix_crc(blob)
    return write32(blob, 16, crc32(blob:sub(49)))
  end
  local function blob_layout(blob)
    local nb = read32(blob, 52)
    local ni = read32(blob, 56)
    local nph = read32(blob, 60)
    local npa = read32(blob, 64)
    local npr = read32(blob, 68)
    local nc = read32(blob, 72)
    local ndefs = read32(blob, 76)
    local nop = read32(blob, 80)
    local nds = read32(blob, 84)
    local nloops = read32(blob, 88)
    local blocks_off = 92
    local ins_off = blocks_off + nb * 44
    local phi_off = ins_off + ni * 28
    local phiang_off = phi_off + nph * 16
    local preds_off = phiang_off + npa * 4
    local consts_off = preds_off + npr * 4
    local opargs_off = consts_off + nc * 16
    local numparams = read32(blob, 28)
    local preq_off = opargs_off + nop * 4
    local defslots_off = preq_off + numparams
    local loops_off = defslots_off + nds * 8
    local total = loops_off + nloops * 20
    return {
      nb = nb, ni = ni, nc = nc, ndefs = ndefs, nds = nds,
      nloops = nloops, numparams = numparams,
      blocks_off = blocks_off, ins_off = ins_off, consts_off = consts_off,
      preq_off = preq_off, defslots_off = defslots_off, total = total
    }
  end
  jitmod.off(read32)
  jitmod.off(write32)
  jitmod.off(write8)
  jitmod.off(crc32)
  jitmod.off(fix_crc)
  jitmod.off(blob_layout)

  local src = [[return function(t,n)
    local i = 0
    local s = 0
    while i < n do
      s = s + t.x + t.y + t[1] + t[i]
      i = i + 1
    end
    return s
  end]]
  local tbl = { [0] = 1, [1] = 2, [2] = 3, [3] = 4, [4] = 5, x = 10, y = 20 }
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

  -- JIT-patched dump/preload normalization and M2 wrapper path.
  local t = tbl
  local w = assert(xi.jit.compile(f))
  for _ = 1, 200 do assert(w(t, 5) == 175) end
  same(xi.dump(f), blob, "dump stable after table JIT patch")
  same(string.dump(f), string.dump(f), "string.dump callable after patch")

  local pf = load_fresh(src)
  local m2_0 = m2_snapshot()
  same(xi.preload(pf, blob), true, "preload table blob accepted")
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, "preload leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
  local pw = assert(xi.jit.compile(pf))
  for _ = 1, 180 do assert(pw(t, 5) == 175) end
  same(xi.dump(pf), blob, "preloaded table dump stable")
  local mf = load_fresh(src)
  same(xi.preload(mf, blob), true, "preload for M2 wrapper accepted")
  local mw = assert(xi.compile(mf))
  same(mw(t, 5), 175, "preloaded M2 wrapper result")

  -- Mutation helper.
  local function reject_blob(blob_mut, label)
    local g = load_fresh(src)
    local ok, err = xi.preload(g, blob_mut)
    verify(ok == nil, "preload rejects " .. label)
    verify(type(err) == "string" and #err > 0,
           "preload reject " .. label .. " error string")
    local ok2, err2 = xi.preload(g, blob)
    same(ok2, true, "target clean after rejected " .. label ..
                    ": " .. tostring(err2))
    return err
  end
  jitmod.off(reject_blob)

  reject_blob(blob:sub(1, 48) .. string.char(
    bit.bxor(string.byte(blob, 49), 1)) .. blob:sub(50), "bad CRC")
  reject_blob(blob:sub(1, #blob - 1), "truncated")
  reject_blob(write32(blob, 0, 0xdeadbeef), "bad magic")
  reject_blob(write32(blob, 8, 3), "bad LXIR version")
  reject_blob(write32(blob, 36, 1), "forged serialized flags")
  local other = load_fresh(src:gsub("t%.y", "t%.z"))
  local other_blob = assert(xi.dump(other))
  reject_blob(other_blob, "wrong prototype")

  -- Forged param guard byte.
  local preq0 = string.byte(blob, lay.preq_off + 1)
  reject_blob(fix_crc(write8(blob, lay.preq_off, bit.bxor(preq0, 1))),
              "forged paramreq byte")

  -- Forged defslot metadata.
  local ds0 = read32(blob, lay.defslots_off)
  reject_blob(fix_crc(write32(blob, lay.defslots_off, ds0 + 7)),
              "forged defslot slot")

  -- Locate TGETS/TGETB/TGETV instructions and mutate executable fields.
  local tgets, tgetb, tgetv = {}, {}, {}
  for i = 0, lay.ni - 1 do
    local io = lay.ins_off + i * 28
    local op = read32(blob, io)
    if op == 6 then tgets[#tgets + 1] = { off = io, imm = read32(blob, io + 16) }
    elseif op == 7 then tgetb[#tgetb + 1] = { off = io, imm = read32(blob, io + 16) }
    elseif op == 5 then tgetv[#tgetv + 1] = { off = io, b = read32(blob, io + 12) }
    end
  end
  verify(#tgets >= 2, "blob contains two TGETS keys")
  verify(#tgetb >= 1, "blob contains TGETB")
  verify(#tgetv >= 1, "blob contains TGETV")
  if #tgets >= 2 and tgets[1].imm ~= tgets[2].imm then
    local err = reject_blob(fix_crc(write32(blob, tgets[1].off + 16,
                                           tgets[2].imm)),
                            "forged TGETS key index")
    verify(err:find("lowering", 1, true) ~= nil or
           err:find("match", 1, true) ~= nil,
           "TGETS provenance rejection diagnostic")
  end
  if #tgetb >= 1 then
    reject_blob(fix_crc(write32(blob, tgetb[1].off + 16, 256)),
                "forged TGETB byte range")
  end
  if #tgetv >= 1 then
    local newdef = (tgetv[1].b == 0) and 1 or 0
    reject_blob(fix_crc(write32(blob, tgetv[1].off + 12, newdef)),
                "forged TGETV key def")
  end
  -- Locate a CONST instruction and mutate its constant index to another one.
  local const_insn
  for i = 0, lay.ni - 1 do
    local io = lay.ins_off + i * 28
    if read32(blob, io) == 1 then
      local imm = read32(blob, io + 16)
      if imm < lay.nc then
        const_insn = { off = io, imm = imm }
        if read32(blob, lay.consts_off + imm * 16) == 3 then break end
      end
    end
  end
  if const_insn then
    local alt = 0
    for i = 0, lay.nc - 1 do
      if i ~= const_insn.imm and
         read32(blob, lay.consts_off + i * 16) == 3 then
        alt = i break
      end
    end
    if alt ~= const_insn.imm then
      reject_blob(fix_crc(write32(blob, const_insn.off + 16, alt)),
                  "forged CONST index")
    end
  end

  -- Debug line-only mutation remains accepted.
  local line_mut = fix_crc(write32(blob, lay.ins_off + 24, 0x7fffffff))
  local lf = load_fresh(src)
  same(xi.preload(lf, line_mut), true, "line metadata mutation accepted")
  local lw = assert(xi.jit.compile(lf))
  for _ = 1, 180 do assert(lw(t, 5) == 175) end
  verify(xi.dump(lf) ~= nil, "line-mutated dump readable")
end

-- ---------------------------------------------------------------------------
-- 55-cycle compile/warm/morph repeat robustness (no flakiness)
-- ---------------------------------------------------------------------------
do
  local cycle_srcs = {
    [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t.x i=i+1 end return s end]],
    [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t[1]+t[i] i=i+1 end return s end]],
    [[return function(t,n) local i=0 local s=0
      while i<n do s=s+t[i] i=i+1 end return s end]]
  }
  local function t1() return { x = 2 } end
  local function t2() return { [0] = 1, [1] = 2, [2] = 3, [3] = 4 } end
  jitmod.off(t1); jitmod.off(t2)
  local okcycles = true
  for cycle = 1, 55 do
    local which = (cycle - 1) % 3 + 1
    local src = cycle_srcs[which]
    local f = load_fresh(src)
    local w, err = xi.jit.compile(f)
    if not w then okcycles = false; print("CYCLE_FAIL " .. cycle .. " " ..
                                          tostring(err)); break end
    local tv = (which == 1) and t1() or t2()
    for k = 1, 130 do
      local r = packret(pcall(w, tv, 4))
      if not r[1] then okcycles = false; print("CYCLE_WARM_FAIL " .. cycle); break end
    end
    if not okcycles then break end
    if cycle % 7 == 0 then setmetatable(tv, { __index = function() return 1 end }) end
    local oracle = load_fresh(src); jitmod.off(oracle)
    local a = invoke_capture(w, arglist(tv, 4))
    local b = invoke_capture(oracle, arglist(tv, 4))
    if a ~= b then
      okcycles = false; print("CYCLE_DIFF " .. cycle .. " " .. a .. " vs " .. b)
      break
    end
  end
  verify(okcycles, "55-cycle compile/warm/guard-exit repeat")
  print("REPEAT\t55\t" .. tostring(okcycles))
end

if failures == 0 then
  print("PASS xi_ssa_m4_diff checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_ssa_m4_diff checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
