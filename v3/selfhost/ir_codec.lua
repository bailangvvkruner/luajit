-- v3/selfhost/ir_codec.lua
-- Versioned deterministic binary IR codec (v1), pure Lua 5.1.
-- Format (all integers are unsigned big-endian; no host endianness/locale):
--   magic        6 bytes  "LJ3IR\000"
--   version      u32      1
--   schema       u32      2 (adds TAILCALL terminator layout)
--   op_count     u32      number of canonical opcodes (must match opcodes.lua)
--   opentries    for each canonical opcode in OPCODE_NAMES order:
--                  opcode id u32, name length u32, name bytes
--   op_hash      u32      FNV-1a 32 of version..schema..op_count..opentries
--   proto_root   recursive proto encoding (see below)
--   total_hash   u32      FNV-1a 32 of magic..op_hash..proto_root
--
-- Proto encoding:
--   name str, chunkname str, nparams u32, is_vararg u8(0/1), nupvals u32,
--   nconst u32, nvalues u32,
--   consts[1..nconst]: tag u8 (0 nil, 1 false, 2 true, 3 number, 4 string);
--     number = 8 bytes IEEE-754 binary64 hi/lo (NaN canonicalized to
--     0x7ff8000000000000); string = u32 length + bytes (binary/NUL safe),
--   params[1..nparams] value u32,
--   blocks count u32; per block:
--     id u32, phis count u32; phi = dst u32, arg count u32,
--       args = pred u32, val u32;
--     instrs count u32; ins = line flag u8(0 missing/1 present) + line u32
--       (if present), opcode u32, then fixed operands per opcode layout
--       (args/vals lists count u32 + items; optional multi flag u8 + u32;
--       CLOSURE srcs count u32 + (kind u8 + val-or-idx u32));
--     term = line flag + line, opcode u32, JMP target u32 / BR cond,t,f u32 /
--       RETURN vals count + items + optional multi flag/value;
--   child protos count u32; each child proto recursively.
--
-- API:
--   serialize(proto, O)          -> bytes (raises on invalid IR/opmap)
--   deserialize(bytes, O)        -> proto | nil, err (applies ir.verify)
--   bind_ir(ir_module)           optional dependency injection (guest use)
--   hash(bytes [, seed])         deterministic 32-bit hash helper
--
-- Deserialization validates input size, magic/version/schema, opcode binding
-- and both hashes first, then applies all count/depth/budget limits BEFORE
-- allocating or looping. It rejects truncation, trailing bytes, bad tags,
-- unknown opcodes, opcode mismatch, over-limit counts/strings/depth, and
-- verifies the decoded proto with ir.verify(proto, O).

local M = {}

local MAGIC = "LJ3IR\000"
local VERSION = 1
local SCHEMA = 2
local MAX_BYTES = 32 * 1024 * 1024

M.MAGIC = MAGIC
M.VERSION = VERSION
M.SCHEMA = SCHEMA
M.MAX_BYTES = MAX_BYTES

local CH = {}
for i = 0, 255 do CH[i + 1] = string.char(i) end
local BYTE0 = CH[1]
local BYTE1 = CH[2]

local XOR4 = {}
do
  local function xorb(a, b)
    local r, bit = 0, 1
    for _ = 1, 4 do
      local aa = math.floor(a / bit) % 2
      local bb = math.floor(b / bit) % 2
      if aa ~= bb then r = r + bit end
      bit = bit * 2
    end
    return r
  end
  for a = 0, 15 do
    for b = 0, 15 do XOR4[a * 16 + b] = xorb(a, b) end
  end
end

local function xor8(a, b)
  local al = a % 16; local ah = (a - al) / 16
  local bl = b % 16; local bh = (b - bl) / 16
  return XOR4[ah * 16 + bh] * 16 + XOR4[al * 16 + bl]
end

local function mul32(a, b)
  local a0 = a % 65536; local a1 = (a - a0) / 65536
  local b0 = b % 65536; local b1 = (b - b0) / 65536
  local lo = a0 * b0
  local cross = ((a1 * b0) % 65536 + (a0 * b1) % 65536) % 65536
  local high = (math.floor(lo / 65536) + cross) % 65536
  return high * 65536 + lo % 65536
end

local function hash_range(s, h, first, last)
  h = h or 2166136261
  first = first or 1
  last = last or #s
  for i = first, last do
    local low = h % 256
    h = mul32(h - low + xor8(low, string.byte(s, i)), 16777619)
  end
  return h
