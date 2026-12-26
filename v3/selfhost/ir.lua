-- v3/selfhost/ir.lua
-- SSA IR verifier and deterministic textual dumper. Pure Lua 5.1.
-- Operand layouts mirror compiler.lua. Constants occupy ids 1..proto.nconst
-- and are defined in every block; values carry ids > nconst.

local M = {}

local LIMITS = {
  depth = 64,
  protos_total = 2048,
  blocks_per = 1024,
  blocks_total = 16384,
  values_per = 32768,
  values_total = 131072,
  consts_per = 8192,
  consts_total = 65536,
  instrs_total = 262144,
  phis_total = 65536,
  phi_args = 2048,
  call_args = 4096,
  nupvals = 4096,
  params = 4096,
  str_len = 16777216,
  line = 2147483647,
  immediate = 2147483647,
  phi_args_total = 262144,
  call_args_total = 262144,
}

-- Keep this list in the same order as opcodes.lua. Verifying the opcode map
-- itself catches guest O1/host O0 mismatches before IR is misread.
local OPCODE_NAMES = {
  "ADD", "SUB", "MUL", "DIV", "MOD", "POW", "CONCAT",
  "EQ", "NE", "LT", "LE", "GT", "GE",
  "UNM", "NOT", "LEN", "TONUM", "FORCMP",
  "TUPLEGET", "VARARG1", "VARARGM",
  "CELLNEW", "CELLGET", "CELLSET",
  "GETGLOBAL", "SETGLOBAL", "GETUPVAL", "SETUPVAL",
  "GETTABLE", "SETTABLE", "NEWTABLE", "SETLISTM",
  "CALL0", "CALL1", "CALLM", "CLOSURE",
  "JMP", "BR", "RETURN",
  "IDIV", "BAND", "BOR", "BXOR", "SHL", "SHR", "SAR", "BNOT", "VARGT",
  "TAILCALL",
}

local function is_int(v)
  return type(v) == "number" and v == math.floor(v)
end

local function is_uint32(v)
  return is_int(v) and v >= 0 and v <= 4294967295
end

-- ---------------------------------------------------------------------------
-- Deterministic scalar encodings and hashing (pure Lua 5.1, no %q/tostring)
-- ---------------------------------------------------------------------------
local HEX = "0123456789abcdef"

