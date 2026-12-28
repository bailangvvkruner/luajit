-- Verifier-only M9 workload/statistics probe for table_alloc_loop and
-- M5-M8 regression smoke points. Prints one M9_TABLE_ALLOC line per mode/run;
-- diagnostic evidence only (no hardcoded acceptance shortcut). At timing point
-- 200000 the workload is fast; no M.expected shortcut is used inside wrappers.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end

local function load_mod(name)
  local m = assert(loadfile("v3/bench/" .. name .. ".lua"))()
  if jitmod and m.make_args then jitmod.off(m.make_args) end
  if jitmod and m.expected then jitmod.off(m.expected) end
  return m
end
jitmod.off(load_mod)
local function reset_stats()
  if xi.statsreset then xi.statsreset() end
  if xi.jit and xi.jit.statsreset then xi.jit.statsreset() end
  if ju.statsreset then ju.statsreset() end
end
jitmod.off(reset_stats)
local function stat(s, key) return tonumber(s and s[key] or -1) or -1 end
jitmod.off(stat)

local function run_alloc(mode, n)
  local m = load_mod("table_alloc_loop")
  reset_stats()
  local fn
  if mode == "base" then
    fn = m.fn
  elseif mode == "xi_m2" then
    fn = assert(xi.compile(m.fn))
  elseif mode == "xi_jit" then
    fn = assert(xi.jit.compile(m.fn))
  else
    error("unknown mode " .. tostring(mode))
  end
  local got = fn(n)
  local want = m.expected(n)
  local xs = xi.stats()
  local js = xi.jit.stats()
  local jst = ju.stats()
  print(string.format(
    "M9_TABLE_ALLOC mode=%s n=%d got=%d want=%d exact=%s " ..
    "xi_compiled=%d xi_rejected=%d xi_fallbacks=%d xi_mid=%d xi_deopts=%d " ..
    "xi_executed=%d xi_insns=%d jit_attempts=%d jit_rejections=%d " ..
    "jit_trace_built=%d jit_aborts=%d jit_blacklisted=%d jit_penalties=%d " ..
    "jit_compiled=%d jit_aborted=%d",
    mode, n, got, want, tostring(got == want),
    stat(xs, "compiled"), stat(xs, "rejected"), stat(xs, "fallbacks"),
    stat(xs, "midfallbacks"), stat(xs, "deopts"), stat(xs, "executed"),
    tonumber(xs and (xs.xi_insns or xs.insns) or -1) or -1,
    stat(js, "compile_attempts"), stat(js, "compile_rejections"),
    stat(js, "trace_built"), stat(js, "trace_aborts"),
    stat(jst, "blacklisted"), stat(jst, "penalties"),
    stat(jst, "compiled"), stat(jst, "aborted")))
  return got == want
end
jitmod.off(run_alloc)

local ok = true
for _, mode in ipairs({ "base", "xi_m2", "xi_jit" }) do
  for _, n in ipairs({ 0, 1, 2, 100, 101, 102, 1000 }) do
    if not run_alloc(mode, n) then ok = false end
  end
end
-- Timing point 200000 for all three modes (base/xi_m2/xi_jit).
for _, mode in ipairs({ "base", "xi_m2", "xi_jit" }) do
  if not run_alloc(mode, 200000) then ok = false end
end

-- M6/M7/M8 regression smoke points.
local reg = {
  { name = "table_store_loop", n = 1000, want = 49906, args = 1 },
  { name = "fallback_coercion", n = 1000, want = 500500, args = 2 },
  { name = "call_helper_loop", n = 1000, want = 46686, args = 1 },
}
for _, c in ipairs(reg) do
  local m = load_mod(c.name)
  reset_stats()
  local w = assert(xi.jit.compile(m.fn))
  local a = m.make_args(c.n)
  local got
  if c.args == 2 then got = w(a[1], a[2]) else got = w(a[1]) end
  if got ~= c.want then ok = false end
  print(string.format("M9_REGRESSION name=%s n=%d got=%d want=%d exact=%s",
    c.name, c.n, got, c.want, tostring(got == c.want)))
end

if ok then
  print("PASS xi_m9_table_alloc_probe failures=0")
  os.exit(0)
else
  print("FAIL xi_m9_table_alloc_probe failures=1")
  os.exit(1)
end
