-- W2 candidate test for XI-SSA M10: bounded #2 call-frame / helper-call
-- prototype slice via official recorder bridge. Default and -joff modes run
-- the same deterministic checks and print identical stdout on success.
--
-- Scope: opt-in xi.jit.compile_callframe(f) returning the original caller
-- function (no wrapper/hidden C frame), v5 LXIR / XIB1 format 3 call-site
-- sidecar dump+attach roundtrip, legacy APIs reject v5 sidecars, explicit
-- pre-effect reject map for unsupported shapes (with zero effects), accepted
-- pure-numeric caller + verified one-effect Lua callee with identity and
-- effect-once/no-replay checks, runtime metatable guard behavior, legacy v4
-- format-2 serialization unchanged, and M2/legacy entry rejection.
-- This is a W2 implementation test, not an independent proof.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")
local jit_on = jitmod.status()

if debug.getinfo(1, "f").func then
  jitmod.off(debug.getinfo(1, "f").func)
end
local function nojit(f)
  if type(f) == "function" then pcall(jitmod.off, f) end
  return f
end
nojit(require)
nojit(xi)
nojit(ju)

local checks, failures = 0, 0
local function ck(cond, msg)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL " .. tostring(msg))
  end
  return cond
end
nojit(ck)
local function eq(got, want, msg)
  return ck(got == want, msg .. ": got=" .. tostring(got) ..
                           " want=" .. tostring(want))
end
nojit(eq)

local function fresh(src, name)
  local f, err = loadstring(src, "=" .. (name or "m10_fixture"))
  assert(f, tostring(err))
  return f()
end
nojit(fresh)

local function u32(s, o)
  local a, b, c, d = s:byte(o + 1, o + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end
nojit(u32)

local function blob_header(s)
  if type(s) ~= "string" or #s < 48 then return nil end
  return {
    magic = s:sub(1, 4),
    format = u32(s, 4),
    version = u32(s, 8),
    flags = u32(s, 36),
    size = #s,
  }
end
nojit(blob_header)

local function contains(s, pat)
  return type(s) == "string" and s:find(pat, 1, true) ~= nil
end
nojit(contains)

local function raw_bytes_snapshot(fn)
  local t = {}
  local n = ju.funcinfo(fn).bytecodes
  for pc = 0, n - 1 do t[pc + 1] = ju.funcbc(fn, pc) end
  return t
end
nojit(raw_bytes_snapshot)

local function raw_bytes_equal(fn, snap)
  local n = ju.funcinfo(fn).bytecodes
  if n ~= #snap then return false end
  for pc = 0, n - 1 do
    if ju.funcbc(fn, pc) ~= snap[pc + 1] then return false end
  end
  return true
end
nojit(raw_bytes_equal)

local function vm_clean(v)
  return v.abort == 0 and v.black == 0 and v.penalty == 0
end
nojit(vm_clean)

local function m2_clean(d)
  return d.midfallbacks == 0 and d.xi_insns == 0 and d.executed == 0
end
nojit(m2_clean)

local function get_vm()
  local raw = ju.vmstats({ objects = false })
  local j = raw.jit or {}
  return {
    trace_count = j.trace_count or 0,
    abort = j.abort_count or 0,
    black = j.blacklist_count or 0,
    penalty = j.penalty_active or 0,
  }
end
nojit(get_vm)

local function delta(a, b)
  local r = {}
  for k, v in pairs(a) do r[k] = v - (b[k] or 0) end
  return r
end
nojit(delta)

local function get_m2()
  local s = xi.stats()
  return {
    compiled = s.compiled or 0, rejected = s.rejected or 0,
    fallbacks = s.fallbacks or 0, midfallbacks = s.midfallbacks or 0,
    deopts = s.deopts or 0, executed = s.executed or 0,
    reused = s.reused or 0, xi_insns = s.xi_insns or 0,
  }
end
nojit(get_m2)

local function reset_stats()
  pcall(xi.statsreset)
  pcall(xi.jit.statsreset)
  if ju.statsreset then pcall(ju.statsreset) end
end
nojit(reset_stats)

local function reset_jit()
  pcall(jitmod.off)
  if jitmod.flush then pcall(jitmod.flush) end
  reset_stats()
  pcall(collectgarbage, "collect")
  if jit_on then pcall(jitmod.on) end
end
nojit(reset_jit)

-- 0. Public verify self-test remains healthy.
ck(xi._verify_selftest() == true, "xi._verify_selftest")

-- Shared accepted sources.
local SRC_PURE_NUM = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc
end
return f
]]

local SRC_CALLEE_TSTORE = [[
local function helper(x) return x + 1 end
local function f(n)
  local t = { 0 }
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, t[1]
end
return f
]]

local SRC_V4 = [[
local function f(t, n)
  local i = 1
  while i <= n do
    t[i] = t[i] + 1
    i = i + 1
  end
  return t[1], t[n]
end
return f
]]

-- 1. Accepted pure-numeric caller + pure callee: identity, semantics, trace.
do
  reset_jit()
  local f = fresh(SRC_PURE_NUM, "m10_pure")
  local oracle_f = fresh(SRC_PURE_NUM, "m10_pure_oracle")
  nojit(oracle_f)
  local want1000 = oracle_f(1000)
  local snap = raw_bytes_snapshot(f)
  local dump0 = string.dump(f)
  local info0 = debug.getinfo(f, "S")
  reset_stats()
  local c0, v0 = get_m2(), get_vm()
  local res, err = xi.jit.compile_callframe(f)
  local d0, vm0 = delta(get_m2(), c0), delta(get_vm(), v0)
  eq(res, f, "pure_num compile_callframe identity")
  eq(err, nil, "pure_num compile_callframe no error")
  eq(xi.jit.stats().last_reject_token, 0, "pure_num compile reject token 0")
  ck(raw_bytes_equal(f, snap), "pure_num bytecode unchanged after compile")
  eq(debug.getinfo(f, "S").what, "Lua", "pure_num debug what Lua")
  eq(string.dump(f), dump0, "pure_num Lua bytecode dump unchanged")
  local r1 = f(1000)
  eq(r1, want1000, "pure_num run n=1000 matches oracle")
  eq(r1, 47965, "pure_num n=1000 exact value")
  ck(m2_clean(d0), "pure_num compile has no M2 execution/fallback")
  local js = xi.jit.stats()
  local tr = ju.funcinfo(f).trace
  if jit_on then
    ck(tr ~= 0, "pure_num default lane trace built")
    ck(js.trace_built >= 1, "pure_num trace_built counted")
    ck(js.callframe_trace_built >= 1, "pure_num callframe trace counted")
    eq(js.callframe_trace_aborts, 0, "pure_num no callframe abort")
  else
    eq(tr, 0, "pure_num joff lane no trace")
    eq(js.trace_built, 0, "pure_num joff trace_built 0")
  end
  local vm1 = get_vm()
  ck(vm_clean(vm1), "pure_num no abort/blacklist/penalty")
