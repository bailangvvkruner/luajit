-- Verifier-owned M12-S1 P01 allocation probe (independent of candidate tests).
-- Covers TNEW empty/array/hash/colocated/hbits shapes, BC_TNEW 0x7ff -> 0x801
-- decode, TDUP scalar/string/mixed/nested templates, fresh identity, template
-- unchanged/unshared, no metatable, no wrapper/C closure, and exact counters.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_alloc"
L.header(probe)

local SRC_TNEW_EMPTY = [[
local function f()
  local t = {}
  return t
end
return f
]]

local SRC_TNEW_SHAPES = [[
local function f_arr(x)
  local t = { x, x, x, x }
  return t
end
local function f_hash(x)
  local t = { a = x, b = x, c = x }
  return t
end
local function f_coloc(x)
  local t = { x, a = x, b = x }
  return t
end
local function f_hbits(x)
  local t = { a = x, b = x, c = x, d = x, e = x, f = x, g = x, h = x }
  return t
end
return f_arr, f_hash, f_coloc, f_hbits
]]

local SRC_TDUP_TEMPLATES = [[
local function f_scale()
  local t = { 1, 2, 3, 4 }
  return t
end
local function f_str()
  local t = { "alpha", "beta", "gamma" }
  return t
end
local function f_mix()
  local t = { a = 1, b = true, c = "z", [1] = 2, [3] = 4, ["k"] = 5 }
  return t
end
local function f_nested()
  local t = { { 1, 2 }, { a = "x", b = 2 } }
  return t
end
return f_scale, f_str, f_mix, f_nested
]]

local SRC_EMPTY_TNEW = [[
local function f()
  local t = {}
  return t
end
return f
]]

-- P01: empty TNEW fresh identity, no metatable, no wrapper/C closure, exact
-- alloc_commits=2/store_commits=0 for two calls.
L.guard(probe, "tnew_empty_identity", function()
  local meta = {}
  local prepare = nil
  if not L.is_oracle then prepare = L.optin_prepare(meta) end
  local function runner(vals)
    local f = vals[1]
    local t1 = f()
    local t2 = f()
    local mt1 = getmetatable(t1)
    local mt2 = getmetatable(t2)
    local empty = next(t1) == nil and next(t2) == nil
    local fresh = (t1 ~= t2)
    local e0 = L.entry_stats()
    local r1 = f()
    local r2 = f()
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    meta.fresh3 = fresh and r1 ~= r2 and r1 ~= t1 and r2 ~= t2
    meta.empty3 = next(r1) == nil and next(r2) == nil
    meta.mt_nil = mt1 == nil and mt2 == nil and getmetatable(r1) == nil
    local rident = (r1 ~= r2 and r1 ~= t1 and r2 ~= t1 and
                    r1 ~= t2 and r2 ~= t2)
    local mtok = (mt1 == nil and mt2 == nil and getmetatable(r1) == nil and
                  getmetatable(r2) == nil)
    return "fresh=" .. tostring(fresh) .. ";empty=" .. tostring(empty) ..
           ";mt=" .. tostring(mtok) .. ";rident=" .. tostring(rident)
  end
  local o1, o2, dm = L.dual_run(probe, "p01_tnew_empty", SRC_TNEW_EMPTY,
                                runner, prepare)
  L.sem(probe, "alloc_tnew_empty", o2)
  if L.is_oracle then return end
  local d = dm.d_run.entry
  local inv = o2:find("fresh=true;empty=true;mt=true;rident=true", 1, true) ~= nil
  local stats_ok = meta.call_delta and meta.call_delta.complete == true and
                   meta.call_delta.keys_exact == true and
                   meta.call_delta.executed == 2 and
                   meta.call_delta.alloc_commits == 2 and
                   meta.call_delta.store_commits == 0 and
                   meta.call_delta.deopts == 0 and
                   meta.call_delta.guard_failures == 0 and
                   meta.call_delta.declined == 0 and
                   meta.call_delta.postcommit_deopts == 0 and
                   meta.call_delta.replays == 0
  local ccrit = L.crit_entry_compile(probe, "P01", "tnew_empty_compile_identity", dm)
  local rcrit = L.crit_entry_run(probe, "P01", "tnew_empty_run_counts", dm, 4, false)
  local pass = o1 == o2 and inv and meta.okc == true and
               meta.res == meta.f and meta.fresh3 and meta.empty3 and
               meta.mt_nil and L.debug_stable(meta, dm) and stats_ok and
               ccrit and rcrit
  L.crit(probe, "P01", "tnew_empty_fresh_identity_no_metatable", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";okc=" .. tostring(meta.okc) .. ";ident=" .. tostring(meta.res == meta.f) ..
    ";fresh3=" .. tostring(meta.fresh3) .. ";empty3=" .. tostring(meta.empty3) ..
    ";mt=" .. tostring(meta.mt_nil) .. ";stable=" .. tostring(L.debug_stable(meta, dm)) ..
    ";call=" .. L.fmt_entry(meta.call_delta) .. ";d_run=" .. L.fmt_entry(d))
  L.crit(probe, "P01", "tnew_empty_no_wrapper_no_closure",
    meta.okc == true and meta.res == meta.f and L.debug_stable(meta, dm) and
    meta.i0 and meta.i0.what == "Lua" and meta.i1 and meta.i1.what == "Lua",
    "okc=" .. tostring(meta.okc) .. ";ident=" .. tostring(meta.res == meta.f) ..
    ";what=" .. tostring(meta.i0 and meta.i0.what) .. "/" ..
    tostring(meta.i1 and meta.i1.what))
  L.info(probe, "tnew_empty_run", L.fmt_entry(d))
end)

