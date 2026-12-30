-- Verifier-owned M12-S1 P13 seeded randomized/property probe:
-- deterministic generated single-frame sources covering TNEW/TDUP allocation,
-- raw table stores (new keys, dynamic string keys, growth/rehash, table and
-- scalar GC values), PHIs/loops/branches with effects, fresh identities and
-- templates, GC survival of values reachable only from committed table stores,
-- exact-PC deopt error traces (nil/NaN key, unsupported function value,
-- metatable-key negative), and seeded property verification of every returned
-- table/array/template. Same generator and seeds for oracle and candidate lanes.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_random"
L.header(probe)

local function nojit_fn(fn)
  if L.jit and type(L.jit.off) == "function" then pcall(L.jit.off, fn, true) end
  return fn
end

-- Finish any pending GC/finalizer step outside the target call so the M12
-- entry gate sees quiescent collector state and deterministic headroom.
local function gc_settle()
  if type(collectgarbage) == "function" then
    pcall(collectgarbage, "collect")
  end
end
nojit_fn(gc_settle)

-- LuaJIT numbers are doubles; use 32-bit xorshift for deterministic portability.
local rng_state = 0x51a7c3d9
local function rand32()
  local x = rng_state
  x = bit.bxor(x, bit.lshift(x, 13))
  x = bit.bxor(x, bit.rshift(x, 17))
  x = bit.bxor(x, bit.lshift(x, 5))
  rng_state = bit.band(x, 0xffffffff)
  return rng_state
end
nojit_fn(rand32)

local function build_source(spec)
  local cond
  if spec.mode == 0 then cond = "i <= x"
  elseif spec.mode == 1 then cond = "x >= i"
  else cond = "i < x" end
  local src = string.format([[
local function f(keys, vals, n, x)
  local tmpl = { %d, %d, a = "%s" }
  local arr = {}
  local t = {}
  local acc = 0
  local i = 1
  while i <= n do
    local k = keys[i]
    local v = vals[i]
    arr[i] = i * 2
    tmpl[1] = tmpl[1] + x
    if %s then
      local u = { i, i + 1, tag = x }
      t[k] = u
      acc = acc + i
    else
      local d = { %d, %d, %d }
      d[1] = d[1] + i
      t[k] = v
      acc = acc + i * 2
    end
    i = i + 1
  end
  return acc, t, arr, tmpl
end
return f
]], spec.base1, spec.base2, spec.tag, cond, spec.b1, spec.b2, spec.b3)
  return src
end
nojit_fn(build_source)

local function make_keys(n, seedv)
  local k = {}
  for i = 1, n do k[i] = string.format("k%d_%d", seedv, i) end
  return k
end
nojit_fn(make_keys)

local function make_vals(n)
  local v = {}
  for i = 1, n do
    local r = i % 3
    if r == 0 then v[i] = "v" .. i
    elseif r == 1 then v[i] = { i, "x" }
    else v[i] = i * 3 end
  end
  return v
end
nojit_fn(make_vals)

local function cond_ip(mode, i, x)
  if mode == 0 then return i <= x
  elseif mode == 1 then return x >= i
  else return i < x end
end
nojit_fn(cond_ip)

local function expected_acc(mode, n, x)
  local acc = 0
  for i = 1, n do
    if cond_ip(mode, i, x) then acc = acc + i else acc = acc + i * 2 end
  end
  return acc
end
nojit_fn(expected_acc)

local function result_str(ok, a, b, c, d)
  if not ok then return "ERR:" .. L.safe(L.norm_addr(tostring(a))) end
  return L.pack_str(L.pack(a, b, c, d), 1)
end
nojit_fn(result_str)