end

-- 2. Accepted caller + verified callee with one raw table store effect:
-- effect once per call, identity, no replay, trace on default lane.
do
  reset_jit()
  local f = fresh(SRC_CALLEE_TSTORE, "m10_callee_tstore")
  local oracle_f = fresh(SRC_CALLEE_TSTORE, "m10_callee_tstore_oracle")
  nojit(oracle_f)
  local want, want_t1 = oracle_f(300)
  eq(want, 45450, "owned_tstore oracle n=300 acc exact")
  eq(want_t1, 300, "owned_tstore oracle t[1] exact")
  local snap = raw_bytes_snapshot(f)
  local info0 = debug.getinfo(f, "S")
  reset_stats()
  local c0, v0 = get_m2(), get_vm()
  local res, err = xi.jit.compile_callframe(f)
  eq(res, f, "callee_tstore compile_callframe identity")
  eq(err, nil, "callee_tstore compile no error")
  ck(raw_bytes_equal(f, snap), "callee_tstore bytecode unchanged")
  eq(debug.getinfo(f, "S").linedefined, info0.linedefined,
     "callee_tstore debug linedefined unchanged")
  local r1, t1 = f(300)
  local d = delta(get_m2(), c0)
  local vmd = delta(get_vm(), v0)
  eq(r1, want, "owned_tstore n=300 acc matches oracle")
  eq(t1, want_t1, "owned_tstore effect applied exactly 300 times")
  ck(m2_clean(d), "callee_tstore no M2 midfallback/replay")
  ck(vm_clean(vmd), "callee_tstore no abort/blacklist/penalty")
  local tr = ju.funcinfo(f).trace
  local js = xi.jit.stats()
  if jit_on then
    ck(tr ~= 0, "callee_tstore default trace built")
    ck(js.callframe_trace_built >= 1, "callee_tstore callframe trace built")
    eq(js.callframe_trace_aborts, 0, "callee_tstore callframe abort 0")
  else
    eq(tr, 0, "callee_tstore joff no trace")
    eq(js.trace_built, 0, "callee_tstore joff trace_built 0")
  end
  local r2, t2 = f(100)
  eq(r2, 5150, "owned_tstore second call n=100 acc exact")
  eq(t2, 100, "owned_tstore second call effect exactly once per iteration")
end