-- P01: TNEW array/hash/colocated/hbits constructor shapes; fresh identity,
-- exact alloc/store counters, template-unrelated result parity.
L.guard(probe, "tnew_shapes", function()
  local modes = { "arr", "hash", "coloc", "hbits" }
  local metas = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals, _o1, dmeta)
      local runvals = { n = 4, vals[1], vals[2], vals[3], vals[4] }
      for i = 1, 4 do
        local f = vals[i]
        local m = { f = f }
        metas[i] = m
        m.i0 = debug.getinfo(f, "S")
        m.dump0 = string.dump(f)
        local okc, res, cerr = L.compile_entry(f)
        m.okc = okc; m.res = res; m.cerr = cerr
        if i == 1 then L.record_compile(dmeta, f, okc, res, cerr) end
        m.i1 = debug.getinfo(f, "S")
        m.dump1 = string.dump(f)
      end
      return runvals
    end
  end
  local function runner(vals)
    local e0 = L.entry_stats()
    local out = {}
    local okfresh = true
    local okmeta = true
    for i = 1, 4 do
      local f = vals[i]
      local a = f(7 + i)
      local b = f(8 + i)
      local mode = modes[i]
      if a == b then okfresh = false end
      if getmetatable(a) ~= nil or getmetatable(b) ~= nil then okmeta = false end
      out[#out + 1] = mode .. "=" .. L.stable(a, {}, 0) .. "|" ..
                      L.stable(b, {}, 0) .. "|fr=" .. tostring(a ~= b)
    end
    local e1 = L.entry_stats()
    local delta = L.stats_delta(e1, e0)
    if metas[1] then metas[1].agg_delta = delta end
    -- Semantic content validation independent of table printing order.
    local arr = vals[1](1)
    local hash = vals[2](1)
    local coloc = vals[3](1)
    local hbits = vals[4](1)
    local valok =
      arr[1] == 1 and arr[2] == 1 and arr[3] == 1 and arr[4] == 1 and
      hash.a == 1 and hash.b == 1 and hash.c == 1 and
      coloc[1] == 1 and coloc.a == 1 and coloc.b == 1 and
      hbits.a == 1 and hbits.b == 1 and hbits.c == 1 and hbits.d == 1 and
      hbits.e == 1 and hbits.f == 1 and hbits.g == 1 and hbits.h == 1 and
      getmetatable(arr) == nil and getmetatable(hash) == nil and
      getmetatable(coloc) == nil and getmetatable(hbits) == nil
    -- The extra four calls above also execute the opted entries; count them
    -- explicitly in the aggregate delta (total per shape = 3 calls).
    local e2 = L.entry_stats()
    local full = L.stats_delta(e2, e0)
    if metas[1] then metas[1].agg_delta = full end
    return table.concat(out, ";") .. "|fresh=" .. tostring(okfresh) ..
           "|mt=" .. tostring(okmeta) .. "|val=" .. tostring(valok)
  end
  local o1, o2, dm = L.dual_run(probe, "p01_tnew_shapes", SRC_TNEW_SHAPES,
                                runner, prepare)
  L.sem(probe, "alloc_tnew_shapes", o2)
  if L.is_oracle then return end
  local all_compile = true
  local all_stable = true
  local all_identity = true
  for i = 1, 4 do
    local m = metas[i]
    if not (m and m.okc == true and m.res == m.f) then all_compile = false end
    if not (m and L.debug_stable(m, dm)) then all_stable = false end
    if not (m and m.i0 and m.i0.what == "Lua" and m.i1 and m.i1.what == "Lua") then
      all_identity = false
    end
  end
  local agg = metas[1] and metas[1].agg_delta or {}
  -- Three calls per shape (two captured + one validation): each shape
  -- allocates one table; array 4 stores, hash 3, coloc 3, hbits 8 -> x3.
  local stats_ok = agg.complete == true and agg.keys_exact == true and
                   agg.executed == 12 and
                   agg.alloc_commits == 12 and
                   agg.store_commits == 54 and
                   agg.deopts == 0 and agg.guard_failures == 0 and
                   agg.declined == 0 and agg.postcommit_deopts == 0 and
                   agg.replays == 0
  local inv = o2:find("fresh=true|mt=true|val=true", 1, true) ~= nil
  local pass = o1 == o2 and inv and all_compile and all_stable and
               all_identity and stats_ok
  L.crit(probe, "P01", "tnew_array_hash_coloc_hbits_shapes", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";compile=" .. tostring(all_compile) .. ";stable=" .. tostring(all_stable) ..
    ";identity=" .. tostring(all_identity) .. ";agg=" .. L.fmt_entry(agg) ..
    ";dm_run=" .. L.fmt_entry(dm.d_run.entry))
  L.crit(probe, "P01", "tnew_shapes_exact_alloc_store_counts",
    stats_ok and agg.alloc_commits == 12 and agg.store_commits == 54 and
    agg.replays == 0,
    "agg=" .. L.fmt_entry(agg))
end)

