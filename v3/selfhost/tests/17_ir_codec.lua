-- Host-only deterministic IR codec v1 (schema 2) tests. Run directly under host LuaJIT
-- default and -joff; not compiled as a guest by bootstrap (classified host-only
-- in run_tests.sh).
local function script_base()
  local a0 = arg and arg[0] or "tests/17_ir_codec.lua"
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
local function read_file(path)
  local f, err = io.open(path, "rb")
  if not f then error("cannot open " .. path .. ": " .. tostring(err)) end
  local s = f:read("*a")
  f:close()
  return s
end

local ops = load_module("opcodes")
local ir = load_module("ir")
local codec = load_module("ir_codec")
local comp = load_module("compiler")
local vmmod = load_module("vm")
local libmod = load_module("lib")
local O = ops.O
local pass_count = 0

local function ok(cond, msg)
  if not cond then error(msg or "assertion failed", 2) end
end
local function bump(label)
  pass_count = pass_count + 1
  print("PASS " .. label)
end
local function must_verify(proto, label)
  local vok, verr = ir.verify(proto, ops)
  ok(vok, label .. ": " .. tostring(verr))
end
local function roundtrip(proto, label)
  must_verify(proto, label)
  local bytes = codec.serialize(proto, ops)
  ok(type(bytes) == "string" and #bytes > 0, label .. ": bad bytes")
  local again = codec.serialize(proto, ops)
  ok(bytes == again, label .. ": serialize is not deterministic")
  local decoded, err = codec.deserialize(bytes, ops)
  ok(decoded ~= nil, label .. ": deserialize failed: " .. tostring(err))
  must_verify(decoded, label .. " decoded")
  ok(ir.dump(proto, ops) == ir.dump(decoded, ops),
     label .. ": dump mismatch after roundtrip")
  ok(codec.serialize(decoded, ops) == bytes,
     label .. ": re-serialize mismatch after roundtrip")
  return bytes, decoded
end

-- ---------------------------------------------------------------------------
-- Edge constants: nil/bool/-0/inf/NaN/subnormal/binary string + metadata
-- ---------------------------------------------------------------------------
do
  local nan = 0 / 0
  local negzero = -0.0
  ok(1 / negzero < 0, "host -0.0 sign unavailable")
  local cs = {}
  cs[1] = nil
  cs[2] = false
  cs[3] = true
  cs[4] = 0
  cs[5] = negzero
  cs[6] = math.huge
  cs[7] = -math.huge
  cs[8] = nan
  cs[9] = ""
  cs[10] = "A\0B\"\\\n\xffprint"
  cs[11] = "printable ~!@#$%^&*()"
  cs[12] = 5e-324
  cs[13] = 1e308
  local p = {
    name = "edge\n\"\\\0name",
    chunkname = "dir/chunk\xff.lua",
    nparams = 0,
    is_vararg = true,
    nupvals = 2,
    consts = cs,
    nconst = 13,
    nvalues = 13,
    params = {},
    protos = {},
    blocks = {
      { id = 1, phis = {}, instrs = {},
        term = { [1] = O.RETURN, vals = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13 },
                 line = 3 } },
    },
  }
  local bytes, q = roundtrip(p, "edge-constants")
  ok(q.name == p.name, "name bytes changed")
  ok(q.chunkname == p.chunkname, "chunkname bytes changed")
  ok(q.nupvals == 2 and q.is_vararg == true, "proto flags changed")
  ok(q.consts[1] == nil, "nil constant changed")
  ok(q.consts[2] == false and q.consts[3] == true, "bool constants changed")
  ok(1 / q.consts[5] < 0, "-0.0 sign lost")
  ok(q.consts[6] == math.huge and q.consts[7] == -math.huge, "inf lost")
  ok(q.consts[8] ~= q.consts[8], "NaN not preserved")
  ok(q.consts[9] == "" and q.consts[10] == cs[10] and q.consts[11] == cs[11],
     "binary/printable strings changed")
  local function same_bits(a, b)
    local ah, al = ir.number_to_bits(a)
    local bh, bl = ir.number_to_bits(b)
    return ah == bh and al == bl
  end
  local bit_ids = { 4, 5, 6, 7, 12, 13 }
  for i = 1, #bit_ids do
    local k = bit_ids[i]
    ok(same_bits(p.consts[k], q.consts[k]), "number bits changed at k" .. k)
  end
  local d = ir.dump(q, ops)
  for _, needle in ipairs({ "nan", "inf", "-inf", "-0", "\\x00", "\\xff", "\\x0a" }) do
    ok(string.find(d, needle, 1, true) ~= nil, "dump missing token " .. needle)
  end
  ok(string.find(d, "@3 ", 1, true) ~= nil, "dump missing terminator line metadata")
  bump("edge constants / binary strings / line metadata")
