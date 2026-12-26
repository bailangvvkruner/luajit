-- Independent differential, guard, strict-nested-call, multiple-return, GC,
-- stats and rejection harness for LuaJIT v3 XI-SSA M2.
--
-- Pure Lua 5.1/LuaJIT syntax. Deterministic output, no timings.
-- Protocol/provenance: v3/docs/XI_SSA_M2_PROOF.md (H19-H27).
-- Amended M2 CALL contract: fixed BC_CALL accepts arbitrary fixed nargs >= 0
-- (C = nargs+1 >= 1 within register/frame bounds) and fixed results only 0 or
-- 1 (B == 1 or B == 2); B == 0/B >= 3, C == 0 and CALLM/CALLT/TAILCALL/varargs
-- are rejected. Multi-arg fixed calls are positive shapes (H27).
--
-- The semantic oracle is always the original unmodified bytecode function
-- executed in this same interpreter (default JIT and -joff), compared as an
-- exact result pack (pcall ok/error, return count, values, identity for tables
-- and functions). No implementation test or implementation doc is imported as
-- an oracle. Meta-method side-effect counters are reset and compared.

local unpack_fn = unpack or table.unpack
local loadstring_fn = loadstring or function(s, n) return load(s, n) end
local rawequal_fn = rawequal

-- ---------------------------------------------------------------------------
-- Deterministic check runner
-- ---------------------------------------------------------------------------
local checks, failures = 0, 0
local printed_failures = 0
local MAX_FAILURES = 80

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
  if rawequal_fn then return rawequal_fn(a, b) end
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
    if depth > 12 then return false end
    for k, v in pairs(a) do
      if not value_eq(v, b[k], depth) then return false end
    end
    for k in pairs(b) do
      if a[k] == nil and b[k] ~= nil then return false end
    end
    return true
  end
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
  print("FAIL xi_ssa_m2_diff: require('jit.xi') unavailable: " .. fmt(xi))
  print("FAIL xi_ssa_m2_diff checks=1 failures=1")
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
local EXTRA_STAT_FIELDS = { "midfallbacks", "deopts" }

-- Model for M2 `executed`: a successful *top-level* XI wrapper invocation
-- increments executed once, including when its IR internally calls nested XI
-- wrappers. A mid-run/abort fallback does not count as executed for that
-- wrapper invocation. (Exact deltas are asserted below; adapted only if the
-- lead amends the documented M2 stats contract.)
local NESTED_EXEC_DELTA = 1
local INSNS_DYNAMIC = false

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
  for k, v in pairs(s) do out[k] = v end
  for _, k in ipairs(STAT_FIELDS) do
    if out[k] == nil then out[k] = nil end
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
  for k, v in pairs(s) do
    check(type(v) == "number",
          label .. ": extra stats." .. tostring(k) .. " is number")
    if type(v) == "number" then
      check(v == v and v ~= math.huge and v >= 0 and v == math.floor(v),
            label .. ": extra stats." .. tostring(k) ..
            " is nonnegative finite integer")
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
  for k, v in pairs(s) do
    if v ~= nil then
      check(v == 0,
            label .. ": extra stats." .. tostring(k) ..
            " reset to 0 (got " .. fmt(v) .. ")")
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
-- Load/compile/dump helpers
-- ---------------------------------------------------------------------------
local function load_expr(name, src)
  local chunk, err = loadstring_fn("return " .. src, "=xi_m2_" .. name)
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
  local chunk, err = loadstring_fn(code, "=xi_m2_" .. name)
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

local function safe_dump_det(fn, label)
  local ok, d = pcall(string.dump, fn, "d")
  if not check(ok and type(d) == "string" and #d > 0,
               label .. ": deterministic string.dump succeeded") then
    return nil
  end
  return d
end

local function compile_pass(fn, label)
  local ok, w, err = pcall(xi.compile, fn)
  if not check(ok, label .. ": xi.compile did not throw (" .. fmt(w) .. ")") then
    return nil, nil, true
  end
  if not check(type(w) == "function",
               label .. ": xi.compile returns wrapper (err=" .. fmt(err) .. ")") then
    return nil, err, false
  end
  return w, err, false
end

local function compile_accept(fn, label)
  local w = compile_pass(fn, label)
  return w
end

local function compile_result(fn, label)
  local ok, w, err = pcall(xi.compile, fn)
  if not check(ok, label .. ": xi.compile did not throw (" .. fmt(w) .. ")") then
    return false, nil, nil
  end
  return true, w, err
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

-- ---------------------------------------------------------------------------
-- Stats assertion helpers
-- ---------------------------------------------------------------------------
local function check_extra_same(before, after, label)
  for _, k in ipairs(EXTRA_STAT_FIELDS) do
    if before[k] ~= nil or after[k] ~= nil then
      if before[k] == nil or after[k] == nil then
        check(false, label .. ": stats." .. k .. " present consistency")
      else
        expect_stat(after, k, before[k], label)
      end
    end
  end
end

local function check_extra_inc(before, after, label)
  for _, k in ipairs(EXTRA_STAT_FIELDS) do
    if before[k] ~= nil or after[k] ~= nil then
      if before[k] == nil or after[k] == nil then
        check(false, label .. ": stats." .. k .. " present consistency")
      else
        expect_stat(after, k, before[k] + 1, label)
      end
    end
  end
end

local function counter_accept_xi(before, after, label, exec_delta)
  exec_delta = exec_delta or 1
  expect_stat(after, "compiled", before.compiled, label)
  expect_stat(after, "reused", before.reused, label)
  expect_stat(after, "rejected", before.rejected, label)
  expect_stat(after, "fallbacks", before.fallbacks, label)
  expect_stat(after, "executed", before.executed + exec_delta, label)
  if after.midfallbacks ~= nil and before.midfallbacks ~= nil then
    expect_stat(after, "midfallbacks", before.midfallbacks, label)
  end
  if after.deopts ~= nil and before.deopts ~= nil then
    expect_stat(after, "deopts", before.deopts, label)
  end
  check_extra_same(before, after, label)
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
  expect_stat(after, "reused", before.reused, label)
  expect_stat(after, "rejected", before.rejected, label)
  expect_stat(after, "fallbacks", before.fallbacks + 1, label)
  expect_stat(after, "executed", before.executed, label)
  expect_stat(after, "xi_insns", before.xi_insns, label)
  check_extra_same(before, after, label)
end

local function counter_runtime_fallback(before, after, label, mid_delta)
  mid_delta = mid_delta or 1
  expect_stat(after, "compiled", before.compiled, label)
  expect_stat(after, "reused", before.reused, label)
  expect_stat(after, "rejected", before.rejected, label)
  expect_stat(after, "fallbacks", before.fallbacks + 1, label)
  expect_stat(after, "executed", before.executed, label)
  for _, k in ipairs(EXTRA_STAT_FIELDS) do
    if before[k] ~= nil or after[k] ~= nil then
      if before[k] == nil or after[k] == nil then
        check(false, label .. ": stats." .. k .. " present consistency")
      else
        expect_stat(after, k, before[k] + mid_delta, label)
      end
    end
  end
  if INSNS_DYNAMIC then
    check(after.xi_insns > before.xi_insns,
          label .. ": runtime fallback dynamic xi_insns increases (" ..
          fmt(before.xi_insns) .. " -> " .. fmt(after.xi_insns) .. ")")
  else
    expect_stat(after, "xi_insns", before.xi_insns, label)
  end
end

-- Instrumentation mode probe.
stats_reset("insns probe start")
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

local function call_counter(label, w, fn, args, expectation, exec_delta)
  local before = stats_get(label .. " before")
  local ro = run(fn, args)
  local rw = run(w, args)
  check_results(label, ro, rw)
  local after = stats_get(label .. " after")
  if expectation == "xi" then
    counter_accept_xi(before, after, label, exec_delta)
  elseif expectation == "entry" then
    counter_entry_fallback(before, after, label)
  elseif expectation == "runtime" then
    counter_runtime_fallback(before, after, label)
  else
    check(false, label .. ": unknown expectation " .. fmt(expectation))
  end
  return ro, rw, before, after
end

-- Generic negative-case helper (clean rejection, counters, dump/reload).
local neg_expected_rejected = 0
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
  if s0.reused ~= nil then
    expect_stat(s1, "reused", s0.reused, "neg " .. name)
  end

  if d0 then
    local d1 = safe_dump(fn, "neg " .. name .. " after")
    check(d1 == d0, "neg " .. name .. ": dump unchanged after rejected compile")
    local ok_ld, loaded = pcall(loadstring_fn, d0)
    if check(ok_ld and type(loaded) == "function",
             "neg " .. name .. ": reload dump returns function") then
      local d2 = safe_dump(loaded, "neg " .. name .. " loaded")
      if d2 then check(d2 == d0, "neg " .. name .. ": loaded dump identical") end
      if not no_reload_call then
        local rl = run(loaded, probe_args)
        if volatile_type then
          check(rl.ok and rl.res.n == 1 and type(rl.res[1]) == volatile_type,
                "neg " .. name .. ": loaded original works (volatile type)")
        else
          check_results("neg " .. name .. ": loaded original works", before, rl)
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

local function req_negative(...)
  neg_expected_rejected = neg_expected_rejected + 1
  negative_case(...)
end

-- ---------------------------------------------------------------------------
-- H19: read-only upvalues (GETUPVAL any type, open/closed, nil, guard fallback)
-- ---------------------------------------------------------------------------
stats_reset("H19 upvalue start")

local UV_CACHE = {}
do
  local fchunk = load_chunk("uv_factory", [[
    return function(xi)
      local n = 5
      local s = "up-str"
      local t = { a = 7, [2] = "two" }
      local nilv = nil
      local function add(x) return x + n end
      local function getn() return n end
      local function setn(v) n = v end
      local function eqs(x) return x == s end
      local function gets() return s end
      local function gett(k) return t[k] end
      local function gettabs() return t end
      local function getnil() return nilv end
      local function setnil(v) nilv = v end
      local function pass4() return n, s, t, nilv end
      local function anyv() return nilv end
      local function setany(v) nilv = v end
      local list = {
        add = add, getn = getn, setn = setn, eqs = eqs, gets = gets,
        gett = gett, gettabs = gettabs, getnil = getnil, setnil = setnil,
        pass4 = pass4, anyv = anyv, setany = setany, t = t
      }
      local w, err = xi.compile(add)
      if not w then return nil, err end
      list.w_add = w
      w, err = xi.compile(getn)
      if not w then return nil, err end
      list.w_getn = w
      w, err = xi.compile(eqs)
      if not w then return nil, err end
      list.w_eqs = w
      w, err = xi.compile(gets)
      if not w then return nil, err end
      list.w_gets = w
      w, err = xi.compile(gett)
      if not w then return nil, err end
      list.w_gett = w
      w, err = xi.compile(gettabs)
      if not w then return nil, err end
      list.w_gettabs = w
      w, err = xi.compile(getnil)
      if not w then return nil, err end
      list.w_getnil = w
      w, err = xi.compile(pass4)
      if not w then return nil, err end
      list.w_pass4 = w
      w, err = xi.compile(anyv)
      if not w then return nil, err end
      list.w_anyv = w
      return list
    end
  ]])
  local factory = fchunk
  if check(type(factory) == "function", "H19: uv factory loaded") then
    local okf, res, err = pcall(factory, xi)
    check(okf and type(res) == "table",
          "H19: upvalue functions compile (" .. fmt(err) .. ")")
    if okf and type(res) == "table" then UV_CACHE = res end
  end
end

do
  local uv = UV_CACHE
  if uv then
    local function uv_call(label, fn, w, args, expectation, exec_delta)
      return call_counter(label, w, fn, args, expectation, exec_delta)
    end

    -- Numeric upvalue strict path + open/closed mutation semantics.
    uv_call("uv_add_xi", uv.add, uv.w_add, A(3), "xi")
    uv_call("uv_add_missing_arg_entry", uv.add, uv.w_add, A(), "entry")
    uv_call("uv_getn_xi", uv.getn, uv.w_getn, A(), "xi")
    uv_call("uv_gets_xi", uv.gets, uv.w_gets, A(), "xi")
    uv_call("uv_getnil_xi", uv.getnil, uv.w_getnil, A(), "xi")

    -- Mutating a closed upvalue: both original and wrapper observe latest value.
    uv.setn(11)
    uv_call("uv_add_after_set", uv.add, uv.w_add, A(4), "xi")
    uv_call("uv_getn_after_set", uv.getn, uv.w_getn, A(), "xi")
    uv.setn("11")
    uv_call("uv_add_nonnumeric_numeric_string", uv.add, uv.w_add, A(4), "runtime")
    uv.setn(false)
    local r_o, r_w = uv_call("uv_add_bool_up", uv.add, uv.w_add, A(4), "runtime")
    check(not r_o.ok and not r_w.ok, "uv_add_bool_up: errors exact")
    uv.setn(nil)
    r_o, r_w = uv_call("uv_add_nil_up", uv.add, uv.w_add, A(4), "runtime")
    check(not r_o.ok and not r_w.ok, "uv_add_nil_up: errors exact")
    uv.setn(5)

    -- String upvalue equality (primitive strict; non-primitive fallback).
    uv_call("uv_eqs_true", uv.eqs, uv.w_eqs, A("up-str"), "xi")
    uv_call("uv_eqs_false", uv.eqs, uv.w_eqs, A("nope"), "xi")
    uv_call("uv_eqs_num", uv.eqs, uv.w_eqs, A(5), "xi")
    uv_call("uv_eqs_nil", uv.eqs, uv.w_eqs, A(nil), "xi")
    uv_call("uv_eqs_table_fallback", uv.eqs, uv.w_eqs, A({}), "runtime")

    -- Table upvalue reads: raw keys of all supported scalar kinds + misses.
    uv_call("uv_gett_str", uv.gett, uv.w_gett, A("a"), "xi")
    uv_call("uv_gett_int", uv.gett, uv.w_gett, A(2), "xi")
    uv_call("uv_gett_bool_miss", uv.gett, uv.w_gett, A(true), "xi")
    uv_call("uv_gett_miss", uv.gett, uv.w_gett, A("missing"), "xi")
    uv_call("uv_gett_table_key_fallback", uv.gett, uv.w_gett, A({}), "runtime")
    uv_call("uv_gett_nil_key_fallback", uv.gett, uv.w_gett, A(nil), "runtime")
    r_o, r_w = uv_call("uv_gettabs_xi", uv.gettabs, uv.w_gettabs, A(), "xi")
    check(r_o.ok and r_o.res.n == 1 and raw_ident(r_o.res[1], uv.t),
          "uv_gettabs_xi: explicit table identity")
    check(r_w.ok and r_w.res.n == 1 and raw_ident(r_w.res[1], uv.t),
          "uv_gettabs_xi: wrapper table identity")

    -- nil upvalue strict returns and runtime fallback errors.
    uv.setnil(nil)
    uv_call("uv_getnil_nil", uv.getnil, uv.w_getnil, A(), "xi")
    uv.setnil(17)
    uv_call("uv_getnil_set", uv.getnil, uv.w_getnil, A(), "xi")
    uv.setnil(nil)
    r_o, r_w = uv_call("uv_pass4_xi", uv.pass4, uv.w_pass4, A(), "xi")
    if check(r_o.ok and r_w.ok, "uv_pass4_xi: ok") then
      check(r_o.res.n == 4 and r_w.res.n == 4,
            "uv_pass4_xi: 4 results (" .. r_o.res.n .. "/" .. r_w.res.n .. ")")
      check(r_w.res[1] == 5 and r_w.res[2] == "up-str" and
            raw_ident(r_w.res[3], uv.t) and r_w.res[4] == nil,
            "uv_pass4_xi: explicit values/count (nil is fourth result)")
    end

    -- Any TValue through a read-only upvalue, strict XI on every type.
    local OBJS = {
      { "nil", nil }, { "false", false }, { "true", true },
      { "zero", 0 }, { "nan", 0 / 0 }, { "str", "any-up" },
      { "table", { q = 1 } }, { "func", function() return 1 end },
      { "thread", coroutine.create(function() return 1 end) }
    }
    for i, e in ipairs(OBJS) do
      uv.setany(e[2])
      local ro, rw = uv_call("uv_anyv_" .. e[1] .. "_" .. i,
        uv.anyv, uv.w_anyv, A(), "xi")
      if check(ro.ok and rw.ok and ro.res.n == 1 and rw.res.n == 1,
               "uv_anyv_" .. e[1] .. ": one result") then
        if type(e[2]) == "table" or type(e[2]) == "function" or
           type(e[2]) == "thread" then
          check(raw_ident(rw.res[1], e[2]),
                "uv_anyv_" .. e[1] .. ": identity preserved")
        else
          check(value_eq(rw.res[1], e[2]),
                "uv_anyv_" .. e[1] .. ": value preserved")
        end
      end
    end
    uv.setany(nil)
  end
end

-- Open upvalue vs closed upvalue.
do
  local fchunk = load_chunk("uv_open_factory", [[
    return function(xi)
      local uv = 5
      local function add(x) return x + uv end
      local function set(v) uv = v end
      local w, err = xi.compile(add)
      if not w then return nil, err end
      local r_open1 = w(1)
      local o_open1 = add(1)
      uv = 9
      local r_open2 = w(1)
      local o_open2 = add(1)
      return {
        w = w, add = add, set = set,
        r_open1 = r_open1, o_open1 = o_open1,
        r_open2 = r_open2, o_open2 = o_open2
      }
    end
  ]])
  local factory = fchunk
  if check(type(factory) == "function", "H19: open upvalue factory loaded") then
    local okf, res, err = pcall(factory, xi)
    check(okf and type(res) == "table",
          "H19: open upvalue compile/call (" .. fmt(err) .. ")")
    if okf and type(res) == "table" then
      check(res.r_open1 == 6 and res.o_open1 == 6,
            "H19 open: wrapper/original see initial open upvalue (6/6) got " ..
            fmt(res.r_open1) .. "/" .. fmt(res.o_open1))
      check(res.r_open2 == 10 and res.o_open2 == 10,
            "H19 open: wrapper/original see mutated open upvalue (10/10) got " ..
            fmt(res.r_open2) .. "/" .. fmt(res.o_open2))
      -- After factory returns the upvalue is closed.
      local ro = run(res.add, A(2))
      local rw = run(res.w, A(2))
      check_results("H19 closed upvalue initial", ro, rw)
      check(ro.ok and ro.res[1] == 11 && rw.ok and rw.res[1] == 11,
            "H19 closed upvalue initial value 11")
      res.set(20)
      ro = run(res.add, A(2))
      rw = run(res.w, A(2))
      check_results("H19 closed upvalue setter mutation", ro, rw)
      check(rw.ok and rw.res[1] == 22, "H19 closed upvalue setter value 22")
      if debug and type(debug.setupvalue) == "function" then
        local idx, nm = nil, nil
        for i = 1, 8 do
          local okg, name, val = pcall(debug.getupvalue, res.add, i)
          if not okg or name == nil then break end
          if type(val) == "number" then idx = i; nm = name; break end
        end
        if idx then
          pcall(debug.setupvalue, res.add, idx, 30)
          ro = run(res.add, A(1))
          rw = run(res.w, A(1))
          check_results("H19 debug.setupvalue mutation", ro, rw)
          check(rw.ok and rw.res[1] == 31,
                "H19 debug.setupvalue value 31 (upvalue " .. fmt(nm) .. ")")
        end
      end
    end
  end
end