end

M.hash = function(s, h) return hash_range(s, h, 1, #s) end
M.hash_bytes = M.hash

local ir_mod = nil

function M.bind_ir(mod)
  ir_mod = mod
end

local function ensure_ir()
  if ir_mod ~= nil then return ir_mod end
  if type(debug) == "table" and type(debug.getinfo) == "function" and
     type(loadfile) == "function" then
    local info = debug.getinfo(1, "S")
    local src = info and info.source
    if type(src) == "string" and string.sub(src, 1, 1) == "@" then
      local path = string.sub(src, 2)
      local dir = nil
      for i = #path, 1, -1 do
        if string.sub(path, i, i) == "/" then
          dir = string.sub(path, 1, i)
          break
        end
      end
      if dir ~= nil then
        local fn = loadfile(dir .. "ir.lua")
        if fn ~= nil then
          local ok, mod = pcall(fn)
          if ok and type(mod) == "table" then ir_mod = mod end
        end
      end
    end
  end
  return ir_mod
end

local function fail(msg)
  error("IR codec: " .. msg, 0)
end

local function be32(n)
  local b1 = math.floor(n / 16777216) % 256
  local b2 = math.floor(n / 65536) % 256
  local b3 = math.floor(n / 256) % 256
  local b4 = n % 256
  return string.char(b1, b2, b3, b4)
end

local function u32_checked(n, what)
  if type(n) ~= "number" or n ~= n or n ~= math.floor(n) or
     n < 0 or n > 4294967295 then
    fail("bad " .. (what or "u32") .. " value " .. tostring(n))
  end
  return be32(n)
end

local BIN_OPS = {
  ADD = true, SUB = true, MUL = true, DIV = true, MOD = true, POW = true,
  CONCAT = true, EQ = true, NE = true, LT = true, LE = true, GT = true,
  GE = true, IDIV = true, BAND = true, BOR = true, BXOR = true,
  SHL = true, SHR = true, SAR = true,
}
local UN_OPS = { UNM = true, NOT = true, LEN = true, BNOT = true }

local function write_proto(chunks, proto, ir, OO, by_id, depth, seen)
  local LIMITS = ir.LIMITS
  if depth > LIMITS.depth then fail("serialize proto nesting too deep") end
  if type(proto) ~= "table" then fail("serialize proto is not a table") end
  if seen[proto] then fail("serialize proto cycle or shared child proto") end
  seen[proto] = true

  local function add(s) chunks[#chunks + 1] = s end
  local function w_u32(v, what) add(u32_checked(v, what)) end
  local function w_str(s, what)
    if type(s) ~= "string" then
      fail("serialize " .. (what or "string") .. " is not a string")
    end
    if #s > LIMITS.str_len then
      fail("serialize " .. (what or "string") .. " length limit exceeded")
    end
    add(u32_checked(#s, "string length"))
    add(s)
  end
  local function w_line(x)
    if x == nil then
      add(BYTE0)
    else
      if type(x) ~= "number" or x ~= x or x ~= math.floor(x) or
         x < 0 or x > LIMITS.line then
        fail("serialize bad line metadata")
      end
      add(BYTE1)
      add(be32(x))
    end
  end
  local function w_val(x, what) w_u32(x, what or "value id") end
  local function w_flag(b, what)
    if b == nil or b == false then add(BYTE0)
    elseif b == true then add(BYTE1)
    else fail("serialize bad " .. (what or "flag")) end
  end
  local function w_opt_val(v, what)
    if v == nil then add(BYTE0)
    else
      add(BYTE1)
      w_val(v, what)
    end
  end
  local function w_args(args, what)
    if type(args) ~= "table" then
      fail("serialize " .. (what or "args") .. " is not a table")
    end
    w_u32(#args, what .. " count")
    for i = 1, #args do w_val(args[i], what) end
  end

  w_str(proto.name, "proto name")
  w_str(proto.chunkname, "proto chunkname")
  w_u32(proto.nparams, "nparams")
  w_flag(proto.is_vararg, "is_vararg")
  w_u32(proto.nupvals or 0, "nupvals")
  w_u32(proto.nconst, "nconst")
  w_u32(proto.nvalues, "nvalues")

  local consts = proto.consts
  if type(consts) ~= "table" then fail("serialize consts is not a table") end
  for i = 1, proto.nconst do
    local c = consts[i]
    local tc = type(c)
    if c == nil then add(BYTE0)
    elseif c == false then add(CH[2])
    elseif c == true then add(CH[3])
    elseif tc == "number" then
      add(CH[4])
      local hi, lo = ir.number_to_bits(c)
      add(be32(hi))
      add(be32(lo))
    elseif tc == "string" then
      add(CH[5])
      w_str(c, "constant string")
    else
      fail("serialize bad constant type at k" .. tostring(i) .. ": " .. tc)
    end
  end

  local params = proto.params
  if type(params) ~= "table" or #params ~= proto.nparams then
    fail("serialize params length mismatch")
  end
  for i = 1, proto.nparams do w_val(params[i], "param") end

  local blocks = proto.blocks
  if type(blocks) ~= "table" then fail("serialize blocks is not a table") end
  w_u32(#blocks, "blocks count")
  for bi = 1, #blocks do
    local b = blocks[bi]
    if type(b) ~= "table" then fail("serialize block is not a table") end
    w_u32(b.id, "block id")
    local phis = b.phis
    if type(phis) ~= "table" then fail("serialize phis is not a table") end
    w_u32(#phis, "phis count")
    for pi = 1, #phis do
      local phi = phis[pi]
      if type(phi) ~= "table" then fail("serialize phi is not a table") end
      w_val(phi.dst, "phi dst")
      local args = phi.args
      if type(args) ~= "table" then fail("serialize phi args is not a table") end
      w_u32(#args, "phi args count")
      for ai = 1, #args do
        local arg = args[ai]
        if type(arg) ~= "table" then fail("serialize phi arg is not a table") end
        w_val(arg.pred, "phi pred")
        w_val(arg.val, "phi arg val")
      end
    end

    local instrs = b.instrs
    if type(instrs) ~= "table" then fail("serialize instrs is not a table") end
    w_u32(#instrs, "instrs count")
    for ii = 1, #instrs do
      local ins = instrs[ii]
      if type(ins) ~= "table" then fail("serialize instruction is not a table") end
      w_line(ins.line)
      local op = ins[1]
      local nm = by_id[op]
      if nm == nil or nm == "JMP" or nm == "BR" or
         nm == "RETURN" or nm == "TAILCALL" then
        fail("serialize bad instruction opcode " .. tostring(op))
      end
      w_u32(op, "instruction opcode")
      if BIN_OPS[nm] then
        w_val(ins[2], "dst")
        w_val(ins[3], "a")
        w_val(ins[4], "b")
        w_flag(ins[5], "compound flag")
      elseif UN_OPS[nm] then
        w_val(ins[2], "dst")
        w_val(ins[3], "a")
      elseif nm == "TONUM" then
        w_val(ins[2], "dst")
        w_val(ins[3], "a")
        w_u32(ins[4], "TONUM kind")
      elseif nm == "FORCMP" then
        w_val(ins[2], "dst")
        w_val(ins[3], "i")
        w_val(ins[4], "limit")
        w_val(ins[5], "step")
      elseif nm == "TUPLEGET" then
        w_val(ins[2], "dst")
        w_val(ins[3], "tuple")
        w_u32(ins[4], "TUPLEGET index")
      elseif nm == "VARARG1" or nm == "VARARGM" or nm == "VARGT" then
        w_val(ins[2], "dst")
      elseif nm == "CELLNEW" or nm == "CELLGET" then
        w_val(ins[2], "dst")
        w_val(ins[3], "val")
      elseif nm == "CELLSET" then
        w_val(ins[2], "cell")
        w_val(ins[3], "val")
      elseif nm == "GETGLOBAL" or nm == "SETGLOBAL" then
        w_val(ins[2], "a")
        w_val(ins[3], "b")
      elseif nm == "GETUPVAL" then
        w_val(ins[2], "dst")
        w_u32(ins[3], "upvalue index")
      elseif nm == "SETUPVAL" then
        w_u32(ins[2], "upvalue index")
        w_val(ins[3], "val")
      elseif nm == "GETTABLE" then
        w_val(ins[2], "dst")
        w_val(ins[3], "table")
        w_val(ins[4], "key")
      elseif nm == "SETTABLE" then
        w_val(ins[2], "table")
        w_val(ins[3], "key")
        w_val(ins[4], "val")
      elseif nm == "NEWTABLE" then
        w_val(ins[2], "dst")
      elseif nm == "SETLISTM" then
        w_val(ins[2], "table")
        w_u32(ins[3], "SETLISTM start")
        w_val(ins[4], "values")
      elseif nm == "CALL0" then
        w_val(ins[2], "callee")
        w_args(ins[3], "call args")
        w_opt_val(ins[4], "call multi")
      elseif nm == "CALL1" or nm == "CALLM" then
        w_val(ins[2], "dst")
        w_val(ins[3], "callee")
        w_args(ins[4], "call args")
        w_opt_val(ins[5], "call multi")
      elseif nm == "CLOSURE" then
        w_val(ins[2], "dst")
        w_u32(ins[3], "closure proto index")
        local srcs = ins[4]
        if type(srcs) ~= "table" then fail("serialize CLOSURE srcs is not a table") end
        w_u32(#srcs, "CLOSURE srcs count")
        for si = 1, #srcs do
          local src = srcs[si]
          if type(src) ~= "table" then fail("serialize CLOSURE source is not a table") end
          if src.kind == 0 then
            add(BYTE0)
            w_val(src.val, "CLOSURE source val")
          elseif src.kind == 1 then
            add(BYTE1)
            w_u32(src.idx, "CLOSURE source idx")
          else
            fail("serialize bad CLOSURE source kind")
          end
        end
      else
        fail("serialize unknown instruction opcode " .. tostring(op))
      end
    end

    local t = b.term
    if type(t) ~= "table" then fail("serialize block has no terminator") end
    w_line(t.line)
    local top = t[1]
    local tnm = by_id[top]
    if tnm ~= "JMP" and tnm ~= "BR" and tnm ~= "RETURN" and
       tnm ~= "TAILCALL" then
      fail("serialize bad terminator opcode " .. tostring(top))
    end
    w_u32(top, "terminator opcode")
    if tnm == "JMP" then
      w_u32(t.target, "JMP target")
    elseif tnm == "BR" then
      w_val(t.cond, "BR cond")
      w_u32(t.t, "BR t")
      w_u32(t.f, "BR f")
    elseif tnm == "TAILCALL" then
      w_val(t.callee, "TAILCALL callee")
      w_args(t.args, "TAILCALL args")
      w_opt_val(t.multi, "tailcall multi")
    else
      local vals = t.vals
      if type(vals) ~= "table" then fail("serialize RETURN vals is not a table") end
      w_u32(#vals, "RETURN vals count")
      for vi = 1, #vals do w_val(vals[vi], "RETURN val") end
      w_opt_val(t.multi, "return multi")
    end
  end

  local protos = proto.protos
  if type(protos) ~= "table" then fail("serialize protos is not a table") end
  w_u32(#protos, "child protos count")
  for i = 1, #protos do
    write_proto(chunks, protos[i], ir, OO, by_id, depth + 1, seen)
  end
end

function M.serialize(proto, O)
  local ir = ensure_ir()
  if ir == nil then fail("ir module not available") end
  if type(proto) ~= "table" then fail("proto is not a table") end
  local pname = type(proto.name) == "string" and proto.name or "?"
  local OO, oerr = ir.normalize_ops(O, pname)
  if not OO then fail(oerr or "bad opcode map") end
  local ok, verr = ir.verify(proto, O)
  if not ok then fail(verr or "IR verify failed") end

  local by_id = {}
  local names = ir.OPCODE_NAMES
  for i = 1, #names do
    local nm = names[i]
    by_id[OO[nm]] = nm
  end

  local hdr = {}
  local function h_u32(n) hdr[#hdr + 1] = u32_checked(n, "header u32") end
  h_u32(VERSION)
  h_u32(SCHEMA)
  h_u32(#names)
  for i = 1, #names do
    local nm = names[i]
    h_u32(OO[nm])
    h_u32(#nm)
    hdr[#hdr + 1] = nm
  end
  local hdr_body = table.concat(hdr)
  local op_hash = hash_range(hdr_body)
  local pchunks = {}
  write_proto(pchunks, proto, ir, OO, by_id, 0, {})
  local body = table.concat(pchunks)
  local content = MAGIC .. hdr_body .. be32(op_hash) .. body
  local total_hash = hash_range(content)
  return content .. be32(total_hash)
end

-- ---------------------------------------------------------------------------
-- Deserializer
-- ---------------------------------------------------------------------------
local function need(r, n, what)
  if n > r.limit - r.pos + 1 then
    fail("truncated " .. what)
  end
end

local function read_u8(r, what)
  if r.pos > r.limit then fail("truncated " .. what) end
  local b = string.byte(r.bytes, r.pos)
  r.pos = r.pos + 1
  return b
end

local function read_u32(r, what)
  need(r, 4, what)
  local p = r.pos
  local a, b, c, d = string.byte(r.bytes, p, p + 3)
  r.pos = p + 4
  return ((a * 256 + b) * 256 + c) * 256 + d
end

local function read_str(r, what, maxlen, limit)
  local len = read_u32(r, what .. " length")
  local cap = limit
  if maxlen ~= nil and maxlen < cap then cap = maxlen end
  if len > cap then
    fail(what .. " length limit exceeded (" .. tostring(len) .. ")")
  end
  need(r, len, what)
  local s = ""
  if len > 0 then
    s = string.sub(r.bytes, r.pos, r.pos + len - 1)
    r.pos = r.pos + len
  end
  return s
end

local function read_count(r, what, max, min_item)
  local n = read_u32(r, what .. " count")
  if n > max then
    fail(what .. " count limit exceeded (" .. tostring(n) .. ", limit " ..
      tostring(max) .. ")")
  end
  if min_item ~= nil and min_item > 0 then
    local avail = r.limit - r.pos + 1
    if n > math.floor(avail / min_item) then
      fail("truncated " .. what .. " (count " .. tostring(n) .. ")")
    end
  end
  return n
end

local function read_line(r, what, LIMITS)
  local flag = read_u8(r, what .. " line flag")
  if flag == 0 then return nil end
  if flag ~= 1 then fail("bad " .. what .. " line flag " .. tostring(flag)) end
  local v = read_u32(r, what .. " line")
  if v > LIMITS.line then
    fail(what .. " line limit exceeded (" .. tostring(v) .. ")")
  end
  return v
end

local function read_flag(r, what)
  local flag = read_u8(r, what .. " flag")
  if flag == 0 then return false end
  if flag == 1 then return true end
  fail("bad " .. what .. " flag " .. tostring(flag))
end

local function read_proto(r, ir, OO, by_id, budget, depth)
  local LIMITS = ir.LIMITS
  if depth > LIMITS.depth then
    fail("proto nesting too deep (limit " .. tostring(LIMITS.depth) .. ")")
  end
  budget.protos = budget.protos + 1
  if budget.protos > LIMITS.protos_total then
    fail("proto count limit exceeded (limit " .. tostring(LIMITS.protos_total) .. ")")
  end

  local name = read_str(r, "proto name", nil, LIMITS.str_len)
  local chunkname = read_str(r, "proto chunkname", nil, LIMITS.str_len)
  local nparams = read_u32(r, "proto nparams")
  if nparams > LIMITS.params then
    fail("nparams limit exceeded (" .. tostring(nparams) .. ")")
  end
  local vararg_flag = read_u8(r, "proto vararg flag")
  if vararg_flag > 1 then fail("bad vararg flag") end
  local nupvals = read_u32(r, "proto nupvals")
  if nupvals > LIMITS.nupvals then
    fail("nupvals limit exceeded (" .. tostring(nupvals) .. ")")
  end
  local nconst = read_u32(r, "proto nconst")
  if nconst > LIMITS.consts_per then
    fail("constants count limit exceeded (" .. tostring(nconst) .. ", limit " ..
      tostring(LIMITS.consts_per) .. ")")
  end
  local nvalues = read_u32(r, "proto nvalues")
  if nvalues > LIMITS.values_per then
    fail("values count limit exceeded (" .. tostring(nvalues) .. ", limit " ..
      tostring(LIMITS.values_per) .. ")")
  end
  if nconst > nvalues then fail("bad nconst/nvalues") end
  budget.consts = budget.consts + nconst
  if budget.consts > LIMITS.consts_total then
    fail("total constants limit exceeded (limit " .. tostring(LIMITS.consts_total) .. ")")
  end
  budget.values = budget.values + nvalues
  if budget.values > LIMITS.values_total then
    fail("total values limit exceeded (limit " .. tostring(LIMITS.values_total) .. ")")
  end
  if nconst > r.limit - r.pos + 1 then fail("truncated constants") end

  local consts = {}
  for i = 1, nconst do
    local tag = read_u8(r, "constant tag")
    if tag == 0 then
      -- nil constant occupies a slot but is absent from the table.
    elseif tag == 1 then
      consts[i] = false
    elseif tag == 2 then
      consts[i] = true
    elseif tag == 3 then
      need(r, 8, "constant number")
      local hi = read_u32(r, "constant number hi")
      local lo = read_u32(r, "constant number lo")
      consts[i] = ir.bits_to_number(hi, lo)
    elseif tag == 4 then
      consts[i] = read_str(r, "constant string", nil, LIMITS.str_len)
    else
      fail("unknown constant tag " .. tostring(tag) .. " at k" .. tostring(i))
    end
  end

  need(r, nparams * 4, "params")
  local params = {}
  for i = 1, nparams do params[i] = read_u32(r, "param") end

  local nblocks = read_count(r, "blocks", LIMITS.blocks_per, 21)
  if nblocks < 1 then fail("proto has no blocks") end
  budget.blocks = budget.blocks + nblocks
  if budget.blocks > LIMITS.blocks_total then
    fail("total blocks limit exceeded (limit " .. tostring(LIMITS.blocks_total) .. ")")
  end
  local blocks = {}
  for bi = 1, nblocks do
    local id = read_u32(r, "block id")
    if id ~= bi then fail("block ids not dense") end

    local nphis = read_count(r, "phis", LIMITS.phis_total, 8)
    budget.phis = budget.phis + nphis
    if budget.phis > LIMITS.phis_total then
      fail("total phis limit exceeded (limit " .. tostring(LIMITS.phis_total) .. ")")
    end
    local phis = {}
    for pi = 1, nphis do
      local dst = read_u32(r, "phi dst")
      local nargs = read_count(r, "phi args", LIMITS.phi_args, 8)
      budget.phi_args = budget.phi_args + nargs
      if budget.phi_args > LIMITS.phi_args_total then
        fail("total phi args limit exceeded (limit " ..
          tostring(LIMITS.phi_args_total) .. ")")
      end
      local args = {}
      for ai = 1, nargs do
        local pred = read_u32(r, "phi pred")
        local val = read_u32(r, "phi arg val")
        args[ai] = { pred = pred, val = val }
      end
      phis[pi] = { dst = dst, args = args }
    end

    local ninstrs = read_count(r, "instructions", LIMITS.instrs_total, 9)
    budget.instrs = budget.instrs + ninstrs
    if budget.instrs > LIMITS.instrs_total then
      fail("total instructions limit exceeded (limit " ..
        tostring(LIMITS.instrs_total) .. ")")
    end
    local instrs = {}
    for ii = 1, ninstrs do
      local line = read_line(r, "instruction", LIMITS)
      local op = read_u32(r, "instruction opcode")
      local nm = by_id[op]
      if nm == nil or nm == "JMP" or nm == "BR" or
         nm == "RETURN" or nm == "TAILCALL" then
        fail("bad instruction opcode " .. tostring(op))
      end
      local ins = { line = line }
      ins[1] = op
      if BIN_OPS[nm] then
        ins[2] = read_u32(r, "dst")
        ins[3] = read_u32(r, "a")
        ins[4] = read_u32(r, "b")
        if read_flag(r, "compound") then ins[5] = true end
      elseif UN_OPS[nm] then
        ins[2] = read_u32(r, "dst")
        ins[3] = read_u32(r, "a")
      elseif nm == "TONUM" then
        ins[2] = read_u32(r, "dst")
        ins[3] = read_u32(r, "a")
        ins[4] = read_u32(r, "TONUM kind")
      elseif nm == "FORCMP" then
        ins[2] = read_u32(r, "dst")
        ins[3] = read_u32(r, "i")
        ins[4] = read_u32(r, "limit")
        ins[5] = read_u32(r, "step")
      elseif nm == "TUPLEGET" then
        ins[2] = read_u32(r, "dst")
        ins[3] = read_u32(r, "tuple")
        ins[4] = read_u32(r, "TUPLEGET index")
      elseif nm == "VARARG1" or nm == "VARARGM" or nm == "VARGT" then
        ins[2] = read_u32(r, "dst")
      elseif nm == "CELLNEW" or nm == "CELLGET" then
        ins[2] = read_u32(r, "dst")
        ins[3] = read_u32(r, "val")
      elseif nm == "CELLSET" then
        ins[2] = read_u32(r, "cell")
        ins[3] = read_u32(r, "val")
      elseif nm == "GETGLOBAL" or nm == "SETGLOBAL" then
        ins[2] = read_u32(r, "a")
        ins[3] = read_u32(r, "b")
      elseif nm == "GETUPVAL" then
        ins[2] = read_u32(r, "dst")
        ins[3] = read_u32(r, "upvalue index")
      elseif nm == "SETUPVAL" then
        ins[2] = read_u32(r, "upvalue index")
        ins[3] = read_u32(r, "val")
      elseif nm == "GETTABLE" then
        ins[2] = read_u32(r, "dst")
        ins[3] = read_u32(r, "table")
        ins[4] = read_u32(r, "key")
      elseif nm == "SETTABLE" then
        ins[2] = read_u32(r, "table")
        ins[3] = read_u32(r, "key")
        ins[4] = read_u32(r, "val")
      elseif nm == "NEWTABLE" then
        ins[2] = read_u32(r, "dst")
      elseif nm == "SETLISTM" then
        ins[2] = read_u32(r, "table")
        ins[3] = read_u32(r, "SETLISTM start")
        ins[4] = read_u32(r, "values")
      elseif nm == "CALL0" then
        ins[2] = read_u32(r, "callee")
        local na = read_count(r, "call args", LIMITS.call_args, 4)
        budget.call_args = budget.call_args + na
        if budget.call_args > LIMITS.call_args_total then
          fail("total call args limit exceeded (limit " ..
            tostring(LIMITS.call_args_total) .. ")")
        end
        local args = {}
        for ai = 1, na do args[ai] = read_u32(r, "call arg") end
        ins[3] = args
        if read_flag(r, "call multi") then
          ins[4] = read_u32(r, "call multi")
        end
      elseif nm == "CALL1" or nm == "CALLM" then
        ins[2] = read_u32(r, "dst")
        ins[3] = read_u32(r, "callee")
        local na = read_count(r, "call args", LIMITS.call_args, 4)
        budget.call_args = budget.call_args + na
        if budget.call_args > LIMITS.call_args_total then
          fail("total call args limit exceeded (limit " ..
            tostring(LIMITS.call_args_total) .. ")")
        end
        local args = {}
        for ai = 1, na do args[ai] = read_u32(r, "call arg") end
        ins[4] = args
        if read_flag(r, "call multi") then
          ins[5] = read_u32(r, "call multi")
        end
      elseif nm == "CLOSURE" then
        ins[2] = read_u32(r, "dst")
        ins[3] = read_u32(r, "closure proto index")
        local ns = read_count(r, "closure srcs", LIMITS.nupvals, 5)
        local srcs = {}
        for si = 1, ns do
          local kind = read_u8(r, "closure source kind")
          if kind == 0 then
            srcs[si] = { kind = 0, val = read_u32(r, "closure source val") }
          elseif kind == 1 then
            srcs[si] = { kind = 1, idx = read_u32(r, "closure source idx") }
          else
            fail("bad closure source kind " .. tostring(kind))
          end
        end
        ins[4] = srcs
      else
        fail("unknown instruction opcode " .. tostring(op))
      end
      instrs[ii] = ins
    end

    local term_line = read_line(r, "terminator", LIMITS)
    local top = read_u32(r, "terminator opcode")
    local tnm = by_id[top]
    if tnm ~= "JMP" and tnm ~= "BR" and tnm ~= "RETURN" and
       tnm ~= "TAILCALL" then
      fail("bad terminator opcode " .. tostring(top))
    end
    local term = { line = term_line }
    term[1] = top
    if tnm == "JMP" then
      term.target = read_u32(r, "JMP target")
    elseif tnm == "BR" then
      term.cond = read_u32(r, "BR cond")
      term.t = read_u32(r, "BR t")
      term.f = read_u32(r, "BR f")
    elseif tnm == "TAILCALL" then
      term.callee = read_u32(r, "TAILCALL callee")
      local na = read_count(r, "tailcall args", LIMITS.call_args, 4)
      budget.call_args = budget.call_args + na
      if budget.call_args > LIMITS.call_args_total then
        fail("total call args limit exceeded (limit " ..
          tostring(LIMITS.call_args_total) .. ")")
      end
      local args = {}
      for ai = 1, na do args[ai] = read_u32(r, "tailcall arg") end
      term.args = args
      if read_flag(r, "tailcall multi") then
        term.multi = read_u32(r, "tailcall multi")
      end
    else
      local nv = read_count(r, "return vals", LIMITS.call_args, 4)
      budget.call_args = budget.call_args + nv
      if budget.call_args > LIMITS.call_args_total then
        fail("total call args limit exceeded (limit " ..
          tostring(LIMITS.call_args_total) .. ")")
      end
      local vals = {}
      for vi = 1, nv do vals[vi] = read_u32(r, "return val") end
      term.vals = vals
      if read_flag(r, "return multi") then
        term.multi = read_u32(r, "return multi")
      end
    end
    blocks[bi] = { id = id, phis = phis, instrs = instrs, term = term }
  end

  local nprotos = read_count(r, "child protos", LIMITS.protos_total, 54)
  if nprotos > 0 and depth + 1 > LIMITS.depth then
    fail("proto nesting too deep (limit " .. tostring(LIMITS.depth) .. ")")
  end
  if budget.protos + nprotos > LIMITS.protos_total then
    fail("proto count limit exceeded (limit " .. tostring(LIMITS.protos_total) .. ")")
  end
  local protos = {}
  for i = 1, nprotos do
    protos[i] = read_proto(r, ir, OO, by_id, budget, depth + 1)
  end

  return {
    name = name,
    chunkname = chunkname,
    nparams = nparams,
    is_vararg = (vararg_flag == 1),
    nupvals = nupvals,
    nconst = nconst,
    nvalues = nvalues,
    consts = consts,
    params = params,
    blocks = blocks,
    protos = protos,
  }
end

local function deserialize_inner(bytes, O, OO, ir)
  if type(bytes) ~= "string" then fail("input is not a string") end
  local blen = #bytes
  if blen > MAX_BYTES then
    fail("oversize input (" .. tostring(blen) .. " bytes, limit " ..
      tostring(MAX_BYTES) .. ")")
  end
  if blen < 32 then fail("truncated input") end
  if string.sub(bytes, 1, 6) ~= MAGIC then fail("bad magic") end

  local limit = blen - 4
  local a = string.byte(bytes, limit + 1)
  local b = string.byte(bytes, limit + 2)
  local c = string.byte(bytes, limit + 3)
  local d = string.byte(bytes, limit + 4)
  local stored_total = ((a * 256 + b) * 256 + c) * 256 + d
  local calc_total = hash_range(bytes, nil, 1, limit)
  if stored_total ~= calc_total then
    fail("checksum mismatch (truncated/corrupted/trailing data)")
  end

  local r = { bytes = bytes, pos = 7, limit = limit }
  local LIMITS = ir.LIMITS
  local version = read_u32(r, "version")
  if version ~= VERSION then
    fail("unsupported version " .. tostring(version))
  end
  local schema = read_u32(r, "schema")
  if schema ~= SCHEMA then
    fail("unsupported schema " .. tostring(schema))
  end
  local op_start = 7
  local op_count = read_u32(r, "opcode count")
  local names = ir.OPCODE_NAMES
  if op_count ~= #names then
    fail("bad opcode count " .. tostring(op_count) .. " (expected " ..
      tostring(#names) .. ")")
  end
  local by_id = {}
  for i = 1, #names do
    local id = read_u32(r, "opcode id")
    local nm = read_str(r, "opcode name", 64, LIMITS.str_len)
    local expected = names[i]
    if id ~= OO[expected] or nm ~= expected then
      fail("opcode map mismatch at " .. tostring(i) .. " (expected " ..
        expected .. ", got " .. tostring(nm) .. "/" .. tostring(id) .. ")")
    end
    by_id[id] = expected
  end
  local op_end = r.pos - 1
  local stored_op = read_u32(r, "opcode hash")
  local calc_op = hash_range(bytes, nil, op_start, op_end)
  if stored_op ~= calc_op then fail("opcode table hash mismatch") end
  if r.pos > limit then fail("truncated proto payload") end

  local budget = {
    protos = 0, blocks = 0, values = 0, consts = 0,
    instrs = 0, phis = 0, phi_args = 0, call_args = 0,
  }
  local proto = read_proto(r, ir, OO, by_id, budget, 0)
  if r.pos ~= limit + 1 then fail("trailing bytes after root proto") end
  local vok, verr = ir.verify(proto, O)
  if not vok then error(verr or "IR verify failed", 0) end
  return proto
end

function M.deserialize(bytes, O)
  local ir = ensure_ir()
  if ir == nil then return nil, "IR codec: ir module not available" end
  if type(bytes) ~= "string" then return nil, "IR codec: input is not a string" end
  local OO, oerr = ir.normalize_ops(O, "decode")
  if not OO then return nil, oerr or "IR codec: bad opcode map" end
  local ok, res = pcall(deserialize_inner, bytes, O, OO, ir)
  if not ok then
    local msg = tostring(res)
    if string.sub(msg, 1, 10) ~= "IR codec: " and
       string.sub(msg, 1, 10) ~= "IR verify " then
      msg = "IR codec: " .. msg
    end
    return nil, msg
  end
  return res
end

return M