-- 3. v5 callframe sidecar serialization: dump header/roundtrip, explicit
-- attach namespace roundtrip, malformed rejected with v5 token, legacy
-- preload/compile APIs reject v5 before effect.
do
  reset_jit()
  local src = SRC_CALLEE_TSTORE
  local f = fresh(src, "m10_serial")
  local f2 = fresh(src, "m10_serial2")
  reset_stats()
  local res = xi.jit.compile_callframe(f)
  eq(res, f, "serial compile_callframe identity")
  local blob, derr = xi.dump(f)
  ck(type(blob) == "string" and #blob > 48, "serial v5 dump produced string")
  local hdr = blob_header(blob)
  ck(hdr ~= nil, "serial v5 dump header parsed")
  if hdr then
    eq(hdr.magic, "XIB1", "serial v5 magic XIB1")
    eq(hdr.format, 3, "serial v5 format 3")
    eq(hdr.version, 5, "serial v5 version 5")
    eq(hdr.flags, 0, "serial v5 serialized flags 0")
  end
  local blob2 = xi.dump(f)
  eq(blob2, blob, "serial v5 dump deterministic")
  -- explicit callframe attach namespace: attach same blob onto fresh g.
  local g = fresh(src, "m10_serial_g")
  local oks, blat = xi.jit.preload_callframe(g, blob)
  ck(oks == true or oks == g, "serial preload_callframe accepted valid v5 blob")
  eq(xi.dump(g), blob, "serial preload_callframe dump equals original blob")
  local got, got1 = g(300)
  eq(got, 45450, "serial preloaded function semantics exact")
  eq(got1, 300, "serial preloaded function effect once")
  -- malformed blob must reject cleanly before any effect.
  local bad = blob:sub(1, #blob - 1)
  local gbad = fresh(src, "m10_serial_bad")
  reset_stats()
  local c0 = get_m2()
  local okbad, rbad, ebad = pcall(xi.jit.preload_callframe, gbad, bad)
  local dbad = delta(get_m2(), c0)
  ck(okbad and rbad == nil and contains(ebad, "v5 callframe"),
     "serial malformed v5 blob rejected with explicit token: " .. tostring(ebad))
  eq(xi.dump(gbad) == blob, false, "serial rejected function not attached")
  ck(m2_clean(dbad), "serial malformed reject has no M2 execution")
  -- extended blob also rejected.
  local gext = fresh(src, "m10_serial_ext")
  local okext, rext, eext = pcall(xi.jit.preload_callframe, gext, blob .. "X")
  ck(okext and rext == nil and contains(eext, "v5 callframe"),
     "serial extended v5 blob rejected with explicit token")
  -- legacy preload rejects the same v5 blob.
  local gleg = fresh(src, "m10_serial_legacy")
  reset_stats()
  local c1 = get_m2()
  local okp, rp, ep = pcall(xi.preload, gleg, blob)
  local dleg = delta(get_m2(), c1)
  ck(okp and (rp == nil or rp == false) and contains(ep, "callframe"),
     "serial legacy xi.preload rejects v5 blob: " .. tostring(ep))
  ck(m2_clean(dleg), "serial legacy preload reject has no M2 execution")
end

-- 4. Legacy v4 format-2 serialization remains unchanged (magic/format/version
-- flags 0, deterministic, preload roundtrip equality and semantics).
do
  reset_jit()
  local f = fresh(SRC_V4, "m10_v4")
  reset_stats()
  local w, err = xi.compile(f)
  ck(type(w) == "function", "v4 legacy xi.compile returns wrapper: " .. tostring(err))
  local blob = xi.dump(f)
  local hdr = blob_header(blob)
  ck(hdr ~= nil, "v4 dump header parsed")
  if hdr then
    eq(hdr.magic, "XIB1", "v4 magic XIB1")
    eq(hdr.format, 2, "v4 format 2 unchanged")
    eq(hdr.version, 4, "v4 version 4 unchanged")
    eq(hdr.flags, 0, "v4 flags 0")
  end
  eq(xi.dump(f), blob, "v4 dump deterministic")
  local g = fresh(SRC_V4, "m10_v4_g")
  local okp, rp = xi.preload(g, blob)
  eq(okp, true, "v4 legacy preload accepted")
  eq(xi.dump(g), blob, "v4 preload dump equals original")
  local t1, t2 = { 0, 0, 0 }, { 0, 0, 0 }
  local gw = xi.compile(g)
  if type(gw) == "function" then
    local a1, b1 = gw(t1, 3)
    eq(a1, 1, "v4 preloaded wrapper t[1] after 3 iterations")
    eq(b1, 1, "v4 preloaded wrapper t[3] after 3 iterations")
    local a2, b2 = gw(t2, 3)
    eq(a2, 1, "v4 preloaded wrapper second call t[1]")
    eq(b2, 1, "v4 preloaded wrapper second call t[3]")
  end
end

-- 5. Reject map: explicit tokens, pre-effect zero side effects, oracle run
-- after rejection matches -joff semantics.
local REJECT_SHAPES = {
  {
    name = "caller_tstore",
    src = [[
local function helper(x) return x + 1 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = helper(i)
    acc = acc + t[i]
    i = i + 1
  end
  return acc
end
return f
]],
    args = function() return { {}, 100 } end,
    token = 16, pfx = "XI_CF_REJ_SHAPE",
  },
  {
    name = "callee_alloc",
    src = [[
local function helper(x)
  local t = { x, x + 1 }
  return t[1] + t[2]
end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc
end
return f
]],
    args = function() return { 100 } end,
    token = 8, pfx = "XI_CF_REJ_ALLOC",
  },
  {
    name = "callee_param_store",
    src = [[
local function helper(t, x)
  t[1] = t[1] + 1
  return x + 1
end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(t, i)
    i = i + 1
  end
  return acc
end
return f
]],
    args = function() return { { 0 }, 100 } end,
    token = 16, pfx = "XI_CF_REJ_SHAPE",
  },
  {
    name = "caller_multi_call",
    src = [[
local function helper(x) return x + 1 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i) + helper(i + 1)
    i = i + 1
  end
  return acc
end
return f
]],
    args = function() return { 100 } end,
    token = 15, pfx = "XI_CF_REJ_MULTI_CALL",
  },
}
nojit(function() end)
for i = 1, #REJECT_SHAPES do
  local sh = REJECT_SHAPES[i]
  reset_jit()
  local f = fresh(sh.src, "m10_rej_" .. sh.name)
  local oracle_f = fresh(sh.src, "m10_rej_oracle_" .. sh.name)
  nojit(oracle_f)
  local want_args = sh.args()
  local want_ok, want = pcall(oracle_f, unpack(want_args))
  local snap = raw_bytes_snapshot(f)
  reset_stats()
  local c0 = get_m2()
  local v0 = get_vm()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == nil, sh.name .. " compile rejects")
  ck(contains(err, sh.pfx), sh.name .. " reject prefix " .. sh.pfx ..
     " got=" .. tostring(err))
  eq(xi.jit.stats().last_reject_token, sh.token,
     sh.name .. " reject token=" .. tostring(sh.token))
  ck(raw_bytes_equal(f, snap), sh.name .. " bytecode unchanged")
  ck(m2_clean(delta(get_m2(), c0)), sh.name .. " reject has no M2 effect")
  ck(vm_clean(delta(get_vm(), v0)), sh.name .. " reject has no abort/blacklist")
  eq(ju.funcinfo(f).trace, 0, sh.name .. " reject attaches no trace")
  -- fresh oracle execution after rejection gives exact semantics.
  local ok2, got = pcall(f, unpack(sh.args()))
  eq(ok2, want_ok, sh.name .. " interpreter run ok parity")
  eq(got, want, sh.name .. " interpreter run result parity")
end

-- 6. Runtime metatable argument guard for a callee table read: accepted
-- sidecar but trace admission rejects the metatable arg pre-effect with the
-- explicit METAMETHOD token; semantics stay exact, no penalty/blacklist.
do
  reset_jit()
  local src = [[
local function helper(t) return (t[1] or 0) + 1 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(t)
    i = i + 1
  end
  return acc
end
return f
]]
  local f = fresh(src, "m10_meta")
  local of = fresh(src, "m10_meta")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "meta compile accepted (runtime guard shape): " .. tostring(err))
  local ts = setmetatable({}, { __index = function() return 0 end })
  local want = of(ts, 300)
  local v0 = get_vm()
  local got = f(ts, 300)
  eq(got, 300, "meta runtime result exact")
  eq(got, want, "meta runtime result matches oracle")
  local vmd = delta(get_vm(), v0)
  ck(vmd.black == 0 and vmd.penalty == 0,
     "meta runtime no blacklist/penalty")
  if jit_on then
    eq(xi.jit.stats().last_reject_token, 7, "meta runtime METAMETHOD token")
  end
