-- Verifier-owned M11-S2 P4/P6/P7/P11 whole-function CFG/branches/loops/
-- missing-extra args/multiret/early returns, stack/debug/traceback parity with
-- no C wrapper and no recompilation/replay.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_cfg"
L.header(probe)

local SRC_CFG2 = [[
local function f(t, a, b, c)
  t.foo = t.foo + 1
  if a == nil then
    t.bar = t.bar + 1
    return "noa", t.foo, t.bar
  end
  local i = 1
  local s = 0
  while i <= a do
    s = s + i + (b or 0)
    if i == 3 then t.bar = t.bar + c end
    i = i + 1
  end
  if a > 5 then return "big", s, t.foo, t.bar end
  return "small", s, t.foo, t.bar
end
return f
]]

local SRC_TRACE = [[
local function f(t, x, y)
  t.foo = t.foo + 1
  local a = t.foo
  local r = x + y
  t.bar = t.bar + a + r
  return r, a, t.foo, t.bar
end
return f
]]

local function prepare_debug(meta)
  return function(vals, _o1, dmeta)
    local f = vals[1]
    meta.f = f
    meta.i0 = debug.getinfo(f, "S")
    meta.dump0 = string.dump(f)
    local okc, res, cerr = L.compile_entry(f)
    meta.okc = okc; meta.res = res; meta.cerr = cerr
    L.record_compile(dmeta, f, okc, res, cerr)
    meta.i1 = debug.getinfo(f, "S")
    if okc then meta.dump1 = string.dump(f) else meta.dump1 = "" end
    return nil
  end
end

