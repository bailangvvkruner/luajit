-- Independent adversarial/differential harness for XI-SSA canonical preload/
-- serialization (XIB1) slice.
--
-- Pure Lua 5.1/LuaJIT syntax. Deterministic output; no timings. Does not
-- import the implementation's test as an oracle. Run via test/v3/run.sh in
-- default and -joff modes.
--
-- Protocol/evidence: v3/docs/XI_SSA_PRELOAD_PROOF.md.
-- Regression checks for the initial candidate defects D1/D2 (see proof):
--   D1: template-table fingerprint must hash canonical contents, independent
--       of internal asize/hmask/physical node layout (string.dump/load and
--       content-preserving capacity changes).
--   D2: verifier must reject unaccounted payload instructions (block-range
--       coverage required) when counts/layout/CRC are adjusted.
-- The harness fails nonzero when any check fails, including D1/D2 regressions.

local unpack_fn = unpack or table.unpack
local loadstring_fn = loadstring or function(s, n) return load(s, n) end

local ok_mod, xi = pcall(require, "jit.xi")
local ok_jutil, jutil = pcall(require, "jit.util")
local ok_bit, bit = pcall(require, "bit")
local ok_ffi, ffi = pcall(require, "ffi")

-- ---------------------------------------------------------------------------
-- Deterministic check runner
-- ---------------------------------------------------------------------------
local checks, failures = 0, 0
local printed_failures = 0
local MAX_FAILURES = 100

local function fmt(v)
  local tv = type(v)
  if tv == "number" then
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" end
    if v == -math.huge then return "-inf" end
    if v == 0 and 1 / v < 0 then return "-0" end
    return string.format("%.17g", v)
  elseif tv == "string" then
    return string.format("%q", v)
  elseif tv == "nil" or tv == "boolean" then
    return tostring(v)
  elseif tv == "function" then
    return "<function>"
  elseif tv == "table" then
    return "<table>"
  end
  return "<" .. tv .. ">"
end

local function value_eq(a, b, depth)
  if type(a) ~= type(b) then return false end
  local t = type(a)
  if t == "number" then
    if a ~= a then return b ~= b end
    if b ~= b then return false end
    if a == 0 and b == 0 then return (1 / a) == (1 / b) end
    return a == b
  elseif t == "string" or t == "boolean" or t == "nil" then
    return a == b
  elseif t == "table" then
    if rawequal(a, b) then return true end
    depth = (depth or 0) + 1
    if depth > 10 then return false end
    for k, v in pairs(a) do
      if not value_eq(v, b[k], depth) then return false end
    end
    for k in pairs(b) do
      if a[k] == nil and b[k] ~= nil then return false end
    end
    return true
  end
  return rawequal(a, b)
end

