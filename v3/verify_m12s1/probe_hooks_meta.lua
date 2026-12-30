-- Verifier-owned M12-S1 P08 hooks/frames/traceback/errors/metamethods probe.
-- Active line/count/return hooks and debug breakpoints decline at entry before
-- any LXIR effect; hook continuation sees original Lua frame/line/PC, correct
-- locals/identity, no wrapper/extra traceback; metamethod tables decline at
-- guard before effect and metamethod runs in the original target frame;
-- nil/NaN key and unsupported comparison paths match oracle error message,
-- line, stack, and locals.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_hooks_meta"
L.header(probe)

local SRC_HOOK = [[
local function f(t, n, x)
  local u = { x }
  local i = 1
  local s = 0
  while i <= n do
    s = s + i
    t.sum = s
    i = i + 1
  end
  t.pre = x
  t.u = u
  return u, s
end
return f
]]

local SRC_MM = [[
local function f(t, u, x)
  t.pre = x
  u.k = x + 1
  return u.k, t.pre
end
return f
]]

local SRC_CMP = [[
local function f(a, b)
  if a < b then
    return 1
  end
  return 0
end
return f
]]

local SRC_CORO = [[
local function f(t, x)
  local u = { x }
  t.pre = x
  t.u = u
  return u
end
return f
]]

local SRC_NILKEY = [[
local function f(t, k, v)
  t[k] = v
  return t.pre
end
return f
]]

local function find_stack_for(marker)
  for lvl = 1, 8 do
    local st = L.stack_shape(lvl)
    if st:find(marker, 1, true) then
      return L.norm_addr(st)
    end
  end
  return ""
end

