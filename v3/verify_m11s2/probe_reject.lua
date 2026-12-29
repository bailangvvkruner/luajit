-- Verifier-owned M11-S2 P3/P9/P11 negative-surface pre-effect rejection and
-- fail-closed guard decline across calls/varargs/upvalue-global writes/
-- CAT-LEN/TNEW-TDUP/GC value stores/metamethod/errors/FFI/coroutines/
-- unsupported keys.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_reject"
L.header(probe)

local function make_prepare(meta)
  return function(vals, _o1, dmeta)
    local f = vals[1]
    meta.f = f
    meta.i0 = debug.getinfo(f, "S")
    meta.dump0 = string.dump(f)
    local okc, res, cerr = L.compile_entry(f)
    meta.okc = okc; meta.res = res; meta.cerr = cerr
    L.record_compile(dmeta, f, okc, res, cerr)
    meta.i1 = debug.getinfo(f, "S")
    meta.dump1 = string.dump(f)
    return nil
  end
end

local function function_unchanged(meta)
  return meta.i0 and meta.i1 and meta.i0.what == "Lua" and meta.i1.what == "Lua" and
         meta.i0.linedefined == meta.i1.linedefined and
         meta.i0.lastlinedefined == meta.i1.lastlinedefined and
         meta.dump0 == meta.dump1
end

local function pcall_state_runner(fn, args_kind)
  return function(vals)
    local f = vals[1]
    if args_kind == "vararg" then
      local t = { foo = 1 }
      local r = L.pcall_capture(f, t, 7, 8)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    elseif args_kind == "upval" then
      local t1 = { foo = 1 }
      local r1 = L.pcall_capture(f, t1)
      local t2 = { foo = 10 }
      local r2 = L.pcall_capture(f, t2)
      return "r1=" .. r1 .. "|t1=" .. L.stable(t1, {}, 0) ..
             "|r2=" .. r2 .. "|t2=" .. L.stable(t2, {}, 0)
    elseif args_kind == "global" then
      rawset(_G, "G_M11S2_REJECT", nil)
      local t = { foo = 1 }
      local r = L.pcall_capture(f, t)
      local g = rawget(_G, "G_M11S2_REJECT")
      rawset(_G, "G_M11S2_REJECT", nil)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0) .. "|g=" .. tostring(g)
    elseif args_kind == "str" then
      local t = { foo = 1 }
      local r = L.pcall_capture(f, t, "abcd")
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    elseif args_kind == "table" then
      local t = { foo = 1 }
      local r = L.pcall_capture(f, t)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    elseif args_kind == "gc_param" then
      local t = { foo = 9 }
      local r = L.pcall_capture(f, t, { foo = 4 })
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    elseif args_kind == "coroutine" then
      local t = { foo = 1 }
      local direct = L.pcall_capture(f, t)
      local t2 = { foo = 1 }
      local co = coroutine.create(function() return f(t2) end)
      local ok1, r1 = coroutine.resume(co)
      local ok2, r2 = coroutine.resume(co)
      return "direct=" .. direct .. "|t=" .. L.stable(t, {}, 0) ..
             "|cor=" .. tostring(ok1) .. "," .. L.stable(r1, {}, 0) ..
             ";" .. tostring(ok2) .. "," .. L.stable(r2, {}, 0) ..
             "|t2=" .. L.stable(t2, {}, 0)
    end
    local t = { foo = 1 }
    local r = L.pcall_capture(f, t, 2)
    return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
  end
end