end

-- ---------------------------------------------------------------------------
-- Round-trip generated protos for compiler/opcodes/ir/lib/vm
-- ---------------------------------------------------------------------------
do
  local modules = { "compiler", "opcodes", "ir", "lib", "vm" }
  for i = 1, #modules do
    local name = modules[i]
    local path = base .. "/" .. name .. ".lua"
    local src = read_file(path)
    local proto = comp.compile(src, "v3/selfhost/" .. name .. ".lua", O)
    local bytes = roundtrip(proto, "module " .. name)
    print("PASS module " .. name .. " bytes=" .. tostring(#bytes))
    pass_count = pass_count + 1
  end
end

-- ---------------------------------------------------------------------------
-- Complex CFG: loops/PHIs/closures/multicall/varargs/setlist/v3 lambda
-- ---------------------------------------------------------------------------
do
  local src = [[
local function mk(x)
  local acc = 0
  for i = 1, x do
    acc = acc + i
  end
  return function(y) return acc + y end
end
local function multi(a, ...va)
  local t = {}
  for i = 1, va.n do t[i] = va[i] end
  return a, va.n, ...
end
local f = mk(5)
local a, b, c, d = multi("x", 1, nil, 3)
local t2 = { multi("q", 7, 8) }
return f(2), a, b, c, d, t2[3], (|p, ...va| -> p + va.n + (va[1] or 0))(10, 20, nil)
]]
  local proto = comp.compile(src, "complex.lua", O)
  local _, decoded = roundtrip(proto, "complex-cfg")
  local vm1 = vmmod.new(libmod, ops)
  local vm2 = vmmod.new(libmod, ops)
  local r1 = vm1:call_proto(proto, { n = 0 })
  local r2 = vm2:call_proto(decoded, { n = 0 })
  ok(r1.n == r2.n, "complex result arity mismatch")
  for i = 1, r1.n do
    ok(r1[i] == r2[i], "complex result mismatch at " .. i)
  end
  ok(r2[1] == 17 and r2[2] == "x" and r2[3] == 3 and r2[4] == 1 and
     r2[5] == nil and r2[6] == 7 and r2[7] == 32,
     "complex result values wrong")
  bump("complex CFG/closures/multicall/varargs roundtrip + execution")
end

-- TAILCALL terminator: dump/serialize/deserialize roundtrip and execution.
do
  local src = [[
local function many(a, b, c) return a, b, c end
local function t1(...) return many("t", ...) end
local function t2() return (many(1, 2, 3)) end
return select("#", t1(7, nil, 9)), t1(7, nil, 9), select("#", t2()), t2()
]]
  local proto = comp.compile(src, "tailcall.lua", O)
  local d = ir.dump(proto, ops)
  ok(string.find(d, " tailcall ", 1, true) ~= nil,
     "TAILCALL terminator missing from dump")
  local _, decoded = roundtrip(proto, "tailcall-cfg")
  local vm1 = vmmod.new(libmod, ops)
  local vm2 = vmmod.new(libmod, ops)
  local r1 = vm1:call_proto(proto, { n = 0 })
  local r2 = vm2:call_proto(decoded, { n = 0 })
  ok(r1.n == r2.n and r1.n == 4, "tailcall result arity mismatch")
  for i = 1, r1.n do
    ok(r1[i] == r2[i], "tailcall result mismatch at " .. i)
  end
  ok(r2[1] == 3 and r2[2] == "t" and r2[3] == 1 and r2[4] == 1,
     "tailcall result values wrong")
  bump("TAILCALL terminator roundtrip + execution")
end

-- ---------------------------------------------------------------------------
-- Malformed/negative inputs
-- ---------------------------------------------------------------------------
local function desc_ok(bytes, label, needle)
  local p, err = codec.deserialize(bytes, ops)
  if p ~= nil then error(label .. ": unexpectedly decoded") end
  if type(err) ~= "string" or #err == 0 then
    error(label .. ": missing error string")
  end
  if needle ~= nil and string.find(err, needle, 1, true) == nil then
    error(label .. ": error [" .. err .. "] missing needle [" .. needle .. "]")
  end
  pass_count = pass_count + 1
  print("PASS reject " .. label)
end
local function flip(s, i)
  local c = string.byte(s, i)
  local nc
  if c >= 128 then nc = c - 128 else nc = c + 128 end
  return string.sub(s, 1, i - 1) .. string.char(nc) .. string.sub(s, i + 1)
end
local function be32(n)
  local b1 = math.floor(n / 16777216) % 256
  local b2 = math.floor(n / 65536) % 256
  local b3 = math.floor(n / 256) % 256
  local b4 = n % 256
  return string.char(b1, b2, b3, b4)
end
local function u8(n) return string.char(n) end
local function str(s) return be32(#s) .. s end
local function wrap(content) return content .. be32(codec.hash(content)) end
local names = ops.names
local function header(version, schema, opnames, ids, op_hash_override)
  local h = be32(version) .. be32(schema) .. be32(#opnames)
  for i = 1, #opnames do
    h = h .. be32(ids[i]) .. str(opnames[i])
  end
  local oh = op_hash_override
  if oh == nil then oh = codec.hash(h) end
  return codec.MAGIC .. h .. be32(oh)
end
local function canonical_header()
  local ids = {}
  for i = 1, #names do ids[i] = O[names[i]] end
  return header(codec.VERSION, codec.SCHEMA, names, ids)
end
local function minimal_payload(opts)
  opts = opts or {}
  local name = opts.name or "t"
  local chunk = opts.chunk or "c"
  local nparams = opts.nparams or 0
  local nconst = opts.nconst or 0
  local nvalues = opts.nvalues or 0
  local nupvals = opts.nupvals or 0
  local vararg = opts.vararg or 0
  local body = str(name) .. str(chunk) .. be32(nparams) .. u8(vararg) ..
    be32(nupvals) .. be32(nconst) .. be32(nvalues)
  if opts.consts_bytes ~= nil then body = body .. opts.consts_bytes end
  if opts.params_bytes ~= nil then body = body .. opts.params_bytes end
  if opts.blocks_bytes ~= nil then body = body .. opts.blocks_bytes
  else
    local term_op = opts.term_op or O.RETURN
    local term_tail = opts.term_tail
    if term_tail == nil then
      if term_op == O.JMP then term_tail = be32(1)
      elseif term_op == O.RETURN then term_tail = be32(0) .. u8(0)
      else term_tail = be32(1) .. be32(2) end
    end
    body = body .. be32(1) .. be32(1) .. be32(0) .. be32(0) .. u8(0) ..
      be32(term_op) .. term_tail
  end
  if opts.children_bytes ~= nil then body = body .. opts.children_bytes
  else body = body .. be32(0) end
  return body
end
local function payload_bytes(opts)
  return wrap(canonical_header() .. minimal_payload(opts))
end
local valid_bytes = payload_bytes()
do
  local p, err = codec.deserialize(valid_bytes, ops)
  ok(p ~= nil, "handcrafted minimal bytes failed: " .. tostring(err))
  local _ = roundtrip(p, "handcrafted-minimal")
  bump("handcrafted minimal valid payload")
end

-- Truncation / trailing / corruption / oversize.
desc_ok("", "empty-input", "truncated")
desc_ok("LJ3IR", "short-magic", "truncated")
desc_ok(string.sub(valid_bytes, 1, 8), "truncated-header", nil)
desc_ok(string.sub(valid_bytes, 1, #valid_bytes - 1), "truncated-tail", nil)
desc_ok(string.sub(valid_bytes, 1, 20), "truncated-middle", nil)
desc_ok(valid_bytes .. "\0", "trailing-byte", "checksum")
local flip_positions = { 1, 7, 15, math.floor(#valid_bytes / 2), #valid_bytes }
for i = 1, #flip_positions do
  local pos = flip_positions[i]
  desc_ok(flip(valid_bytes, pos), "bitflip@" .. tostring(pos), nil)
end
desc_ok(string.rep("x", codec.MAX_BYTES + 1), "oversize-input", "oversize")

-- Crafted payloads with valid checksums exercise parser limits/tags/opcodes.
desc_ok(payload_bytes({ nconst = 1, nvalues = 1, consts_bytes = u8(9) }),
  "bad-constant-tag", "unknown constant tag")
desc_ok(wrap(canonical_header() ..
  str("t") .. str("c") .. be32(0) .. u8(0) .. be32(0) .. be32(1) ..
  be32(1) .. u8(3)),
  "truncated-constant-number", "truncated constant number")
desc_ok(payload_bytes({ nconst = 4294967295, nvalues = 4294967295 }),
  "count-bomb-consts", "limit")
desc_ok(payload_bytes({ nparams = 4097 }), "count-bomb-params", "limit")
desc_ok(payload_bytes({ nupvals = 4097 }), "count-bomb-nupvals", "limit")
desc_ok(payload_bytes({ nvalues = 32769 }), "count-bomb-values", "limit")
desc_ok(payload_bytes({ blocks_bytes = be32(4294967295) }),
  "count-bomb-blocks", "limit")
desc_ok(payload_bytes({ blocks_bytes = be32(1) .. be32(1) .. be32(0) ..
  be32(4294967295) .. u8(0) .. be32(O.RETURN) .. be32(0) .. u8(0) }),
  "count-bomb-instrs", "limit")
desc_ok(payload_bytes({ children_bytes = be32(4294967295) }),
  "count-bomb-protos", "limit")
desc_ok(wrap(canonical_header() .. be32(4294967295)),
  "count-bomb-string-len", "limit")
desc_ok(payload_bytes({ nconst = 2, nvalues = 1 }),
  "bad-nconst-nvalues", "nconst/nvalues")
desc_ok(payload_bytes({ vararg = 2 }), "bad-vararg-flag", "vararg flag")
desc_ok(payload_bytes({ blocks_bytes = be32(1) .. be32(2) .. be32(0) ..
  be32(0) .. u8(0) .. be32(O.RETURN) .. be32(0) .. u8(0) }),
  "bad-block-id", "block ids not dense")
desc_ok(payload_bytes({ term_op = 9999 }), "bad-terminator-opcode",
  "bad terminator opcode")
desc_ok(payload_bytes({ blocks_bytes = be32(1) .. be32(1) .. be32(0) ..
  be32(1) .. u8(0) .. be32(9999) }),
  "bad-instruction-opcode", "bad instruction opcode")
desc_ok(payload_bytes({ blocks_bytes = be32(1) .. be32(1) .. be32(0) ..
  be32(1) .. u8(0) .. be32(O.RETURN) }),
  "terminator-as-instruction", "bad instruction opcode")
desc_ok(payload_bytes({ blocks_bytes = be32(1) .. be32(1) .. be32(0) ..
  be32(0) .. u8(2) .. be32(O.RETURN) .. be32(0) .. u8(0) }),
  "bad-line-flag", "line flag")
desc_ok(payload_bytes({ blocks_bytes = be32(1) .. be32(1) .. be32(0) ..
  be32(0) .. u8(0) .. be32(O.RETURN) .. be32(0) .. u8(2) }),
  "bad-multi-flag", "return multi flag")
desc_ok(payload_bytes({ blocks_bytes = be32(1) .. be32(1) .. be32(0) ..
  be32(1) .. u8(0) .. be32(O.CLOSURE) .. be32(1) .. be32(1) .. be32(1) ..
  u8(9) .. be32(0) }),
  "bad-closure-source-kind", "closure source kind")
desc_ok(payload_bytes({ nvalues = 1 }),
  "decode-then-verify-fails", "is not defined")
desc_ok(payload_bytes({ term_op = O.TAILCALL,
  term_tail = be32(0) .. be32(4294967295) }),
  "tailcall-args-count-bomb", "limit")

-- Header binding: version/schema/opcode entries/hash and trailing valid-hash.
local ids = {}
for i = 1, #names do ids[i] = O[names[i]] end
local function wrap_with_header(h, payload)
  return wrap(h .. payload)
end
desc_ok(wrap_with_header(header(2, codec.SCHEMA, names, ids), minimal_payload()),
  "bad-version", "unsupported version")
desc_ok(wrap_with_header(header(codec.VERSION, codec.SCHEMA + 1, names, ids),
  minimal_payload()), "bad-schema", "unsupported schema")
local bad_ids = {}
for i = 1, #names do bad_ids[i] = ids[i] end
bad_ids[1] = bad_ids[1] + 1
desc_ok(wrap_with_header(header(codec.VERSION, codec.SCHEMA, names, bad_ids),
  minimal_payload()), "opcode-entry-mismatch", "opcode map mismatch")
desc_ok(wrap_with_header(header(codec.VERSION, codec.SCHEMA, names, ids, 123456),
  minimal_payload()), "opcode-hash-mismatch", "opcode table hash mismatch")
local trailing_content = canonical_header() .. minimal_payload() .. "\0"
desc_ok(wrap(trailing_content), "trailing-valid-checksum", "trailing bytes")

-- Opcode map passed to deserialize/serialize must match names AND numbers.
do
  local function clone_ops()
    local o = {}
    for k, v in pairs(O) do o[k] = v end
    local ns = {}
    for i = 1, #names do ns[i] = names[i] end
    return { O = o, names = ns }
  end
  local bad = clone_ops(); bad.names[1] = "NOPE"
  local p, err = codec.deserialize(valid_bytes, bad)
  ok(p == nil and type(err) == "string" and
     string.find(err, "opcode names mismatch", 1, true) ~= nil,
     "bad names opmap accepted: " .. tostring(err))
  local bad2 = clone_ops(); bad2.O.ADD = 99
  local p2, err2 = codec.deserialize(valid_bytes, bad2)
  ok(p2 == nil and type(err2) == "string",
     "bad number opmap accepted")
  local base_proto = assert(codec.deserialize(valid_bytes, ops))
  local sok, serr = pcall(codec.serialize, base_proto, bad)
  ok(sok == false and type(serr) == "string", "serialize accepted bad opmap")
  bump("opcode map binding mismatch rejection")
end

-- Serialize rejects malformed proto/opmap via errors (not silent bytes).
do
  local good = assert(codec.deserialize(valid_bytes, ops))
  local badp = {
    name = "bad", chunkname = "c", nparams = 0, is_vararg = false,
    nupvals = 0, consts = {}, nconst = 0, nvalues = 1, params = {},
    protos = {}, blocks = {},
  }
  local ok1, err1 = pcall(codec.serialize, badp, ops)
  ok(ok1 == false and type(err1) == "string", "serialize accepted invalid proto")
  local bad2 = {
    name = "bad", chunkname = "c", nparams = 0, is_vararg = false,
    nupvals = 0, consts = {}, nconst = 0, nvalues = 0, params = {},
    protos = {}, blocks = { { id = 1, phis = {}, instrs = {},
      term = { [1] = O.RETURN, vals = {} } } },
  }
  local bytes2 = codec.serialize(bad2, ops)
  ok(bytes2 == codec.serialize(bad2, ops), "repeat serialize mismatch")
  local ok3, err3 = pcall(codec.serialize, good, { O = O })
  ok(ok3 == false and type(err3) == "string", "serialize accepted unnamed opmap")
  bump("serialize invalid proto/opmap rejection")
end

print("ALL IR CODEC TESTS PASSED", pass_count)
