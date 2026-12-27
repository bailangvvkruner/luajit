-- v3/seed/ssa2c.lua
-- Build-time selfhost SSA IR -> deterministic generic guest data C (M0b)
-- and/or canonical serialized VmProgram binary (M0c).
--
-- Run by the host repo LuaJIT (build-time only; never linked into the seed):
--   luajit v3/seed/ssa2c.lua <guest.lua> <out.c> [--meta <out.txt>]
--                                  [--prog <out.vmprog>]
--   luajit v3/seed/ssa2c.lua <guest.lua> <out.vmprog> [--meta <out.txt>]
--   luajit v3/seed/ssa2c.lua <guest.lua> --prog <out.vmprog> [--meta <out.txt>]
--
-- Loads the pure-Lua selfhost front-end/compiler/IR verifier from
-- v3/selfhost, compiles guest source to CFG-SSA IR, verifies it, validates
-- the documented M0b generic-VM subset and emits immutable VmProgram data
-- tables consumed by the generic engine v3/seed/vm_engine.c, plus an
-- optional deterministic little-endian canonical program binary (magic
-- LJ3VM) for the runtime loader v3/seed/vm_loader.c.  No guest CFG labels or
-- per-guest C control flow are emitted: changing guest source only changes
-- the generated data.  Unsupported/malformed input fails cleanly (non-zero,
-- `ssa2c:` diagnostic, no traceback, no stale output file).

local function fail(msg)
  error(msg, 0)
end

local function script_dir()
  local a0 = arg and arg[0] or "v3/seed/ssa2c.lua"
  local d = a0:match("^(.*)/")
  if d == nil or d == "" then d = "." end
  return d
end

local function load_module(rel)
  local dir = script_dir()
  local candidates = {
    dir .. "/../selfhost/" .. rel,
    "v3/selfhost/" .. rel,
    "../selfhost/" .. rel,
    "selfhost/" .. rel,
  }
  local tried = {}
  for _, path in ipairs(candidates) do
    if not tried[path] then
      tried[path] = true
      local fn = loadfile(path)
      if fn ~= nil then
        local ok, mod = pcall(fn)
        if not ok then
          fail("failed to load " .. path .. ": " .. tostring(mod))
        end
        return mod
      end
    end
  end
  fail("cannot locate v3/selfhost/" .. rel)
end

local function read_file(path)
  local f, err = io.open(path, "rb")
  if not f then
    fail("cannot read " .. tostring(path) .. ": " .. tostring(err))
  end
  local data = f:read("*a")
  f:close()
  if data == nil then
    fail("cannot read " .. tostring(path))
  end
  return data
end

