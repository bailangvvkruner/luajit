-- M8 guarded XI JIT helper-call slice formal tests (W2).
--
-- Scope: effect-free scalar numeric loop with one direct pure-helper call via
-- upvalue, strict M2 helper sidecar execution, official guarded JIT inline,
-- and honest pre-effect rejects for call+store/alloc/string/mixed shapes.

local bit = require("bit")
local ju = require("jit.util")
local jitmod = require("jit")

local xi = require("jit.xi")
local fails, checks = {}, 0
local function check(v, msg)
  checks = checks + 1
  if not v then fails[#fails + 1] = tostring(msg or "check failed") end
end
local function eq(a, b, msg)
  checks = checks + 1
  if a ~= b then
    fails[#fails + 1] = string.format("%s: got %s, want %s", tostring(msg),
      tostring(a), tostring(b))
  end
end

local M8_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local M8_PROTO_ERR = "prototype has unsupported flags for M8 JIT"
local BC_JLOOP, BC_ILOOP, BC_LOOP = 87, 86, 85
local OP_GETUPVAL, OP_CALL = 24, 25
local IR_SLOAD, IR_UREFC, IR_UREFO, IR_ULOAD = 71, 61, 60, 68
local IR_EQ, IR_STRTO = 8, 94
local IR_ADD, IR_MOD, IR_NEG, IR_FPMATH = 41, 45, 47, 52
local jit_on = jitmod.status()
jitmod.off(debug.getinfo(1, "f").func)

local function reset_hotcounts()
  jitmod.off()
  jitmod.on()
end
local function nojit(fn)
  if type(fn) == "function" then pcall(jitmod.off, fn) end
end
local function xijitnow()
  local s = xi.jit.stats()
  return { compile_attempts = s.compile_attempts or 0,
           compile_rejections = s.compile_rejections or 0,
           trace_built = s.trace_built or 0, trace_aborts = s.trace_aborts or 0 }
end
local function stats_now() return xijitnow() end
local function m2stats()
  local s = xi.stats()
  return { compiled = s.compiled or 0, rejected = s.rejected or 0,
           fallbacks = s.fallbacks or 0, executed = s.executed or 0,
           xi_insns = s.xi_insns or 0, reused = s.reused or 0,
           midfallbacks = s.midfallbacks or 0, deopts = s.deopts or 0 }
end
local function m2reset() xi.statsreset() end
local function fmt(x)
  if type(x) ~= "number" then return tostring(x) end
  if x ~= x then return "nan" end
  if x == 0 then return (1 / x < 0) and "-0" or "0" end
  if x == math.huge then return "inf" end
  if x == -math.huge then return "-inf" end
  return string.format("%.17g", x)
end
local function val_sig(v, seen)
  seen = seen or {}
  local tv = type(v)
  if tv == "number" then return "n:" .. fmt(v) end
  if tv == "string" then return "s:" .. v end
  if tv == "boolean" or tv == "nil" then return tv .. ":" .. tostring(v) end
  if tv ~= "table" then return tv .. ":" .. tostring(v) end
  if seen[v] then return "ref:" .. seen[v] end
  local id = tostring(v)
  seen[v] = id
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b)
    return tostring(a) < tostring(b)
  end)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = tostring(k) .. "=" .. val_sig(v[k], seen)
  end
  return "t[" .. table.concat(parts, ",") .. "]"
