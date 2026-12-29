-- Verifier-owned M11-S1 P1/P12 API identity, entry execution and default/
-- legacy control probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_api"
L.header(probe)

local SRC_ENDPOINT = [[
local function f(t, x)
  t[1] = t[1] + x
  return t[1], x + 1
end
return f
]]

local SRC_PLAIN = [[
local function f(a, b)
  local x = a + b
  if x > 10 then return x - 1, x + 2 else return x, x * 2 end
end
return f
]]

-- Legacy M2 supported shape (used only to verify legacy API remains intact,
-- not as an M11 accepted workload).
local SRC_LEGACY = [[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(t, n)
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

local function identity_runner(vals)
  local t = { 10, 0, 0 }
  local a, b = vals[1](t, 2)
  local c, d = vals[1](t, 3)
  return "a=" .. tostring(a) .. "|b=" .. tostring(b) ..
         "|c=" .. tostring(c) .. "|d=" .. tostring(d) ..
         "|t=" .. L.stable(t, {}, 0)
end

local function plain_runner(vals)
  local a, b = vals[1](7, 8)
  local c, d = vals[1](2, 3)
  local e, f = vals[1](-5, 2)
  return "a=" .. tostring(a) .. "|b=" .. tostring(b) ..
         "|c=" .. tostring(c) .. "|d=" .. tostring(d) ..
         "|e=" .. tostring(e) .. "|f=" .. tostring(f)
end

local function legacy_runner(vals)
  local t = { 0 }
  local a, b = vals[1](t, 20)
  local c, d = vals[1](t, 5)
  return "a=" .. tostring(a) .. "|b=" .. tostring(b) ..
         "|c=" .. tostring(c) .. "|d=" .. tostring(d) ..
         "|t1=" .. tostring(t[1])
end

-- P1: opt-in API identity, bytecode/debug/string.dump stability, entry
-- execution counters, and no wrapper C frame.
L.guard(probe, "entry_identity", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals, _o1, dmeta)
      local f = vals[1]
      meta.f = f
      local i0 = debug.getinfo(f, "S")
      meta.what0 = i0 and i0.what or "nil"
      meta.line0 = i0 and i0.linedefined or -1
      meta.last0 = i0 and i0.lastlinedefined or -1
      meta.source0 = i0 and i0.source or "nil"
      meta.dump0 = string.dump(f)
      local okc, res, cerr = L.compile_entry(f)
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      L.record_compile(dmeta, f, okc, res, cerr)
      local i1 = debug.getinfo(f, "S")
      meta.what1 = i1 and i1.what or "nil"
      meta.line1 = i1 and i1.linedefined or -1
      meta.last1 = i1 and i1.lastlinedefined or -1
      meta.source1 = i1 and i1.source or "nil"
      if okc then
        meta.dump1 = string.dump(f)
      else
        meta.dump1 = ""
      end
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p1_entry_endpoint", SRC_ENDPOINT,
                                identity_runner, prepare)
  L.sem(probe, "entry_endpoint", o2)
  if L.is_oracle then return end
  if L.is_baseline then
    L.crit(probe, "P1", "entry_api_identity", false,
      "baseline_no_m11_entry_api;sem=" .. tostring(o1 == o2))
    return
  end
  local f = meta.f
  local i2 = f and debug.getinfo(f, "S") or nil
  local stable_info = meta.what0 == "Lua" and meta.what1 == "Lua" and
                      i2 and i2.what == "Lua" and
                      meta.line0 == meta.line1 and meta.line0 == i2.linedefined and
                      meta.last0 == meta.last1 and meta.last0 == i2.lastlinedefined and
                      meta.source0 == meta.source1 and meta.source0 == i2.source
  local dump_stable = meta.okc == true and meta.dump0 == meta.dump1
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "P1", "entry_api_identity_compile", dm)
  local run_ok = L.crit_entry_run(probe, "P1", "entry_api_identity_run", dm, 2, false)
  local pass = meta.okc == true and meta.res == f and stable_info and dump_stable and
               sem_ok and dm.d_run.entry.replays == 0
  L.crit(probe, "P1", "entry_api_identity_no_wrapper", pass,
    "okc=" .. tostring(meta.okc) .. ";sem=" .. tostring(sem_ok) ..
    ";stable_info=" .. tostring(stable_info) ..
    ";dump_stable=" .. tostring(dump_stable) ..
    ";replays=" .. tostring(dm.d_run.entry.replays) ..
    ";api=" .. tostring(L.entry_api_name) .. ";cerr=" .. tostring(meta.cerr))
  L.info(probe, "entry_identity_compile", L.fmt_entry(dm.d_compile.entry))
  L.info(probe, "entry_identity_run", L.fmt_entry(dm.d_run.entry))
  L.info(probe, "entry_identity_raw", L.fmt_raw_stats(dm.entry_run_snapshot.raw))
  local recompile_zero = dm.d_run.entry.compiled ~= nil and
                         dm.d_run.entry.compiled == 0
  L.crit(probe, "P1", "entry_no_recompile_on_run",
    comp_ok and run_ok and recompile_zero,
    "comp_ok=" .. tostring(comp_ok) .. ";run_ok=" .. tostring(run_ok) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry))