end

-- 7. Effect-then-dynamic-exit: caller-owned table store effect followed by a
-- loop-bound change that forces an exit; effect count and results equal oracle
-- with no replay/duplication.
do
  reset_jit()
  local src = [[
local function helper(x) return x + 1 end
local function f(n, bump_at)
  local t = { 0 }
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    if i == bump_at then n = n + 1 end
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, t[1]
end
return f
]]
  local f = fresh(src, "m10_effect_guard")
  local of = fresh(src, "m10_effect_guard")
  nojit(of)
  local want, want1 = of(20, 10)
  reset_stats()
  local res, cerr = xi.jit.compile_callframe(f)
  ck(res == f, "effect_guard compile_callframe identity: " .. tostring(cerr))
  local got, got1 = f(20, 10)
  eq(got, want, "effect_guard acc parity")
  eq(got1, want1, "effect_guard effect t[1] once per iteration")
  eq(got1, 21, "effect_guard dynamic exit ran 21 iterations once")
  local js = xi.jit.stats()
  ck(js.last_reject_token == 0, "effect_guard rejection token stays 0")
end

-- 8. Accepted callee read-only upvalue: identity/semantics/trace parity.
do
  reset_jit()
  local src = [[
local bias = 3
local function helper(x) return x + bias end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc
end
return f
]]
  local f = fresh(src, "m10_uvread")
  local of = fresh(src, "m10_uvread")
  nojit(of)
  local want = of(300)
  eq(want, 46050, "callee_upvalue_read oracle exact")
  reset_stats()
  local res, cerr = xi.jit.compile_callframe(f)
  ck(res == f, "callee_upvalue_read compile identity: " .. tostring(cerr))
  local got = f(300)
  eq(got, want, "callee_upvalue_read runtime semantics exact")
  if jit_on then
    ck(ju.funcinfo(f).trace ~= 0, "callee_upvalue_read default trace built")
  end
end

-- 9. Hook parity: after a trace is built, installing line/count hooks must
-- produce the same hook event counts and line sequence as the JIT-off oracle
-- (per-bytecode hookmask guard exits to interpreter before the instruction).
do
  reset_jit()
  local src = SRC_PURE_NUM
  local f = fresh(src, "m10_hooks")
  local of = fresh(src, "m10_hooks")
  nojit(of)
  do
    local _, helper_o = debug.getupvalue(of, 1)
    if type(helper_o) == "function" then nojit(helper_o) end
  end
  reset_stats()
  local res, cerr = xi.jit.compile_callframe(f)
  ck(res == f, "hooks compile_callframe identity: " .. tostring(cerr))
  if jit_on then
    local wr = f(200)
    local wo = of(200)
    eq(wr, wo, "hooks warmup parity")
    ck(ju.funcinfo(f).trace ~= 0, "hooks warmup built trace before hook")
  end
  local function run_line_hook(fn)
    local lines, hits = {}, 0
    local function h(ev, line)
      hits = hits + 1
      if hits <= 80 then lines[#lines + 1] = tostring(line) end
    end
    debug.sethook(h, "l", 0)
    local ok, r = pcall(fn, 20)
    debug.sethook()
    return tostring(ok) .. "|" .. tostring(r) .. "|" .. hits .. "|" ..
           table.concat(lines, ",")
  end
  local hf, ho = run_line_hook(f), run_line_hook(of)
  eq(hf, ho, "hooks line parity after trace (exact hits/lines/result)")
  local function run_count_hook(fn, count)
    local hits = 0
    local function h() hits = hits + 1 end
    debug.sethook(h, "", count)
    local ok, r = pcall(fn, 20)
    debug.sethook()
    return tostring(ok) .. "|" .. tostring(r) .. "|" .. hits
  end
  eq(run_count_hook(f, 1), run_count_hook(of, 1),
     "hooks count=1 parity after trace")
  eq(run_count_hook(f, 7), run_count_hook(of, 7),
     "hooks count=7 parity after trace")
  -- Hook error unwinding parity: a line hook raises once after the trace is
  -- active; the error and full traceback must match the JIT-off oracle.
  local function run_hook_error(fn)
    local seen = 0
    local function h()
      seen = seen + 1
      if seen == 5 then
        debug.sethook()
        error("m10_hookstop")
      end
    end
    local function handler(e)
      return tostring(e) .. "\n" .. debug.traceback("", 2)
    end
    debug.sethook(h, "l", 0)
    local ok, out = xpcall(function() return fn(20) end, handler)
    debug.sethook()
    return tostring(ok) .. "|" .. tostring(seen) .. "|" .. tostring(out)
  end
  local ef, eo = run_hook_error(f), run_hook_error(of)
  eq(ef, eo, "hooks error/traceback parity after trace")
end

-- 10. Weak-table / finalizer argument guards: sidecar compiles, but trace
-- admission rejects pre-effect with explicit WEAK_GC token 9; results exact,
-- no blacklist/penalty, and -joff runs identically.
do
  reset_jit()
  local src = [[
local function helper(t) return (t[1] or 0) + 1 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(t)
    i = i + 1
  end
  return acc
end
return f
]]
  local f = fresh(src, "m10_weak")
  local of = fresh(src, "m10_weak")
  nojit(of)
  local weak = setmetatable({}, { __mode = "v" })
  local want = of(weak, 300)
  reset_stats()
  local res, cerr = xi.jit.compile_callframe(f)
  ck(res == f, "weak compile accepted runtime guard shape: " .. tostring(cerr))
  local v0 = get_vm()
  local got = f(weak, 300)
  eq(got, want, "weak runtime result parity")
  local vmd = delta(get_vm(), v0)
  ck(vmd.black == 0 and vmd.penalty == 0,
     "weak runtime no blacklist/penalty")
  if jit_on then
    eq(xi.jit.stats().last_reject_token, 9, "weak runtime WEAK_GC token")
  end
end
do
  reset_jit()
  local src = [[
local function helper(u) return (u.x or 0) + 1 end
local function f(u, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(u)
    i = i + 1
  end
  return acc
end
return f
]]
  local f = fresh(src, "m10_finalizer")
  local of = fresh(src, "m10_finalizer")
  nojit(of)
  local u = newproxy(true)
  getmetatable(u).__index = function() return 5 end
  getmetatable(u).__gc = function() end
  local want = of(u, 300)
  reset_stats()
  local res, cerr = xi.jit.compile_callframe(f)
  ck(res == f, "finalizer compile accepted runtime guard shape: " ..
                tostring(cerr))
  local v0 = get_vm()
  local got = f(u, 300)
  eq(got, want, "finalizer runtime result parity")
  local vmd = delta(get_vm(), v0)
  ck(vmd.black == 0 and vmd.penalty == 0,
     "finalizer runtime no blacklist/penalty")
  if jit_on then
    eq(xi.jit.stats().last_reject_token, 9, "finalizer runtime WEAK_GC token")
  end
end

-- 11. Hidden weak/finalizer closure upvalues reject at compile time with
-- explicit WEAK_GC token 9; extra callee arguments reject with NARGS_CHANGE
-- token 14 before any effect/sidecar; semantics match -joff oracle.
do
  reset_jit()
  local src = [[
local function make(t)
  local function helper(x) return x + (t[1] or 0) end
  local function f(n)
    local i = 1
    local acc = 0
    while i <= n do
      acc = acc + helper(i)
      i = i + 1
    end
    return acc
  end
  return f
end
return make
]]
  local mk = fresh(src, "m10_hidden_weak")
  local mk_o = fresh(src, "m10_hidden_weak_oracle")
  local weak = setmetatable({ [1] = 1 }, { __mode = "v" })
  local f = mk(weak)
  local oracle = mk_o(weak)
  nojit(oracle)
  local want = oracle(40)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == nil and contains(err, "XI_CF_REJ_WEAK_GC"),
     "hidden weak upvalue compile reject")
  if jit_on then
    eq(xi.jit.stats().last_reject_token, 9,
       "hidden weak upvalue WEAK_GC token")
  end
  eq(f(40), want, "hidden weak upvalue reject preserves semantics")
end
do
  reset_jit()
  local src = [[
local function make(u)
  local function helper(x) return x + (u.x or 0) end
  local function f(n)
    local i = 1
    local acc = 0
    while i <= n do
      acc = acc + helper(i)
      i = i + 1
    end
    return acc
  end
  return f
end
return make
]]
  local mk = fresh(src, "m10_hidden_finalizer")
  local mk_o = fresh(src, "m10_hidden_finalizer_oracle")
  local u = newproxy(true)
  getmetatable(u).__index = function() return 1 end
  getmetatable(u).__gc = function() end
  local f = mk(u)
  local oracle = mk_o(u)
  nojit(oracle)
  local want = oracle(40)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == nil and contains(err, "XI_CF_REJ_WEAK_GC"),
     "hidden finalizer upvalue compile reject")
  if jit_on then
    eq(xi.jit.stats().last_reject_token, 9,
       "hidden finalizer upvalue WEAK_GC token")
  end
  eq(f(40), want, "hidden finalizer upvalue reject preserves semantics")
