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
}

local function is_int(v)
  return type(v) == "number" and v == math.floor(v)
end

local function normalize_ops(O, pname)
  if type(O) ~= "table" then
    return nil, "IR verify [" .. tostring(pname) .. "]: bad opcode map"
  end
  local OO = O.O
  local names = O.names or {}
  if OO == nil then OO = O end
  if type(OO) ~= "table" then
    return nil, "IR verify [" .. tostring(pname) .. "]: bad opcode map"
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
  return out, names
end

local function verify_one(proto, O, depth, budget, seen)
  local pname = type(proto) == "table" and proto.name or "?"
  local function fail(msg)
    error("IR verify [" .. tostring(pname) .. "]: " .. msg, 0)
  end
  if type(proto) ~= "table" then fail("proto is not a table") end
  if depth > LIMITS.depth then fail("proto nesting too deep (limit " .. LIMITS.depth .. ")") end
  if seen[proto] then fail("proto cycle or shared child proto") end
  seen[proto] = true
  budget.protos = budget.protos + 1
  if budget.protos > LIMITS.protos_total then
    fail("too many protos (limit " .. LIMITS.protos_total .. ")")
  end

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
      local op = ins[1]
      if not is_int(op) or known[op] == nil then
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
    for ai = 1, #args do check_use(args[ai], bi, ii) end
  end

  for bi = 1, nblocks do
    local b = proto.blocks[bi]
    -- PHIs.
    for pi = 1, #b.phis do
      local phi = b.phis[pi]
      if type(phi.args) ~= "table" then fail("phi missing args in b" .. bi) end
      if #phi.args > LIMITS.phi_args then fail("too many phi args in b" .. bi) end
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
        if not is_int(ins[4]) or ins[4] < 0 then fail("bad TUPLEGET index") end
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
        if not is_int(ins[3]) or ins[3] < 1 then fail("bad SETLISTM start") end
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

function M.verify(proto, O)
  local pname = type(proto) == "table" and tostring(proto.name) or "?"
  local ok, err = pcall(function()
    if type(proto) ~= "table" then
      error("IR verify [" .. pname .. "]: proto is not a table", 0)
    end
    local OO, oerr = normalize_ops(O, pname)
    if OO == nil then
      error(oerr or ("IR verify [" .. pname .. "]: bad opcode map"), 0)
    end
    local budget = { protos = 0, blocks = 0, values = 0, consts = 0,
                     instrs = 0, phis = 0 }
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
  if id <= proto.nconst then
    local c = proto.consts[id]
    if c == nil then return "k" .. id .. "(nil)"
    elseif type(c) == "string" then
      return "k" .. id .. "(" .. string.format("%q", c) .. ")"
    else
      return "k" .. id .. "(" .. tostring(c) .. ")"
    end
  end
  return "v" .. id
end

local function dump_one(proto, O, names, indent, out, depth)
  if depth > LIMITS.depth then
    error("IR dump: proto nesting too deep (limit " .. LIMITS.depth .. ")", 0)
  end
  local function add(s)
    out[#out + 1] = indent .. s
  end
  local function v(id) return val_str(proto, id) end
  local function n(op) return names[op] or tostring(op) end
  add("proto " .. tostring(proto.name) .. " chunk=" .. tostring(proto.chunkname) ..
      " nparams=" .. tostring(proto.nparams) .. " vararg=" .. tostring(proto.is_vararg) ..
      " nconst=" .. tostring(proto.nconst) .. " nvalues=" .. tostring(proto.nvalues) ..
      " nupvals=" .. tostring(proto.nupvals or 0))
  local cs = {}
  for i = 1, proto.nconst do
    local c = proto.consts[i]
    if c == nil then cs[#cs + 1] = "k" .. i .. "=nil"
    elseif type(c) == "string" then cs[#cs + 1] = "k" .. i .. "=" .. string.format("%q", c)
    else cs[#cs + 1] = "k" .. i .. "=" .. tostring(c) end
  end
  add("  consts: " .. table.concat(cs, " "))
  local ps = {}
  for i = 1, #proto.params do ps[#ps + 1] = "v" .. proto.params[i] end
  add("  params: " .. table.concat(ps, " "))
  for bi = 1, #proto.blocks do
    local b = proto.blocks[bi]
    add("  block b" .. bi .. ":")
    for pi = 1, #b.phis do
      local phi = b.phis[pi]
      local a = {}
      for ai = 1, #phi.args do
        local arg = phi.args[ai]
        a[#a + 1] = "b" .. arg.pred .. ":" .. v(arg.val)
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
        s = v(ins[2]) .. " = TONUM(" .. tostring(ins[4]) .. ") " .. v(ins[3])
      elseif op == O.FORCMP then
        s = v(ins[2]) .. " = FORCMP " .. v(ins[3]) .. ", " .. v(ins[4]) .. ", " .. v(ins[5])
      elseif op == O.TUPLEGET then
        s = v(ins[2]) .. " = TUPLEGET " .. v(ins[3]) .. "[" .. tostring(ins[4]) .. "]"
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
        s = v(ins[2]) .. " = GETUPVAL $" .. tostring(ins[3])
      elseif op == O.SETUPVAL then
        s = "SETUPVAL $" .. tostring(ins[2]) .. ", " .. v(ins[3])
      elseif op == O.GETTABLE then
        s = v(ins[2]) .. " = GETTABLE " .. v(ins[3]) .. "[" .. v(ins[4]) .. "]"
      elseif op == O.SETTABLE then
        s = "SETTABLE " .. v(ins[2]) .. "[" .. v(ins[3]) .. "] = " .. v(ins[4])
      elseif op == O.NEWTABLE then
        s = v(ins[2]) .. " = NEWTABLE"
      elseif op == O.SETLISTM then
        s = "SETLISTM " .. v(ins[2]) .. "[" .. tostring(ins[3]) .. "...] = " .. v(ins[4])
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
          else parts[#parts + 1] = "$" .. tostring(src.idx) end
        end
        s = v(ins[2]) .. " = CLOSURE #" .. tostring(ins[3]) .. " [" .. table.concat(parts, ", ") .. "]"
      else
        s = n(op)
      end
      add("    " .. s)
    end
    local t = b.term
    local top = t[1]
    if top == O.JMP then
      add("    jmp b" .. tostring(t.target))
    elseif top == O.BR then
      add("    br " .. v(t.cond) .. " ? b" .. tostring(t.t) .. " : b" .. tostring(t.f))
    elseif top == O.RETURN then
      local parts = {}
      for vi = 1, #t.vals do parts[#parts + 1] = v(t.vals[vi]) end
      if t.multi ~= nil then parts[#parts + 1] = v(t.multi) .. "..." end
      add("    return " .. table.concat(parts, ", "))
    end
  end
  for i = 1, #proto.protos do
    dump_one(proto.protos[i], O, names, indent .. "  ", out, depth + 1)
  end
end

function M.dump(proto, O)
  local pname = type(proto) == "table" and tostring(proto.name) or "?"
  local OO, names = normalize_ops(O, pname)
  if OO == nil then error(names or "bad opcode map", 0) end
  local out = {}
  dump_one(proto, OO, names, "", out, 0)
  return table.concat(out, "\n")
end

return M