local function reject_case(label, src, args_kind)
  -- Reuse label for criterion names; special cases may pass a runner function.
  local runner = type(args_kind) == "function" and args_kind or
                 pcall_state_runner(nil, args_kind)
  L.guard(probe, "neg_" .. label, function()
    if label == "ffi" or label == "coroutine_yield" then
      -- Fresh chunk only; run inside guard so a harness exception fails closed.
    end
    local meta = {}
    local prepare = nil
    if not L.is_oracle then prepare = make_prepare(meta) end
    local o1, o2, dm = L.dual_run(probe, "neg_" .. label, src, runner, prepare)
    L.sem(probe, "negative_" .. label .. "_state", o2)
    if L.is_oracle then return end
    local sem_ok = (o1 == o2)
    local dcomp = dm.d_compile.entry
    local drun = dm.d_run.entry
    local rejected = meta.okc == false and meta.res == nil and
                     L.is_reject_error(meta.cerr) and dcomp.complete == true and
                     (dcomp.rejected or 0) >= 1 and (dcomp.compiled or 0) == 0 and
                     (dcomp.replays or 0) == 0
    local no_act = drun.complete == true and (drun.compiled or 0) == 0 and
                   (drun.executed or 0) == 0 and (drun.deopts or 0) == 0 and
                   (drun.replays or 0) == 0
    local unchanged = function_unchanged(meta)
    local pass = sem_ok and rejected and no_act and unchanged
    L.crit(probe, "P9", "negative_" .. label .. "_pre_effect_reject", pass,
      "sem=" .. tostring(sem_ok) .. ";okc=" .. tostring(meta.okc) ..
      ";rejected=" .. tostring(rejected) .. ";no_act=" .. tostring(no_act) ..
      ";unchanged=" .. tostring(unchanged) ..
      ";err=" .. L.enc(tostring(meta.cerr or "")) ..
      ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun))
    L.crit(probe, "P3", "negative_" .. label .. "_no_activation", pass and no_act,
      "dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun))
    L.crit(probe, "S8", "negative_" .. label .. "_fail_closed",
      pass and rejected and no_act and unchanged,
      "sem=" .. tostring(sem_ok) .. ";rejected=" .. tostring(rejected) ..
      ";no_act=" .. tostring(no_act) .. ";unchanged=" .. tostring(unchanged) ..
      ";err=" .. L.enc(tostring(meta.cerr or "")))
    L.info(probe, "negative_" .. label .. "_compile", L.fmt_entry(dcomp))
  end)
end

-- Static unsupported bytecode/instruction surfaces: opt-in must reject before
-- any M11 effect; direct bytecode semantics match oracle exactly.
reject_case("call", [[
local function helper(x) return x + 1 end
local function f(t, x)
  t.foo = t.foo + 1
  local y = helper(x)
  t.bar = t.bar + y
  return y, t.foo, t.bar
end
return f
]], "call")

reject_case("vararg", [[
local function f(t, ...)
  t.foo = t.foo + 1
  local a, b = ...
  return a, b, t.foo
end
return f
]], "vararg")

reject_case("setupval", [[
local n = 0
local function f(t)
  t.foo = t.foo + 1
  n = n + 1
  return n, t.foo
end
return f
]], "upval")

reject_case("setglobal", [[
local function f(t)
  t.foo = t.foo + 1
  G_M11S2_REJECT = 9
  return t.foo, G_M11S2_REJECT
end
return f
]], "global")

reject_case("cat", [[
local function f(t, s)
  t.foo = t.foo + 1
  local x = "pre" .. s .. "post"
  return x, t.foo
end
return f
]], "str")

reject_case("len", [[
local function f(t, s)
  t.foo = t.foo + 1
  local n = #s
  return n, t.foo
end
return f
]], "str")

reject_case("tnew", [[
local function f(t)
  t.foo = t.foo + 1
  local a = {}
  return a, t.foo
end
return f
]], "table")

reject_case("tdup", [[
local function f(t)
  t.foo = t.foo + 1
  local a = { 10, 20, 30 }
  return a, t.foo
end
return f
]], "table")

reject_case("error_call", [[
local function f(t, x)
  t.foo = t.foo + 1
  if x < 0 then error("m11s2_boom") end
  return t.foo
end
return f
]], function(vals)
  local f = vals[1]
  local t = { foo = 1 }
  local r = L.pcall_capture(f, t, -1)
  return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
end)

reject_case("ffi", [[
local ffi = require("ffi")
local function f(t)
  t.foo = t.foo + 1
  local c = ffi.new("int", 1)
  return c, t.foo
end
return f
]], function(vals)
  local f = vals[1]
  local t = { foo = 1 }
  local r = L.pcall_capture(f, t)
  return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
end)

