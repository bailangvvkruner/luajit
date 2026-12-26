-- Systematic GC correctness matrix: weak tables, finalizers, allocator
-- limits, emergency GC, meminfo accounting and existing GC options.
-- Deterministic and self-contained; run with default JIT and -joff.

local ffi_ok, ffi = pcall(require, "ffi")

local function check(cond, msg)
  if not cond then error("gc_matrix: " .. tostring(msg), 2) end
end

local function count(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

local function fullgc()
  collectgarbage("collect")
end

local function fullgc2()
  collectgarbage("collect")
  collectgarbage("collect")
end

local function err_mem(err)
  return type(err) == "string" and err:find("not enough memory", 1, true) ~= nil
end

local GC_TYPE_NAMES = {"string", "table", "function", "thread", "proto",
                       "upvalue", "userdata", "cdata", "trace"}
local AUX_NAMES = {"stack", "table", "strbuf", "strtab", "ctype",
                   "jit", "mcode", "gcstate", "other"}

local function check_meminfo(m, where, expected_limit)
  where = where or "meminfo"
  if expected_limit == nil then
    expected_limit = collectgarbage("getallocatorlimit")
  end
  check(type(m) == "table", where .. ": not a table")
  check(m.total == m.gc_total + m.aux_total, where .. ": total mismatch")
  check(m.types_total == m.gc_total, where .. ": types_total mismatch")
  check(m.allocated == m.total, where .. ": allocated mismatch")
  check(m.limit == expected_limit, where .. ": limit mismatch")
  check(m.peak >= m.total, where .. ": peak < total")
  check(math.abs(m.kb * 1024 - m.total) < 1, where .. ": kb mismatch")
  local sum = 0
  for _, name in ipairs(GC_TYPE_NAMES) do
    local t = m.types[name]
    check(type(t) == "table", where .. ": missing type " .. name)
    check(type(t.count) == "number" and t.count >= 0 and
          t.count == math.floor(t.count), where .. ": bad count " .. name)
    check(type(t.bytes) == "number" and t.bytes >= 0,
          where .. ": bad bytes " .. name)
    sum = sum + t.bytes
  end
  check(sum == m.gc_total, where .. ": types bytes mismatch")
  local asum = 0
  for _, name in ipairs(AUX_NAMES) do
    local v = m.aux[name]
    check(type(v) == "number" and v >= 0, where .. ": bad aux " .. name)
    asum = asum + v
  end
  check(asum == m.aux_total, where .. ": aux bytes mismatch")
  check(type(m.gc) == "table", where .. ": missing gc table")
  check(type(m.gc.threshold) == "number", where .. ": threshold type")
  check(type(m.gc.state) == "string", where .. ": gc state type")
  check(type(m.running) == "boolean" and type(m.paused) == "boolean" and
        m.running ~= m.paused, where .. ": running/paused")
  check(type(m.cycles) == "number" and type(m.limit_hits) == "number" and
        type(m.emergency_gc) == "number" and type(m.limit_errors) == "number",
        where .. ": counters")
  return m
end

-- ------------------------------------------------------------------------
-- Weak tables: values, keys, both, key types, ephemeron/weak-key policy.
-- ------------------------------------------------------------------------

local function weak_values_setup()
  local w = setmetatable({}, {__mode = "v"})
  local held = {}
  for i = 1, 3 do
    local o = {i}
    held[i] = o
    w["h" .. i] = o
  end
  w[1] = {}
  w[2] = function() end
  w[3] = newproxy(true)
  w[4] = "strval"
  w[5] = 42
  w[6] = {}
  w[7] = ffi_ok and ffi.new("int[1]") or {}
  w.nested = {1, 2}
  return w, held
end

local wv, heldv = weak_values_setup()
fullgc2()
for i = 1, 3 do
  check(wv["h" .. i] == heldv[i], "weak value held item lost")
end
check(wv[1] == nil, "weak value table not cleared")
check(wv[2] == nil, "weak value function not cleared")
check(wv[3] == nil, "weak value userdata not cleared")
check(wv[7] == nil, "weak value cdata not cleared")
check(wv[4] == "strval", "string weak value must be preserved")
check(wv[5] == 42, "number weak value must be preserved")
check(wv.nested == nil, "weak value nested table not cleared")
heldv = nil
wv = nil
fullgc2()
check(count(collectgarbage("meminfo")) > 0, "meminfo sanity")

local function weak_keys_setup()
  local w = setmetatable({}, {__mode = "k"})
  local held = {}
  do
    local k = {}
    held[1] = k
    w[k] = "held"
  end
  do local k = {}; w[k] = "dead_table" end
  do local k = function() end; w[k] = "dead_func" end
  do local k = newproxy(true); w[k] = "dead_udata" end
  w["str_key"] = "str"
  w[17] = "num"
  if ffi_ok then
    do local k = ffi.new("int[1]"); w[k] = "dead_cdata" end
  end
  return w, held
end

local wk, heldk = weak_keys_setup()
fullgc2()
check(count(wk) == 3, "weak keys did not clear collectable keys")
check(wk[heldk[1]] == "held", "held weak key entry lost")
check(wk.str_key == "str", "string weak key must be preserved")
check(wk[17] == "num", "number weak key must be preserved")
heldk = nil
wk = nil
fullgc2()

local function weak_both_setup()
  local w = setmetatable({}, {__mode = "kv"})
  local held = {}
  do
    local k, v = {}, {}
    held[1], held[2] = k, v
    w[k] = v
  end
  w["str_key"] = "str_val"
  w[2] = "num_val"
  do local k = {}; w[k] = "dead_key_val" end
  do local k = {}; w[k] = {} end
  w[3] = {}
  return w, held
end

local wb, heldb = weak_both_setup()
fullgc2()
check(count(wb) == 3, "weak both table did not clear dead entries")
check(wb[heldb[1]] == heldb[2], "held weak-key/weak-value pair lost")
check(wb.str_key == "str_val", "string weak key/value must be preserved")
check(wb[2] == "num_val", "number key/string value must be preserved")
check(wb[3] == nil, "weak both array value not cleared")
heldb = nil
wb = nil
fullgc2()

local function weak_all_dropped()
  local w = setmetatable({}, {__mode = "kv"})
  do local k = {}; w[k] = {} end
  w[1] = {}
  if ffi_ok then w[2] = ffi.new("int[1]") end
  return w
end

local we = weak_all_dropped()
fullgc2()
check(count(we) == 0, "weak table not fully cleared after collect")
we = nil
fullgc2()

-- LuaJIT preserves Lua 5.1 weak-key/strong-value semantics (no 5.2
-- ephemeron convergence): a weak-key table marks its values strongly, and a
-- key<->value cycle with no external root is retained. Lock the policy here.
local function strong_value_setup()
  local wk_ = setmetatable({}, {__mode = "k"})
  local wv_ = setmetatable({}, {__mode = "v"})
  do
    local k = {}
    local v = {}
    wk_[k] = v
    wv_[1] = v
  end
  return wk_, wv_
end

local swk, swv = strong_value_setup()
fullgc()
check(count(swk) == 0, "weak-key entry with dead key not cleared")
check(swv[1] ~= nil, "Lua 5.1 weak-key value must stay one cycle")
fullgc()
check(swv[1] == nil, "strong value of weak-key table not collected next cycle")
swk, swv = nil, nil
fullgc2()

local function ephemeron_policy_case()
  local wk_ = setmetatable({}, {__mode = "k"})
  local k = {}
  local v = {key = k}
  wk_[k] = v
  fullgc2()
  local n_before = count(wk_)
  local value_holds_key = (v.key == k)
  v = nil
  fullgc2()
  local n_after = count(wk_)
  return n_before, value_holds_key, n_after
end

local nbefore, valholds, nafter = ephemeron_policy_case()
check(nbefore == 1 and valholds, "ephemeron key reachable from value lost")
check(nafter == 1, "Lua 5.1 non-ephemeron cycle policy changed")

-- Ordering: weak values cleared before __gc; finalizing userdata key is
-- marked during the finalizer cycle and cleared on the next cycle.
local function weak_finalizer_setup()
  local wk_ = setmetatable({}, {__mode = "k"})
  local wv_ = setmetatable({}, {__mode = "v"})
  local seen = {ran = 0, key_present = false, val_cleared = false}
  do
    local u = newproxy(true)
    getmetatable(u).__gc = function(o)
      seen.ran = seen.ran + 1
      seen.key_present = (wk_[o] ~= nil)
      seen.val_cleared = (wv_[1] == nil)
    end
    wk_[u] = "value"
    wv_[1] = u
  end
  return wk_, wv_, seen
end

local fwk, fwv, fseen = weak_finalizer_setup()
fullgc()
check(fseen.ran == 1 and fseen.val_cleared,
      "weak value not cleared before finalizer")
check(fseen.key_present and count(fwk) == 1,
      "finalizing userdata weak key policy changed")
check(count(fwv) == 0, "weak value table entry remained after finalizer")
fullgc()
check(count(fwk) == 0 and fseen.ran == 1,
      "weak key not cleared after finalization")
fwk, fwv, fseen = nil, nil, nil
fullgc2()

-- ------------------------------------------------------------------------
-- Finalizers: order, run-once, resurrection, cycles, errors, stop/step.
-- ------------------------------------------------------------------------

local function finalizer_order_setup()
  local order = {}
  local a = newproxy(true)
  local b = newproxy(true)
  local c = newproxy(true)
  getmetatable(a).__gc = function() order[#order + 1] = "a" end
  getmetatable(b).__gc = function() order[#order + 1] = "b" end
  getmetatable(c).__gc = function() order[#order + 1] = "c" end
  return order
end

local forder = finalizer_order_setup()
fullgc2()
check(table.concat(forder, ",") == "c,b,a", "finalizer order changed")
fullgc()
check(table.concat(forder, ",") == "c,b,a", "finalizer re-ran")

local function finalizer_resurrection_setup()
  local box = {runs = 0}
  do
    local u = newproxy(true)
    getmetatable(u).__gc = function(o)
      box.runs = box.runs + 1
      box.saved = o
    end
  end
  return box
end

local fbox = finalizer_resurrection_setup()
fullgc2()
check(fbox.runs == 1 and fbox.saved ~= nil,
      "finalizer resurrection failed")
fbox.saved = nil
fullgc2()
check(fbox.runs == 1 and fbox.saved == nil,
      "resurrected finalized object finalized twice")

local function finalizer_cycle_setup()
  local box = {runs = 0}
  do
    local u = newproxy(true)
    local mt = getmetatable(u)
    mt.self = u
    mt.ref = {u}
    mt.__gc = function() box.runs = box.runs + 1 end
  end
  return box
end

local fcycle = finalizer_cycle_setup()
fullgc2()
check(fcycle.runs == 1, "self-cycle finalizer not run once")

local function finalizer_error_setup()
  local log = {}
  do
    local g = newproxy(true)
    getmetatable(g).__gc = function() log[#log + 1] = "good" end
    local e = newproxy(true)
    getmetatable(e).__gc = function()
      log[#log + 1] = "bad"
      error("gc_matrix_finalizer_error")
    end
  end
  return log
end

local flog = finalizer_error_setup()
local okerr, reserr = pcall(fullgc, fullgc)
check(okerr, "finalizer error aborted collectgarbage: " .. tostring(reserr))
fullgc2()
check(table.concat(flog, ",") == "bad,good",
      "finalizer error did not isolate following finalizers")
check(next({}) == nil, "VM unhealthy after finalizer error")

-- Weak-value resurrection: entry is cleared before __gc, resurrected object
-- remains alive but never re-enters the weak table or finalizes again.
local function weak_resurrect_setup()
  local wv_ = setmetatable({}, {__mode = "v"})
  local box = {runs = 0}
  do
    local u = newproxy(true)
    getmetatable(u).__gc = function(o)
      box.runs = box.runs + 1
      box.saved = o
    end
    wv_[1] = u
  end
  return wv_, box
end

local rwv, rbox = weak_resurrect_setup()
fullgc2()
check(rwv[1] == nil and rbox.runs == 1 and rbox.saved ~= nil,
      "weak-value resurrection semantics changed")
rbox.saved = nil
fullgc2()
check(rbox.runs == 1 and rwv[1] == nil,
      "weak-value resurrected object finalized twice")
rwv = nil
fullgc2()

-- Table __gc is ignored (Lua 5.1 compatibility), including set-on-existing.
local function table_finalizer_setup()
  local box = {called = false}
  local t = {}
  fullgc()
  setmetatable(t, {__gc = function() box.called = true end})
  return box
end

local tbox = table_finalizer_setup()
fullgc2()
check(not tbox.called, "table __gc unexpectedly invoked")

-- __gc added to a still-live userdata before it becomes unreachable works.
local function late_gc_setup()
  local late = false
  local u = newproxy(true)
  fullgc2()
  getmetatable(u).__gc = function() late = true end
  u = nil
  fullgc2()
  return late
end

check(late_gc_setup(), "__gc set on live existing userdata not honored")

-- Inherited proxy metatables share one finalizer per userdata.
local function inherited_proxy_setup()
  local runs = 0
  do
    local p = newproxy(true)
    getmetatable(p).__gc = function() runs = runs + 1 end
    local q = newproxy(p)
    check(q ~= p, "newproxy(p) failed")
  end
  return function() return runs end
end

local get_inherited = inherited_proxy_setup()
fullgc2()
check(get_inherited() == 2, "inherited proxy finalizer count mismatch")

-- Finalizer creating a new finalizable object.
local function child_finalizer_setup()
  local box = {child_runs = 0}
  do
    local p = newproxy(true)
    getmetatable(p).__gc = function()
      local c = newproxy(true)
      getmetatable(c).__gc = function() box.child_runs = box.child_runs + 1 end
      box.child = c
    end
  end
  return box
end

local cbox = child_finalizer_setup()
fullgc2()
check(cbox.child ~= nil and cbox.child_runs == 0,
      "finalizer-created object not kept alive")
cbox.child = nil
fullgc2()
check(cbox.child_runs == 1, "finalizer-created object finalizer not run")

-- Nested collectgarbage("collect") from a finalizer must not deadlock or
-- double-finalize pending objects.
local function nested_collect_setup()
  local runs = {a = 0, b = 0}
  do
    local a = newproxy(true)
    local b = newproxy(true)
    getmetatable(a).__gc = function()
      runs.a = runs.a + 1
      collectgarbage("collect")
    end
    getmetatable(b).__gc = function() runs.b = runs.b + 1 end
  end
  return runs
end

local nruns = nested_collect_setup()
fullgc2()
check(nruns.a == 1 and nruns.b == 1,
      "nested collect in finalizer misbehaved")

-- Finalizers do not run automatically while collector is stopped, and
-- collectgarbage("step") drives pending finalizers.
collectgarbage("collect")
collectgarbage("stop")
local stopfin = 0
local function drop_stop_fin()
  local u = newproxy(true)
  getmetatable(u).__gc = function() stopfin = stopfin + 1 end
end
drop_stop_fin()
do
  local junk = {}
  for i = 1, 500 do junk[i] = {i} end
end
check(stopfin == 0, "finalizer ran while collector stopped")
check(collectgarbage("isrunning") == false, "stop state not reflected")
collectgarbage("restart")
fullgc2()
check(stopfin == 1, "finalizer did not run after restart")

collectgarbage("collect")
collectgarbage("stop")
local stepfin = 0
local function drop_step_fin()
  local u = newproxy(true)
  getmetatable(u).__gc = function() stepfin = stepfin + 1 end
end
drop_step_fin()
local stepdone = false
for _ = 1, 20000 do
  if collectgarbage("step", 1000) then
    stepdone = true
    break
  end
end
check(stepdone and stepfin == 1, "collectgarbage('step') did not finalize")
collectgarbage("restart")
fullgc2()

-- OOM inside a finalizer is caught, but lj_err_mem() clears transient GC
-- flags. Regression: GC busy state must be restored so emergency GC keeps
-- working after a finalizer OOM.
local function alloc_big()
  return string.rep("x", 100000)
end

local function weak_entries_setup()
  local w = setmetatable({}, {__mode = "v"})
  w[1] = {}
  w[2] = {}
  return w
end

local function finalizer_oom_setup()
  local log = {ran = false}
  do
    local u = newproxy(true)
    getmetatable(u).__gc = function()
      log.ran = true
      local t = {}
      for i = 1, 10000 do t[i] = {i, "s" .. i} end
    end
  end
  return log
end

collectgarbage("collect")
local oomlog = finalizer_oom_setup()
local m_pre = check_meminfo(collectgarbage("meminfo"), "pre finalizer OOM")
local base_pre = collectgarbage("allocated")
collectgarbage("setallocatorlimit", base_pre + 2048)
local ok_fin, err_fin = pcall(collectgarbage, "collect")
collectgarbage("setallocatorlimit", 0)
check(ok_fin and oomlog.ran, "finalizer OOM escaped or did not run")
local m_post = check_meminfo(collectgarbage("meminfo"), "post finalizer OOM")
check(m_post.limit == 0 and m_post.total == m_post.gc_total + m_post.aux_total,
      "meminfo corrupted after finalizer OOM")
check(m_post.limit_errors > m_pre.limit_errors or
      m_post.limit_hits > m_pre.limit_hits, "limit counters not updated")

local eweak = weak_entries_setup()
check(count(eweak) == 2, "weak setup failed")
local m_em0 = check_meminfo(collectgarbage("meminfo"), "before recovery emergency")
local base_em = collectgarbage("allocated")
collectgarbage("setallocatorlimit", base_em + 1024)
local ok_em, err_em = pcall(alloc_big)
collectgarbage("setallocatorlimit", 0)
check(not ok_em and err_mem(err_em), "emergency allocation should fail cleanly")
local m_em1 = check_meminfo(collectgarbage("meminfo"), "after recovery emergency")
check(m_em1.emergency_gc > m_em0.emergency_gc,
      "emergency GC disabled after finalizer OOM")
check(count(eweak) == 0, "weak table not cleared by recovery emergency GC")
eweak = nil
fullgc2()

-- Finalizer catches OOM internally and returns normally: caught OOM must
-- also restore GC busy state.
local function inner_pcall_fin_setup()
  local box = {done = false, caught = false}
  do
    local u = newproxy(true)
    getmetatable(u).__gc = function()
      local ok, err = pcall(function()
        local t = {}
        for i = 1, 10000 do t[i] = {i} end
      end)
      box.done = true
      box.caught = (not ok) and err_mem(err)
    end
  end
  return box
end

collectgarbage("collect")
local ibox = inner_pcall_fin_setup()
local m_i0 = check_meminfo(collectgarbage("meminfo"), "before inner OOM finalizer")
local base_i = collectgarbage("allocated")
collectgarbage("setallocatorlimit", base_i + 512)
local ok_i, err_i = pcall(collectgarbage, "collect")
collectgarbage("setallocatorlimit", 0)
check(ok_i and ibox.done and ibox.caught,
      "finalizer inner pcall OOM handling failed")

local iweak = weak_entries_setup()
local m_i1 = check_meminfo(collectgarbage("meminfo"), "before inner recovery")
local base_i2 = collectgarbage("allocated")
collectgarbage("setallocatorlimit", base_i2 + 1024)
local ok_i2, err_i2 = pcall(alloc_big)
collectgarbage("setallocatorlimit", 0)
check(not ok_i2 and err_mem(err_i2), "inner OOM emergency did not fail cleanly")
local mok, mmi = pcall(collectgarbage, "meminfo")
check(mok and type(mmi) == "table", "meminfo pcall after inner OOM")
local m_i2 = check_meminfo(mmi, "after inner recovery")
check(m_i2.emergency_gc > m_i1.emergency_gc,
      "emergency GC disabled after inner finalizer OOM")
check(count(iweak) == 0, "weak table not cleared after inner finalizer OOM")
iweak = nil
fullgc2()

-- ------------------------------------------------------------------------
-- FFI cdata: weak keys/values, finalizers, ffi.gc removal and recent bit.
-- ------------------------------------------------------------------------

if ffi_ok then
  local function cdata_weak_setup()
    local wk_ = setmetatable({}, {__mode = "k"})
    local wv_ = setmetatable({}, {__mode = "v"})
    local box = {runs = 0}
    do
      local cd = ffi.new("int[1]")
      ffi.gc(cd, function(o)
        box.runs = box.runs + 1
        box.saved = o
      end)
      wk_[cd] = "v"
      wv_[1] = cd
    end
    do
      local cd = ffi.new("int[1]")
      wk_[cd] = "plain"
    end
    return wk_, wv_, box
  end

  local cwk, cwv, cwbox = cdata_weak_setup()
  fullgc2()
  check(cwbox.runs == 1 and cwbox.saved ~= nil,
        "cdata finalizer/resurrection failed")
  check(cwv[1] == nil and count(cwk) == 0,
        "weak cdata entries not cleared")
  cwbox.saved = nil
  fullgc2()
  check(cwbox.runs == 1, "cdata finalized twice")
  cwk, cwv, cwbox = nil, nil, nil
  fullgc2()

  local function removed_fin_setup()
    local box = {runs = 0}
    do
      local cd = ffi.new("int[1]")
      ffi.gc(cd, function() box.runs = box.runs + 1 end)
      ffi.gc(cd, nil)
    end
    return box
  end

  local rbox2 = removed_fin_setup()
  fullgc2()
  check(rbox2.runs == 0, "ffi.gc(cd, nil) did not remove finalizer")

  local function fill_var_cdata(keep)
    for i = 1, 80 do
      local cd = ffi.new("int[?]", 16)
      cd[0] = i
      keep[i] = cd
    end
  end

  local function drop_finalizable_cdata(box)
    local cd = ffi.new("int[?]", 8)
    ffi.gc(cd, function() box.runs = box.runs + 1 end)
  end

  collectgarbage("collect")
  local m0 = check_meminfo(collectgarbage("meminfo"), "cdata baseline")
  local cbase = collectgarbage("allocated")
  collectgarbage("setallocatorlimit", cbase + 200000)
  local keep = {}
  fill_var_cdata(keep)
  fullgc()
  local cbox2 = {runs = 0}
  drop_finalizable_cdata(cbox2)
  local m1 = check_meminfo(collectgarbage("meminfo"), "cdata under limit")
  check(m1.limit == cbase + 200000, "cdata limit lost")
  check(m1.types.cdata.count >= m0.types.cdata.count + 80,
        "variable cdata count not tracked under limit")
  for i = 1, 80 do
    check(keep[i][0] == i, "variable cdata corrupted under limit")
  end
  local bytes1 = m1.types.cdata.bytes
  keep = nil
  collectgarbage("setallocatorlimit", 0)
  fullgc2()
  check(cbox2.runs == 1, "cdata finalizer did not run after limit clear")
  local m2 = check_meminfo(collectgarbage("meminfo"), "cdata after recover")
  check(m2.limit == 0, "cdata limit not cleared")
  check(m2.types.cdata.count <= m0.types.cdata.count + 1,
        "variable cdata leaked/corrupted (recent flag collision?)")
  check(m2.types.cdata.bytes <= bytes1, "cdata bytes grew after collect")
  m0, m1, m2, cbox2 = nil, nil, nil, nil
  fullgc2()
end

-- ------------------------------------------------------------------------
-- Allocator limit / emergency GC / accounting / recent-list dedup.
-- ------------------------------------------------------------------------

-- Recent-list dedup under an active limit (interned strings and open
-- upvalue reuse must not grow/overflow recent tracking).
collectgarbage("collect")
local rbase = collectgarbage("allocated")
collectgarbage("setallocatorlimit", rbase + 65536)
local reused = 0
for _ = 1, 5000 do
  local s = ("abcdef"):sub(1, 3)
  if s == "abc" then reused = reused + 1 end
end
check(reused == 5000, "string reuse loop failed")
collectgarbage("setallocatorlimit", 0)
check(reused == 5000, "string reuse under limit failed")
fullgc2()

local function reuse_open_uv(n)
  local x = 0
  local sum = 0
  for _ = 1, n do
    local f = function() return x end
    sum = sum + f()
  end
  return sum
end

collectgarbage("collect")
rbase = collectgarbage("allocated")
collectgarbage("setallocatorlimit", rbase + 65536)
local ok_uv, res_uv = pcall(reuse_open_uv, 1000)
collectgarbage("setallocatorlimit", 0)
check(ok_uv and res_uv == 0 or err_mem(res_uv),
      "open upvalue reuse under limit failed badly")
fullgc2()

-- Limit below live set: emergency GC runs, allocation still fails cleanly.
collectgarbage("collect")
local m_live0 = check_meminfo(collectgarbage("meminfo"), "live baseline")
local live_base = collectgarbage("allocated")
local function alloc_one() return {} end
collectgarbage("setallocatorlimit", math.floor(live_base / 2))
local ok_live, err_live = pcall(alloc_one)
collectgarbage("setallocatorlimit", 0)
check(not ok_live and err_mem(err_live),
      "limit below live set did not raise clean OOM")
local m_live1 = check_meminfo(collectgarbage("meminfo"), "live after OOM")
check(m_live1.limit_hits > m_live0.limit_hits, "limit_hits not updated")
check(m_live1.limit_errors > m_live0.limit_errors, "limit_errors not updated")
check(m_live1.emergency_gc > m_live0.emergency_gc or
      m_live1.cycles > m_live0.cycles, "no GC attempted on limit OOM")
local check_recovery = {}
for i = 1, 200 do check_recovery[i] = {i, string.rep("r", 32)} end
check(#check_recovery == 200 and check_recovery[200][1] == 200,
      "VM did not recover after OOM")
check_recovery = nil
fullgc2()

-- Headroom boundary: fits or fails cleanly.
local function make_hstr() return string.rep("h", 2000) end
local function make_bigstr() return string.rep("z", 20000) end
collectgarbage("collect")
local b_fit = collectgarbage("allocated")
collectgarbage("setallocatorlimit", b_fit + 12000)
local ok_fit, str_fit = pcall(make_hstr)
collectgarbage("setallocatorlimit", 0)
check(ok_fit and #str_fit == 2000, "headroom allocation did not fit")
str_fit = nil
collectgarbage("collect")
local b_nofit = collectgarbage("allocated")
local m_nf0 = check_meminfo(collectgarbage("meminfo"), "nofit baseline")
b_nofit = collectgarbage("allocated")
collectgarbage("setallocatorlimit", b_nofit + 2048)
local ok_nf, err_nf = pcall(make_bigstr)
collectgarbage("setallocatorlimit", 0)
check(not ok_nf and err_mem(err_nf), "over-limit allocation did not fail")
local m_nf1 = check_meminfo(collectgarbage("meminfo"), "nofit after")
check(m_nf1.limit_hits > m_nf0.limit_hits and
      m_nf1.limit_errors > m_nf0.limit_errors, "boundary counters missing")
fullgc2()

-- meminfo under active limit uses bypass and stays consistent.
collectgarbage("collect")
local b_mi = collectgarbage("allocated")
local lim_mi = b_mi + 4096
collectgarbage("setallocatorlimit", lim_mi)
local m_limit_raw = collectgarbage("meminfo")
collectgarbage("setallocatorlimit", 0)
local m_limit = check_meminfo(m_limit_raw, "under active limit", lim_mi)
check(m_limit.limit == lim_mi, "active limit not reflected")
local m_afterlimit = check_meminfo(collectgarbage("meminfo"), "after limit")
check(m_afterlimit.limit == 0, "limit not cleared in meminfo")
m_limit, m_afterlimit = nil, nil
fullgc2()

-- Pause/stepmul/stop/restart/threshold sanity.
local oldpause = collectgarbage("setpause", 150)
local oldmul = collectgarbage("setstepmul", 220)
check(type(oldpause) == "number" and type(oldmul) == "number",
      "setpause/setstepmul return type")
local m_opt = check_meminfo(collectgarbage("meminfo"), "options set")
check(m_opt.gc.pause == 150 and m_opt.gc.stepmul == 220,
      "pause/stepmul not reflected in meminfo")
check(collectgarbage("setpause", oldpause) == 150, "setpause old mismatch")
check(collectgarbage("setstepmul", oldmul) == 220, "setstepmul old mismatch")
collectgarbage("restart")
check(collectgarbage("isrunning") == true, "restart failed")

fullgc()
local th_before = check_meminfo(collectgarbage("meminfo"), "threshold before")
local base_th = collectgarbage("allocated")
collectgarbage("setallocatorlimit", base_th + 4096)
local th_cap_raw = collectgarbage("meminfo")
collectgarbage("setallocatorlimit", 0)
local th_capped = check_meminfo(th_cap_raw, "threshold capped", base_th + 4096)
if th_before.gc.threshold ~= 9007199254740992 then
  check(th_capped.gc.threshold <= base_th + 4096,
        "threshold not capped to active limit")
end
local th_restored = check_meminfo(collectgarbage("meminfo"), "threshold restore")
check(th_restored.gc.threshold == th_before.gc.threshold,
      "threshold not restored after clearing limit")
th_before, th_capped, th_restored = nil, nil, nil

collectgarbage("collect")
local base_st = collectgarbage("allocated")
local lim_st = base_st + 4096
collectgarbage("setallocatorlimit", lim_st)
check(type(collectgarbage("step", 0)) == "boolean", "step return type")
local m_st_raw = collectgarbage("meminfo")
collectgarbage("setallocatorlimit", 0)
local m_st = check_meminfo(m_st_raw, "after limit step", lim_st)
check(m_st.gc.threshold <= lim_st,
      "threshold exceeded limit after step")
m_st = nil
fullgc2()

-- Emergency GC skips finalizers and stack/strtab/tmpbuf shrink, but still
-- clears weak tables and preserves stopped state.
collectgarbage("collect")
for _ = 1, 4 do collectgarbage("collect") end
collectgarbage("stop")

local function deep_recurse(n)
  if n <= 0 then return 0 end
  return 1 + deep_recurse(n - 1)
end
check(pcall(deep_recurse, 2000), "deep recursion failed")

do
  local held = {}
  for i = 1, 3000 do held[i] = "uniq_" .. i .. "_" .. (i * 7) end
end
local fmtstr = string.format("%s", string.rep("z", 30000))
check(#fmtstr == 30000, "tmpbuf growth failed")
fmtstr = nil

local shweak = setmetatable({}, {__mode = "v"})
for i = 1, 200 do shweak[i] = {i} end
local shfin = 0
local function drop_shrink_fin()
  local u = newproxy(true)
  getmetatable(u).__gc = function() shfin = shfin + 1 end
end
drop_shrink_fin()

local m_sh0 = collectgarbage("meminfo")
check(m_sh0.total == m_sh0.gc_total + m_sh0.aux_total,
      "shrink baseline meminfo mismatch")
local stack0, strtab0, strbuf0, egc0 =
  m_sh0.aux.stack, m_sh0.aux.strtab, m_sh0.aux.strbuf, m_sh0.emergency_gc
m_sh0 = nil
local base_sh = collectgarbage("allocated")
collectgarbage("setallocatorlimit", math.floor(base_sh / 2))
local ok_sh, err_sh = pcall(alloc_big)
check(not ok_sh and err_mem(err_sh), "emergency big allocation did not fail")
local m_sh1 = collectgarbage("meminfo")
check(m_sh1.aux.stack == stack0, "emergency GC shrank stack")
check(m_sh1.aux.strtab == strtab0, "emergency GC shrank string table")
check(m_sh1.aux.strbuf == strbuf0, "emergency GC shrank temp buffer")
check(m_sh1.emergency_gc > egc0, "emergency GC did not run")
check(shfin == 0, "emergency GC ran finalizer")
check(count(shweak) == 0, "emergency GC did not clear weak table")
check(collectgarbage("isrunning") == false,
      "emergency GC restarted stopped collector")
m_sh1 = nil
collectgarbage("setallocatorlimit", 0)
collectgarbage("restart")
fullgc2()
local m_sh2 = check_meminfo(collectgarbage("meminfo"), "after normal shrink")
check(shfin == 1, "deferred finalizer did not run after restart")
check(count(shweak) == 0, "weak table not cleared after restart")
check(m_sh2.aux.stack < stack0, "normal GC did not shrink stack")
check(m_sh2.aux.strtab < strtab0, "normal GC did not shrink string table")
check(m_sh2.aux.strbuf < strbuf0, "normal GC did not shrink temp buffer")
shweak = nil
m_sh2 = nil
fullgc2()

-- Repeated recovery cycles with finalizable objects and weak tables.
local function churn()
  local t = {}
  for i = 1, 300 do t[i] = {i, "v" .. i} end
  return #t
end

for _ = 1, 20 do pcall(churn) end
fullgc2()
local m_loop0 = check_meminfo(collectgarbage("meminfo"), "loop baseline")
local loop_base = collectgarbage("allocated")

local function cycle_setup()
  local box = {fin = 0}
  local weak = setmetatable({}, {__mode = "v"})
  do
    local u = newproxy(true)
    getmetatable(u).__gc = function() box.fin = box.fin + 1 end
  end
  weak[1] = {}
  weak[2] = function() end
  return box, weak
end

for _ = 1, 10 do
  local box, weak = cycle_setup()
  local base = collectgarbage("allocated")
  collectgarbage("setallocatorlimit", base + 2048)
  local ok, err = pcall(churn)
  collectgarbage("setallocatorlimit", 0)
  check(ok or err_mem(err), "recovery cycle failed badly")
  fullgc2()
  check(box.fin == 1, "finalizer missed in recovery cycle")
  check(count(weak) == 0, "weak table not cleared in recovery cycle")
  check_meminfo(collectgarbage("meminfo"), "recovery cycle")
  base = nil
  box = nil
  weak = nil
end
fullgc2()
local m_loop1 = check_meminfo(collectgarbage("meminfo"), "loop end")
check(m_loop1.limit == 0, "limit leaked after recovery loop")
check(m_loop1.limit_hits > m_loop0.limit_hits, "no limit hits in loop")
check(m_loop1.emergency_gc > m_loop0.emergency_gc or
      m_loop1.limit_errors > m_loop0.limit_errors,
      "no emergency GC or clean limit error in loop")
local loop_end = collectgarbage("allocated")
check(loop_end <= loop_base + 262144, "memory grew across recovery cycles")
m_loop0, m_loop1 = nil, nil
fullgc2()

-- collectgarbage("count")/allocated/gcinfo sanity.
fullgc2()
local a0 = collectgarbage("allocated")
local c0 = collectgarbage("count")
check(type(c0) == "number" and c0 >= 0, "count type")
check(math.abs(c0 * 1024 - a0) < 1, "count/allocated mismatch")
check(type(gcinfo()) == "number" and gcinfo() >= 0, "gcinfo sanity")
local bigstr = string.rep("q", 200000)
local a1 = collectgarbage("allocated")
local c1 = collectgarbage("count")
check(a1 > a0 and c1 > c0, "allocation not reflected in count/allocated")
check(math.abs(c1 * 1024 - a1) < 1, "count/allocated mismatch after alloc")
bigstr = nil
fullgc2()
local a2 = collectgarbage("allocated")
check(a2 < a1, "collect did not reduce allocated bytes")

-- Invalid limit argument still raises and leaves limit unchanged.
local badok, baderr = pcall(collectgarbage, "setallocatorlimit", -1)
check(not badok and type(baderr) == "string", "invalid limit accepted")
check(collectgarbage("getallocatorlimit") == 0, "invalid limit changed state")

check(collectgarbage("getallocatorlimit") == 0, "final limit not cleared")
check(collectgarbage("isrunning") == true, "final collector state")
print("gc_matrix OK")