-- Verify all returned tables/arrays/templates and store aliases for one call.
local function check_result(mode, n, x, spec, keys, vals, acc, t, arr, tmpl)
  if type(acc) ~= "number" or acc ~= expected_acc(mode, n, x) then return false end
  if type(t) ~= "table" or type(arr) ~= "table" or type(tmpl) ~= "table" then return false end
  if tmpl[1] ~= spec.base1 + n * x or tmpl[2] ~= spec.base2 or tmpl.a ~= spec.tag then return false end
  local tn, an, mn = 0, 0, 0
  for _ in pairs(t) do tn = tn + 1 end
  for _ in pairs(arr) do an = an + 1 end
  for _ in pairs(tmpl) do mn = mn + 1 end
  if tn ~= n or an ~= n or mn ~= 3 then return false end
  for i = 1, n do
    if arr[i] ~= i * 2 then return false end
    local k = keys[i]
    if cond_ip(mode, i, x) then
      local u = t[k]
      if type(u) ~= "table" or u[1] ~= i or u[2] ~= i + 1 or u.tag ~= x then return false end
      local un = 0
      for _ in pairs(u) do un = un + 1 end
      if un ~= 3 then return false end
    else
      if t[k] ~= vals[i] then return false end
      if type(vals[i]) == "table" then
        local vv = t[k]
        if vv[1] ~= i or vv[2] ~= "x" then return false end
        local vn = 0
        for _ in pairs(vv) do vn = vn + 1 end
        if vn ~= 2 then return false end
      end
    end
  end
  return true
end
nojit_fn(check_result)

-- After dropping the input references and forcing full GC, every value stored
-- through committed LXIR table stores must still be reachable from the returned
-- table with intact contents, and arrays/templates must remain intact.
local function check_after_gc(mode, n, x, spec, seedv, t, arr, tmpl)
  if type(t) ~= "table" or type(arr) ~= "table" or type(tmpl) ~= "table" then return false end
  if tmpl[1] ~= spec.base1 + n * x or tmpl[2] ~= spec.base2 or tmpl.a ~= spec.tag then return false end
  local tn = 0
  for _ in pairs(t) do tn = tn + 1 end
  if tn ~= n then return false end
  for i = 1, n do
    if arr[i] ~= i * 2 then return false end
    local k = string.format("k%d_%d", seedv, i)
    if cond_ip(mode, i, x) then
      local u = t[k]
      if type(u) ~= "table" or u[1] ~= i or u[2] ~= i + 1 or u.tag ~= x then return false end
    else
      local r = i % 3
      local v = t[k]
      if r == 0 then
        if v ~= "v" .. i then return false end
      elseif r == 1 then
        if type(v) ~= "table" or v[1] ~= i or v[2] ~= "x" then return false end
      else
        if v ~= i * 3 then return false end
      end
    end
  end
  return true
end
nojit_fn(check_after_gc)