reject_case("coroutine_yield", [[
local function f(t)
  t.foo = t.foo + 1
  coroutine.yield(1)
  return t.foo
end
return f
]], "coroutine")

-- GC value stores: constant string scalar store is either rejected at opt-in
-- or must decline at the exact TSET PC before M11 commits the store. Prior
-- string-key effect remains exactly once; bytecode fallback performs the GC
-- store once with oracle parity; no replay.
L.guard(probe, "neg_gc_store_string", function()
  local src = [[
local function f(t)
  t.foo = t.foo + 1
  t.bar = "z"
  return t.foo, t.bar
end
return f
]]
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = make_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { foo = 1 }
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, t)
    local e1 = L.entry_stats()
    meta.delta = L.stats_delta(e1, e0)
    return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "neg_gc_store_string", src, runner, prepare)
  L.sem(probe, "negative_gc_store_string_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local dcomp = dm.d_compile.entry
  local drun = dm.d_run.entry
  local dv = meta.delta or {}
  local inv = o2:find("r=OK:n=2:2,\"z\"|t={\"bar\"=\"z\";\"foo\"=2}", 1, true) ~= nil
  local optreject = meta.okc == false and meta.res == nil and
                    L.is_reject_error(meta.cerr) and dcomp.complete == true and
                    (dcomp.rejected or 0) >= 1 and (dcomp.compiled or 0) == 0
  local runtime_reject = meta.okc == true and meta.res == meta.f and
                         dcomp.complete == true and (dcomp.compiled or 0) >= 1 and
                         L.guard_declined(dv) and (dv.executed or 0) == 0
  local pass = sem_ok and inv and function_unchanged(meta) and
               (optreject or runtime_reject) and
               (dcomp.replays or 0) == 0 and (drun.replays or 0) == 0 and
               (dv.replays or 0) == 0
  L.crit(probe, "P9", "negative_gc_store_string_pre_effect", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";optreject=" .. tostring(optreject) .. ";runtime_reject=" .. tostring(runtime_reject) ..
    ";okc=" .. tostring(meta.okc) .. ";bad=" .. L.fmt_entry(dv) ..
    ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun) ..
    ";err=" .. L.enc(tostring(meta.cerr or "")))
  L.crit(probe, "P3", "negative_gc_store_string_no_replay",
    pass and (dcomp.replays or 0) == 0 and (drun.replays or 0) == 0 and
    (dv.replays or 0) == 0,
    "bad=" .. L.fmt_entry(dv) .. ";drun=" .. L.fmt_entry(drun))
  L.info(probe, "negative_gc_store_string_delta", L.fmt_entry(dv))
end)

-- Dynamic TSETV string constant GC value store: same flexible pre-effect rule.
L.guard(probe, "neg_gc_dyn_store_string", function()
  local src = [[
local function f(t, k)
  t.foo = t.foo + 1
  t[k] = "z"
  return t.foo, t[k]
end
return f
]]
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = make_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t = { foo = 1, bar = 5 }
    local e0 = L.entry_stats()
    local r = L.pcall_capture(f, t, "bar")
    local e1 = L.entry_stats()
    meta.delta = L.stats_delta(e1, e0)
    return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "neg_gc_dyn_store_string", src, runner, prepare)
  L.sem(probe, "negative_gc_dyn_store_string_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local dcomp = dm.d_compile.entry
  local drun = dm.d_run.entry
  local dv = meta.delta or {}
  local inv = o2:find("r=OK:n=2:2,\"z\"|t={\"bar\"=\"z\";\"foo\"=2}", 1, true) ~= nil
  local optreject = meta.okc == false and meta.res == nil and
                    L.is_reject_error(meta.cerr) and dcomp.complete == true and
                    (dcomp.rejected or 0) >= 1 and (dcomp.compiled or 0) == 0
  local runtime_reject = meta.okc == true and meta.res == meta.f and
                         dcomp.complete == true and (dcomp.compiled or 0) >= 1 and
                         L.guard_declined(dv) and (dv.executed or 0) == 0
  local pass = sem_ok and inv and function_unchanged(meta) and
               (optreject or runtime_reject) and
               (dcomp.replays or 0) == 0 and (drun.replays or 0) == 0 and
               (dv.replays or 0) == 0
  L.crit(probe, "P9", "negative_gc_dyn_store_string_pre_effect", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";optreject=" .. tostring(optreject) .. ";runtime_reject=" .. tostring(runtime_reject) ..
    ";bad=" .. L.fmt_entry(dv) .. ";err=" .. L.enc(tostring(meta.cerr or "")))
  L.info(probe, "negative_gc_dyn_store_string_delta", L.fmt_entry(dv))
end)