end
do
  reset_jit()
  local src = [[
local function helper(x) return x + 1 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i, 7, 9)
    i = i + 1
  end
  return acc
end
return f
]]
  local f = fresh(src, "m10_extra_args")
  local oracle = fresh(src, "m10_extra_args")
  nojit(oracle)
  local want = oracle(40)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == nil and contains(err, "XI_CF_REJ_NARGS_CHANGE"),
     "extra callee args compile reject")
  if jit_on then
    eq(xi.jit.stats().last_reject_token, 14,
       "extra callee args NARGS_CHANGE token")
  end
  eq(f(40), want, "extra callee args reject preserves semantics")
end

-- 12. P6 accepted numeric upvalue mutation and pre-effect closure swap.
do
  reset_jit()
  local src = [[
local counter = 0
local function helper(x)
  counter = counter + 1
  return x + counter
end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc
end
local function get() return counter end
return f, get
]]
  local f, get = fresh(src, "m10_uset")
  local of, geto = fresh(src, "m10_uset_oracle")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "callee upvalue store compile identity: " .. tostring(err))
  local want = of(100)
  local got = f(100)
  eq(got, want, "callee upvalue store semantics parity")
  eq(get(), 100, "callee upvalue store once per iteration")
  eq(geto(), 100, "callee upvalue store oracle counter")
  if jit_on then
    ck(ju.funcinfo(f).trace ~= 0, "callee upvalue store trace built")
    ck(xi.jit.stats().last_reject_token == 0,
       "callee upvalue store no reject token")
  end
  local want2 = of(100)
  local got2 = f(100)
  eq(got2, want2, "callee upvalue store second call parity")
  eq(get(), 200, "callee upvalue store second call once")
end
do
  reset_jit()
  local src = [[
local function make_helper(tag)
  local counter = 0
  local function helper(x)
    counter = counter + 1
    return x * 3 + tag
  end
  local function get() return counter end
  return helper, get
end
local function make_caller(h)
  local helper = h
  local function caller(n)
    local i = 1
    local acc = 0
    while i <= n do
      acc = acc + helper(i)
      i = i + 1
    end
    return acc
  end
  local function sethelper(v) helper = v end
  return caller, sethelper
end
return make_helper, make_caller
]]
  local mk_h, mk_c = fresh(src, "m10_swap")
  local mk_ho, mk_co = fresh(src, "m10_swap_oracle")
  local h1, get1 = mk_h(1)
  local h2, get2 = mk_h(10)
  local f, setf = mk_c(h1)
  local h1o, get1o = mk_ho(1)
  local h2o, get2o = mk_ho(10)
  local of, setfo = mk_co(h1o)
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "closure swap compile identity: " .. tostring(err))
  local want = of(80)
  local got = f(80)
  eq(got, want, "closure swap warm semantics parity")
  eq(get1(), 80, "closure swap warm old helper once per iteration")
  setf(h2); setfo(h2o)
  local want2 = of(80)
  local got2 = f(80)
  eq(got2, want2, "closure swap after warm parity")
  eq(get1(), 80, "closure swap after warm old helper not re-mutated")
  eq(get2(), 80, "closure swap after warm new helper once per iteration")
  eq(get1o(), 80, "closure swap oracle old helper not re-mutated")
  eq(get2o(), 80, "closure swap oracle new helper once per iteration")
  if jit_on then
    ck(xi.jit.stats().last_reject_token == 0,
       "closure swap no reject token")
  end