local function make_runner(spec, seedv, meta)
  local runner = function(vals)
    local f = vals[1]
    local n, x, mode = spec.n, spec.x, spec.mode
    -- Valid call 1.
    local k1 = make_keys(n, seedv)
    local v1 = make_vals(n)
    gc_settle()
    local ok1, acc1, t1, arr1, tmpl1 = pcall(f, k1, v1, n, x)
    local chk1 = ok1 and check_result(mode, n, x, spec, k1, v1, acc1, t1, arr1, tmpl1)
    local vs1 = result_str(ok1, acc1, t1, arr1, tmpl1)
    if not chk1 then t1, arr1, tmpl1 = nil, nil, nil end
    -- Drop only local references to input keys/values; the table values stored
    -- inside t1 are then reachable only via the target table fields.
    k1 = nil
    v1 = nil
    collectgarbage("collect")
    collectgarbage("collect")
    local gc_ok = chk1 and check_after_gc(mode, n, x, spec, seedv, t1, arr1, tmpl1)
    -- Valid call 2: fresh top tables, templates and nested table values.
    local k2 = make_keys(n, seedv)
    local v2 = make_vals(n)
    gc_settle()
    local ok2, acc2, t2, arr2, tmpl2 = pcall(f, k2, v2, n, x)
    local chk2 = ok2 and check_result(mode, n, x, spec, k2, v2, acc2, t2, arr2, tmpl2)
    local vs2 = result_str(ok2, acc2, t2, arr2, tmpl2)
    local fresh = chk1 and chk2 and t1 ~= t2 and arr1 ~= arr2 and tmpl1 ~= tmpl2
    if fresh then
      for i = 1, n do
        local k = string.format("k%d_%d", seedv, i)
        local a, b = t1[k], t2[k]
        if type(a) == "table" or type(b) == "table" then
          if a == b then fresh = false end
        end
      end
    end
    -- Mutate returned call-1 result and confirm call 3 gets fresh template and
    -- fresh nested tables with pristine expected contents.
    if chk1 and chk2 then
      for i = 1, n do
        local k = string.format("k%d_%d", seedv, i)
        local tv = t1[k]
        if type(tv) == "table" then tv[1] = (tv[1] or 0) + 50 end
      end
      tmpl1[1] = -999
    end
    local k3 = make_keys(n, seedv)
    local v3 = make_vals(n)
    gc_settle()
    local ok3, acc3, t3, arr3, tmpl3 = pcall(f, k3, v3, n, x)
    local chk3 = ok3 and check_result(mode, n, x, spec, k3, v3, acc3, t3, arr3, tmpl3)
    local vs3 = result_str(ok3, acc3, t3, arr3, tmpl3)
    local fresh3 = chk1 and chk2 and chk3 and t3 ~= t1 and t3 ~= t2 and
                   arr3 ~= arr1 and arr3 ~= arr2 and tmpl3 ~= tmpl1 and tmpl3 ~= tmpl2
    if fresh3 then
      for i = 1, n do
        local k = string.format("k%d_%d", seedv, i)
        local c = t3[k]
        if type(c) == "table" and (c == t1[k] or c == t2[k]) then fresh3 = false end
      end
    end
    -- Negative 1: nil dynamic key, error occurs after TNEW/TDUP allocation and
    -- earlier loop stores committed in LXIR.
    local kn = make_keys(n, seedv)
    kn[1] = nil
    local vn = make_vals(n)
    gc_settle()
    local en0 = L.entry_stats()
    local trace_nil = L.capture_error_trace(f, kn, vn, n, 0)
    local en1 = L.entry_stats()
    local dnil = L.stats_delta(en1, en0)
    local nil_ok = trace_nil:find("table index is nil", 1, true) ~= nil
    -- Negative 2: NaN dynamic key, same after-effect guard failure path.
    local ka = make_keys(n, seedv)
    ka[1] = 0 / 0
    local va = make_vals(n)
    gc_settle()
    local ea0 = L.entry_stats()
    local trace_nan = L.capture_error_trace(f, ka, va, n, 0)
    local ea1 = L.entry_stats()
    local dnan = L.stats_delta(ea1, ea0)
    local nan_ok = trace_nan:find("table index is NaN", 1, true) ~= nil
    -- Negative 3: function value stored after earlier LXIR effects; guard fails
    -- pre-effect, bytecode resume stores the function value, completes normally
    -- (entry_executed=0, postcommit_deopts>=1).
    local kf = make_keys(n, seedv)
    local vf = make_vals(n)
    local fnv = function() return 7 end
    vf[1] = fnv
    gc_settle()
    local ef0 = L.entry_stats()
    local okf, accf, tf, arrf, tmplf = pcall(f, kf, vf, n, 0)
    local ef1 = L.entry_stats()
    local dfn = L.stats_delta(ef1, ef0)
    local fn_sem = result_str(okf, accf, tf, arrf, tmplf)
    local fn_ok = okf and check_result(mode, n, 0, spec, kf, vf, accf, tf, arrf, tmplf)
    local fn_alias = type(tf) == "table" and tf[kf[1]] == fnv
    -- Negative 4: keys table with __index metamethod; raw key reads existing
    -- keys must not invoke metamethod and guard failure falls back to VM.
    local km = make_keys(n, seedv)
    local mmcalls = 0
    setmetatable(km, { __index = function() mmcalls = mmcalls + 1; return "mm" end })
    local vm = make_vals(n)
    gc_settle()
    local em0 = L.entry_stats()
    local okm, accm, tm, arrm, tmplm = pcall(f, km, vm, n, x)
    local em1 = L.entry_stats()
    local dmm = L.stats_delta(em1, em0)
    local mm_sem = result_str(okm, accm, tm, arrm, tmplm)
    local mm_ok = okm and check_result(mode, n, x, spec, km, vm, accm, tm, arrm, tmplm)
    local mmcalls_zero = (mmcalls == 0)
    meta.chk1 = chk1
    meta.gc_ok = gc_ok
    meta.chk2 = chk2
    meta.fresh = fresh
    meta.chk3 = chk3
    meta.fresh3 = fresh3
    meta.nil_ok = nil_ok
    meta.nan_ok = nan_ok
    meta.fn_ok = fn_ok
    meta.fn_alias = fn_alias
    meta.mm_ok = mm_ok
    meta.mmcalls_zero = mmcalls_zero
    meta.neg_deltas = { dnil, dnan, dfn, dmm }
    local booleans = table.concat({
      tostring(chk1), tostring(gc_ok), tostring(chk2), tostring(fresh),
      tostring(chk3), tostring(fresh3), tostring(nil_ok), tostring(nan_ok),
      tostring(fn_ok), tostring(fn_alias), tostring(mm_ok),
      tostring(mmcalls_zero),
    }, ",")
    return "v1=" .. L.safe(vs1) .. "|v2=" .. L.safe(vs2) ..
           "|v3=" .. L.safe(vs3) .. "|nil=" .. L.safe(trace_nil) ..
           "|nan=" .. L.safe(trace_nan) .. "|fn=" .. L.safe(fn_sem) ..
           "|mm=" .. L.safe(mm_sem) .. "|ok=" .. booleans
  end
  nojit_fn(runner)
  return runner
