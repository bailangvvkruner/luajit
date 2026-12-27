-- Verifier-only independent trace authenticity / conversion-guard / snapshot /
-- effect-ordering audit for LuaJIT v3 XI-SSA M7 numeric-string coercion
-- slice. Run with JIT enabled (default); -joff acceptance is checked by the
-- differential harness and remote aux matrix. Verifier-authored from the M7
-- contract in coord/x64/m7_plan.md; not derived from W2 implementation
-- tests. Deterministic stdout.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
if not jitmod.status() then
  print("FAIL xi_m7_trace_audit requires JIT enabled")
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
local arglist = argv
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
local function strarr(n)
  local t = {}
  for i = 1, n do t[i] = tostring(i) end
  return t
end
local function preout()
  local t = {}
  for i = 1, 8 do t[i] = 0 end
  return t
end
local function out_has(t, n, step)
  for i = 1, n do if t[i] ~= i * step then return false end end
  for k in pairs(t) do
    if type(k) == "number" and k >= 1 and k <= n then
      -- checked in range above
    elseif t[k] ~= 0 then
      return false
    end
  end
  return true
end

jitmod.off(ck); jitmod.off(expect); jitmod.off(fresh)
jitmod.off(argv); jitmod.off(arglist); jitmod.off(pk); jitmod.off(fmt); jitmod.off(capture)
jitmod.off(bc_snap); jitmod.off(bc_op); jitmod.off(bc_same)
jitmod.off(m2_copy); jitmod.off(m2_eq); jitmod.off(reset_hotcounts)
jitmod.off(strarr); jitmod.off(preout); jitmod.off(out_has)

-- Snapshot metadata: list of {sn, ref, pos, nslots, entries}.
local function snapshot_info(trace, ti)
  local snaps = {}
  for sn = 0, ti.nexit - 1 do
    local s, pos = ju.tracesnap(trace, sn, true)
    if type(s) == "table" then
      snaps[#snaps + 1] = {
        sn = sn, ref = s[0], nslots = s[1], pos = pos, entries = s
      }
    end
  end
  return snaps
end
jitmod.off(snapshot_info)

local function allowed_ir_m7(allow_store)
  local allowed = {}
  for op = 0, 10 do allowed[op] = true end  -- compare/equality/ABC
  allowed[12] = true                         -- NOP
  allowed[17] = true                         -- LOOP
  allowed[19] = true                         -- PHI
  allowed[20] = true                         -- RENAME (official asm marker)
  for op = 22, 30 do allowed[22 + (op - 22)] = true end -- constants 22..30
  for op = 41, 47 do allowed[op] = true end  -- arithmetic incl NEG
  allowed[52] = true                         -- FPMATH
  allowed[56] = true; allowed[57] = true; allowed[58] = true -- AREF/HREF*
  allowed[66] = true; allowed[67] = true     -- ALOAD/HLOAD
  allowed[69] = true                         -- FLOAD
  allowed[71] = true                         -- SLOAD
  allowed[91] = true                         -- CONV
  allowed[94] = true                         -- STRTO official guard
  if allow_store then
    allowed[59] = true                       -- NEWREF
    allowed[62] = true                       -- FREF (nomm cache key)
    allowed[74] = true; allowed[75] = true   -- ASTORE/HSTORE
    allowed[77] = true                       -- FSTORE
    allowed[88] = true                       -- TBAR
  end
  return allowed
end
jitmod.off(allowed_ir_m7)

