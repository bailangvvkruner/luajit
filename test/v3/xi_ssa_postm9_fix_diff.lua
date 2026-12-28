-- Independent verifier-authored deterministic differential harness for the
-- post-M9 fix candidate cycle (CORE-01/CORE-03/CORE-08/BLD-02).
-- Pure Lua 5.1/LuaJIT syntax. CORE-03 uses a separately loaded JIT-off
-- LuaJIT oracle for unordered NaN comparisons (LT/LE/GT/GE), known branches
-- (0/0, +/-inf, +/-0), runtime branches, and mixed string/number errors.
-- Also checks default-build accepted trace/checksum smoke, M6 parameter-store
-- no-replay parity, M8 honest reject literal stability, and deterministic
-- default/-joff output. Verifier-owned; no PASS/merge claim for the candidate.

local xi = require("jit.xi")
local jitmod = require("jit")
local ju = require("jit.util")
local bit = require("bit")
local unpack_fn = unpack or table.unpack

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func, true) end
local jit_on = jitmod.status()
local M8_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local checks, failures, printed = 0, 0, 0
local digest = 2166136261

local function mix(s)
  for i = 1, #s do
    digest = bit.bxor(digest, string.byte(s, i))
    digest = bit.tobit((digest * 16777619) % 4294967296)
  end
end
local function verify(cond, label)
  checks = checks + 1
  mix((label or "") .. (cond and ":1;" or ":0;"))
  if not cond then
    failures = failures + 1
    if printed < 120 then
      printed = printed + 1
      print("FAIL xi_ssa_postm9_fix_diff: " .. tostring(label))
    end
  end
  return cond
end
local function eq(got, want, label)
  return verify(got == want, label .. " got=" .. tostring(got) ..
                " want=" .. tostring(want))
end
local function numfmt(v)
  if type(v) ~= "number" then return tostring(v) end
  if v ~= v then return "nan" end
  if v == math.huge then return "inf" end
  if v == -math.huge then return "-inf" end
  if v == 0 and 1 / v < 0 then return "-0" end
  return string.format("%.17g", v)