-- GC table value store via string-key TSETS: numeric warm call accepted;
-- bad table-valued store after prior effect must decline at TSETS PC exactly
-- once, then bytecode fallback stores the table once.
L.guard(probe, "neg_gc_store_table", function()
  local src = [[
local function f(t, u)
  t.foo = t.foo + 1
  t.bar = u
  return t.foo, t.bar
end
return f
]]
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = make_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 5 }
    local warm = L.pcall_capture(f, tw, 7)
    local wstate = L.stable(tw, {}, 0)
    local tb = { foo = 1, bar = 5 }
    local e0 = L.entry_stats()
    local bad = L.pcall_capture(f, tb, { a = 1 })
    local e1 = L.entry_stats()
    meta.bad_delta = L.stats_delta(e1, e0)
    return "warm=" .. warm .. "|wt=" .. wstate .. "|bad=" .. bad ..
           "|bt=" .. L.stable(tb, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "neg_gc_store_table", src, runner, prepare)
  L.sem(probe, "negative_gc_store_table_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local dcomp = dm.d_compile.entry
  local drun = dm.d_run.entry
  local bad = meta.bad_delta or {}
  local inv = o2:find("warm=OK:n=2:2,7|wt={\"bar\"=7;\"foo\"=2}|", 1, true) ~= nil and
              o2:find("|bad=OK:n=2:2,{\"a\"=1}|bt={\"bar\"={\"a\"=1};\"foo\"=2}", 1, true) ~= nil
  local accepted = meta.okc == true and meta.res == meta.f and
                   dcomp.complete == true and (dcomp.compiled or 0) >= 1 and
                   (dcomp.rejected or 0) == 0
  local guard_ok = L.guard_declined(bad)
  local no_replay = (bad.executed or 0) == 0 and (bad.replays or 0) == 0 and
                    (drun.replays or 0) == 0
  local pass = sem_ok and inv and function_unchanged(meta) and accepted and
               guard_ok and no_replay and (drun.executed or 0) >= 1
  L.crit(probe, "P9", "negative_gc_store_table_pre_effect", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";accepted=" .. tostring(accepted) .. ";guard=" .. tostring(guard_ok) ..
    ";no_replay=" .. tostring(no_replay) .. ";bad=" .. L.fmt_entry(bad) ..
    ";d_run=" .. L.fmt_entry(drun) .. ";err=" .. L.enc(tostring(meta.cerr or "")))
  L.crit(probe, "P2", "negative_gc_store_table_no_replay",
    pass and no_replay and inv,
    "inv=" .. tostring(inv) .. ";bad=" .. L.fmt_entry(bad))
  L.info(probe, "negative_gc_store_table_bad_delta", L.fmt_entry(bad))
end)