end
nojit_fn(make_runner)

local function neg_delta_ok(d)
  return type(d) == "table" and d.complete == true and d.keys_exact == true and
         d.compiled == 0 and d.rejected == 0 and d.executed == 0 and
         d.deopts ~= nil and d.deopts >= 1 and
         d.guard_failures ~= nil and d.guard_failures >= 1 and
         d.declined == 0 and d.postcommit_deopts ~= nil and
         d.postcommit_deopts >= 1 and d.alloc_commits ~= nil and
         d.alloc_commits >= 1 and d.replays == 0
end
nojit_fn(neg_delta_ok)

local function delta_str(d)
  if type(d) ~= "table" then return "nil" end
  return L.fmt_entry(d)
end
nojit_fn(delta_str)

local specs = {}
local totals = {}
local suite_all = true
local NPROTO = 10
for i = 1, NPROTO do
  local r1 = rand32()
  local r2 = rand32()
  local r3 = rand32()
  local mode = (r3 % 3)
  local n = 6 + (r1 % 3)
  local x
  if mode == 2 then x = 2 + (r2 % 2) else x = 1 + (r2 % 3) end
  local seedv = r1 % 65536
  local base1 = 7 + (seedv % 5)
  local base2 = 8 + ((seedv % 7) % 3)
  local b1 = 11 + (seedv % 7)
  local b2 = 22 + ((seedv % 11) % 3)
  local b3 = 33 + (seedv % 5)
  local tag = "q" .. tostring(seedv % 9)
  specs[i] = {
    mode = mode, n = n, x = x, seedv = seedv, base1 = base1,
    base2 = base2, b1 = b1, b2 = b2, b3 = b3, tag = tag,
  }
  local src = build_source(specs[i])
  local meta = {}
  local runner = make_runner(specs[i], seedv, meta)
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local label = "p13_proto_" .. i
  local o1, o2, dm = L.dual_run(probe, label, src, runner, prepare)
  local sem_name = "random_proto_" .. i .. "_state"
  L.sem(probe, sem_name, o2)
  if not L.is_oracle then
    local comp = dm.d_compile and dm.d_compile.entry or {}
    local run = dm.d_run and dm.d_run.entry or {}
    local comp_ok = meta.okc == true and meta.res == meta.f and
                    L.debug_stable(meta, dm) and
                    comp.complete == true and comp.keys_exact == true and
                    comp.compiled == 1 and comp.rejected == 0 and
                    comp.executed == 0 and comp.deopts == 0 and
                    comp.guard_failures == 0 and comp.declined == 0 and
                    comp.postcommit_deopts == 0 and comp.alloc_commits == 0 and
                    comp.store_commits == 0 and comp.replays == 0
    local props_ok = meta.chk1 == true and meta.gc_ok == true and
                     meta.chk2 == true and meta.fresh == true and
                     meta.chk3 == true and meta.fresh3 == true and
                     meta.nil_ok == true and meta.nan_ok == true and
                     meta.fn_ok == true and meta.fn_alias == true and
                     meta.mm_ok == true and meta.mmcalls_zero == true
    local sem_pass = o1 == o2 and comp_ok and props_ok and
                     run.complete == true and run.keys_exact == true and
                     run.compiled == 0 and run.rejected == 0 and
                     run.declined == 0 and run.replays == 0
    local p_sem = table.concat({
      "oracle_eq=" .. tostring(o1 == o2),
      "compile=" .. tostring(comp_ok),
      "props=" .. tostring(props_ok),
      "run=" .. L.fmt_entry(run),
      "propsbits=" .. tostring(meta.chk1) .. "," .. tostring(meta.gc_ok) ..
        "," .. tostring(meta.chk2) .. "," .. tostring(meta.fresh) ..
        "," .. tostring(meta.chk3) .. "," .. tostring(meta.fresh3) ..
        "," .. tostring(meta.nil_ok) .. "," .. tostring(meta.nan_ok) ..
        "," .. tostring(meta.fn_ok) .. "," .. tostring(meta.fn_alias) ..
        "," .. tostring(meta.mm_ok) .. "," .. tostring(meta.mmcalls_zero),
    }, "|")
    local nds = meta.neg_deltas or {}
    local neg_all = #nds == 4
    local neg_parts = {}
    for j = 1, 4 do
      local okd = neg_delta_ok(nds[j])
      if not okd then neg_all = false end
      neg_parts[#neg_parts + 1] = tostring(okd) .. ":" .. delta_str(nds[j])
    end
    local neg_sem_ok = meta.nil_ok == true and meta.nan_ok == true and
                       meta.fn_ok == true and meta.fn_alias == true and
                       meta.mm_ok == true and meta.mmcalls_zero == true
    local neg_pass = neg_all and neg_sem_ok and run.complete == true and
                     run.keys_exact == true and run.declined == 0 and
                     run.replays == 0 and comp_ok
    local neg_reason = "neg_ok=" .. tostring(neg_all) .. ";sem=" ..
      tostring(neg_sem_ok) .. ";parts=" .. table.concat(neg_parts, ";") ..
      ";run=" .. L.fmt_entry(run)
    L.sem(probe, "candonly_random_proto_" .. i .. "_state",
      "sem=" .. tostring(sem_pass) .. "|neg=" .. tostring(neg_pass) ..
      "|props=" .. tostring(props_ok) .. "|comp=" .. tostring(comp_ok) ..
      "|neg_parts=" .. table.concat(neg_parts, ";"))
    L.crit(probe, "P13", "random_proto_" .. i .. "_semantics_props", sem_pass,
      p_sem)
    L.crit(probe, "P13", "random_proto_" .. i .. "_negative_fail_closed", neg_pass,
      neg_reason)
    if not (sem_pass and neg_pass) then suite_all = false end
    -- Accumulate totals for suite-level counter check.
    local keys = { "compiled", "rejected", "executed", "deopts",
      "guard_failures", "replays", "declined", "postcommit_deopts",
      "alloc_commits", "store_commits" }
    for _, k in ipairs(keys) do
      totals[k] = (totals[k] or 0) + ((comp[k] or 0) + (run[k] or 0))
    end
  end
end

if not L.is_oracle then
  local totals_ok = suite_all and totals.compiled == NPROTO and
                    totals.rejected == 0 and totals.replays == 0 and
                    totals.declined == 0 and (totals.executed or 0) > 0 and
                    (totals.deopts or 0) >= 4 * NPROTO and
                    (totals.guard_failures or 0) >= 4 * NPROTO and
                    (totals.postcommit_deopts or 0) >= 4 * NPROTO and
                    (totals.alloc_commits or 0) > 0 and
                    (totals.store_commits or 0) > 0
  local parts = {
    "protos=" .. tostring(NPROTO),
    "suite_all=" .. tostring(suite_all),
    "total=" .. L.fmt_entry(totals),
  }
  local sem_s = table.concat(parts, "|")
  L.sem(probe, "candonly_random_suite_counters", sem_s)
  L.crit(probe, "P13", "random_suite_counters_zero_replays", totals_ok, sem_s)
end
L.exit(probe)
