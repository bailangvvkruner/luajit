-- Independent verifier-authored deterministic differential/effect-safety
-- harness for LuaJIT v3 XI-SSA M6 (effect-safe raw table stores in a single
-- natural loop). Not derived from test/v3/xi_ssa_m6.lua or implementation
-- helpers. Pure Lua 5.1/LuaJIT syntax. Every semantic target is loaded twice
-- from the same source string: wrapper via xi.jit.compile, oracle via jit.off.
-- Output is deterministic and byte-identical under default JIT and -joff.
--
-- M7 lift: verifier-owned rejection wording is lifted to the active M7
-- contract (coord/x64/m7_plan.md sections 2/3/5/6); M6 store differential/
-- regression coverage is preserved and fallback_coercion's outcome is lifted
-- from clean abort to the pre-registered strict accepted-trace gate. Checks
-- remain mode-balanced: every verify() call site executes exactly once in
-- default and -joff modes, so stdout checks count and output match.

local xi = require("jit.xi")
local jitmod = require("jit")
local ju = require("jit.util")
local bit = require("bit")
local unpack_fn = unpack or table.unpack

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
local jit_on = jitmod.status()

local M7_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local PROTO_ERR = "prototype has unsupported flags for M8 JIT"
local M3_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local M4_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local M5_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local STALE_ERRS = {
  "XI IR is not eligible for M3 branch/PHI loop JIT",
  "XI IR is not eligible for M4 branch/PHI loop JIT",
  "XI IR is not eligible for M5 branch/PHI loop JIT",
  "XI IR is not eligible for M6 table-store loop JIT",
  "XI IR is not eligible for M7 coercion/table-store loop JIT",
  "prototype has unsupported flags for M3 JIT",
  "prototype has unsupported flags for M4 JIT",
  "prototype has unsupported flags for M5 JIT",
  "prototype has unsupported flags for M6 JIT",
  "prototype has unsupported flags for M7 JIT"
}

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

local function load_fresh(src) return assert(loadstring(src))() end
local function arglist(...) return { n = select("#", ...), ... } end
local function packret(...) return { n = select("#", ...), ... } end

local function numfmt(v)
  if v ~= v then return "nan" end
  if v == math.huge then return "inf" end
  if v == -math.huge then return "-inf" end
  if v == 0 and 1 / v < 0 then return "-0" end
  return string.format("%.17g", v)
end

local function keyfmt(k)
  local t = type(k)
  if t == "number" then
    if k == 0 then return "0" end
    return numfmt(k)
  elseif t == "string" then return string.format("%q", k)
  elseif t == "boolean" then return k and "true" or "false"
  end
  return "<" .. t .. ">"
end

local function key_less(a, b)
  local ta, tb = type(a), type(b)
  local ra = (ta == "number" and 1) or (ta == "string" and 2) or
             (ta == "boolean" and 3) or 4
  local rb = (tb == "number" and 1) or (tb == "string" and 2) or
             (tb == "boolean" and 3) or 4
  if ra ~= rb then return ra < rb end
  if ra == 1 then return a < b end
  if ra == 2 then return a < b end
  if ra == 3 then return (not a) and b end
  return tostring(a) < tostring(b)
end