-- P4/P6/P7/P11: CFG/loops/branches/missing-extra args/multiret/early returns
-- accepted through S2; Lua frame/debug identity preserved; no trace/wrapper.
L.guard(probe, "cfg_branches", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { foo = 10, bar = 20 }
    local calls = {
      { nil },
      { 3, 2, 5 },
      { 6, -1, 0 },
      { 0 },
      { 5, 1, 2 },
      { 8, 0, 1, "extra" },
    }
    local ncalls = 6
    local parts = {}
    for i = 1, ncalls do
      local c = calls[i]
      local r = L.pack(pcall(f, t, c[1], c[2], c[3], c[4]))
      if r[1] then
        local p = {}
        for j = 2, r.n do p[#p + 1] = L.stable(r[j], {}, 0) end
        parts[#parts + 1] = tostring(i) .. "=OK:n=" .. tostring(r.n - 1) ..
                            ":" .. table.concat(p, ",")
      else
        parts[#parts + 1] = tostring(i) .. "=ERR:" .. L.norm_addr(r[2])
      end
    end
    return table.concat(parts, "|") .. "|tfinal=" .. L.stable(t, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "p4_cfg2", SRC_CFG2, runner, prepare)
  L.sem(probe, "cfg_branches_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "P4", "cfg2_compile", dm)
  local d = dm.d_run.entry
  -- Compute expected state progression:
  -- start foo=10 bar=20.
  -- 1: a=nil => foo=11 bar=21, noa,11,21.
  -- 2: a=3,b=2,c=5 => foo=12, s=3+4+5=12, bar=26, small,12,12,26.
  -- 3: a=6,b=-1,c=0 => foo=13, s=0+1+2+3+4+5=15, bar=26, big,15,13,26.
  -- 4: a=0,b=nil,c=nil => foo=14, loop none, small,0,14,26.
  -- 5: a=5,b=1,c=2 => foo=15, s=2+3+4+5+6=20, bar=28, small,20,15,28.
  -- 6: a=8,b=0,c=1 => foo=16, s=1+2+3+4+5+6+7+8=36, bar=29, big,36,16,29.
  local inv = o2:find("1=OK:n=3:\"noa\",11,21|", 1, true) ~= nil and
              o2:find("2=OK:n=4:\"small\",12,12,26|", 1, true) ~= nil and
              o2:find("3=OK:n=4:\"big\",15,13,26|", 1, true) ~= nil and
              o2:find("4=OK:n=4:\"small\",0,14,26|", 1, true) ~= nil and
              o2:find("5=OK:n=4:\"small\",20,15,28|", 1, true) ~= nil and
              o2:find("6=OK:n=4:\"big\",36,16,29|tfinal={\"bar\"=29;\"foo\"=16}", 1, true) ~= nil
  local trace_ok = dm.tr_after == 0 and dm.tr_orig == 0
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and
               L.debug_stable(meta, dm) and comp_ok and
               d.executed >= ncalls and d.deopts == 0 and d.declined == 0 and
               d.replays == 0
  L.crit(probe, "P4", "cfg_branches_loops_missing_multiret_early", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";okc=" .. tostring(meta.okc) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P6", "cfg_multiret_early_oracle_parity", pass and inv,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";d_run=" .. L.fmt_entry(d))
  L.crit(probe, "P7", "cfg_frame_stack_no_c_wrapper",
    meta.okc == true and meta.res == meta.f and L.debug_stable(meta, dm) and trace_ok,
    "okc=" .. tostring(meta.okc) .. ";debug_stable=" .. tostring(L.debug_stable(meta, dm)) ..
    ";tr_after=" .. tostring(dm.tr_after) .. ";tr_orig=" .. tostring(dm.tr_orig))
  L.crit(probe, "P11", "cfg2_no_replay_counters",
    sem_ok and d.replays == 0 and d.deopts == 0 and d.declined == 0,
    "sem=" .. tostring(sem_ok) .. ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "cfg2_run", L.fmt_entry(d))
end)

-- P7/P2: debug/traceback parity across a warm accepted path and a mixed-type
-- error path; no C wrapper frame may appear relative to the local oracle.
L.guard(probe, "traceback_parity", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_debug(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { foo = 5, bar = 10 }
    local function protected_call(x, y)
      local tb = ""
      local function handler(e)
        tb = L.norm_addr(debug.traceback("", 1))
        return L.norm_addr(tostring(e))
      end
      local ok, a, b, c, d = xpcall(function() return f(t, x, y) end, handler)
      local res = L.stable(a, {}, 0) .. "," .. L.stable(b, {}, 0) .. "," ..
                  L.stable(c, {}, 0) .. "," .. L.stable(d, {}, 0)
      return "ok=" .. tostring(ok) .. "|res=" .. res .. "|tb=" .. tb
    end
    local warm = protected_call(1, 2)
    local wt = L.stable(t, {}, 0)
    local bad = protected_call(7, {})
    local bt = L.stable(t, {}, 0)
    return "warm=" .. warm .. "|wt=" .. wt .. "|bad=" .. bad .. "|bt=" .. bt
  end
  local o1, o2, dm = L.dual_run(probe, "p7_trace", SRC_TRACE, runner, prepare)
  L.sem(probe, "cfg_traceback_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "P7", "traceback_compile", dm)
  local d = dm.d_run.entry
  local inv = o2:find("warm=ok=true|res=3,6,6,19|", 1, true) ~= nil and
              o2:find("|wt={\"bar\"=19;\"foo\"=6}|bad=ok=false|", 1, true) ~= nil and
              o2:find("|bt={\"bar\"=19;\"foo\"=7}", 1, true) ~= nil and
              o2:find("stack", 1, true) ~= nil and o2:find("traceback", 1, true) ~= nil and
              o2:find("p7_trace", 1, true) ~= nil
  local pass = sem_ok and inv and meta.okc == true and meta.res == meta.f and
               L.debug_stable(meta, dm) and comp_ok and (d.replays or 0) == 0
  L.crit(probe, "P7", "traceback_frame_parity_no_c_wrapper", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";okc=" .. tostring(meta.okc) .. ";d_run=" .. L.fmt_entry(d) ..
    ";cerr=" .. tostring(meta.cerr))
  L.crit(probe, "P2", "traceback_error_path_no_replay",
    sem_ok and inv and (d.replays or 0) == 0,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "trace_run", L.fmt_entry(d))
end)

L.finish(probe)