end

-- 13. P6 primitive upvalue stores preserve loop-source PCs and reject strings.
do
  reset_jit()
  local src = [[
local k = 1
local function helper(x) return x + k end
local function f(n)
  local i = 0
  local acc = 0
  while i < n do
    k = 4.5
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, k
end
return f
]]
  local f = fresh(src, "m10_cusetn")
  local of = fresh(src, "m10_cusetn_oracle")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "caller USETN compile identity: " .. tostring(err))
  local want = of(60)
  local got = f(60)
  eq(got, want, "caller USETN loop-head semantics parity")
  if jit_on then
    ck(xi.jit.stats().last_reject_token == 0, "caller USETN token")
  end
end
do
  reset_jit()
  local src = [[
local flag = true
local function helper(x)
  if flag then return x + 1 else return x + 2 end
end
local function f(n)
  local i = 0
  local acc = 0
  while i < n do
    flag = false
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, flag
end
return f
]]
  local f = fresh(src, "m10_cusetp")
  local of = fresh(src, "m10_cusetp_oracle")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "caller USETP compile identity: " .. tostring(err))
  local want = of(60)
  local got = f(60)
  eq(got, want, "caller USETP loop-head semantics parity")
  if jit_on then
    ck(xi.jit.stats().last_reject_token == 0, "caller USETP token")
  end
end
do
  reset_jit()
  local src = [[
local s = "a"
local function helper(x) return x + 1 end
local function f(n, v)
  local i = 0
  local acc = 0
  while i < n do
    s = v
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, s
end
local function get() return s end
return f, get
]]
  local f, get = fresh(src, "m10_cusets")
  local of, geto = fresh(src, "m10_cusets_oracle")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == nil and contains(err, "XI_CF_REJ_UPVALUEJOIN"),
     "caller string upvalue store compile reject")
  if jit_on then
    eq(xi.jit.stats().last_reject_token, 13,
       "caller string upvalue store UPVALUEJOIN token")
  end
  local want = { of(40, "b") }
  local got = { f(40, "b") }
  eq(tostring(got[1]) .. ":" .. tostring(got[2]) .. ":" .. tostring(get()),
     tostring(want[1]) .. ":" .. tostring(want[2]) .. ":" .. tostring(geto()),
     "caller string upvalue reject preserves semantics")
end
do
  reset_jit()
  local src = [[
local s = "a"
local function helper(x, v)
  s = v
  return x + 1
end
local function f(n, v)
  local i = 0
  local acc = 0
  while i < n do
    acc = acc + helper(i, v)
    i = i + 1
  end
  return acc
end
local function get() return s end
return f, get
]]
  local f, get = fresh(src, "m10_calusets")
  local of, geto = fresh(src, "m10_calusets_oracle")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == nil and contains(err, "XI_CF_REJ_UPVALUEJOIN"),
     "callee string upvalue store compile reject")
  if jit_on then
    eq(xi.jit.stats().last_reject_token, 13,
       "callee string upvalue store UPVALUEJOIN token")
  end
  local want = of(40, "b")
  local got = f(40, "b")
  eq(got, want, "callee string upvalue reject parity")
  eq(get(), geto(), "callee string upvalue reject state parity")
end
do
  reset_jit()
  local src = [[
local bias = 0
local function helper(x)
  bias = 4.5
  return x + bias
end
local function f(n)
  local i = 0
  local acc = 0
  while i < n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc
end
local function get() return bias end
return f, get
]]
  local f, get = fresh(src, "m10_calusetn")
  local of, geto = fresh(src, "m10_calusetn_oracle")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "callee USETN compile identity: " .. tostring(err))
  local want = of(50)
  local got = f(50)
  eq(got, want, "callee USETN semantics parity")
  eq(get(), geto(), "callee USETN state parity")
  if jit_on then
    ck(xi.jit.stats().last_reject_token == 0, "callee USETN token")
  end
end

do
  reset_jit()
  local src = [[
local k = 2
local function helper(x) return x + 1 end
local function f(n)
  local i = 0
  local acc = 0
  while i < n do
    k = n
    acc = acc + helper(i) + k
    i = i + 1
  end
  return acc, k
end
return f
]]
  local f = fresh(src, "m10_cparam")
  local of = fresh(src, "m10_cparam_oracle")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "caller numeric param USETV compile identity: " .. tostring(err))
  local want = of(60)
  local got = f(60)
  eq(got, want, "caller numeric param USETV semantics parity")
  if jit_on then
    ck(xi.jit.stats().last_reject_token == 0, "caller param USETV token")
  end
end
do
  reset_jit()
  local src = [[
local k = 0
local function helper(x) return x + 1 end
local function f(n, v)
  local i = 0
  local acc = 0
  while i < n do
    k = v
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, k
end
return f
]]
  local f = fresh(src, "m10_cparam_str")
  local of = fresh(src, "m10_cparam_str_oracle")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "caller param string runtime admit sidecar compile identity")
  reset_stats()
  local want = { of(100, "b") }
  local got = { f(100, "b") }
  eq(tostring(got[1]) .. ":" .. tostring(got[2]),
     tostring(want[1]) .. ":" .. tostring(want[2]),
     "caller string param runtime reject semantics parity")
  if jit_on then
    eq(xi.jit.stats().last_reject_token, 13,
       "caller string param runtime UPVALUEJOIN token")
    eq(ju.funcinfo(f).trace, 0, "caller string param no callframe trace")
  end
end