end
local function val_repr(v, seen)
  local t = type(v)
  if t == "number" then return numfmt(v)
  elseif t == "string" then return string.format("%q", v)
  elseif t == "nil" or t == "boolean" then return tostring(v)
  elseif t == "table" then
    seen = seen or {}
    if seen[v] then return "<cycle>" end
    seen[v] = true
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
      return tostring(a) < tostring(b)
    end)
    local p = {}
    for i = 1, #keys do
      local k = keys[i]
      p[#p + 1] = tostring(k) .. "=" .. val_repr(v[k], seen)
    end
    seen[v] = nil
    return "{" .. table.concat(p, ",") .. "}"
  elseif t == "function" then return "<function>"
  end
  return "<" .. t .. ">"
end
local function norm_err(e)
  e = tostring(e)
  e = e:gsub("^.-:%d+: ", "")
  return e
end
local function pack(...) return { n = select("#", ...), ... } end
local function call_sig(fn, ...)
  local r = pack(pcall(fn, ...))
  if not r[1] then return "err:" .. norm_err(r[2]) end
  local p = {}
  for i = 2, r.n do p[#p + 1] = val_repr(r[i]) end
  return "ok:" .. table.concat(p, "|")
end
local function fresh(src, tag)
  return assert(loadstring(src, "=" .. (tag or "postm9_diff")))()
end
local function oracle(src, tag)
  local f = fresh(src, tag)
  jitmod.off(f, true)
  return f
end
local function reset_hotcounts()
  if not jit_on then return end
  jitmod.off(); jitmod.on()
end
local function bench(name)
  local m = assert(loadfile("v3/bench/" .. name .. ".lua"))()
  if m.make_args then jitmod.off(m.make_args, true) end
  if m.expected then jitmod.off(m.expected, true) end
  return m
end
local function compile_accept(label, f)
  local ok, w, err = pcall(xi.jit.compile, f)
  verify(ok and w ~= nil and err == nil,
         label .. " compile accepted err=" .. tostring(err))
  return w
end
local function warm_trace(label, f, w, make_args)
  local tr, warm_ok, warm_err = 0, true, nil
  if jit_on and w then
    reset_hotcounts()
    local tries = 0
    while tries < 4096 and ju.funcinfo(f).trace == 0 do
      local a = make_args(tries)
      local r = pack(pcall(w, unpack_fn(a, 1, a.n or #a)))
      if not r[1] then warm_ok = false; warm_err = r[2]; break end
      tries = tries + 1
    end
    tr = ju.funcinfo(f).trace
  end
  verify(warm_ok, label .. " warm call ok err=" .. tostring(warm_err))
  verify((not jit_on) or (w == nil) or tr ~= 0,
         label .. " root trace attached or -joff")
  return tr
end

-- 1. CORE-03 known constant-lane branches: parser keeps 0/0 as DIV constants
-- while XI folding produces a concrete NaN cv; all four ordered operators must
-- follow LuaJIT paired-JMP unordered semantics for both branch choices.
local function known_src(op)
  return [[return function(n)
    local acc = 0
    local i = 1
    while i <= n do
      local z = 0 / 0
      local inf = 1 / 0
      local nz = -0.0
      local pz = 0.0
      if z ]] .. op .. [[ 1 then acc = acc + 1 else acc = acc + 2 end
      if 1 ]] .. op .. [[ z then acc = acc + 4 else acc = acc + 8 end
      if z ]] .. op .. [[ inf then acc = acc + 16 else acc = acc + 32 end
      if inf ]] .. op .. [[ z then acc = acc + 64 else acc = acc + 128 end
      if nz ]] .. op .. [[ pz then acc = acc + 256 else acc = acc + 512 end
      i = i + 1
    end
    return acc
  end]]
end
local ordered_ops = { "LT", "<", "LE", "<=", "GT", ">", "GE", ">=" }
for k = 1, #ordered_ops, 2 do
  local name, op = ordered_ops[k], ordered_ops[k + 1]
  local src = known_src(op)
  local of = oracle(src, "core03_known_oracle_" .. name)
  local want = of(7)
  local f = fresh(src, "core03_known_cand_" .. name)
  local w = compile_accept("core03_known_" .. name, f)
  warm_trace("core03_known_" .. name, f, w, function() return { 5 } end)
  if w then
    for _, n in ipairs({ 0, 1, 3, 11 }) do
      eq(call_sig(w, n), call_sig(of, n),
         "core03 known " .. name .. " n=" .. n)
    end
  end
end

-- 2. CORE-03 runtime lanes with concrete NaN/inf/zero/finite values passed
-- after trace build; oracle is independently JIT-disabled and fresh-loaded.
local function runtime_src(op)
  return [[return function(n, a, b)
    local acc = 0
    local i = 1
    while i <= n do
      if a ]] .. op .. [[ b then acc = acc + 1 else acc = acc + 2 end
      i = i + 1
    end
    return acc
  end]]
end
local n0 = 0 / 0
local inf = math.huge
local ninf = -math.huge
local runtime_cases = {
  { n0, 1 }, { 1, n0 }, { n0, n0 }, { n0, inf }, { inf, n0 },
  { n0, ninf }, { ninf, n0 }, { 0, 0 }, { -0.0, 0 }, { 0, -0.0 },
  { -0.0, -0.0 }, { 1, 2 }, { 2, 1 }, { 1, 1 }, { inf, 1 },
  { 1, inf }, { ninf, 1 }, { 1, ninf }, { inf, inf }, { inf, ninf },
  { ninf, inf }, { ninf, ninf }, { -1.5, 2.25 }, { 3.5, 3.5 },
}
for k = 1, #ordered_ops, 2 do
  local name, op = ordered_ops[k], ordered_ops[k + 1]
  local src = runtime_src(op)
  local of = oracle(src, "core03_runtime_oracle_" .. name)
  local f = fresh(src, "core03_runtime_cand_" .. name)
  local w = compile_accept("core03_runtime_" .. name, f)
  warm_trace("core03_runtime_" .. name, f, w, function()
    return { 4, n0, 1 }
  end)
  if w then
    for ci, c in ipairs(runtime_cases) do
      eq(call_sig(w, 3 + (ci % 3), c[1], c[2]),
         call_sig(of, 3 + (ci % 3), c[1], c[2]),
         "core03 runtime " .. name .. " case=" .. ci)
    end
    eq(call_sig(w, 3, "2", "10"), call_sig(of, 3, "2", "10"),
       "core03 runtime " .. name .. " string/string parity")
    eq(call_sig(w, 3, "2", 1), call_sig(of, 3, "2", 1),
       "core03 runtime " .. name .. " string/number error parity")
    eq(call_sig(w, 3, 1, "2"), call_sig(of, 3, 1, "2"),
       "core03 runtime " .. name .. " number/string error parity")
  end
end

-- 3. Default-build accepted smoke/no-hook guard expectation, M8 literal, and
-- M6 non-idempotent parameter-table store exact-once parity.
do
  local ma = bench("table_alloc_loop")
  local fa = ma.fn
  local d0, b0 = string.dump(fa), xi.dump(fa)
  local wa = compile_accept("default table_alloc_loop", fa)
  warm_trace("default table_alloc_loop", fa, wa, function()
    local a = ma.make_args(5); return a
  end)
  if wa then
    eq(wa(ma.make_args(1000)[1], ma.make_args(1000)[2]),
       ma.expected(1000), "default table_alloc_loop n=1000 exact")
    eq(wa(ma.make_args(2000)[1], ma.make_args(2000)[2]),
       ma.expected(2000), "default table_alloc_loop n=2000 exact")
  end
  eq(string.dump(fa), d0, "default table_alloc_loop dump stable")
  eq(xi.dump(fa), b0, "default table_alloc_loop blob stable")
  local trace_ok = true
  if jit_on and wa then
    local ti = ju.traceinfo(ju.funcinfo(fa).trace)
    trace_ok = type(ti) == "table" and type(ti.nins) == "number" and ti.nins > 0
  end
  verify((not jit_on) or wa == nil or trace_ok,
         "default table_alloc_loop trace IR exists or -joff")

  local ms = bench("table_store_loop")
  local fs = ms.fn
  local ws = compile_accept("default table_store_loop", fs)
  warm_trace("default table_store_loop", fs, ws, function()
    local a = ms.make_args(5); return a
  end)
  if ws then
    eq(ws(ms.make_args(1000)[1], ms.make_args(1000)[2]),
       ms.expected(1000), "default table_store_loop n=1000 exact")
  end

  local pstore_src = [[return function(t, n)
    local i = 1
    local acc = 0
    while i <= n do
      t.c = t.c + 1
      acc = acc + i
      i = i + 1
    end
    return acc, i
  end]]
  local pstore = fresh(pstore_src, "postm9_param_store")
  local wp = compile_accept("param store no-replay", pstore)
  if wp then
    local tw = { c = 0 }
    warm_trace("param store no-replay", pstore, wp, function()
      return { tw, 5 }
    end)
    local t1 = { c = 0 }
    local p1 = pack(pcall(wp, t1, 20))
    verify(p1[1] and p1[2] == 210 and p1[3] == 21,
           "param store no-replay first run exact")
    eq(t1.c, 20, "param store no-replay table exact after trace")
    local t2 = { c = 0 }
    local p2 = pack(pcall(wp, t2, 20))
    verify(p2[1] and p2[2] == 210 and p2[3] == 21,
           "param store no-replay second run exact")
    eq(t2.c, 20, "param store no-replay no duplicate/replay effects")
  end

  local bad_src = [[
local helper = function(x) return (x * 7 + 3) % 97 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = t[i] + 1
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc
end
return f]]
  local bad = fresh(bad_src, "postm9_m8_honest")
  local okc, wbad, err = pcall(xi.jit.compile, bad)
  verify(okc and wbad == nil and err == M8_ERR,
         "M8 honest reject literal stable err=" .. tostring(err))
end

if failures == 0 then
  print(string.format("PASS xi_ssa_postm9_fix_diff checks=%d digest=%08x",
                      checks, digest % 4294967296))
  os.exit(0)
else
  print(string.format("FAIL xi_ssa_postm9_fix_diff checks=%d failures=%d",
                      checks, failures))
  os.exit(1)
end