-- Upvalue table with a metatable: runtime read guard exact fallback.
do
  local fchunk = load_chunk("uv_meta_factory", [[
    return function(xi)
      local hits = 0
      local mt = {
        __index = function(t, k)
          hits = hits + 1
          if k == "miss" then return "META-MISS" end
          return nil
        end
      }
      local t = setmetatable({ a = 1 }, mt)
      local function get(k) return t[k] end
      local function gethits() return hits end
      local function resethits() hits = 0 end
      local w, err = xi.compile(get)
      if not w then return nil, err end
      return { get = get, w = w, gethits = gethits, resethits = resethits }
    end
  ]])
  local factory = fchunk
  local res = type(factory) == "function" and factory(xi) or nil
  if check(type(res) == "table", "H19: metatable upvalue read compiles") then
    local function hits_run(f, args)
      res.resethits()
      local r = run(f, args)
      return r, res.gethits()
    end
    local ro, ho = hits_run(res.get, A("a"))
    local rw, hw = hits_run(res.w, A("a"))
    check_results("H19 meta existing raw key", ro, rw)
    check(ho == hw and hw == 0,
          "H19 meta existing raw key: __index side effects 0/0 (" ..
          fmt(ho) .. "/" .. fmt(hw) .. ")")
    local b = stats_get("H19 meta existing before")
    rw, hw = hits_run(res.w, A("a"))
    local a = stats_get("H19 meta existing after")
    counter_runtime_fallback(b, a, "H19 meta existing guard fallback")
    check(hw == 0, "H19 meta existing wrapper __index hits 0")

    ro, ho = hits_run(res.get, A("miss"))
    rw, hw = hits_run(res.w, A("miss"))
    check_results("H19 meta missing key", ro, rw)
    check(ho == hw and hw == 1,
          "H19 meta missing key: __index side effects 1/1 (" ..
          fmt(ho) .. "/" .. fmt(hw) .. ")")
    b = stats_get("H19 meta missing before")
    rw, hw = hits_run(res.w, A("miss"))
    a = stats_get("H19 meta missing after")
    counter_runtime_fallback(b, a, "H19 meta missing guard fallback")
    check(hw == 1 and rw.ok and rw.res[1] == "META-MISS",
          "H19 meta missing wrapper result/effect")
  end
end

-- Upvalue non-table base for raw read: runtime guard fallback exact error.
do
  local fchunk = load_chunk("uv_non_table_factory", [[
    return function(xi)
      local t = 42
      local function get(k) return t[k] end
      local w, err = xi.compile(get)
      if not w then return nil, err end
      return { get = get, w = w, t = t }
    end
  ]])
  local factory = fchunk
  local res = type(factory) == "function" and factory(xi) or nil
  if check(type(res) == "table", "H19: non-table upvalue read compiles") then
    local ro, rw = call_counter("H19 non-table upvalue read", res.w, res.get,
      A("a"), "runtime")
    check(not ro.ok and not rw.ok, "H19 non-table upvalue read: errors exact")
  end
end

-- Upvalue nil arithmetic/table failure semantics and error exactness.
do
  local fchunk = load_chunk("uv_nil_ops_factory", [[
    return function(xi)
      local up = nil
      local function add(x) return x + up end
      local function get(k) return up[k] end
      local function set(v) up = v end
      local w_add, e1 = xi.compile(add)
      if not w_add then return nil, e1 end
      local w_get, e2 = xi.compile(get)
      if not w_get then return nil, e2 end
      return { add = add, w_add = w_add, get = get, w_get = w_get,
               set = set }
    end
  ]])
  local factory = fchunk
  local res = type(factory) == "function" and factory(xi) or nil
  if check(type(res) == "table", "H19: nil upvalue ops compile") then
    local ro, rw = call_counter("H19 nil upvalue add", res.w_add, res.add,
      A(2), "runtime")
    check(not ro.ok and not rw.ok, "H19 nil upvalue add: error exact")
    ro, rw = call_counter("H19 nil upvalue get", res.w_get, res.get,
      A("x"), "runtime")
    check(not ro.ok and not rw.ok, "H19 nil upvalue get: error exact")
    res.set("5")
    ro, rw = call_counter("H19 numeric-string upvalue add", res.w_add, res.add,
      A(2), "runtime")
    check_results("H19 numeric-string upvalue add result exact", ro, rw)
  end
end

-- Metamethod side-effect counter for a non-number upvalue arithmetic fallback.
do
  local hits = 0
  local mt = setmetatable({}, {
    __add = function(a, b)
      hits = hits + 1
      return 77
    end
  })
  local fchunk = load_chunk("uv_mt_arith_factory", [[
    return function(xi, mt)
      local up = mt
      local function add(x) return x + up end
      local function set(v) up = v end
      local w, err = xi.compile(add)
      if not w then return nil, err end
      return { add = add, w = w, set = set }
    end
  ]])
  local factory = fchunk
  local res = type(factory) == "function" and factory(xi, mt) or nil
  if check(type(res) == "table", "H19: metamethod upvalue compiles") then
    hits = 0
    local ro = run(res.add, A(3))
    local ho = hits
    hits = 0
    local b = stats_get("H19 mt-uv before")
    local rw = run(res.w, A(3))
    local hw = hits
    local a = stats_get("H19 mt-uv after")
    check_results("H19 mt-uv fallback result", ro, rw)
    check(ho == 1 and hw == 1,
          "H19 mt-uv __add side effects 1/1 (" .. fmt(ho) .. "/" .. fmt(hw) .. ")")
    check(rw.ok and rw.res[1] == 77, "H19 mt-uv explicit result 77")
    counter_runtime_fallback(b, a, "H19 mt-uv guard fallback")
  end
end

-- Dump/reload/upvalue nil semantics.
do
  local fchunk = load_chunk("uv_dump_factory", [[
    return function(xi)
      local up = 5
      local function add(x) return x + up end
      local function pass() return up end
      local w_add, e1 = xi.compile(add)
      if not w_add then return nil, e1 end
      local w_pass, e2 = xi.compile(pass)
      if not w_pass then return nil, e2 end
      return { add = add, pass = pass, w_add = w_add, w_pass = w_pass }
    end
  ]])
  local factory = fchunk
  local res = type(factory) == "function" and factory(xi) or nil
  if check(type(res) == "table", "H19: dump factory compiles") then
    local d0 = safe_dump(res.add, "H19 uv dump original")
    local d1 = safe_dump(res.add, "H19 uv dump after compile")
    check(d0 and d1 and d0 == d1, "H19: upvalue function dump unchanged")
    local ok_ld, loaded = pcall(loadstring_fn, d0 or "")
    if check(ok_ld and type(loaded) == "function",
             "H19: reloaded upvalue function") then
      local d2 = safe_dump(loaded, "H19 uv dump reloaded")
      check(d2 and d2 == d0, "H19: reloaded upvalue dump byte-identical")
      local wan = compile_accept(loaded, "H19 reloaded upvalue compile")
      if wan then
        local d3 = safe_dump(loaded, "H19 uv dump recompiled")
        check(d3 and d3 == d0, "H19: reloaded upvalue dump unchanged after compile")
        -- Reloaded closures start with nil upvalues in LuaJIT.
        local ro = run(loaded, A(2))
        local rw = run(wan, A(2))
        check_results("H19 reloaded nil upvalue arithmetic", ro, rw)
        check(not ro.ok and not rw.ok,
              "H19 reloaded nil upvalue arithmetic: error exact")
        if debug and type(debug.setupvalue) == "function" then
          local idx = nil
          for i = 1, 4 do
            local okg, name, val = pcall(debug.getupvalue, loaded, i)
            if not okg or name == nil then break end
            if val == nil then idx = i; break end
          end
          if idx then
            pcall(debug.setupvalue, loaded, idx, 9)
            local b = stats_get("H19 reloaded setupvalue before")
            local r1 = run(loaded, A(2))
            local r2 = run(wan, A(2))
            check_results("H19 reloaded setupvalue differential", r1, r2)
            check(r2.ok and r2.res[1] == 11,
                  "H19 reloaded setupvalue wrapper sees 11")
            local a = stats_get("H19 reloaded setupvalue after")
            counter_accept_xi(b, a, "H19 reloaded setupvalue accept")
          end
        end
      end
    end
    -- Reloaded pass-through upvalue: nil returns one nil strictly.
    local dpass = safe_dump(res.pass, "H19 uv pass dump original")
    local ok_ldp, loadedp = pcall(loadstring_fn, dpass or "")
    if check(ok_ldp and type(loadedp) == "function",
             "H19: reloaded pass-upvalue function") then
      local wp = compile_accept(loadedp, "H19 reloaded pass compile")
      if wp then
        local before = stats_get("H19 reloaded pass before")
        local r = run(wp, A())
        local after = stats_get("H19 reloaded pass after")
        check(r.ok and r.res.n == 1 and r.res[1] == nil,
              "H19 reloaded pass returns one nil")
        counter_accept_xi(before, after, "H19 reloaded pass accept")
        check_results("H19 reloaded pass differential", run(loadedp, A()), r)
      end
    end
  end
end

-- SETUPVAL / FNEW / child proto rejection.
do
  local before = stats_get("H19 rejects before")
  req_negative("uv_setupval_setv",
    "local up = 0 return function(x) up = x return x end", A(5))
  req_negative("uv_setupval_setn",
    "local up = 0 return function(x) up = 1 return x end", A(5))
  req_negative("uv_setupval_sets",
    "local up = \"\" return function(x) up = \"v\" return x end", A(5))
  req_negative("uv_setupval_compound",
    "local up = 1 return function(x) up = up + x return x end", A(5),
    nil, true)
  req_negative("fnew_child_called",
    "return function(x) local function h(y) return y + 1 end return x end",
    A(5))
  req_negative("fnew_child_capture",
    "return function(x) local h = function() return x end return x end",
    A(5))
  req_negative("fnew_child_closure_table",
    "return function(x) local t = {} local function h() return t end " ..
    "return x end", A(5))
  local after = stats_get("H19 rejects after")
  expect_stat(after, "rejected", before.rejected + 7, "H19 rejects count")
  expect_stat(after, "compiled", before.compiled, "H19 rejects compiled")
  expect_stat(after, "executed", before.executed, "H19 rejects executed")
  expect_stat(after, "fallbacks", before.fallbacks, "H19 rejects fallbacks")
  expect_stat(after, "reused", before.reused, "H19 rejects reused")
end

-- ---------------------------------------------------------------------------
-- Shared M2 function wrappers and nested-call helper
-- ---------------------------------------------------------------------------
local function need_expr(name, src)
  local fn = load_expr(name, src)
  if not fn then return nil, nil end
  local w = compile_accept(fn, name)
  return fn, w
end

local M2 = {}
do
  local fn, w
  fn, w = need_expr("m2_cal_add1", "function(x) return x + 1 end")
  M2.c_add1, M2.w_add1 = fn, w
  fn, w = need_expr("m2_cal_inc2", "function(x) return x + 2 end")
  M2.c_inc2, M2.w_inc2 = fn, w
  fn, w = need_expr("m2_cal_dbl", "function(x) return x * 2 end")
  M2.c_dbl, M2.w_dbl = fn, w
  fn, w = need_expr("m2_cal_id", "function(x) return x end")
  M2.c_id, M2.w_id = fn, w
  fn, w = need_expr("m2_cal_zero", "function(x) return end")
  M2.c_zero, M2.w_zero = fn, w
  fn, w = need_expr("m2_cal_m4",
    "function(x) local t = {} t[1] = x return x, \"s\", t, nil end")
  M2.c_m4, M2.w_m4 = fn, w
  fn, w = need_expr("m2_cal_lt",
    "function(x) local t = {} t.v = x return t end")
  M2.c_lt, M2.w_lt = fn, w
  fn, w = need_expr("m2_cal_str", "function(x) return \"callee-str\" end")
  M2.c_str, M2.w_str = fn, w
  fn, w = need_expr("m2_call1",
    "function(callee, x) local r = callee(x) return r end")
  M2.call1, M2.w_call1 = fn, w
  fn, w = need_expr("m2_call0",
    "function(callee, x) callee(x) return 7 end")
  M2.call0, M2.w_call0 = fn, w
  fn, w = need_expr("m2_call_local",
    "function(callee, x) local u = {} local r = callee(x) " ..
    "u.r = r u.s = \"caller\" return u end")
  M2.call_local, M2.w_call_local = fn, w
  fn, w = need_expr("m2_call_chain",
    "function(f, g, x) local a = f(x) local b = g(a) return b end")
  M2.call_chain, M2.w_call_chain = fn, w
end

-- Counter check for nested calls whose oracle invokes a wrapper callee itself,
-- so stats are sampled after the oracle run and around only the wrapper call.
local function nested_check(label, w, fn, args, expectation, exec_delta)
  local ro = run(fn, args)
  local before = stats_get(label .. " before")
  local rw = run(w, args)
  local after = stats_get(label .. " after")
  check_results(label, ro, rw)
  if expectation == "xi" then
    counter_accept_xi(before, after, label, exec_delta or NESTED_EXEC_DELTA)
  elseif expectation == "entry" then
    counter_entry_fallback(before, after, label)
  elseif expectation == "runtime" then
    counter_runtime_fallback(before, after, label)
  else
    check(false, label .. ": unknown nested expectation " .. fmt(expectation))
  end
  return ro, rw, before, after
end

-- ---------------------------------------------------------------------------
-- H20: strict nested XI-to-XI calls, call-target guards, recursion
-- ---------------------------------------------------------------------------
stats_reset("H20 nested calls start")

do
  local c_add1, w_add1 = M2.c_add1, M2.w_add1
  local c_inc2, w_inc2 = M2.c_inc2, M2.w_inc2
  local c_dbl, w_dbl = M2.c_dbl, M2.w_dbl
  local c_id, w_id = M2.c_id, M2.w_id
  local c_zero, w_zero = M2.c_zero, M2.w_zero
  local c_m4, w_m4 = M2.c_m4, M2.w_m4
  local c_lt, w_lt = M2.c_lt, M2.w_lt
  local c_str, w_str = M2.c_str, M2.w_str
  local call1, w_call1 = M2.call1, M2.w_call1
  local call0, w_call0 = M2.call0, M2.w_call0
  local call_local, w_call_local = M2.call_local, M2.w_call_local
  local call_chain, w_call_chain = M2.call_chain, M2.w_call_chain
  if c_add1 and w_add1 and call1 and w_call1 and call0 and w_call0 and
     call_local and w_call_local and call_chain and w_call_chain and
     c_zero and w_zero and c_m4 and w_m4 and c_lt and w_lt and
     c_str and w_str and c_id and w_id and c_inc2 and w_inc2 and
     c_dbl and w_dbl then
    -- Single-result / zero-result nested strict XI calls.
    local ro1, rw1 = nested_check("H20 strict call1 add", w_call1, call1,
      A(w_add1, 4), "xi")
    check(rw1.ok and rw1.res.n == 1 and rw1.res[1] == 5,
          "H20 strict call1 add: explicit result 5")
    nested_check("H20 strict call0 add", w_call0, call0,
      A(w_add1, 4), "xi")
    nested_check("H20 strict call1 zero", w_call1, call1,
      A(w_zero, 4), "xi")
    nested_check("H20 strict call1 m4 trunc1", w_call1, call1,
      A(w_m4, 4), "xi")
    nested_check("H20 strict call0 m4 discard", w_call0, call0,
      A(w_m4, 4), "xi")
    nested_check("H20 strict call1 lt", w_call1, call1,
      A(w_lt, 9), "xi")
    nested_check("H20 strict call1 str", w_call1, call1,
      A(w_str, 9), "xi")
    nested_check("H20 strict call1 id table", w_call1, call1,
      A(w_id, { a = 1 }), "xi")
    nested_check("H20 strict call0 zero", w_call0, call0,
      A(w_zero, 9), "xi")

    -- Caller stores callee-returned local table / string / input table as a
    -- value (not as a writable base).
    local rid = M2.c_id
    local inp = { mark = "input" }
    local snap = snapshot_table(inp)
    local ro, rw = nested_check("H20 caller stores callee local table",
      w_call_local, call_local, A(w_lt, 9), "xi")
    if check(ro.ok and rw.ok and rw.res.n == 1 and type(rw.res[1]) == "table",
             "H20 caller local table result shape") then
      check(rw.res[1].s == "caller" and type(rw.res[1].r) == "table" and
            rw.res[1].r.v == 9, "H20 caller stored callee local table values")
    end
    ro, rw = nested_check("H20 caller stores callee string",
      w_call_local, call_local, A(w_str, 9), "xi")
    if check(ro.ok and rw.ok and rw.res.n == 1 and type(rw.res[1]) == "table",
             "H20 caller string result shape") then
      check(rw.res[1].s == "caller" and rw.res[1].r == "callee-str",
            "H20 caller stored callee string value")
    end
    ro, rw = nested_check("H20 caller stores callee input table",
      w_call_local, call_local, A(w_id, inp), "xi")
    if check(ro.ok and rw.ok and rw.res.n == 1 and type(rw.res[1]) == "table",
             "H20 caller input table result shape") then
      check(raw_ident(rw.res[1].r, inp),
            "H20 caller stored callee input table identity")
    end
    check(table_unchanged(inp, snap), "H20 caller input table unchanged")

    -- Multi-level nested calls (two callee levels in one caller).
    local ro2c, rw2c = nested_check("H20 strict chain inc2->dbl", w_call_chain,
      call_chain, A(w_inc2, w_dbl, 3), "xi")
    check(rw2c.ok and rw2c.res.n == 1 and rw2c.res[1] == 10,
          "H20 chain explicit result 10 (inc2 3+2=5, dbl 10)")

    -- Zero-argument fixed nested calls (C=1) and zero-result form.
    local czfn = load_expr("m2_cal_zeroarg", "function() return 4 end")
    local w_cz = czfn and compile_accept(czfn, "m2_cal_zeroarg")
    local callzfn = load_expr("m2_call_zeroarg",
      "function(callee) local r = callee() return r end")
    local w_callz = callzfn and
      compile_accept(callzfn, "m2_call_zeroarg")
    local callzsfn = load_expr("m2_call_zeroarg_stmt",
      "function(callee) callee() return 7 end")
    local w_callzs = callzsfn and
      compile_accept(callzsfn, "m2_call_zeroarg_stmt")
    if check(czfn and w_cz and callzfn and w_callz and callzsfn and w_callzs,
             "H20 zero-argument nested call fixtures compile") then
      local ro3, rw3 = nested_check("H20 strict 0-arg call",
        w_callz, callzfn, A(w_cz), "xi")
      check(rw3.ok and rw3.res.n == 1 and rw3.res[1] == 4,
            "H20 strict 0-arg call explicit result 4")
      local ro4, rw4 = nested_check("H20 strict 0-arg zero-result",
        w_callzs, callzsfn, A(w_cz), "xi")
      check(rw4.ok and rw4.res.n == 1 and rw4.res[1] == 7,
            "H20 strict 0-arg zero-result explicit result 7")
    end

    -- Call-target guard: ordinary Lua/C/callable-table/non-callable targets
    -- must fall back the caller to the exact original function.
    local plain = function(x) return x * 2 end
    local ro2, rw2 = nested_check("H20 target plain lua", w_call1, call1,
      A(plain, 6), "runtime")
    check(ro2.ok and rw2.ok and rw2.res[1] == 12,
          "H20 target plain lua result 12")
    local mlua = function(x) return x * 2 end
    ro2, rw2 = nested_check("H20 target C floor", w_call1, call1,
      A(math.floor, 7.9), "runtime")
    check(rw2.ok and rw2.res[1] == 7, "H20 target C floor result 7")
    nested_check("H20 target C len", w_call1, call1,
      A(string.len, "abcd"), "runtime")
    ro2, rw2 = nested_check("H20 target nil", w_call1, call1,
      A(nil, 6), "runtime")
    check(not ro2.ok and not rw2.ok, "H20 target nil errors exact")
    ro2, rw2 = nested_check("H20 target number", w_call1, call1,
      A(12, 6), "runtime")
    check(not ro2.ok and not rw2.ok, "H20 target number errors exact")
    ro2, rw2 = nested_check("H20 target noncallable table", w_call1, call1,
      A({}, 6), "runtime")
    check(not ro2.ok and not rw2.ok, "H20 target noncallable table errors exact")

    local chits = 0
    local callable = setmetatable({}, {
      __call = function(self, x)
        chits = chits + 1
        return x * 3
      end
    })
    chits = 0
    local rco = run(call1, A(callable, 5))
    local hco = chits
    chits = 0
    local b = stats_get("H20 callable target before")
    local rca = run(w_call1, A(callable, 5))
    local hca = chits
    local a = stats_get("H20 callable target after")
    check_results("H20 callable target differential", rco, rca)
    check(hco == 1 and hca == 1,
          "H20 callable target __call hits 1/1 (" .. fmt(hco) .. "/" ..
          fmt(hca) .. ")")
    check(rca.ok and rca.res[1] == 15, "H20 callable target result 15")
    counter_runtime_fallback(b, a, "H20 callable target fallback")

    -- Zero-result caller with non-wrapper target also falls back exactly.
    nested_check("H20 call0 target plain lua", w_call0, call0,
      A(plain, 5), "runtime")
    check_results("H20 call0 target plain differential",
      run(call0, A(plain, 5)), run(w_call0, A(plain, 5)))

    -- Upvalue call-target guard exactness and dynamic mutation.
    local uchunk = load_chunk("m2_uv_target_factory", [[
      return function(xi)
        local target
        local function invoke(x) local r = target(x) return r end
        local function sett(v) target = v end
        local w, err = xi.compile(invoke)
        if not w then return nil, err end
        return { invoke = invoke, w = w, sett = sett }
      end
    ]])
    local ufactory = uchunk
    local ures = type(ufactory) == "function" and ufactory(xi) or nil
    if check(type(ures) == "table", "H20 upvalue target factory compiles") then
      ures.sett(w_add1)
      local r, w = ures.invoke, ures.w
      local rro, rrw = nested_check("H20 upvalue target wrapper", w, r, A(4), "xi")
      check(rrw.ok and rrw.res[1] == 5, "H20 upvalue target wrapper result 5")
      ures.sett(plain)
      rro, rrw = nested_check("H20 upvalue target plain lua", w, r, A(6), "runtime")
      check(rrw.ok and rrw.res[1] == 12, "H20 upvalue target plain result 12")
      ures.sett(math.floor)
      rro, rrw = nested_check("H20 upvalue target C floor", w, r, A(7.9), "runtime")
      check(rrw.ok and rrw.res[1] == 7, "H20 upvalue target C result 7")
      ures.sett(callable)
      chits = 0
      local uo = run(r, A(5)); local uho = chits
      chits = 0
      b = stats_get("H20 upvalue callable before")
      local ua = run(w, A(5)); local uha = chits
      a = stats_get("H20 upvalue callable after")
      check_results("H20 upvalue target callable differential", uo, ua)
      check(uho == 1 and uha == 1,
            "H20 upvalue callable hits 1/1 (" .. fmt(uho) .. "/" ..
            fmt(uha) .. ")")
      counter_runtime_fallback(b, a, "H20 upvalue callable fallback")
      ures.sett(nil)
      rro, rrw = nested_check("H20 upvalue target nil", w, r, A(3), "runtime")
      check(not rro.ok and not rrw.ok, "H20 upvalue target nil errors exact")
      ures.sett(w_add1)
      rro, rrw = nested_check("H20 upvalue target wrapper again", w, r, A(6), "xi")
      check(rrw.ok and rrw.res[1] == 7, "H20 upvalue target wrapper again 7")
    end

    -- Recursion via upvalue.
    local rchunk = load_chunk("m2_rec_uv_factory", [[
      return function(xi)
        local self
        local function rec(n)
          if n <= 1 then return 1 end
          local r = self(n - 1)
          return n * r
        end
        local w, err = xi.compile(rec)
        if not w then return nil, err end
        self = w
        local function set(v) self = v end
        return { rec = rec, w = w, set = set }
      end
    ]])
    local rfactory = rchunk
    local rres = type(rfactory) == "function" and rfactory(xi) or nil
    if check(type(rres) == "table", "H20 upvalue recursion compiles") then
      for _, n in ipairs({ 0, 1, 2, 5, 10 }) do
        local rro, rrw = nested_check("H20 upvalue recursion n=" .. n,
          rres.w, rres.rec, A(n), "xi")
        local want = 1
        for i = 2, n do want = want * i end
        check(rrw.ok and rrw.res.n == 1 and rrw.res[1] == want,
              "H20 upvalue recursion n=" .. n .. " expected " .. fmt(want))
      end
    end

    -- Recursion via parameter using a single fixed argument (C=2): the
    -- context table carries self and n; nested call is ctx.self(nxt).
    local recp = load_expr("m2_rec_param",
      "function(ctx) if ctx.n <= 1 then return 1 end " ..
      "local nxt = { self = ctx.self, n = ctx.n - 1 } " ..
      "local r = ctx.self(nxt) return ctx.n * r end")
    local w_recp = recp and compile_accept(recp, "m2_rec_param")
    if check(recp ~= nil and w_recp ~= nil,
             "H20 param recursion compiles (single-arg fixed CALL)") then
      for _, n in ipairs({ 0, 1, 3, 5, 8 }) do
        local rro, rrw = nested_check("H20 param recursion n=" .. n,
          w_recp, recp, A({ self = w_recp, n = n }), "xi")
        local want = 1
        for i = 2, n do want = want * i end
        check(rrw.ok and rrw.res[1] == want,
              "H20 param recursion n=" .. n .. " expected " .. fmt(want))
      end
    end

    -- Depth-cap fallback: small depth strict, deep depth exact via fallback.
    -- Single-argument context call keeps bytecode CALL within C=2.
    local sump = load_expr("m2_rec_sum_param",
      "function(ctx) if ctx.n <= 1 then return 1 end " ..
      "local nxt = { self = ctx.self, n = ctx.n - 1 } " ..
      "local r = ctx.self(nxt) return r + 1 end")
    local w_sump = sump and compile_accept(sump, "m2_rec_sum_param")
    if sump and w_sump then
      local rso, rsmall = nested_check("H20 depth small", w_sump, sump,
        A({ self = w_sump, n = 4 }), "xi")
      check(rsmall.ok and rsmall.res[1] == 4, "H20 depth small result 4")
      local cap_seen = false
      local cap_at = nil
      for _, n in ipairs({ 8, 32, 64, 128, 256, 512, 1024 }) do
        local ro = run(sump, A({ self = w_sump, n = n }))
        local b = stats_get("H20 depth n=" .. n .. " before")
        local rw = run(w_sump, A({ self = w_sump, n = n }))
        local a = stats_get("H20 depth n=" .. n .. " after")
        check_results("H20 depth n=" .. n .. " differential", ro, rw)
        check(rw.ok and rw.res.n == 1 and rw.res[1] == n,
              "H20 depth n=" .. n .. " exact result " .. fmt(n) ..
              " got " .. fmt(rw.ok and rw.res[1] or rw.err))
        local fb = a.fallbacks - b.fallbacks
        if fb > 0 and not cap_seen then
          cap_seen = true
          cap_at = n
        end
        if cap_seen and n >= (cap_at or 0) * 2 then break end
      end
      check(cap_seen,
            "H20 depth-cap fallback observed by depth 1024 (cap at " ..
            fmt(cap_at or -1) .. ")")
    end

    -- A depth-cap fallback call on the upvalue recursion as well.
    if type(rres) == "table" then
      -- Bound via shared upvalue self from a fresh factory.
      local schunk = load_chunk("m2_rec_sum_uv_factory", [[
        return function(xi)
          local self
          local function rec(n)
            if n <= 1 then return 1 end
            local r = self(n - 1)
            return r + 1
          end
          local w, err = xi.compile(rec)
          if not w then return nil, err end
          self = w
          return { rec = rec, w = w }
        end
      ]])
      local sfac = schunk
      local sres = type(sfac) == "function" and sfac(xi) or nil
      if check(type(sres) == "table", "H20 upvalue sum recursion compiles") then
        local rso2, rsw = nested_check("H20 uv depth small", sres.w, sres.rec,
          A(4), "xi")
        check(rsw.ok and rsw.res[1] == 4, "H20 uv depth small result 4")
        local seen = false
        local seen_at = nil
        for _, n in ipairs({ 32, 128, 512 }) do
          local ro = run(sres.rec, A(n))
          local b = stats_get("H20 uv depth n=" .. n .. " before")
          local rw = run(sres.w, A(n))
          local a = stats_get("H20 uv depth n=" .. n .. " after")
          check_results("H20 uv depth n=" .. n .. " differential", ro, rw)
          check(rw.ok and rw.res[1] == n,
                "H20 uv depth n=" .. n .. " exact result")
          if a.fallbacks - b.fallbacks > 0 and not seen then
            seen = true
            seen_at = n
          end
          if seen and n >= (seen_at or 0) * 2 then break end
        end
        check(seen, "H20 uv depth-cap fallback observed by depth 512")
      end
    end
  else
    check(false, "H20 prerequisite M2 wrappers compiled")
  end
