-- Verifier-only M9 checkhook probe: compare line/count hook behavior on
-- table_alloc_loop between plain interpreter, plain default JIT, XI M2, and
-- XI JIT root loop trace. Records exact results and hook hit counts; never
-- claims checkhook-aware XI mcode hooks or inlined-local-frame events.
local jitmod = require("jit")
local xi = require("jit.xi")

local function load_bench()
  local m = assert(loadfile("v3/bench/table_alloc_loop.lua"))()
  jitmod.off(m.make_args); jitmod.off(m.expected)
  return m
end
jitmod.off(load_bench)

local function with_hook(fn, n, kind)
  local hits = 0
  local function hook() hits = hits + 1 end
  jitmod.off(hook)
  if kind == "line" then
    debug.sethook(hook, "l")
  else
    debug.sethook(hook, "", 1)
  end
  local ok, res = pcall(fn, n)
  debug.sethook()
  return ok, res, hits
end
jitmod.off(with_hook)

local function warm_xi_jit(m)
  local f = m.fn
  local w = assert(xi.jit.compile(f))
  local trig = 0
  while trig < 4096 and require("jit.util").funcinfo(f).trace == 0 do
    local got = w(5)
    if got ~= m.expected(5) then error("checkhook warm checksum mismatch") end
    trig = trig + 1
  end
  return w
end
jitmod.off(warm_xi_jit)

local results = {}
local function record(mode, kind, n)
  local m = load_bench()
  local fn
  if mode == "plain_joff" then
    jitmod.off(m.fn); fn = m.fn
  elseif mode == "plain_jit" then
    fn = m.fn
  elseif mode == "xi_m2" then
    fn = assert(xi.compile(m.fn))
  elseif mode == "xi_jit" then
    fn = warm_xi_jit(m)
  else
    error("unknown mode " .. tostring(mode))
  end
  local ok, res, hits = with_hook(fn, n, kind)
  local want = m.expected(n)
  local exact = ok and res == want
  print("M9_CHECKHOOK", mode, kind, "n=" .. n, "ok=" .. tostring(ok),
        "result=" .. tostring(res), "want=" .. tostring(want),
        "exact=" .. tostring(exact), "hits=" .. hits)
  results[#results + 1] = { mode = mode, kind = kind, exact = exact,
                            hits = hits }
end
jitmod.off(record)

for _, mode in ipairs({ "plain_joff", "plain_jit", "xi_m2", "xi_jit" }) do
  for _, kind in ipairs({ "line", "count" }) do
    record(mode, kind, 1000)
  end
end
local bad = 0
for _, r in ipairs(results) do
  if not r.exact then bad = bad + 1 end
  if r.mode ~= "xi_jit" and not (r.hits > 0) then
    print("FAIL M9_CHECKHOOK_ZERO_HITS", r.mode, r.kind, "hits=" .. r.hits)
    bad = bad + 1
  end
end
print("M9_CHECKHOOK_SUMMARY", "checks=" .. #results, "failures=" .. bad)
if bad == 0 then
  print("PASS xi_m9_checkhook_probe checks=" .. #results .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m9_checkhook_probe checks=" .. #results ..
        " failures=" .. bad)
  os.exit(1)
end