local function dump_val(v, seen)
  local t = type(v)
  if t == "number" then return numfmt(v)
  elseif t == "string" then return string.format("%q", v)
  elseif t == "nil" or t == "boolean" then return tostring(v)
  elseif t == "function" then return "<function>"
  elseif t == "table" then
    if seen[v] then return "<cycle>" end
    seen[v] = true
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, key_less)
    local parts = {}
    for i = 1, #keys do
      local k = keys[i]
      parts[#parts + 1] = keyfmt(k) .. "=" .. dump_val(v[k], seen)
    end
    seen[v] = nil
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return "<" .. t .. ">"
end
local function dump_table(t) return dump_val(t, {}) end

local function repr(v, seen)
  local t = type(v)
  if t == "table" then return "table:" .. dump_val(v, seen or {}) end
  if t == "number" then return numfmt(v) end
  if t == "string" then return string.format("%q", v) end
  if t == "function" then return "<function>" end
  return tostring(v)
end

local function invoke_capture(fn, maker, inspect_args)
  local args = maker()
  local r = packret(pcall(fn, unpack_fn(args, 1, args.n)))
  local parts = {}
  for i = 1, r.n do parts[i] = repr(r[i], {}) end
  local out = table.concat(parts, "|")
  if inspect_args then
    local ap = {}
    for i = 1, args.n do
      if type(args[i]) == "table" then
        ap[#ap + 1] = dump_table(args[i])
      end
    end
    if #ap > 0 then out = out .. "|args=" .. table.concat(ap, ";") end
  end
  return out
end

local function dump_bytes(fn) return string.dump(fn) end

local function bc_list(fn)
  local out = {}
  for pc = 0, 511 do
    local ins = ju.funcbc(fn, pc)
    if ins == nil then break end
    out[pc + 1] = ins
  end
  return out
end
local function bc_op(ins) return ins and bit.band(ins, 0xff) or -1 end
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
  return { compile_attempts = s.compile_attempts,
           compile_rejections = s.compile_rejections,
           trace_built = s.trace_built, trace_aborts = s.trace_aborts }
end
local function jit_same(a, b)
  for k, v in pairs(a) do
    if b[k] ~= v then return false, k end
  end
  return true
end

local function reset_hotcounts()
  if jitmod.status() then
    jitmod.off()
    jitmod.on()
  end
end

local function has_stale_message(err)
  if type(err) ~= "string" then return false end
  for _, s in ipairs(STALE_ERRS) do
    if err:find(s, 1, true) then return true end
  end
  return false
end

-- Execute the same number of checks in default and -joff regardless of mode.
local function verify_modes(label, on_bools, off_bools)
  assert(#on_bools == #off_bools, "mode check count mismatch")
  for i = 1, #on_bools do
    local ok = jit_on and on_bools[i] or off_bools[i]
    verify(ok, label .. "[" .. i .. "] mode=" .. tostring(jit_on))
  end
end

jitmod.off(verify); jitmod.off(same); jitmod.off(load_fresh)
jitmod.off(arglist); jitmod.off(packret); jitmod.off(numfmt)
jitmod.off(keyfmt); jitmod.off(key_less); jitmod.off(dump_val)
jitmod.off(dump_table); jitmod.off(repr); jitmod.off(invoke_capture)
jitmod.off(dump_bytes); jitmod.off(bc_list); jitmod.off(bc_op)
jitmod.off(bc_same); jitmod.off(m2_snapshot); jitmod.off(m2_same)
jitmod.off(jit_snapshot); jitmod.off(jit_same); jitmod.off(reset_hotcounts)
jitmod.off(has_stale_message); jitmod.off(verify_modes)

local function check_api_stats(label)
  local s = xi.jit.stats()
  verify(type(s) == "table", label .. " stats table")
  for _, k in ipairs({ "compile_attempts", "compile_rejections",
                       "trace_built", "trace_aborts" }) do
    local v = s[k]
    verify(type(v) == "number" and v >= 0 and v == math.floor(v),
           label .. " stats field " .. k)
  end
  return { compile_attempts = s.compile_attempts,
           compile_rejections = s.compile_rejections,
           trace_built = s.trace_built, trace_aborts = s.trace_aborts }
end
jitmod.off(check_api_stats)

-- Verify one compile outcome: accepted compile has exactly one attempt, zero
-- rejection, no trace/abort during compile, no M2 delta, bytecode/dump/XI-blob
-- stable.
local function check_compile_result(f, label, j0, m2_0, bc0, dump0, blob0,
                                    w, err)
  verify(w ~= nil and type(w) == "function" and err == nil,
         label .. " compile accepted: " .. tostring(err))
  local j1 = jit_snapshot()
  verify(j1.compile_attempts == j0.compile_attempts + 1,
         label .. " compile attempts +1")
  verify(j1.compile_rejections == j0.compile_rejections,
         label .. " compile rejections unchanged")
  verify(j1.trace_built == j0.trace_built and
         j1.trace_aborts == j0.trace_aborts,
         label .. " compile builds no trace/abort")
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, label .. " compile leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
  verify(bc_same(bc_list(f), bc0), label .. " compile bytecode stable")
  verify(dump_bytes(f) == dump0, label .. " compile string.dump stable")
  verify(xi.dump(f) == blob0, label .. " compile XI dump stable")
  return w
end
local function check_compile_accept(f, label, j0, m2_0, bc0, dump0, blob0)
  local w, err = xi.jit.compile(f)
  return check_compile_result(f, label, j0, m2_0, bc0, dump0, blob0, w, err)
end
jitmod.off(check_compile_result); jitmod.off(check_compile_accept)

-- Mode-balanced trace/patch/artifact checks. Expected number of verify()
-- calls: 7 (five mode-paired booleans + two unconditional dump checks).
local function check_trace_artifact(label, target, bc0, dump0, blob0,
                                    j0, c0, allow_clean, strict)
  local trace = ju.funcinfo(target).trace
  local ti = trace > 0 and ju.traceinfo(trace) or nil
  local link_ok = type(ti) == "table" and ti.linktype == "loop" and
                  ti.link == trace
  local after = bc_list(target)
  local changed = {}
  local n = math.max(#bc0, #after)
  for i = 1, n do
    if bc0[i] ~= after[i] then changed[#changed + 1] = i end
  end
  local jloop_patch = #changed == 1 and #after == #bc0 and
                      bc_op(bc0[changed[1]]) == 85 and
                      bc_op(after[changed[1]]) == 87
  local clean_patch = false
  if #after == #bc0 then
    if #changed == 0 then
      clean_patch = true
    elseif #changed == 1 and bc_op(bc0[changed[1]]) == 85 and
           bc_op(after[changed[1]]) == 86 then
      clean_patch = true
    end
  end
  local js = jit_snapshot()
  local cnow = ju.stats().compiled
  local trace_aborts_ok
  if strict then
    trace_aborts_ok = js.trace_aborts == j0.trace_aborts
  else
    trace_aborts_ok = js.trace_aborts >= j0.trace_aborts
  end
  local trace_path = trace > 0 and link_ok and jloop_patch and
                     js.trace_built == j0.trace_built + 1 and
                     trace_aborts_ok and cnow == c0 + 1
  local clean_path = allow_clean and trace == 0 and clean_patch and
                     js.trace_built == j0.trace_built and
                     js.trace_aborts >= j0.trace_aborts and
                     cnow == c0
  local accept_path = allow_clean and (trace_path or clean_path) or
                      trace_path
  local art_ok
  if trace > 0 then
    art_ok = jloop_patch
  else
    art_ok = clean_patch
  end
  local stats_ok
  if trace > 0 then
    local abort_ok
    if strict then
      abort_ok = js.trace_aborts == j0.trace_aborts
    else
      abort_ok = js.trace_aborts >= j0.trace_aborts
    end
    stats_ok = js.trace_built == j0.trace_built + 1 and abort_ok
  else
    stats_ok = js.trace_built == j0.trace_built and
               js.trace_aborts >= j0.trace_aborts
  end
  local compiled_ok = trace > 0 and (cnow == c0 + 1) or
                      (trace == 0 and cnow == c0)
  verify_modes(label, {
    accept_path,
    link_ok or trace == 0,
    art_ok,
    stats_ok,
    compiled_ok
  }, {
    trace == 0 and clean_patch and js.trace_built == j0.trace_built and
      js.trace_aborts == j0.trace_aborts and cnow == c0,
    trace == 0,
    clean_patch,
    js.trace_built == j0.trace_built and js.trace_aborts == j0.trace_aborts,
    cnow == c0
  })
  verify(dump_bytes(target) == dump0, label .. " string.dump stable after trace")
  verify(xi.dump(target) == blob0, label .. " XI dump stable after trace")
  return trace, ti
end
jitmod.off(check_trace_artifact)

-- Run one accepted source family: fresh wrapper + jit.off oracle, hotcount
-- isolation, trace-or-clean contract, differential table/error tests, and
-- deterministic stdout CASE rows.
local function run_shape(label, src, warm_maker, tests, opts)
  opts = opts or {}
  local allow_clean = opts.allow_clean ~= false
  local strict = opts.strict == true
  local inspect_args = opts.inspect_args == true
  local f = opts.fn or load_fresh(src)
  local oracle = opts.oracle
  if not oracle then
    oracle = load_fresh(src)
    jitmod.off(oracle)
  end
  local bc0, dump0 = bc_list(f), dump_bytes(f)
  local blob0 = assert(xi.dump(f))
  local m2_0 = m2_snapshot()
  local j0 = jit_snapshot()
  local w
  if opts.allow_compile_reject then
    local cw, cerr = xi.jit.compile(f)
    if not cw then
      local rwant = opts.reject_err or M7_ERR
      verify(cerr == rwant, label .. " clean compile reject exact: " ..
                              tostring(cerr))
      local j1 = jit_snapshot()
      verify(j1.compile_attempts == j0.compile_attempts + 1,
             label .. " reject attempts +1")
      verify(j1.compile_rejections == j0.compile_rejections + 1,
             label .. " reject count +1")
      verify(j1.trace_built == j0.trace_built and
             j1.trace_aborts == j0.trace_aborts,
             label .. " reject builds no trace/abort")
      local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
      verify(m2ok, label .. " reject leaves M2 stats untouched" ..
                    (m2why and (" (" .. m2why .. ")") or ""))
      verify(bc_same(bc_list(f), bc0), label .. " reject bytecode stable")
      verify(dump_bytes(f) == dump0, label .. " reject string.dump stable")
      verify(xi.dump(f) == blob0, label .. " reject XI dump stable")
      local got_warm = invoke_capture(f, warm_maker, inspect_args)
      local want_warm = invoke_capture(oracle, warm_maker, inspect_args)
      verify(got_warm == want_warm, label .. " reject original-oracle warmup")
      for _ = 1, 120 do
        invoke_capture(f, warm_maker, inspect_args)
      end
      local j2 = jit_snapshot()
      verify(j2.trace_built == j1.trace_built and
             j2.trace_aborts == j1.trace_aborts and
             j2.compile_attempts == j1.compile_attempts,
             label .. " reject hot calls build no XI trace")
      local m2ok2, m2why2 = m2_same(m2_snapshot(), m2_0)
      verify(m2ok2, label .. " reject hot calls M2 isolated" ..
                     (m2why2 and (" (" .. m2why2 .. ")") or ""))
      verify(bc_same(bc_list(f), bc0), label .. " reject bytecode stable after calls")
      verify(dump_bytes(f) == dump0, label .. " reject dump stable after calls")
      print("CLEAN_COMPILE_REJECT\t" .. label .. "\t" .. tostring(cerr))
      return nil
    end
    w = check_compile_result(f, label, j0, m2_0, bc0, dump0, blob0,
                             cw, cerr)
  else
    w = check_compile_accept(f, label, j0, m2_0, bc0, dump0, blob0)
  end
  if not w then return nil end
  local c0 = ju.stats().compiled
  jitmod.off(warm_maker)
  local want_warm = invoke_capture(oracle, warm_maker, inspect_args)
  reset_hotcounts()
  if jit_on then
    -- Wrapper-only trigger window with fresh arguments (mirrors the frozen
    -- candidate test's hotcount isolation): helper/oracle loops are marked
    -- JIT-off and not invoked here, so only the target loop drives the global
    -- 64-slot hashed hot counter while the root trace attaches.
    local function trig_one()
      local args = warm_maker()
      pcall(w, unpack_fn(args, 1, args.n))
    end
    jitmod.off(trig_one)
    local trig = 0
    while trig < 3840 and ju.funcinfo(f).trace == 0 do
      trig_one()
      trig = trig + 1
    end
  end
  local limit = jit_on and 640 or 160
  local warm_ok = true
  local warm_err = nil
  for i = 1, limit do
    local got = invoke_capture(w, warm_maker, inspect_args)
    if got ~= want_warm then
      warm_ok = false
      warm_err = got
      break
    end
    if i >= 160 and ((not jit_on) or ju.funcinfo(f).trace > 0) then break end
  end
  verify(warm_ok, label .. " warmup differential" ..
                  (warm_err and (" got=" .. warm_err ..
                                 " want=" .. want_warm) or ""))
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, label .. " warmup leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
  local trace, ti = check_trace_artifact(label, f, bc0, dump0, blob0,
                                         j0, c0, allow_clean, strict)
  local results = {}
  for i = 1, #tests do
    if type(tests[i]) == "function" then jitmod.off(tests[i]) end
    local got = invoke_capture(w, tests[i], inspect_args)
    local want = invoke_capture(oracle, tests[i], inspect_args)
    verify(got == want, label .. "[" .. i .. "] differential got=" .. got ..
                        " want=" .. want)
    results[i] = got
    print("CASE\t" .. label .. "\t" .. i .. "\t" .. got)
  end
  for i = #tests, math.max(1, #tests - 2), -1 do
    local got = invoke_capture(w, tests[i], inspect_args)
    local want = invoke_capture(oracle, tests[i], inspect_args)
    verify(got == want, label .. " repeat[" .. i .. "] differential got=" ..
                        got .. " want=" .. want)
  end
  return w, f, oracle, results, trace, ti, bc0, dump0, blob0, j0, m2_0
end
jitmod.off(run_shape)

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
  local z = check_api_stats("reset")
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
  local s0 = check_api_stats("API rejects")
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
-- 2. Pre-registered table_store_loop benchmark gate (strict trace, exact
-- checksums, stats reset, -joff accepted compile without trace)
-- ---------------------------------------------------------------------------
do
  local bench = assert(loadfile("v3/bench/table_store_loop.lua"))()
  local omod = assert(loadfile("v3/bench/table_store_loop.lua"))()
  jitmod.off(omod.fn)
  jitmod.off(omod.make_args); jitmod.off(omod.expected)
  jitmod.off(bench.make_args); jitmod.off(bench.expected)
  xi.statsreset()
  xi.jit.statsreset()
  local cbase = ju.stats().compiled
  local m2bench0 = m2_snapshot()

  local expected = {
    { 0, 0 }, { 1, 7 }, { 2, 21 }, { 100, 5050 },
    { 1000, 49906 }, { 200000, 9999864 }
  }
  for i = 1, #expected do
    local n, want = expected[i][1], expected[i][2]
    same(bench.expected(n), want, "bench formula n=" .. n)
    verify(type(bench.make_args(n)) == "table", "bench make_args n=" .. n)
  end

  local tests = {}
  for i = 1, #expected do
    local n = expected[i][1]
    tests[i] = function() return arglist(n) end
  end
  local bres = packret(run_shape("table_store_loop", nil,
    function() return arglist(5) end, tests, {
      fn = bench.fn, oracle = omod.fn,
      strict = true, allow_clean = false
    }))
  local w = bres[1]
  local f = bres[2]
  -- Explicit fixed checksum gate (same check count in both modes).
  for i = 1, #expected do
    local n, want = expected[i][1], expected[i][2]
    local got = w and w(n) or nil
    verify(got == want, "gate table_store_loop checksum n=" .. n ..
                        " got=" .. tostring(got) .. " want=" .. tostring(want))
    verify(got == bench.expected(n), "gate formula match n=" .. n)
  end
  local jb = jit_snapshot()
  local cb = ju.stats().compiled
  for i = 1, #expected do
    local n = expected[i][1]
    if w then w(n) end
  end
  local ja = jit_snapshot()
  local ca = ju.stats().compiled
  same(ja.compile_attempts, jb.compile_attempts,
       "gate post-run compile attempts stable")
  same(ja.compile_rejections, jb.compile_rejections,
       "gate post-run rejections stable")
  verify_modes("gate post-run trace stats", {
    ja.trace_built == 1 and ja.trace_aborts == 0 and
      ja.compile_attempts == 1 and ja.compile_rejections == 0
  }, {
    ja.trace_built == 0 and ja.trace_aborts == 0 and
      ja.compile_attempts == 1 and ja.compile_rejections == 0
  })
  verify_modes("gate post-run compiled trace delta", {
    (ca - cbase) == 1
  }, {
    (ca - cbase) == 0
  })
  verify_modes("gate post-run loop-linked trace attached", {
    f ~= nil and ju.funcinfo(f).trace > 0 and
      type(ju.traceinfo(ju.funcinfo(f).trace)) == "table" and
      ju.traceinfo(ju.funcinfo(f).trace).linktype == "loop" and
      ju.traceinfo(ju.funcinfo(f).trace).link == ju.funcinfo(f).trace
  }, {
    f ~= nil and ju.funcinfo(f).trace == 0
  })
  local m2got = m2_snapshot()
  local m2all_ok, m2all_why = m2_same(m2got, m2bench0)
  verify(m2all_ok, "gate wrapper execution leaves M2 stats untouched" ..
                   (m2all_why and (" (" .. m2all_why .. ")") or ""))
  print("GATE\t" .. bench.name .. "\tattempts=1\trejections=0\t" ..
        "stats_contract=ok\tchecksum=9999864")
end

-- ---------------------------------------------------------------------------
-- 3. Existing accepted M5 workload regressions under M6 active contract
-- (numeric/read/branch keep traces; fallback_coercion now reaches the
-- pre-registered M7 strict accepted trace with exact semantics)
-- ---------------------------------------------------------------------------
do
  local function reg(modname, label, n_values, warm_n, strict, clean)
    local mod = assert(loadfile("v3/bench/" .. modname .. ".lua"))()
    local omod = assert(loadfile("v3/bench/" .. modname .. ".lua"))()
    jitmod.off(omod.fn)
    jitmod.off(omod.make_args); jitmod.off(omod.expected)
    jitmod.off(mod.make_args); jitmod.off(mod.expected)
    local function mk(n)
      local a = mod.make_args(n)
      return arglist(unpack_fn(a, 1, #a))
    end
    jitmod.off(mk)
    local tests = {}
    for i = 1, #n_values do
      local n = n_values[i]
      tests[i] = function() return mk(n) end
    end
    local res = packret(run_shape(label, nil, function() return mk(warm_n) end,
      tests, {
        fn = mod.fn, oracle = omod.fn,
        strict = strict, allow_clean = clean
      }))
    local w = res[1]
    for i = 1, #n_values do
      local n = n_values[i]
      local got = w and w(unpack_fn(mod.make_args(n), 1,
                                    #mod.make_args(n))) or nil
      same(got, mod.expected(n), label .. " formula n=" .. n)
    end
  end
  reg("numeric_loop", "reg_numeric_loop", { 0, 1, 10, 100 }, 5, true, false)
  reg("table_read_loop", "reg_table_read_loop", { 0, 1, 10, 100 }, 5,
      true, false)
  reg("branch_phi_loop", "reg_branch_phi_loop", { 0, 1, 10, 100 }, 5,
      true, false)
  reg("fallback_coercion", "reg_fallback_coercion", { 0, 1, 5, 25 }, 5,
      true, false)
end

-- ---------------------------------------------------------------------------
-- 4. Accepted M6 store shapes: exact differential + returned table contents +
-- trace-or-clean contract. Core strict-trace store fixtures also live in
-- v3/verify_m6/trace_audit.lua; these cover the broader accepted matrix.
-- ---------------------------------------------------------------------------
do
  local function N(n) return function() return arglist(n) end end
  local function ONE(maker)
    return { maker }
  end

  -- Local TNEW table, TSETV store, immediate same-key readback/forwarding.
  run_shape("local_tnew_tsetv_readback",
    [[return function(n)
      local t={} local i=1 local s=0
      while i<=n do t[i]=i*3 s=s+t[i] i=i+1 end
      return s
    end]], N(3),
    { N(0), N(1), N(4), N(10), N(2.5) }, { allow_clean = true })

  -- Local TDUP template, TSETB constant key + TSETS constant string key.
  run_shape("local_tdup_tsetb_tsets",
    [[return function(n)
      local t={1,2,x=4} local i=1 local s=0
      while i<=n do t[1]=i t.x=i*2 s=s+t[1]+t.x i=i+1 end
      return s,t
    end]], N(2),
    { N(0), N(1), N(4) }, { allow_clean = true })

  -- Boolean PHI value store (true/false) into local table; bool table dump.
  run_shape("local_bool_phi_store",
    [[return function(n)
      local t={} local i=1 local s=0
      while i<=n do
        local b
        if i%2==0 then b=true else b=false end
        t[i]=b
        s=s+i
        i=i+1
      end
      return s,t
    end]], N(3),
    { N(0), N(1), N(4), N(5) }, { allow_clean = true })

  -- Parameter base table growth/newkey with header numeric key; return table.
  local function fresh_tbl(n) return function() return arglist({}, n) end end
  run_shape("param_tsetv_growth",
    [[return function(t,n)
      local i=1
      while i<=n do t[i]=i*2 i=i+1 end
      return t
    end]], fresh_tbl(4),
    { fresh_tbl(0), fresh_tbl(1), fresh_tbl(4), fresh_tbl(8) },
    { allow_clean = true, inspect_args = true })

  -- Preinitialized parameter TSETS read-modify-write (coercion + missing).
  local function rmw_x(x, n)
    return function() return arglist({ x = x }, n) end
  end
  run_shape("param_tsets_existing_rmw",
    [[return function(t,n)
      local i=1 local s=0
      while i<=n do t.x=t.x+1 s=s+t.x i=i+1 end
      return s,t
    end]], rmw_x(1, 4),
    { rmw_x(1, 0), rmw_x(1, 4), rmw_x("3", 2), rmw_x(nil, 2) },
    { allow_clean = true, inspect_args = true })

  -- Preinitialized parameter TSETB/TGETB constant-key RMW.
  local function rmw_b(v, n)
    return function() return arglist({ [1] = v }, n) end
  end
  run_shape("param_tsetb_existing_rmw",
    [[return function(t,n)
      local i=1 local s=0
      while i<=n do t[1]=t[1]+1 s=s+t[1] i=i+1 end
      return s,t
    end]], rmw_b(1, 4),
    { rmw_b(1, 0), rmw_b(1, 4), rmw_b("3", 2), rmw_b(nil, 2) },
    { allow_clean = true, inspect_args = true })

  -- Outside MOV alias to same runtime table: store through t, read via u.
  -- Must not mis-forward across distinct symbolic bases; exact table/result.
  run_shape("out_alias_mov",
    [[return function(n)
      local t={} local u=t local i=1 local s=0
      while i<=n do t[i]=i*2 s=s+u[i] i=i+1 end
      return s,t
    end]], N(3),
    { N(0), N(1), N(4) }, { allow_clean = true })

  -- Multiple outside tables, sequential stores, readbacks.
  run_shape("multiple_outside_tables",
    [[return function(n)
      local a={} local b={} local i=1 local s=0
      while i<=n do
        a[i]=i b[i]=i*2 s=s+a[i]+b[i]
        i=i+1
      end
      return s,a,b
    end]], N(3),
    { N(0), N(1), N(4) }, { allow_clean = true })

  -- Conditional branch diamond with stores in both arms.
  local function arm(a, n)
    return function() return arglist(a, n) end
  end
  run_shape("conditional_branch_store",
    [[return function(a,n)
      local t={} local i=1 local s=0
      while i<=n do
        if a>0 then t[i]=i else t[i]=-i end
        s=s+i i=i+1
      end
      return s,t
    end]], arm(1, 3),
    { arm(1, 4), arm(0, 4), arm(-1, 4), arm(1, 0) },
    { allow_clean = true })

  -- Header short-circuit condition plus body store (preincrement-free key so
  -- the shape is within accepted key forms if the candidate accepts it; W2's
  -- explicit compound short-circuit fixture below is tested as a clean reject).
  local function sc(n, lim)
    return function() return arglist(n, lim) end
  end
  run_shape("header_short_circuit_store_phi_key",
    [[return function(n,lim)
      local t={} local i=1
      while i<n and lim>i do t[i]=i i=i+1 end
      return i,t
    end]], sc(4, 10),
    { sc(4, 10), sc(4, 2), sc(0, 5), sc(3, 3) },
    { allow_clean = true, allow_compile_reject = true })

  -- Out-of-range numeric keys starting at 1000 -> hash growth/rehash.
  local function lim(x) return function() return arglist(x) end end
  run_shape("out_of_range_hash_growth",
    [[return function(lim)
      local t={} local i=1000
      while i<lim do t[i]=i i=i+1 end
      return t
    end]], lim(1004),
    { lim(1000), lim(1001), lim(1004), lim(1008) },
    { allow_clean = true })

  -- Negative-zero key canonicalization in raw table store.
  run_shape("negative_zero_key",
    [[return function(n)
      local t={} local i=-0.0
      while i<n do t[i]=i+10 i=i+1 end
      return t
    end]], N(3),
    { N(0), N(1), N(2), N(3) }, { allow_clean = true })

  -- Fractional numeric key stored raw (hash key path).
  run_shape("fractional_key",
    [[return function(n)
      local t={} local i=0.5
      while i<n do t[i]=i i=i+1 end
      return t
    end]], N(3.5),
    { N(0.5), N(1.5), N(3.5) }, { allow_clean = true })

  -- Outside parameter key slot: valid numeric/string/negative-zero/fractional
  -- runtime keys and nil/NaN/bool/table runtime guard-exit/error semantics.
  local function kedge(k, n)
    return function() return arglist({}, n, k) end
  end
  run_shape("param_dynamic_key_edges",
    [[return function(t,n,k)
      local i=1
      while i<=n do t[k]=i i=i+1 end
      return t
    end]], kedge(1, 4),
    { kedge(1, 4), kedge(2.5, 3), kedge("x", 3), kedge(-0.0, 2),
      kedge(nil, 2), kedge(0/0, 2), kedge(true, 2), kedge({}, 1) },
    { allow_clean = true, inspect_args = true })

  -- nil value deletes existing keys; remaining table contents exact.
  local function init_tbl(n)
    return function() return arglist({ [1]=1,[2]=2,[3]=3,[4]=4,x=9 }, n) end
  end
  run_shape("param_nil_delete",
    [[return function(t,n)
      local i=1
      while i<=n do t[i]=nil i=i+1 end
      return t
    end]], init_tbl(2),
    { init_tbl(0), init_tbl(2), init_tbl(4) },
    { allow_clean = true, inspect_args = true })

  -- Immediate readback after overwriting preinitialized values catches stale
  -- store-to-load forwarding.
  local function old_tbl(n)
    return function()
      return arglist({ [1]=100,[2]=200,[3]=300,[4]=400 }, n)
    end
  end
  run_shape("immediate_readback_forwarding",
    [[return function(t,n)
      local i=1 local s=0
      while i<=n do t[i]=i*2 s=s+t[i] i=i+1 end
      return s,t
    end]], old_tbl(4),
    { old_tbl(0), old_tbl(2), old_tbl(4) },
    { allow_clean = true, inspect_args = true })

  -- Preinitialized read-modify-write table with post-store readback; guard
  -- exits/errors must not duplicate or roll back completed writes.
  local function pre_tbl(n)
    return function() return arglist({ [1]=10,[2]=20,[3]=30,[4]=40 }, n) end
  end
  local function pre_mixed(n)
    return function() return arglist({ [1]="5",[2]=2,[3]=3 }, n) end
  end
  local function pre_nil(n)
    return function() return arglist({ [1]=nil,[2]=2,[3]=3 }, n) end
  end
  run_shape("preinit_param_rmw_table",
    [[return function(t,n)
      local i=1 local s=0
      while i<=n do t[i]=t[i]+1 s=s+t[i] i=i+1 end
      return s,t
    end]], pre_tbl(4),
    { pre_tbl(0), pre_tbl(1), pre_tbl(4), pre_mixed(2), pre_nil(2) },
    { allow_clean = true, inspect_args = true })

  -- Exotic runtime parameter-key preinitialized RMW (candidate deterministic
  -- matrix omitted this shape): must be exact if traced, or clean no-trace/
  -- compile reject, never silently miscompiled.
  local function dyn_kv(k, v, n)
    return function()
      local t = {}
      if k ~= nil and k == k then t[k] = v else t[1] = v end
      return arglist(t, n, k)
    end
  end
  run_shape("param_dynamic_key_preinit_rmw",
    [[return function(t,n,k)
      local i=1 local s=0
      while i<=n do
        local old=t[k]
        t[k]=old+1
        s=s+t[k]
        i=i+1
      end
      return s,t
    end]], dyn_kv(1, 2, 4),
    { dyn_kv(1, 2, 0), dyn_kv(1, 2, 4), dyn_kv(1, 2, 2),
      dyn_kv(2, 5, 3), dyn_kv("x", 7, 2), dyn_kv(nil, 1, 1),
      dyn_kv(0/0, 1, 1) },
    { allow_clean = true, inspect_args = true })

  -- Unread store (only table return exposes contents).
  run_shape("store_unread_different_key",
    [[return function(n)
      local t={} local i=1 local s=0
      while i<=n do t[i]=i*7 s=s+i i=i+1 end
      return s,t
    end]], N(3),
    { N(0), N(4) }, { allow_clean = true })

  -- Two sequential stores per iteration (TSETV + TSETS missing key growth).
  run_shape("two_stores_mixed_keys",
    [[return function(n)
      local t={} local i=1 local s=0
      while i<=n do t[i]=i t.x=i*2 s=s+t[i]+t.x i=i+1 end
      return s,t
    end]], N(3),
    { N(0), N(1), N(4) }, { allow_clean = true })

  -- Parameter TSETS missing constant string key growth (HSTORE/NEWREF).
  local function param_y(n) return function() return arglist({}, n) end end
  run_shape("param_tsets_missing_growth",
    [[return function(t,n)
      local i=1
      while i<=n do t.y=i i=i+1 end
      return t
    end]], param_y(4),
    { param_y(0), param_y(1), param_y(4) },
    { allow_clean = true, inspect_args = true })
end

-- ---------------------------------------------------------------------------
-- 5. Metatable / __newindex / non-table runtime guard exits after trace build
-- ---------------------------------------------------------------------------
do
  local src = [[return function(t,n)
    local i=1
    while i<=n do t.y=i i=i+1 end
    return t
  end]]
  local function mk0(n) return function() return arglist({}, n) end end
  local mrest = packret(run_shape("meta_newindex_growth", src, mk0(3),
    { mk0(0), mk0(1), mk0(4) }, { allow_clean = true, inspect_args = true }))
  local w, f, oracle = mrest[1], mrest[2], mrest[3]
  local js0, st0 = jit_snapshot(), ju.stats()
  local trace0 = ju.funcinfo(f).trace

  local function meta_case(label, existing, mode, want_err, want_calls)
    -- mode: "fn" rawset metamethod, "error" metamethod error, "chain" table chain
    local function make_pair()
      local cnt = 0
      local sink = {}
      local function newindex(tt, k, v)
        cnt = cnt + 1
        if mode == "error" then error("newindex boom") end
        if mode == "noop" then return end
        rawset(tt, k, v)
      end
      jitmod.off(newindex)
      local t = {}
      if existing then t.y = 0 end
      if mode == "chain" then
        setmetatable(sink, { __newindex = newindex })
        setmetatable(t, { __newindex = sink })
      else
        setmetatable(t, { __newindex = newindex })
      end
      local function maker() return arglist(t, 3, sink) end
      jitmod.off(maker)
      local function getcnt() return cnt end
      jitmod.off(getcnt)
      return maker, getcnt
    end
    local mw, cw = make_pair()
    local got = invoke_capture(w, mw, true)
    local nw = cw()
    local mo, co = make_pair()
    local want = invoke_capture(oracle, mo, true)
    local no = co()
    verify(got == want, label .. " differential got=" .. got ..
                        " want=" .. want)
    verify(nw == no, label .. " __newindex call count w=" .. nw ..
                      " o=" .. no)
    if want_err then
      verify(got:find(want_err, 1, true) ~= nil,
             label .. " expected metamethod error")
    end
    verify(nw == want_calls, label .. " __newindex call count exact want=" ..
                               tostring(want_calls))
    print("META\t" .. label .. "\t" .. got .. "\tcalls=" .. nw)
  end
  jitmod.off(meta_case)

  meta_case("missing_fn_rawset", false, "fn", nil, 1)
  meta_case("existing_key_bypass", true, "fn", nil, 0)
  meta_case("missing_fn_error", false, "error", "newindex boom", 1)
  meta_case("missing_fn_noop", false, "noop", nil, 3)
  meta_case("chain_newindex", false, "chain", nil, 1)

  -- Non-table parameter base: base type guard exits before store; pcall error
  -- and table/result match original bytecode exactly.
  local function base_case(label, base)
    local function maker() return arglist(base, 3, {}) end
    jitmod.off(maker)
    local got = invoke_capture(w, maker, true)
    local want = invoke_capture(oracle, maker, true)
    verify(got == want, label .. " differential got=" .. got ..
                        " want=" .. want)
    print("META\t" .. label .. "\t" .. got)
  end
  jitmod.off(base_case)
  base_case("nontable_nil", nil)
  base_case("nontable_number", 7)
  base_case("nontable_string", "x")

  local js1, st1 = jit_snapshot(), ju.stats()
  local trace1 = ju.funcinfo(f).trace
  verify_modes("metatable exits preserve trace/no side traces", {
    (trace0 == 0 and trace1 == 0 and js1.trace_aborts >= js0.trace_aborts or
     trace0 > 0 and trace1 == trace0 and
     js1.trace_aborts == js0.trace_aborts) and
      st1.compiled == st0.compiled and
      js1.trace_built == js0.trace_built and
      js1.compile_attempts == js0.compile_attempts
  }, {
    trace0 == 0 and trace1 == 0 and
      st1.compiled == st0.compiled and
      js1.trace_built == js0.trace_built and
      js1.compile_attempts == js0.compile_attempts and
      js1.trace_aborts == js0.trace_aborts
  })
end

-- ---------------------------------------------------------------------------
-- 6. Aggressive GC/weak-key/string-key survival during store execution
-- ---------------------------------------------------------------------------
do
  local src = [[return function(t,n)
    local i=1
    while i<=n do t.y=i i=i+1 end
    return t
  end]]
  local function mk(n) return function() return arglist({}, n) end end
  local gres = packret(run_shape("gc_tsets_store", src, mk(4),
    { mk(2), mk(8) }, { allow_clean = true, inspect_args = true }))
  local w, f, oracle = gres[1], gres[2], gres[3]
  local js0, st0 = jit_snapshot(), ju.stats()
  local trace0 = ju.funcinfo(f).trace

  collectgarbage("collect")
  local oldpause = collectgarbage("setpause", 0)
  local oldstep = collectgarbage("setstepmul", 1000)
  local weak = setmetatable({}, { __mode = "k" })
  local results_equal = true
  local weak_alive = true
  for i = 1, 24 do
    local tw = {}
    local to = {}
    weak[tw] = "alive"
    local mw = function() return arglist(tw, 5) end
    jitmod.off(mw)
    local gw = invoke_capture(w, mw, true)
    collectgarbage("step", 8)
    local mo = function() return arglist(to, 5) end
    jitmod.off(mo)
    local go = invoke_capture(oracle, mo, true)
    collectgarbage("step", 8)
    if gw ~= go then results_equal = false end
    if weak[tw] ~= "alive" or tw.y ~= 5 then weak_alive = false end
    weak[tw] = nil
  end
  collectgarbage("collect")
  local weak_cleared = (next(weak) == nil)
  collectgarbage("setstepmul", oldstep)
  collectgarbage("setpause", oldpause)
  collectgarbage("collect")
  verify(results_equal, "GC aggressive steps differential table contents")
  verify(weak_alive, "GC weak-key live table/string key survives")
  verify(weak_cleared, "GC weak-key dead table collected")
  local js1, st1 = jit_snapshot(), ju.stats()
  verify_modes("GC preserves trace/no side traces", {
    (trace0 == 0 or (ju.funcinfo(f).trace == trace0 and trace0 > 0)) and
      st1.compiled == st0.compiled and
      js1.trace_built == js0.trace_built and
      js1.compile_attempts == js0.compile_attempts
  }, {
    trace0 == 0 and ju.funcinfo(f).trace == 0 and
      st1.compiled == st0.compiled and
      js1.trace_built == js0.trace_built and
      js1.compile_attempts == js0.compile_attempts
  })
  print("GC\t" .. "steps=24\tresults_equal=" .. tostring(results_equal) ..
        "\tweak_alive=" .. tostring(weak_alive) ..
        "\tweak_cleared=" .. tostring(weak_cleared))
end

-- ---------------------------------------------------------------------------
-- 7. Allocator-limit OOM during table growth: exact error/state, no restart,
-- completed writes remain as in original bytecode, limit restored
-- ---------------------------------------------------------------------------
do
  local src = [[return function(t,n)
    local i=1
    while i<=n do t[i]=i i=i+1 end
    return t
  end]]
  local function mk(n) return function() return arglist({}, n) end end
  local ores = packret(run_shape("oom_growth_base", src, mk(4),
    { mk(2), mk(4) }, { allow_clean = true, inspect_args = true }))
  local w, f, oracle = ores[1], ores[2], ores[3]
  local oldlim = collectgarbage("getallocatorlimit")

  local function attempt(fn, headroom)
    local t = {}
    collectgarbage("collect")
    local base = collectgarbage("allocated")
    local prev = collectgarbage("setallocatorlimit", base + headroom)
    local ok, err = pcall(fn, t, 4000)
    collectgarbage("setallocatorlimit", prev)
    local restored = collectgarbage("getallocatorlimit") == prev
    return ok, err, t, restored, base
  end
  jitmod.off(attempt)

  local okw, errw, tw, restw = attempt(w, 4096)
  local dump_w = dump_table(tw)
  local errw_s = tostring(errw)
  tw = nil
  collectgarbage("collect")
  local oko, erro, to_, resto = attempt(oracle, 4096)
  local dump_o = dump_table(to_)
  local erro_s = tostring(erro)
  verify(not okw, "OOM wrapper fails under allocator limit")
  verify(not oko, "OOM oracle fails under allocator limit")
  verify(type(errw) == "string" and
         errw:find("not enough memory", 1, true) ~= nil,
         "OOM wrapper error is not enough memory got=" .. errw_s)
  same(errw_s, erro_s, "OOM wrapper/oracle exact error string")
  same(dump_w, dump_o, "OOM wrapper/oracle partial completed-store table")
  verify(restw and resto, "OOM allocator limit restored")
  local nkeys = 0
  local prefix_ok = true
  for k, v in pairs(to_ or {}) do
    nkeys = nkeys + 1
    if type(k) ~= "number" or k < 1 or k ~= math.floor(k) or
       v ~= k then
      prefix_ok = false
    end
  end
  verify(prefix_ok and nkeys > 0 and nkeys < 4000,
         "OOM completed stores form exact 1..k prefix, k=" .. nkeys)
  same(collectgarbage("getallocatorlimit"), oldlim,
       "OOM final allocator limit restored to original")
  -- Recovery with limit cleared: no whole-call restart corruption.
  local gotw = invoke_capture(w, mk(4), true)
  local goto_ = invoke_capture(oracle, mk(4), true)
  verify(gotw == goto_, "OOM post-recovery differential")
  print("OOM\t" .. "err=" .. errw_s .. "\tpartial_keys=" .. nkeys ..
        "\tpartial=" .. dump_w)
end

-- ---------------------------------------------------------------------------
-- 8. Lifecycle: flush/rebuild, jit.off(on), global flush, line hook,
-- zero-trip repeated exits, dump/preload compatibility
-- ---------------------------------------------------------------------------
do
  local src = [[return function(t,n)
    local i=1
    while i<=n do t[i]=i*2 i=i+1 end
    return t
  end]]
  local function mk(n) return function() return arglist({}, n) end end
  local lres = packret(run_shape("lifecycle_store", src, mk(4),
    { mk(0), mk(1), mk(4) }, { allow_clean = true, inspect_args = true }))
  local w, f, oracle = lres[1], lres[2], lres[3]
  local bc0, dump0, blob0 = lres[7], lres[8], lres[9]
  local j0 = lres[10]
  local trace0 = ju.funcinfo(f).trace
  local c0 = ju.stats().compiled

  -- Target flush and rebuild.
  jitmod.flush(f)
  local flushed_trace = ju.funcinfo(f).trace
  local flushed_bc = bc_same(bc_list(f), bc0)
  reset_hotcounts()
  if jit_on then
    local bm = mk(4)
    jitmod.off(bm)
    local function trig_one() local aa = bm(); pcall(w, unpack_fn(aa, 1, aa.n)) end
    jitmod.off(trig_one)
    local trig = 0
    while trig < 3840 and ju.funcinfo(f).trace == 0 do
      trig_one(); trig = trig + 1
    end
  end
  local rebuild_ok = true
  for i = 1, 640 do
    local got = invoke_capture(w, mk(4), true)
    local want = invoke_capture(oracle, mk(4), true)
    if got ~= want then rebuild_ok = false break end
    if i >= 160 and ((not jit_on) or ju.funcinfo(f).trace > 0) then break end
  end
  local rebuilt_trace = ju.funcinfo(f).trace
  local js1 = jit_snapshot()
  verify(dump_bytes(f) == dump0 and xi.dump(f) == blob0,
         "lifecycle flush/rebuild keeps string.dump and XI dump stable")
  verify(rebuild_ok, "lifecycle flush/rebuild differential after flush")
  verify_modes("lifecycle flush/rebuild trace contract", {
    flushed_trace == 0 and flushed_bc and trace0 > 0 and
      rebuilt_trace > 0 and
      type(ju.traceinfo(rebuilt_trace)) == "table" and
      ju.traceinfo(rebuilt_trace).linktype == "loop" and
      ju.traceinfo(rebuilt_trace).link == rebuilt_trace and
      js1.trace_built == j0.trace_built + 2 and
      js1.compile_attempts == j0.compile_attempts + 1 and
      ju.stats().compiled == c0 + 1
  }, {
    flushed_trace == 0 and flushed_bc and trace0 == 0 and
      rebuilt_trace == 0 and
      js1.trace_built == j0.trace_built and
      js1.compile_attempts == j0.compile_attempts + 1 and
      ju.stats().compiled == c0
  })

  -- Local jit.off(fn): exact results and no additional trace/compile.
  jitmod.off(f)
  local jsoff = jit_snapshot()
  local coff = ju.stats().compiled
  local off_ok = true
  for _ = 1, 200 do
    local got = invoke_capture(w, mk(4), true)
    local want = invoke_capture(oracle, mk(4), true)
    if got ~= want then off_ok = false break end
  end
  local jsafter = jit_snapshot()
  local cafter = ju.stats().compiled
  verify(off_ok, "lifecycle jit.off(fn) differential 200 calls")
  verify_modes("lifecycle jit.off(fn) stats", {
    jsafter.trace_built == jsoff.trace_built and
      jsafter.compile_attempts == jsoff.compile_attempts and
      cafter == coff
  }, {
    jsafter.trace_built == jsoff.trace_built and
      jsafter.compile_attempts == jsoff.compile_attempts and
      cafter == coff
  })
  jitmod.on(f)
  local lres2 = packret(run_shape("lifecycle_store_after_off", src, mk(3),
    { mk(1), mk(3) }, { allow_clean = true, inspect_args = true }))
  verify(lres2[1] ~= nil, "lifecycle recompile accepted after jit.off")
  if lres2[1] then
    same(lres2[8], dump0, "lifecycle recompile source dump unchanged")
  else
    verify(false, "lifecycle recompile source dump unchanged")
  end

  -- Global flush: existing wrapper executes exact bytecode after flush and
  -- rebuilds one loop trace when JIT is enabled.
  jitmod.flush()
  verify(ju.funcinfo(f).trace == 0,
         "lifecycle global flush detaches trace")
  local js_flush = jit_snapshot()
  local st_flush = ju.stats()
  local want_global = invoke_capture(oracle, mk(4), true)
  reset_hotcounts()
  if jit_on then
    local gm = mk(4)
    jitmod.off(gm)
    local function trig_one() local aa = gm(); pcall(w, unpack_fn(aa, 1, aa.n)) end
    jitmod.off(trig_one)
    local trig = 0
    while trig < 3840 and ju.funcinfo(f).trace == 0 do
      trig_one(); trig = trig + 1
    end
  end
  local global_ok = true
  for i = 1, 640 do
    local got = invoke_capture(w, mk(4), true)
    if got ~= want_global then global_ok = false break end
    if i >= 160 and ((not jit_on) or ju.funcinfo(f).trace > 0) then break end
  end
  local js_gflush = jit_snapshot()
  local st_gflush = ju.stats()
  local gtrace = ju.funcinfo(f).trace
  verify(global_ok, "lifecycle global flush differential")
  verify_modes("lifecycle global flush rebuild trace state", {
    gtrace > 0 and
      type(ju.traceinfo(gtrace)) == "table" and
      ju.traceinfo(gtrace).linktype == "loop" and
      ju.traceinfo(gtrace).link == gtrace and
      js_gflush.trace_built == js_flush.trace_built + 1 and
      js_gflush.compile_attempts == js_flush.compile_attempts and
      st_gflush.compiled == st_flush.compiled + 1
  }, {
    gtrace == 0 and
      js_gflush.trace_built == js_flush.trace_built and
      js_gflush.compile_attempts == js_flush.compile_attempts and
      st_gflush.compiled == st_flush.compiled
  })

  -- Recompile after global flush and exercise debug line hook.
  local f2 = load_fresh(src)
  local w2 = assert(xi.jit.compile(f2))
  reset_hotcounts()
  for _ = 1, 180 do invoke_capture(w2, mk(4), true) end
  local hook_lines_w, hook_lines_o = 0, 0
  local function whook() hook_lines_w = hook_lines_w + 1 end
  local function ohook() hook_lines_o = hook_lines_o + 1 end
  jitmod.off(whook); jitmod.off(ohook)
  debug.sethook(whook, "l")
  local hgw = invoke_capture(w2, mk(4), true)
  debug.sethook()
  debug.sethook(ohook, "l")
  local hgo = invoke_capture(oracle, mk(4), true)
  debug.sethook()
  verify(hgw == hgo, "lifecycle debug line hook differential")
  verify(hook_lines_w > 0 and hook_lines_o > 0,
         "lifecycle debug line hook fired")
  print("HOOK\t" .. "exact=true\tfired=true\t" .. hgw)

  -- Zero-trip repeated exits after (re)build: progress, no new traces.
  local f3 = load_fresh(src)
  local w3 = assert(xi.jit.compile(f3))
  reset_hotcounts()
  if jit_on then
    local zm = mk(4)
    jitmod.off(zm)
    local function trig_one() local aa = zm(); pcall(w3, unpack_fn(aa, 1, aa.n)) end
    jitmod.off(trig_one)
    local trig = 0
    while trig < 3840 and ju.funcinfo(f3).trace == 0 do
      trig_one(); trig = trig + 1
    end
  end
  for _ = 1, 180 do invoke_capture(w3, mk(4), true) end
  local jz0, stz0 = jit_snapshot(), ju.stats()
  local tracez0 = ju.funcinfo(f3).trace
  local zok = true
  for _ = 1, 300 do
    local got = invoke_capture(w3, mk(0), true)
    local want = invoke_capture(oracle, mk(0), true)
    if got ~= want then zok = false break end
  end
  local jz1, stz1 = jit_snapshot(), ju.stats()
  verify(zok, "lifecycle zero-trip repeated exits differential 300x")
  verify_modes("lifecycle zero-trip no side/new traces", {
    (tracez0 == 0 or (ju.funcinfo(f3).trace == tracez0 and
                      tracez0 > 0)) and
      stz1.compiled == stz0.compiled and
      jz1.trace_built == jz0.trace_built and
      jz1.compile_attempts == jz0.compile_attempts and
      jz1.trace_aborts == jz0.trace_aborts
  }, {
    tracez0 == 0 and ju.funcinfo(f3).trace == 0 and
      stz1.compiled == stz0.compiled and
      jz1.trace_built == jz0.trace_built and
      jz1.compile_attempts == jz0.compile_attempts and
      jz1.trace_aborts == jz0.trace_aborts
  })
end

-- ---------------------------------------------------------------------------
-- 9. Serialization/preload compatibility for M6 store IR (format 2 / LXIR v4,
-- no new flags), canonical round-trip, exact CRC/flag/fingerprint rejects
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
  jitmod.off(read32); jitmod.off(write32)

  local src = [[return function(t,n)
    local i=1 local s=0
    while i<=n do t[i]=i*2 s=s+t[i] i=i+1 end
    return s,t
  end]]
  local f = load_fresh(src)
  local blob = assert(xi.dump(f))
  same(blob:sub(1, 4), "XIB1", "M6 blob magic")
  same(read32(blob, 4), 2, "M6 blob format 2")
  same(read32(blob, 8), 4, "M6 blob LXIR version 4")
  same(read32(blob, 36), 0, "M6 serialized flags zero")
  same(blob, assert(xi.dump(load_fresh(src))), "M6 blob deterministic")

  local pf = load_fresh(src)
  local m2_0 = m2_snapshot()
  same(xi.preload(pf, blob), true, "M6 preload store blob accepted")
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, "M6 preload leaves M2 stats untouched" ..
                (m2why and (" (" .. m2why .. ")") or ""))
  same(xi.dump(pf), blob, "M6 preload canonical dump stable")
  local j0 = jit_snapshot()
  local c0 = ju.stats().compiled
  local pw = assert(xi.jit.compile(pf))
  local oracle = load_fresh(src)
  jitmod.off(oracle)
  local pmaker = function() return arglist({}, 4) end
  jitmod.off(pmaker)
  local want = invoke_capture(oracle, pmaker, true)
  reset_hotcounts()
  if jit_on then
    local function trig_one() local aa = pmaker(); pcall(pw, unpack_fn(aa, 1, aa.n)) end
    jitmod.off(trig_one)
    local trig = 0
    while trig < 3840 and ju.funcinfo(pf).trace == 0 do
      trig_one(); trig = trig + 1
    end
  end
  local warm_ok = true
  for i = 1, 640 do
    local got = invoke_capture(pw, pmaker, true)
    if got ~= want then warm_ok = false break end
    if i >= 160 and ((not jit_on) or ju.funcinfo(pf).trace > 0) then break end
  end
  local js1 = jit_snapshot()
  local tr = ju.funcinfo(pf).trace
  verify(warm_ok, "M6 preloaded store warm differential")
  verify_modes("M6 preloaded store trace-or-clean contract", {
    js1.compile_attempts == j0.compile_attempts + 1 and
      js1.compile_rejections == j0.compile_rejections and
      (js1.trace_built >= j0.trace_built + 1 and tr > 0 and
       type(ju.traceinfo(tr)) == "table" and
       ju.traceinfo(tr).linktype == "loop" and
       ju.traceinfo(tr).link == tr or
       js1.trace_built == j0.trace_built and tr == 0) and
      ju.stats().compiled >= c0
  }, {
    js1.compile_attempts == j0.compile_attempts + 1 and
      js1.compile_rejections == j0.compile_rejections and
      js1.trace_built == j0.trace_built and js1.trace_aborts == j0.trace_aborts and
      tr == 0 and ju.stats().compiled == c0
  })
  same(xi.dump(pf), blob, "M6 preloaded store dump stable after trace")
  same(string.dump(pf), string.dump(load_fresh(src)),
       "M6 preloaded store string.dump stable after trace")

  local g = load_fresh(src)
  local ok_bad, err_bad = xi.preload(g, write32(blob, 0, 0xdeadbeef))
  verify(ok_bad == nil, "M6 preload rejects bad magic")
  same(err_bad, "bad XI blob magic", "M6 preload bad magic exact")
  local ok_flag, err_flag = xi.preload(g, write32(blob, 36, 1))
  verify(ok_flag == nil, "M6 preload rejects forged flags")
  same(err_flag, "bad XI blob flags", "M6 preload forged flags exact")
  local ok_len, err_len = xi.preload(g, blob:sub(1, #blob - 1))
  verify(ok_len == nil, "M6 preload rejects truncated payload")
  same(err_len, "XI blob payload length mismatch",
       "M6 preload truncated payload exact")
  local badcrc = blob:sub(1, 48) ..
    string.char(bit.bxor(string.byte(blob, 49), 1)) .. blob:sub(50)
  local ok_crc, err_crc = xi.preload(g, badcrc)
  verify(ok_crc == nil, "M6 preload rejects bad CRC")
  same(err_crc, "XI blob checksum mismatch", "M6 preload bad CRC exact")
  local other = load_fresh(src:gsub("i%*2", "i*3"))
  local ok_fp, err_fp = xi.preload(g, assert(xi.dump(other)))
  verify(ok_fp == nil, "M6 preload rejects wrong prototype fingerprint")
  same(err_fp, "XI blob prototype fingerprint mismatch",
       "M6 preload wrong prototype exact")
  same(xi.preload(g, blob), true, "M6 preload target clean after rejects")
end

-- ---------------------------------------------------------------------------
-- 10. Transient XI_F_M6_PARAM_STORE contract: never serialized, M2 wrapper
-- entry-fallbacks before any effect (no replay), exact table behavior,
-- recomputed on preload.
-- ---------------------------------------------------------------------------
do
  local PS = [[return function(t,n)
    local i=1 local s=0
    while i<=n do
      t.x=t.x+1
      s=s+t.x
      i=i+1
    end
    return s
  end]]
  local function vec()
    return function() return arglist({ x = 0 }, 3) end
  end
  local blob0 = assert(xi.dump(load_fresh(PS)))
  local f = load_fresh(PS)
  local bc0, dump0 = bc_list(f), dump_bytes(f)
  local m2w = assert(xi.compile(f))
  verify(bc_same(bc_list(f), bc0), "transient M2 compile bytecode stable")
  verify(dump_bytes(f) == dump0, "transient M2 compile dump stable")
  verify(xi.dump(f) == blob0, "transient M2 compile blob flags-zero stable")
  xi.statsreset()
  local m2w_s = m2_snapshot()
  local t1 = { x = 0 }
  local r1, r2 = m2w(t1, 3), nil
  verify(r1 == 6 and t1.x == 3,
         "transient M2 wrapper first call exact got=" .. tostring(r1) ..
         " x=" .. tostring(t1.x))
  local t2 = { x = 5 }
  r2 = m2w(t2, 2)
  verify(r2 == 13 and t2.x == 7,
         "transient M2 wrapper second call no replay got=" .. tostring(r2) ..
         " x=" .. tostring(t2.x))
  local m2w_a = m2_snapshot()
  verify(m2w_a.fallbacks == m2w_s.fallbacks + 2,
         "transient M2 wrapper entry-fallback once per call")
  verify(m2w_a.executed == m2w_s.executed,
         "transient M2 wrapper never executes M2 IR")
  verify(m2w_a.midfallbacks == m2w_s.midfallbacks and
         m2w_a.deopts == m2w_s.deopts,
         "transient M2 wrapper no mid-run fallback/deopt")
  verify(m2w_a.compiled == m2w_s.compiled and
         m2w_a.rejected == m2w_s.rejected and
         m2w_a.reused == m2w_s.reused and
         m2w_a.xi_insns == m2w_s.xi_insns,
         "transient M2 wrapper stats unchanged across calls")

  local j0 = jit_snapshot()
  local jw = assert(xi.jit.compile(f))
  local j1 = jit_snapshot()
  verify(j1.compile_attempts == j0.compile_attempts + 1 and
         j1.compile_rejections == j0.compile_rejections,
         "transient JIT compile accepted one attempt")
  verify(xi.dump(f) == blob0, "transient JIT compile blob flags-zero stable")
  local t3 = { x = 0 }
  local r3 = jw(t3, 3)
  verify(r3 == 6 and t3.x == 3, "transient JIT wrapper exact")
  local m2w_b = m2_snapshot()
  verify(m2w_b.executed == m2w_a.executed and
         m2w_b.midfallbacks == m2w_a.midfallbacks and
         m2w_b.deopts == m2w_a.deopts,
         "transient JIT wrapper leaves M2 execution untouched")
  local t4 = { x = 2 }
  local r4 = m2w(t4, 2)
  verify(r4 == 7 and t4.x == 4,
         "transient M2 wrapper after JIT compile exact got=" .. tostring(r4) ..
         " x=" .. tostring(t4.x))
  local m2w_c = m2_snapshot()
  verify(m2w_c.fallbacks == m2w_b.fallbacks + 1 and
         m2w_c.executed == m2w_b.executed,
         "transient M2 wrapper after JIT compile still entry-fallback")

  local g = load_fresh(PS)
  verify(xi.preload(g, blob0) == true, "transient preload accepted")
  verify(xi.dump(g) == blob0, "transient preload canonical flags-zero dump")
  local gm2 = assert(xi.compile(g))
  local gm_s = m2_snapshot()
  local gt = { x = 0 }
  local gr = gm2(gt, 2)
  verify(gr == 3 and gt.x == 2,
         "transient preloaded M2 wrapper exact got=" .. tostring(gr) ..
         " x=" .. tostring(gt.x))
  local gm_a = m2_snapshot()
  verify(gm_a.fallbacks == gm_s.fallbacks + 1 and
         gm_a.executed == gm_s.executed and
         gm_a.midfallbacks == gm_s.midfallbacks,
         "transient preload recomputes param-store flag for M2 fallback")
  print("TRANSIENT\tXI_F_M6_PARAM_STORE\tm2_entry_fallback=ok\t" ..
        "replay=none\tflags_serialized=0\tpreload_recompute=ok")
end

-- ---------------------------------------------------------------------------
-- 11. Rejected shape matrix: exact M6/lowerer messages, attempts/rejections,
-- no trace/abort, no M2 delta, bytecode/dump/XI-blob stable
-- ---------------------------------------------------------------------------
do
  local function reject_fn(label, f, want)
    local bc0, dump0 = bc_list(f), dump_bytes(f)
    local okdump, blob0 = pcall(xi.dump, f)
    local can_xidump = okdump and type(blob0) == "string"
    local m2_0 = m2_snapshot()
    local j0 = jit_snapshot()
    local w, err = xi.jit.compile(f)
    local j1 = jit_snapshot()
    verify(w == nil, "reject " .. label .. " no wrapper")
    verify(type(err) == "string" and #err > 0,
           "reject " .. label .. " error string")
    if want then
      same(err, want, "reject " .. label .. " exact message")
    else
      verify(not has_stale_message(err),
             "reject " .. label .. " no stale M3/M4/M5/M6 message")
    end
    same(j1.compile_attempts, j0.compile_attempts + 1,
         "reject " .. label .. " attempts")
    same(j1.compile_rejections, j0.compile_rejections + 1,
         "reject " .. label .. " rejections")
    same(j1.trace_built, j0.trace_built, "reject " .. label .. " no build")
    same(j1.trace_aborts, j0.trace_aborts, "reject " .. label .. " no abort")
    local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
    verify(m2ok, "reject " .. label .. " M2 stats untouched" ..
                  (m2why and (" (" .. m2why .. ")") or ""))
    verify(bc_same(bc_list(f), bc0), "reject " .. label .. " bytecode stable")
    same(dump_bytes(f), dump0, "reject " .. label .. " string.dump stable")
    verify((not can_xidump) or xi.dump(f) == blob0,
           "reject " .. label .. " XI dump stable or unsupported")
    if not can_xidump then
      print("XD_NA\t" .. label)
    end
    for _ = 1, 120 do pcall(f, 3, 3, {}) end
    local j2 = jit_snapshot()
    verify(j2.trace_built == j1.trace_built and
           j2.trace_aborts == j1.trace_aborts and
           j2.compile_attempts == j1.compile_attempts,
           "reject " .. label .. " hot calls build no XI trace")
    local m2ok2, m2why2 = m2_same(m2_snapshot(), m2_0)
    verify(m2ok2, "reject " .. label .. " hot calls M2 isolated" ..
                   (m2why2 and (" (" .. m2why2 .. ")") or ""))
    print("REJECT\t" .. label .. "\t" .. tostring(err))
  end
  jitmod.off(reject_fn)
  local function reject_src(label, src, want)
    reject_fn(label, load_fresh(src), want)
  end
  jitmod.off(reject_src)

  reject_src("value_table_param", [[return function(t,n,u)
    local i=1 while i<=n do t[i]=u i=i+1 end return t end]], M7_ERR)
  reject_src("value_string_const", [[return function(t,n)
    local i=1 local s="x"
    while i<=n do t[i]=s i=i+1 end return t end]], M7_ERR)
  reject_src("value_function_param", [[return function(t,n,f)
    local i=1 while i<=n do t[i]=f i=i+1 end return t end]], M7_ERR)
  reject_src("value_local_table", [[return function(n)
    local t={} local u={} local i=1
    while i<=n do t[i]=u i=i+1 end return t end]], M7_ERR)
  reject_src("table_phi_read", [[return function(a,b,n)
    local u=a local i=1 local s=0
    while i<n do s=s+u[i] u=b i=i+1 end return s end]], M7_ERR)
  reject_src("store_base_tget_result", [[return function(t,n)
    local i=1 local u=t[1]
    while i<=n do u[2]=i i=i+1 end return u end]],
    "XI verify failed: table store base is not a local table")
  reject_src("store_base_loop_tnew", [[return function(n)
    local i=1
    while i<=n do local u={} u[1]=i i=i+1 end return i end]], M7_ERR)
  reject_src("dynamic_key_expr_store", [[return function(t,n)
    local i=1 while i<=n do t[i+1]=i i=i+1 end return t end]], M7_ERR)
  reject_src("load_result_key_store", [=[return function(t,n)
    local i=1 while i<=n do t[t[1]]=i i=i+1 end return t end]=], M7_ERR)
  reject_src("string_variable_key_store", [[return function(t,n)
    local k="x" local i=1
    while i<=n do t[k]=i i=i+1 end return t end]], M7_ERR)
  reject_src("boolean_key_store", [[return function(t,n)
    local i=1 while i<=n do t[true]=i i=i+1 end return t end]], M7_ERR)
  reject_src("nil_key_store", [[return function(t,n)
    local i=1 while i<=n do t[nil]=i i=i+1 end return t end]], M7_ERR)
  reject_src("alloc_inside_loop", [[return function(n)
    local i=1 while i<=n do local u={} i=i+1 end return i end]], M7_ERR)
  reject_src("call_inside_loop", [[local function id(x) return x end
    return function(n) local i=1 local s=0
    while i<=n do s=s+id(i) i=i+1 end return s end]], M7_ERR)
  reject_src("nested_loop", [[return function(n)
    local i=1 local s=0
    while i<n do local j=1 while j<2 do s=s+j j=j+1 end i=i+1 end
    return s end]], M7_ERR)
  reject_src("two_loops", [[return function(n)
    local i=1 local s=0 while i<n do s=s+i i=i+1 end
    local j=1 while j<n do s=s+j j=j+1 end return s end]], M7_ERR)
  reject_src("return_in_loop", [[return function(n)
    local i=1 local s=0
    while i<n do if i==2 then return s end s=s+i i=i+1 end
    return s end]], M7_ERR)
  reject_src("upvalue_read", [[local u=1 return function(n)
    local i=1 local s=0 while i<=n do s=s+u i=i+1 end return s end]],
    M7_ERR)
  reject_src("upvalue_store", [[local u=0 return function(n)
    local i=1 while i<=n do u=i i=i+1 end return u end]],
    "unsupported bytecode opcode")
  reject_src("global_store", [[return function(n)
    local i=1 while i<=n do some_global=i i=i+1 end return i end]],
    "unsupported bytecode opcode")
  reject_src("for_loop", [[return function(n)
    local s=0 for i=1,n do s=s+i end return s end]],
    "unsupported bytecode opcode")
  reject_src("global_read", [[return function(n)
    local i=1 local s=0 while i<=n do s=s+_G i=i+1 end return s end]],
    "unsupported bytecode opcode")
  reject_src("string_concat", [[return function(n)
    local i=1 local s=""
    while i<=n do s=s.."x" i=i+1 end return s end]],
    "unsupported bytecode opcode")
  reject_src("length", [[return function(t,n)
    local i=1 local r=0 while i<=n do r=r+#t i=i+1 end return r end]],
    "unsupported bytecode opcode")
  reject_src("tsetm_table_constructor", [[local function g() return 1,2 end
    return function(n) local i=1 local s=0
    while i<=n do local t={g()} s=s+t[1] i=i+1 end return s end]],
    "unsupported bytecode opcode")
  reject_src("vararg_proto", [[return function(n,...)
    local i=1 local s=0 while i<=n do s=s+i i=i+1 end return s end]],
    PROTO_ERR)
  reject_src("child_proto", [[return function(n)
    local function inner() return n end
    local i=1 local s=0 while i<=n do s=s+i i=i+1 end return s end]],
    PROTO_ERR)

  reject_src("header_short_circuit_store", [[return function(n, lim)
    local t = {} local i = 0 local acc = 0
    while i < n and i < lim do
      i = i + 1
      t[i] = i * 3
      acc = acc + t[i]
    end
    return acc, i, t
  end]], M7_ERR)

  local mixed = assert(loadfile("v3/bench/mixed_workload.lua"))()
  reject_fn("mixed_workload", mixed.fn, "unsupported bytecode opcode")

  -- M2 nonloop JIT reject still uses M6 active wording and preserves M2 wrapper.
  local mf = load_fresh([[return function(a,b) return a+b end]])
  local mw = assert(xi.compile(mf))
  local bc0, dump0 = bc_list(mf), dump_bytes(mf)
  local j0 = jit_snapshot()
  local w, err = xi.jit.compile(mf)
  verify(w == nil, "M2 nonloop JIT reject nil")
  same(err, M7_ERR, "M2 nonloop JIT reject exact M7 message")
  verify(bc_same(bc_list(mf), bc0),
         "M2 nonloop reject bytecode stable")
  same(dump_bytes(mf), dump0, "M2 nonloop reject dump stable")
  same(mw(2, 3), 5, "M2 wrapper survives JIT rejection")
  same(jit_snapshot().compile_attempts, j0.compile_attempts + 1,
       "M2 nonloop reject attempts")
  print("REJECT\tM2_nonloop\t" .. err)
end

-- ---------------------------------------------------------------------------
-- 11. Deterministic seeded differential fuzz over accepted M6 store shapes
-- (default/-joff output and seed identical; failures are never skipped)
-- ---------------------------------------------------------------------------
do
  local seed = 20261227
  local cycles = 36
  local fails = 0
  local digest = 17
  local function N(n) return function() return arglist(n) end end
  local function mk_maker(tmpl, A, B)
    if tmpl == 1 then
      return N(3), { N(0), N(2), N(5) }
    elseif tmpl == 2 then
      local function mk(n)
        return function() return arglist({ [1] = A }, n) end
      end
      return mk(3), { mk(0), mk(2), mk(5) }
    elseif tmpl == 3 then
      return N(3), { N(0), N(2), N(5) }
    else
      local function mk(n)
        return function() return arglist({ x = A }, n) end
      end
      return mk(3), { mk(0), mk(2), mk(5) }
    end
  end
  jitmod.off(mk_maker)
  for cycle = 1, cycles do
    local tmpl = (cycle - 1) % 4 + 1
    local A = (cycle * 7) % 13 + 1
    local B = (cycle * 5) % 7 + 1
    local M = 97
    local src
    if tmpl == 1 then
      src = string.format([[
        return function(n)
          local t={} local i=1 local s=0
          while i<=n do
            t[i]=(i*%d+%d)%%%d
            s=s+t[i]
            i=i+1
          end
          return s,t
        end]], A, B, M)
    elseif tmpl == 2 then
      src = string.format([[
        return function(t,n)
          local i=1 local s=0
          while i<=n do
            t[1]=t[1]+(i%%%d)
            s=s+t[1]
            i=i+1
          end
          return s,t
        end]], B)
    elseif tmpl == 3 then
      src = string.format([[
        return function(n)
          local t={} local i=1 local s=0
          while i<=n do
            if i%%2==0 then t[i]=i+%d else t[i]=i-%d end
            s=s+t[i]
            i=i+1
          end
          return s,t
        end]], A, A)
    else
      src = string.format([[
        return function(t,n)
          local i=1 local s=0
          while i<=n do
            t.x=t.x+1
            s=s+t.x
            i=i+1
          end
          return s,t
        end]])
    end
    local f = load_fresh(src)
    local w, err = xi.jit.compile(f)
    local oracle = load_fresh(src)
    jitmod.off(oracle)
    local warm, tests = mk_maker(tmpl, A, B + (tmpl == 4 and cycle or 0))
    local ok_compile = w ~= nil and err == nil
    verify(ok_compile, "fuzz cycle " .. cycle .. " compile accepted: " ..
                       tostring(err))
    local diff_ok = false
    if w then
      diff_ok = true
      local ww = invoke_capture(w, warm, true)
      local wo = invoke_capture(oracle, warm, true)
      if ww ~= wo then diff_ok = false end
      for i = 1, #tests do
        local gw = invoke_capture(w, tests[i], true)
        local go = invoke_capture(oracle, tests[i], true)
        if gw ~= go then diff_ok = false end
        digest = (digest * 33 + #gw + string.byte(gw, 1)) % 4294967296
      end
    end
    verify(diff_ok, "fuzz cycle " .. cycle .. " differential")
    if not ok_compile or not diff_ok then
      fails = fails + 1
      print("FUZZ_FAIL\t" .. cycle .. "\t" .. tostring(err))
    end
    print("FUZZ_CASE\t" .. cycle .. "\ttmpl=" .. tmpl ..
          "\tA=" .. A .. "\tB=" .. B ..
          "\tok=" .. tostring(ok_compile and diff_ok))
  end
  verify(fails == 0, "fuzz all cycles pass")
  print("FUZZ\tseed=" .. seed .. "\tcycles=" .. cycles ..
        "\tfail=" .. fails .. "\tchecksum=" .. digest)
end

if failures == 0 then
  print("PASS xi_ssa_m6_diff checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_ssa_m6_diff checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
