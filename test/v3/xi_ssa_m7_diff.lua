-- Independent verifier-authored deterministic differential/coercion/effect-
-- safety harness for LuaJIT v3 XI-SSA M7 (bounded numeric-string arithmetic
-- coercion from accepted raw table loads). Not derived from
-- test/v3/xi_ssa_m7.lua or implementation helpers. Pure Lua 5.1/LuaJIT syntax.
-- Every semantic target is loaded twice from the same source string: wrapper
-- via xi.jit.compile, oracle via jit.off. Output is deterministic and
-- byte-identical under default JIT and -joff; every check site executes in
-- both modes (mode-dependent trace outcomes use verify_modes).

local xi = require("jit.xi")
local jitmod = require("jit")
local ju = require("jit.util")
local bit = require("bit")
local unpack_fn = unpack or table.unpack

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
local jit_on = jitmod.status()

local M7_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local PROTO_ERR = "prototype has unsupported flags for M8 JIT"
local UNSUPPORTED = "unsupported bytecode opcode"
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
    if printed_fail < 140 then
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
  if ra == 1 or ra == 2 then return a < b end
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
local function capture_pack(r)
  local parts = {}
  for i = 1, r.n do parts[i] = repr(r[i], {}) end
  return table.concat(parts, "|")
end
local function invoke_capture(fn, maker, inspect_args)
  local args = maker()
  local r = packret(pcall(fn, unpack_fn(args, 1, args.n)))
  local out = capture_pack(r)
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
jitmod.off(dump_table); jitmod.off(repr); jitmod.off(capture_pack)
jitmod.off(invoke_capture); jitmod.off(dump_bytes); jitmod.off(bc_list)
jitmod.off(bc_op); jitmod.off(bc_same); jitmod.off(m2_snapshot)
jitmod.off(m2_same); jitmod.off(jit_snapshot); jitmod.off(jit_same)
jitmod.off(reset_hotcounts); jitmod.off(has_stale_message)
jitmod.off(verify_modes)

local function check_api_stats(label)
  local s = xi.jit.stats()
  verify(type(s) == "table", label .. " stats table")
  for _, k in ipairs({ "compile_attempts", "compile_rejections",
                       "trace_built", "trace_aborts" }) do
    local v = s[k]
    verify(type(v) == "number" and v >= 0 and v == math.floor(v),
           label .. " stats field " .. k)
  end
  return jit_snapshot()
end
jitmod.off(check_api_stats)

local function check_compile_accept(f, label, j0, m2_0, bc0, dump0, blob0)
  local w, err = xi.jit.compile(f)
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
jitmod.off(check_compile_accept)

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

local function run_shape(label, src, warm_maker, tests, opts)
  opts = opts or {}
  local allow_clean = opts.allow_clean == true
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
  local w = check_compile_accept(f, label, j0, m2_0, bc0, dump0, blob0)
  if not w then return nil end
  local c0 = ju.stats().compiled
  jitmod.off(warm_maker)
  local want_warm = invoke_capture(oracle, warm_maker, inspect_args)
  reset_hotcounts()
  if jit_on then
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

