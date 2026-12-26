-- Host-side IR verifier hardening tests (SH-10). Run directly under host
-- LuaJIT default and -joff; not compiled as a guest by bootstrap.
local function script_base()
  local a0 = arg and arg[0] or "tests/14_verifier_bad_ir.lua"
  local last = nil
  for i = 1, #a0 do
    if string.sub(a0, i, i) == "/" then last = i end
  end
  if not last then return "." end
  if last == 1 then return "/" end
  return string.sub(a0, 1, last - 1)
end
local base = script_base() .. "/.."
local function load_module(name)
  local fn, err = loadfile(base .. "/" .. name .. ".lua")
  if not fn then error("cannot load " .. name .. ": " .. tostring(err)) end
  return fn()
end
local ops = load_module("opcodes")
local ir = load_module("ir")
local comp = load_module("compiler")
local O = ops.O

local pass_count = 0
local function weird(ok, err)
  return ok == false and type(err) == "string"
end
local function check_bad(label, proto, needle, opsarg)
  local o = opsarg
  if o == nil then o = ops end
  local pcall_ok, ok, err = pcall(ir.verify, proto, o)
  if not pcall_ok then
    error("verifier threw for " .. label .. ": " .. tostring(ok))
  end
  if ok ~= false or type(err) ~= "string" then
    error("expected false,err for " .. label .. " got " ..
          tostring(ok) .. "," .. tostring(err))
  end
  if needle ~= nil and string.find(err, needle, 1, true) == nil then
    error("wrong error for " .. label .. ": " .. err .. " (missing " .. needle .. ")")
  end
  pass_count = pass_count + 1
  print("PASS bad " .. label)
end
local function check_ok(label, proto, opsarg)
  local o = opsarg
  if o == nil then o = ops end
  local pcall_ok, ok, err = pcall(ir.verify, proto, o)
  if not pcall_ok then
    error("verifier threw for " .. label .. ": " .. tostring(ok))
  end
  if ok ~= true then
    error("expected valid for " .. label .. ": " .. tostring(err))
  end
  pass_count = pass_count + 1
  print("PASS ok " .. label)
end

local function make_valid(protos)
  return {
    name = "t", chunkname = "c", nparams = 0, is_vararg = false,
    consts = {}, nconst = 0, nvalues = 1, params = {},
    nupvals = 0, protos = protos or {},
    blocks = {
      { id = 1, phis = {}, instrs = { { O.NEWTABLE, 1 } },
        term = { [1] = O.RETURN, vals = { 1 } } },
    },
  }