-- Deterministic decimal for non-negative integer-valued numbers.
local function dec(n)
  if type(n) ~= "number" or n ~= n or n ~= math.floor(n) or n < 0 then
    fail("internal: bad unsigned integer " .. tostring(n))
  end
  if n == 0 then return "0" end
  local out = {}
  while n > 0 do
    local q = math.floor(n / 10)
    local d = n - q * 10
    out[#out + 1] = string.char(48 + d)
    n = q
  end
  local i, j = 1, #out
  while i < j do
    out[i], out[j] = out[j], out[i]
    i = i + 1
    j = j - 1
  end
  return table.concat(out)
end

-- Deterministic IEEE-754 binary64 encoding (matches v3/selfhost/ir.lua).
local HEX = "0123456789abcdef"

local function hex32(n)
  local out = {}
  local i
  for i = 8, 1, -1 do
    local d = n % 16
    out[i] = HEX:sub(d + 1, d + 1)
    n = (n - d) / 16
  end
  return table.concat(out)
end

local function byte_hex(b)
  return "0x" .. HEX:sub(math.floor(b / 16) + 1, math.floor(b / 16) + 1) ..
    HEX:sub(b % 16 + 1, b % 16 + 1)
end

local function number_to_bits(v)
  if v ~= v then return 2146959360, 0 end -- canonical NaN 0x7ff80000
  if v == 0 then
    if 1 / v < 0 then return 2147483648, 0 end
    return 0, 0
  end
  local sign = 0
  if v < 0 then sign = 2147483648; v = -v end
  if v == math.huge then return sign + 2146435072, 0 end
  local m, e = math.frexp(v)
  local exp = e + 1022
  local mant
  if exp > 0 then
    if exp > 2046 then exp = 2046 end
    mant = math.floor(m * 9007199254740992 - 4503599627370496)
  else
    exp = 0
    mant = math.floor(math.ldexp(m, e + 1074))
  end
  if mant < 0 then mant = 0 end
  if mant > 4503599627370495 then mant = 4503599627370495 end
  local mhi = math.floor(mant / 4294967296)
  local mlo = mant - mhi * 4294967296
  local hi = sign + exp * 1048576 + mhi
  return hi, mlo
end

local NO_INDEX = 4294967295
local PROG_MAGIC = "LJ3VM\0\0\0"
local PROG_FORMAT_VERSION = 1
local PROG_VERSION = 1
local PROG_SECTION_COUNT = 13
local PROG_HEADER_BASE = 64
local PROG_HEADER_SIZE = PROG_HEADER_BASE + PROG_SECTION_COUNT * 16
local PROG_MAX_BYTES = 16 * 1024 * 1024

local function u32le(n)
  if type(n) ~= "number" or n ~= n or n ~= math.floor(n) or
     n < 0 or n > 4294967295 then
    fail("internal: bad u32 for binary program: " .. tostring(n))
  end
  local b1 = n % 256
  n = (n - b1) / 256
  local b2 = n % 256
  n = (n - b2) / 256
  local b3 = n % 256
  n = (n - b3) / 256
  local b4 = n % 256
  return string.char(b1, b2, b3, b4)
end

local function u64le(n)
  if type(n) ~= "number" or n ~= n or n ~= math.floor(n) or n < 0 then
    fail("internal: bad u64 for binary program: " .. tostring(n))
  end
  local lo = n % 4294967296
  local hi = (n - lo) / 4294967296
  return u32le(lo) .. u32le(hi)
end

local function crc32(data)
  local ok, bit = pcall(require, "bit")
  if not ok or type(bit) ~= "table" then
    fail("host LuaJIT bit library is required for program checksum")
  end
  local band, bxor, rshift = bit.band, bit.bxor, bit.rshift
  local crc = -1 -- 0xffffffff
  for i = 1, #data do
    crc = bxor(crc, string.byte(data, i))
    for _ = 1, 8 do
      if band(crc, 1) ~= 0 then
        crc = bxor(rshift(crc, 1), -306674912) -- 0xedb88320
      else
        crc = rshift(crc, 1)
      end
    end
  end
  return bxor(crc, -1) % 4294967296
end

local function cidx(v)
  if v == NO_INDEX then return "VM_NO_INDEX" end
  return dec(v)
end

local function generate(input_path, output_path)
  local opcodes = load_module("opcodes.lua")
  local compiler = load_module("compiler.lua")
  local ir = load_module("ir.lua")
  local O = opcodes.O
  local names = opcodes.names
  if type(O) ~= "table" or type(names) ~= "table" then
    fail("bad selfhost opcode table")
  end

  local src = read_file(input_path)
  -- Fixed chunk name keeps diagnostics/generated data independent of input path.
  local okc, root = pcall(compiler.compile, src, "<guest>", O)
  if not okc then
    fail("compile failed: " .. tostring(root))
  end
  local okv, verr = ir.verify(root, O)
  if not okv then
    fail("IR verification failed: " .. tostring(verr))
  end

  -- The source contract is a Lua chunk that only returns one non-vararg
  -- function.  Validate the compiler-generated wrapper so top-level side
  -- effects cannot be silently ignored.
  if type(root.protos) ~= "table" or #root.protos ~= 1 then
    fail("guest chunk must return exactly one function (got " ..
      tostring(type(root.protos) == "table" and #root.protos or "?") ..
      " top-level protos)")
  end
  if type(root.blocks) ~= "table" or #root.blocks ~= 1 then
    fail("guest top-level chunk must only return one function")
  end
  local rb = root.blocks[1]
  if type(rb) ~= "table" or #rb.phis ~= 0 or #rb.instrs ~= 1 then
    fail("guest top-level chunk must only return one function")
  end
  local rins = rb.instrs[1]
  local rterm = rb.term
  if type(rins) ~= "table" or rins[1] ~= O.CLOSURE then
    fail("guest top-level chunk must only return one function")
  end
  if type(rterm) ~= "table" or rterm[1] ~= O.RETURN or
     type(rterm.vals) ~= "table" or #rterm.vals ~= 1 or
     rterm.multi ~= nil or rterm.vals[1] ~= rins[2] then
    fail("guest top-level chunk must only return one function")
  end
  if rins[3] ~= 1 or type(rins[4]) ~= "table" or #rins[4] ~= 0 then
    fail("guest top-level chunk must return one upvalue-free function")
  end

  local entry = root.protos[1]
  if type(entry) ~= "table" then
    fail("guest entry proto is not a table")
  end
  if entry.is_vararg then
    fail("guest entry function must not be vararg")
  end
  if entry.nparams ~= 1 or #entry.params ~= 1 then
    fail("guest entry function must take exactly one parameter")
  end
  if (entry.nupvals or 0) ~= 0 then
    fail("guest entry function must not capture upvalues")
  end

  -- Preorder flattening of the entry proto tree (deterministic global ids).
  local protolist = {}
  local proto_map = {}
  local function add_proto(p)
    if type(p) ~= "table" then fail("malformed child proto") end
    if proto_map[p] ~= nil then fail("duplicate/shared child proto") end
    protolist[#protolist + 1] = p
    proto_map[p] = #protolist - 1
    if type(p.protos) ~= "table" then fail("proto.protos is not a table") end
    for _, child in ipairs(p.protos) do add_proto(child) end
  end
  add_proto(entry)

  local BIN = {
    [O.ADD] = "VM_OP_ADD", [O.SUB] = "VM_OP_SUB", [O.MUL] = "VM_OP_MUL",
    [O.DIV] = "VM_OP_DIV", [O.MOD] = "VM_OP_MOD",
    [O.CONCAT] = "VM_OP_CONCAT",
    [O.EQ] = "VM_OP_EQ", [O.NE] = "VM_OP_NE", [O.LT] = "VM_OP_LT",
    [O.LE] = "VM_OP_LE", [O.GT] = "VM_OP_GT", [O.GE] = "VM_OP_GE",
  }
  local UN = {
    [O.UNM] = "VM_OP_UNM", [O.NOT] = "VM_OP_NOT", [O.LEN] = "VM_OP_LEN",
  }
  local function opname(op)
    return names[op] or ("#" .. tostring(op))
  end
  local function enum_of(op)
    local nm = names[op]
    if nm == nil then fail("unknown opcode number " .. tostring(op)) end
    return "VM_OP_" .. nm
  end

  local function is_int(v)
    return type(v) == "number" and v == v and v == math.floor(v)
  end

  -- Global output arrays/slices.
  local consts = {}
  local strdata = {}
  local params = {}
  local blocks = {}
  local instrs = {}
  local phis = {}
  local phiargs = {}
  local terms = {}
  local callargs = {}
  local retvals = {}
  local closuresrcs = {}
  local childids = {}
  local protos_out = {}
  local max_phis = 0

  local function need_val(p, v, what)
    if not is_int(v) or v < 1 or v > p.nvalues then
      fail("bad value id " .. tostring(v) .. " for " .. what)
    end
    return v
  end
  local function need_dst(p, v, what)
    need_val(p, v, what)
    if v <= p.nconst then
      fail("destination value id " .. tostring(v) ..
        " collides with constant prefix in " .. what)
    end
    return v
  end
  local function need_block(p, v, what)
    if not is_int(v) or v < 1 or v > #p.blocks then
      fail("bad block id " .. tostring(v) .. " for " .. what)
    end
    return v - 1 -- emit zero-based block ids
  end
  local function norm_line(t, what)
    local ln = t.line
    if ln == nil then return 0 end
    if not is_int(ln) or ln < 0 or ln > 2147483647 then
      fail("bad line metadata for " .. what)
    end
    return ln
  end

  local function emit_instr(rec)
    instrs[#instrs + 1] = rec
    return #instrs - 1
  end

  for pi = 1, #protolist do
    local p = protolist[pi]
    local pname = "proto " .. tostring(pi - 1)
    if type(p) ~= "table" then fail("malformed proto " .. tostring(pi)) end
    if p.is_vararg then
      fail("vararg function is outside the M0b seed subset (" .. pname .. ")")
    end
    if not is_int(p.nparams) or p.nparams < 0 then
      fail("bad nparams in " .. pname)
    end
    if type(p.params) ~= "table" or #p.params ~= p.nparams then
      fail("params length mismatch in " .. pname)
    end
    if not is_int(p.nupvals) or p.nupvals < 0 then
      fail("bad nupvals in " .. pname)
    end
    if not is_int(p.nconst) or p.nconst < 0 then
      fail("bad nconst in " .. pname)
    end
    if not is_int(p.nvalues) or p.nvalues < p.nconst then
      fail("bad nvalues in " .. pname)
    end
    if type(p.consts) ~= "table" then
      fail("consts missing in " .. pname)
    end
    if type(p.blocks) ~= "table" or #p.blocks < 1 then
      fail("blocks missing in " .. pname)
    end
    if type(p.protos) ~= "table" then
      fail("protos missing in " .. pname)
    end

    local const_off = #consts
    for ci = 1, p.nconst do
      local v = p.consts[ci]
      local tv = type(v)
      if v == nil then
        consts[#consts + 1] = { kind = "VM_CONST_NIL", knum = 0, hi = 0, lo = 0, bits = "UINT64_C(0)", off = 0, len = 0 }
      elseif tv == "boolean" then
        consts[#consts + 1] = {
          kind = v and "VM_CONST_TRUE" or "VM_CONST_FALSE",
          knum = v and 2 or 1, hi = 0, lo = 0,
          bits = "UINT64_C(0)", off = 0, len = 0,
        }
      elseif tv == "number" then
        local hi, lo = number_to_bits(v)
        consts[#consts + 1] = {
          kind = "VM_CONST_NUM", knum = 3, hi = hi, lo = lo,
          bits = "UINT64_C(0x" .. hex32(hi) .. hex32(lo) .. ")",
          off = 0, len = 0,
        }
      elseif tv == "string" then
        local off = #strdata
        for si = 1, #v do strdata[#strdata + 1] = string.byte(v, si) end
        consts[#consts + 1] = {
          kind = "VM_CONST_STR", knum = 4, hi = 0, lo = 0,
          bits = "UINT64_C(0)",
          off = off, len = #v,
        }
      else
        fail("unsupported constant type " .. tv .. " in " .. pname)
      end
    end

    local params_off = #params
    for i = 1, p.nparams do
      params[#params + 1] = need_val(p, p.params[i], "parameter in " .. pname)
    end

    local children_off = #childids
    for _, child in ipairs(p.protos) do
      local cid = proto_map[child]
      if cid == nil then fail("child proto missing from flattening in " .. pname) end
      childids[#childids + 1] = cid
    end

    local blocks_off = #blocks
    for bi = 1, #p.blocks do
      local b = p.blocks[bi]
      if type(b) ~= "table" or b.id ~= bi then
        fail("malformed block " .. tostring(bi) .. " in " .. pname)
      end
      if type(b.phis) ~= "table" or type(b.instrs) ~= "table" then
        fail("malformed block lists in " .. pname .. " b" .. tostring(bi))
      end
      if type(b.term) ~= "table" then
        fail("missing terminator in " .. pname .. " b" .. tostring(bi))
      end
      if #b.phis > max_phis then max_phis = #b.phis end

      local phis_off = #phis
      for _, phi in ipairs(b.phis) do
        if type(phi) ~= "table" or type(phi.args) ~= "table" or #phi.args == 0 then
          fail("malformed PHI in " .. pname .. " b" .. tostring(bi))
        end
        local args_off = #phiargs
        local seen_pred = {}
        for _, a in ipairs(phi.args) do
          if type(a) ~= "table" then
            fail("malformed PHI arg in " .. pname .. " b" .. tostring(bi))
          end
          local pred = need_block(p, a.pred, "PHI pred in " .. pname)
          local val = need_val(p, a.val, "PHI arg in " .. pname)
          if seen_pred[pred] then
            fail("duplicate PHI predecessor in " .. pname .. " b" .. tostring(bi))
          end
          seen_pred[pred] = true
          phiargs[#phiargs + 1] = { pred = pred, val = val }
        end
        phis[#phis + 1] = {
          dst = need_dst(p, phi.dst, "PHI dst in " .. pname),
          args_off = args_off,
          nargs = #phi.args,
        }
      end

      local instrs_off = #instrs
      for ii, ins in ipairs(b.instrs) do
        if type(ins) ~= "table" then
          fail("malformed instruction in " .. pname .. " b" .. tostring(bi))
        end
        local op = ins[1]
        local what = pname .. " b" .. tostring(bi) .. " ins" .. tostring(ii) ..
          " (" .. opname(op) .. ")"
        local line = norm_line(ins, what)
        local rec = {
          op = nil, op_id = op, line = line, dst = NO_INDEX,
          a = NO_INDEX, b = NO_INDEX, c = NO_INDEX,
          args_off = 0, nargs = 0, multi = NO_INDEX,
          srcs_off = 0, nsrcs = 0,
        }
        if BIN[op] then
          if ins[5] ~= nil and ins[5] ~= true then
            fail("bad compound flag in " .. what)
          end
          rec.op = BIN[op]
          rec.dst = need_dst(p, ins[2], what .. " dst")
          rec.a = need_val(p, ins[3], what .. " lhs")
          rec.b = need_val(p, ins[4], what .. " rhs")
        elseif UN[op] then
          rec.op = UN[op]
          rec.dst = need_dst(p, ins[2], what .. " dst")
          rec.a = need_val(p, ins[3], what .. " arg")
        elseif op == O.NEWTABLE then
          rec.op = "VM_OP_NEWTABLE"
          rec.dst = need_dst(p, ins[2], what .. " dst")
        elseif op == O.GETTABLE then
          rec.op = "VM_OP_GETTABLE"
          rec.dst = need_dst(p, ins[2], what .. " dst")
          rec.a = need_val(p, ins[3], what .. " table")
          rec.b = need_val(p, ins[4], what .. " key")
        elseif op == O.SETTABLE then
          rec.op = "VM_OP_SETTABLE"
          rec.a = need_val(p, ins[2], what .. " table")
          rec.b = need_val(p, ins[3], what .. " key")
          rec.c = need_val(p, ins[4], what .. " value")
        elseif op == O.CELLNEW then
          rec.op = "VM_OP_CELLNEW"
          rec.dst = need_dst(p, ins[2], what .. " dst")
          rec.a = need_val(p, ins[3], what .. " init")
        elseif op == O.CELLGET then
          rec.op = "VM_OP_CELLGET"
          rec.dst = need_dst(p, ins[2], what .. " dst")
          rec.a = need_val(p, ins[3], what .. " cell")
        elseif op == O.CELLSET then
          rec.op = "VM_OP_CELLSET"
          rec.a = need_val(p, ins[2], what .. " cell")
          rec.b = need_val(p, ins[3], what .. " value")
        elseif op == O.GETUPVAL then
          rec.op = "VM_OP_GETUPVAL"
          rec.dst = need_dst(p, ins[2], what .. " dst")
          if not is_int(ins[3]) or ins[3] < 1 or ins[3] > p.nupvals then
            fail("bad GETUPVAL index in " .. what)
          end
          rec.a = ins[3]
        elseif op == O.SETUPVAL then
          rec.op = "VM_OP_SETUPVAL"
          if not is_int(ins[2]) or ins[2] < 1 or ins[2] > p.nupvals then
            fail("bad SETUPVAL index in " .. what)
          end
          rec.a = ins[2]
          rec.b = need_val(p, ins[3], what .. " value")
        elseif op == O.CLOSURE then
          rec.op = "VM_OP_CLOSURE"
          rec.dst = need_dst(p, ins[2], what .. " dst")
          local pidx = ins[3]
          if not is_int(pidx) or pidx < 1 or pidx > #p.protos then
            fail("bad CLOSURE proto index in " .. what)
          end
          local child = p.protos[pidx]
          local child_id = proto_map[child]
          if child_id == nil then fail("bad CLOSURE child proto in " .. what) end
          rec.a = child_id
          local srcs = ins[4]
          if type(srcs) ~= "table" or #srcs ~= (child.nupvals or 0) then
            fail("CLOSURE source count mismatch in " .. what)
          end
          rec.srcs_off = #closuresrcs
          rec.nsrcs = #srcs
          for _, s in ipairs(srcs) do
            if type(s) ~= "table" then fail("bad CLOSURE source in " .. what) end
            if s.kind == 0 then
              closuresrcs[#closuresrcs + 1] = {
                kind = 0, val = need_val(p, s.val, what .. " closure cell"),
              }
            elseif s.kind == 1 then
              if not is_int(s.idx) or s.idx < 1 or s.idx > p.nupvals then
                fail("bad CLOSURE upvalue index in " .. what)
              end
              closuresrcs[#closuresrcs + 1] = { kind = 1, val = s.idx }
            else
              fail("bad CLOSURE source kind in " .. what)
            end
          end
        elseif op == O.CALL0 then
          rec.op = "VM_OP_CALL0"
          rec.a = need_val(p, ins[2], what .. " callee")
          local args = ins[3]
          if type(args) ~= "table" then fail("bad CALL args in " .. what) end
          rec.args_off = #callargs
          rec.nargs = #args
          for _, av in ipairs(args) do
            callargs[#callargs + 1] = need_val(p, av, what .. " arg")
          end
          if ins[4] ~= nil then
            rec.multi = need_val(p, ins[4], what .. " multi arg")
          end
        elseif op == O.CALL1 or op == O.CALLM then
          rec.op = (op == O.CALL1) and "VM_OP_CALL1" or "VM_OP_CALLM"
          rec.dst = need_dst(p, ins[2], what .. " dst")
          rec.a = need_val(p, ins[3], what .. " callee")
          local args = ins[4]
          if type(args) ~= "table" then fail("bad CALL args in " .. what) end
          rec.args_off = #callargs
          rec.nargs = #args
          for _, av in ipairs(args) do
            callargs[#callargs + 1] = need_val(p, av, what .. " arg")
          end
          if ins[5] ~= nil then
            rec.multi = need_val(p, ins[5], what .. " multi arg")
          end
        elseif op == O.TUPLEGET then
          rec.op = "VM_OP_TUPLEGET"
          rec.dst = need_dst(p, ins[2], what .. " dst")
          rec.a = need_val(p, ins[3], what .. " tuple")
          if not is_int(ins[4]) or ins[4] < 0 or ins[4] > 2147483647 then
            fail("bad TUPLEGET index in " .. what)
          end
          rec.b = ins[4]
        else
          fail("unsupported SSA opcode " .. opname(op) .. " in " ..
            pname .. " b" .. tostring(bi))
        end
        emit_instr(rec)
      end

      local t = b.term
      local top = t[1]
      local tline = norm_line(t, "terminator in " .. pname .. " b" .. tostring(bi))
      local trec = {
        op = nil, op_id = top, line = tline, a = NO_INDEX,
        b = NO_INDEX, c = NO_INDEX,
        vals_off = 0, nvals = 0, multi = NO_INDEX,
      }
      if top == O.JMP then
        trec.op = "VM_OP_JMP"
        trec.a = need_block(p, t.target, "JMP target in " .. pname)
      elseif top == O.BR then
        trec.op = "VM_OP_BR"
        trec.a = need_val(p, t.cond, "BR cond in " .. pname)
        trec.b = need_block(p, t.t, "BR true target in " .. pname)
        trec.c = need_block(p, t.f, "BR false target in " .. pname)
      elseif top == O.RETURN then
        trec.op = "VM_OP_RETURN"
        if type(t.vals) ~= "table" then
          fail("bad RETURN vals in " .. pname .. " b" .. tostring(bi))
        end
        trec.vals_off = #retvals
        trec.nvals = #t.vals
        for _, v in ipairs(t.vals) do
          retvals[#retvals + 1] = need_val(p, v, "RETURN value in " .. pname)
        end
        if t.multi ~= nil then
          trec.multi = need_val(p, t.multi, "RETURN multi in " .. pname)
        end
      else
        fail("unsupported SSA terminator " .. opname(top) .. " in " ..
          pname .. " b" .. tostring(bi))
      end
      terms[#terms + 1] = trec
      blocks[#blocks + 1] = {
        phis_off = phis_off,
        nphis = #b.phis,
        instrs_off = instrs_off,
        ninstrs = #b.instrs,
        term = #terms - 1,
      }
    end

    protos_out[#protos_out + 1] = {
      nparams = p.nparams,
      params_off = params_off,
      nconst = p.nconst,
      const_off = const_off,
      nvalues = p.nvalues,
      nblocks = #p.blocks,
      blocks_off = blocks_off,
      nupvals = p.nupvals,
      nchildren = #p.protos,
      children_off = children_off,
    }
  end

  if #strdata > 4294967295 then
    fail("total guest string data exceeds 32-bit offset range")
  end

  -- Build deterministic C text.
  local out = {}
  local function w(s) out[#out + 1] = s end
  w("/*")
  w("** Generated by v3/seed/ssa2c.lua from v3/selfhost SSA IR (M0b data).")
  w("** Do not edit; regenerate from the guest source with the build-time tool.")
  w("** Generic VM program data only: protos=" .. dec(#protolist) ..
    " blocks=" .. dec(#blocks) .. " instrs=" .. dec(#instrs) ..
    " phis=" .. dec(#phis) .. " consts=" .. dec(#consts))
  w("*/")
  w("#include \"vm_guest.h\"")
  w("")

  w("static const unsigned char lj3_seed_strdata[] = {")
  if #strdata == 0 then
    w("  0x00")
  else
    local line = {}
    for i = 1, #strdata do
      line[#line + 1] = byte_hex(strdata[i])
      if #line == 12 or i == #strdata then
        w("  " .. table.concat(line, ", ") .. (i < #strdata and "," or ""))
        line = {}
      end
    end
  end
  w("};")
  w("")

  w("static const VmConst lj3_seed_consts[] = {")
  if #consts == 0 then
    w("  { VM_CONST_NIL, UINT64_C(0), 0u, 0u }")
  else
    for i = 1, #consts do
      local c = consts[i]
      local comma = (i < #consts) and "," or ""
      w("  { " .. c.kind .. ", " .. c.bits .. ", " .. dec(c.off) .. "u, " ..
        dec(c.len) .. "u }" .. comma)
    end
  end
  w("};")
  w("")

  w("static const uint32_t lj3_seed_params[] = {")
  if #params == 0 then
    w("  0u")
  else
    local line = {}
    for i = 1, #params do
      line[#line + 1] = dec(params[i]) .. "u"
      if #line == 12 or i == #params then
        w("  " .. table.concat(line, ", ") .. (i < #params and "," or ""))
        line = {}
      end
    end
  end
  w("};")
  w("")

  w("static const VmBlock lj3_seed_blocks[] = {")
  if #blocks == 0 then
    w("  { 0u, 0u, 0u, 0u, 0u }")
  else
    for i = 1, #blocks do
      local b = blocks[i]
      local comma = (i < #blocks) and "," or ""
      w("  { " .. dec(b.phis_off) .. "u, " .. dec(b.nphis) .. "u, " ..
        dec(b.instrs_off) .. "u, " .. dec(b.ninstrs) .. "u, " ..
        dec(b.term) .. "u }" .. comma)
    end
  end
  w("};")
  w("")

  w("static const VmInstr lj3_seed_instrs[] = {")
  if #instrs == 0 then
    w("  { VM_OP_NONE, 0u, VM_NO_INDEX, VM_NO_INDEX, VM_NO_INDEX, VM_NO_INDEX, 0u, 0u, VM_NO_INDEX, 0u, 0u }")
  else
    for i = 1, #instrs do
      local ins = instrs[i]
      local comma = (i < #instrs) and "," or ""
      w("  { " .. ins.op .. ", " .. dec(ins.line) .. "u, " ..
        cidx(ins.dst) .. ", " .. cidx(ins.a) .. ", " .. cidx(ins.b) ..
        ", " .. cidx(ins.c) ..
        ", " .. dec(ins.args_off) .. "u, " .. dec(ins.nargs) .. "u, " ..
        cidx(ins.multi) .. ", " .. dec(ins.srcs_off) .. "u, " ..
        dec(ins.nsrcs) .. "u }" .. comma)
    end
  end
  w("};")
  w("")

  w("static const VmPhi lj3_seed_phis[] = {")
  if #phis == 0 then
    w("  { 0u, 0u, 0u }")
  else
    for i = 1, #phis do
      local p = phis[i]
      local comma = (i < #phis) and "," or ""
      w("  { " .. dec(p.dst) .. "u, " .. dec(p.args_off) .. "u, " ..
        dec(p.nargs) .. "u }" .. comma)
    end
  end
  w("};")
  w("")

  w("static const VmPhiArg lj3_seed_phiargs[] = {")
  if #phiargs == 0 then
    w("  { 0u, 0u }")
  else
    for i = 1, #phiargs do
      local a = phiargs[i]
      local comma = (i < #phiargs) and "," or ""
      w("  { " .. dec(a.pred) .. "u, " .. dec(a.val) .. "u }" .. comma)
    end
  end
  w("};")
  w("")

  w("static const VmTerm lj3_seed_terms[] = {")
  if #terms == 0 then
    w("  { VM_OP_NONE, 0u, VM_NO_INDEX, VM_NO_INDEX, VM_NO_INDEX, 0u, 0u, VM_NO_INDEX }")
  else
    for i = 1, #terms do
      local t = terms[i]
      local comma = (i < #terms) and "," or ""
      w("  { " .. t.op .. ", " .. dec(t.line) .. "u, " ..
        cidx(t.a) .. ", " .. cidx(t.b) .. ", " .. cidx(t.c) .. ", " ..
        dec(t.vals_off) .. "u, " .. dec(t.nvals) .. "u, " .. cidx(t.multi) ..
        " }" .. comma)
    end
  end
  w("};")
  w("")

  w("static const uint32_t lj3_seed_callargs[] = {")
  if #callargs == 0 then
    w("  0u")
  else
    local line = {}
    for i = 1, #callargs do
      line[#line + 1] = dec(callargs[i]) .. "u"
      if #line == 12 or i == #callargs then
        w("  " .. table.concat(line, ", ") .. (i < #callargs and "," or ""))
        line = {}
      end
    end
  end
  w("};")
  w("")

  w("static const uint32_t lj3_seed_retvals[] = {")
  if #retvals == 0 then
    w("  0u")
  else
    local line = {}
    for i = 1, #retvals do
      line[#line + 1] = dec(retvals[i]) .. "u"
      if #line == 12 or i == #retvals then
        w("  " .. table.concat(line, ", ") .. (i < #retvals and "," or ""))
        line = {}
      end
    end
  end
  w("};")
  w("")

  w("static const VmClosureSrc lj3_seed_closuresrcs[] = {")
  if #closuresrcs == 0 then
    w("  { 0u, 0u }")
  else
    for i = 1, #closuresrcs do
      local s = closuresrcs[i]
      local comma = (i < #closuresrcs) and "," or ""
      w("  { " .. dec(s.kind) .. "u, " .. dec(s.val) .. "u }" .. comma)
    end
  end
  w("};")
  w("")

  w("static const uint32_t lj3_seed_childids[] = {")
  if #childids == 0 then
    w("  0u")
  else
    local line = {}
    for i = 1, #childids do
      line[#line + 1] = dec(childids[i]) .. "u"
      if #line == 12 or i == #childids then
        w("  " .. table.concat(line, ", ") .. (i < #childids and "," or ""))
        line = {}
      end
    end
  end
  w("};")
  w("")

  w("static const VmProto lj3_seed_protos[] = {")
  for i = 1, #protos_out do
    local p = protos_out[i]
    local comma = (i < #protos_out) and "," or ""
    w("  { " .. dec(p.nparams) .. "u, " .. dec(p.params_off) .. "u, " ..
      dec(p.nconst) .. "u, " .. dec(p.const_off) .. "u, " ..
      dec(p.nvalues) .. "u, " .. dec(p.nblocks) .. "u, " ..
      dec(p.blocks_off) .. "u, " .. dec(p.nupvals) .. "u, " ..
      dec(p.nchildren) .. "u, " .. dec(p.children_off) .. "u }" .. comma)
  end
  w("};")
  w("")

  w("const VmProgram lj3_seed_program = {")
  w("  " .. dec(1) .. "u,")
  w("  " .. dec(0) .. "u,")
  w("  " .. dec(max_phis) .. "u,")
  w("  " .. dec(#protolist) .. "u, lj3_seed_protos,")
  w("  " .. dec(#consts) .. "u, lj3_seed_consts,")
  w("  " .. dec(#blocks) .. "u, lj3_seed_blocks,")
  w("  " .. dec(#instrs) .. "u, lj3_seed_instrs,")
  w("  " .. dec(#phis) .. "u, lj3_seed_phis,")
  w("  " .. dec(#phiargs) .. "u, lj3_seed_phiargs,")
  w("  " .. dec(#terms) .. "u, lj3_seed_terms,")
  w("  " .. dec(#params) .. "u, lj3_seed_params,")
  w("  " .. dec(#callargs) .. "u, lj3_seed_callargs,")
  w("  " .. dec(#retvals) .. "u, lj3_seed_retvals,")
  w("  " .. dec(#closuresrcs) .. "u, lj3_seed_closuresrcs,")
  w("  " .. dec(#strdata) .. "u, lj3_seed_strdata,")
  w("  " .. dec(#childids) .. "u, lj3_seed_childids")
  w("};")
  w("")

  -- Canonical little-endian program binary (M0c).  Sections are packed in
  -- fixed order with no padding/gaps; all record fields are explicit u32/u64
  -- little-endian values (VmConst is 20 bytes on wire, not C-padded).
  local function pack_u32_list(list)
    local t = {}
    for i = 1, #list do t[i] = u32le(list[i]) end
    return table.concat(t)
  end
  local function pack_bytes(list)
    local t = {}
    local i = 1
    while i <= #list do
      local stop = math.min(i + 255, #list)
      local chunk = {}
      for j = i, stop do chunk[#chunk + 1] = list[j] end
      t[#t + 1] = string.char(unpack(chunk))
      i = stop + 1
    end
    return table.concat(t)
  end
  local function pack_protos()
    local t = {}
    for i = 1, #protos_out do
      local p = protos_out[i]
      t[#t + 1] = u32le(p.nparams) .. u32le(p.params_off) ..
        u32le(p.nconst) .. u32le(p.const_off) ..
        u32le(p.nvalues) .. u32le(p.nblocks) ..
        u32le(p.blocks_off) .. u32le(p.nupvals) ..
        u32le(p.nchildren) .. u32le(p.children_off)
    end
    return table.concat(t)
  end
  local function pack_consts()
    local t = {}
    for i = 1, #consts do
      local c = consts[i]
      t[#t + 1] = u32le(c.knum) .. u32le(c.lo) .. u32le(c.hi) ..
        u32le(c.off) .. u32le(c.len)
    end
    return table.concat(t)
  end
  local function pack_blocks()
    local t = {}
    for i = 1, #blocks do
      local b = blocks[i]
      t[#t + 1] = u32le(b.phis_off) .. u32le(b.nphis) ..
        u32le(b.instrs_off) .. u32le(b.ninstrs) .. u32le(b.term)
    end
    return table.concat(t)
  end
  local function pack_instrs()
    local t = {}
    for i = 1, #instrs do
      local ins = instrs[i]
      t[#t + 1] = u32le(ins.op_id) .. u32le(ins.line) ..
        u32le(ins.dst) .. u32le(ins.a) .. u32le(ins.b) .. u32le(ins.c) ..
        u32le(ins.args_off) .. u32le(ins.nargs) .. u32le(ins.multi) ..
        u32le(ins.srcs_off) .. u32le(ins.nsrcs)
    end
    return table.concat(t)
  end
  local function pack_phis()
    local t = {}
    for i = 1, #phis do
      local ph = phis[i]
      t[#t + 1] = u32le(ph.dst) .. u32le(ph.args_off) .. u32le(ph.nargs)
    end
    return table.concat(t)
  end
  local function pack_phiargs()
    local t = {}
    for i = 1, #phiargs do
      local a = phiargs[i]
      t[#t + 1] = u32le(a.pred) .. u32le(a.val)
    end
    return table.concat(t)
  end
  local function pack_terms()
    local t = {}
    for i = 1, #terms do
      local tr = terms[i]
      t[#t + 1] = u32le(tr.op_id) .. u32le(tr.line) ..
        u32le(tr.a) .. u32le(tr.b) .. u32le(tr.c) ..
        u32le(tr.vals_off) .. u32le(tr.nvals) .. u32le(tr.multi)
    end
    return table.concat(t)
  end
  local function pack_srcs()
    local t = {}
    for i = 1, #closuresrcs do
      local s = closuresrcs[i]
      t[#t + 1] = u32le(s.kind) .. u32le(s.val)
    end
    return table.concat(t)
  end
  local sections = {
    { name = "protos", elem = 40, count = #protos_out, data = pack_protos() },
    { name = "consts", elem = 20, count = #consts, data = pack_consts() },
    { name = "blocks", elem = 20, count = #blocks, data = pack_blocks() },
    { name = "instrs", elem = 44, count = #instrs, data = pack_instrs() },
    { name = "phis", elem = 12, count = #phis, data = pack_phis() },
    { name = "phiargs", elem = 8, count = #phiargs, data = pack_phiargs() },
    { name = "terms", elem = 32, count = #terms, data = pack_terms() },
    { name = "params", elem = 4, count = #params, data = pack_u32_list(params) },
    { name = "callargs", elem = 4, count = #callargs, data = pack_u32_list(callargs) },
    { name = "retvals", elem = 4, count = #retvals, data = pack_u32_list(retvals) },
    { name = "closuresrcs", elem = 8, count = #closuresrcs, data = pack_srcs() },
    { name = "strdata", elem = 1, count = #strdata, data = pack_bytes(strdata) },
    { name = "childids", elem = 4, count = #childids, data = pack_u32_list(childids) },
  }
  if #sections ~= PROG_SECTION_COUNT then
    fail("internal: section count mismatch")
  end
  local payload_parts = {}
  local section_table = {}
  local offset = PROG_HEADER_SIZE
  for si = 1, #sections do
    local sec = sections[si]
    local len = #sec.data
    if len ~= sec.count * sec.elem then
      fail("internal: section " .. sec.name .. " length mismatch")
    end
    if offset > 4294967295 or len > 4294967295 then
      fail("internal: program section offset overflow")
    end
    section_table[#section_table + 1] = u32le(offset) .. u32le(len) ..
      u32le(sec.count) .. u32le(0)
    payload_parts[#payload_parts + 1] = sec.data
    offset = offset + len
  end
  local total_size = offset
  if total_size > PROG_MAX_BYTES then
    fail("generated program exceeds maximum serialized size (" ..
      dec(PROG_MAX_BYTES) .. " bytes)")
  end
  local payload = table.concat(payload_parts)
  local sec_table = table.concat(section_table)
  local header_zero = PROG_MAGIC ..
    u32le(PROG_FORMAT_VERSION) .. u32le(PROG_VERSION) ..
    u32le(PROG_HEADER_SIZE) .. u32le(0) ..
    u64le(total_size) .. u32le(0) .. u32le(0) .. u32le(max_phis) ..
    u32le(PROG_SECTION_COUNT) .. u32le(0) .. u32le(0) .. u64le(0)
  if #header_zero ~= PROG_HEADER_BASE then
    fail("internal: header size mismatch")
  end
  local pre_crc = header_zero .. sec_table .. payload
  local checksum = crc32(pre_crc)
  local header = header_zero:sub(1, 32) .. u32le(checksum) ..
    header_zero:sub(37)
  local binary = header .. sec_table .. payload
  if #binary ~= total_size then
    fail("internal: binary program size mismatch")
  end

  local meta_lines = {}
  local function m(s) meta_lines[#meta_lines + 1] = s end
  m("program version=1 entry=0 protos=" .. dec(#protolist) ..
    " blocks=" .. dec(#blocks) ..
    " instrs=" .. dec(#instrs) ..
    " phis=" .. dec(#phis) ..
    " phiargs=" .. dec(#phiargs) ..
    " terms=" .. dec(#terms) ..
    " consts=" .. dec(#consts) ..
    " params=" .. dec(#params) ..
    " callargs=" .. dec(#callargs) ..
    " retvals=" .. dec(#retvals) ..
    " srcs=" .. dec(#closuresrcs) ..
    " strdata=" .. dec(#strdata) ..
    " childids=" .. dec(#childids) ..
    " max_phis=" .. dec(max_phis))
  for pi = 1, #protos_out do
    local p = protos_out[pi]
    m("proto " .. dec(pi - 1) .. " nparams=" .. dec(p.nparams) ..
      " nconst=" .. dec(p.nconst) ..
      " nvalues=" .. dec(p.nvalues) ..
      " nblocks=" .. dec(p.nblocks) ..
      " nupvals=" .. dec(p.nupvals) ..
      " nchildren=" .. dec(p.nchildren))
  end
  return table.concat(out, "\n") .. "\n",
         table.concat(meta_lines, "\n") .. "\n", binary
end

local function remove_output(path)
  if path == nil then return end
  os.remove(path)
  os.remove(path .. ".tmp")
end

local function cleanup_outputs(outputs)
  for i = 1, #outputs do remove_output(outputs[i].path) end
end

local function write_tmp_file(path, data, what)
  local f, err = io.open(path, "wb")
  if not f then
    fail("cannot write " .. tostring(what) .. ": " .. tostring(err))
  end
  local okw, werr = f:write(data)
  if not okw then
    f:close()
    os.remove(path)
    fail("write failed: " .. tostring(werr))
  end
  local okc, cerr = f:close()
  if not okc then
    os.remove(path)
    fail("close failed: " .. tostring(cerr))
  end
end

local function write_outputs(outputs)
  -- Write every temp file before renaming any final output so a failure does
  -- not leave a partially updated set of C/meta/binary artifacts.
  for i = 1, #outputs do
    local o = outputs[i]
    remove_output(o.path)
    write_tmp_file(o.path .. ".tmp", o.data, o.path .. ".tmp")
  end
  for i = 1, #outputs do
    local o = outputs[i]
    local ok, err = os.rename(o.path .. ".tmp", o.path)
    if not ok then
      cleanup_outputs(outputs)
      fail("rename failed: " .. tostring(err))
    end
  end
end

local function main()
  if arg[1] == "--help" or arg[1] == "-h" then
    io.stdout:write(
      "usage: ssa2c.lua <guest.lua> <out.c> [--meta <out.txt>] " ..
      "[--prog <out.vmprog>]\n" ..
      "       ssa2c.lua <guest.lua> <out.vmprog> [--meta <out.txt>]\n" ..
      "       ssa2c.lua <guest.lua> --prog <out.vmprog> [--meta <out.txt>]\n")
    os.exit(0)
  end
  local positional = {}
  local meta_path, prog_path
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--meta" then
      if meta_path ~= nil then fail("duplicate --meta option") end
      if i + 1 > #arg then fail("--meta requires an output path") end
      i = i + 1
      meta_path = arg[i]
    elseif a == "--prog" or a == "--program" then
      if prog_path ~= nil then fail("duplicate --prog option") end
      if i + 1 > #arg then fail("--prog requires an output path") end
      i = i + 1
      prog_path = arg[i]
    elseif a:sub(1, 2) == "--" then
      fail("unknown option: " .. a)
    else
      positional[#positional + 1] = a
    end
    i = i + 1
  end

  local input_path, c_path, bin_path
  if #positional == 2 then
    input_path = positional[1]
    local out = positional[2]
    if out:match("%.vmprog$") or out:match("%.lj3vm$") then
      if prog_path ~= nil then
        fail("program output path specified twice")
      end
      bin_path = out
    else
      c_path = out
      bin_path = prog_path
    end
  elseif #positional == 1 then
    input_path = positional[1]
    if prog_path == nil then
      fail("usage: ssa2c.lua <guest.lua> <out.c> [--meta <out.txt>] " ..
           "[--prog <out.vmprog>]")
    end
    bin_path = prog_path
  else
    fail("usage: ssa2c.lua <guest.lua> <out.c> [--meta <out.txt>] " ..
         "[--prog <out.vmprog>]")
  end
  if c_path == nil and bin_path == nil then
    fail("no output path specified")
  end
  local outputs = {}
  local seen_paths = {}
  local function add_output(path, kind)
    if path == nil then return end
    if path == "" then fail("empty " .. kind .. " output path") end
    if seen_paths[path] then
      fail("output paths must be distinct (" .. kind .. " collision)")
    end
    seen_paths[path] = true
    outputs[#outputs + 1] = { path = path, kind = kind }
  end
  add_output(c_path, "C")
  add_output(meta_path, "metadata")
  add_output(bin_path, "program binary")
  -- Never leave stale outputs behind if this (re)generation fails.
  for j = 1, #outputs do remove_output(outputs[j].path) end

  local okgen, text, meta_text, binary = pcall(generate, input_path, c_path)
  if not okgen then
    cleanup_outputs(outputs)
    error(text, 0)
  end
  for j = 1, #outputs do
    local o = outputs[j]
    if o.kind == "C" then
      o.data = text
    elseif o.kind == "metadata" then
      o.data = meta_text
    else
      o.data = binary
    end
  end
  local okwrite, werr = pcall(write_outputs, outputs)
  if not okwrite then
    cleanup_outputs(outputs)
    error(werr, 0)
  end
end

local ok, err = pcall(main)
if not ok then
  io.stderr:write("ssa2c: error: " .. tostring(err) .. "\n")
  os.exit(1)
end