-- 14. Loop-carried non-primitive USET reject and debug closure/upvalue swap
-- guard-exit stale closure behavior.
do
  reset_jit()
  local src = [[
local k = 0
local s = "nonprimitive"
local function helper(x) return x + 1 end
local function f(n)
  local i = 0
  local sum = 0
  local z = 0
  while i < n do
    k = z
    z = s
    sum = sum + helper(i)
    i = i + 1
  end
  return sum, k
end
local function get() return k end
return f, get
]]
  local f, get = fresh(src, "m10_loop_usetv")
  local of, geto = fresh(src, "m10_loop_usetv_oracle")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == nil and contains(err, "XI_CF_REJ_UPVALUEJOIN") and
     contains(err, "loop-carried"),
     "loop-carried string USETV compile reject: " .. tostring(err))
  if jit_on then
    eq(xi.jit.stats().last_reject_token, 13,
       "loop-carried string USETV token")
  end
  local want = { of(100) }
  local got = { f(100) }
  eq(tostring(got[1]) .. ":" .. tostring(got[2]) .. ":" .. tostring(get()),
     tostring(want[1]) .. ":" .. tostring(want[2]) .. ":" .. tostring(geto()),
     "loop-carried string USETV reject semantics parity")
end
do
  reset_jit()
  local src = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc
end
return f, helper
]]
  local f, helper = fresh(src, "m10_debug_setupvalue")
  local of = fresh(src, "m10_debug_setupvalue_oracle")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "debug.setupvalue closure swap compile identity: " .. tostring(err))
  local want1 = of(1000)
  local got1 = f(1000)
  eq(got1, want1, "debug.setupvalue closure swap warm parity")
  local h2 = nojit(function(x) return (x * 5 + 1) % 83 end)
  debug.setupvalue(f, 1, h2)
  debug.setupvalue(of, 1, h2)
  local want2 = of(10)
  local got2 = f(10)
  eq(got2, want2, "debug.setupvalue closure swap after warm parity")
  eq(got2, 285, "debug.setupvalue closure swap new helper semantics")
end
do
  reset_jit()
  local src = [[
local function h1(x) return x + 1 end
local function h2(x) return x + 100 end
local function g(x) return h2(x) end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + h1(i)
    i = i + 1
  end
  return acc
end
return f, g
]]
  local f, g = fresh(src, "m10_debug_uvjoin")
  local of, og = fresh(src, "m10_debug_uvjoin_oracle")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "debug.upvaluejoin closure swap compile identity: " .. tostring(err))
  local want1 = of(1000)
  local got1 = f(1000)
  eq(got1, want1, "debug.upvaluejoin closure swap warm parity")
  debug.upvaluejoin(f, 1, g, 1)
  debug.upvaluejoin(of, 1, og, 1)
  local want2 = of(10)
  local got2 = f(10)
  eq(got2, want2, "debug.upvaluejoin closure swap after warm parity")
  eq(got2, 1055, "debug.upvaluejoin closure swap new helper semantics")
end


-- 14b. VM-level callframe entry guard: non-primitive runtime USET targets
-- (and shared upvalue targets) are rejected before effects with explicit
-- UPVALUEJOIN token 13, no trace/cf_built, clean stats, no stale trace reuse,
-- and exact Lua semantics parity in default and -joff lanes.
local SRC_RTG_BEFORE = [[
local k = 0
local function helper(x) return x + 1 end
local function f(n)
  local i = 0
  local sum = 0
  while i < n do
    k = 1
    sum = sum + helper(i)
    i = i + 1
  end
  return sum, k
end
local function setk(v) k = v end
local function getk() return k end
return f, setk, getk
]]
local SRC_RTG_AFTER = [[
local k = 0
local function helper(x) return x + 1 end
local function f(n)
  local i = 0
  local sum = 0
  while i < n do
    sum = sum + helper(i)
    k = 1
    i = i + 1
  end
  return sum, k
end
local function setk(v) k = v end
local function getk() return k end
return f, setk, getk
]]
local SRC_RTG_PERSIST = [[
local k = 0
local function helper(x) return x + 1 end
local function f(n)
  local i = 0
  local sum = 0
  while i < n do
    if n > 1000000 then
      k = 1
    end
    sum = sum + helper(i)
    i = i + 1
  end
  return sum, k
end
local function setk(v) k = v end
local function getk() return k end
return f, setk, getk
]]

local function rtg_reject_case(label, src, val, n, warm)
  reset_jit()
  local f, setk, getk = fresh(src, "m10_rtg_" .. label)
  local of, setko, getko = fresh(src, "m10_rtg_" .. label .. "_o")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, label .. " compile identity: " .. tostring(err))
  if warm then
    local wr, wk = f(1000)
    local wor, wok = of(1000)
    ck(wr == wor and wk == wok, label .. " warm parity")
    reset_stats()
  end
  setk(val); setko(val)
  local v0 = get_vm()
  local ok, r, k = pcall(f, n)
  local ok2, r2, k2 = pcall(of, n)
  ck(ok == true and ok2 == true and r == r2 and k == k2 and
     type(k) == type(k2),
     label .. " default/joff semantics parity")
  eq(type(getk()), type(getko()), label .. " target type parity")
  local tr = ju.funcinfo(f).trace
  local js = xi.jit.stats()
  local vmd = delta(get_vm(), v0)
  eq(tr, 0, label .. " no callframe trace")
  eq(js.callframe_trace_built, 0, label .. " cf_built 0")
  eq(js.callframe_trace_aborts, 0, label .. " cf_aborts 0")
  if jit_on then
    ck(js.callframe_rejects >= 1, label .. " cf_rejects >= 1")
    eq(js.last_reject_token, 13, label .. " UPVALUEJOIN token 13")
  else
    -- Historical no-JIT contract: runtime guard is not active with JIT off.
    eq(js.callframe_rejects, 0, label .. " joff cf_rejects 0")
    eq(js.last_reject_token, 0, label .. " joff reject token 0")
  end
  ck(vmd.abort == 0 and vmd.black == 0 and vmd.penalty == 0,
     label .. " clean VM stats")
