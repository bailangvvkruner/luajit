-- Verifier-only independent trace authenticity / guard-before-effect /
-- snapshot / lifecycle audit for LuaJIT v3 XI-SSA M6 (effect-safe table
-- stores in a single natural loop). Run with JIT enabled (default).
-- Verifier-authored from the M6 contract in coord/x64/m6_plan.md; not
-- derived from W2 implementation tests. Prints deterministic PASS/FAIL.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
if not jitmod.status() then
  print("FAIL xi_m6_trace_audit requires JIT enabled")
  os.exit(1)
end

local checks, failures = 0, 0
local function ck(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL " .. tostring(label))
  end
  return cond
end
local function expect(got, want, label)
  return ck(got == want, label .. ": got " .. tostring(got) ..
                           " want " .. tostring(want))
end
local function fresh(src) return assert(loadstring(src))() end
local function argv(...) return { n = select("#", ...), ... } end
local function pk(...) return { n = select("#", ...), ... } end
local function fmt(v)
  local t = type(v)
  if t == "number" then
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" end
    if v == -math.huge then return "-inf" end
    if v == 0 and 1 / v < 0 then return "-0" end
    return string.format("%.17g", v)
  elseif t == "string" then return string.format("%q", v)
  elseif t == "table" then return "<table>"
  elseif t == "function" then return "<function>"
  end
  return tostring(v)
end
local function capture(fn, args)
  local r = pk(pcall(fn, unpack(args, 1, args.n)))
  local o = {}
  for i = 1, r.n do o[i] = fmt(r[i]) end
  return table.concat(o, "|")
end
local function bc_snap(fn)
  local t = {}
  for pc = 0, 511 do
    local ins = ju.funcbc(fn, pc)
    if ins == nil then break end
    t[pc + 1] = ins
  end
  return t
end
local function bc_op(ins) return bit.band(ins, 0xff) end
local function bc_same(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end
local function m2_copy()
  local s = xi.stats()
  return { compiled=s.compiled, rejected=s.rejected, fallbacks=s.fallbacks,
           executed=s.executed, xi_insns=s.xi_insns, reused=s.reused,
           midfallbacks=s.midfallbacks, deopts=s.deopts }
end
local function m2_eq(a, b)
  for k, v in pairs(a) do if b[k] ~= v then return false, k end end
  return true
end
local function reset_hotcounts()
  jitmod.off()
  jitmod.on()
end
local function snap_ref_less(a, b)
  if a.ref ~= b.ref then return a.ref < b.ref end
  return a.sn < b.sn
end
local function allowed_ir(allow_store)
  local allowed = {}
  for op = 0, 10 do allowed[op] = true end  -- cmp/equality/ABC
  allowed[12] = true                         -- NOP
  allowed[17] = true                         -- LOOP
  allowed[19] = true                         -- PHI
  allowed[20] = true                         -- RENAME (official asm marker)
  for op = 22, 30 do allowed[op] = true end  -- constants
  for op = 41, 47 do allowed[op] = true end  -- arithmetic incl NEG
  allowed[52] = true                         -- FPMATH
  allowed[56] = true; allowed[57] = true; allowed[58] = true
  allowed[66] = true; allowed[67] = true     -- ALOAD/HLOAD
  allowed[69] = true                         -- FLOAD
  allowed[71] = true                         -- SLOAD
  allowed[91] = true                         -- CONV
  if allow_store then
    allowed[59] = true                       -- NEWREF
    allowed[62] = true                       -- FREF (nomm cache key)
    allowed[74] = true; allowed[75] = true   -- ASTORE/HSTORE
    allowed[77] = true                       -- FSTORE (nomm cache), if emitted
    allowed[88] = true                       -- TBAR
  end
  return allowed
end

jitmod.off(ck); jitmod.off(expect); jitmod.off(fresh)
jitmod.off(argv); jitmod.off(pk); jitmod.off(fmt); jitmod.off(capture)
jitmod.off(bc_snap); jitmod.off(bc_op); jitmod.off(bc_same)
jitmod.off(m2_copy); jitmod.off(m2_eq); jitmod.off(reset_hotcounts)
jitmod.off(snap_ref_less); jitmod.off(allowed_ir)

-- Snapshot metadata: list of {sn, ref, pos, nslots, entries} for real snaps.
local function snapshot_info(trace, ti)
  local snaps = {}
  for sn = 0, ti.nexit - 1 do
    local s, pos = ju.tracesnap(trace, sn, true)
    if type(s) == "table" then
      snaps[#snaps + 1] = {
        sn = sn, ref = s[0], nslots = s[1], pos = pos,
        entries = s
      }
    end
  end
  return snaps
end
jitmod.off(snapshot_info)

-- Independent guard-before-effect / exact-PC snapshot / effect-chain audit
-- for one store-bearing trace fixture with exactly one TSET bytecode in the
-- loop body. `opts` can request extra IR evidence for a fixture.
local function audit_store_trace(f, trace, ti, orig_bc, loop_pc, label, opts)
  opts = opts or {}
  local allowed = allowed_ir(true)
  local nbad, nloop, nphi = 0, 0, 0
  local nsload_num, nsload_tab, nfload_meta, nmeta_eq = 0, 0, 0, 0
  local naref, naload, nhrefk, nhref, nhload, nabc = 0, 0, 0, 0, 0, 0
  local narith, ncmpguard = 0, 0, 0
  local nnewref, nastore, nhstore, ntbar, nfstore = 0, 0, 0, 0, 0
  local nalloc, ncall, nuref = 0, 0, 0
  local meta_fload, meta_eq = {}, {}
  local s_load_ok, f_load_meta_ok, a_load_ok, h_load_ok, abc_ok = true, true, true, true, true
  local ir = {}
  for i = 1, ti.nins do
    local m, ot, op1, op2, prev = ju.traceir(trace, i)
    local op = math.floor(ot / 256)
    local typ = ot % 256
    local base = bit.band(typ, 0x1f)
    local guard = bit.band(typ, 0x80) ~= 0
    ir[i] = { m = m, ot = ot, op = op, typ = typ, base = base,
              guard = guard, op1 = op1, op2 = op2, prev = prev }
    if not allowed[op] then
      nbad = nbad + 1
      print("BAD_IR_OP " .. tostring(i) .. " op=" .. tostring(op))
    end
    if op == 17 then nloop = nloop + 1 end
    if op == 19 then nphi = nphi + 1 end
    if op == 71 then
      if not guard then s_load_ok = false end
      if base == 14 then nsload_num = nsload_num + 1 end
      if base == 11 then nsload_tab = nsload_tab + 1 end
    end
    if op == 69 and op2 == 5 then
      nfload_meta = nfload_meta + 1
      meta_fload[i] = true
      if base ~= 11 then f_load_meta_ok = false end
    end
    if op == 8 and guard and base == 11 then
      if meta_fload[op1] or meta_fload[op2] then
        nmeta_eq = nmeta_eq + 1
        meta_eq[i] = true
      end
    end
    if op == 56 then naref = naref + 1 end
    if op == 66 then
      naload = naload + 1
      if not guard or not (base == 14 or base == 19) then a_load_ok = false end
    end
    if op == 57 then nhrefk = nhrefk + 1 end
    if op == 58 then nhref = nhref + 1 end
    if op == 67 then
      nhload = nhload + 1
      if not guard or not (base == 14 or base == 19) then h_load_ok = false end
    end
    if op == 10 then
      nabc = nabc + 1
      if not guard then abc_ok = false end
    end
    if op >= 41 and op <= 47 then narith = narith + 1 end
    if op >= 0 and op <= 9 and guard then ncmpguard = ncmpguard + 1 end
    if op == 59 then nnewref = nnewref + 1 end
    if op == 74 then nastore = nastore + 1 end
    if op == 75 then nhstore = nhstore + 1 end
    if op == 88 then ntbar = ntbar + 1 end
    if op == 77 then nfstore = nfstore + 1 end
    if op >= 79 and op <= 84 then nalloc = nalloc + 1 end
    if op >= 95 and op <= 100 then ncall = ncall + 1 end
    if op == 60 or op == 61 or op == 68 then nuref = nuref + 1 end
  end

  ck(s_load_ok, label .. " all SLOAD typecheck guards")
  ck(f_load_meta_ok, label .. " all FLOAD TAB_META typed TAB")
  ck(a_load_ok, label .. " all ALOAD guarded numeric/result")
  ck(h_load_ok, label .. " all HLOAD guarded numeric/result")
  ck(abc_ok, label .. " all ABC bounds guards")
  expect(nbad, 0, label .. " only allowed branch/table/store/numeric IR ops")
  expect(nloop, 1, label .. " exactly one IR_LOOP")
  ck(nphi >= 1, label .. " loop-carried PHIs present")
  ck(ncmpguard >= 1, label .. " loop/condition comparison guards present")
  ck(nsload_num >= 1, label .. " numeric SLOAD present")
  ck(nfload_meta >= 1, label .. " FLOAD TAB_META metatable guard present")
  ck(nmeta_eq >= 1, label .. " EQ null metatable guard present")
  expect(nalloc, 0, label .. " no allocation IR in trace")
  expect(ncall, 0, label .. " no call IR in trace")
  expect(nuref, 0, label .. " no upvalue/method IR in trace")

  ck(nastore + nhstore >= 1, label .. " raw store IR present")
  if opts.need_newref then
    ck(nnewref >= 1, label .. " NEWREF growth IR present")
  end
  if opts.need_tbar then
    ck(ntbar >= 1, label .. " TBAR key barrier IR present")
  end
  if opts.need_fstore then
    ck(nfstore >= 1, label .. " FSTORE nomm-cache invalidation IR present")
  end
  if opts.no_tbar then
    expect(ntbar, 0, label .. " numeric/new key store has no TBAR")
  end
  if opts.no_fstore then
    expect(nfstore, 0, label .. " non-meta-name key has no FSTORE")
  end
  if opts.need_alloc_load_guard then
    ck(naload + nhload >= 1, label .. " guarded old-value ALOAD/HLOAD present")
  end

  -- Locate unique store bytecode PC and store effect chains. Traces can
  -- contain a preheader occurrence (first unrolled iteration) and a loop-body
  -- occurrence of the same source store; audit each linear region around
  -- IR_LOOP separately.
  local store_pcs = {}
  local tget_pcs = {}
  for pc = 0, #orig_bc - 1 do
    local op = bc_op(orig_bc[pc + 1])
    if op == 60 or op == 61 or op == 62 then store_pcs[#store_pcs + 1] = pc end
    if op == 56 or op == 57 or op == 58 then tget_pcs[#tget_pcs + 1] = pc end
  end
  expect(#store_pcs, 1, label .. " exactly one TSET source PC in fixture")
  local store_pc = store_pcs[1] or -1
  local function is_effect_op(op)
    -- NEWREF, ASTORE, HSTORE, FREF (nomm-cache address), FSTORE, TBAR.
    return op == 59 or op == 74 or op == 75 or op == 77 or op == 88 or
           op == 62
  end
  jitmod.off(is_effect_op)
  local effect_indices = {}
  local loop_markers = {}
  for i = 1, ti.nins do
    if ir[i].op == 74 or ir[i].op == 75 then
      effect_indices[#effect_indices + 1] = i
    end
    if ir[i].op == 17 then loop_markers[#loop_markers + 1] = i end
  end
  ck(#effect_indices >= 1, label .. " ASTORE/HSTORE effect indices present")
  local effect_idx = effect_indices[1] or 0
  local loop_idx = loop_markers[1] or (ti.nins + 1)
  local region_ranges = {}
  if loop_idx > 1 then region_ranges[#region_ranges + 1] = { 1, loop_idx - 1 } end
  if loop_idx <= ti.nins then
    region_ranges[#region_ranges + 1] = { loop_idx, ti.nins }
  end
  local guard_inside_chain = false
  local first_chain_start = nil
  local region_effects = {}
  for _, rng in ipairs(region_ranges) do
    local lo, hi = rng[1], rng[2]
    local effs = {}
    local i = lo
    while i <= hi do
      if is_effect_op(ir[i].op) then
        local cstart = i
        local has_store = false
        while i <= hi and is_effect_op(ir[i].op) do
          if ir[i].op == 74 or ir[i].op == 75 then has_store = true end
          if ir[i].guard then guard_inside_chain = true end
          i = i + 1
        end
        local cend = i - 1
        if not first_chain_start then first_chain_start = cstart end
        if not has_store then
          -- An effect-only op separated from its store by a guard IR means a
          -- guard was interleaved inside a store effect chain.
          guard_inside_chain = true
        else
          effs[#effs + 1] = { start = cstart, last = cend, store = cend }
        end
      else
        i = i + 1
      end
    end
    region_effects[#region_effects + 1] = effs
  end
  ck(first_chain_start ~= nil and effect_idx >= first_chain_start,
     label .. " store effect chain order")
  ck(not guard_inside_chain, label .. " no guard IR inside store effect chain")

  -- Meta-null guard must precede the first store effect/newref chain.
  local meta_before = false
  for i = 1, (first_chain_start or effect_idx) - 1 do
    if meta_eq[i] then meta_before = true end
  end
  ck(meta_before, label .. " meta-null EQ guard precedes store effect chain")

  -- Snapshot PC/ref audit: pre-effect snapshot at store PC, post-effect
  -- snapshot strictly after store PC (or loop-stop entry PC), no snapshot at
  -- patched BC_JLOOP, no later-PC snapshot before the store in its linear
  -- region and no post-effect snapshot resuming at/before the completed store.
  local snaps = snapshot_info(trace, ti)
  local entry_pc = loop_pc + 1
  local pre_count, post_count, later_pre_bad = 0, 0, 0
  local snap_ref_bad, snap_pos_bad, snap_patched_bad = 0, 0, 0
  local entry_seen = false
  local function region_for_snapshot(sn)
    if #region_ranges <= 1 then return 1 end
    if sn.ref <= loop_idx then return 1 else return 2 end
  end
  jitmod.off(region_for_snapshot)
  for _, sn in ipairs(snaps) do
    if not (type(sn.ref) == "number" and sn.ref >= 0) then
      snap_ref_bad = snap_ref_bad + 1
    end
    if not (type(sn.pos) == "number" and sn.pos >= 0 and
            sn.pos < #orig_bc) then
      snap_pos_bad = snap_pos_bad + 1
    end
    if sn.pos == loop_pc then snap_patched_bad = snap_patched_bad + 1 end
    if sn.pos == entry_pc then entry_seen = true end
    local ri = region_for_snapshot(sn)
    local effs = region_effects[ri] or {}
    local prev_eff, next_eff = nil, nil
    for _, e in ipairs(effs) do
      if e.last < sn.ref then
        prev_eff = e
      elseif not next_eff and e.start >= sn.ref then
        next_eff = e
        break
      end
    end
    local pre_for_next = next_eff ~= nil and sn.pos == store_pc and
                       sn.ref <= next_eff.start
    if prev_eff and not pre_for_next then
      if sn.pos > store_pc or sn.pos == entry_pc then
        post_count = post_count + 1
      else
        later_pre_bad = later_pre_bad + 1
      end
    else
      if sn.pos == store_pc then
        pre_count = pre_count + 1
      elseif sn.pos > store_pc then
        later_pre_bad = later_pre_bad + 1
      end
    end
  end
  expect(snap_ref_bad, 0, label .. " all snapshot refs numeric non-negative")
  expect(snap_pos_bad, 0, label .. " all snapshot PCs in bytecode range")
  expect(snap_patched_bad, 0, label .. " no snapshot at patched BC_JLOOP/JLOOP")
  ck(entry_seen, label .. " loop entry snapshot present")
  ck(pre_count >= 1, label .. " pre-effect snapshot at store source PC")
  ck(post_count >= 1, label .. " post-effect snapshot advances source PC")
  expect(later_pre_bad, 0,
         label .. " no post-effect snapshot resumes at/before completed store")

  -- Every guard IR emitted after a completed effect in its linear region must
  -- not still exit through a pre-store source PC snapshot.
  local snap_refs = {}
  for _, sn in ipairs(snaps) do snap_refs[#snap_refs + 1] = sn end
  table.sort(snap_refs, snap_ref_less)
  local stale_post_guard = 0
  for ri, rng in ipairs(region_ranges) do
    local lo, hi = rng[1], rng[2]
    local effs = region_effects[ri] or {}
    local first_eff_start = effs[1] and effs[1].start or nil
    if first_eff_start then
      for i = lo, hi do
        if ir[i].guard and i > first_eff_start then
          local latest = nil
          for _, sn in ipairs(snap_refs) do
            if sn.ref <= i and region_for_snapshot(sn) == ri then
              latest = sn
            end
          end
          if latest and latest.pos == store_pc then
            stale_post_guard = stale_post_guard + 1
          end
        end
      end
    end
  end
  expect(stale_post_guard, 0,
         label .. " post-effect guards do not exit via pre-store snapshot")

  if opts.need_post_table_read_snap then
    local seen_tget = false
    for pc = 1, #tget_pcs do
      if tget_pcs[pc] > store_pc then seen_tget = true end
    end
    ck(seen_tget, label .. " source has table read after store")
    local after_read_snap = false
    for _, sn in ipairs(snaps) do
      if sn.pos >= store_pc + 1 then
        local ri = region_for_snapshot(sn)
        for _, e in ipairs(region_effects[ri] or {}) do
          if e.last < sn.ref then after_read_snap = true end
        end
      end
    end
    ck(after_read_snap, label .. " snapshot after store/readback source PC")
  end

  -- Non-empty mcode and loop mcode offset.
  local mc, addr, mcloop = ju.tracemc(trace)
  ck(type(mc) == "string" and #mc > 0, label .. " non-empty machine code")
  ck(type(addr) == "number" and addr ~= 0, label .. " non-zero mcode address")
  ck(type(mcloop) == "number" and mcloop > 0, label .. " non-zero loop mcode offset")

  return {
    snaps = snaps, store_pc = store_pc, effect_idx = effect_idx,
    chain_start = chain_start, chain_end = chain_end, ir = ir,
    counts = {
      newref = nnewref, astore = nastore, hstore = nhstore,
      tbar = ntbar, fstore = nfstore, meta = nfload_meta, eq = nmeta_eq,
      aload = naload, hload = nhload
    }
  }
end
jitmod.off(audit_store_trace)

-- ---------------------------------------------------------------------------
-- 1. Exact M6 benchmark gate shape: table_store_loop from v3/bench.
-- Deterministic local TNEW + TSETV + immediate readback must build exactly
-- one loop-linked root trace with no aborts/side traces and exact checksums.
-- ---------------------------------------------------------------------------
do
  local bench = assert(loadfile("v3/bench/table_store_loop.lua"))()
  jitmod.off(bench.make_args); jitmod.off(bench.expected)
  local f = bench.fn
  local orig_bc = bc_snap(f)
  local orig_dump = string.dump(f)
  xi.statsreset(); xi.jit.statsreset()
  local m2_0 = m2_copy()
  local w = assert(xi.jit.compile(f))
  local js0 = xi.jit.stats()
  local c0 = ju.stats().compiled
  reset_hotcounts()
  local okw = true
  for _ = 1, 160 do
    if w(5) ~= bench.expected(5) then okw = false break end
  end
  ck(okw, "bench warm result exact")
  local extra = 0
  while ju.funcinfo(f).trace == 0 and extra < 3840 do
    if w(5) ~= bench.expected(5) then okw = false break end
    extra = extra + 1
  end
  ck(okw, "bench warm trace attempt result exact")
  local js1 = xi.jit.stats()
  expect(js1.trace_built, js0.trace_built + 1, "bench exactly one XI trace built")
  expect(js1.trace_aborts, js0.trace_aborts, "bench zero XI trace aborts")
  expect(js1.compile_attempts, js0.compile_attempts, "bench compile attempts stable")
  expect(js1.compile_rejections, js0.compile_rejections, "bench rejections stable")
  ck(ju.stats().compiled == c0 + 1, "bench exactly one compiled root trace")
  local m2ok, m2why = m2_eq(m2_copy(), m2_0)
  ck(m2ok, "bench M2 stats untouched" .. (m2why and (" (" .. m2why .. ")") or ""))
  expect(string.dump(f), orig_dump, "bench string.dump stable after trace build")

  local trace = ju.funcinfo(f).trace
  ck(trace > 0, "bench root trace attached")
  local ti = ju.traceinfo(trace)
  ck(type(ti) == "table", "bench traceinfo available")
  if type(ti) == "table" then
    expect(ti.linktype, "loop", "bench root linktype loop")
    expect(ti.link, trace, "bench root trace self-linked")
    local cur_bc = bc_snap(f)
    local changed = {}
    for pc = 1, #orig_bc do
      if cur_bc[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc - 1 end
    end
    expect(#changed, 1, "bench exactly one bytecode patch")
    local loop_pc = changed[1] or -1
    ck(loop_pc >= 0, "bench loop patch PC located")
    if loop_pc >= 0 then
      expect(bc_op(orig_bc[loop_pc + 1]), 85, "bench patch old BC_LOOP")
      expect(bc_op(cur_bc[loop_pc + 1]), 87, "bench patch new BC_JLOOP")
    end
    local audit = audit_store_trace(f, trace, ti, orig_bc, loop_pc,
      "bench", { need_newref = false, need_post_table_read_snap = true,
                 no_tbar = true, no_fstore = true })
    ck((audit.counts.astore + audit.counts.hstore) >= 1,
       "bench ASTORE/HSTORE store counts")
    local exp = { [0] = 0, [1] = 7, [2] = 21, [100] = 5050,
                  [1000] = 49906, [200000] = 9999864 }
    for _, n in ipairs({0, 1, 2, 100, 1000, 200000}) do
      expect(w(n), exp[n], "bench exact checksum n=" .. n)
      expect(bench.expected(n), exp[n], "bench independent expected n=" .. n)
    end
    expect(string.dump(f), orig_dump, "bench string.dump stable after big calls")
    expect(xi.jit.stats().trace_built, js1.trace_built,
           "bench big calls no new build")
    expect(xi.jit.stats().trace_aborts, js1.trace_aborts,
           "bench big calls no new abort")
  end
end

-- ---------------------------------------------------------------------------
-- 2. Preinitialized parameter-table read-modify-write: store old-value
-- guards, post-effect guard exits resume at/after next PC, completed store
-- mutations remain exactly once, repeated exits progress, no side traces.
-- ---------------------------------------------------------------------------
do
  local RMW = [[return function(t,n)
    local i=1 local s=0
    while i<=n do
      t[i]=t[i]+1
      s=s+t[i]
      i=i+1
    end
    return s
  end]]
  local function base()
    return { [1]=10, [2]=20, [3]=30, [4]=40, [5]=50 }
  end
  jitmod.off(base)
  local f = fresh(RMW)
  local orig_bc = bc_snap(f)
  local orig_dump = string.dump(f)
  xi.statsreset(); xi.jit.statsreset()
  local m2_0 = m2_copy()
  local w = assert(xi.jit.compile(f))
  local js0 = xi.jit.stats()
  local c0 = ju.stats().compiled
  reset_hotcounts()
  local okw = true
  for _ = 1, 160 do
    local t = base()
    if w(t, 4) ~= 104 then okw = false break end
    if t[1] ~= 11 or t[2] ~= 21 or t[3] ~= 31 or t[4] ~= 41 then
      okw = false break
    end
  end
  ck(okw, "rmw warm result/table exact")
  local extra = 0
  while ju.funcinfo(f).trace == 0 and extra < 3840 do
    local t = base()
    if w(t, 4) ~= 104 then okw = false break end
    extra = extra + 1
  end
  ck(okw and ju.funcinfo(f).trace > 0, "rmw warm trace built")
  local js1 = xi.jit.stats()
  expect(js1.trace_built, js0.trace_built + 1, "rmw exactly one XI trace built")
  expect(js1.trace_aborts, js0.trace_aborts, "rmw no XI trace aborts")
  ck(ju.stats().compiled == c0 + 1, "rmw exactly one compiled trace")
  local m2ok, m2why = m2_eq(m2_copy(), m2_0)
  ck(m2ok, "rmw M2 stats untouched" .. (m2why and (" (" .. m2why .. ")") or ""))
  expect(string.dump(f), orig_dump, "rmw string.dump stable")
  local trace = ju.funcinfo(f).trace
  local ti = ju.traceinfo(trace)
  ck(type(ti) == "table" and ti.linktype == "loop" and ti.link == trace,
     "rmw root trace loop-linked")
  if type(ti) == "table" then
    local changed = {}
    local cur_bc = bc_snap(f)
    for pc = 1, #orig_bc do
      if cur_bc[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc - 1 end
    end
    expect(#changed, 1, "rmw one patch site")
    local loop_pc = changed[1] or -1
    if loop_pc >= 0 then
      expect(bc_op(orig_bc[loop_pc + 1]), 85, "rmw patch old BC_LOOP")
      expect(bc_op(cur_bc[loop_pc + 1]), 87, "rmw patch new BC_JLOOP")
    end
    audit_store_trace(f, trace, ti, orig_bc, loop_pc, "rmw",
      { need_newref = false, need_alloc_load_guard = true,
        no_tbar = true, no_fstore = true })
  end

  local oracle = fresh(RMW); jitmod.off(oracle)
  local function same_table(a, b, n)
    for i = 1, n do
      if a[i] ~= b[i] then return false, i end
    end
    for k, v in pairs(a) do
      if b[k] ~= v then return false, k end
    end
    for k, v in pairs(b) do
      if a[k] ~= v then return false, k end
    end
    return true
  end
  jitmod.off(same_table)
  local function both(t1, t2, n)
    local ok1, s1 = pcall(w, t1, n)
    local ok2, s2 = pcall(oracle, t2, n)
    local eqtab, badkey = true, nil
    if type(t1) == "table" or type(t2) == "table" then
      if type(t1) ~= "table" or type(t2) ~= "table" then
        eqtab = false
      else
        eqtab, badkey = same_table(t1, t2, math.max(n, 5))
      end
    end
    ck(ok1 == ok2, "rmw pcall status differential")
    ck(fmt(s1) == fmt(s2), "rmw result/error differential")
    ck(eqtab, "rmw table content differential" ..
               (badkey and (" key=" .. tostring(badkey)) or ""))
    return ok1, s1
  end
  jitmod.off(both)

  -- Completed stores before a later value guard exit must not be repeated.
  local t1, t2 = base(), base(); t1[3] = "30"; t2[3] = "30"
  local ok = both(t1, t2, 4)
  ck(ok, "rmw string-coercion guard exit succeeds")
  expect(t1[1], 11, "rmw guard exit t1 once")
  expect(t1[2], 21, "rmw guard exit t2 once")
  expect(t1[3], 31, "rmw guard exit t3 coerced once")
  expect(t1[4], 41, "rmw guard exit t4 once")
  for _ = 1, 200 do
    local a, b = base(), base(); a[3] = "30"; b[3] = "30"
    if not both(a, b, 4) or a[1] ~= 11 or a[2] ~= 21 or
       a[3] ~= 31 or a[4] ~= 41 then
      ck(false, "rmw repeated guard exit progress")
      break
    end
  end
  expect(xi.jit.stats().trace_built, js1.trace_built,
         "rmw guard exits no XI build")
  expect(xi.jit.stats().trace_aborts, js1.trace_aborts,
         "rmw guard exits no XI abort")
  expect(ju.stats().compiled, c0 + 1, "rmw guard exits no side traces")
  expect(ju.funcinfo(f).trace, trace, "rmw root trace stays attached")

  -- Error after completed stores (missing/nil old value on iteration 3).
  local e1, e2 = base(), base(); e1[3] = nil; e2[3] = nil
  local okerr = both(e1, e2, 4)
  ck(not okerr, "rmw nil old-value error propagates")
  expect(e1[1], 11, "rmw error keeps prior t1 once")
  expect(e1[2], 21, "rmw error keeps prior t2 once")
  expect(e1[3], nil, "rmw error leaves failing key untouched")
  expect(e1[4], 40, "rmw error keeps later key untouched")
  for _ = 1, 80 do
    local a, b = base(), base(); a[3] = nil; b[3] = nil
    if both(a, b, 4) then ck(false, "rmw repeated nil error progress") break end
  end
  expect(xi.jit.stats().trace_built, js1.trace_built,
         "rmw nil errors no XI build")
  expect(xi.jit.stats().trace_aborts, js1.trace_aborts,
         "rmw nil errors no XI abort")
  expect(ju.stats().compiled, c0 + 1, "rmw nil errors no side traces")
  expect(ju.funcinfo(f).trace, trace, "rmw nil error root attached")

  -- Numeric value change, non-table entry, zero-trip, metatable added after.
  local n1, n2 = base(), base()
  n1[1], n2[1] = -0.0, -0.0
  n1[2], n2[2] = 1.5, 1.5
  n1[3], n2[3] = math.huge, math.huge
  both(n1, n2, 3)
  expect(n1[3], math.huge, "rmw numeric edge value exact")
  local nt1 = both(3, 3, 3)
  ck(not nt1, "rmw non-table base error propagates")
  local z1, z2 = base(), base()
  expect(w(z1, 0), oracle(z2, 0), "rmw zero-trip result differential")
  ck(same_table(z1, z2, 5), "rmw zero-trip table untouched")
  local mmc = 0
  local function mm(t, k) mmc = mmc + 1 return 100 end
  jitmod.off(mm)
  local m1, m2 = base(), base()
  setmetatable(m1, { __index = mm }); setmetatable(m2, { __index = mm })
  local okm1, sm1 = pcall(w, m1, 4)
  local okm2, sm2 = pcall(oracle, m2, 4)
  ck(okm1 == okm2 and fmt(sm1) == fmt(sm2),
     "rmw metatable existing keys differential")
  ck(same_table(m1, m2, 5), "rmw metatable existing keys table exact")
  expect(mmc, 0, "rmw existing keys never invoke __index")

  -- Guard-exit line hooks still resume after completed stores.
  local lines = 0
  local function hookfn() lines = lines + 1 end
  jitmod.off(hookfn)
  local ht = base()
  debug.sethook(hookfn, "l")
  local okh, rh = pcall(w, ht, 4)
  debug.sethook()
  ck(okh and rh == 104, "rmw line hook result exact")
  ck(lines > 0, "rmw line hook resumes after trace")
end

-- ---------------------------------------------------------------------------
-- 3. Parameter TSETS existing string key: HSTORE + TBAR + official nomm
-- path (for fast metamethod key), aggressive GC/weak tables/key survival.
-- ---------------------------------------------------------------------------
do
  local TSETS = [[return function(t,n)
    local i=1 local s=0
    while i<=n do
      t.x=i*3
      s=s+t.x
      i=i+1
    end
    return s
  end]]
  local function base() return { x = 1 } end
  jitmod.off(base)
  local f = fresh(TSETS)
  local orig_bc = bc_snap(f)
  local orig_dump = string.dump(f)
  local w = assert(xi.jit.compile(f))
  local js0 = xi.jit.stats()
  local c0 = ju.stats().compiled
  reset_hotcounts()
  local okw = true
  for _ = 1, 160 do
    local t = base()
    if w(t, 4) ~= 30 or t.x ~= 12 then okw = false break end
  end
  ck(okw, "tsets warm result/table exact")
  local extra = 0
  while ju.funcinfo(f).trace == 0 and extra < 3840 do
    local t = base()
    if w(t, 4) ~= 30 then okw = false break end
    extra = extra + 1
  end
  ck(okw and ju.funcinfo(f).trace > 0, "tsets trace built")
  local js1 = xi.jit.stats()
  expect(js1.trace_built, js0.trace_built + 1, "tsets one XI trace built")
  expect(js1.trace_aborts, js0.trace_aborts, "tsets no XI abort")
  ck(ju.stats().compiled == c0 + 1, "tsets one compiled trace")
  expect(string.dump(f), orig_dump, "tsets string.dump stable")
  local trace = ju.funcinfo(f).trace
  local ti = ju.traceinfo(trace)
  ck(type(ti) == "table" and ti.linktype == "loop" and ti.link == trace,
     "tsets root trace loop-linked")
  if type(ti) == "table" then
    local cur_bc = bc_snap(f)
    local changed = {}
    for pc = 1, #orig_bc do
      if cur_bc[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc - 1 end
    end
    local loop_pc = changed[1] or -1
    expect(#changed, 1, "tsets one patch site")
    if loop_pc >= 0 then
      expect(bc_op(orig_bc[loop_pc + 1]), 85, "tsets patch old BC_LOOP")
      expect(bc_op(cur_bc[loop_pc + 1]), 87, "tsets patch new BC_JLOOP")
    end
    local audit = audit_store_trace(f, trace, ti, orig_bc, loop_pc, "tsets",
      { need_newref = false, need_tbar = true, no_fstore = true })
    ck(audit.counts.hstore >= 1 and audit.counts.tbar >= 1,
       "tsets HSTORE+TBAR counts")
  end

  -- Agressive incremental GC and weak-key/weak-value tables: exact values,
  -- string key survival, no collected/corrupted objects.
  local oldpause = collectgarbage("setpause", 0)
  local oldstep = collectgarbage("setstepmul", 1000)
  local gcok = true
  for k = 1, 80 do
    local t = base()
    local got = w(t, 20)
    if got ~= 630 or t.x ~= 60 then gcok = false break end
    if k % 5 == 0 then collectgarbage("step", 4) end
  end
  ck(gcok, "tsets aggressive GC exact table contents")
  local weakk = setmetatable({}, { __mode = "k" })
  weakk.x = 1
  local weakv = setmetatable({ x = 1 }, { __mode = "v" })
  local w1 = w(weakk, 10)
  local w2 = w(weakv, 10)
  collectgarbage("collect"); collectgarbage("collect")
  expect(w1, 165, "tsets weak-key table result")
  expect(w2, 165, "tsets weak-value table result")
  expect(weakk.x, 30, "tsets weak-key constant string key survives GC")
  expect(weakv.x, 30, "tsets weak-value scalar table survives GC")
  collectgarbage("setpause", oldpause)
  collectgarbage("setstepmul", oldstep)
  expect(xi.jit.stats().trace_built, js1.trace_built,
         "tsets GC no XI rebuild")
  expect(ju.funcinfo(f).trace, trace, "tsets GC root trace stays attached")

  -- Metatable on existing key: trace meta guard fails, interpreter resumes
  -- exact store PC and raw-updates existing key exactly once.
  local mmc = 0
  local function mm_new(tt, k, v) mmc = mmc + 1 rawset(tt, k, v + 1000) end
  jitmod.off(mm_new)
  local t = base()
  setmetatable(t, { __newindex = mm_new })
  local got = w(t, 4)
  expect(got, 30, "tsets metatable existing-key result")
  expect(t.x, 12, "tsets metatable existing-key raw store once")
  expect(mmc, 0, "tsets existing key does not invoke __newindex")

  -- Missing-key TSETS fixture: metatable __newindex error leaves table
  -- untouched by the trace and invokes metamethod exactly once per store.
  local MISS = [[return function(t,n)
    local i=1 local s=0
    while i<=n do
      t.y=i
      s=s+1
      i=i+1
    end
    return s
  end]]
  local mf = fresh(MISS)
  local mbc = bc_snap(mf)
  local mw = assert(xi.jit.compile(mf))
  local mjs0 = xi.jit.stats()
  reset_hotcounts()
  local mok = true
  for _ = 1, 160 do
    local mt = {}
    if mw(mt, 1) ~= 1 or mt.y ~= 1 then mok = false break end
  end
  ck(mok, "missing-key TSETS warm exact")
  local mextra = 0
  while ju.funcinfo(mf).trace == 0 and mextra < 3840 do
    local mt = {}
    if mw(mt, 1) ~= 1 then mok = false break end
    mextra = mextra + 1
  end
  ck(mok and ju.funcinfo(mf).trace > 0, "missing-key TSETS trace built")
  local mtrace = ju.funcinfo(mf).trace
  local mti = ju.traceinfo(mtrace)
  if type(mti) == "table" then
    local mchanged = {}
    local mcur = bc_snap(mf)
    for pc = 1, #mbc do
      if mcur[pc] ~= mbc[pc] then mchanged[#mchanged + 1] = pc - 1 end
    end
    local mloop = mchanged[1] or -1
    if mloop >= 0 then
      expect(bc_op(mbc[mloop + 1]), 85, "missing TSETS patch old BC_LOOP")
      expect(bc_op(mcur[mloop + 1]), 87, "missing TSETS patch new BC_JLOOP")
    end
    audit_store_trace(mf, mtrace, mti, mbc, mloop, "missing_tsets",
      { need_newref = true, need_tbar = false, no_fstore = true })
  end
  local oracle = fresh(MISS); jitmod.off(oracle)
  local calls = 0
  local function mm_record(tt, k, v) calls = calls + 1 rawset(tt, k, v) end
  jitmod.off(mm_record)
  local e1, e2 = {}, {}
  setmetatable(e1, { __newindex = mm_record })
  setmetatable(e2, { __newindex = mm_record })
  calls = 0
  local g1, s1 = mw(e1, 4)
  local g2, s2 = oracle(e2, 4)
  expect(g1, g2, "missing TSETS __newindex result differential")
  expect(fmt(s1), fmt(s2), "missing TSETS __newindex return differential")
  expect(calls, 2, "missing TSETS __newindex rawset once per invocation")
  expect(e1.y, 4, "missing TSETS __newindex raw table content")

  -- Repeated missing-key no-op metamethod: every iteration guard-exits before
  -- the effect and invokes __newindex exactly once (4 per invocation).
  local noopcalls = 0
  local function mm_noop(tt, k, v) noopcalls = noopcalls + 1 end
  jitmod.off(mm_noop)
  local n1, n2 = {}, {}
  setmetatable(n1, { __newindex = mm_noop })
  setmetatable(n2, { __newindex = mm_noop })
  local ng1, ns1 = mw(n1, 4)
  local ng2, ns2 = oracle(n2, 4)
  expect(ng1, ng2, "missing TSETS noop metamethod result differential")
  expect(fmt(ns1), fmt(ns2), "missing TSETS noop metamethod return differential")
  expect(noopcalls, 8, "missing TSETS noop metamethod exact once per store")
  local n1n, n2n = 0, 0
  for _ in pairs(n1) do n1n = n1n + 1 end
  for _ in pairs(n2) do n2n = n2n + 1 end
  expect(n1n, 0, "missing TSETS noop wrapper leaves table untouched")
  expect(n2n, 0, "missing TSETS noop oracle leaves table untouched")

  local errcalls, errtab = 0, {}
  local function mm_err(tt, k, v)
    errcalls = errcalls + 1
    error("m6_newindex_error")
  end
  jitmod.off(mm_err)
  setmetatable(errtab, { __newindex = mm_err })
  local okerr, err = pcall(mw, errtab, 3)
  ck(not okerr, "missing TSETS __newindex error propagates")
  ck(type(err) == "string" and err:find("m6_newindex_error", 1, true) ~= nil,
     "missing TSETS __newindex exact error message")
  expect(errcalls, 1, "missing TSETS error metamethod called once before effect")
  local rawcount = 0
  for _ in pairs(errtab) do rawcount = rawcount + 1 end
  expect(rawcount, 0, "missing TSETS pre-effect guard leaves table untouched")
  expect(xi.jit.stats().trace_built, mjs0.trace_built + 1,
         "missing TSETS errors no extra build")
  expect(ju.funcinfo(mf).trace, mtrace,
         "missing TSETS root trace remains attached")

  -- TSETS fast metamethod-name key ("newindex") exercises official nomm
  -- cache invalidation FSTORE after the store/barrier.
  local FAST = [[return function(t,n)
    local i=1 local s=0
    while i<=n do
      t["__newindex"]=i
      s=s+1
      i=i+1
    end
    return s
  end]]
  local ff = fresh(FAST)
  local fbc = bc_snap(ff)
  local fw = assert(xi.jit.compile(ff))
  reset_hotcounts()
  local fok = true
  for _ = 1, 160 do
    local ft = { ["__newindex"] = 1 }
    if fw(ft, 3) ~= 3 or ft["__newindex"] ~= 3 then fok = false break end
  end
  ck(fok, "fast-name TSETS warm exact")
  local fextra = 0
  while ju.funcinfo(ff).trace == 0 and fextra < 3840 do
    local ft = { ["__newindex"] = 1 }
    if fw(ft, 3) ~= 3 then fok = false break end
    fextra = fextra + 1
  end
  ck(fok and ju.funcinfo(ff).trace > 0, "fast-name TSETS trace built")
  local ftrace = ju.funcinfo(ff).trace
  local fti = ju.traceinfo(ftrace)
  if type(fti) == "table" then
    local fcur = bc_snap(ff)
    local fchanged = {}
    for pc = 1, #fbc do
      if fcur[pc] ~= fbc[pc] then fchanged[#fchanged + 1] = pc - 1 end
    end
    local floop = fchanged[1] or -1
    if floop >= 0 then
      expect(bc_op(fbc[floop + 1]), 85, "fast-name TSETS old BC_LOOP")
      expect(bc_op(fcur[floop + 1]), 87, "fast-name TSETS new BC_JLOOP")
    end
    local faudit = audit_store_trace(ff, ftrace, fti, fbc, floop,
      "fast_name_tsets",
      { need_newref = false, need_tbar = true, need_fstore = true })
    ck(faudit.counts.fstore >= 1, "fast-name TSETS FSTORE count")
  end
  local fo = fresh(FAST); jitmod.off(fo)
  local ft1, ft2 = { ["__newindex"] = 1 }, { ["__newindex"] = 1 }
  expect(fw(ft1, 5), fo(ft2, 5), "fast-name TSETS result differential")
  expect(ft1["__newindex"], ft2["__newindex"],
         "fast-name TSETS table differential")
end

-- ---------------------------------------------------------------------------
-- 4. Branch guard after completed store: preinitialized RMW and completed
-- stores must remain exactly once when opposite arm exits after store.
-- ---------------------------------------------------------------------------
do
  local BR = [[return function(t,n,a)
    local i=1 local s=0
    while i<=n do
      local old=t[i]
      t[i]=old+1
      if a>0 then s=s+t[i] else s=s-t[i] end
      i=i+1
    end
    return s
  end]]
  local function base()
    return { [1]=10, [2]=20, [3]=30, [4]=40 }
  end
  jitmod.off(base)
  local f = fresh(BR)
  local orig_bc = bc_snap(f)
  local w = assert(xi.jit.compile(f))
  local js0 = xi.jit.stats()
  local c0 = ju.stats().compiled
  reset_hotcounts()
  local okw = true
  for _ = 1, 160 do
    local t = base()
    if w(t, 4, 1) ~= 104 then okw = false break end
  end
  ck(okw, "branch-after-store warm exact")
  local extra = 0
  while ju.funcinfo(f).trace == 0 and extra < 3840 do
    local t = base()
    if w(t, 4, 1) ~= 104 then okw = false break end
    extra = extra + 1
  end
  ck(okw and ju.funcinfo(f).trace > 0, "branch-after-store trace built")
  local js1 = xi.jit.stats()
  expect(js1.trace_built, js0.trace_built + 1, "branch-after one XI build")
  expect(js1.trace_aborts, js0.trace_aborts, "branch-after no aborts")
  local trace = ju.funcinfo(f).trace
  local ti = ju.traceinfo(trace)
  if type(ti) == "table" then
    local cur = bc_snap(f)
    local changed = {}
    for pc = 1, #orig_bc do
      if cur[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc - 1 end
    end
    local loop_pc = changed[1] or -1
    if loop_pc >= 0 then
      expect(bc_op(orig_bc[loop_pc + 1]), 85, "branch-after old BC_LOOP")
      expect(bc_op(cur[loop_pc + 1]), 87, "branch-after new BC_JLOOP")
    end
    audit_store_trace(f, trace, ti, orig_bc, loop_pc, "branch_after",
      { need_newref = false, need_alloc_load_guard = true,
        need_post_table_read_snap = true, no_tbar = true, no_fstore = true })
  end
  local oracle = fresh(BR); jitmod.off(oracle)
  local function both(a, b, n, arm)
    local ok1, r1 = pcall(w, a, n, arm)
    local ok2, r2 = pcall(oracle, b, n, arm)
    ck(ok1 == ok2 and fmt(r1) == fmt(r2),
       "branch-after post-effect exit differential")
    ck(ok1 and r1 == -104 or ok1 and r1 == 104 or not ok1,
       "branch-after return matches arm")
    for i = 1, n do
      if a[i] ~= b[i] then ck(false, "branch-after table value " .. i) break end
      if a[i] ~= base()[i] + 1 then
        ck(false, "branch-after store exactly once " .. i)
        break
      end
    end
    return ok1, r1
  end
  jitmod.off(both)
  local a1, a2 = base(), base()
  local okarm, rarm = both(a1, a2, 4, -1)
  ck(okarm and rarm == -104, "branch-after opposite arm result")
  expect(a1[1], 11, "branch-after t1 once")
  expect(a1[2], 21, "branch-after t2 once")
  expect(a1[3], 31, "branch-after t3 once")
  expect(a1[4], 41, "branch-after t4 once")
  for _ = 1, 200 do
    local b1, b2 = base(), base()
    if not both(b1, b2, 4, -1) or b1[1] ~= 11 or b1[4] ~= 41 then
      ck(false, "branch-after repeated exit progress")
      break
    end
  end
  expect(xi.jit.stats().trace_built, js1.trace_built,
         "branch-after exits no XI build")
  expect(xi.jit.stats().trace_aborts, js1.trace_aborts,
         "branch-after exits no XI abort")
  expect(ju.stats().compiled, c0 + 1, "branch-after exits no side traces")
  expect(ju.funcinfo(f).trace, trace, "branch-after root trace attached")
end

-- ---------------------------------------------------------------------------
-- 5. Store growth, post-store value-guard error, zero-trip, and guard exit
-- before effect leaves target table touched only by original interpreter.
-- ---------------------------------------------------------------------------
do
  local GROW = [[return function(n)
    local t={} local i=1 local s=0
    while i<=n do
      t[i]=i*2
      s=s+t[i]
      i=i+1
    end
    return s,t
  end]]
  local f = fresh(GROW)
  local orig_bc = bc_snap(f)
  local w = assert(xi.jit.compile(f))
  reset_hotcounts()
  local okw = true
  for _ = 1, 160 do
    local s, t = w(1)
    if s ~= 2 or t[1] ~= 2 then okw = false break end
  end
  ck(okw, "grow warm exact")
  local extra = 0
  while ju.funcinfo(f).trace == 0 and extra < 3840 do
    local s, t = w(1)
    if s ~= 2 or t[1] ~= 2 then okw = false break end
    extra = extra + 1
  end
  ck(okw and ju.funcinfo(f).trace > 0, "grow trace built")
  local trace = ju.funcinfo(f).trace
  local ti = ju.traceinfo(trace)
  if type(ti) == "table" then
    local cur = bc_snap(f)
    local changed = {}
    for pc = 1, #orig_bc do
      if cur[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc - 1 end
    end
    local loop_pc = changed[1] or -1
    if loop_pc >= 0 then
      expect(bc_op(orig_bc[loop_pc + 1]), 85, "grow old BC_LOOP")
      expect(bc_op(cur[loop_pc + 1]), 87, "grow new BC_JLOOP")
    end
    audit_store_trace(f, trace, ti, orig_bc, loop_pc, "grow",
      { need_newref = true, no_tbar = true, no_fstore = true })
  end
  local oracle = fresh(GROW); jitmod.off(oracle)
  local s1, t1 = w(500)
  local s2, t2 = oracle(500)
  expect(s1, s2, "grow growth result differential")
  for i = 1, 500 do
    if t1[i] ~= t2[i] or t1[i] ~= i * 2 then
      ck(false, "grow table content " .. i)
      break
    end
  end
  ck(t1[500] == 1000 and t2[500] == 1000, "grow high key exact")
  collectgarbage("collect"); collectgarbage("collect")
  local s3, t3 = w(300)
  expect(s3, 90300, "grow after GC exact result")
  expect(t3[300], 600, "grow after GC exact table content")
  local s0, t0 = w(0)
  expect(s0, 0, "grow zero-trip result")
  local zero_count = 0
  for _ in pairs(t0) do zero_count = zero_count + 1 end
  expect(zero_count, 0, "grow zero-trip table empty")

  -- Pre-store guard failure on first store (metatable __newindex error) must
  -- leave target table untouched by the trace and call metamethod once.
  local STORE = [[return function(t,n)
    local i=1
    while i<=n do
      t[i]=i*2
      i=i+1
    end
    return i
  end]]
  local sf = fresh(STORE)
  local sbc = bc_snap(sf)
  local sw = assert(xi.jit.compile(sf))
  reset_hotcounts()
  local sok = true
  for _ = 1, 160 do
    local st = {}
    if sw(st, 1) ~= 2 or st[1] ~= 2 then sok = false break end
  end
  ck(sok, "pre-effect store warm exact")
  local sextra = 0
  while ju.funcinfo(sf).trace == 0 and sextra < 3840 do
    local st = {}
    if sw(st, 1) ~= 2 then sok = false break end
    sextra = sextra + 1
  end
  ck(sok and ju.funcinfo(sf).trace > 0, "pre-effect store trace built")
  local str_trace = ju.funcinfo(sf).trace
  local sti = ju.traceinfo(str_trace)
  if type(sti) == "table" then
    local sc = bc_snap(sf)
    local changed = {}
    for pc = 1, #sbc do
      if sc[pc] ~= sbc[pc] then changed[#changed + 1] = pc - 1 end
    end
    local loop_pc = changed[1] or -1
    if loop_pc >= 0 then
      expect(bc_op(sbc[loop_pc + 1]), 85, "pre-effect store old BC_LOOP")
      expect(bc_op(sc[loop_pc + 1]), 87, "pre-effect store new BC_JLOOP")
    end
    audit_store_trace(sf, str_trace, sti, sbc, loop_pc, "pre_effect_store",
      { need_newref = true, no_tbar = true, no_fstore = true })
  end
  local serr_count, serr_table = 0, {}
  local function smm_err(tt, k, v)
    serr_count = serr_count + 1
    error("m6_store_mm_error")
  end
  jitmod.off(smm_err)
  setmetatable(serr_table, { __newindex = smm_err })
  local sokerr, serr = pcall(sw, serr_table, 4)
  ck(not sokerr, "pre-effect store metamethod error propagates")
  ck(type(serr) == "string" and serr:find("m6_store_mm_error", 1, true) ~= nil,
     "pre-effect store metamethod exact error")
  expect(serr_count, 1, "pre-effect store metamethod called once")
  local raw_n = 0
  for _ in pairs(serr_table) do raw_n = raw_n + 1 end
  expect(raw_n, 0, "pre-effect store leaves table untouched")
  local oracle_t = {}
  setmetatable(oracle_t, { __newindex = smm_err })
  -- Oracle comparison via fresh source (its metatable error is expected too).
  local so = fresh(STORE); jitmod.off(so)
  local sook, soerr = pcall(so, oracle_t, 4)
  ck(sook == sokerr and fmt(soerr) == fmt(serr),
     "pre-effect store error differential")
  ck(xi.jit.stats().trace_built > 0 and
     ju.funcinfo(sf).trace == str_trace,
     "pre-effect store root trace survived guard exit")

  -- Pre-effect metatable non-error rawset path counts once per store.
  local calls = 0
  local function smm_record(tt, k, v)
    calls = calls + 1
    rawset(tt, k, v)
  end
  jitmod.off(smm_record)
  local rt = {}
  setmetatable(rt, { __newindex = smm_record })
  calls = 0
  local rv = sw(rt, 4)
  expect(rv, 5, "pre-effect store metamethod wrapper result")
  expect(calls, 4, "pre-effect store __newindex once per store")
  expect(rt[4], 8, "pre-effect store rawset table content")
end

-- ---------------------------------------------------------------------------
-- 6. Post-store value-guard exit/error on later iteration (no whole-call
-- restart; prior completed stores remain once; no side traces).
-- ---------------------------------------------------------------------------
do
  local POST = [[return function(t,u,n,a)
    local i=1 local s=0
    while i<=n do
      t[i]=t[i]+1
      if a>0 then s=s+u[i] else s=s-u[i] end
      i=i+1
    end
    return s
  end]]
  local function base()
    return { 10, 20, 30, 40 }
  end
  local function ub() return { 1, 2, 3, 4 } end
  jitmod.off(base); jitmod.off(ub)
  local f = fresh(POST)
  local w = assert(xi.jit.compile(f))
  local js0 = xi.jit.stats()
  local c0 = ju.stats().compiled
  reset_hotcounts()
  local okw = true
  for _ = 1, 160 do
    if w(base(), ub(), 4, 1) ~= 10 then okw = false break end
  end
  ck(okw, "post-store warm exact")
  local extra = 0
  while ju.funcinfo(f).trace == 0 and extra < 3840 do
    if w(base(), ub(), 4, 1) ~= 10 then okw = false break end
    extra = extra + 1
  end
  ck(okw and ju.funcinfo(f).trace > 0, "post-store trace built")
  local js1 = xi.jit.stats()
  local trace = ju.funcinfo(f).trace
  expect(js1.trace_built, js0.trace_built + 1, "post-store one XI build")
  expect(js1.trace_aborts, js0.trace_aborts, "post-store no abort")
  local oracle = fresh(POST); jitmod.off(oracle)
  local t1, t2 = base(), base()
  local u1, u2 = ub(), ub()
  u1[2] = nil; u2[2] = nil
  local ok1, s1 = pcall(w, t1, u1, 4, 1)
  local ok2, s2 = pcall(oracle, t2, u2, 4, 1)
  ck(ok1 == ok2 and not ok1, "post-store later value guard error propagates")
  ck(fmt(s1) == fmt(s2), "post-store error differential")
  expect(t1[1], 11, "post-store error prior t1 incremented once")
  expect(t1[2], 21, "post-store error iteration2 store completed once")
  expect(t1[3], 30, "post-store error later key untouched")
  expect(t1[4], 40, "post-store error later key4 untouched")
  for _ = 1, 80 do
    local a, b = base(), base()
    local ua, ub2 = ub(), ub()
    ua[2] = "bad"; ub2[2] = "bad"
    local oka, sa = pcall(w, a, ua, 4, 1)
    local okb, sb = pcall(oracle, b, ub2, 4, 1)
    if oka ~= okb or fmt(sa) ~= fmt(sb) or a[1] ~= 11 or a[2] ~= 21 then
      ck(false, "post-store repeated error exits progress")
      break
    end
  end
  expect(xi.jit.stats().trace_built, js1.trace_built,
         "post-store exits no XI build")
  expect(xi.jit.stats().trace_aborts, js1.trace_aborts,
         "post-store exits no XI abort")
  expect(ju.stats().compiled, c0 + 1, "post-store exits no side trace")
  expect(ju.funcinfo(f).trace, trace, "post-store root trace attached")
end

-- ---------------------------------------------------------------------------
-- 7. Lifecycle: flush/off/on/global flush, dump/load/preload, debug hook,
-- deep/wide frames, GC and clean no-effect boundaries.
-- ---------------------------------------------------------------------------
do
  local SRC = [[return function(t,n,a)
    local i=1 local s=0
    while i<=n do
      t[i]=i*2
      s=s+t[i]
      if a>0 then s=s+1 else s=s-1 end
      i=i+1
    end
    return s
  end]]
  local function base() return {} end
  jitmod.off(base)
  local f = fresh(SRC)
  local orig_dump = string.dump(f)
  local blob = assert(xi.dump(f))
  expect(xi.dump(fresh(SRC)), blob, "lifecycle dump canonical deterministic")
  local g = fresh(SRC)
  expect(xi.preload(g, blob), true, "lifecycle preload accepted")
  expect(xi.dump(g), blob, "lifecycle preload canonical dump")
  local w = assert(xi.jit.compile(g))
  reset_hotcounts()
  local okw = true
  for _ = 1, 160 do
    if w(base(), 4, 1) ~= 24 then okw = false break end
  end
  ck(okw, "lifecycle preload warm exact")
  local extra = 0
  while ju.funcinfo(g).trace == 0 and extra < 3840 do
    if w(base(), 4, 1) ~= 24 then okw = false break end
    extra = extra + 1
  end
  ck(okw and ju.funcinfo(g).trace > 0, "lifecycle preload trace built")
  local trace = ju.funcinfo(g).trace
  local built = xi.jit.stats().trace_built
  jitmod.flush(g)
  expect(ju.funcinfo(g).trace, 0, "lifecycle flush detaches trace")
  local ft = base()
  expect(w(ft, 4, 1), 24, "lifecycle flush result exact")
  expect(ft[4], 8, "lifecycle flush table content exact")
  reset_hotcounts()
  local extra2 = 0
  while ju.funcinfo(g).trace == 0 and extra2 < 3840 do
    if w(base(), 4, 1) ~= 24 then okw = false break end
    extra2 = extra2 + 1
  end
  ck(okw and ju.funcinfo(g).trace > 0, "lifecycle flush rebuilds trace")
  ck(xi.jit.stats().trace_built > built, "lifecycle rebuild counted")

  jitmod.off(g)
  expect(ju.funcinfo(g).nojit, true, "lifecycle jit.off sets nojit")
  expect(ju.funcinfo(g).trace, 0, "lifecycle jit.off clears trace")
  local built2 = xi.jit.stats().trace_built
  local offok = true
  for _ = 1, 150 do
    if w(base(), 4, 1) ~= 24 then offok = false break end
  end
  ck(offok, "lifecycle no trace while off result exact")
  expect(ju.funcinfo(g).trace, 0, "lifecycle no trace while off")
  expect(xi.jit.stats().trace_built, built2, "lifecycle no build while off")
  jitmod.on(g)
  reset_hotcounts()
  local offextra = 0
  while ju.funcinfo(g).trace == 0 and offextra < 3840 do
    if w(base(), 4, 1) ~= 24 then offok = false break end
    offextra = offextra + 1
  end
  ck(offok and ju.funcinfo(g).trace > 0, "lifecycle jit.on rebuilds trace")

  -- Global flush clears traces; wrapper remains exact and rebuilds later.
  jitmod.flush()
  expect(ju.funcinfo(g).trace, 0, "lifecycle global flush detaches trace")
  local gf = base()
  expect(w(gf, 4, 1), 24, "lifecycle global flush result exact")
  expect(gf[4], 8, "lifecycle global flush table exact")
  reset_hotcounts()
  local gfok = true
  for _ = 1, 220 do
    if w(base(), 4, 1) ~= 24 then gfok = false break end
  end
  ck(gfok and ju.funcinfo(g).trace > 0, "lifecycle global flush rebuilds")

  -- string.dump -> loadstring -> xi.jit.compile builds an XI trace.
  local d = string.dump(g)
  local h = assert(loadstring(d))
  local hw = assert(xi.jit.compile(h))
  reset_hotcounts()
  local hok = true
  for _ = 1, 220 do
    if hw(base(), 4, 1) ~= 24 then hok = false break end
    if ju.funcinfo(h).trace > 0 then break end
  end
  ck(hok and ju.funcinfo(h).trace > 0, "lifecycle dumped function builds trace")
  local hd = base()
  expect(hw(hd, 4, 1), 24, "lifecycle dumped table content result")
  expect(hd[4], 8, "lifecycle dumped function table exact")
  expect(string.dump(h), d, "lifecycle dumped function dump stable")

  -- Debug line hooks resume after metatable guard exit in store path.
  local calls, ht = 0, {}
  local function mm(tt, k, v) calls = calls + 1 rawset(tt, k, v + 1) end
  jitmod.off(mm)
  setmetatable(ht, { __newindex = mm })
  local lines = 0
  local function hookfn() lines = lines + 1 end
  jitmod.off(hookfn)
  debug.sethook(hookfn, "l")
  local okhook, rh = pcall(w, ht, 4, 1)
  debug.sethook()
  ck(okhook and rh == 28, "lifecycle hook guard exit result exact")
  ck(calls == 4, "lifecycle hook __newindex exact")
  ck(lines > 0, "lifecycle line hook resumes after store guard exit")
  expect(string.dump(g), orig_dump, "lifecycle string.dump stable after patch/build")
  expect(xi.dump(g), blob, "lifecycle dump stable after patch/build")

  -- Deep stack wrapper call.
  local function deep(n)
    if n <= 0 then return w(base(), 2, 1) end
    return deep(n - 1) + 0
  end
  jitmod.off(deep)
  expect(deep(60), 8, "lifecycle deep stack store wrapper result")

  -- Wide-frame function with store remains accepted and builds a trace.
  local decl = { "return function(t,n,a)" }
  for i = 1, 160 do decl[#decl + 1] = "local v" .. i .. "=" .. i end
  decl[#decl + 1] = [[
    local i=1 local s=0
    while i<=n do
      t[i]=i*2
      s=s+t[i]
      if a>0 then s=s+1 else s=s-1 end
      i=i+1
    end
    return s+v160
  ]]
  decl[#decl + 1] = "end"
  local wf = fresh(table.concat(decl, "\n"))
  local ww, werr = xi.jit.compile(wf)
  ck(ww ~= nil, "lifecycle wide-frame store compile: " .. tostring(werr))
  if ww then
    reset_hotcounts()
    local wok = true
    for _ = 1, 220 do
      local wt = base()
      if ww(wt, 4, 1) ~= 184 or wt[4] ~= 8 then wok = false break end
    end
    ck(wok, "lifecycle wide-frame store result exact")
    ck(ju.funcinfo(wf).trace > 0, "lifecycle wide-frame store trace built")
  end

  -- Clean zero-trip boundary does not add traces/effects.
  local built3 = xi.jit.stats().trace_built
  local compiled3 = ju.stats().compiled
  for _ = 1, 200 do
    local zt = base()
    if w(zt, 0, 1) ~= 0 then ck(false, "lifecycle zero-trip result") break end
    local nkeys = 0
    for _ in pairs(zt) do nkeys = nkeys + 1 end
    if nkeys ~= 0 then ck(false, "lifecycle zero-trip no table effect") break end
  end
  expect(xi.jit.stats().trace_built, built3, "lifecycle zero-trip no build")
  expect(ju.stats().compiled, compiled3, "lifecycle zero-trip no side trace")
end

if failures == 0 then
  print("PASS xi_m6_trace_audit checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m6_trace_audit checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
