-- Independent differential, guard, rejection, GC and stats harness for
-- LuaJIT v3 XI-SSA M1 (real Lua TValue/string/local-TNEW-table subset).
-- Pure Lua 5.1/LuaJIT syntax. Deterministic output, no timings.
-- Protocol/provenance: v3/docs/XI_SSA_M1_PROOF.md.
-- M2 amendment (see v3/docs/XI_SSA_M2_PROOF.md): read-only upvalues, nested
-- fixed 0/1-result calls and fixed 2/4 multiple returns are now accepted M2
-- shapes. The four old M1 negative probes (upvalue_add, upvalue_bool,
-- multi_ret, multi_ret_nil) were replaced by genuine M2 rejects (SETUPVAL,
-- CALLT, multi-result CALL, CALLM, RETM, FNEW child proto) and positive M2
-- differential/stats/dump probes were added; all M0/M1 checks are preserved.
--
-- The oracle is always the original unmodified bytecode function executed in
-- this same interpreter (default JIT and -joff), compared as an exact result
-- pack (pcall ok/error, return count, values). No implementation test or doc
-- is imported as an oracle.

local unpack_fn = unpack or table.unpack
local loadstring_fn = loadstring or function(s, n) return load(s, n) end
local rawequal_fn = rawequal

-- ---------------------------------------------------------------------------
-- Deterministic check runner
-- ---------------------------------------------------------------------------
local checks, failures = 0, 0
local printed_failures = 0
local MAX_FAILURES = 60

local function fmt(v)
  local tv = type(v)
  if tv == "number" then
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" end
    if v == -math.huge then return "-inf" end
    if v == 0 and 1 / v < 0 then return "-0" end
    return string.format("%.17g", v)
  elseif tv == "string" then
    return string.format("%q", v)
  elseif tv == "nil" or tv == "boolean" then
    return tostring(v)
  elseif tv == "function" then
    return "<function>"
  elseif tv == "table" then
    return "<table>"
  end
  return "<" .. tv .. ">"
end

local function raw_ident(a, b)
  if rawequal_fn then
    return rawequal_fn(a, b)
  end
  local ok, r = pcall(function() return a == b end)
  return ok and r == true
end

local function value_eq(a, b, depth)
  if type(a) ~= type(b) then return false end
  local t = type(a)
  if t == "number" then
    if a ~= a then return b ~= b end
    if b ~= b then return false end
    if a == 0 and b == 0 then return (1 / a) == (1 / b) end
    return a == b
  elseif t == "string" or t == "boolean" or t == "nil" then
    return a == b
  elseif t == "table" then
    if raw_ident(a, b) then return true end
    depth = (depth or 0) + 1
    if depth > 10 then return false end
    for k, v in pairs(a) do
      if not value_eq(v, b[k], depth) then return false end
    end
    for k in pairs(b) do
      if a[k] == nil and b[k] ~= nil then return false end
    end
    return true
  end
  -- functions, userdata, threads, cdata: identity for values sourced from
  -- shared arguments, plus value equality for cdata when called with identical
  -- values (e.g. an original function returning ffi.new twice).
  if raw_ident(a, b) then return true end
  local ok, r = pcall(function() return a == b end)
  return ok and r == true
end

local function pack(...)
  return { n = select("#", ...), ... }
end

local function run(f, args)
  args = args or { n = 0 }
  local p = pack(pcall(f, unpack_fn(args, 1, args.n)))
  if p[1] then
    local res = { n = p.n - 1 }
    for i = 2, p.n do res[i - 1] = p[i] end
    return { ok = true, res = res }
  end
  return { ok = false, err = p[2] }
end

local function results_equal(a, b)
  if a.ok ~= b.ok then
    return false, "ok " .. tostring(a.ok) .. " vs " .. tostring(b.ok)
  end
  if not a.ok then
    if value_eq(a.err, b.err) then return true end
    return false, "error " .. fmt(a.err) .. " vs " .. fmt(b.err)
  end
  if a.res.n ~= b.res.n then
    return false, "result count " .. a.res.n .. " vs " .. b.res.n
  end
  for i = 1, a.res.n do
    if not value_eq(a.res[i], b.res[i]) then
      return false, "result[" .. i .. "] " .. fmt(a.res[i]) ..
                       " vs " .. fmt(b.res[i])
    end
  end
  return true
end