end

-- Caller TSET to a table returned by a nested callee: must reject or fall back
-- (never silently write through non-local provenance).
local tset_outcomes = { reject = 0, fallback = 0 }
local function tset_returned_probe(name, src, mkargs, check_fn)
  local fn = load_expr(name, src)
  if not fn then return end
  local d0 = safe_dump(fn, name .. " original")
  local s0 = stats_get(name .. " before compile")
  local okc, w, err = compile_result(fn, name)
  if not okc then return end
  local s1 = stats_get(name .. " after compile")
  if w == nil then
    check(type(err) == "string" and #err > 0,
          name .. ": TSET returned-table reject error nonempty")
    expect_stat(s1, "rejected", s0.rejected + 1, name .. " reject counters")
    expect_stat(s1, "compiled", s0.compiled, name .. " reject compiled")
    local ro = run(fn, mkargs({}))
    check_ok(name .. ": TSET returned-table original works after reject", ro)
    if d0 then
      check(safe_dump(fn, name .. " after reject") == d0,
            name .. ": TSET returned-table dump unchanged after reject")
      local ok_ld, loaded = pcall(loadstring_fn, d0)
      if check(ok_ld and type(loaded) == "function",
               name .. ": TSET reloaded original") then
        check_results(name .. ": TSET reloaded differential", ro,
                      run(loaded, mkargs({})))
      end
    end
    tset_outcomes.reject = tset_outcomes.reject + 1
    if check_fn then check_fn(name .. " reject", nil, nil) end
  else
    expect_stat(s1, "compiled", s0.compiled + 1, name .. " accepted compiled")
    if d0 then
      check(safe_dump(fn, name .. " after accepted") == d0,
            name .. ": TSET returned-table dump unchanged accepted")
    end
    local state = {}
    local function mk() return mkargs(state) end
    local ro = run(fn, mk())
    local b = stats_get(name .. " call before")
    local args_w = mk()
    local rw = run(w, args_w)
    local a = stats_get(name .. " call after")
    check_results(name .. ": TSET returned-table differential", ro, rw)
    if check_fn then check_fn(name .. " accepted", ro, rw, state, args_w) end
    -- If accepted, TSET to non-local result must guard-fallback: outer wrapper
    -- already executed nested callee strict, then aborts at TSET; the fallback
    -- original caller calls the callee wrapper top-level (executed +1).
    expect_stat(a, "fallbacks", b.fallbacks + 1,
                name .. ": TSET fallback count")
    expect_stat(a, "executed", b.executed + 1,
                name .. ": TSET fallback original callee wrapper executed")
    for _, k in ipairs(EXTRA_STAT_FIELDS) do
      if b[k] ~= nil and a[k] ~= nil then
        expect_stat(a, k, b[k] + 1, name .. ": TSET " .. k)
      end
    end
    if INSNS_DYNAMIC then
      check(a.xi_insns > b.xi_insns, name .. ": TSET dynamic xi_insns increases")
    else
      expect_stat(a, "xi_insns", b.xi_insns, name .. ": TSET static xi_insns")
    end
    tset_outcomes.fallback = tset_outcomes.fallback + 1
  end
end

do
  local w_id, w_lt = M2.w_id, M2.w_lt
  if w_id and w_lt then
    local state1 = { input = nil }
    tset_returned_probe("H20 tset_direct_input",
      "function(callee, t) local r = callee(t) r.x = 1 return r end",
      function(st)
        local t = { v = 9 }
        st.input = t
        return A(w_id, t)
      end,
      function(label, ro, rw, st, args_w)
        if rw and rw.ok and type(rw.res[1]) == "table" then
          check(rw.res[1].v == 9 and rw.res[1].x == 1,
                label .. ": returned table fields v=9,x=1")
          if st and st.input then
            check(raw_ident(rw.res[1], st.input) and st.input.x == 1,
                  label .. ": returned identity/input written once")
          end
        end
      end)
    local state2 = { input = nil }
    tset_returned_probe("H20 tset_alias_input",
      "function(callee, t) local r = callee(t) local u = {} " ..
      "u.r = r u.r.x = 2 return u end",
      function(st)
        local t = { v = 5 }
        st.input = t
        return A(w_id, t)
      end,
      function(label, ro, rw, st, args_w)
        if rw and rw.ok and rw.res.n == 1 and type(rw.res[1]) == "table" then
          local u = rw.res[1]
          check(type(u.r) == "table" and u.r.v == 5 and u.r.x == 2,
                label .. ": alias input table fields")
          if st and st.input then
            check(raw_ident(u.r, st.input) and st.input.x == 2,
                  label .. ": alias identity/input written once")
          end
        end
      end)
    tset_returned_probe("H20 tset_direct_local",
      "function(callee, x) local r = callee(x) r.x = 3 return r end",
      function() return A(w_lt, 7) end,
      function(label, ro, rw)
        if rw and rw.ok and rw.res.n == 1 and type(rw.res[1]) == "table" then
          check(rw.res[1].v == 7 and rw.res[1].x == 3,
                label .. ": local returned table v=7,x=3")
        end
      end)
    tset_returned_probe("H20 tset_alias_local",
      "function(callee, x) local r = callee(x) local u = {} " ..
      "u.r = r u.r.x = 4 return u end",
      function() return A(w_lt, 8) end,
      function(label, ro, rw)
        if rw and rw.ok and rw.res.n == 1 and type(rw.res[1]) == "table" then
          local u = rw.res[1]
          check(type(u.r) == "table" and u.r.v == 8 and u.r.x == 4,
                label .. ": alias local table fields")
        end
      end)
  end
  check(tset_outcomes.reject + tset_outcomes.fallback == 4,
        "H20 tset returned-table probes classified (reject=" ..
        fmt(tset_outcomes.reject) .. " fallback=" ..
        fmt(tset_outcomes.fallback) .. ")")
end

-- ---------------------------------------------------------------------------
-- H21: strict guard abort propagates to caller; exact side effects/error;
-- local mutations discarded; inputs unchanged
-- ---------------------------------------------------------------------------
stats_reset("H21 abort start")

local function abort_side_effect_setup()
  local hits = 0
  local mt = setmetatable({}, {
    __add = function(a, b)
      hits = hits + 1
      return 55
    end
  })
  local fchunk = load_chunk("m2_uv_arith_mt_factory", [[
    return function(xi, mt)
      local up = mt
      local function c(x) return x + up end
      local w, err = xi.compile(c)
      if not w then return nil, err end
      return { c = c, w = w }
    end
  ]])
  local fac = fchunk
  local res = type(fac) == "function" and fac(xi, mt) or nil
  return res, mt, function() return hits end, function() hits = 0 end, mt
end

do
  local w_call1, call1 = M2.w_call1, M2.call1
  local w_add1 = M2.w_add1
  local res, mt, gethits, resethits = abort_side_effect_setup()
  if check(type(res) == "table" and w_call1 and call1 and w_add1,
           "H21 abort fixtures compiled") then
    local w_uadd = res.w

    -- Entry guard failure inside nested callee aborts caller; only original
    -- caller restarts and executes original callee once via callee wrapper.
    local ehits = 0
    local emt = setmetatable({}, {
      __add = function(a, b) ehits = ehits + 1; return 55 end
    })
    ehits = 0
    local ro = run(call1, A(w_add1, emt))
    local ho = ehits
    ehits = 0
    local b = stats_get("H21 entry abort before")
    local rw = run(w_call1, A(w_add1, emt))
    local hw = ehits
    local a = stats_get("H21 entry abort after")
    check_results("H21 callee entry abort differential", ro, rw)
    check(ho == 1 and hw == 1,
          "H21 callee entry abort __add hits 1/1 (" .. fmt(ho) .. "/" ..
          fmt(hw) .. ")")
    expect_stat(a, "fallbacks", b.fallbacks + 2, "H21 entry abort fallbacks")
    for _, k in ipairs(EXTRA_STAT_FIELDS) do
      if b[k] ~= nil and a[k] ~= nil then
        expect_stat(a, k, b[k] + 1, "H21 entry abort " .. k)
      end
    end
    expect_stat(a, "executed", b.executed, "H21 entry abort executed")
    if INSNS_DYNAMIC then
      check(a.xi_insns > b.xi_insns, "H21 entry abort dynamic xi_insns increases")
    end

    -- Mid-run guard failure in nested callee (non-number arithmetic upvalue)
    -- aborts outer; side-effect count exactly once, error/result exact.
    resethits()
    ro = run(call1, A(w_uadd, 5))
    ho = gethits()
    resethits()
    b = stats_get("H21 midrun abort before")
    rw = run(w_call1, A(w_uadd, 5))
    hw = gethits()
    a = stats_get("H21 midrun abort after")
    check_results("H21 callee midrun abort differential", ro, rw)
    check(ho == 1 and hw == 1,
          "H21 midrun abort __add hits 1/1 (" .. fmt(ho) .. "/" ..
          fmt(hw) .. ")")
    check(rw.ok and rw.res[1] == 55, "H21 midrun abort result 55")
    expect_stat(a, "fallbacks", b.fallbacks + 2, "H21 midrun abort fallbacks")
    expect_stat(a, "executed", b.executed, "H21 midrun abort executed")
    for _, k in ipairs(EXTRA_STAT_FIELDS) do
      if b[k] ~= nil and a[k] ~= nil then
        expect_stat(a, k, b[k] + 2, "H21 midrun abort " .. k)
      end
    end
    if INSNS_DYNAMIC then
      check(a.xi_insns > b.xi_insns, "H21 midrun abort dynamic xi_insns increases")
    else
      expect_stat(a, "xi_insns", b.xi_insns, "H21 midrun abort static xi_insns")
    end

    -- Erroring side effect in callee: exact error and single execution.
    local e2hits = 0
    local emt2 = setmetatable({}, {
      __add = function(a, b)
        e2hits = e2hits + 1
        error("M2-ABORT-BOOM", 0)
      end
    })
    local e2chunk = load_chunk("m2_uv_arith_err_factory", [[
      return function(xi, mt)
        local up = mt
        local function c(x) return x + up end
        local w, err = xi.compile(c)
        if not w then return nil, err end
        return { c = c, w = w }
      end
    ]])
    local e2fac = e2chunk
    local e2res = type(e2fac) == "function" and e2fac(xi, emt2) or nil
    if check(type(e2res) == "table", "H21 error side-effect fixture compiles") then
      e2hits = 0
      ro = run(call1, A(e2res.w, 5))
      ho = e2hits
      e2hits = 0
      b = stats_get("H21 error abort before")
      rw = run(w_call1, A(e2res.w, 5))
      hw = e2hits
      a = stats_get("H21 error abort after")
      check_results("H21 error abort differential", ro, rw)
      check(not ro.ok and not rw.ok, "H21 error abort both error")
      check(value_eq(ro.err, rw.err) and ro.err == "M2-ABORT-BOOM",
            "H21 error abort exact message (" .. fmt(rw.err) .. ")")
      check(ho == 1 and hw == 1,
            "H21 error abort __add hits 1/1 (" .. fmt(ho) .. "/" ..
            fmt(hw) .. ")")
      expect_stat(a, "fallbacks", b.fallbacks + 2, "H21 error abort fallbacks")
      expect_stat(a, "executed", b.executed, "H21 error abort executed")
      for _, k in ipairs(EXTRA_STAT_FIELDS) do
        if b[k] ~= nil and a[k] ~= nil then
          expect_stat(a, k, b[k] + 2, "H21 error abort " .. k)
        end
      end
    end

    -- Nested call-target guard abort inside callee propagates to outer.
    local thits = 0
    local errfn = function(x)
      thits = thits + 1
      error("M2-TARGET-BOOM", 0)
    end
    local ichunk = load_chunk("m2_inner_target_factory", [[
      return function(xi)
        local target
        local function inner(x) local r = target(x) return r end
        local function sett(v) target = v end
        local w, err = xi.compile(inner)
        if not w then return nil, err end
        return { inner = inner, w = w, sett = sett }
      end
    ]])
    local ifac = ichunk
    local ires = type(ifac) == "function" and ifac(xi) or nil
    if check(type(ires) == "table", "H21 inner target fixture compiles") then
      ires.sett(errfn)
      thits = 0
      ro = run(call1, A(ires.w, 5))
      ho = thits
      thits = 0
      b = stats_get("H21 target abort before")
      rw = run(w_call1, A(ires.w, 5))
      hw = thits
      a = stats_get("H21 target abort after")
      check_results("H21 target abort differential", ro, rw)
      check(not rw.ok and value_eq(ro.err, rw.err) and
            ro.err == "M2-TARGET-BOOM",
            "H21 target abort exact error (" .. fmt(rw.err) .. ")")
      check(ho == 1 and hw == 1,
            "H21 target abort side-effect hits 1/1 (" .. fmt(ho) .. "/" ..
            fmt(hw) .. ")")
      expect_stat(a, "fallbacks", b.fallbacks + 2, "H21 target abort fallbacks")
      expect_stat(a, "executed", b.executed, "H21 target abort executed")
      for _, k in ipairs(EXTRA_STAT_FIELDS) do
        if b[k] ~= nil and a[k] ~= nil then
          expect_stat(a, k, b[k] + 2, "H21 target abort " .. k)
        end
      end
    end

    -- Multi-level abort: top caller -> mid wrapper -> leaf wrapper failure.
    local mchunk = load_chunk("m2_mid_factory", [[
      return function(xi)
        local target
        local function mid(x) local r = target(x) return r end
        local function sett(v) target = v end
        local w, err = xi.compile(mid)
        if not w then return nil, err end
        return { mid = mid, w = w, sett = sett }
      end
    ]])
    local mfac = mchunk
    local mres = type(mfac) == "function" and mfac(xi) or nil
    local top = load_expr("m2_top",
      "function(mid, x) local r = mid(x) return r end")
    local w_top = top and compile_accept(top, "m2_top")
    if check(type(mres) == "table" and top and w_top,
             "H21 multi-level abort fixtures compile") then
      mres.sett(res.w)
      resethits()
      ro = run(top, A(mres.w, 5))
      ho = gethits()
      resethits()
      b = stats_get("H21 multilevel abort before")
      rw = run(w_top, A(mres.w, 5))
      hw = gethits()
      a = stats_get("H21 multilevel abort after")
      check_results("H21 multi-level abort differential", ro, rw)
      check(ho == 1 and hw == 1,
            "H21 multi-level abort leaf __add hits 1/1 (" .. fmt(ho) .."/"..
            fmt(hw) .. ")")
      check(rw.ok and rw.res[1] == 55, "H21 multi-level abort result 55")
      expect_stat(a, "fallbacks", b.fallbacks + 3, "H21 multilevel fallbacks")
      expect_stat(a, "executed", b.executed, "H21 multilevel executed")
      for _, k in ipairs(EXTRA_STAT_FIELDS) do
        if b[k] ~= nil and a[k] ~= nil then
          expect_stat(a, k, b[k] + 3, "H21 multilevel " .. k)
        end
      end
    end

    -- Caller local table mutations before abort are discarded; input table
    -- remains unchanged; result equals original caller restart semantics.
    local abort_caller = load_expr("m2_abort_caller",
      "function(callee, input, x) local loc = {} " ..
      "loc.a = input.a loc[1] = x loc.b = \"pre\" " ..
      "local r = callee(x) loc.b = r return loc, input.a end")
    local w_abort_caller = abort_caller and
      compile_accept(abort_caller, "m2_abort_caller")
    if check(abort_caller ~= nil and w_abort_caller ~= nil,
             "H21 abort caller compiles") then
      local inp = { a = 9, other = "keep" }
      local snap = snapshot_table(inp)
      resethits()
      ro = run(abort_caller, A(w_uadd, inp, 5))
      ho = gethits()
      check(table_unchanged(inp, snap), "H21 abort caller oracle input unchanged")
      resethits()
      local inp2 = { a = 9, other = "keep" }
      local snap2 = snapshot_table(inp2)
      b = stats_get("H21 abort caller before")
      rw = run(w_abort_caller, A(w_uadd, inp2, 5))
      hw = gethits()
      a = stats_get("H21 abort caller after")
      check_results("H21 abort caller differential", ro, rw)
      check(table_unchanged(inp2, snap2),
            "H21 abort caller wrapper input unchanged")
      check(ho == 1 and hw == 1,
            "H21 abort caller __add hits 1/1 (" .. fmt(ho) .. "/" ..
            fmt(hw) .. ")")
      if check(rw.ok and rw.res.n == 2 and type(rw.res[1]) == "table",
               "H21 abort caller result shape") then
        check(rw.res[1].a == 9 and rw.res[1][1] == 5 and
              rw.res[1].b == 55 and rw.res[2] == 9,
              "H21 abort caller explicit values")
      end
      expect_stat(a, "fallbacks", b.fallbacks + 2,
                  "H21 abort caller fallbacks")
      expect_stat(a, "executed", b.executed, "H21 abort caller executed")
      for _, k in ipairs(EXTRA_STAT_FIELDS) do
        if b[k] ~= nil and a[k] ~= nil then
          expect_stat(a, k, b[k] + 2, "H21 abort caller " .. k)
        end
      end
    end

    -- Erroring abort caller: input unchanged, error exact, single side effect.
    local err_caller = load_expr("m2_abort_err_caller",
      "function(callee, input, x) local loc = {} loc[1] = x " ..
      "local r = callee(x) loc[2] = r return loc end")
    local w_err_caller = err_caller and
      compile_accept(err_caller, "m2_abort_err_caller")
    if err_caller and w_err_caller and type(e2res) == "table" then
      local inp = { keep = 1 }
      local snap = snapshot_table(inp)
      e2hits = 0
      ro = run(err_caller, A(e2res.w, inp, 5))
      ho = e2hits
      check(table_unchanged(inp, snap),
            "H21 abort err caller oracle input unchanged")
      e2hits = 0
      local inp2 = { keep = 1 }
      local snap2 = snapshot_table(inp2)
      rw = run(w_err_caller, A(e2res.w, inp2, 5))
      hw = e2hits
      check_results("H21 abort err caller differential", ro, rw)
      check(table_unchanged(inp2, snap2),
            "H21 abort err caller wrapper input unchanged")
      check(ho == 1 and hw == 1,
            "H21 abort err caller hits 1/1 (" .. fmt(ho) .. "/" ..
            fmt(hw) .. ")")
    end
  end
