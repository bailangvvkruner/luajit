-- Verifier-owned M12-S1 P09 negative fail-closed surface probe.
-- Static unsupported bytecode/shapes (calls, varargs, SETUPVAL, global writes,
-- CAT, LEN, child/nojit/iloop proto flags, FFI, coroutine yield) must reject
-- at opt-in before any effect while preserving original function bytecode and
-- identity; runtime unsupported key types (table/function/thread/userdata/
-- cdata) must decline pre-effect at the dynamic store PC; no replay, no marker/
-- registry corruption; oracle semantics parity.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_negative"
L.header(probe)
local bit = require("bit")

local function make_prepare(meta, pre_hook, post_hook)
  return function(vals, _o1, dmeta)
    local f = vals[1]
    meta.f = f
    meta.i0 = debug.getinfo(f, "S")
    meta.dump0 = string.dump(f)
    if pre_hook then pre_hook(f) end
    local okc, res, cerr = L.compile_entry(f)
    if post_hook then post_hook(f) end
    meta.okc = okc; meta.res = res; meta.cerr = cerr
    L.record_compile(dmeta, f, okc, res, cerr)
    meta.i1 = debug.getinfo(f, "S")
    meta.dump1 = string.dump(f)
    return nil
  end
end

local function function_unchanged(meta)
  return meta.i0 and meta.i1 and meta.i0.what == "Lua" and
         meta.i1.what == "Lua" and
         meta.i0.linedefined == meta.i1.linedefined and
         meta.i0.lastlinedefined == meta.i1.lastlinedefined and
         meta.dump0 == meta.dump1
end

local function pcall_state_runner(kind)
  return function(vals)
    local f = vals[1]
    if kind == "vararg" then
      local t = { foo = 1 }
      local r = L.pcall_capture(f, t, 7, 8)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    elseif kind == "upval" then
      local t1 = { foo = 1 }
      local r1 = L.pcall_capture(f, t1)
      local t2 = { foo = 10 }
      local r2 = L.pcall_capture(f, t2)
      return "r1=" .. r1 .. "|t1=" .. L.stable(t1, {}, 0) ..
             "|r2=" .. r2 .. "|t2=" .. L.stable(t2, {}, 0)
    elseif kind == "global" then
      rawset(_G, "G_M12S1_NEG", nil)
      local t = { foo = 1 }
      local r = L.pcall_capture(f, t)
      local g = rawget(_G, "G_M12S1_NEG")
      rawset(_G, "G_M12S1_NEG", nil)
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0) .. "|g=" .. tostring(g)
    elseif kind == "str" then
      local t = { foo = 1 }
      local r = L.pcall_capture(f, t, "abcd")
      return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
    elseif kind == "coroutine" then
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
    local t = { foo = 1, bar = 0 }
    local r = L.pcall_capture(f, t, 2)
    return "r=" .. r .. "|t=" .. L.stable(t, {}, 0)
  end
end

local function reject_case(label, src, runner_or_kind, opts)
  opts = opts or {}
  local runner = type(runner_or_kind) == "function" and runner_or_kind or
                 pcall_state_runner(runner_or_kind)
  L.guard(probe, "neg_" .. label, function()
    local meta = {}
    local prepare = nil
    if not L.is_oracle then
      prepare = make_prepare(meta, opts.pre_hook, opts.post_hook)
    end
    local o1, o2, dm = L.dual_run(probe, "neg_" .. label, src, runner, prepare)
    L.sem(probe, "negative_" .. label .. "_state", o2)
    if L.is_oracle then return end
    local dcomp = dm.d_compile.entry
    local drun = dm.d_run.entry
    local rejected = meta.okc == false and meta.res == nil and
                     L.is_reject_error(meta.cerr) and
                     dcomp.complete == true and dcomp.keys_exact == true and
                     (dcomp.rejected or 0) >= 1 and
                     (dcomp.compiled or 0) == 0 and
                     (dcomp.executed or 0) == 0 and
                     (dcomp.deopts or 0) == 0 and
                     (dcomp.guard_failures or 0) == 0 and
                     (dcomp.replays or 0) == 0
    local run_zero = drun.complete == true and drun.keys_exact == true and
                     L.entry_zero_all(drun)
    local unchanged = function_unchanged(meta)
    local sem_ok = (o1 == o2)
    local pass = sem_ok and rejected and run_zero and unchanged
    L.crit(probe, "P09", "negative_" .. label .. "_optin_reject_pre_effect",
      pass,
      "sem=" .. tostring(sem_ok) .. ";okc=" .. tostring(meta.okc) ..
      ";rejected=" .. tostring(rejected) ..
      ";run_zero=" .. tostring(run_zero) ..
      ";unchanged=" .. tostring(unchanged) ..
      ";err=" .. L.enc(tostring(meta.cerr or "")) ..
      ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun))
    L.crit(probe, "P09", "negative_" .. label .. "_no_marker_corruption",
      pass and unchanged and run_zero,
      "unchanged=" .. tostring(unchanged) .. ";run_zero=" .. tostring(run_zero) ..
      ";dump_same=" .. tostring(meta.dump0 == meta.dump1))
  end)