local function check(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    if printed_failures < MAX_FAILURES then
      printed_failures = printed_failures + 1
      print("FAIL " .. label)
    elseif printed_failures == MAX_FAILURES then
      printed_failures = printed_failures + 1
      print("FAIL ... additional failures suppressed")
    end
  end
  return cond
end

local function check_results(label, expected, actual)
  local ok, why = results_equal(expected, actual)
  return check(ok, label .. (why and (": " .. why) or ""))
end

local function check_ok(label, r)
  return check(r.ok, label .. " (ok=false err=" .. fmt(r.err) .. ")")
end

local function A(...)
  return { n = select("#", ...), ... }
end

-- ---------------------------------------------------------------------------
-- Module/API and stats shape
-- ---------------------------------------------------------------------------
local ok_mod, xi = pcall(require, "jit.xi")
if not ok_mod or type(xi) ~= "table" then
  print("FAIL xi_ssa_m1_diff: require('jit.xi') unavailable: " .. fmt(xi))
  print("FAIL xi_ssa_m1_diff checks=1 failures=1")
  os.exit(1)
end

check(type(xi.compile) == "function", "API: xi.compile is a function")
check(type(xi.stats) == "function", "API: xi.stats is a function")
check(type(xi.statsreset) == "function", "API: xi.statsreset is a function")
check(type(xi._verify_selftest) == "function",
      "API: xi._verify_selftest is a function")
do
  local okj, jitmod = pcall(require, "jit")
  if check(okj and type(jitmod) == "table", "API: require('jit') works") then
    check(jitmod.xi == xi, "API: jit.xi field shares require result")
  end
end

local STAT_FIELDS = {
  "compiled", "rejected", "fallbacks", "executed", "xi_insns", "reused"
}
-- Optional implementation-exported mid-run counters; validated when present.
local EXTRA_STAT_FIELDS = { "midfallbacks", "deopts" }

local function stats_reset(label)
  local ok, err = pcall(xi.statsreset)
  check(ok, label .. ": xi.statsreset() did not throw (" .. fmt(err) .. ")")
end

local function stats_get(label)
  local ok, s = pcall(xi.stats)
  if not check(ok and type(s) == "table",
               label .. ": xi.stats() returns a table (" .. fmt(s) .. ")") then
    local z = {}
    for _, k in ipairs(STAT_FIELDS) do z[k] = 0 end
    return z
  end
  local out = {}
  for _, k in ipairs(STAT_FIELDS) do out[k] = s[k] end
  for _, k in ipairs(EXTRA_STAT_FIELDS) do
    if s[k] ~= nil then out[k] = s[k] end
  end
  return out
end

local function stats_shape(s, label)
  for _, k in ipairs(STAT_FIELDS) do
    local v = s[k]
    check(type(v) == "number", label .. ": stats." .. k .. " is number")
    if type(v) == "number" then
      check(v == v and v ~= math.huge and v >= 0 and v == math.floor(v),
            label .. ": stats." .. k .. " is nonnegative finite integer")
    end
  end
  for _, k in ipairs(EXTRA_STAT_FIELDS) do
    if s[k] ~= nil then
      local v = s[k]
      check(type(v) == "number", label .. ": stats." .. k .. " is number")
      if type(v) == "number" then
        check(v == v and v ~= math.huge and v >= 0 and v == math.floor(v),
              label .. ": stats." .. k .. " is nonnegative finite integer")
      end
    end
  end
end

local function stats_zero(s, label)
  for _, k in ipairs(STAT_FIELDS) do
    check(s[k] == 0,
          label .. ": stats." .. k .. " reset to 0 (got " .. fmt(s[k]) .. ")")
  end
  for _, k in ipairs(EXTRA_STAT_FIELDS) do
    if s[k] ~= nil then
      check(s[k] == 0,
            label .. ": stats." .. k .. " reset to 0 (got " .. fmt(s[k]) .. ")")
    end
  end
end

local function expect_stat(s, field, expected, label)
  check(s[field] == expected,
        label .. ": stats." .. field .. " expected " .. fmt(expected) ..
        " got " .. fmt(s[field]))
end

do
  local ok, res = pcall(xi._verify_selftest)
  check(ok and res == true,
        "selftest: xi._verify_selftest() returns true at start (ok=" ..
        tostring(ok) .. ", res=" .. fmt(res) .. ")")
end

stats_reset("baseline")
local base_stats = stats_get("baseline")
stats_shape(base_stats, "baseline")
stats_zero(base_stats, "baseline")

-- ---------------------------------------------------------------------------
-- Load/compile helpers
-- ---------------------------------------------------------------------------
local function load_expr(name, src)
  local chunk, err = loadstring_fn("return " .. src, "=xi_m1_" .. name)
  if not chunk then
    check(false, "harness load " .. name .. ": " .. fmt(err))
    return nil
  end
  local ok, fn = pcall(chunk)
  if not ok or type(fn) ~= "function" then
    check(false, "harness load " .. name .. " callable: " .. fmt(fn))
    return nil
  end
  return fn
end

local function load_chunk(name, code)
  local chunk, err = loadstring_fn(code, "=xi_m1_" .. name)
  if not chunk then
    check(false, "harness load chunk " .. name .. ": " .. fmt(err))
    return nil
  end
  local ok, fn = pcall(chunk)
  if not ok or type(fn) ~= "function" then
    check(false, "harness load chunk " .. name .. " callable: " .. fmt(fn))
    return nil
  end
  return fn
end

local function safe_dump(fn, label)
  local ok, d = pcall(string.dump, fn)
  if not check(ok and type(d) == "string" and #d > 0,
               label .. ": string.dump succeeded") then
    return nil
  end
  return d
end

-- Deterministic dump mode ('d' extension): canonical sorted hash-template
-- serialization. Default string.dump writes hash-template nodes in physical
-- slot order, which can legitimately differ after reload; byte-identity for
-- hash templates is checked with deterministic mode, while default dump
-- invariance across compile and default-dump behavior are checked separately.
local function safe_dump_det(fn, label)
  local ok, d = pcall(string.dump, fn, "d")
  if not check(ok and type(d) == "string" and #d > 0,
               label .. ": deterministic string.dump succeeded") then
    return nil
  end
  return d
end

local function compile_accept(fn, label)
  local ok, w, err = pcall(xi.compile, fn)
  if not check(ok, label .. ": xi.compile did not throw (" .. fmt(w) .. ")") then
    return nil
  end
  if not check(type(w) == "function",
               label .. ": xi.compile returns wrapper (err=" .. fmt(err) .. ")") then
    return nil
  end
  return w
end

local NAN = 0 / 0
local INF = math.huge
local NEG_INF = -math.huge
local NEG_ZERO = -1 / math.huge

-- ---------------------------------------------------------------------------
-- Instrumentation mode probe: xi_insns is accepted as either dynamic
-- executed-instruction count or static lowered-instruction count. Once
-- determined, accepted XI calls must increase it iff dynamic.
-- ---------------------------------------------------------------------------
stats_reset("insns probe start")
local INSNS_DYNAMIC = false
do
  local fn = load_expr("insns_probe", "function(x) return x + 1 end")
  if fn then
    local w = compile_accept(fn, "insns_probe")
    if w then
      local s1 = stats_get("insns probe call1 before")
      local r1 = run(w, A(1))
      check_ok("insns probe call1", r1)
      local s2 = stats_get("insns probe call1 after")
      local r2 = run(w, A(2))
      check_ok("insns probe call2", r2)
      local s3 = stats_get("insns probe call2 after")
      local d1 = s2.xi_insns - s1.xi_insns
      local d2 = s3.xi_insns - s2.xi_insns
      check(d1 > 0, "insns probe: accepted call increases xi_insns (" ..
            fmt(d1) .. ")")
      if d2 > 0 then
        INSNS_DYNAMIC = true
        check(true, "insns probe: dynamic xi_insns mode")
      else
        INSNS_DYNAMIC = false
        check(d1 > 0 and d2 == 0,
              "insns probe: static xi_insns mode (d1=" .. fmt(d1) ..
              " d2=" .. fmt(d2) .. ")")
      end
    end
  end
end
stats_reset("insns probe end")

-- ---------------------------------------------------------------------------
-- Shared value pool (general Lua TValues) and table snapshot helpers
-- ---------------------------------------------------------------------------
local ffi_mod, ffi_err = nil, nil
do
  local ok, f = pcall(require, "ffi")
  if ok and type(f) == "table" then
    ffi_mod = f
  else
    ffi_err = f
  end
end

local VALUE_OBJS = {}
do
  local function add(name, val) VALUE_OBJS[#VALUE_OBJS + 1] = { name, val } end
  add("nil", nil)
  add("false", false)
  add("true", true)
  add("zero", 0)
  add("negzero", NEG_ZERO)
  add("nan", NAN)
  add("inf", INF)
  add("neg", -7.5)
  add("empty_string", "")
  add("string", "abc")
  add("num_string", "7")
  add("table", { 1, 2, k = "v" })
  add("function", function(x) return x end)
  if io and io.stdout then add("userdata", io.stdout) end
  add("thread", coroutine.create(function() return 1 end))
  if ffi_mod then
    local okc, c = pcall(function() return ffi_mod.new("int", 5) end)
    if okc then add("cdata", c) end
  end
end

local function snapshot_table(t)
  local snap = { keys = {}, vals = {}, metainfo = nil }
  local mt = getmetatable(t)
  snap.metainfo = mt
  for k, v in pairs(t) do
    snap.keys[#snap.keys + 1] = k
    snap.vals[#snap.vals + 1] = v
  end
  return snap
end

local function table_unchanged(t, snap)
  local n = 0
  local mt = getmetatable(t)
  if mt ~= snap.metainfo then return false end
  for k, v in pairs(t) do
    n = n + 1
    if v ~= t[k] then return false end
  end
  if n ~= #snap.keys then return false end
  for i = 1, #snap.keys do
    local k = snap.keys[i]
    if t[k] ~= snap.vals[i] then return false end
  end
  return true
end

-- Independent TDUP template audit via official jit.util.funck: collect any
-- table values in the prototype's GC constant pool (only TDUP templates).
local jit_util_mod = nil
do
  local ok, ju = pcall(require, "jit.util")
  if ok and type(ju) == "table" then jit_util_mod = ju end
end

local function collect_td_templates(fn)
  local out = {}
  if not jit_util_mod or type(jit_util_mod.funck) ~= "function" then
    return out
  end
  for idx = 1, 24 do
    local ok, v = pcall(jit_util_mod.funck, fn, -idx)
    if not ok then break end
    if type(v) == "table" then out[#out + 1] = v end
  end
  return out
end

local function expect_td_templates(fn, label, mincount)
  check(jit_util_mod ~= nil and type(jit_util_mod.funck) == "function",
        label .. ": jit.util.funck available for template audit")
  local ts = collect_td_templates(fn)
  check(#ts >= (mincount or 1),
        label .. ": TDUP template table constant present (found " ..
        fmt(#ts) .. ")")
  return ts
end

-- ---------------------------------------------------------------------------
-- Counter assertion helpers
-- ---------------------------------------------------------------------------
local function check_extra_stats(before, after, label, mode)
  for _, k in ipairs(EXTRA_STAT_FIELDS) do
    if before[k] ~= nil or after[k] ~= nil then
      if before[k] == nil or after[k] == nil then
        check(false, label .. ": stats." .. k .. " present consistency")
      elseif mode == "inc" then
        expect_stat(after, k, before[k] + 1, label)
      else
        expect_stat(after, k, before[k], label)
      end
    end
  end
end

local function counter_accept_xi(before, after, label)
  expect_stat(after, "compiled", before.compiled, label)
  expect_stat(after, "rejected", before.rejected, label)
  expect_stat(after, "fallbacks", before.fallbacks, label)
  expect_stat(after, "executed", before.executed + 1, label)
  check_extra_stats(before, after, label, "same")
  if INSNS_DYNAMIC then
    check(after.xi_insns > before.xi_insns,
          label .. ": dynamic xi_insns increases (" ..
          fmt(before.xi_insns) .. " -> " .. fmt(after.xi_insns) .. ")")
  else
    expect_stat(after, "xi_insns", before.xi_insns, label)
  end
end

local function counter_entry_fallback(before, after, label)
  expect_stat(after, "compiled", before.compiled, label)
  expect_stat(after, "rejected", before.rejected, label)
  expect_stat(after, "fallbacks", before.fallbacks + 1, label)
  expect_stat(after, "executed", before.executed, label)
  expect_stat(after, "xi_insns", before.xi_insns, label)
  check_extra_stats(before, after, label, "same")
end

-- Mid-run / runtime guard fallback. A fallback is not a successful XI call:
-- executed stays unchanged, xi_insns records the partial XI prefix when
-- dynamic (or stays static), and exported mid-run counters increment once.
local function counter_runtime_fallback(before, after, label)
  expect_stat(after, "compiled", before.compiled, label)
  expect_stat(after, "rejected", before.rejected, label)
  expect_stat(after, "fallbacks", before.fallbacks + 1, label)
  expect_stat(after, "executed", before.executed, label)
  check_extra_stats(before, after, label, "inc")
  if INSNS_DYNAMIC then
    check(after.xi_insns > before.xi_insns,
          label .. ": runtime fallback dynamic xi_insns increases (" ..
          fmt(before.xi_insns) .. " -> " .. fmt(after.xi_insns) .. ")")
  else
    expect_stat(after, "xi_insns", before.xi_insns, label)
  end
end

local function call_counter(label, w, fn, args, expectation)
  local before = stats_get(label .. " before")
  local ro = run(fn, args)
  local rw = run(w, args)
  check_results(label, ro, rw)
  local after = stats_get(label .. " after")
  if expectation == "xi" then
    counter_accept_xi(before, after, label)
  elseif expectation == "entry" then
    counter_entry_fallback(before, after, label)
  elseif expectation == "runtime" then
    counter_runtime_fallback(before, after, label)
  elseif expectation == "either_accept_or_entry" then
    local fb = after.fallbacks - before.fallbacks
    local ex = after.executed - before.executed
    check((fb == 0 and ex == 1) or (fb == 1 and ex == 0),
          label .. ": either accepted or entry fallback (fb=" .. fmt(fb) ..
          " ex=" .. fmt(ex) .. ")")
    expect_stat(after, "compiled", before.compiled, label)
    expect_stat(after, "rejected", before.rejected, label)
    if fb == 1 then
      expect_stat(after, "xi_insns", before.xi_insns, label)
      check_extra_stats(before, after, label, "same")
    else
      check_extra_stats(before, after, label, "same")
      if INSNS_DYNAMIC then
        check(after.xi_insns > before.xi_insns, label .. ": xi_insns increases")
      end
    end
  elseif expectation == "fallback_or_xi" then
    local fb = after.fallbacks - before.fallbacks
    local ex = after.executed - before.executed
    check((fb == 0 and ex == 1) or (fb == 1 and ex == 0),
          label .. ": either accepted or fallback (fb=" .. fmt(fb) ..
          " ex=" .. fmt(ex) .. ")")
    expect_stat(after, "compiled", before.compiled, label)
    expect_stat(after, "rejected", before.rejected, label)
    if fb == 1 then
      check_extra_stats(before, after, label, "inc")
      if INSNS_DYNAMIC then
        check(after.xi_insns > before.xi_insns,
              label .. ": fallback partial xi_insns increases")
      else
        expect_stat(after, "xi_insns", before.xi_insns, label)
      end
    else
      check_extra_stats(before, after, label, "same")
    end
  end
  return ro
end

-- ---------------------------------------------------------------------------
-- Positive M1 differential corpus: general TValue params/returns, string
-- constants, local TNEW tables (array/hash hints), raw table ops, NOT/truthy.
-- All vectors here must execute purely on the XI path (no fallback).
-- ---------------------------------------------------------------------------
local pos_compiled_expected = 0
local pos_exec_expected = 0

local function m1_diff_case(name, src, arg_list, post_check, arg1_unchanged,
                            deterministic_dump)
  local fn = load_expr(name, src)
  if not fn then return nil end
  local d0_def = safe_dump(fn, name .. " original")
  local d0 = deterministic_dump and
    safe_dump_det(fn, name .. " original deterministic") or d0_def
  pos_compiled_expected = pos_compiled_expected + 1
  local w = compile_accept(fn, name)
  if not w then return nil end
  if d0 then
    local d1_def = safe_dump(fn, name .. " after compile")
    check(d0_def == d1_def,
          name .. ": dump identical before/after accepted compile")
    if deterministic_dump then
      local d1_det = safe_dump_det(fn, name .. " after compile deterministic")
      check(d1_det == d0, name .. ": deterministic dump identical before/after compile")
    end
    local ok_ld, f2 = pcall(loadstring_fn, d0)
    if check(ok_ld and type(f2) == "function",
             name .. ": loadstring(dump) returns function") then
      local d2 = deterministic_dump and
        safe_dump_det(f2, name .. " reloaded deterministic") or
        safe_dump(f2, name .. " reloaded")
      if d2 then
        check(d2 == d0, name .. ": dump after reload identical")
      end
      pos_compiled_expected = pos_compiled_expected + 1
      local w2 = compile_accept(f2, name .. " reloaded")
      if w2 then
        local d3 = deterministic_dump and
          safe_dump_det(f2, name .. " reloaded after compile deterministic") or
          safe_dump(f2, name .. " reloaded after compile")
        if d3 then
          check(d3 == d0, name .. ": dump unchanged after recompile")
        end
        if arg_list[1] then
          local ro1 = run(fn, arg_list[1])
          local rw2 = run(w2, arg_list[1])
          check_results(name .. " reloaded wrapper #1", ro1, rw2)
          pos_exec_expected = pos_exec_expected + 1
        end
      end
      if arg_list[1] then
        local ro1 = run(fn, arg_list[1])
        check_results(name .. " reloaded original #1", ro1, run(f2, arg_list[1]))
      end
    end
  end
  for i, a in ipairs(arg_list) do
    local snap = nil
    if arg1_unchanged and type(a[1]) == "table" then
      snap = snapshot_table(a[1])
    end
    local before = stats_get(name .. " vector " .. i .. " before")
    local ro = run(fn, a)
    local rw = run(w, a)
    check_results(name .. " wrapper #" .. i, ro, rw)
    local after = stats_get(name .. " vector " .. i .. " after")
    counter_accept_xi(before, after, name .. " vector " .. i)
    pos_exec_expected = pos_exec_expected + 1
    if snap then
      check(table_unchanged(a[1], snap),
            name .. " vector #" .. i .. ": input table unchanged")
    end
    if post_check then post_check(name, i, a, ro, rw) end
  end
  return w, fn
end

-- TDUP/template-table positive case: differential, dump/reload/recompile,
-- stats and template GC-constant presence audited independently.
local function tdup_diff_case(name, src, arg_list, post_check, arg1_unchanged,
                              min_templates)
  local w, fn = m1_diff_case(name, src, arg_list, post_check, arg1_unchanged,
                              true)
  if fn then expect_td_templates(fn, name, min_templates or 1) end
  return w, fn
end

-- Build all-type vectors (each A(x)) plus some multi-arg mixed vectors.
local ALLTYPE_VECTORS = {}
for i = 1, #VALUE_OBJS do
  ALLTYPE_VECTORS[i] = A(VALUE_OBJS[i][2])
end

stats_reset("positive corpus start")

m1_diff_case("identity_all", "function(x) return x end", ALLTYPE_VECTORS)

m1_diff_case("const_str", "function() return \"xi-m1-const\" end", {
  A(), A(1), A("extra"), A(nil, {}),
}, function(name, i, a, ro, rw)
  if i == 1 then
    check(ro.ok and ro.res.n == 1 and ro.res[1] == "xi-m1-const",
          name .. ": explicit anchor string constant value")
  end
end)

m1_diff_case("const_str_escapes",
  "function() return \"a\\0b\\nXIR\" end", { A(), A(1) },
  function(name, i, a, ro)
    if i == 1 then
      check(ro.ok and ro.res.n == 1 and ro.res[1] == "a\0b\nXIR",
            name .. ": explicit escape string constant anchor")
    end
  end)

m1_diff_case("const_str_param", "function(x) return \"abc\" end", {
  A(1), A("input"), A(nil), A(true), A({}), A(function() end),
})

local STR_EQ_VECTORS = {
  A("abc"), A("abd"), A(""), A("ABC"), A("7"), A(7), A(0),
  A(-0.0), A(NAN), A(nil), A(true), A(false), A(INF),
}
m1_diff_case("str_eq_const", "function(x) return x == \"abc\" end",
  STR_EQ_VECTORS)

m1_diff_case("str_eq_branch",
  "function(x) if x == \"hello\" then return 1 else return 2 end end", {
    A("hello"), A("hell"), A("Hello"), A(""), A(0), A(1), A(nil),
    A(true), A(false), A(NAN),
  })

m1_diff_case("multi_str_const",
  "function(x) if x == \"a\" then return \"alpha\" " ..
  "elseif x == \"b\" then return \"beta\" else return \"gamma\" end end", {
    A("a"), A("b"), A("c"), A(""), A("aa"), A(1), A(nil), A(true),
  }, function(name, i, a, ro)
    local want = ({ a = "alpha", b = "beta" })[a] or "gamma"
    if type(a) == "string" then
      check(ro.ok and ro.res.n == 1 and ro.res[1] == want,
            name .. ": explicit anchor multi string const #" .. i)
    end
  end)

m1_diff_case("local_table_fields",
  "function(x) local t = {} t.s = \"v\" t[1] = x t[2] = \"w\" " ..
  "t[300] = x return t end", {
    A(7), A("str"), A(nil), A(true), A({ 1, 2 }),
  }, function(name, i, a, ro)
    if i == 1 and ro.ok then
      local t = ro.res[1]
      check(type(t) == "table" and t.s == "v" and t[1] == 7 and
            t[2] == "w" and t[300] == 7,
            name .. ": explicit local table field anchor")
    end
  end)

m1_diff_case("array_tnew",
  "function(a, b, c) local t = {a, b, c} t[4] = c return t end", {
    A(1, 2, 3), A("a", "b", "c"), A(nil, true, { x = 1 }),
  }, function(name, i, a, ro)
    if i == 1 and ro.ok then
      local t = ro.res[1]
      check(type(t) == "table" and t[1] == 1 and t[2] == 2 and
            t[3] == 3 and t[4] == 3 and #t == 4,
            name .. ": explicit TNEW array hint/sequence anchor")
    end
  end)

m1_diff_case("hash_tnew",
  "function(k1, v1, k2, v2) local t = {[k1] = v1, [k2] = v2, [3] = v2} " ..
  "return t end", {
    A("a", 1, "b", 2), A(10, "x", 20, "y"), A(1.5, false, "k", nil),
  })

m1_diff_case("table_ops_mix",
  "function(t, k, v) local u = {} u.a = t.a u[1] = t[1] " ..
  "u[k] = t[k] u.miss = t.missing return u end", {
    A({ a = 10, 20, x = "X" }, "x", "X"),
    A({ a = "s", 1, 2, 3 }, 2, "two"),
    A({}, "x", "set"),
    A({ a = false, [1] = nil, [2] = { z = 1 } }, 2, { q = 2 }),
  }, nil, true)

m1_diff_case("table_ops_return_input_free",
  "function(k, v) local u = {} u[k] = v u[1] = v u.s = \"const\" return u end", {
    A("x", 5), A("x", "str"), A("x", false), A("x", nil),
    A(2, "numkey"), A(2.5, { a = 1 }), A(true, "boolkey"),
  })

m1_diff_case("nested_table_values",
  "function(x, t) local u = {} u[1] = x u.t = t u.s = \"n\" return u end", {
    A(1, { a = 1 }), A("s", { b = 2 }), A(nil, {}), A(false, { 1, 2 }),
    A({ inner = true }, { outer = true }),
  })

m1_diff_case("empty_table_return", "function() local t = {} return t end", {
  A(), A(1, 2), A("extra"),
}, function(name, i, a, ro)
  if i == 1 and ro.ok then
    local t = ro.res[1]
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    check(type(t) == "table" and n == 0, name .. ": empty TNEW table")
  end
end)

m1_diff_case("table_phi_branches",
  "function(c, a, b) local p if c then local t = {} p = t " ..
  "else local t = {} p = t end p.x = a p[1] = b return p end", {
    A(true, 1, 2), A(false, "one", "two"), A(0, nil, false),
    A("truthy", { a = 1 }, "v"),
  })

m1_diff_case("table_loop_literal",
  "function(n, v) local t = {} local i = 0 while i < n do " ..
  "t[1] = v t.x = i i = i + 1 end return t end", {
    A(0, "v"), A(1, 7), A(3, "s"), A(5, false),
  }, function(name, i, a, ro)
    if i == 3 and ro.ok then
      local t = ro.res[1]
      check(t[1] == "s" and t.x == 2, name .. ": loop local table anchor")
    end
  end)

-- M1 contract amendment: BC_TDUP/template tables are accepted positive
-- shapes (proto KGc index + lj_tab_dup local copy). Cover constant array/hash
-- templates, nil markers, variable overlays, PHIs/aliases, nested templates
-- and input-template interactions (dump/reload/recompile via tdup_diff_case).
tdup_diff_case("td_array_const",
  "function() local t = {1, 2, \"three\", true, false, 3.5} return t end", {
    A(), A(1), A("extra"),
  }, function(name, i, a, ro, rw)
    if i == 1 and rw.ok and type(rw.res[1]) == "table" then
      local t = rw.res[1]
      check(t[1] == 1 and t[2] == 2 and t[3] == "three" and
            t[4] == true and t[5] == false and t[6] == 3.5,
            name .. ": explicit TDUP array template fields")
    end
  end)

tdup_diff_case("td_hash_const",
  "function() local t = {a = 1, b = \"two\", c = true, d = false, " ..
  "e = nil, [9] = \"nine\"} return t end", {
    A(), A(1), A("extra"),
  }, function(name, i, a, ro, rw)
    if i == 1 and rw.ok and type(rw.res[1]) == "table" then
      local t = rw.res[1]
      check(t.a == 1 and t.b == "two" and t.c == true and
            t.d == false and t.e == nil and t[9] == "nine",
            name .. ": explicit TDUP hash template fields/nil marker")
      local n = 0
      for _ in pairs(t) do n = n + 1 end
      check(n == 5, name .. ": template nil-marker key absent from pairs (" ..
            fmt(n) .. ")")
    end
  end)

tdup_diff_case("td_mixed_overlay",
  "function(x, k, v) local t = {1, 2, \"arr\", s = \"str\", q = nil, " ..
  "dyn = x, [k] = v} t[1] = x t[k] = v return t end", {
    A(10, 3, "three"), A("X", "kk", true), A(nil, 4, false),
    A({ a = 1 }, "new", nil),
  }, function(name, i, a, ro, rw)
    if i == 1 and rw.ok and type(rw.res[1]) == "table" then
      local t = rw.res[1]
      check(t[1] == 10 and t[2] == 2 and t[3] == "three" and
            t[4] == nil and t.s == "str" and t.q == nil and t.dyn == 10,
            name .. ": explicit TDUP variable overlay fields")
    end
  end)

tdup_diff_case("td_nil_marker_overlay",
  "function(v) local t = {a = \"const\", b = nil, c = v} t.d = v " ..
  "t[2] = v return t end", {
    A(5), A("s"), A(false), A(nil), A({ k = 1 }),
  }, function(name, i, a, ro, rw)
    if i == 1 and rw.ok and type(rw.res[1]) == "table" then
      local t = rw.res[1]
      check(t.a == "const" and t.b == nil and t.c == 5 and
            t.d == 5 and t[2] == 5,
            name .. ": TDUP string-key nil marker and dynamic overlay")
    end
  end)

tdup_diff_case("td_alias_phi",
  "function(c, x, v) local p if c then p = {1, 2} else p = {a = \"s\"} " ..
  "end p.x = x p[1] = v return p end", {
    A(true, 10, "one"), A(false, "X", "one"), A(0, nil, false),
  }, function(name, i, a, ro, rw)
    if i == 1 and rw.ok and type(rw.res[1]) == "table" then
      local t = rw.res[1]
      check(t[1] == "one" and t[2] == 2 and t.x == 10,
            name .. ": TDUP alias/PHI local table store fields")
    end
  end)

tdup_diff_case("td_nested_templates",
  "function(a, b) local t = {{1, a}, {2, b}} return t end", {
    A(10, 20), A("x", "y"), A({}, false), A(nil, true),
  }, function(name, i, a, ro, rw)
    if i == 1 and rw.ok and type(rw.res[1]) == "table" then
      local t = rw.res[1]
      check(type(t[1]) == "table" and type(t[2]) == "table" and
            t[1][1] == 1 and t[1][2] == 10 and
            t[2][1] == 2 and t[2][2] == 20,
            name .. ": nested TDUP template fields")
    end
  end)

tdup_diff_case("td_input_overlay",
  "function(t, k, v) local u = {a = 1, s = \"pad\"} u.x = t.x " ..
  "u[k] = v u[1] = t[1] return u end", {
    A({ x = 10, [1] = "in" }, "kk", true),
    A({ x = "X" }, 2, "v"),
    A({}, "miss", nil),
  }, function(name, i, a, ro, rw)
    if i == 1 and rw.ok and type(rw.res[1]) == "table" then
      local t = rw.res[1]
      check(t.a == 1 and t.s == "pad" and t.x == 10 and
            t.kk == true and t[1] == "in",
            name .. ": TDUP template + input table values")
    end
  end, true)

tdup_diff_case("td_loop_overlay",
  "function(n, v) local t = {a = \"const\"} local i = 0 " ..
  "while i < n do t[i] = v i = i + 1 end return t end", {
    A(0, 1), A(3, "s"), A(5, false), A(2, nil),
  }, function(name, i, a, ro, rw)
    if i == 2 and rw.ok and type(rw.res[1]) == "table" then
      local t = rw.res[1]
      check(t.a == "const" and t[0] == "s" and t[1] == "s" and
            t[2] == "s" and t[3] == nil,
            name .. ": TDUP table loop overlay fields")
    end
  end)

m1_diff_case("not_all_values", "function(x) return not x end",
  ALLTYPE_VECTORS, function(name, i, a, ro)
    local v = a[1]
    local want = (v == nil or v == false)
    check(ro.ok and ro.res.n == 1 and ro.res[1] == want,
          name .. ": explicit NOT truthiness anchor #" .. i)
  end)

m1_diff_case("truthy_branch_all",
  "function(x) if x then return \"yes\" else return \"no\" end end",
  ALLTYPE_VECTORS, function(name, i, a, ro)
    local v = a[1]
    local want = (v ~= nil and v ~= false) and "yes" or "no"
    check(ro.ok and ro.res.n == 1 and ro.res[1] == want,
          name .. ": explicit truthy branch anchor #" .. i)
  end)

do
  local st = stats_get("positive corpus end")
  stats_shape(st, "positive corpus end")
  expect_stat(st, "compiled", pos_compiled_expected,
              "positive corpus compiled count")
  expect_stat(st, "rejected", 0, "positive corpus rejected count")
  expect_stat(st, "fallbacks", 0, "positive corpus fallback count")
  expect_stat(st, "executed", pos_exec_expected,
              "positive corpus executed count")
  check(st.xi_insns > 0, "positive corpus: xi_insns > 0")
end

-- ---------------------------------------------------------------------------
-- TDUP template immutability, fresh copies, alias, reuse, dump/reload, input
-- ---------------------------------------------------------------------------
stats_reset("tdup template start")
do
  local sf = load_expr("td_shared",
    "function(v) local t = {1, 2, a = \"const\", b = nil, c = v} " ..
    "t.d = v return t end")
  if sf then
    local ts = expect_td_templates(sf, "td_shared", 1)
    local tmpl = ts[1]
    local snap = tmpl and snapshot_table(tmpl) or nil
    local d0_def = safe_dump(sf, "td_shared")
    local d0 = safe_dump_det(sf, "td_shared deterministic")
    local w = compile_accept(sf, "td_shared")
    if w and tmpl and snap then
      local b1 = stats_get("td_shared call1 before")
      local ro1 = run(sf, A(10))
      local rw1 = run(w, A(10))
      check_results("td_shared call1", ro1, rw1)
      counter_accept_xi(b1, stats_get("td_shared call1 after"),
                        "td_shared call1")
      if check_ok("td_shared call1 result", rw1) then
        local t = rw1.res[1]
        check(type(t) == "table" and t ~= tmpl,
              "td_shared: returned table is fresh copy, not template")
        check(t[1] == 1 and t[2] == 2 and t.a == "const" and
              t.b == nil and t.c == 10 and t.d == 10,
              "td_shared: explicit template/dynamic fields")
        t[1] = "mut"; t.a = "mut"; t.extra = {}
      end
      check(table_unchanged(tmpl, snap),
            "td_shared: template unchanged after mutating returned copy")
      collectgarbage("collect")
      check(table_unchanged(tmpl, snap),
            "td_shared: template unchanged after GC")

      local b2 = stats_get("td_shared call2 before")
      local ro2 = run(sf, A(false))
      local rw2 = run(w, A(false))
      check_results("td_shared call2", ro2, rw2)
      counter_accept_xi(b2, stats_get("td_shared call2 after"),
                        "td_shared call2")
      if check_ok("td_shared call2 result", rw2) then
        local t = rw2.res[1]
        check(type(t) == "table" and t ~= tmpl and
              (not rw1.ok or t ~= rw1.res[1]),
              "td_shared: each call returns independent fresh table")
        check(t[1] == 1 and t[2] == 2 and t.a == "const" and
              t.b == nil and t.c == false and t.d == false,
              "td_shared: fresh template fields after mutation/GC")
      end
      check(table_unchanged(tmpl, snap),
            "td_shared: template unchanged after second call")

      -- Same-prototype compile reuse reuses template and remains fresh.
      local br = stats_get("td_shared reuse before")
      local w2 = compile_accept(sf, "td_shared reuse")
      local ar = stats_get("td_shared reuse after")
      if w2 then
        expect_stat(ar, "compiled", br.compiled + 1,
                    "td_shared reuse compiled")
        expect_stat(ar, "reused", br.reused + 1, "td_shared reuse reused")
        expect_stat(ar, "rejected", br.rejected, "td_shared reuse rejected")
        expect_stat(ar, "fallbacks", br.fallbacks, "td_shared reuse fallback")
        expect_stat(ar, "executed", br.executed, "td_shared reuse executed")
        local d1_def = safe_dump(sf, "td_shared after reuse")
        check(d0_def and d1_def == d0_def,
              "td_shared reuse: default dump unchanged")
        local d1 = safe_dump_det(sf, "td_shared reuse deterministic")
        check(d0 and d1 == d0, "td_shared reuse: deterministic dump unchanged")
        local ro3 = run(sf, A("s"))
        local rw3 = run(w2, A("s"))
        check_results("td_shared reuse wrapper", ro3, rw3)
        if check_ok("td_shared reuse result", rw3) then
          local t = rw3.res[1]
          check(type(t) == "table" and t ~= tmpl and t[1] == 1 and
                t[2] == 2 and t.a == "const" and t.b == nil and
                t.c == "s" and t.d == "s",
                "td_shared reuse: fresh template copy fields")
        end
        check(table_unchanged(tmpl, snap),
              "td_shared reuse: template unchanged")
      end

      -- Dump/reload keeps TDUP template semantics; deterministic dump is
      -- byte-identical across reload/recompile. Default dump also loads and
      -- behaves correctly (its hash slot order is not canonical).
      if d0 then
        local ok_ld, f2 = pcall(loadstring_fn, d0)
        check(ok_ld and type(f2) == "function", "td_shared reload loadstring")
        if ok_ld and type(f2) == "function" then
          local d2 = safe_dump_det(f2, "td_shared reloaded deterministic")
          check(d2 == d0, "td_shared reload: deterministic dump byte-identical")
          local ts2 = expect_td_templates(f2, "td_shared reloaded", 1)
          local tmpl2 = ts2[1]
          local snap2 = tmpl2 and snapshot_table(tmpl2) or nil
          local w3 = compile_accept(f2, "td_shared reloaded")
          if w3 then
            local ro4 = run(f2, A(20))
            local rw4 = run(w3, A(20))
            check_results("td_shared reloaded wrapper", ro4, rw4)
            local d3 = safe_dump_det(f2,
              "td_shared reloaded after compile deterministic")
            check(d3 == d0,
                  "td_shared reloaded: deterministic dump unchanged after compile")
            if check_ok("td_shared reloaded result", rw4) then
              local t = rw4.res[1]
              check(type(t) == "table" and t ~= tmpl2 and t[1] == 1 and
                    t[2] == 2 and t.a == "const" and t.b == nil and
                    t.c == 20 and t.d == 20,
                    "td_shared reloaded: fresh copy fields")
            end
            check(tmpl2 and snap2 and table_unchanged(tmpl2, snap2),
                  "td_shared reloaded: template unchanged")
          end
        end
      end
      if d0_def then
        local ok_def, fdef = pcall(loadstring_fn, d0_def)
        check(ok_def and type(fdef) == "function",
              "td_shared default dump loadstring")
        if ok_def and type(fdef) == "function" then
          local wdef = compile_accept(fdef, "td_shared default dump reloaded")
          if wdef then
            local rodef = run(fdef, A("def"))
            local rwdef = run(wdef, A("def"))
            check_results("td_shared default dump reloaded wrapper",
                          rodef, rwdef)
            if check_ok("td_shared default dump result", rwdef) then
              local t = rwdef.res[1]
              check(type(t) == "table" and t[1] == 1 and t[2] == 2 and
                    t.a == "const" and t.b == nil and t.c == "def" and
                    t.d == "def",
                    "td_shared default dump: template fields")
            end
          end
        end
      end
    end
  end

  -- Alias/MOV/branch store to a single TDUP local table (fresh per call).
  local af = load_expr("td_alias_shared",
    "function(flag, v) local t = {1, 2, a = \"const\"} local u = t " ..
    "if flag then u.x = v else u[3] = v end return u end")
  if af then
    local ats = expect_td_templates(af, "td_alias_shared", 1)
    local atmpl = ats[1]
    local asnap = atmpl and snapshot_table(atmpl) or nil
    local aw = compile_accept(af, "td_alias_shared")
    if aw and atmpl and asnap then
      local ra = run(aw, A(true, 10))
      local roa = run(af, A(true, 10))
      check_results("td_alias_shared true", roa, ra)
      if check_ok("td_alias_shared true result", ra) then
        local t = ra.res[1]
        check(type(t) == "table" and t ~= atmpl and t[1] == 1 and
              t[2] == 2 and t.a == "const" and t.x == 10 and t[3] == nil,
              "td_alias_shared: alias MOV store fields")
      end
      local rb = run(aw, A(false, "z"))
      local rob = run(af, A(false, "z"))
      check_results("td_alias_shared false", rob, rb)
      if check_ok("td_alias_shared false result", rb) then
        local t = rb.res[1]
        check(type(t) == "table" and t ~= atmpl and
              (not ra.ok or t ~= ra.res[1]) and t[1] == 1 and t[2] == 2 and
              t.a == "const" and t[3] == "z" and t.x == nil,
              "td_alias_shared: branch store fields")
      end
      check(table_unchanged(atmpl, asnap),
            "td_alias_shared: template unchanged")
      collectgarbage("collect")
      check(table_unchanged(atmpl, asnap),
            "td_alias_shared: template unchanged after GC")
    end
  end

  -- Input table + TDUP template: input unchanged, template unchanged,
  -- returned table is a local copy containing input values.
  local ifn = load_expr("td_input_holder",
    "function(t, k, v) local u = {1, 2, s = \"pad\", q = nil} " ..
    "u.x = t.x u[k] = v u.nested = t return u end")
  if ifn then
    local its = expect_td_templates(ifn, "td_input_holder", 1)
    local itmpl = its[1]
    local isnapl = itmpl and snapshot_table(itmpl) or nil
    local iw = compile_accept(ifn, "td_input_holder")
    if iw and itmpl and isnapl then
      local input = { x = 77, [1] = "in-array", nested = {} }
      local insnap = snapshot_table(input)
      local ro = run(ifn, A(input, "key", "val"))
      local rw = run(iw, A(input, "key", "val"))
      check_results("td_input_holder wrapper", ro, rw)
      check(table_unchanged(input, insnap),
            "td_input_holder: input table unchanged")
      check(table_unchanged(itmpl, isnapl),
            "td_input_holder: template unchanged")
      if check_ok("td_input_holder result", rw) then
        local t = rw.res[1]
        check(type(t) == "table" and t ~= itmpl and t[1] == 1 and
              t[2] == 2 and t.s == "pad" and t.q == nil and t.x == 77 and
              t.key == "val" and t.nested == input,
              "td_input_holder: returned local template copy fields")
      end
      collectgarbage("collect")
      check(table_unchanged(input, insnap),
            "td_input_holder: input unchanged after GC")
      check(table_unchanged(itmpl, isnapl),
            "td_input_holder: template unchanged after GC")
    end
  end
end

-- ---------------------------------------------------------------------------
-- M2 expanded accepted shapes (read-only upvalues, strict nested fixed CALL,
-- fixed multiple returns). Added by verifier for M2; all M0/M1 checks remain.
-- ---------------------------------------------------------------------------
stats_reset("m2 expanded start")
do
  local uvchunk = load_chunk("m2_m1_diff_uv_factory", [[
    return function(xi)
      local up = 3
      local s = "m2-up-str"
      local t = { a = 7, [2] = "two" }
      local function add(x) return x + up end
      local function eqs(x) return x == s end
      local function gett(k) return t[k] end
      local w_add, e1 = xi.compile(add)
      if not w_add then return nil, e1 end
      local w_eqs, e2 = xi.compile(eqs)
      if not w_eqs then return nil, e2 end
      local w_gett, e3 = xi.compile(gett)
      if not w_gett then return nil, e3 end
      return { add = add, w_add = w_add, eqs = eqs, w_eqs = w_eqs,
               gett = gett, w_gett = w_gett, t = t }
    end
  ]])
  local uvr = type(uvchunk) == "function" and uvchunk(xi) or nil
  if check(type(uvr) == "table", "m2 expanded: upvalue fixtures compile") then
    local function poscall(label, w, fn, args)
      local ro = run(fn, args)
      local b = stats_get(label .. " before")
      local rw = run(w, args)
      local a = stats_get(label .. " after")
      check_results(label, ro, rw)
      counter_accept_xi(b, a, label)
      return ro, rw
    end
    poscall("m2 upvalue add", uvr.w_add, uvr.add, A(5))
    poscall("m2 upvalue eqs", uvr.w_eqs, uvr.eqs, A("m2-up-str"))
    poscall("m2 upvalue eqs false", uvr.w_eqs, uvr.eqs, A("no"))
    local ro, rw = poscall("m2 upvalue gett table", uvr.w_gett, uvr.gett,
      A("a"))
    check(rw.ok and rw.res[1] == 7, "m2 upvalue gett result 7")
    ro, rw = poscall("m2 upvalue gett miss", uvr.w_gett, uvr.gett, A(2))
    check(rw.ok and rw.res[1] == "two", "m2 upvalue gett key 2 result")
    -- Upvalue dump/reload nil semantics: wrapper compiles and matches loaded
    -- original on shared nil upvalue.
    local d0 = safe_dump(uvr.add, "m2 upvalue add dump")
    local ok_ld, loaded = pcall(loadstring_fn, d0 or "")
    if check(ok_ld and type(loaded) == "function", "m2 upvalue reload") then
      local wl = compile_accept(loaded, "m2 upvalue reloaded compile")
      if wl then
        local rl = run(loaded, A(2))
        local rwl = run(wl, A(2))
        check_results("m2 upvalue reloaded nil differential", rl, rwl)
      end
    end
  end

  local cfn = load_expr("m2_cal_add1", "function(x) return x + 1 end")
  local wc = cfn and compile_accept(cfn, "m2_cal_add1")
  local kfn = load_expr("m2_call1",
    "function(callee, x) local r = callee(x) return r end")
  local wk = kfn and compile_accept(kfn, "m2_call1")
  if check(cfn and wc and kfn and wk, "m2 expanded nested call compiles") then
    local ro = run(kfn, A(wc, 4))
    local b = stats_get("m2 nested call before")
    local rw = run(wk, A(wc, 4))
    local a = stats_get("m2 nested call after")
    check_results("m2 nested call differential", ro, rw)
    check(rw.ok and rw.res.n == 1 and rw.res[1] == 5,
          "m2 nested call explicit result 5 (count 1)")
    expect_stat(a, "fallbacks", b.fallbacks, "m2 nested call fallbacks")
    expect_stat(a, "executed", b.executed + 1, "m2 nested call executed")
    expect_stat(a, "compiled", b.compiled, "m2 nested call compiled")
    expect_stat(a, "rejected", b.rejected, "m2 nested call rejected")
    if INSNS_DYNAMIC then
      check(a.xi_insns > b.xi_insns, "m2 nested call dynamic xi_insns")
    end
    local d0 = safe_dump(kfn, "m2 nested call dump")
    local ok_ld, loaded = pcall(loadstring_fn, d0 or "")
    if check(ok_ld and type(loaded) == "function", "m2 nested call reload") then
      local wl = compile_accept(loaded, "m2 nested call reload compile")
      if wl then
        check(safe_dump(loaded, "m2 nested call reload dump") == d0,
              "m2 nested call reloaded dump identical")
        check_results("m2 nested call reloaded differential",
          run(loaded, A(wc, 4)), run(wl, A(wc, 4)))
      end
    end
  end

  local r2fn = load_expr("m2_ret2", "function(x) return x, x + 1 end")
  local wr2 = r2fn and compile_accept(r2fn, "m2_ret2")
  local r4fn = load_expr("m2_ret4",
    "function(x) local t = {} t[1] = x return x, \"s\", t, nil end")
  local wr4 = r4fn and compile_accept(r4fn, "m2_ret4")
  if check(r2fn and wr2 and r4fn and wr4,
           "m2 expanded multiple returns compile") then
    local ro2 = run(r2fn, A(7))
    local b2 = stats_get("m2 ret2 before")
    local rw2 = run(wr2, A(7))
    local a2 = stats_get("m2 ret2 after")
    check_results("m2 ret2 differential", ro2, rw2)
    check(rw2.ok and rw2.res.n == 2 and rw2.res[1] == 7 and
          rw2.res[2] == 8, "m2 ret2 explicit count 2/values")
    counter_accept_xi(b2, a2, "m2 ret2")
    local ro4 = run(r4fn, A(7))
    local b4 = stats_get("m2 ret4 before")
    local rw4 = run(wr4, A(7))
    local a4 = stats_get("m2 ret4 after")
    check_results("m2 ret4 differential", ro4, rw4)
    check(rw4.ok and rw4.res.n == 4 and rw4.res[1] == 7 and
          rw4.res[2] == "s" and type(rw4.res[3]) == "table" and
          rw4.res[4] == nil, "m2 ret4 explicit count 4/values")
    counter_accept_xi(b4, a4, "m2 ret4")
    local d0 = safe_dump(r4fn, "m2 ret4 dump")
    local ok_ld, loaded = pcall(loadstring_fn, d0 or "")
    if check(ok_ld and type(loaded) == "function", "m2 ret4 reload") then
      local wl = compile_accept(loaded, "m2 ret4 reload compile")
      if wl then
        check_results("m2 ret4 reloaded differential",
          run(loaded, A(3)), run(wl, A(3)))
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Entry guards and statically numeric-required fixed params (M0 contract)
-- ---------------------------------------------------------------------------
stats_reset("entry guard start")
do
  local nadd = load_expr("entry_add", "function(a, b) return a + b end")
  local w = nadd and compile_accept(nadd, "entry_add")
  if w then
    local good_before = stats_get("entry_add numeric before")
    local ro = run(nadd, A(2, 3))
    local rw = run(w, A(2, 3))
    check_results("entry_add numeric", ro, rw)
    local good_after = stats_get("entry_add numeric after")
    counter_accept_xi(good_before, good_after, "entry_add numeric")

    -- Extra non-number args beyond fixed numeric params must not fallback.
    local extra_before = stats_get("entry_add extra before")
    local rox = run(nadd, A(2, 3, "extra", {}))
    local rwx = run(w, A(2, 3, "extra", {}))
    check_results("entry_add extra args", rox, rwx)
    counter_accept_xi(extra_before, stats_get("entry_add extra after"),
                      "entry_add extra args")

    local bad = {
      { "missing_both", A() },
      { "missing_b", A(1) },
      { "nil_b", A(1, nil) },
      { "string_a", A("2", 3) },
      { "string_b", A(2, "3") },
      { "bool_a", A(true, 3) },
      { "table_b", A(2, {}) },
      { "func_a", A(function() end, 3) },
      { "inf_string", A("inf", 1) },
    }
    for _, case in ipairs(bad) do
      local before = stats_get("entry_add " .. case[1] .. " before")
      local r_o = run(nadd, case[2])
      local r_w = run(w, case[2])
      check_results("entry_add fallback " .. case[1], r_o, r_w)
      counter_entry_fallback(before,
        stats_get("entry_add " .. case[1] .. " after"),
        "entry_add fallback " .. case[1])
    end
  end

  -- Every numeric-required parameter triggers entry fallback; check a 3-arg
  -- expression and comparison/loop functions too.
  local ncmp = load_expr("entry_cmp",
    "function(a, b, c) local s = a * b if s < c then return s end " ..
    "return -c end")
  local wc = ncmp and compile_accept(ncmp, "entry_cmp")
  if wc then
    local vs = { A(2, 3, 5), A(2, 3, "5"), A("2", 3, 5), A(2, nil, 5),
                 A(true, 3, 5), A(2, {}, 5), A(2, 3) }
    for i, a in ipairs(vs) do
      local before = stats_get("entry_cmp #" .. i .. " before")
      local ro = run(ncmp, a)
      local rw = run(wc, a)
      check_results("entry_cmp #" .. i, ro, rw)
      local numeric = true
      for j = 1, 3 do
        if type(a[j]) ~= "number" then numeric = false end
      end
      if numeric then
        counter_accept_xi(before, stats_get("entry_cmp #" .. i .. " after"),
                          "entry_cmp #" .. i)
      else
        counter_entry_fallback(before,
          stats_get("entry_cmp #" .. i .. " after"), "entry_cmp #" .. i)
      end
    end
  end

  -- Param not statically numeric-required (NOT / identity / unused / table
  -- value storage) must accept general TValues on the XI path.
  local general = {
    { "not_any", "function(x) return not x end" },
    { "identity_any", "function(x) return x end" },
    { "unused_any", "function(x) return 1 end" },
    { "store_any", "function(x) local t = {} t[1] = x return t[1] end" },
  }
  for gi, g in ipairs(general) do
    local fn = load_expr("entry_general_" .. g[1], g[2])
    local wg = fn and compile_accept(fn, "entry_general_" .. g[1])
    if wg then
      for i = 1, #VALUE_OBJS do
        local v = VALUE_OBJS[i][2]
        local lbl = "entry_general_" .. g[1] .. " " .. VALUE_OBJS[i][1]
        local before = stats_get(lbl .. " before")
        local ro = run(fn, A(v))
        local rw = run(wg, A(v))
        check_results(lbl, ro, rw)
        counter_accept_xi(before, stats_get(lbl .. " after"), lbl)
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Table-read entry/metatable guards and read-only input table probes
-- ---------------------------------------------------------------------------
stats_reset("table guard start")
do
  -- Direct TGETS plain table accepted on XI path.
  local getx = load_expr("tget_plain", "function(t) return t.x end")
  local wgx = getx and compile_accept(getx, "tget_plain")
  if wgx then
    local plain = { x = 42 }
    local snap = snapshot_table(plain)
    local before = stats_get("tget_plain accepted before")
    local ro = run(getx, A(plain))
    local rw = run(wgx, A(plain))
    check_results("tget_plain accepted", ro, rw)
    counter_accept_xi(before, stats_get("tget_plain accepted after"),
                      "tget_plain accepted")
    check(table_unchanged(plain, snap), "tget_plain: input unchanged")

    -- Missing key nil without metatable.
    local empty = {}
    local esnap = snapshot_table(empty)
    local b2 = stats_get("tget_plain missing before")
    local ro2 = run(getx, A(empty))
    local rw2 = run(wgx, A(empty))
    check_results("tget_plain missing key", ro2, rw2)
    counter_accept_xi(b2, stats_get("tget_plain missing after"),
                      "tget_plain missing key")
    check(table_unchanged(empty, esnap), "tget_plain: empty input unchanged")
  end

  -- Table with metatable: present key does not invoke __index; missing key
  -- must match __index exactly including side effects. A raw XI get must never
  -- silently bypass metamethods.
  local function metatable_probe(label, src, mkarg)
    local fn = load_expr(label, src)
    local w = fn and compile_accept(fn, label)
    if not w then return end
    local calls = 0
    local mt = {
      __index = function(t, k)
        calls = calls + 1
        return "idx:" .. tostring(k)
      end,
    }
    local t = mkarg(mt)
    local snap = snapshot_table(t)
    for _, k in ipairs({ "present", "missing" }) do
      local calls_o, calls_w
      local before = stats_get(label .. " " .. k .. " before")
      calls = 0
      local ro = run(fn, A(t, k))
      calls_o = calls
      calls = 0
      local rw = run(w, A(t, k))
      calls_w = calls
      check_results(label .. " " .. k, ro, rw)
      check(calls_o == calls_w,
            label .. " " .. k .. ": __index side-effect count matches (" ..
            fmt(calls_o) .. " vs " .. fmt(calls_w) .. ")")
      local after = stats_get(label .. " " .. k .. " after")
      expect_stat(after, "compiled", before.compiled, label .. " " .. k)
      expect_stat(after, "rejected", before.rejected, label .. " " .. k)
      local fb = after.fallbacks - before.fallbacks
      local ex = after.executed - before.executed
      if k == "missing" then
        check(fb == 1, label .. " missing: fallback for metatable __index (got " ..
              fmt(fb) .. ")")
        -- Either entry guard (no XI execution) or runtime guard before raw
        -- lookup is permitted; result and __index side effects already exact.
        if fb == 1 then
          check(ex == 0, label .. " missing: fallback executed unchanged")
          if after.xi_insns == before.xi_insns then
            check_extra_stats(before, after, label .. " missing", "same")
          else
            check_extra_stats(before, after, label .. " missing rt", "inc")
          end
        end
      else
        check((fb == 0 and ex == 1) or (fb == 1 and ex == 0),
              label .. " present: accepted or entry fallback (fb=" .. fmt(fb) ..
              " ex=" .. fmt(ex) .. ")")
        if fb == 1 then
          expect_stat(after, "xi_insns", before.xi_insns,
                      label .. " present fallback")
          check_extra_stats(before, after, label .. " present", "same")
        else
          check_extra_stats(before, after, label .. " present", "same")
        end
      end
      check(table_unchanged(t, snap), label .. " " .. k .. ": input unchanged")
    end
  end

  metatable_probe("tget_meta_param", "function(t, k) return t[k] end",
    function(mt)
      return setmetatable({ present = "raw-value" }, mt)
    end)

  -- __index as a table (no side effect but value must match).
  local idxfn = load_expr("tget_meta_table",
    "function(t, k) return t[k] end")
  local widx = idxfn and compile_accept(idxfn, "tget_meta_table")
  if widx then
    local t = setmetatable({}, { __index = { missing = "from-table" } })
    local snap = snapshot_table(t)
    local ro = run(idxfn, A(t, "missing"))
    local rw = run(widx, A(t, "missing"))
    check_results("tget_meta_table missing", ro, rw)
    check(ro.ok and ro.res[1] == "from-table",
          "tget_meta_table: oracle __index table anchor")
    check(table_unchanged(t, snap), "tget_meta_table: input unchanged")
  end

  -- Non-table value for table-read-required param: must match original exactly
  -- (including string metatable lookup) and not raw-index a non-table.
  local getfield = load_expr("tget_field", "function(t) return t.x end")
  local wgf = getfield and compile_accept(getfield, "tget_field")
  if wgf then
    local non_tables = {
      { "nil", nil }, { "string", "abc" }, { "number", 7 },
      { "bool", true }, { "function", function() end },
    }
    for _, nt in ipairs(non_tables) do
      local before = stats_get("tget_field " .. nt[1] .. " before")
      local ro = run(getfield, A(nt[2]))
      local rw = run(wgf, A(nt[2]))
      check_results("tget_field " .. nt[1], ro, rw)
      local after = stats_get("tget_field " .. nt[1] .. " after")
      expect_stat(after, "compiled", before.compiled,
                  "tget_field " .. nt[1])
      expect_stat(after, "rejected", before.rejected,
                  "tget_field " .. nt[1])
      -- Missing/non-table argument for a table-read-required param is an
      -- entry guard: no XI instruction execution and no mid-run counter.
      check(after.fallbacks == before.fallbacks + 1,
            "tget_field " .. nt[1] .. ": fallback on non-table (got " ..
            fmt(after.fallbacks - before.fallbacks) .. ")")
      check(after.executed == before.executed,
            "tget_field " .. nt[1] .. ": executed unchanged")
      expect_stat(after, "xi_insns", before.xi_insns,
                  "tget_field " .. nt[1] .. " entry guard")
      check_extra_stats(before, after, "tget_field " .. nt[1], "same")
    end
  end

  -- Loaded table read whose table has a metatable: TGETS/TGETV guard must
  -- still avoid raw metamethod bypass (or reject cleanly if unsupported).
  local nested = load_expr("tget_nested_meta",
    "function(t, k) return t.inner[k] end")
  if nested then
    local okc, wn, err = pcall(xi.compile, nested)
    check(okc, "tget_nested_meta: compile did not throw (" .. fmt(wn) .. ")")
    if okc and wn == nil then
      check(type(err) == "string" and #err > 0,
            "tget_nested_meta: clean rejection error string")
      check(run(nested, A({ inner = {} }, "x")).ok,
            "tget_nested_meta: original works")
    elseif okc and type(wn) == "function" then
      local calls = 0
      local inner = setmetatable({ present = "raw" }, {
        __index = function(_, k)
          calls = calls + 1
          return "nested-index:" .. tostring(k)
        end,
      })
      local outer = { inner = inner }
      local snap_o = snapshot_table(outer)
      local snap_i = snapshot_table(inner)
      for _, k in ipairs({ "present", "missing" }) do
        local nb = stats_get("tget_nested_meta " .. k .. " before")
        calls = 0
        local ro = run(nested, A(outer, k))
        local co = calls
        calls = 0
        local rw = run(wn, A(outer, k))
        local cw = calls
        check_results("tget_nested_meta " .. k, ro, rw)
        counter_runtime_fallback(nb,
          stats_get("tget_nested_meta " .. k .. " after"),
          "tget_nested_meta " .. k)
        check(co == cw, "tget_nested_meta " .. k ..
              ": __index side-effect count matches (" .. fmt(co) .. " vs " ..
              fmt(cw) .. ")")
        check(table_unchanged(outer, snap_o),
              "tget_nested_meta " .. k .. ": outer unchanged")
        check(table_unchanged(inner, snap_i),
              "tget_nested_meta " .. k .. ": inner unchanged")
      end
    else
      check(false, "tget_nested_meta: unexpected compile result " .. fmt(wn))
    end
  end
end

-- ---------------------------------------------------------------------------
-- Runtime guards / deferred fallback: arithmetic, ordered comparisons,
-- equality, table keys, and effect safety before mid-run fallback.
-- ---------------------------------------------------------------------------
stats_reset("runtime guard start")
do
  local function make_meta(meta)
    local counter = 0
    local mt = {}
    for k, fn in pairs(meta) do
      mt[k] = function(a, b)
        counter = counter + 1
        return fn(a, b)
      end
    end
    return mt, function() return counter end, function() counter = 0 end
  end

  -- Arithmetic runtime guard on table-loaded values. Plain input table has no
  -- metatable, so entry guards allow XI; non-number operands must trigger
  -- deferred original fallback with exact semantics.
  local arith_cases = {
    {
      "g_add", "function(t) return t[1] + t[2] end",
      {
        { "num", { 2, 3.5 } },
        { "num_nan", { NAN, 1 } },
        { "num_inf", { INF, 1 } },
        { "string_numeric", { "7", "2" } },
        { "string_space", { " 3 ", 2 } },
        { "string_mixed", { "2.5", 4 } },
        { "string_bad", { "abc", 1 } },
        { "bool", { true, 1 } },
        { "nil", { nil, 1 } },
        { "table_plain", { {}, 1 } },
      },
    },
    {
      "g_mod", "function(t) return t[1] % t[2] end",
      {
        { "num", { -7, 3 } },
        { "string_numeric", { "7", "3" } },
        { "string_bad", { "x", 3 } },
      },
    },
    {
      "g_unm", "function(t) return -t[1] end",
      {
        { "num", { 2.5 } },
        { "string_numeric", { "7" } },
        { "string_bad", { "x" } },
        { "bool", { true } },
      },
    },
    {
      "g_lt", "function(t) return t[1] < t[2] end",
      {
        { "num", { 1, 2 } },
        { "num_nan", { NAN, 1 } },
        { "string_lex", { "7", "10" } },
        { "string_mixed", { "2", 10 } },
        { "bool", { true, false } },
        { "table_plain", { {}, {} } },
      },
    },
    {
      "g_le", "function(t) return t[1] <= t[2] end",
      {
        { "num", { 1, 1 } },
        { "string_lex", { "10", "7" } },
        { "nil", { nil, 1 } },
      },
    },
  }

  for _, gc in ipairs(arith_cases) do
    local fn = load_expr(gc[1], gc[2])
    local w = fn and compile_accept(fn, gc[1])
    if w then
      for _, vc in ipairs(gc[3]) do
        local a = A(vc[2])
        local lbl = gc[1] .. " " .. vc[1]
        local r0 = run(fn, a)
        if vc[1] == "num" or vc[1] == "num_nan" or vc[1] == "num_inf" then
          local before = stats_get(lbl .. " before")
          local rw = run(w, a)
          check_results(lbl, r0, rw)
          counter_accept_xi(before, stats_get(lbl .. " after"), lbl)
        else
          local before = stats_get(lbl .. " before")
          local rw = run(w, a)
          check_results(lbl, r0, rw)
          counter_runtime_fallback(before, stats_get(lbl .. " after"), lbl)
        end
      end
    end
  end

  -- Metamethod arithmetic/comparison: __add, __mod, __unm, __lt.
  -- __add both operands tables with same metatable (Lua arithmetic metamethod
  -- is looked up on either operand).
  do
    local mt, getcnt, reset = make_meta({
      __add = function(a, b)
        local av = type(a) == "table" and a.v or a
        local bv = type(b) == "table" and b.v or b
        return av + bv
      end,
    })
    local a = setmetatable({ v = 10 }, mt)
    local b = setmetatable({ v = 32 }, mt)
    local fn = load_expr("meta_add", "function(t) return t[1] + t[2] end")
    local w = fn and compile_accept(fn, "meta_add")
    if w then
      local before = stats_get("meta_add before")
      reset(); local ro = run(fn, A({ a, b }))
      local co = getcnt()
      reset(); local rw = run(w, A({ a, b }))
      local cw = getcnt()
      check_results("meta_add", ro, rw)
      check(ro.ok and ro.res[1] == 42, "meta_add: oracle __add anchor")
      check(co == cw and co == 1, "meta_add: __add side-effect count matches (" ..
            fmt(co) .. " vs " .. fmt(cw) .. ")")
      counter_runtime_fallback(before, stats_get("meta_add after"), "meta_add")
    end
  end
  do
    local mt, getcnt, reset = make_meta({
      __lt = function(a, b) return true end,
    })
    local a = setmetatable({}, mt)
    local b = setmetatable({}, mt)
    local fn = load_expr("meta_lt", "function(t) return t[1] < t[2] end")
    local w = fn and compile_accept(fn, "meta_lt")
    if w then
      local before = stats_get("meta_lt before")
      reset(); local ro = run(fn, A({ a, b }))
      local co = getcnt()
      reset(); local rw = run(w, A({ a, b }))
      local cw = getcnt()
      check_results("meta_lt", ro, rw)
      check(ro.ok and ro.res[1] == true, "meta_lt: oracle __lt anchor")
      check(co == cw and co >= 1, "meta_lt: __lt side-effect count matches (" ..
            fmt(co) .. " vs " .. fmt(cw) .. ")")
      counter_runtime_fallback(before, stats_get("meta_lt after"), "meta_lt")
    end
  end
  do
    local mt, getcnt, reset = make_meta({
      __unm = function(a) return 99 end,
    })
    local a = setmetatable({}, mt)
    local fn = load_expr("meta_unm", "function(t) return -t[1] end")
    local w = fn and compile_accept(fn, "meta_unm")
    if w then
      local before = stats_get("meta_unm before")
      reset(); local ro = run(fn, A({ a }))
      local co = getcnt()
      reset(); local rw = run(w, A({ a }))
      local cw = getcnt()
      check_results("meta_unm", ro, rw)
      check(ro.ok and ro.res[1] == 99, "meta_unm: oracle __unm anchor")
      check(co == cw and co == 1, "meta_unm: __unm side-effect count matches")
      counter_runtime_fallback(before, stats_get("meta_unm after"), "meta_unm")
    end
  end

  -- Equality: exact scalar semantics on XI path; non-scalar/metamethod cases
  -- fallback to original exact semantics.
  local eqfn = load_expr("g_eq", "function(t) return t[1] == t[2] end")
  local weq = eqfn and compile_accept(eqfn, "g_eq")
  if weq then
    local scalar_pairs = {
      { "nil_nil", nil, nil, true },
      { "nil_false", nil, false, false },
      { "false_false", false, false, true },
      { "true_false", true, false, false },
      { "num_num", 2, 2, true },
      { "num_str", 2, "2", false },
      { "negzero_zero", NEG_ZERO, 0, true },
      { "nan_nan", NAN, NAN, false },
      { "str_str", "abc", "abc", true },
      { "str_diff", "abc", "abd", false },
      { "str_empty", "", "", true },
      { "str_numstr", "2", "2", true },
    }
    for _, pc in ipairs(scalar_pairs) do
      local a = A({ pc[2], pc[3] })
      local lbl = "g_eq " .. pc[1]
      local before = stats_get(lbl .. " before")
      local ro = run(eqfn, a)
      local rw = run(weq, a)
      check_results(lbl, ro, rw)
      check(ro.ok and ro.res[1] == pc[4],
            lbl .. ": explicit equality anchor expected " ..
            tostring(pc[4]) .. " got " .. fmt(ro.res[1]))
      counter_accept_xi(before, stats_get(lbl .. " after"), lbl)
    end

    local shared_tab = { q = 1 }
    local shared_fn = function() end
    local shared_thread = coroutine.create(function() end)
    local shared_ud = io and io.stdout or nil
    local nonscalar_pairs = {
      { "table_table_diff", {}, {} },
      { "table_same", shared_tab, shared_tab },
      { "table_scalar", {}, 1 },
      { "func_func_diff", function() end, function() end },
      { "func_same", shared_fn, shared_fn },
      { "func_scalar", shared_fn, 1 },
    }
    if shared_ud then
      nonscalar_pairs[#nonscalar_pairs + 1] = { "ud_same", shared_ud, shared_ud }
      nonscalar_pairs[#nonscalar_pairs + 1] = { "ud_scalar", shared_ud, 1 }
    end
    nonscalar_pairs[#nonscalar_pairs + 1] =
      { "thread_same", shared_thread, shared_thread }
    nonscalar_pairs[#nonscalar_pairs + 1] =
      { "thread_diff", coroutine.create(function() end),
        coroutine.create(function() end) }
    if ffi_mod then
      local okc1, c1 = pcall(function() return ffi_mod.new("int", 5) end)
      local okc2, c2 = pcall(function() return ffi_mod.new("int", 6) end)
      if okc1 and okc2 then
        nonscalar_pairs[#nonscalar_pairs + 1] =
          { "cdata_same", c1, c1 }
        nonscalar_pairs[#nonscalar_pairs + 1] =
          { "cdata_diff", c1, c2 }
        nonscalar_pairs[#nonscalar_pairs + 1] =
          { "cdata_scalar", c1, 5 }
      end
    end
    for _, pc in ipairs(nonscalar_pairs) do
      local a = A({ pc[2], pc[3] })
      local lbl = "g_eq " .. pc[1]
      local before = stats_get(lbl .. " before")
      local ro = run(eqfn, a)
      local rw = run(weq, a)
      check_results(lbl, ro, rw)
      local after = stats_get(lbl .. " after")
      counter_runtime_fallback(before, after, lbl)
    end

    -- Table __eq metamethod and side-effect count.
    local eq_calls = 0
    local mt = {
      __eq = function(a, b)
        eq_calls = eq_calls + 1
        return true
      end,
    }
    local ea = setmetatable({}, mt)
    local eb = setmetatable({}, mt)
    local before = stats_get("g_eq __eq before")
    eq_calls = 0; local ro = run(eqfn, A({ ea, eb }))
    local co = eq_calls
    eq_calls = 0; local rw = run(weq, A({ ea, eb }))
    local cw = eq_calls
    check_results("g_eq __eq", ro, rw)
    check(ro.ok and ro.res[1] == true, "g_eq __eq: oracle anchor")
    check(co == cw and co == 1, "g_eq __eq: __eq side-effect count matches (" ..
          fmt(co) .. " vs " .. fmt(cw) .. ")")
    counter_runtime_fallback(before, stats_get("g_eq __eq after"),
                             "g_eq __eq")
  end

  -- Table keys: get and set with nil/NaN/table/function/bool/string/number.
  local kget = load_expr("g_key_get", "function(t, k) return t[k] end")
  local wkget = kget and compile_accept(kget, "g_key_get")
  if wkget then
    local tab_key = { marker = "tabkey" }
    local fn_key = function() end
    local keyspecs = {
      { "nil", nil, true }, { "nan", NAN, true },
      { "true", true, false }, { "false", false, false },
      { "string", "s", false }, { "number", 2, false },
      { "float", 2.5, false }, { "table", tab_key, true },
      { "function", fn_key, true },
    }
    local t = {
      s = "strval", [2] = "numval", [2.5] = "floatval",
      [true] = "trueval", [false] = "falseval",
      [tab_key] = "tabval", [fn_key] = "fnval",
    }
    local snap = snapshot_table(t)
    for _, ks in ipairs(keyspecs) do
      local a = A(t, ks[2])
      local lbl = "g_key_get " .. ks[1]
      local before = stats_get(lbl .. " before")
      local ro = run(kget, a)
      local rw = run(wkget, a)
      check_results(lbl, ro, rw)
      local after = stats_get(lbl .. " after")
      expect_stat(after, "compiled", before.compiled, lbl)
      expect_stat(after, "rejected", before.rejected, lbl)
      if ks[3] then
        counter_runtime_fallback(before, after, lbl)
      else
        counter_accept_xi(before, after, lbl)
      end
      check(table_unchanged(t, snap), lbl .. ": input table unchanged")
    end
    -- Missing scalar/table keys return one nil result.
    for _, ks in ipairs({ { "nil", nil }, { "nan", NAN }, { "table", {} } }) do
      local ro = run(kget, A({}, ks[2]))
      local rw = run(wkget, A({}, ks[2]))
      check_results("g_key_get missing " .. ks[1], ro, rw)
      if ro.ok then
        check(ro.res.n == 1 and ro.res[1] == nil,
              "g_key_get missing " .. ks[1] .. ": one nil result")
      end
    end
  end

  local kset = load_expr("g_key_set",
    "function(k, v) local t = {} t[k] = v t[1] = v return t end")
  local wkset = kset and compile_accept(kset, "g_key_set")
  if wkset then
    local tab_key = { marker = "tabkey" }
    local fn_key = function() end
    local set_specs = {
      { "nil", nil, "v", true },
      { "nan", NAN, "v", true },
      { "true", true, "tv", false },
      { "false", false, "fv", false },
      { "string", "sk", "sv", false },
      { "number", 7, "nv", false },
      { "float", 2.5, "flv", false },
      { "table", tab_key, "tblv", true },
      { "function", fn_key, "fnv", true },
    }
    for _, ks in ipairs(set_specs) do
      local a = A(ks[2], ks[3])
      local lbl = "g_key_set " .. ks[1]
      local before = stats_get(lbl .. " before")
      local ro = run(kset, a)
      local rw = run(wkset, a)
      check_results(lbl, ro, rw)
      local after = stats_get(lbl .. " after")
      expect_stat(after, "compiled", before.compiled, lbl)
      expect_stat(after, "rejected", before.rejected, lbl)
      if ks[1] == "nil" or ks[1] == "nan" then
        check(not ro.ok and not rw.ok,
              lbl .. ": invalid key must error in both (ro.ok=" ..
              tostring(ro.ok) .. " rw.ok=" .. tostring(rw.ok) .. ")")
        if ro.ok == false and rw.ok == false then
          check(type(ro.err) == "string" and type(rw.err) == "string" and
                #ro.err > 0,
                lbl .. ": stable string error")
          check_results(lbl .. " error", ro, rw)
        end
        counter_runtime_fallback(before, after, lbl)
      elseif ks[4] then
        -- table/function keys are unsupported by the raw key guard -> exact
        -- original fallback, not silent XI key handling.
        check_ok(lbl, rw)
        counter_runtime_fallback(before, after, lbl)
        if rw.ok then
          local rt = rw.res[1]
          check(rt[ks[2]] == ks[3] and rt[1] == ks[3],
                lbl .. ": fallback local table contains key/value and [1]")
        end
      else
        check_ok(lbl, rw)
        counter_accept_xi(before, after, lbl)
        if rw.ok then
          local rt = rw.res[1]
          check(rt[ks[2]] == ks[3] and rt[1] == ks[3],
                lbl .. ": returned local table contains key/value and [1]")
        end
      end
    end
  end

  -- Effect safety before mid-run fallback: local table mutations happen before
  -- an arithmetic guard fails; external/input tables must remain unchanged,
  -- result/error exact, and local tables must be collectable.
  local eff = load_expr("eff_local_mut",
    "function(t, x) local u = {} u[1] = x u.s = \"mut\" " ..
    "local y = t[1] u[2] = y + 1 return u end")
  local weff = eff and compile_accept(eff, "eff_local_mut")
  if weff then
    local t_good = { 2 }
    local t_str = { "7" }
    local t_bad = { {} }
    local snap_good = snapshot_table(t_good)
    local snap_str = snapshot_table(t_str)
    local snap_bad = snapshot_table(t_bad)
    local x_tab = { marker = "x" }

    -- Accepted path with numeric t[1].
    local before = stats_get("eff_local_mut accepted before")
    local ro = run(eff, A(t_good, x_tab))
    local rw = run(weff, A(t_good, x_tab))
    check_results("eff_local_mut accepted", ro, rw)
    counter_accept_xi(before, stats_get("eff_local_mut accepted after"),
                      "eff_local_mut accepted")
    check(table_unchanged(t_good, snap_good),
          "eff_local_mut accepted: input unchanged")
    do
      local rt = rw.ok and rw.res[1]
      if check(type(rt) == "table", "eff_local_mut accepted: result is table") then
        check(rt[1] == x_tab and rt.s == "mut" and rt[2] == 3,
              "eff_local_mut accepted: explicit table fields")
      end
    end

    -- Mid-run arithmetic guard failure due to numeric string coercion.
    before = stats_get("eff_local_mut string before")
    ro = run(eff, A(t_str, x_tab))
    rw = run(weff, A(t_str, x_tab))
    check_results("eff_local_mut string fallback", ro, rw)
    counter_runtime_fallback(before, stats_get("eff_local_mut string after"),
                             "eff_local_mut string fallback")
    check(table_unchanged(t_str, snap_str),
          "eff_local_mut string: input unchanged")
    if check_ok("eff_local_mut string result", rw) then
      local rt = rw.res[1]
      check(type(rt) == "table" and rt[1] == x_tab and rt.s == "mut" and
            rt[2] == 8,
            "eff_local_mut string: fallback result table intact")
    end

    -- Mid-run arithmetic guard failure that errors on table value.
    before = stats_get("eff_local_mut error before")
    ro = run(eff, A(t_bad, x_tab))
    rw = run(weff, A(t_bad, x_tab))
    check_results("eff_local_mut error fallback", ro, rw)
    check(not ro.ok and not rw.ok,
          "eff_local_mut error: both error")
    counter_runtime_fallback(before, stats_get("eff_local_mut error after"),
                             "eff_local_mut error fallback")
    check(table_unchanged(t_bad, snap_bad),
          "eff_local_mut error: input unchanged")
    collectgarbage("collect")

    -- Mid-run metamethod result and side effect.
    local mt, getcnt, reset = make_meta({
      __add = function(a, b) return 55 end,
    })
    local mt_tab = setmetatable({}, mt)
    local t_meta = { mt_tab }
    local snap_meta = snapshot_table(t_meta)
    before = stats_get("eff_local_mut meta before")
    reset(); ro = run(eff, A(t_meta, x_tab))
    local co = getcnt()
    reset(); rw = run(weff, A(t_meta, x_tab))
    local cw = getcnt()
    check_results("eff_local_mut meta fallback", ro, rw)
    check(co == cw and co == 1,
          "eff_local_mut meta: __add side-effect count matches")
    counter_runtime_fallback(before, stats_get("eff_local_mut meta after"),
                             "eff_local_mut meta fallback")
    check(table_unchanged(t_meta, snap_meta),
          "eff_local_mut meta: input unchanged")
    if rw.ok and type(rw.res[1]) == "table" then
      check(rw.res[1][2] == 55 and rw.res[1].s == "mut",
            "eff_local_mut meta: fallback result fields")
    end

    -- Loop local mutations before arithmetic guard failure + repeated GC.
    local eff2 = load_expr("eff_loop_mut",
      "function(t, n) local u = {} local i = 0 while i < n do " ..
      "u[i] = i i = i + 1 end local y = t[1] + 1 u.k = \"done\" return u end")
    local weff2 = eff2 and compile_accept(eff2, "eff_loop_mut")
    if weff2 then
      for it = 1, 30 do
        local t_s = { "5" }
        local snap = snapshot_table(t_s)
        local b = stats_get("eff_loop_mut iter before")
        local r_o = run(eff2, A(t_s, 5))
        local r_w = run(weff2, A(t_s, 5))
        check_results("eff_loop_mut fallback iter #" .. it, r_o, r_w)
        if it <= 3 then
          counter_runtime_fallback(b, stats_get("eff_loop_mut iter after"),
                                   "eff_loop_mut iter " .. it)
        end
        check(table_unchanged(t_s, snap),
              "eff_loop_mut iter #" .. it .. ": input unchanged")
        if r_w.ok and type(r_w.res[1]) == "table" then
          check(r_w.res[1].k == "done" and r_w.res[1][4] == 4,
                "eff_loop_mut iter #" .. it .. ": fallback table values")
        end
        if it % 5 == 0 then collectgarbage("collect") end
      end
      -- Accepted path for same function.
      local t_s = { 3 }
      local b = stats_get("eff_loop_mut accepted before")
      local ro2 = run(eff2, A(t_s, 3))
      local rw2 = run(weff2, A(t_s, 3))
      check_results("eff_loop_mut accepted", ro2, rw2)
      counter_accept_xi(b, stats_get("eff_loop_mut accepted after"),
                        "eff_loop_mut accepted")
      collectgarbage("collect")
    end
  end
end

-- ---------------------------------------------------------------------------
-- GC / rooting / lifetime / weak tables / large ndefs
-- ---------------------------------------------------------------------------
stats_reset("gc start")
collectgarbage("collect")
do
  -- Low GC pause threshold attempt (supported options guarded by pcall).
  local pause_ok = pcall(collectgarbage, "setpause", 50)
  local step_ok = pcall(collectgarbage, "setstepmul", 100)

  -- Long XI loop allocating local tables: GC must run safely inside TNEW/TSET.
  local build = load_expr("gc_loop_tables",
    "function(n, s) local acc = {} local i = 0 " ..
    "while i < n do local t = {} t[1] = i t.s = s acc[i] = t i = i + 1 end " ..
    "return acc end")
  local wbuild = build and compile_accept(build, "gc_loop_tables")
  if wbuild then
    local ro = run(build, A(2000, "tag"))
    local rw = run(wbuild, A(2000, "tag"))
    check_results("gc_loop_tables 2000", ro, rw)
    collectgarbage("collect")
    if check_ok("gc_loop_tables result", rw) then
      local acc = rw.res[1]
      check(type(acc) == "table", "gc_loop_tables: result table")
      if type(acc) == "table" then
        check(acc[0].s == "tag" and acc[0][1] == 0,
              "gc_loop_tables: element 0 intact after GC")
        check(acc[1999].s == "tag" and acc[1999][1] == 1999,
              "gc_loop_tables: element 1999 intact after GC")
        check(acc[1000].s == "tag" and acc[1000][1] == 1000,
              "gc_loop_tables: element 1000 intact after GC")
        check(acc[2000] == nil and #acc == #ro.res[1],
              "gc_loop_tables: sequence ends consistently (len=" ..
              fmt(#acc) .. ")")
      end
    end
    -- Repeated medium loops with GC between calls; keep some results alive.
    local kept = {}
    for it = 1, 12 do
      local r = run(wbuild, A(200, "k" .. it))
      check_ok("gc_loop_tables repeated #" .. it, r)
      if it % 4 == 0 and r.ok then kept[#kept + 1] = r.res[1] end
      if it % 3 == 0 then collectgarbage("collect") end
    end
    collectgarbage("collect")
    for i, t in ipairs(kept) do
      check(type(t) == "table" and t[199].s == "k" .. (i * 4),
            "gc_loop_tables kept table #" .. i .. " intact after GC")
    end
    kept = nil
    collectgarbage("collect")
  end

  -- String constants survive GC and dynamic compile/drop cycles.
  local kept_str_w = {}
  for i = 1, 60 do
    local src = "function() return \"gc-str-" .. i .. "\" end"
    local f = load_expr("gc_str_" .. i, src)
    if f then
      local d0 = safe_dump(f, "gc_str_" .. i)
      local w = compile_accept(f, "gc_str_" .. i)
      if w then
        local r = run(w, A())
        check_ok("gc_str call #" .. i, r)
        if r.ok then
          check(r.res.n == 1 and r.res[1] == "gc-str-" .. i,
                "gc_str value #" .. i .. " matches")
        end
        if i % 9 == 0 then kept_str_w[#kept_str_w + 1] = { w, i } end
      end
      if d0 then
        local d1 = safe_dump(f, "gc_str_" .. i .. " after")
        check(d1 == d0, "gc_str dump unchanged #" .. i)
      end
    end
    if i % 10 == 0 then collectgarbage("collect") end
  end
  collectgarbage("collect")
  for i, wi in ipairs(kept_str_w) do
    local r = run(wi[1], A())
    check_ok("gc_str kept wrapper #" .. i, r)
    if r.ok then
      check(r.res.n == 1 and r.res[1] == "gc-str-" .. wi[2],
            "gc_str kept wrapper #" .. i .. " value intact after GC")
    end
  end
  kept_str_w = nil
  collectgarbage("collect")

  -- Returned local table with string constant fields survives GC; weak table
  -- entry behavior is safe.
  local mk = load_expr("gc_table_ret",
    "function(x) local t = {} t.s = \"kept\" t[1] = x return t end")
  local wmk = mk and compile_accept(mk, "gc_table_ret")
  if wmk then
    local weak
    local function build_weak_phase()
      local wk = setmetatable({}, { __mode = "k" })
      local strong = {}
      for i = 1, 80 do
        local r = run(wmk, A(i))
        check_ok("gc_table_ret call #" .. i, r)
        if r.ok then
          local t = r.res[1]
          check(type(t) == "table" and t.s == "kept" and t[1] == i,
                "gc_table_ret fields #" .. i)
          if i % 10 == 0 then
            wk[t] = "weak-" .. i
            strong[#strong + 1] = t
          end
        end
        if i % 9 == 0 then collectgarbage("collect") end
      end
      collectgarbage("collect")
      for i = 1, #strong do
        local obj = strong[i]
        check(obj.s == "kept",
              "gc_table_ret strong table #" .. i .. " intact")
        check(wk[obj] ~= nil, "weak key table #" .. i .. " still present")
      end
      return wk
    end
    weak = build_weak_phase()
    -- The build frame has returned, so no harness stack slot roots the keys.
    collectgarbage("collect")
    collectgarbage("collect")
    local remaining = 0
    for _ in pairs(weak) do remaining = remaining + 1 end
    check(remaining == 0, "weak key table cleared after dropping strong refs (" ..
          fmt(remaining) .. ")")
  end

  -- Weak table as input with metatable: read semantics/GC safety only.
  local weakread = load_expr("gc_weak_read", "function(t, k) return t[k] end")
  local wwr = weakread and compile_accept(weakread, "gc_weak_read")
  if wwr then
    local k1, k2 = {}, {}
    local wt = setmetatable({ [k1] = "one" }, { __mode = "k" })
    local r = run(wwr, A(wt, k1))
    check_ok("gc_weak_read call", r)
    check(r.ok and r.res[1] == "one", "gc_weak_read: value before GC")
    collectgarbage("collect")
    r = run(wwr, A(wt, k1))
    check(r.ok and r.res[1] == "one", "gc_weak_read: value with key held")
    k2 = nil
    collectgarbage("collect")
  end

  -- TDUP template constants root across GC after originals drop; fresh copies;
  -- weak template-copy keys clear; write barriers preserve passed GC values.
  do
    local kept_tdup = {}
    collectgarbage("collect")
    for i = 1, 60 do
      local src = "function(v, k) local t = {1, 2, s = \"td-gc-" .. i ..
        "\", q = nil} t[3] = v t[k] = v t.z = \"pad\" return t end"
      local f = load_expr("gc_tdup_" .. i, src)
      if f then
        local ts = expect_td_templates(f, "gc_tdup_" .. i, 1)
        local tmpl = ts[1]
        local snap = tmpl and snapshot_table(tmpl) or nil
        local d0 = safe_dump(f, "gc_tdup_" .. i)
        local w = compile_accept(f, "gc_tdup_" .. i)
        if w then
          local ro = run(f, A("v" .. i, "k" .. i))
          local rw = run(w, A("v" .. i, "k" .. i))
          check_results("gc_tdup call #" .. i, ro, rw)
          if check_ok("gc_tdup call #" .. i .. " result", rw) then
            local t = rw.res[1]
            check(type(t) == "table" and (not tmpl or t ~= tmpl),
                  "gc_tdup #" .. i .. ": fresh table")
            check(t[1] == 1 and t[2] == 2 and t[3] == "v" .. i and
                  t["k" .. i] == "v" .. i and t.s == "td-gc-" .. i and
                  t.q == nil and t.z == "pad",
                  "gc_tdup #" .. i .. ": template/overlay fields")
          end
          check(tmpl and snap and table_unchanged(tmpl, snap),
                "gc_tdup #" .. i .. ": template unchanged")
          if i % 6 == 0 then
            kept_tdup[#kept_tdup + 1] = { w = w, i = i }
          end
        end
        if d0 then
          check(safe_dump(f, "gc_tdup_" .. i .. " after") == d0,
                "gc_tdup #" .. i .. ": dump unchanged")
        end
      end
      if i % 10 == 0 then collectgarbage("collect") end
    end
    collectgarbage("collect")
    for _, e in ipairs(kept_tdup) do
      local r = run(e.w, A("after" .. e.i, "kk" .. e.i))
      check_ok("gc_tdup kept wrapper #" .. e.i, r)
      if r.ok and type(r.res[1]) == "table" then
        local t = r.res[1]
        check(t[1] == 1 and t[2] == 2 and t[3] == "after" .. e.i and
              t["kk" .. e.i] == "after" .. e.i and
              t.s == "td-gc-" .. e.i and t.q == nil and t.z == "pad",
              "gc_tdup kept wrapper #" .. e.i .. ": fields after GC")
      end
      -- Retrieve template through wrapper upvalue/proto after GC: verifies
      -- prototype-rooted template and string constants remain intact.
      if debug and type(debug.getupvalue) == "function" then
        local okg, _name, orig = pcall(debug.getupvalue, e.w, 1)
        if okg and type(orig) == "function" then
          local kts = expect_td_templates(orig, "gc_tdup kept #" .. e.i, 1)
          local kt = kts[1]
          check(kt ~= nil and kt[1] == 1 and kt[2] == 2 and
                kt.s == "td-gc-" .. e.i,
                "gc_tdup kept #" .. e.i .. ": template constants intact after GC")
        end
      end
    end
    kept_tdup = nil
    collectgarbage("collect")

    -- TDUP copies used as weak keys clear after strong references drop.
    local wf = load_expr("gc_tdup_weak",
      "function(x) local t = {1, 2, s = \"td-weak\"} t[1] = x return t end")
    local ww = wf and compile_accept(wf, "gc_tdup_weak")
    if wf and ww then
      local weak
      local function tdup_weak_phase()
        local wk = setmetatable({}, { __mode = "k" })
        local strong = {}
        for i = 1, 60 do
          local r = run(ww, A(i))
          check_ok("gc_tdup_weak call #" .. i, r)
          if r.ok then
            local t = r.res[1]
            check(type(t) == "table" and t[1] == i and t[2] == 2 and
                  t.s == "td-weak", "gc_tdup_weak fields #" .. i)
            if i % 8 == 0 then
              wk[t] = "weak-td-" .. i
              strong[#strong + 1] = t
            end
          end
          if i % 11 == 0 then collectgarbage("collect") end
        end
        collectgarbage("collect")
        for i, obj in ipairs(strong) do
          check(obj[1] == i * 8 and wk[obj] ~= nil,
                "gc_tdup_weak strong #" .. i .. " intact")
        end
        return wk
      end
      weak = tdup_weak_phase()
      collectgarbage("collect")
      collectgarbage("collect")
      local rem = 0
      for _ in pairs(weak) do rem = rem + 1 end
      check(rem == 0,
            "gc_tdup_weak cleared after dropping strong refs (" .. fmt(rem) .. ")")
    end

    -- TDUP write-barrier stress: fresh strings/tables stored after template
    -- allocation and retained across GC.
    local bf = load_expr("gc_tdup_barrier",
      "function(v, k) local t = {1, 2, s = \"td-bar\"} " ..
      "t[3] = v t[k] = v t.z = v return t end")
    local bw = bf and compile_accept(bf, "gc_tdup_barrier")
    if bf and bw then
      local kept = {}
      for i = 1, 200 do
        local v = (i % 2 == 0) and { id = i } or ("bstr-" .. i)
        local k = (i % 2 == 0) and 4 or "dyn"
        local r = run(bw, A(v, k))
        check_ok("gc_tdup_barrier call #" .. i, r)
        if r.ok then
          local t = r.res[1]
          check(type(t) == "table" and t[1] == 1 and t[2] == 2 and
                t.s == "td-bar" and t.z == v and t[3] == v and t[k] == v,
                "gc_tdup_barrier fields #" .. i)
          if type(v) == "table" then
            check(rawequal_fn(t.z, v),
                  "gc_tdup_barrier table identity #" .. i)
          end
          if i % 20 == 0 then kept[#kept + 1] = { t = t, v = v, i = i } end
        end
        if i % 15 == 0 then collectgarbage("collect") end
      end
      collectgarbage("collect")
      for _, e in ipairs(kept) do
        local key = (e.i % 2 == 0) and 4 or "dyn"
        check(e.t.z == e.v and e.t[3] == e.v and e.t[key] == e.v,
              "gc_tdup_barrier kept #" .. e.i .. " intact after GC")
      end
      local bts = expect_td_templates(bf, "gc_tdup_barrier", 1)
      local bt = bts[1]
      check(bt ~= nil and bt[1] == 1 and bt[2] == 2 and bt.s == "td-bar",
            "gc_tdup_barrier: template unchanged after barrier/GC stress")
    end
    collectgarbage("collect")
  end

  -- Large ndefs / framesize under lua_checkstack: many locals and TNEW slots.
  do
    local parts = { "function(a) local v0 = a " }
    local N = 120
    for i = 1, N do
      parts[#parts + 1] = "local v" .. i .. " = v" .. (i - 1) .. " + 1 "
    end
    parts[#parts + 1] = "return v" .. N .. " end"
    local fn = load_expr("large_ndefs", table.concat(parts))
    local w = fn and compile_accept(fn, "large_ndefs")
    if w then
      local ro = run(fn, A(5))
      local rw = run(w, A(5))
      check_results("large_ndefs", ro, rw)
      check(rw.ok and rw.res[1] == 5 + N, "large_ndefs: explicit expected value")
      if rw.ok then
        check(rw.res[1] == 125, "large_ndefs: value 125")
      end
      collectgarbage("collect")
      local rw2 = run(w, A(-10))
      check(rw2.ok and rw2.res[1] == -10 + N,
            "large_ndefs: second call after GC")
    end
  end
  do
    local parts = { "function(a) " }
    local N = 60
    for i = 1, N do
      parts[#parts + 1] = "local t" .. i .. " = {} t" .. i .. ".x = a + " ..
                         i .. " "
    end
    local sum = {}
    for i = 1, N do sum[#sum + 1] = "t" .. i .. ".x" end
    parts[#parts + 1] = "return " .. table.concat(sum, " + ") .. " end"
    local fn = load_expr("large_tables", table.concat(parts))
    local w = fn and compile_accept(fn, "large_tables")
    if w then
      local ro = run(fn, A(10))
      local rw = run(w, A(10))
      check_results("large_tables", ro, rw)
      if rw.ok then
        local want = 0
        for i = 1, N do want = want + 10 + i end
        check(rw.res[1] == want, "large_tables: explicit expected sum")
      end
      collectgarbage("collect")
      local rw2 = run(w, A(-3))
      check_ok("large_tables after GC", rw2)
    end
  end

  -- Repeated compile/drop stress with mixed M1 shapes and guard fallback.
  for i = 1, 120 do
    local src
    if i % 2 == 0 then
      src = "function(x, k) local t = {} t[k] = x t[1] = x " ..
            "if t[1] then return t else return t end end"
    else
      src = "function(x) local t = {} t.s = \"v\" t[1] = x " ..
            "local y = t[1] + 1 return t end"
    end
    local f = load_expr("gc_dyn_" .. i, src)
    if f then
      local d0 = safe_dump(f, "gc_dyn_" .. i)
      local w = compile_accept(f, "gc_dyn_" .. i)
      if w then
        local a
        if i % 2 == 0 then
          a = A("pay" .. i, "key" .. i)
        else
          a = A(i)
        end
        local ro = run(f, a)
        local rw = run(w, a)
        check_results("gc_dyn accepted #" .. i, ro, rw)
        if i % 13 == 0 then
          local bad_arg
          if i % 2 == 0 then
            bad_arg = A("x", nil)
          else
            bad_arg = A("7")
          end
          local bro = run(f, bad_arg)
          local brw = run(w, bad_arg)
          check_results("gc_dyn fallback #" .. i, bro, brw)
        end
      end
      if d0 then
        local d1 = safe_dump(f, "gc_dyn_" .. i .. " after")
        check(d1 == d0, "gc_dyn dump unchanged #" .. i)
      end
    end
    if i % 10 == 0 then collectgarbage("collect") end
  end
  collectgarbage("collect")

  -- Rejected store-to-input functions dropped across GC.
  for i = 1, 40 do
    local f = load_chunk("gc_rej_" .. i,
      "return function(t, x) t.x = x return x end")
    if f then
      local d0 = safe_dump(f, "gc_rej_" .. i)
      local ok, w, err = pcall(xi.compile, f)
      check(ok and w == nil and type(err) == "string" and #err > 0,
            "gc_rej reject #" .. i .. " (" .. fmt(err) .. ")")
      if d0 then
        local d1 = safe_dump(f, "gc_rej_" .. i .. " after")
        check(d1 == d0, "gc_rej dump unchanged #" .. i)
      end
      local r = run(f, A({ a = 1 }, i))
      check_ok("gc_rej original #" .. i, r)
    end
    if i % 8 == 0 then collectgarbage("collect") end
  end
  collectgarbage("collect")

  if pause_ok then pcall(collectgarbage, "setpause", 200) end
  if step_ok then pcall(collectgarbage, "setstepmul", 200) end
end

-- ---------------------------------------------------------------------------
-- Hook/observability probes: accepted XI executes zero original bytecode
-- line events; fallback executes the full original function line sequence.
-- ---------------------------------------------------------------------------
stats_reset("hook probe start")
do
  local function line_trace(target_source, fn, args)
    local seq = {}
    local function hook()
      for lvl = 1, 6 do
        local info = debug.getinfo(lvl, "Sl")
        if info and info.source == target_source then
          seq[#seq + 1] = info.currentline or -1
          break
        end
      end
    end
    local jit_ok, jitmod = pcall(require, "jit")
    local was_on = false
    if jit_ok and type(jitmod) == "table" and type(jitmod.status) == "function" then
      was_on = jitmod.status() and true or false
      if was_on and type(jitmod.off) == "function" then jitmod.off() end
    end
    local hook_ok, hook_err = pcall(debug.sethook, hook, "l")
    local r
    if hook_ok then
      r = run(fn, args)
      pcall(debug.sethook)
    else
      r = { ok = false, err = "sethook failed: " .. tostring(hook_err) }
    end
    if was_on and jitmod and type(jitmod.on) == "function" then jitmod.on() end
    return seq, r
  end

  local function seq_equal(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do
      if a[i] ~= b[i] then return false end
    end
    return true
  end

  local function hook_probe(label, src, probe_args, accepted_args,
                            fallback_kind)
    local fn = load_expr(label, src)
    local w = fn and compile_accept(fn, label)
    if not w then return end
    local target = debug.getinfo(fn, "S").source

    -- Accepted XI path: zero original-source line events.
    local seq_a, r_a = line_trace(target, w, accepted_args)
    check(#seq_a == 0, label .. ": accepted XI call executes zero original " ..
          "line events (hits=" .. #seq_a .. ")")
    check_results(label .. ": accepted XI result", run(fn, accepted_args), r_a)

    -- Direct original line sequence.
    local seq_o, r_o = line_trace(target, fn, probe_args)
    check(#seq_o > 0, label .. ": direct original emits line events (" ..
          #seq_o .. ")")

    -- Wrapper fallback line sequence must equal direct original line sequence.
    local before = stats_get(label .. " hook fallback before")
    local seq_w, r_w = line_trace(target, w, probe_args)
    check_results(label .. ": hook fallback result", r_o, r_w)
    check(seq_equal(seq_o, seq_w),
          label .. ": fallback executes full original line sequence (" ..
          #seq_o .. " vs " .. #seq_w .. ") hits")
    local after = stats_get(label .. " hook fallback after")
    expect_stat(after, "fallbacks", before.fallbacks + 1,
                label .. ": hook fallback increments fallbacks")
    expect_stat(after, "compiled", before.compiled, label)
    expect_stat(after, "rejected", before.rejected, label)
    if fallback_kind == "entry" then
      expect_stat(after, "executed", before.executed,
                  label .. ": entry fallback executed unchanged")
      expect_stat(after, "xi_insns", before.xi_insns,
                  label .. ": entry fallback xi_insns unchanged")
    else
      expect_stat(after, "executed", before.executed,
                  label .. ": runtime fallback executed unchanged")
      check_extra_stats(before, after, label .. " runtime", "inc")
      if INSNS_DYNAMIC then
        check(after.xi_insns > before.xi_insns,
              label .. ": runtime fallback executed partial XI insns (" ..
              fmt(before.xi_insns) .. " -> " .. fmt(after.xi_insns) .. ")")
      else
        expect_stat(after, "xi_insns", before.xi_insns,
                    label .. ": static xi_insns unchanged")
      end
    end
  end

  hook_probe("hook_add", "function(a, b) return a + b end", A("2", 3), A(2, 3),
             "entry")
  hook_probe("hook_table_local",
    "function(x) local t = {} t[1] = x t.s = \"ok\" return t[1] + 1 end",
    A("7"), A(5), "runtime")
  -- Mid-run arithmetic guard failure after local table mutations.
  hook_probe("hook_midrun",
    "function(t) local u = {} u[1] = 1 local y = t[1] return y + 1 end",
    A({ "7" }), A({ 2 }), "runtime")
  -- Non-table argument for table-read-required param: entry type guard.
  hook_probe("hook_table_missing",
    "function(t, k) return t[k] end", A(1, "x"), A({ x = 9 }, "x"), "entry")
end

-- ---------------------------------------------------------------------------
-- Stats: reuse, reset, documented mid-run counters, numeric fallback unaffected
-- ---------------------------------------------------------------------------
stats_reset("stats section start")
do
  local st0 = stats_get("stats start")
  stats_shape(st0, "stats start")
  stats_zero(st0, "stats start")

  local f = load_expr("stats_add", "function(a, b) return a + b end")
  local d0 = f and safe_dump(f, "stats_add")
  local w = f and compile_accept(f, "stats_add")
  if f and w then
    local s1 = stats_get("stats after compile")
    expect_stat(s1, "compiled", 1, "stats first compile")
    expect_stat(s1, "reused", 0, "stats first compile reused")
    expect_stat(s1, "rejected", 0, "stats first compile rejected")
    expect_stat(s1, "fallbacks", 0, "stats first compile fallback")
    expect_stat(s1, "executed", 0, "stats first compile executed")

    local b = stats_get("stats add call before")
    local r = run(w, A(2, 3))
    check_ok("stats add call", r)
    local s2 = stats_get("stats add call after")
    counter_accept_xi(b, s2, "stats add call")

    b = stats_get("stats add string fallback before")
    r = run(w, A("2", 3))
    check_ok("stats add string fallback result", r)
    check(r.ok and r.res[1] == 5, "stats add string fallback value 5")
    local s3 = stats_get("stats add string fallback after")
    counter_entry_fallback(b, s3, "stats add string fallback")

    -- Reuse: compiling same prototype again returns another wrapper, reuses
    -- immutable IR, increments compiled and reused (not rejected/fallbacks).
    local b_reuse = stats_get("stats reuse before")
    local w2 = compile_accept(f, "stats reuse second")
    local a_reuse = stats_get("stats reuse after")
    expect_stat(a_reuse, "compiled", b_reuse.compiled + 1, "stats reuse")
    expect_stat(a_reuse, "reused", b_reuse.reused + 1, "stats reuse")
    expect_stat(a_reuse, "rejected", b_reuse.rejected, "stats reuse")
    expect_stat(a_reuse, "fallbacks", b_reuse.fallbacks, "stats reuse")
    expect_stat(a_reuse, "executed", b_reuse.executed, "stats reuse")
    check(w2 ~= nil, "stats reuse returns wrapper")
    if w2 then
      local r2 = run(w2, A(10, 20))
      check_ok("stats reuse wrapper call", r2)
      check(r2.ok and r2.res[1] == 30, "stats reuse wrapper value 30")
    end
    if d0 then
      local d1 = safe_dump(f, "stats_add after reuse")
      check(d1 == d0, "stats reuse: dump unchanged")
    end

    -- M1 local table/string function accepted path and runtime guard fallback.
    local mf = load_expr("stats_m1",
      "function(t) local u = {} u.s = \"m\" local y = t[1] return y + 1 end")
    local mw = mf and compile_accept(mf, "stats_m1")
    if mf and mw then
      local b1 = stats_get("stats_m1 xi before")
      local ro = run(mf, A({ 2 }))
      local rw = run(mw, A({ 2 }))
      check_results("stats_m1 xi call", ro, rw)
      counter_accept_xi(b1, stats_get("stats_m1 xi after"), "stats_m1 xi")

      local b2 = stats_get("stats_m1 runtime fb before")
      ro = run(mf, A({ "7" }))
      rw = run(mw, A({ "7" }))
      check_results("stats_m1 runtime fb call", ro, rw)
      local a2 = stats_get("stats_m1 runtime fb after")
      counter_runtime_fallback(b2, a2, "stats_m1 runtime fb")
    end

    -- Rejected store-to-input compile increments only rejected.
    local rej = load_expr("stats_reject",
      "function(t, v) t.x = v return v end")
    if rej then
      local br = stats_get("stats reject before")
      local okc, wr, err = pcall(xi.compile, rej)
      check(okc, "stats reject compile no throw")
      check(wr == nil and type(err) == "string" and #err > 0,
            "stats reject returns nil,err")
      local ar = stats_get("stats reject after")
      expect_stat(ar, "rejected", br.rejected + 1, "stats reject rejected")
      expect_stat(ar, "compiled", br.compiled, "stats reject compiled")
      expect_stat(ar, "fallbacks", br.fallbacks, "stats reject fallback")
      expect_stat(ar, "executed", br.executed, "stats reject executed")
      expect_stat(ar, "xi_insns", br.xi_insns, "stats reject xi_insns")
    end
  end

  stats_reset("stats reset final")
  local sz = stats_get("stats reset final")
  stats_shape(sz, "stats reset final")
  stats_zero(sz, "stats reset final")
end

-- ---------------------------------------------------------------------------
-- Rejection corpus: external-effect invariant + unsupported feature whitelist
-- ---------------------------------------------------------------------------
local function negative_case(name, code, probe_args, cleanup, no_reload_call,
                             volatile_type)
  local fn = load_chunk(name, code)
  if not fn then return end
  local d0 = safe_dump(fn, "neg " .. name)
  local before = run(fn, probe_args)
  check(before.ok, "neg " .. name .. ": original works before reject (" ..
        fmt(before.err) .. ")")
  if volatile_type then
    check(before.res.n == 1 and type(before.res[1]) == volatile_type,
          "neg " .. name .. ": original returns expected volatile type")
  end

  local s0 = stats_get("neg " .. name .. " before")
  local ok, w, err = pcall(xi.compile, fn)
  check(ok, "neg " .. name .. ": xi.compile did not throw (" .. fmt(w) .. ")")
  if ok then
    check(w == nil, "neg " .. name .. ": reject returns nil (got " .. fmt(w) .. ")")
    check(type(err) == "string" and #err > 0,
          "neg " .. name .. ": reject returns non-empty error string")
  end
  local s1 = stats_get("neg " .. name .. " after")
  expect_stat(s1, "rejected", s0.rejected + 1, "neg " .. name)
  expect_stat(s1, "compiled", s0.compiled, "neg " .. name)
  expect_stat(s1, "fallbacks", s0.fallbacks, "neg " .. name)
  expect_stat(s1, "executed", s0.executed, "neg " .. name)
  expect_stat(s1, "xi_insns", s0.xi_insns, "neg " .. name)

  if d0 then
    local d1 = safe_dump(fn, "neg " .. name .. " after")
    check(d1 == d0, "neg " .. name .. ": dump unchanged after rejected compile")
    local ok_ld, loaded = pcall(loadstring_fn, d0)
    if check(ok_ld and type(loaded) == "function",
             "neg " .. name .. ": reload dump returns function") then
      local d2 = safe_dump(loaded, "neg " .. name .. " loaded")
      if d2 then check(d2 == d0, "neg " .. name .. ": loaded dump identical") end
      if not no_reload_call then
        if volatile_type then
          local rl = run(loaded, probe_args)
          check(rl.ok and rl.res.n == 1 and type(rl.res[1]) == volatile_type,
                "neg " .. name .. ": loaded original works (volatile type)")
        else
          check_results("neg " .. name .. ": loaded original works", before,
                        run(loaded, probe_args))
        end
      end
    end
  end
  local after = run(fn, probe_args)
  if volatile_type then
    check(after.ok and after.res.n == 1 and type(after.res[1]) == volatile_type,
          "neg " .. name .. ": original works after reject (volatile type)")
  else
    check_results("neg " .. name .. ": original works after reject", before, after)
  end
  if cleanup then pcall(cleanup) end
end

stats_reset("negative corpus start")
local REQUIRED_REJECT_COUNT = 0
local function req_negative(...)
  REQUIRED_REJECT_COUNT = REQUIRED_REJECT_COUNT + 1
  negative_case(...)
end

-- Stores to input tables must reject at compile time (all TSET forms).
req_negative("store_input_tsets",
  "return function(t, v) t.x = v return v end", A({ a = 1 }, 9))
req_negative("store_input_tsetb",
  "return function(t, v) t[1] = v return v end", A({ 1 }, 9))
req_negative("store_input_tsetv",
  "return function(t, k, v) t[k] = v return v end", A({}, "x", 9))
req_negative("store_input_alias",
  "return function(t, v) local u = t u.x = v return v end",
  A({ a = 1 }, 9))
req_negative("store_input_phi_mixed",
  "return function(t, c, v) local u if c then u = {} else u = t end " ..
  "u.x = v return v end", A({ a = 1 }, true, 9))
req_negative("store_input_branch_alias",
  "return function(t, c, v) local u = t if c then u = {} end " ..
  "u.x = v return v end", A({ a = 1 }, false, 9))
req_negative("store_loaded_tsets",
  "return function(t, v) local u = t.inner u.x = v return v end",
  A({ inner = {} }, 9))
req_negative("store_loaded_tsetb",
  "return function(t, v) local u = t[1] u[1] = v return v end",
  A({ {} }, 9))
req_negative("store_loaded_tsetv",
  "return function(t, k, v) local u = t[k] u.y = v return v end",
  A({ x = {} }, "x", 9))
req_negative("store_loaded_local_table",
  "return function(v) local u = {} u.inner = {} local w = u.inner " ..
  "w.x = v return u end", A(9))

-- Unsupported bytecode/features.
req_negative("call_global", "return function(x) return math.abs(x) end", A(-5))
req_negative("call_local",
  "return function(x) local function h(y) return y + 1 end return h(x) end",
  A(5))
req_negative("global_read",
  "return function(x) if xi_m1_missing_global then return x end " ..
  "return -x end", A(5))
req_negative("global_write",
  "return function(x) XI_M1_GLOBAL_PROBE = x return x end", A(5),
  function() XI_M1_GLOBAL_PROBE = nil end)
req_negative("len_string", "return function(s) return #s end", A("abc"))
req_negative("len_table",
  "return function(x) local t = {x} return #t end", A(3))
req_negative("concat_string",
  "return function(x) return x .. \"!\" end", A("a"))
req_negative("upvalue_setupval",
  "local up = 0 return function(x) up = x return x end", A(5), nil, true)
req_negative("upvalue_setupval_compound",
  "local up = 1 return function(x) up = up + x return x end", A(5), nil, true)
req_negative("vararg_only", "return function(...) return 1 end", A(5))
req_negative("vararg_fixed", "return function(x, ...) return x end", A(5))
req_negative("call_tail",
  "return function(c, x) return c(x) end",
  A(function(x) return x * 2 end, 5))
req_negative("call_multi_result",
  "return function(c, x) local a, b = c(x) return a end",
  A(function(x) return x, x + 1 end, 5))
req_negative("call_multret_args",
  "return function(c, g, x) local r = c(g(x)) return r end",
  A(function(a) return a end, function(x) return x + 1 end, 5))
req_negative("ret_multret_call",
  "return function(c, x) return 1, c(x) end",
  A(function(x) return x, x + 1 end, 5))
req_negative("fnew_child_explicit",
  "return function(x) local h = function() return x end return x end", A(5))
req_negative("closure_inline",
  "return function(x) local h = function(y) return y end " ..
  "if x < 0 then return h(x) end return x end", A(5))
req_negative("closure_nested_proto",
  "return function(x) local h = function(y) return y + 1 end " ..
  "if x < 0 then return h(x) end return x end", A(5))
req_negative("tailcall_string",
  "return function(x) return tostring(x) end", A(5))
req_negative("method_call",
  "return function(t, x) return t:m(x) end", A({ m = function(self, v) return v end }, 5))
req_negative("metamethod_setmetatable",
  "return function(x) local t = setmetatable({}, { __add = function() " ..
  "return x end }) return t + 1 end", A(5))
req_negative("numeric_for",
  "return function(x) local s = 0 for i = 1, 3 do s = s + i end " ..
  "return s + x end", A(5))
req_negative("generic_for",
  "return function(t) local s = 0 for k, v in pairs(t) do s = s + 1 end " ..
  "return s end", A({ a = 1 }))
req_negative("pow_op", "return function(x) return x ^ 2 end", A(3))
req_negative("idiv_op", "return function(x) return x // 2 end", A(7))
req_negative("bitand_op", "return function(x) return x & 1 end", A(7))
req_negative("bitor_op", "return function(x) return x | 1 end", A(7))
req_negative("bitxor_op", "return function(x) return x ~ 1 end", A(7))
req_negative("bitnot_op", "return function(x) return ~x end", A(7))
req_negative("shiftl_op", "return function(x) return x << 1 end", A(7))
req_negative("shiftr_op", "return function(x) return x >> 1 end", A(7))
req_negative("ffi_ref",
  "local ffi = require('ffi') return function(x) return ffi.new('int', x) end",
  A(5), nil, true, "cdata")
req_negative("coroutine_ref",
  "return function(x) return coroutine.create(function() return x end) end",
  A(5), nil, false, "thread")
req_negative("table_ctor_call",
  "return function(x) local t = {math.abs(x)} return t[1] end", A(5))

do
  local st = stats_get("negative corpus end")
  stats_shape(st, "negative corpus end")
  expect_stat(st, "compiled", 0, "negative corpus compiled")
  expect_stat(st, "fallbacks", 0, "negative corpus fallbacks")
  expect_stat(st, "executed", 0, "negative corpus executed")
  expect_stat(st, "rejected", REQUIRED_REJECT_COUNT,
              "negative corpus rejected count")
end

-- Repeated rejection of same function and non-function inputs.
stats_reset("reject repeat start")
do
  local fn = load_chunk("reject_repeat",
    "return function(t, v) t.x = v return v end")
  if fn then
    local d0 = safe_dump(fn, "reject_repeat")
    for i = 1, 3 do
      local ok, w, err = pcall(xi.compile, fn)
      check(ok, "reject repeat #" .. i .. ": no throw")
      if ok then
        check(w == nil and type(err) == "string" and #err > 0,
              "reject repeat #" .. i .. ": nil,err")
      end
      if d0 then
        local d = safe_dump(fn, "reject_repeat #" .. i)
        check(d == d0, "reject repeat #" .. i .. ": dump unchanged")
      end
    end
    local st = stats_get("reject repeat end")
    expect_stat(st, "rejected", 3, "reject repeat rejected")
    expect_stat(st, "compiled", 0, "reject repeat compiled")
    expect_stat(st, "executed", 0, "reject repeat executed")

    local bad = A(nil, true, false, 0, "function", {}, math.floor)
    local b0 = stats_get("nonfunction start")
    for i = 1, bad.n do
      local ok, w, err = pcall(xi.compile, bad[i])
      if check(ok, "non-function compile #" .. i .. ": no throw") then
        check(w == nil, "non-function compile #" .. i .. ": returns nil")
        check(type(err) == "string" and #err > 0,
              "non-function compile #" .. i .. ": error string")
      end
    end
    local ok, w, err = pcall(xi.compile)
    check(ok, "non-function compile missing arg: no throw")
    if ok then
      check(w == nil and type(err) == "string" and #err > 0,
            "non-function compile missing arg: nil,err")
    end
    local b1 = stats_get("nonfunction end")
    expect_stat(b1, "rejected", b0.rejected + bad.n + 1,
                "non-function compile rejected count")
    expect_stat(b1, "compiled", b0.compiled, "non-function compile compiled")
    expect_stat(b1, "executed", b0.executed, "non-function compile executed")
    expect_stat(b1, "fallbacks", b0.fallbacks, "non-function compile fallbacks")

    -- Module remains usable after invalid compile calls.
    local f2 = load_expr("after_bad_compile", "function(x) return x + 2 end")
    if f2 then
      local w2 = compile_accept(f2, "after_bad_compile")
      if w2 then
        local ro = run(f2, A(3))
        local rw = run(w2, A(3))
        check_results("after_bad_compile works", ro, rw)
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Hot loop / JIT coexistence with M1 tables, strings and mid-run fallback
-- ---------------------------------------------------------------------------
local function hot_accept(n, f)
  local s = 0
  for i = 1, n do s = s + f(i) end
  return s
end

local function hot_mix(n, f)
  local s = 0
  for i = 1, n do
    if i % 5 == 0 then s = s + f("5")
    else s = s + f(i) end
  end
  return s
end

stats_reset("hot loop start")
do
  local fn2 = load_expr("hot_m1_v2",
    "function(i) local t = {} t[1] = i t.s = \"h\" return t[1] + 1 end")
  local w2 = fn2 and compile_accept(fn2, "hot_m1_v2")
  if fn2 and w2 then
    local s0 = stats_get("hot_m1 post-compile")
    local orig_hot = hot_accept(3000, fn2)
    local wrap_hot = hot_accept(3000, w2)
    check(value_eq(orig_hot, wrap_hot),
          "hot_m1 accepted: wrapper matches original (" .. fmt(wrap_hot) ..
          " vs " .. fmt(orig_hot) .. ")")
    check(value_eq(wrap_hot, 4504500),
          "hot_m1 accepted: explicit expected sum (" .. fmt(wrap_hot) .. ")")
    local s1 = stats_get("hot_m1 post-hotcall")
    expect_stat(s1, "executed", s0.executed + 3000, "hot_m1 executed")
    expect_stat(s1, "fallbacks", s0.fallbacks, "hot_m1 fallbacks")
    expect_stat(s1, "compiled", s0.compiled, "hot_m1 compiled")
    if INSNS_DYNAMIC then
      check(s1.xi_insns > s0.xi_insns, "hot_m1 dynamic xi_insns increases")
    else
      expect_stat(s1, "xi_insns", s0.xi_insns, "hot_m1 static xi_insns")
    end

    local orig_mix = hot_mix(4000, fn2)
    local wrap_mix = hot_mix(4000, w2)
    check(value_eq(orig_mix, wrap_mix),
          "hot_m1 mix: wrapper matches original (" .. fmt(wrap_mix) ..
          " vs " .. fmt(orig_mix) .. ")")
    local s2 = stats_get("hot_m1 post-hotmix")
    expect_stat(s2, "compiled", s1.compiled, "hot_m1 mix compiled")
    local mix_fb = s2.fallbacks - s1.fallbacks
    local mix_ex = s2.executed - s1.executed
    check(mix_fb == 800, "hot_m1 mix fallback count expected 800 got " ..
          fmt(mix_fb))
    check(mix_ex == 3200,
          "hot_m1 mix executed delta expected 3200 successful XI calls, got " ..
          fmt(mix_ex))
    -- 800 fallback calls increment midfallbacks/deopts by 800 if exported.
    for _, k in ipairs(EXTRA_STAT_FIELDS) do
      if s1[k] ~= nil and s2[k] ~= nil then
        expect_stat(s2, k, s1[k] + 800, "hot_m1 mix " .. k)
      end
    end
    if INSNS_DYNAMIC then
      check(s2.xi_insns > s1.xi_insns,
            "hot_m1 mix dynamic xi_insns increases")
    else
      expect_stat(s2, "xi_insns", s1.xi_insns, "hot_m1 mix static xi_insns")
    end
  end
end

-- ---------------------------------------------------------------------------
-- Final selftest + PASS/FAIL summary
-- ---------------------------------------------------------------------------
do
  local ok, res = pcall(xi._verify_selftest)
  check(ok and res == true,
        "final selftest: xi._verify_selftest() returns true (ok=" ..
        tostring(ok) .. ", res=" .. fmt(res) .. ")")
end

if failures == 0 then
  print("PASS xi_ssa_m1_diff checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_ssa_m1_diff checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
