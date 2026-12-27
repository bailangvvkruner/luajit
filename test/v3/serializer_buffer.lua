-- Binary serializer boundary tests for string.buffer / lj_serialize.c.
-- Run with: luajit test/v3/serializer_buffer.lua
--           luajit -joff test/v3/serializer_buffer.lua
-- Default and -joff must print the same final line.

local buffer = assert(require("string.buffer"))

local checks = 0
local function eq(actual, expected, msg)
  checks = checks + 1
  if actual ~= expected then
    error((msg or "mismatch") .. ": got " .. tostring(actual) ..
          ", expected " .. tostring(expected), 2)
  end
end

local function expect_error(fn, needle, msg)
  local ok, err = pcall(fn)
  checks = checks + 1
  if ok then
    error((msg or "expected error") .. ": call unexpectedly succeeded", 2)
  end
  local text = tostring(err)
  if needle and not text:find(needle, 1, true) then
    error((msg or "wrong error") .. ": [" .. text ..
          "] does not contain [" .. tostring(needle) .. "]", 2)
  end
  return text
end

local function enc_error(value, needle, msg)
  return expect_error(function() return buffer.encode(value) end,
                      needle, msg)
end

local function dec_error(encoded, needle, msg)
  return expect_error(function() return buffer.decode(encoded) end,
                      needle, msg)
end

