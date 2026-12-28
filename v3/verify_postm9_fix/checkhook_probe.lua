-- Verifier-owned post-M9 fix checkhook probe. Under LUAJIT_ENABLE_CHECKHOOK,
-- line and count hooks set after a table_alloc_loop XI JIT trace is built must
-- make the trace exit at a precise interpreter check point: exact result and
-- hook-hit parity with JIT-disabled and ordinary-JIT modes, positive hook hits
-- in all modes, no replay of a non-idempotent store effect, and hook-off resume
-- on the same trace. Honest claim boundary: this verifies hookmask guard exit
-- for the accepted XI loop trace; it does not claim hook-aware XI mcode
-- instrumentation or inlined XI frame line events.
local jitmod = require("jit")
local xi = require("jit.xi")
local ju = require("jit.util")

local function load_bench()
  local m = assert(loadfile("v3/bench/table_alloc_loop.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
jitmod.off(load_bench)
local function fresh_src(src, name)
  local f, err = loadstring(src, "=" .. (name or "postm9_ch"))
  assert(f, tostring(err))
  return f()
end
jitmod.off(fresh_src)
local function pack(...) return { n = select("#", ...), ... } end
jitmod.off(pack)
local function tr_of(f)
  local i = ju.funcinfo(f)
  return i and i.trace or 0
end
jitmod.off(tr_of)
local function reset_hc() jitmod.off(); jitmod.on() end
jitmod.off(reset_hc)
local function call_two(f, ...)
  local p = pack(pcall(f, ...))
  if not p[1] then return "ERR:" .. tostring(p[2]) end
  return tostring(p[2]) .. "/" .. tostring(p[3])
end
jitmod.off(call_two)

local function with_hook(fn, kind, orig, wrap, ...)
  local hits = 0
  local hook = function()
    local info = debug.getinfo(2, "f")
    if info and (info.func == orig or (wrap and info.func == wrap)) then
      hits = hits + 1
    end
  end
  jitmod.off(hook)
  if kind == "line" then
    debug.sethook(hook, "l")
  else
    debug.sethook(hook, "", 1)
  end
  local p = pack(pcall(fn, ...))
  debug.sethook()
  return p[1], p[2], hits, p[3]
end
jitmod.off(with_hook)

local results = {}
local function record_algo(mode, kind, n)
  local m = load_bench()
  local orig = m.fn
  local fn, wrap = nil, nil
  if mode == "plain_joff" then
    jitmod.off(orig); fn = orig
  elseif mode == "plain_jit" then
    reset_hc()
    local f = orig
    local a = m.make_args(n)
    local trig = 0
    while trig < 4096 and tr_of(f) == 0 do
      f(a[1])
      trig = trig + 1
    end
    if tr_of(f) == 0 then error("plain_jit table_alloc_loop trace missing") end
    fn = f
  elseif mode == "xi_jit" then
    reset_hc()
    local w = assert(xi.jit.compile(orig))
    local trig = 0
    while trig < 4096 and tr_of(orig) == 0 do
      local got = w(5)
      if got ~= m.expected(5) then error("XI warm checksum mismatch") end
      trig = trig + 1
    end
    if tr_of(orig) == 0 then error("xi_jit table_alloc_loop trace missing") end
    fn = w; wrap = w
  else
    error("unknown mode " .. tostring(mode))
  end
  local ok, res, hits = with_hook(fn, kind, orig, wrap, n)
  local want = m.expected(n)
  local exact = ok and res == want
  print("POSTM9_CHECKHOOK", mode, kind, "n=" .. n, "ok=" .. tostring(ok),
        "result=" .. tostring(res), "want=" .. tostring(want),
        "exact=" .. tostring(exact), "hits=" .. hits)
  results[#results + 1] = { mode = mode, kind = kind, n = n,
                            exact = exact, result = res, want = want,
                            hits = hits }
end
jitmod.off(record_algo)
for _, mode in ipairs({ "plain_joff", "plain_jit", "xi_jit" }) do
  for _, kind in ipairs({ "line", "count" }) do
    record_algo(mode, kind, 1000)
  end
end

-- Non-idempotent field-store loop (accepted M8/XI shape): t.c increments once
-- per iteration and acc sums i. Warm an XI trace without hook, then invoke
-- under active line/count hooks on a fresh table. Guard exit must not replay
-- body stores; exact result/table must match the JIT-disabled oracle.
local store_src = [[return function(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t.c = t.c + 1
    acc = acc + i
    i = i + 1
  end
  return acc, i
end]]
local function compile_xi_store(name)
  local f = fresh_src(store_src, name)
  xi.jit.statsreset(); ju.statsreset()
  reset_hc()
  local w = assert(xi.jit.compile(f))
  local trig = 0
  while trig < 4096 and tr_of(f) == 0 do
    local tw = { c = 0 }
    local ok, a, b = pcall(w, tw, 5)
    if not ok or a ~= 15 or b ~= 6 or tw.c ~= 5 then
      error("store warm mismatch err=" .. tostring(a) .. "/" .. tostring(b))
    end
    trig = trig + 1
  end
  if tr_of(f) == 0 then error("store XI trace missing") end
  return f, w
end
jitmod.off(compile_xi_store)
local function record_store(mode, kind, n)
  local f, w
  local fn, orig, wrap
  if mode == "plain_joff" then
    f = fresh_src(store_src, "postm9_ch_store_joff")
    jitmod.off(f)
    fn, orig = f, f
  elseif mode == "xi_jit" then
    f, w = compile_xi_store("postm9_ch_store_xi")
    fn, orig, wrap = w, f, w
  else
    error("unknown store mode " .. tostring(mode))
  end
  local t = { c = 0 }
  local ok, res, hits, res2 = with_hook(fn, kind, orig, wrap, t, n)
  local want = tostring(n * (n + 1) / 2) .. "/" .. tostring(n + 1)
  local got = tostring(res) .. "/" .. tostring(res2)
  local exact = ok and got == want and t.c == n
  print("POSTM9_CHECKHOOK_STORE", mode, kind, "n=" .. n, "ok=" .. tostring(ok),
        "result=" .. got, "want=" .. want,
        "table_c=" .. tostring(t.c), "exact=" .. tostring(exact),
        "hits=" .. hits)
  results[#results + 1] = { mode = mode, kind = kind, n = n, store = true,
                            exact = exact, result = got, want = want,
                            table = t.c, hits = hits }
end
jitmod.off(record_store)
for _, mode in ipairs({ "plain_joff", "xi_jit" }) do
  for _, kind in ipairs({ "line", "count" }) do
    record_store(mode, kind, 20)
  end
end

-- Hook-off resume on the same XI store unresolved trace: after a hook-enabled
-- call forces the guard exit, clearing hooks must run the trace again with
-- exact result/table and zero trace aborts/no replay.
local resume_bad = 0
do
  local f, w = compile_xi_store("postm9_ch_store_resume")
  local js0 = xi.jit.stats()
  local t1 = { c = 0 }
  local ok, res, hits, res2 = with_hook(w, "line", f, w, t1, 20)
  local want = tostring(20 * 21 / 2) .. "/" .. tostring(21)
  local got = tostring(res) .. "/" .. tostring(res2)
  local hook_exact = ok and got == want and t1.c == 20 and hits > 0
  debug.sethook()
  local t2 = { c = 0 }
  local ok2, a2, b2 = pcall(w, t2, 20)
  local js1 = xi.jit.stats()
  local resume_exact = ok2 and a2 == 210 and b2 == 21 and t2.c == 20
  local good = hook_exact and resume_exact and tr_of(f) > 0 and
               js0.trace_built == 1 and js1.trace_aborts == 0
  print("POSTM9_CHECKHOOK_RESUME", "ok=" .. tostring(good),
        "hook_result=" .. got, "hook_c=" .. tostring(t1.c),
        "hits=" .. tostring(hits), "off_rc=" .. tostring(ok2),
        "off_result=" .. tostring(a2) .. "/" .. tostring(b2),
        "off_c=" .. tostring(t2.c),
        "trace=" .. tostring(tr_of(f)), "built=" .. tostring(js0.trace_built),
        "built_after=" .. tostring(js1.trace_built) .. "/" .. tostring(js1.trace_aborts))
  if not hook_exact then
    print("FAIL POSTM9_CHECKHOOK_RESUME_HOOK result=" .. got ..
          " c=" .. tostring(t1.c) .. " hits=" .. tostring(hits))
    resume_bad = resume_bad + 1
  end
  if not resume_exact then
    print("FAIL POSTM9_CHECKHOOK_RESUME_OFF result=" .. tostring(a2) .. "/" ..
          tostring(b2) .. " c=" .. tostring(t2.c))
    resume_bad = resume_bad + 1
  end
  if not good then
    print("FAIL POSTM9_CHECKHOOK_RESUME_TRACE trace=" .. tostring(tr_of(f)) ..
          " built=" .. tostring(js0.trace_built) ..
          " built_after=" .. tostring(js1.trace_built) ..
          " aborts=" .. tostring(js1.trace_aborts))
    resume_bad = resume_bad + 1
  end
end

local bad = resume_bad
for _, r in ipairs(results) do
  if not r.exact then
    print("FAIL POSTM9_CHECKHOOK_NOT_EXACT", r.mode, r.kind, tostring(r.store),
          "result=" .. tostring(r.result), "want=" .. tostring(r.want))
    bad = bad + 1
  end
  if not (r.hits > 0) then
    print("FAIL POSTM9_CHECKHOOK_ZERO_HITS", r.mode, r.kind,
          "hits=" .. r.hits)
    bad = bad + 1
  end
  if r.store and r.table ~= r.n then
    print("FAIL POSTM9_CHECKHOOK_STORE_REPLAY", r.mode, r.kind,
          "table=" .. tostring(r.table), "want=" .. tostring(r.n))
    bad = bad + 1
  end
end
-- Exact result and hook-hit parity across plain_joff/plain_jit/xi_jit on the
-- main table_alloc_loop workload, and result/table parity for store modes.
for _, kind in ipairs({ "line", "count" }) do
  local want_algo, want_algo_hits, want_store
  for _, r in ipairs(results) do
    if r.kind == kind and not r.store then
      if want_algo == nil then want_algo = r.result; want_algo_hits = r.hits end
      if r.result ~= want_algo or r.hits ~= want_algo_hits then
        print("FAIL POSTM9_CHECKHOOK_PARITY", r.mode, r.kind,
              "result=" .. tostring(r.result), "want=" .. tostring(want_algo),
              "hits=" .. tostring(r.hits), "want_hits=" .. tostring(want_algo_hits))
        bad = bad + 1
      end
    end
    if r.kind == kind and r.store then
      if want_store == nil then want_store = r.result end
      if r.result ~= want_store or r.table ~= r.n then
        print("FAIL POSTM9_CHECKHOOK_STORE_PARITY", r.mode, r.kind,
              "result=" .. tostring(r.result), "want=" .. tostring(want_store),
              "table=" .. tostring(r.table))
        bad = bad + 1
      end
    end
  end
end
print("POSTM9_CHECKHOOK_SUMMARY records=" .. #results ..
      " resume_failures=" .. resume_bad .. " failures=" .. bad)
if bad == 0 then
  print("PASS xi_postm9_fix_checkhook_probe records=" .. #results .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_postm9_fix_checkhook_probe records=" .. #results ..
        " failures=" .. bad)
  os.exit(1)
end
