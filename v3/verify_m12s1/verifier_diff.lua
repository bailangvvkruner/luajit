-- Verifier-owned M12-S1 independent differential test.
-- Default and -joff must produce byte-identical stdout. This is a verifier
-- test, not a W2 candidate self-test. It exercises the candidate opt-in entry
-- API (discovered fail-closed via v3/verify_m12s1/probe_lib.lua) against fresh
-- JIT-off bytecode oracle functions with identical source labels and call
-- sites: effect-once/deopt/error state, runtime mutations, CFG/returns,
-- hooks, negative surface, legacy v4/v5 non-activation, malformed metadata,
-- and deterministic randomized cases.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "../../v3/verify_m12s1/probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local jitmod = require("jit")
local function nojit(f)
  if type(f) == "function" then pcall(jitmod.off, f) end
  return f
end
local function fresh(label, src)
  local loader = loadstring or load
  local chunk, err = loader(src, "=" .. label)
  assert(chunk, tostring(err))
  return chunk()
end
local function pack(...)
  return { n = select("#", ...), ... }
end
local function pack_str(t, from)
  local parts = {}
  for i = from or 1, t.n do parts[#parts + 1] = L.stable(t[i], {}, 0) end
  return table.concat(parts, ",")
end
local function pcall_capture(f, ...)
  local r = pack(pcall(f, ...))
  if r[1] then
    return "OK:n=" .. tostring(r.n - 1) .. ":" .. pack_str(r, 2)
  end
  return "ERR:" .. L.norm_addr(r[2])
end
local failures, checks = 0, 0
local function ck(cond, msg)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL " .. tostring(msg))
  end
  return cond
end
local function expect(cond, name, detail)
  return ck(cond, name .. (detail and (" " .. tostring(detail)) or ""))
end

if not L.entry_api then
  print("FAIL missing M12-S1 opt-in entry API (api=" .. tostring(L.entry_api_name) .. ")")
  os.exit(1)
end

local function compile(f)
  local okc, res, cerr = L.compile_entry(f)
  return okc and res == f, cerr
end
local function oracle_of(src, label)
  local f, a, b = fresh(label, src)
  nojit(f)
  return f, a, b
end

-- 1. Effect then arithmetic guard failure: exact once + live state/table.
do
  local src = [[
local function f(t, x, y)
  local a = x + 1
  t[1] = t[1] + 1
  local b = a * 2 + y
  t[2] = t[2] + b
  return a, b, t[1], t[2]
end
return f
]]
  local f = fresh("diff_effect", src)
  local snap, i0 = string.dump(f), debug.getinfo(f, "S")
  local ok, err = compile(f)
  expect(ok, "effect_compile_identity", err)
  local i1 = debug.getinfo(f, "S")
  expect(i0.what == "Lua" and i1.what == "Lua" and
         i0.linedefined == i1.linedefined and
         i0.lastlinedefined == i1.lastlinedefined and
         snap == string.dump(f), "effect_compile_bytecode_debug_stable")
  local wt = { 10, 20 }
  local r1 = pack(f(wt, 1, 2))
  local bt = { 10, 20 }
  local bad = pcall_capture(f, bt, 1, "bad")
  local of = oracle_of(src, "diff_effect")
  local owt = { 10, 20 }
  local or1 = pack(of(owt, 1, 2))
  local obt = { 10, 20 }
  local obad = pcall_capture(of, obt, 1, "bad")
  expect(pack_str(r1, 1) == pack_str(or1, 1) and
         L.stable(wt, {}, 0) == L.stable(owt, {}, 0) and
         bad == obad and L.stable(bt, {}, 0) == L.stable(obt, {}, 0),
         "effect_deopt_oracle_parity", bad)
  expect(L.stable(bt, {}, 0) == "{1=11;2=20}", "effect_exactly_once_state",
         L.stable(bt, {}, 0))
end

-- 2. Runtime mutations after warm.
do
  local cases = {
    { name = "alias", src = [[
local function f(t, u, x)
  t[1] = t[1] + 1
  u[1] = u[1] + x
  return t[1], u[1]
end
return f
]],
      run = function(f)
        local tw, uw = { 10 }, { 20 }
        local w1, w2 = f(tw, uw, 2)
        local ta = { 10 }
        local a1, a2 = f(ta, ta, 3)
        return "w=" .. tostring(w1) .. "," .. tostring(w2) ..
               "|a=" .. tostring(a1) .. "," .. tostring(a2) ..
               "|ta=" .. L.stable(ta, {}, 0)
      end },
    { name = "metatable", src = [[
local function f(t, x)
  t[1] = t[1] + 1
  local v = (t[2] or 0) + x
  return v, t[1], t[2]
end
return f
]],
      run = function(f)
        local tw = { 10, 5 }
        local w = pack(f(tw, 2))
        local calls = 0
        local tm = setmetatable({ 10 }, {
          __index = function(t, k)
            calls = calls + 1
            if k == 2 then return 40 end
          end
        })
        local m = pack(f(tm, 2))
        return "w=" .. pack_str(w, 1) .. "|m=" .. pack_str(m, 1) ..
               "|calls=" .. tostring(calls) .. "|tm=" .. L.stable(tm, {}, 0)
      end },
    { name = "key_type", src = [[
local function f(t, k, x)
  local a = t[k]
  t[k] = (a or 0) + x
  return t[k], t[1]
end
return f
]],
      run = function(f)
        local tw = { 10 }
        local w = pcall_capture(f, tw, 1, 2)
        local tb = { bad = 7 }
        local b = pcall_capture(f, tb, "bad", 3)
        return "w=" .. w .. "|wt=" .. L.stable(tw, {}, 0) ..
               "|b=" .. b .. "|bt=" .. L.stable(tb, {}, 0)
      end },
    { name = "capacity", src = [[
local function f(t, x)
  t[1] = t[1] + 1
  local v = t[8] or 0
  t[8] = v + x
  return t[1], t[8]
end
return f
]],
      run = function(f)
        local tw = { 1, 2, 3, 4, 5, 6, 7, 10 }
        local w = pack(f(tw, 2))
        local tb = { 10 }
        local b = pack(f(tb, 3))
        return "w=" .. pack_str(w, 1) .. "|wt=" .. L.stable(tw, {}, 0) ..
               "|b=" .. pack_str(b, 1) .. "|bt=" .. L.stable(tb, {}, 0)
      end },
    { name = "param_string", src = [[
local function f(t, x)
  local a = x + 1
  t[1] = t[1] + a
  return a, t[1]
end
return f
]],
      run = function(f)
        local tw = { 10 }
        local w = pcall_capture(f, tw, 1)
        local tb = { 10 }
        local b = pcall_capture(f, tb, "bad")
        return "w=" .. w .. "|wt=" .. L.stable(tw, {}, 0) ..
               "|b=" .. b .. "|bt=" .. L.stable(tb, {}, 0)
      end },
  }
  for i = 1, #cases do
    local c = cases[i]
    local label = "diff_mut_" .. c.name
    local f = fresh(label, c.src)
    local ok, err = compile(f)
    expect(ok, "mutation_compile_" .. c.name, err)
    local got = c.run(f)
    local of = oracle_of(c.src, label)
    local want = c.run(of)
    expect(got == want, "mutation_oracle_parity_" .. c.name, got)
  end
end

-- 3. Whole-function CFG, missing/extra args, multi-return, early returns.
do
  local src = [[
local function f(a, b, c, d)
  if a == nil then return -1, -2, -3 end
  local x = a + 1
  if b == nil then return x, 0 end
  local y = x + b * 2
  if c == nil then return y end
  local z = y - c
  if d == nil then return z, x, y end
  return z + d, x, y, z
end
return f
]]
  local f = fresh("diff_cfg_args", src)
  local ok, err = compile(f)
  expect(ok, "cfg_compile_identity", err)
  local plans = {
    { 0 }, { 4 }, { 4, 3 }, { 4, 3, 2 }, { 4, 3, 2, 10 },
    { 4, 3, 2, 10, 99, 100 }, { -3, 4, -5, 6 }, { 0, 0, 0, 0 },
  }
  local of = oracle_of(src, "diff_cfg_args")
  for i = 1, #plans do
    local p = plans[i]
    local got = pcall_capture(f, p[1], p[2], p[3], p[4], p[5], p[6])
    local want = pcall_capture(of, p[1], p[2], p[3], p[4], p[5], p[6])
    expect(got == want, "cfg_args_plan_" .. i, got)
  end
  local lsrc = [[
local function f(t, n, mode)
  if mode == 0 then return 0, 10 end
  local i = 1
  local acc = 0
  if mode == 1 then
    while i <= n do
      t[1] = t[1] + i
      acc = acc + i * 2
      if i == 3 then return acc, i, t[1] end
      i = i + 1
    end
    return -acc, n, t[1]
  else
    while i <= n do
      t[2] = t[2] + 1
      acc = acc - i
      i = i + 1
    end
    return acc, t[2], i
  end
end
return f
]]
  local lf = fresh("diff_cfg_loop", lsrc)
  local lok, lerr = compile(lf)
  expect(lok, "cfg_loop_compile_identity", lerr)
  local lo = oracle_of(lsrc, "diff_cfg_loop")
  local run_loop = function(g)
    local parts = {}
    local function one(name, t, n, mode)
      local r = pcall_capture(g, t, n, mode)
      parts[#parts + 1] = name .. "=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end
    one("m0", { 1, 2 }, 9, 0)
    one("early", { 0, 0 }, 5, 1)
    one("end", { 0, 0 }, 2, 1)
    one("else", { 0, 0 }, 4, 2)
    one("nil", { 3, 4 }, 0, nil)
    return table.concat(parts, "|")
  end
  expect(run_loop(lf) == run_loop(lo), "cfg_loop_branch_oracle_parity")
end

-- 4. Active line/count hooks decline before effect and match oracle events.
do
  local src = [[
local function f(t, n, x)
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    local y = i * 2 + x
    acc = acc + y
    if i == n then t[2] = t[2] + acc end
    i = i + 1
  end
  return acc, t[1], t[2]
end
return f
]]
  local f = fresh("diff_hooks", src)
  local ok, err = compile(f)
  expect(ok, "hooks_compile_identity", err)
  local o = oracle_of(src, "diff_hooks")
  local function run_hook(g, count, kind, limit)
    local t = { 0, 0 }
    local hits, lines = 0, {}
    local function h(ev, line)
      hits = hits + 1
      if kind == "line" and hits <= 100 then
        lines[#lines + 1] = tostring(line)
      end
    end
    if kind == "line" then
      debug.sethook(h, "l", 0)
    else
      debug.sethook(h, "", count)
    end
    local r = pcall_capture(g, t, 4, 3)
    debug.sethook()
    return "r=" .. r .. "|t=" .. L.stable(t, {}, 0) ..
           "|hits=" .. tostring(hits) .. "|lines=" .. table.concat(lines, ",")
  end
  expect(run_hook(f, 0, "line", 100) == run_hook(o, 0, "line", 100),
         "hooks_line_events_parity")
  expect(run_hook(f, 1, "count", 100) == run_hook(o, 1, "count", 100),
         "hooks_count1_parity")
  expect(run_hook(f, 7, "count", 100) == run_hook(o, 7, "count", 100),
         "hooks_count7_parity")
  local function run_hook_err(g)
    local t = { 0, 0 }
    local seen, hits = 0, 0
    local function h()
      hits = hits + 1
      seen = seen + 1
      if seen == 5 then
        debug.sethook()
        error("diff_hookstop")
      end
    end
    local function handler(e)
      return tostring(e) .. "||" .. L.norm_addr(debug.traceback("", 1))
    end
    debug.sethook(h, "l", 0)
    local okk, out = xpcall(function() return g(t, 5, 2) end, handler)
    debug.sethook()
    return "ok=" .. tostring(okk) .. "|hits=" .. tostring(hits) ..
           "|out=" .. (okk and L.stable(out, {}, 0) or L.norm_addr(out)) ..
           "|t=" .. L.stable(t, {}, 0)
  end
  expect(run_hook_err(f) == run_hook_err(o), "hooks_error_traceback_parity")
end

-- 5. Negative surface: pre-effect reject with oracle behavior.
do
  local cases = {
    { name = "call", src = [[
local function helper(x) return x + 1 end
local function f(t, x)
  t[1] = t[1] + 1
  return helper(x), t[1]
end
return f
]], run = function(g)
      local t = { 10 }
      return pcall_capture(g, t, 5) .. "|t=" .. L.stable(t, {}, 0)
    end, want = "OK:n=2:6,11|t={1=11}" },
    { name = "vararg", src = [[
local function f(t, ...)
  local a, b = ...
  t[1] = t[1] + 1
  return a, b, t[1]
end
return f
]], run = function(g)
      local t = { 10 }
      return pcall_capture(g, t, 1, 2) .. "|t=" .. L.stable(t, {}, 0)
    end, want = "OK:n=3:1,2,11|t={1=11}" },
    { name = "upval_write", src = [[
local up = 5
local function f(t, x)
  up = up + x
  t[1] = t[1] + 1
  return up, t[1]
end
return f, function() return up end
]], run = function(v)
      local t = { 10 }
      return pcall_capture(v[1], t, 3) .. "|t=" .. L.stable(t, {}, 0) ..
             "|up=" .. tostring(v[2]())
    end, want = "OK:n=2:8,11|t={1=11}|up=8" },
    { name = "global_write", src = [[
DIFF_M12S1_G = 10
local function f(t, x)
  DIFF_M12S1_G = DIFF_M12S1_G + x
  t[1] = t[1] + 1
  return DIFF_M12S1_G, t[1]
end
return f
]], run = function(g)
      local t = { 10 }
      local r = pcall_capture(g, t, 4)
      local gv = rawget(_G, "DIFF_M12S1_G")
      rawset(_G, "DIFF_M12S1_G", nil)
      return r .. "|t=" .. L.stable(t, {}, 0) .. "|g=" .. tostring(gv)
    end, want = "OK:n=2:14,11|t={1=11}|g=14" },
    { name = "cat", src = [[
local function f(t, x)
  t[1] = t[1] + 1
  local s = "pre_" .. x
  return s, t[1]
end
return f
]], run = function(g)
      local t = { 10 }
      return pcall_capture(g, t, "ok") .. "|t=" .. L.stable(t, {}, 0)
    end, want = 'OK:n=2:"pre_ok",11|t={1=11}' },
    { name = "len", src = [[
local function f(t, x)
  t[1] = t[1] + 1
  local n = #x
  return n, t[1]
end
return f
]], run = function(g)
      local t = { 10 }
      return pcall_capture(g, t, "abcd") .. "|t=" .. L.stable(t, {}, 0)
    end, want = "OK:n=2:4,11|t={1=11}" },
    { name = "ffi", src = [[
local ffi = require("ffi")
local function f(t, x)
  t[1] = t[1] + 1
  local c = ffi.new("int", x)
  return c, t[1]
end
return f
]], run = function(g)
      local t = { 10 }
      return pcall_capture(g, t, 7) .. "|t=" .. L.stable(t, {}, 0)
    end, want = "OK:n=2:<cdata>,11|t={1=11}" },
    { name = "yield", src = [[
local function f(t, x)
  t[1] = t[1] + 1
  coroutine.yield(x)
  return t[1]
end
return f
]], run = function(g)
      local t = { 10 }
      local r = pcall_capture(g, t, 7)
      return r .. "|t=" .. L.stable(t, {}, 0)
    end, prefix = "ERR:", extra = "|t={1=11}" },
    { name = "numeric_for", src = [[
local function f(t, x)
  t[1] = t[1] + 1
  local s = 0
  for i = 1, x do s = s + i end
  return s, t[1]
end
return f
]], run = function(g)
      local t = { 10 }
      return pcall_capture(g, t, 4) .. "|t=" .. L.stable(t, {}, 0)
    end, want = "OK:n=2:10,11|t={1=11}" },
    { name = "error", src = [[
local function f(t, x)
  t[1] = t[1] + 1
  error("diff_explicit_error_" .. tostring(x))
end
return f
]], run = function(g)
      local t = { 10 }
      return pcall_capture(g, t, 7) .. "|t=" .. L.stable(t, {}, 0)
    end, prefix = "ERR:", extra = "|t={1=11}" },
  }
  for i = 1, #cases do
    local c = cases[i]
    local label = "diff_neg_" .. c.name
    local vals = pack(fresh(label, c.src))
    local okc, _res, cerr = L.compile_entry(vals[1])
    expect(okc == false and L.is_reject_error(cerr),
           "negative_reject_" .. c.name, tostring(cerr))
    local got = c.run(vals.n > 1 and vals or vals[1])
    local ovals = pack(fresh(label, c.src))
    nojit(ovals[1])
    local want = c.run(ovals.n > 1 and ovals or ovals[1])
    expect(got == want, "negative_oracle_parity_" .. c.name, got)
    if c.want then expect(got == c.want, "negative_exact_" .. c.name, got) end
    if c.prefix then
      expect(got:sub(1, #c.prefix) == c.prefix and
             got:find(c.extra, 1, true) ~= nil,
             "negative_prefix_" .. c.name, got)
    end
  end
end

-- 6. Legacy v4/v5 blobs remain byte-compatible and cannot activate entry.
do
  local src = [[
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    acc = acc + i
    i = i + 1
  end
  return acc, t[1], i
end
return f
]]
  local f = fresh("diff_v4", src)
  local okw, wrap, werr = pcall(L.xi.compile, f)
  expect(okw and type(wrap) == "function", "legacy_v4_compile", werr)
  local blob, derr = L.xi.dump(f)
  expect(type(blob) == "string" and #blob > 48, "legacy_v4_dump", derr)
  expect(blob:sub(1, 4) == "XIB1" and blob:byte(5) == 2 and blob:byte(9) == 4,
         "legacy_v4_header_unchanged")
  local g = fresh("diff_v4_g", src)
  local okp, rp, perr = pcall(L.xi.preload, g, blob)
  expect(okp and rp == true, "legacy_v4_preload", perr)
  local run_v4 = function(fn)
    local t1 = { 0 }
    local a1, b1, c1 = fn(t1, 4)
    return tostring(a1) .. "," .. tostring(b1) .. "," .. tostring(c1) ..
           "|" .. L.stable(t1, {}, 0)
  end
  local of = oracle_of(src, "diff_v4")
  expect(run_v4(g) == run_v4(of), "legacy_v4_preloaded_semantics")
  local gt = fresh("diff_v4_malformed", src)
  local d0 = string.dump(gt)
  local okb, rb, eb = pcall(L.xi.preload, gt, blob:sub(1, #blob - 1))
  expect(okb and rb == nil and type(eb) == "string" and #eb > 0 and
         string.dump(gt) == d0, "legacy_v4_malformed_rejected", eb)
  expect(run_v4(gt) == run_v4(of), "legacy_v4_malformed_semantics_unchanged")
end
do
  local src = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, i
end
return f
]]
  local f = fresh("diff_v5", src)
  local okc, res, cerr = pcall(L.xi_jit.compile_callframe, f)
  expect(okc and (res == f or res == true), "legacy_v5_compile_callframe", cerr)
  local blob, derr = L.xi.dump(f)
  expect(type(blob) == "string" and blob:sub(1, 4) == "XIB1" and
         blob:byte(5) == 3 and blob:byte(9) == 5,
         "legacy_v5_header_unchanged", derr)
  local g = fresh("diff_v5_g", src)
  local okp, rp, perr = pcall(L.xi_jit.preload_callframe, g, blob)
  expect(okp and (rp == true or rp == g), "legacy_v5_preload",
         tostring(perr))
  local of = oracle_of(src, "diff_v5")
  expect(tostring(g(10)) == tostring(of(10)) and
         tostring(g(100)) == tostring(of(100)),
         "legacy_v5_preloaded_semantics")
  local gt = fresh("diff_v5_malformed", src)
  local okb, rb, eb = pcall(L.xi_jit.preload_callframe, gt, blob:sub(1, #blob - 1))
  expect(okb and rb == nil and type(eb) == "string" and #eb > 0,
         "legacy_v5_malformed_rejected", eb)
end

-- 7. Deterministic randomized subset differential (8 conservative cases).
do
  local seed = 424242
  local function rnd(mod)
    seed = (seed * 48271) % 2147483647
    return math.floor(seed / 65536) % mod + 1
  end
  local function op(k)
    if k == 1 then return "+" elseif k == 2 then return "-" else return "*" end
  end
  local rand_count = 0
  for idx = 1, 8 do
    local c1, c2, c3 = rnd(7), rnd(5), rnd(9)
    local m0 = rnd(3)
    local m1 = m0 + 3
    local k = rnd(4)
    local o1, o2 = op(rnd(3)), op(rnd(3))
    local src = string.format([[
local function f(t, u, a, b, n, mode)
  local i = 1
  local acc = 0
  local p = %d
  local q = %d
  if mode == %d then return p, q end
  while i <= n do
    t[1] = t[1] + 1
    local v = i * b + p
    if i == %d then p = p + %d; q = q - %d end
    t[2] = t[2] %s (v %s q)
    u[1] = u[1] + p
    if mode == %d and i == %d then return acc, t[1], u[1] end
    acc = acc %s v
    i = i + 1
  end
  return acc, t[1], t[2], u[1], p, q, i
end
return f
]], c1, c2, m0, k, c3, c2, o1, o2, m1, k, o1)
    local label = "diff_rand_" .. idx
    local f = fresh(label, src)
    local ok, err = compile(f)
    expect(ok, "random_compile_" .. idx, err)
    local of = oracle_of(src, label)
    local function run(g, variant)
      local base = idx * 13
      local t = { base + 1, base + 2, base + 3, base + 4 }
      local u = { base + 11, base + 12, base + 13, base + 14 }
      local tu = variant == 3 and t or u
      local b = c2
      if variant == 4 then b = nil elseif variant == 5 then b = "bad" end
      local mode = variant == 2 and m0 or (variant == 6 and m1 or 7)
      local n = variant == 6 and (k + 1) or 4
      local r
      if variant == 1 then
        r = pcall_capture(g, t, tu, c1, b, n, mode, "extra", 99)
      else
        r = pcall_capture(g, t, tu, c1, b, n, mode)
      end
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0) ..
             "|u=" .. L.stable(tu, {}, 0)
    end
    for v = 1, 6 do
      local got = run(f, v)
      local want = run(of, v)
      expect(got == want, "random_parity_" .. idx .. "_" .. v)
    end
    rand_count = rand_count + 1
  end
  expect(rand_count == 8, "random_case_count", rand_count)
end

-- 8. Debug/traceback no wrapper C frame on post-effect error parity.
do
  local src = [[
local function f(t, x, y)
  local a = x + 1
  t[1] = t[1] + 1
  local b = a * 2 + y
  t[2] = t[2] + b
  return a, b, t[1], t[2]
end
return f
]]
  local f = fresh("diff_frame", src)
  local ok, err = compile(f)
  expect(ok, "frame_compile_identity", err)
  local of = oracle_of(src, "diff_frame")
  local function run(g)
    local t = { 10, 20 }
    local frames = {}
    local handler = function(e)
      for lvl = 1, 12 do
        local di = debug.getinfo(lvl, "S")
        if not di then break end
        frames[#frames + 1] = (di.what or "?") .. ":" ..
          tostring(di.linedefined or -1)
      end
      return tostring(e) .. "||" .. L.norm_addr(debug.traceback("", 1))
    end
    local okk, out = xpcall(function() return g(t, 3, "bad") end, handler)
    return "ok=" .. tostring(okk) .. "|out=" .. L.norm_addr(out) ..
           "|t=" .. L.stable(t, {}, 0) ..
           "|frames=" .. table.concat(frames, ",")
  end
  expect(run(f) == run(of), "frame_traceback_oracle_parity")
end

-- 9. M12-S1 string constants, primitive/string equality and relational
-- oracle parity, including mixed-type pre-effect errors.
do
  local sc_src = [[
local function f(x, y)
  local c = "hello"
  local eq = x == y
  local ne = x ~= y
  return c, eq, ne
end
return f
]]
  local sc = fresh("diff_s2_strconst", sc_src)
  local oksc, errsc = compile(sc)
  expect(oksc, "s2_string_const_compile_identity", errsc)
  local osc = oracle_of(sc_src, "diff_s2_strconst")
  local pairs_sc = { { "x", "x" }, { "x", "y" }, { "x", 1 },
                     { 1, 1.0 }, { true, false }, { nil, nil } }
  for i = 1, #pairs_sc do
    local a, b = pairs_sc[i][1], pairs_sc[i][2]
    local got = pcall_capture(sc, a, b)
    local want = pcall_capture(osc, a, b)
    expect(got == want, "s2_string_const_eq_parity_" .. i, got)
  end
  local rel_src = [[
local function f(a, b)
  return a < b, a <= b, a > b, a >= b
end
return f
]]
  local rf = fresh("diff_s2_rel", rel_src)
  local okr, errr = compile(rf)
  expect(okr, "s2_rel_compile_identity", errr)
  local orf = oracle_of(rel_src, "diff_s2_rel")
  local rels = { { "abc", "abd" }, { "abc", "abc" }, { "b", "a" },
                 { "10", "2" }, { 1, 2 }, { "a", 1 } }
  for i = 1, #rels do
    local got = pcall_capture(rf, rels[i][1], rels[i][2])
    local want = pcall_capture(orf, rels[i][1], rels[i][2])
    expect(got == want, "s2_string_rel_parity_" .. i, got)
  end
  local ltc_src = [[
local function f(x) return "abc" < x end
return f
]]
  local lf = fresh("diff_s2_relconst", ltc_src)
  local okl, errl = compile(lf)
  expect(okl, "s2_relconst_compile_identity", errl)
  local olf = oracle_of(ltc_src, "diff_s2_relconst")
  for _, x in ipairs({ "abd", "abc", "a", "zzz" }) do
    expect(pcall_capture(lf, x) == pcall_capture(olf, x),
           "s2_relconst_parity_" .. x)
  end
  expect(pcall_capture(lf, 5) == pcall_capture(olf, 5),
         "s2_relconst_mixed_error_parity")
end

-- 10. M12-S1 fixed/dynamic string-key table reads/stores, after-effect
-- deopt, missing slot, metatable and capacity fallbacks, exact-once parity.
do
  local src = [[
local function f(t, k, v)
  local a = t.foo
  t.foo = a + 1
  t[k] = t.foo + v
  return t.foo, t[k]
end
return f
]]
  local f = fresh("diff_s2_table", src)
  local ok, err = compile(f)
  expect(ok, "s2_table_compile_identity", err)
  local of = oracle_of(src, "diff_s2_table")
  local descs = { "existing", "newslot", "metatable", "boolvalue", "alias" }
  for di, kind in ipairs(descs) do
    local function mk()
      local t = { foo = 1, bar = 4 }
      if kind == "metatable" then
        setmetatable(t, { __index = function() return 7 end,
                          __newindex = function() error("no newindex") end })
      elseif kind == "newslot" then
        t = { foo = 2 }
      end
      return t
    end
    local function run(g)
      local t = mk()
      local k = kind == "newslot" and "newkey" or "bar"
      local v = kind == "boolvalue" and true or 3
      local r = pcall_capture(g, t, k, v)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    end
    expect(run(f) == run(of), "s2_table_oracle_parity_" .. kind)
  end
  local t_once = { foo = 1 }
  local r1 = f(t_once, "bar", 3)
  expect(r1 == 2 and t_once.foo == 2 and t_once.bar == 5,
         "s2_fixed_dynamic_exact_once_state", L.stable(t_once, {}, 0))
end

-- 11. M12-S1 read-only GETUPVAL live mutation and nested table read parity.
-- f only reads upvalues u/n/t and reads t.foo/t.bar with TGETS; mutation is
-- performed outside the opted-in function so GETUPVAL remains read-only.
do
  local src = [[
local u = "hello"
local n = 7
local t = { foo = 8, bar = 9 }
local function f(x, y)
  local eq = x == u
  local lt = u < y
  local nv = n + t.foo
  return eq, lt, nv, t.bar
end
local function setn(v) n = v; t.foo = v end
return f, setn, t
]]
  local f, setn, _ = fresh("diff_s2_upval", src)
  local ok, err = compile(f)
  expect(ok, "s2_upval_compile_identity", err)
  local of, osetn, _ = oracle_of(src, "diff_s2_upval")
  local function run(g, setter)
    local a = pcall_capture(g, "hello", "hellp")
    local b = pcall_capture(g, "hello", "a")
    setter(20)
    local c = pcall_capture(g, "nope", "hellp")
    return a .. "|" .. b .. "|" .. c
  end
  expect(run(f, setn) == run(of, osetn), "s2_upval_live_mutation_oracle_parity")
end

-- 12. M12-S1 TNEW/TDUP allocation and raw table growth/store differential.
do
  local src = [[
local function f(t, k, x, y)
  local a = { x, y }
  local b = { foo = x, bar = y }
  local c = { 1, 2, foo = "z" }
  local d = { 3, 4, bar = "y" }
  c[1] = x
  d.foo = y
  t[k] = a
  t.newkey = b
  t.cslot = c
  t.dslot = d
  t[1] = t[1] + x
  return a[1], a[2], b.foo, b.bar, t[k], t.newkey, t.cslot, t.dslot,
         t[1], c[1], d.foo
end
return f
]]
  local function run_alloc(g, k, x, y)
    local t = { 10 }
    local r = pack(pcall(g, t, k, x, y))
    return pack_str(r, 2) .. "|t=" .. L.stable(t, {}, 0)
  end
  local cases = { { "new", 3, 4 }, { 2, 5, 6 }, { "growkey", 8, 9 } }
  for i = 1, #cases do
    local cse = cases[i]
    local label = "diff_alloc_" .. tostring(cse[1])
    local f = fresh(label, src)
    local ok, err = compile(f)
    expect(ok, "alloc_compile_identity_" .. tostring(cse[1]), err)
    local of = oracle_of(src, label)
    local got = run_alloc(f, cse[1], cse[2], cse[3])
    local want = run_alloc(of, cse[1], cse[2], cse[3])
    expect(got == want, "alloc_oracle_parity_" .. tostring(cse[1]), got)
  end
  local f = fresh("diff_alloc_fresh", src)
  local ok, err = compile(f)
  expect(ok, "alloc_fresh_compile_identity", err)
  if ok then
    local of = oracle_of(src, "diff_alloc_fresh")
    local t1 = { 1 }
    local r1 = pack(f(t1, "k1", 7, 8))
    local t2 = { 1 }
    local r2 = pack(f(t2, "k2", 9, 10))
    local o1 = pack(of({ 1 }, "k1", 7, 8))
    local o2 = pack(of({ 1 }, "k2", 9, 10))
    expect(r1.n == 11 and r2.n == 11, "alloc_fresh_return_arity",
           tostring(r1.n) .. "/" .. tostring(r2.n))
    if r1.n == 11 and r2.n == 11 then
      expect(pack_str(r1, 1) == pack_str(o1, 1), "alloc_fresh_result1_oracle")
      expect(pack_str(r2, 1) == pack_str(o2, 1), "alloc_fresh_result2_oracle")
      expect(r1[5] ~= r2[5] and r1[6] ~= r2[6] and
             r1[7] ~= r2[7] and r1[8] ~= r2[8],
             "alloc_fresh_table_identity_distinct")
      expect(t1.k1 == r1[5] and t1.newkey == r1[6] and
             t1.cslot == r1[7] and t1.dslot == r1[8] and
             t2.k2 == r2[5] and t2.newkey == r2[6] and
             t2.cslot == r2[7] and t2.dslot == r2[8],
             "alloc_raw_store_visible_caller")
      expect(r1[9] == 8 and r2[9] == 10 and
             r1[10] == 7 and r2[10] == 9 and
             r1[11] == 8 and r2[11] == 10,
             "alloc_fresh_nested_slot_values")
      expect(t1.cslot.foo == "z" and t2.cslot.foo == "z" and
             t1.dslot.bar == "y" and t2.dslot.bar == "y" and
             t1.cslot[1] == 7 and t2.cslot[1] == 9,
             "alloc_fresh_tdup_template_nonshared")
    end
  end
end

if failures ~= 0 then
  print("FAIL M12S1_DIFF failures=" .. tostring(failures) .. " checks=" .. tostring(checks))
  os.exit(1)
end
print("M12S1_DIFF_OK checks=" .. tostring(checks) ..
      " random=8 neg=10 legacy_v4=1 legacy_v5=1 s2_string=1 s2_table=1 s2_upval=1 alloc=1")
os.exit(0)