end

-- Static unsupported bytecode/shape surfaces.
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
  G_M12S1_NEG = 9
  return t.foo, G_M12S1_NEG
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

reject_case("child_proto", [[
local function f(t)
  local function child(x) return x + 1 end
  t.foo = t.foo + 1
  return child(t.foo)
end
return f
]], "call")

reject_case("nojit_flag", [[
local function f(t, x)
  t.foo = t.foo + 1
  t.bar = x + 1
  return t.foo, t.bar
end
return f
]], "call", {
  pre_hook = function(f)
    if not (L.jit and type(L.jit.off) == "function") then
      error("JIT required for nojit flag probe")
    end
    local ok = pcall(L.jit.off, f, true)
    if not ok then error("jit.off(f,true) failed") end
    if L.ju and type(L.ju.funcinfo) == "function" then
      local fi = L.ju.funcinfo(f)
      if fi and fi.nojit ~= true then
        error("jit.off(f,true) did not set nojit flag")
      end
    end
  end,
  post_hook = function(f)
    if not (L.jit and type(L.jit.on) == "function") then
      error("JIT required to restore nojit flag")
    end
    local ok = pcall(L.jit.on, f, true)
    if not ok then error("jit.on(f,true) restore failed") end
    if L.ju and type(L.ju.funcinfo) == "function" then
      local fi = L.ju.funcinfo(f)
      if fi and fi.nojit == true then
        error("jit.on(f,true) did not clear nojit flag")
      end
    end
  end,
})