end

-- ---------------------------------------------------------------------------
-- H22: multiple fixed returns 0/1/2/4, exact counts, truncation, rejection
-- ---------------------------------------------------------------------------
stats_reset("H22 multiple returns start")

local RET_CASES = {
  { name = "ret0_branch", src = "function(x) if x then return end return end", n = 0 },
  { name = "ret0_bare", src = "function(x) return end", n = 0 },
  { name = "ret1_val", src = "function(x) return x end", n = 1 },
  { name = "ret1_nil", src = "function(x) return nil end", n = 1 },
  { name = "ret1_str", src = "function(x) return \"r1s\" end", n = 1 },
  { name = "ret1_local_table",
    src = "function(x) local t = {} t[1] = x return t end", n = 1 },
  { name = "ret2_pair",
    src = "function(x) local t = {} t[1] = x return x, t end", n = 2 },
  { name = "ret2_nil_tail", src = "function(x) return x, nil end", n = 2 },
  { name = "ret2_nil_head", src = "function(x) return nil, x end", n = 2 },
  { name = "ret2_str_table",
    src = "function(x) local t = {} t[1] = x return \"two\", t end", n = 2 },
  { name = "ret4_mix",
    src = "function(x) local t = {} t[1] = x return x, \"two\", t, nil end",
    n = 4 },
  { name = "ret4_nil_head",
    src = "function(x) return nil, false, \"s\", 4 end", n = 4 },
  { name = "ret4_all_scalars",
    src = "function(x) return x, x + 1, x * 2, -x end", n = 4 },
}

local RET_W = {}
local RET_F = {}
local function cap(...) return select("#", ...) end

do
  local vecs = { A(7), A("str"), A(nil), A(true), A(false), A({}) }
  for _, case in ipairs(RET_CASES) do
    local fn = load_expr("m2_" .. case.name, case.src)
    if fn then
      local d0 = safe_dump(fn, case.name .. " original")
      local w = compile_accept(fn, "m2_" .. case.name)
      if w then
        RET_W[case.name] = w
        RET_F[case.name] = fn
        local d1 = safe_dump(fn, case.name .. " after compile")
        check(d0 and d1 and d0 == d1,
              case.name .. ": dump unchanged after accepted compile")
        local ok_ld, loaded = pcall(loadstring_fn, d0 or "")
        if check(ok_ld and type(loaded) == "function",
                 case.name .. ": reload dump returns function") then
          local d2 = safe_dump(loaded, case.name .. " reloaded")
          check(d2 and d2 == d0,
                case.name .. ": reloaded dump byte-identical")
          local w2 = compile_accept(loaded, case.name .. " reloaded")
          if w2 then
            local d3 = safe_dump(loaded, case.name .. " recompiled")
            check(d3 and d3 == d0,
                  case.name .. ": reloaded dump unchanged after compile")
            local rl = run(loaded, A(5))
            local rwl = run(w2, A(5))
            check_results(case.name .. " reloaded wrapper differential", rl, rwl)
          end
        end
        local vlist = vecs
        if case.name == "ret4_all_scalars" then
          vlist = { A(7), A(0), A(-3), A(2.5) }
        end
        for i, a in ipairs(vlist) do
          local ro, rw, b, af = call_counter(
            case.name .. " vec " .. i, w, fn, a, "xi")
          if ro.ok and rw.ok then
            check(ro.res.n == case.n,
                  case.name .. " vec " .. i .. ": oracle result count " ..
                  fmt(ro.res.n) .. " expected " .. case.n)
            check(rw.res.n == case.n,
                  case.name .. " vec " .. i .. ": wrapper result count " ..
                  fmt(rw.res.n) .. " expected " .. case.n)
            -- Direct select('#', ...) expansion anchor through wrapper:
            local sel_ok, sel_n = pcall(function()
              local f = w
              local args = a
              return select("#", f(unpack_fn(args, 1, args.n)))
            end)
            check(sel_ok and sel_n == case.n,
                  case.name .. " vec " .. i ..
                  ": select('#',...) wrapper count " .. fmt(sel_n) ..
                  " expected " .. case.n)
          end
        end
      end
    end
  end
  check(RET_W.ret0_branch ~= nil and RET_W.ret1_val ~= nil and
        RET_W.ret2_pair ~= nil and RET_W.ret4_mix ~= nil,
        "H22: all required return-count wrappers compiled")
  -- Explicit trailing nil / count anchors.
  if RET_W.ret2_nil_tail then
    local r = run(RET_W.ret2_nil_tail, A(9))
    check(r.ok and r.res.n == 2 and r.res[1] == 9 and r.res[2] == nil,
          "H22 ret2_nil_tail: two results with trailing nil")
    local po = pack(RET_W.ret2_nil_tail(9))
    check(po.n == 2 and po[1] == 9 and po[2] == nil,
          "H22 ret2_nil_tail: direct pack preserves trailing nil")
  end
  if RET_W.ret4_mix then
    local r = run(RET_W.ret4_mix, A(9))
    check(r.ok and r.res.n == 4 and r.res[1] == 9 and r.res[2] == "two" and
          type(r.res[3]) == "table" and r.res[4] == nil,
          "H22 ret4_mix: four results with table and trailing nil")
    local po = pack(RET_W.ret4_mix(9))
    check(po.n == 4 and po[4] == nil,
          "H22 ret4_mix: direct pack preserves four results")
  end
  if RET_W.ret0_branch then
    local r = run(RET_W.ret0_branch, A(true))
    check(r.ok and r.res.n == 0, "H22 ret0_branch: zero results when true")
    local r2 = run(RET_W.ret0_branch, A(false))
    check(r2.ok and r2.res.n == 0, "H22 ret0_branch: zero results when false")
  end
end

-- Upvalue values in fixed 2/4 multiple returns; local table GC rooted.
do
  local fchunk = load_chunk("m2_ret_uv_factory", [[
    return function(xi)
      local s = "uv-mr-str"
      local t = { tag = "uv-mr-table" }
      local nv = nil
      local function f(x)
        local l = {}
        l[1] = x
        return x, s, t, l
      end
      local function f2(x) return nv, t end
      local w, e1 = xi.compile(f)
      if not w then return nil, e1 end
      local w2, e2 = xi.compile(f2)
      if not w2 then return nil, e2 end
      return { f = f, w = w, f2 = f2, w2 = w2, t = t }
    end
  ]])
  local fac = fchunk
  local res = type(fac) == "function" and fac(xi) or nil
  if check(type(res) == "table", "H22: upvalue multi-return compiles") then
    local ro, rw = call_counter("H22 uv ret4", res.w, res.f, A(7), "xi")
    if check(ro.ok and rw.ok and rw.res.n == 4,
             "H22 uv ret4: four results") then
      check(rw.res[1] == 7 and rw.res[2] == "uv-mr-str" and
            raw_ident(rw.res[3], res.t) and type(rw.res[4]) == "table" and
            rw.res[4][1] == 7,
            "H22 uv ret4: explicit values/table identity")
    end
    ro, rw = call_counter("H22 uv ret2 nil head", res.w2, res.f2, A(9), "xi")
    if check(ro.ok and rw.ok, "H22 uv ret2: ok") then
      check(rw.res.n == 2 and rw.res[1] == nil and
            raw_ident(rw.res[2], res.t),
            "H22 uv ret2: nil first preserves count 2")
    end
    local d0 = safe_dump(res.f, "H22 uv ret4 dump")
    local ok_ld, loaded = pcall(loadstring_fn, d0 or "")
    if check(ok_ld and type(loaded) == "function",
             "H22 uv ret4 reload") then
      local wl = compile_accept(loaded, "H22 uv ret4 reloaded compile")
      if wl then
        -- Reloaded upvalues are nil; compare reloaded original vs wrapper.
        local rl = run(loaded, A(4))
        local rwl = run(wl, A(4))
        check_results("H22 uv ret4 reloaded nil upvalue differential", rl, rwl)
        if check(rwl.ok and rwl.res.n == 4,
                 "H22 uv ret4 reloaded nil upvalue four results") then
          check(rwl.res[1] == 4 and rwl.res[2] == nil and
                rwl.res[3] == nil and type(rwl.res[4]) == "table" and
                rwl.res[4][1] == 4,
                "H22 uv ret4 reloaded nil upvalue explicit values")
        end
      end
    end
  end
end

-- Nested fixed-call truncation to 1 / nil and zero-result discard.
do
  local w_call1, call1 = M2.w_call1, M2.call1
  local w_call0, call0 = M2.w_call0, M2.call0
  if w_call1 and w_call0 and RET_W.ret2_pair and RET_W.ret4_mix and
     RET_W.ret1_nil and RET_W.ret1_local_table then
    local _, r = nested_check("H22 nested call1 ret4", w_call1, call1,
      A(RET_W.ret4_mix, 9), "xi")
    if check(r.ok and r.res.n == 1, "H22 nested call1 ret4 count 1") then
      check(r.res[1] == 9, "H22 nested call1 ret4 first result 9")
    end
    local _, r2 = nested_check("H22 nested call1 ret1nil", w_call1, call1,
      A(RET_W.ret1_nil, 9), "xi")
    check(r2.ok and r2.res.n == 1 and r2.res[1] == nil,
          "H22 nested call1 ret1nil: one nil result")
    local _, r3 = nested_check("H22 nested call1 ret2headnil", w_call1, call1,
      A(RET_W.ret2_nil_head or M2.w_zero, 9), "xi")
    check(r3.ok and r3.res.n == 1 and r3.res[1] == nil,
          "H22 nested call1 nil-first: one nil result")
    local _, r4 = nested_check("H22 nested call0 ret4", w_call0, call0,
      A(RET_W.ret4_mix, 9), "xi")
    check(r4.ok and r4.res.n == 1 and r4.res[1] == 7,
          "H22 nested call0 ret4: discard returns caller value 7")

    local caller4 = load_expr("m2_call_ret4",
      "function(callee, x) local r = callee(x) local l = {} l[1] = r " ..
      "return r, \"s\", l, nil end")
    local w_caller4 = caller4 and compile_accept(caller4, "m2_call_ret4")
    if check(caller4 ~= nil and w_caller4 ~= nil,
             "H22 nested caller returning 4 compiles") then
      local _, rrc = nested_check("H22 nested caller4 differential", w_caller4,
        caller4, A(RET_W.ret4_mix, 8), "xi")
      if check(rrc.ok and rrc.res.n == 4,
               "H22 nested caller4 result count 4") then
        check(rrc.res[1] == 8 and rrc.res[2] == "s" and
              type(rrc.res[3]) == "table" and rrc.res[3][1] == 8 and
              rrc.res[4] == nil,
              "H22 nested caller4 explicit values/trailing nil")
      end
      local _, rrcz = nested_check("H22 nested caller4 zero-callee", w_caller4,
        caller4, A(M2.w_zero, 8), "xi")
      if check(rrcz.ok and rrcz.res.n == 4,
               "H22 nested caller4 zero-callee count 4") then
        check(rrcz.res[1] == nil and rrcz.res[2] == "s" and
              type(rrcz.res[3]) == "table" and rrcz.res[3][1] == nil and
              rrcz.res[4] == nil,
              "H22 nested caller4 zero-callee nil first")
      end
    end

    local caller2 = load_expr("m2_call_ret2",
      "function(callee, x) local r = callee(x) return r, \"tail\" end")
    local w_caller2 = caller2 and compile_accept(caller2, "m2_call_ret2")
    if caller2 and w_caller2 then
      local _, rrc2 = nested_check("H22 nested caller2 nil-first", w_caller2,
        caller2, A(RET_W.ret1_nil, 5), "xi")
      check(rrc2.ok and rrc2.res.n == 2 and rrc2.res[1] == nil and
            rrc2.res[2] == "tail",
            "H22 nested caller2 preserves nil first + tail count 2")
    end
  end
end

-- Multi-return error semantics (metamethod error before any return).
do
  local hits = 0
  local mt = setmetatable({}, {
    __add = function(a, b) hits = hits + 1; return 55 end
  })
  local fchunk = load_chunk("m2_ret_mt_factory", [[
    return function(xi, mt)
      local up = mt
      local function f(x) return x + up, x, "s", nil end
      local w, err = xi.compile(f)
      if not w then return nil, err end
      return { f = f, w = w }
    end
  ]])
  local fac = fchunk
  local res = type(fac) == "function" and fac(xi, mt) or nil
  if check(type(res) == "table", "H22 multi-return metamethod fixture compiles") then
    hits = 0
    local ro = run(res.f, A(3))
    local ho = hits
    hits = 0
    local rw = run(res.w, A(3))
    local hw = hits
    check_results("H22 ret4 mt differential", ro, rw)
    if check(rw.ok and rw.res.n == 4, "H22 ret4 mt result count 4") then
      check(rw.res[1] == 55 and rw.res[2] == 3 and rw.res[3] == "s" and
            rw.res[4] == nil, "H22 ret4 mt explicit values")
    end
    check(ho == 1 and hw == 1,
          "H22 ret4 mt __add hits 1/1 (" .. fmt(ho) .. "/" .. fmt(hw) .. ")")
    -- Nested caller truncation still preserves exact count 1.
    if M2.w_call1 then
      hits = 0
      ro = run(M2.call1, A(res.w, 3))
      ho = hits
      hits = 0
      local rwn = run(M2.w_call1, A(res.w, 3))
      hw = hits
      check_results("H22 ret4 mt nested differential", ro, rwn)
      check(ro.ok and rwn.ok and ro.res.n == 1 and rwn.res.n == 1 and
            ho == 1 and hw == 1,
            "H22 ret4 mt nested count 1 and hits 1/1")
    end
  end
end