local FALLBACK_SRC = [[return function(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + t[i]
    i = i + 1
  end
  return acc % 1000000007
end]]

local function strarr(n)
  local t = {}
  for i = 1, n do t[i] = tostring(i) end
  return t
end
jitmod.off(strarr)

local function mk_str_args(n)
  return arglist(strarr(n), n)
end
jitmod.off(mk_str_args)

local function mk_table_args(tbl, n)
  return arglist(tbl, n)
end
jitmod.off(mk_table_args)

-- ---------------------------------------------------------------------------
-- 1. API / selftest / stats isolation and active M7 rejection contract
-- ---------------------------------------------------------------------------
do
  verify(type(xi) == "table" and type(xi.jit) == "table", "xi.jit table")
  verify(xi._verify_selftest() == true, "verifier selftest")
  xi.statsreset(); xi.jit.statsreset()
  local z = check_api_stats("API reset")
  same(z.compile_attempts, 0, "reset attempts")
  same(z.compile_rejections, 0, "reset rejections")
  same(z.trace_built, 0, "reset built")
  same(z.trace_aborts, 0, "reset aborts")

  local m2_0 = m2_snapshot()
  local w1, e1 = xi.jit.compile(17)
  verify(w1 == nil and e1 == "expected a Lua function",
         "reject non-function exact")
  local w2, e2 = xi.jit.compile(print)
  verify(w2 == nil and e2 == "expected a Lua function",
         "reject C function exact")
  local w3, e3 = xi.jit.compile()
  verify(w3 == nil and e3 == "expected a Lua function",
         "reject missing arg exact")
  local z2 = jit_snapshot()
  same(z2.compile_attempts, 3, "API attempts +3")
  same(z2.compile_rejections, 3, "API rejections +3")
  same(z2.trace_built, 0, "API rejections no trace")
  same(z2.trace_aborts, 0, "API rejections no abort")
  local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
  verify(m2ok, "API rejects M2 isolated" ..
                (m2why and (" (" .. m2why .. ")") or ""))

  local function compile_err(src, want, label)
    local f = load_fresh(src)
    local mc, mcerr = xi.jit.compile(f)
    verify(mc == nil, label .. " no wrapper")
    verify(mcerr == want, label .. " exact message: " .. tostring(mcerr))
    verify(not has_stale_message(mcerr), label .. " no stale old message")
  end
  jitmod.off(compile_err)
  compile_err([[return function(n,...)
    local i=1 local s=0 while i<=n do s=s+i i=i+1 end return s end]],
    PROTO_ERR, "vararg proto reject")
  compile_err([[return function(n)
    local function inner() return n end
    local i=1 local s=0 while i<=n do s=s+i i=i+1 end return s end]],
    PROTO_ERR, "child proto reject")
  compile_err([[return function(a,b) return a+b end]], M7_ERR,
    "M2 nonloop reject")

  -- M2 wrapper survives JIT rejection and bytecode/dump stable.
  local mf = load_fresh([[return function(a,b) return a+b end]])
  local mw = assert(xi.compile(mf))
  local bc0, dump0 = bc_list(mf), dump_bytes(mf)
  local j0 = jit_snapshot()
  local wj, jerr = xi.jit.compile(mf)
  verify(wj == nil and jerr == M7_ERR, "M2 nonloop JIT reject exact")
  same(mw(2, 3), 5, "M2 wrapper survives JIT reject")
  verify(bc_same(bc_list(mf), bc0), "M2 nonloop reject bytecode stable")
  same(dump_bytes(mf), dump0, "M2 nonloop reject dump stable")
  same(jit_snapshot().compile_attempts, j0.compile_attempts + 1,
       "M2 nonloop reject attempts")
  print("REJECT\tM2_nonloop\t" .. tostring(jerr))
end

-- ---------------------------------------------------------------------------
-- 2. Pre-registered M7 gate: fallback_coercion exact checksums, M2 zero
-- fallback/deopt, XI JIT strict root loop trace, -joff accepted no trace
-- ---------------------------------------------------------------------------
do
  local function load_bench()
    local m = assert(loadfile("v3/bench/fallback_coercion.lua"))()
    jitmod.off(m.make_args); jitmod.off(m.expected)
    return m
  end
  jitmod.off(load_bench)
  local bench = load_bench()
  local omod = load_bench()
  jitmod.off(omod.fn)
  local expected = {
    { 0, 0 }, { 1, 1 }, { 100, 5050 }, { 1000, 500500 },
    { 500000, 249125 }
  }
  for i = 1, #expected do
    local n, want = expected[i][1], expected[i][2]
    same(bench.expected(n), want, "bench formula n=" .. n)
    same(omod.expected(n), want, "bench oracle formula n=" .. n)
    verify(type(bench.make_args(n)) == "table", "bench make_args n=" .. n)
  end

  local function mk_bench_args(n)
    local a = bench.make_args(n)
    return arglist(a[1], a[2])
  end
  jitmod.off(mk_bench_args)
  local tests = {}
  for i = 1, #expected do
    local n = expected[i][1]
    tests[i] = function() return mk_bench_args(n) end
    jitmod.off(tests[i])
  end
  local warm_gate = function() return mk_bench_args(100) end
  jitmod.off(warm_gate)

  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local cbase = ju.stats().compiled
  local res = packret(run_shape("fallback_coercion", nil, warm_gate, tests, {
    fn = bench.fn, oracle = omod.fn, strict = true, allow_clean = false
  }))
  local w, f = res[1], res[2]
  local trace, ti = res[5], res[6]
  verify(w ~= nil and f ~= nil, "gate wrapper/target present")

  for i = 1, #expected do
    local n, want = expected[i][1], expected[i][2]
    local a = mk_bench_args(n)
    local got = w and w(unpack_fn(a, 1, a.n)) or nil
    verify(got == want, "gate checksum n=" .. n .. " got=" .. tostring(got) ..
                        " want=" .. tostring(want))
    same(got, bench.expected(n), "gate formula match n=" .. n)
  end
  local jb = jit_snapshot()
  local cb = ju.stats().compiled
  for i = 1, #expected do
    local n = expected[i][1]
    local a = mk_bench_args(n)
    if w then w(unpack_fn(a, 1, a.n)) end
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
    (ca - cbase) == 1 and (cb - cbase) == 1
  }, {
    (ca - cbase) == 0 and (cb - cbase) == 0
  })
  verify_modes("gate post-run loop-linked trace attached", {
    f ~= nil and ju.funcinfo(f).trace > 0 and
      trace == ju.funcinfo(f).trace and
      type(ti) == "table" and ti.linktype == "loop" and
      ti.link == trace
  }, {
    f ~= nil and ju.funcinfo(f).trace == 0 and trace == 0
  })
  local jst = ju.stats()
  same(jst.aborted, 0, "gate default-JIT aborted zero")
  same(jst.blacklisted, 0, "gate default-JIT blacklisted zero")
  same(jst.penalties, 0, "gate default-JIT penalties zero")

  -- M2 gate: exact telemetry compiled=1 rejected=0 fallbacks=0
  -- midfallbacks=0 deopts=0 executed=1 xi_insns>14, no default-JIT masking.
  local mb = load_bench()
  local fm2 = mb.fn
  local bcm, dumpm = bc_list(fm2), dump_bytes(fm2)
  local blobm = assert(xi.dump(fm2))
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local m2w = assert(xi.compile(fm2))
  verify(bc_same(bc_list(fm2), bcm), "gate M2 compile bytecode stable")
  same(dump_bytes(fm2), dumpm, "gate M2 compile dump stable")
  same(xi.dump(fm2), blobm, "gate M2 compile XI dump stable")
  local a1000 = mb.make_args(1000)
  local got1000 = m2w(a1000[1], a1000[2])
  same(got1000, 500500, "gate M2 smoke checksum")
  local s1 = m2_snapshot()
  same(s1.compiled, 1, "gate M2 compiled=1")
  same(s1.rejected, 0, "gate M2 rejected=0")
  same(s1.fallbacks, 0, "gate M2 fallbacks=0")
  same(s1.midfallbacks, 0, "gate M2 midfallbacks=0")
  same(s1.deopts, 0, "gate M2 deopts=0")
  same(s1.executed, 1, "gate M2 executed=1")
  verify(type(s1.xi_insns) == "number" and s1.xi_insns > 14,
         "gate M2 xi_insns>14 got=" .. tostring(s1.xi_insns))
  local jst1 = ju.stats()
  same(jst1.aborted, 0, "gate M2 smoke default-JIT aborted zero")
  same(jst1.blacklisted, 0, "gate M2 smoke blacklisted zero")
  same(jst1.penalties, 0, "gate M2 smoke penalties zero")

  local a500k = mb.make_args(500000)
  ju.statsreset()
  local got500k = m2w(a500k[1], a500k[2])
  same(got500k, 249125, "gate M2 timing checksum")
  local jst2 = ju.stats()
  same(jst2.aborted, 0, "gate M2 timing default-JIT aborted zero")
  same(jst2.blacklisted, 0, "gate M2 timing blacklisted zero")
  same(jst2.penalties, 0, "gate M2 timing penalties zero")
  local s2 = m2_snapshot()
  same(s2.compiled, 1, "gate M2 timing compiled stays 1")
  same(s2.rejected, 0, "gate M2 timing rejected stays 0")
  same(s2.fallbacks, 0, "gate M2 timing fallbacks stays 0")
  same(s2.midfallbacks, 0, "gate M2 timing midfallbacks stays 0")
  same(s2.deopts, 0, "gate M2 timing deopts stays 0")
  verify(s2.xi_insns > s1.xi_insns, "gate M2 xi_insns increased for timing call")
  verify(s2.executed >= 2, "gate M2 additional calls executed")
  for _, n in ipairs({ 0, 1, 100 }) do
    local a = mb.make_args(n)
    local got = m2w(a[1], a[2])
    local want = (n == 0 and 0) or (n == 1 and 1) or 5050
    same(got, want, "gate M2 extra checksum n=" .. n)
  end
  local s3 = m2_snapshot()
  same(s3.compiled, 1, "gate M2 extras compiled stays 1")
  same(s3.rejected, 0, "gate M2 extras rejected stays 0")
  same(s3.fallbacks, 0, "gate M2 extras fallbacks stays 0")
  same(s3.midfallbacks, 0, "gate M2 extras midfallbacks stays 0")
  same(s3.deopts, 0, "gate M2 extras deopts stays 0")
  print("M2_GATE\tfallback_coercion\tchecksum=249125\tzero_fallback=ok\t" ..
        "zero_deopt=ok\tno_default_jit_mask=ok")
  print("GATE\tfallback_coercion\tattempts=1\trejections=0\t" ..
        "stats_contract=ok\tchecksum=249125")
end

