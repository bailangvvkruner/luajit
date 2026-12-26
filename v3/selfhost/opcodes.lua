-- v3/selfhost/opcodes.lua
-- Numeric opcode table shared by the SSA compiler, IR verifier/dumper and VM.
-- Pure Lua 5.1, no dependencies. Instructions are tables whose first field is
-- one of these numbers; see compiler.lua for the operand layouts.

local names = {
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

local O = {}
local names_out = {}
for i = 1, #names do
  O[names[i]] = i
  names_out[i] = names[i]
end

return {
  O = O,
  names = names_out,
  -- Instructions with two value operands and a dst: {op, dst, a, b}
  binary = {
    ["ADD"] = true, ["SUB"] = true, ["MUL"] = true, ["DIV"] = true,
    ["MOD"] = true, ["POW"] = true, ["CONCAT"] = true,
    ["IDIV"] = true, ["BAND"] = true, ["BOR"] = true, ["BXOR"] = true,
    ["SHL"] = true, ["SHR"] = true, ["SAR"] = true,
    ["EQ"] = true, ["NE"] = true, ["LT"] = true, ["LE"] = true,
    ["GT"] = true, ["GE"] = true,
  },
  -- Instructions with one value operand and a dst: {op, dst, a}
  unary = {
    ["UNM"] = true, ["NOT"] = true, ["LEN"] = true, ["BNOT"] = true,
  },
}
