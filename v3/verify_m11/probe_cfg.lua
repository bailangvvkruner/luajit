-- Verifier-owned M11-S1 P4/P6/P7 whole-function CFG, returns, arguments,
-- frame/stack/debug/traceback and no-recording probes.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_cfg"
L.header(probe)

local SRC_ARGS = [[
local function f(a, b, c, d)
  if a == nil then
    return -1, -2, -3
  end
  local x = a + 1
  if b == nil then
    return x, 0
  end
  local y = x + b * 2
  if c == nil then
    return y
  end
  local z = y - c
  if d == nil then
    return z, x, y
  end
  return z + d, x, y, z
end
return f
]]

local SRC_LOOPS = [[
local function f(t, n, mode)
  if mode == 0 then
    return 0, 10
  end
  local i = 1
  local acc = 0
  if mode == 1 then
    while i <= n do
      t[1] = t[1] + i
      acc = acc + i * 2
      if i == 3 then
        return acc, i, t[1]
      end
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

local SRC_TRACE = [[
local function f(t, x, y)
  local a = x + 1
  t[1] = t[1] + 1
  local b = a * 2 + y
  t[2] = t[2] + b
  return a, b, t[1], t[2]
end
return f
]]

local function pack_str(t, from)
  local parts = {}
  for i = from or 1, t.n do
    parts[#parts + 1] = L.stable(t[i], {}, 0)
  end
  return table.concat(parts, ",")
end

local function pcall_pack(f, ...)
  local r = L.pack(pcall(f, ...))
  if r[1] then return "OK:n=" .. tostring(r.n - 1) .. ":" .. pack_str(r, 2) end
  return "ERR:" .. L.norm_addr(r[2])
end

local function args_runner(vals)
  local f = vals[1]
  local calls = {
    {}, { 4 }, { 4, 3 }, { 4, 3, 2 }, { 4, 3, 2, 10 },
    { 4, 3, 2, 10, 99, 100 }, { nil, 5 }, { -3, 4, -5, 6 },
    { 0, 0, 0, 0 }, { 4, 3, 2, 10, nil, nil },
  }
  local parts = {}
  for i = 1, #calls do
    local c = calls[i]
    parts[#parts + 1] = tostring(i) .. "=" ..
      pcall_pack(f, c[1], c[2], c[3], c[4], c[5], c[6])
  end
  local frames = {}
  for lvl = 1, 8 do
    local di = debug.getinfo(lvl, "Sl")
    if not di then break end
    local what = (di.what == "C" or di.what == "Lua" or di.what == "main")
      and di.what or "other"
    frames[#frames + 1] = what .. ":" .. tostring(di.linedefined or -1) ..
                          ":" .. tostring(di.currentline or -1)
  end
  return table.concat(parts, "|") .. "|frames=" .. table.concat(frames, ",")
end

local function loops_runner(vals)
  local f = vals[1]
  local parts = {}
  local function call(name, t, n, mode, ...)
    local r = pcall_pack(f, t, n, mode, ...)
    parts[#parts + 1] = name .. "=" .. r .. "|t=" .. L.stable(t, {}, 0)
  end
  call("mode0", { 1, 2 }, 9, 0)
  call("early", { 0, 0 }, 5, 1)
  call("loopend", { 0, 0 }, 2, 1)
  call("else", { 0, 0 }, 4, 2)
  call("nilmode", { 3, 4 }, 0, nil)
  call("extra", { 0, 0 }, 3, 1, "extra", 99)
  local t2 = { 0, 0 }
  local a, b, c = f(t2, 1, 2, 7, 8)
  parts[#parts + 1] = "one=" .. tostring(a) .. "," .. tostring(b) .. "," ..
                      tostring(c) .. "|t=" .. L.stable(t2, {}, 0)
  return table.concat(parts, "|")
end

local function trace_runner(vals)
  local f = vals[1]
  local tw = { 10, 20 }
  local warm = pcall_pack(f, tw, 3, 2)
  local wt = L.stable(tw, {}, 0)
  local tb = { 10, 20 }
  local seen_locals = "UNSET"
  local stack = {}
  local handler = function(e)
    for lvl = 1, 14 do
      local di = debug.getinfo(lvl, "Sf")
      if not di then break end
      local tabs = debug.getinfo(lvl, "l")
      local what = (di.what == "C" or di.what == "Lua" or di.what == "main")
        and di.what or "other"
      local nl = tabs and tabs.nactivelines and "L" or "-"
      stack[#stack + 1] = what .. ":" .. tostring(di.linedefined or -1) .. ":" .. nl
      if di.func == f then
        local loc = {}
        local idx = 1
        while true do
          local name, val = debug.getlocal(lvl, idx)
          if not name then break end
          if name:sub(1, 1) ~= "(" then
            loc[#loc + 1] = name .. "=" .. L.stable(val, {}, 0)
          end
          idx = idx + 1
        end
        table.sort(loc)
        seen_locals = table.concat(loc, ";")
      end
    end
    return tostring(e) .. "||" .. L.norm_addr(debug.traceback("", 1))
  end
  local ok, res = xpcall(function()
    return L.pack(f(tb, 3, "bad"))
  end, handler)
  local bad
  if ok then
    bad = "OK:n=" .. tostring(res.n) .. ":" .. pack_str(res, 1)
  else
    bad = "ERR:" .. L.norm_addr(res)
  end
  local c_frames = select(2, bad:gsub("%[C%]:", ""))
  return "warm=" .. warm .. "|wt=" .. wt ..
         "|bad=" .. bad .. "|bt=" .. L.stable(tb, {}, 0) ..
         "|locals=" .. seen_locals ..
         "|stack=" .. table.concat(stack, ",") ..
         "|cframes=" .. tostring(c_frames)
end

local function prepare_compile(meta)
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

local function debug_stable(meta, dm)
  local f = dm.vals2 and dm.vals2[1] or meta.f
  local i2 = f and debug.getinfo(f, "S") or nil
  return meta.i0 and meta.i1 and i2 and
         meta.i0.what == "Lua" and meta.i1.what == "Lua" and i2.what == "Lua" and
         meta.i0.linedefined == meta.i1.linedefined and
         meta.i0.linedefined == i2.linedefined and
         meta.i0.lastlinedefined == meta.i1.lastlinedefined and
         meta.i0.lastlinedefined == i2.lastlinedefined and
         meta.dump0 == meta.dump1 and meta.okc == true
end

-- P6: whole-function branches, missing/extra args, multi-return arities and
-- early returns, plus caller stack residue and no recording.
L.guard(probe, "cfg_args", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_compile(meta) end
  local o1, o2, dm = L.dual_run(probe, "p6_cfg_args", SRC_ARGS,
                                args_runner, prepare)
  L.sem(probe, "cfg_args_returns", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local comp_ok = L.crit_entry_compile(probe, "P6", "cfg_args_compile", dm)
  local d = dm.d_run.entry
  local expect = {}
  expect[#expect + 1] = "1=OK:n=3:-1,-2,-3"
  expect[#expect + 1] = "2=OK:n=2:5,0"
  expect[#expect + 1] = "3=OK:n=1:11"
  expect[#expect + 1] = "4=OK:n=3:9,5,11"
  expect[#expect + 1] = "5=OK:n=4:19,5,11,9"
  expect[#expect + 1] = "6=OK:n=4:19,5,11,9"
  expect[#expect + 1] = "7=OK:n=3:-1,-2,-3"
  expect[#expect + 1] = "8=OK:n=4:17,-2,6,11"
  expect[#expect + 1] = "9=OK:n=4:1,1,1,1"
  expect[#expect + 1] = "10=OK:n=4:19,5,11,9"
  local inv = true
  for i = 1, #expect do
    if not o2:find(expect[i], 1, true) then inv = false; break end
  end
  local dbg = debug_stable(meta, dm)
  local vmzero = dm.d_run.vm.trace_count == 0 and dm.d_run.vm.ir == 0 and
                 dm.d_run.vm.mcode == 0 and dm.d_run.vm.abort == 0 and
                 dm.d_run.vm.black == 0 and dm.d_run.vm.penalty == 0
  local pass = dm.okc == true and dm.res == dm.f and sem_ok and inv and dbg and
               d.replays == 0 and d.executed >= 10 and dbg and vmzero and
               dm.tr_after == 0
  L.crit(probe, "P6", "cfg_args_multi_return_arity", pass,
    "okc=" .. tostring(dm.okc) .. ";sem=" .. tostring(sem_ok) ..
    ";inv=" .. tostring(inv) .. ";dbg=" .. tostring(dbg) ..
    ";vmzero=" .. tostring(vmzero) .. ";tr=" .. tostring(dm.tr_after) ..
    ";d_run=" .. L.fmt_entry(d) .. ";cerr=" .. tostring(dm.cerr))
  L.crit(probe, "P6", "cfg_no_entry_recording_or_stack_residue",
    pass and d.deopts == 0,
    "tr=" .. tostring(dm.tr_after) .. ";vm=" .. L.fmt_vm(dm.d_run.vm) ..
    ";d_run=" .. L.fmt_entry(d))
  L.info(probe, "cfg_args_run", L.fmt_entry(d))
  if not comp_ok then
    L.info(probe, "cfg_args_compile", L.fmt_entry(dm.d_compile.entry))
  end
end)

-- P6: branches, loops, early return inside loop, missing mode/args.
L.guard(probe, "cfg_loops", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_compile(meta) end
  local o1, o2, dm = L.dual_run(probe, "p6_cfg_loops", SRC_LOOPS,
                                loops_runner, prepare)
  L.sem(probe, "cfg_loops_returns", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  L.crit_entry_compile(probe, "P6", "cfg_loops_compile", dm)
  local d = dm.d_run.entry
  local checks = {
    "mode0=OK:n=2:0,10|t={1=1;2=2}",
    "early=OK:n=3:12,3,6|t={1=6;2=0}",
    "loopend=OK:n=3:-6,2,3|t={1=3;2=0}",
    "else=OK:n=3:-10,4,5|t={1=0;2=4}",
    "nilmode=OK:n=3:0,4,1|t={1=3;2=4}",
    "extra=OK:n=3:12,3,6|t={1=6;2=0}",
    "one=-1,1,2|t={1=0;2=1}",
  }
  local inv = true
  for i = 1, #checks do
    if not o2:find(checks[i], 1, true) then inv = false; break end
  end
  local pass = dm.okc == true and dm.res == dm.f and sem_ok and inv and
               d.replays == 0 and d.executed >= 7 and d.deopts == 0 and
               dm.tr_after == 0
  L.crit(probe, "P6", "cfg_loops_branches_exact", pass,
    "okc=" .. tostring(dm.okc) .. ";sem=" .. tostring(sem_ok) ..
    ";inv=" .. tostring(inv) .. ";tr=" .. tostring(dm.tr_after) ..
    ";d_run=" .. L.fmt_entry(d) .. ";cerr=" .. tostring(dm.cerr))
  L.info(probe, "cfg_loops_run", L.fmt_entry(d))
end)

-- P4/P6/P7: exact later-PC error/Traceback/frame/local parity with no C
-- wrapper; table effect committed exactly once before the bytecode error.
L.guard(probe, "cfg_traceback", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = prepare_compile(meta) end
  local o1, o2, dm = L.dual_run(probe, "p4_cfg_traceback", SRC_TRACE,
                                trace_runner, prepare)
  L.sem(probe, "cfg_traceback_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  L.crit_entry_compile(probe, "P4", "cfg_traceback_compile", dm)
  local d = dm.d_run.entry
  local inv = o2:find("|wt={1=11;2=30}|", 1, true) ~= nil and
              o2:find("|bt={1=11;2=20}|", 1, true) ~= nil and
              o2:find("|bad=ERR:", 1, true) ~= nil and
              o2:find("|locals=", 1, true) ~= nil and
              o2:find("|locals=UNSET", 1, true) == nil and
              o2:find("|locals=NO_LOCAL_FRAME", 1, true) == nil and
              o2:find("|stack=Lua:", 1, true) ~= nil
  local pass = dm.okc == true and dm.res == dm.f and sem_ok and inv and
               d.replays == 0 and d.executed >= 1
  L.crit(probe, "P4", "frame_traceback_no_wrapper_c_frame", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";d_run=" .. L.fmt_entry(d) .. ";cerr=" .. tostring(dm.cerr))
  L.crit(probe, "P6", "debug_stack_locals_exact_parity", sem_ok and inv,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv))
  L.crit(probe, "P7", "debug_entry_quiescence", debug_stable(meta, dm) and
    dm.tr_after == 0, "dbg=" .. tostring(debug_stable(meta, dm)) ..
    ";tr=" .. tostring(dm.tr_after))
  L.info(probe, "cfg_traceback_run", L.fmt_entry(d))
end)

L.finish(probe)