end
local function add_unreachable(p, b)
  b.id = #p.blocks + 1
  p.blocks[#p.blocks + 1] = b
  return p
end
local function clone_ops()
  local o = {}
  for k, v in pairs(O) do o[k] = v end
  local names = {}
  for i = 1, #ops.names do names[i] = ops.names[i] end
  return { O = o, names = names }
end

check_ok("minimal", make_valid())
local cp = comp.compile("local x = 1\nreturn x + 2\n", "valid.lua", O)
check_ok("compiled", cp)

-- Bad opcodes/operands/blocks in reachable and unreachable blocks.
do
  local p = make_valid()
  p.blocks[1].instrs[1][1] = 999
  check_bad("reachable-opcode", p, "unknown instruction opcode")
end
do
  local p = make_valid()
  p.nvalues = 2
  add_unreachable(p, { phis = {}, instrs = { { 999, 2 } },
                       term = { [1] = O.RETURN, vals = {} } })
  check_bad("unreachable-opcode", p, "unknown instruction opcode")
end
do
  local p = make_valid()
  p.nvalues = 2
  add_unreachable(p, { phis = {}, instrs = { { O.ADD, 2, 1, 999 } },
                       term = { [1] = O.RETURN, vals = { 2 } } })
  check_bad("unreachable-bad-operand", p, "bad value operand")
end
do
  local p = make_valid()
  p.nvalues = 2
  add_unreachable(p, { phis = { { dst = 2, args = { { pred = 99, val = 1 } } } },
                       instrs = {}, term = { [1] = O.RETURN, vals = {} } })
  check_bad("unreachable-bad-phi-pred", p, "invalid")
end
do
  local p = make_valid()
  p.blocks[1].instrs = { { O.NEWTABLE } }
  check_bad("missing-dst", p, "missing dst")
end
do
  local p = make_valid()
  p.blocks[1].instrs = { 42 }
  check_bad("instruction-not-table", p, "not a table")
end
do
  local p = make_valid()
  p.blocks[1] = 7
  check_bad("block-not-table", p, "not a table")
end
do
  local p = make_valid()
  p.blocks = {}
  check_bad("no-blocks", p, "no blocks")
end
do
  local p = make_valid()
  p.blocks[1].id = 2
  check_bad("block-ids-dense", p, "block ids not dense")
end
do
  local p = make_valid()
  p.blocks[1].term = { [1] = O.JMP, target = 9 }
  check_bad("jmp-target", p, "bad JMP target")
end
do
  local p = make_valid()
  p.blocks[1].term = nil
  check_bad("missing-term", p, "has no terminator")
end
do
  local p = make_valid()
  p.blocks[1].term = { [1] = O.RETURN, vals = "x" }
  check_bad("return-vals", p, "bad RETURN vals")
end
do
  local p = make_valid()
  p.blocks[1].term = { [1] = O.RETURN, vals = { 99 } }
  check_bad("return-bad-operand", p, "bad value operand")
end
do
  local p = make_valid()
  p.nvalues = 1
  add_unreachable(p, { phis = {}, instrs = {},
                       term = { [1] = O.TONUM } })
  check_bad("bad-terminator-opcode", p, "bad terminator opcode")
end
do
  local p = make_valid()
  p.blocks[1].term = { [1] = O.TAILCALL, callee = 1, args = {} }
  check_ok("valid-tailcall-term", p)
end
do
  local p = make_valid()
  p.blocks[1].term = { [1] = O.TAILCALL, callee = 1, args = "bad" }
  check_bad("bad-tailcall-args", p, "bad TAILCALL args")
end
do
  local p = make_valid()
  p.blocks[1].term = { [1] = O.TAILCALL, callee = 99, args = {} }
  check_bad("tailcall-bad-callee", p, "bad value operand")
end
do
  local p = make_valid()
  p.blocks[1].instrs = { { O.TAILCALL, 1 } }
  p.blocks[1].term = { [1] = O.RETURN, vals = { 1 } }
  check_bad("tailcall-as-instruction", p, "unknown instruction opcode")
end
do
  local p = make_valid()
  p.blocks[1].instrs = { { O.NEWTABLE, 1 } }
  p.blocks[1].term = { [1] = O.BR, cond = 1, t = 2, f = 2 }
  add_unreachable(p, { phis = {}, instrs = {},
                       term = { [1] = O.RETURN, vals = {} } })
  check_bad("br-identical-targets", p, "identical targets")
end
do
  local p = make_valid()
  add_unreachable(p, { phis = {}, instrs = {},
                       term = { [1] = O.JMP, target = 1 } })
  check_bad("entry-predecessor", p, "entry block has predecessors")
end

-- Definitions/dominance/PHI rules including unreachable code.
do
  local p = make_valid()
  p.blocks[1].instrs = { { O.NEWTABLE, 1 }, { O.NEWTABLE, 1 } }
  check_bad("duplicate-def", p, "defined more than once")
end
do
  local p = make_valid()
  p.nvalues = 2
  p.blocks[1].instrs = { { O.ADD, 1, 1, 2 }, { O.NEWTABLE, 2 } }
  p.blocks[1].term = { [1] = O.RETURN, vals = { 1 } }
  check_bad("use-before-def", p, "use before definition")
end
do
  local p = make_valid()
  p.nvalues = 2
  p.blocks[1].instrs = { { O.NEWTABLE, 1 } }
  p.blocks[1].term = { [1] = O.BR, cond = 1, t = 2, f = 3 }
  p.blocks[2] = { id = 2, phis = {}, instrs = { { O.NEWTABLE, 2 } },
                  term = { [1] = O.JMP, target = 4 } }
  p.blocks[3] = { id = 3, phis = {}, instrs = {},
                  term = { [1] = O.JMP, target = 4 } }
  p.blocks[4] = { id = 4, phis = {}, instrs = {},
                  term = { [1] = O.RETURN, vals = { 2 } } }
  check_bad("non-dominating-use", p, "does not dominate")
end
do
  local p = make_valid()
  p.nvalues = 2
  p.blocks[1].instrs = { { O.NEWTABLE, 1 } }
  p.blocks[1].term = { [1] = O.BR, cond = 1, t = 2, f = 3 }
  p.blocks[2] = { id = 2, phis = {}, instrs = {},
                  term = { [1] = O.JMP, target = 4 } }
  p.blocks[3] = { id = 3, phis = {}, instrs = {},
                  term = { [1] = O.JMP, target = 4 } }
  p.blocks[4] = { id = 4, phis = { { dst = 2, args = { { pred = 2, val = 1 } } } },
                  instrs = {}, term = { [1] = O.RETURN, vals = { 2 } } }
  check_bad("phi-missing-pred", p, "phi missing predecessor")
end
do
  local p = make_valid()
  p.nvalues = 2
  p.blocks[1].instrs = { { O.NEWTABLE, 1 } }
  p.blocks[1].term = { [1] = O.BR, cond = 1, t = 2, f = 3 }
  p.blocks[2] = { id = 2, phis = {}, instrs = {},
                  term = { [1] = O.JMP, target = 4 } }
  p.blocks[3] = { id = 3, phis = {}, instrs = {},
                  term = { [1] = O.JMP, target = 4 } }
  p.blocks[4] = { id = 4, phis = { { dst = 2, args = {
                      { pred = 2, val = 1 }, { pred = 2, val = 1 },
                      { pred = 3, val = 1 } } } },
                  instrs = {}, term = { [1] = O.RETURN, vals = { 2 } } }
  check_bad("phi-duplicate-pred", p, "duplicate phi pred")
end
do
  local p = make_valid()
  p.blocks[1].phis = { { dst = 1, args = "bad" } }
  p.blocks[1].instrs = {}
  p.blocks[1].term = { [1] = O.RETURN, vals = {} }
  check_bad("phi-args-not-table", p, "phi missing args")
end
do
  local p = make_valid()
  p.nvalues = 2
  p.blocks[1].instrs = { { O.NEWTABLE, 1 } }
  check_bad("undefined-value-gap", p, "is not defined")
end

-- Constant/type/operand layout checks.
do
  local p = make_valid()
  p.nconst = 1; p.nvalues = 2; p.consts = { [1] = {} }
  check_bad("bad-const-type", p, "bad constant type")
end
do
  local p = make_valid()
  p.nconst = 1; p.nvalues = 2; p.consts = { [1] = 1, [2] = 2 }
  check_bad("bad-const-index", p, "bad constant index")
end
do
  local p = make_valid()
  p.nconst = 1; p.nvalues = 2; p.consts = { [1] = 42 }
  p.blocks[1].instrs = { { O.TONUM, 2, 1, 9 } }
  p.blocks[1].term = { [1] = O.RETURN, vals = { 2 } }
  check_bad("bad-tonum-kind", p, "bad TONUM kind")
end
do
  local p = make_valid()
  p.nconst = 1; p.nvalues = 2; p.consts = { [1] = 42 }
  p.blocks[1].instrs = { { O.TUPLEGET, 2, 1, -1 } }
  p.blocks[1].term = { [1] = O.RETURN, vals = { 2 } }
  check_bad("bad-tupleget-index", p, "bad TUPLEGET index")
end
do
  local p = make_valid()
  p.nvalues = 1; p.nupvals = 1
  p.blocks[1].instrs = { { O.GETUPVAL, 1, 2 } }
  p.blocks[1].term = { [1] = O.RETURN, vals = { 1 } }
  check_bad("bad-getupval-index", p, "bad GETUPVAL index")
end
do
  local p = make_valid()
  p.nconst = 1; p.nvalues = 1; p.consts = { [1] = 1 }; p.nupvals = 1
  p.blocks[1].instrs = { { O.SETUPVAL, 2, 1 } }
  p.blocks[1].term = { [1] = O.RETURN, vals = {} }
  check_bad("bad-setupval-index", p, "bad SETUPVAL index")
end
do
  local p = make_valid()
  p.nvalues = 1
  p.blocks[1].instrs = { { O.NEWTABLE, 1 }, { O.CALL0, 1, "bad" } }
  check_bad("bad-call-args", p, "bad CALL0 args")
end
do
  local child = make_valid()
  child.nupvals = 1
  local p = make_valid({ child })
  p.blocks[1].instrs = { { O.CLOSURE, 1, 1, {} } }
  check_bad("closure-upval-count", p, "upvalue source count mismatch")
end
do
  local child = make_valid()
  child.nupvals = 1
  local p = make_valid({ child })
  p.nvalues = 1
  p.blocks[1].instrs = { { O.CLOSURE, 1, 1, { { kind = 2 } } } }
  check_bad("closure-bad-kind", p, "bad CLOSURE source kind")
end

-- Opcode map validation and verify entry hardening.
do
  local o = clone_ops(); o.O.RETURN = nil
  check_bad("opmap-missing", make_valid(), "missing/bad opcode RETURN", o)
end
do
  local o = clone_ops(); o.O.SUB = o.O.ADD
  check_bad("opmap-duplicate", make_valid(), "duplicate opcode number", o)
end
do
  local o = clone_ops(); o.O.EXTRA = 100
  check_bad("opmap-extra-name", make_valid(), "unknown opcode name", o)
end
do
  local o = clone_ops(); o.names[1] = "WRONG"
  check_bad("opmap-names-mismatch", make_valid(), "opcode names mismatch", o)
end
do
  local o = clone_ops(); o.names[#o.names] = nil
  check_bad("opmap-names-short", make_valid(), "opcode names length mismatch", o)
end
do
  local o = { O = O }
  check_bad("opmap-names-missing", make_valid(), "missing opcode names", o)
end
do
  local ok, detail = ir.same_opmap(ops, { O = O, names = { "WRONG" } })
  if ok ~= false or type(detail) ~= "string" then
    error("same_opmap accepted bad names")
  end
  pass_count = pass_count + 1
  print("PASS same_opmap names mismatch")
end
do
  check_bad("opmap-not-table", make_valid(), "bad opcode map", 7)
end
do
  check_bad("proto-nil", nil, "not a table")
end

-- Proto/debug field and line metadata validation.
do
  local p = make_valid(); p.name = 123
  check_bad("proto-name-type", p, "proto.name is not a string")
end
do
  local p = make_valid(); p.chunkname = nil
  check_bad("proto-chunkname-type", p, "proto.chunkname is not a string")
end
do
  local p = make_valid(); p.is_vararg = "yes"
  check_bad("proto-vararg-flag", p, "bad is_vararg flag")
end
do
  local p = make_valid()
  p.nparams = 4097
  p.params = {}
  for i = 1, 4097 do p.params[i] = 1 end
  check_bad("proto-too-many-params", p, "bad nparams")
end
do
  local p = make_valid()
  p.blocks[1].instrs[1].line = -1
  check_bad("instr-line-negative", p, "bad instruction line")
end
do
  local p = make_valid()
  p.blocks[1].instrs[1].line = 1.5
  check_bad("instr-line-fraction", p, "bad instruction line")
end
do
  local p = make_valid()
  p.blocks[1].instrs[1].line = "2"
  check_bad("instr-line-string", p, "bad instruction line")
end
do
  local p = make_valid()
  p.blocks[1].instrs[1].line = 0 / 0
  check_bad("instr-line-nan", p, "bad instruction line")
end
do
  local p = make_valid()
  p.blocks[1].instrs[1].line = 2147483648
  check_bad("instr-line-too-large", p, "bad instruction line")
end
do
  local p = make_valid()
  p.blocks[1].term.line = -2
  check_bad("term-line-negative", p, "bad terminator line")
end
do
  local p = make_valid()
  p.nvalues = 2
  add_unreachable(p, { phis = {}, instrs = { { O.NEWTABLE, 2, line = -3 } },
                       term = { [1] = O.RETURN, vals = {} } })
  check_bad("unreachable-instr-line", p, "bad instruction line")
end

-- Dump is deterministic and line-sensitive, including missing/zero lines.
do
  local p = make_valid()
  local d0 = ir.dump(p, ops)
  if string.find(d0, "@0 ", 1, true) == nil then
    error("dump missing normalized @0 line metadata")
  end
  local p0 = make_valid(); p0.blocks[1].instrs[1].line = 0
  p0.blocks[1].term.line = 0
  if ir.dump(p0, ops) ~= d0 then
    error("missing and zero line metadata should dump identically")
  end
  local p1 = make_valid(); p1.blocks[1].instrs[1].line = 7
  p1.blocks[1].term.line = 0
  if ir.dump(p1, ops) == d0 then
    error("instruction line mutation did not change dump")
  end
  local p2 = make_valid(); p2.blocks[1].instrs[1].line = 0
  p2.blocks[1].term.line = 8
  if ir.dump(p2, ops) == d0 then
    error("terminator line mutation did not change dump")
  end
  pass_count = pass_count + 1
  print("PASS dump line metadata sensitivity")
end

-- Recursion depth and resource budgets.
do
  local p = make_valid()
  p.protos[1] = p
  check_bad("proto-cycle", p, "proto cycle")
end
do
  local child = make_valid()
  local root = child
  for i = 1, 70 do
    local parent = make_valid({ child })
    child = parent
    root = parent
  end
  check_bad("proto-too-deep", root, "nesting too deep")
end
do
  local p = make_valid()
  p.nvalues = 0
  p.blocks = {}
  for i = 1, 1025 do
    p.blocks[i] = { id = i, phis = {}, instrs = {},
                    term = { [1] = O.RETURN, vals = {} } }
  end
  check_bad("too-many-blocks", p, "too many blocks")
end
do
  local p = make_valid()
  p.nconst = 8193; p.nvalues = 8193
  check_bad("too-many-consts", p, "too many constants")
end
do
  local p = make_valid()
  p.nvalues = 40000
  check_bad("too-many-values", p, "too many values")
end

print("ALL VERIFIER HARDENING TESTS PASSED", pass_count)