-- Independent trace audit for one M7 string-arithmetic fixture (read-only
-- fallback_coercion or store-then-string-arithmetic). Verifies official
-- guarded IRTG(IR_STRTO, IRT_NUM), consumer arithmetic after guard, exact
-- arithmetic/read source-PC snapshots, no snapshot at patched loop PC,
-- post-store snapshot PC strictly greater than last store PC, guard-before-
-- effect ordering, no alloc/call/upvalue/side effects beyond allowed raw
-- stores, and real machine code.
local function audit_m7_trace(f, trace, ti, orig_bc, loop_pc, label, opts)
  opts = opts or {}
  local need_store = opts.need_store == true
  local allowed = allowed_ir_m7(need_store)
  local nbad, nloop, nphi, ncmpguard = 0, 0, 0, 0
  local narith, nstrto, nload = 0, 0, 0
  local nsload_num, nsload_tab, nfload_meta, nmeta_eq = 0, 0, 0, 0
  local naref, naload, nhrefk, nhref, nhload = 0, 0, 0, 0, 0
  local nnewref, nastore, nhstore, ntbar, nfstore = 0, 0, 0, 0, 0
  local nalloc, ncall, nuref, nbuf = 0, 0, 0, 0
  local s_load_ok, f_load_meta_ok = true, true
  local a_load_ok, h_load_ok, abc_ok = true, true, true
  local meta_fload, meta_eq = {}, {}
  local load_indices, strto_indices = {}, {}
  local ir = {}
  for i = 1, ti.nins do
    local m, ot, op1, op2, prev = ju.traceir(trace, i)
    if type(m) ~= "number" then
      nbad = nbad + 1
    else
      local op = math.floor(ot / 256)
      local typ = ot % 256
      local base = bit.band(typ, 0x1f)
      local guard = bit.band(typ, 0x80) ~= 0
      ir[i] = { m = m, ot = ot, op = op, typ = typ, base = base,
                guard = guard, op1 = op1, op2 = op2, prev = prev }
      if not allowed[op] then
        nbad = nbad + 1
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
        load_indices[#load_indices + 1] = i
        if not guard or not (base == 4 or base == 14 or base == 19) then
          a_load_ok = false
        end
      end
      if op == 57 then nhrefk = nhrefk + 1 end
      if op == 58 then nhref = nhref + 1 end
      if op == 67 then
        nhload = nhload + 1
        load_indices[#load_indices + 1] = i
        if not guard or not (base == 4 or base == 14 or base == 19) then
          h_load_ok = false
        end
      end
      if op == 10 then
        if not guard then abc_ok = false end
      end
      if op >= 41 and op <= 47 then narith = narith + 1 end
      if op >= 0 and op <= 9 and guard then ncmpguard = ncmpguard + 1 end
      if op == 59 then nnewref = nnewref + 1 end
      if op == 74 then nastore = nastore + 1 end
      if op == 75 then nhstore = nhstore + 1 end
      if op == 77 then nfstore = nfstore + 1 end
      if op == 88 then ntbar = ntbar + 1 end
      if op >= 79 and op <= 84 then nalloc = nalloc + 1 end
      if op >= 95 and op <= 100 then ncall = ncall + 1 end
      if op == 60 or op == 61 or op == 68 then nuref = nuref + 1 end
      if op >= 85 and op <= 87 then nbuf = nbuf + 1 end
      if op == 94 then
        nstrto = nstrto + 1
        strto_indices[#strto_indices + 1] = i
        if not guard or base ~= 14 or op2 ~= 0 then
          a_load_ok = false
        end
      end
    end
  end
  local nload_ir = naload + nhload
  ck(nbad == 0, label .. " allowed M7 IR ops and valid traceir rows")
  expect(nloop, 1, label .. " exactly one IR_LOOP")
  ck(nphi >= 1, label .. " loop-carried PHIs present")
  ck(ncmpguard >= 1, label .. " loop/condition comparison guards present")
  ck(nsload_num >= 1, label .. " numeric SLOAD present")
  ck(nsload_tab >= 1, label .. " table SLOAD present")
  ck(s_load_ok, label .. " all SLOAD typecheck guards")
  ck(f_load_meta_ok, label .. " FLOAD TAB_META typed TAB")
  ck(nfload_meta >= 1, label .. " FLOAD TAB_META metatable guard present")
  ck(nmeta_eq >= 1, label .. " EQ null metatable guard present")
  ck(a_load_ok, label .. " ALOAD guards typed string/numeric and STRTO shape")
  ck(h_load_ok, label .. " HLOAD guards typed string/numeric")
  ck(abc_ok, label .. " all ABC bounds guards")
  ck(narith >= 1, label .. " arithmetic IR present")
  ck(nstrto >= 1, label .. " official IR_STRTO guard present")
  ck(nload_ir >= 1, label .. " raw table load IR present")
  expect(nalloc, 0, label .. " no allocation IR in trace")
  expect(ncall, 0, label .. " no call IR in trace")
  expect(nuref, 0, label .. " no upvalue/method IR in trace")
  expect(nbuf, 0, label .. " no string buffer/CAT/LEN IR in trace")
  if need_store then
    ck(nastore + nhstore >= 1, label .. " raw store IR present")
  else
    expect(nnewref + nastore + nhstore + ntbar + nfstore, 0,
           label .. " read-only trace has no store effect IR")
  end

  -- Locate exact source PCs from original bytecode: raw read, arithmetic VV
  -- consumer, and (for combined fixture) raw store before the read.
  local store_pcs, load_pcs, vv_arith_pcs = {}, {}, {}
  for pc = 0, #orig_bc - 1 do
    local op = bc_op(orig_bc[pc + 1])
    if pc > loop_pc then
      if (op == 60 or op == 61 or op == 62) and need_store then
        store_pcs[#store_pcs + 1] = pc
      end
      if op == 56 or op == 57 or op == 58 then
        load_pcs[#load_pcs + 1] = pc
      end
      if op >= 32 and op <= 36 then
        vv_arith_pcs[#vv_arith_pcs + 1] = pc
      end
    end
  end
  if need_store then
    expect(#store_pcs, 1, label .. " exactly one store source PC in body")
  else
    expect(#store_pcs, 0, label .. " read-only fixture has no store source PC")
  end
  expect(#load_pcs, 1, label .. " exactly one raw table-load source PC in body")
  expect(#vv_arith_pcs, 1, label .. " exactly one VV arithmetic source PC")
  local store_pc = store_pcs[1] or -1
  local load_pc = load_pcs[1] or -1
  local arith_pc = vv_arith_pcs[1] or -1
  ck(load_pc > loop_pc and arith_pc > loop_pc,
     label .. " loader/arithmetic source PCs after loop entry")
  ck(load_pc < arith_pc,
     label .. " table-load source PC precedes arithmetic source PC")
  if need_store then
    ck(store_pc > loop_pc and store_pc < load_pc and
       arith_pc > store_pc,
       label .. " store < table-load < arithmetic source PCs in same body")
  end
  -- Verify resolver for STRTO producer and arithmetic consumer chains.
  local function resolve_idx(idx, depth)
    depth = depth or 0
    if depth > 8 or not ir[idx] then return nil end
    if ir[idx].op == 20 then return resolve_idx(ir[idx].op1, depth + 1) end
    return idx
  end
  jitmod.off(resolve_idx)
  local strto_prod_ok, strto_cons_ok = true, true
  local cons_indices = {}
  for _, si in ipairs(strto_indices) do
    local pi = ir[si] and resolve_idx(ir[si].op1)
    if not (pi and ir[pi] and (ir[pi].op == 66 or ir[pi].op == 67) and
            ir[pi].guard and ir[pi].base == 4 and pi < si) then
      strto_prod_ok = false
    end
    local consumed, first_cons = false, nil
    for j = si + 1, ti.nins do
      local r = ir[j]
      if r and r.op >= 41 and r.op <= 45 and
         (r.op1 == si or r.op2 == si) then
        consumed = true
        if not first_cons then first_cons = j end
        cons_indices[j] = si
      end
    end
    if not consumed then
      strto_cons_ok = false
    elseif first_cons then
      -- No effect IR may be interleaved between conversion guard and
      -- dependent arithmetic consumer.
      for j = si + 1, first_cons - 1 do
        local r = ir[j]
        if r and (r.op == 59 or r.op == 62 or r.op == 74 or r.op == 75 or
                  r.op == 77 or r.op == 88) then
          strto_cons_ok = false
        end
      end
    end
  end
  ck(strto_prod_ok,
     label .. " every STRTO guard consumes guarded string table load")
  ck(strto_cons_ok,
     label .. " every STRTO guard precedes dependent arithmetic, no interleaved effect")

  -- Meta-null guard must precede every conversion guard/arithmetic.
  local meta_before_strto = nmeta_eq >= 1
  for _, si in ipairs(strto_indices) do
    local found = false
    for mi in pairs(meta_eq) do
      if mi < si then found = true break end
    end
    if not found then meta_before_strto = false end
  end
  ck(meta_before_strto, label .. " meta-null guard precedes conversion guards")

  -- Snapshot metadata checks.
  local snaps = snapshot_info(trace, ti)
  local snap_ref_bad, snap_pos_bad, snap_loop_bad = 0, 0, 0
  local entry_seen, snap_at_load, snap_at_arith = false, false, false
  for _, sn in ipairs(snaps) do
    if not (type(sn.ref) == "number" and sn.ref >= 0) then
      snap_ref_bad = snap_ref_bad + 1
    end
    if not (type(sn.pos) == "number" and sn.pos >= 0 and
            sn.pos < #orig_bc) then
      snap_pos_bad = snap_pos_bad + 1
    end
    if sn.pos == loop_pc then snap_loop_bad = snap_loop_bad + 1 end
    if sn.pos == loop_pc + 1 then entry_seen = true end
    if sn.pos == load_pc then snap_at_load = true end
    if sn.pos == arith_pc then snap_at_arith = true end
  end
  expect(snap_ref_bad, 0, label .. " all snapshot refs numeric non-negative")
  expect(snap_pos_bad, 0, label .. " all snapshot PCs real bytecode PCs")
  expect(snap_loop_bad, 0, label .. " no snapshot at patched JLOOP/loop PC")
  ck(entry_seen, label .. " loop-stop/entry snapshot present")
  ck(snap_at_load, label .. " exact raw table-load source-PC snapshot present")
  ck(snap_at_arith, label .. " exact arithmetic source-PC snapshot present")

  -- Every conversion guard must have a latest preceding snapshot at exact
  -- arithmetic source PC (snapshot emitted before guard, not merged away).
  local snap_sorted = {}
  for _, sn in ipairs(snaps) do snap_sorted[#snap_sorted + 1] = sn end
  table.sort(snap_sorted, function(a, b)
    if a.ref ~= b.ref then return a.ref < b.ref end
    return a.sn < b.sn
  end)
  jitmod.off(function(a, b) if a.ref ~= b.ref then return a.ref < b.ref end
    return a.sn < b.sn end)
  local strto_snap_ok = true
  for _, si in ipairs(strto_indices) do
    local latest = nil
    for _, sn in ipairs(snap_sorted) do
      if sn.ref <= si then latest = sn end
    end
    if not (latest and latest.pos == arith_pc) then
      strto_snap_ok = false
    end
  end
  ck(strto_snap_ok,
     label .. " STRTO guards exit via exact arithmetic-PC snapshot")

  local audit = {
    snaps = snaps, arith_pc = arith_pc, load_pc = load_pc,
    store_pc = store_pc, strto = strto_indices, ir = ir,
    meta_eq = meta_eq, meta_fload = meta_fload
  }

  if need_store then
    -- Effect-chain ordering and post-store snapshot PCs strictly greater
    -- than last completed store source PC.
    local function is_effect_op(op)
      return op == 59 or op == 62 or op == 74 or op == 75 or
             op == 77 or op == 88
    end
    jitmod.off(is_effect_op)
    local loop_markers = {}
    for i = 1, ti.nins do if ir[i].op == 17 then loop_markers[#loop_markers + 1] = i end end
    local loop_idx = loop_markers[1] or (ti.nins + 1)
    local region_ranges = {}
    if loop_idx > 1 then region_ranges[#region_ranges + 1] = { 1, loop_idx - 1 } end
    if loop_idx <= ti.nins then region_ranges[#region_ranges + 1] = { loop_idx, ti.nins } end
    local guard_inside_chain = false
    local region_effects = {}
    local first_chain_start = nil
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
    ck(first_chain_start ~= nil, label .. " store effect chain present")
    ck(not guard_inside_chain, label .. " no guard IR inside store effect chain")
    local meta_before_store = false
    for mi in pairs(meta_eq) do
      if first_chain_start and mi < first_chain_start then
        meta_before_store = true
      end
    end
    ck(meta_before_store, label .. " meta-null guard precedes first store chain")
    local function region_for_snapshot(sn)
      if #region_ranges <= 1 then return 1 end
      if sn.ref <= loop_idx then return 1 else return 2 end
    end
    jitmod.off(region_for_snapshot)
    local post_store_bad, arith_after_store = 0, 0
    local store_pre_snap = false
    for _, sn in ipairs(snaps) do
      local ri = region_for_snapshot(sn)
      local effs = region_effects[ri] or {}
      local store_end = nil
      local first_start = nil
      for _, e in ipairs(effs) do
        if not first_start then first_start = e.start end
        if e.store then store_end = e.last end
      end
      if store_end and sn.ref > store_end and sn.pos ~= loop_pc + 1 then
        if sn.pos <= store_pc then post_store_bad = post_store_bad + 1 end
      end
      if sn.pos == store_pc and first_start and sn.ref <= first_start then
        store_pre_snap = true
      end
      if sn.pos == arith_pc and store_end and sn.ref > store_end then
        arith_after_store = arith_after_store + 1
      end
    end
    expect(post_store_bad, 0,
           label .. " post-store snapshots advance PC strictly past store PC")
    ck(store_pre_snap, label .. " pre-effect snapshot at store source PC")
    ck(arith_after_store >= 1,
       label .. " arithmetic snapshot occurs after completed store chain")
    -- In every region that has a conversion guard, the store chain must be
    -- completed before the guard; no effect may be moved after the guard.
    local store_before_strto = true
    for ri, rng in ipairs(region_ranges) do
      local lo, hi = rng[1], rng[2]
      local effs = region_effects[ri] or {}
      local store_end = nil
      for _, e in ipairs(effs) do if e.store then store_end = e.last end end
      local first_si = nil
      for _, si in ipairs(strto_indices) do
        if si >= lo and si <= hi and (not first_si or si < first_si) then
          first_si = si
        end
      end
      if first_si then
        if not (store_end and store_end < first_si) then
          store_before_strto = false
        end
      end
    end
    ck(store_before_strto,
       label .. " completed store chain precedes conversion guard in region")
    -- Post-effect guards must not exit via a snapshot at/before completed
    -- store PC (loop-stop entry PC is allowed).
    local stale_post_guard = 0
    for ri, rng in ipairs(region_ranges) do
      local lo, hi = rng[1], rng[2]
      local effs = region_effects[ri] or {}
      local store_end = nil
      for _, e in ipairs(effs) do if e.store then store_end = e.last end end
      if store_end then
        for i = lo, hi do
          if ir[i].guard and i > store_end then
            local latest = nil
            for _, sn in ipairs(snap_sorted) do
              if sn.ref <= i and region_for_snapshot(sn) == ri then
                latest = sn
              end
            end
            if latest and latest.pos <= store_pc and
               latest.pos ~= loop_pc + 1 then
              stale_post_guard = stale_post_guard + 1
            end
          end
        end
      end
    end
    expect(stale_post_guard, 0,
           label .. " post-store guards avoid pre/at-store snapshot PCs")
  end

  local mc, addr, mcloop = ju.tracemc(trace)
  ck(type(mc) == "string" and #mc > 0, label .. " non-empty machine code")
  ck(type(addr) == "number" and addr ~= 0, label .. " non-zero mcode address")
  ck(type(mcloop) == "number" and mcloop > 0, label .. " non-zero loop mcode offset")
  return audit
end
jitmod.off(audit_m7_trace)

local function patch_and_trace_check(f, orig_bc, label)
  local trace = ju.funcinfo(f).trace
  ck(trace > 0, label .. " root trace attached")
  local ti = ju.traceinfo(trace)
  ck(type(ti) == "table", label .. " traceinfo available")
  if type(ti) ~= "table" then return trace, nil, -1 end
  expect(ti.linktype, "loop", label .. " root linktype loop")
  expect(ti.link, trace, label .. " root trace self-linked")
  local cur_bc = bc_snap(f)
  local changed = {}
  for pc = 1, #orig_bc do
    if cur_bc[pc] ~= orig_bc[pc] then changed[#changed + 1] = pc - 1 end
  end
  expect(#changed, 1, label .. " exactly one bytecode patch")
  local loop_pc = changed[1] or -1
  ck(loop_pc >= 0, label .. " loop patch PC located")
  if loop_pc >= 0 then
    expect(bc_op(orig_bc[loop_pc + 1]), 85, label .. " patch old BC_LOOP")
    expect(bc_op(cur_bc[loop_pc + 1]), 87, label .. " patch new BC_JLOOP")
  end
  return trace, ti, loop_pc
end
jitmod.off(patch_and_trace_check)

-- ---------------------------------------------------------------------------
-- 1. M7 gate shape: fallback_coercion exact root loop trace, official STRTO
-- guard, exact arithmetic source-PC snapshot, no abort/side trace, checksums.
-- ---------------------------------------------------------------------------
do
  local bench = assert(loadfile("v3/bench/fallback_coercion.lua"))()
  jitmod.off(bench.make_args); jitmod.off(bench.expected)
  local f = bench.fn
  local orig_bc = bc_snap(f)
  local orig_dump = string.dump(f)
  local blob0 = assert(xi.dump(f))
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local m2_0 = m2_copy()
  local w = assert(xi.jit.compile(f))
  local js0 = xi.jit.stats()
  expect(js0.compile_attempts, 1, "fallback compile attempts=1")
  expect(js0.compile_rejections, 0, "fallback compile rejections=0")
  expect(js0.trace_built, 0, "fallback compile builds no trace")
  expect(js0.trace_aborts, 0, "fallback compile no abort")
  local m2ok0, m2why0 = m2_eq(m2_copy(), m2_0)
  ck(m2ok0, "fallback compile M2 stats untouched" ..
             (m2why0 and (" (" .. m2why0 .. ")") or ""))
  expect(string.dump(f), orig_dump, "fallback dump stable after compile")
  expect(xi.dump(f), blob0, "fallback XI dump stable after compile")
  local c0 = ju.stats().compiled
  reset_hotcounts()
  local function trig_one()
    local a = bench.make_args(5)
    local r = w(a[1], a[2])
    if r ~= bench.expected(5) then return false end
    return true
  end
  jitmod.off(trig_one)
  local warm_ok = true
  local trig = 0
  while trig < 3840 and ju.funcinfo(f).trace == 0 do
    if not trig_one() then warm_ok = false break end
    trig = trig + 1
  end
  ck(warm_ok, "fallback warm trigger result exact")
  local js1 = xi.jit.stats()
  expect(js1.trace_built, js0.trace_built + 1,
         "fallback exactly one XI trace built")
  expect(js1.trace_aborts, js0.trace_aborts, "fallback zero XI trace aborts")
  expect(js1.compile_attempts, js0.compile_attempts,
         "fallback compile attempts stable after warm")
  expect(js1.compile_rejections, js0.compile_rejections,
         "fallback rejections stable after warm")
  ck(ju.stats().compiled == c0 + 1,
     "fallback exactly one compiled root trace")
  local m2ok1, m2why1 = m2_eq(m2_copy(), m2_0)
  ck(m2ok1, "fallback M2 stats untouched after trace" ..
             (m2why1 and (" (" .. m2why1 .. ")") or ""))
  local jst = ju.stats()
  expect(jst.aborted, 0, "fallback default-JIT aborted=0")
  expect(jst.blacklisted, 0, "fallback default-JIT blacklisted=0")
  expect(jst.penalties, 0, "fallback default-JIT penalties=0")
  expect(string.dump(f), orig_dump, "fallback dump stable after trace build")
  local trace, ti, loop_pc = patch_and_trace_check(f, orig_bc, "fallback")
  if type(ti) == "table" then
    local audit = audit_m7_trace(f, trace, ti, orig_bc, loop_pc,
      "fallback", { need_store = false })
    print("FALLBACK_AUDIT\tarith_pc=" .. tostring(audit.arith_pc) ..
          "\tload_pc=" .. tostring(audit.load_pc) ..
          "\tstrto=" .. tostring(#audit.strto))
  end
  local exp = { [0] = 0, [1] = 1, [100] = 5050,
                [1000] = 500500, [500000] = 249125 }
  for _, n in ipairs({0, 1, 100, 1000, 500000}) do
    local a = bench.make_args(n)
    expect(w(a[1], a[2]), exp[n], "fallback exact checksum n=" .. n)
    expect(bench.expected(n), exp[n], "fallback expected formula n=" .. n)
  end
  local js2 = xi.jit.stats()
  expect(js2.trace_built, js1.trace_built,
         "fallback big calls no new build")
  expect(js2.trace_aborts, js1.trace_aborts,
         "fallback big calls no new abort")
  expect(js2.compile_attempts, js1.compile_attempts,
         "fallback big calls attempts stable")
  expect(js2.compile_rejections, js1.compile_rejections,
         "fallback big calls rejections stable")
  ck(ju.stats().compiled == c0 + 1,
     "fallback big calls no side traces")
  expect(ju.funcinfo(f).trace, trace, "fallback root trace stays attached")
  local m2ok2, m2why2 = m2_eq(m2_copy(), m2_0)
  ck(m2ok2, "fallback big calls M2 stats untouched" ..
             (m2why2 and (" (" .. m2why2 .. ")") or ""))
  expect(string.dump(f), orig_dump, "fallback dump stable after big calls")
  expect(xi.dump(f), blob0, "fallback XI dump stable after big calls")
end

-- ---------------------------------------------------------------------------
-- 2. Store-then-string-load arithmetic: guard exits after completed store
-- resume exact arithmetic PC, table effects persist exactly once, post-store
-- snapshot PC strictly greater than store PC, no replay/side traces.
-- ---------------------------------------------------------------------------
local STORE_STR_SRC = [[return function(out, vals, n)
  local i = 1
  local acc = 0
  while i <= n do
    out[i] = i * 7
    acc = acc + vals[i]
    i = i + 1
  end
  return acc
end]]

do
  local f = fresh(STORE_STR_SRC)
  local oracle = fresh(STORE_STR_SRC); jitmod.off(oracle)
  local orig_bc = bc_snap(f)
  local orig_dump = string.dump(f)
  local blob0 = assert(xi.dump(f))
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local m2_0 = m2_copy()
  local w = assert(xi.jit.compile(f))
  local js0 = xi.jit.stats()
  expect(js0.compile_attempts, 1, "store-string compile attempts=1")
  expect(js0.compile_rejections, 0, "store-string compile rejections=0")
  expect(js0.trace_built, 0, "store-string compile no trace")
  expect(js0.trace_aborts, 0, "store-string compile no abort")
  local m2ok0, m2why0 = m2_eq(m2_copy(), m2_0)
  ck(m2ok0, "store-string compile M2 stats untouched" ..
             (m2why0 and (" (" .. m2why0 .. ")") or ""))
  expect(string.dump(f), orig_dump, "store-string dump stable after compile")
  expect(xi.dump(f), blob0, "store-string XI dump stable after compile")
  local c0 = ju.stats().compiled
  reset_hotcounts()
  local function mk_good(n)
    return preout(), strarr(math.max(n, 4)), n
  end
  local function mk_bad(idx, n)
    local v = strarr(math.max(n, idx))
    v[idx] = "bad"
    return preout(), v, n
  end
  jitmod.off(mk_good); jitmod.off(mk_bad)
  local function trig_one()
    local out, vals, n = mk_good(4)
    local r = w(out, vals, n)
    if r ~= 10 or not out_has(out, 4, 7) then return false end
    return true
  end
  jitmod.off(trig_one)
  local warm_ok = true
  local trig = 0
  while trig < 3840 and ju.funcinfo(f).trace == 0 do
    if not trig_one() then warm_ok = false break end
    trig = trig + 1
  end
  ck(warm_ok, "store-string warm trigger result/table exact")
  local js1 = xi.jit.stats()
  expect(js1.trace_built, js0.trace_built + 1,
         "store-string exactly one XI trace built")
  expect(js1.trace_aborts, js0.trace_aborts,
         "store-string zero XI trace aborts")
  expect(js1.compile_attempts, js0.compile_attempts,
         "store-string compile attempts stable after warm")
  expect(js1.compile_rejections, js0.compile_rejections,
         "store-string rejections stable after warm")
  ck(ju.stats().compiled == c0 + 1,
     "store-string exactly one compiled root trace")
  local m2ok1, m2why1 = m2_eq(m2_copy(), m2_0)
  ck(m2ok1, "store-string M2 stats untouched after trace" ..
             (m2why1 and (" (" .. m2why1 .. ")") or ""))
  expect(string.dump(f), orig_dump, "store-string dump stable after trace build")
  local trace, ti, loop_pc = patch_and_trace_check(f, orig_bc,
                                                    "store-string")
  if type(ti) == "table" then
    local audit = audit_m7_trace(f, trace, ti, orig_bc, loop_pc,
      "store-string", { need_store = true })
    print("STORE_STRING_AUDIT\tarith_pc=" .. tostring(audit.arith_pc) ..
          "\tload_pc=" .. tostring(audit.load_pc) ..
          "\tstore_pc=" .. tostring(audit.store_pc) ..
          "\tstrto=" .. tostring(#audit.strto))
  end
  -- Valid checksums and exact table contents over trace.
  local function sum_n(n) return n * (n + 1) / 2 end
  jitmod.off(sum_n)
  for _, n in ipairs({ 0, 1, 4, 100 }) do
    local out, vals = mk_good(n)
    local got = w(out, vals, n)
    expect(got, sum_n(n), "store-string checksum n=" .. n)
    local want_out = preout()
    for i = 1, n do want_out[i] = i * 7 end
    local okout = true
    for i = 1, 8 do if out[i] ~= want_out[i] then okout = false end end
    ck(okout, "store-string table contents n=" .. n)
  end
  -- Guard exit after completed store: bad string at iteration 3 leaves
  -- indices 1..3 stored once, index 4 untouched, exact error, no replay.
  local function bad_case(fn, idx, n)
    local out, vals = mk_bad(idx, n)
    local ok, res = pcall(fn, out, vals, n)
    return ok, res, out
  end
  jitmod.off(bad_case)
  local rep_ok = true
  for _ = 1, 80 do
    local okw, rw, outw = bad_case(w, 3, 4)
    local oko, ro, outo = bad_case(oracle, 3, 4)
    if okw ~= oko or fmt(rw) ~= fmt(ro) or not out_has(outw, 3, 7) or
       outw[4] ~= 0 or outw[1] ~= 7 or outw[2] ~= 14 or
       outw[3] ~= 21 then
      rep_ok = false
      break
    end
    for i = 1, 8 do
      if (outw[i] or 0) ~= (outo[i] or 0) then rep_ok = false break end
    end
    if not rep_ok then break end
  end
  ck(rep_ok, "store-string repeated guard exit exact error/table once/no replay")
  local js2 = xi.jit.stats()
  expect(js2.trace_built, js1.trace_built,
         "store-string guard exits no new XI build")
  expect(js2.trace_aborts, js1.trace_aborts,
         "store-string guard exits no new XI abort")
  expect(js2.compile_attempts, js1.compile_attempts,
         "store-string guard exits attempts stable")
  ck(ju.stats().compiled == c0 + 1,
     "store-string guard exits no side traces")
  expect(ju.funcinfo(f).trace, trace,
         "store-string root trace stays attached after exits")
  local m2ok2, m2why2 = m2_eq(m2_copy(), m2_0)
  ck(m2ok2, "store-string exits M2 stats untouched" ..
             (m2why2 and (" (" .. m2why2 .. ")") or ""))

  -- String metatable __add guard exit after completed store: official
  -- metamethod dispatch exactly once, table effects once, numeric strings
  -- continue to trace exact result.
  local oldstrmt = debug.getmetatable("")
  local nmt = {}
  for k, v in pairs(oldstrmt or {}) do nmt[k] = v end
  local calls = 0
  local function str_add(a, b) calls = calls + 1; return 100 end
  jitmod.off(str_add)
  nmt.__add = str_add
  debug.setmetatable("", nmt)
  calls = 0
  local okmw, rmw, outmw = bad_case(w, 3, 4)
  local wcalls = calls
  calls = 0
  local okmo, rmo, outmo = bad_case(oracle, 3, 4)
  local ocalls = calls
  debug.setmetatable("", oldstrmt)
  ck(okmw == okmo and fmt(rmw) == fmt(rmo),
     "store-string string __add guard exit result exact")
  expect(wcalls, 1, "store-string string __add wrapper dispatch once")
  expect(ocalls, 1, "store-string string __add oracle dispatch once")
  expect(rmw, 107, "store-string string __add result 107")
  expect(outmw[1], 7, "store-string string __add out[1] once")
  expect(outmw[2], 14, "store-string string __add out[2] once")
  expect(outmw[3], 21, "store-string string __add out[3] once")
  expect(outmw[4], 28, "store-string string __add out[4] once")
  local js3 = xi.jit.stats()
  expect(js3.trace_built, js1.trace_built,
         "store-string string __add no new build")
  expect(js3.trace_aborts, js1.trace_aborts,
         "store-string string __add no new abort")
  ck(ju.stats().compiled == c0 + 1,
     "store-string string __add no side traces")
  expect(string.dump(f), orig_dump,
         "store-string dump stable after exits")
  expect(xi.dump(f), blob0,
         "store-string XI dump stable after exits")
end

-- ---------------------------------------------------------------------------
-- 3. Lifecycle: flush, jit.off/on, debug line hook guard exit, trace rebuild,
-- global flush; exact results/no stale trace or stats drift.
-- ---------------------------------------------------------------------------
local FALLBACK_SRC = [[return function(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + t[i]
    i = i + 1
  end
  return acc % 1000000007
end]]

do
  local g = fresh(FALLBACK_SRC)
  local orig_dump = string.dump(g)
  local blob = assert(xi.dump(g))
  xi.statsreset(); xi.jit.statsreset(); ju.statsreset()
  local m2_0 = m2_copy()
  local w = assert(xi.jit.compile(g))
  local js0 = xi.jit.stats()
  local c0 = ju.stats().compiled
  reset_hotcounts()
  local function arg5()
    return arglist(strarr(5), 5)
  end
  jitmod.off(arg5)
  local function trig()
    local a = arg5()
    local r = w(unpack(a, 1, a.n))
    return r == 15
  end
  jitmod.off(trig)
  local ok = true
  local ntrig = 0
  while ntrig < 3840 and ju.funcinfo(g).trace == 0 do
    if not trig() then ok = false break end
    ntrig = ntrig + 1
  end
  ck(ok, "lifecycle warm exact")
  ck(ju.funcinfo(g).trace > 0, "lifecycle trace built")
  local js1 = xi.jit.stats()
  expect(js1.trace_built, js0.trace_built + 1, "lifecycle build increments")
  expect(js1.trace_aborts, js0.trace_aborts, "lifecycle zero aborts")
  ck(ju.stats().compiled == c0 + 1, "lifecycle compiled delta one")
  local a1000 = arglist(strarr(1000), 1000)
  expect(w(unpack(a1000, 1, a1000.n)), 500500,
         "lifecycle trace checksum n=1000")
  jitmod.flush(g)
  expect(ju.funcinfo(g).trace, 0, "lifecycle flush clears trace")
  local a100 = arglist(strarr(100), 100)
  expect(w(unpack(a100, 1, a100.n)), 5050,
         "lifecycle post-flush result exact")
  jitmod.off(g)
  local a10 = arglist(strarr(10), 10)
  expect(w(unpack(a10, 1, a10.n)), 55, "lifecycle jit.off result exact")
  jitmod.on(g)
  jitmod.flush(g)
  reset_hotcounts()
  local js2 = xi.jit.stats()
  local c2 = ju.stats().compiled
  local ok2 = true
  local t2 = 0
  while t2 < 3840 and ju.funcinfo(g).trace == 0 do
    if not trig() then ok2 = false break end
    t2 = t2 + 1
  end
  ck(ok2, "lifecycle rebuild warm exact")
  ck(ju.funcinfo(g).trace > 0, "lifecycle rebuild trace attached")
  local js3 = xi.jit.stats()
  expect(js3.trace_built, js2.trace_built + 1,
         "lifecycle rebuild build increments")
  expect(js3.trace_aborts, js2.trace_aborts,
         "lifecycle rebuild zero aborts")
  ck(ju.stats().compiled == c2 + 1, "lifecycle rebuild compiled delta one")
  local trace = ju.funcinfo(g).trace
  local ti = ju.traceinfo(trace)
  ck(type(ti) == "table" and ti.linktype == "loop" and ti.link == trace,
     "lifecycle rebuilt trace loop-linked")
  expect(string.dump(g), orig_dump, "lifecycle dump stable")
  expect(xi.dump(g), blob, "lifecycle XI dump stable")

  -- Debug line hook: conversion guard exit after tree built errors exactly
  -- and fires line hook; stats/trace unchanged.
  local oracle = fresh(FALLBACK_SRC); jitmod.off(oracle)
  local hb = xi.jit.stats()
  local hc = ju.stats().compiled
  local lines = 0
  local function hookfn() lines = lines + 1 end
  jitmod.off(hookfn)
  local ht = { [1] = "1", [2] = "2", [3] = "bad" }
  debug.sethook(hookfn, "l")
  local okh, rh = pcall(w, ht, 3)
  debug.sethook()
  local ht2 = { [1] = "1", [2] = "2", [3] = "bad" }
  local oko, ro = pcall(oracle, ht2, 3)
  ck(okh == oko and fmt(rh) == fmt(ro),
     "lifecycle hook guard exit error exact")
  ck(lines > 0, "lifecycle line hook fires on guard exit")
  local ha = xi.jit.stats()
  expect(ha.trace_built, hb.trace_built,
         "lifecycle hook exit no new build")
  expect(ha.trace_aborts, hb.trace_aborts,
         "lifecycle hook exit no new abort")
  ck(ju.stats().compiled == hc,
     "lifecycle hook exit no side trace")
  expect(ju.funcinfo(g).trace, trace,
         "lifecycle root trace attached after hook exit")
  local m2ok, m2why = m2_eq(m2_copy(), m2_0)
  ck(m2ok, "lifecycle M2 stats untouched" ..
             (m2why and (" (" .. m2why .. ")") or ""))
  jitmod.flush()
  local a1 = arglist(strarr(1), 1)
  expect(w(unpack(a1, 1, a1.n)), 1, "lifecycle global flush result exact")
end

if failures == 0 then
  print("PASS xi_m7_trace_audit checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_m7_trace_audit checks=" .. checks ..
        " failures=" .. failures)
  os.exit(1)
end
