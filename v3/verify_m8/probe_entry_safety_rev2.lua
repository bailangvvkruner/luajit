-- W3 independent revision-2 M2 entry-safety / no-replay probe.
-- Runs on exact frozen candidate binary, default and -joff.
local jit = require("jit")
local xi = require("jit.xi")
jit.off(debug.getinfo(1, "f").func)
local M8_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; print("FAIL " .. label) end
end
local function eq(got, want, label)
  check(got == want, label .. " got=" .. tostring(got) .. " want=" .. tostring(want))
end
local function stats()
  local s = xi.stats()
  return {
    fallbacks = s.fallbacks or 0, midfallbacks = s.midfallbacks or 0,
    deopts = s.deopts or 0, executed = s.executed or 0,
    xi_insns = s.xi_insns or 0,
  }
end
local function delta(a, b)
  return {
    fallbacks = a.fallbacks - b.fallbacks,
    midfallbacks = a.midfallbacks - b.midfallbacks,
    deopts = a.deopts - b.deopts,
    executed = a.executed - b.executed,
    xi_insns = a.xi_insns - b.xi_insns,
  }
end
local function safe_fresh(src, tag)
  local f = assert(loadstring(src, "=" .. tag))()
  assert(type(f) == "function")
  jit.off(f)
  return f
end
local function entry_case(label, src, run)
  local oracle = safe_fresh(src, label .. "_oracle")
  local f = assert(loadstring(src, "=" .. label))()
  local jw, jerr = xi.jit.compile(f)
  check(jw == nil, label .. " jit reject wrapper")
  eq(jerr, M8_ERR, label .. " jit exact M8 message")
  local w, cerr = xi.compile(f)
  check(w ~= nil, label .. " compile wrapper " .. tostring(cerr))
  if not w then return end
  local ao, so = run(oracle, "oracle")
  local s0 = stats()
  local aw, sw = run(w, "wrapper")
  local st = delta(stats(), s0)
  check(aw == ao, label .. " result/signature parity")
  check(sw == so, label .. " effect/signature parity")
  eq(st.fallbacks, 1, label .. " entry fallback delta")
  eq(st.midfallbacks, 0, label .. " no midfallback")
  eq(st.deopts, 0, label .. " no deopt")
  eq(st.executed, 0, label .. " no XI execution")
  eq(st.xi_insns, 0, label .. " zero xi_insns")
  print("ENTRY_CASE\t" .. label .. "\tresult=" .. tostring(aw) ..
        "\tstats=" .. st.fallbacks .. "/" .. st.midfallbacks .. "/" ..
        st.deopts .. "/" .. st.executed .. "/" .. st.xi_insns)
end

local helper_src = [[
local helper = function(x) return (x * 7 + 3) %% 97 end
local function f(%s)
%s
end
return f
]]

