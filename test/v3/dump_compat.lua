-- Bytecode dump compatibility and malformed-dump negative test matrix.
-- Self-contained; prints the same PASS summary under default and -joff.
local bit = require("bit")

local BCDUMP_F_BE     = 0x01
local BCDUMP_F_STRIP  = 0x02
local BCDUMP_F_FFI    = 0x04
local BCDUMP_F_FR2    = 0x08
local BCDUMP_F_BITOP  = 0x10
local BCDUMP_F_EXT    = 0x20

local PROTO_VARARG = 0x02
local PROTO_DUMP_LEGACY_BITOP = 0x80

-- Opcode numbers from src/lj_bc.h (appended extended opcodes).
local BC_POW      = 37
local BC__MAX     = 107
local BC_IDIV     = 104
local BC_COMPOUND = 105
local BC_VARGT    = 106

local function eq(a, b, msg)
  if a ~= b then
    error((msg or "mismatch")..": "..tostring(a).." ~= "..tostring(b), 2)
  end
end

local function uleb_dec(s, pos)
  local v, mult = 0, 1
  for _ = 1, 5 do
    assert(pos <= #s, "truncated ULEB in test fixture")
    local b = s:byte(pos); pos = pos + 1
    v = v + (b % 128) * mult
    if b < 128 then return v, pos end
    mult = mult * 128
  end
  error("overlong ULEB in test fixture")
end

local function uleb_enc(v)
  local out = {}
  repeat
    local b = v % 128
    v = math.floor(v / 128)
    if v > 0 then b = b + 128 end
    out[#out+1] = string.char(b)
  until v == 0
  return table.concat(out)
end

local function parse_header(d)
  assert(#d >= 4, "dump shorter than header")
  eq(d:byte(1), 0x1b, "dump head1")
  eq(d:byte(2), 0x4c, "dump head2")
  eq(d:byte(3), 0x4a, "dump head3")
  eq(d:byte(4), 2, "dump version")
  local flags, pos = uleb_dec(d, 5)
  if bit.band(flags, BCDUMP_F_STRIP) == 0 then
    local nlen
    nlen, pos = uleb_dec(d, pos)
    assert(pos + nlen - 1 <= #d, "truncated chunk name in fixture")
    pos = pos + nlen
  end
  return flags, pos
end

local function parse_proto(d, pos, hflags)
  local P = {}
  local plen
  plen, pos = uleb_dec(d, pos)
  P.len = plen
  P.start = pos
  P.stop = pos + plen - 1
  assert(P.stop <= #d, "truncated proto in fixture")
  P.flags_pos = pos; P.flags = d:byte(pos); pos = pos + 1
  P.numparams = d:byte(pos); pos = pos + 1
  P.framesize = d:byte(pos); pos = pos + 1
  P.sizeuv = d:byte(pos); pos = pos + 1
  P.sizekgc_pos = pos; P.sizekgc, pos = uleb_dec(d, pos)
  P.sizekn_pos = pos; P.sizekn, pos = uleb_dec(d, pos)
  P.nins_pos = pos; P.nins, pos = uleb_dec(d, pos)
  P.sizedbg = 0
  if bit.band(hflags, BCDUMP_F_STRIP) == 0 then
    P.dbg_pos = pos; P.sizedbg, pos = uleb_dec(d, pos)
    if P.sizedbg > 0 then
      P.firstline_pos = pos; P.firstline, pos = uleb_dec(d, pos)
      P.numline_pos = pos; P.numline, pos = uleb_dec(d, pos)
    end
  end
  P.bcpos = pos
  P.kgcpos = pos + P.nins * 4 + P.sizeuv * 2
  P.endpos = P.stop + 1
  return P, P.endpos
end

local function inspect_root(d)
  local hflags, pos = parse_header(d)
  local P, nextpos = parse_proto(d, pos, hflags)
  return hflags, P, pos, nextpos
end

local function replace_byte(d, pos, val)
  return d:sub(1, pos-1)..string.char(val)..d:sub(pos+1)
end

local function replace_at(d, pos, news)
  return d:sub(1, pos-1)..news..d:sub(pos)
end

local function replace_uleb_at(d, pos, v)
  local _, nextpos = uleb_dec(d, pos)
  return d:sub(1, pos-1)..uleb_enc(v)..d:sub(nextpos)
end

local function set_header_flag(d, mask, on)
  local flags, pos = uleb_dec(d, 5)
  local nf = on and bit.bor(flags, mask) or
                    bit.band(flags, bit.bnot(mask))
  return d:sub(1, 4)..uleb_enc(nf)..d:sub(pos)
end

local function with_proto_flag(d, P, mask, on)
  local nf = on and bit.bor(P.flags, mask) or
                    bit.band(P.flags, bit.bnot(mask))
  return replace_byte(d, P.flags_pos, nf)
end

local function is_be(hflags)
  return bit.band(hflags, BCDUMP_F_BE) ~= 0
end

local function op_offset(hflags) return is_be(hflags) and 3 or 0 end
local function a_offset(hflags)  return is_be(hflags) and 2 or 1 end
local function c_offset(hflags)  return is_be(hflags) and 1 or 2 end

local function instr_op(d, hflags, inst_pos)
  return d:byte(inst_pos + op_offset(hflags))
end

local function find_op(d, hflags, P, opcode)
  for i = 0, P.nins-1 do
    local pos = P.bcpos + i * 4
    if instr_op(d, hflags, pos) == opcode then return pos end
  end
  error("opcode "..opcode.." not found in fixture dump")
end

local function must_load(data, label)
  local ok, f, err = pcall(loadstring, data)
  assert(ok, label..": loadstring raised: "..tostring(f))
  assert(f ~= nil, label..": load failed: "..tostring(err))
  return f
end

local function must_reject(data, label)
  local ok, f, err = pcall(loadstring, data)
  assert(ok, label..": loadstring raised instead of clean reject: "..tostring(f))
  assert(f == nil, label..": malformed dump was accepted")
  assert(type(err) == "string" and #err > 0,
         label..": missing error message")
end

local function load_func(src)
  local chunk, err = loadstring("return "..src, "=dump_compat")
  assert(chunk, err)
  return chunk()
end

local function roundtrip(name, fn, check)
  local d = string.dump(fn)
  local f1 = must_load(d, name.." dump")
  check(fn, name.." original")
  check(f1, name.." loaded")
  local ds = string.dump(fn, true)
  local f2 = must_load(ds, name.." stripped dump")
  check(f2, name.." stripped loaded")
end

-- 1. Normal round-trips (default and -joff), including extended opcodes.
roundtrip("idiv", load_func("function(a, b) return a // b end"), function(f, label)
  eq(f(7, 2), 3, label)
  eq(f(-7, 2), -4, label)
  eq(f(7, 0), math.huge, label)
end)

roundtrip("bitops", load_func(
  "function(a, b) return a & b, a | b, a ~ b, ~a, a << (b & 3), a >> (b & 3), a ~>> (b & 3) end"),
  function(f, label)
    local x, y, z, n, l, r, s = f(15, 3)
    eq(x, 3, label); eq(y, 15, label); eq(z, 12, label); eq(n, -16, label)
    eq(l, 120, label); eq(r, 1, label); eq(s, 1, label)
  end)

roundtrip("arith_compound", load_func(
  "function(x) x += 3; x *= 2; x //= 4; x |= 1; x >>= 1; return x end"),
  function(f, label) eq(f(5), 2, label) end)

roundtrip("bit_compound", load_func(
  "function(x) x &= 7; x |= 8; x ~= 3; x <<= 1; x >>= 1; x ~>>= 1; return x end"),
  function(f, label) eq(f(15), 6, label) end)

roundtrip("cat_compound", load_func(
  "function(s, n) s ..= n; return s end"),
  function(f, label)
    eq(f("a", 1), "a1", label)
    eq(f(2, 3), "23", label)
  end)

roundtrip("named_vararg", load_func(
  "function(...va) return va.n, va[1], va[2] end"),
  function(f, label)
    local n, a, b = f(7, nil)
    eq(n, 2, label); eq(a, 7, label); eq(b, nil, label)
  end)

roundtrip("named_vararg_nested", load_func(
  "function(...va) local function inner() return va.n, va[2] end return inner() end"),
  function(f, label)
    local n, v = f("x", nil, "z")
    eq(n, 3, label); eq(v, nil, label)
  end)

roundtrip("table_const", load_func("function() return { 10, 20, 30 } end"),
  function(f, label)
    local t = f()
    eq(t[1], 10, label); eq(t[2], 20, label); eq(t[3], 30, label)
  end)

roundtrip("combined", load_func("function(a, b) return a // 2 + (a & b) end"),
  function(f, label)
    eq(f(7, 3), 6, label)
  end)

roundtrip("numeric_constants", load_func(
  "function() return -123456789, 3.141592653589793, -0.5, 2147483647, -2147483648 end"),
  function(f, label)
    local a, b, c, d, e = f()
    eq(a, -123456789, label)
    eq(b, 3.141592653589793, label)
    eq(c, -0.5, label)
    eq(d, 2147483647, label)
    eq(e, -2147483648, label)
  end)

-- 2. Missing BCDUMP_F_EXT must be rejected for each extended opcode.
do
  local fixtures = {
    { "idiv",     BC_IDIV,     load_func("function(a, b) return a // b end") },
    { "compound", BC_COMPOUND, load_func("function(a) a += 1; return a end") },
    { "vargt",    BC_VARGT,    load_func("function(...v) return v.n end") },
  }
  for _, fx in ipairs(fixtures) do
    local d = string.dump(fx[3])
    local hflags, P = inspect_root(d)
    assert(bit.band(hflags, BCDUMP_F_EXT) ~= 0, fx[1]..": expected EXT flag")
    assert(find_op(d, hflags, P, fx[2]), fx[1]..": expected extended opcode")
    must_reject(set_header_flag(d, BCDUMP_F_EXT, false),
                fx[1].." without EXT")
  end
end

-- 3. Unknown/out-of-range opcode bytes must be rejected cleanly.
do
  local d = string.dump(load_func("function(a) return a + 1 end"))
  local hflags, P = inspect_root(d)
  local ip = P.bcpos
  must_reject(replace_byte(d, ip + op_offset(hflags), 0xff), "opcode 0xff")
  must_reject(replace_byte(d, ip + op_offset(hflags), BC__MAX), "opcode BC__MAX")
end

-- 4. Illegal extended operands/subops must be rejected.
do
  -- BC_COMPOUND carries its subop in the C byte.
  local dc = string.dump(load_func("function(a) a += 1; return a end"))
  local hc, Pc = inspect_root(dc)
  local ip = find_op(dc, hc, Pc, BC_COMPOUND)
  local cpos = ip + c_offset(hc)
  for _, bad in ipairs({ 0, BC_POW, BC__MAX, 255 }) do
    must_reject(replace_byte(dc, cpos, bad),
                "BC_COMPOUND illegal subop "..bad)
  end

  -- BC_IDIV has no subop byte; malformed register operands must reject.
  local di = string.dump(load_func("function(a, b) return a // b end"))
  local hi, Pi = inspect_root(di)
  local iip = find_op(di, hi, Pi, BC_IDIV)
  must_reject(replace_byte(di, iip + a_offset(hi), 0xff), "BC_IDIV bad A")
  local cpos_i = iip + c_offset(hi)
  must_reject(replace_byte(di, cpos_i, 0xff), "BC_IDIV bad C")
  local bpos_i
  if is_be(hi) then bpos_i = iip else bpos_i = iip + 3 end
  must_reject(replace_byte(di, bpos_i, 0xff), "BC_IDIV bad B")

  -- BC_COMPOUND register operands must also stay within framesize.
  -- B is the last byte on LE and the first byte on BE.
  local bpos_comp = is_be(hc) and ip or (ip + 3)
  must_reject(replace_byte(dc, bpos_comp, 0xff), "BC_COMPOUND bad B")

  -- BC_VARGT is AD: A and D must match the proto's fixed numparams.
  local dv = string.dump(load_func("function(...v) return v.n end"))
  local hv, Pv = inspect_root(dv)
  local vip = find_op(dv, hv, Pv, BC_VARGT)
  local bad_a = (dv:byte(vip + a_offset(hv)) + 1) % 256
  local bad_d = (dv:byte(vip + c_offset(hv)) + 1) % 256
  must_reject(replace_byte(dv, vip + a_offset(hv), bad_a),
              "BC_VARGT bad A")
  must_reject(replace_byte(dv, vip + c_offset(hv), bad_d),
              "BC_VARGT bad D")
end

-- 5. BC_VARGT in a proto without PROTO_VARARG must be rejected.
do
  local dv = string.dump(load_func("function(...v) return v.n end"))
  local hv, Pv = inspect_root(dv)
  assert(bit.band(Pv.flags, PROTO_VARARG) ~= 0, "fixture not vararg")
  assert(find_op(dv, hv, Pv, BC_VARGT), "fixture missing BC_VARGT")
  must_reject(with_proto_flag(dv, Pv, PROTO_VARARG, false),
              "BC_VARGT without PROTO_VARARG")
end

-- 6. Legacy PROTO_DUMP_LEGACY_BITOP (0x80) is accepted and stripped.
do
  local f = load_func("function(a, b) return a & b end")
  local d = string.dump(f)
  local hf, P = inspect_root(d)
  eq(bit.band(P.flags, PROTO_DUMP_LEGACY_BITOP), 0)
  local dl = replace_byte(d, P.flags_pos,
                          bit.bor(P.flags, PROTO_DUMP_LEGACY_BITOP))
  local fl = must_load(dl, "legacy proto flag 0x80")
  eq(fl(0xf0, 0x3c), 0x30, "legacy proto flag behavior")
  local dr = string.dump(fl)
  local hfr, Pr = inspect_root(dr)
  eq(bit.band(Pr.flags, PROTO_DUMP_LEGACY_BITOP), 0,
     "legacy proto flag was not stripped")
  eq(dr, d, "legacy-flag redump mismatch")

  -- Other unsupported proto flag bits must be rejected.
  for _, badflag in ipairs({ 0x08, 0x10, 0x20, 0x40 }) do
    must_reject(replace_byte(d, P.flags_pos,
                             bit.bor(P.flags, badflag)),
                "proto flag "..badflag)
  end
  must_reject(replace_byte(d, P.flags_pos, 0xff), "proto flag 0xff")
end

-- 7. Truncated headers/payloads and absurd length/count fields.
do
  local d = string.dump(load_func("function(a) return a + 1 end"))
  local hflags, P, proto_len_pos = inspect_root(d)

  local trunc = {
    { "esc only", "\27" },
    { "esc L", "\27L" },
    { "esc LJ", "\27LJ" },
    { "version only", d:sub(1, 4) },
    { "flags only", d:sub(1, 5) },
    { "header mid-name", d:sub(1, 8) },
    { "header no protolen", d:sub(1, proto_len_pos-1) },
    { "protolen no payload", d:sub(1, P.start-1) },
    { "payload phead cut", d:sub(1, P.start+2) },
    { "payload bytecode cut", d:sub(1, P.bcpos+1) },
    { "payload end cut", d:sub(1, P.stop-1) },
  }
  for _, tc in ipairs(trunc) do
    must_reject(tc[2], "truncated "..tc[1])
  end

  -- Proto length shorter than the actual payload.
  assert(P.len > 1)
  must_reject(replace_uleb_at(d, proto_len_pos, P.len - 1),
              "proto length mismatch")
  -- Trailing garbage after footer.
  must_reject(d.."\1", "trailing garbage")
  -- Overlong ULEB continuation in proto length.
  must_reject(d:sub(1, proto_len_pos-1)..
              string.rep("\128", 16).."\0",
              "overlong proto length ULEB")

  -- Absurd scalar fields.
  must_reject(replace_uleb_at(d, proto_len_pos, 0xffffffff),
              "absurd proto length")
  must_reject(replace_uleb_at(d, P.nins_pos, 0xffffffff),
              "absurd nins wrapped")
  must_reject(replace_uleb_at(d, P.nins_pos, 0x10000000),
              "absurd nins")
  must_reject(replace_uleb_at(d, P.sizekgc_pos, 0x10000000),
              "absurd sizekgc")
  must_reject(replace_uleb_at(d, P.sizekn_pos, 0x10000000),
              "absurd sizekn")
  if P.dbg_pos then
    must_reject(replace_uleb_at(d, P.dbg_pos, 0x10000000),
                "absurd debug length")
  end

  -- Absurd template-table counts.
  local dt = string.dump(load_func("function() return { 1, 2, 3 } end"))
  local ht, Pt = inspect_root(dt)
  assert(Pt.sizekgc >= 1, "table fixture has no gc constant")
  local kgctype, kgcnext = uleb_dec(dt, Pt.kgcpos)
  eq(kgctype, 1, "expected BCDUMP_KGC_TAB")
  local narray, table_next = uleb_dec(dt, kgcnext)
  assert(narray >= 3, "expected table array entries")
  local nhash = uleb_dec(dt, table_next)
  must_reject(replace_uleb_at(dt, kgcnext, 0x10000000),
              "absurd table narray")
  must_reject(replace_uleb_at(dt, table_next, 0x10000000),
              "absurd table nhash")
  assert(nhash >= 0)
end

print("dump_compat: PASS")