-- ---------------------------------------------------------------------------
-- 3. Existing accepted workload regressions under M7 active contract
-- ---------------------------------------------------------------------------
do
  local function reg(modname, label, nvals, warm_n, expected_map)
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
    for i = 1, #nvals do
      local n = nvals[i]
      tests[i] = function() return mk(n) end
      jitmod.off(tests[i])
    end
    local warm = function() return mk(warm_n) end
    jitmod.off(warm)
    local res = packret(run_shape(label, nil, warm, tests, {
      fn = mod.fn, oracle = omod.fn, strict = true, allow_clean = false
    }))
    local w = res[1]
    for i = 1, #nvals do
      local n = nvals[i]
      local a = mod.make_args(n)
      local got = w and w(unpack_fn(a, 1, #a)) or nil
      local want = expected_map and expected_map[n] or mod.expected(n)
      same(got, want, label .. " formula n=" .. n)
      same(want, mod.expected(n), label .. " benchmark expected n=" .. n)
    end
  end
  jitmod.off(reg)
  reg("numeric_loop", "reg_numeric_loop", { 0, 1, 10, 100 }, 5)
  reg("table_read_loop", "reg_table_read_loop", { 0, 1, 10, 100 }, 5)
  reg("branch_phi_loop", "reg_branch_phi_loop", { 0, 1, 10, 100 }, 5)
  reg("table_store_loop", "reg_table_store_loop",
      { 0, 1, 2, 100, 1000, 200000 }, 5, {
        [0] = 0, [1] = 7, [2] = 21, [100] = 5050,
        [1000] = 49906, [200000] = 9999864
      })
end

-- ---------------------------------------------------------------------------
-- 4. Accepted numeric-string coercion shapes (all five binary ops, array/hash/
-- bounded table loads, MOV alias, numeric/string mixes, both string operands,
-- parser edge corpus) compared against fresh jit.off original-bytecode oracle.
-- ---------------------------------------------------------------------------
local ACCEPT_SHAPES = {
  add = [[return function(t,n)
    local i=1 local acc=0
    while i<=n do acc=acc+t[i] i=i+1 end
    return acc
  end]],
  sub = [[return function(t,n)
    local i=1 local acc=0
    while i<=n do acc=acc-t[i] i=i+1 end
    return acc
  end]],
  mul = [[return function(t,n)
    local i=1 local acc=1
    while i<=n do acc=acc*t[i] i=i+1 end
    return acc
  end]],
  div = [[return function(t,n)
    local i=1 local acc=1
    while i<=n do acc=acc/t[i] i=i+1 end
    return acc
  end]],
  mod = [[return function(t,n)
    local i=1 local acc=1000
    while i<=n do acc=acc%t[i] i=i+1 end
    return acc
  end]],
  mov = [[return function(t,n)
    local i=1 local acc=0
    while i<=n do
      local v=t[i]
      local u=v
      acc=acc+u
      i=i+1
    end
    return acc
  end]],
  hash = [[return function(t,n)
    local i=1 local acc=0
    while i<=n do acc=acc+t.x i=i+1 end
    return acc
  end]],
  bounded = [[return function(t,n)
    local i=1 local acc=0
    while i<=n do acc=acc+t[1] i=i+1 end
    return acc
  end]],
  both = [[return function(t,n)
    local i=1 local acc=0
    while i<=n do
      local tmp=t.a+t.b
      acc=acc+tmp
      i=i+1
    end
    return acc
  end]]
}

do
  local function run_family(label, src, warm_maker, tests)
    local res = packret(run_shape(label, src, warm_maker, tests, {
      strict = true, allow_clean = false
    }))
    return res[1], res[2], res[3]
  end
  jitmod.off(run_family)

  local function make_maker(kind, n)
    if kind == "str" then
      return function() return mk_table_args(strarr(n), n) end
    elseif kind == "num" then
      local function ntab()
        local t = {}
        for i = 1, n do t[i] = i end
        return t
      end
      jitmod.off(ntab)
      return function() return mk_table_args(ntab(), n) end
    elseif kind == "altmul" then
      local function tab()
        local t = {}
        for i = 1, n do t[i] = (i % 2 == 0) and "1" or "-1" end
        return t
      end
      jitmod.off(tab)
      return function() return mk_table_args(tab(), n) end
    elseif kind == "div" then
      local function tab()
        local t = {}
        for i = 1, n do t[i] = tostring((i % 5) + 2) end
        return t
      end
      jitmod.off(tab)
      return function() return mk_table_args(tab(), n) end
    elseif kind == "mod" then
      local function tab()
        local t = {}
        for i = 1, n do t[i] = tostring((i % 4) + 2) end
        return t
      end
      jitmod.off(tab)
      return function() return mk_table_args(tab(), n) end
    elseif kind == "hash" then
      return function() return mk_table_args({ x = "3" }, n) end
    elseif kind == "bounded" then
      return function() return mk_table_args({ [1] = "5" }, n) end
    elseif kind == "both" then
      return function() return mk_table_args({ a = "2", b = "3" }, n) end
    elseif kind == "mixed" then
      local function tab()
        local t = {}
        for i = 1, n do
          if i % 3 == 0 then t[i] = i
          elseif i % 3 == 1 then t[i] = tostring(i)
          else t[i] = "1" end
        end
        return t
      end
      jitmod.off(tab)
      return function() return mk_table_args(tab(), n) end
    end
  end

  local function fam(label, src, warm_kind, warm_n, tests_spec)
    local warm = make_maker(warm_kind, warm_n)
    jitmod.off(warm)
    local tests = {}
    for i = 1, #tests_spec do
      local mk = make_maker(tests_spec[i][1], tests_spec[i][2])
      jitmod.off(mk)
      tests[i] = mk
    end
    local w, f, oracle = run_family(label, src, warm, tests)
    if w then
      -- direct n=1000 result/table differential for each accepted family
      local wa = make_maker(warm_kind, 1000)()
      local oa = make_maker(warm_kind, 1000)()
      local got = invoke_capture(w, function() return wa end)
      local want = invoke_capture(oracle, function() return oa end)
      verify(got == want, label .. " n=1000 direct differential")
    end
    return w, f, oracle
  end
  jitmod.off(fam)

  fam("accept_add_strings", ACCEPT_SHAPES.add, "str", 5, {
    { "str", 0 }, { "str", 1 }, { "str", 2 }, { "str", 4 },
    { "str", 100 }, { "num", 5 }, { "mixed", 6 }
  })
  fam("accept_sub_strings", ACCEPT_SHAPES.sub, "str", 5, {
    { "str", 0 }, { "str", 1 }, { "str", 2 }, { "str", 4 },
    { "str", 100 }, { "num", 5 }
  })
  fam("accept_mul_strings", ACCEPT_SHAPES.mul, "altmul", 5, {
    { "altmul", 0 }, { "altmul", 1 }, { "altmul", 2 }, { "altmul", 4 },
    { "altmul", 100 }, { "num", 4 }
  })
  fam("accept_div_strings", ACCEPT_SHAPES.div, "div", 5, {
    { "div", 0 }, { "div", 1 }, { "div", 2 }, { "div", 4 },
    { "div", 100 }, { "num", 4 }
  })
  fam("accept_mod_strings", ACCEPT_SHAPES.mod, "mod", 5, {
    { "mod", 0 }, { "mod", 1 }, { "mod", 2 }, { "mod", 4 },
    { "mod", 100 }, { "num", 4 }
  })
  fam("accept_mov_alias_strings", ACCEPT_SHAPES.mov, "str", 5, {
    { "str", 0 }, { "str", 1 }, { "str", 4 }, { "str", 100 }
  })
  fam("accept_hash_key_strings", ACCEPT_SHAPES.hash, "hash", 5, {
    { "hash", 0 }, { "hash", 1 }, { "hash", 4 }, { "hash", 100 }
  })
  fam("accept_bounded_key_strings", ACCEPT_SHAPES.bounded, "bounded", 5, {
    { "bounded", 0 }, { "bounded", 1 }, { "bounded", 4 },
    { "bounded", 100 }
  })
  fam("accept_both_string_operands", ACCEPT_SHAPES.both, "both", 5, {
    { "both", 0 }, { "both", 1 }, { "both", 4 }, { "both", 100 }
  })

  -- Numeric-string parser edge corpus against official original bytecode.
  local edge_values = {
    "1", "-2", "+3", " 42 ", "0042", "1e3", "1.5e-2", "0x10",
    "-0", "+0", "-0.0", "1.", ".5", "1e309", "9007199254740993",
    "123456789012345678901234567890", "", " ", "12x", "nan", "inf"
  }
  local edge_warm = make_maker("str", 5)
  jitmod.off(edge_warm)
  local edge_tests = {}
  for i = 1, #edge_values do
    local val = edge_values[i]
    local function mkedge()
      return mk_table_args({ [1] = val }, 1)
    end
    jitmod.off(mkedge)
    edge_tests[i] = mkedge
  end
  run_shape("accept_parser_edges", ACCEPT_SHAPES.add, edge_warm, edge_tests, {
    strict = true, allow_clean = false
  })
  -- Division/MOD parser edge values (zero/negative/fractional/overflow).
  local d_edge_warm = make_maker("div", 5)
  jitmod.off(d_edge_warm)
  local d_vals = { "2", "-2", "+2", "0", "-0", "0.5", "1e-300",
                   "1e309", "bad", " 3 " }
  local d_tests = {}
  for i = 1, #d_vals do
    local val = d_vals[i]
    local function mkd()
      return mk_table_args({ [1] = val }, 1)
    end
    jitmod.off(mkd)
    d_tests[i] = mkd
  end
  run_shape("accept_div_parser_edges", ACCEPT_SHAPES.div, d_edge_warm,
    d_tests, { strict = true, allow_clean = false })
  local m_edge_warm = make_maker("mod", 5)
  jitmod.off(m_edge_warm)
  local m_vals = { "7", "-7", "0", "-0", "2.5", "1e309", "bad", " 5 " }
  local m_tests = {}
  for i = 1, #m_vals do
    local val = m_vals[i]
    local function mkm()
      return mk_table_args({ [1] = val }, 1)
    end
    jitmod.off(mkm)
    m_tests[i] = mkm
  end
  run_shape("accept_mod_parser_edges", ACCEPT_SHAPES.mod, m_edge_warm,
    m_tests, { strict = true, allow_clean = false })
end

-- ---------------------------------------------------------------------------
-- 4b. M2 positive numeric-string coercion all five ops (zero fallback/deopt)
-- and M2 nonnumeric/metamethod/error fallback retained, no custom dispatch.
-- ---------------------------------------------------------------------------
do
  local function m2_positive(label, src, kind, n)
    local f = load_fresh(src)
    local oracle = load_fresh(src); jitmod.off(oracle)
    local bc0, dump0 = bc_list(f), dump_bytes(f)
    local blob0 = assert(xi.dump(f))
    xi.statsreset()
    local w = assert(xi.compile(f))
    local s0 = m2_snapshot()
    same(s0.compiled, 1, label .. " M2 compiled=1")
    same(s0.rejected, 0, label .. " M2 rejected=0")
    same(s0.executed, 0, label .. " M2 compile executed=0")
    verify(bc_same(bc_list(f), bc0), label .. " M2 bytecode stable")
    same(dump_bytes(f), dump0, label .. " M2 dump stable")
    same(xi.dump(f), blob0, label .. " M2 XI dump stable")
    local function mk()
      local t = {}
      if kind == "str" then
        for i = 1, n do t[i] = tostring(i) end
      elseif kind == "div" then
        for i = 1, n do t[i] = tostring((i % 4) + 2) end
      elseif kind == "mod" then
        for i = 1, n do t[i] = tostring((i % 4) + 2) end
      elseif kind == "alt" then
        for i = 1, n do t[i] = (i % 2 == 0) and "1" or "-1" end
      end
      return arglist(t, n)
    end
    jitmod.off(mk)
    local ar = mk()
    local got = invoke_capture(w, function() return ar end)
    local ao = mk()
    local want = invoke_capture(oracle, function() return ao end)
    verify(got == want, label .. " M2 differential got=" .. got ..
                        " want=" .. want)
    local s1 = m2_snapshot()
    same(s1.compiled, 1, label .. " M2 post compiled=1")
    same(s1.rejected, 0, label .. " M2 post rejected=0")
    same(s1.fallbacks, 0, label .. " M2 post fallbacks=0")
    same(s1.midfallbacks, 0, label .. " M2 post midfallbacks=0")
    same(s1.deopts, 0, label .. " M2 post deopts=0")
    same(s1.executed, 1, label .. " M2 post executed=1")
    verify(type(s1.xi_insns) == "number" and s1.xi_insns > 0,
           label .. " M2 xi_insns reported")
    print("M2_OP\t" .. label .. "\tfallbacks=0\tdeopts=0\texecuted=1")
  end
  jitmod.off(m2_positive)
  m2_positive("add", ACCEPT_SHAPES.add, "str", 5)
  m2_positive("sub", ACCEPT_SHAPES.sub, "str", 5)
  m2_positive("mul", ACCEPT_SHAPES.mul, "alt", 5)
  m2_positive("div", ACCEPT_SHAPES.div, "div", 5)
  m2_positive("mod", ACCEPT_SHAPES.mod, "mod", 5)

  -- M2 nonnumeric/unsupported values fall back to original bytecode exactly.
  local f = load_fresh(ACCEPT_SHAPES.add)
  local oracle = load_fresh(ACCEPT_SHAPES.add); jitmod.off(oracle)
  xi.statsreset()
  local m2w = assert(xi.compile(f))
  local s0 = m2_snapshot()
  local bad_specs = {
    { [1] = "bad" },
    { [1] = true },
    { [1] = {} },
    {}
  }
  local prev_fb = s0.fallbacks
  local prev_mid = s0.midfallbacks
  local prev_deopt = s0.deopts
  for i = 1, #bad_specs do
    local spec = bad_specs[i]
    local function mkbad()
      local t = {}
      for k, v in pairs(spec) do t[k] = v end
      return arglist(t, 1)
    end
    jitmod.off(mkbad)
    local got = invoke_capture(m2w, mkbad)
    local want = invoke_capture(oracle, mkbad)
    verify(got == want, "M2 nonnumeric fallback[" .. i .. "] got=" .. got ..
                        " want=" .. want)
    local s = m2_snapshot()
    verify(s.fallbacks > prev_fb,
           "M2 nonnumeric fallback count increments[" .. i .. "]")
    prev_fb = s.fallbacks
  end
  local sf = m2_snapshot()
  same(sf.compiled, 1, "M2 nonnumeric compilation stays accepted")
  same(sf.rejected, 0, "M2 nonnumeric rejected=0")
  same(sf.midfallbacks - prev_mid, #bad_specs,
       "M2 nonnumeric midfallbacks tracked per fallback")
  same(sf.deopts - prev_deopt, #bad_specs,
       "M2 nonnumeric deopts tracked per fallback")

  -- String metatable __add fallback: original bytecode dispatches once.
  local oldstrmt = debug.getmetatable("")
  local nmt = {}
  for k, v in pairs(oldstrmt or {}) do nmt[k] = v end
  local str_calls = 0
  local function str_add(a, b)
    str_calls = str_calls + 1
    return 100
  end
  jitmod.off(str_add)
  nmt.__add = str_add
  debug.setmetatable("", nmt)
  local fb_before = m2_snapshot().fallbacks
  local wargs = arglist({ [1] = "bad" }, 1)
  local okw, rw = pcall(m2w, wargs[1], wargs[2])
  local wcalls = str_calls
  str_calls = 0
  local oargs = arglist({ [1] = "bad" }, 1)
  local oko, ro = pcall(oracle, oargs[1], oargs[2])
  local ocalls = str_calls
  debug.setmetatable("", oldstrmt)
  verify(okw == oko and rw == ro, "M2 string metatable __add exact")
  same(wcalls, 1, "M2 string __add wrapper once")
  same(ocalls, 1, "M2 string __add oracle once")
  verify(m2_snapshot().fallbacks > fb_before,
         "M2 string __add fallback retained")

  -- Table-valued load __add metamethod fallback exact, no custom dispatch.
  local t_calls = 0
  local function tab_add(a, b)
    t_calls = t_calls + 1
    return 77
  end
  jitmod.off(tab_add)
  local mt_obj = setmetatable({}, { __add = tab_add })
  local tb_before = m2_snapshot().fallbacks
  local got_obj = invoke_capture(m2w, function()
    return arglist({ [1] = mt_obj }, 1)
  end)
  local want_obj = invoke_capture(oracle, function()
    return arglist({ [1] = mt_obj }, 1)
  end)
  verify(got_obj == want_obj, "M2 table __add exact")
  verify(t_calls == 2, "M2 table __add both wrapper/oracle once (2)")
  verify(m2_snapshot().fallbacks > tb_before,
         "M2 table __add fallback retained")
end

-- ---------------------------------------------------------------------------
-- 5. Store-then-string-load arithmetic: strict trace, guard exit after
-- completed store, exact table contents/no duplicated store, post-effect
-- snapshot PC > store PC, string metatable exit, repeated exits, M2 param-
-- store transient entry fallback.
-- ---------------------------------------------------------------------------
local STORE_STR_SRC = [[return function(out, vals, n)
  local i = 1
  local acc = 0
  while i <= n do
    out[i] = i * 7
    acc = acc + vals[i]
    i = i + 1
  end
  return acc
end]]

do
  local function preout()
    local t = {}
    for i = 1, 8 do t[i] = 0 end
    return t
  end
  jitmod.off(preout)
  local function vals_ok(n)
    local t = {}
    for i = 1, n do t[i] = tostring(i) end
    return t
  end
  jitmod.off(vals_ok)
  local function store_args(n)
    return arglist(preout(), vals_ok(math.max(n, 4)), n)
  end
  jitmod.off(store_args)
  local function store_bad(idx)
    local v = vals_ok(math.max(idx, 4))
    v[idx] = "bad"
    return arglist(preout(), v, math.max(idx, 4))
  end
  jitmod.off(store_bad)

  local warm = function() return store_args(4) end
  jitmod.off(warm)
  local tests = {
    function() return store_args(0) end,
    function() return store_args(1) end,
    function() return store_args(4) end,
    function() return store_bad(3) end,
    function() return store_bad(1) end,
    function() return arglist(preout(), { [1] = "1", [2] = nil }, 2) end,
    function() return arglist(preout(), { [1] = "1", [2] = true }, 2) end,
    function() return arglist(preout(), { [1] = "1", [2] = {} }, 2) end
  }
  for i = 1, #tests do jitmod.off(tests[i]) end
  local res = packret(run_shape("store_then_string_arith", STORE_STR_SRC,
    warm, tests, { strict = true, allow_clean = false,
                   inspect_args = true }))
  local w, f, oracle = res[1], res[2], res[3]
  local js1 = jit_snapshot()
  local c1 = ju.stats().compiled
  local trace = res[5]
  verify_modes("store-string root trace built", { trace > 0 }, { trace == 0 })

  -- Repeated nonnumeric guard exits after completed stores: exact table state
  -- once, error exact vs oracle, no new build/abort/side trace.
  local function run_bad(wfn, idx, n)
    local v = vals_ok(n); v[idx] = "bad"
    local out = preout()
    local ok, res = pcall(wfn, out, v, n)
    return ok, res, out
  end
  jitmod.off(run_bad)
  local rep_ok = true
  for i = 1, 200 do
    local okw, rw, outw = run_bad(w, 3, 4)
    local oko, ro, outo = run_bad(oracle, 3, 4)
    if okw ~= oko or repr(rw) ~= repr(ro) or
       dump_table(outw) ~= dump_table(outo) or
       outw[1] ~= 7 or outw[2] ~= 14 or outw[3] ~= 21 or outw[4] ~= 0 then
      rep_ok = false
      break
    end
  end
  verify(rep_ok, "store-string repeated guard exits exact table once/no replay")
  local js2 = jit_snapshot()
  same(js2.trace_built, js1.trace_built,
       "store-string guard exits no new XI build")
  same(js2.trace_aborts, js1.trace_aborts,
       "store-string guard exits no XI abort")
  same(ju.stats().compiled, c1, "store-string guard exits no side trace")
  same(ju.funcinfo(f).trace, trace, "store-string root trace stays attached")

  -- String metatable __add guard exit after completed store: exact table and
  -- result, one metamethod dispatch, numeric loop continues exactly.
  local oldstrmt = debug.getmetatable("")
  local nmt = {}
  for k, v in pairs(oldstrmt or {}) do nmt[k] = v end
  local calls = 0
  local function str_add(a, b) calls = calls + 1; return 100 end
  jitmod.off(str_add)
  nmt.__add = str_add
  debug.setmetatable("", nmt)
  local outw, valsw = preout(), vals_ok(4); valsw[3] = "bad"
  calls = 0
  local okw, rw = pcall(w, outw, valsw, 4)
  local wcalls = calls
  calls = 0
  local outo, valso = preout(), vals_ok(4); valso[3] = "bad"
  local oko, ro = pcall(oracle, outo, valso, 4)
  local ocalls = calls
  debug.setmetatable("", oldstrmt)
  verify(okw == oko and rw == ro,
         "store-string string __add guard exit result exact")
  same(wcalls, 1, "store-string string __add wrapper once")
  same(ocalls, 1, "store-string string __add oracle once")
  same(dump_table(outw), dump_table(outo),
       "store-string string __add table contents exact")
  same(outw[1], 7, "store-string string __add out[1] once")
  same(outw[2], 14, "store-string string __add out[2] once")
  same(outw[3], 21, "store-string string __add out[3] once")
  same(outw[4], 28, "store-string string __add out[4] once")

  -- M2 wrapper on combined param-store+string shape: pre-effect entry
  -- fallback per call, exact table once, no replay, no M2 execution.
  local mf = load_fresh(STORE_STR_SRC)
  local bcm, dumpm = bc_list(mf), dump_bytes(mf)
  local blobm = assert(xi.dump(mf))
  xi.statsreset()
  local m2w = assert(xi.compile(mf))
  verify(bc_same(bc_list(mf), bcm), "store-string M2 compile bytecode stable")
  same(dump_bytes(mf), dumpm, "store-string M2 compile dump stable")
  same(xi.dump(mf), blobm, "store-string M2 compile XI dump stable")
  local ms0 = m2_snapshot()
  local om1, vm1 = preout(), vals_ok(4)
  local r1 = m2w(om1, vm1, 4)
  same(r1, 10, "store-string M2 first result exact")
  local om2, vm2 = preout(), vals_ok(4)
  local r2 = m2w(om2, vm2, 4)
  same(r2, 10, "store-string M2 second result exact")
  local ms1 = m2_snapshot()
  same(ms1.fallbacks, ms0.fallbacks + 2,
       "store-string M2 entry fallback per call")
  same(ms1.executed, ms0.executed, "store-string M2 never executes M2 IR")
  same(ms1.midfallbacks, ms0.midfallbacks, "store-string M2 no midfallback")
  same(ms1.deopts, ms0.deopts, "store-string M2 no deopt")
  local or1, vr1 = preout(), vals_ok(4)
  local ro1 = oracle(or1, vr1, 4)
  same(r1, ro1, "store-string M2 result matches oracle")
  same(dump_table(om1), dump_table(or1), "store-string M2 table once exact")
  same(om1[1], 7, "store-string M2 out[1] once")
  same(om1[4], 28, "store-string M2 out[4] once")
  print("STORE_STRING_GUARD\tno_replay=ok\tpost_store_snapshot=ok\t" ..
        "m2_entry_fallback=ok")
end

-- ---------------------------------------------------------------------------
-- 6. Transient M6 param-store contract preserved under M7 active source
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
  local function pargs(v)
    return arglist({ x = v }, 3)
  end
  jitmod.off(pargs)
  local f = load_fresh(PS)
  local blob0 = assert(xi.dump(f))
  xi.statsreset()
  local m2w = assert(xi.compile(f))
  local ms0 = m2_snapshot()
  local t1 = { x = 0 }
  local r1 = m2w(t1, 3)
  same(r1, 6, "transient M7 param-store result exact")
  same(t1.x, 3, "transient M7 param-store table once")
  local ms1 = m2_snapshot()
  same(ms1.fallbacks, ms0.fallbacks + 1,
       "transient M7 param-store entry fallback once")
  same(ms1.executed, ms0.executed, "transient M7 param-store no M2 exec")
  same(ms1.midfallbacks, ms0.midfallbacks,
       "transient M7 param-store no midfallback")
  same(xi.dump(f), blob0, "transient M7 param-store blob flags-zero stable")
  local g = load_fresh(PS)
  verify(xi.preload(g, blob0) == true, "transient M7 param-store preload")
  local gm2 = assert(xi.compile(g))
  local gt = { x = 0 }
  same(gm2(gt, 2), 3, "transient M7 preload M2 result exact")
  same(gt.x, 2, "transient M7 preload table once")
  print("TRANSIENT\tXI_F_M6_PARAM_STORE\tm2_entry_fallback=ok\t" ..
        "replay=none\tpreload_recompute=ok")
end

-- ---------------------------------------------------------------------------
-- 7. GC / weak tables / parser OOM allocation-free behavior
-- ---------------------------------------------------------------------------
do
  local f = load_fresh(ACCEPT_SHAPES.add)
  local oracle = load_fresh(ACCEPT_SHAPES.add); jitmod.off(oracle)
  local w = assert(xi.jit.compile(f))
  local warm = mk_str_args(5)
  reset_hotcounts()
  local function trig()
    local a = mk_str_args(5)
    pcall(w, unpack_fn(a, 1, a.n))
  end
  jitmod.off(trig)
  if jit_on then
    local ntrig = 0
    while ntrig < 3840 and ju.funcinfo(f).trace == 0 do
      trig(); ntrig = ntrig + 1
    end
  end
  local trace = ju.funcinfo(f).trace
  verify_modes("GC coercion root trace built", { trace > 0 }, { trace == 0 })
  local steps_ok = true
  local results_equal = true
  for step = 1, 24 do
    collectgarbage("step")
    local wa = mk_str_args(6)
    local oa = mk_str_args(6)
    local got = invoke_capture(w, function() return wa end)
    local want = invoke_capture(oracle, function() return oa end)
    if got ~= want then results_equal = false end
    if type(wa[1]) ~= "table" or wa[1][3] ~= "3" then steps_ok = false end
    if step % 4 == 0 then collectgarbage("collect") end
  end
  verify(steps_ok, "GC coercion arguments/source strings survive")
  verify(results_equal, "GC coercion results exact across collections")

  local weakv = setmetatable({}, { __mode = "v" })
  local weakk = setmetatable({}, { __mode = "k" })
  local keep = {}
  do
    local s = "weak-value-" .. tostring(42)
    local obj = {}
    local k = {}
    keep[1] = s
    keep[2] = obj
    weakv[1] = obj
    weakk[k] = "weak-key-value"
  end
  collectgarbage("collect")
  verify(weakv[1] ~= nil and keep[2] ~= nil,
         "GC weak table value survives while rooted")
  verify(keep[1] == "weak-value-42",
         "GC rooted string value survives collection")
  local nweak = 0
  for _ in pairs(weakk) do nweak = nweak + 1 end
  verify(nweak == 0, "GC weak key cleared when unrooted")
  keep = nil
  collectgarbage("collect")
  verify(weakv[1] == nil, "GC weak table value cleared when unrooted")

  -- Parser arithmetic on numeric strings allocates no memory.
  if type(collectgarbage) == "function" then
    local okapi = pcall(collectgarbage, "setallocatorlimit", 0)
    if okapi then
      local a = mk_str_args(4)
      collectgarbage("collect")
      local m0 = collectgarbage("meminfo")
      local cur = collectgarbage("allocated")
      collectgarbage("setallocatorlimit", cur + 4096)
      local okw, got = pcall(w, unpack_fn(a, 1, a.n))
      collectgarbage("setallocatorlimit", 0)
      local m1 = collectgarbage("meminfo")
      verify(okw and got == 10, "OOM parser numeric string call exact")
      same(m1.limit_hits, m0.limit_hits,
           "OOM parser numeric-string conversion allocates nothing")
    else
      verify(true, "OOM parser API unavailable (skip recorded)")
      verify(true, "OOM parser limit hit unavailable (skip recorded)")
    end
  else
    verify(true, "OOM parser collectgarbage unavailable (skip recorded)")
    verify(true, "OOM parser limit hit unavailable (skip recorded)")
  end
end

-- ---------------------------------------------------------------------------
-- 8. Lifecycle: preload/dump, flush/rebuild, jit.off/on, debug line hook,
-- guard-exit errors and repeated progress.
-- ---------------------------------------------------------------------------
do
  local f = load_fresh(FALLBACK_SRC)
  local blob = assert(xi.dump(f))
  local dump0 = dump_bytes(f)
  local g = load_fresh(FALLBACK_SRC)
  verify(xi.preload(g, blob) == true, "lifecycle preload accepted")
  same(xi.dump(g), blob, "lifecycle preload dump canonical")
  local w = assert(xi.jit.compile(g))
  reset_hotcounts()
  local function trig()
    local a = mk_str_args(5)
    pcall(w, unpack_fn(a, 1, a.n))
  end
  jitmod.off(trig)
  if jit_on then
    local ntrig = 0
    while ntrig < 3840 and ju.funcinfo(g).trace == 0 do
      trig(); ntrig = ntrig + 1
    end
  end
  verify_modes("lifecycle trace built", { ju.funcinfo(g).trace > 0 },
               { ju.funcinfo(g).trace == 0 })
  local a1000 = mk_str_args(1000)
  same(w(unpack_fn(a1000, 1, a1000.n)), 500500,
       "lifecycle trace checksum n=1000")
  same(dump_bytes(g), dump0, "lifecycle dump stable after trace")
  jitmod.flush(g)
  verify(ju.funcinfo(g).trace == 0, "lifecycle flush clears trace")
  local a100 = mk_str_args(100)
  same(w(unpack_fn(a100, 1, a100.n)), 5050,
       "lifecycle post-flush result exact")
  jitmod.off(g)
  local a1 = mk_str_args(10)
  same(w(unpack_fn(a1, 1, a1.n)), 55, "lifecycle jit.off result exact")
  jitmod.on(g)
  jitmod.flush(g)
  same(xi.dump(g), blob, "lifecycle XI dump stable after lifecycle")

  -- Guard-exit line hook resumes exact arithmetic PC once and errors exact.
  local hf = load_fresh(FALLBACK_SRC)
  local hw = assert(xi.jit.compile(hf))
  reset_hotcounts()
  local function htrig()
    local a = mk_str_args(4)
    pcall(hw, unpack_fn(a, 1, a.n))
  end
  jitmod.off(htrig)
  if jit_on then
    local hi = 0
    while hi < 3840 and ju.funcinfo(hf).trace == 0 do
      htrig(); hi = hi + 1
    end
  end
  verify_modes("lifecycle hook trace built", { ju.funcinfo(hf).trace > 0 },
               { ju.funcinfo(hf).trace == 0 })
  local ho = load_fresh(FALLBACK_SRC); jitmod.off(ho)
  local hb = jit_snapshot()
  local lines = 0
  local function hookfn() lines = lines + 1 end
  jitmod.off(hookfn)
  local ht = { [1] = "1", [2] = "2", [3] = "bad" }
  debug.sethook(hookfn, "l")
  local okh, rh = pcall(hw, ht, 3)
  debug.sethook()
  local ht2 = { [1] = "1", [2] = "2", [3] = "bad" }
  local oko, ro = pcall(ho, ht2, 3)
  verify(okh == oko and repr(rh) == repr(ro),
         "lifecycle hook guard exit error exact")
  verify(lines > 0, "lifecycle line hook fires after guard exit")
  local ha = jit_snapshot()
  same(ha.trace_built, hb.trace_built,
       "lifecycle hook guard exit no new build")
  same(ha.trace_aborts, hb.trace_aborts,
       "lifecycle hook guard exit no new abort")
  jitmod.flush()
  verify(true, "lifecycle global flush completed")
end

-- ---------------------------------------------------------------------------
-- 9. String-scope non-accepted shapes: static reject exact M7 message or
-- clean pre-effect trace abort/no accepted trace + exact differential.
-- ---------------------------------------------------------------------------
do
  local function run_scope(label, src, want_err, maker, inspect_args)
    local f = load_fresh(src)
    local oracle = load_fresh(src); jitmod.off(oracle)
    local bc0, dump0 = bc_list(f), dump_bytes(f)
    local okdump0, blob0_or_err = pcall(xi.dump, f)
    local can_xidump = okdump0 and type(blob0_or_err) == "string"
    local blob0 = can_xidump and blob0_or_err or nil
    local function xidump_stable()
      local ok, d = pcall(xi.dump, f)
      if can_xidump then return ok and d == blob0 end
      if okdump0 then return ok and type(d) ~= "string" end
      return not ok
    end
    local function bc_after_ok(before, after)
      if bc_same(before, after) then return true end
      if not jit_on or #before ~= #after then return false end
      local diffs = 0
      for i = 1, #before do
        if before[i] ~= after[i] then
          diffs = diffs + 1
          local bop, aop = bc_op(before[i]), bc_op(after[i])
          if not ((bop == 85 or bop == 86) and aop == 87) then
            return false
          end
        end
      end
      return diffs > 0
    end
    local m2_0 = m2_snapshot()
    local j0 = jit_snapshot()
    local w, err = xi.jit.compile(f)
    local j1 = jit_snapshot()
    local rejected = w == nil
    verify(rejected or type(w) == "function",
           "scope " .. label .. " compile outcome")
    local STATIC_OPERAND_ERR = "XI verify failed: bad arithmetic operand type"
    local err_ok
    if rejected then
      err_ok = (err == want_err or err == STATIC_OPERAND_ERR) and
               not has_stale_message(err)
    else
      err_ok = err == nil
    end
    verify(err_ok, "scope " .. label .. " reject exact " .. tostring(want_err) ..
                    " or accepted: " .. tostring(err))
    verify(j1.compile_attempts == j0.compile_attempts + 1,
           "scope " .. label .. " attempts +1")
    verify(j1.compile_rejections == j0.compile_rejections + (rejected and 1 or 0),
           "scope " .. label .. " rejection count truthful")
    verify(j1.trace_built == j0.trace_built and
           j1.trace_aborts == j0.trace_aborts,
           "scope " .. label .. " compile no trace/abort")
    local m2ok, m2why = m2_same(m2_snapshot(), m2_0)
    verify(m2ok, "scope " .. label .. " compile M2 isolated" ..
                  (m2why and (" (" .. m2why .. ")") or ""))
    verify(bc_same(bc_list(f), bc0), "scope " .. label .. " bytecode stable")
    verify(dump_bytes(f) == dump0, "scope " .. label .. " dump stable")
    verify(xidump_stable(), "scope " .. label .. " XI dump stable")
    local runner = w or f
    local c0 = ju.stats().compiled
    for _ = 1, 160 do
      local a = maker()
      pcall(runner, unpack_fn(a, 1, a.n))
    end
    local js = jit_snapshot()
    local c1 = ju.stats().compiled
    local trace_m = ju.funcinfo(f).trace
    local trace_safe
    if rejected then
      trace_safe = js.trace_built == j1.trace_built and
                   (not jit_on or js.trace_aborts == j1.trace_aborts)
    else
      trace_safe = js.trace_built == j1.trace_built and
                   (not jit_on or js.trace_aborts >= j1.trace_aborts) and
                   (not jit_on or trace_m == 0)
    end
    verify(trace_safe, "scope " .. label .. " no accepted trace")
    verify(c1 == c0 or rejected, "scope " .. label .. " no compiled wrapper trace")
    local m2ok2, m2why2 = m2_same(m2_snapshot(), m2_0)
    verify(m2ok2, "scope " .. label .. " hot calls M2 isolated" ..
                   (m2why2 and (" (" .. m2why2 .. ")") or ""))
    verify(bc_after_ok(bc0, bc_list(f)),
           "scope " .. label .. " bytecode stable after")
    verify(dump_bytes(f) == dump0, "scope " .. label .. " dump stable after")
    local got = invoke_capture(runner, maker, inspect_args)
    local want = invoke_capture(oracle, maker, inspect_args)
    verify(got == want, "scope " .. label .. " differential got=" .. got ..
                        " want=" .. want)
    print("SCOPE\t" .. label .. "\tresult=" .. tostring(rejected and "reject" or
          "clean_abort"))
  end
  jitmod.off(run_scope)

  local function one(n) return function() return arglist(n) end end
  local function tbl_args(tbl, n) return function() return arglist(tbl, n) end end
  local function fresh_str_args(n)
    local t = {}
    for i = 1, n do t[i] = (i == 1) and "1" or tostring(i) end
    return arglist(t, n)
  end
  jitmod.off(fresh_str_args)

  run_scope("string_const_arith",
    [[return function(n)
      local i=1 local acc=0
      while i<=n do acc=acc+"3" i=i+1 end
      return acc
    end]], M7_ERR, one(3))
  run_scope("string_local_arith",
    [[return function(n)
      local s="3" local i=1 local acc=0
      while i<=n do acc=acc+s i=i+1 end
      return acc
    end]], M7_ERR, one(3))
  run_scope("string_upvalue_arith",
    [[local u="3" return function(n)
      local i=1 local acc=0
      while i<=n do acc=acc+u i=i+1 end
      return acc
    end]], M7_ERR, one(3))
  run_scope("string_param_arith",
    [[return function(s,t,n)
      local i=1 local acc=0
      while i<=n do acc=acc+s+t[i] i=i+1 end
      return acc
    end]], M7_ERR, function()
      return arglist("10", { [1] = "1", [2] = "2", [3] = "3" }, 3)
    end)
  run_scope("string_store_value_table",
    [[return function(u,t,n)
      local i=1 local acc=0
      while i<=n do u[i]=t[i] acc=acc+i i=i+1 end
      return acc,u
    end]], M7_ERR, function()
      return arglist({}, { [1] = "a", [2] = "b", [3] = "c" }, 3)
    end, true)
  run_scope("string_return_table",
    [[return function(t,n)
      local i=1 local acc=0
      while i<=n do acc=acc+i i=i+1 end
      return acc,t[1]
    end]], M7_ERR, function()
      return arglist({ [1] = "s" }, 2)
    end)
  run_scope("string_comparison_table",
    [[return function(t,n)
      local i=1 local r=0
      while i<=n do if t[i]=="1" then r=r+1 end i=i+1 end
      return r
    end]], M7_ERR, function()
      return arglist({ [1] = "1", [2] = "2", [3] = "1" }, 3)
    end)
  run_scope("string_branch_table",
    [[return function(t,n)
      local i=1 local r=0
      while i<=n do if t[i] then r=r+1 end i=i+1 end
      return r
    end]], M7_ERR, function()
      return arglist({ [1] = "x", [2] = false, [3] = "y" }, 3)
    end)
  run_scope("string_key_table",
    [=[return function(u,t,n)
      local i=1 local acc=0
      while i<=n do u[t[i]]=i acc=acc+i i=i+1 end
      return acc,u
    end]=], M7_ERR, function()
      return arglist({}, { [1] = "a", [2] = "b" }, 2)
    end, true)
  run_scope("string_unm_table",
    [[return function(t,n)
      local i=1 local r=0
      while i<=n do r=-t[i] i=i+1 end
      return r
    end]], M7_ERR, function()
      return arglist({ [1] = "2", [2] = "3" }, 2)
    end)
  run_scope("string_phi_table",
    [[return function(t,n)
      local i=1 local s=t[1] local acc=0
      while i<=n do acc=acc+i s=t[i] i=i+1 end
      return acc,s
    end]], M7_ERR, function()
      return arglist({ [1] = "a", [2] = "b", [3] = "c" }, 3)
    end)

  -- M2 param-string arithmetic must not gain new M7 coercion: wrapper falls
  -- back to original bytecode exact, fallback count increments, no M2 exec.
  local psrc = [[return function(s,t,n)
    local i=1 local acc=0
    while i<=n do acc=acc+s+t[i] i=i+1 end
    return acc
  end]]
  local pf = load_fresh(psrc)
  local po = load_fresh(psrc); jitmod.off(po)
  xi.statsreset()
  local pm2 = assert(xi.compile(pf))
  local ps0 = m2_snapshot()
  local pa = arglist("10", { [1] = "1", [2] = "2" }, 2)
  local pgot = pm2(unpack_fn(pa, 1, pa.n))
  local poa = arglist("10", { [1] = "1", [2] = "2" }, 2)
  local pwant = po(unpack_fn(poa, 1, poa.n))
  same(pgot, pwant, "M2 string param no new coercion result exact")
  local ps1 = m2_snapshot()
  verify(ps1.fallbacks > ps0.fallbacks,
         "M2 string param falls back to original bytecode")
  same(ps1.executed, ps0.executed,
       "M2 string param not newly executed as M2 coercion")
  print("SCOPE_M2_PARAM\tstring_param_arith\tno_new_coercion=ok")
end

-- ---------------------------------------------------------------------------
-- 10. Rejected shape matrix: exact active M7/lowerer messages, attempts/
-- rejections, no trace/abort, no M2 delta, bytecode/dump/XI-blob stable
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
    same(err, want, "reject " .. label .. " exact message")
    verify(not has_stale_message(err),
           "reject " .. label .. " no stale M3-M6 message")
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
    same(dump_bytes(f), dump0, "reject " .. label .. " dump stable")
    verify((not can_xidump) or xi.dump(f) == blob0,
           "reject " .. label .. " XI dump stable or unsupported")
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
    local i=1 while i<=n do u=i i=i+1 end return u end]], UNSUPPORTED)
  reject_src("global_store", [[return function(n)
    local i=1 while i<=n do some_global=i i=i+1 end return i end]],
    UNSUPPORTED)
  reject_src("for_loop", [[return function(n)
    local s=0 for i=1,n do s=s+i end return s end]], UNSUPPORTED)
  reject_src("global_read", [[return function(n)
    local i=1 local s=0 while i<=n do s=s+_G i=i+1 end return s end]],
    UNSUPPORTED)
  reject_src("string_concat", [[return function(n)
    local i=1 local s=""
    while i<=n do s=s.."x" i=i+1 end return s end]], UNSUPPORTED)
  reject_src("length", [[return function(t,n)
    local i=1 local r=0 while i<=n do r=r+#t i=i+1 end return r end]],
    UNSUPPORTED)
  reject_src("tsetm_table_constructor", [[local function g() return 1,2 end
    return function(n) local i=1 local s=0
    while i<=n do local t={g()} s=s+t[1] i=i+1 end return s end]],
    UNSUPPORTED)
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
  reject_fn("mixed_workload", mixed.fn, UNSUPPORTED)
  local callmod = assert(loadfile("v3/bench/call_helper_loop.lua"))()
  do
    -- M8 lift: call_helper_loop moved from historical M7 reject to the
    -- accepted M8 pure-helper gate; preserve bytecode/dump/stats checks.
    local label = "call_helper_loop"
    local bc0, dump0 = bc_list(callmod.fn), dump_bytes(callmod.fn)
    local blob0 = xi.dump(callmod.fn)
    local js0 = jit_snapshot()
    local w, err = xi.jit.compile(callmod.fn)
    local js1 = jit_snapshot()
    verify(w ~= nil, "accept " .. label .. " wrapper")
    verify(err == nil, "accept " .. label .. " no error")
    verify(js1.compile_attempts == js0.compile_attempts + 1,
           "accept " .. label .. " compile attempts")
    verify(js1.compile_rejections == js0.compile_rejections,
           "accept " .. label .. " compile rejections unchanged")
    verify(js1.trace_built == js0.trace_built,
           "accept " .. label .. " compile builds no trace")
    verify(js1.trace_aborts == js0.trace_aborts,
           "accept " .. label .. " compile aborts unchanged")
    verify(xi.dump(callmod.fn) == blob0,
           "accept " .. label .. " blob stable")
    verify(bc_same(bc_list(callmod.fn), bc0),
           "accept " .. label .. " bytecode stable")
    verify(dump_bytes(callmod.fn) == dump0,
           "accept " .. label .. " dump stable")
    verify(not has_stale_message(err or ""),
           "accept " .. label .. " no stale message")
    print("ACCEPT\t" .. label .. "\tM8_PURE_HELPER")
  end
  local allocmod = assert(loadfile("v3/bench/table_alloc_loop.lua"))()
  do
    -- M9 lift: table_alloc_loop moved from historical M7 reject to the
    -- accepted M9 body-local TNEW fixed-array raw-access gate; preserve
    -- bytecode/dump/stats checks (full differential coverage is in
    -- verifier-owned xi_ssa_m9_diff.lua and candidate xi_ssa_m9.lua).
    local label = "table_alloc_loop"
    local bc0, dump0 = bc_list(allocmod.fn), dump_bytes(allocmod.fn)
    local blob0 = xi.dump(allocmod.fn)
    local js0 = jit_snapshot()
    local w, err = xi.jit.compile(allocmod.fn)
    local js1 = jit_snapshot()
    verify(w ~= nil, "accept " .. label .. " wrapper")
    verify(err == nil, "accept " .. label .. " no error")
    verify(js1.compile_attempts == js0.compile_attempts + 1,
           "accept " .. label .. " compile attempts")
    verify(js1.compile_rejections == js0.compile_rejections,
           "accept " .. label .. " compile rejections unchanged")
    verify(js1.trace_built == js0.trace_built,
           "accept " .. label .. " compile builds no trace")
    verify(js1.trace_aborts == js0.trace_aborts,
           "accept " .. label .. " compile aborts unchanged")
    verify(xi.dump(allocmod.fn) == blob0,
           "accept " .. label .. " blob stable")
    verify(bc_same(bc_list(allocmod.fn), bc0),
           "accept " .. label .. " bytecode stable")
    verify(dump_bytes(allocmod.fn) == dump0,
           "accept " .. label .. " dump stable")
    verify(not has_stale_message(err or ""),
           "accept " .. label .. " no stale message")
    print("ACCEPT\t" .. label .. "\tM9_BODY_LOCAL_TNEW_RAW_LOOP")
  end
  local strmod = assert(loadfile("v3/bench/string_ops_loop.lua"))()
  reject_fn("string_ops_loop", strmod.fn, UNSUPPORTED)
end

-- ---------------------------------------------------------------------------
-- 11. Deterministic seeded differential fuzz over accepted coercion shapes
-- (all five ops, numeric + nonnumeric strings, mixed table contents, errors,
-- exact result/argument table signatures independent of pointer identity).
-- ---------------------------------------------------------------------------
do
  local function lcg(x) return (x * 1103515245 + 12345) % 2147483648 end
  jitmod.off(lcg)
  local ops = { "+", "-", "*", "/", "%" }
  local init = { "0", "0", "1", "1", "1000" }
  local pool = {
    "1", "-2", "+3", " 42 ", "1e2", "0x10", "-0", "0.5",
    "bad", "", "12x", "1e309",
  }
  local numeric_pool = { 1, -2, 0, 0.5, 8 }
  local cycles = 20
  local checksum = 0
  local fuzz_fail = 0
  local function src_for(op, initval)
    return string.format([[return function(t,n)
      local i=1 local acc=%s
      while i<=n do acc=acc%s t[i] i=i+1 end
      return acc
    end]], initval, op)
  end
  jitmod.off(src_for)
  local seed = 20261228
  for ci = 1, cycles do
    seed = lcg(seed)
    local opidx = ((ci - 1) % 5) + 1
    local op = ops[opidx]
    local src = src_for(op, init[opidx])
    local f = load_fresh(src)
    local oracle = load_fresh(src); jitmod.off(oracle)
    local w, cerr = xi.jit.compile(f)
    local okc = (w ~= nil and cerr == nil)
    verify(okc, "fuzz compile accepted cycle=" .. ci .. " " ..
                 tostring(cerr))
    local n = 4
    local function make_tbl()
      local t = {}
      local s = seed + ci * 17
      for i = 1, n do
        s = lcg(s)
        local kind = s % 5
        if kind == 0 then
          t[i] = pool[(s % #pool) + 1]
        elseif kind == 1 then
          t[i] = "" .. (s % 9)
        elseif kind == 2 then
          t[i] = numeric_pool[(s % #numeric_pool) + 1]
        elseif kind == 3 then
          t[i] = tostring((s % 5) + 2)
        else
          t[i] = "-" .. (s % 7)
        end
      end
      return t
    end
    jitmod.off(make_tbl)
    local tw, to = make_tbl(), make_tbl()
    local rw = packret(pcall(w or f, tw, n))
    local ro = packret(pcall(oracle, to, n))
    local sw, so = capture_pack(rw), capture_pack(ro)
    local okres = (sw == so)
    verify(okres, "fuzz differential cycle=" .. ci .. " op=" .. op ..
                   " got=" .. sw .. " want=" .. so)
    local okargs = (dump_table(tw) == dump_table(to))
    verify(okargs, "fuzz argument table signature cycle=" .. ci)
    if not (okc and okres and okargs) then fuzz_fail = fuzz_fail + 1 end
    for i = 1, #sw do
      checksum = (checksum * 33 + string.byte(sw, i)) % 1000000007
    end
    checksum = (checksum + ci + opidx) % 1000000007
  end
  print("FUZZ\tseed=20261228\tcycles=" .. cycles .. "\tfail=" ..
        tostring(fuzz_fail) .. "\tchecksum=" .. tostring(checksum))
end

if failures == 0 then
  print("PASS xi_ssa_m7_diff checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_ssa_m7_diff checks=" .. checks ..
        " failures=" .. failures)
  os.exit(1)
end