-- 1. exact W3 non-idempotent param table store before pure helper call
entry_case("param_increment", string.format(helper_src,
  "t, n",
  [[  local i = 1
  local acc = 0
  while i <= n do
    t[i] = t[i] + 1
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]),
  function(fn, tag)
    local t = {0,0,0,0,0}
    local r = fn(t, 5)
    local out = tostring(r) .. ":" .. table.concat(t, ",")
    return out, out
  end)

-- 2. call before param table read/store
entry_case("call_before_store", string.format(helper_src,
  "t, n",
  [[  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper((i * 13) % 101)
    t[i] = t[i] + 1
    i = i + 1
  end
  return acc % 1000000007]]),
  function(fn, tag)
    local t = {0,0,0,0,0}
    local r = fn(t, 5)
    return tostring(r) .. ":" .. table.concat(t, ","),
           tostring(r) .. ":" .. table.concat(t, ",")
  end)

-- 3. param table alias via MOV
entry_case("param_alias_mov", string.format(helper_src,
  "t, n",
  [[  local i = 1
  local acc = 0
  local u = t
  while i <= n do
    u[i] = u[i] + 1
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]),
  function(fn, tag)
    local t = {0,0,0,0,0}
    local r = fn(t, 5)
    return tostring(r) .. ":" .. table.concat(t, ","),
           tostring(r) .. ":" .. table.concat(t, ",")
  end)

-- 4. local allocated table escaping into parameter table
entry_case("local_escape_into_param", string.format(helper_src,
  "t, n",
  [[  local i = 1
  local acc = 0
  while i <= n do
    local u = {i}
    t[i] = u
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]),
  function(fn, tag)
    local t = {}
    local r = fn(t, 5)
    local out = {}
    for i = 1, 5 do out[i] = tostring(t[i][1]) end
    return tostring(r) .. ":" .. table.concat(out, ","),
           tostring(r) .. ":" .. table.concat(out, ",")
  end)

-- 5. local alloc/store + helper call (no parameter store)
entry_case("alloc_local_call", string.format(helper_src,
  "n",
  [[  local i = 1
  local acc = 0
  while i <= n do
    local u = {}
    u[1] = i
    acc = acc + helper((i * 13) % 101) + u[1]
    i = i + 1
  end
  return acc % 1000000007]]),
  function(fn, tag)
    local r = fn(5)
    return tostring(r), tostring(r)
  end)

-- 6. call then local alloc/store
entry_case("call_then_alloc", string.format(helper_src,
  "n",
  [[  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper((i * 13) % 101)
    local u = {}
    u[1] = i
    acc = acc + u[1]
    i = i + 1
  end
  return acc % 1000000007]]),
  function(fn, tag)
    local r = fn(5)
    return tostring(r), tostring(r)
  end)

-- 7. metatable __newindex side effects, parameter store + helper
entry_case("meta_newindex", string.format(helper_src,
  "t, n",
  [[  local i = 1
  local acc = 0
  while i <= n do
    t[i] = i
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]),
  function(fn, tag)
    local backing = {}
    local count = 0
    local mt = { __newindex = function(t, k, v)
      count = count + 1; backing[k] = v
    end }
    local t = setmetatable({}, mt)
    local r = fn(t, 5)
    local vals = {}
    for i = 1, 5 do vals[i] = tostring(backing[i]) end
    return tostring(r) .. ":" .. count .. ":" .. table.concat(vals, ","),
           tostring(r) .. ":" .. count .. ":" .. table.concat(vals, ",")
  end)

-- 8. metatable __index side effects + helper call
entry_case("meta_index", string.format(helper_src,
  "t, n",
  [[  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + t[i] + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]),
  function(fn, tag)
    local count = 0
    local mt = { __index = function(t, k) count = count + 1; return k end }
    local t = setmetatable({}, mt)
    local r = fn(t, 5)
    return tostring(r) .. ":" .. count,
           tostring(r) .. ":" .. count
  end)

-- 9. string-load arithmetic + helper call (M7 coercion not widened to call)
entry_case("string_coercion_call", string.format(helper_src,
  "t, n",
  [[  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + t[i] + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]),
  function(fn, tag)
    local t = {"1","2","3","4","5"}
    local r = fn(t, 5)
    return tostring(r), tostring(r)
  end)

-- 10. effectful helper: fallback before helper effect; original once n times
do
  local src = [[
local count = 0
local function helper(x) count = count + 1; return (x * 7 + 3) % 97 end
return function(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007, count
end]]
  local oracle = safe_fresh(src, "eff_oracle")
  local f = assert(loadstring(src, "=eff_helper"))()
  local jw, jerr = xi.jit.compile(f)
  check(jw == nil, "effectful_helper jit reject")
  eq(jerr, M8_ERR, "effectful_helper exact M8 message")
  local w, cerr = xi.compile(f)
  check(w ~= nil, "effectful_helper compile wrapper " .. tostring(cerr))
  if w then
    local ro, co = oracle(5)
    local s0 = stats()
    local rw, cw = w(5)
    local st = delta(stats(), s0)
    eq(rw, ro, "effectful_helper result parity")
    eq(cw, co, "effectful_helper original count once")
    eq(cw, 5, "effectful_helper original helper calls = n")
    check(st.fallbacks >= 1, "effectful_helper fallback counted")
    check(st.executed == 0, "effectful_helper not XI executed")
    print("EFFECTFUL_HELPER\tresult=" .. tostring(rw) .. "\tcount=" .. tostring(cw) ..
          "\tstats=" .. st.fallbacks .. "/" .. st.midfallbacks .. "/" ..
          st.deopts .. "/" .. st.executed .. "/" .. st.xi_insns)
  end
end

-- 11. straight-line generic CALL + local table legacy exception:
-- plain effectful Lua callee must be called exactly once by original fallback.
do
  local log = 0
  local function g(x) log = log + 1; return x + 10 end
  local src = [[
return function(g, x)
  local u = {}
  u[1] = x
  local y = g(x)
  u[2] = y
  return u[1] + u[2]
end]]
  local oracle = safe_fresh(src, "straight_oracle")
  local f = assert(loadstring(src, "=straight_generic"))()
  local w, cerr = xi.compile(f)
  check(w ~= nil, "straight_generic compile wrapper " .. tostring(cerr))
  if w then
    local ro = oracle(g, 7)
    local co = log
    log = 0
    local s0 = stats()
    local rw = w(g, 7)
    local st = delta(stats(), s0)
    eq(rw, ro, "straight_generic result parity")
    eq(log, 1, "straight_generic plain effectful callee called once")
    eq(co, 1, "straight_generic oracle callee once")
    check(st.executed == 0, "straight_generic no XI execution")
    eq(st.fallbacks, 1, "straight_generic one fallback")
    print("STRAIGHT_GENERIC\tresult=" .. tostring(rw) ..
          "\tcallee_calls=" .. tostring(log) ..
          "\tstats=" .. st.fallbacks .. "/" .. st.midfallbacks .. "/" ..
          st.deopts .. "/" .. st.executed .. "/" .. st.xi_insns)
  end
end

-- 12. straight-line generic CALL to entry-unsafe wrapper mutating passed table
do
  local src_g = [[
return function(t, x)
  local i = 1
  local y = 0
  while i <= 1 do
    t[1] = x + 1
    y = t[1]
    i = i + 1
  end
  return y
end]]
  local g = assert(loadstring(src_g, "=straight_g_mut"))()
  local wg, wgerr = xi.compile(g)
  check(wg ~= nil, "straight_callee compile wrapper " .. tostring(wgerr))
  local src = [[
return function(g, x)
  local u = {0}
  local y = g(u, x)
  return u[1], y
end]]
  local oracle = safe_fresh(src, "straight_mut_oracle")
  local f = assert(loadstring(src, "=straight_mut"))()
  local w, cerr = xi.compile(f)
  check(w ~= nil, "straight_mut compile wrapper " .. tostring(cerr))
  if w and wg then
    local ro1, ro2 = oracle(wg, 7)
    local s0 = stats()
    local rw1, rw2 = w(wg, 7)
    local st = delta(stats(), s0)
    eq(rw1, ro1, "straight_mut result1 parity")
    eq(rw2, ro2, "straight_mut result2 parity")
    eq(rw1, 8, "straight_mut table mutation once")
    print("STRAIGHT_MUT\tresult=" .. tostring(rw1) .. "," .. tostring(rw2) ..
          "\tstats=" .. st.fallbacks .. "/" .. st.midfallbacks .. "/" ..
          st.deopts .. "/" .. st.executed .. "/" .. st.xi_insns)
  end
end

print("PROBE_SUMMARY\tchecks=" .. checks .. "\tfailures=" .. failures)
os.exit(failures == 0 and 0 or 1)