end

rtg_reject_case("entry_string_uset_before_call", SRC_RTG_BEFORE,
                "target_string", 200, false)
rtg_reject_case("entry_table_uset_before_call", SRC_RTG_BEFORE, {}, 100, false)
rtg_reject_case("entry_string_call_before_uset", SRC_RTG_AFTER,
                "target_string", 200, false)
rtg_reject_case("entry_table_call_before_uset", SRC_RTG_AFTER, {}, 100, false)
rtg_reject_case("after_warm_string_uset_before_call", SRC_RTG_BEFORE,
                "target_string", 200, true)
rtg_reject_case("after_warm_table_uset_before_call", SRC_RTG_BEFORE, {}, 100, true)
rtg_reject_case("after_warm_string_call_before_uset", SRC_RTG_AFTER,
                "target_string", 200, true)
rtg_reject_case("after_warm_table_call_before_uset", SRC_RTG_AFTER, {}, 100, true)

-- Persistent non-primitive target rejection on repeated calls.
do
  reset_jit()
  local f, setk, getk = fresh(SRC_RTG_PERSIST, "m10_rtg_repeat")
  local of, setko, getko = fresh(SRC_RTG_PERSIST, "m10_rtg_repeat_o")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "persistent target compile identity: " .. tostring(err))
  setk("target_string"); setko("target_string")
  for run = 1, 2 do
    reset_stats()
    local v0 = get_vm()
    local ok, r, k = pcall(f, 100 / run)
    local ok2, r2, k2 = pcall(of, 100 / run)
    ck(ok and ok2 and r == r2 and k == k2,
       "persistent target repeat run" .. run .. " parity")
    eq(type(getk()), type(getko()),
       "persistent target repeat run" .. run .. " target type parity")
    local js = xi.jit.stats()
    local vmd = delta(get_vm(), v0)
    eq(ju.funcinfo(f).trace, 0,
       "persistent target repeat run" .. run .. " no trace")
    eq(js.callframe_trace_built, 0,
       "persistent target repeat run" .. run .. " cf_built 0")
    eq(js.callframe_trace_aborts, 0,
       "persistent target repeat run" .. run .. " cf_aborts 0")
    if jit_on then
      ck(js.callframe_rejects >= 1,
         "persistent target repeat run" .. run .. " cf_rejects >= 1")
      eq(js.last_reject_token, 13,
         "persistent target repeat run" .. run .. " token 13")
    else
      eq(js.callframe_rejects, 0,
         "persistent target repeat run" .. run .. " joff cf_rejects 0")
      eq(js.last_reject_token, 0,
         "persistent target repeat run" .. run .. " joff token 0")
    end
    ck(vmd.abort == 0 and vmd.black == 0 and vmd.penalty == 0,
       "persistent target repeat run" .. run .. " clean stats")
  end
end

-- Primitive numeric target remains accepted (trace builds in default lane).
do
  reset_jit()
  local f, setk, getk = fresh(SRC_RTG_BEFORE, "m10_rtg_num_accept")
  local of, setko, getko = fresh(SRC_RTG_BEFORE, "m10_rtg_num_accept_o")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, "numeric target control compile identity: " .. tostring(err))
  setk(42); setko(42)
  reset_stats()
  local v0 = get_vm()
  local r, k = f(200)
  local r2, k2 = of(200)
  ck(r == r2 and k == k2, "numeric target control semantics parity")
  local js = xi.jit.stats()
  local vmd = delta(get_vm(), v0)
  eq(js.last_reject_token, 0, "numeric target control token 0")
  eq(js.callframe_rejects, 0, "numeric target control cf_rejects 0")
  if jit_on then
    ck(ju.funcinfo(f).trace ~= 0, "numeric target control trace built")
    ck(js.callframe_trace_built >= 1, "numeric target control cf_built")
  else
    eq(ju.funcinfo(f).trace, 0, "numeric target control joff no trace")
    eq(js.callframe_trace_built, 0, "numeric target control joff cf_built 0")
  end
  ck(vmd.abort == 0 and vmd.black == 0 and vmd.penalty == 0,
     "numeric target control clean stats")
end

-- Primitive boolean/nil targets remain accepted in both lanes.
for _, ctl in ipairs({ { "boolean", false }, { "nil", nil } }) do
  reset_jit()
  local name, val = ctl[1], ctl[2]
  local f, setk, getk = fresh(SRC_RTG_BEFORE, "m10_rtg_" .. name .. "_accept")
  local of, setko, getko = fresh(SRC_RTG_BEFORE, "m10_rtg_" .. name .. "_accept_o")
  nojit(of)
  reset_stats()
  local res, err = xi.jit.compile_callframe(f)
  ck(res == f, name .. " target control compile identity: " .. tostring(err))
  setk(val); setko(val)
  reset_stats()
  local v0 = get_vm()
  local r, k = f(200)
  local r2, k2 = of(200)
  ck(r == r2 and k == k2, name .. " target control semantics parity")
  eq(type(getk()), type(getko()), name .. " target control target type parity")
  local js = xi.jit.stats()
  local vmd = delta(get_vm(), v0)
  eq(js.last_reject_token, 0, name .. " target control token 0")
  eq(js.callframe_rejects, 0, name .. " target control cf_rejects 0")
  eq(js.callframe_trace_aborts, 0, name .. " target control cf_aborts 0")
  if jit_on then
    ck(ju.funcinfo(f).trace ~= 0, name .. " target control trace built")
    ck(js.callframe_trace_built >= 1, name .. " target control cf_built >= 1")
  else
    eq(ju.funcinfo(f).trace, 0, name .. " target control joff no trace")
    eq(js.callframe_trace_built, 0, name .. " target control joff cf_built 0")
  end
  ck(vmd.abort == 0 and vmd.black == 0 and vmd.penalty == 0,
     name .. " target control clean stats")
end

if failures == 0 then
  print("PASS xi_ssa_m10")
else
  print(string.format("FAIL xi_ssa_m10 checks=%d failures=%d", checks, failures))
  os.exit(1)
end