local function uint_str(n)
  if n == 0 then return "0" end
  local digits = {}
  local k = 0
  while n > 0 do
    local q = math.floor(n / 10)
    local d = n - q * 10
    k = k + 1
    digits[k] = string.sub(HEX, d + 1, d + 1)
    n = q
  end
  local out = {}
  for i = k, 1, -1 do out[#out + 1] = digits[i] end
  return table.concat(out)
end

local function hex32(n)
  local out = {}
  for i = 8, 1, -1 do
    local d = n % 16
    out[i] = string.sub(HEX, d + 1, d + 1)
    n = (n - d) / 16
  end
  return table.concat(out)
end

-- IEEE-754 binary64 bit split (hi, lo as unsigned 32-bit Lua numbers).
-- NaNs are canonicalized to 0x7ff80000/0x00000000.
local function number_to_bits(v)
  if v ~= v then return 2146959360, 0 end -- 0x7ff80000
  if v == 0 then
    if 1 / v < 0 then return 2147483648, 0 end -- -0 => 0x80000000
    return 0, 0
  end
  local sign = 0
  if v < 0 then sign = 2147483648; v = -v end
  if v == math.huge then return sign + 2146435072, 0 end -- 0x7ff00000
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

local NEG_ZERO = -0.0
local function bits_to_number(hi, lo)
  local sign = false
  if hi >= 2147483648 then sign = true; hi = hi - 2147483648 end
  local exp = math.floor(hi / 1048576)
  local mhi = hi - exp * 1048576
  local mant = mhi * 4294967296 + lo
  if exp == 2047 then
    if mant == 0 then
      if sign then return -math.huge end
      return math.huge
    end
    return 0 / 0
  end
  if exp == 0 then
    if mant == 0 then
      if sign then return NEG_ZERO end
      return 0
    end
    local v = math.ldexp(mant, -1074)
    if sign then return -v end
    return v
  end
  local sig = 4503599627370496 + mant
  local v = math.ldexp(sig, exp - 1075)
  if sign then return -v end
  return v
end

local function enc_str(s)
  local out = { '"' }
  for i = 1, #s do
    local b = string.byte(s, i)
    if b == 34 then out[#out + 1] = '\\"'
    elseif b == 92 then out[#out + 1] = "\\\\"
    elseif b >= 32 and b <= 126 then
      out[#out + 1] = string.char(b)
    else
      out[#out + 1] = "\\x" .. string.sub(HEX, math.floor(b / 16) + 1,
        math.floor(b / 16) + 1) .. string.sub(HEX, b % 16 + 1, b % 16 + 1)
    end
  end
  out[#out + 1] = '"'
  return table.concat(out)
end

local function encode_number(v)
  if v ~= v then return "nan" end
  if v == math.huge then return "inf" end
  if v == -math.huge then return "-inf" end
  local hi, lo = number_to_bits(v)
  if lo == 0 and hi == 0 then return "0" end
  if lo == 0 and hi == 2147483648 then return "-0" end
  return "0x" .. hex32(hi) .. hex32(lo)
end

local function scalar_token(v)
  local t = type(v)
  if v == nil then return "nil" end
  if t == "boolean" then if v then return "true" else return "false" end end
  if t == "number" then return encode_number(v) end
  if t == "string" then return enc_str(v) end
  return "<" .. t .. ">"
end

local function id_str(id)
  if type(id) == "number" and id == id and id == math.floor(id) then
    if id >= 0 then return uint_str(id) end
    return "-" .. uint_str(-id)
  end
  if type(id) == "number" then return encode_number(id) end
  return scalar_token(id)
end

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

local function hash_string(s, h)
  h = h or 2166136261
  for i = 1, #s do
    local low = h % 256
    h = mul32(h - low + xor8(low, string.byte(s, i)), 16777619)
  end
  return h
end

local function validate_names(names, pname, prefix)
  local n = #OPCODE_NAMES
  if type(names) ~= "table" then
    return nil, prefix .. "[" .. tostring(pname) .. "]: bad opcode names"
  end
  if #names ~= n then
    return nil, prefix .. "[" .. tostring(pname) .. "]: opcode names length mismatch"
  end
  for i = 1, n do
    if names[i] ~= OPCODE_NAMES[i] then
      return nil, prefix .. "[" .. tostring(pname) .. "]: opcode names mismatch at " ..
        uint_str(i) .. " (" .. tostring(names[i]) .. ")"
    end
  end
  for k in pairs(names) do
    if not is_int(k) or k < 1 or k > n then
      return nil, prefix .. "[" .. tostring(pname) .. "]: bad opcode names entry"
    end
  end
  return true
end

local function normalize_ops(O, pname)
  if type(O) ~= "table" then
    return nil, "IR verify [" .. tostring(pname) .. "]: bad opcode map"
  end
  local OO = O.O
  local names = O.names
  local is_module = OO ~= nil
  if OO == nil then OO = O end
  if type(OO) ~= "table" then
    return nil, "IR verify [" .. tostring(pname) .. "]: bad opcode map"
  end
  if is_module or names ~= nil then
    if names == nil then
      return nil, "IR verify [" .. tostring(pname) .. "]: missing opcode names"
    end
    local ok, nerr = validate_names(names, pname, "IR verify ")
    if not ok then return nil, nerr end
  else
    names = OPCODE_NAMES
  end
  local out = {}
  local seen = {}
  local known_names = {}
  for i = 1, #OPCODE_NAMES do
    local nm = OPCODE_NAMES[i]
    known_names[nm] = true
    local v = OO[nm]
    if not is_int(v) or v < 1 then
      return nil, "IR verify [" .. tostring(pname) .. "]: missing/bad opcode " .. nm
    end
    if seen[v] then
      return nil, "IR verify [" .. tostring(pname) .. "]: duplicate opcode number " .. tostring(v)
    end
    seen[v] = true
    out[nm] = v
  end
  for k, v in pairs(OO) do
    if type(k) ~= "string" or not known_names[k] then
      return nil, "IR verify [" .. tostring(pname) .. "]: unknown opcode name " .. tostring(k)
    end
    if not is_int(v) then
      return nil, "IR verify [" .. tostring(pname) .. "]: bad opcode number for " .. tostring(k)
    end
  end
  for i = 1, #OPCODE_NAMES do
    local nm = OPCODE_NAMES[i]
    if out[nm] ~= i then
      return nil, "IR verify [" .. tostring(pname) .. "]: opcode number/name mismatch for " ..
        nm .. " (got " .. tostring(out[nm]) .. ", expected " .. uint_str(i) .. ")"
    end
  end
  return out, OPCODE_NAMES
end

local function verify_one(proto, O, depth, budget, seen)
  local pname = type(proto) == "table" and proto.name or "?"
  local function fail(msg)
    error("IR verify [" .. tostring(pname) .. "]: " .. msg, 0)
  end
  local function check_line(v, what, bi)
    if v == nil then return end
    if type(v) ~= "number" or v ~= v or v ~= math.floor(v) or
       v < 0 or v > LIMITS.line then
      fail("bad " .. what .. " in block " .. tostring(bi))
    end
    if v == 0 and 1 / v < 0 then
      fail("bad " .. what .. " in block " .. tostring(bi))
    end
  end
  if type(proto) ~= "table" then fail("proto is not a table") end
  if depth > LIMITS.depth then fail("proto nesting too deep (limit " .. LIMITS.depth .. ")") end
  if seen[proto] then fail("proto cycle or shared child proto") end
  seen[proto] = true
  budget.protos = budget.protos + 1
  if budget.protos > LIMITS.protos_total then
    fail("too many protos (limit " .. LIMITS.protos_total .. ")")
  end

  if type(proto.name) ~= "string" then fail("proto.name is not a string") end
  if #proto.name > LIMITS.str_len then fail("proto.name too long") end
  if type(proto.chunkname) ~= "string" then fail("proto.chunkname is not a string") end
  if #proto.chunkname > LIMITS.str_len then fail("proto.chunkname too long") end

  if type(proto.blocks) ~= "table" then fail("proto.blocks is not a table") end
  local nblocks = #proto.blocks
  if nblocks < 1 then fail("proto has no blocks") end
  if nblocks > LIMITS.blocks_per then
    fail("too many blocks in proto (" .. tostring(nblocks) .. ", limit " .. LIMITS.blocks_per .. ")")
  end
  budget.blocks = budget.blocks + nblocks
  if budget.blocks > LIMITS.blocks_total then
    fail("too many total blocks (limit " .. LIMITS.blocks_total .. ")")
  end

  local nvalues = proto.nvalues
  local nconst = proto.nconst
  if not is_int(nconst) or nconst < 0 then fail("bad nconst") end
  if not is_int(nvalues) or nvalues < 0 then fail("bad nvalues") end
  if nvalues < nconst then fail("bad nconst/nvalues") end
  if nconst > LIMITS.consts_per then
    fail("too many constants (" .. tostring(nconst) .. ", limit " .. LIMITS.consts_per .. ")")
  end
  if nvalues > LIMITS.values_per then
    fail("too many values (" .. tostring(nvalues) .. ", limit " .. LIMITS.values_per .. ")")
  end
  budget.consts = budget.consts + nconst
  if budget.consts > LIMITS.consts_total then
    fail("too many total constants (limit " .. LIMITS.consts_total .. ")")
  end
  budget.values = budget.values + nvalues
  if budget.values > LIMITS.values_total then
    fail("too many total values (limit " .. LIMITS.values_total .. ")")
  end

  if type(proto.consts) ~= "table" then fail("proto.consts is not a table") end
  for i = 1, nconst do
    local c = proto.consts[i]
    local tc = type(c)
    if tc ~= "nil" and tc ~= "boolean" and tc ~= "number" and tc ~= "string" then
      fail("bad constant type at k" .. i .. ": " .. tc)
    end
    if tc == "string" and #c > LIMITS.str_len then
      fail("constant string too long at k" .. i)
    end
  end
  for k in pairs(proto.consts) do
    if not is_int(k) or k < 1 or k > nconst then
      fail("bad constant index " .. tostring(k))
    end
  end

  if type(proto.params) ~= "table" or not is_int(proto.nparams) or
     #proto.params ~= proto.nparams then
    fail("params length mismatch")
  end
  if proto.nparams < 0 or proto.nparams > LIMITS.params then
    fail("bad nparams")
  end
  local nupvals = proto.nupvals
  if nupvals == nil then nupvals = 0 end
  if not is_int(nupvals) or nupvals < 0 or nupvals > LIMITS.nupvals then
    fail("bad nupvals")
  end
  if proto.is_vararg ~= nil and type(proto.is_vararg) ~= "boolean" then
    fail("bad is_vararg flag")
  end
  if type(proto.protos) ~= "table" then fail("proto.protos is not a table") end
  if #proto.protos > LIMITS.protos_total then
    fail("too many child protos (" .. tostring(#proto.protos) .. ")")
  end

  -- Structural checks on all blocks (reachable and unreachable).
  local known = {}
  for i = 1, #OPCODE_NAMES do known[O[OPCODE_NAMES[i]]] = OPCODE_NAMES[i] end
  local no_dst = {
    [O.CELLSET] = true, [O.SETGLOBAL] = true, [O.SETUPVAL] = true,
    [O.SETTABLE] = true, [O.SETLISTM] = true, [O.CALL0] = true,
  }
  for bi = 1, nblocks do
    local b = proto.blocks[bi]
    if type(b) ~= "table" then fail("block " .. bi .. " is not a table") end
    if b.id ~= bi then fail("block ids not dense") end
    if type(b.phis) ~= "table" then fail("block " .. bi .. " phis is not a table") end
    if type(b.instrs) ~= "table" then fail("block " .. bi .. " instrs is not a table") end
    if #b.phis > LIMITS.phis_total then fail("too many phis in block " .. bi) end
    if #b.instrs > LIMITS.instrs_total then fail("too many instructions in block " .. bi) end
    budget.phis = budget.phis + #b.phis
    if budget.phis > LIMITS.phis_total then
      fail("too many total phis (limit " .. LIMITS.phis_total .. ")")
    end
    budget.instrs = budget.instrs + #b.instrs
    if budget.instrs > LIMITS.instrs_total then
      fail("too many total instructions (limit " .. LIMITS.instrs_total .. ")")
    end
    local t = b.term
    if type(t) ~= "table" then fail("block " .. bi .. " has no terminator") end
    check_line(t.line, "terminator line", bi)
    local top = t[1]
    if not is_int(top) or known[top] == nil then
      fail("bad terminator opcode " .. tostring(top) .. " in block " .. bi)
    end
    if top == O.JMP then
      if not is_int(t.target) or t.target < 1 or t.target > nblocks then
        fail("bad JMP target in block " .. bi)
      end
    elseif top == O.BR then
      if not is_int(t.t) or t.t < 1 or t.t > nblocks or
         not is_int(t.f) or t.f < 1 or t.f > nblocks then
        fail("bad BR target in block " .. bi)
      end
    elseif top == O.RETURN then
      if type(t.vals) ~= "table" then fail("bad RETURN vals") end
      if #t.vals > LIMITS.call_args then fail("too many RETURN vals") end
    elseif top == O.TAILCALL then
      if type(t.args) ~= "table" then fail("bad TAILCALL args") end
      if #t.args > LIMITS.call_args then fail("too many TAILCALL args") end
    else
      fail("bad terminator opcode " .. tostring(top) .. " in block " .. bi)
    end
  end

  -- All-predecessor lists (includes unreachable blocks for structural PHI
  -- consistency and opcode/operand checks).
  local preds = {}
  for bi = 1, nblocks do preds[bi] = {} end
  for bi = 1, nblocks do
    local t = proto.blocks[bi].term
    local top = t[1]
    if top == O.JMP then
      local p = preds[t.target]
      p[#p + 1] = bi
    elseif top == O.BR then
      if t.t == t.f then fail("BR with identical targets in block " .. bi) end
      local p1 = preds[t.t]; p1[#p1 + 1] = bi
      local p2 = preds[t.f]; p2[#p2 + 1] = bi
    end
  end
  if #preds[1] > 0 then fail("entry block has predecessors") end

  -- Reachability from entry.
  local reachable = {}
  local stack = { 1 }
  reachable[1] = true
  while #stack > 0 do
    local id = stack[#stack]
    stack[#stack] = nil
    local t = proto.blocks[id].term
    local top = t[1]
    if top == O.JMP then
      if not reachable[t.target] then
        reachable[t.target] = true; stack[#stack + 1] = t.target
      end
    elseif top == O.BR then
      if not reachable[t.t] then reachable[t.t] = true; stack[#stack + 1] = t.t end
      if not reachable[t.f] then reachable[t.f] = true; stack[#stack + 1] = t.f end
    end
  end

  -- Dominator sets for reachable blocks only. Unreachable predecessors do
  -- not affect dominance on entry-reachable paths.
  local dom = {}
  for bi = 1, nblocks do
    if reachable[bi] then
      if bi == 1 then
        dom[bi] = { [1] = true }
      else
        local d = {}
        for k = 1, nblocks do
          if reachable[k] then d[k] = true end
        end
        dom[bi] = d
      end
    else
      dom[bi] = {}
    end
  end
  local changed = true
  local iters = 0
  while changed do
    changed = false
    iters = iters + 1
    if iters > nblocks * 2 + 2 then fail("dominator computation did not converge") end
    for bi = 2, nblocks do
      if reachable[bi] then
        local newd = { [bi] = true }
        local first = true
        local ps = preds[bi]
        for pi = 1, #ps do
          local pred = ps[pi]
          if reachable[pred] then
            local pd = dom[pred]
            if first then
              for k in next, pd do
                if k ~= bi then newd[k] = true end
              end
              first = false
            else
              for k in next, newd do
                if k ~= bi and not pd[k] then newd[k] = nil end
              end
            end
          end
        end
        if first then fail("reachable block " .. bi .. " has no reachable predecessor") end
        local old = dom[bi]
        local diff = false
        for k in next, newd do if not old[k] then diff = true; break end end
        if not diff then
          for k in next, old do if not newd[k] then diff = true; break end end
        end
        if diff then dom[bi] = newd; changed = true end
      end
    end
  end

  -- Definitions across all blocks, including unreachable ones.
  local defblock = {}
  local deforder = {}
  for bi = 1, nblocks do deforder[bi] = {} end
  local function define(val, blockid, order)
    if not is_int(val) or val < nconst + 1 or val > nvalues then
      fail("bad definition value id " .. tostring(val) .. " in block " .. blockid)
    end
    if defblock[val] ~= nil then
      fail("value v" .. val .. " defined more than once")
    end
    defblock[val] = blockid
    deforder[blockid][val] = order
  end
  for i = 1, #proto.params do
    define(proto.params[i], 1, 0)
  end
  -- Validate instruction opcodes/dst presence before defining values.
  for bi = 1, nblocks do
    local b = proto.blocks[bi]
    for ii = 1, #b.instrs do
      local ins = b.instrs[ii]
      if type(ins) ~= "table" then fail("instruction is not a table in block " .. bi) end
      check_line(ins.line, "instruction line", bi)
      local op = ins[1]
      if not is_int(op) or known[op] == nil or
         op == O.JMP or op == O.BR or op == O.RETURN or op == O.TAILCALL then
        fail("unknown instruction opcode " .. tostring(op) .. " in b" .. bi)
      end
      if not no_dst[op] and ins[2] == nil then
        fail("instruction missing dst in block " .. bi)
      end
    end
  end
  for bi = 1, nblocks do
    local b = proto.blocks[bi]
    for pi = 1, #b.phis do
      local phi = b.phis[pi]
      if type(phi) ~= "table" then fail("phi is not a table in b" .. bi) end
      define(phi.dst, bi, 0)
    end
    for ii = 1, #b.instrs do
      local ins = b.instrs[ii]
      if not no_dst[ins[1]] then define(ins[2], bi, ii) end
    end
  end
  for v = nconst + 1, nvalues do
    if defblock[v] == nil then fail("value v" .. v .. " is not defined") end
  end

  -- Value use and operand layout checks.
  local function isval(x)
    return is_int(x) and x >= 1 and x <= nvalues
  end
  local function check_use(val, bi, order)
    if not isval(val) then
      fail("bad value operand " .. tostring(val) .. " in block " .. bi)
    end
    if val <= nconst then return end
    local db = defblock[val]
    if db == nil then fail("use of undefined v" .. val .. " in block " .. bi) end
    if db == bi then
      local o = deforder[bi][val]
      if o == nil then fail("use of undefined-in-block v" .. val .. " in block " .. bi) end
      if order ~= nil and order >= 0 and o >= order then
        fail("use before definition of v" .. val .. " in block " .. bi)
      end
    elseif reachable[bi] then
      if not dom[bi][db] then
        fail("v" .. val .. " defined in b" .. db .. " does not dominate b" .. bi)
      end
    end
  end
  local function check_use_in_pred(val, pred, target)
    if not isval(val) then
      fail("bad phi operand " .. tostring(val) .. " in block " .. target)
    end
    if val <= nconst then return end
    local db = defblock[val]
    if db == nil then fail("phi uses undefined v" .. val .. " in block " .. target) end
    if db == pred then
      if deforder[pred][val] == nil then
        fail("phi arg v" .. val .. " not available in pred b" .. pred)
      end
    elseif reachable[pred] then
      if not dom[pred][db] then
        fail("phi arg v" .. val .. " defined in b" .. db .. " not dominating pred b" .. pred)
      end
    end
  end
  local function check_args(args, bi, ii, opname)
    if type(args) ~= "table" then fail("bad " .. opname .. " args in b" .. bi) end
    if #args > LIMITS.call_args then fail("too many call args in b" .. bi) end
    budget.call_args = budget.call_args + #args
    if budget.call_args > LIMITS.call_args_total then
      fail("too many total call args (limit " .. LIMITS.call_args_total .. ")")
    end
    for ai = 1, #args do check_use(args[ai], bi, ii) end
  end

  for bi = 1, nblocks do
    local b = proto.blocks[bi]
    -- PHIs.
    for pi = 1, #b.phis do
      local phi = b.phis[pi]
      if type(phi.args) ~= "table" then fail("phi missing args in b" .. bi) end
      if #phi.args > LIMITS.phi_args then fail("too many phi args in b" .. bi) end
      budget.phi_args = budget.phi_args + #phi.args
      if budget.phi_args > LIMITS.phi_args_total then
        fail("too many total phi args (limit " .. LIMITS.phi_args_total .. ")")
      end
      local seen_pred = {}
      for ai = 1, #phi.args do
        local arg = phi.args[ai]
        if type(arg) ~= "table" then fail("bad phi arg") end
        if not is_int(arg.pred) or not is_int(arg.val) then fail("bad phi arg") end
        if arg.pred < 1 or arg.pred > nblocks then
          fail("phi pred b" .. tostring(arg.pred) .. " invalid in b" .. bi)
        end
        if seen_pred[arg.pred] then
          fail("duplicate phi pred b" .. tostring(arg.pred) .. " in b" .. bi)
        end
        seen_pred[arg.pred] = true
        local found = false
        for pk = 1, #preds[bi] do
          if preds[bi][pk] == arg.pred then found = true; break end
        end
        if not found then
          fail("phi pred b" .. arg.pred .. " is not a predecessor of b" .. bi)
        end
        check_use_in_pred(arg.val, arg.pred, bi)
      end
      for pk = 1, #preds[bi] do
        if not seen_pred[preds[bi][pk]] then
          fail("phi missing predecessor b" .. preds[bi][pk] .. " in b" .. bi)
        end
      end
    end
    -- Instructions (all blocks, reachable or not).
    for ii = 1, #b.instrs do
      local ins = b.instrs[ii]
      local op = ins[1]
      if op == O.ADD or op == O.SUB or op == O.MUL or op == O.DIV or
         op == O.MOD or op == O.POW or op == O.CONCAT or
         op == O.IDIV or op == O.BAND or op == O.BOR or op == O.BXOR or
         op == O.SHL or op == O.SHR or op == O.SAR or
         op == O.EQ or op == O.NE or op == O.LT or op == O.LE or
         op == O.GT or op == O.GE then
        check_use(ins[3], bi, ii); check_use(ins[4], bi, ii)
        if ins[5] ~= nil and ins[5] ~= true then fail("bad compound flag") end
      elseif op == O.UNM or op == O.NOT or op == O.LEN or op == O.BNOT then
        check_use(ins[3], bi, ii)
      elseif op == O.TONUM then
        check_use(ins[3], bi, ii)
        if not is_int(ins[4]) or (ins[4] ~= 1 and ins[4] ~= 2 and ins[4] ~= 3) then
          fail("bad TONUM kind")
        end
      elseif op == O.FORCMP then
        check_use(ins[3], bi, ii); check_use(ins[4], bi, ii); check_use(ins[5], bi, ii)
      elseif op == O.TUPLEGET then
        check_use(ins[3], bi, ii)
        if not is_int(ins[4]) or ins[4] < 0 or ins[4] > LIMITS.immediate then
          fail("bad TUPLEGET index")
        end
      elseif op == O.VARARG1 or op == O.VARARGM or op == O.VARGT then
        -- only dst
      elseif op == O.CELLNEW then
        check_use(ins[3], bi, ii)
      elseif op == O.CELLGET then
        check_use(ins[3], bi, ii)
      elseif op == O.CELLSET then
        check_use(ins[2], bi, ii); check_use(ins[3], bi, ii)
      elseif op == O.GETGLOBAL then
        check_use(ins[3], bi, ii)
      elseif op == O.SETGLOBAL then
        check_use(ins[2], bi, ii); check_use(ins[3], bi, ii)
      elseif op == O.GETUPVAL then
        if not is_int(ins[3]) or ins[3] < 1 or ins[3] > nupvals then
          fail("bad GETUPVAL index")
        end
      elseif op == O.SETUPVAL then
        check_use(ins[3], bi, ii)
        if not is_int(ins[2]) or ins[2] < 1 or ins[2] > nupvals then
          fail("bad SETUPVAL index")
        end
      elseif op == O.GETTABLE then
        check_use(ins[3], bi, ii); check_use(ins[4], bi, ii)
      elseif op == O.SETTABLE then
        check_use(ins[2], bi, ii); check_use(ins[3], bi, ii); check_use(ins[4], bi, ii)
      elseif op == O.NEWTABLE then
        -- dst only
      elseif op == O.SETLISTM then
        check_use(ins[2], bi, ii); check_use(ins[4], bi, ii)
        if not is_int(ins[3]) or ins[3] < 1 or ins[3] > LIMITS.immediate then
          fail("bad SETLISTM start")
        end
      elseif op == O.CALL0 then
        check_use(ins[2], bi, ii)
        check_args(ins[3], bi, ii, "CALL0")
        if ins[4] ~= nil then check_use(ins[4], bi, ii) end
      elseif op == O.CALL1 or op == O.CALLM then
        check_use(ins[3], bi, ii)
        check_args(ins[4], bi, ii, "CALL")
        if ins[5] ~= nil then check_use(ins[5], bi, ii) end
      elseif op == O.CLOSURE then
        local pidx = ins[3]
        if not is_int(pidx) or pidx < 1 or pidx > #proto.protos then
          fail("bad CLOSURE proto index")
        end
        local child = proto.protos[pidx]
        if type(child) ~= "table" then fail("CLOSURE child proto is not a table") end
        local srcs = ins[4]
        local child_nup = child.nupvals
        if child_nup == nil then child_nup = 0 end
        if type(srcs) ~= "table" or #srcs ~= child_nup then
          fail("CLOSURE upvalue source count mismatch")
        end
        for si = 1, #srcs do
          local src = srcs[si]
          if type(src) ~= "table" then fail("bad CLOSURE source") end
          if src.kind == 0 then
            check_use(src.val, bi, ii)
          elseif src.kind == 1 then
            if not is_int(src.idx) or src.idx < 1 or src.idx > nupvals then
              fail("bad CLOSURE upvalue index")
            end
          else
            fail("bad CLOSURE source kind")
          end
        end
      else
        fail("unknown instruction opcode " .. tostring(op) .. " in b" .. bi)
      end
    end
    -- Terminator uses.
    local t = b.term
    local top = t[1]
    if top == O.BR then
      check_use(t.cond, bi, -1)
    elseif top == O.RETURN then
      for vi = 1, #t.vals do check_use(t.vals[vi], bi, -1) end
      if t.multi ~= nil then check_use(t.multi, bi, -1) end
    elseif top == O.TAILCALL then
      check_use(t.callee, bi, -1)
      check_args(t.args, bi, -1, "TAILCALL")
      if t.multi ~= nil then check_use(t.multi, bi, -1) end
    end
  end

  -- Verify children recursively with depth/node budgets and cycle detection.
  for i = 1, #proto.protos do
    local child = proto.protos[i]
    if type(child) ~= "table" then fail("child proto #" .. i .. " is not a table") end
    verify_one(child, O, depth + 1, budget, seen)
  end
  return true
end

local function extract_opmap(x, label)
  if type(x) ~= "table" then return nil, label .. ": bad opcode map" end
  local OO = x.O
  local names = x.names
  local is_module = OO ~= nil
  if OO == nil then OO = x end
  if type(OO) ~= "table" then return nil, label .. ": bad opcode map" end
  if is_module or names ~= nil then
    if names == nil then return nil, label .. ": missing opcode names" end
    local ok, nerr = validate_names(names, label, "opcode map ")
    if not ok then return nil, nerr end
  end
  local out = {}
  local known = {}
  for i = 1, #OPCODE_NAMES do
    local nm = OPCODE_NAMES[i]
    known[nm] = true
    local v = OO[nm]
    if not is_int(v) or v < 1 then
      return nil, label .. ": missing/bad opcode " .. nm
    end
    out[nm] = v
  end
  for k, v in pairs(OO) do
    if type(k) ~= "string" or not known[k] then
      return nil, label .. ": unknown opcode name " .. tostring(k)
    end
    if not is_int(v) then
      return nil, label .. ": bad opcode number for " .. tostring(k)
    end
  end
  for i = 1, #OPCODE_NAMES do
    local nm = OPCODE_NAMES[i]
    if out[nm] ~= i then
      return nil, label .. ": opcode number/name mismatch for " .. nm
    end
  end
  return out
end

function M.same_opmap(a, b, names)
  if names ~= nil then
    local ok, nerr = validate_names(names, "compare", "opcode map ")
    if not ok then return false, nerr end
  end
  local oa, ea = extract_opmap(a, "left")
  if not oa then return false, ea end
  local ob, eb = extract_opmap(b, "right")
  if not ob then return false, eb end
  for i = 1, #OPCODE_NAMES do
    local nm = OPCODE_NAMES[i]
    if oa[nm] ~= ob[nm] then
      return false, nm .. " left=" .. tostring(oa[nm]) ..
        " right=" .. tostring(ob[nm])
    end
  end
  return true, nil
end

function M.verify(proto, O)
  local pname = type(proto) == "table" and
    (type(proto.name) == "string" and proto.name or "?") or "?"
  local ok, err = pcall(function()
    if type(proto) ~= "table" then
      error("IR verify [" .. pname .. "]: proto is not a table", 0)
    end
    local OO, oerr = normalize_ops(O, pname)
    if OO == nil then
      error(oerr or ("IR verify [" .. pname .. "]: bad opcode map"), 0)
    end
    local budget = { protos = 0, blocks = 0, values = 0, consts = 0,
                     instrs = 0, phis = 0, phi_args = 0, call_args = 0 }
    verify_one(proto, OO, 0, budget, {})
  end)
  if ok then return true, nil end
  local msg = tostring(err)
  if string.find(msg, "^IR verify %[", 1) then return false, msg end
  return false, "IR verify [" .. pname .. "]: " .. msg
end

-- ---------------------------------------------------------------------------
-- Dumper
-- ---------------------------------------------------------------------------
local function val_str(proto, id)
  if id == nil then return "nil" end
  if type(id) == "number" and id >= 1 and id <= proto.nconst then
    local c = proto.consts[id]
    return "k" .. id_str(id) .. "(" .. scalar_token(c) .. ")"
  end
  return "v" .. id_str(id)
end

local function line_token(x)
  if x == nil then return "0" end
  return id_str(x)
end

local function dump_one(proto, O, names, indent, out, depth)
  if depth > LIMITS.depth then
    error("IR dump: proto nesting too deep (limit " .. LIMITS.depth .. ")", 0)
  end
  local function add(s)
    out[#out + 1] = indent .. s
  end
  local function v(id) return val_str(proto, id) end
  local function n(op) return names[op] or id_str(op) end
  local vararg = proto.is_vararg and "true" or "false"
  add("proto " .. enc_str(type(proto.name) == "string" and proto.name or "?") ..
      " chunk=" .. enc_str(type(proto.chunkname) == "string" and proto.chunkname or "?") ..
      " nparams=" .. id_str(proto.nparams) .. " vararg=" .. vararg ..
      " nconst=" .. id_str(proto.nconst) .. " nvalues=" .. id_str(proto.nvalues) ..
      " nupvals=" .. id_str(proto.nupvals or 0))
  local cs = {}
  for i = 1, proto.nconst do
    cs[#cs + 1] = "k" .. id_str(i) .. "=" .. scalar_token(proto.consts[i])
  end
  add("  consts: " .. table.concat(cs, " "))
  local ps = {}
  for i = 1, #proto.params do ps[#ps + 1] = "v" .. id_str(proto.params[i]) end
  add("  params: " .. table.concat(ps, " "))
  for bi = 1, #proto.blocks do
    local b = proto.blocks[bi]
    add("  block b" .. id_str(bi) .. ":")
    for pi = 1, #b.phis do
      local phi = b.phis[pi]
      local a = {}
      for ai = 1, #phi.args do
        local arg = phi.args[ai]
        a[#a + 1] = "b" .. id_str(arg.pred) .. ":" .. v(arg.val)
      end
      add("    " .. v(phi.dst) .. " = phi [" .. table.concat(a, ", ") .. "]")
    end
    for ii = 1, #b.instrs do
      local ins = b.instrs[ii]
      local op = ins[1]
      local s
      if op == O.ADD or op == O.SUB or op == O.MUL or op == O.DIV or
         op == O.MOD or op == O.POW or op == O.CONCAT or
         op == O.IDIV or op == O.BAND or op == O.BOR or op == O.BXOR or
         op == O.SHL or op == O.SHR or op == O.SAR or
         op == O.EQ or op == O.NE or op == O.LT or op == O.LE or
         op == O.GT or op == O.GE then
        s = v(ins[2]) .. " = " .. n(op) .. " " .. v(ins[3]) .. ", " .. v(ins[4])
        if ins[5] then s = s .. " [compound]" end
      elseif op == O.UNM or op == O.NOT or op == O.LEN or op == O.BNOT then
        s = v(ins[2]) .. " = " .. n(op) .. " " .. v(ins[3])
      elseif op == O.TONUM then
        s = v(ins[2]) .. " = TONUM(" .. id_str(ins[4]) .. ") " .. v(ins[3])
      elseif op == O.FORCMP then
        s = v(ins[2]) .. " = FORCMP " .. v(ins[3]) .. ", " .. v(ins[4]) .. ", " .. v(ins[5])
      elseif op == O.TUPLEGET then
        s = v(ins[2]) .. " = TUPLEGET " .. v(ins[3]) .. "[" .. id_str(ins[4]) .. "]"
      elseif op == O.VARARG1 then
        s = v(ins[2]) .. " = VARARG1"
      elseif op == O.VARARGM then
        s = v(ins[2]) .. " = VARARGM"
      elseif op == O.VARGT then
        s = v(ins[2]) .. " = VARGT"
      elseif op == O.CELLNEW then
        s = v(ins[2]) .. " = CELLNEW " .. v(ins[3])
      elseif op == O.CELLGET then
        s = v(ins[2]) .. " = CELLGET " .. v(ins[3])
      elseif op == O.CELLSET then
        s = "CELLSET " .. v(ins[2]) .. ", " .. v(ins[3])
      elseif op == O.GETGLOBAL then
        s = v(ins[2]) .. " = GETGLOBAL " .. v(ins[3])
      elseif op == O.SETGLOBAL then
        s = "SETGLOBAL " .. v(ins[2]) .. ", " .. v(ins[3])
      elseif op == O.GETUPVAL then
        s = v(ins[2]) .. " = GETUPVAL $" .. id_str(ins[3])
      elseif op == O.SETUPVAL then
        s = "SETUPVAL $" .. id_str(ins[2]) .. ", " .. v(ins[3])
      elseif op == O.GETTABLE then
        s = v(ins[2]) .. " = GETTABLE " .. v(ins[3]) .. "[" .. v(ins[4]) .. "]"
      elseif op == O.SETTABLE then
        s = "SETTABLE " .. v(ins[2]) .. "[" .. v(ins[3]) .. "] = " .. v(ins[4])
      elseif op == O.NEWTABLE then
        s = v(ins[2]) .. " = NEWTABLE"
      elseif op == O.SETLISTM then
        s = "SETLISTM " .. v(ins[2]) .. "[" .. id_str(ins[3]) .. "...] = " .. v(ins[4])
      elseif op == O.CALL0 or op == O.CALL1 or op == O.CALLM then
        local callee, args, multi
        if op == O.CALL0 then
          callee = ins[2]; args = ins[3]; multi = ins[4]
          s = "CALL0 " .. v(callee) .. "("
        elseif op == O.CALL1 then
          callee = ins[3]; args = ins[4]; multi = ins[5]
          s = v(ins[2]) .. " = CALL1 " .. v(callee) .. "("
        else
          callee = ins[3]; args = ins[4]; multi = ins[5]
          s = v(ins[2]) .. " = CALLM " .. v(callee) .. "("
        end
        local parts = {}
        for ai = 1, #args do parts[#parts + 1] = v(args[ai]) end
        if multi ~= nil then parts[#parts + 1] = v(multi) .. "..." end
        s = s .. table.concat(parts, ", ") .. ")"
      elseif op == O.CLOSURE then
        local srcs = ins[4]
        local parts = {}
        for si = 1, #srcs do
          local src = srcs[si]
          if src.kind == 0 then parts[#parts + 1] = "cell:" .. v(src.val)
          else parts[#parts + 1] = "$" .. id_str(src.idx) end
        end
        s = v(ins[2]) .. " = CLOSURE #" .. id_str(ins[3]) .. " [" .. table.concat(parts, ", ") .. "]"
      else
        s = n(op)
      end
      add("    @" .. line_token(ins.line) .. " " .. s)
    end
    local t = b.term
    local top = t[1]
    if top == O.JMP then
      add("    @" .. line_token(t.line) .. " jmp b" .. id_str(t.target))
    elseif top == O.BR then
      add("    @" .. line_token(t.line) .. " br " .. v(t.cond) .. " ? b" ..
          id_str(t.t) .. " : b" .. id_str(t.f))
    elseif top == O.RETURN then
      local parts = {}
      for vi = 1, #t.vals do parts[#parts + 1] = v(t.vals[vi]) end
      if t.multi ~= nil then parts[#parts + 1] = v(t.multi) .. "..." end
      add("    @" .. line_token(t.line) .. " return " .. table.concat(parts, ", "))
    elseif top == O.TAILCALL then
      local parts = {}
      for ai = 1, #t.args do parts[#parts + 1] = v(t.args[ai]) end
      if t.multi ~= nil then parts[#parts + 1] = v(t.multi) .. "..." end
      add("    @" .. line_token(t.line) .. " tailcall " .. v(t.callee) ..
          "(" .. table.concat(parts, ", ") .. ")")
    end
  end
  for i = 1, #proto.protos do
    dump_one(proto.protos[i], O, names, indent .. "  ", out, depth + 1)
  end
end

function M.dump(proto, O)
  local pname = type(proto) == "table" and
    (type(proto.name) == "string" and proto.name or "?") or "?"
  local OO, names = normalize_ops(O, pname)
  if OO == nil then error(names or "bad opcode map", 0) end
  local out = {}
  dump_one(proto, OO, names, "", out, 0)
  return table.concat(out, "\n")
end

M.LIMITS = LIMITS
M.OPCODE_NAMES = OPCODE_NAMES
M.normalize_ops = normalize_ops
M.number_to_bits = number_to_bits
M.bits_to_number = bits_to_number
M.encode_number = encode_number
M.encode_string = enc_str
M.hash = hash_string

return M
