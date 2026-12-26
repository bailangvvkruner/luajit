-- v3/selfhost/ir.lua
-- SSA IR verifier and deterministic textual dumper. Pure Lua 5.1.
-- Operand layouts mirror compiler.lua. Constants occupy ids 1..proto.nconst
-- and are defined in every block; values carry ids > nconst.

local M = {}

local function is_int(v)
  return type(v) == "number" and v == math.floor(v)
end

local function verify_one(proto, O)
  local function fail(msg)
    error("IR verify [" .. tostring(proto.name) .. "]: " .. msg, 0)
  end
  local nblocks = #proto.blocks
  if nblocks < 1 then fail("proto has no blocks") end
  local nvalues = proto.nvalues or 0
  local nconst = proto.nconst or 0
  if nconst < 0 or nvalues < nconst then fail("bad nconst/nvalues") end
  if type(proto.params) ~= "table" or #proto.params ~= proto.nparams then
    fail("params length mismatch")
  end
  -- Structural checks on all blocks.
  for bi = 1, nblocks do
    local b = proto.blocks[bi]
    if b == nil or b.id ~= bi then fail("block ids not dense") end
    if b.term == nil then fail("block " .. bi .. " has no terminator") end
    local t = b.term
    local top = t[1]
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
  -- Reachability and predecessor lists.
  local reachable = {}
  local stack = { 1 }
  reachable[1] = true
  while #stack > 0 do
    local id = stack[#stack]
    stack[#stack] = nil
    local t = proto.blocks[id].term
    local top = t[1]
    if top == O.JMP then
      if not reachable[t.target] then reachable[t.target] = true; stack[#stack + 1] = t.target end
    elseif top == O.BR then
      if not reachable[t.t] then reachable[t.t] = true; stack[#stack + 1] = t.t end
      if not reachable[t.f] then reachable[t.f] = true; stack[#stack + 1] = t.f end
    end
  end
  local preds = {}
  for bi = 1, nblocks do preds[bi] = {} end
  for bi = 1, nblocks do
    if reachable[bi] then
      local t = proto.blocks[bi].term
      local top = t[1]
      if top == O.JMP then
        if t.target ~= bi or true then
          local p = preds[t.target]
          p[#p + 1] = bi
        end
      elseif top == O.BR then
        if t.t == t.f then fail("BR with identical targets in block " .. bi) end
        local p1 = preds[t.t]; p1[#p1 + 1] = bi
        local p2 = preds[t.f]; p2[#p2 + 1] = bi
      end
    end
  end
  if #preds[1] > 0 then fail("entry block has predecessors") end
  -- Dominator sets.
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
  while changed do
    changed = false
    for bi = 2, nblocks do
      if reachable[bi] then
        local newd = { [bi] = true }
        local ps = preds[bi]
        if #ps > 0 then
          local first = true
          for pi = 1, #ps do
            local pd = dom[ps[pi]]
            if first then
              for k in next, pd do newd[k] = true end
              first = false
            else
              for k in next, newd do
                if k ~= bi and not pd[k] then newd[k] = nil end
              end
            end
          end
        end
        local old = dom[bi]
        local diff = false
        for k in next, newd do if not old[k] then diff = true; break end end
        for k in next, old do if not newd[k] then diff = true; break end end
        if diff then dom[bi] = newd; changed = true end
      end
    end
  end
  -- Definitions.
  local defblock = {}
  local deforder = {}
  local function define(val, blockid, order)
    if not is_int(val) or val < nconst + 1 or val > nvalues then
      fail("bad definition value id " .. tostring(val))
    end
    if defblock[val] ~= nil then
      fail("value v" .. val .. " defined more than once")
    end
    defblock[val] = blockid
    deforder[blockid][val] = order
  end
  for bi = 1, nblocks do if reachable[bi] then deforder[bi] = {} end end
  -- Params live in entry.
  for i = 1, #proto.params do
    local pv = proto.params[i]
    if not is_int(pv) or pv < nconst + 1 or pv > nvalues then
      fail("bad param value id " .. tostring(pv))
    end
    define(pv, 1, 0)
  end
  -- Collect phi/instr definitions in reachable blocks.
  for bi = 1, nblocks do
    if reachable[bi] then
      local b = proto.blocks[bi]
      for pi = 1, #b.phis do
        define(b.phis[pi].dst, bi, 0)
      end
      for ii = 1, #b.instrs do
        local ins = b.instrs[ii]
        -- Only instructions with a dst field are defined below after op switch.
        local op = ins[1]
        local hasdst = true
        if op == O.CELLSET or op == O.SETGLOBAL or op == O.SETUPVAL or
           op == O.SETTABLE or op == O.SETLISTM or op == O.CALL0 then
          hasdst = false
        end
        if hasdst then
          if ins[2] == nil then fail("instruction missing dst in block " .. bi) end
          define(ins[2], bi, ii)
        end
      end
    end
  end
  -- Value use checks.
  local function isval(x)
    return is_int(x) and x >= 1 and x <= nvalues
  end
  local function check_use(val, bi, order)
    if not isval(val) then fail("bad value operand " .. tostring(val) .. " in block " .. bi) end
    if val <= nconst then return end
    local db = defblock[val]
    if db == nil then fail("use of undefined v" .. val .. " in block " .. bi) end
    if db == bi then
      local o = deforder[bi][val]
      if o == nil then fail("use of undefined-in-block v" .. val .. " in block " .. bi) end
      if order ~= nil and order >= 0 and o >= order then
        fail("use before definition of v" .. val .. " in block " .. bi)
      end
    else
      if not dom[bi][db] then
        fail("v" .. val .. " defined in b" .. db .. " does not dominate b" .. bi)
      end
    end
  end
  local function check_use_in_pred(val, pred, target)
    if not isval(val) then fail("bad phi operand " .. tostring(val)) end
    if val <= nconst then return end
    local db = defblock[val]
    if db == nil then fail("phi uses undefined v" .. val .. " in block " .. target) end
    if db == pred then
      if deforder[pred][val] == nil then
        fail("phi arg v" .. val .. " not available in pred b" .. pred)
      end
    else
      if not dom[pred][db] then
        fail("phi arg v" .. val .. " defined in b" .. db .. " not dominating pred b" .. pred)
      end
    end
  end
  for bi = 1, nblocks do
    if reachable[bi] then
      local b = proto.blocks[bi]
      -- PHIs.
      for pi = 1, #b.phis do
        local phi = b.phis[pi]
        if type(phi.args) ~= "table" then fail("phi missing args") end
        local seen = {}
        for ai = 1, #phi.args do
          local arg = phi.args[ai]
          if not is_int(arg.pred) or not is_int(arg.val) then fail("bad phi arg") end
          if seen[arg.pred] then fail("duplicate phi pred b" .. tostring(arg.pred) .. " in b" .. bi) end
          seen[arg.pred] = true
          local found = false
          for pk = 1, #preds[bi] do if preds[bi][pk] == arg.pred then found = true; break end end
          if not found then fail("phi pred b" .. arg.pred .. " is not a predecessor of b" .. bi) end
          check_use_in_pred(arg.val, arg.pred, bi)
        end
        for pk = 1, #preds[bi] do
          if not seen[preds[bi][pk]] then
            fail("phi missing predecessor b" .. preds[bi][pk] .. " in b" .. bi)
          end
        end
      end
      -- Instructions.
      for ii = 1, #b.instrs do
        local ins = b.instrs[ii]
        local op = ins[1]
        if op == O.ADD or op == O.SUB or op == O.MUL or op == O.DIV or
           op == O.MOD or op == O.POW or op == O.CONCAT or
           op == O.EQ or op == O.NE or op == O.LT or op == O.LE or
           op == O.GT or op == O.GE then
          check_use(ins[3], bi, ii); check_use(ins[4], bi, ii)
        elseif op == O.UNM or op == O.NOT or op == O.LEN then
          check_use(ins[3], bi, ii)
        elseif op == O.TONUM then
          check_use(ins[3], bi, ii)
          if ins[4] ~= 1 and ins[4] ~= 2 and ins[4] ~= 3 then fail("bad TONUM kind") end
        elseif op == O.FORCMP then
          check_use(ins[3], bi, ii); check_use(ins[4], bi, ii); check_use(ins[5], bi, ii)
        elseif op == O.TUPLEGET then
          check_use(ins[3], bi, ii)
          if not is_int(ins[4]) or ins[4] < 0 then fail("bad TUPLEGET index") end
        elseif op == O.VARARG1 or op == O.VARARGM then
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
          if not is_int(ins[3]) or ins[3] < 1 or ins[3] > (proto.nupvals or 0) then
            fail("bad GETUPVAL index")
          end
        elseif op == O.SETUPVAL then
          if not is_int(ins[2]) or ins[2] < 1 or ins[2] > (proto.nupvals or 0) then
            fail("bad SETUPVAL index")
          end
          check_use(ins[3], bi, ii)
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
          local args = ins[3]
          if type(args) ~= "table" then fail("bad CALL0 args") end
          for ai = 1, #args do check_use(args[ai], bi, ii) end
          if ins[4] ~= nil then check_use(ins[4], bi, ii) end
        elseif op == O.CALL1 or op == O.CALLM then
          check_use(ins[3], bi, ii)
          local args = ins[4]
          if type(args) ~= "table" then fail("bad CALL args") end
          for ai = 1, #args do check_use(args[ai], bi, ii) end
          if ins[5] ~= nil then check_use(ins[5], bi, ii) end
        elseif op == O.CLOSURE then
          local pidx = ins[3]
          if not is_int(pidx) or pidx < 1 or pidx > #proto.protos then
            fail("bad CLOSURE proto index")
          end
          local child = proto.protos[pidx]
          local srcs = ins[4]
          if type(srcs) ~= "table" or #srcs ~= (child.nupvals or 0) then
            fail("CLOSURE upvalue source count mismatch")
          end
          for si = 1, #srcs do
            local src = srcs[si]
            if src.kind == 0 then
              check_use(src.val, bi, ii)
            elseif src.kind == 1 then
              if not is_int(src.idx) or src.idx < 1 or src.idx > (proto.nupvals or 0) then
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
  end
  -- Verify children recursively.
  for i = 1, #proto.protos do
    verify_one(proto.protos[i], O)
  end
  return true
end

local function normalize_ops(O)
  if O.O ~= nil then return O.O, O.names or {} end
  return O, O.names or {}
end

function M.verify(proto, O)
  local OO = normalize_ops(O)
  local ok, err = pcall(verify_one, proto, OO)
  if ok then return true, nil end
  return false, err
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

local function dump_one(proto, O, names, indent, out)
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
         op == O.EQ or op == O.NE or op == O.LT or op == O.LE or
         op == O.GT or op == O.GE then
        s = v(ins[2]) .. " = " .. n(op) .. " " .. v(ins[3]) .. ", " .. v(ins[4])
      elseif op == O.UNM or op == O.NOT or op == O.LEN then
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
    dump_one(proto.protos[i], O, names, indent .. "  ", out)
  end
end

function M.dump(proto, O)
  local OO, names = normalize_ops(O)
  local out = {}
  dump_one(proto, OO, names, "", out)
  return table.concat(out, "\n")
end

return M
