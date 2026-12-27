-- v3/seed/verify_m0c/vmprog_tool.lua
-- Independent verifier-owned parser/validator/mutator for the M0c LJ3VM v1
-- canonical program format.  Runs under host LuaJIT only (build-time test
-- tool; never part of the standalone runtime).
--
-- Commands:
--   vmprog_tool.lua verify <file>
--   vmprog_tool.lua gen_mutations <base.vmprog> <outdir>
--   vmprog_tool.lua gen_valid_mutations <base.vmprog> <outdir>
--
-- The parser decodes every header/section/record field explicitly as
-- little-endian, checks canonical layout/CRC/limits/semantics, and
-- re-serializes the decoded records byte-for-byte to independently confirm
-- endianness, no padding/gaps/trailing data, and CRC coverage.
local bit = require("bit")
local band, bxor, rshift = bit.band, bit.bxor, bit.rshift

local NO_INDEX = 4294967295
local MAX_FILE = 16777216
local MAX_VALUES = 1048576
local MAX_UPVALS = 65536
local MAX_PROTOS = 4096
local SEC_COUNT = 13
local SEC_NAMES = {
  "protos", "consts", "blocks", "instrs", "phis", "phiargs", "terms",
  "params", "callargs", "retvals", "closuresrcs", "strdata", "childids",
}
local SEC_ELEM = { 40, 20, 20, 44, 12, 8, 32, 4, 4, 4, 8, 1, 4 }
local SEC_MAX = {
  4096, 1048576, 1048576, 1048576, 1048576, 1048576, 1048576,
  1048576, 1048576, 1048576, 1048576, 8388608, 1048576,
}

local OP_NAMES = {
  [0] = "NONE", [1] = "ADD", [2] = "SUB", [3] = "MUL", [4] = "DIV",
  [5] = "MOD", [6] = "POW", [7] = "CONCAT", [8] = "EQ", [9] = "NE",
  [10] = "LT", [11] = "LE", [12] = "GT", [13] = "GE", [14] = "UNM",
  [15] = "NOT", [16] = "LEN", [17] = "TONUM", [18] = "FORCMP",
  [19] = "TUPLEGET", [20] = "VARARG1", [21] = "VARARGM", [22] = "CELLNEW",
  [23] = "CELLGET", [24] = "CELLSET", [25] = "GETGLOBAL",
  [26] = "SETGLOBAL", [27] = "GETUPVAL", [28] = "SETUPVAL",
  [29] = "GETTABLE", [30] = "SETTABLE", [31] = "NEWTABLE",
  [32] = "SETLISTM", [33] = "CALL0", [34] = "CALL1", [35] = "CALLM",
  [36] = "CLOSURE", [37] = "JMP", [38] = "BR", [39] = "RETURN",
  [40] = "IDIV", [41] = "BAND", [42] = "BOR", [43] = "BXOR",
  [44] = "SHL", [45] = "SHR", [46] = "SAR", [47] = "BNOT",
  [48] = "VARGT", [49] = "TAILCALL",
}

local function fail(msg)
  error(msg, 0)
end

local function rd_u32(s, off)
  local a, b, c, d = string.byte(s, off + 1, off + 4)
  if a == nil then fail("short read at " .. tostring(off)) end
  return a + b * 256 + c * 65536 + d * 16777216
end

local function rd_u64_parts(s, off)
  return rd_u32(s, off), rd_u32(s, off + 4)
end

local function u32_bytes(v)
  v = v % 4294967296
  local b1 = v % 256; v = (v - b1) / 256
  local b2 = v % 256; v = (v - b2) / 256
  local b3 = v % 256; v = (v - b3) / 256
  local b4 = v % 256
  return string.char(b1, b2, b3, b4)
end

local function u64_parts_bytes(lo, hi)
  return u32_bytes(lo) .. u32_bytes(hi)
end

local function put_u32(s, off, v)
  return s:sub(1, off) .. u32_bytes(v) .. s:sub(off + 5)
end

local function put_u64_parts(s, off, lo, hi)
  return s:sub(1, off) .. u64_parts_bytes(lo, hi) .. s:sub(off + 9)
end

local function put_u64_small(s, off, v)
  local lo = v % 4294967296
  local hi = math.floor(v / 4294967296)
  return put_u64_parts(s, off, lo, hi)
end

local CRC_TABLE = {}
for i = 0, 255 do
  local c = i
  for _ = 1, 8 do
    if band(c, 1) ~= 0 then
      c = bxor(rshift(c, 1), 0xedb88320)
    else
      c = rshift(c, 1)
    end
  end
  CRC_TABLE[i] = c
end

local function crc32_with_zero_checksum(s)
  local crc = 0xffffffff
  local n = #s
  for i = 1, n do
    local b = string.byte(s, i)
    if i >= 33 and i <= 36 then b = 0 end
    local idx = band(bxor(crc, b), 0xff)
    crc = bxor(rshift(crc, 8), CRC_TABLE[idx])
  end
  return bxor(crc, 0xffffffff) % 4294967296
end

local function refresh_crc(s)
  local z = put_u32(s, 32, 0)
  return put_u32(z, 32, crc32_with_zero_checksum(z))
end

local function read_file(path)
  local f, err = io.open(path, "rb")
  if not f then fail("cannot read " .. tostring(path) .. ": " .. tostring(err)) end
  local d = f:read("*a")
  f:close()
  if d == nil then fail("cannot read " .. tostring(path)) end
  return d
end

local function write_file(path, data)
  local f, err = io.open(path, "wb")
  if not f then fail("cannot write " .. tostring(path) .. ": " .. tostring(err)) end
  local ok, werr = f:write(data)
  if not ok then f:close(); fail("write failed: " .. tostring(werr)) end
  local okc, cerr = f:close()
  if not okc then fail("close failed: " .. tostring(cerr)) end
end

-- ===========================================================================
-- Parse header + canonical sections + records
-- ===========================================================================
local function parse(data)
  local size = #data
  if size < 272 then fail("truncated program header") end
  if size > MAX_FILE then fail("program file exceeds maximum size") end
  if data:sub(1, 8) ~= "LJ3VM\0\0\0" then fail("bad program magic") end
  local format_version = rd_u32(data, 8)
  if format_version ~= 1 then fail("unsupported program format version") end
  local program_version = rd_u32(data, 12)
  if program_version ~= 1 then fail("unsupported guest program version") end
  local header_size = rd_u32(data, 16)
  if header_size ~= 272 then fail("bad program header size") end
  local flags = rd_u32(data, 20)
  if flags ~= 0 then fail("unsupported program flags") end
  local total_lo, total_hi = rd_u64_parts(data, 24)
  if total_hi ~= 0 or total_lo ~= size then
    fail("program size mismatch (truncated or trailing data)")
  end
  local stored_crc = rd_u32(data, 32)
  local actual_crc = crc32_with_zero_checksum(data)
  if actual_crc ~= stored_crc then fail("program checksum mismatch") end
  local entry_proto = rd_u32(data, 36)
  local max_phis = rd_u32(data, 40)
  local section_count = rd_u32(data, 44)
  if section_count ~= SEC_COUNT then fail("unsupported program section count") end
  local r0 = rd_u32(data, 48)
  local r1 = rd_u32(data, 52)
  local r2lo, r2hi = rd_u64_parts(data, 56)
  if r0 ~= 0 or r1 ~= 0 or r2lo ~= 0 or r2hi ~= 0 then
    fail("nonzero reserved program header field")
  end
  local secs = {}
  local cursor = 272
  for i = 0, SEC_COUNT - 1 do
    local ent = 64 + i * 16
    local off = rd_u32(data, ent)
    local len = rd_u32(data, ent + 4)
    local count = rd_u32(data, ent + 8)
    local reserved = rd_u32(data, ent + 12)
    if reserved ~= 0 then fail("nonzero reserved section field " .. i) end
    if count > SEC_MAX[i + 1] then
      fail("section " .. i .. " count out of range")
    end
    local expected_len = count * SEC_ELEM[i + 1]
    if len ~= expected_len then fail("section " .. i .. " length/count mismatch") end
    if off ~= cursor then fail("non-canonical section " .. i .. " layout") end
    if cursor + len > total_lo then fail("section " .. i .. " exceeds program size") end
    secs[i] = {
      off = off, len = len, count = count,
      data = data:sub(off + 1, off + len),
    }
    cursor = cursor + len
  end
  if cursor ~= total_lo then fail("trailing data after program sections") end

  local p = {
    data = data, size = size, format_version = format_version,
    program_version = program_version, header_size = header_size,
    flags = flags, total_lo = total_lo, total_hi = total_hi,
    stored_crc = stored_crc, entry_proto = entry_proto,
    max_phis = max_phis, section_count = section_count,
    reserved = { r0, r1, r2lo, r2hi },
    secs = secs,
    nprotos = secs[0].count, nconsts = secs[1].count,
    nblocks = secs[2].count, ninstrs = secs[3].count,
    nphis = secs[4].count, nphiargs = secs[5].count,
    nterms = secs[6].count, nparams = secs[7].count,
    ncallargs = secs[8].count, nretvals = secs[9].count,
    nsrcs = secs[10].count, nstrdata = secs[11].count,
    nchildids = secs[12].count,
  }

  p.protos = {}
  local sd = secs[0].data
  for i = 0, secs[0].count - 1 do
    local r = i * 40
    p.protos[i] = {
      nparams = rd_u32(sd, r + 0), params_off = rd_u32(sd, r + 4),
      nconst = rd_u32(sd, r + 8), const_off = rd_u32(sd, r + 12),
      nvalues = rd_u32(sd, r + 16), nblocks = rd_u32(sd, r + 20),
      blocks_off = rd_u32(sd, r + 24), nupvals = rd_u32(sd, r + 28),
      nchildren = rd_u32(sd, r + 32), children_off = rd_u32(sd, r + 36),
    }
  end
  p.consts = {}
  sd = secs[1].data
  for i = 0, secs[1].count - 1 do
    local r = i * 20
    local lo, hi = rd_u64_parts(sd, r + 4)
    p.consts[i] = {
      kind = rd_u32(sd, r + 0), num_lo = lo, num_hi = hi,
      str_off = rd_u32(sd, r + 12), str_len = rd_u32(sd, r + 16),
    }
  end
  p.blocks = {}
  sd = secs[2].data
  for i = 0, secs[2].count - 1 do
    local r = i * 20
    p.blocks[i] = {
      phis_off = rd_u32(sd, r + 0), nphis = rd_u32(sd, r + 4),
      instrs_off = rd_u32(sd, r + 8), ninstrs = rd_u32(sd, r + 12),
      term = rd_u32(sd, r + 16),
    }
  end
  p.instrs = {}
  sd = secs[3].data
  for i = 0, secs[3].count - 1 do
    local r = i * 44
    p.instrs[i] = {
      op = rd_u32(sd, r + 0), line = rd_u32(sd, r + 4),
      dst = rd_u32(sd, r + 8), a = rd_u32(sd, r + 12),
      b = rd_u32(sd, r + 16), c = rd_u32(sd, r + 20),
      args_off = rd_u32(sd, r + 24), nargs = rd_u32(sd, r + 28),
      multi = rd_u32(sd, r + 32), srcs_off = rd_u32(sd, r + 36),
      nsrcs = rd_u32(sd, r + 40),
    }
  end
  p.phis = {}
  sd = secs[4].data
  for i = 0, secs[4].count - 1 do
    local r = i * 12
    p.phis[i] = {
      dst = rd_u32(sd, r + 0), args_off = rd_u32(sd, r + 4),
      nargs = rd_u32(sd, r + 8),
    }
  end
  p.phiargs = {}
  sd = secs[5].data
  for i = 0, secs[5].count - 1 do
    local r = i * 8
    p.phiargs[i] = {
      pred = rd_u32(sd, r + 0), val = rd_u32(sd, r + 4),
    }
  end
  p.terms = {}
  sd = secs[6].data
  for i = 0, secs[6].count - 1 do
    local r = i * 32
    p.terms[i] = {
      op = rd_u32(sd, r + 0), line = rd_u32(sd, r + 4),
      a = rd_u32(sd, r + 8), b = rd_u32(sd, r + 12),
      c = rd_u32(sd, r + 16), vals_off = rd_u32(sd, r + 20),
      nvals = rd_u32(sd, r + 24), multi = rd_u32(sd, r + 28),
    }
  end
  local function rd_u32_list(sec)
    local out = {}
    local s = secs[sec].data
    for i = 0, secs[sec].count - 1 do out[i] = rd_u32(s, i * 4) end
    return out
  end
  p.params = rd_u32_list(7)
  p.callargs = rd_u32_list(8)
  p.retvals = rd_u32_list(9)
  p.closuresrcs = {}
  sd = secs[10].data
  for i = 0, secs[10].count - 1 do
    local r = i * 8
    p.closuresrcs[i] = {
      kind = rd_u32(sd, r + 0), val = rd_u32(sd, r + 4),
    }
  end
  p.strdata = secs[11].data
  p.childids = rd_u32_list(12)
  return p