reject_case("ffi_cdata", [[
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

-- FFI proto layout helper for setting PROTO_ILOOP; verifier diagnostic only.
-- Layout derived from src/lj_obj.h under GC64: GCfuncL.pc offset 32,
-- sizeof(GCproto)=112, flags offset 61. Validated against known vararg/child
-- proto flags before use; flag always restored immediately after opt-in.
local function proto_flags_ptr(f, ffi)
  local addr = L.obj_addr(f)
  if not addr then error("proto_flags_ptr: no function address") end
  local pc64 = ffi.cast("uint64_t*", addr + 32)[0]
  local pc = tonumber(ffi.cast("uintptr_t", pc64))
  if not pc or pc < 4096 then error("proto_flags_ptr: bad pc") end
  local proto = pc - 112
  return ffi.cast("uint8_t*", proto + 61), addr
end

local function validate_proto_layout(ffi)
  local vals = L.fresh(probe, "p09_proto_layout", [[
local function v(...) return ... end
local function c() local function g() return 1 end return g end
return v, c
]])
  local vf, cf = vals[1], vals[2]
  local vp = proto_flags_ptr(vf, ffi)
  local cp = proto_flags_ptr(cf, ffi)
  if bit.band(vp[0], 0x02) == 0 then
    error("proto layout check: vararg flag missing")
  end
  if bit.band(cp[0], 0x01) == 0 then
    error("proto layout check: child flag missing")
  end
end

L.guard(probe, "neg_iloop_flag", function()
  local okf, ffi = pcall(require, "ffi")
  if not okf then error("FFI required for iloop flag probe") end
  local saved = nil
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = make_prepare(meta,
      function(f)
        validate_proto_layout(ffi)
        local p = proto_flags_ptr(f, ffi)
        saved = { p = p, old = p[0] }
        p[0] = bit.bor(p[0], 0x10)  -- PROTO_ILOOP
      end,
      function(f)
        if saved then
          saved.p[0] = saved.old
          saved = nil
        end
        local p = proto_flags_ptr(f, ffi)
        if bit.band(p[0], 0x10) ~= 0 then
          error("iloop flag restore failed")
        end
      end)
  end
  local src = [[
local function f(t, x)
  t.foo = t.foo + 1
  t.bar = x + 1
  return t.foo, t.bar
end
return f
]]
  local o1, o2, dm = L.dual_run(probe, "neg_iloop_flag", src,
                                pcall_state_runner("call"), prepare)
  L.sem(probe, "negative_iloop_flag_state", o2)
  if L.is_oracle then return end
  local dcomp = dm.d_compile.entry
  local drun = dm.d_run.entry
  local rejected = meta.okc == false and meta.res == nil and
                   L.is_reject_error(meta.cerr) and
                   dcomp.complete == true and dcomp.keys_exact == true and
                   (dcomp.rejected or 0) >= 1 and (dcomp.compiled or 0) == 0
  local run_zero = drun.complete == true and drun.keys_exact == true and
                   L.entry_zero_all(drun)
  local unchanged = function_unchanged(meta)
  local pass = (o1 == o2) and rejected and run_zero and unchanged and
               saved == nil
  L.crit(probe, "P09", "negative_iloop_flag_optin_reject_pre_effect", pass,
    "sem=" .. tostring(o1 == o2) .. ";okc=" .. tostring(meta.okc) ..
    ";rejected=" .. tostring(rejected) ..
    ";run_zero=" .. tostring(run_zero) ..
    ";unchanged=" .. tostring(unchanged) ..
    ";restored=" .. tostring(saved == nil) ..
    ";err=" .. L.enc(tostring(meta.cerr or "")) ..
    ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun))
  L.crit(probe, "P09", "negative_iloop_flag_restore_no_corruption",
    pass and unchanged and (saved == nil),
    "unchanged=" .. tostring(unchanged) .. ";restored=" .. tostring(saved == nil))
end)

-- Runtime unsupported key types: table/function/thread/userdata/cdata dynamic
-- keys decline pre-effect at TSETV; oracle bytecode stores each key once;
-- no prior effect, no store commit, no replay.
L.guard(probe, "unsupported_key_types_runtime", function()
  local okf, ffi = pcall(require, "ffi")
  if not okf then error("FFI required for cdata key probe") end
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local src = [[
local function f(t, k, v)
  t[k] = v
  return t[k]
end
return f
]]
  local function runner(vals)
    local f = vals[1]
    local keys = {
      { tag = "table" },
      function() return 1 end,
      coroutine.create(function() end),
      io.stdout,
      ffi.new("int[1]", 3),
    }
    local e0 = L.entry_stats()
    local out, ts = {}, {}
    for i = 1, #keys do
      local t = {}
      ts[i] = t
      out[i] = L.pcall_capture(f, t, keys[i], i)
    end
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    local val = true
    for i = 1, #keys do
      if ts[i][keys[i]] ~= i then val = false end
    end
    meta.val = val
    return "out=" .. table.concat(out, ",") .. "|val=" .. tostring(val)
  end
  local o1, o2, dm = L.dual_run(probe, "neg_key_types", src, runner, prepare)
  L.sem(probe, "negative_key_types_state", o2)
  if L.is_oracle then return end
  local d = meta.call_delta or {}
  local stats_ok = d.complete == true and d.keys_exact == true and
                   d.executed == 0 and d.alloc_commits == 0 and
                   d.store_commits == 0 and d.deopts >= 5 and
                   d.guard_failures >= 5 and d.postcommit_deopts == 0 and
                   d.declined == 0 and d.replays == 0
  local inv = o2:find("|val=true", 1, true) ~= nil
  local ccrit = L.crit_entry_compile(probe, "P09", "key_types_compile", dm)
  local pass = o1 == o2 and inv and meta.val and meta.okc == true and
               L.debug_stable(meta, dm) and stats_ok and ccrit
  L.crit(probe, "P09", "unsupported_key_types_table_func_thread_udata_cdata",
    pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";stats=" .. L.fmt_entry(d))
end)

L.exit(probe)