-- P01: TDUP scalar/string/mixed/nested templates; fresh identity per call,
-- returned mutations do not alter template, nested result oracle parity.
L.guard(probe, "tdup_templates", function()
  local metas = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals, _o1, dmeta)
      local runvals = { n = 4, vals[1], vals[2], vals[3], vals[4] }
      for i = 1, 4 do
        local f = vals[i]
        local m = { f = f }
        metas[i] = m
        m.i0 = debug.getinfo(f, "S")
        m.dump0 = string.dump(f)
        local okc, res, cerr = L.compile_entry(f)
        m.okc = okc; m.res = res; m.cerr = cerr
        if i == 1 then L.record_compile(dmeta, f, okc, res, cerr) end
        m.i1 = debug.getinfo(f, "S")
        m.dump1 = string.dump(f)
      end
      return runvals
    end
  end
  local function runner(vals)
    local e0 = L.entry_stats()
    local out = {}
    local fresh = true
    local mtok = true
    local template_ok = true
    for i = 1, 4 do
      local f = vals[i]
      local a = f()
      local b = f()
      if a == b then fresh = false end
      if getmetatable(a) ~= nil or getmetatable(b) ~= nil then mtok = false end
      local before = L.stable(b, {}, 0)
      if i == 1 then a[1] = 91; a[3] = 93
      elseif i == 2 then a[1] = "MUT"; a[2] = "MUT2"
      elseif i == 3 then a.a = 91; a.k = 93; a[1] = 94
      else a[1][1] = 91; a[2].a = 92 end
      local c = f()
      local after = L.stable(c, {}, 0)
      if before ~= after then template_ok = false end
      -- b must remain equal to its own earlier snapshot after mutating a.
      local bstable = L.stable(b, {}, 0)
      if bstable ~= before then template_ok = false end
      out[#out + 1] = L.stable(a, {}, 0) .. "|" .. L.stable(b, {}, 0) ..
                      "|" .. L.stable(c, {}, 0)
    end
    local s1 = vals[1](); local s2 = vals[2](); local s3 = vals[3](); local s4 = vals[4]()
    local valok =
      s1[1] == 1 and s1[2] == 2 and s1[3] == 3 and s1[4] == 4 and
      s2[1] == "alpha" and s2[2] == "beta" and s2[3] == "gamma" and
      s3.a == 1 and s3.b == true and s3.c == "z" and s3[1] == 2 and
      s3[3] == 4 and s3.k == 5 and
      s4[1][1] == 1 and s4[1][2] == 2 and s4[2].a == "x" and s4[2].b == 2
    local e1 = L.entry_stats()
    metas.agg_delta = L.stats_delta(e1, e0)
    return "fresh=" .. tostring(fresh) .. "|mt=" .. tostring(mtok) ..
           "|tpl=" .. tostring(template_ok) .. "|val=" .. tostring(valok) ..
           "|" .. table.concat(out, ";")
  end
  local o1, o2, dm = L.dual_run(probe, "p01_tdup_templates", SRC_TDUP_TEMPLATES,
                                runner, prepare)
  L.sem(probe, "alloc_tdup_templates", o2)
  if L.is_oracle then return end
  local compile_ok = true
  local stable_ok = true
  for i = 1, 4 do
    local m = metas[i]
    if not (m and m.okc == true and m.res == m.f) then compile_ok = false end
    if not (m and L.debug_stable(m, dm)) then stable_ok = false end
  end
  local agg = metas.agg_delta or {}
  -- 3 simple TDUP functions + nested (outer TNEW + two inner TDUP):
  -- each called 4 times -> alloc= (1+1+1+3)*4 = 24, stores= nested 2*4=8.
  local stats_ok = agg.complete == true and agg.keys_exact == true and
                   agg.executed == 16 and agg.alloc_commits == 24 and
                   agg.store_commits == 8 and agg.deopts == 0 and
                   agg.guard_failures == 0 and agg.declined == 0 and
                   agg.postcommit_deopts == 0 and agg.replays == 0
  local inv = o2:find("fresh=true|mt=true|tpl=true|val=true|", 1, true) ~= nil
  local pass = o1 == o2 and inv and compile_ok and stable_ok and stats_ok
  L.crit(probe, "P01", "tdup_templates_fresh_identity_unshared", pass,
    "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
    ";compile=" .. tostring(compile_ok) .. ";stable=" .. tostring(stable_ok) ..
    ";agg=" .. L.fmt_entry(agg))
  L.crit(probe, "P01", "tdup_templates_exact_alloc_store_counts",
    stats_ok and agg.alloc_commits == 24 and agg.store_commits == 8,
    "agg=" .. L.fmt_entry(agg))
end)