-- 1. Simple API and primitive tags.
eq(type(buffer.encode), "function")
eq(type(buffer.decode), "function")
eq(type(buffer.new), "function")
eq(buffer.encode(nil), "\0", "nil tag")
eq(buffer.encode(false), "\1", "false tag")
eq(buffer.encode(true), "\2", "true tag")
local ok_nil, nil_val = pcall(buffer.decode, "\0")
eq(ok_nil, true)
eq(nil_val, nil, "decode nil")
eq(buffer.decode("\1"), false)
eq(buffer.decode("\2"), true)
eq(buffer.decode(buffer.encode(42)), 42)
-- ARM64's dual-number VM stores integral literals as TValue/int
-- (SER_TAG_INT: 1+4 bytes); x64 GC64 single-number stores TValue/num
-- (SER_TAG_NUM: 1+8 bytes).
local dualnum = jit and jit.arch == "arm64"
if dualnum then
  eq(#buffer.encode(42), 5, "int number encoding size")
  eq(buffer.encode(42):byte(1), 6, "int num tag")
else
  eq(#buffer.encode(42), 9, "number encoding size")
  eq(buffer.encode(42):byte(1), 7, "num tag")
end
eq(buffer.decode(string.char(6, 42, 0, 0, 0)), 42,
   "decode explicit int32 tag")
eq(#buffer.encode(1.5), 9, "double encoding size")
eq(buffer.encode(1.5):byte(1), 7, "double num tag")
eq(buffer.decode(buffer.encode(1.5)), 1.5)

-- Numbers: NaN/Inf/-0 allowed in binary format and preserved.
local nan_enc = buffer.encode(0/0)
local nan_dec = buffer.decode(nan_enc)
eq(type(nan_dec), "number")
eq(nan_dec ~= nan_dec, true, "NaN roundtrip")
local inf_dec = buffer.decode(buffer.encode(1/0))
eq(inf_dec, math.huge, "+Inf roundtrip")
local ninf_dec = buffer.decode(buffer.encode(-1/0))
eq(ninf_dec, -math.huge, "-Inf roundtrip")
local negzero_dec = buffer.decode(buffer.encode(-0.0))
eq(1 / negzero_dec, -math.huge, "-0 roundtrip")

-- 2. Strings: NUL/binary, empty, and U124 tag-size boundaries.
eq(buffer.decode(buffer.encode("")), "", "empty string")
eq(#buffer.encode(""), 1, "empty string encoding")
eq(buffer.encode(""):byte(1), 0x20, "empty string tag")
local nul_str = "a\0b\0c"
eq(buffer.decode(buffer.encode(nul_str)), nul_str, "embedded NUL")
local all_bytes = {}
for i = 0, 255 do all_bytes[#all_bytes + 1] = string.char(i) end
all_bytes = table.concat(all_bytes)
eq(buffer.decode(buffer.encode(all_bytes)), all_bytes, "all byte values")

local function string_boundary(len)
  local s = string.rep("A", len)
  local enc = buffer.encode(s)
  eq(buffer.decode(enc), s, "string boundary " .. len)
  return enc
end
local s1 = string_boundary(0xbf)  -- tag 0xdf, 1-byte prefix
eq(#s1, 1 + 0xbf)
eq(s1:byte(1), 0xdf)
local s2 = string_boundary(0xc0)  -- tag 0xe0, 2-byte prefix
eq(#s2, 2 + 0xc0)
eq(s2:byte(1), 0xe0)
eq(s2:byte(2), 0x00)
local s3 = string_boundary(0x1fdf - 0x20)  -- tag 0x1fdf, 2-byte prefix
eq(s3:byte(1), 0xfe)
eq(s3:byte(2), 0xff)
local s4 = string_boundary(0x1fe0 - 0x20)  -- tag 0x1fe0, 5-byte prefix
eq(#s4, 5 + (0x1fe0 - 0x20))
eq(s4:byte(1), 0xff)
eq(s4:byte(2), 0xe0)
eq(s4:byte(3), 0x1f)
eq(s4:byte(4), 0)
eq(s4:byte(5), 0)

-- 3. Table roundtrips: arrays, hashes, mixed, shared-as-tree semantics.
local empty = buffer.decode(buffer.encode({}))
eq(type(empty), "table")
eq(next(empty), nil, "empty table roundtrip")

local arr = { 1, "two", true, false, 5.5 }
local arr_back = buffer.decode(buffer.encode(arr))
eq(#arr_back, 5)
for i = 1, 5 do eq(arr_back[i], arr[i], "array item " .. i) end

local obj = { alpha = 1, beta = "two", gamma = { x = true } }
local obj_back = buffer.decode(buffer.encode(obj))
eq(obj_back.alpha, 1)
eq(obj_back.beta, "two")
eq(obj_back.gamma.x, true)

local mixed = { [0] = "zero", [1] = "one", key = "value" }
local mixed_back = buffer.decode(buffer.encode(mixed))
eq(mixed_back[0], "zero")
eq(mixed_back[1], "one")
eq(mixed_back.key, "value")

-- Leading array holes are valid in the binary format (1-based array tag).
local hole_first = { [2] = "x", [3] = "y" }
local hole_first_back = buffer.decode(buffer.encode(hole_first))
eq(hole_first_back[1], nil)
eq(hole_first_back[2], "x")
eq(hole_first_back[3], "y")

-- Multiple references are serialized as trees (distinct objects on decode).
local shared = { v = 7 }
local shared_back = buffer.decode(buffer.encode({ a = shared, b = shared }))
eq(shared_back.a.v, 7)
eq(shared_back.b.v, 7)
eq(rawequal(shared_back.a, shared_back.b), false,
   "shared references become distinct copies")

-- Metatables are ignored without a metatable dictionary.
local mt_called = false
local mt_src = setmetatable({ a = 1 }, {
  __tostring = function() mt_called = true; return "bad" end,
})
local mt_plain = buffer.decode(buffer.encode(mt_src))
eq(mt_plain.a, 1)
eq(mt_called, false, "__tostring not called by encoder")
eq(getmetatable(mt_plain), nil, "metatable ignored without dictionary")

-- 4. Depth limits (LJ_SERIALIZE_DEPTH = 100).
local function nested_tables(n)
  local root = {}
  local cur = root
  for _ = 2, n do
    local next_t = {}
    cur[1] = next_t
    cur = next_t
  end
  return root
end
local depth100 = buffer.encode(nested_tables(100))
eq(#depth100, 199, "depth 100 encoding size")
local depth100_back = buffer.decode(depth100)
local cur = depth100_back
for _ = 2, 100 do cur = cur[1] end
eq(type(cur), "table")
eq(next(cur), nil)
enc_error(nested_tables(101), "too deep to serialize", "depth 101 rejected")
-- Crafted 100 one-based array wrappers + empty table = 101 nested tables.
-- Tag 0x0c (1-based array) with count 2 carries exactly one value at key 1.
local deep_bad = string.rep(string.char(12, 2), 100) .. string.char(8)
dec_error(deep_bad, "too deep to serialize", "decode depth 101 rejected")
local deep_ok = string.rep(string.char(12, 2), 99) .. string.char(8)
local ok_deep, deep_val = pcall(buffer.decode, deep_ok)
eq(ok_deep, true, "decode depth 100 accepted")
local dcur = deep_val
for _ = 1, 99 do dcur = dcur[1] end
eq(next(dcur), nil)

-- 5. Large objects and streaming.
local big_arr = {}
for i = 1, 4096 do big_arr[i] = i * 3 - 1 end
local big_arr_back = buffer.decode(buffer.encode(big_arr))
eq(#big_arr_back, 4096)
for i = 1, 4096 do eq(big_arr_back[i], big_arr[i], "big array " .. i) end

local big_obj = {}
for i = 1, 1000 do big_obj[string.format("k%04d", i)] = "v" .. i end
local big_obj_back = buffer.decode(buffer.encode(big_obj))
local count = 0
for _ in next, big_obj_back do count = count + 1 end
eq(count, 1000, "big object key count")
eq(big_obj_back.k0001, "v1")
eq(big_obj_back.k0500, "v500")
eq(big_obj_back.k1000, "v1000")

local big_bin = string.rep("\0\1\2\255", 16384)
local big_bin_back = buffer.decode(buffer.encode(big_bin))
eq(#big_bin_back, #big_bin)
eq(big_bin_back == big_bin, true, "large binary roundtrip")

local stream = buffer.new()
stream:encode({ a = 1 }):encode("two"):encode(42):encode(true)
eq(#stream > 0, true)
local v1 = stream:decode()
local v2 = stream:decode()
local v3 = stream:decode()
local v4 = stream:decode()
eq(v1.a, 1)
eq(v2, "two")
eq(v3, 42)
eq(v4, true)
eq(#stream, 0, "stream fully consumed")

local chained = buffer.new()
local str_chained = chained:reset():encode({ x = 1 }):get()
eq(type(str_chained), "string")
local dec_chained = chained:reset():set(str_chained):decode()
eq(dec_chained.x, 1)
eq(#chained, 0)
dec_error((str_chained .. str_chained), "left-over data in buffer",
          "standalone decode rejects trailing object")
local buf_trailing = buffer.new()
buf_trailing:set(str_chained .. str_chained)
eq(buf_trailing:decode().x, 1)
eq(buf_trailing:decode().x, 1)
eq(#buf_trailing, 0, "buffer method consumes one object at a time")
expect_error(function() return buffer.new():decode() end,
             "unexpected end of buffer", "buffer method empty decode")

-- 6. Dictionary and metatable options.
local function dict_opts(list)
  local copy = {}
  for i = 1, #list do copy[i] = list[i] end
  return { dict = copy }
end
local dict_enc = buffer.new(dict_opts({ "alpha", "beta", "gamma" }))
local dict_dec = buffer.new(dict_opts({ "alpha", "beta", "gamma" }))
local dict_obj = { alpha = 1, beta = { gamma = "x" }, other = true }
local dict_bytes = dict_enc:reset():encode(dict_obj):get()
local dict_back = dict_dec:set(dict_bytes):decode()
eq(dict_back.alpha, 1)
eq(dict_back.beta.gamma, "x")
eq(dict_back.other, true)
local plain_dict_bytes = buffer.new():reset():encode(dict_obj):get()
eq(#dict_bytes < #plain_dict_bytes, true, "dict shrinks key encoding")

local no_dict_dec = buffer.new()
expect_error(function()
  return no_dict_dec:set(dict_bytes):decode()
end, "cannot deserialize dictionary index", "dict required for decode")

local enc_disabled = buffer.new(dict_opts({ "alpha", "beta" }))
local disabled_bytes = enc_disabled:reset():encode({ beta = 9 }):get()
local dec_disabled = buffer.new({ dict = { "alpha", false } })
expect_error(function()
  return dec_disabled:set(disabled_bytes):decode()
end, "cannot deserialize dictionary index 2", "disabled dict entry rejected")

local mt = { __index = function() return 9 end }
local mt_enc = buffer.new({ metatable = { mt } })
local mt_dec = buffer.new({ metatable = { mt } })
local mt_bytes = mt_enc:reset():encode(setmetatable({ a = 1 }, mt)):get()
local mt_back = mt_dec:set(mt_bytes):decode()
eq(getmetatable(mt_back), mt, "metatable dict roundtrip")
eq(mt_back.a, 1)
eq(mt_back.missing, 9, "decoded metatable is live")
local plain_mt_dec = buffer.new()
expect_error(function()
  return plain_mt_dec:set(mt_bytes):decode()
end, "cannot deserialize dictionary index", "metatable dict required for decode")

-- 7. Unsupported types, cycles and malformed input rejection.
local fn = function() end
local th = coroutine.create(function() end)
local ud = buffer.new()
enc_error(fn, "cannot serialize 'function'", "function rejected")
enc_error(th, "cannot serialize 'thread'", "thread rejected")
enc_error(ud, "cannot serialize 'userdata'", "buffer userdata rejected")

local cyc = {}
cyc.self = cyc
enc_error(cyc, "too deep to serialize", "cycle rejected via depth")

local function check_malformed(data, needle, msg)
  dec_error(data, needle, msg)
end
check_malformed("", "unexpected end of buffer", "empty input")
check_malformed(string.char(6, 1, 2), "unexpected end of buffer",
               "truncated int")
check_malformed(string.char(7, 1, 2, 3, 4), "unexpected end of buffer",
               "truncated double")
check_malformed(string.char(0x21), "unexpected end of buffer",
               "truncated string")
check_malformed(string.char(0x10) .. string.rep("a", 7),
               "unexpected end of buffer", "truncated int64")
check_malformed(string.char(0x13), "cannot deserialize tag 0x13",
               "invalid tag 0x13")
check_malformed(string.char(0x1f), "cannot deserialize tag 0x1f",
               "invalid tag 0x1f")
check_malformed(string.char(15, 0), "cannot deserialize dictionary index 1",
               "dict tag without dict")
check_malformed(string.char(14, 0, 8),
               "cannot deserialize dictionary index 1",
               "metatable tag without dict")

-- Crafted hash table with duplicate key "a".
local dup_key = string.char(9, 2, 0x21, 97, 2, 0x21, 97, 1)
check_malformed(dup_key, "duplicate table key", "duplicate hash key")
check_malformed(string.char(9, 1, 0, 0), "table index is nil",
               "nil hash key rejected")

-- Malformed huge table counts must fail as truncated data without trying a
-- huge table allocation first (hardened in lj_serialize.c).
local huge_u124 = string.char(0xff, 0xff, 0xff, 0xff, 0xff)
check_malformed(string.char(10) .. huge_u124,
               "unexpected end of buffer", "huge array count truncated")
check_malformed(string.char(9) .. huge_u124,
               "unexpected end of buffer", "huge hash count truncated")
check_malformed(string.char(10, 0xff, 1, 0, 0, 8),
               "unexpected end of buffer", "large array count truncated")
check_malformed(string.char(9, 2, 2), "unexpected end of buffer",
               "hash count exceeds remaining bytes")

-- Invalid options tables.
expect_error(function() return buffer.new({ dict = { 1 } }) end,
             "bad options table", "bad dict option type")
expect_error(function() return buffer.new({ metatable = { 1 } }) end,
             "bad options table", "bad metatable option type")

-- 8. FFI cdata limits.
local okffi, ffi = pcall(require, "ffi")
if okffi then
  local i64 = ffi.new("int64_t", -1234567890123)
  local i64_enc = buffer.encode(i64)
  eq(#i64_enc, 9, "int64 encoding size")
  eq(i64_enc:byte(1), 0x10, "int64 tag")
  local i64_dec = buffer.decode(i64_enc)
  eq(type(i64_dec), "cdata")
  eq(tostring(i64_dec), tostring(i64), "int64 roundtrip")

  local u64 = ffi.cast("uint64_t", -1)
  local u64_enc = buffer.encode(u64)
  eq(#u64_enc, 9, "uint64 encoding size")
  eq(u64_enc:byte(1), 0x11, "uint64 tag")
  local u64_dec = buffer.decode(u64_enc)
  eq(type(u64_dec), "cdata")
  eq(tostring(u64_dec), "18446744073709551615ULL",
     "uint64 max roundtrip")

  local cplx = ffi.new("complex", 1.5, -2.5)
  local cplx_enc = buffer.encode(cplx)
  eq(#cplx_enc, 17, "complex encoding size")
  eq(cplx_enc:byte(1), 0x12, "complex tag")
  local cplx_dec = buffer.decode(cplx_enc)
  eq(type(cplx_dec), "cdata")
  eq(tostring(cplx_dec), tostring(cplx), "complex roundtrip")

  -- Other cdata types remain unsupported (NYI).
  enc_error(ffi.new("int32_t", 5), "cannot serialize 'cdata'",
            "int32 cdata rejected")
  enc_error(ffi.new("int32_t[2]", { 1, 2 }), "cannot serialize 'cdata'",
            "cdata array rejected")
  enc_error(ffi.new("int32_t[1]"), "cannot serialize 'cdata'",
            "cdata pointer rejected")
end

print("serializer_buffer ok (" .. checks .. " checks)")