local function check(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    if printed_failures < MAX_FAILURES then
      printed_failures = printed_failures + 1
      print("FAIL " .. label)
    elseif printed_failures == MAX_FAILURES then
      printed_failures = printed_failures + 1
      print("FAIL ... additional failures suppressed")
    end
  end
  return cond
end

local function check_eq(a, b, label)
  local ok = value_eq(a, b)
  if not ok then
    check(false, label .. ": " .. fmt(a) .. " ~= " .. fmt(b))
  else
    check(true, label)
  end
  return ok
end

local function pack(...)
  return { n = select("#", ...), ... }
end

local function A(...)
  return { n = select("#", ...), ... }
end

local function run(f, args)
  args = args or { n = 0 }
  local p = pack(pcall(f, unpack_fn(args, 1, args.n)))
  if p[1] then
    local res = { n = p.n - 1 }
    for i = 2, p.n do res[i - 1] = p[i] end
    return { ok = true, res = res }
  end
  return { ok = false, err = p[2] }
end

local function results_equal(a, b)
  if a.ok ~= b.ok then
    return false, "ok " .. tostring(a.ok) .. " vs " .. tostring(b.ok)
  end
  if not a.ok then
    if value_eq(a.err, b.err) then return true end
    return false, "error " .. fmt(a.err) .. " vs " .. fmt(b.err)
  end
  if a.res.n ~= b.res.n then
    return false, "result count " .. a.res.n .. " vs " .. b.res.n
  end
  for i = 1, a.res.n do
    if not value_eq(a.res[i], b.res[i]) then
      return false, "result[" .. i .. "] " .. fmt(a.res[i]) ..
                       " vs " .. fmt(b.res[i])
    end
  end
  return true
end

local function check_results(label, expected, actual)
  local ok, why = results_equal(expected, actual)
  return check(ok, label .. (why and (": " .. why) or ""))
end

-- ---------------------------------------------------------------------------
-- Module/API availability
-- ---------------------------------------------------------------------------
if not ok_mod or type(xi) ~= "table" then
  print("FAIL xi_ssa_preload_diff: require('jit.xi') unavailable: " .. fmt(xi))
  print("FAIL xi_ssa_preload_diff checks=1 failures=1")
  os.exit(1)
end
if not ok_bit then
  print("FAIL xi_ssa_preload_diff: require('bit') unavailable: " .. fmt(bit))
  print("FAIL xi_ssa_preload_diff checks=1 failures=1")
  os.exit(1)
end

check(type(xi.compile) == "function", "API: xi.compile is function")
check(type(xi.stats) == "function", "API: xi.stats is function")
check(type(xi.statsreset) == "function", "API: xi.statsreset is function")
check(type(xi._verify_selftest) == "function", "API: selftest is function")
check(type(xi.dump) == "function", "API: xi.dump is function")
check(type(xi.preload) == "function", "API: xi.preload is function")

local function fresh(code)
  local chunk, err = loadstring_fn(code)
  if not chunk then
    check(false, "harness loadstring failed: " .. fmt(err))
    return nil
  end
  local ok, fn = pcall(chunk)
  if not ok or type(fn) ~= "function" then
    check(false, "harness chunk call failed: " .. fmt(fn))
    return nil
  end
  return fn
end

local function dump_ok(fn, label)
  local ok, blob, err = pcall(xi.dump, fn)
  if not check(ok, label .. ": xi.dump did not throw (" .. fmt(blob) .. ")") then
    return nil
  end
  if not check(type(blob) == "string" and #blob >= 48 and blob:sub(1, 4) == "XIB1",
               label .. ": xi.dump returns XIB1 string (got " .. fmt(blob) ..
               " err=" .. fmt(err) .. ")") then
    return nil
  end
  return blob
end

local function preload_ok(fn, blob, label)
  local ok, res, err = pcall(xi.preload, fn, blob)
  if not check(ok, label .. ": xi.preload did not throw (" .. fmt(res) .. ")") then
    return false
  end
  if not check(res == true,
               label .. ": xi.preload expected true (got " .. fmt(res) ..
               " err=" .. fmt(err) .. ")") then
    return false
  end
  return true
end

local function preload_reject(fn, blob, needle, label)
  local ok, res, err = pcall(xi.preload, fn, blob)
  if not check(ok, label .. ": xi.preload did not throw (" .. fmt(res) .. ")") then
    return false
  end
  if not check(res == nil and type(err) == "string",
               label .. ": expected nil,string reject (got " .. fmt(res) ..
               "," .. fmt(err) .. ")") then
    return false
  end
  if needle and not string.find(err, needle, 1, true) then
    check(false, label .. ": expected error containing " .. fmt(needle) ..
                 ", got " .. fmt(err))
    return false
  end
  check(true, label .. ": clean reject")
  return true
end

local function compile_ok(fn, label)
  local ok, w, err = pcall(xi.compile, fn)
  if not check(ok, label .. ": xi.compile did not throw (" .. fmt(w) .. ")") then
    return nil
  end
  if not check(type(w) == "function",
               label .. ": xi.compile returns wrapper (err=" .. fmt(err) .. ")") then
    return nil
  end
  return w
end

-- ---------------------------------------------------------------------------
-- Stats helpers
-- ---------------------------------------------------------------------------
local STAT_FIELDS = {
  "compiled", "rejected", "fallbacks", "executed", "xi_insns",
  "reused", "midfallbacks", "deopts",
}

local function stats_reset(label)
  local ok, err = pcall(xi.statsreset)
  check(ok, label .. ": statsreset did not throw (" .. fmt(err) .. ")")
end

local function stats_get(label)
  local ok, s = pcall(xi.stats)
  if not check(ok and type(s) == "table",
               label .. ": stats returns table (" .. fmt(s) .. ")") then
    return {}
  end
  local out = {}
  for _, k in ipairs(STAT_FIELDS) do out[k] = s[k] end
  return out
end

local function stats_shape(s, label)
  for _, k in ipairs(STAT_FIELDS) do
    local v = s[k]
    check(type(v) == "number", label .. ": stats." .. k .. " number")
    if type(v) == "number" then
      check(v == v and v ~= math.huge and v >= 0 and v == math.floor(v),
            label .. ": stats." .. k .. " finite nonnegative integer")
    end
  end
end

local function stats_zero(s, label)
  for _, k in ipairs(STAT_FIELDS) do
    check(s[k] == 0, label .. ": stats." .. k .. " zero (got " .. fmt(s[k]) .. ")")
  end
end

local function stat_eq(s, field, expected, label)
  check(s[field] == expected,
        label .. ": stats." .. field .. " expected " .. fmt(expected) ..
        " got " .. fmt(s[field]))
end

-- ---------------------------------------------------------------------------
-- Independent XIB1 format parser, CRC-32 and FNV-1a fingerprint helpers
-- ---------------------------------------------------------------------------
local LXIR_MAX = {
  blocks = 2048, insns = 32768, defs = 65536, phis = 16384,
  consts = 32768, phiargs = 131072, preds = 8192, bcins = 32768,
  opargs = 131072,
}
local XI_OP__MAX = 33 -- PARAM(0)..RET1(32), XI_OP__MAX=33

local function u32le(v)
  v = v % 4294967296
  return string.char(v % 256, math.floor(v / 256) % 256,
    math.floor(v / 65536) % 256, math.floor(v / 16777216) % 256)
end

local function get_u32(s, off)
  local a, b, c, d = string.byte(s, off + 1, off + 4)
  if not d then return nil end
  return a + b * 256 + c * 65536 + d * 16777216
end

local function put_u32(s, off, v)
  return s:sub(1, off) .. u32le(v) .. s:sub(off + 5)
end

local function get_u64_lo_hi(s, off)
  return get_u32(s, off), get_u32(s, off + 4)
end

local function crc32(s)
  local crc = 0xffffffff
  for i = 1, #s do
    crc = bit.bxor(crc, string.byte(s, i))
    for _ = 1, 8 do
      local lsb = bit.band(crc, 1)
      crc = bit.rshift(crc, 1)
      if lsb ~= 0 then crc = bit.bxor(crc, 0xedb88320) end
    end
  end
  crc = bit.bxor(crc, 0xffffffff)
  if crc < 0 then crc = crc + 4294967296 end
  return crc
end

local function fix_crc(blob)
  return put_u32(blob, 16, crc32(blob:sub(49)))
end

local function parse_blob(blob)
  if type(blob) ~= "string" then return nil, "not a string" end
  if #blob < 48 then return nil, "short header" end
  local P = 48
  local plen = get_u32(blob, 12)
  if plen ~= #blob - P then return nil, "length mismatch" end
  if plen < 44 then return nil, "short payload" end
  local h = {
    magic = blob:sub(1, 4),
    format = get_u32(blob, 4),
    version = get_u32(blob, 8),
    payload_len = plen,
    crc = get_u32(blob, 16),
    proto_sizebc = get_u32(blob, 20),
    proto_sizekgc = get_u32(blob, 24),
    numparams = get_u32(blob, 28),
    framesize = get_u32(blob, 32),
    flags = get_u32(blob, 36),
  }
  h.fp_lo, h.fp_hi = get_u64_lo_hi(blob, 40)
  local counts = {}
  for i = 0, 10 do counts[i] = get_u32(blob, P + i * 4) end
  local pos = P + 44
  local off = {}
  local function need(n, what)
    if pos + n > P + plen then return false, "truncated " .. what end
    return true
  end
  local function read_u32_array(n, what)
    local ok, err = need(n * 4, what)
    if not ok then return nil, err end
    local t = {}
    for i = 1, n do t[i] = get_u32(blob, pos + (i - 1) * 4) end
    pos = pos + n * 4
    return t
  end
  off.counts = P
  off.blocks = pos
  local nb = counts[1]
  if not need(nb * 44, "blocks") then return nil, "truncated blocks" end
  local blocks = {}
  for i = 1, nb do
    local base = pos + (i - 1) * 44
    local b = {}
    local names = { "first_insn", "ninsns", "first_phi", "nphis",
      "first_pred", "npreds", "succ0", "succ1", "succ_pred0",
      "succ_pred1", "nsucc" }
    for k = 1, 11 do b[names[k]] = get_u32(blob, base + (k - 1) * 4) end
    b._base = base
    blocks[i] = b
  end
  pos = pos + nb * 44
  off.insns = pos
  local ni = counts[2]
  if not need(ni * 28, "insns") then return nil, "truncated insns" end
  local insns = {}
  for i = 1, ni do
    local base = pos + (i - 1) * 28
    local inb = {}
    local names = { "op", "def", "a", "b", "imm", "srcpc", "line" }
    for k = 1, 7 do inb[names[k]] = get_u32(blob, base + (k - 1) * 4) end
    inb._base = base
    insns[i] = inb
  end
  pos = pos + ni * 28
  off.phis = pos
  local np = counts[3]
  if not need(np * 16, "phis") then return nil, "truncated phis" end
  local phis = {}
  for i = 1, np do
    local base = pos + (i - 1) * 16
    local ph = {}
    local names = { "def", "arg_first", "nargs", "slot" }
    for k = 1, 4 do ph[names[k]] = get_u32(blob, base + (k - 1) * 4) end
    ph._base = base
    phis[i] = ph
  end
  pos = pos + np * 16
  off.phiargs = pos
  local na = counts[4]
  local phiargs, err = read_u32_array(na, "phiargs")
  if not phiargs then return nil, err end
  off.preds = pos
  local npr = counts[5]
  local preds, err2 = read_u32_array(npr, "preds")
  if not preds then return nil, err2 end
  off.consts = pos
  local nc = counts[6]
  if not need(nc * 16, "consts") then return nil, "truncated consts" end
  local consts = {}
  for i = 1, nc do
    local base = pos + (i - 1) * 16
    consts[i] = {
      tag = get_u32(blob, base),
      idx = get_u32(blob, base + 4),
      num_lo = get_u32(blob, base + 8),
      num_hi = get_u32(blob, base + 12),
      _base = base,
    }
  end
  pos = pos + nc * 16
  off.opargs = pos
  local no = counts[8]
  local opargs, err3 = read_u32_array(no, "opargs")
  if not opargs then return nil, err3 end
  off.paramreq = pos
  local npar = h.numparams
  if not need(npar, "paramreq") then return nil, "truncated paramreq" end
  local paramreq = {}
  for i = 1, npar do paramreq[i] = string.byte(blob, pos + i) end
  pos = pos + npar
  off.defslots = pos
  local nds = counts[9]
  if not need(nds * 8, "defslots") then return nil, "truncated defslots" end
  local defslots = {}
  for i = 1, nds do
    local base = pos + (i - 1) * 8
    defslots[i] = {
      slot = get_u32(blob, base),
      nslots = get_u32(blob, base + 4),
      _base = base,
    }
  end
  pos = pos + nds * 8
  off.loops = pos
  local nlp = counts[10]
  if not need(nlp * 20, "loops") then return nil, "truncated loops" end
  local loops = {}
  for i = 1, nlp do
    local base = pos + (i - 1) * 20
    loops[i] = {
      header = get_u32(blob, base),
      latch = get_u32(blob, base + 4),
      loop_pc = get_u32(blob, base + 8),
      entry_pc = get_u32(blob, base + 12),
      flags = get_u32(blob, base + 16),
      _base = base,
    }
  end
  pos = pos + nlp * 20
  if pos ~= P + plen then return nil, "trailing payload bytes" end
  return {
    header = h,
    counts = counts,
    blocks = blocks,
    insns = insns,
    phis = phis,
    phiargs = phiargs,
    preds = preds,
    consts = consts,
    opargs = opargs,
    paramreq = paramreq,
    defslots = defslots,
    loops = loops,
    off = off,
    endpos = pos,
  }
end

-- Independent FNV-1a 64-bit (hi, lo) helpers; verified against known vector.
local function u32(x)
  x = x % 4294967296
  return x
end

local function fnv_init()
  return 0xcbf29ce4, 0x84222325
end

local function fnv_byte(hi, lo, b)
  lo = u32(bit.bxor(lo, b))
  local lp = lo * 0x1b3
  local hp = hi * 0x1b3 + lo * 0x100 + math.floor(lp / 4294967296)
  return u32(hp), u32(lp)
end

local function fnv_bytes(hi, lo, s)
  for i = 1, #s do
    hi, lo = fnv_byte(hi, lo, string.byte(s, i))
  end
  return hi, lo
end

local function fnv_u32(hi, lo, v)
  v = u32(v)
  for k = 0, 3 do
    hi, lo = fnv_byte(hi, lo, math.floor(v / (2 ^ (8 * k))) % 256)
  end
  return hi, lo
end

local function fnv_u64_bytes(hi, lo, bytes)
  for i = 1, 8 do
    hi, lo = fnv_byte(hi, lo, bytes[i])
  end
  return hi, lo
end

local function double_bytes(n)
  if not ok_ffi then return nil end
  local d = ffi.new("double[1]")
  local b = ffi.new("uint8_t[8]")
  d[0] = n
  ffi.copy(b, d, 8)
  local out = {}
  for i = 0, 7 do out[i + 1] = b[i] end
  return out
end

local function independent_fingerprint(fn)
  if not ok_jutil or type(jutil.funcinfo) ~= "function" then
    return nil, "jit.util unavailable"
  end
  if not ok_ffi then return nil, "ffi unavailable" end
  local info = jutil.funcinfo(fn)
  if info.isvararg or info.children then
    return nil, "unsupported proto flags"
  end
  local hi, lo = fnv_init()
  local function feed32(v) hi, lo = fnv_u32(hi, lo, v) end
  feed32(info.params)
  feed32(info.stackslots)
  feed32((info.children and 1 or 0) + (info.isvararg and 2 or 0))
  feed32(info.bytecodes)
  feed32(info.nconsts)
  feed32(info.gcconsts)
  feed32(info.upvalues)
  for pc = 0, info.bytecodes - 1 do
    local ins = jutil.funcbc(fn, pc)
    if type(ins) ~= "number" then return nil, "funcbc failed" end
    if ins < 0 then ins = ins + 4294967296 end
    feed32(ins)
  end
  -- Dual-number builds (currently ARM64) keep integral constants as
  -- TValue/int and hash them with tag 3 + int32; single-number builds
  -- (x86-64 GC64) hash all numeric constants with tag 4 + double bits.
  local dualnum = jit and jit.arch == "arm64"
  for i = 0, info.nconsts - 1 do
    local v = jutil.funck(fn, i)
    if type(v) ~= "number" then return nil, "non-number knum" end
    if dualnum and v >= -2147483648 and v <= 2147483647 and
       v == math.floor(v) then
      feed32(3) -- XI_C_INT tag in xih_tvalue
      feed32(v)
    else
      feed32(4) -- single-number build: XI_C_NUM tag in xih_tvalue
      local bytes = double_bytes(v)
      if not bytes then return nil, "ffi failed" end
      hi, lo = fnv_u64_bytes(hi, lo, bytes)
    end
  end
  for i = 0, info.gcconsts - 1 do
    local v = jutil.funck(fn, -(i + 1))
    local tv = type(v)
    if tv == "string" then
      feed32(5)
      feed32(#v)
      hi, lo = fnv_bytes(hi, lo, v)
    elseif tv == "table" then
      return nil, "table constant"
    else
      return nil, "unsupported gc const " .. tv
    end
  end
  return hi, lo
end

-- Validate a serialized blob against format/layout/CRC and prototype metadata.
local function validate_blob(blob, fn, label)
  local p, perr = parse_blob(blob)
  if not check(p ~= nil, label .. ": independent parse (" .. fmt(perr) .. ")") then
    return nil
  end
  local h = p.header
  local c = p.counts
  check(h.magic == "XIB1", label .. ": magic XIB1")
  check(h.format == 2, label .. ": format 2")
  check(h.version == 4, label .. ": LXIR version 4")
  check(h.flags == 0, label .. ": flags 0")
  check(h.payload_len == #blob - 48, label .. ": payload length exact")
  local payload = blob:sub(49)
  check(crc32(payload) == h.crc, label .. ": independent CRC-32 matches header")
  check(p.endpos == #blob, label .. ": no trailing bytes / exact layout")
  check(c[0] == 0, label .. ": entry block 0")
  check(c[1] >= 1 and c[1] <= LXIR_MAX.blocks, label .. ": nblocks in limits")
  check(c[2] <= LXIR_MAX.insns, label .. ": ninsns in limits")
  check(c[3] <= LXIR_MAX.phis, label .. ": nphis in limits")
  check(c[4] <= LXIR_MAX.phiargs, label .. ": nphiargs in limits")
  check(c[5] <= LXIR_MAX.preds, label .. ": npreds in limits")
  check(c[6] <= LXIR_MAX.consts, label .. ": nconsts in limits")
  check(c[7] <= LXIR_MAX.defs, label .. ": ndefs in limits")
  check(c[8] <= LXIR_MAX.opargs, label .. ": nopargs in limits")
  check(c[9] == c[7], label .. ": ndefslots == ndefs")
  check(c[10] <= 4096, label .. ": nloops in limits")
  check(c[5] <= c[1] * 2, label .. ": npreds <= 2*nblocks")
  local info = ok_jutil and jutil.funcinfo(fn) or nil
  if info then
    check(h.proto_sizebc == info.bytecodes, label .. ": header sizebc matches proto")
    check(h.proto_sizekgc == info.gcconsts, label .. ": header sizekgc matches proto")
    check(h.numparams == info.params, label .. ": header numparams matches proto")
    check(h.framesize == info.stackslots, label .. ": header framesize matches proto")
  end
  -- Canonical block/insn layout checks for serializer-produced blobs.
  local expect_insn, expect_phi, expect_pred = 0, 0, 0
  local block_ok = true
  for i = 1, c[1] do
    local b = p.blocks[i]
    if b.first_insn ~= expect_insn or b.ninsns < 1 then block_ok = false end
    expect_insn = expect_insn + b.ninsns
    if b.first_phi ~= expect_phi then block_ok = false end
    expect_phi = expect_phi + b.nphis
    if b.first_pred ~= expect_pred then block_ok = false end
    expect_pred = expect_pred + b.npreds
    if b.nsucc > 2 then block_ok = false end
    for k = 0, b.nsucc - 1 do
      local s = (k == 0) and b.succ0 or b.succ1
      if s >= c[1] then block_ok = false end
    end
  end
  check(block_ok and expect_insn == c[2] and expect_phi == c[3] and
        expect_pred == c[5],
        label .. ": canonical block/insn/phi/pred coverage")
  local const_ok = true
  for i = 1, c[6] do
    local k = p.consts[i]
    if k.tag > 4 then const_ok = false end
    if k.tag == 4 then
      if k.idx >= h.proto_sizekgc then const_ok = false end
      if info and ok_jutil and type(jutil.funck(fn, -(k.idx + 1))) ~= "string" then
        const_ok = false
      end
    elseif k.idx ~= 0 then
      const_ok = false
    end
  end
  check(const_ok, label .. ": constant tags/indices valid")
  local preq_ok = true
  for i = 1, #p.paramreq do
    if p.paramreq[i] > 3 then preq_ok = false end
  end
  check(preq_ok, label .. ": paramreq bytes <=3")
  return p
end

-- ---------------------------------------------------------------------------
-- Baseline: selftest, stats shape/zero, CRC/FNV known vectors
-- ---------------------------------------------------------------------------
check(ok_jutil and type(jutil.funcinfo) == "function" and
      type(jutil.funcbc) == "function" and type(jutil.funck) == "function",
      "jit.util func* available for independent fingerprint audit")
check(ok_ffi, "ffi available for independent double-bit fingerprint audit")
check(crc32("123456789") == 0xCBF43926, "independent CRC-32 known vector")
check(crc32("") == 0, "independent CRC-32 empty vector")
do
  local hi, lo = fnv_init()
  hi, lo = fnv_bytes(hi, lo, "a")
  check(hi == 0xaf63dc4c and lo == 0x8601ec8c,
        "independent FNV-1a 64 known vector 'a'")
end
do
  local ok, res = pcall(xi._verify_selftest)
  check(ok and res == true, "verifier selftest returns true")
end
stats_reset("baseline")
local base_stats = stats_get("baseline")
stats_shape(base_stats, "baseline")
stats_zero(base_stats, "baseline")

-- ---------------------------------------------------------------------------
-- 1. API/contract, deterministic blobs, stats, attachment, invalid args
-- ---------------------------------------------------------------------------
do
  local code = "return function(a, b) return a + b * 2 end"
  local f1, f2 = fresh(code), fresh(code)
  stats_reset("dump start")
  local b1 = dump_ok(f1, "dump f1")
  local b2 = dump_ok(f2, "dump f2")
  check(b1 ~= nil and b1 == b2, "deterministic blob across fresh protos")
  local b1r = dump_ok(f1, "dump f1 repeated")
  check(b1r == b1, "deterministic repeated dump")
  stats_zero(stats_get("dump"), "dump stats")

  local p1 = validate_blob(b1, f1, "validate numeric blob")
  check(p1 ~= nil, "numeric blob parsed/validated")
  if p1 then
    local fhi, flo = independent_fingerprint(f1)
    check(fhi == p1.header.fp_hi and flo == p1.header.fp_lo,
          "independent FNV-1a prototype fingerprint matches header")
  end

  -- dump must not attach sidecar: compile after dump must compile fresh.
  stats_reset("compile after dump")
  local w0 = compile_ok(f1, "compile after dump")
  local st = stats_get("compile after dump")
  stat_eq(st, "compiled", 1, "compile after dump")
  stat_eq(st, "reused", 0, "compile after dump")
  stat_eq(st, "rejected", 0, "compile after dump")
  if w0 then check_eq(w0(2, 3), 8, "wrapper result after dump") end

  -- preload fresh proto, stats untouched until compile.
  local f3 = fresh(code)
  stats_reset("preload start")
  check(preload_ok(f3, b1, "preload f3"), "preload f3 accepted")
  stats_zero(stats_get("preload"), "preload stats")
  check(preload_ok(f3, b1, "preload idempotent"), "preload same blob idempotent")
  stats_zero(stats_get("preload idempotent"), "preload idempotent stats")
  local b3 = dump_ok(f3, "dump after preload")
  check(b3 == b1, "dump after preload equals original blob")
  stats_reset("compile preloaded")
  local w = compile_ok(f3, "compile preloaded")
  st = stats_get("compile preloaded")
  stat_eq(st, "compiled", 1, "compile preloaded")
  stat_eq(st, "reused", 1, "compile preloaded")
  stat_eq(st, "executed", 0, "compile preloaded")
  stat_eq(st, "rejected", 0, "compile preloaded")
  check_eq(w and w(2, 3), 8, "preloaded wrapper result")
  st = stats_get("execute preloaded")
  stat_eq(st, "executed", 1, "execute preloaded")
  stat_eq(st, "fallbacks", 0, "execute preloaded")
  stat_eq(st, "midfallbacks", 0, "execute preloaded")
  check(st.xi_insns > 0, "execute preloaded xi_insns > 0")

  -- second compile reuse.
  local w_again = compile_ok(f3, "second compile preloaded")
  st = stats_get("second compile preloaded")
  stat_eq(st, "compiled", 2, "second compile preloaded")
  stat_eq(st, "reused", 2, "second compile preloaded")

  -- different blob rejects preserving existing sidecar.
  local other = dump_ok(fresh("return function(a) return a + 1 end"),
                        "dump other")
  local before_dump = dump_ok(f3, "dump before different blob")
  stats_reset("different blob reject")
  preload_reject(f3, other, nil, "preload different blob attached")
  stats_zero(stats_get("different blob reject"), "different blob stats")
  check(dump_ok(f3, "dump after different blob") == before_dump,
        "different blob rejection preserves sidecar")
  check_eq(w and w(4, 5), 14, "wrapper works after different-blob reject")

  -- malformed blob on attached proto also rejects preserving sidecar.
  preload_reject(f3, "bad", nil, "malformed blob attached")
  check(dump_ok(f3, "dump after malformed attached") == before_dump,
        "malformed attached rejection preserves sidecar")

  -- failed preload on fresh proto leaves clean.
  local f4 = fresh(code)
  local bad = put_u32(b1, 16, (get_u32(b1, 16) + 1) % 4294967296)
  stats_reset("failed preload fresh")
  preload_reject(f4, bad, "checksum", "failed preload fresh")
  stats_zero(stats_get("failed preload fresh"), "failed preload stats")
  stats_reset("compile after failed preload")
  local w4 = compile_ok(f4, "compile after failed preload")
  st = stats_get("compile after failed preload")
  stat_eq(st, "compiled", 1, "compile after failed preload")
  stat_eq(st, "reused", 0, "compile after failed preload")
  stat_eq(st, "rejected", 0, "compile after failed preload")
  check_eq(w4 and w4(10, 20), 50, "clean compile after failed preload")
end

-- Invalid API args / unsupported functions.
do
  local code = "return function(a) return a + 1 end"
  local f = fresh(code)
  local blob = dump_ok(f, "dump for invalid API")
  local function bad_dump(label, ...)
    local ok, res, err = pcall(xi.dump, ...)
    check(ok, label .. ": xi.dump did not throw")
    check(res == nil and type(err) == "string",
          label .. ": expected nil,string (got " .. fmt(res) .. "," .. fmt(err) .. ")")
  end
  local function bad_preload(label, ...)
    local ok, res, err = pcall(xi.preload, ...)
    check(ok, label .. ": xi.preload did not throw")
    check(res == nil and type(err) == "string",
          label .. ": expected nil,string (got " .. fmt(res) .. "," .. fmt(err) .. ")")
  end
  stats_reset("invalid API")
  bad_dump("dump no args")
  bad_dump("dump nil", nil)
  bad_dump("dump number", 1)
  bad_dump("dump string", "x")
  bad_dump("dump table", {})
  bad_dump("dump boolean", true)
  bad_dump("dump C function", print)
  bad_dump("dump C math.sin", math.sin)
  bad_dump("dump callable table", setmetatable({}, { __call = function() end }))
  bad_dump("dump vararg", fresh("return function(...) return ... end"))
  bad_dump("dump named vararg", fresh("return function(a, ...) return a end"))
  bad_dump("dump child proto", fresh("return function(a) local function g() return a end return g end"))
  bad_dump("dump global read", fresh("return function(a) return _G end"))
  bad_dump("dump global write", fresh("return function(a) _G.x = a end"))
  bad_preload("preload no args")
  bad_preload("preload f only", f)
  bad_preload("preload nil blob", f, nil)
  bad_preload("preload number blob", f, 1)
  bad_preload("preload table blob", f, {})
  bad_preload("preload function blob", f, function() end)
  bad_preload("preload boolean blob", f, true)
  bad_preload("preload nonfunction fn", 1, blob)
  bad_preload("preload C fn", print, blob)
  bad_preload("preload callable table fn", setmetatable({}, { __call = function() end }), blob)
  bad_preload("preload vararg fn", fresh("return function(...) return ... end"), blob)
  stats_zero(stats_get("invalid API"), "invalid API stats")
end

-- ---------------------------------------------------------------------------
-- 2. Format/validation mutations
-- ---------------------------------------------------------------------------
do
  local code = [[
    return function(a, b, f)
      local t = {x = 1, y = 2}
      local i = 0
      while i < 2 do
        t.x = t.x + a
        i = i + 1
      end
      local z = 0
      if a < b then z = t.x else z = b end
      return z, (f(a, b))
    end
  ]]
  local f = fresh(code)
  local blob = dump_ok(f, "mutation base dump")
  local p = validate_blob(blob, f, "mutation base validate")
  if p then
    local function hm(off, val, label, needle)
      local g = fresh(code)
      local m = put_u32(blob, off, val)
      preload_reject(g, m, needle, label)
    end
    hm(0, 0x31424959, "header magic", "magic")
    hm(4, 1, "header format", "format")
    hm(8, 99, "header version", "version")
    hm(12, p.header.payload_len + 1, "header payload_len", "length")
    hm(16, (p.header.crc + 1) % 4294967296, "header crc", "checksum")
    hm(20, p.header.proto_sizebc + 1, "header sizebc", "metadata")
    hm(24, p.header.proto_sizekgc + 1, "header sizekgc", "metadata")
    hm(28, p.header.numparams + 1, "header numparams", "metadata")
    hm(32, p.header.framesize + 1, "header framesize", "metadata")
    hm(36, 1, "header flags", "flags")
    hm(40, (p.header.fp_lo + 1) % 4294967296, "header fp lo", "fingerprint")
    hm(44, (p.header.fp_hi + 1) % 4294967296, "header fp hi", "fingerprint")

    -- Truncations / trailing bytes.
    local function trunc_case(label, t)
      local g = fresh(code)
      preload_reject(g, t, nil, label)
    end
    trunc_case("empty blob", "")
    trunc_case("1-byte blob", blob:sub(1, 1))
    trunc_case("4-byte blob", blob:sub(1, 4))
    trunc_case("10-byte blob", blob:sub(1, 10))
    trunc_case("47-byte header", blob:sub(1, 47))
    trunc_case("48-byte no payload", blob:sub(1, 48))
    trunc_case("truncated payload byte", blob:sub(1, #blob - 1))
    trunc_case("trailing byte", blob .. "\0")
    -- Trailing byte with header length+CRC adjusted -> layout mismatch.
    do
      local g = fresh(code)
      local m = blob .. "\0"
      m = put_u32(m, 12, p.header.payload_len + 1)
      m = fix_crc(m)
      preload_reject(g, m, "layout", "trailing byte fixed len/crc")
    end
    -- Truncated payload with header length+CRC adjusted -> layout mismatch.
    do
      local g = fresh(code)
      local m = blob:sub(1, #blob - 1)
      m = put_u32(m, 12, p.header.payload_len - 1)
      m = fix_crc(m)
      preload_reject(g, m, nil, "truncated payload fixed len/crc")
    end

    -- Payload count mutations (valid CRC).
    local function pm(base_off, rel, val, label, needle)
      local g = fresh(code)
      local m = put_u32(blob, base_off + rel, val)
      m = fix_crc(m)
      preload_reject(g, m, needle, label)
    end
    local c = p.counts
    local co = p.off.counts
    pm(co, 0, c[1], "count entry out of range", "entry")
    pm(co, 4, 0, "count nblocks zero", "limits")
    pm(co, 4, 0xffffffff, "count nblocks huge", "limits")
    pm(co, 8, 0xffffffff, "count ninsns huge", "limits")
    pm(co, 8, c[2] + 1, "count ninsns mismatch", "layout")
    pm(co, 12, c[3] + 1, "count nphis mismatch", "layout")
    pm(co, 16, c[4] + 1, "count nphiargs mismatch", "layout")
    pm(co, 20, c[5] + 1, "count npreds mismatch", "layout")
    pm(co, 24, c[6] + 1, "count nconsts mismatch", "layout")
    pm(co, 28, c[7] + 1, "count ndefs +1", nil)
    pm(co, 28, 0, "count ndefs zero", nil)
    pm(co, 32, c[8] + 1, "count nopargs mismatch", "layout")

    -- Block fields mutations.
    local b1 = p.blocks[1]
    local bo = p.off.blocks
    local function bm(field, val, label, needle)
      local g = fresh(code)
      local rel = (field - 1) * 4
      local m = put_u32(blob, bo + rel, val)
      m = fix_crc(m)
      preload_reject(g, m, needle, label)
    end
    bm(1, c[2], "block first_insn out of range", "range")
    bm(2, 0, "block ninsns zero", "empty block")
    bm(3, c[3] + 1, "block first_phi out of range", "PHI range")
    bm(4, c[3] + 1, "block nphis out of range", nil)
    bm(5, c[5] + 1, "block first_pred out of range", "predecessor")
    bm(6, c[5] + 1, "block npreds out of range", "predecessor")
    bm(7, c[1], "block succ0 out of range", "successor")
    bm(9, 0xffffffff, "block succ_pred0 out of range", "pred")
    bm(11, 3, "block nsucc too many", "successor")
    -- Find a 2-successor block and mutate succ1 / duplicate / succ_pred1.
    local two_b = nil
    for i = 1, #p.blocks do if p.blocks[i].nsucc == 2 then two_b = i break end end
    if two_b then
      local b = p.blocks[two_b]
      local base = b._base
      local g = fresh(code)
      local m = put_u32(blob, base + 7 * 4, c[1])
      m = fix_crc(m)
      preload_reject(g, m, "successor", "block succ1 out of range")
      local gd = fresh(code)
      local md = put_u32(blob, base + 7 * 4, b.succ0)
      md = fix_crc(md)
      preload_reject(gd, md, "duplicate", "block duplicate successors")
      local gp = fresh(code)
      local mp = put_u32(blob, base + 9 * 4, 0xffffffff)
      mp = fix_crc(mp)
      preload_reject(gp, mp, "pred", "block succ_pred1 out of range")
      local g2 = fresh(code)
      local target = b.succ1
      local tnp = p.blocks[target + 1].npreds
      local m2 = put_u32(blob, base + 9 * 4, tnp)
      m2 = fix_crc(m2)
      preload_reject(g2, m2, nil, "block succ_pred1 index out of range")
    else
      check(false, "mutation base expected 2-successor branch block")
    end

    -- Instruction fields mutations: find suitable insns.
    local function find_insn(pred)
      for i = 1, #p.insns do if pred(p.insns[i]) then return i end end
      return nil
    end
    local io = p.off.insns
    local function im(idx, field, val, label, needle)
      local g = fresh(code)
      local m = put_u32(blob, io + (idx - 1) * 28 + (field - 1) * 4, val)
      m = fix_crc(m)
      preload_reject(g, m, needle, label)
    end
    im(1, 1, 0xffff, "insn op unknown", "opcode")
    local nonterm = find_insn(function(x)
      return x.op <= 23 or x.op == 26
    end)
    if nonterm then
      im(nonterm, 2, 0xffffffff, "insn def NODEF on def insn", "def")
    end
    local bin = find_insn(function(x)
      return (x.op >= 11 and x.op <= 15) or (x.op >= 17 and x.op <= 22)
    end)
    if bin then
      im(bin, 3, c[7], "insn a out of range", "operand")
      im(bin, 4, c[7], "insn b out of range", "operand")
    end
    local call = find_insn(function(x) return x.op == 25 end)
    if call then
      im(call, 4, 0xffffffff, "insn call b out of range", "CALL")
    end
    local consti = find_insn(function(x) return x.op == 1 end)
    if consti then
      im(consti, 5, c[6], "insn const imm out of range", "CONST")
    end
    local parami = find_insn(function(x) return x.op == 0 end)
    if parami then
      im(parami, 5, p.header.numparams,
         "insn param imm out of range", "PARAM")
    end
    im(1, 6, p.header.proto_sizebc, "insn srcpc out of range", "source map")
    -- line mutation is informational and accepted (documented observation).
    do
      local g = fresh(code)
      local m = put_u32(blob, io + 6 * 4, 0x7fffffff)
      m = fix_crc(m)
      check(preload_ok(g, m, "insn line mutation accepted"),
            "insn line mutation accepted cleanly")
      local w = compile_ok(g, "compile line-mutated preload")
      check_results("line-mutated preload execution",
        run(f, A(1, 2, function(x, y) return x + y end)),
        run(w, A(1, 2, function(x, y) return x + y end)))
    end

    -- Constant tag/index mutations (numeric constants on this base).
    if #p.consts > 0 then
      local k = p.consts[1]
      local g = fresh(code)
      local m = put_u32(blob, k._base, 5)
      m = fix_crc(m)
      preload_reject(g, m, "constant", "const tag 5")
      if k.tag ~= 4 then
        local g2 = fresh(code)
        local m2 = put_u32(blob, k._base + 4, 1)
        m2 = fix_crc(m2)
        preload_reject(g2, m2, "constant index", "non-str const idx nonzero")
      end
    else
      check(false, "mutation base expected constants")
    end

    -- opargs mutation.
    if #p.opargs > 0 then
      local g = fresh(code)
      local m = put_u32(blob, p.off.opargs, c[7])
      m = fix_crc(m)
      preload_reject(g, m, nil, "oparg out of range")
    else
      check(false, "mutation base expected opargs (CALL/RETN)")
    end

    -- paramreq mutation: find first guarded param; base params a,b are NUM.
    if #p.paramreq > 0 then
      local g = fresh(code)
      local m = blob:sub(1, p.off.paramreq) .. "\0" ..
                blob:sub(p.off.paramreq + 2)
      m = fix_crc(m)
      preload_reject(g, m, "parameter guard", "paramreq wrong guard bits")
    else
      check(false, "mutation base expected guarded parameters")
    end
  end
end

-- String constant mutations on a function with a string constant and table
-- GC constant (tag/index binding checks).
do
  local code = [[return function(a)
    if a == "x" then return 1 end
    local t = {1}
    return t[1]
  end]]
  local f = fresh(code)
  local blob = dump_ok(f, "string const base dump")
  local p = validate_blob(blob, f, "string const base validate")
  if p then
    local str_const
    for i = 1, #p.consts do
      if p.consts[i].tag == 4 then str_const = p.consts[i] break end
    end
    if str_const then
      local g = fresh(code)
      local m = put_u32(blob, str_const._base, 5)
      m = fix_crc(m)
      preload_reject(g, m, "constant", "string const tag 5")
      local g2 = fresh(code)
      local m2 = put_u32(blob, str_const._base + 4, p.header.proto_sizekgc)
      m2 = fix_crc(m2)
      preload_reject(g2, m2, "string constant", "string const idx out of range")
      -- Point at a non-string GC constant if one exists in this proto.
      local tab_idx
      for i = 0, p.header.proto_sizekgc - 1 do
        if type(jutil.funck(f, -(i + 1))) == "table" then tab_idx = i break end
      end
      if tab_idx then
        local g3 = fresh(code)
        local m3 = put_u32(blob, str_const._base + 4, tab_idx)
        m3 = fix_crc(m3)
        preload_reject(g3, m3, "string constant", "string const idx points to table")
      end
    else
      check(false, "string const base expected tag 4 constant")
    end
  end
end

-- Phi-specific mutations on loop function with PHIs.
do
  local code = [[
    return function(n)
      local s = 0
      local i = 0
      while i < n do
        s = s + i
        i = i + 1
      end
      return s
    end
  ]]
  local f = fresh(code)
  local blob = dump_ok(f, "phi base dump")
  local p = validate_blob(blob, f, "phi base validate")
  if p and p.counts[3] > 0 then
    local ph = p.phis[1]
    local function phm(rel, val, label, needle)
      local g = fresh(code)
      local m = put_u32(blob, ph._base + rel, val)
      m = fix_crc(m)
      preload_reject(g, m, needle, label)
    end
    phm(0, p.counts[7], "phi def out of range", "PHI def")
    phm(4, p.counts[4], "phi arg_first out of range", "PHI args")
    phm(8, 0, "phi nargs zero", "PHI arity")
    phm(8, ph.nargs + 1, "phi nargs too large", "PHI")
    phm(12, p.header.framesize, "phi slot out of range", "PHI slot")
    if #p.phiargs > 0 then
      local g = fresh(code)
      local m = put_u32(blob, p.off.phiargs, p.counts[7])
      m = fix_crc(m)
      preload_reject(g, m, "PHI arg", "phiarg def out of range")
    end
  else
    check(false, "phi base expected nphis > 0")
  end
  if p and #p.preds > 0 then
    local g = fresh(code)
    local m = put_u32(blob, p.off.preds, p.counts[1])
    m = fix_crc(m)
    preload_reject(g, m, "pred", "pred block out of range")
  else
    check(false, "phi base expected npreds > 0")
  end
end

-- ---------------------------------------------------------------------------
-- 3. Prototype binding: positives and rejects
-- ---------------------------------------------------------------------------
do
  local function cross_reject(codeA, codeB, needle, label)
    local fa, fb = fresh(codeA), fresh(codeB)
    local blob = dump_ok(fa, label .. " dump A")
    if not blob then return end
    local g = fresh(codeB)
    preload_reject(g, blob, needle, label)
    -- Rejection leaves B clean.
    stats_reset(label .. " clean")
    local w = compile_ok(g, label .. " compile B after reject")
    local st = stats_get(label .. " clean")
    stat_eq(st, "reused", 0, label .. " clean")
    stat_eq(st, "compiled", 1, label .. " clean")
    stat_eq(st, "rejected", 0, label .. " clean")
    if w then
      -- Smoke B original equivalence on no-arg or simple call if possible.
    end
  end
  local function cross_accept(codeA, codeB, label)
    local fa, fb = fresh(codeA), fresh(codeB)
    local blob = dump_ok(fa, label .. " dump A")
    if not blob then return end
    check(preload_ok(fb, blob, label), label .. " accepted")
  end
  cross_accept("return function(a) return a + 1 end",
               "return function(a) return a + 1 end", "fresh same source")
  cross_reject("return function() return 1 end",
               "return function() return 2 end", "fingerprint", "numeric const 1 vs 2")
  cross_reject("return function() return 1.5 end",
               "return function() return 2.5 end", "fingerprint", "numeric const 1.5 vs 2.5")
  cross_reject("return function() return 1e999 end",
               "return function() return -1e999 end", "fingerprint", "inf vs -inf const")
  -- -0 vs +0: if parser emits distinct constants reject; if same canonical
  -- constant accept (single-number LuaJIT may normalize).
  do
    local fa = fresh("return function() return -0.0 end")
    local fb = fresh("return function() return 0.0 end")
    local ba, bb = dump_ok(fa, "dump -0"), dump_ok(fb, "dump +0")
    if ba ~= bb then
      preload_reject(fb, ba, nil, "numeric const -0 vs +0")
    else
      check(preload_ok(fb, ba, "numeric const -0/+0 same canonical"),
            "numeric const -0/+0 same canonical accepted")
    end
  end
  -- 1 vs 1.0 same-number-mode check.
  do
    local fa = fresh("return function() return 1 end")
    local fb = fresh("return function() return 1.0 end")
    local ba, bb = dump_ok(fa, "dump 1"), dump_ok(fb, "dump 1.0")
    if ba ~= bb then
      preload_reject(fb, ba, nil, "numeric const 1 vs 1.0")
    else
      check(preload_ok(fb, ba, "numeric const 1/1.0 same canonical"),
            "numeric const 1/1.0 same canonical accepted")
    end
  end
  cross_reject([[return function(a) if a == "x" then return 1 end return 0 end]],
               [[return function(a) if a == "y" then return 1 end return 0 end]],
               "fingerprint", "string const x vs y")
  cross_reject([[return function(a) if a == "a\000b" then return 1 end return 0 end]],
               [[return function(a) if a == "a\000c" then return 1 end return 0 end]],
               "fingerprint", "string const embedded NUL differ")
  cross_reject([[return function(a) if a == "a\000" then return 1 end return 0 end]],
               [[return function(a) if a == "a\000b" then return 1 end return 0 end]],
               "fingerprint", "string const length differ")
  cross_reject("return function(a) local t={1,2}; t[1]=a; return t[1]+t[2] end",
               "return function(a) local t={1,3}; t[1]=a; return t[1]+t[2] end",
               "fingerprint", "table template array value differ")
  cross_reject("return function(a) local t={1,2}; t[1]=a; return t[1]+t[2] end",
               "return function(a) local t={1,2,3}; t[1]=a; return t[1]+t[2] end",
               "fingerprint", "table template array size differ")
  cross_reject("return function(a) local t={x=1,y=2}; t.x=a; return t.x+t.y end",
               "return function(a) local t={x=1,y=3}; t.x=a; return t.x+t.y end",
               "fingerprint", "table template hash value differ")
  cross_reject("return function(a) local t={10,20,x=1,y=2}; t[1]=a; return t[1]+t.x end",
               "return function(a) local t={10,20,x=1,y=3}; t[1]=a; return t[1]+t.x end",
               "fingerprint", "table template mixed value differ")
  cross_reject("return function(a) local t={x=a,y=2,[1]=a+1}; return t.x+t.y+t[1] end",
               "return function(a) local t={x=a,y=3,[1]=a+1}; return t.x+t.y+t[1] end",
               "fingerprint", "table template nonconst marker differ")
  cross_reject("return function(a) local t={{1},{2}}; return t[1][1]+t[2][1] end",
               "return function(a) local t={{1},{3}}; return t[1][1]+t[2][1] end",
               "fingerprint", "nested table literal differ")
  cross_reject("return function(a,b) return a+b end",
               "return function(a,b) return a-b end",
               "fingerprint", "bytecode add vs sub")
  cross_reject("return function(a) return a end",
               "return function(a,b) return a end",
               nil, "different parameter count")
  cross_reject("return function(a) return a end",
               "return function(a) local x=a return x end",
               nil, "different bytecode/frame size")
  cross_reject("return function(a) return a end",
               "return function(a) local t={1}; return a end",
               nil, "different sizekgc")
  do
    local fa = fresh("return function(v) return function() return v end end")(1)
    local fb = fresh("return function(v,w) return function() return v+w end end")(1, 2)
    local ba = dump_ok(fa, "different upvalue dump")
    if ba then
      preload_reject(fb, ba, nil, "different upvalue count/bytecode")
    end
  end
  -- Debug line info differs only; fingerprint excludes it -> accept.
  do
    local fa = fresh("return function(a) return a + 1 end")
    local fb = fresh("\n\nreturn function(a) return a + 1 end")
    local ba = dump_ok(fa, "debug line A")
    if ba then
      check(preload_ok(fb, ba, "debug line difference accepted"),
            "debug line info excluded from fingerprint")
    end
  end
  -- jit.off flag excluded from fingerprint -> accept, same dump.
  do
    local fa = fresh("return function(a) return a + 1 end")
    local fb = fresh("return function(a) return a + 1 end")
    local ba = dump_ok(fa, "jitoff A")
    local jit = require("jit")
    if jit and jit.off then pcall(jit.off, fb) end
    check(preload_ok(fb, ba, "jit.off proto accepted"),
          "jit.off flag excluded from fingerprint")
    local bb = dump_ok(fb, "jitoff B dump")
    check(bb == ba, "jit.off dump equals default dump")
  end
  -- string.dump/load roundtrip for templates that should match.
  do
    local function rt(name, code, use_det)
      local f = fresh(code)
      local blob = dump_ok(f, name .. " dump")
      local dumped = string.dump(f, use_det and "d" or nil)
      local g = assert(loadstring_fn(dumped))
      local ok = preload_ok(g, blob, name .. " string.dump preload")
      if ok then
        local b2 = dump_ok(g, name .. " reload dump")
        check(b2 == blob, name .. " string.dump blob roundtrip byte-identical")
      end
    end
    rt("array2", "return function(a) local t={1,2}; t[1]=a; return t[1]+t[2] end", false)
    rt("hash2_det", "return function(a) local t={x=1,y=2}; t.x=a; return t.x+t.y end", true)
    rt("mixed_det", "return function(a) local t={10,20,x=1,y=2}; t[1]=a; return t[1]+t.x end", true)
    rt("nonconst_det", "return function(a) local t={x=a,y=2,[1]=a+1}; return t.x+t.y+t[1] end", true)
  end
  -- D1a: array template size 3 after string.dump/load (default and "d").
  do
    local code = "return function(a) local t = {1, 2, 3}; t[1] = a; return t[1] end"
    local f = fresh(code)
    local blob = dump_ok(f, "D1a dump")
    if blob then
      local gd = assert(loadstring_fn(string.dump(f)))
      local gdet = assert(loadstring_fn(string.dump(f, "d")))
      preload_ok(gd, blob, "D1a array3 default string.dump roundtrip")
      preload_ok(gdet, blob, "D1a array3 deterministic string.dump roundtrip")
    end
  end
  -- D1c: content-preserving template capacity mutation must not change
  -- fingerprint (canonical contents binding).
  do
    local code = "return function(a) local t = {x=1,y=2}; t.x=a; return t.x+t.y end"
    local f = fresh(code)
    local blob = dump_ok(f, "D1c fresh dump")
    local tmpl
    if ok_jutil then
      local info = jutil.funcinfo(f)
      for i = 0, info.gcconsts - 1 do
        local v = jutil.funck(f, -(i + 1))
        if type(v) == "table" then tmpl = v break end
      end
    end
    if tmpl and blob then
      tmpl.z = 3
      tmpl.z = nil
      local blob2 = dump_ok(f, "D1c mutated dump")
      check(blob2 == blob,
            "D1c content-preserving template capacity mutation keeps blob")
      local g = fresh(code)
      preload_ok(g, blob2, "D1c mutated blob preload fresh proto")
    else
      check(false, "D1c template not found via jit.util.funck")
    end
  end
  -- Template contents mutation after dump changes fingerprint (binding works).
  do
    local code = "return function(a) local t = {x=1,y=2}; t.x=a; return t.x+t.y end"
    local f = fresh(code)
    local blob = dump_ok(f, "tmpl mutate dump")
    local tmpl
    if ok_jutil then
      local info = jutil.funcinfo(f)
      for i = 0, info.gcconsts - 1 do
        local v = jutil.funck(f, -(i + 1))
        if type(v) == "table" then tmpl = v break end
      end
    end
    if tmpl and blob then
      tmpl.x = 99
      local blob2 = dump_ok(f, "tmpl mutate dump2")
      check(blob2 ~= blob, "template contents mutation changes fingerprint")
      local g = fresh(code)
      preload_reject(g, blob2, "fingerprint", "mutated-template blob rejected by fresh")
      local h = fresh(code)
      check(preload_ok(h, blob, "old blob accepted by fresh"),
            "old blob accepted by unmutated fresh proto")
    else
      check(false, "template mutation probe template not found")
    end
  end
end

-- ---------------------------------------------------------------------------
-- 4. D2: unaccounted/unreferenced payload instruction acceptance check
-- ---------------------------------------------------------------------------
do
  local code = "return function(a) return a + 1 end"
  local f = fresh(code)
  local blob = dump_ok(f, "D2 base dump")
  local p = parse_blob(blob)
  if p then
    local payload = blob:sub(49)
    local nb, ni = p.counts[1], p.counts[2]
    local pre_end = 44 + nb * 44 + ni * 28
    local pre = payload:sub(1, pre_end)
    local post = payload:sub(pre_end + 1)
    local extra = u32le(0xff) .. u32le(0) .. u32le(0) .. u32le(0) ..
                  u32le(0) .. u32le(0) .. u32le(0)
    local npayload = pre .. extra .. post
    npayload = put_u32(npayload, 8, ni + 1) -- payload ninsns count
    local m = put_u32(blob, 12, #npayload)
    m = fix_crc(m:sub(1, 48) .. npayload)
    local g = fresh(code)
    preload_reject(g, m, nil, "D2 unreferenced payload instruction")
    -- If rejected, ensure clean proto; if accepted (current defect), this
    -- check already failed and compile below is informational only.
  else
    check(false, "D2 base parse failed")
  end
end

-- ---------------------------------------------------------------------------
-- 5. Differential execution for accepted M2 shapes
-- ---------------------------------------------------------------------------
local NAN = 0 / 0
local INF = math.huge
local NINF = -math.huge
local NZ = -1 / math.huge

do
  local fixtures = {
    { name = "arith",
      code = [[return function(a,b)
        local x = a + b
        local y = a * b - x
        if a < b then y = y + 1 else y = y - 1 end
        return y, a == b
      end]],
      vectors = {
        A(2, 3), A(-4, 5), A(0, 0), A(1.5, -2.5), A(NAN, 1),
        A(INF, NINF), A(NZ, 0), A(1, 2, "extra", {}), A("2", 3), A(1),
      } },
    { name = "compare",
      code = [[return function(a,b)
        return a < b, a <= b, a > b, a >= b, a == b, a ~= b
      end]],
      vectors = { A(1, 2), A(2, 2), A(3, 1), A(NAN, 1), A(1, NAN),
                  A(NZ, 0), A(INF, INF), A(1, "2") } },
    { name = "bool_not",
      code = [[return function(a)
        local x = not a
        if a then return x, 1 else return x, 2 end
      end]],
      vectors = { A(0), A(false), A(nil), A(true), A({}), A(""), A(NAN) } },
    { name = "ret0", code = [[return function() return end]],
      vectors = { A(), A(1, 2, 3) } },
    { name = "ret1", code = [[return function(a) return a end]],
      vectors = { A(7), A(nil), A(false), A("s"), A({}) } },
    { name = "retn4",
      code = [[return function(a,b,c) return a+b, a-b, a*b, c end]],
      vectors = { A(1, 2, 3), A(0, 0, 0), A(-1, 2, -3), A(NAN, 1, 2),
                  A(1, 2), A(1, 2, 3, 4) } },
    { name = "retn_nil",
      code = [[return function(a) return a, nil, a + 1 end]],
      vectors = { A(5), A(NAN), A("x") } },
    { name = "tables",
      code = [[return function(a)
        local t = {x = 1, y = 2}
        t.x = a
        t.z = t.x + t.y
        local u = {10, 20, 30}
        u[2] = a
        return t.x, t.z, u[1] + u[2] + u[3]
      end]],
      vectors = { A(7), A(-2.5), A(0), A("x"), A({}) } },
    { name = "tdup_nonconst",
      code = [[return function(a)
        local t = {x = a, y = 2, [1] = a + 1}
        return t.x, t.y, t[1]
      end]],
      vectors = { A(5), A(0), A(-3) } },
    { name = "table_key_guard",
      code = [[return function(k)
        local t = {x = 1, [2] = 3}
        return t[k]
      end]],
      vectors = { A("x"), A(2), A("missing"), A({}), A(function() end), A(NZ) } },
    { name = "strings",
      code = [[return function(a)
        if a == "x" then return 1 end
        if a == "a\000b" then return 2 end
        if a == "" then return 3 end
        return 4
      end]],
      vectors = { A("x"), A("a\0b"), A("a\0c"), A(""), A("z"), A(1) } },
    { name = "loop",
      code = [[return function(n, acc)
        local i = 1
        while i <= n do
          acc = acc + i
          i = i + 1
        end
        return acc
      end]],
      vectors = { A(0, 10), A(1, 0), A(10, 0), A(100, 7), A(NAN, 3),
                  A("10", 1), A(3) } },
    { name = "loop_table",
      code = [[return function(n)
        local t = {0, 0, 0, 0}
        local i = 1
        while i <= n do
          t[i] = i * 2
          i = i + 1
        end
        return t[1] + t[2] + t[3] + t[4]
      end]],
      vectors = { A(0), A(1), A(4), A(6), A(-1) } },
  }

  for _, fx in ipairs(fixtures) do
    local f = fresh(fx.code)
    local blob = dump_ok(f, fx.name .. " dump")
    if blob then
      local g = fresh(fx.code)
      if preload_ok(g, blob, fx.name .. " preload") then
        local w = compile_ok(g, fx.name .. " compile")
        if w then
          for i, vec in ipairs(fx.vectors) do
            check_results(fx.name .. " vector " .. i, run(f, vec), run(w, vec))
          end
        end
      end
    end
  end
end

-- Upvalues, closure proto sharing, live table upvalue, calls/recursion.
do
  local factory = [[return function(v)
    return function(x) return v + x end
  end]]
  local f1 = fresh(factory)(10)
  local blob = dump_ok(f1, "upvalue dump")
  local f2 = fresh(factory)(99)
  if blob and preload_ok(f2, blob, "upvalue preload") then
    local w = compile_ok(f2, "upvalue compile")
    check_results("upvalue transfer result", run(f2, A(5)), run(w, A(5)))
    check_eq(w and w(5), 104, "upvalue live closure value")
    check_eq(f1(5), 15, "original upvalue closure untouched")
  end

  local tfactory = [[return function(t)
    return function(x) return t.v + x end
  end]]
  local tf1 = fresh(tfactory)({ v = 10 })
  local tblob = dump_ok(tf1, "upvalue table dump")
  local tab2 = { v = 99 }
  local tf2 = fresh(tfactory)(tab2)
  if tblob and preload_ok(tf2, tblob, "upvalue table preload") then
    local w = compile_ok(tf2, "upvalue table compile")
    check_eq(w and w(1), 100, "upvalue table live read")
    tab2.v = 50
    check_results("upvalue table mutation result", run(tf2, A(1)), run(w, A(1)))
    check_eq(w and w(1), 51, "upvalue table live mutation")
  end

  -- Shared proto two closures: preload attaches to shared proto; both work.
  local maker = [[return function(v)
    local function get(x) return v + x end
    return get
  end]]
  local m1 = fresh(maker)(3)
  local m2 = fresh(maker)(7)
  -- m1/m2 have distinct protos (fresh maker); test same factory chunk:
  local mk = fresh(maker)
  local c1, c2 = mk(3), mk(7)
  local cb = dump_ok(c1, "shared proto dump")
  if cb and preload_ok(c1, cb, "shared proto preload c1") then
    local w1 = compile_ok(c1, "shared proto compile c1")
    local w2 = compile_ok(c2, "shared proto compile c2")
    check_eq(w1 and w1(1), 4, "shared proto wrapper c1")
    check_eq(w2 and w2(1), 8, "shared proto wrapper c2 live upvalue")
    check(preload_ok(c2, cb, "shared proto idempotent c2"),
          "shared proto idempotent preload")
  end

  -- Nested strict XI call: preloaded caller + callee wrappers.
  local callee = fresh("return function(a,b) return a+b end")
  local caller = fresh("return function(f,a,b) return (f(a,b)) end")
  local cb2 = dump_ok(callee, "nested callee dump")
  local cb3 = dump_ok(caller, "nested caller dump")
  if cb2 and cb3 then
    local cg = fresh("return function(a,b) return a+b end")
    local cw = fresh("return function(f,a,b) return (f(a,b)) end")
    if preload_ok(cg, cb2, "nested callee preload") and
       preload_ok(cw, cb3, "nested caller preload") then
      local ccallee = compile_ok(cg, "nested callee compile")
      local wcaller = compile_ok(cw, "nested caller compile")
      if ccallee and wcaller then
        check_eq(wcaller(ccallee, 4, 5), 9, "preloaded strict nested XI call")
        check_results("nested plain Lua fallback",
          run(caller, A(callee, 4, 5)),
          run(wcaller, A(callee, 4, 5)))
        check_results("nested C fallback",
          run(caller, A(math.max, 4, 5)),
          run(wcaller, A(math.max, 4, 5)))
        check_results("nested nil target error",
          run(caller, A(nil, 4, 5)),
          run(wcaller, A(nil, 4, 5)))
      end
    end
  end

  -- Recursion via fixed parameter; wrapper passes itself for strict nested.
  local rec = fresh([[return function(f, n)
    if n <= 0 then return 0 end
    return n + (f(f, n - 1))
  end]])
  local rb = dump_ok(rec, "recursion dump")
  if rb then
    local rg = fresh([[return function(f, n)
      if n <= 0 then return 0 end
      return n + (f(f, n - 1))
    end]])
    if preload_ok(rg, rb, "recursion preload") then
      local rw = compile_ok(rg, "recursion compile")
      if rw then
        check_results("recursion original vs preloaded",
          run(rec, A(rec, 5)), run(rw, A(rw, 5)))
        check_eq(rw(rw, 5), 15, "recursion wrapper result")
      end
    end
  end
end

-- Stats: entry fallback and mid-run fallback on preloaded wrapper.
do
  local code = "return function(a, b) return a + b end"
  local f = fresh(code)
  local blob = dump_ok(f, "fallback stats dump")
  local g = fresh(code)
  if blob and preload_ok(g, blob, "fallback stats preload") then
    stats_reset("fallback stats")
    local w = compile_ok(g, "fallback stats compile")
    local st = stats_get("fallback stats compile")
    stat_eq(st, "compiled", 1, "fallback stats compile")
    stat_eq(st, "reused", 1, "fallback stats compile")
    check_results("entry fallback original", run(f, A(2, 3)), run(w, A(2, 3)))
    st = stats_get("entry fallback after accept")
    stat_eq(st, "executed", 1, "entry fallback after accept")
    stat_eq(st, "fallbacks", 0, "entry fallback after accept")
    local before = st.xi_insns
    check_results("entry fallback wrong type", run(f, A("x", 1)), run(w, A("x", 1)))
    st = stats_get("entry fallback after wrong type")
    stat_eq(st, "fallbacks", 1, "entry fallback wrong type")
    stat_eq(st, "executed", 1, "entry fallback wrong type")
    stat_eq(st, "xi_insns", before, "entry fallback wrong type xi_insns")
    stat_eq(st, "midfallbacks", 0, "entry fallback wrong type")
    check_results("entry fallback missing arg", run(f, A(1)), run(w, A(1)))
    st = stats_get("entry fallback after missing")
    stat_eq(st, "fallbacks", 2, "entry fallback missing")
    stat_eq(st, "executed", 1, "entry fallback missing")
  end

  local mcode = [[return function(k)
    local t = {x = 1}
    return t[k]
  end]]
  local mf = fresh(mcode)
  local mb = dump_ok(mf, "midfallback dump")
  local mg = fresh(mcode)
  if mb and preload_ok(mg, mb, "midfallback preload") then
    stats_reset("midfallback")
    local mw = compile_ok(mg, "midfallback compile")
    check_results("midfallback accepted", run(mf, A("x")), run(mw, A("x")))
    local st = stats_get("midfallback accepted")
    stat_eq(st, "executed", 1, "midfallback accepted")
    check_results("midfallback table key", run(mf, A({})), run(mw, A({})))
    st = stats_get("midfallback table key")
    stat_eq(st, "fallbacks", 1, "midfallback table key")
    stat_eq(st, "midfallbacks", 1, "midfallback table key")
    stat_eq(st, "deopts", 1, "midfallback table key")
    stat_eq(st, "executed", 1, "midfallback table key")
  end
end

-- string.dump carries no sidecar, jit.off preload, GC/lifecycle.
do
  local code = "return function(a) return a + 1 end"
  local f = fresh(code)
  local before = string.dump(f)
  local blob = dump_ok(f, "sidecar dump")
  if blob then
    check(preload_ok(f, blob, "sidecar preload"), "sidecar preload")
    local w = compile_ok(f, "sidecar compile")
    check_eq(w and w(41), 42, "sidecar wrapper result")
    local after = string.dump(f)
    check(before == after, "string.dump unchanged after preload+compile")
    local loaded = assert(loadstring_fn(after))
    stats_reset("loaded compile fresh")
    local lw = compile_ok(loaded, "loaded compile fresh")
    local st = stats_get("loaded compile fresh")
    stat_eq(st, "reused", 0, "loaded compile fresh")
    stat_eq(st, "compiled", 1, "loaded compile fresh")
    check_eq(lw and lw(10), 11, "loaded fresh wrapper result")
  end

  local jf = fresh(code)
  local jb = dump_ok(jf, "jitoff dump")
  local jg = fresh(code)
  local jit = require("jit")
  if jit and jit.off then pcall(jit.off, jg) end
  if jb and preload_ok(jg, jb, "jitoff preload") then
    local jw = compile_ok(jg, "jitoff compile")
    check_eq(jw and jw(41), 42, "jitoff preloaded wrapper result")
    check(dump_ok(jg, "jitoff dump2") == jb, "jitoff dump equals original blob")
  end

  -- GC/lifecycle: weak table clearing and repeated preload/compile.
  local weak = setmetatable({}, { __mode = "k" })
  do
    local wf = fresh(code)
    local wb = dump_ok(wf, "weak dump")
    if wb and preload_ok(wf, wb, "weak preload") then
      local ww = compile_ok(wf, "weak compile")
      check_eq(ww and ww(1), 2, "weak wrapper result")
      weak[ww] = true
      weak[wf] = true
      ww = nil
      wf = nil
    end
  end
  collectgarbage("collect")
  collectgarbage("collect")
  check(next(weak) == nil, "weak lifecycle: closure/proto collectable after drop")

  local stress_code = [[
    return function(a, b)
      local t = {x = a, y = b}
      t.z = t.x * t.y + 1
      if t.z > 10 then t.z = t.z - 3 end
      return t.z, t.x + t.y
    end
  ]]
  local sf = fresh(stress_code)
  local sb = dump_ok(sf, "gc stress dump")
  if sb then
    local ok_all = true
    for i = 1, 60 do
      local g = fresh(stress_code)
      local okp, res, err = pcall(xi.preload, g, sb)
      if not okp or res ~= true then ok_all = false break end
      local okc, w, cerr = pcall(xi.compile, g)
      if not okc or type(w) ~= "function" then ok_all = false break end
      local r = pack(pcall(w, i, i + 1))
      if not r[1] then ok_all = false break end
      if i % 10 == 0 then collectgarbage("collect") end
    end
    check(ok_all, "GC stress repeated preload/compile/execute")
  end
  collectgarbage("collect")
  local okst, resst = pcall(xi._verify_selftest)
  check(okst and resst == true, "selftest true after lifecycle stress")
end

-- ---------------------------------------------------------------------------
-- 6. Deterministic malformed/untrusted blob fuzz (no crash/hang)
-- ---------------------------------------------------------------------------
do
  local base_code = [[
    return function(a, b)
      local t = {x = a, y = b}
      if a < b then t.x = t.x + 1 else t.y = t.y - 1 end
      return t.x, t.y
    end
  ]]
  local f0 = fresh(base_code)
  local base = dump_ok(f0, "fuzz base dump")
  if base then
    local seed = 0x13579bdf
    local function rnd()
      seed = (seed * 1664525 + 1013904223) % 4294967296
      return seed
    end
    local ok_shape = true
    local accepted = 0
    for i = 1, 180 do
      local m
      local op = i % 9
      if op == 0 then
        -- single byte flip
        local pos = 1 + (rnd() % #base)
        local b = string.byte(base, pos)
        m = base:sub(1, pos - 1) .. string.char(bit.bxor(b, 1 + (rnd() % 255))) ..
            base:sub(pos + 1)
      elseif op == 1 then
        -- random u32 overwrite, no CRC fix
        local off = 4 * (rnd() % math.floor(#base / 4))
        m = put_u32(base, off, rnd())
      elseif op == 2 then
        -- random u32 overwrite in payload with CRC fix
        local payload_len = #base - 48
        local off = 48 + 4 * (rnd() % math.max(1, math.floor(payload_len / 4)))
        if off + 4 <= #base then
          m = fix_crc(put_u32(base, off, rnd()))
        else
          m = base
        end
      elseif op == 3 then
        -- truncation at random point
        local n = rnd() % (#base + 1)
        m = base:sub(1, n)
      elseif op == 4 then
        -- append random bytes
        local n = 1 + (rnd() % 8)
        local extra = {}
        for k = 1, n do extra[k] = string.char(rnd() % 256) end
        m = base .. table.concat(extra)
      elseif op == 5 then
        -- random payload tail bytes with length fixed and CRC fixed
        local extra = {}
        local n = 4
        for k = 1, n do extra[k] = string.char(rnd() % 256) end
        local payload = base:sub(49) .. table.concat(extra)
        m = put_u32(base, 12, #payload)
        m = fix_crc(m:sub(1, 48) .. payload)
      elseif op == 6 then
        -- corrupt header field
        local off = ({ 0, 4, 8, 12, 16, 20, 24, 28, 32, 36, 40, 44 })[1 + (rnd() % 12)]
        m = put_u32(base, off, rnd())
      elseif op == 7 then
        -- counts at max/limits with valid CRC
        local payload_off = 48 + 4 * (rnd() % 9)
        m = fix_crc(put_u32(base, payload_off, 0xffffffff))
      else
        -- arbitrary bytes with XIB1 magic
        local n = rnd() % 96
        local t = { "XIB1" }
        for k = 1, n do t[#t + 1] = string.char(rnd() % 256) end
        m = table.concat(t)
      end
      local g = fresh(base_code)
      local ok, res, err = pcall(xi.preload, g, m)
      if not ok or not (res == true or (res == nil and type(err) == "string")) then
        ok_shape = false
        break
      end
      if res == true then accepted = accepted + 1 end
    end
    check(ok_shape, "fuzz: all malformed mutations return true or nil,string")
    check(accepted <= 20, "fuzz: no runaway acceptance of random mutations")
    -- Large header counts and large zero blob rejection (bounded memory).
    local g2 = fresh(base_code)
    local huge = put_u32(base, 48 + 4, 0xffffffff)
    huge = fix_crc(huge)
    preload_reject(g2, huge, nil, "fuzz huge nblocks reject")
    local g3 = fresh(base_code)
    preload_reject(g3, "XIB1" .. string.rep("\0", 65532), nil,
                   "fuzz 64KB malformed blob reject")
  end
  local okst, resst = pcall(xi._verify_selftest)
  check(okst and resst == true, "selftest true after fuzz")
end

-- ---------------------------------------------------------------------------
-- Summary
-- ---------------------------------------------------------------------------
if failures == 0 then
  print(string.format("PASS xi_ssa_preload_diff checks=%d failures=0", checks))
  os.exit(0)
else
  print(string.format("FAIL xi_ssa_preload_diff checks=%d failures=%d",
                      checks, failures))
  os.exit(1)
end