end)

-- P1: unattached plain control function behaves identically and does not
-- activate M11 entry implicitly.
L.guard(probe, "plain_control", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle and not L.is_baseline then
    prepare = function(vals)
      meta.f = vals[1]
      meta.i = debug.getinfo(vals[1], "S")
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p1_plain_control", SRC_PLAIN,
                                plain_runner, prepare)
  L.sem(probe, "plain_control", o2)
  if L.is_oracle then return end
  if L.is_baseline then
    L.crit(probe, "P1", "plain_control_no_implicit_entry", o1 == o2,
      "baseline_plain_control;sem=" .. tostring(o1 == o2))
    return
  end
  local sem_ok = (o1 == o2)
  local what_ok = meta.i and meta.i.what == "Lua"
  local no_entry = dm.d_run.entry.executed == 0 and
                   dm.d_run.entry.compiled == 0 and
                   dm.d_compile.entry.compiled == 0
  local pass = sem_ok and what_ok and no_entry
  L.crit(probe, "P1", "plain_control_no_implicit_entry", pass,
    "sem=" .. tostring(sem_ok) .. ";what=" .. tostring(meta.i and meta.i.what or "nil") ..
    ";d_compile=" .. L.fmt_entry(dm.d_compile.entry) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry))
  L.info(probe, "plain_control_tr", tostring(dm.tr_after))
end)

-- P12: legacy M2 API remains intact, does not activate M11 entry, and plain
-- default behavior is unchanged; verifier self-test stays healthy.
L.guard(probe, "legacy_api_intact", function()
  local smeta = {}
  local prepare = nil
  if not L.is_oracle and not L.is_baseline then
    prepare = function(vals)
      local f = vals[1]
      smeta.f = f
      smeta.orig_sem = nil
      if L.xi and type(L.xi.compile) == "function" then
        local ok, w, err = pcall(L.xi.compile, f)
        smeta.ok = ok and type(w) == "function"
        smeta.wrap = w
        smeta.err = err
        if smeta.ok then
          return L.copy_vals_with(vals, 1, w)
        end
      else
        smeta.ok = false
        smeta.err = "xi.compile unavailable"
      end
      return nil
    end
  end
  local o1, o2, dm = L.dual_run(probe, "p12_legacy_api", SRC_LEGACY,
                                legacy_runner, prepare)
  L.sem(probe, "legacy_api_sem", o2)
  if L.is_oracle then return end
  if L.is_baseline then
    local ok = smeta.ok == true and o1 == o2
    L.crit(probe, "P12", "legacy_api_default_unchanged", ok,
      "baseline_legacy_ok=" .. tostring(smeta.ok) .. ";sem=" .. tostring(o1 == o2))
    return
  end
  local sem_ok = (o1 == o2)
  local wrapper_ok = smeta.ok == true and type(smeta.wrap) == "function"
  local no_m11 = dm.d_run.entry.executed == 0 and
                 dm.d_run.entry.compiled == 0 and
                 dm.d_run.entry.replays == 0
  local pass = sem_ok and wrapper_ok and no_m11
  L.crit(probe, "P12", "legacy_api_default_unchanged", pass,
    "sem=" .. tostring(sem_ok) .. ";wrapper_ok=" .. tostring(wrapper_ok) ..
    ";d_run=" .. L.fmt_entry(dm.d_run.entry) ..
    ";d_compile=" .. L.fmt_entry(dm.d_compile.entry) ..
    ";err=" .. tostring(smeta.err))
  -- Verifier self-test is a legacy invariant; must not be broken by M11.
  if L.xi and type(L.xi._verify_selftest) == "function" then
    local ok, v = pcall(L.xi._verify_selftest)
    L.crit(probe, "P12", "verify_selftest_unchanged",
      ok and v == true, "ok=" .. tostring(ok) .. ";val=" .. tostring(v))
  else
    L.crit(probe, "P12", "verify_selftest_unchanged", false, "selftest_api_missing")
  end
end)

-- P12: default and -joff identical stdout/state is enforced across all
-- probes by the three-lane comparator; this criterion records the shared
-- lane-level state snapshot for both candidate lanes.
L.guard(probe, "lane_state", function()
  local o1, o2, dm = L.dual_run(probe, "p12_lane_state", SRC_PLAIN,
                                plain_runner, nil)
  L.sem(probe, "lane_state_snapshot", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local mode_ok = true
  if L.is_default and dm.tr_after < 0 then mode_ok = false end
  L.crit(probe, "P12", "default_joff_state_parity", sem_ok and mode_ok,
    "sem=" .. tostring(sem_ok) .. ";lane=" .. L.lane ..
    ";entry_stats_available=" .. tostring(dm.entry_run_snapshot.available))
end)

L.finish(probe)