-- Rejection corpus for CALL shapes outside the amended M2 subset:
-- B==0/B>=3 multi-result CALL, C==0/multret-argument CALLM, CALLT/TAILCALL,
-- RETM/varargs. Fixed CALL with C>=2 (2/3/4 fixed args) is accepted and is
-- covered positively in H27, including fixed+multret argument combinations
-- whose actual parser bytecode is BC_CALLM (f(...), f(a,g()), f(a,b,g())).
local h22_reject_base = neg_expected_rejected
stats_reset("H22 rejects start")
do
  req_negative("ret_call_result2",
    "return function(c, x) local a, b = c(x) return a end",
    A(function(x) return x, x + 1 end, 5))
  req_negative("ret_call_result3",
    "return function(c, x) local a, b, d = c(x) return a end",
    A(function(x) return x, x + 1, x + 2 end, 5))
  req_negative("ret_call_result4",
    "return function(c, x) local a, b, d, e = c(x) return a end",
    A(function(x) return x, x + 1, x + 2, x + 3 end, 5))
  req_negative("ret_callm_nested",
    "return function(c, g, x) local r = c(g(x)) return r end",
    A(function(a) return a end, function(x) return x + 1 end, 5))
  req_negative("ret_callm_vararg",
    "return function(c, ...) local r = c(...) return r end",
    A(function(a) return a end, 5))
  req_negative("ret_callm_fixed_plus_nested",
    "return function(c, a, g, x) local r = c(a, g(x)) return r end",
    A(function(a, b) return a + b end, 3, function(x) return x + 1 end, 4))
  req_negative("ret_callm_two_fixed_plus_nested",
    "return function(c, a, b, g, x) local r = c(a, b, g(x)) return r end",
    A(function(a, b, d) return a + b + d end, 3, 4,
      function(x) return x + 1 end, 5))
  req_negative("ret_callm_fixed_plus_vararg",
    "return function(c, a, ...) local r = c(a, ...) return r end",
    A(function(a, b) return a + b end, 3, 4))
  req_negative("ret_callt_return",
    "return function(c, x) return c(x) end",
    A(function(x) return x * 2 end, 5))
  req_negative("ret_callt_named",
    "return function(g, x) return g(x) end",
    A(function(x) return x + 7 end, 5))
  req_negative("ret_retm_call",
    "return function(c, x) return 1, c(x) end",
    A(function(x) return x, x + 1 end, 5))
  req_negative("ret_retm_vararg",
    "return function(x, ...) return x, ... end", A(1, 2, 3))
  req_negative("ret_vararg_only",
    "return function(...) return 1 end", A(5))
  req_negative("ret_vararg_fixed",
    "return function(x, ...) return x end", A(5))
  req_negative("ret_call_b0_table",
    "return function(c, x) local t = {c(x)} return t[1] end",
    A(function(x) return x + 1 end, 5))
  req_negative("ret_call_multiarg_b0_table",
    "return function(c, a, b) local t = {c(a, b)} return t[1] end",
    A(function(a, b) return a + b end, 3, 4))
  req_negative("ret_call_multiarg_result2",
    "return function(c, a, b) local x, y = c(a, b) return x end",
    A(function(a, b) return a + b, a * b end, 3, 4))
  local st = stats_get("H22 rejects end")
  expect_stat(st, "rejected", neg_expected_rejected - h22_reject_base,
              "H22 rejects total")
end

-- ---------------------------------------------------------------------------
-- H23: stats exactness for M2 (accept/entry/mid-run/abort/nested/hot/executed)
-- ---------------------------------------------------------------------------
stats_reset("H23 stats start")

do
  local st = stats_get("H23 start")
  stats_shape(st, "H23 start")
  stats_zero(st, "H23 start")

  -- Compile reuse with a read-only upvalue function.
  local mchunk = load_chunk("m2_stats_uv_maker", [[
    return function(xi)
      local up = 2
      local function fn(x) return x + up end
      local w1, e1 = xi.compile(fn)
      if not w1 then return nil, e1 end
      local w2, e2 = xi.compile(fn)
      if not w2 then return nil, e2 end
      return { fn = fn, w1 = w1, w2 = w2 }
    end
  ]])
  local maker = mchunk
  local mres = type(maker) == "function" and maker(xi) or nil
  if check(type(mres) == "table", "H23 upvalue compile reuse fixture") then
    local s = stats_get("H23 after reuse compile")
    expect_stat(s, "compiled", 2, "H23 reuse compiled")
    expect_stat(s, "reused", 1, "H23 reuse reused")
    expect_stat(s, "rejected", 0, "H23 reuse rejected")
    check(mres.w1 ~= mres.w2, "H23 reuse returns distinct wrappers")
    local ro1, rw1, b1, a1 = call_counter("H23 reuse w1", mres.w1, mres.fn,
      A(3), "xi")
    local ro2, rw2, b2, a2 = call_counter("H23 reuse w2", mres.w2, mres.fn,
      A(4), "xi")
    check(rw1.ok and rw1.res[1] == 5 and rw2.ok and rw2.res[1] == 6,
          "H23 reuse wrappers results 5/6")
    check(a1.compiled == 2 and a2.compiled == 2,
          "H23 reuse calls do not compile")
  end

  -- Successful RET0/RET1/RET2/RET4 each count executed +1.
  if RET_W.ret0_bare and RET_F.ret0_bare then
    call_counter("H23 ret0 executed", RET_W.ret0_bare, RET_F.ret0_bare,
      A(), "xi")
  end
  if RET_W.ret1_val and RET_F.ret1_val then
    call_counter("H23 ret1 executed", RET_W.ret1_val, RET_F.ret1_val,
      A(9), "xi")
  end
  if RET_W.ret2_pair and RET_F.ret2_pair then
    call_counter("H23 ret2 executed", RET_W.ret2_pair, RET_F.ret2_pair,
      A(9), "xi")
  end
  if RET_W.ret4_mix and RET_F.ret4_mix then
    call_counter("H23 ret4 executed", RET_W.ret4_mix, RET_F.ret4_mix,
      A(9), "xi")
  end

  local w_call1, call1 = M2.w_call1, M2.call1
  local w_add1 = M2.w_add1
  if w_call1 and w_add1 then
    -- Nested strict accept stats (sample after oracle because original
    -- call1 invokes the already-wrapped callee top-level).
    local ro = run(call1, A(w_add1, 4))
    local before = stats_get("H23 nested accept before")
    local rw = run(w_call1, A(w_add1, 4))
    local after = stats_get("H23 nested accept after")
    check_results("H23 nested accept result", ro, rw)
    check(rw.ok and rw.res[1] == 5, "H23 nested accept result 5")
    expect_stat(after, "compiled", before.compiled, "H23 nested accept compiled")
    expect_stat(after, "rejected", before.rejected, "H23 nested accept rejected")
    expect_stat(after, "fallbacks", before.fallbacks, "H23 nested accept fallbacks")
    expect_stat(after, "executed", before.executed + NESTED_EXEC_DELTA,
                "H23 nested accept executed")
    check_extra_same(before, after, "H23 nested accept extra")
    if INSNS_DYNAMIC then
      check(after.xi_insns > before.xi_insns,
            "H23 nested accept xi_insns increases")
    else
      expect_stat(after, "xi_insns", before.xi_insns,
                  "H23 nested accept static xi_insns")
    end

    -- Nested xi_insns is dynamic: a looping callee adds instructions.
    local loopfn = load_expr("m2_loop_callee",
      "function(n) local i = 0 while i < n do i = i + 1 end return i end")
    local w_loop = loopfn and compile_accept(loopfn, "m2_loop_callee")
    if check(loopfn ~= nil and w_loop ~= nil,
             "H23 loop callee compiles") then
      local deltas = {}
      for _, n in ipairs({ 1, 10 }) do
        local ro_l = run(call1, A(w_loop, n))
        local b = stats_get("H23 nested loop n=" .. n .. " before")
        local rw_l = run(w_call1, A(w_loop, n))
        local a = stats_get("H23 nested loop n=" .. n .. " after")
        check_results("H23 nested loop n=" .. n .. " differential", ro_l, rw_l)
        check(rw_l.ok and rw_l.res[1] == n,
              "H23 nested loop n=" .. n .. " result")
        expect_stat(a, "fallbacks", b.fallbacks,
                    "H23 nested loop n=" .. n .. " fallbacks")
        expect_stat(a, "executed", b.executed + NESTED_EXEC_DELTA,
                    "H23 nested loop n=" .. n .. " executed")
        local d = a.xi_insns - b.xi_insns
        deltas[n] = d
        if INSNS_DYNAMIC then
          check(d > 0, "H23 nested loop n=" .. n .. " xi_insns increases")
        else
          expect_stat(a, "xi_insns", b.xi_insns,
                      "H23 nested loop n=" .. n .. " static xi_insns")
        end
      end
      if INSNS_DYNAMIC then
        check(deltas[10] > deltas[1],
              "H23 nested dynamic xi_insns reflects loop insns (" ..
              fmt(deltas[1]) .. " -> " .. fmt(deltas[10]) .. ")")
      end
    end

    -- Outer entry fallback: 0 xi_insns/executed delta, only fallbacks+1.
    local ef = load_expr("m2_entry_outer",
      "function(callee, x) local r = callee(x) return r + x end")
    local w_ef = ef and compile_accept(ef, "m2_entry_outer")
    local plain_id = function(x) return x end
    if check(ef ~= nil and w_ef ~= nil, "H23 entry outer compiles") then
      local _, rr = nested_check("H23 outer entry fallback string",
        w_ef, ef, A(plain_id, "5"), "entry")
      check_results("H23 outer entry fallback string explicit",
        run(ef, A(plain_id, "5")), rr)
      local rro, rrerr = nested_check("H23 outer entry fallback error",
        w_ef, ef, A(plain_id, {}), "entry")
      check(not rro.ok and not rrerr.ok,
            "H23 outer entry fallback error exact")
      local rrm = nested_check("H23 outer entry fallback missing",
        w_ef, ef, A(plain_id), "entry")
      check(not rrm.ok, "H23 outer entry missing arg fallback exact")
    end

    -- Outer mid-run own guard fallback after local table mutation.
    local mf = load_expr("m2_mid_outer",
      "function(t) local u = {} u[1] = 1 local y = t[1] return y + 1 end")
    local w_mf = mf and compile_accept(mf, "m2_mid_outer")
    if check(mf ~= nil and w_mf ~= nil, "H23 mid outer compiles") then
      local rro, rrm = nested_check("H23 outer mid-run fallback",
        w_mf, mf, A({ "7" }), "runtime")
      check_results("H23 outer mid-run explicit", run(mf, A({ "7" })), rrm)
      check(rrm.ok, "H23 outer mid-run result ok")
    end

    -- Outer mid-run fallback after a nested callee returned successfully:
    -- the outer wrapper aborts; the fallback original caller re-invokes the
    -- callee wrapper top-level (successful, executed +1).
    local midn = load_expr("m2_mid_after_nested",
      "function(callee, x) local r = callee(x) return r + x end")
    local w_midn = midn and compile_accept(midn, "m2_mid_after_nested")
    local s5fn = load_expr("m2_cal_str5", "function(x) return \"5\" end")
    local w_s5 = s5fn and compile_accept(s5fn, "m2_cal_str5")
    if check(midn ~= nil and w_midn ~= nil and s5fn ~= nil and w_s5 ~= nil,
             "H23 mid-after-nested fixtures compile") then
      local ro_m = run(midn, A(w_s5, 2))
      local b = stats_get("H23 mid-after-nested before")
      local rw_m = run(w_midn, A(w_s5, 2))
      local a = stats_get("H23 mid-after-nested after")
      check_results("H23 mid-after-nested differential", ro_m, rw_m)
      check(rw_m.ok and rw_m.res.n == 1,
            "H23 mid-after-nested returns one result")
      expect_stat(a, "fallbacks", b.fallbacks + 1,
                  "H23 mid-after-nested fallbacks")
      expect_stat(a, "executed", b.executed + NESTED_EXEC_DELTA,
                  "H23 mid-after-nested executed")
      for _, k in ipairs(EXTRA_STAT_FIELDS) do
        if b[k] ~= nil and a[k] ~= nil then
          expect_stat(a, k, b[k] + 1, "H23 mid-after-nested " .. k)
        end
      end
      if INSNS_DYNAMIC then
        check(a.xi_insns > b.xi_insns,
              "H23 mid-after-nested dynamic xi_insns increases")
      end
    end

    -- Nested abort counters: outer and callee wrapper mid-run fallbacks.
    local hits = 0
    local mt = setmetatable({}, {
      __add = function(a, b) hits = hits + 1; return 55 end
    })
    local achunk = load_chunk("m2_stats_abort_factory", [[
      return function(xi, mt)
        local up = mt
        local function c(x) return x + up end
        local w, err = xi.compile(c)
        if not w then return nil, err end
        return { c = c, w = w }
      end
    ]])
    local afac = achunk
    local ares = type(afac) == "function" and afac(xi, mt) or nil
    if check(type(ares) == "table", "H23 abort stats fixture compiles") then
      hits = 0
      local ro_a = run(call1, A(ares.w, 5))
      local b = stats_get("H23 abort stats before")
      local rw_a = run(w_call1, A(ares.w, 5))
      local a = stats_get("H23 abort stats after")
      check_results("H23 abort stats differential", ro_a, rw_a)
      check(rw_a.ok and rw_a.res[1] == 55 and hits == 2,
            "H23 abort stats result/hits")
      expect_stat(a, "fallbacks", b.fallbacks + 2,
                  "H23 abort stats fallbacks")
      expect_stat(a, "executed", b.executed, "H23 abort stats executed")
      for _, k in ipairs(EXTRA_STAT_FIELDS) do
        if b[k] ~= nil and a[k] ~= nil then
          expect_stat(a, k, b[k] + 2, "H23 abort stats " .. k)
        end
      end
      if INSNS_DYNAMIC then
        check(a.xi_insns > b.xi_insns, "H23 abort stats dynamic xi_insns")
      else
        expect_stat(a, "xi_insns", b.xi_insns, "H23 abort stats static insns")
      end
    end

    -- Hot nested loop: 300 strict nested accepts.
    local function hot_nested(n, outer, inner)
      local s = 0
      for i = 1, n do s = s + outer(inner, i) end
      return s
    end
    local function hot_mixed(n, outer, wi, pi)
      local s = 0
      for i = 1, n do
        if i % 2 == 0 then s = s + outer(wi, i)
        else s = s + outer(pi, i) end
      end
      return s
    end
    local N = 300
    local ro_h = hot_nested(N, call1, w_add1)
    local b = stats_get("H23 hot nested before")
    local rw_h = hot_nested(N, w_call1, w_add1)
    local a = stats_get("H23 hot nested after")
    check(value_eq(ro_h, rw_h), "H23 hot nested result equals oracle")
    check(value_eq(rw_h, N * (N + 3) / 2),
          "H23 hot nested explicit sum (" .. fmt(rw_h) .. ")")
    expect_stat(a, "executed", b.executed + N * NESTED_EXEC_DELTA,
                "H23 hot nested executed")
    expect_stat(a, "fallbacks", b.fallbacks, "H23 hot nested fallbacks")
    expect_stat(a, "compiled", b.compiled, "H23 hot nested compiled")
    expect_stat(a, "rejected", b.rejected, "H23 hot nested rejected")
    check_extra_same(b, a, "H23 hot nested extra")
    if INSNS_DYNAMIC then
      check(a.xi_insns > b.xi_insns, "H23 hot nested dynamic xi_insns")
    else
      expect_stat(a, "xi_insns", b.xi_insns, "H23 hot nested static insns")
    end

    local NM = 200
    local plain2 = function(x) return x * 2 end
    local function mixed_expected(n)
      local s = 0
      for i = 1, n do
        if i % 2 == 0 then s = s + (i + 1) else s = s + (i * 2) end
      end
      return s
    end
    local ro_mix = hot_mixed(NM, call1, w_add1, plain2)
    local bm = stats_get("H23 hot mixed before")
    local rw_mix = hot_mixed(NM, w_call1, w_add1, plain2)
    local am = stats_get("H23 hot mixed after")
    check(value_eq(ro_mix, rw_mix), "H23 hot mixed oracle equality")
    check(value_eq(rw_mix, mixed_expected(NM)),
          "H23 hot mixed explicit sum (" .. fmt(rw_mix) .. ")")
    expect_stat(am, "fallbacks", bm.fallbacks + NM / 2,
                "H23 hot mixed fallbacks")
    expect_stat(am, "executed", bm.executed + (NM / 2) * NESTED_EXEC_DELTA,
                "H23 hot mixed executed")
    for _, k in ipairs(EXTRA_STAT_FIELDS) do
      if bm[k] ~= nil and am[k] ~= nil then
        expect_stat(am, k, bm[k] + NM / 2, "H23 hot mixed " .. k)
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- H24: API/reuse/dump/reload/verifier selftest integrity for M2 shapes
-- ---------------------------------------------------------------------------
stats_reset("H24 api/dump start")
do
  local st = stats_get("H24 start")
  stats_shape(st, "H24 start")
  stats_zero(st, "H24 start")

  for i = 1, 3 do
    local ok, res = pcall(xi._verify_selftest)
    check(ok and res == true,
          "H24 selftest call #" .. i .. " returns true (" .. fmt(res) .. ")")
  end

  -- Non-function/API rejects count rejected and do not throw.
  local bad = A(nil, false, true, 0, "fn", {}, math.floor)
  local s0 = stats_get("H24 nonfunction before")
  for i = 1, bad.n do
    local ok, w, err = pcall(xi.compile, bad[i])
    check(ok, "H24 nonfunction compile #" .. i .. " no throw")
    if ok then
      check(w == nil and type(err) == "string" and #err > 0,
            "H24 nonfunction compile #" .. i .. " nil,nonempty err")
    end
  end
  local ok0, w0, e0 = pcall(xi.compile)
  check(ok0 and w0 == nil and type(e0) == "string" and #e0 > 0,
        "H24 missing arg compile reject")
  local s1 = stats_get("H24 nonfunction after")
  expect_stat(s1, "rejected", s0.rejected + bad.n + 1, "H24 nonfunction rejected")
  expect_stat(s1, "compiled", s0.compiled, "H24 nonfunction compiled")
  expect_stat(s1, "executed", s0.executed, "H24 nonfunction executed")
  expect_stat(s1, "reused", s0.reused, "H24 nonfunction reused")

  -- Compile reuse + wrapper identity + dump invariance for a fresh call
  -- function prototype (M2.call1 proto already has an attached sidecar).
  local call1 = load_expr("m2_h24_call_reuse",
    "function(callee, x) local r = callee(x) return r end")
  if call1 then
    local d0 = safe_dump(call1, "H24 call1 dump original")
    local r0 = stats_get("H24 call reuse before")
    local w1 = compile_accept(call1, "H24 call1 compile1")
    local w2 = compile_accept(call1, "H24 call1 compile2")
    local r1 = stats_get("H24 call reuse after")
    if check(w1 and w2, "H24 call reuse wrappers compiled") then
      expect_stat(r1, "compiled", r0.compiled + 2, "H24 call reuse compiled")
      expect_stat(r1, "reused", r0.reused + 1, "H24 call reuse reused")
      expect_stat(r1, "rejected", r0.rejected, "H24 call reuse rejected")
      check(w1 ~= w2, "H24 call reuse distinct wrappers")
      local d1 = safe_dump(call1, "H24 call1 dump after compile")
      check(d0 and d1 and d0 == d1, "H24 call1 dump unchanged compile")
      if M2.w_add1 then
        local rw = run(w1, A(M2.w_add1, 4))
        check(rw.ok and rw.res[1] == 5, "H24 reused wrapper call works")
      end
      local ok_ld, loaded = pcall(loadstring_fn, d0 or "")
      if check(ok_ld and type(loaded) == "function",
               "H24 call1 reload dump") then
        local d2 = safe_dump(loaded, "H24 call1 reload dump bytes")
        check(d2 and d2 == d0, "H24 call1 reloaded dump identical")
        local wl = compile_accept(loaded, "H24 call1 reloaded compile")
        if wl then
          local d3 = safe_dump(loaded, "H24 call1 reloaded after compile")
          check(d3 and d3 == d0,
                "H24 call1 reloaded dump unchanged after compile")
          if M2.w_add1 then
            local ro_l = run(loaded, A(M2.w_add1, 4))
            local rw_l = run(wl, A(M2.w_add1, 4))
            check_results("H24 reloaded call wrapper differential", ro_l, rw_l)
            check(rw_l.ok and rw_l.res[1] == 5,
                  "H24 reloaded call wrapper result 5")
          end
        end
      end
    end
  end

  -- Dump/reload/compile invariance for multiple fixed returns.
  if RET_F.ret4_mix and RET_W.ret4_mix then
    local d0 = safe_dump(RET_F.ret4_mix, "H24 ret4 dump")
    local ok_ld, loaded = pcall(loadstring_fn, d0 or "")
    if check(ok_ld and type(loaded) == "function", "H24 ret4 reload") then
      local wl = compile_accept(loaded, "H24 ret4 reloaded compile")
      if wl then
        check(safe_dump(loaded, "H24 ret4 reloaded dump") == d0,
              "H24 ret4 reloaded dump byte-identical")
        local ro = run(loaded, A(3))
        local rw = run(wl, A(3))
        check_results("H24 ret4 reloaded wrapper differential", ro, rw)
        check(rw.ok and rw.res.n == 4, "H24 ret4 reloaded count 4")
      end
    end
  end

  -- Final baseline reset/zero shape before GC/hook sections.
  stats_reset("H24 reset end")
  local z = stats_get("H24 reset end")
  stats_shape(z, "H24 reset end")
  stats_zero(z, "H24 reset end")
end

