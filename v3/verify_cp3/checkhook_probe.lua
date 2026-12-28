-- CP3 verifier-owned runtime checkhook probe. Under LUAJIT_ENABLE_CHECKHOOK,
-- line/count hooks set after an XI JIT loop trace is built must make the trace
-- exit at a precise interpreter checkpoint with exact result and positive hook
-- hits, no replay of non-idempotent field stores, and hook-off resume on the
-- same trace. Honest claim boundary: verifies volatile hookmask guard exit for
-- accepted XI loop traces; does not claim hook-aware XI mcode instrumentation
-- or inlined XI frame line events.
local jitmod = require("jit")
local xi = require("jit.xi")
local ju = require("jit.util")
local HARNESS_FAULT_MARKER = false -- CP3_CHECKHOOK_MUTATION_ANCHOR

if debug.getinfo(1, "f").func then
  jitmod.off(debug.getinfo(1, "f").func)
end
local checks, failures = 0, 0
local function ck(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL cp3_checkhook_probe " .. tostring(label))
  end
  return cond
end
jitmod.off(ck)

local function load_bench()
  local m = assert(loadfile("v3/bench/table_alloc_loop.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
jitmod.off(load_bench)
local function fresh_src(src, name)
  local f, err = loadstring(src, "=" .. (name or "cp3_ch"))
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
  local hits, all_hits = 0, 0
  local hook = function()
    all_hits = all_hits + 1
    local info = debug.getinfo(2, "f")
    if info and (info.func == orig or (wrap and info.func == wrap)) then
      hits = hits + 1
    end
  end
  jitmod.off(hook)
  if kind == "line" then debug.sethook(hook, "l")
  else debug.sethook(hook, "", 1) end
  local p = pack(pcall(fn, ...))
  debug.sethook()
  return p[1], p[2], hits, p[3], all_hits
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
    local a = m.make_args(n)
    local trig = 0
    while trig < 4096 and tr_of(orig) == 0 do
      orig(a[1]); trig = trig + 1
    end
    ck(tr_of(orig) ~= 0, "plain_jit trace attached kind=" .. kind)
    fn = orig
  elseif mode == "xi_m2" then
    reset_hc()
    local w = assert(xi.compile(orig))
    local trig = 0
    while trig < 4096 do
      local got = w(5)
      ck(got == m.expected(5), "xi_m2 warm checksum kind=" .. kind)
      if trig >= 3 then break end
      trig = trig + 1
    end
    fn, wrap = w, w
  elseif mode == "xi_jit" then
    reset_hc()
    local w = assert(xi.jit.compile(orig))
    local trig = 0
    while trig < 4096 and tr_of(orig) == 0 do
      local got = w(5)
      ck(got == m.expected(5), "xi_jit warm checksum kind=" .. kind)
      trig = trig + 1
    end
    ck(tr_of(orig) ~= 0, "xi_jit trace attached kind=" .. kind)
    fn, wrap = w, w
  else
    error("unknown mode " .. tostring(mode))
  end
  local ok, res, hits, _, all_hits = with_hook(fn, kind, orig, wrap, n)
  local want = m.expected(n)
  local exact = ok and res == want
  print("CP3_CHECKHOOK", mode, kind, "n=" .. n, "ok=" .. tostring(ok),
        "result=" .. tostring(res), "want=" .. tostring(want),
        "exact=" .. tostring(exact), "hits=" .. hits,
        "all_hits=" .. all_hits)
  results[#results + 1] = { mode = mode, kind = kind, n = n,
                            exact = exact, result = res, want = want,
                            hits = hits, all_hits = all_hits }
end
jitmod.off(record_algo)
for _, mode in ipairs({ "plain_joff", "plain_jit", "xi_m2", "xi_jit" }) do
  for _, kind in ipairs({ "line", "count" }) do
    record_algo(mode, kind, 1000)
  end
end

-- Non-idempotent field-store loop: guard exit must not replay body stores.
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
  ck(tr_of(f) ~= 0, "store XI trace attached " .. tostring(name))
  return f, w
end
jitmod.off(compile_xi_store)
local function record_store(mode, kind, n)
  local f, w
  local fn, orig, wrap
  if mode == "plain_joff" then
    f = fresh_src(store_src, "cp3_ch_store_joff")
    jitmod.off(f)
    fn, orig = f, f
  else
    f, w = compile_xi_store("cp3_ch_store_" .. mode .. "_" .. kind)
    fn, orig, wrap = w, f, w
  end
  local t = { c = 0 }
  local ok, res, hits, res2, all_hits = with_hook(fn, kind, orig, wrap, t, n)
  local want = tostring(n * (n + 1) / 2) .. "/" .. tostring(n + 1)
  local got = tostring(res) .. "/" .. tostring(res2)
  local exact = ok and got == want and t.c == n
  print("CP3_CHECKHOOK_STORE", mode, kind, "n=" .. n, "ok=" .. tostring(ok),
        "result=" .. got, "want=" .. want, "table_c=" .. tostring(t.c),
        "exact=" .. tostring(exact), "hits=" .. hits,
        "all_hits=" .. all_hits)
  results[#results + 1] = { mode = mode, kind = kind, n = n, store = true,
                            exact = exact, result = got, want = want,
                            table = t.c, hits = hits, all_hits = all_hits }
end
jitmod.off(record_store)
for _, mode in ipairs({ "plain_joff", "xi_jit" }) do
  for _, kind in ipairs({ "line", "count" }) do
    record_store(mode, kind, 20)
  end
end

-- Hook-off resume on the same XI store trace: clearing hooks must resume the
-- trace with exact result/table and zero trace aborts/no replay.
do
  local f, w = compile_xi_store("cp3_ch_store_resume")
  local js0 = xi.jit.stats()
  local t1 = { c = 0 }
  local ok, res, hits, res2, all_hits = with_hook(w, "line", f, w, t1, 20)
  local want = tostring(20 * 21 / 2) .. "/" .. tostring(21)
  local got = tostring(res) .. "/" .. tostring(res2)
  local hook_exact = ok and got == want and t1.c == 20 and hits > 0
  debug.sethook()
  local t2 = { c = 0 }
  local ok2, a2, b2 = pcall(w, t2, 20)
  local js1 = xi.jit.stats()
  local resume_exact = ok2 and a2 == 210 and b2 == 21 and t2.c == 20
  ck(hook_exact, "resume hook exact got=" .. got .. " c=" .. tostring(t1.c) ..
     " hits=" .. tostring(hits))
  ck(resume_exact, "resume off exact got=" .. tostring(a2) .. "/" ..
     tostring(b2) .. " c=" .. tostring(t2.c))
  ck(tr_of(f) > 0 and js0.trace_built == 1 and js1.trace_aborts == 0,
     "resume trace attached/aborts0 trace=" .. tostring(tr_of(f)) ..
     " built=" .. tostring(js0.trace_built) .. "/" .. tostring(js1.trace_built) ..
     " aborts=" .. tostring(js1.trace_aborts))
  print("CP3_CHECKHOOK_RESUME", "ok=" .. tostring(hook_exact and resume_exact),
        "hook_result=" .. got, "hook_c=" .. tostring(t1.c),
        "hits=" .. tostring(hits), "off_result=" .. tostring(a2) .. "/" ..
        tostring(b2), "off_c=" .. tostring(t2.c),
        "trace=" .. tostring(tr_of(f)), "built=" .. tostring(js0.trace_built),
        "built_after=" .. tostring(js1.trace_built) .. "/" ..
        tostring(js1.trace_aborts))
end

for _, r in ipairs(results) do
  if not r.exact then
    ck(false, "not exact mode=" .. r.mode .. " kind=" .. r.kind ..
       " result=" .. tostring(r.result) .. " want=" .. tostring(r.want))
  end
  if r.mode == "xi_m2" then
    ck(r.hits == 0, "xi_m2 no orig/wrapper frame events mode=" .. r.mode ..
       " kind=" .. r.kind .. " hits=" .. tostring(r.hits))
    ck(r.all_hits > 0, "xi_m2 hook active in caller mode=" .. r.mode ..
       " kind=" .. r.kind .. " all_hits=" .. tostring(r.all_hits))
  else
    ck(r.hits > 0, "zero filtered hits mode=" .. r.mode .. " kind=" ..
       r.kind .. " hits=" .. tostring(r.hits))
  end
  if r.store and r.table ~= r.n then
    ck(false, "store replay mode=" .. r.mode .. " kind=" .. r.kind ..
       " table=" .. tostring(r.table) .. " want=" .. tostring(r.n))
  end
end
for _, kind in ipairs({ "line", "count" }) do
  local base = nil
  local base_hits = nil
  for _, r in ipairs(results) do
    if not r.store and r.kind == kind then
      if r.mode == "plain_joff" then
        base = r.result
        base_hits = r.hits
      end
      ck(r.result == base, "main result parity kind=" .. kind ..
         " mode=" .. r.mode)
      if r.mode ~= "xi_m2" then
        ck(r.hits == base_hits, "main filtered-hit parity kind=" .. kind ..
           " mode=" .. r.mode .. " hits=" .. tostring(r.hits) ..
           " want=" .. tostring(base_hits))
      end
    end
  end
  local sb = nil
  for _, r in ipairs(results) do
    if r.store and r.kind == kind then
      sb = sb or r.result
      ck(r.result == sb, "store result parity kind=" .. kind ..
         " mode=" .. r.mode)
    end
  end
end

if HARNESS_FAULT_MARKER then
  ck(false, "CP3_CHECKHOOK_MUTATION_ANCHOR active")
end
if failures == 0 then
  print(string.format("PASS cp3_checkhook_probe checks=%d failures=0", checks))
  os.exit(0)
else
  print(string.format("FAIL cp3_checkhook_probe checks=%d failures=%d",
                      checks, failures))
  os.exit(1)
end
