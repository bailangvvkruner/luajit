-- Verifier-owned M11-S1 P10/P11 randomized differential cases over the
-- admitted single-frame subset (numeric arithmetic/comparisons, branches,
-- loops, fixed-slot raw parameter-table reads/writes, early/multi returns).
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_random"
L.header(probe)

local function pack_str(t, from)
  local parts = {}
  for i = from or 1, t.n do
    parts[#parts + 1] = L.stable(t[i], {}, 0)
  end
  return table.concat(parts, ",")
end

local function pcall_capture(f, ...)
  local r = L.pack(pcall(f, ...))
  if r[1] then
    return "OK:n=" .. tostring(r.n - 1) .. ":" .. pack_str(r, 2)
  end
  return "ERR:" .. L.norm_addr(r[2])
end

-- Deterministic Park-Miller PRNG (all intermediate integers exact in double).
local seed = 20260311
local function rnd(mod)
  seed = (seed * 48271) % 2147483647
  return math.floor(seed / 65536) % mod + 1
end

local function choose_op(k)
  if k == 1 then return "+" elseif k == 2 then return "-" else return "*" end
end

local function make_case(idx)
  local c1 = rnd(7)
  local c2 = rnd(5)
  local c3 = rnd(9)
  local c4 = rnd(7)
  local m0 = rnd(3)           -- top early-return mode (1..3)
  local m1 = m0 + 3           -- loop early-return mode (4..6)
  local k = rnd(5)            -- early loop iteration (1..5)
  local op1 = choose_op(rnd(3))
  local op2 = choose_op(rnd(3))
  local src = string.format([[
local function f(t, u, a, b, n, mode)
  local i = 1
  local acc = 0
  local p = %d
  local q = %d
  if mode == %d then
    return p, q
  end
  while i <= n do
    t[1] = t[1] + 1
    local v = i * b + p
    if i == %d then
      p = p + %d
      q = q - %d
    end
    t[2] = t[2] %s (v %s q)
    u[1] = u[1] + p
    if mode == %d then
      if i == %d then
        return acc, t[1], u[1]
      end
    end
    acc = acc %s v
    i = i + 1
  end
  return acc, t[1], t[2], u[1], p, q, i
end
return f
]], c1, c2, m0, k, c3, c4, op1, op2, m1, k, op1)
  return {
    idx = idx,
    src = src,
    c1 = c1, c2 = c2, c3 = c3, c4 = c4,
    m0 = m0, m1 = m1, k = k,
  }
end

local function make_tables(idx, variant)
  local base = idx * 13 + variant * 7
  local t = { base + 1, base + 2, base + 3, base + 4,
              base + 5, base + 6, base + 7, base + 8 }
  local u = { base + 11, base + 12, base + 13, base + 14,
              base + 15, base + 16, base + 17, base + 18 }
  return t, u
end

local function make_runner(case, meta)
  local audit = meta and meta.audit or nil
  return function(vals)
    local audit_on = audit and meta.f ~= nil
    local f = vals[1]
    local parts = {}
    local variants = {
      { name = "normal", mode = 7, n = 5, alias = false, kind = "ok" },
      { name = "extra", mode = 7, n = 3, alias = false, kind = "extra" },
      { name = "alias", mode = 7, n = 4, alias = true, kind = "ok" },
      { name = "top_early", mode = case.m0, n = 4, alias = false, kind = "ok" },
      { name = "loop_early", mode = case.m1, n = case.k + 1, alias = false, kind = "ok" },
      { name = "nil_b", mode = 7, n = 4, alias = false, kind = "nil" },
      { name = "str_b", mode = 7, n = 4, alias = false, kind = "str" },
    }
    for i = 1, #variants do
      local v = variants[i]
      local t, u = make_tables(case.idx, i)
      local tu = v.alias and t or u
      local b = case.c2
      if v.kind == "nil" then b = nil
      elseif v.kind == "str" then b = "bad" end
      local e0, s0, f0
      if audit_on then
        e0 = L.entry_stats(); s0 = L.stats_vm(); f0 = L.trace_of(f)
      end
      local r
      if v.kind == "extra" then
        r = pcall_capture(f, t, tu, case.c1, b, v.n, v.mode, "extra", 99)
      else
        r = pcall_capture(f, t, tu, case.c1, b, v.n, v.mode)
      end
      if audit_on then
        local e1 = L.entry_stats()
        local vm1 = L.stats_vm()
        local de = L.stats_delta(e1, e0)
        local dv = L.delta(vm1, s0)
        audit[#audit + 1] = {
          name = v.name,
          trace = dv.trace_count or 0, ir = dv.ir or 0,
          mcode = dv.mcode or 0, abort = dv.abort or 0,
          black = dv.black or 0, penalty = dv.penalty or 0,
          deopts = de.deopts or 0, gfails = de.guard_failures or 0,
          exec = de.executed or 0, declined = de.declined or 0,
          target_trace0 = f0 or 0, target_trace1 = L.trace_of(f) or 0,
        }
      end
      parts[#parts + 1] = v.name .. "=" .. r ..
        "|t=" .. L.stable(t, {}, 0) .. "|u=" .. L.stable(tu, {}, 0)
    end
    return table.concat(parts, "|")
  end
end

local totals = {
  cases = 0, compiled_ok = 0, sem_ok = 0, replay_zero = 0,
  exec_ok = 0, deopt_or_decline = 0, vm_zero = 0,
  entry_trace_bad = 0, allowed_trace = 0,
  first_fail = "none",
}

for idx = 1, 32 do
  local case = make_case(idx)
  L.guard(probe, "rand_case_" .. idx, function()
    totals.cases = totals.cases + 1
    local meta = { audit = {} }
    local prepare = nil
    if not L.is_oracle then
      prepare = function(vals, _o1, dmeta)
        local f = vals[1]
        meta.f = f
        meta.okc, meta.res, meta.cerr = L.compile_entry(f)
        L.record_compile(dmeta, f, meta.okc, meta.res, meta.cerr)
        return nil
      end
    end
    local o1, o2, dm = L.dual_run(probe, "p10_rand_" .. idx, case.src,
                                  make_runner(case, meta), prepare)
    L.sem(probe, "rand_" .. idx, o2)
    if L.is_oracle then return end
    local sem_ok = (o1 == o2)
    local dcomp = dm.d_compile.entry
    local drun = dm.d_run.entry
    local compiled_ok = dm.okc == true and dm.res == dm.f and
                        dcomp.compiled >= 1 and dcomp.rejected == 0
    local replay_zero = drun.replays == 0
    -- Some legitimately declined calls can happen when the official recorder
    -- is busy or a guard declines before commit; require M11 to have handled
    -- at least five calls via normal execution or deopt.
    local exec_ok = ((drun.executed or 0) + (drun.deopts or 0)) >= 5 and
                    (drun.executed or 0) >= 1
    local entry_trace_bad = 0
    local allowed_trace = 0
    local audit = meta.audit or {}
    for ai = 1, #audit do
      local a = audit[ai]
      local traced = (a.trace or 0) ~= 0 or (a.ir or 0) ~= 0 or
                     (a.mcode or 0) ~= 0 or (a.abort or 0) ~= 0 or
                     (a.black or 0) ~= 0 or (a.penalty or 0) ~= 0
      if traced then
        local allowed_path = (a.deopts or 0) > 0 or
                             (a.gfails or 0) > 0 or
                             (a.declined or 0) > 0
        local hard_trace = (a.trace or 0) > 0 or (a.ir or 0) > 0 or
                           (a.mcode or 0) > 0
        if allowed_path and
           (not hard_trace or (a.target_trace1 or 0) ~= 0) then
          allowed_trace = allowed_trace + 1
        else
          entry_trace_bad = entry_trace_bad + 1
        end
      end
    end
    -- Fail closed on any VM trace/recorder activity during an M11 entry call
    -- that did not deopt or decline (i.e. trace recording on the M11 entry
    -- path). Official bytecode JIT activity after deopt/decline is permitted
    -- only when any actual trace/IR/mcode is attached to the target function.
    local vm_zero = (entry_trace_bad == 0)
    local guard_path = drun.deopts >= 1 or drun.declined >= 1
    if compiled_ok then totals.compiled_ok = totals.compiled_ok + 1 end
    if sem_ok then totals.sem_ok = totals.sem_ok + 1 end
    if replay_zero then totals.replay_zero = totals.replay_zero + 1 end
    if exec_ok then totals.exec_ok = totals.exec_ok + 1 end
    if guard_path then totals.deopt_or_decline = totals.deopt_or_decline + 1 end
    if vm_zero then totals.vm_zero = totals.vm_zero + 1 end
    totals.entry_trace_bad = totals.entry_trace_bad + entry_trace_bad
    totals.allowed_trace = totals.allowed_trace + allowed_trace
    if (not (compiled_ok and sem_ok and replay_zero and exec_ok and vm_zero)) and
       totals.first_fail == "none" then
      totals.first_fail = "case=" .. idx ..
        ";comp=" .. tostring(compiled_ok) ..
        ";sem=" .. tostring(sem_ok) ..
        ";replay=" .. tostring(replay_zero) ..
        ";exec=" .. tostring(exec_ok) ..
        ";vm=" .. tostring(vm_zero) ..
        ";entry_trace_bad=" .. tostring(entry_trace_bad) ..
        ";allowed_trace=" .. tostring(allowed_trace) ..
        ";tr_after=" .. tostring(dm.tr_after) ..
        ";okc=" .. tostring(dm.okc) .. ";cerr=" .. tostring(dm.cerr) ..
        ";dcomp=" .. L.fmt_entry(dcomp) .. ";drun=" .. L.fmt_entry(drun)
    end
    L.info(probe, "rand_" .. idx .. "_compile", L.fmt_entry(dcomp))
    L.info(probe, "rand_" .. idx .. "_run", L.fmt_entry(drun))
    L.info(probe, "rand_" .. idx .. "_ok",
      tostring(compiled_ok) .. "/" .. tostring(sem_ok) .. "/" ..
      tostring(replay_zero))
    L.info(probe, "rand_" .. idx .. "_trace",
      "entry_trace_bad=" .. tostring(entry_trace_bad) ..
      ";allowed_trace=" .. tostring(allowed_trace) ..
      ";tr_after=" .. tostring(dm.tr_after) ..
      ";vm=" .. L.fmt_vm(dm.d_run.vm))
  end)
end

if not L.is_oracle then
  local all = totals.cases == 32 and totals.compiled_ok == 32 and
              totals.sem_ok == 32 and totals.replay_zero == 32 and
              totals.exec_ok == 32 and totals.vm_zero == 32
  L.crit(probe, "P10", "random_differential_compile_and_semantics", all,
    "cases=" .. totals.cases .. ";compiled=" .. totals.compiled_ok ..
    ";sem=" .. totals.sem_ok .. ";replay0=" .. totals.replay_zero ..
    ";exec=" .. totals.exec_ok .. ";vm0=" .. totals.vm_zero ..
    ";entry_trace_bad=" .. tostring(totals.entry_trace_bad) ..
    ";allowed_trace=" .. tostring(totals.allowed_trace) ..
    ";first_fail=" .. totals.first_fail)
  L.crit(probe, "P11", "random_differential_default_joff_parity_and_no_replay",
    totals.replay_zero == 32 and totals.sem_ok == 32 and
    totals.deopt_or_decline >= 1,
    "replay0=" .. totals.replay_zero .. ";sem=" .. totals.sem_ok ..
    ";guard_paths=" .. totals.deopt_or_decline ..
    ";first_fail=" .. totals.first_fail)
end

L.finish(probe)