-- Dynamic TSETV table value store: warm numeric store accepted; bad table
-- value after prior effect declines at exact TSETV PC; no replay.
L.guard(probe, "neg_gc_dyn_store_table", function()
  local src = [[
local function f(t, k, u)
  t.foo = t.foo + 1
  t[k] = u
  return t.foo, t[k]
end
return f
]]
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = make_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 5 }
    local warm = L.pcall_capture(f, tw, "bar", 7)
    local wstate = L.stable(tw, {}, 0)
    local tb = { foo = 1, bar = 5 }
    local e0 = L.entry_stats()
    local bad = L.pcall_capture(f, tb, "bar", { a = 1 })
    local e1 = L.entry_stats()
    meta.bad_delta = L.stats_delta(e1, e0)
    return "warm=" .. warm .. "|wt=" .. wstate .. "|bad=" .. bad ..
           "|bt=" .. L.stable(tb, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "neg_gc_dyn_store_table", src, runner, prepare)
  L.sem(probe, "negative_gc_dyn_store_table_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local dcomp = dm.d_compile.entry
  local drun = dm.d_run.entry
  local bad = meta.bad_delta or {}
  local inv = o2:find("warm=OK:n=2:2,7|wt={\"bar\"=7;\"foo\"=2}|", 1, true) ~= nil and
              o2:find("|bad=OK:n=2:2,{\"a\"=1}|bt={\"bar\"={\"a\"=1};\"foo\"=2}", 1, true) ~= nil
  local accepted = meta.okc == true and meta.res == meta.f and
                   dcomp.complete == true and (dcomp.compiled or 0) >= 1 and
                   (dcomp.rejected or 0) == 0
  local guard_ok = L.guard_declined(bad)
  local no_replay = (bad.executed or 0) == 0 and (bad.replays or 0) == 0 and
                    (drun.replays or 0) == 0
  local pass = sem_ok and inv and function_unchanged(meta) and accepted and
               guard_ok and no_replay and (drun.executed or 0) >= 1
  L.crit(probe, "P9", "negative_gc_dyn_store_table_pre_effect", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";accepted=" .. tostring(accepted) .. ";guard=" .. tostring(guard_ok) ..
    ";bad=" .. L.fmt_entry(bad) .. ";d_run=" .. L.fmt_entry(drun) ..
    ";err=" .. L.enc(tostring(meta.cerr or "")))
  L.info(probe, "negative_gc_dyn_store_table_bad_delta", L.fmt_entry(bad))
end)

-- Runtime metamethod surface: arithmetic with a table carrying __add must
-- decline at the exact ADD PC after earlier effect; __add is invoked once only
-- by bytecode fallback; no replay.
L.guard(probe, "neg_metamethod_runtime", function()
  local src = [[
local function f(t, x, y)
  t.foo = t.foo + 1
  local a = t.foo
  local r = x + y
  t.bar = t.bar + r
  return r, a, t.foo, t.bar
end
return f
]]
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = make_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 10 }
    local warm = L.pcall_capture(f, tw, 2, 3)
    local wstate = L.stable(tw, {}, 0)
    local calls = 0
    local mt = {
      __add = function(a, b) calls = calls + 1; return 100 end,
    }
    local tb = { foo = 1, bar = 10 }
    local y = setmetatable({}, mt)
    local e0 = L.entry_stats()
    local bad = L.pcall_capture(f, tb, 7, y)
    local e1 = L.entry_stats()
    meta.bad_delta = L.stats_delta(e1, e0)
    meta.calls = calls
    return "warm=" .. warm .. "|wt=" .. wstate .. "|bad=" .. bad ..
           "|bt=" .. L.stable(tb, {}, 0) .. "|calls=" .. tostring(calls)
  end
  local o1, o2, dm = L.dual_run(probe, "neg_metamethod_runtime", src, runner, prepare)
  L.sem(probe, "negative_metamethod_runtime_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local dcomp = dm.d_compile.entry
  local drun = dm.d_run.entry
  local bad = meta.bad_delta or {}
  local inv = o2:find("warm=OK:n=4:5,2,2,15|wt={\"bar\"=15;\"foo\"=2}|", 1, true) ~= nil and
              o2:find("|bad=OK:n=4:100,2,2,110|bt={\"bar\"=110;\"foo\"=2}|calls=1", 1, true) ~= nil
  local accepted = meta.okc == true and meta.res == meta.f and
                   dcomp.complete == true and (dcomp.compiled or 0) >= 1
  local guard_ok = L.guard_declined(bad)
  local no_replay = (bad.executed or 0) == 0 and (bad.replays or 0) == 0 and
                    (drun.replays or 0) == 0 and meta.calls == 1
  local pass = sem_ok and inv and function_unchanged(meta) and accepted and
               guard_ok and no_replay and (drun.executed or 0) >= 1
  L.crit(probe, "P9", "negative_metamethod_runtime_pre_effect", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";guard=" .. tostring(guard_ok) .. ";no_replay=" .. tostring(no_replay) ..
    ";bad=" .. L.fmt_entry(bad) .. ";d_run=" .. L.fmt_entry(drun) ..
    ";err=" .. L.enc(tostring(meta.cerr or "")))
  L.crit(probe, "P2", "negative_metamethod_no_replay",
    pass and no_replay and inv,
    "bad=" .. L.fmt_entry(bad) .. ";inv=" .. tostring(inv))
  L.crit(probe, "S10", "negative_metamethod_runtime_fail_closed",
    pass and guard_ok and inv and no_replay,
    "guard=" .. tostring(guard_ok) .. ";inv=" .. tostring(inv) ..
    ";bad=" .. L.fmt_entry(bad))
  L.info(probe, "negative_metamethod_bad_delta", L.fmt_entry(bad))
end)