-- P08: line hook active at entry declines; bytecode runs with hook and sees
-- original target Lua frame/line; exact hook line sequence, state, result.
L.guard(probe, "line_hook_decline_original_frame", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { sum = 0 }
    local hits, lines = 0, {}
    local full_stack, target_stack = "", ""
    local function h(ev, line)
      hits = hits + 1
      if #lines < 80 then lines[#lines + 1] = tostring(line) end
      local s = L.stack_shape(1)
      if full_stack == "" then full_stack = L.norm_addr(s) end
      if target_stack == "" then
        target_stack = find_stack_for("=p08_hook_line")
      end
    end
    local e0 = L.entry_stats()
    debug.sethook(h, "l", 0)
    local u, s = f(t, 3, 7)
    debug.sethook()
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = type(u) == "table" and u[1] == 7 and s == 6 and
                t.sum == 6 and t.pre == 7 and t.u == u and hits > 0 and
                target_stack ~= "" and target_stack:find("Lua:") ~= nil
    meta.val = val
    meta.target_stack = target_stack
    return "hits=" .. hits .. "|lines=" .. table.concat(lines, ",") ..
           "|t=" .. L.stable(t, {}, 0) .. "|u=" .. L.stable(u, {}, 0) ..
           "|s=" .. s .. "|stack=" .. target_stack ..
           "|fullstack=" .. full_stack .. "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p08_hook_line", SRC_HOOK,
                                runner, prepare)
  L.sem(probe, "hooks_line_state", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts == 0 and
                   d.guard_failures == 0 and d.postcommit_deopts == 0 and
                   d.declined >= 1 and d.replays == 0
  local tst = L.stable({ pre = 7, sum = 6, u = { 7 } }, {}, 0)
  local ust = L.stable({ 7 }, {}, 0)
  local inv = o2:find("|val=true", 1, true) ~= nil and
              o2:find("|t=" .. tst .. "|u=" .. ust .. "|s=6|", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P08", "line_hook_compile", dm)
  L.crit(probe, "P08", "line_hook_entry_decline_original_lua_frame_no_wrapper",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
  L.crit(probe, "P08", "line_hook_original_frame_stack_no_c_wrapper",
    o1 == o2 and meta.target_stack:find("Lua:") ~= nil and
    meta.target_stack:find("=p08_hook_line") ~= nil,
    "target_stack=" .. meta.target_stack)
end)

-- P08: count hook active at entry declines; bytecode executes with count hook;
-- exact hit count/result/table state parity and no LXIR effects.
L.guard(probe, "count_hook_decline", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { sum = 0 }
    local hits = 0
    local function h() hits = hits + 1 end
    local e0 = L.entry_stats()
    debug.sethook(h, "", 1)
    local u, s = f(t, 2, 9)
    debug.sethook()
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = type(u) == "table" and u[1] == 9 and s == 3 and
                t.sum == 3 and t.pre == 9 and t.u == u and hits > 0
    meta.val = val
    return "hits=" .. hits .. "|t=" .. L.stable(t, {}, 0) ..
           "|u=" .. L.stable(u, {}, 0) .. "|s=" .. s ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p08_hook_count", SRC_HOOK,
                                runner, prepare)
  L.sem(probe, "hooks_count_state", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts == 0 and
                   d.guard_failures == 0 and d.postcommit_deopts == 0 and
                   d.declined >= 1 and d.replays == 0
  local tst = L.stable({ pre = 9, sum = 3, u = { 9 } }, {}, 0)
  local ust = L.stable({ 9 }, {}, 0)
  local inv = o2:find("|val=true", 1, true) ~= nil and
              o2:find("|t=" .. tst .. "|u=" .. ust .. "|s=3|", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P08", "count_hook_compile", dm)
  L.crit(probe, "P08", "count_hook_entry_decline_bytecode_parity",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P08: return hook active at entry declines; bytecode executes with return
-- hook; exact hit/result/table state parity and no LXIR effects.
L.guard(probe, "return_hook_decline", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { sum = 0 }
    local hits, lines = 0, {}
    local function h(ev, line)
      hits = hits + 1
      if #lines < 20 then lines[#lines + 1] = tostring(line) end
    end
    local e0 = L.entry_stats()
    debug.sethook(h, "r", 0)
    local u, s = f(t, 1, 11)
    debug.sethook()
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = type(u) == "table" and u[1] == 11 and s == 1 and
                t.sum == 1 and t.pre == 11 and t.u == u and hits >= 1
    meta.val = val
    return "hits=" .. hits .. "|lines=" .. table.concat(lines, ",") ..
           "|t=" .. L.stable(t, {}, 0) .. "|u=" .. L.stable(u, {}, 0) ..
           "|s=" .. s .. "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p08_hook_return", SRC_HOOK,
                                runner, prepare)
  L.sem(probe, "hooks_return_state", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts == 0 and
                   d.guard_failures == 0 and d.postcommit_deopts == 0 and
                   d.declined >= 1 and d.replays == 0
  local tst = L.stable({ pre = 11, sum = 1, u = { 11 } }, {}, 0)
  local ust = L.stable({ 11 }, {}, 0)
  local inv = o2:find("|val=true", 1, true) ~= nil and
              o2:find("|t=" .. tst .. "|u=" .. ust .. "|s=1|", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P08", "return_hook_compile", dm)
  L.crit(probe, "P08", "return_hook_entry_decline_bytecode_parity",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P08: debug line breakpoint active at entry declines; original bytecode hits
-- breakpoint at exact line/number of times; handler sees original target frame;
-- breakpoint cleared afterward; no LXIR effects.
L.guard(probe, "breakpoint_entry_decline", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { sum = 0 }
    if L.is_oracle then
      local ok, s = pcall(f, t, 4, 13)
      return "oracle_ok=" .. tostring(ok and s == 10)
    end
    local hits, lines, fn_ok = 0, {}, true
    local stack = ""
    local function handler(line, fn)
      hits = hits + 1
      if #lines < 20 then lines[#lines + 1] = tostring(line) end
      if fn ~= f then fn_ok = false end
      if stack == "" then stack = find_stack_for("=p08_breakpoint") end
    end
    local e0 = L.entry_stats()
    debug.setbreakpoint(f, 7, handler)
    local u, s = f(t, 4, 13)
    local e1 = L.entry_stats()
    debug.clearbreakpoints(f)
    meta.call_delta = L.stats_delta(e1, e0)
    local val = type(u) == "table" and u[1] == 13 and s == 10 and
                t.sum == 10 and t.pre == 13 and t.u == u and
                hits == 4 and fn_ok and stack:find("Lua:") ~= nil
    meta.val = val
    meta.stack = stack
    meta.hits = hits
    return "hits=" .. hits .. "|lines=" .. table.concat(lines, ",") ..
           "|fn_ok=" .. tostring(fn_ok) .. "|t=" .. L.stable(t, {}, 0) ..
           "|u=" .. L.stable(u, {}, 0) .. "|s=" .. s ..
           "|stack=" .. stack .. "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p08_breakpoint", SRC_HOOK,
                                runner, prepare)
  if L.is_oracle then return end
  L.sem(probe, "candonly_hooks_breakpoint_state", o2)
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts == 0 and
                   d.guard_failures == 0 and d.postcommit_deopts == 0 and
                   d.declined >= 1 and d.replays == 0
  local inv = o2:find("hits=4|lines=7,7,7,7|fn_ok=true|", 1, true) ~= nil and
              o2:find("|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P08", "breakpoint_compile", dm)
  L.crit(probe, "P08", "breakpoint_entry_decline_original_target_frame",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P08: hook raising error after committed bytecode effects (entry declined so
-- no LXIR commit) has exact error/traceback/state parity and no replay.
L.guard(probe, "hook_error_parity", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { sum = 0 }
    local hits, raised = 0, false
    local function h(ev, line)
      hits = hits + 1
      if line == 10 and t.sum ~= nil and not raised then
        raised = true
        debug.sethook()
        error("m12s1_hookstop")
      end
    end
    local function handler(e)
      return L.norm_addr(tostring(e)) .. "||" ..
             L.norm_addr(debug.traceback("", 1))
    end
    local e0 = L.entry_stats()
    debug.sethook(h, "l", 0)
    local ok, out = xpcall(function() return f(t, 4, 21) end, handler)
    debug.sethook()
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = ok == false and hits > 0 and
                type(out) == "string" and out:find("m12s1_hookstop", 1, true) ~= nil and
                t.sum == 10 and t.pre == nil and t.u == nil
    meta.val = val
    return "ok=" .. tostring(ok) .. "|hits=" .. hits ..
           "|out=" .. L.norm_addr(tostring(out)) ..
           "|t=" .. L.stable(t, {}, 0) .. "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p08_hook_err", SRC_HOOK,
                                runner, prepare)
  L.sem(probe, "hooks_error_state", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts == 0 and
                   d.guard_failures == 0 and d.postcommit_deopts == 0 and
                   d.declined >= 1 and d.replays == 0
  local inv = o2:find("ok=false|", 1, true) ~= nil and
              o2:find("m12s1_hookstop", 1, true) ~= nil and
              o2:find("|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P08", "hook_err_compile", dm)
  L.crit(probe, "P08", "hook_error_traceback_state_exact_once",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P08: metamethod table declines at guard before store effect; __newindex runs
-- exactly once in original target Lua frame with exact line and locals/stack;
-- prior committed store preserved once; no replay.
L.guard(probe, "metamethod_original_frame_locals", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local calls = 0
    local mm_info, mm_locals = "", ""
    local inner = {}
    local function mm(self, k, v)
      calls = calls + 1
      rawset(self, "mm", v)
      local di = debug.getinfo(2, "Sln")
      if di then
        mm_info = tostring(di.what) .. ":" .. tostring(di.currentline)
      else
        mm_info = "NIL"
      end
      local locs = {}
      for i = 1, 12 do
        local name, val = debug.getlocal(2, i)
        if not name then break end
        if name:sub(1, 1) ~= "(" then
          local vt = type(val)
          local vs = (vt == "table" or vt == "function" or vt == "userdata")
            and ("<" .. vt .. ">") or tostring(val)
          locs[#locs + 1] = L.norm_addr(name .. "=" .. vs)
        end
      end
      mm_locals = table.concat(locs, ",")
    end
    local t = { inner = inner }
    setmetatable(inner, { __newindex = mm })
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, t, inner, 29)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = calls == 1 and inner.mm == 30 and inner.k == nil and
                t.pre == 29 and mm_info == "Lua:3" and
                mm_locals:find("x=29", 1, true) ~= nil and
                mm_locals:find("t=<table>", 1, true) ~= nil
    meta.val = val
    meta.mm_info = mm_info
    meta.mm_locals = mm_locals
    return "r=" .. r .. "|calls=" .. calls .. "|pre=" .. tostring(t.pre) ..
           "|mm=" .. tostring(inner.mm) .. "|fk=" .. tostring(inner.k) ..
           "|info=" .. mm_info .. "|locs=" .. mm_locals ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p08_mm_frame", SRC_MM,
                                runner, prepare)
  L.sem(probe, "hooks_meta_frame_state", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 1 and d.deopts >= 1 and
                   d.guard_failures >= 1 and d.postcommit_deopts >= 1 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("r=OK:n=2:nil,29|", 1, true) ~= nil and
              o2:find("calls=1|", 1, true) ~= nil and
              o2:find("|info=Lua:3|", 1, true) ~= nil and
              o2:find("|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P08", "mm_frame_compile", dm)
  local rcrit = L.crit_entry_run(probe, "P08", "mm_frame_run", dm, 0, true)
  local pass = o1 == o2 and inv and meta.val and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit and rcrit
  L.crit(probe, "P08", "metamethod_guard_before_effect_original_frame_locals",
    pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d) .. ";info=" .. tostring(meta.mm_info) ..
    ";locs=" .. tostring(meta.mm_locals))
end)

-- P08/P05: unsupported comparison operand table/string declines pre-effect at
-- compare guard; oracle error message/line/stack/locals parity; no store/alloc.
L.guard(probe, "comparison_error_parity", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local e0 = L.entry_stats()
    local r1 = L.capture_error_trace(f, { 1 }, 2)
    local r2 = L.capture_error_trace(f, "x", 2)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    return "r1=" .. r1 .. "|r2=" .. r2
  end
  local o1, o2, dm = L.dual_run(probe, "p08_comparison_err", SRC_CMP,
                                runner, prepare)
  L.sem(probe, "hooks_comparison_error", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts >= 2 and
                   d.guard_failures >= 2 and d.postcommit_deopts == 0 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("r1=ERR:", 1, true) == 1 and
              o2:find("|r2=ERR:", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P08", "comparison_err_compile", dm)
  L.crit(probe, "P08", "unsupported_comparison_error_message_line_stack_locals",
    o1 == o2 and inv and meta.okc == true and L.debug_stable(meta, dm) and
    stats_ok and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

-- P08/P09: non-main coroutine entry declines before effect; bytecode result
-- and table state parity, no LXIR commits.
L.guard(probe, "non_main_thread_entry_decline", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local target = {}
    local co = coroutine.create(function()
      local u = f(target, 31)
      return u, target.pre
    end)
    local e0 = L.entry_stats()
    local ok, r1, r2 = coroutine.resume(co)
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = ok == true and type(r1) == "table" and r1[1] == 31 and
                r2 == 31 and target.pre == 31 and target.u == r1
    meta.val = val
    return "ok=" .. tostring(ok) .. "|r1=" .. L.stable(r1 or false, {}, 0) ..
           "|r2=" .. tostring(r2) .. "|target=" .. L.stable(target, {}, 0) ..
           "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "p08_nonmain", SRC_CORO,
                                runner, prepare)
  L.sem(probe, "hooks_nonmain", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts == 0 and
                   d.guard_failures == 0 and d.postcommit_deopts == 0 and
                   d.declined >= 1 and d.replays == 0
  local inv = o2:find("ok=true|r1={1=31}|r2=31|", 1, true) ~= nil and
              o2:find("|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P08", "nonmain_compile", dm)
  L.crit(probe, "P08", "non_main_thread_entry_decline_pre_effect",
    o1 == o2 and inv and meta.val and meta.okc == true and
    L.debug_stable(meta, dm) and stats_ok and ccrit,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

L.exit(probe)