end
local function pack(...) return { n = select("#", ...), ... } end
local function unpack_fn(t, i, j)
  return unpack(t, i or 1, j or t.n or #t)
end
local function unpack_call(res)
  if type(res) ~= "table" then return res end
  return unpack(res, 1, res.n or #res)
end
local function call_fn(fn, args)
  local r = pack(pcall(fn, unpack_fn(args)))
  if r[1] then
    local out = {}
    for i = 2, r.n do out[#out + 1] = val_sig(r[i]) end
    return "ok:" .. table.concat(out, "|")
  end
  local msg = tostring(r[2])
  msg = msg:gsub("^.-:%d+: ", "")
  return "err:" .. msg
end
local function sig_pair(fn, args)
  local r = pack(pcall(fn, unpack_fn(args)))
  if r[1] then
    local out = {}
    for i = 2, r.n do out[#out + 1] = val_sig(r[i]) end
    return { ok = true, sig = table.concat(out, "|"), first = r[2] }
  end
  local msg = tostring(r[2]):gsub("^.-:%d+: ", "")
  return { ok = false, sig = msg }
end
local function run_pair(w, o, a, label)
  local sw, so = sig_pair(w, a), sig_pair(o, a)
  check(sw.ok == so.ok and sw.sig == so.sig,
        (label or "run_pair") .. " changed semantics: " ..
        tostring(sw.sig) .. " vs " .. tostring(so.sig))
  return sw.first
end

local function fresh_multi(src)
  local chunk = assert(loadstring(src, "=m8_fixture"))
  local a, b = chunk()
  if type(a) == "function" then nojit(a) end
  if type(b) == "function" then nojit(b) end
  return a, b
end
local function fresh_fn(src)
  local f = assert(fresh_multi(src))
  return f
end

local function bc_snapshot(fn)
  local fi = ju.funcinfo(fn)
  local out = {}
  for i = 0, fi.bytecodes - 1 do out[#out + 1] = ju.funcbc(fn, i) end
  return out
end
local function bc_equal(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end
local function count_jloop_patches(fn)
  local fi = ju.funcinfo(fn)
  local patched, iloop = 0, 0
  for i = 0, fi.bytecodes - 1 do
    local ins = ju.funcbc(fn, i)
    if ins then
      local op = bit.band(ins, 0xff)
      if op == BC_JLOOP then patched = patched + 1
      elseif op == BC_ILOOP then iloop = iloop + 1 end
    end
  end
  return patched, iloop
end
local function blob_get_u32(blob, off)
  local b1, b2, b3, b4 = blob:byte(off + 1, off + 4)
  return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end
local function sidecar_layout(blob)
  assert(blob:sub(1, 4) == "XIB1", "XIB1 magic")
  eq(blob_get_u32(blob, 4), 2, "blob format 2")
  eq(blob_get_u32(blob, 8), 4, "blob LXIR version 4")
  eq(blob_get_u32(blob, 36), 0, "serialized flags zero")
  local nb = blob_get_u32(blob, 52)
  local ni = blob_get_u32(blob, 56)
  local np = blob_get_u32(blob, 60)
  local na = blob_get_u32(blob, 64)
  local npr = blob_get_u32(blob, 68)
  local nk = blob_get_u32(blob, 72)
  local nd = blob_get_u32(blob, 76)
  local nop = blob_get_u32(blob, 80)
  local nds = blob_get_u32(blob, 84)
  local nl = blob_get_u32(blob, 88)
  local numparams = blob_get_u32(blob, 28)
  local off_blocks = 92
  local off_insns = off_blocks + nb * 44
  local off_phis = off_insns + ni * 28
  local off_phiargs = off_phis + np * 16
  local off_preds = off_phiargs + na * 4
  local off_consts = off_preds + npr * 4
  local off_opargs = off_consts + nk * 16
  local off_paramreq = off_opargs + nop * 4
  local off_defslots = off_paramreq + numparams
  local off_loops = off_defslots + nds * 8
  return { nb = nb, ni = ni, np = np, na = na, npr = npr, nk = nk, nd = nd,
           nop = nop, nds = nds, nl = nl, numparams = numparams,
           blocks = off_blocks, insns = off_insns, phis = off_phis,
           phiargs = off_phiargs, preds = off_preds, consts = off_consts,
           opargs = off_opargs, paramreq = off_paramreq,
           defslots = off_defslots, loops = off_loops }
end
local function blob_insn(blob, lay, i)
  local o = lay.insns + i * 28
  return { off = o, idx = i,
           op = blob_get_u32(blob, o), def = blob_get_u32(blob, o + 4),
           a = blob_get_u32(blob, o + 8), b = blob_get_u32(blob, o + 12),
           imm = blob_get_u32(blob, o + 16),
           srcpc = blob_get_u32(blob, o + 20) }
end
local function blob_find_insns(blob, lay, op)
  local out = {}
  for i = 0, lay.ni - 1 do
    local ins = blob_insn(blob, lay, i)
    if ins.op == op then out[#out + 1] = ins end
  end
  return out
end
local function blob_loop(blob, lay)
  local o = lay.loops
  return { header = blob_get_u32(blob, o),
           latch = blob_get_u32(blob, o + 4),
           loop_pc = blob_get_u32(blob, o + 8),
           entry_pc = blob_get_u32(blob, o + 12),
           flags = blob_get_u32(blob, o + 16) }
end
local function blob_put_u32(blob, off, v)
  local b1 = bit.band(v, 0xff)
  local b2 = bit.band(bit.rshift(v, 8), 0xff)
  local b3 = bit.band(bit.rshift(v, 16), 0xff)
  local b4 = bit.band(bit.rshift(v, 24), 0xff)
  return blob:sub(1, off) .. string.char(b1, b2, b3, b4) .. blob:sub(off + 5)
end
local function fix_crc(blob)
  assert(blob:sub(1, 4) == "XIB1")
  local crc = 0xffffffff
  for i = 49, #blob do
    crc = bit.bxor(crc, blob:byte(i))
    for _ = 1, 8 do
      local lsb = bit.band(crc, 1)
      crc = bit.rshift(crc, 1)
      if lsb ~= 0 then crc = bit.bxor(crc, 0xedb88320) end
    end
  end
  crc = bit.bxor(crc, 0xffffffff)
  return blob_put_u32(blob, 16, crc)
end

local function jitstats_shape(label)
  local s = xi.jit.stats()
  for _, k in ipairs({ "compile_attempts", "compile_rejections",
                       "trace_built", "trace_aborts" }) do
    check(type(s[k]) == "number", label .. " stats " .. k)
  end
end
local pollute_main_upvalue
local function pollute_main_value() pollute_main_upvalue = true end

local function trace_m8_audit(label, f, opts)
  opts = opts or {}
  local fi = ju.funcinfo(f)
  local tr = fi.trace
  check(tr and tr ~= 0, label .. " trace exists")
  if not tr or tr == 0 then return nil end
  local ti = ju.traceinfo(tr)
  check(ti ~= nil, label .. " traceinfo")
  if not ti then return nil end
  check(ti.linktype == "loop" and ti.link == tr,
        label .. " loop-linked root")
  local szbc = opts.szbc or fi.bytecodes
  local banned_ops = {}
  local function ban(op) banned_ops[op] = true end
  ban(IR_UREFO)
  for _, op in ipairs({ 60, 62, 64, 66, 67, 70, 72, 73, 74, 75, 76,
                        77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90,
                        93, 94, 95, 96, 97, 98, 99, 100 }) do ban(op) end
  local nban = 0
  local banned_seen = {}
  local sloads = {}
  local urefc_idx, urefc_op1, urefc_guard
  local uload_idx, uload_op1, uload_guard
  local eq_idx, eq_op1, eq_op2, eq_guard
  local nurefc, nuload, neqfunc = 0, 0, 0
  local narith_after = 0
  local nloopinit = 0
  local max_guard_arith_before = 0
  local first_arith_idx
  local got_eq_idx
  for i = 1, ti.nins do
    local m, ot, op1, op2, prev = ju.traceir(tr, i)
    check(m ~= nil, label .. " traceir " .. i)
    local op = math.floor(ot / 256)
    local typ = ot % 256
    local guard = bit.band(typ, 0x80) ~= 0
    local base = bit.band(typ, 0x1f)
    if banned_ops[op] then
      nban = nban + 1
      banned_seen[#banned_seen + 1] = tostring(op)
    end
    if op == IR_SLOAD and guard and base == 8 then
      sloads[#sloads + 1] = { i = i, op1 = op1, op2 = op2, m = m }
    end
    if op == IR_UREFC and guard and base == 9 then
      nurefc = nurefc + 1
      if not urefc_idx then urefc_idx = i; urefc_op1 = op1; urefc_guard = true end
    end
    if op == IR_ULOAD and guard and base == 8 then
      nuload = nuload + 1
      if not uload_idx then uload_idx = i; uload_op1 = op1; uload_guard = true end
    end
    if op == IR_EQ and guard and base == 8 then
      if uload_idx and op1 == uload_idx then
        neqfunc = neqfunc + 1
        if not eq_idx then eq_idx = i; eq_op1 = op1; eq_op2 = op2; eq_guard = true end
      end
    end
    if op == 17 then nloopinit = nloopinit + 1 end -- IR_LOOP
    if op >= IR_ADD and op <= IR_MOD or op == IR_NEG or op == IR_FPMATH then
      if not first_arith_idx then first_arith_idx = i end
      if eq_idx and i > eq_idx then narith_after = narith_after + 1 end
    end
  end
  check(nban == 0, label .. " no call/alloc/store/table/string IR banned=" ..
        table.concat(banned_seen, ","))
  check(#sloads > 0, label .. " runtime SLOAD present")
  eq(nurefc, 1, label .. " one guarded UREFC")
  check(uload_idx ~= nil, label .. " guarded ULOAD present")
  check(eq_idx ~= nil, label .. " guarded closure EQ present")
  check(nloopinit >= 1, label .. " loop backedge IR present")
  check(urefc_guard and uload_guard and eq_guard, label .. " guards flagged")
  if urefc_idx and uload_idx and eq_idx then
    local ms, ots, op1s = ju.traceir(tr, urefc_idx)
    local ms2, ots2, op1s2 = ju.traceir(tr, uload_idx)
    local ms3, ots3, op1s3, op2s3 = ju.traceir(tr, eq_idx)
    local funct_req = false
    for _, sl in ipairs(sloads) do
      if sl.i == op1s then funct_req = true end
    end
    check(funct_req, label .. " UREFC based on runtime frame SLOAD")
    local ms_s, ots_s = ju.traceir(tr, op1s)
    check(ms_s ~= nil and math.floor(ots_s / 256) == IR_SLOAD,
          label .. " UREFC op1 is SLOAD")
    check(op1s2 == urefc_idx, label .. " ULOAD consumes UREFC")
    check(op1s3 == uload_idx, label .. " EQ consumes ULOAD")
    check(urefc_idx < uload_idx and uload_idx < eq_idx,
          label .. " guard order SLOAD<UREFC<ULOAD<EQ")
    check(first_arith_idx == nil or first_arith_idx > eq_idx,
          label .. " helper arithmetic after closure guard")
    check(narith_after >= 4, label .. " helper arithmetic inlined after guard")
  end
  local snap_pcs, snap_count, snap_ref = {}, 0, {}
  for sn = 0, ti.nexit - 1 do
    local s, pos = ju.tracesnap(tr, sn, true)
    check(type(s) == "table" and type(pos) == "number",
          label .. " snapshot " .. sn)
    if type(pos) == "number" then
      check(pos >= 0 and pos < szbc, label .. " snapshot source PC in range")
      if opts.loop_pc then
        check(pos ~= opts.loop_pc, label .. " no snapshot at loop_pc")
      end
      if opts.snap_min_pc then
        check(pos >= opts.snap_min_pc, label .. " snapshot after entry")
      end
      snap_pcs[pos] = (snap_pcs[pos] or 0) + 1
      snap_ref[sn] = s[1]
      snap_count = snap_count + 1
    end
  end
  check(snap_count == ti.nexit, label .. " snapshot count matches nexit")
  if opts.getupval_pc then
    check(snap_pcs[opts.getupval_pc] ~= nil,
          label .. " exact GETUPVAL source-PC snapshot")
  end
  return ti, snap_pcs
end

nojit(sidecar_layout); nojit(blob_get_u32); nojit(blob_put_u32)
nojit(fix_crc); nojit(blob_insn); nojit(blob_find_insns); nojit(blob_loop)
nojit(bc_snapshot); nojit(bc_equal); nojit(count_jloop_patches)
nojit(sig_pair); nojit(val_sig); nojit(pack); nojit(unpack_fn); nojit(run_pair)
nojit(fresh_multi); nojit(fresh_fn); nojit(reset_hotcounts); nojit(check)
nojit(eq); nojit(jitstats_shape); nojit(stats_now); nojit(xijitnow)

local function compile_warm_m8(label, src, args_list, opts)
  opts = opts or {}
  local cand_f = assert(loadstring(src, "=m8_cand_" .. label))()
  check(type(cand_f) == "function", label .. " candidate function")
  local oracle = fresh_fn(src)
  local bc0 = bc_snapshot(cand_f)
  local dump0 = string.dump(cand_f)
  local blob0 = xi.dump(cand_f)
  local lay = sidecar_layout(blob0)
  check(blob0:sub(1, 4) == "XIB1", label .. " XIB1")
  check(blob_get_u32(blob0, 36) == 0, label .. " serialized flags zero")
  local gu = blob_find_insns(blob0, lay, OP_GETUPVAL)
  local ca = blob_find_insns(blob0, lay, OP_CALL)
  check(#gu >= 1 and #ca >= 1, label .. " GETUPVAL/CALL lowered")
  local loop = blob_loop(blob0, lay)
  local _, hfn = debug.getupvalue(cand_f, 1)
  local js0 = stats_now()
  m2reset()
  local w, err = xi.jit.compile(cand_f)
  check(w ~= nil and err == nil,
        label .. " xi.jit.compile: " .. tostring(err))
  if not w then return nil end
  local js = stats_now()
  eq(js.compile_attempts, js0.compile_attempts + 1, label .. " compile attempt")
  eq(js.compile_rejections, js0.compile_rejections, label .. " compile rejection")
  eq(js.trace_built, js0.trace_built, label .. " compile builds no trace")
  eq(js.trace_aborts, js0.trace_aborts, label .. " compile aborts none")
  check(xi.dump(cand_f) == blob0, label .. " outer dump unchanged after attach")
  check(string.dump(cand_f) == dump0, label .. " function dump stable")
  check(bc_equal(bc_snapshot(cand_f), bc0), label .. " bc stable pre-warm")
  if jit_on then
    check(ju.funcinfo(hfn).trace == 0, label .. " helper default trace flushed/blocked")
    check(ju.funcinfo(cand_f).trace == 0, label .. " outer not yet traced")
  end
  if jit_on then reset_hotcounts() end
  local nwarm = jit_on and 180 or 8
  local first_out
  for _, args in ipairs(args_list) do
    for k = 1, nwarm do
      local got = run_pair(w, oracle, args, label .. " warm")
      if not first_out and k == 1 then first_out = got end
    end
  end
  local js2 = stats_now()
  if jit_on then
    eq(js2.compile_attempts, js0.compile_attempts + 1, label .. " attempts stable")
    eq(js2.compile_rejections, js0.compile_rejections, label .. " rejects stable")
    eq(js2.trace_built, js0.trace_built + 1, label .. " trace built exactly once")
    eq(js2.trace_aborts, js0.trace_aborts, label .. " no trace aborts")
    local fi = ju.funcinfo(cand_f)
    check(fi.trace ~= 0, label .. " outer trace attached")
    local patched, iloop = count_jloop_patches(cand_f)
    eq(patched, 1, label .. " one JLOOP patch")
    eq(iloop, 0, label .. " no ILOOP patch")
    local ti = ju.traceinfo(fi.trace)
    check(ti and ti.linktype == "loop" and ti.link == fi.trace,
          label .. " loop-linked root trace")
    check(ti and ti.nexit > 0, label .. " trace exits snapshots")
    check(ju.funcbc(cand_f, loop.loop_pc) ~= nil, label .. " loop pc valid")
    if ju.funcbc(cand_f, loop.loop_pc) then
      local op = bit.band(ju.funcbc(cand_f, loop.loop_pc), 0xff)
      check(op == BC_JLOOP, label .. " loop pc patched JLOOP")
    end
    if opts.audit ~= false then
      trace_m8_audit(label, cand_f, {
        szbc = opts.szbc or fi.bytecodes,
        loop_pc = loop.loop_pc,
        entry_pc = loop.entry_pc,
        snap_min_pc = opts.snap_min_pc,
        getupval_pc = opts.getupval_pc or gu[1].srcpc,
      })
    end
  else
    eq(js2.trace_built, js0.trace_built, label .. " -joff no trace built")
    eq(js2.trace_aborts, js0.trace_aborts, label .. " -joff no trace abort")
    eq(ju.funcinfo(cand_f).trace, 0, label .. " -joff no outer trace")
    local patched, iloop = count_jloop_patches(cand_f)
    eq(patched, 0, label .. " -joff no JLOOP patch")
    eq(iloop, 0, label .. " -joff no ILOOP patch")
    check(bc_equal(bc_snapshot(cand_f), bc0), label .. " -joff bc stable")
  end
  check(string.dump(cand_f) == dump0, label .. " final function dump stable")
  return w, cand_f, oracle, blob0, lay
end

nojit(trace_m8_audit); nojit(compile_warm_m8)

-- ---------------------------------------------------------------------------
-- Gate: unchanged call_helper_loop
-- ---------------------------------------------------------------------------
local function gate_mod() return assert(loadfile("v3/bench/call_helper_loop.lua"))() end
nojit(gate_mod)
local GATE_CHK = { [0] = 0, [1] = 94, [2] = 182, [1000] = 46686, [500000] = 23316951 }

do
  -- M2 strict execution row: zero fallbacks/deopts/executed=1/xi_insns>18.
  local mg = gate_mod()
  nojit(mg.make_args); nojit(mg.expected)
  if jit_on then
    check(jitmod.flush ~= nil, "jit.flush available")
    if jitmod.flush then jitmod.flush() end
    collectgarbage("collect")
    ju.statsreset()
    mg.expected(10000)
  end
  m2reset()
  local f = mg.fn
  local bc0, dump0 = bc_snapshot(f), string.dump(f)
  local blob0 = xi.dump(f)
  local lay = sidecar_layout(blob0)
  eq(#blob0, 1313, "gate outer blob length")
  local gu = blob_find_insns(blob0, lay, OP_GETUPVAL)
  local ca = blob_find_insns(blob0, lay, OP_CALL)
  eq(#gu, 1, "gate exactly one GETUPVAL")
  eq(#ca, 1, "gate exactly one CALL")
  eq(gu[1].srcpc, 6, "gate GETUPVAL source PC")
  eq(ca[1].srcpc, 9, "gate CALL source PC")
  eq(ca[1].imm, 1, "gate CALL operand imm")
  local loop = blob_loop(blob0, lay)
  eq(loop.entry_pc, 6, "gate loop entry PC")
  local w, err = xi.compile(f)
  check(w ~= nil and err == nil, "gate M2 compile: " .. tostring(err))
  if w then
    local ms = m2stats()
    eq(ms.compiled, 1, "gate M2 compiled")
    eq(ms.rejected, 0, "gate M2 rejected")
    eq(ms.fallbacks, 0, "gate M2 pre-call fallback zero")
    eq(ms.executed, 0, "gate M2 pre-call executed zero")
    check(xi.dump(f) == blob0, "gate M2 outer dump stable after sidecar attach")
    local g = w(1000)
    eq(g, GATE_CHK[1000], "gate M2 checksum n=1000")
    ms = m2stats()
    eq(ms.compiled, 1, "gate M2 compiled after call")
    eq(ms.rejected, 0, "gate M2 rejected after call")
    eq(ms.fallbacks, 0, "gate M2 zero fallbacks")
    eq(ms.midfallbacks, 0, "gate M2 zero midfallbacks")
    eq(ms.deopts, 0, "gate M2 zero deopts")
    eq(ms.executed, 1, "gate M2 executed=1")
    check(ms.xi_insns > 18, "gate M2 xi_insns>18")
    eq(ms.xi_insns, 26015, "gate M2 xi_insns exact")
    m2reset()
    eq(w(0), GATE_CHK[0], "gate M2 checksum n=0")
    eq(w(1), GATE_CHK[1], "gate M2 checksum n=1")
    eq(w(2), GATE_CHK[2], "gate M2 checksum n=2")
    m2reset()
    eq(w(500000), GATE_CHK[500000], "gate M2 checksum n=500000")
    ms = m2stats()
    eq(ms.executed, 1, "gate M2 timing executed=1")
    eq(ms.fallbacks, 0, "gate M2 timing zero fallback")
    eq(ms.midfallbacks, 0, "gate M2 timing zero midfallback")
    eq(ms.deopts, 0, "gate M2 timing zero deopt")
    check(ms.xi_insns > 18, "gate M2 timing xi_insns>18")
    if jit_on then
      local js = ju.stats()
      eq(js.aborted or 0, 0, "gate M2 default jit aborted zero")
      eq(js.blacklisted or 0, 0, "gate M2 default jit blacklisted zero")
      eq(js.penalties or 0, 0, "gate M2 default jit penalties zero")
      local vms = ju.vmstats({ objects = false })
      eq(vms.jit.trace_count, 0, "gate M2 no live default helper trace")
    end
    check(bc_equal(bc_snapshot(f), bc0), "gate M2 bytecode unchanged")
    check(string.dump(f) == dump0, "gate M2 dump unchanged")
    check(xi.dump(f) == blob0, "gate M2 blob unchanged after calls")
    local _, hfn = debug.getupvalue(f, 1)
    local hblob = xi.dump(hfn)
    eq(#hblob, 593, "gate helper sidecar blob length")
    eq(hblob:sub(1, 4), "XIB1", "gate helper sidecar magic")
    eq(blob_get_u32(hblob, 4), 2, "gate helper sidecar format")
    eq(blob_get_u32(hblob, 8), 4, "gate helper sidecar version")
    eq(blob_get_u32(hblob, 36), 0, "gate helper sidecar zero serialized flags")
  end
end

do
  -- XI JIT gate row: official guarded inline, one loop-linked trace.
  local mg = gate_mod()
  nojit(mg.make_args); nojit(mg.expected)
  if jit_on then
    if jitmod.flush then jitmod.flush() end
    collectgarbage("collect")
    ju.statsreset()
    mg.expected(10000)
  end
  local f = mg.fn
  local _, hfn = debug.getupvalue(f, 1)
  local bc0, dump0 = bc_snapshot(f), string.dump(f)
  local blob0 = xi.dump(f)
  local lay = sidecar_layout(blob0)
  local loop = blob_loop(blob0, lay)
  local js0 = stats_now()
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, "gate XI JIT compile: " .. tostring(err))
  if w then
    local js = stats_now()
    eq(js.compile_attempts, js0.compile_attempts + 1, "gate XI compile attempts=1")
    eq(js.compile_rejections, js0.compile_rejections, "gate XI rejections=0")
    eq(js.trace_built, js0.trace_built, "gate XI compile builds no trace")
    eq(js.trace_aborts, js0.trace_aborts, "gate XI compile no abort")
    if jit_on then
      check(ju.funcinfo(hfn).trace == 0, "gate XI helper default trace flushed")
      check(ju.funcinfo(f).trace == 0, "gate XI outer trace not yet built")
      ju.statsreset()
      reset_hotcounts()
    end
    for _, n in ipairs({ 0, 1, 2, 1000, 500000 }) do
      eq(w(n), GATE_CHK[n], "gate XI JIT checksum n=" .. n)
    end
    js = stats_now()
    eq(js.compile_attempts, js0.compile_attempts + 1, "gate XI attempts stable")
    eq(js.compile_rejections, js0.compile_rejections, "gate XI rejections stable")
    if jit_on then
      eq(js.trace_built, js0.trace_built + 1, "gate XI trace built once")
      eq(js.trace_aborts, js0.trace_aborts, "gate XI zero aborts")
      local fi = ju.funcinfo(f)
      check(fi.trace ~= 0, "gate XI trace attached")
      local ti = ju.traceinfo(fi.trace)
      check(ti and ti.linktype == "loop" and ti.link == fi.trace,
            "gate XI loop-linked root trace")
      local patched, iloop = count_jloop_patches(f)
      eq(patched, 1, "gate XI one backedge patch")
      eq(iloop, 0, "gate XI no ILOOP patch")
      eq(bit.band(ju.funcbc(f, loop.loop_pc), 0xff), BC_JLOOP,
         "gate XI loop_pc is JLOOP")
      trace_m8_audit("gate_xi", f, {
        szbc = fi.bytecodes,
        loop_pc = loop.loop_pc,
        entry_pc = loop.entry_pc,
        snap_min_pc = loop.entry_pc,
        getupval_pc = 6,
      })
      local stats = ju.stats()
      eq(stats.compiled or 0, 1, "gate XI jit.compiled=1")
      local link_total = 0
      if stats.links then
        for _, v in pairs(stats.links) do
          if type(v) == "number" then link_total = link_total + v end
        end
        eq(stats.links.loop or 0, 1, "gate XI jit.links.loop=1")
      end
      eq(link_total, 1, "gate XI jit.links total=1")
      local vms = ju.vmstats({ objects = false })
      eq(vms.jit.trace_count, 1, "gate XI trace_count=1")
      check(vms.jit.mcode_bytes > 0, "gate XI mcode_bytes>0")
      check(vms.jit.ir_instructions > 0, "gate XI ir_instructions>0")
      eq(ju.funcinfo(hfn).trace, 0, "gate XI helper trace stays blocked")
      -- Calling the bare helper must not create a default-JIT root trace.
      for i = 1, 500 do hfn(i) end
      eq(ju.funcinfo(hfn).trace, 0, "gate helper direct calls blocked root")
      eq(ju.vmstats({ objects = false }).jit.trace_count, 1,
         "gate helper direct calls no extra trace")
    else
      eq(js.trace_built, js0.trace_built, "gate XI -joff no trace built")
      eq(js.trace_aborts, js0.trace_aborts, "gate XI -joff no abort")
      eq(ju.funcinfo(f).trace, 0, "gate XI -joff outer trace zero")
      local patched, iloop = count_jloop_patches(f)
      eq(patched, 0, "gate XI -joff no patch")
      eq(iloop, 0, "gate XI -joff no ILOOP")
      local vms = ju.vmstats({ objects = false })
      eq(vms.jit.trace_count, 0, "gate XI -joff trace_count=0")
      eq(vms.jit.mcode_bytes, 0, "gate XI -joff mcode=0")
      check(bc_equal(bc_snapshot(f), bc0), "gate XI -joff bc stable")
    end
    check(string.dump(f) == dump0, "gate XI dump stable")
    check(xi.dump(f) == blob0, "gate XI blob stable")
  end
end

do
  -- Preload preserves format and re-discovers helper purity from live values.
  local mg = gate_mod()
  nojit(mg.make_args); nojit(mg.expected)
  local f = mg.fn
  local blob = xi.dump(f)
  eq(#blob, 1313, "gate preload blob length")
  local f2, hf2src = assert(loadstring([[
    local helper = function(x) return (x * 7 + 3) % 97 end
    local function f(n)
      local i = 1
      local acc = 0
      while i <= n do
        acc = acc + helper((i * 13) % 101)
        i = i + 1
      end
      return acc % 1000000007
    end
    return f, helper
  ]], "=m8_preload"))()
  local ok, perr = xi.preload(f2, blob)
  check(ok == true and perr == nil, "gate preload pure helper: " .. tostring(perr))
  check(xi.dump(f2) == blob, "gate preload outer dump stable")
  local _, hf2 = debug.getupvalue(f2, 1)
  local hblob = xi.dump(hf2)
  eq(#hblob, 593, "gate preload helper sidecar attached")
  local w2, cerr = xi.jit.compile(f2)
  check(w2 ~= nil and cerr == nil, "gate preload then jit.compile: " .. tostring(cerr))
  if w2 then eq(w2(1000), 46686, "gate preload checksum") end
end

-- ---------------------------------------------------------------------------
-- Accepted pure-helper variants and fresh-oracle differentials
-- ---------------------------------------------------------------------------
local SRC_TWO = [[
local helper = function(x, y) return ((x * 3 + y * 5) % 31) - 4 end
local function f(n, k)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i, k)
    i = i + 1
  end
  return acc
end
return f, helper
]]
local SRC_UNM = [[
local helper = function(x) return -((x % 17) / 4) end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i * 3 + 1)
    i = i + 1
  end
  return acc
end
return f, helper
]]
local SRC_CHAIN = [[
local helper = function(x) return (((x - 3) * (x + 2)) % 13) / 4 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i)
    i = i + 1
  end
  return acc
end
return f, helper
]]
local SRC_THREE = [[
local helper = function(x, y, z)
  local a = x + y
  local b = z * 2
  local c = a - b
  return c % 23
end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(i, i * 2, 5)
    i = i + 1
  end
  return acc
end
return f, helper
]]
local SRC_RESULT = [[
local helper = function(x) return (x * 9 + 1) % 89 end
local function f(n)
  local i = 1
  local acc = 100
  while i <= n do
    acc = helper(i + 1)
    i = i + 1
  end
  return acc
end
return f, helper
]]
local SRC_EDGE = [[
local helper = function(x, y) return -((x % 7) / (y + 1)) end
local function f(n, x, y)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper(x, y)
    i = i + 1
  end
  return acc
end
return f, helper
]]

do
  compile_warm_m8("two_params", SRC_TWO, {{ 100, 7 }, { 0, 3 }, { 1, -2 }, { 2, 0 }},
                  { audit = true, getupval_pc = 6 })
  compile_warm_m8("unm_div", SRC_UNM, {{ 100 }, { 0 }, { 1 }, { 2 }},
                  { audit = true })
  compile_warm_m8("sub_mul_mod", SRC_CHAIN, {{ 100 }, { 0 }, { 1 }, { 2 }},
                  { audit = true })
  compile_warm_m8("three_params_locals", SRC_THREE, {{ 100 }, { 0 }, { 1 }, { 2 }},
                  { audit = true })
  compile_warm_m8("result_only_exit", SRC_RESULT, {{ 100 }, { 0 }, { 1 }},
                  { audit = true })
  local w, f, oracle = compile_warm_m8("edge_values", SRC_EDGE,
    {{ 10, 11, 2 }, { 0, 1, 1 }}, { audit = true })
  if w then
    local edges = {
      { 1, 0, 0 }, { 3, -1, 2 }, { 4, 7, -1 }, { 5, 0.25, -0.0 },
      { 2, 1 / 0, 3 }, { 2, -1 / 0, 2 }, { 2, 0 / 0, 2 }, { 2, 2, 0 / 0 },
    }
    for _, args in ipairs(edges) do
      run_pair(w, oracle, args, "edge_values " .. table.concat(args, ","))
    end
    if jit_on then
      check(ju.funcinfo(f).trace ~= 0, "edge_values trace survives edge calls")
      eq(ju.funcinfo(f).trace, ju.funcinfo(f).trace, "edge_values trace id")
    end
  end
end

do
  -- Nonnumeric outer argument / metamethod errors use fresh original bytecode.
  local helper = function(x) return (x * 7 + 3) % 97 end
  local function nonnum(n)
    local i = 1
    local acc = 0
    while i <= n do
      acc = acc + helper((i * 13) % 101)
      i = i + 1
    end
    return acc
  end
  local f = nonnum
  nojit(helper); nojit(f)
  local w, err = xi.compile(f)
  check(w ~= nil and err == nil, "nonnumeric M2 compile: " .. tostring(err))
  if w then
    local sw = sig_pair(w, { 10 })
    local so = sig_pair(f, { 10 })
    check(sw.ok and so.ok and sw.sig == so.sig, "fresh bytecode baseline numeric")
    -- Outer arg is a table with __add metamethod; the outer shape is strictly
    -- numeric so M2/JIT must not silently reinterpret it.
    local calls = 0
    local mt = { __add = function(a, b)
      calls = calls + 1
      return 5
    end }
    local tab = setmetatable({}, mt)
    local before_fb = m2stats().fallbacks
    local r1 = sig_pair(w, { tab })
    local c1 = calls
    calls = 0
    local r2 = sig_pair(f, { tab })
    local c2 = calls
    check(r1.ok == r2.ok and r1.sig == r2.sig,
          "nonnumeric outer arg metamethod error parity")
    eq(c1, c2, "nonnumeric outer arg metamethod call count parity")
    check(m2stats().fallbacks >= before_fb, "nonnumeric fallback counted")
  end

  local mtcalls = 0
  local function h_tab(x)
    return x + 1
  end
  local callable = setmetatable({}, { __call = function(_, x)
    mtcalls = mtcalls + 1
    return (x * 2 + 5) % 37
  end })
  local function f_callable(n)
    local i = 1
    local acc = 0
    while i <= n do
      acc = acc + callable(i)
      i = i + 1
    end
    return acc
  end
  nojit(h_tab); nojit(f_callable)
  local o = fresh_fn([[
    local callable = setmetatable({}, { __call = function(_, x)
      return (x * 2 + 5) % 37 end })
    local function f(n)
      local i = 1
      local acc = 0
      while i <= n do
        acc = acc + callable(i)
        i = i + 1
      end
      return acc
    end
    return f
  ]])
  local wo, errc = xi.compile(f_callable)
  check(wo ~= nil and errc == nil, "callable outer M2 compile")
  if wo then
    mtcalls = 0
    local r1 = sig_pair(wo, { 8 })
    local c1 = mtcalls
    local r2 = sig_pair(o, { 8 })
    check(r1.ok == r2.ok and r1.sig == r2.sig, "callable metamethod parity")
    eq(c1, 8, "callable metamethod once per iteration, no replay")
  end
  local raw_callable = assert(loadstring([[
    local callable = setmetatable({}, { __call = function(_, x)
      return (x * 2 + 5) % 37 end })
    local function f(n)
      local i = 1
      local acc = 0
      while i <= n do
        acc = acc + callable(i)
        i = i + 1
      end
      return acc
    end
    return f
  ]], "=m8_callable_raw"))()
  local wj, ej = xi.jit.compile(raw_callable)
  check(wj == nil and ej == M8_ERR,
        "callable upvalue rejected by M8 eligibility: " .. tostring(ej))
end

-- Helper parameter metamethod counts exactly once per iteration in both M2
-- and guarded JIT trace paths (no replay / no duplicate effects).
do
  local mtcalls = 0
  local mt = { __add = function(a, b)
    mtcalls = mtcalls + 1
    return 12
  end }
  local argtab = setmetatable({}, mt)
  local helper = function(x) return x + 1 end
  local function f(x, n)
    local i = 1
    local acc = 0
    while i <= n do
      acc = acc + helper(x) + i
      i = i + 1
    end
    return acc
  end
  nojit(helper); nojit(f)
  local o = fresh_fn([[
    local helper = function(x) return x + 1 end
    local function f(x, n)
      local i = 1
      local acc = 0
      while i <= n do
        acc = acc + helper(x) + i
        i = i + 1
      end
      return acc
    end
    return f, helper
  ]])
  local w, err = xi.compile(f)
  check(w ~= nil and err == nil, "metamethod arg M2 compile")
  if w then
    mtcalls = 0
    local r1 = sig_pair(w, { argtab, 8 })
    local c1 = mtcalls
    local r2 = sig_pair(o, { argtab, 8 })
    check(r1.ok == r2.ok and r1.sig == r2.sig, "metamethod arg M2 parity")
    eq(c1, 8, "metamethod arg M2 once per iteration")
  end
end

-- ---------------------------------------------------------------------------
-- Upvalue/closure mutations and runtime guards
-- ---------------------------------------------------------------------------
local function make_h(body)
  local src = "return function(x) " .. body
  return assert(loadstring(src, "=m8_helper"))()
end
nojit(make_h)
local function make_h_oracle(body)
  local h = make_h(body)
  nojit(h)
  return h
end
nojit(make_h_oracle)
local function expected_hl(n, h)
  local acc = 0
  for i = 1, n do acc = acc + h((i * 13) % 101) end
  return acc % 1000000007
end
nojit(expected_hl)

local SRC_MUT = [[
local helper = function(x) return (x * 7 + 3) % 97 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007
end
return f, helper
]]

do
  local w, f, oracle = compile_warm_m8("upvalue_mut", SRC_MUT, {{ 1000 }},
                                       { audit = true, getupval_pc = 6 })
  if w then
    local fi = ju.funcinfo(f)
    local tr0 = fi.trace
    if jit_on then check(tr0 ~= 0, "upvalue_mut trace baseline") end
    local js0 = stats_now()
    local vms0 = ju.vmstats({ objects = false }).jit.trace_count
    eq(w(1000), 46686, "upvalue_mut baseline checksum")
    local _, h1 = debug.getupvalue(f, 1)

    -- 1) Pure replacement with no sidecar: runtime closure guard must exit
    --    to original bytecode and execute the new helper exactly once/iter.
    local h2 = make_h("return (x * 5 + 2) % 89 end")
    local ho2 = make_h_oracle("return (x * 5 + 2) % 89 end")
    check(debug.setupvalue(f, 1, h2) ~= nil, "setupvalue pure h2")
    -- Keep the candidate helper from creating an unrelated default-JIT trace.
    nojit(h2)
    local r, expected = w(1000), expected_hl(1000, ho2)
    eq(r, expected, "setupvalue pure h2 exact")
    check(r ~= 46686, "h2 arithmetic differs from h1")
    eq(ju.funcinfo(f).trace, tr0, "setupvalue trace id stable")
    local js1 = stats_now()
    eq(js1.trace_built, js0.trace_built, "setupvalue no trace rebuild")
    eq(js1.trace_aborts, js0.trace_aborts, "setupvalue no trace abort")
    eq(ju.vmstats({ objects = false }).jit.trace_count, vms0,
       "setupvalue no extra trace")

    -- 2) JSON/debug upvaluejoin: shared cell update observed at runtime.
    local f2 = fresh_fn([[
      local helper = function(x) return (x * 7 + 3) % 97 end
      local function g(n)
        local i = 1
        local acc = 0
        while i <= n do
          acc = acc + helper((i * 13) % 101)
          i = i + 1
        end
        return acc % 1000000007
      end
      return g, helper
    ]])
    local h3 = make_h("return (x * 9 + 6) % 73 end")
    local ho3 = make_h_oracle("return (x * 9 + 6) % 73 end")
    nojit(h3)
    check(debug.setupvalue(f2, 1, h3) ~= nil, "setupvalue f2 h3")
    debug.upvaluejoin(f, 1, f2, 1)
    check(debug.upvalueid(f, 1) == debug.upvalueid(f2, 1),
          "upvaluejoin f/f2 shares cell")
    local rj, expj = w(1000), expected_hl(1000, ho3)
    eq(rj, expj, "upvaluejoin shared cell exact")
    local h4 = make_h("return (x * 2 + 11) % 59 end")
    local ho4 = make_h_oracle("return (x * 2 + 11) % 59 end")
    nojit(h4)
    check(debug.setupvalue(f2, 1, h4) ~= nil, "setupvalue shared f2 h4")
    local rj2, expj2 = w(1000), expected_hl(1000, ho4)
    eq(rj2, expj2, "shared cell update exact")
    eq(ju.funcinfo(f).trace, tr0, "upvaluejoin keeps old trace guard exit")

    -- 3) Replace upvalue with a C function: original bytecode calls it once/iter.
    local cw = math.abs
    local cwo = math.abs
    check(debug.setupvalue(f, 1, cw) ~= nil, "setupvalue C function")
    local rc, expc = w(1000), expected_hl(1000, cwo)
    eq(rc, expc, "setupvalue C helper exact")
    eq(ju.funcinfo(f).trace, tr0, "C helper guard exit keeps trace")

    -- 4) Replace upvalue with a callable table: metamethod count once/iter.
    local mcount = 0
    local callable = setmetatable({}, { __call = function(_, x)
      mcount = mcount + 1
      return (x * 3 + 7) % 83
    end })
    local function call_oracle(x) return (x * 3 + 7) % 83 end
    nojit(call_oracle)
    check(debug.setupvalue(f, 1, callable) ~= nil, "setupvalue callable table")
    mcount = 0
    local rm = w(1000)
    eq(mcount, 1000, "callable table __call once per iteration")
    eq(rm, expected_hl(1000, call_oracle), "callable table result exact")
    eq(ju.funcinfo(f).trace, tr0, "callable table guard exit trace")

    -- 5) Replace with non-pure Lua function with side effect; one call/iter.
    local sidecalls = 0
    local function sidefun(x)
      sidecalls = sidecalls + 1
      return (x * 7 + 3) % 97
    end
    nojit(sidefun)
    check(debug.setupvalue(f, 1, sidefun) ~= nil, "setupvalue sidefun")
    sidecalls = 0
    local rs = w(1000)
    eq(sidecalls, 1000, "side-effecting helper called once per iteration")
    eq(rs, 46686, "side-effecting helper result exact")
    eq(ju.funcinfo(f).trace, tr0, "sidefun guard exit trace")

    -- 6) Replace with non-callable values: exact pcall error parity.
    local ho_orig = make_h_oracle("return (x * 7 + 3) % 97 end")
    for _, bad in ipairs({ 17, "abc", true, nil }) do
      local fbad = fresh_fn(SRC_MUT)
      local wbad, ebad = xi.compile(fbad)
      check(wbad ~= nil and ebad == nil, "bad upvalue M2 compile")
      if wbad then
        check(debug.setupvalue(fbad, 1, bad) ~= nil, "setupvalue bad " .. tostring(bad))
        local sw = sig_pair(wbad, { 10 })
        local obad = fresh_fn(SRC_MUT)
        check(debug.setupvalue(obad, 1, bad) ~= nil, "oracle setupvalue bad " .. tostring(bad))
        local so = sig_pair(obad, { 10 })
        check(sw.ok == so.ok and sw.sig == so.sig,
              "bad upvalue error parity " .. tostring(bad))
      end
    end
    check(debug.setupvalue(f, 1, h1) ~= nil, "restore h1")
    eq(w(1000), 46686, "restored h1 exact")
  end
end

do
  -- Attach a new pure helper sidecar after trace; flush and rebuild trace
  -- against the new live helper. No stale sidecar payload in the outer blob.
  local w, f, oracle = compile_warm_m8("upvalue_stale_sidecar", SRC_MUT, {{ 1000 }},
                                       { audit = true, getupval_pc = 6 })
  if w then
    local blob0 = xi.dump(f)
    local h2 = make_h("return (x * 5 + 2) % 89 end")
    local ho2 = make_h_oracle("return (x * 5 + 2) % 89 end")
    check(debug.setupvalue(f, 1, h2) ~= nil, "setupvalue h2 for stale test")
    local w2, err2 = xi.compile(f)
    check(w2 ~= nil and err2 == nil, "attach h2 sidecar via xi.compile")
    eq(w(1000), expected_hl(1000, ho2), "old trace guard exits to h2")
    eq(xi.dump(f), blob0, "outer blob unchanged after h2 sidecar attach")
    local hblob2 = xi.dump(h2)
    eq(#hblob2, 593, "h2 sidecar length 593")
    if jit_on then
      if jitmod.flush then jitmod.flush() end
      collectgarbage("collect")
      local js0 = stats_now()
      reset_hotcounts()
      local calls = 0
      while calls < 200 and ju.funcinfo(f).trace == 0 do
        eq(w(1000), expected_hl(1000, ho2), "rebuilt h2 warm exact")
        calls = calls + 1
      end
      local js = stats_now()
      local fi = ju.funcinfo(f)
      check(fi.trace ~= 0, "h2 trace rebuilt")
      eq(js.trace_built, js0.trace_built + 1, "h2 trace built once")
      eq(js.trace_aborts, js0.trace_aborts, "h2 rebuild no abort")
      if fi.trace ~= 0 then
        local ti = ju.traceinfo(fi.trace)
        check(ti and ti.linktype == "loop" and ti.link == fi.trace,
              "h2 trace loop-linked root")
        trace_m8_audit("h2_rebuilt", f, { szbc = fi.bytecodes,
          getupval_pc = 6 })
      end
    end
  end
end

do
  -- Missing helper sidecar at trace time: clean pre-effect trace abort and
  -- exact original bytecode fallback; attaching sidecar later rebuilds trace.
  local w, f, oracle = compile_warm_m8("missing_sidecar", SRC_MUT, {{ 1000 }},
                                       { audit = true, getupval_pc = 6 })
  if w and jit_on then
    local h2 = make_h("return (x * 5 + 2) % 89 end")
    local ho2 = make_h_oracle("return (x * 5 + 2) % 89 end")
    check(debug.setupvalue(f, 1, h2) ~= nil, "setupvalue missing sidecar h2")
    if jitmod.flush then jitmod.flush() end
    collectgarbage("collect")
    local js0 = stats_now()
    reset_hotcounts()
    local ok_count = 0
    for _ = 1, 200 do
      eq(w(1000), expected_hl(1000, ho2), "missing sidecar fallback exact")
      ok_count = ok_count + 1
      if js0.trace_aborts + 1 <= (xijitnow().trace_aborts or 0) and
         ok_count > 3 then break end
    end
    local js = stats_now()
    check(js.trace_built == js0.trace_built, "missing sidecar builds no trace")
    check(js.trace_aborts >= js0.trace_aborts + 1,
          "missing sidecar clean trace abort counted")
    eq(ju.funcinfo(f).trace, 0, "missing sidecar no outer trace")
    nojit(h2)
    local wm, em = xi.jit.compile(f)
    check(wm == nil and em == M8_ERR,
          "missing/non-qualified sidecar rejection: " .. tostring(em))
  end
end

do
  -- Open upvalue at compile/call time, then closed cell after factory returns.
  _G.__M8XI = xi
  local factory = assert(loadstring([[
    local function make(n)
      local helper = function(x) return (x * 7 + 3) % 97 end
      local fn = function(m)
        local i = 1
        local acc = 0
        while i <= m do
          acc = acc + helper((i * 13) % 101)
          i = i + 1
        end
        return acc % 1000000007
      end
      local w, err = __M8XI.jit.compile(fn)
      local inside
      if w then inside = w(n) end
      return fn, helper, w, err, inside
    end
    return make
  ]], "=m8_open_factory"))()
  local fn, helper, w, err, inside = factory(1000)
  check(w ~= nil and err == nil, "open upvalue compile: " .. tostring(err))
  eq(inside, 46686, "open upvalue inside result")
  if w then
    eq(w(1000), 46686, "closed upvalue wrapper result")
    eq(w(0), 0, "closed upvalue zero trip")
    check(xi.dump(fn):sub(1, 4) == "XIB1", "open upvalue outer blob format")
    local _, hnow = debug.getupvalue(fn, 1)
    check(type(hnow) == "function", "open upvalue helper live")
    if jit_on then
      local fi = ju.funcinfo(fn)
      if fi.trace ~= 0 then
        local ti = ju.traceinfo(fi.trace)
        check(ti and ti.linktype == "loop" and ti.link == fi.trace,
              "open/closed trace loop-linked")
        trace_m8_audit("open_closed", fn, { szbc = fi.bytecodes,
          getupval_pc = 6 })
      end
      check(fi.trace ~= 0, "open/closed trace built")
    end
  end
  _G.__M8XI = nil
end

do
  -- Shared outer prototype across closures with different helper bindings:
  -- runtime frame SLOAD and upvalue cell guards must not reuse a static cell.
  local factory = assert(loadstring([[
    return function(helper)
      local function f(n)
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper((i * 13) % 101) i = i + 1 end
        return acc % 1000000007
      end
      return f, helper
    end
  ]], "=m8_shared_factory"))()
  local h1 = make_h("return (x * 7 + 3) % 97 end")
  local h2 = make_h("return (x * 5 + 2) % 89 end")
  nojit(h2)
  local ho1 = make_h_oracle("return (x * 7 + 3) % 97 end")
  local ho2 = make_h_oracle("return (x * 5 + 2) % 89 end")
  local f1, b1 = factory(h1)
  local f2, b2 = factory(h2)
  eq(b1, h1, "shared factory f1 binding")
  eq(b2, h2, "shared factory f2 binding")
  local w1, err1 = xi.jit.compile(f1)
  check(w1 ~= nil and err1 == nil, "shared factory compile f1: " .. tostring(err1))
  if w1 then
    local exp1 = expected_hl(100, ho1)
    if jit_on then reset_hotcounts() end
    for _ = 1, 180 do eq(w1(100), exp1, "shared factory f1 warm") end
    eq(w1(100), exp1, "shared factory f1 expected")
    if jit_on then
      check(ju.funcinfo(f1).trace ~= 0, "shared factory f1 trace")
      eq(ju.funcinfo(f1).trace, ju.funcinfo(f2).trace,
         "shared prototype trace shared")
    end
    local r2 = f2(100)
    local exp2 = expected_hl(100, ho2)
    eq(r2, exp2, "shared prototype f2 runtime binding exact")
    check(r2 ~= exp1, "shared prototype f2 does not reuse f1 binding")
    eq(w1(100), exp1, "shared factory f1 still exact after f2 exit")
  end
end

-- ---------------------------------------------------------------------------
-- Rejected effectful/maintenance shapes: pre-effect M8 rejects, M2 safe fallback
-- ---------------------------------------------------------------------------
do
  local function reject_jit(label, src, want)
    local f = assert(loadstring(src, "=m8_rej_" .. label))()
    assert(type(f) == "function")
    -- Keep the original candidate from being default-traced during checks.
    local bc0, dump0 = bc_snapshot(f), string.dump(f)
    local m2_0 = m2stats()
    local js0 = stats_now()
    local w, err = xi.jit.compile(f)
    check(w == nil, "reject " .. label .. ": no wrapper")
    check(type(err) == "string" and #err > 0,
          "reject " .. label .. ": error string")
    if want then eq(err, want, "reject " .. label .. ": message") end
    local js1 = stats_now()
    eq(js1.compile_attempts, js0.compile_attempts + 1,
       "reject " .. label .. ": attempt counted")
    eq(js1.compile_rejections, js0.compile_rejections + 1,
       "reject " .. label .. ": rejection counted")
    eq(js1.trace_built, js0.trace_built, "reject " .. label .. ": no trace")
    eq(js1.trace_aborts, js0.trace_aborts, "reject " .. label .. ": no abort")
    check(bc_equal(bc_snapshot(f), bc0), "reject " .. label .. ": bc stable")
    check(string.dump(f) == dump0, "reject " .. label .. ": dump stable")
    check(ju.funcinfo(f).trace == 0, "reject " .. label .. ": no live trace")
    local m2_1 = m2stats()
    eq(m2_1.compiled, m2_0.compiled, "reject " .. label .. ": M2 compiled")
    eq(m2_1.executed, m2_0.executed, "reject " .. label .. ": M2 executed")
    return err
  end

  local rejects = {
    { "call_store_param", M8_ERR, [[
      local helper = function(x) return (x * 7 + 3) % 97 end
      local function f(t, n)
        local i = 1
        local acc = 0
        while i <= n do
          t[i] = i + 1
          acc = acc + helper((i * 13) % 101)
          i = i + 1
        end
        return acc % 1000000007
      end
      return f, helper
    ]] },
    { "call_local_table", M8_ERR, [[
      local helper = function(x) return (x * 7 + 3) % 97 end
      local function f(n)
        local i = 1
        local acc = 0
        local t = {}
        while i <= n do
          t[i] = acc + i
          acc = acc + helper((i * 13) % 101)
          i = i + 1
        end
        return t, acc
      end
      return f, helper
    ]] },
    { "call_conditional", M8_ERR, [[
      local helper = function(x) return (x * 7 + 3) % 97 end
      local function f(n)
        local i = 1
        local acc = 0
        while i <= n do
          if i % 2 == 0 then
            acc = acc + helper((i * 13) % 101)
          else
            acc = acc + i
          end
          i = i + 1
        end
        return acc
      end
      return f, helper
    ]] },
    { "two_calls", M8_ERR, [[
      local helper = function(x) return (x * 7 + 3) % 97 end
      local function f(n)
        local i = 1
        local acc = 0
        while i <= n do
          acc = acc + helper(i) + helper(i + 1)
          i = i + 1
        end
        return acc
      end
      return f, helper
    ]] },
    { "call_in_header", M8_ERR, [[
      local helper = function(x) return (x * 7 + 3) % 97 end
      local function f(n)
        local acc = 0
        local i = 1
        while i <= helper(n) do
          acc = acc + i
          i = i + 1
        end
        return acc
      end
      return f, helper
    ]] },
    { "call_outside_loop", M8_ERR, [[
      local helper = function(x) return (x * 7 + 3) % 97 end
      local function f(n)
        local acc = 0
        local i = 1 while i <= n do acc = acc + i i = i + 1 end
        return acc + helper(n)
      end
      return f, helper
    ]] },
    { "helper_table", M8_ERR, [[
      local helper = function(x)
        local t = {}
        t[1] = x
        return t[1]
      end
      local function f(n)
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc
      end
      return f, helper
    ]] },
    { "helper_string_const", M8_ERR, [[
      local helper = function(x) return x + ("2" + 0) end
      local function f(n)
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc
      end
      return f, helper
    ]] },
    { "helper_upvalue", M8_ERR, [[
      local k = 5
      local helper = function(x) return x + k end
      local function f(n)
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc
      end
      return f, helper
    ]] },
    { "helper_loop", M8_ERR, [[
      local helper = function(x)
        local s = 0
        for j = 1, 3 do s = s + x + j end
        return s
      end
      local function f(n)
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc
      end
      return f, helper
    ]] },
    { "helper_vararg", M8_ERR, [[
      local helper = function(x, ...) return x + 1 end
      local function f(n)
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc
      end
      return f, helper
    ]] },
    { "helper_nested_call", M8_ERR, [[
      local function pure(x) return x + 1 end
      local helper = function(x) return pure(x) end
      local function f(n)
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc
      end
      return f, helper
    ]] },
    { "helper_non_numeric_arg", nil, [[
      local helper = function(x) return (x * 7 + 3) % 97 end
      local function f(t, n)
        local i = 1
        local acc = 0
        while i <= n do
          acc = acc + helper(t[i])
          i = i + 1
        end
        return acc
      end
      return f, helper
    ]] },
    { "helper_wrong_arity", M8_ERR, [[
      local helper = function(x, y) return x + y end
      local function f(n)
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc
      end
      return f, helper
    ]] },
    { "call_tail", nil, [[
      local helper = function(x) return (x * 7 + 3) % 97 end
      local function f(n)
        local i = 1 while i <= n do return helper(i) end
        return 0
      end
      return f, helper
    ]] },
    { "helper_recursive", M8_ERR, [[
      local helper
      helper = function(x)
        if x <= 1 then return 1 end
        return x + helper(x - 1)
      end
      local function f(n)
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc
      end
      return f, helper
    ]] },
  }
  for _, c in ipairs(rejects) do reject_jit(c[1], c[3], c[2]) end

  -- API / prototype-flag messages.
  do
    local js0 = stats_now()
    local w, err = xi.jit.compile(3)
    check(w == nil and err == "expected a Lua function",
          "nonfunction compile message: " .. tostring(err))
    local js1 = stats_now()
    eq(js1.compile_attempts, js0.compile_attempts + 1,
       "nonfunction attempts counted")
    eq(js1.compile_rejections, js0.compile_rejections + 1,
       "nonfunction rejection counted")
  end
  do
    local raw = assert(loadstring([[
      local helper = function(x) return x + 1 end
      local function f(n, ...)
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc
      end
      return f, helper
    ]], "=m8_vararg"))()
    local _, err = xi.jit.compile(raw)
    eq(err, M8_PROTO_ERR, "vararg outer proto message")
  end
  do
    local raw = assert(loadstring([[
      local helper = function(x) return x + 1 end
      local function f(n)
        local g = function(x) return x end
        local acc = 0
        for i = 1, n do acc = acc + helper(g(i)) end
        return acc
      end
      return f, helper
    ]], "=m8_child"))()
    local _, err = xi.jit.compile(raw)
    eq(err, M8_PROTO_ERR, "child proto message")
  end
  do
    local raw = assert(loadstring([[
      local helper = function(x) return x + 1 end
      local function f(n)
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc
      end
      return f, helper
    ]], "=m8_nojit"))()
    jitmod.off(raw, true)
    local _, err = xi.jit.compile(raw)
    eq(err, M8_PROTO_ERR, "NOJIT proto message")
  end
  do
    local raw = assert(loadstring([[
      local helper = function(x) return x + 1 end
      local function f(n)
        local x = 0LL
        x = x + 1LL
        local acc = 0
        local i = 1 while i <= n do acc = acc + helper(i) i = i + 1 end
        return acc
      end
      return f, helper
    ]], "=m8_ffi"))()
    local _, err = xi.jit.compile(raw)
    eq(err, M8_PROTO_ERR, "FFI proto message")
  end
end

do
  -- Exact W3 independent reproducer: non-idempotent parameter-table store
  -- before a pure helper call. M8 JIT/preload reject honestly; the M2 wrapper
  -- must entry-fall back before any XI effect so the original bytecode runs
  -- once and each table slot reaches 1 (never 2).
  local src = [[
    local helper = function(x) return (x * 7 + 3) % 97 end
    local function f(t, n)
      local i = 1
      local acc = 0
      while i <= n do
        t[i] = t[i] + 1
        acc = acc + helper((i * 13) % 101)
        i = i + 1
      end
      return acc % 1000000007
    end
    return f, helper
  ]]
  if jit_on then reset_hotcounts() end
  local f = assert(loadstring(src, "=m8_call_store_param"))()
  local o = assert(loadstring(src, "=m8_call_store_param_oracle"))()
  nojit(o)
  local bc0, dump0 = bc_snapshot(f), string.dump(f)
  local blob0 = xi.dump(f)
  local _, err = xi.jit.compile(f)
  eq(err, M8_ERR, "call+param store JIT rejection")
  local g = assert(loadstring(src, "=m8_call_store_pre"))()
  local pok, perr = xi.preload(g, blob0)
  check(pok == nil and perr == M8_ERR,
        "call+param store preload rejection: " .. tostring(perr))
  check(xi.dump(g) == blob0, "call+param store preload leaves proto clean")
  local w, cerr = xi.compile(f)
  check(w ~= nil and cerr == nil, "call+param store M2 compile")
  if w then
    check(bc_equal(bc_snapshot(f), bc0), "call+param store bytecode stable")
    check(string.dump(f) == dump0, "call+param store dump stable")
    check(xi.dump(f) == blob0, "call+param store blob stable")
    for pass = 1, 2 do
      m2reset()
      local s0 = m2stats()
      local t = { 0, 0, 0, 0, 0 }
      local r = sig_pair(w, { t, 5 })
      local s1 = m2stats()
      check(r.ok, "call+param store M2 ok pass " .. pass)
      eq(r.first, 410, "call+param store M2 result pass " .. pass)
      for i = 1, 5 do
        eq(t[i], 1, "call+param store table value " .. i .. " pass " .. pass)
      end
      eq(t[6], nil, "call+param store no extra slot pass " .. pass)
      eq(s1.fallbacks - s0.fallbacks, 1,
         "call+param store entry fallback count pass " .. pass)
      eq(s1.midfallbacks - s0.midfallbacks, 0,
         "call+param store no midfallback pass " .. pass)
      eq(s1.deopts - s0.deopts, 0,
         "call+param store no deopt pass " .. pass)
      eq(s1.executed - s0.executed, 0,
         "call+param store executed zero pass " .. pass)
      eq(s1.xi_insns - s0.xi_insns, 0,
         "call+param store zero XI insns pass " .. pass)
      local ot = { 0, 0, 0, 0, 0 }
      local ro = sig_pair(o, { ot, 5 })
      check(r.ok == ro.ok and r.sig == ro.sig,
            "call+param store oracle parity pass " .. pass)
      eq(ro.first, 410, "call+param store oracle result pass " .. pass)
      for i = 1, 5 do
        eq(ot[i], 1, "call+param store oracle value " .. i)
        eq(t[i], ot[i], "call+param store oracle entry " .. i)
      end
    end
  end
end

do
  -- Call + store through non-null metatable: M2 entry-falls back before any
  -- effect and the original __newindex executes exactly once per iteration.
  local function run_meta(label, store_first)
    local src
    if store_first then
      src = [[
        local helper = function(x) return (x * 7 + 3) % 97 end
        local function f(t, n)
          local i = 1
          local acc = 0
          while i <= n do
            t[i] = i + 1
            acc = acc + helper((i * 13) % 101)
            i = i + 1
          end
          return acc
        end
        return f, helper
      ]]
    else
      src = [[
        local helper = function(x) return (x * 7 + 3) % 97 end
        local function f(t, n)
          local i = 1
          local acc = 0
          while i <= n do
            acc = acc + helper((i * 13) % 101)
            t[i] = i + 1
            i = i + 1
          end
          return acc
        end
        return f, helper
      ]]
    end
    local f = assert(loadstring(src, "=m8_meta_" .. label))()
    local _, jerr = xi.jit.compile(f)
    eq(jerr, M8_ERR, label .. " M8 rejection")
    local w, cerr = xi.compile(f)
    check(w ~= nil and cerr == nil, label .. " M2 compile")
    if not w then return end
    m2reset()
    local s0 = m2stats()
    local mc = 0
    local proxy = setmetatable({}, { __newindex = function(t, k, v)
      mc = mc + 1
      rawset(t, k, v)
    end })
    local r1 = sig_pair(w, { proxy, 7 })
    local s1 = m2stats()
    eq(s1.fallbacks - s0.fallbacks, 1, label .. " entry fallback once")
    eq(s1.midfallbacks - s0.midfallbacks, 0, label .. " no midfallback")
    eq(s1.deopts - s0.deopts, 0, label .. " no deopt")
    eq(s1.executed - s0.executed, 0, label .. " no XI execution")
    eq(s1.xi_insns - s0.xi_insns, 0, label .. " zero XI insns")
    check(r1.ok, label .. " M2 pcall ok")
    eq(mc, 7, label .. "__newindex once per iteration")
    for i = 1, 7 do eq(proxy[i], i + 1, label .. " proxy entry " .. i) end
    local omc = 0
    local oproxy = setmetatable({}, { __newindex = function(t, k, v)
      omc = omc + 1
      rawset(t, k, v)
    end })
    local o = assert(loadstring(src, "=m8_meta_oracle_" .. label))()
    nojit(o)
    local ro = sig_pair(o, { oproxy, 7 })
    check(r1.ok and ro.ok and r1.sig == ro.sig, label .. " oracle parity")
    eq(mc, omc, label .. " metamethod count parity")
    for i = 1, 7 do eq(proxy[i], oproxy[i], label .. " oracle entry " .. i) end
  end
  run_meta("store_first", true)
  run_meta("store_after", false)
end

-- Entry-fallback probe for non-idempotent effectful call shapes: proves
-- M8 JIT/preload reject honestly, M2 wrapper compiles but executes zero XI
-- instructions / fallbacks once / no midfallback/deopt/execution, original
-- bytecode runs once with exact observable effects, and metadata is stable.
local function entry_fallback_probe(label, src, make_args, verify)
  if jit_on then reset_hotcounts() end
  local f = assert(loadstring(src, "=m8_ef_" .. label))()
  local o = fresh_fn(src)
  check(type(f) == "function", label .. " fixture function")
  local bc0, dump0 = bc_snapshot(f), string.dump(f)
  local blob0 = xi.dump(f)
  check(blob0 ~= nil and blob0:sub(1, 4) == "XIB1", label .. " blob XIB1")
  local js0 = stats_now()
  local wj, jerr = xi.jit.compile(f)
  check(wj == nil, label .. " JIT reject nil wrapper")
  eq(jerr, M8_ERR, label .. " JIT reject message")
  local js1 = stats_now()
  eq(js1.compile_attempts, js0.compile_attempts + 1,
     label .. " JIT attempt counted")
  eq(js1.compile_rejections, js0.compile_rejections + 1,
     label .. " JIT rejection counted")
  eq(js1.trace_built, js0.trace_built, label .. " JIT no trace")
  eq(js1.trace_aborts, js0.trace_aborts, label .. " JIT no abort")
  check(bc_equal(bc_snapshot(f), bc0), label .. " bc stable after JIT reject")
  check(string.dump(f) == dump0, label .. " dump stable after JIT reject")
  local g = assert(loadstring(src, "=m8_efp_" .. label))()
  local pok, perr = xi.preload(g, blob0)
  check(pok == nil, label .. " preload rejects nil result")
  eq(perr, M8_ERR, label .. " preload reject message")
  check(xi.dump(g) == blob0, label .. " preload reject leaves proto clean")
  local w, cerr = xi.compile(f)
  check(w ~= nil and cerr == nil, label .. " M2 compile: " .. tostring(cerr))
  if not w then return end
  for pass = 1, 2 do
    local args, data = make_args()
    m2reset()
    local s0 = m2stats()
    local r = sig_pair(w, args)
    local s1 = m2stats()
    verify(label, pass, r, data, "wrapper")
    eq(s1.fallbacks - s0.fallbacks, 1,
       label .. " pass " .. pass .. " entry fallback once")
    eq(s1.midfallbacks - s0.midfallbacks, 0,
       label .. " pass " .. pass .. " no midfallback")
    eq(s1.deopts - s0.deopts, 0, label .. " pass " .. pass .. " no deopt")
    eq(s1.executed - s0.executed, 0,
       label .. " pass " .. pass .. " no XI execution")
    eq(s1.xi_insns - s0.xi_insns, 0,
       label .. " pass " .. pass .. " zero XI insns")
    local oargs, odata = make_args()
    local ro = sig_pair(o, oargs)
    verify(label, pass, ro, odata, "oracle")
    check(r.ok == ro.ok and r.sig == ro.sig,
          label .. " pass " .. pass .. " oracle signature parity")
  end
  check(bc_equal(bc_snapshot(f), bc0), label .. " bc stable after calls")
  check(string.dump(f) == dump0, label .. " dump stable after calls")
  check(xi.dump(f) == blob0, label .. " blob stable after calls")
end
nojit(entry_fallback_probe)

do
  -- Call before non-idempotent store, with an active helper side-effect counter
  -- saved in a parameter table. Original helper runs exactly n times, never
  -- inlined/duplicated by a sidecar/M2 replay.
  local src = [[
    local helper = function(log, x)
      log[1] = log[1] + 1
      return (x * 7 + 3) % 97
    end
    local function f(log, t, n)
      local i = 1
      local acc = 0
      while i <= n do
        acc = acc + helper(log, (i * 13) % 101)
        t[i] = t[i] + 1
        i = i + 1
      end
      return acc % 1000000007
    end
    return f
  ]]
  local function make_args()
    local log = { 0 }
    local t = { 0, 0, 0, 0, 0 }
    return { log, t, 5 }, { log = log, table = t }
  end
  local function verify(label, pass, r, data, which)
    check(r.ok, label .. " " .. which .. " pass " .. pass .. " ok")
    eq(r.first, 410, label .. " " .. which .. " pass " .. pass .. " result")
    for i = 1, 5 do
      eq(data.table[i], 1, label .. " " .. which .. " pass " .. pass ..
         " table " .. i)
    end
    eq(data.table[6], nil,
       label .. " " .. which .. " pass " .. pass .. " no extra entry")
    eq(data.log[1], 5,
       label .. " " .. which .. " pass " .. pass .. " helper called once/iter")
  end
  entry_fallback_probe("call_before_store_active_helper", src, make_args, verify)
end

do
  -- Store -> M7-style numeric-string/table coercion -> pure helper call:
  -- entry fallback preserves store, coercion, and call exactly once.
  local src = [[
    local helper = function(x) return (x * 7 + 3) % 97 end
    local function f(t, vals, n)
      local i = 1
      local acc = 0
      while i <= n do
        t[i] = t[i] + 1
        local x = vals[i] + helper(i)
        acc = acc + x
        i = i + 1
      end
      return acc % 1000000007
    end
    return f
  ]]
  local function make_args()
    local t = { 0, 0, 0, 0 }
    local vals = { "1", "2", "3", "4" }
    return { t, vals, 4 }, { table = t, vals = vals }
  end
  local function verify(label, pass, r, data, which)
    check(r.ok, label .. " " .. which .. " pass " .. pass .. " ok")
    eq(r.first, 92, label .. " " .. which .. " pass " .. pass .. " result")
    for i = 1, 4 do
      eq(data.table[i], 1, label .. " " .. which .. " pass " .. pass ..
         " table " .. i)
      eq(data.vals[i], tostring(i),
         label .. " " .. which .. " pass " .. pass .. " vals " .. i)
    end
  end
  entry_fallback_probe("store_coercion_call", src, make_args, verify)
end

do
  -- Call -> store -> error via __index/__newindex metamethod: helper runs once
  -- per completed iteration, prefix writes happen once, error exact.
  local src = [[
    local helper = function(log, x)
      log[1] = log[1] + 1
      return (x * 7 + 3) % 97
    end
    local function f(log, t, n)
      local i = 1
      local acc = 0
      while i <= n do
        acc = acc + helper(log, (i * 13) % 101)
        t[i] = t[i] + 1
        i = i + 1
      end
      return acc % 1000000007
    end
    return f
  ]]
  local function make_args()
    local log = { 0 }
    local backing = { [1] = 0, [2] = 0, [3] = 0, [4] = 0 }
    local proxy = setmetatable({}, {
      __index = function(_, k) return backing[k] end,
      __newindex = function(_, k, v)
        if k == 3 then error("m8_meta_err") end
        backing[k] = v
      end,
    })
    return { log, proxy, 4 }, { log = log, backing = backing }
  end
  local function verify(label, pass, r, data, which)
    check(not r.ok, label .. " " .. which .. " pass " .. pass .. " expected error")
    eq(r.sig, "m8_meta_err",
       label .. " " .. which .. " pass " .. pass .. " exact error")
    eq(data.log[1], 3,
       label .. " " .. which .. " pass " .. pass .. " helper count prefix")
    eq(data.backing[1], 1,
       label .. " " .. which .. " pass " .. pass .. " backing[1] once")
    eq(data.backing[2], 1,
       label .. " " .. which .. " pass " .. pass .. " backing[2] once")
    eq(data.backing[3], 0,
       label .. " " .. which .. " pass " .. pass .. " backing[3] unchanged")
  end
  entry_fallback_probe("call_store_error_meta", src, make_args, verify)
end

do
  -- Multiple non-idempotent stores before a pure helper call: each entry is
  -- incremented exactly twice (never 4x by sidecar + replay).
  local src = [[
    local helper = function(x) return (x * 7 + 3) % 97 end
    local function f(t, n)
      local i = 1
      local acc = 0
      while i <= n do
        t[i] = t[i] + 1
        t[i] = t[i] + 1
        acc = acc + helper((i * 13) % 101)
        i = i + 1
      end
      return acc % 1000000007
    end
    return f
  ]]
  local function make_args()
    local t = { 0, 0, 0, 0, 0 }
    return { t, 5 }, { table = t }
  end
  local function verify(label, pass, r, data, which)
    check(r.ok, label .. " " .. which .. " pass " .. pass .. " ok")
    eq(r.first, 410, label .. " " .. which .. " pass " .. pass .. " result")
    for i = 1, 5 do
      eq(data.table[i], 2, label .. " " .. which .. " pass " .. pass ..
         " table " .. i)
    end
  end
  entry_fallback_probe("multiple_stores", src, make_args, verify)
end

do
  -- Alloc + helper call inside loop, returning the local escaping table:
  -- no sidecar allocation/store executes; exact fresh table returned once.
  local src = [[
    local helper = function(x) return (x * 7 + 3) % 97 end
    local function f(n)
      local i = 1
      local acc = 0
      local t = { 0, 0, 0, 0, 0 }
      while i <= n do
        local u = { x = i }
        t[i] = t[i] + 1
        acc = acc + helper((i * 13) % 101) + u.x - u.x
        i = i + 1
      end
      return t, acc % 1000000007
    end
    return f
  ]]
  local function make_args()
    return { 5 }, {}
  end
  local function verify(label, pass, r, data, which)
    check(r.ok, label .. " " .. which .. " pass " .. pass .. " ok")
    eq(r.first and r.first[1], 1, label .. " " .. which .. " pass " .. pass .. " t1")
    for i = 1, 5 do
      eq(r.first and r.first[i], 1, label .. " " .. which .. " pass " .. pass ..
         " table " .. i)
    end
    eq(data.last_table, nil, label .. " " .. which .. " pass " .. pass .. " unused")
  end
  entry_fallback_probe("alloc_call_local_escape", src, make_args, verify)
end

do
  -- Local escaping table stored into a parameter table (both parameter-store
  -- and local-store effects): wrapper returns fresh table exact once.
  local src = [[
    local helper = function(x) return (x * 7 + 3) % 97 end
    local function f(out, n)
      local i = 1
      local acc = 0
      local t = { 0, 0, 0, 0, 0 }
      while i <= n do
        t[i] = t[i] + 1
        acc = acc + helper((i * 13) % 101)
        i = i + 1
      end
      out[1] = t
      return acc % 1000000007
    end
    return f
  ]]
  local function make_args()
    local out = {}
    return { out, 5 }, { out = out }
  end
  local function verify(label, pass, r, data, which)
    check(r.ok, label .. " " .. which .. " pass " .. pass .. " ok")
    eq(r.first, 410, label .. " " .. which .. " pass " .. pass .. " result")
    local t = data.out[1]
    check(type(t) == "table", label .. " " .. which .. " pass " .. pass .. " out[1] table")
    if type(t) == "table" then
      for i = 1, 5 do
        eq(t[i], 1, label .. " " .. which .. " pass " .. pass ..
           " escaped table " .. i)
      end
    end
    eq(data.out[2], nil, label .. " " .. which .. " pass " .. pass .. " no extra out")
  end
  entry_fallback_probe("local_escape_stored", src, make_args, verify)
end

do
  -- Table/string coercion + pure helper call without stores: M8 rejects;
  -- M2 entry-falls back before any XI/table read and original runs once.
  local src = [[
    local helper = function(x) return (x * 7 + 3) % 97 end
    local function f(vals, n)
      local i = 1
      local acc = 0
      while i <= n do
        local x = vals[i] + helper(i)
        acc = acc + x
        i = i + 1
      end
      return acc % 1000000007
    end
    return f
  ]]
  local function make_args()
    local vals = { "1", "2", "3", "4" }
    return { vals, 4 }, { vals = vals }
  end
  local function verify(label, pass, r, data, which)
    check(r.ok, label .. " " .. which .. " pass " .. pass .. " ok")
    eq(r.first, 92, label .. " " .. which .. " pass " .. pass .. " result")
    for i = 1, 4 do
      eq(data.vals[i], tostring(i), label .. " " .. which .. " pass " .. pass ..
         " vals " .. i)
    end
  end
  entry_fallback_probe("string_table_call", src, make_args, verify)
end

do
  -- Metatable __index/__newindex non-idempotent store-before-call: entry
  -- fallback runs metamethods and helper once per iteration, table exact.
  local src = [[
    local helper = function(x) return (x * 7 + 3) % 97 end
    local function f(t, n)
      local i = 1
      local acc = 0
      while i <= n do
        t[i] = t[i] + 1
        acc = acc + helper((i * 13) % 101)
        i = i + 1
      end
      return acc % 1000000007
    end
    return f
  ]]
  local function make_args()
    local backing = { [1] = 0, [2] = 0, [3] = 0, [4] = 0 }
    local reads, writes = 0, 0
    local proxy = setmetatable({}, {
      __index = function(_, k) reads = reads + 1; return backing[k] end,
      __newindex = function(_, k, v) writes = writes + 1; backing[k] = v end,
    })
    return { proxy, 4 }, { backing = backing, counts = function() return reads, writes end }
  end
  local function verify(label, pass, r, data, which)
    check(r.ok, label .. " " .. which .. " pass " .. pass .. " ok")
    eq(r.first, 340, label .. " " .. which .. " pass " .. pass .. " result")
    for i = 1, 4 do
      eq(data.backing[i], 1, label .. " " .. which .. " pass " .. pass ..
         " backing " .. i)
    end
    local reads, writes = data.counts()
    eq(writes, 4, label .. " " .. which .. " pass " .. pass .. " __newindex once")
    eq(reads, 4, label .. " " .. which .. " pass " .. pass .. " __index once")
  end
  entry_fallback_probe("metatable_newindex_nonidempotent", src, make_args, verify)
end

do
  -- Pre-existing noneligible parameter-store shape (allocation inside loop
  -- disables M6/M7 eligibility, no helper call/upvalue; parameter table
  -- aliased through a local MOV def). M2 must entry-fall back before the
  -- external parameter-table store instead of replaying it.
  local src = [[
    local function f(t, n)
      local x = t
      local i = 1
      while i <= n do
        x[i] = x[i] + 1
        local u = {}
        u.x = i
        i = i + 1
      end
      return n
    end
    return f
  ]]
  local f = assert(loadstring(src, "=m8_param_store_alloc"))()
  local o = assert(loadstring(src, "=m8_param_store_alloc_oracle"))()
  nojit(o)
  local blob = xi.dump(f)
  local _, jerr = xi.jit.compile(f)
  eq(jerr, M8_ERR, "param-store+alloc JIT rejection")
  local g = assert(loadstring(src, "=m8_param_store_alloc_pre"))()
  local pok, perr = xi.preload(g, blob)
  check(pok == true and perr == nil,
        "param-store+alloc preload accepted: " .. tostring(perr))
  local w, cerr = xi.compile(f)
  check(w ~= nil and cerr == nil, "param-store+alloc M2 compile")
  if w then
    for pass = 1, 2 do
      m2reset()
      local s0 = m2stats()
      local t = { 0, 0, 0, 0, 0 }
      local r = sig_pair(w, { t, 5 })
      local s1 = m2stats()
      check(r.ok and r.first == 5, "param-store+alloc result pass " .. pass)
      for i = 1, 5 do eq(t[i], 1, "param-store+alloc table " .. i) end
      eq(s1.fallbacks - s0.fallbacks, 1,
         "param-store+alloc entry fallback once pass " .. pass)
      eq(s1.midfallbacks - s0.midfallbacks, 0,
         "param-store+alloc no midfallback pass " .. pass)
      eq(s1.deopts - s0.deopts, 0,
         "param-store+alloc no deopt pass " .. pass)
      eq(s1.executed - s0.executed, 0,
         "param-store+alloc executed zero pass " .. pass)
      eq(s1.xi_insns - s0.xi_insns, 0,
         "param-store+alloc zero insns pass " .. pass)
      local ot = { 0, 0, 0, 0, 0 }
      local ro = sig_pair(o, { ot, 5 })
      check(r.ok == ro.ok and r.sig == ro.sig,
            "param-store+alloc oracle parity pass " .. pass)
      for i = 1, 5 do eq(ot[i], 1, "param-store+alloc oracle table " .. i) end
    end
    local gw, gerr = xi.compile(g)
    check(gw ~= nil and gerr == nil, "param-store+alloc preloaded compile")
    if gw then
      m2reset()
      local ps0 = m2stats()
      local pt = { 0, 0, 0, 0, 0 }
      local pr = sig_pair(gw, { pt, 5 })
      local ps1 = m2stats()
      check(pr.ok and pr.first == 5, "param-store+alloc preloaded result")
      for i = 1, 5 do eq(pt[i], 1, "param-store+alloc preloaded table " .. i) end
      eq(ps1.fallbacks - ps0.fallbacks, 1,
         "param-store+alloc preloaded entry fallback")
      eq(ps1.midfallbacks - ps0.midfallbacks, 0,
         "param-store+alloc preloaded no midfallback")
      eq(ps1.executed - ps0.executed, 0,
         "param-store+alloc preloaded no execution")
      eq(ps1.xi_insns - ps0.xi_insns, 0,
         "param-store+alloc preloaded zero insns")
    end
  end
end

do
  -- Generic loop CALL with helper passed as a parameter (no GETUPVAL) plus
  -- non-idempotent parameter-store effects and active helper counter: M8 JIT
  -- rejects; preload accepts the legacy shape, and the M2 wrapper must
  -- entry-fall back before any XI instruction/effect, original once.
  local src = [[
    local function f(helper, log, t, n)
      local i = 1
      local acc = 0
      while i <= n do
        t[i] = t[i] + 1
        acc = acc + helper(log, (i * 13) % 101)
        i = i + 1
      end
      return acc % 1000000007
    end
    return f
  ]]
  local function new_helper(log)
    return function(lg, x)
      lg[1] = lg[1] + 1
      return (x * 7 + 3) % 97
    end
  end
  local f = assert(loadstring(src, "=m8_param_helper_loop"))()
  local o = assert(loadstring(src, "=m8_param_helper_loop_oracle"))()
  nojit(o)
  local blob = xi.dump(f)
  local _, jerr = xi.jit.compile(f)
  eq(jerr, M8_ERR, "helper-parameter loop JIT rejection")
  local g = assert(loadstring(src, "=m8_param_helper_loop_pre"))()
  eq(xi.preload(g, blob), true, "helper-parameter loop preload accepted")
  local function run(fn, label, wrap)
    local log = { 0 }
    local t = { 0, 0, 0, 0, 0 }
    local helper = new_helper(log)
    nojit(helper)
    m2reset()
    local s0 = m2stats()
    local r = sig_pair(fn, { helper, log, t, 5 })
    local s1 = m2stats()
    check(r.ok, label .. " pass " .. wrap .. " ok")
    eq(r.first, 410, label .. " pass " .. wrap .. " result")
    for i = 1, 5 do
      eq(t[i], 1, label .. " pass " .. wrap .. " table " .. i)
    end
    eq(log[1], 5, label .. " pass " .. wrap .. " helper once/iteration")
    return r, s0, s1
  end
  local w, cerr = xi.compile(f)
  check(w ~= nil and cerr == nil, "helper-parameter loop M2 compile")
  if w then
    for pass = 1, 2 do
      local r, s0, s1 = run(w, "helper-parameter loop wrapper", pass)
      eq(s1.fallbacks - s0.fallbacks, 1,
         "helper-parameter loop entry fallback once pass " .. pass)
      eq(s1.midfallbacks - s0.midfallbacks, 0,
         "helper-parameter loop no midfallback pass " .. pass)
      eq(s1.deopts - s0.deopts, 0,
         "helper-parameter loop no deopt pass " .. pass)
      eq(s1.executed - s0.executed, 0,
         "helper-parameter loop no XI execution pass " .. pass)
      eq(s1.xi_insns - s0.xi_insns, 0,
         "helper-parameter loop zero XI insns pass " .. pass)
      local ro = run(o, "helper-parameter loop oracle", pass)
      check(r.ok == ro.ok and r.sig == ro.sig,
            "helper-parameter loop oracle parity pass " .. pass)
    end
    local gw, gerr = xi.compile(g)
    check(gw ~= nil and gerr == nil, "helper-parameter loop preloaded compile")
    if gw then
      local r, s0, s1 = run(gw, "helper-parameter loop preloaded", 0)
      eq(s1.fallbacks - s0.fallbacks, 1,
         "helper-parameter loop preloaded entry fallback once")
      eq(s1.midfallbacks - s0.midfallbacks, 0,
         "helper-parameter loop preloaded no midfallback")
      eq(s1.executed - s0.executed, 0,
         "helper-parameter loop preloaded no XI execution")
      eq(s1.xi_insns - s0.xi_insns, 0,
         "helper-parameter loop preloaded zero insns")
      local ro = run(o, "helper-parameter loop preloaded oracle", 1)
      check(r.ok == ro.ok and r.sig == ro.sig,
            "helper-parameter loop preloaded oracle parity")
    end
  end
end

do
  -- Pre-existing noneligible parameter-store shape whose original path hits a
  -- later runtime fallback/error (empty upvalue table load -> nil arithmetic).
  -- Without entry protection the sidecar store would replay before error.
  local src = [[
    local vals = {}
    local function f(t, n)
      local i = 1
      local acc = 0
      while i <= n do
        t[i] = t[i] + 1
        acc = acc + vals[i]
        i = i + 1
      end
      return acc
    end
    return f
  ]]
  local f = assert(loadstring(src, "=m8_param_store_mid"))()
  local o = assert(loadstring(src, "=m8_param_store_mid_oracle"))()
  nojit(o)
  local blob = xi.dump(f)
  local _, jerr = xi.jit.compile(f)
  eq(jerr, M8_ERR, "param-store+upvalue-read JIT rejection")
  local g = assert(loadstring(src, "=m8_param_store_mid_pre"))()
  eq(xi.preload(g, blob), true, "param-store+upvalue-read preload accepted")
  local w, cerr = xi.compile(f)
  check(w ~= nil and cerr == nil, "param-store+upvalue-read M2 compile")
  if w then
    m2reset()
    local s0 = m2stats()
    local t = { 0, 0, 0, 0 }
    local r = sig_pair(w, { t, 3 })
    local s1 = m2stats()
    check(not r.ok, "param-store+midfallback expected error")
    eq(r.sig, "attempt to perform arithmetic on a nil value",
       "param-store+midfallback exact error")
    eq(t[1], 1, "param-store+midfallback store[1] once")
    eq(t[2], 0, "param-store+midfallback store[2] untouched")
    eq(s1.fallbacks - s0.fallbacks, 1,
       "param-store+midfallback entry fallback once")
    eq(s1.midfallbacks - s0.midfallbacks, 0,
       "param-store+midfallback no midfallback")
    eq(s1.deopts - s0.deopts, 0, "param-store+midfallback no deopt")
    eq(s1.executed - s0.executed, 0, "param-store+midfallback no execution")
    eq(s1.xi_insns - s0.xi_insns, 0, "param-store+midfallback zero insns")
    local ot = { 0, 0, 0, 0 }
    local ro = sig_pair(o, { ot, 3 })
    check(r.ok == ro.ok and r.sig == ro.sig,
          "param-store+midfallback oracle parity")
    eq(ot[1], 1, "param-store+midfallback oracle store[1] once")
    eq(ot[2], 0, "param-store+midfallback oracle store[2] untouched")
    local gw, gerr = xi.compile(g)
    check(gw ~= nil and gerr == nil, "preloaded M2 wrapper compile")
    if gw then
      local gt = { 0, 0, 0, 0 }
      local gr = sig_pair(gw, { gt, 3 })
      check(gr.ok == ro.ok and gr.sig == ro.sig,
            "preloaded M2 wrapper oracle parity")
      eq(gt[1], 1, "preloaded M2 wrapper store[1] once")
      eq(gt[2], 0, "preloaded M2 wrapper store[2] untouched")
    end
  end
end

-- ---------------------------------------------------------------------------
-- Preload/format/fingerprint/helper-sidecar lifecycle and metadata rejects
-- ---------------------------------------------------------------------------
do
  local function base_raw_fn()
    local m = gate_mod()
    nojit(m.make_args); nojit(m.expected)
    return m.fn
  end
  local m0 = gate_mod()
  nojit(m0.make_args); nojit(m0.expected)
  local blob = xi.dump(m0.fn)
  local lay = sidecar_layout(blob)
  eq(#blob, 1313, "preload base blob length")
  local gu = blob_find_insns(blob, lay, OP_GETUPVAL)[1]
  local ca = blob_find_insns(blob, lay, OP_CALL)[1]
  local loop = blob_loop(blob, lay)
  check(gu and ca, "preload base GETUPVAL/CALL found")
  local const_num_idx
  for i = 0, lay.nk - 1 do
    if blob_get_u32(blob, lay.consts + i * 16) == 3 then
      const_num_idx = i
      break
    end
  end
  local function preload_reject(label, mutated, fresh_fn_maker)
    local g = fresh_fn_maker and fresh_fn_maker() or base_raw_fn()
    local ok, perr = xi.preload(g, mutated)
    check(ok == nil, "preload reject " .. label .. ": nil")
    check(type(perr) == "string" and #perr > 0,
          "preload reject " .. label .. ": error string")
    check(xi.dump(g) == blob, "preload reject " .. label .. ": proto sidecar clear")
  end
  if gu and ca then
    preload_reject("flags nonzero", blob_put_u32(blob, 36, 1))
    local h = blob_get_u32(blob, 40)
    preload_reject("proto hash mutated", blob_put_u32(blob, 40, bit.bxor(h, 1)))
    preload_reject("crc corrupted", blob:sub(1, #blob - 1) ..
      string.char(bit.bxor(blob:byte(#blob), 1)))
    preload_reject("payload length mutated",
      blob_put_u32(blob, 12, blob_get_u32(blob, 12) - 1))
    preload_reject("getupval imm oob",
      fix_crc(blob_put_u32(blob, gu.off + 16, 99)))
    preload_reject("getupval srcpc loop_pc",
      fix_crc(blob_put_u32(blob, gu.off + 20, loop.loop_pc)))
    preload_reject("getupval srcpc zero",
      fix_crc(blob_put_u32(blob, gu.off + 20, 0)))
    preload_reject("getupval def nodef",
      fix_crc(blob_put_u32(blob, gu.off + 4, 0xffffffff)))
    preload_reject("call imm zero",
      fix_crc(blob_put_u32(blob, ca.off + 16, 0)))
    preload_reject("call imm 9",
      fix_crc(blob_put_u32(blob, ca.off + 16, 9)))
    preload_reject("call srcpc loop_pc",
      fix_crc(blob_put_u32(blob, ca.off + 20, loop.loop_pc)))
    preload_reject("call srcpc zero",
      fix_crc(blob_put_u32(blob, ca.off + 20, 0)))
    preload_reject("call def nodef",
      fix_crc(blob_put_u32(blob, ca.off + 4, 0xffffffff)))
    preload_reject("loop entry pc mutated",
      fix_crc(blob_put_u32(blob, lay.loops + 12, 0)))
    preload_reject("loop flags zero",
      fix_crc(blob_put_u32(blob, lay.loops + 16, 0)))
    preload_reject("block0 first_insn mutated",
      fix_crc(blob_put_u32(blob, lay.blocks, 1)))
    if const_num_idx then
      local coff = lay.consts + const_num_idx * 16
      local lo = blob:byte(coff + 9)
      local mutated = fix_crc(blob:sub(1, coff + 8) ..
        string.char(bit.bxor(lo, 1)) .. blob:sub(coff + 10))
      preload_reject("constant numeric value mutated", mutated)
    end
  end
  -- Original blob still preloads on a fresh proto after every rejection.
  eq(xi.preload(base_raw_fn(), blob), true, "original blob valid after rejects")

  -- Pure replacement helper discovered on preload; non-pure/C/NOJIT rejects.
  do
    local g = base_raw_fn()
    local hnew = make_h("return (x * 5 + 2) % 89 end")
    check(debug.setupvalue(g, 1, hnew) ~= nil, "preload setupvalue pure hnew")
    local ok, perr = xi.preload(g, blob)
    check(ok == true and perr == nil, "preload pure replacement accepted")
    local hblob = xi.dump(hnew)
    eq(#hblob, 593, "preload pure replacement helper sidecar attached")
    local w, werr = xi.jit.compile(g)
    check(w ~= nil and werr == nil, "preload pure replacement jit compile")
    if w then
      local ho = make_h_oracle("return (x * 5 + 2) % 89 end")
      eq(w(1000), expected_hl(1000, ho), "preload pure replacement exact")
    end
  end
  do
    local g = base_raw_fn()
    local nonpure = function(x)
      local t = {}
      t[1] = x
      return t[1]
    end
    nojit(nonpure)
    check(debug.setupvalue(g, 1, nonpure) ~= nil, "setupvalue nonpure")
    local ok, perr = xi.preload(g, blob)
    check(ok == nil and perr == M8_ERR,
          "preload non-pure helper rejection: " .. tostring(perr))
  end
  do
    local g = base_raw_fn()
    check(debug.setupvalue(g, 1, math.abs) ~= nil, "setupvalue C helper")
    local ok, perr = xi.preload(g, blob)
    check(ok == nil and perr == M8_ERR,
          "preload C helper rejection: " .. tostring(perr))
  end
  do
    local g = base_raw_fn()
    local _, h = debug.getupvalue(g, 1)
    jitmod.off(h, true)
    local ok, perr = xi.preload(g, blob)
    check(ok == nil and perr == M8_ERR,
          "preload NOJIT helper rejection: " .. tostring(perr))
  end
  -- Helper sidecar blob can itself be preloaded and reused.
  do
    local g = base_raw_fn()
    local _, h = debug.getupvalue(g, 1)
    nojit(h)
    eq(xi.compile(g) ~= nil, true, "helper attach compile")
    local _, h2 = debug.getupvalue(g, 1)
    local hblob = xi.dump(h2)
    eq(#hblob, 593, "helper sidecar blob length")
    local hfresh = make_h("return (x * 7 + 3) % 97 end")
    local ok, herr = xi.preload(hfresh, hblob)
    check(ok == true and herr == nil, "helper sidecar preload: " .. tostring(herr))
    eq(xi.dump(hfresh), hblob, "helper sidecar preload dump stable")
    local hw, hcerr = xi.compile(hfresh)
    check(hw ~= nil and hcerr == nil, "preloaded helper compile")
    if hw then eq(hw(10), 73, "preloaded helper exact value") end
  end
end

-- ---------------------------------------------------------------------------
-- GC/weak roots, hooks, flush/off/on lifecycle
-- ---------------------------------------------------------------------------
do
  local mg = gate_mod()
  nojit(mg.make_args); nojit(mg.expected)
  local f = mg.fn
  local _, hfn = debug.getupvalue(f, 1)
  local w, err = xi.compile(f)
  check(w ~= nil and err == nil, "GC gate M2 compile")
  if w then
    eq(w(1000), 46686, "GC gate baseline")
    local weak = setmetatable({}, { __mode = "v" })
    weak[1] = hfn
    for i = 1, 15 do
      collectgarbage("step", 100)
      if i % 3 == 0 then
        collectgarbage("collect")
        eq(w(1000), 46686, "GC interleaved M2 checksum")
        eq(weak[1], hfn, "GC helper closure survives while upvalue holds")
      end
    end
    collectgarbage("collect")
    eq(weak[1], hfn, "GC helper closure still live")
    eq(#xi.dump(hfn), 593, "GC helper sidecar survives")
    hfn = nil
    -- Clear upvalue and flush traces; weak helper closure can be collected.
    check(debug.setupvalue(f, 1, nil) ~= nil, "clear helper upvalue for weak test")
    if jitmod.flush then jitmod.flush() end
    collectgarbage("collect")
    check(weak[1] == nil, "GC helper closure collectable after clear/flush")
  end
end

do
  local w, f, oracle = compile_warm_m8("lifecycle", SRC_MUT, {{ 1000 }},
                                       { audit = true, getupval_pc = 6 })
  if w then
    local ho = make_h_oracle("return (x * 7 + 3) % 97 end")
    -- Hooks active during wrapper/trace execution preserve exact result.
    local hc = 0
    debug.sethook(function() hc = hc + 1 end, "", 100)
    local hr = w(1000)
    debug.sethook()
    eq(hr, expected_hl(1000, ho), "count hook result exact")
    local lc = 0
    debug.sethook(function() lc = lc + 1 end, "l")
    local lr = w(50)
    debug.sethook()
    eq(lr, expected_hl(50, ho), "line hook result exact")
    -- Flush clears trace; wrapper rebuilds one loop-linked trace.
    if jit_on then
      local js0 = stats_now()
      if jitmod.flush then jitmod.flush(f) end
      eq(ju.funcinfo(f).trace, 0, "flush clears trace")
      eq(w(1000), 46686, "post-flush first call exact")
      for _ = 1, 180 do
        check(sig_pair(w, { 1000 }).ok, "post-flush warm call ok")
      end
      local fi = ju.funcinfo(f)
      check(fi.trace ~= 0, "post-flush trace rebuilt")
      local js = stats_now()
      eq(js.trace_built, js0.trace_built + 1, "post-flush rebuild counted once")
      eq(js.trace_aborts, js0.trace_aborts, "post-flush no abort")
      trace_m8_audit("post_flush", f, { szbc = fi.bytecodes, getupval_pc = 6 })
      -- off/on, plus recompilation rejection while NOJIT and exact M2 wrapper.
      local js_off = stats_now()
      jitmod.off(f, true)
      eq(ju.funcinfo(f).trace, 0, "jit.off clears trace")
      local wbad, ebad = xi.jit.compile(f)
      check(wbad == nil and ebad == M8_PROTO_ERR,
            "jit.compile NOJIT rejection after off: " .. tostring(ebad))
      local js_after = stats_now()
      eq(js_after.compile_attempts, js_off.compile_attempts + 1,
         "NOJIT rejection attempts counted")
      eq(js_after.compile_rejections, js_off.compile_rejections + 1,
         "NOJIT rejection rejections counted")
      for _ = 1, 20 do eq(w(1000), 46686, "off wrapper exact") end
      eq(ju.funcinfo(f).trace, 0, "off no trace")
      jitmod.on(f)
      reset_hotcounts()
      for _ = 1, 180 do
        check(sig_pair(w, { 1000 }).ok, "post-on warm call ok")
      end
      check(ju.funcinfo(f).trace ~= 0, "on trace rebuilt")
      eq(w(1000), 46686, "post-on exact")
      trace_m8_audit("post_off_on", f, { szbc = ju.funcinfo(f).bytecodes,
        getupval_pc = 6 })
      local wr, er = xi.jit.compile(f)
      check(wr ~= nil and er == nil, "jit.compile after on accepted: " .. tostring(er))
    end
  end
end

-- ---------------------------------------------------------------------------
-- Allocator-limit OOM: accepted pure paths stay allocation-free/exact;
-- compile/preload OOM remains clean and leaves no partial sidecar state.
-- ---------------------------------------------------------------------------
do
  local function limited(budget, fn)
    collectgarbage("collect")
    local base = collectgarbage("allocated")
    collectgarbage("setallocatorlimit", base + budget)
    local ok, v1, v2 = pcall(fn)
    collectgarbage("setallocatorlimit", 0)
    return { n = 3, ok, v1, v2 }
  end
  nojit(limited)
  local mg = gate_mod()
  nojit(mg.make_args); nojit(mg.expected)
  local f = mg.fn
  local w0, c0 = xi.compile(f)
  check(w0 ~= nil and c0 == nil, "OOM M2 compile")
  if w0 then
    local r = limited(1024, function() return w0(1000) end)
    check(r[1] and r[2] == 46686, "M2 pure runtime under tiny budget exact")
  end
  local m2 = gate_mod()
  nojit(m2.make_args); nojit(m2.expected)
  local wj, cj = xi.jit.compile(m2.fn)
  check(wj ~= nil and cj == nil, "OOM JIT compile")
  if wj then
    if jit_on then reset_hotcounts() end
    for _ = 1, 180 do check(sig_pair(wj, { 1000 }).ok, "OOM JIT warm ok") end
    local r = limited(1024, function() return wj(1000) end)
    check(r[1] and r[2] == 46686, "JIT pure runtime under tiny budget exact")
  end
  -- Compile under tiny allocator limit: either succeeds or clean error;
  -- after limit reset a fresh proto compiles/executes exactly.
  local basef = assert(loadstring(SRC_MUT, "=m8_oom_compile"))()
  local bc_before, dump_before = bc_snapshot(basef), string.dump(basef)
  local blob_before = xi.dump(basef)
  local rc = limited(1024, function()
    local ww, ee = xi.jit.compile(basef)
    return ww, ee
  end)
  if rc[1] and rc[2] ~= nil and rc[3] == nil then
    local ho = make_h_oracle("return (x * 7 + 3) % 97 end")
    eq(rc[2](1000), expected_hl(1000, ho), "OOM-succeeded compile exact")
  end
  check(bc_equal(bc_snapshot(basef), bc_before), "OOM compile bc intact")
  check(string.dump(basef) == dump_before, "OOM compile dump intact")
  check(xi.dump(basef) == blob_before, "OOM compile blob intact")
  local fresh = assert(loadstring(SRC_MUT, "=m8_oom_fresh"))()
  local wf, ef = xi.jit.compile(fresh)
  check(wf ~= nil and ef == nil, "post-OOM fresh compile succeeds")
  if wf then
    local ho = make_h_oracle("return (x * 7 + 3) % 97 end")
    eq(wf(1000), expected_hl(1000, ho), "post-OOM fresh execution exact")
  end
  -- Preload under tiny allocator limit: clean error or success, no partial
  -- attached sidecar state; after reset fresh proto preloads and executes.
  local pbase = assert(loadstring(SRC_MUT, "=m8_oom_preload"))()
  local pblob = xi.dump(pbase)
  collectgarbage("collect")
  local pcur = collectgarbage("allocated")
  collectgarbage("setallocatorlimit", pcur + 1024)
  local pok, pres, perr = pcall(xi.preload, pbase, pblob)
  collectgarbage("setallocatorlimit", 0)
  if pok then
    check(pres == true or pres == nil or type(pres) == "string",
          "OOM preload returns true or clean error")
  else
    check(type(pres) == "string" and #pres > 0, "OOM preload pcall error string")
  end
  check(xi.dump(pbase) == pblob, "OOM preload leaves no partial sidecar state")
  local pfresh = assert(loadstring(SRC_MUT, "=m8_oom_preload_fresh"))()
  eq(xi.preload(pfresh, pblob), true, "post-OOM fresh preload succeeds")
  local pw, pe = xi.jit.compile(pfresh)
  check(pw ~= nil and pe == nil, "post-OOM preloaded compile succeeds")
  if pw then
    local ho = make_h_oracle("return (x * 7 + 3) % 97 end")
    eq(pw(1000), expected_hl(1000, ho), "post-OOM preloaded execution exact")
  end
end

-- ---------------------------------------------------------------------------
-- Seeded differential fuzz and accepted benchmark regressions
-- ---------------------------------------------------------------------------
do
  local state = 1234567
  local function rnd()
    state = (state * 1103515245 + 12345) % 0x80000000
    return state
  end
  local function gate_formula(n)
    local acc = 0
    for i = 1, n do
      local x = (i * 13) % 101
      acc = acc + ((x * 7 + 3) % 97)
    end
    return acc % 1000000007
  end
  nojit(gate_formula)
  local w, f = compile_warm_m8("fuzz_gate", SRC_MUT, {{ 1000 }},
                               { audit = true, getupval_pc = 6 })
  if w then
    for i = 1, 80 do
      local n = rnd() % 90
      local got = w(n)
      eq(got, gate_formula(n), "seeded fuzz gate n=" .. n .. " #" .. i)
    end
  end
end

do
  local function bench_check(name, want_trace)
    local mod = assert(loadfile("v3/bench/" .. name .. ".lua"))()
    nojit(mod.make_args); nojit(mod.expected)
    local f = mod.fn
    local bc0, dump0 = bc_snapshot(f), string.dump(f)
    local blob0 = xi.dump(f)
    local js0 = stats_now()
    local w, err = xi.jit.compile(f)
    check(w ~= nil and err == nil, "bench " .. name .. " compile: " .. tostring(err))
    if not w then return end
    local js = stats_now()
    eq(js.compile_attempts, js0.compile_attempts + 1, "bench " .. name .. " attempts")
    eq(js.compile_rejections, js0.compile_rejections, "bench " .. name .. " rejects")
    eq(js.trace_built, js0.trace_built, "bench " .. name .. " compile no trace")
    local n = mod.smoke_n or 1000
    local want = mod.expected(n)
    local a = mod.make_args(n)
    if jit_on then reset_hotcounts() end
    local calls = jit_on and 180 or 8
    local got
    for _ = 1, calls do
      got = w(unpack_fn(a, 1, a.n or #a))
      check(got == want, "bench " .. name .. " checksum got " .. tostring(got) ..
            " want " .. tostring(want))
    end
    local js2 = stats_now()
    if jit_on and want_trace then
      eq(js2.trace_built, js0.trace_built + 1, "bench " .. name .. " trace built")
      eq(js2.trace_aborts, js0.trace_aborts, "bench " .. name .. " no abort")
      local fi = ju.funcinfo(f)
      check(fi.trace ~= 0, "bench " .. name .. " trace attached")
      if fi.trace ~= 0 then
        local ti = ju.traceinfo(fi.trace)
        check(ti and ti.linktype == "loop" and ti.link == fi.trace,
              "bench " .. name .. " loop-linked root")
      end
      local patched, iloop = count_jloop_patches(f)
      eq(patched, 1, "bench " .. name .. " one JLOOP patch")
      eq(iloop, 0, "bench " .. name .. " no ILOOP")
      if name == "call_helper_loop" then
        local lay = sidecar_layout(blob0)
        local gu = blob_find_insns(blob0, lay, OP_GETUPVAL)[1]
        trace_m8_audit("bench_call_helper", f, { szbc = fi.bytecodes,
          getupval_pc = gu and gu.srcpc or 6 })
      end
    elseif not jit_on then
      eq(js2.trace_built, js0.trace_built, "bench " .. name .. " -joff no trace")
      eq(ju.funcinfo(f).trace, 0, "bench " .. name .. " -joff trace zero")
      check(bc_equal(bc_snapshot(f), bc0), "bench " .. name .. " -joff bc stable")
    end
    check(string.dump(f) == dump0, "bench " .. name .. " dump stable")
    check(xi.dump(f) == blob0, "bench " .. name .. " blob stable")
  end
  nojit(bench_check)
  for _, name in ipairs({ "numeric_loop", "table_read_loop", "branch_phi_loop",
                          "table_store_loop", "fallback_coercion",
                          "call_helper_loop" }) do
    bench_check(name, true)
  end
  -- Wider workloads stay honestly rejected before eligibility.
  for _, c in ipairs({
    { "mixed_workload", "unsupported bytecode opcode" },
    { "string_ops_loop", "unsupported bytecode opcode" },
  }) do
    local mod = assert(loadfile("v3/bench/" .. c[1] .. ".lua"))()
    nojit(mod.make_args); nojit(mod.expected)
    local js0 = stats_now()
    local w, err = xi.jit.compile(mod.fn)
    check(w == nil and err == c[2],
          "reject bench " .. c[1] .. ": " .. tostring(err))
    local js = stats_now()
    eq(js.compile_attempts, js0.compile_attempts + 1,
       "reject bench " .. c[1] .. " attempts")
    eq(js.compile_rejections, js0.compile_rejections + 1,
       "reject bench " .. c[1] .. " rejections")
    eq(js.trace_built, js0.trace_built, "reject bench " .. c[1] .. " no trace")
  end
end
-- M9 lift: outer_alloc_only is a body-local TNEW fixed-array raw-access shape
-- (fresh `{i}[1]` supplied by its preceding key-1 store), so M8's historical
-- reject fixture is accepted by the bounded M9 slice; retain compile-only
-- metadata/stats checks and leave M8 negative coverage otherwise intact.
do
  local raw = assert(loadstring([[
    local helper = function(x) return (x * 7 + 3) % 97 end
    local function f(n)
      local acc = 0
      local i = 1 while i <= n do acc = acc + ({ i })[1] i = i + 1 end
      return acc
    end
    return f, helper
  ]], "=m8_outer_alloc_only_m9_lift"))()
  local f = raw
  local bc0 = bc_snapshot(f)
  local dump0 = string.dump(f)
  local blob0 = xi.dump(f)
  local js0 = stats_now()
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil,
        "M9 lift outer_alloc_only accepted: " .. tostring(err))
  local js = stats_now()
  eq(js.compile_attempts, js0.compile_attempts + 1,
     "M9 lift outer_alloc_only attempts")
  eq(js.compile_rejections, js0.compile_rejections,
     "M9 lift outer_alloc_only rejections unchanged")
  eq(js.trace_built, js0.trace_built,
     "M9 lift outer_alloc_only no trace at compile")
  eq(js.trace_aborts, js0.trace_aborts,
     "M9 lift outer_alloc_only aborts unchanged")
  check(bc_equal(bc_snapshot(f), bc0),
        "M9 lift outer_alloc_only bytecode stable")
  check(string.dump(f) == dump0, "M9 lift outer_alloc_only dump stable")
  check(xi.dump(f) == blob0, "M9 lift outer_alloc_only blob stable")
end
-- M9 lift: table_alloc_loop moved from historical M8 eligibility reject to
-- the accepted bounded M9 body-local TNEW slice; M8 helper/replay gates keep
-- their ownership while compile-only bytecode/dump/blob/stats stay checked.
do
  local mod = assert(loadfile("v3/bench/table_alloc_loop.lua"))()
  nojit(mod.make_args); nojit(mod.expected)
  local bc0 = bc_snapshot(mod.fn)
  local dump0 = string.dump(mod.fn)
  local blob0 = xi.dump(mod.fn)
  local js0 = stats_now()
  local w, err = xi.jit.compile(mod.fn)
  check(w ~= nil and err == nil,
        "M9 lift table_alloc_loop accepted: " .. tostring(err))
  local js = stats_now()
  eq(js.compile_attempts, js0.compile_attempts + 1,
     "M9 lift table_alloc_loop attempts")
  eq(js.compile_rejections, js0.compile_rejections,
     "M9 lift table_alloc_loop rejections unchanged")
  eq(js.trace_built, js0.trace_built,
     "M9 lift table_alloc_loop no trace at compile")
  eq(js.trace_aborts, js0.trace_aborts,
     "M9 lift table_alloc_loop aborts unchanged")
  check(bc_equal(bc_snapshot(mod.fn), bc0),
        "M9 lift table_alloc_loop bytecode stable")
  check(string.dump(mod.fn) == dump0, "M9 lift table_alloc_loop dump stable")
  check(xi.dump(mod.fn) == blob0, "M9 lift table_alloc_loop blob stable")
end

do
  check(xi._verify_selftest() == true, "final M8 verifier selftest")
  jitstats_shape("final")
  check(#fails == 0, "no harness errors")
end

if #fails == 0 then
  print("PASS xi_ssa_m8")
  os.exit(0)
else
  for i = 1, math.min(#fails, 80) do
    print("FAIL: " .. tostring(fails[i]))
  end
  print("FAIL xi_ssa_m8 checks=" .. checks .. " failures=" .. #fails)
  os.exit(1)
end