-- Runtime error surface: arithmetic table without __add; effect before error
-- exactly once, error only in bytecode fallback, oracle error/state parity.
L.guard(probe, "neg_error_runtime", function()
  local src = [[
local function f(t, x, y)
  t.foo = t.foo + 1
  local a = t.foo
  local r = x + y
  t.bar = t.bar + r
  return r, a, t.foo, t.bar
end
return f
]]
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = make_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 10 }
    local warm = L.pcall_capture(f, tw, 2, 3)
    local wstate = L.stable(tw, {}, 0)
    local tb = { foo = 1, bar = 10 }
    local e0 = L.entry_stats()
    local bad = L.pcall_capture(f, tb, 7, {})
    local e1 = L.entry_stats()
    meta.bad_delta = L.stats_delta(e1, e0)
    return "warm=" .. warm .. "|wt=" .. wstate .. "|bad=" .. bad ..
           "|bt=" .. L.stable(tb, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "neg_error_runtime", src, runner, prepare)
  L.sem(probe, "negative_error_runtime_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local dcomp = dm.d_compile.entry
  local drun = dm.d_run.entry
  local bad = meta.bad_delta or {}
  local inv = o2:find("warm=OK:n=4:5,2,2,15|wt={\"bar\"=15;\"foo\"=2}|", 1, true) ~= nil and
              o2:find("|bad=ERR:", 1, true) ~= nil and
              o2:find("|bt={\"bar\"=10;\"foo\"=2}", 1, true) ~= nil
  local accepted = meta.okc == true and meta.res == meta.f and
                   dcomp.complete == true and (dcomp.compiled or 0) >= 1
  local guard_ok = L.guard_declined(bad)
  local no_replay = (bad.executed or 0) == 0 and (bad.replays or 0) == 0 and
                    (drun.replays or 0) == 0
  local pass = sem_ok and inv and function_unchanged(meta) and accepted and
               guard_ok and no_replay and (drun.executed or 0) >= 1
  L.crit(probe, "P9", "negative_error_runtime_pre_effect", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";guard=" .. tostring(guard_ok) .. ";no_replay=" .. tostring(no_replay) ..
    ";bad=" .. L.fmt_entry(bad) .. ";d_run=" .. L.fmt_entry(drun) ..
    ";err=" .. L.enc(tostring(meta.cerr or "")))
  L.crit(probe, "P2", "negative_error_no_replay", pass and no_replay and inv,
    "bad=" .. L.fmt_entry(bad) .. ";inv=" .. tostring(inv))
  L.crit(probe, "S10", "negative_error_runtime_fail_closed",
    pass and guard_ok and inv and no_replay,
    "guard=" .. tostring(guard_ok) .. ";inv=" .. tostring(inv) ..
    ";bad=" .. L.fmt_entry(bad))
  L.info(probe, "negative_error_bad_delta", L.fmt_entry(bad))
end)