end

-- ===========================================================================
-- Re-serialize parsed records and compare byte-for-byte
-- ===========================================================================
local function serialize(p)
  local raw = {}
  local function pack_protos()
    local t = {}
    for i = 0, p.nprotos - 1 do
      local x = p.protos[i]
      t[#t + 1] = u32_bytes(x.nparams) .. u32_bytes(x.params_off) ..
        u32_bytes(x.nconst) .. u32_bytes(x.const_off) ..
        u32_bytes(x.nvalues) .. u32_bytes(x.nblocks) ..
        u32_bytes(x.blocks_off) .. u32_bytes(x.nupvals) ..
        u32_bytes(x.nchildren) .. u32_bytes(x.children_off)
    end
    return table.concat(t)
  end
  local function pack_consts()
    local t = {}
    for i = 0, p.nconsts - 1 do
      local x = p.consts[i]
      t[#t + 1] = u32_bytes(x.kind) ..
        u64_parts_bytes(x.num_lo, x.num_hi) ..
        u32_bytes(x.str_off) .. u32_bytes(x.str_len)
    end
    return table.concat(t)
  end
  local function pack_blocks()
    local t = {}
    for i = 0, p.nblocks - 1 do
      local x = p.blocks[i]
      t[#t + 1] = u32_bytes(x.phis_off) .. u32_bytes(x.nphis) ..
        u32_bytes(x.instrs_off) .. u32_bytes(x.ninstrs) ..
        u32_bytes(x.term)
    end
    return table.concat(t)
  end
  local function pack_instrs()
    local t = {}
    for i = 0, p.ninstrs - 1 do
      local x = p.instrs[i]
      t[#t + 1] = u32_bytes(x.op) .. u32_bytes(x.line) ..
        u32_bytes(x.dst) .. u32_bytes(x.a) .. u32_bytes(x.b) ..
        u32_bytes(x.c) .. u32_bytes(x.args_off) .. u32_bytes(x.nargs) ..
        u32_bytes(x.multi) .. u32_bytes(x.srcs_off) .. u32_bytes(x.nsrcs)
    end
    return table.concat(t)
  end
  local function pack_phis()
    local t = {}
    for i = 0, p.nphis - 1 do
      local x = p.phis[i]
      t[#t + 1] = u32_bytes(x.dst) .. u32_bytes(x.args_off) .. u32_bytes(x.nargs)
    end
    return table.concat(t)
  end
  local function pack_phiargs()
    local t = {}
    for i = 0, p.nphiargs - 1 do
      local x = p.phiargs[i]
      t[#t + 1] = u32_bytes(x.pred) .. u32_bytes(x.val)
    end
    return table.concat(t)
  end
  local function pack_terms()
    local t = {}
    for i = 0, p.nterms - 1 do
      local x = p.terms[i]
      t[#t + 1] = u32_bytes(x.op) .. u32_bytes(x.line) ..
        u32_bytes(x.a) .. u32_bytes(x.b) .. u32_bytes(x.c) ..
        u32_bytes(x.vals_off) .. u32_bytes(x.nvals) .. u32_bytes(x.multi)
    end
    return table.concat(t)
  end
  local function pack_u32_list(list, count)
    local t = {}
    for i = 0, count - 1 do t[#t + 1] = u32_bytes(list[i]) end
    return table.concat(t)
  end
  local function pack_srcs()
    local t = {}
    for i = 0, p.nsrcs - 1 do
      local x = p.closuresrcs[i]
      t[#t + 1] = u32_bytes(x.kind) .. u32_bytes(x.val)
    end
    return table.concat(t)
  end
  raw[0] = pack_protos()
  raw[1] = pack_consts()
  raw[2] = pack_blocks()
  raw[3] = pack_instrs()
  raw[4] = pack_phis()
  raw[5] = pack_phiargs()
  raw[6] = pack_terms()
  raw[7] = pack_u32_list(p.params, p.nparams)
  raw[8] = pack_u32_list(p.callargs, p.ncallargs)
  raw[9] = pack_u32_list(p.retvals, p.nretvals)
  raw[10] = pack_srcs()
  raw[11] = p.strdata
  raw[12] = pack_u32_list(p.childids, p.nchildids)

  local offset = 272
  local table_parts = {}
  local payload_parts = {}
  local counts = {
    p.nprotos, p.nconsts, p.nblocks, p.ninstrs, p.nphis, p.nphiargs,
    p.nterms, p.nparams, p.ncallargs, p.nretvals, p.nsrcs,
    p.nstrdata, p.nchildids,
  }
  for i = 0, SEC_COUNT - 1 do
    local len = #raw[i]
    if len ~= counts[i + 1] * SEC_ELEM[i + 1] then
      fail("internal: reserialize length mismatch section " .. i)
    end
    table_parts[#table_parts + 1] = u32_bytes(offset) .. u32_bytes(len) ..
      u32_bytes(counts[i + 1]) .. u32_bytes(0)
    payload_parts[#payload_parts + 1] = raw[i]
    offset = offset + len
  end
  local total_size = offset
  local payload = table.concat(payload_parts)
  local sec_table = table.concat(table_parts)
  local header_zero = "LJ3VM\0\0\0" ..
    u32_bytes(p.format_version) .. u32_bytes(p.program_version) ..
    u32_bytes(p.header_size) .. u32_bytes(p.flags) ..
    u64_parts_bytes(total_size % 4294967296,
                    math.floor(total_size / 4294967296)) ..
    u32_bytes(0) .. u32_bytes(p.entry_proto) .. u32_bytes(p.max_phis) ..
    u32_bytes(p.section_count) .. u32_bytes(p.reserved[1]) ..
    u32_bytes(p.reserved[2]) ..
    u64_parts_bytes(p.reserved[3], p.reserved[4])
  if #header_zero ~= 64 then fail("internal: header size mismatch") end
  local body = header_zero .. sec_table .. payload
  local crc = crc32_with_zero_checksum(body)
  return put_u32(body, 32, crc)
end

-- ===========================================================================
-- Independent semantic validator (mirrors documented LJ3VM v1 invariants)
-- ===========================================================================
local function is_read_id(id, pr)
  return id >= 1 and id <= pr.nvalues
end
local function is_write_id(id, pr)
  return id > pr.nconst and id <= pr.nvalues
end
local function check_zero_instr_slices(ins, where)
  if ins.args_off ~= 0 or ins.nargs ~= 0 then
    fail("unexpected call args slice " .. where)
  end
  if ins.srcs_off ~= 0 or ins.nsrcs ~= 0 then
    fail("unexpected closure sources slice " .. where)
  end
end

local function validate_instr(p, pr, pi, bi, ins)
  local where = "proto " .. pi .. " block " .. bi
  if ins.line > 0x7fffffff then fail("invalid instruction line " .. where) end
  local op = ins.op
  local function bad(msg) fail("invalid instruction " .. where .. ": " .. msg) end
  if op >= 1 and op <= 5 or op == 7 or op == 8 or op == 9 or
     op == 10 or op == 11 or op == 12 or op == 13 then
    if not is_write_id(ins.dst, pr) then bad("bad destination value id") end
    if not is_read_id(ins.a, pr) or not is_read_id(ins.b, pr) then
      bad("bad operand value id")
    end
    if ins.c ~= NO_INDEX or ins.multi ~= NO_INDEX then
      bad("unexpected c/multi operand")
    end
    check_zero_instr_slices(ins, where)
  elseif op == 14 or op == 15 or op == 16 then
    if not is_write_id(ins.dst, pr) then bad("bad destination value id") end
    if not is_read_id(ins.a, pr) then bad("bad operand value id") end
    if ins.b ~= NO_INDEX or ins.c ~= NO_INDEX or ins.multi ~= NO_INDEX then
      bad("unexpected b/c/multi operand")
    end
    check_zero_instr_slices(ins, where)
  elseif op == 31 then -- NEWTABLE
    if not is_write_id(ins.dst, pr) then bad("bad destination value id") end
    if ins.a ~= NO_INDEX or ins.b ~= NO_INDEX or ins.c ~= NO_INDEX or
       ins.multi ~= NO_INDEX then bad("unexpected operand") end
    check_zero_instr_slices(ins, where)
  elseif op == 29 then -- GETTABLE
    if not is_write_id(ins.dst, pr) then bad("bad destination value id") end
    if not is_read_id(ins.a, pr) or not is_read_id(ins.b, pr) then
      bad("bad operand value id")
    end
    if ins.c ~= NO_INDEX or ins.multi ~= NO_INDEX then
      bad("unexpected c/multi operand")
    end
    check_zero_instr_slices(ins, where)
  elseif op == 30 then -- SETTABLE
    if ins.dst ~= NO_INDEX then bad("unexpected destination value id") end
    if not is_read_id(ins.a, pr) or not is_read_id(ins.b, pr) or
       not is_read_id(ins.c, pr) then bad("bad operand value id") end
    if ins.multi ~= NO_INDEX then bad("unexpected multi operand") end
    check_zero_instr_slices(ins, where)
  elseif op == 22 or op == 23 then -- CELLNEW/CELLGET
    if not is_write_id(ins.dst, pr) then bad("bad destination value id") end
    if not is_read_id(ins.a, pr) then bad("bad operand value id") end
    if ins.b ~= NO_INDEX or ins.c ~= NO_INDEX or ins.multi ~= NO_INDEX then
      bad("unexpected operand")
    end
    check_zero_instr_slices(ins, where)
  elseif op == 24 then -- CELLSET
    if ins.dst ~= NO_INDEX then bad("unexpected destination value id") end
    if not is_read_id(ins.a, pr) or not is_read_id(ins.b, pr) then
      bad("bad operand value id")
    end
    if ins.c ~= NO_INDEX or ins.multi ~= NO_INDEX then
      bad("unexpected c/multi operand")
    end
    check_zero_instr_slices(ins, where)
  elseif op == 27 then -- GETUPVAL
    if not is_write_id(ins.dst, pr) then bad("bad destination value id") end
    if ins.a == 0 or ins.a > pr.nupvals then
      bad("GETUPVAL index out of range")
    end
    if ins.b ~= NO_INDEX or ins.c ~= NO_INDEX or ins.multi ~= NO_INDEX then
      bad("unexpected operand")
    end
    check_zero_instr_slices(ins, where)
  elseif op == 28 then -- SETUPVAL
    if ins.dst ~= NO_INDEX then bad("unexpected destination value id") end
    if ins.a == 0 or ins.a > pr.nupvals then
      bad("SETUPVAL index out of range")
    end
    if not is_read_id(ins.b, pr) then bad("bad operand value id") end
    if ins.c ~= NO_INDEX or ins.multi ~= NO_INDEX then
      bad("unexpected c/multi operand")
    end
    check_zero_instr_slices(ins, where)
  elseif op == 36 then -- CLOSURE
    if not is_write_id(ins.dst, pr) then bad("bad destination value id") end
    if ins.a >= p.nprotos then bad("CLOSURE child proto id out of range") end
    local child = p.protos[ins.a]
    if ins.nsrcs ~= child.nupvals then
      bad("CLOSURE source count does not match child upvals")
    end
    if ins.b ~= NO_INDEX or ins.c ~= NO_INDEX or ins.multi ~= NO_INDEX then
      bad("unexpected operand")
    end
    if ins.args_off ~= 0 or ins.nargs ~= 0 then
      bad("unexpected call args slice")
    end
    if ins.srcs_off >= p.nsrcs + 1 and ins.nsrcs > 0 then
      bad("CLOSURE source slice out of range")
    end
    if ins.srcs_off + ins.nsrcs > p.nsrcs then
      bad("CLOSURE source slice out of range")
    end
    for j = 0, ins.nsrcs - 1 do
      local src = p.closuresrcs[ins.srcs_off + j]
      if src.kind == 0 then
        if not is_read_id(src.val, pr) then
          bad("CLOSURE local source value id out of range")
        end
      elseif src.kind == 1 then
        if src.val == 0 or src.val > pr.nupvals then
          bad("CLOSURE upvalue index out of range")
        end
      else
        bad("bad CLOSURE source kind")
      end
    end
  elseif op == 33 or op == 34 or op == 35 then -- CALL0/1/M
    if op == 33 then
      if ins.dst ~= NO_INDEX then bad("unexpected destination value id") end
    else
      if not is_write_id(ins.dst, pr) then bad("bad destination value id") end
    end
    if not is_read_id(ins.a, pr) then bad("bad callee value id") end
    if ins.b ~= NO_INDEX or ins.c ~= NO_INDEX then bad("unexpected b/c operand") end
    if ins.srcs_off ~= 0 or ins.nsrcs ~= 0 then
      bad("unexpected closure sources slice")
    end
    if ins.args_off + ins.nargs > p.ncallargs then
      bad("CALL args slice out of range")
    end
    for j = 0, ins.nargs - 1 do
      if not is_read_id(p.callargs[ins.args_off + j], pr) then
        bad("CALL argument value id out of range")
      end
    end
    if ins.multi ~= NO_INDEX and not is_read_id(ins.multi, pr) then
      bad("CALL multi value id out of range")
    end
  elseif op == 19 then -- TUPLEGET
    if not is_write_id(ins.dst, pr) then bad("bad destination value id") end
    if not is_read_id(ins.a, pr) then bad("bad operand value id") end
    if ins.b > 0x7fffffff then bad("bad TUPLEGET element index") end
    if ins.c ~= NO_INDEX or ins.multi ~= NO_INDEX then
      bad("unexpected c/multi operand")
    end
    check_zero_instr_slices(ins, where)
  else
    fail("unsupported instruction opcode " .. op .. " in " .. where)
  end
end

local function validate_term(p, pr, pi, bi, term)
  local where = "proto " .. pi .. " block " .. bi
  if term.line > 0x7fffffff then fail("invalid terminator line " .. where) end
  local op = term.op
  local function bad(msg) fail("invalid terminator " .. where .. ": " .. msg) end
  if op == 37 then -- JMP
    if term.a >= pr.nblocks then bad("JMP target block out of range") end
    if term.b ~= NO_INDEX or term.c ~= NO_INDEX then bad("unexpected b/c operand") end
    if term.vals_off ~= 0 or term.nvals ~= 0 then bad("unexpected RETURN value slice") end
    if term.multi ~= NO_INDEX then bad("unexpected multi operand") end
  elseif op == 38 then -- BR
    if not is_read_id(term.a, pr) then bad("bad condition value id") end
    if term.b >= pr.nblocks or term.c >= pr.nblocks then
      bad("BR target block out of range")
    end
    if term.vals_off ~= 0 or term.nvals ~= 0 then bad("unexpected RETURN value slice") end
    if term.multi ~= NO_INDEX then bad("unexpected multi operand") end
  elseif op == 39 then -- RETURN
    if term.a ~= NO_INDEX or term.b ~= NO_INDEX or term.c ~= NO_INDEX then
      bad("unexpected a/b/c operand")
    end
    if term.vals_off + term.nvals > p.nretvals then
      bad("RETURN value slice out of range")
    end
    for j = 0, term.nvals - 1 do
      if not is_read_id(p.retvals[term.vals_off + j], pr) then
        bad("RETURN value id out of range")
      end
    end
    if term.multi ~= NO_INDEX and not is_read_id(term.multi, pr) then
      bad("RETURN multi value id out of range")
    end
  else
    fail("unsupported terminator opcode " .. op .. " in " .. where)
  end
end

local function validate(p)
  if p.program_version ~= 1 then fail("unsupported guest program version") end
  if p.nprotos == 0 or p.nprotos > MAX_PROTOS then
    fail("program proto count out of range")
  end
  if p.entry_proto >= p.nprotos then fail("guest entry proto out of range") end
  if p.max_phis > SEC_MAX[5] then fail("program PHI metadata out of range") end
  local entry = p.protos[p.entry_proto]
  if entry.nupvals ~= 0 then fail("entry prototype must have no upvalues") end
  if entry.nparams ~= 1 then fail("entry prototype must take exactly one parameter") end

  local const_cursor, params_cursor, blocks_cursor = 0, 0, 0
  local child_cursor, phis_cursor, instrs_cursor = 0, 0, 0
  local phiargs_cursor, terms_cursor = 0, 0
  local callargs_cursor, retvals_cursor, srcs_cursor = 0, 0, 0
  local max_phis_seen = 0
  for pi = 0, p.nprotos - 1 do
    local pr = p.protos[pi]
    if pr.nparams > 1048576 or pr.nparams > pr.nvalues then
      fail("bad proto " .. pi .. " parameter metadata")
    end
    if pr.nconst > 1048576 or pr.nconst > pr.nvalues then
      fail("bad proto " .. pi .. " const metadata")
    end
    if pr.nvalues > MAX_VALUES then fail("proto " .. pi .. " nvalues out of range") end
    if pr.nblocks == 0 or pr.nblocks > 1048576 then
      fail("bad proto " .. pi .. " block count")
    end
    if pr.nupvals > MAX_UPVALS then
      fail("proto " .. pi .. " upvalue count out of range")
    end
    if pr.nchildren > 1048576 then
      fail("proto " .. pi .. " child count out of range")
    end
    if pr.const_off ~= const_cursor then fail("non-canonical proto const slice") end
    if const_cursor + pr.nconst > p.nconsts then fail("proto const slice out of range") end
    const_cursor = const_cursor + pr.nconst
    if pr.params_off ~= params_cursor then fail("non-canonical proto parameter slice") end
    if params_cursor + pr.nparams > p.nparams then fail("proto parameter slice out of range") end
    params_cursor = params_cursor + pr.nparams
    if pr.children_off ~= child_cursor then fail("non-canonical proto child slice") end
    if child_cursor + pr.nchildren > p.nchildids then fail("proto child slice out of range") end
    child_cursor = child_cursor + pr.nchildren
    if pr.blocks_off ~= blocks_cursor then fail("non-canonical proto block slice") end
    if blocks_cursor + pr.nblocks > p.nblocks then fail("proto block slice out of range") end
    blocks_cursor = blocks_cursor + pr.nblocks

    for ci = 0, pr.nconst - 1 do
      local c = p.consts[pr.const_off + ci]
      if c.kind > 4 then fail("bad constant kind in proto " .. pi) end
      if c.kind <= 2 then
        if c.num_lo ~= 0 or c.num_hi ~= 0 or c.str_off ~= 0 or c.str_len ~= 0 then
          fail("non-canonical scalar constant in proto " .. pi)
        end
      elseif c.kind == 3 then
        if c.str_off ~= 0 or c.str_len ~= 0 then
          fail("non-canonical number constant in proto " .. pi)
        end
      else
        if c.num_lo ~= 0 or c.num_hi ~= 0 then
          fail("non-canonical string constant in proto " .. pi)
        end
        if c.str_off + c.str_len > p.nstrdata then
          fail("string constant slice out of range in proto " .. pi)
        end
      end
    end
    for ci = 0, pr.nparams - 1 do
      if not is_write_id(p.params[pr.params_off + ci], pr) then
        fail("bad parameter SSA id in proto " .. pi)
      end
    end
    for ci = 0, pr.nchildren - 1 do
      if p.childids[pr.children_off + ci] >= p.nprotos then
        fail("child proto id out of range in proto " .. pi)
      end
    end

    local seen = {}
    for bi = 0, pr.nblocks - 1 do
      local blk = p.blocks[pr.blocks_off + bi]
      if bi == 0 and blk.nphis ~= 0 then
        fail("entry block has PHIs in proto " .. pi)
      end
      if blk.nphis > SEC_MAX[5] then fail("block PHI count out of range") end
      if blk.nphis > max_phis_seen then max_phis_seen = blk.nphis end
      if blk.phis_off ~= phis_cursor then fail("non-canonical PHI slice") end
      if phis_cursor + blk.nphis > p.nphis then fail("PHI slice out of range") end
      phis_cursor = phis_cursor + blk.nphis
      if blk.instrs_off ~= instrs_cursor then fail("non-canonical instruction slice") end
      if instrs_cursor + blk.ninstrs > p.ninstrs then
        fail("instruction slice out of range")
      end
      instrs_cursor = instrs_cursor + blk.ninstrs
      if blk.term ~= terms_cursor then fail("non-canonical terminator index") end
      if terms_cursor >= p.nterms then fail("terminator index out of range") end

      for pidx = 0, blk.nphis - 1 do
        local phi = p.phis[blk.phis_off + pidx]
        if not is_write_id(phi.dst, pr) then fail("bad PHI destination value id") end
        if phi.nargs == 0 or phi.nargs > pr.nblocks then
          fail("bad PHI argument count")
        end
        if phi.args_off ~= phiargs_cursor then
          fail("non-canonical PHI argument slice")
        end
        if phiargs_cursor + phi.nargs > p.nphiargs then
          fail("PHI argument slice out of range")
        end
        local seen_pred = {}
        for ai = 0, phi.nargs - 1 do
          local a = p.phiargs[phi.args_off + ai]
          if a.pred >= pr.nblocks then fail("PHI predecessor out of range") end
          if not is_read_id(a.val, pr) then fail("PHI value id out of range") end
          if seen_pred[a.pred] then fail("duplicate PHI predecessor") end
          seen_pred[a.pred] = true
        end
        phiargs_cursor = phiargs_cursor + phi.nargs
      end
      for ii = 0, blk.ninstrs - 1 do
        local ins = p.instrs[blk.instrs_off + ii]
        if ins.op == 33 or ins.op == 34 or ins.op == 35 then
          if ins.args_off ~= callargs_cursor then fail("non-canonical CALL args slice") end
          callargs_cursor = callargs_cursor + ins.nargs
        end
        if ins.op == 36 then
          if ins.srcs_off ~= srcs_cursor then fail("non-canonical CLOSURE source slice") end
          srcs_cursor = srcs_cursor + ins.nsrcs
        end
        validate_instr(p, pr, pi, bi, ins)
      end
      local term = p.terms[blk.term]
      if term.op == 39 then
        if term.vals_off ~= retvals_cursor then fail("non-canonical RETURN value slice") end
        retvals_cursor = retvals_cursor + term.nvals
      end
      validate_term(p, pr, pi, bi, term)
      terms_cursor = terms_cursor + 1
    end
    if seen == nil then fail("internal") end
  end
  if const_cursor ~= p.nconsts then fail("unreferenced/trailing const entries") end
  if params_cursor ~= p.nparams then fail("unreferenced/trailing parameter entries") end
  if blocks_cursor ~= p.nblocks then fail("unreferenced/trailing block entries") end
  if child_cursor ~= p.nchildids then fail("unreferenced/trailing child id entries") end
  if phis_cursor ~= p.nphis then fail("unreferenced/trailing PHI entries") end
  if instrs_cursor ~= p.ninstrs then fail("unreferenced/trailing instruction entries") end
  if phiargs_cursor ~= p.nphiargs then fail("unreferenced/trailing PHI argument entries") end
  if terms_cursor ~= p.nterms then fail("unreferenced/trailing terminator entries") end
  if callargs_cursor ~= p.ncallargs then fail("unreferenced/trailing call argument entries") end
  if retvals_cursor ~= p.nretvals then fail("unreferenced/trailing return value entries") end
  if srcs_cursor ~= p.nsrcs then fail("unreferenced/trailing closure source entries") end
  if max_phis_seen ~= p.max_phis then fail("program max_phis metadata mismatch") end
end

local function verify_file(path)
  local data = read_file(path)
  local p = parse(data)
  validate(p)
  local reserialized = serialize(p)
  if reserialized ~= data then
    fail("reserialized canonical bytes differ from input")
  end
  io.write(string.format(
    "OK size=%d entry=%d max_phis=%d protos=%d consts=%d blocks=%d " ..
    "instrs=%d phis=%d phiargs=%d terms=%d params=%d callargs=%d " ..
    "retvals=%d closuresrcs=%d strdata=%d childids=%d crc=%08x\n",
    #data, p.entry_proto, p.max_phis, p.nprotos, p.nconsts, p.nblocks,
    p.ninstrs, p.nphis, p.nphiargs, p.nterms, p.nparams, p.ncallargs,
    p.nretvals, p.nsrcs, p.nstrdata, p.nchildids, p.stored_crc))
end

-- ===========================================================================
-- Mutation generation
-- ===========================================================================
local function build_file_from_sections(base, datas, counts, max_phis_override)
  local offset = 272
  local table_parts = {}
  local payload_parts = {}
  for i = 0, SEC_COUNT - 1 do
    local d = datas[i] or ""
    local cnt = counts[i]
    if cnt == nil then cnt = #d / SEC_ELEM[i + 1] end
    local len = #d
    if len ~= cnt * SEC_ELEM[i + 1] then
      fail("internal: synthetic section length mismatch " .. i)
    end
    table_parts[#table_parts + 1] = u32_bytes(offset) .. u32_bytes(len) ..
      u32_bytes(cnt) .. u32_bytes(0)
    payload_parts[#payload_parts + 1] = d
    offset = offset + len
  end
  local total = offset
  if total > MAX_FILE then fail("internal: synthetic file too large") end
  local header = "LJ3VM\0\0\0" ..
    u32_bytes(base.format_version) .. u32_bytes(base.program_version) ..
    u32_bytes(base.header_size) .. u32_bytes(base.flags) ..
    u64_parts_bytes(total % 4294967296, math.floor(total / 4294967296)) ..
    u32_bytes(0) .. u32_bytes(base.entry_proto) ..
    u32_bytes(max_phis_override or base.max_phis) ..
    u32_bytes(base.section_count) .. u32_bytes(0) .. u32_bytes(0) ..
    u64_parts_bytes(0, 0)
  local body = header .. table.concat(table_parts) .. table.concat(payload_parts)
  local crc = crc32_with_zero_checksum(body)
  return put_u32(body, 32, crc)
end

local function gen_mutations(base_path, outdir)
  local base_data = read_file(base_path)
  local p = parse(base_data)
  validate(p)
  if serialize(p) ~= base_data then fail("base program is not canonical") end

  local cases = {}
  local used_names = {}
  local function add_case(name, desc, bytes, skip_self)
    if used_names[name] then fail("duplicate mutation name " .. name) end
    used_names[name] = true
    if bytes == base_data then fail("mutation no-op: " .. name) end
    if not skip_self then
      local ok, err = pcall(function()
        local mp = parse(bytes)
        validate(mp)
      end)
      if ok then
        fail("mutation unexpectedly valid per verifier validator: " .. name)
      end
      desc = desc .. " | verifier=" .. tostring(err):gsub("[\r\n\t]", " ")
    end
    cases[#cases + 1] = { name = name, desc = desc, bytes = bytes }
  end

  local function sec_ent(i) return 64 + i * 16 end
  local function mutate_header_u32(name, desc, off, val)
    add_case(name, desc, refresh_crc(put_u32(base_data, off, val)))
  end

  -- ---- Header field mutations ----
  add_case("hdr_magic_byte0", "magic first byte flipped",
           refresh_crc(string.char((string.byte(base_data, 1) + 1) % 256) ..
                       base_data:sub(2)))
  add_case("hdr_magic_last_nul", "magic last NUL set to 1",
           refresh_crc(base_data:sub(1, 7) .. "\1" .. base_data:sub(9)))
  mutate_header_u32("hdr_format_version_0", "format_version=0", 8, 0)
  mutate_header_u32("hdr_format_version_2", "format_version=2", 8, 2)
  mutate_header_u32("hdr_format_version_max", "format_version=0xffffffff", 8, 0xffffffff)
  mutate_header_u32("hdr_program_version_0", "program_version=0", 12, 0)
  mutate_header_u32("hdr_program_version_2", "program_version=2", 12, 2)
  mutate_header_u32("hdr_program_version_max", "program_version=0xffffffff", 12, 0xffffffff)
  mutate_header_u32("hdr_header_size_64", "header_size=64", 16, 64)
  mutate_header_u32("hdr_header_size_271", "header_size=271", 16, 271)
  mutate_header_u32("hdr_header_size_273", "header_size=273", 16, 273)
  mutate_header_u32("hdr_header_size_max", "header_size=0xffffffff", 16, 0xffffffff)
  mutate_header_u32("hdr_flags_1", "flags=1", 20, 1)
  mutate_header_u32("hdr_flags_high", "flags=0x80000000", 20, 0x80000000)
  add_case("hdr_total_size_minus1", "total_size=size-1",
           refresh_crc(put_u64_small(base_data, 24, #base_data - 1)))
  add_case("hdr_total_size_plus1", "total_size=size+1",
           refresh_crc(put_u64_small(base_data, 24, #base_data + 1)))
  add_case("hdr_total_size_zero", "total_size=0",
           refresh_crc(put_u64_parts(base_data, 24, 0, 0)))
  add_case("hdr_total_size_max64", "total_size=2^64-1",
           refresh_crc(put_u64_parts(base_data, 24, 0xffffffff, 0xffffffff)))
  local stored_crc = rd_u32(base_data, 32)
  if stored_crc == 0 then
    add_case("hdr_checksum_bad", "payload byte flipped without CRC refresh",
             base_data:sub(1, 272) ..
             string.char((string.byte(base_data, 273) + 1) % 256) ..
             base_data:sub(274))
  else
    add_case("hdr_checksum_bad", "payload byte flipped without CRC refresh",
             base_data:sub(1, 272) ..
             string.char((string.byte(base_data, 273) + 1) % 256) ..
             base_data:sub(274))
    add_case("hdr_checksum_zero", "stored checksum set to 0 without refresh",
             put_u32(base_data, 32, 0))
  end
  mutate_header_u32("hdr_entry_proto_oob", "entry_proto=nprotos", 36, p.nprotos)
  mutate_header_u32("hdr_entry_proto_max", "entry_proto=0xffffffff", 36, 0xffffffff)
  local bad_entry = nil
  for i = 0, p.nprotos - 1 do
    if i ~= p.entry_proto and
       (p.protos[i].nupvals ~= 0 or p.protos[i].nparams ~= 1) then
      bad_entry = i; break
    end
  end
  if bad_entry ~= nil then
    mutate_header_u32("hdr_entry_proto_invalid_proto",
      "entry_proto points to proto " .. bad_entry ..
      " violating entry nupvals/nparams", 36, bad_entry)
  end
  if p.max_phis > 0 then
    mutate_header_u32("hdr_max_phis_zero", "max_phis=0", 40, 0)
  end
  mutate_header_u32("hdr_max_phis_plus1", "max_phis=base+1", 40, p.max_phis + 1)
  mutate_header_u32("hdr_max_phis_limit", "max_phis=1048577 (> limit)", 40, 1048577)
  mutate_header_u32("hdr_max_phis_max", "max_phis=0xffffffff", 40, 0xffffffff)
  mutate_header_u32("hdr_section_count_0", "section_count=0", 44, 0)
  mutate_header_u32("hdr_section_count_12", "section_count=12", 44, 12)
  mutate_header_u32("hdr_section_count_14", "section_count=14", 44, 14)
  mutate_header_u32("hdr_section_count_max", "section_count=0xffffffff", 44, 0xffffffff)
  mutate_header_u32("hdr_reserved0_1", "reserved0=1", 48, 1)
  mutate_header_u32("hdr_reserved1_1", "reserved1=1", 52, 1)
  add_case("hdr_reserved2_lo1", "reserved2 low word=1",
           refresh_crc(put_u64_parts(base_data, 56, 1, 0)))
  add_case("hdr_reserved2_hi1", "reserved2 high word=1",
           refresh_crc(put_u64_parts(base_data, 56, 0, 1)))

  -- ---- Section table field mutations for all 13 sections ----
  for i = 0, SEC_COUNT - 1 do
    local ent = sec_ent(i)
    local off = rd_u32(base_data, ent)
    local len = rd_u32(base_data, ent + 4)
    local count = rd_u32(base_data, ent + 8)
    local tag = string.format("%02d_%s", i, SEC_NAMES[i + 1])
    add_case("sec_" .. tag .. "_reserved1", "section " .. i .. " reserved=1",
             refresh_crc(put_u32(base_data, ent + 12, 1)))
    add_case("sec_" .. tag .. "_off_plus1", "section " .. i .. " offset+1",
             refresh_crc(put_u32(base_data, ent, off + 1)))
    add_case("sec_" .. tag .. "_off_zero", "section " .. i .. " offset=0",
             refresh_crc(put_u32(base_data, ent, 0)))
    add_case("sec_" .. tag .. "_off_max", "section " .. i .. " offset=0xffffffff",
             refresh_crc(put_u32(base_data, ent, 0xffffffff)))
    add_case("sec_" .. tag .. "_len_plus1", "section " .. i .. " len+1",
             refresh_crc(put_u32(base_data, ent + 4, len + 1)))
    if len > 0 then
      add_case("sec_" .. tag .. "_len_minus1", "section " .. i .. " len-1",
               refresh_crc(put_u32(base_data, ent + 4, len - 1)))
    else
      add_case("sec_" .. tag .. "_len_one", "section " .. i .. " len=1 (count 0)",
               refresh_crc(put_u32(base_data, ent + 4, 1)))
    end
    add_case("sec_" .. tag .. "_count_plus1", "section " .. i .. " count+1",
             refresh_crc(put_u32(base_data, ent + 8, count + 1)))
    if count > 0 then
      add_case("sec_" .. tag .. "_count_minus1", "section " .. i .. " count-1",
               refresh_crc(put_u32(base_data, ent + 8, count - 1)))
    end
    add_case("sec_" .. tag .. "_count_limit",
             "section " .. i .. " count=limit+1 (" .. (SEC_MAX[i + 1] + 1) .. ")",
             refresh_crc(put_u32(base_data, ent + 8, SEC_MAX[i + 1] + 1)))
    add_case("sec_" .. tag .. "_count_max",
             "section " .. i .. " count=0xffffffff",
             refresh_crc(put_u32(base_data, ent + 8, 0xffffffff)))
  end

  -- ---- Truncation / extra / trailing bytes ----
  local sz = #base_data
  for _, n in ipairs({ 0, 1, 8, 32, 64, 271, 272, 273, sz - 1, sz - 16 }) do
    if n >= 0 and n < sz then
      add_case("trunc_" .. n, "truncated to " .. n .. " bytes", base_data:sub(1, n))
    end
  end
  add_case("trunc_payload_update_total", "truncated 1 byte and total_size updated",
           refresh_crc(put_u64_small(base_data:sub(1, sz - 1), 24, sz - 1)))
  add_case("append1_no_size", "1 extra trailing byte, header total_size unchanged",
           base_data .. "\0")
  add_case("append16_no_size", "16 extra trailing bytes, total_size unchanged",
           base_data .. string.rep("\0", 16))
  add_case("append1_size_update", "1 extra trailing byte with total_size updated",
           refresh_crc(put_u64_small(base_data .. "\0", 24, sz + 1)))
  add_case("prepend1", "1 extra leading byte",
           "\0" .. base_data)
  add_case("header_only_272", "truncated to header/section table only",
           base_data:sub(1, 272))

  -- ---- Proto field mutations ----
  for pi = 0, p.nprotos - 1 do
    local pr = p.protos[pi]
    local base_off = p.secs[0].off + pi * 40
    local function mfield(name, foff, val)
      add_case(string.format("proto%d_%s", pi, name),
               string.format("proto %d %s=%s", pi, name, tostring(val)),
               refresh_crc(put_u32(base_data, base_off + foff, val)))
    end
    mfield("nparams_plus1", 0, pr.nparams + 1)
    mfield("nparams_max", 0, 1048577)
    if pr.nparams > 0 then mfield("nparams_zero", 0, 0) end
    mfield("params_off_plus1", 4, pr.params_off + 1)
    mfield("params_off_max", 4, 0xffffffff)
    mfield("nconst_plus1", 8, pr.nconst + 1)
    mfield("nconst_max", 8, 1048577)
    if pr.nconst > 0 then mfield("nconst_zero", 8, 0) end
    mfield("const_off_plus1", 12, pr.const_off + 1)
    mfield("const_off_max", 12, 0xffffffff)
    mfield("nvalues_limit", 16, MAX_VALUES + 1)
    mfield("nvalues_max", 16, 0xffffffff)
    if pi == p.entry_proto then mfield("nvalues_zero", 16, 0) end
    if pr.nconst > 0 then mfield("nvalues_lt_nconst", 16, pr.nconst - 1) end
    mfield("nblocks_zero", 20, 0)
    mfield("nblocks_plus1", 20, pr.nblocks + 1)
    mfield("nblocks_limit", 20, 1048577)
    mfield("blocks_off_plus1", 24, pr.blocks_off + 1)
    mfield("blocks_off_max", 24, 0xffffffff)
    mfield("nupvals_limit", 28, MAX_UPVALS + 1)
    mfield("nupvals_max", 28, 0xffffffff)
    if pi == p.entry_proto then mfield("entry_nupvals1", 28, 1) end
    mfield("nchildren_plus1", 32, pr.nchildren + 1)
    mfield("nchildren_limit", 32, 1048577)
    if pr.nchildren > 0 then mfield("nchildren_zero", 32, 0) end
    mfield("children_off_plus1", 36, pr.children_off + 1)
    mfield("children_off_max", 36, 0xffffffff)
  end

  -- ---- Const field mutations ----
  local nstrdata = p.nstrdata
  for ci = 0, p.nconsts - 1 do
    local c = p.consts[ci]
    local base_off = p.secs[1].off + ci * 20
    local function mfield(name, foff, val, is64)
      local b = base_data
      if is64 then
        b = put_u64_parts(b, base_off + foff, val[1], val[2])
      else
        b = put_u32(b, base_off + foff, val)
      end
      add_case(string.format("const%d_%s", ci, name),
               string.format("const %d kind=%d %s", ci, c.kind, name),
               refresh_crc(b))
    end
    local function mkind_with_num(name, newkind)
      local b = put_u32(base_data, base_off, newkind)
      b = put_u64_parts(b, base_off + 4, 1, 0)
      add_case(string.format("const%d_%s", ci, name),
               string.format("const %d kind=%d %s", ci, c.kind, name),
               refresh_crc(b))
    end
    local function mkind_with_str(name, newkind)
      local b = put_u32(base_data, base_off, newkind)
      b = put_u32(b, base_off + 16, 1)
      add_case(string.format("const%d_%s", ci, name),
               string.format("const %d kind=%d %s", ci, c.kind, name),
               refresh_crc(b))
    end
    mfield("kind_5", 0, 5)
    mfield("kind_max", 0, 0xffffffff)
    if c.kind <= 2 then
      mfield("num_lo_nonzero", 4, { 1, 0 }, true)
      mfield("num_hi_nonzero", 4, { 0, 1 }, true)
      mfield("str_off_nonzero", 12, 1)
      mfield("str_len_nonzero", 16, 1)
      mkind_with_num("kind_str_bad", 4)
    elseif c.kind == 3 then
      mfield("str_off_nonzero", 12, 1)
      mfield("str_len_nonzero", 16, 1)
      mkind_with_num("kind_nil_with_bits", 0)
      mkind_with_num("kind_true_with_bits", 2)
      mkind_with_num("kind_str_with_bits", 4)
    else
      mfield("num_lo_nonzero", 4, { 1, 0 }, true)
      mfield("num_hi_nonzero", 4, { 0, 1 }, true)
      mfield("str_off_oob", 12, nstrdata + 1)
      mfield("str_len_oob", 16, nstrdata + 1)
      mfield("str_off_overflow", 12, 0xffffffff)
      mfield("str_len_max", 16, 0xffffffff)
      mkind_with_str("kind_num_with_str", 3)
      mkind_with_str("kind_nil_with_str", 0)
    end
  end

  -- ---- Block field mutations ----
  for bi = 0, p.nblocks - 1 do
    local b = p.blocks[bi]
    local base_off = p.secs[2].off + bi * 20
    local function mfield(name, foff, val)
      add_case(string.format("block%d_%s", bi, name),
               string.format("block %d %s=%s", bi, name, tostring(val)),
               refresh_crc(put_u32(base_data, base_off + foff, val)))
    end
    mfield("phis_off_plus1", 0, b.phis_off + 1)
    mfield("phis_off_max", 0, 0xffffffff)
    if bi == 0 then
      mfield("entry_nphis1", 4, 1)
    else
      mfield("nphis_plus1", 4, b.nphis + 1)
    end
    mfield("nphis_limit", 4, 1048577)
    if b.nphis > 0 then mfield("nphis_zero", 4, 0) end
    mfield("instrs_off_plus1", 8, b.instrs_off + 1)
    mfield("instrs_off_max", 8, 0xffffffff)
    mfield("ninstrs_plus1", 12, b.ninstrs + 1)
    mfield("ninstrs_max", 12, 0xffffffff)
    if b.ninstrs > 0 then mfield("ninstrs_zero", 12, 0) end
    mfield("term_plus1", 16, b.term + 1)
    mfield("term_max", 16, 0xffffffff)
    if b.term > 0 then mfield("term_minus1", 16, b.term - 1) end
  end

  -- ---- PHI / PHI arg mutations ----
  local phi_proto = {}
  local phiarg_proto = {}
  for pi = 0, p.nprotos - 1 do
    local pr = p.protos[pi]
    for bi = 0, pr.nblocks - 1 do
      local blk = p.blocks[pr.blocks_off + bi]
      for x = 0, blk.nphis - 1 do
        local gi = blk.phis_off + x
        phi_proto[gi] = pi
        local ph = p.phis[gi]
        for ai = 0, ph.nargs - 1 do phiarg_proto[ph.args_off + ai] = pi end
      end
    end
  end
  for gi = 0, p.nphis - 1 do
    local ph = p.phis[gi]
    local pr = p.protos[phi_proto[gi]]
    local base_off = p.secs[4].off + gi * 12
    local function mfield(name, foff, val)
      add_case(string.format("phi%d_%s", gi, name),
               string.format("phi %d %s=%s", gi, name, tostring(val)),
               refresh_crc(put_u32(base_data, base_off + foff, val)))
    end
    mfield("dst_zero", 0, 0)
    mfield("dst_max", 0, 0xffffffff)
    mfield("dst_oob", 0, pr.nvalues + 1)
    if pr.nconst > 0 then mfield("dst_const", 0, 1) end
    mfield("args_off_plus1", 4, ph.args_off + 1)
    mfield("args_off_max", 4, 0xffffffff)
    mfield("nargs_zero", 8, 0)
    mfield("nargs_gt_blocks", 8, pr.nblocks + 1)
    mfield("nargs_plus1", 8, ph.nargs + 1)
    mfield("nargs_max", 8, 0xffffffff)
  end
  for gi = 0, p.nphiargs - 1 do
    local a = p.phiargs[gi]
    local pr = p.protos[phiarg_proto[gi]]
    local base_off = p.secs[5].off + gi * 8
    local function mfield(name, foff, val)
      add_case(string.format("phiarg%d_%s", gi, name),
               string.format("phiarg %d %s=%s", gi, name, tostring(val)),
               refresh_crc(put_u32(base_data, base_off + foff, val)))
    end
    mfield("pred_oob", 0, pr.nblocks)
    mfield("pred_max", 0, 0xffffffff)
    mfield("val_zero", 4, 0)
    mfield("val_oob", 4, pr.nvalues + 1)
    mfield("val_max", 4, 0xffffffff)
  end
  for gi = 0, p.nphis - 1 do
    local ph = p.phis[gi]
    if ph.nargs >= 2 then
      local first = p.phiargs[ph.args_off]
      local second_off = p.secs[5].off + (ph.args_off + 1) * 8
      add_case(string.format("phi%d_duplicate_pred", gi),
               "phi " .. gi .. " duplicate predecessor " .. first.pred,
               refresh_crc(put_u32(base_data, second_off, first.pred)))
    end
  end

  -- ---- Instruction field mutations (every field of every instruction) ----
  local instr_proto = {}
  local callarg_proto = {}
  local callarg_owner = {}
  for pi = 0, p.nprotos - 1 do
    local pr = p.protos[pi]
    for bi = 0, pr.nblocks - 1 do
      local blk = p.blocks[pr.blocks_off + bi]
      for ii = 0, blk.ninstrs - 1 do
        local gi = blk.instrs_off + ii
        instr_proto[gi] = pi
        local ins = p.instrs[gi]
        if ins.op == 33 or ins.op == 34 or ins.op == 35 then
          for ai = 0, ins.nargs - 1 do
            callarg_proto[ins.args_off + ai] = pi
            callarg_owner[ins.args_off + ai] = gi
          end
        end
      end
    end
  end
  for gi = 0, p.ninstrs - 1 do
    local ins = p.instrs[gi]
    local pr = p.protos[instr_proto[gi]]
    local base_off = p.secs[3].off + gi * 44
    local function mfield(name, foff, val)
      add_case(string.format("instr%d_%s", gi, name),
               string.format("instr %d op=%s %s=%s", gi,
                 OP_NAMES[ins.op] or ("#" .. ins.op), name, tostring(val)),
               refresh_crc(put_u32(base_data, base_off + foff, val)))
    end
    mfield("op_zero", 0, 0)
    mfield("op_pow", 0, 6)
    mfield("op_idiv", 0, 40)
    mfield("op_tailcall", 0, 49)
    mfield("op_unknown", 0, 255)
    mfield("line_high", 4, 0x80000000)
    mfield("line_max", 4, 0xffffffff)

    -- dst field
    if ins.dst == NO_INDEX then
      mfield("dst_zero", 8, 0)
      mfield("dst_one", 8, 1)
    else
      mfield("dst_zero", 8, 0)
      mfield("dst_noindex", 8, NO_INDEX)
      mfield("dst_oob", 8, pr.nvalues + 1)
      if pr.nconst > 0 then mfield("dst_const", 8, 1) end
    end

    -- a field
    if ins.op == 36 then -- CLOSURE child proto
      mfield("a_child_oob", 12, p.nprotos)
      mfield("a_child_max", 12, 0xffffffff)
    elseif ins.op == 27 or ins.op == 28 then -- upval index
      mfield("a_upval_zero", 12, 0)
      mfield("a_upval_oob", 12, pr.nupvals + 1)
      mfield("a_upval_max", 12, 0xffffffff)
    elseif ins.a == NO_INDEX then
      mfield("a_zero", 12, 0)
      mfield("a_one", 12, 1)
    else
      mfield("a_zero", 12, 0)
      mfield("a_oob", 12, pr.nvalues + 1)
      mfield("a_max", 12, 0xffffffff)
    end

    -- b field
    if ins.op == 19 then -- TUPLEGET index
      mfield("b_high", 16, 0x80000000)
      mfield("b_max", 16, 0xffffffff)
    elseif ins.b == NO_INDEX then
      mfield("b_zero", 16, 0)
      mfield("b_one", 16, 1)
    else
      mfield("b_zero", 16, 0)
      mfield("b_oob", 16, pr.nvalues + 1)
      mfield("b_max", 16, 0xffffffff)
    end

    -- c field
    if ins.c == NO_INDEX then
      mfield("c_zero", 20, 0)
      mfield("c_one", 20, 1)
    else
      mfield("c_zero", 20, 0)
      mfield("c_oob", 20, pr.nvalues + 1)
      mfield("c_max", 20, 0xffffffff)
    end

    -- args_off / nargs
    if ins.args_off == 0 then
      mfield("args_off_one", 24, 1)
    else
      mfield("args_off_plus1", 24, ins.args_off + 1)
    end
    mfield("args_off_max", 24, 0xffffffff)
    if ins.nargs == 0 then
      mfield("nargs_one", 28, 1)
    else
      mfield("nargs_plus1", 28, ins.nargs + 1)
    end
    mfield("nargs_max", 28, 0xffffffff)

    -- multi
    if ins.multi == NO_INDEX then
      mfield("multi_zero", 32, 0)
      if ins.op ~= 33 and ins.op ~= 34 and ins.op ~= 35 then
        mfield("multi_one", 32, 1)
      end
    else
      mfield("multi_zero", 32, 0)
      mfield("multi_oob", 32, pr.nvalues + 1)
      -- Setting multi to NO_INDEX would be schema-valid (optional expansion),
      -- so it is deliberately not part of the malformed corpus.
    end

    -- srcs_off / nsrcs
    if ins.srcs_off == 0 then
      mfield("srcs_off_one", 36, 1)
    else
      mfield("srcs_off_plus1", 36, ins.srcs_off + 1)
    end
    mfield("srcs_off_max", 36, 0xffffffff)
    if ins.nsrcs == 0 then
      mfield("nsrcs_one", 40, 1)
    else
      mfield("nsrcs_plus1", 40, ins.nsrcs + 1)
    end
    mfield("nsrcs_max", 40, 0xffffffff)
  end

  -- ---- Explicit CLOSURE source / child mutations ----
  for gi = 0, p.ninstrs - 1 do
    local ins = p.instrs[gi]
    if ins.op == 36 then
      local pr = p.protos[instr_proto[gi]]
      local base_off = p.secs[3].off + gi * 44
      local child = p.protos[ins.a]
      add_case("closure" .. gi .. "_nsrcs_mismatch",
               "CLOSURE " .. gi .. " nsrcs mismatch child upvals",
               refresh_crc(put_u32(base_data, base_off + 40, ins.nsrcs + 1)))
      if child.nupvals > 0 then
        add_case("closure" .. gi .. "_nsrcs_zero",
                 "CLOSURE " .. gi .. " nsrcs=0 child has upvals",
                 refresh_crc(put_u32(base_data, base_off + 40, 0)))
      end
      add_case("closure" .. gi .. "_srcs_off_plus1",
               "CLOSURE " .. gi .. " srcs_off+1",
               refresh_crc(put_u32(base_data, base_off + 36, ins.srcs_off + 1)))
      for si = 0, ins.nsrcs - 1 do
        local sgi = ins.srcs_off + si
        local src = p.closuresrcs[sgi]
        local soff = p.secs[10].off + sgi * 8
        add_case("closure" .. gi .. "_src" .. si .. "_kind2",
                 "CLOSURE " .. gi .. " source " .. si .. " kind=2",
                 refresh_crc(put_u32(base_data, soff, 2)))
        add_case("closure" .. gi .. "_src" .. si .. "_kind_max",
                 "CLOSURE " .. gi .. " source " .. si .. " kind=0xffffffff",
                 refresh_crc(put_u32(base_data, soff, 0xffffffff)))
        if src.kind == 0 then
          add_case("closure" .. gi .. "_src" .. si .. "_val_zero",
                   "CLOSURE " .. gi .. " local source val=0",
                   refresh_crc(put_u32(base_data, soff + 4, 0)))
          add_case("closure" .. gi .. "_src" .. si .. "_val_oob",
                   "CLOSURE " .. gi .. " local source val out of range",
                   refresh_crc(put_u32(base_data, soff + 4, pr.nvalues + 1)))
        elseif src.kind == 1 then
          add_case("closure" .. gi .. "_src" .. si .. "_val_zero",
                   "CLOSURE " .. gi .. " upval source val=0",
                   refresh_crc(put_u32(base_data, soff + 4, 0)))
          add_case("closure" .. gi .. "_src" .. si .. "_val_oob",
                   "CLOSURE " .. gi .. " upval source val out of range",
                   refresh_crc(put_u32(base_data, soff + 4, pr.nupvals + 1)))
        end
      end
    end
  end

  -- ---- Terminator field mutations ----
  local term_proto = {}
  local retval_proto = {}
  for pi = 0, p.nprotos - 1 do
    local pr = p.protos[pi]
    for bi = 0, pr.nblocks - 1 do
      local blk = p.blocks[pr.blocks_off + bi]
      term_proto[blk.term] = pi
      local term = p.terms[blk.term]
      if term.op == 39 then
        for vi = 0, term.nvals - 1 do retval_proto[term.vals_off + vi] = pi end
      end
    end
  end
  for gi = 0, p.nterms - 1 do
    local t = p.terms[gi]
    local pr = p.protos[term_proto[gi]]
    local base_off = p.secs[6].off + gi * 32
    local function mfield(name, foff, val)
      add_case(string.format("term%d_%s", gi, name),
               string.format("term %d op=%s %s=%s", gi,
                 OP_NAMES[t.op] or ("#" .. t.op), name, tostring(val)),
               refresh_crc(put_u32(base_data, base_off + foff, val)))
    end
    mfield("op_zero", 0, 0)
    mfield("op_instr", 0, 1)
    mfield("op_tailcall", 0, 49)
    mfield("op_unknown", 0, 255)
    mfield("line_high", 4, 0x80000000)
    mfield("line_max", 4, 0xffffffff)
    if t.op == 37 then -- JMP
      mfield("a_target_oob", 8, pr.nblocks)
      mfield("a_target_max", 8, 0xffffffff)
      mfield("b_zero", 12, 0)
      mfield("c_zero", 16, 0)
      mfield("vals_off_one", 20, 1)
      mfield("nvals_one", 24, 1)
      mfield("multi_zero", 28, 0)
    elseif t.op == 38 then -- BR
      mfield("a_zero", 8, 0)
      mfield("a_oob", 8, pr.nvalues + 1)
      mfield("b_target_oob", 12, pr.nblocks)
      mfield("c_target_oob", 16, pr.nblocks)
      mfield("vals_off_one", 20, 1)
      mfield("nvals_one", 24, 1)
      mfield("multi_zero", 28, 0)
    elseif t.op == 39 then -- RETURN
      mfield("a_zero", 8, 0)
      mfield("b_zero", 12, 0)
      mfield("c_zero", 16, 0)
      mfield("vals_off_plus1", 20, t.vals_off + 1)
      mfield("vals_off_max", 20, 0xffffffff)
      mfield("nvals_plus1", 24, t.nvals + 1)
      mfield("nvals_max", 24, 0xffffffff)
      mfield("multi_zero", 28, 0)
      mfield("multi_oob", 28, pr.nvalues + 1)
      -- multi=NO_INDEX (0xffffffff) would be schema-valid for RETURN, so it
      -- is deliberately not part of the malformed corpus.
    end
  end

  -- ---- Params / callargs / retvals / childids element mutations ----
  local function element_mutations(sec_idx, elem_size, list_name, list,
                                    list_count, proto_of, fields)
    for gi = 0, list_count - 1 do
      local pr = p.protos[proto_of[gi]]
      local base_off = p.secs[sec_idx].off + gi * elem_size
      for _, f in ipairs(fields) do
        local val = f[1]
        if val == "oob" then val = pr.nvalues + 1
        elseif val == "nprotos" then val = p.nprotos
        elseif val == "nconst" then val = 1
        end
        add_case(string.format("%s%d_%s", list_name, gi, f[2]),
                 string.format("%s %d %s=%s", list_name, gi, f[2], tostring(val)),
                 refresh_crc(put_u32(base_data, base_off, val)))
      end
    end
  end
  local param_proto = {}
  for pi = 0, p.nprotos - 1 do
    local pr = p.protos[pi]
    for ci = 0, pr.nparams - 1 do param_proto[pr.params_off + ci] = pi end
  end
  element_mutations(7, 4, "param", p.params, p.nparams, param_proto, {
    { 0, "zero" }, { "oob", "oob" }, { 0xffffffff, "max" },
  })
  for gi = 0, p.nparams - 1 do
    local pr = p.protos[param_proto[gi]]
    if pr.nconst > 0 then
      local base_off = p.secs[7].off + gi * 4
      add_case(string.format("param%d_const", gi),
               "param " .. gi .. " id 1 collides with constant prefix",
               refresh_crc(put_u32(base_data, base_off, 1)))
    end
  end
  element_mutations(8, 4, "callarg", p.callargs, p.ncallargs, callarg_proto, {
    { 0, "zero" }, { "oob", "oob" }, { 0xffffffff, "max" },
  })
  element_mutations(9, 4, "retval", p.retvals, p.nretvals, retval_proto, {
    { 0, "zero" }, { "oob", "oob" }, { 0xffffffff, "max" },
  })
  for gi = 0, p.nchildids - 1 do
    local base_off = p.secs[12].off + gi * 4
    add_case("childid" .. gi .. "_oob", "childid " .. gi .. " out of range",
             refresh_crc(put_u32(base_data, base_off, p.nprotos)))
    add_case("childid" .. gi .. "_max", "childid " .. gi .. " max",
             refresh_crc(put_u32(base_data, base_off, 0xffffffff)))
  end

  -- ---- Unreferenced/trailing entries in each non-strdata section ----
  for i = 0, SEC_COUNT - 1 do
    if i ~= 11 then
      local datas, counts = {}, {}
      for j = 0, SEC_COUNT - 1 do
        datas[j] = p.secs[j].data
        counts[j] = p.secs[j].count
      end
      datas[i] = datas[i] .. string.rep("\0", SEC_ELEM[i + 1])
      counts[i] = counts[i] + 1
      local bytes = build_file_from_sections(p, datas, counts)
      add_case("trailing_" .. SEC_NAMES[i + 1],
               "extra unreferenced trailing entry in section " .. i,
               bytes)
    end
  end

  -- ---- Synthetic limit files (canonical layout, valid CRC) ----
  local function synth_limit(name, sec_idx, count)
    local datas, counts = {}, {}
    for j = 0, SEC_COUNT - 1 do
      datas[j] = ""
      counts[j] = 0
    end
    datas[sec_idx] = string.rep("\0", count * SEC_ELEM[sec_idx + 1])
    counts[sec_idx] = count
    local bytes = build_file_from_sections(p, datas, counts)
    add_case(name, "synthetic canonical section " .. sec_idx ..
             " count=" .. count .. " exceeds limit", bytes, true)
  end
  synth_limit("synth_protos_limit", 0, SEC_MAX[1] + 1)
  synth_limit("synth_phis_limit", 4, SEC_MAX[5] + 1)
  synth_limit("synth_phiargs_limit", 5, SEC_MAX[6] + 1)
  synth_limit("synth_params_limit", 7, SEC_MAX[8] + 1)
  synth_limit("synth_strdata_limit", 11, SEC_MAX[12] + 1)
  synth_limit("synth_closuresrcs_limit", 10, SEC_MAX[11] + 1)
  -- File-size limit (>16 MiB): rejected by file reader/size check.
  local over = string.rep("\0", MAX_FILE + 1)
  add_case("synth_file_over_16m", "synthetic file of 16 MiB + 1 bytes",
           over, true)

  -- Write manifest + files.
  local manifest_path = outdir .. "/manifest.tsv"
  local mf, merr = io.open(manifest_path, "wb")
  if not mf then fail("cannot write manifest: " .. tostring(merr)) end
  for idx = 1, #cases do
    local c = cases[idx]
    local fname = string.format("%04d_%s.vmprog", idx, c.name)
    write_file(outdir .. "/" .. fname, c.bytes)
    mf:write(fname .. "\t" .. c.name .. "\t" .. c.desc .. "\n")
  end
  mf:close()
  io.write(string.format("MUTATIONS_OK count=%d manifest=%s\n",
                         #cases, manifest_path))
end

-- Generate a few mutations that remain *valid* per format and must be
-- accepted by the loader (guards against over-rejection).
local function gen_valid_mutations(base_path, outdir)
  local base_data = read_file(base_path)
  local p = parse(base_data)
  validate(p)
  local out = {}
  -- Change a numeric constant's bit pattern to canonical NaN bits.
  local found_num = nil
  for i = 0, p.nconsts - 1 do
    if p.consts[i].kind == 3 then found_num = i; break end
  end
  if found_num == nil then fail("base program has no numeric constant") end
  local b = put_u64_parts(base_data, p.secs[1].off + found_num * 20 + 4,
                          0, 0x7ff80000)
  b = refresh_crc(b)
  local mp = parse(b); validate(mp)
  out[#out + 1] = { name = "valid_num_bits_nan", bytes = b }
  -- Append unreferenced byte to strdata (canonical layout/size updated).
  local datas, counts = {}, {}
  for j = 0, SEC_COUNT - 1 do
    datas[j] = p.secs[j].data
    counts[j] = p.secs[j].count
  end
  datas[11] = datas[11] .. "\0"
  counts[11] = counts[11] + 1
  local b2 = build_file_from_sections(p, datas, counts)
  local mp2 = parse(b2); validate(mp2)
  out[#out + 1] = { name = "valid_extra_strdata", bytes = b2 }
  -- Optional multi expansion field: RETURN multi=NO_INDEX is schema-valid.
  for gi = 0, p.nterms - 1 do
    local t = p.terms[gi]
    if t.op == 39 and t.multi ~= NO_INDEX then
      local base_off = p.secs[6].off + gi * 32
      local b3 = refresh_crc(put_u32(base_data, base_off + 28, NO_INDEX))
      local mp3 = parse(b3); validate(mp3)
      out[#out + 1] = { name = "valid_return_multi_noindex", bytes = b3 }
      break
    end
  end
  -- Optional CALL multi field: CALL multi=NO_INDEX is schema-valid.
  for gi = 0, p.ninstrs - 1 do
    local ins = p.instrs[gi]
    if (ins.op == 33 or ins.op == 34 or ins.op == 35) and
       ins.multi ~= NO_INDEX then
      local base_off = p.secs[3].off + gi * 44
      local b4 = refresh_crc(put_u32(base_data, base_off + 32, NO_INDEX))
      local mp4 = parse(b4); validate(mp4)
      out[#out + 1] = { name = "valid_call_multi_noindex", bytes = b4 }
      break
    end
  end
  local mf = assert(io.open(outdir .. "/valid_manifest.tsv", "wb"))
  for idx = 1, #out do
    local fname = string.format("valid_%02d_%s.vmprog", idx, out[idx].name)
    write_file(outdir .. "/" .. fname, out[idx].bytes)
    mf:write(fname .. "\t" .. out[idx].name .. "\n")
  end
  mf:close()
  io.write(string.format("VALID_MUTATIONS_OK count=%d\n", #out))
end

local function main()
  local cmd = arg[1]
  if cmd == "verify" and #arg == 2 then
    verify_file(arg[2])
  elseif cmd == "gen_mutations" and #arg == 3 then
    gen_mutations(arg[2], arg[3])
  elseif cmd == "gen_valid_mutations" and #arg == 3 then
    gen_valid_mutations(arg[2], arg[3])
  else
    fail("usage: vmprog_tool.lua verify <file> | " ..
         "gen_mutations <base> <outdir> | " ..
         "gen_valid_mutations <base> <outdir>")
  end
end

local ok, err = pcall(main)
if not ok then
  io.stderr:write("vmprog_tool: " .. tostring(err) .. "\n")
  os.exit(1)
end