-- P01: independent BC_TNEW asize 0x7ff -> 0x801 and hbits encoding via a
-- valid string.dump bytecode patch; loaded function is opted and executed.
local function run_tnew_patch_case(phase, name, dfield, want_asize, want_hmask)
  local meta = {}
  local prepare = nil
  if not L.is_oracle then
    prepare = function(vals, _o1, dmeta)
      local orig = vals[1]
      local pcs = {}
      if L.ju and type(L.ju.funcbc) == "function" then
        for pc = 0, 63 do
          local ok, ins = pcall(L.ju.funcbc, orig, pc)
          if not ok or ins == nil then break end
          if (ins % 256) == 52 then pcs[#pcs + 1] = pc end
        end
      end
      meta.pcs = #pcs
      if #pcs ~= 1 then meta.perr = "expected one TNEW pc, got " .. tostring(#pcs); return nil end
      local pf, perr, old_d, new_d = L.patch_bcdump_tnew(orig, pcs[1], dfield,
                                                        "=m12s1_patch_" .. name)
      meta.perr = perr; meta.old_d = old_d; meta.new_d = new_d
      if not pf then return nil end
      meta.f = pf
      meta.i0 = debug.getinfo(pf, "S")
      meta.dump0 = string.dump(pf)
      local okc, res, cerr = L.compile_entry(pf)
      meta.okc = okc; meta.res = res; meta.cerr = cerr
      L.record_compile(dmeta, pf, okc, res, cerr)
      meta.i1 = debug.getinfo(pf, "S")
      meta.dump1 = string.dump(pf)
      return { n = 1, pf }
    end
  end
  local function runner(vals)
    local f = vals[1]
    local e0 = L.entry_stats()
    local t1 = f()
    local t2 = f()
    local e1 = L.entry_stats()
    meta.call_delta = L.stats_delta(e1, e0)
    meta.asize = L.table_asize(t1)
    meta.hmask = L.table_hmask(t1)
    meta.mt1 = getmetatable(t1)
    meta.mt2 = getmetatable(t2)
    meta.empty = next(t1) == nil and next(t2) == nil
    meta.fresh = t1 ~= t2
    return "fresh=" .. tostring(t1 ~= t2) .. ";empty=" .. tostring(next(t1) == nil) ..
           ";mt=" .. tostring(getmetatable(t1) == nil) .. ";n=" .. tostring(t1 and 0)
  end
  return function()
    local o1, o2, dm = L.dual_run(probe, "p01_" .. name, SRC_EMPTY_TNEW,
                                  runner, prepare)
    L.sem(probe, "alloc_" .. name, o2)
    if L.is_oracle then return end
    local d = dm.d_run.entry
    local inv = o2 == "fresh=true;empty=true;mt=true;n=0"
    local asize_ok = (meta.asize == want_asize)
    local hmask_ok = (want_hmask == nil) or (meta.hmask == want_hmask)
    local call = meta.call_delta or {}
    local stats_ok = call.complete == true and call.keys_exact == true and
                     call.executed == 2 and call.alloc_commits == 2 and
                     call.store_commits == 0 and call.deopts == 0 and
                     call.guard_failures == 0 and call.declined == 0 and
                     call.postcommit_deopts == 0 and call.replays == 0
    local pass = o1 == o2 and inv and meta.okc == true and
                 meta.res == meta.f and L.debug_stable(meta, dm) and
                 asize_ok and hmask_ok and stats_ok
    if not L.is_oracle then
      L.sem(probe, "candonly_" .. name,
            "asize=" .. tostring(meta.asize) .. ";hmask=" .. tostring(meta.hmask) ..
            ";old_d=" .. tostring(meta.old_d) .. ";new_d=" .. tostring(meta.new_d) ..
            ";call=" .. L.fmt_entry(call) .. ";perr=" .. tostring(meta.perr))
    end
    L.crit(probe, phase, name .. "_decode_encoding", pass,
      "sem=" .. tostring(o1 == o2) .. ";inv=" .. tostring(inv) ..
      ";okc=" .. tostring(meta.okc) .. ";perr=" .. tostring(meta.perr) ..
      ";asize=" .. tostring(meta.asize) .. "/" .. tostring(want_asize) ..
      ";hmask=" .. tostring(meta.hmask) .. "/" .. tostring(want_hmask) ..
      ";stable=" .. tostring(L.debug_stable(meta, dm)) ..
      ";call=" .. L.fmt_entry(call) .. ";d_run=" .. L.fmt_entry(d))
  end
end

L.guard(probe, "tnew_asize_7ff_decode",
  run_tnew_patch_case("P01", "tnew_asize_7ff_decode", 0x7ff, 0x801, nil))
L.guard(probe, "tnew_hbits_decode",
  run_tnew_patch_case("P01", "tnew_hbits_decode", 3 + (3 * 2048), 3, 7))

L.exit(probe)