-- Runtime unsupported key surface: dynamic TGETV/TSETV with table/function
-- keys after a prior effect must decline at the exact key PC before committing
-- any key-specific M11 effect; state effect once; oracle parity; no replay.
L.guard(probe, "neg_unsupported_key", function()
  local src = [[
local function f(t, k)
  t.foo = t.foo + 1
  local v = t[k]
  t[k] = v
  return v, t.foo
end
return f
]]
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = make_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local tw = { foo = 1, bar = 5 }
    local warm = L.pcall_capture(f, tw, "bar")
    local wstate = L.stable(tw, {}, 0)
    local tk = { foo = 1, bar = 5 }
    local e0 = L.entry_stats()
    local bad1 = L.pcall_capture(f, tk, {})
    local e1 = L.entry_stats()
    meta.bad_table_delta = L.stats_delta(e1, e0)
    local tf = { foo = 1, bar = 5 }
    local e2 = L.entry_stats()
    local bad2 = L.pcall_capture(f, tf, function() return 1 end)
    local e3 = L.entry_stats()
    meta.bad_func_delta = L.stats_delta(e3, e2)
    return "warm=" .. warm .. "|wt=" .. wstate .. "|bad1=" .. bad1 ..
           "|tk=" .. L.stable(tk, {}, 0) .. "|bad2=" .. bad2 ..
           "|tf=" .. L.stable(tf, {}, 0)
  end
  local o1, o2, dm = L.dual_run(probe, "neg_unsupported_key", src, runner, prepare)
  L.sem(probe, "negative_unsupported_key_state", o2)
  if L.is_oracle then return end
  local sem_ok = (o1 == o2)
  local dcomp = dm.d_compile.entry
  local drun = dm.d_run.entry
  local bt = meta.bad_table_delta or {}
  local bf = meta.bad_func_delta or {}
  local inv = o2:find("warm=OK:n=2:5,2|wt={\"bar\"=5;\"foo\"=2}|", 1, true) ~= nil and
              o2:find("|bad1=OK:n=2:nil,2|tk={\"bar\"=5;\"foo\"=2}|", 1, true) ~= nil and
              o2:find("|bad2=OK:n=2:nil,2|tf={\"bar\"=5;\"foo\"=2}", 1, true) ~= nil
  local accepted = meta.okc == true and meta.res == meta.f and
                   dcomp.complete == true and (dcomp.compiled or 0) >= 1
  local guard_ok = L.guard_declined(bt) and L.guard_declined(bf)
  local no_replay = (bt.executed or 0) == 0 and (bf.executed or 0) == 0 and
                    (bt.replays or 0) == 0 and (bf.replays or 0) == 0 and
                    (drun.replays or 0) == 0
  local pass = sem_ok and inv and function_unchanged(meta) and accepted and
               guard_ok and no_replay and (drun.executed or 0) >= 1
  L.crit(probe, "P9", "negative_unsupported_key_pre_effect", pass,
    "sem=" .. tostring(sem_ok) .. ";inv=" .. tostring(inv) ..
    ";guard=" .. tostring(guard_ok) .. ";no_replay=" .. tostring(no_replay) ..
    ";bt=" .. L.fmt_entry(bt) .. ";bf=" .. L.fmt_entry(bf) ..
    ";d_run=" .. L.fmt_entry(drun) .. ";err=" .. L.enc(tostring(meta.cerr or "")))
  L.crit(probe, "P2", "negative_unsupported_key_no_replay",
    pass and no_replay,
    "bt=" .. L.fmt_entry(bt) .. ";bf=" .. L.fmt_entry(bf))
  L.crit(probe, "S10", "negative_unsupported_key_fail_closed",
    pass and guard_ok and inv and no_replay,
    "guard=" .. tostring(guard_ok) .. ";inv=" .. tostring(inv) ..
    ";bt=" .. L.fmt_entry(bt) .. ";bf=" .. L.fmt_entry(bf))
  L.info(probe, "negative_unsupported_key_bad_table", L.fmt_entry(bt))
  L.info(probe, "negative_unsupported_key_bad_func", L.fmt_entry(bf))
end)

L.finish(probe)
