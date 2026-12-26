-- v3/seed/ssa2c.lua
-- Build-time selfhost SSA IR -> standalone C seed generator (M0a).
--
-- Run by the host repo LuaJIT (build-time only; never linked into the seed):
--   luajit v3/seed/ssa2c.lua v3/seed/guest.lua v3/seed/generated_seed.c
--
-- It loads the pure-Lua selfhost front-end/compiler/IR verifier from
-- v3/selfhost, compiles the guest source to CFG-SSA IR, verifies it, checks
-- the documented seed subset and emits deterministic C that executes the
-- guest directly over the standalone kernel ABI (v3/kernel/kabi.h).
-- Unsupported IR/source/malformed input fails cleanly (non-zero, diagnostic,
-- no stale output file).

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

local function generate(input_path, output_path)
  local opcodes = load_module("opcodes.lua")
  local compiler = load_module("compiler.lua")
  local ir = load_module("ir.lua")
  local O = opcodes.O
  if type(O) ~= "table" then fail("bad selfhost opcode table") end

  local opname = {}
  if type(opcodes.names) == "table" then
    for i, name in ipairs(opcodes.names) do opname[i] = name end
  end

  local src = read_file(input_path)
  local okc, root = pcall(compiler.compile, src, input_path, O)
  if not okc then
    fail("compile failed: " .. tostring(root))
  end
  local okv, verr = ir.verify(root, O)
  if not okv then
    fail("IR verification failed: " .. tostring(verr))
  end
  if type(root.protos) ~= "table" or #root.protos ~= 1 then
    fail("guest source must produce exactly one function proto (got " ..
      tostring(type(root.protos) == "table" and #root.protos or "?") .. ")")
  end

  local proto = root.protos[1]
  if proto.nparams ~= 1 or #proto.params ~= 1 then
    fail("guest function must take exactly one parameter")
  end
  if proto.is_vararg then
    fail("guest function must not be vararg")
  end
  if (proto.nupvals or 0) ~= 0 then
    fail("guest function must not capture upvalues")
  end
  if type(proto.protos) ~= "table" or #proto.protos ~= 0 then
    fail("guest function must not contain nested functions")
  end
  if type(proto.nvalues) ~= "number" or proto.nvalues < 1 or
     proto.nvalues ~= math.floor(proto.nvalues) then
    fail("bad proto.nvalues")
  end
  if type(proto.nconst) ~= "number" or proto.nconst < 0 or
     proto.nconst ~= math.floor(proto.nconst) then
    fail("bad proto.nconst")
  end

  local nvalues = proto.nvalues
  local blocks = proto.blocks
  local nblocks = #blocks
  if nblocks < 1 then fail("proto has no blocks") end

  local function need_val(v, what)
    if type(v) ~= "number" or v ~= v or v ~= math.floor(v) or
       v < 1 or v > nvalues then
      fail("bad value id " .. tostring(v) .. " for " .. what)
    end
    return v
  end

  local function block_id_of(v, what)
    if type(v) ~= "number" or v ~= v or v ~= math.floor(v) or
       v < 1 or v > nblocks then
      fail("bad block id " .. tostring(v) .. " for " .. what)
    end
    return v
  end

  -- Validate constants.
  local const_kind = {}
  for i = 1, proto.nconst do
    local v = proto.consts[i]
    if v == nil then
      const_kind[i] = "nil"
    elseif type(v) == "boolean" then
      const_kind[i] = "boolean"
    elseif type(v) == "number" then
      const_kind[i] = "number"
    elseif type(v) == "string" then
      const_kind[i] = "string"
    else
      fail("unsupported constant type " .. type(v) .. " at k" .. tostring(i))
    end
  end

  local BIN = {
    [O.ADD] = "k_add",
    [O.SUB] = "k_sub",
    [O.MUL] = "k_mul",
    [O.DIV] = "k_div",
    [O.MOD] = "k_mod",
    [O.CONCAT] = "k_concat",
    [O.EQ] = "k_eq",
    [O.NE] = "k_ne",
    [O.LT] = "k_lt",
    [O.LE] = "k_le",
    [O.GT] = "k_gt",
    [O.GE] = "k_ge",
  }
  local UN = {
    [O.UNM] = "k_unm",
    [O.NOT] = "k_not",
    [O.LEN] = "k_len",
  }

  local function op_name(op)
    return opname[op] or tostring(op)
  end

  -- Validate all blocks/instructions/phis/terminators (reachable or not).
  for bi = 1, nblocks do
    local b = blocks[bi]
    if type(b) ~= "table" or b.id ~= bi then
      fail("malformed block " .. tostring(bi))
    end
    if type(b.phis) ~= "table" or type(b.instrs) ~= "table" then
      fail("malformed block lists in block " .. tostring(bi))
    end
    for _, phi in ipairs(b.phis) do
      need_val(phi.dst, "phi dst in block " .. bi)
      if type(phi.args) ~= "table" or #phi.args == 0 then
        fail("phi without args in block " .. tostring(bi))
      end
      local seen_pred = {}
      for _, a in ipairs(phi.args) do
        block_id_of(a.pred, "phi pred in block " .. bi)
        need_val(a.val, "phi arg in block " .. bi)
        if seen_pred[a.pred] then
          fail("duplicate phi predecessor in block " .. tostring(bi))
        end
        seen_pred[a.pred] = true
      end
    end
    for ii, ins in ipairs(b.instrs) do
      if type(ins) ~= "table" then
        fail("malformed instruction in block " .. tostring(bi))
      end
      local op = ins[1]
      local what = "b" .. bi .. " ins" .. ii .. " (" .. op_name(op) .. ")"
      if BIN[op] then
        need_val(ins[2], what .. " dst")
        need_val(ins[3], what .. " lhs")
        need_val(ins[4], what .. " rhs")
      elseif UN[op] then
        need_val(ins[2], what .. " dst")
        need_val(ins[3], what .. " arg")
      elseif op == O.NEWTABLE then
        need_val(ins[2], what .. " dst")
      elseif op == O.GETTABLE then
        need_val(ins[2], what .. " dst")
        need_val(ins[3], what .. " table")
        need_val(ins[4], what .. " key")
      elseif op == O.SETTABLE then
        need_val(ins[2], what .. " table")
        need_val(ins[3], what .. " key")
        need_val(ins[4], what .. " value")
      else
        fail("unsupported SSA opcode " .. op_name(op) .. " in block " .. bi)
      end
    end
    local t = b.term
    if type(t) ~= "table" then
      fail("missing terminator in block " .. tostring(bi))
    end
    local top = t[1]
    if top == O.JMP then
      block_id_of(t.target, "JMP target in block " .. bi)
    elseif top == O.BR then
      need_val(t.cond, "BR cond in block " .. bi)
      block_id_of(t.t, "BR true target in block " .. bi)
      block_id_of(t.f, "BR false target in block " .. bi)
    elseif top == O.RETURN then
      if type(t.vals) ~= "table" or #t.vals ~= 1 then
        fail("guest RETURN must have exactly one value in block " .. bi)
      end
      if t.multi ~= nil then
        fail("multiple returns are outside the M0a seed subset")
      end
      need_val(t.vals[1], "RETURN value in block " .. bi)
    else
      fail("unsupported SSA terminator " .. op_name(top) .. " in block " .. bi)
    end
  end
  if #blocks[1].phis ~= 0 then
    fail("entry block must not have phis")
  end

  -- Reachability from entry block 1 (only reachable blocks are emitted).
  local reachable = {}
  local stack = { 1 }
  while #stack > 0 do
    local id = stack[#stack]
    stack[#stack] = nil
    if not reachable[id] then
      reachable[id] = true
      local t = blocks[id].term
      if t[1] == O.JMP then
        stack[#stack + 1] = t.target
      elseif t[1] == O.BR then
        stack[#stack + 1] = t.f
        stack[#stack + 1] = t.t
      end
    end
  end
  local max_phi = 0
  for bi = 1, nblocks do
    if reachable[bi] and #blocks[bi].phis > max_phi then
      max_phi = #blocks[bi].phis
    end
  end

  local decls = {}
  local out = {}
  local function w(s) out[#out + 1] = s end
  local function wd(s) decls[#decls + 1] = s end

  w("/*")
  w("** Generated by v3/seed/ssa2c.lua from v3/selfhost SSA IR (M0a seed).")
  w("** Do not edit; regenerate from guest.lua with the host build-time tool.")
  w("** IR: blocks=" .. tostring(nblocks) .. " values=" .. tostring(nvalues) ..
    " consts=" .. tostring(proto.nconst) .. " max_phi=" .. tostring(max_phi))
  w("*/")
  w("#include \"kabi.h\"")
  w("")

  -- String literal data for constants (emitted before function, all referenced).
  for i = 1, proto.nconst do
    if const_kind[i] == "string" then
      local s = proto.consts[i]
      local parts = {}
      for bi = 1, #s do
        parts[#parts + 1] = byte_hex(string.byte(s, bi))
      end
      parts[#parts + 1] = "0x00"
      wd("static const unsigned char lj3_seed_kstr_" .. i ..
         "[] = { " .. table.concat(parts, ", ") .. " };")
    end
  end
  for _, d in ipairs(decls) do w(d) end
  if #decls > 0 then w("") end

  w("KVal lj3_seed_guest(KState *ks, KVal arg0)")
  w("{")
  -- SSA value ids are 1..nvalues; slot 0 stays unused so the C array is
  -- nvalues + 1 entries and every legal id is in bounds.
  w("  KVal slots[" .. tostring(nvalues + 1) .. "];")
  w("  KFrame frame;")
  if max_phi > 0 then
    w("  KVal phi_tmp[" .. tostring(max_phi) .. "];")
  end
  w("  k_frame_enter(ks, &frame, slots, " .. tostring(nvalues + 1) .. ");")

  -- Initialize constants into rooted SSA slots.
  for i = 1, proto.nconst do
    local v = proto.consts[i]
    local kind = const_kind[i]
    if kind == "nil" then
      w("  slots[" .. i .. "] = k_nil();")
    elseif kind == "boolean" then
      w("  slots[" .. i .. "] = k_bool(" .. (v and "1" or "0") .. ");")
    elseif kind == "number" then
      local hi, lo = number_to_bits(v)
      w("  slots[" .. i .. "] = k_num_bits(UINT64_C(0x" ..
        hex32(hi) .. hex32(lo) .. "));")
    elseif kind == "string" then
      w("  slots[" .. i .. "] = k_str_new(ks, (const char *)lj3_seed_kstr_" ..
        i .. ", (size_t)(sizeof(lj3_seed_kstr_" .. i .. ") - 1));")
    end
  end

  local param = proto.params[1]
  need_val(param, "parameter")
  w("  slots[" .. tostring(param) .. "] = arg0;")
  w("  goto B1;")

  local function emit_edge(pred, target, indent)
    local target_block = blocks[target]
    local phis = target_block.phis
    if #phis == 0 then return end
    local srcs = {}
    for i, phi in ipairs(phis) do
      local found = nil
      local count = 0
      for _, a in ipairs(phi.args) do
        if a.pred == pred then
          found = a.val
          count = count + 1
        end
      end
      if count ~= 1 then
        fail("phi in block " .. tostring(target) ..
          " has " .. tostring(count) .. " args for predecessor " .. tostring(pred))
      end
      srcs[i] = found
    end
    local pad = string.rep(" ", indent)
    for i = 1, #phis do
      w(pad .. "phi_tmp[" .. tostring(i - 1) .. "] = slots[" ..
        tostring(srcs[i]) .. "];")
    end
    for i, phi in ipairs(phis) do
      w(pad .. "slots[" .. tostring(phi.dst) .. "] = phi_tmp[" ..
        tostring(i - 1) .. "];")
    end
  end

  for bi = 1, nblocks do
    if reachable[bi] then
      local b = blocks[bi]
      w("B" .. tostring(bi) .. ":")
      for _, ins in ipairs(b.instrs) do
        local op = ins[1]
        if BIN[op] then
          w("  slots[" .. ins[2] .. "] = " .. BIN[op] .. "(ks, slots[" ..
            ins[3] .. "], slots[" .. ins[4] .. "]);")
        elseif UN[op] then
          w("  slots[" .. ins[2] .. "] = " .. UN[op] ..
            "(ks, slots[" .. ins[3] .. "]);")
        elseif op == O.NEWTABLE then
          w("  slots[" .. ins[2] .. "] = k_table_new(ks);")
        elseif op == O.GETTABLE then
          w("  slots[" .. ins[2] .. "] = k_table_get(ks, slots[" ..
            ins[3] .. "], slots[" .. ins[4] .. "]);")
        elseif op == O.SETTABLE then
          w("  k_table_set(ks, slots[" .. ins[2] .. "], slots[" ..
            ins[3] .. "], slots[" .. ins[4] .. "]);")
        else
          fail("internal: unhandled opcode " .. op_name(op))
        end
      end
      local t = b.term
      if t[1] == O.JMP then
        emit_edge(bi, t.target, 2)
        w("  goto B" .. tostring(t.target) .. ";")
      elseif t[1] == O.BR then
        w("  if (k_truthy(slots[" .. tostring(t.cond) .. "])) {")
        emit_edge(bi, t.t, 4)
        w("    goto B" .. tostring(t.t) .. ";")
        w("  } else {")
        emit_edge(bi, t.f, 4)
        w("    goto B" .. tostring(t.f) .. ";")
        w("  }")
      elseif t[1] == O.RETURN then
        w("  { KVal ret = slots[" .. tostring(t.vals[1]) ..
          "]; k_frame_leave(ks, &frame); return ret; }")
      else
        fail("internal: unhandled terminator " .. op_name(t[1]))
      end
    end
  end
  w("}")
  w("")

  local text = table.concat(out, "\n")
  local tmp_path = output_path .. ".tmp"
  os.remove(tmp_path)
  local f, err = io.open(tmp_path, "wb")
  if not f then
    fail("cannot write " .. tostring(tmp_path) .. ": " .. tostring(err))
  end
  local okw, werr = f:write(text)
  if not okw then
    f:close()
    os.remove(tmp_path)
    fail("write failed: " .. tostring(werr))
  end
  local okclose, cerr = f:close()
  if not okclose then
    os.remove(tmp_path)
    fail("close failed: " .. tostring(cerr))
  end
  local okrename, rerr = os.rename(tmp_path, output_path)
  if not okrename then
    os.remove(tmp_path)
    fail("rename failed: " .. tostring(rerr))
  end
end

local function main()
  if arg[1] == "--help" or arg[1] == "-h" then
    io.stdout:write("usage: ssa2c.lua <guest.lua> <out.c>\n")
    os.exit(0)
  end
  if #arg ~= 2 then
    fail("usage: ssa2c.lua <guest.lua> <out.c>")
  end
  local input_path, output_path = arg[1], arg[2]
  -- Do not leave a stale output behind if this (re)generation fails.
  os.remove(output_path)
  generate(input_path, output_path)
end

local ok, err = pcall(main)
if not ok then
  io.stderr:write("ssa2c: error: " .. tostring(err) .. "\n")
  os.exit(1)
end
