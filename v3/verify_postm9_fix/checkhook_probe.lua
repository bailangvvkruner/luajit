-- Verifier-owned post-M9 fix checkhook probe. Under LUAJIT_ENABLE_CHECKHOOK,
-- line and count hooks set after an XI JIT loop trace is built must make the
-- trace exit at a precise interpreter check point: exact result parity with
-- JIT-disabled and ordinary-JIT modes, positive hook hits in all modes, and no
-- replay of non-idempotent store effects. Honest claim boundary: this verifies
-- hookmask guard exit for the accepted XI loop trace; it does not claim
-- hook-aware XI mcode instrumentation or inlined XI frame line events.
local jitmod = require("jit")
local xi = require("jit.xi")
local ju = require("jit.util")

local function load_bench()
  local m = assert(loadfile("v3/bench/table_alloc_loop.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
jitmod.off(load_bench)

local function with_hook(fn, kind, ...)
  local hits = 0
  local function hook() hits = hits + 1 end
  jitmod.off(hook)
  if kind == "line" then
    debug.sethook(hook, "l")
  else
    debug.sethook(hook, "", 1)
  end
  local ok, res = pcall(fn, ...)
  debug.sethook()
  return ok, res, hits
end
jitmod.off(with_hook)

local function warm_xi_jit(f, expected, maker)
  local w = assert(xi.jit.compile(f))
  local trig = 0
  while trig < 4096 and ju.funcinfo(f).trace == 0 do
    local got = w(maker(5))
    if type(got) == "table" and got.n then got = got[1] end
    if expected and got ~= expected(5) then
      error("checkhook warm checksum mismatch got=" .. tostring(got))
    end
    trig = trig + 1
  end
  return w
end
jitmod.off(warm_xi_jit)

local results = {}
local function record_algo(mode, kind, n)
  local m = load_bench()
  local fn
  if mode == "plain_joff" then
    jitmod.off(m.fn); fn = m.fn
  elseif mode == "plain_jit" then
    fn = m.fn
  elseif mode == "xi_jit" then
    fn = warm_xi_jit(m.fn, m.expected, function(k)
      local a = m.make_args(k); return a[1]
    end)
  else
    error("unknown mode " .. tostring(mode))
  end
  local ok, res, hits = with_hook(fn, kind, n)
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

-- Non-idempotent parameter-table store loop: t[1] = t[1] + 1 each iteration.
-- Warm an XI trace without a hook, then invoke under active line/count hooks on
-- fresh tables. Guard exit must not replay body stores; exact-once result/table
-- must match the JIT-disabled oracle.
local store_src = [[return function(t, n)
  local i = 1
  while i <= n do
    t[1] = t[1] + 1
    i = i + 1
  end
  return t[1]
end]]
local function fresh(src) return assert(loadstring(src, "=postm9_ch_store"))() end
jitmod.off(fresh)
local function record_store(mode, kind, n)
  local f = fresh(store_src)
  local fn
  if mode == "plain_joff" then
    jitmod.off(f); fn = f
  elseif mode == "xi_jit" then
    fn = assert(xi.jit.compile(f))
    local trig = 0
    while trig < 4096 and ju.funcinfo(f).trace == 0 do
      local tw = { 0 }
      local gw = fn(tw, 5)
      if gw ~= 5 or tw[1] ~= 5 then error("store warm mismatch") end
      trig = trig + 1
    end
  else
    error("unknown store mode " .. tostring(mode))
  end
  local t = { 0 }
  local ok, res, hits = with_hook(fn, kind, t, n)
  local exact = ok and res == n and t[1] == n
  print("POSTM9_CHECKHOOK_STORE", mode, kind, "n=" .. n, "ok=" .. tostring(ok),
        "result=" .. tostring(res), "want=" .. tostring(n),
        "table=" .. tostring(t[1]), "exact=" .. tostring(exact),
        "hits=" .. hits)
  results[#results + 1] = { mode = mode, kind = kind, n = n, store = true,
                            exact = exact, result = res, want = n,
                            table = t[1], hits = hits }
end
jitmod.off(record_store)
for _, mode in ipairs({ "plain_joff", "xi_jit" }) do
  for _, kind in ipairs({ "line", "count" }) do
    record_store(mode, kind, 100)
  end
end

local bad = 0
for _, r in ipairs(results) do
  if not r.exact then
    print("FAIL POSTM9_CHECKHOOK_NOT_EXACT", r.mode, r.kind,
          "result=" .. tostring(r.result), "want=" .. tostring(r.want))
    bad = bad + 1
  end
  if not (r.hits > 0) then
    print("FAIL POSTM9_CHECKHOOK_ZERO_HITS", r.mode, r.kind,
          "hits=" .. r.hits)
    bad = bad + 1
  end
  if r.store and r.table ~= r.want then
    print("FAIL POSTM9_CHECKHOOK_STORE_REPLAY", r.mode, r.kind,
          "table=" .. tostring(r.table), "want=" .. tostring(r.want))
    bad = bad + 1
  end
end
-- Exact result/table and hook-hit parity among all line and count modes.
for _, kind in ipairs({ "line", "count" }) do
  local want_algo, want_algo_hits, want_store, want_store_hits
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
      if want_store == nil then want_store = r.result; want_store_hits = r.hits end
      if r.result ~= want_store or r.table ~= want_store or r.hits ~= want_store_hits then
        print("FAIL POSTM9_CHECKHOOK_STORE_PARITY", r.mode, r.kind,
              "result=" .. tostring(r.result), "want=" .. tostring(want_store),
              "hits=" .. tostring(r.hits), "want_hits=" .. tostring(want_store_hits))
        bad = bad + 1
      end
    end
  end
end
print("POSTM9_CHECKHOOK_SUMMARY checks=" .. #results .. " failures=" .. bad)
if bad == 0 then
  print("PASS xi_postm9_fix_checkhook_probe checks=" .. #results .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_postm9_fix_checkhook_probe checks=" .. #results ..
        " failures=" .. bad)
  os.exit(1)
end