-- ---------------------------------------------------------------------------
-- H25: GC/rooting/weak/large locals/nested stack reallocation/depth fallback
-- ---------------------------------------------------------------------------
stats_reset("H25 gc start")
collectgarbage("collect")
do
  local pause_ok = pcall(collectgarbage, "setpause", 50)
  local step_ok = pcall(collectgarbage, "setstepmul", 100)

  -- Upvalue table/string lifetime: wrapper holds original closure with its
  -- upvalue; weak key survives while wrapper alive, clears when wrapper drops.
  local ufchunk = load_chunk("m2_gc_uv_factory", [[
    return function(xi)
      local wk = setmetatable({}, { __mode = "k" })
      local t = { tag = "uv-alive", 1, 2 }
      wk[t] = true
      local s = "uv-string-const"
      local function get() return t, s end
      local w, err = xi.compile(get)
      if not w then return nil, err end
      return { w = w, wk = wk }
    end
  ]])
  local ufac = ufchunk
  local ures = type(ufac) == "function" and ufac(xi) or nil
  if check(type(ures) == "table", "H25 upvalue GC fixture compiles") then
    local wk = ures.wk
    local w = ures.w
    collectgarbage("collect")
    collectgarbage("collect")
    local r = run(w, A())
    if check(r.ok and r.res.n == 2 and type(r.res[1]) == "table",
             "H25 upvalue table alive through wrapper after GC") then
      local t = r.res[1]
      check(t.tag == "uv-alive" and t[1] == 1 and t[2] == 2,
            "H25 upvalue table fields intact after GC")
      check(r.res[2] == "uv-string-const",
            "H25 upvalue string intact after GC")
      check(wk[t] ~= nil, "H25 upvalue weak key remains while wrapper alive")
      t = nil
      r = nil
      collectgarbage("collect")
      collectgarbage("collect")
      local rem = 0
      for _ in pairs(wk) do rem = rem + 1 end
      check(rem == 1, "H25 weak key still present after call result dropped")
      w = nil
      ures.w = nil
      collectgarbage("collect")
      collectgarbage("collect")
      rem = 0
      for _ in pairs(wk) do rem = rem + 1 end
      check(rem == 0,
            "H25 weak upvalue key cleared after wrapper dropped (" ..
            fmt(rem) .. ")")
    end
  end

  -- Nested-call GC stress: local tables allocated in callee and caller, stored
  -- through nested calls and checked after GC.
  local allocfn = load_expr("m2_gc_alloc_callee",
    "function(x) local t = {} t[1] = x t.s = \"cal\" " ..
    "local u = {} u[1] = t return u end")
  local w_alloc = allocfn and compile_accept(allocfn, "m2_gc_alloc_callee")
  local callergc = load_expr("m2_gc_alloc_caller",
    "function(callee, x) local k = {} local r = callee(x) " ..
    "k[1] = r k.str = \"caller\" local t = {} t[1] = x return k, t end")
  local w_callgc = callergc and compile_accept(callergc, "m2_gc_alloc_caller")
  if check(allocfn and w_alloc and callergc and w_callgc,
           "H25 nested GC fixtures compile") then
    local kept = {}
    local N = 600
    local bad = 0
    for i = 1, N do
      local rw = run(w_callgc, A(w_alloc, i))
      if not (rw.ok and rw.res.n == 2 and type(rw.res[1]) == "table" and
              type(rw.res[2]) == "table") then
        bad = bad + 1
      else
        local k, t = rw.res[1], rw.res[2]
        local r = k[1]
        if not (type(r) == "table" and type(r[1]) == "table" and
                r[1][1] == i and r[1].s == "cal" and
                k.str == "caller" and t[1] == i) then
          bad = bad + 1
        end
        if i % 95 == 0 then kept[#kept + 1] = { k = k, i = i } end
      end
      if i % 37 == 0 then
        local ro = run(callergc, A(w_alloc, i))
        check_results("H25 nested GC differential #" .. i, ro, rw)
      end
      if i % 11 == 0 then collectgarbage("step") end
      if i % 75 == 0 then collectgarbage("collect") end
    end
    collectgarbage("collect")
    check(bad == 0, "H25 nested GC stress result fields bad=" .. fmt(bad))
    for _, e in ipairs(kept) do
      local r = e.k[1]
      check(type(r) == "table" and type(r[1]) == "table" and
            r[1][1] == e.i and r[1].s == "cal" and
            e.k.str == "caller",
            "H25 nested GC kept result #" .. e.i .. " intact after GC")
    end
    kept = nil
    collectgarbage("collect")
  end

  -- Nested abort under GC stress: one original callee side effect per call.
  do
    local hits = 0
    local mt = setmetatable({}, {
      __add = function(a, b) hits = hits + 1; return 55 end
    })
    local afchunk = load_chunk("m2_gc_abort_factory", [[
      return function(xi, mt)
        local up = mt
        local function c(x) return x + up end
        local w, err = xi.compile(c)
        if not w then return nil, err end
        return { c = c, w = w }
      end
    ]])
    local afac = afchunk
    local ares = type(afac) == "function" and afac(xi, mt) or nil
    if check(type(ares) == "table" and M2.w_call1,
             "H25 abort GC fixture compiles") then
      local bad = 0
      for i = 1, 150 do
        local r = run(M2.w_call1, A(ares.w, 5))
        if not (r.ok and r.res.n == 1 and r.res[1] == 55) then
          bad = bad + 1
        end
        if i % 13 == 0 then collectgarbage("step") end
        if i % 50 == 0 then collectgarbage("collect") end
      end
      collectgarbage("collect")
      check(bad == 0, "H25 abort GC stress bad=" .. fmt(bad))
      check(hits == 150,
            "H25 abort GC stress side-effect count 150 got " .. fmt(hits))
    end
  end

  -- Multi-return local tables GC rooted + weak clear after strong drops.
  if RET_W.ret4_mix and RET_F.ret4_mix then
    local wret = RET_W.ret4_mix
    local weak = setmetatable({}, { __mode = "k" })
    local strong = {}
    local function phase()
      for i = 1, 400 do
        local r = run(wret, A(i))
        if check(r.ok and r.res.n == 4 and type(r.res[3]) == "table" and
                 r.res[3][1] == i,
                 "H25 ret4 GC result #" .. i) then
          local t = r.res[3]
          if i % 50 == 0 then
            weak[t] = i
            strong[#strong + 1] = { t = t, i = i }
          end
        end
        if i % 31 == 0 then collectgarbage("step") end
        if i % 90 == 0 then collectgarbage("collect") end
      end
      collectgarbage("collect")
      for _, e in ipairs(strong) do
        check(e.t[1] == e.i and weak[e.t] == e.i,
              "H25 ret4 GC strong table #" .. e.i .. " intact")
      end
      return weak
    end
    weak = phase()
    strong = nil
    collectgarbage("collect")
    collectgarbage("collect")
    local rem = 0
    for _ in pairs(weak) do rem = rem + 1 end
    check(rem == 0,
          "H25 ret4 GC weak local table results cleared (" .. fmt(rem) .. ")")
  end

  -- Large local counts in caller and callee exercised under aggressive GC:
  -- nested call stack frames/vals reallocation and rooting.
  do
    local function gen_locals(n)
      local p = {}
      for i = 1, n do
        p[#p + 1] = "local t" .. i .. " = {} t" .. i .. "[1] = x "
      end
      return table.concat(p)
    end
    local NL = 80
    local cal_src = "function(x) " .. gen_locals(NL) ..
      "local r = {} r[1] = t" .. NL .. "[1] r.s = \"deep\" return r end"
    local caller_src = "function(callee, x) " .. gen_locals(NL) ..
      "local r = callee(x) local out = {} out[1] = r out[2] = t" ..
      (NL / 2) .. "[1] return out, t" .. NL .. " end"
    local cfn = load_expr("m2_large_callee", cal_src)
    local wc = cfn and compile_accept(cfn, "m2_large_callee")
    local kfn = load_expr("m2_large_caller", caller_src)
    local wk = kfn and compile_accept(kfn, "m2_large_caller")
    if check(cfn and wc and kfn and wk,
             "H25 large nested locals fixtures compile") then
      local ro = run(kfn, A(wc, 7))
      local rw = run(wk, A(wc, 7))
      check_results("H25 large nested locals differential", ro, rw)
      if check(rw.ok and rw.res.n == 2 and type(rw.res[1]) == "table" and
               type(rw.res[2]) == "table",
               "H25 large nested locals shape") then
        local out, t80 = rw.res[1], rw.res[2]
        check(type(out[1]) == "table" and out[1][1] == 7 and
              out[1].s == "deep" and out[2] == 7 and t80[1] == 7,
              "H25 large nested locals explicit values")
      end
      local s0 = stats_get("H25 large locals before")
      local bad = 0
      for i = 1, 30 do
        local r = run(wk, A(wc, i))
        if not (r.ok and r.res.n == 2 and type(r.res[1]) == "table" and
                r.res[1][1] and r.res[1][1].s == "deep" and
                r.res[1][1][1] == i and r.res[1][2] == i and
                r.res[2][1] == i) then
          bad = bad + 1
        end
        if i % 5 == 0 then collectgarbage("collect") end
      end
      collectgarbage("collect")
      local s1 = stats_get("H25 large locals after")
      check(bad == 0, "H25 large locals GC stress bad=" .. fmt(bad))
      expect_stat(s1, "fallbacks", s0.fallbacks, "H25 large locals fallbacks")
      expect_stat(s1, "executed", s0.executed + 30 * NESTED_EXEC_DELTA,
                  "H25 large locals executed")
      if INSNS_DYNAMIC then
        check(s1.xi_insns > s0.xi_insns, "H25 large locals dynamic xi_insns")
      end
    end
  end

  if pause_ok then pcall(collectgarbage, "setpause", 200) end
  if step_ok then pcall(collectgarbage, "setstepmul", 200) end
end
collectgarbage("collect")

-- ---------------------------------------------------------------------------
-- H26: hook honesty (zero original bytecode on accepted nested path), fallback
-- line-sequence equality, stats consistency and determinism
-- ---------------------------------------------------------------------------
stats_reset("H26 hook start")
local function source_of(fn)
  if debug and type(debug.getinfo) == "function" then
    local info = debug.getinfo(fn, "S")
    return info and info.source or "?"
  end
  return "?"
end

local function line_trace(sources, fn, args)
  local seq = {}
  local function hook()
    for lvl = 1, 10 do
      local info = debug.getinfo(lvl, "Sl")
      if not info then break end
      local name = info.source and sources[info.source]
      if name then
        seq[#seq + 1] = name .. ":" .. tostring(info.currentline or -1)
        break
      end
    end
  end
  local jit_ok, jitmod = pcall(require, "jit")
  local was_on = false
  if jit_ok and type(jitmod) == "table" and
     type(jitmod.status) == "function" then
    was_on = jitmod.status() and true or false
    if was_on and type(jitmod.off) == "function" then jitmod.off() end
  end
  local ok_hook, hook_err = pcall(debug.sethook, hook, "l")
  local r
  if ok_hook then
    r = run(fn, args)
    pcall(debug.sethook)
  else
    r = { ok = false, err = "sethook failed: " .. tostring(hook_err) }
  end
  if was_on and jitmod and type(jitmod.on) == "function" then
    jitmod.on()
  end
  return seq, r
end

local function seq_equal(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

local function seq_has_prefix(seq, prefix)
  for i = 1, #seq do
    if seq[i]:sub(1, #prefix + 1) == prefix .. ":" then return true end
  end
  return false
end

do
  if M2.call1 and M2.w_call1 and M2.c_add1 and M2.w_add1 then
    local caller_src = source_of(M2.call1)
    local callee_src = source_of(M2.c_add1)
    if caller_src ~= "?" and callee_src ~= "?" then
      local smap = { [caller_src] = "caller", [callee_src] = "callee" }
      local before = stats_get("H26 nested accept hook before")
      local seq, r = line_trace(smap, M2.w_call1, A(M2.w_add1, 4))
      local after = stats_get("H26 nested accept hook after")
      check(#seq == 0,
            "H26 accepted nested strict call: zero caller/callee line events (" ..
            #seq .. ")")
      check(r.ok and r.res.n == 1 and r.res[1] == 5,
            "H26 accepted nested hook result 5")
      expect_stat(after, "fallbacks", before.fallbacks,
                  "H26 accepted nested hook fallbacks")
      expect_stat(after, "executed", before.executed + NESTED_EXEC_DELTA,
                  "H26 accepted nested hook executed")
      if INSNS_DYNAMIC then
        check(after.xi_insns > before.xi_insns,
              "H26 accepted nested hook dynamic xi_insns")
      else
        expect_stat(after, "xi_insns", before.xi_insns,
                    "H26 accepted nested hook static xi_insns")
      end

      local seq_o, ro = line_trace(smap, M2.call1, A(M2.c_add1, 4))
      check(#seq_o > 0, "H26 direct original nested caller emits line events")
      check(seq_has_prefix(seq_o, "caller") and
            seq_has_prefix(seq_o, "callee"),
            "H26 direct original emits both caller and callee lines")
      check_results("H26 nested hook oracle result", ro, r)

      local seq_c, rc = line_trace(smap, M2.c_add1, A(4))
      check(#seq_c > 0 and seq_has_prefix(seq_c, "callee"),
            "H26 direct original callee emits callee line events")
      check(rc.ok and rc.res[1] == 5, "H26 direct original callee result 5")

      -- Nested chain accepted path also executes zero original bytecode.
      if M2.call_chain and M2.w_call_chain and M2.c_inc2 and M2.w_inc2 and
         M2.c_dbl and M2.w_dbl then
        local smap2 = {
          [source_of(M2.call_chain)] = "caller",
          [source_of(M2.c_inc2)] = "inc2",
          [source_of(M2.c_dbl)] = "dbl"
        }
        local s2, r2 = line_trace(smap2, M2.w_call_chain,
          A(M2.w_inc2, M2.w_dbl, 3))
        check(#s2 == 0, "H26 accepted chain: zero original line events (" ..
              #s2 .. ")")
        check(r2.ok and r2.res[1] == 10,
              "H26 accepted chain result 10")
      end

      -- Plain non-wrapper callee (distinct source so hook tracing is clean):
      -- fallback line sequence equals original.
      local plain = load_expr("h26_plain", "function(x) return x * 2 end")
      smap[source_of(plain)] = "plain"
      local seq_wo, rw_f = line_trace(smap, M2.w_call1, A(plain, 6))
      local seq_oo, ro_f = line_trace(smap, M2.call1, A(plain, 6))
      check_results("H26 plain-target hook result", ro_f, rw_f)
      check(seq_equal(seq_oo, seq_wo),
            "H26 plain-target fallback line sequence equals original (" ..
            #seq_oo .. " vs " .. #seq_wo .. ")")
      check(#seq_oo > 0 and seq_has_prefix(seq_oo, "caller"),
            "H26 plain-target original emits caller lines")
      local bf = stats_get("H26 plain hook fallback before")
      local sfall, rfall = line_trace(smap, M2.w_call1, A(plain, 6))
      local af = stats_get("H26 plain hook fallback after")
      check_results("H26 plain hook fallback result", ro_f, rfall)
      check(seq_equal(seq_oo, sfall), "H26 plain hook fallback seq exact")
      expect_stat(af, "fallbacks", bf.fallbacks + 1,
                  "H26 plain hook fallback fallbacks")
      expect_stat(af, "executed", bf.executed,
                  "H26 plain hook fallback executed")
      for _, k in ipairs(EXTRA_STAT_FIELDS) do
        if bf[k] ~= nil and af[k] ~= nil then
          expect_stat(af, k, bf[k] + 1, "H26 plain hook fallback " .. k)
        end
      end
    end
  end
end

-- Upvalue accepted/fallback hook sequences.
do
  local fchunk = load_chunk("m2_h26_uv_factory", [[
    return function(xi)
      local uv = 5
      local function add(x) return x + uv end
      local function set(v) uv = v end
      local w, err = xi.compile(add)
      if not w then return nil, err end
      return { add = add, w = w, set = set }
    end
  ]])
  local fac = fchunk
  local res = type(fac) == "function" and fac(xi) or nil
  if check(type(res) == "table", "H26 upvalue hook fixture compiles") then
    local asrc = source_of(res.add)
    local smap = { [asrc] = "uvadd" }
    local seq_a, ra = line_trace(smap, res.w, A(3))
    check(#seq_a == 0, "H26 upvalue accepted: zero original line events (" ..
          #seq_a .. ")")
    check(ra.ok and ra.res[1] == 8, "H26 upvalue accepted result 8")
    local seq_o, ro = line_trace(smap, res.add, A(3))
    check(#seq_o > 0 and seq_has_prefix(seq_o, "uvadd"),
          "H26 upvalue direct original emits line events")
    check_results("H26 upvalue accepted differential", ro, ra)

    -- Entry fallback: line sequence exact.
    local seq_wf, rwf = line_trace(smap, res.w, A("5"))
    local seq_of, rof = line_trace(smap, res.add, A("5"))
    check_results("H26 upvalue entry fallback differential", rof, rwf)
    check(seq_equal(seq_of, seq_wf),
          "H26 upvalue entry fallback line seq exact (" .. #seq_of .."/" ..
          #seq_wf .. ")")
    check(#seq_wf > 0, "H26 upvalue entry fallback emits lines")
    -- Runtime fallback from non-number upvalue after GETUPVAL: line sequence
    -- exact and stats mid-run counters exact.
    res.set("5")
    local b = stats_get("H26 upvalue runtime hook before")
    local seq_wr, rwr = line_trace(smap, res.w, A(4))
    local a = stats_get("H26 upvalue runtime hook after")
    local seq_or, ror = line_trace(smap, res.add, A(4))
    check_results("H26 upvalue runtime fallback differential", ror, rwr)
    check(seq_equal(seq_or, seq_wr),
          "H26 upvalue runtime fallback line seq exact (" .. #seq_or .."/" ..
          #seq_wr .. ")")
    expect_stat(a, "fallbacks", b.fallbacks + 1,
                "H26 upvalue runtime hook fallbacks")
    expect_stat(a, "executed", b.executed,
                "H26 upvalue runtime hook executed")
    for _, k in ipairs(EXTRA_STAT_FIELDS) do
      if b[k] ~= nil and a[k] ~= nil then
        expect_stat(a, k, b[k] + 1, "H26 upvalue runtime hook " .. k)
      end
    end
    if INSNS_DYNAMIC then
      check(a.xi_insns > b.xi_insns,
            "H26 upvalue runtime hook dynamic xi_insns increases")
    else
      expect_stat(a, "xi_insns", b.xi_insns,
                  "H26 upvalue runtime hook static xi_insns")
    end
    res.set(5)
  end
end

-- Nested strict guard abort hook sequence: no original callee bytecode runs
-- before the outer caller is restarted; combined sequence exactly matches
-- direct original caller + wrapper callee fallback.
do
  local hits = 0
  local mt = setmetatable({}, {
    __add = function(a, b) hits = hits + 1; return 55 end
  })
  local fchunk = load_chunk("m2_h26_abort_uv_factory", [[
    return function(xi, mt)
      local up = mt
      local function c(x) return x + up end
      local w, err = xi.compile(c)
      if not w then return nil, err end
      return { c = c, w = w }
    end
  ]])
  local fac = fchunk
  local res = type(fac) == "function" and fac(xi, mt) or nil
  local caller_fn = load_expr("h26_abort_caller",
    "function(callee, x)\n  local r = callee(x)\n  return r\nend")
  local w_caller = caller_fn and compile_accept(caller_fn, "h26_abort_caller")
  if check(type(res) == "table" and caller_fn and w_caller,
           "H26 abort hook fixture compiles") then
    local smap = {
      [source_of(caller_fn)] = "caller",
      [source_of(res.c)] = "callee"
    }
    hits = 0
    local seq_o, ro = line_trace(smap, caller_fn, A(res.w, 5))
    local ho = hits
    hits = 0
    local b = stats_get("H26 abort hook before")
    local seq_w, rw = line_trace(smap, w_caller, A(res.w, 5))
    local hw = hits
    local a = stats_get("H26 abort hook after")
    check_results("H26 abort hook differential", ro, rw)
    check(seq_equal(seq_o, seq_w),
          "H26 abort hook line sequence equals original (" .. #seq_o .."/" ..
          #seq_w .. ")")
    check(seq_has_prefix(seq_o, "caller") and
          seq_has_prefix(seq_o, "callee"),
          "H26 abort hook original sequence has caller+callee lines [" ..
          table.concat(seq_o, ", ") .. "]")
    check(ho == 1 and hw == 1,
          "H26 abort hook __add hits 1/1 (" .. fmt(ho) .. "/" .. fmt(hw) .. ")")
    expect_stat(a, "fallbacks", b.fallbacks + 2, "H26 abort hook fallbacks")
    expect_stat(a, "executed", b.executed, "H26 abort hook executed")
    for _, k in ipairs(EXTRA_STAT_FIELDS) do
      if b[k] ~= nil and a[k] ~= nil then
        expect_stat(a, k, b[k] + 2, "H26 abort hook " .. k)
      end
    end
  end
end

-- Multi-return wrapper accepted path zero original line events.
do
  if RET_W.ret4_mix and RET_F.ret4_mix then
    local smap = { [source_of(RET_F.ret4_mix)] = "ret4" }
    local seq, r = line_trace(smap, RET_W.ret4_mix, A(9))
    check(#seq == 0, "H26 ret4 accepted: zero original line events (" ..
          #seq .. ")")
    check(r.ok and r.res.n == 4 and r.res[1] == 9 and r.res[4] == nil,
          "H26 ret4 accepted result count/values")
    local seq_o, ro = line_trace(smap, RET_F.ret4_mix, A(9))
    check(#seq_o > 0, "H26 ret4 direct original emits lines")
    check_results("H26 ret4 hook differential", ro, r)
  end
end

-- Dynamic xi_insns deterministic for repeated nested calls.
if INSNS_DYNAMIC and M2.w_call1 and M2.w_add1 then
  local b1 = stats_get("H26 insns det before1")
  local r1 = run(M2.w_call1, A(M2.w_add1, 4))
  local a1 = stats_get("H26 insns det after1")
  local b2 = stats_get("H26 insns det before2")
  local r2 = run(M2.w_call1, A(M2.w_add1, 4))
  local a2 = stats_get("H26 insns det after2")
  local d1 = a1.xi_insns - b1.xi_insns
  local d2 = a2.xi_insns - b2.xi_insns
  check(r1.ok and r2.ok and r1.res[1] == 5 and r2.res[1] == 5,
        "H26 insns determinism results 5/5")
  check(d1 > 0 and d1 == d2,
        "H26 nested dynamic xi_insns deterministic (" .. fmt(d1) .. " vs " ..
        fmt(d2) .. ")")
end

-- ---------------------------------------------------------------------------
-- H27: fixed multi-argument CALL (2/3/4 args) under amended M2 contract.
-- Positive differential, strict abort, GC/rooting, stats, dump/reload,
-- repeated calls, hook honesty and frame-bound large-arity coverage.
-- ---------------------------------------------------------------------------
stats_reset("H27 multiarg start")
do
  local F = {}
  local function mk(name, src)
    local fn, w = need_expr("h27_" .. name, src)
    return fn, w
  end

  F.c2, F.wc2 = mk("c2", "function(a, b) return a * 10 + b end")
  F.c3, F.wc3 = mk("c3", "function(a, b, c) return a * 100 + b * 10 + c end")
  F.c4, F.wc4 = mk("c4",
    "function(a, b, c, d) return a * 1000 + b * 100 + c * 10 + d end")
  F.add2, F.wadd2 = mk("add2", "function(a, b) return a + b end")
  F.add3, F.wadd3 = mk("add3", "function(a, b, c) return a + b + c end")
  F.add4, F.wadd4 = mk("add4",
    "function(a, b, c, d) return a + b + c + d end")
  F.c2m4, F.wc2m4 = mk("c2m4",
    "function(a, b) return a, b, a + b, nil end")
  F.c3m4, F.wc3m4 = mk("c3m4",
    "function(a, b, c) return a, b, c, nil end")
  F.c4m4, F.wc4m4 = mk("c4m4",
    "function(a, b, c, d) return a, b, c, d end")
  F.c2z, F.wc2z = mk("c2z", "function(a, b) return end")
  F.c3z, F.wc3z = mk("c3z", "function(a, b, c) return end")
  F.c4z, F.wc4z = mk("c4z", "function(a, b, c, d) return end")

  F.call2r, F.wcall2r = mk("call2r",
    "function(callee, a, b) local r = callee(a, b) return r end")
  F.call2s, F.wcall2s = mk("call2s",
    "function(callee, a, b) callee(a, b) return 12 end")
  F.call3r, F.wcall3r = mk("call3r",
    "function(callee, a, b, c) local r = callee(a, b, c) return r end")
  F.call3s, F.wcall3s = mk("call3s",
    "function(callee, a, b, c) callee(a, b, c) return 13 end")
  F.call4r, F.wcall4r = mk("call4r",
    "function(callee, a, b, c, d) local r = callee(a, b, c, d) return r end")
  F.call4s, F.wcall4s = mk("call4s",
    "function(callee, a, b, c, d) callee(a, b, c, d) return 14 end")

  F.chain_multi, F.wchain_multi = mk("chain_multi",
    "function(c2, c3, c4, x) local a = c2(x, 2) local b = c3(a, 3, 4) " ..
    "local d = c4(b, 5, 6, 7) return d end")
  F.mid2, F.wmid2 = mk("mid2",
    "function(f, a, b) local r = f(a, b) return r + 1 end")
  F.outer2, F.wouter2 = mk("outer2",
    "function(mid, f, a, b) local r = mid(f, a, b) return r * 2 end")

  F.tread4, F.wtread4 = mk("tread4",
    "function(a, b, t, d) return a + t[1] + b + d end")
  F.rootcal, F.wrootcal = mk("rootcal",
    "function(t1, n, s, t2) local r = {} r.t1 = t1 r.n = n + 1 " ..
    "r.s = s r.t2 = t2 local extra = {} extra[1] = r extra[2] = s " ..
    "return extra end")
  F.rootcaller, F.wrootcaller = mk("rootcaller",
    "function(callee, t1, n, s, t2) local a = {} a[1] = t1 " ..
    "local b = {} b[1] = s local res = callee(t1, n, s, t2) " ..
    "local out = {} out[1] = res out[2] = a out[3] = b out[4] = t2 " ..
    "return out end")
  F.abort_caller4, F.wabort_caller4 = mk("abort_caller4",
    "function(callee, input, a, b, d) local loc = {} loc.a = input.a " ..
    "loc[1] = a loc.k = \"pre\" local r = callee(a, b, d, a + b) " ..
    "loc.k = r return loc, input.a, input.b end")
  F.abort_err_multi, F.wabort_err_multi = mk("abort_err_multi",
    "function(callee, input1, input2, a, b) local loc = {} " ..
    "loc.a = input1.a local r = callee(input1, input2, a, b) " ..
    "loc.r = r return loc, input1.a end")

  local pchunk = load_chunk("h27_plain_factory", [[
    return function()
      local hits = 0
      local function p2(a, b) hits = hits + 1; return a + b end
      local function p3(a, b, c) hits = hits + 1; return a + b + c end
      local function p4(a, b, c, d)
        hits = hits + 1; return a + b + c + d
      end
      return { p2 = p2, p3 = p3, p4 = p4,
               get = function() return hits end,
               reset = function() hits = 0 end }
    end
  ]])
  local pfac = pchunk
  local P = type(pfac) == "function" and pfac() or nil

  local CASE = {
    { n = 2, r = F.call2r, wr = F.wcall2r, s = F.call2s, ws = F.wcall2s,
      cal = F.c2, wcal = F.wc2, m4 = F.c2m4, wm4 = F.wc2m4,
      z = F.c2z, wz = F.wc2z, guard = F.add2, wguard = F.wadd2,
      plain = P and P.p2 or nil, stmt = 12 },
    { n = 3, r = F.call3r, wr = F.wcall3r, s = F.call3s, ws = F.wcall3s,
      cal = F.c3, wcal = F.wc3, m4 = F.c3m4, wm4 = F.wc3m4,
      z = F.c3z, wz = F.wc3z, guard = F.add3, wguard = F.wadd3,
      plain = P and P.p3 or nil, stmt = 13 },
    { n = 4, r = F.call4r, wr = F.wcall4r, s = F.call4s, ws = F.wcall4s,
      cal = F.c4, wcal = F.wc4, m4 = F.c4m4, wm4 = F.wc4m4,
      z = F.c4z, wz = F.wc4z, guard = F.add4, wguard = F.wadd4,
      plain = P and P.p4 or nil, stmt = 14 },
  }

  local function case_args(n, base)
    base = base or 3
    if n == 2 then return base, base + 1 end
    if n == 3 then return base, base + 1, base + 2 end
    return base, base + 1, base + 2, base + 3
  end
  local function cval(n, base)
    base = base or 3
    if n == 2 then return base * 10 + (base + 1)
    elseif n == 3 then
      return base * 100 + (base + 1) * 10 + (base + 2)
    else
      return base * 1000 + (base + 1) * 100 + (base + 2) * 10 + (base + 3)
    end
  end

  local prereq = F.wcall2r and F.wcall3r and F.wcall4r and
    F.wcall2s and F.wcall3s and F.wcall4s and
    F.wc2 and F.wc3 and F.wc4 and F.wadd2 and F.wadd3 and F.wadd4 and
    F.wc2m4 and F.wc3m4 and F.wc4m4 and F.wc2z and F.wc3z and F.wc4z and
    F.wchain_multi and F.wmid2 and F.wouter2 and F.wtread4 and
    F.wrootcal and F.wrootcaller and F.wabort_caller4 and F.wabort_err_multi
  if check(prereq and type(P) == "table",
           "H27 prerequisite wrappers compile (2/3/4 args, chains, root, abort)")
  then
    -- Positive 0/1-result calls for all arities: wrapper callee result,
    -- statement discard, multi-result truncation/discard, zero-return callee.
    for _, e in ipairs(CASE) do
      local ro, rw = nested_check("H27 " .. e.n .. "arg wrapper result",
        e.wr, e.r, A(e.wcal, case_args(e.n, 3)), "xi")
      check(rw.ok and rw.res.n == 1 and rw.res[1] == cval(e.n, 3),
            "H27 " .. e.n .. "arg wrapper result explicit " .. fmt(cval(e.n, 3)))

      ro, rw = nested_check("H27 " .. e.n .. "arg wrapper stmt",
        e.ws, e.s, A(e.wcal, case_args(e.n, 3)), "xi")
      check(rw.ok and rw.res.n == 1 and rw.res[1] == e.stmt,
            "H27 " .. e.n .. "arg wrapper stmt explicit " .. fmt(e.stmt))

      ro, rw = nested_check("H27 " .. e.n .. "arg result trunc m4",
        e.wr, e.r, A(e.wm4, case_args(e.n, 3)), "xi")
      check(rw.ok and rw.res.n == 1 and rw.res[1] == 3,
            "H27 " .. e.n .. "arg result trunc first=3")

      ro, rw = nested_check("H27 " .. e.n .. "arg stmt discard m4",
        e.ws, e.s, A(e.wm4, case_args(e.n, 3)), "xi")
      check(rw.ok and rw.res.n == 1 and rw.res[1] == e.stmt,
            "H27 " .. e.n .. "arg stmt discard m4 keeps stmt value")

      ro, rw = nested_check("H27 " .. e.n .. "arg result zero",
        e.wr, e.r, A(e.wz, case_args(e.n, 3)), "xi")
      check(rw.ok and rw.res.n == 1 and rw.res[1] == nil,
            "H27 " .. e.n .. "arg result zero -> nil")

      ro, rw = nested_check("H27 " .. e.n .. "arg stmt zero",
        e.ws, e.s, A(e.wz, case_args(e.n, 3)), "xi")
      check(rw.ok and rw.res.n == 1 and rw.res[1] == e.stmt,
            "H27 " .. e.n .. "arg stmt zero keeps stmt value")
    end

    -- Nested multi-argument chains: sequential 2/3/4 nested calls in one
    -- caller, and a 3-level wrapper->wrapper->wrapper chain.
    local ro, rw = nested_check("H27 nested chain 2/3/4", F.wchain_multi,
      F.chain_multi, A(F.wadd2, F.wadd3, F.wadd4, 1), "xi")
    check(rw.ok and rw.res.n == 1 and rw.res[1] == 28,
          "H27 nested chain 2/3/4 explicit result 28")

    ro, rw = nested_check("H27 nested 3-level multiarg", F.wouter2,
      F.outer2, A(F.wmid2, F.wadd2, 3, 4), "xi")
    check(rw.ok and rw.res.n == 1 and rw.res[1] == 16,
          "H27 nested 3-level multiarg explicit result 16")

    -- Wrapper vs non-wrapper targets per arity: plain Lua (hit count),
    -- C/fast function, callable table with __call, nil and table.
    P.reset()
    local chits = 0
    local callable = setmetatable({}, {
      __call = function(self, a, b, c, d)
        chits = chits + 1
        return (a or 0) + (b or 0) + (c or 0) + (d or 0)
      end
    })
    for _, e in ipairs(CASE) do
      P.reset()
      local rpo, rpw = nested_check("H27 " .. e.n .. "arg plain target",
        e.wr, e.r, A(e.plain, case_args(e.n, 2)), "runtime")
      local want_plain = e.n == 2 and (2 + 3) or
        (e.n == 3 and (2 + 3 + 4) or (2 + 3 + 4 + 5))
      check(rpw.ok and rpw.res.n == 1 and rpw.res[1] == want_plain,
            "H27 " .. e.n .. "arg plain target explicit result")
      check(P.get() == 2,
            "H27 " .. e.n .. "arg plain target called once per invocation (" ..
            fmt(P.get()) .. ")")

      local c_targets = {
        [2] = A(math.max, 3, 9),
        [3] = A(math.max, 2, 8, 5),
        [4] = A(math.max, 1, 7, 3, 9)
      }
      local want_c = { [2] = 9, [3] = 8, [4] = 9 }
      local rco, rcw = nested_check("H27 " .. e.n .. "arg C target",
        e.wr, e.r, c_targets[e.n], "runtime")
      check(rcw.ok and rcw.res.n == 1 and rcw.res[1] == want_c[e.n],
            "H27 " .. e.n .. "arg C target explicit result")

      chits = 0
      local co = run(e.r, A(callable, case_args(e.n, 1)))
      local ho = chits
      chits = 0
      local cb = stats_get("H27 " .. e.n .. "arg callable before")
      local ca = run(e.wr, A(callable, case_args(e.n, 1)))
      local hw = chits
      local cae = stats_get("H27 " .. e.n .. "arg callable after")
      check_results("H27 " .. e.n .. "arg callable differential", co, ca)
      local want_call = e.n == 2 and 3 or (e.n == 3 and 6 or 10)
      check(ca.ok and ca.res.n == 1 and ca.res[1] == want_call,
            "H27 " .. e.n .. "arg callable explicit result")
      check(ho == 1 and hw == 1,
            "H27 " .. e.n .. "arg callable __call hits 1/1 (" .. fmt(ho) ..
            "/" .. fmt(hw) .. ")")
      counter_runtime_fallback(cb, cae, "H27 " .. e.n .. "arg callable fallback")

      local rno, rnw = nested_check("H27 " .. e.n .. "arg nil target",
        e.wr, e.r, A(nil, case_args(e.n, 2)), "runtime")
      check(not rno.ok and not rnw.ok,
            "H27 " .. e.n .. "arg nil target errors exact")
      local rto, rtw = nested_check("H27 " .. e.n .. "arg table target",
        e.wr, e.r, A({}, case_args(e.n, 2)), "runtime")
      check(not rto.ok and not rtw.ok,
            "H27 " .. e.n .. "arg noncallable table errors exact")
    end

    -- Strict callee entry guard abort with multiargs (numeric guard fails on
    -- a table argument; metamethod side effect exactly once; stats exact).
    for _, e in ipairs(CASE) do
      local hits = 0
      local mt = setmetatable({}, {
        __add = function(a, b)
          hits = hits + 1
          return 55
        end
      })
      local function mtargs()
        if e.n == 2 then return 1, mt
        elseif e.n == 3 then return 1, mt, 3
        else return 1, 2, mt, 4 end
      end
      hits = 0
      local roo = run(e.r, A(e.wguard, mtargs()))
      local hoo = hits
      hits = 0
      local eb = stats_get("H27 " .. e.n .. "arg entry abort before")
      local rww = run(e.wr, A(e.wguard, mtargs()))
      local hww = hits
      local ea = stats_get("H27 " .. e.n .. "arg entry abort after")
      check_results("H27 " .. e.n .. "arg entry abort differential", roo, rww)
      local want_ab = e.n == 2 and 55 or (e.n == 3 and 58 or 59)
      check(rww.ok and rww.res.n == 1 and rww.res[1] == want_ab,
            "H27 " .. e.n .. "arg entry abort explicit " .. fmt(want_ab))
      check(hoo == 1 and hww == 1,
            "H27 " .. e.n .. "arg entry abort __add hits 1/1 (" .. fmt(hoo) ..
            "/" .. fmt(hww) .. ")")
      expect_stat(ea, "fallbacks", eb.fallbacks + 2,
                  "H27 " .. e.n .. "arg entry abort fallbacks")
      expect_stat(ea, "executed", eb.executed,
                  "H27 " .. e.n .. "arg entry abort executed")
      for _, k in ipairs(EXTRA_STAT_FIELDS) do
        if eb[k] ~= nil and ea[k] ~= nil then
          expect_stat(ea, k, eb[k] + 1, "H27 " .. e.n .. "arg entry abort " .. k)
        end
      end
      if INSNS_DYNAMIC then
        check(ea.xi_insns > eb.xi_insns,
              "H27 " .. e.n .. "arg entry abort dynamic xi_insns increases")
      end
    end

    -- Multiarg callee with table parameter guard at a middle position: raw
    -- table without metatable is accepted strictly; metatable entry guard
    -- falls back and invokes __index exactly once.
    local plain_tab = { 10 }
    local rop, rwp = nested_check("H27 4arg table param accepted",
      F.wcall4r, F.call4r, A(F.wtread4, 1, 2, plain_tab, 4), "xi")
    check(rwp.ok and rwp.res.n == 1 and rwp.res[1] == 17,
          "H27 4arg table param accepted result 17")

    local tihits = 0
    local mtab = setmetatable({}, {
      __index = function(t, k)
        tihits = tihits + 1
        return 10
      end
    })
    tihits = 0
    local rto8 = run(F.call4r, A(F.wtread4, 1, 2, mtab, 4))
    local tio = tihits
    tihits = 0
    local tb8 = stats_get("H27 4arg table guard abort before")
    local rtw8 = run(F.wcall4r, A(F.wtread4, 1, 2, mtab, 4))
    local tiw = tihits
    local ta8 = stats_get("H27 4arg table guard abort after")
    check_results("H27 4arg table guard abort differential", rto8, rtw8)
    check(rtw8.ok and rtw8.res.n == 1 and rtw8.res[1] == 17 and
          tio == 1 and tiw == 1,
          "H27 4arg table guard abort result 17 / __index hits 1/1 (" ..
          fmt(tio) .. "/" .. fmt(tiw) .. ")")
    expect_stat(ta8, "fallbacks", tb8.fallbacks + 2,
                "H27 4arg table guard abort fallbacks")
    expect_stat(ta8, "executed", tb8.executed,
                "H27 4arg table guard abort executed")
    for _, k in ipairs(EXTRA_STAT_FIELDS) do
      if tb8[k] ~= nil and ta8[k] ~= nil then
        expect_stat(ta8, k, tb8[k] + 1, "H27 4arg table guard abort " .. k)
      end
    end

    -- Strict callee mid-run guard abort with multiargs via upvalue metatable;
    -- entry numeric guards pass, arithmetic guard fails mid-run, fallback
    -- executes the side effect exactly once with exact stats.
    local mhits = 0
    local mmt = setmetatable({}, {
      __add = function(a, b)
        mhits = mhits + 1
        return 55
      end
    })
    local afchunk = load_chunk("h27_abort_uv_factory", [[
      return function(xi, mt)
        local up = mt
        local function c2(a, b) return a + b + up end
        local function c3(a, b, d) return a + b + d + up end
        local function c4(a, b, d, e) return a + b + d + e + up end
        local w2, e2 = xi.compile(c2)
        if not w2 then return nil, e2 end
        local w3, e3 = xi.compile(c3)
        if not w3 then return nil, e3 end
        local w4, e4 = xi.compile(c4)
        if not w4 then return nil, e4 end
        return { c2 = c2, w2 = w2, c3 = c3, w3 = w3, c4 = c4, w4 = w4 }
      end
    ]])
    local afac = afchunk
    local ares = type(afac) == "function" and afac(xi, mmt) or nil
    if check(type(ares) == "table", "H27 midrun abort factory compiles") then
      local AB = {
        { n = 2, r = F.call2r, wr = F.wcall2r, cal = ares.c2, wcal = ares.w2,
          args = { 1, 2 } },
        { n = 3, r = F.call3r, wr = F.wcall3r, cal = ares.c3, wcal = ares.w3,
          args = { 1, 2, 3 } },
        { n = 4, r = F.call4r, wr = F.wcall4r, cal = ares.c4, wcal = ares.w4,
          args = { 1, 2, 3, 4 } },
      }
      for _, e in ipairs(AB) do
        local aargs = A()
        for i = 1, e.n do aargs[i] = e.args[i] end
        aargs.n = e.n
        local aa = A(e.wcal, unpack_fn(aargs, 1, e.n))
        mhits = 0
        local aro = run(e.r, aa)
        local aho = mhits
        mhits = 0
        local mb = stats_get("H27 " .. e.n .. "arg midrun abort before")
        local arw = run(e.wr, aa)
        local ahw = mhits
        local ma = stats_get("H27 " .. e.n .. "arg midrun abort after")
        check_results("H27 " .. e.n .. "arg midrun abort differential",
          aro, arw)
        check(arw.ok and arw.res.n == 1 and arw.res[1] == 55,
              "H27 " .. e.n .. "arg midrun abort result 55")
        check(aho == 1 and ahw == 1,
              "H27 " .. e.n .. "arg midrun abort __add hits 1/1 (" ..
              fmt(aho) .. "/" .. fmt(ahw) .. ")")
        expect_stat(ma, "fallbacks", mb.fallbacks + 2,
                    "H27 " .. e.n .. "arg midrun abort fallbacks")
        expect_stat(ma, "executed", mb.executed,
                    "H27 " .. e.n .. "arg midrun abort executed")
        for _, k in ipairs(EXTRA_STAT_FIELDS) do
          if mb[k] ~= nil and ma[k] ~= nil then
            expect_stat(ma, k, mb[k] + 2,
                        "H27 " .. e.n .. "arg midrun abort " .. k)
          end
        end
        if INSNS_DYNAMIC then
          check(ma.xi_insns > mb.xi_insns,
                "H27 " .. e.n .. "arg midrun abort dynamic xi_insns")
        else
          expect_stat(ma, "xi_insns", mb.xi_insns,
                      "H27 " .. e.n .. "arg midrun abort static xi_insns")
        end
      end
    end

    -- Caller table/argument rooting across multiarg nested calls and GC.
    do
      local t1 = { id = "t1", keep = 1 }
      local t2 = { id = "t2", keep = 2 }
      local snap1 = snapshot_table(t1)
      local snap2 = snapshot_table(t2)
      local ro9, rw9 = nested_check("H27 caller table/arg rooting",
        F.wrootcaller, F.rootcaller,
        A(F.wrootcal, t1, 5, "h27-root-str", t2), "xi")
      if check(rw9.ok and rw9.res.n == 1 and type(rw9.res[1]) == "table",
               "H27 caller table/arg rooting result shape") then
        local out = rw9.res[1]
        local r = out[1][1]
        check(type(r) == "table" and raw_ident(r.t1, t1) and
              raw_ident(r.t2, t2) and r.n == 6 and r.s == "h27-root-str" and
              out[1][2] == "h27-root-str",
              "H27 caller table/arg rooting callee result fields")
        check(raw_ident(out[2][1], t1) and out[3][1] == "h27-root-str" and
              raw_ident(out[4], t2),
              "H27 caller table/arg rooting caller container identity")
      end
      check(table_unchanged(t1, snap1) and table_unchanged(t2, snap2),
            "H27 caller table/arg rooting input tables unchanged")

      collectgarbage("collect")
      local kept = {}
      local bad = 0
      local N = 120
      local rb0 = stats_get("H27 rooting GC loop before")
      for i = 1, N do
        local ia = { id = i, tag = "in1" }
        local ib = { id = i, tag = "in2" }
        local is = "h27-gc-" .. i
        local isa = snapshot_table(ia)
        local isb = snapshot_table(ib)
        local rr = run(F.wrootcaller, A(F.wrootcal, ia, i, is, ib))
        if not (rr.ok and rr.res.n == 1 and type(rr.res[1]) == "table") then
          bad = bad + 1
        else
          local o = rr.res[1]
          local rv = o[1][1]
          if not (type(rv) == "table" and raw_ident(rv.t1, ia) and
                  raw_ident(rv.t2, ib) and rv.n == i + 1 and rv.s == is and
                  o[1][2] == is and raw_ident(o[2][1], ia) and
                  o[3][1] == is and raw_ident(o[4], ib)) then
            bad = bad + 1
          end
        end
        if not table_unchanged(ia, isa) or not table_unchanged(ib, isb) then
          bad = bad + 1
        end
        if i % 37 == 0 then
          kept[#kept + 1] = { out = rr.res[1], a = ia, b = ib, s = is, i = i,
                              sa = isa, sb = isb }
        end
        if i % 11 == 0 then collectgarbage("step") end
        if i % 45 == 0 then collectgarbage("collect") end
      end
      collectgarbage("collect")
      check(bad == 0, "H27 caller table/arg rooting GC stress bad=" .. fmt(bad))
      for _, k in ipairs(kept) do
        local o = k.out
        local rv = o[1][1]
        check(type(rv) == "table" and raw_ident(rv.t1, k.a) and
              raw_ident(rv.t2, k.b) and rv.n == k.i + 1 and rv.s == k.s and
              raw_ident(o[2][1], k.a) and o[3][1] == k.s and
              raw_ident(o[4], k.b) and table_unchanged(k.a, k.sa) and
              table_unchanged(k.b, k.sb),
              "H27 caller table/arg rooting kept result #" .. k.i ..
              " intact after GC")
      end
      local rb1 = stats_get("H27 rooting GC loop after")
      expect_stat(rb1, "fallbacks", rb0.fallbacks,
                  "H27 rooting GC loop fallbacks")
      expect_stat(rb1, "executed", rb0.executed + N * NESTED_EXEC_DELTA,
                  "H27 rooting GC loop executed")
      expect_stat(rb1, "compiled", rb0.compiled,
                  "H27 rooting GC loop compiled")
      expect_stat(rb1, "rejected", rb0.rejected,
                  "H27 rooting GC loop rejected")
      for _, k in ipairs(EXTRA_STAT_FIELDS) do
        if rb0[k] ~= nil and rb1[k] ~= nil then
          expect_stat(rb1, k, rb0[k], "H27 rooting GC loop " .. k)
        end
      end
      if INSNS_DYNAMIC then
        check(rb1.xi_insns > rb0.xi_insns,
              "H27 rooting GC loop dynamic xi_insns increases")
      else
        expect_stat(rb1, "xi_insns", rb0.xi_insns,
                    "H27 rooting GC loop static xi_insns")
      end
    end

    -- Multiarg abort caller local table mutations discarded and input/args
    -- rooted while aborting; side effect once and stats exact.
    do
      local inp = { a = 9, b = "keep" }
      local snap = snapshot_table(inp)
      local abmf = load_chunk("h27_abort4_factory", [[
        return function(xi)
          local hits = 0
          local mt = setmetatable({}, {
            __add = function(a, b) hits = hits + 1; return 55 end
          })
          local up = mt
          local function c4(a, b, d, e) return a + b + d + e + up end
          local w, err = xi.compile(c4)
          if not w then return nil, err end
          return { c = c4, w = w, get = function() return hits end,
                   reset = function() hits = 0 end, mt = mt }
        end
      ]])
      local abfac = abmf
      local abres = type(abfac) == "function" and abfac(xi) or nil
      if check(type(abres) == "table" and F.wabort_caller4,
               "H27 multiarg abort caller fixture compiles") then
        abres.reset()
        local aro = run(F.abort_caller4, A(abres.w, inp, 4, 5, 6))
        local aho = abres.get()
        local asp = snapshot_table(inp)
        abres.reset()
        local ab = stats_get("H27 multiarg abort caller before")
        local arw = run(F.wabort_caller4, A(abres.w, inp, 4, 5, 6))
        local ahw = abres.get()
        local aa = stats_get("H27 multiarg abort caller after")
        check_results("H27 multiarg abort caller differential", aro, arw)
        check(table_unchanged(inp, asp) and
              arw.ok and arw.res.n == 3 and type(arw.res[1]) == "table" and
              arw.res[1].a == 9 and arw.res[1][1] == 4 and
              arw.res[1].k == 55 and arw.res[2] == 9 and
              arw.res[3] == "keep",
              "H27 multiarg abort caller fields/input unchanged")
        check(aho == 1 and ahw == 1,
              "H27 multiarg abort caller __add hits 1/1 (" .. fmt(aho) ..
              "/" .. fmt(ahw) .. ")")
        expect_stat(aa, "fallbacks", ab.fallbacks + 2,
                    "H27 multiarg abort caller fallbacks")
        expect_stat(aa, "executed", ab.executed,
                    "H27 multiarg abort caller executed")
        for _, k in ipairs(EXTRA_STAT_FIELDS) do
          if ab[k] ~= nil and aa[k] ~= nil then
            expect_stat(aa, k, ab[k] + 2, "H27 multiarg abort caller " .. k)
          end
        end
        if INSNS_DYNAMIC then
          check(aa.xi_insns > ab.xi_insns,
                "H27 multiarg abort caller dynamic xi_insns")
        else
          expect_stat(aa, "xi_insns", ab.xi_insns,
                      "H27 multiarg abort caller static xi_insns")
        end
      end

      local in1 = { a = 7 }
      local in2 = { b = 8 }
      local sn1 = snapshot_table(in1)
      local sn2 = snapshot_table(in2)
      local eo = run(F.abort_err_multi, A(F.wadd4, in1, in2, 2, 3))
      local es1 = snapshot_table(in1)
      local es2 = snapshot_table(in2)
      local eb = stats_get("H27 multiarg abort error before")
      local ew = run(F.wabort_err_multi, A(F.wadd4, in1, in2, 2, 3))
      local ea = stats_get("H27 multiarg abort error after")
      check_results("H27 multiarg abort error differential", eo, ew)
      check(not eo.ok and not ew.ok,
            "H27 multiarg abort error both error")
      check(table_unchanged(in1, es1) and table_unchanged(in2, es2),
            "H27 multiarg abort error input tables unchanged")
      expect_stat(ea, "fallbacks", eb.fallbacks + 2,
                  "H27 multiarg abort error fallbacks")
      expect_stat(ea, "executed", eb.executed,
                  "H27 multiarg abort error executed")
      for _, k in ipairs(EXTRA_STAT_FIELDS) do
        if eb[k] ~= nil and ea[k] ~= nil then
          expect_stat(ea, k, eb[k] + 1, "H27 multiarg abort error " .. k)
        end
      end
    end

    -- Large fixed argument count within LuaJIT frame limit (N=120).
    do
      local N = 120
      local names = {}
      for i = 1, N do names[i] = "a" .. i end
      local arglist = table.concat(names, ",")
      local cal_src = "function(" .. arglist .. ") return a1 * 100 + a" ..
        (N / 2) .. " * 10 + a" .. N .. " end"
      local caller_src = "function(callee, " .. arglist ..
        ") local r = callee(" .. arglist .. ") return r end"
      local lcfn, lcw = mk("large_cal", cal_src)
      local lkfn, lkw = mk("large_caller", caller_src)
      if check(lcfn and lcw and lkfn and lkw,
               "H27 large 120-arg wrappers compile") then
        local lvals = { n = N }
        for i = 1, N do lvals[i] = i end
        local want_large = 1 * 100 + (N / 2) * 10 + N
        local lro, lrw = nested_check("H27 large 120-arg nested call",
          lkw, lkfn, A(lcw, unpack_fn(lvals, 1, N)), "xi")
        check(lrw.ok and lrw.res.n == 1 and lrw.res[1] == want_large,
              "H27 large 120-arg nested result " .. fmt(want_large))
        local ldro, ldrw = call_counter("H27 large 120-arg direct callee",
          lcw, lcfn, lvals, "xi")
        check(ldrw.ok and ldrw.res.n == 1 and ldrw.res[1] == want_large,
              "H27 large 120-arg direct callee result " .. fmt(want_large))

        -- Dump/reload/compile invariance for large arity caller.
        local d0 = safe_dump(lkfn, "H27 large caller dump")
        local d1 = safe_dump(lkfn, "H27 large caller dump after compile")
        check(d0 and d1 and d0 == d1,
              "H27 large caller dump unchanged after compile")
        if d0 then
          local ok_ld, loaded = pcall(loadstring_fn, d0)
          if check(ok_ld and type(loaded) == "function",
                   "H27 large caller reload") then
            check(safe_dump(loaded, "H27 large caller reloaded dump") == d0,
                  "H27 large caller reloaded dump identical")
            local lkwl = compile_accept(loaded, "H27 large caller reload cc")
            if lkwl then
              check(safe_dump(loaded, "H27 large caller recompile dump") == d0,
                    "H27 large caller reloaded dump unchanged compile")
              local rro = run(loaded, A(lcw, unpack_fn(lvals, 1, N)))
              local rrw = run(lkwl, A(lcw, unpack_fn(lvals, 1, N)))
              check_results("H27 large caller reloaded differential",
                            rro, rrw)
              check(rrw.ok and rrw.res.n == 1 and rrw.res[1] == want_large,
                    "H27 large caller reloaded result " .. fmt(want_large))
            end
          end
        end
      end
    end

    -- Dump/reload/compile invariance and repeated-call stats/GC stability for
    -- all 2/3/4-arg wrappers (caller and callee).
    for _, e in ipairs(CASE) do
      local d0 = safe_dump(e.r, "H27 " .. e.n .. "arg caller dump")
      local d1 = safe_dump(e.r, "H27 " .. e.n .. "arg caller dump aft")
      check(d0 and d1 and d0 == d1,
            "H27 " .. e.n .. "arg caller dump unchanged after compile")
      if d0 then
        local ok_ld, loaded = pcall(loadstring_fn, d0)
        if check(ok_ld and type(loaded) == "function",
                 "H27 " .. e.n .. "arg caller reload") then
          check(safe_dump(loaded, "H27 " .. e.n .. "arg caller loaded dump")
                == d0,
                "H27 " .. e.n .. "arg caller reloaded dump identical")
          local wl = compile_accept(loaded, "H27 " .. e.n .. "arg caller recc")
          if wl then
            check(safe_dump(loaded, "H27 " .. e.n .. "arg caller recc dump")
                  == d0,
                  "H27 " .. e.n .. "arg caller reloaded dump unchanged compile")
            local rro = run(loaded, A(e.wcal, case_args(e.n, 4)))
            local rrw = run(wl, A(e.wcal, case_args(e.n, 4)))
            check_results("H27 " .. e.n .. "arg caller reloaded differential",
                          rro, rrw)
            check(rrw.ok and rrw.res.n == 1 and
                  rrw.res[1] == cval(e.n, 4),
                  "H27 " .. e.n .. "arg caller reloaded result")
          end
        end
      end

      local dc0 = safe_dump(e.cal, "H27 " .. e.n .. "arg callee dump")
      local dc1 = safe_dump(e.cal, "H27 " .. e.n .. "arg callee dump aft")
      check(dc0 and dc1 and dc0 == dc1,
            "H27 " .. e.n .. "arg callee dump unchanged after compile")
      if dc0 then
        local ok_ld, loaded = pcall(loadstring_fn, dc0)
        if check(ok_ld and type(loaded) == "function",
                 "H27 " .. e.n .. "arg callee reload") then
          check(safe_dump(loaded, "H27 " .. e.n .. "arg callee loaded dump")
                == dc0,
                "H27 " .. e.n .. "arg callee reloaded dump identical")
          local wlc = compile_accept(loaded, "H27 " .. e.n .. "arg callee recc")
          if wlc then
            check(safe_dump(loaded, "H27 " .. e.n .. "arg callee recc dump")
                  == dc0,
                  "H27 " .. e.n .. "arg callee reloaded dump unchanged compile")
            local cro = run(loaded, A(case_args(e.n, 4)))
            local crw = run(wlc, A(case_args(e.n, 4)))
            check_results("H27 " .. e.n .. "arg callee reloaded differential",
                          cro, crw)
            check(crw.ok and crw.res.n == 1 and
                  crw.res[1] == cval(e.n, 4),
                  "H27 " .. e.n .. "arg callee reloaded result")
          end
        end
      end

      -- Repeated calls with GC: exact result/count/stats and value anchors.
      local before = stats_get("H27 repeated " .. e.n .. "arg before")
      local repeats = 120
      local bad = 0
      local sum = 0
      local want_sum = 0
      for i = 1, repeats do
        local base = i
        local args = A(e.wcal, case_args(e.n, base))
        local want = cval(e.n, base)
        local r = run(e.wr, args)
        if not (r.ok and r.res.n == 1 and r.res[1] == want) then
          bad = bad + 1
        end
        sum = sum + (r.ok and r.res.n == 1 and type(r.res[1]) == "number" and
                     r.res[1] or 0)
        want_sum = want_sum + want
        if i % 13 == 0 then collectgarbage("step") end
        if i % 60 == 0 then collectgarbage("collect") end
      end
      collectgarbage("collect")
      local after = stats_get("H27 repeated " .. e.n .. "arg after")
      check(bad == 0, "H27 " .. e.n .. "arg repeated bad=" .. fmt(bad))
      check(sum == want_sum,
            "H27 " .. e.n .. "arg repeated sum anchor " .. fmt(want_sum) ..
            " got " .. fmt(sum))
      expect_stat(after, "fallbacks", before.fallbacks,
                  "H27 " .. e.n .. "arg repeated fallbacks")
      expect_stat(after, "executed", before.executed +
                  repeats * NESTED_EXEC_DELTA,
                  "H27 " .. e.n .. "arg repeated executed")
      expect_stat(after, "compiled", before.compiled,
                  "H27 " .. e.n .. "arg repeated compiled")
      expect_stat(after, "rejected", before.rejected,
                  "H27 " .. e.n .. "arg repeated rejected")
      check_extra_same(before, after, "H27 " .. e.n .. "arg repeated extra")
      if INSNS_DYNAMIC then
        check(after.xi_insns > before.xi_insns,
              "H27 " .. e.n .. "arg repeated dynamic xi_insns increases")
      else
        expect_stat(after, "xi_insns", before.xi_insns,
                    "H27 " .. e.n .. "arg repeated static xi_insns")
      end
    end

    -- Hook honesty: accepted 3-arg nested call emits zero original caller/
    -- callee line events; direct original emits lines; plain fallback line
    -- sequence equals direct original.
    do
      local csrc = source_of(F.call3r)
      local ksrc = source_of(F.c3)
      if csrc ~= "?" and ksrc ~= "?" then
        local smap = { [csrc] = "caller", [ksrc] = "callee" }
        local seq, r = line_trace(smap, F.wcall3r, A(F.wc3, 1, 2, 3))
        check(#seq == 0,
              "H27 accepted 3arg: zero original line events (" .. #seq .. ")")
        check(r.ok and r.res.n == 1 and r.res[1] == 123,
              "H27 accepted 3arg hook result 123")
        local seqa, ro = line_trace(smap, F.call3r, A(F.c3, 1, 2, 3))
        check(#seqa > 0 and seq_has_prefix(seqa, "caller") and
              seq_has_prefix(seqa, "callee"),
              "H27 direct original 3arg emits caller+callee line events")
        check_results("H27 3arg hook oracle equality", ro, r)

        local phook = load_expr("h27_hook_plain3",
          "function(a, b, c) return a + b + c end")
        if phook then
          smap[source_of(phook)] = "plain"
          local seqw, rw = line_trace(smap, F.wcall3r, A(phook, 1, 2, 3))
          local seqo, ro2 = line_trace(smap, F.call3r, A(phook, 1, 2, 3))
          check_results("H27 plain target hook result", ro2, rw)
          check(#seqo > 0 and seq_equal(seqo, seqw),
                "H27 plain target fallback line seq equals original (" ..
                #seqo .. "/" .. #seqw .. ")")
        end
      end
    end
  end
  local hend = stats_get("H27 end")
  stats_shape(hend, "H27 end")
end

-- ---------------------------------------------------------------------------
-- Final selftest + PASS/FAIL summary
-- ---------------------------------------------------------------------------
do
  local ok, res = pcall(xi._verify_selftest)
  check(ok and res == true,
        "final selftest: xi._verify_selftest() returns true (ok=" ..
        tostring(ok) .. ", res=" .. fmt(res) .. ")")
  local st = stats_get("final stats")
  stats_shape(st, "final stats")
end

if failures == 0 then
  print("PASS xi_ssa_m2_diff checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_ssa_m2_diff checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
