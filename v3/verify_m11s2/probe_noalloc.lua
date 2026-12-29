-- Verifier-owned M11-S2 S13/P11 no-allocation/no-GC accepted execution and
-- no-replay counter probe over string constants/equality, string-key TGETS/
-- TSETS, dynamic string-key TGETV/TSETV existing slots, GETUPVAL and
-- arithmetic in a warm loop.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_noalloc"
L.header(probe)

local SRC_NOALLOC = [[
local up = 3
local function f(t, n)
  local i = 1
  local acc = 0
  local key = "bar"
  while i <= n do
    local v = t.foo
    t.foo = v + 1
    local b = t[key]
    if key == "bar" then
      acc = acc + b + up
    else
      acc = acc - 1
    end
    t[key] = b + 1
    i = i + 1
  end
  return acc, t.foo, t.bar
end
return f
]]

local function make_runner(meta)
  return function(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 10 }
    local okw, wa, wb, wc = pcall(f, tw, 2)
    local warm = "ok=" .. tostring(okw) .. ":" .. tostring(wa) .. "," ..
                 tostring(wb) .. "," .. tostring(wc) .. "|wt=" ..
                 L.stable(tw, {}, 0)
    local tm = { foo = 1, bar = 10 }
    local ok, a, b, c
    local before_kb, after_kb
    if meta.is_cand then
      if type(collectgarbage) == "function" then
        pcall(collectgarbage, "collect")
        pcall(collectgarbage, "collect")
        before_kb = collectgarbage("count")
        pcall(collectgarbage, "stop")
      end
      ok, a, b, c = pcall(f, tm, 300)
      if type(collectgarbage) == "function" then
        after_kb = collectgarbage("count")
        pcall(collectgarbage, "restart")
      else
        after_kb = before_kb
      end
    else
      ok, a, b, c = pcall(f, tm, 300)
    end
    meta.meas_ok = ok
    meta.meas_a = a; meta.meas_b = b; meta.meas_c = c
    meta.before_kb = before_kb; meta.after_kb = after_kb
    return "warm=" .. warm .. "|m=" .. tostring(ok) .. ":" ..
           tostring(a) .. "," .. tostring(b) .. "," .. tostring(c) ..
           "|mt=" .. L.stable(tm, {}, 0)
  end
end

local meta = {}
local prepare = nil
if not L.is_oracle then
  prepare = function(vals, _o1, dmeta)
    local f = vals[1]
    meta.f = f
    meta.is_cand = true
    local okc, res, cerr = L.compile_entry(f)
    meta.okc = okc; meta.res = res; meta.cerr = cerr
    L.record_compile(dmeta, f, okc, res, cerr)
    return nil
  end
end

local o1, o2, dm = L.dual_run(probe, "s13_noalloc", SRC_NOALLOC,
                              make_runner(meta), prepare)
L.sem(probe, "noalloc_workload_state", o2)
if L.is_oracle then
  L.finish(probe)
end

local sem_ok = (o1 == o2)
local comp_ok = L.crit_entry_compile(probe, "S13", "noalloc_compile", dm)
local run_ok = L.crit_entry_run(probe, "S13", "noalloc_entry_counters", dm, 2, false)
local d = dm.d_run.entry
local expected = "warm=ok=true:27,3,12|wt={\"bar\"=12;\"foo\"=3}|" ..
                 "m=true:48750,301,310|mt={\"bar\"=310;\"foo\"=301}"
local invariant = o2 == expected
local delta = 0
local gc_available = type(collectgarbage) == "function"
if meta.before_kb and meta.after_kb then
  delta = (meta.after_kb - meta.before_kb) * 1024.0
end
-- One byte is 0.0009765625 KB; require zero allocated bytes (tiny negative
-- numeric noise allowed only below 0.001 byte).
local no_growth = gc_available and meta.before_kb ~= nil and
                   meta.after_kb ~= nil and
                   delta > -0.001 and delta < 1.0
local noalloc_pass = comp_ok and run_ok and sem_ok and invariant and
                     meta.okc == true and meta.res == meta.f and
                     meta.meas_ok == true and no_growth and
                     d.replays == 0 and d.executed >= 2 and d.deopts == 0
L.crit(probe, "S13", "noalloc_no_growth_during_accepted_exec", noalloc_pass,
  "okc=" .. tostring(meta.okc) .. ";sem=" .. tostring(sem_ok) ..
  ";inv=" .. tostring(invariant) .. ";ok=" .. tostring(meta.meas_ok) ..
  ";gc_avail=" .. tostring(gc_available) ..
  ";before_kb=" .. tostring(meta.before_kb) ..
  ";after_kb=" .. tostring(meta.after_kb) ..
  ";delta_bytes=" .. string.format("%.6f", delta) ..
  ";d_run=" .. L.fmt_entry(d) .. ";cerr=" .. tostring(meta.cerr))
L.crit(probe, "P11", "noalloc_no_replay_counters",
  comp_ok and run_ok and sem_ok and d.replays == 0 and d.deopts == 0 and
  d.executed >= 2 and d.compiled == 0 and d.rejected == 0,
  "d_run=" .. L.fmt_entry(d) .. ";d_compile=" .. L.fmt_entry(dm.d_compile.entry))
L.sem(probe, "candonly_noalloc_zero",
  "zero=" .. tostring(no_growth) .. ";executed=" .. tostring(d.executed or 0) ..
  ";deopts=" .. tostring(d.deopts or 0) .. ";replays=" .. tostring(d.replays or 0))
L.info(probe, "noalloc_delta_bytes", string.format("%.6f", delta))
L.info(probe, "noalloc_run", L.fmt_entry(d))
L.info(probe, "noalloc_compile", L.fmt_entry(dm.d_compile.entry))
L.info(probe, "noalloc_tr_after", tostring(dm.tr_after))

L.finish(probe)
