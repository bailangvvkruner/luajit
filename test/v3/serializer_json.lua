-- Deterministic JSON serializer prototype tests (v3/serializer/json.lua).
-- Run with: luajit test/v3/serializer_json.lua
--           luajit -joff test/v3/serializer_json.lua
-- Default and -joff must print the same final line.

local script = arg and arg[0] or "test/v3/serializer_json.lua"
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
local old_path = package.path
package.path = dir .. "/../.." .. "/?.lua;" .. old_path
local json = assert(require("v3.serializer.json"))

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

local function decode_error(str, needle, opts, msg)
  return expect_error(function() return json.decode(str, opts) end,
                      needle, msg)
end

-- 1. Basic values, deterministic numbers, module docs/API.
eq(json._VERSION, "v3-json 0.1", "version")
eq(json.is_null(json.null), true)
eq(json.is_null({}), false)
eq(json.encode(true), "true")
eq(json.encode(false), "false")
eq(json.encode(json.null), "null")
eq(json.encode(0), "0")
eq(json.encode(-0.0), "0")
eq(json.encode(42), "42")
eq(json.encode(-42), "-42")
eq(json.encode(1.5), "1.5")

local numbers = {
  0, 1, -1, 42, -42, 2147483647, 2147483648, -2147483648,
  9007199254740991, 2^53, 0.1, 1/3, 1e-300, 1e300,
  1.7976931348623157e308, 5e-324, -1.7976931348623157e308,
}
for i = 1, #numbers do
  local x = numbers[i]
  local encoded = json.encode(x)
  local decoded = json.decode(encoded)
  eq(decoded, x, "number roundtrip #" .. i)
  eq(tonumber(encoded), x, "encoded number text #" .. i)
end

-- 2. Deterministic key sorting (bytewise) and stable output.
eq(json.encode({ b = 2, a = 1, c = { z = 1, y = 2 } }),
   [[{"a":1,"b":2,"c":{"y":2,"z":1}}]], "sorted nested object")
eq(json.encode({ ["z"] = 1, ["é"] = 2, ["中"] = 3, ["a"] = 4 }),
   [[{"a":4,"z":1,"é":2,"中":3}]], "sorted unicode keys")
eq(json.encode({ [1] = 1, a = 2 }, { number_keys = "string" }),
   [[{"1":1,"a":2}]], "sorted mixed key types")
for _ = 1, 3 do
  eq(json.encode({ b = 2, a = 1, c = { z = 1, y = 2 } }),
     [[{"a":1,"b":2,"c":{"y":2,"z":1}}]], "repeat deterministic")
end

-- 3. String escaping: complete escaping and roundtrip.
local raw = "a\"\\\b\f\n\r\t" .. string.char(0, 1, 31, 127)
local encoded_raw = json.encode(raw)
eq(json.decode(encoded_raw), raw, "control string roundtrip")
eq(encoded_raw:find("\\b", 1, true) ~= nil, true, "backspace escape")
eq(encoded_raw:find("\\f", 1, true) ~= nil, true, "formfeed escape")
eq(encoded_raw:find("\\n", 1, true) ~= nil, true, "newline escape")
eq(encoded_raw:find("\\r", 1, true) ~= nil, true, "return escape")
eq(encoded_raw:find("\\t", 1, true) ~= nil, true, "tab escape")
eq(encoded_raw:find("\\u0000", 1, true) ~= nil, true, "NUL escape")
eq(encoded_raw:find("\\u001f", 1, true) ~= nil, true, "0x1f escape")
eq(encoded_raw:find("\\\"", 1, true) ~= nil, true, "quote escape")
eq(encoded_raw:find("\\\\", 1, true) ~= nil, true, "backslash escape")
for i = 1, #encoded_raw do
  eq(encoded_raw:byte(i) >= 32, true, "no raw control bytes in output")
end

local all_controls = {}
for i = 0, 31 do all_controls[#all_controls + 1] = string.char(i) end
all_controls = table.concat(all_controls)
eq(json.decode(json.encode(all_controls)), all_controls,
   "all controls roundtrip")
eq(json.decode([["a\/b"]]), "a/b", "escaped slash")
eq(json.decode([["\u0022\u005c\u0000"]]), "\"" .. "\\" .. "\0",
   "unicode escapes for quote/backslash/NUL")
eq(json.decode([["\u0041\u00e9\u4e2d\ud83d\ude00"]]),
   "Aé中😀", "unicode decode + surrogate pair")
eq(json.decode([["\ud7ff"]]), "\237\159\191", "U+D7FF boundary")
eq(json.decode([["\ue000"]]), "\238\128\128", "U+E000 boundary")
eq(json.decode([["\udbff\udfff"]]), "\244\143\191\191", "U+10FFFF pair")
eq(json.decode([[ "\u2028\u2029" ]]), "\226\128\168\226\128\169",
   "line separators allowed as escapes")

-- 4. UTF-8 boundaries and strict validation.
local utf8_valid = {
  "\127",
  "\194\128",          -- U+0080
  "\223\191",          -- U+07FF
  "\224\160\128",      -- U+0800
  "\239\191\191",      -- U+FFFF
  "\240\144\128\128",  -- U+10000
  "\244\143\191\191",  -- U+10FFFF
  "é中😀",
}
for i = 1, #utf8_valid do
  local s = utf8_valid[i]
  eq(json.decode(json.encode(s)), s, "utf8 boundary roundtrip #" .. i)
end
eq(json.encode("é中😀"), '"é中😀"', "default emits raw UTF-8")
local ascii = json.encode("é中😀", { ascii_only = true })
eq(ascii, [["\u00e9\u4e2d\ud83d\ude00"]], "ascii_only escapes")
for i = 1, #ascii do
  eq(ascii:byte(i) <= 0x7f, true, "ascii_only output is ASCII")
end
eq(json.decode(ascii), "é中😀", "ascii_only roundtrip")

local invalid_utf8 = {
  ["overlong2"] = "\192\128",
  ["overlong3"] = "\224\128\128",
  ["overlong4"] = "\240\128\128\128",
  ["surrogate"] = "\237\160\128",
  ["too-large"] = "\244\144\128\128",
  ["lone-cont"] = "\128",
  ["trunc2"] = "\194",
  ["trunc3"] = "\226\130",
  ["trunc4"] = "\240\159\152",
  ["bad-cont"] = "\194\065",
  ["bad-lead"] = "\255",
}
for name, bytes in pairs(invalid_utf8) do
  expect_error(function() json.encode(bytes) end, "[utf8]",
               "encode reject " .. name)
  expect_error(function() json.encode({ [bytes] = 1 }) end, "[utf8]",
               "encode reject key " .. name)
  local err = decode_error('"' .. bytes .. '"', "[utf8]",
                           nil, "decode reject " .. name)
  eq(err:find("byte", 1, true) ~= nil, true, "utf8 decode has position")
end

-- 5. Arrays, objects and explicit options/markers.
eq(json.encode({ 1, 2, 3 }), "[1,2,3]")
eq(json.encode({}), "{}")
eq(json.encode({}, { empty_table = "array" }), "[]")
eq(json.encode(setmetatable({}, json.array_mt)), "[]")
eq(json.encode(setmetatable({ 1, 2 }, json.object_mt),
               { number_keys = "string" }),
   [[{"1":1,"2":2}]], "object marker overrides dense auto")
eq(json.encode({ 1, 2 }, { array_mode = "array" }), "[1,2]")
eq(json.encode({ [2] = "b" },
               { array_mode = "array", nil_mode = "null" }),
   '[null,"b"]', "explicit array hole as null")
expect_error(function()
  return json.encode({ [2] = "b" }, { array_mode = "array" })
end, "[nil]", "explicit array hole rejected")
expect_error(function()
  return json.encode({ a = 1 }, { array_mode = "array" })
end, "[array]", "explicit array rejects string key")
eq(json.encode({ a = 1, b = 2 }, { array_mode = "object" }),
   [[{"a":1,"b":2}]])
eq(json.encode({ 1, 2 }, { array_mode = "object", number_keys = "string" }),
   [[{"1":1,"2":2}]], "explicit object with numeric keys")
expect_error(function() return json.encode({ [1] = 1, a = 2 }) end,
             "[key]", "mixed numeric key rejected by default")
eq(json.encode({ [10] = 1, [2] = 2, [1] = 3 },
               { number_keys = "string" }),
   [[{"1":3,"10":1,"2":2}]], "numeric object keys sorted lexicographically")
expect_error(function()
  return json.encode({ [1] = 1, ["1"] = 2 }, { number_keys = "string" })
end, "[key]", "numeric/string key collision rejected")
expect_error(function() return json.encode({ [true] = 1 }) end,
             "[key]", "boolean key rejected")

-- Raw traversal ignores metamethods; array holes do not call __index.
local proxied = setmetatable({ a = 1 }, {
  __index = function() error("__index must not be called") end,
  __pairs = function() error("__pairs must not be called") end,
})
eq(json.encode(proxied), [[{"a":1}]], "raw traversal ignores metamethods")
local idx_called = false
local holey = setmetatable({ [1] = "a", [3] = "c" }, {
  __index = function()
    idx_called = true
    return "bad"
  end,
})
expect_error(function()
  return json.encode(holey, { array_mode = "array" })
end, "[nil]", "raw array traversal misses hole")
eq(idx_called, false, "__index not invoked for raw array")
eq(json.encode(holey, { array_mode = "array", nil_mode = "null" }),
   '["a",null,"c"]', "raw array hole encoded as null")
eq(idx_called, false, "__index still not invoked for null hole")

-- 6. nil/null options and non-finite options.
expect_error(function() return json.encode(nil) end, "[nil]", "nil default")
eq(json.encode(nil, { nil_mode = "null" }), "null")
eq(json.encode(json.null), "null")
eq(json.encode({ a = json.null }), [[{"a":null}]])
eq(json.is_null(json.decode("null")), true)
local ok_null, nil_null = pcall(json.decode, "null", { null_mode = "nil" })
eq(ok_null, true)
eq(nil_null, nil, "null_mode=nil returns Lua nil")
local ok_false, null_false = pcall(json.decode, "null", { null_value = false })
eq(ok_false, true)
eq(null_false, false, "null_value=false sentinel")
local custom_null = {}
local custom_obj = json.decode([[{"a":null,"b":1}]], { null_value = custom_null })
eq(custom_obj.a, custom_null, "custom null sentinel")
eq(custom_obj.b, 1)
local nil_array = json.decode("[null,1,null]", { null_mode = "nil" })
eq(nil_array[1], nil)
eq(nil_array[2], 1)
eq(nil_array[3], nil)
local ok_immut = pcall(function() json.null.x = 1 end)
eq(ok_immut, false, "json.null immutable via assignment")

expect_error(function() return json.encode(0/0) end, "[number]", "NaN")
expect_error(function() return json.encode(1/0) end, "[number]", "Inf")
expect_error(function() return json.encode(-1/0) end, "[number]", "-Inf")
eq(json.encode(0/0, { nonfinite = "null" }), "null")
eq(json.encode(1/0, { nonfinite = "null" }), "null")
eq(json.encode(-1/0, { nonfinite = "null" }), "null")
eq(json.encode(0/0, { nonfinite = "string" }), [["NaN"]])
eq(json.encode(1/0, { nonfinite = "string" }), [["Infinity"]])
eq(json.encode(-1/0, { nonfinite = "string" }), [["-Infinity"]])

-- 7. Unsupported types and explicit conversions.
local buffer = require("string.buffer")
local fn = function() end
local th = coroutine.create(function() end)
local ud = buffer.new()
expect_error(function() return json.encode(fn) end, "[unsupported]")
expect_error(function() return json.encode(th) end, "[unsupported]")
expect_error(function() return json.encode(ud) end, "[unsupported]")
eq(json.encode(fn, { unsupported = "null" }), "null")
eq(json.encode(th, { unsupported = "null" }), "null")
eq(json.encode(ud, { unsupported = "null" }), "null")
eq(type(json.decode(json.encode(fn, { unsupported = "tostring" }))), "string")
eq(type(json.decode(json.encode(ud, { unsupported = "tostring" }))), "string")
local converter = function(v, t, p)
  if t == "function" then return "fn@" .. p
  elseif t == "thread" then return json.null
  end
  return "u"
end
eq(json.encode({ f = fn, th = th, ud = ud }, { unsupported = converter }),
   [[{"f":"fn@$.f","th":null,"ud":"u"}]], "custom unsupported converter")
expect_error(function()
  return json.encode(fn, { unsupported = function(v) return v end })
end, "[unsupported]", "conversion loop limit")

local okffi, ffi = pcall(require, "ffi")
if okffi then
  local i64 = ffi.new("int64_t", 7)
  local u64 = ffi.new("uint64_t", 42)
  local i32 = ffi.new("int32_t", 5)
  expect_error(function() return json.encode(i64) end, "[unsupported]")
  eq(json.decode(json.encode(i64, { cdata = "string" })), "7LL",
     "cdata string conversion")
  eq(json.encode(i64, { cdata = "number" }), "7", "cdata int64->number")
  eq(json.encode(u64, { cdata = "number" }), "42", "cdata uint64->number")
  eq(json.encode(i64, { cdata = "null" }), "null")
  eq(json.encode(i64, { unsupported = "null" }), "null",
     "unsupported fallback applies to cdata")
  eq(json.encode(i64, { cdata = function(v, t, p)
    return "C:" .. t .. "@" .. p
  end }), [["C:cdata@$"]], "custom cdata converter")
  -- Non-integer/aggregate cdata cannot use numeric conversion.
  expect_error(function()
    return json.encode(ffi.new("int32_t[2]", { 1, 2 }),
                       { cdata = "number" })
  end, "[unsupported]", "cdata array->number rejected")
  local ok_n32, n32 = pcall(function()
    return json.encode(i32, { cdata = "number" })
  end)
  if ok_n32 then
    eq(n32, "5", "scalar int32 cdata->number")
  end
end

-- 8. Cycle and shared reference detection.
local cyclic = {}
cyclic.self = cyclic
local cyc_err = expect_error(function() return json.encode(cyclic) end,
                             "[cycle]", "object cycle")
eq(cyc_err:find("$.self", 1, true) ~= nil, true, "cycle path")
local cyclic_arr = {}
cyclic_arr[1] = cyclic_arr
local arr_err = expect_error(function() return json.encode(cyclic_arr) end,
                             "[cycle]", "array cycle")
eq(arr_err:find("$[1]", 1, true) ~= nil, true, "array cycle path")

local shared = { v = 1 }
local shared_err = expect_error(function()
  return json.encode({ a = shared, b = shared })
end, "[shared]", "shared table default")
eq(shared_err:find("$.b", 1, true) ~= nil, true, "shared error path")
local allowed = json.encode({ a = shared, b = shared },
                            { allow_shared = true })
eq(allowed, [[{"a":{"v":1},"b":{"v":1}}]], "allow_shared duplicates")
local allowed_dec = json.decode(allowed)
eq(allowed_dec.a ~= allowed_dec.b, true, "decoded shared copies distinct")
eq(allowed_dec.a.v, 1)
eq(allowed_dec.b.v, 1)
expect_error(function()
  return json.encode(cyclic, { allow_shared = true })
end, "[cycle]", "cycle still rejected with allow_shared")
local shared_array = {}
shared_array[1] = shared
shared_array[2] = shared
expect_error(function() return json.encode(shared_array) end,
             "[shared]", "shared in array")
eq(json.encode(shared_array, { allow_shared = true }),
   '[{"v":1},{"v":1}]', "shared array allowed copies")

-- 9. Depth and output/input size limits.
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
eq(type(json.encode(nested_tables(128))), "string", "default depth 128 ok")
expect_error(function() return json.encode(nested_tables(129)) end,
             "[depth]", "default depth 129 rejected")
eq(json.encode(nested_tables(3), { max_depth = 3 }), "[[{}]]",
   "custom max_depth exact")
expect_error(function() return json.encode(nested_tables(4), { max_depth = 3 }) end,
             "[depth]", "custom max_depth exceeded")
local dec_depth = json.decode("[[[1]]]", { max_depth = 3 })
eq(dec_depth[1][1][1], 1, "decode max_depth exact")
decode_error("[[[[1]]]]", "[depth]", { max_depth = 3 },
             "decode max_depth exceeded")
eq(json.encode("12345678", { max_size = 10 }), '"12345678"',
   "encode max_size exact")
expect_error(function() return json.encode("123456789", { max_size = 10 }) end,
             "[size]", "encode max_size exceeded")
expect_error(function()
  return json.encode({ a = 1, b = 2 }, { max_size = 5 })
end, "[size]", "encode object max_size exceeded")
eq(json.encode("é", { max_size = 5 }), '"é"', "utf8 output size ok")
expect_error(function()
  return json.encode("é", { ascii_only = true, max_size = 5 })
end, "[size]", "ascii_only expansion hits max_size")
expect_error(function()
  return json.encode({ [1000000] = 1 },
                     { array_mode = "array", max_size = 100 })
end, "[size]", "huge sparse array length rejected early")
eq(json.decode('"1234"', { max_size = 6 }), "1234", "decode max_size exact")
decode_error('"12345"', "[size]", { max_size = 6 },
             "decode max_size exceeded")
decode_error(string.rep(" ", 20) .. "1", "[size]", { max_size = 10 },
             "decode oversized whitespace rejected")

-- 10. Option validation.
expect_error(function() return json.encode(1, "bad") end,
             "options must be a table")
expect_error(function() return json.decode("1", "bad") end,
             "options must be a table")
expect_error(function() return json.encode(1, { bogus = true }) end,
             "unknown option 'bogus'")
expect_error(function() return json.decode("1", { bogus = true }) end,
             "unknown option 'bogus'")
expect_error(function() return json.encode(1, { [1] = true }) end,
             "option keys must be strings")
expect_error(function() return json.encode(1, { max_depth = 0 }) end,
             "option 'max_depth'")
expect_error(function() return json.encode(1, { max_depth = 1001 }) end,
             "option 'max_depth'")
expect_error(function() return json.encode(1, { max_size = 1.5 }) end,
             "option 'max_size'")
expect_error(function() return json.decode("1", { max_depth = "8" }) end,
             "option 'max_depth'")
expect_error(function() return json.encode(1, { array_mode = "x" }) end,
             "option 'array_mode'")
expect_error(function() return json.encode(1, { empty_table = "x" }) end,
             "option 'empty_table'")
expect_error(function() return json.encode(1, { number_keys = "x" }) end,
             "option 'number_keys'")
expect_error(function() return json.encode(1, { nil_mode = "omit" }) end,
             "option 'nil_mode'")
expect_error(function() return json.encode(1, { nonfinite = "raw" }) end,
             "option 'nonfinite'")
expect_error(function() return json.encode(1, { ascii_only = 1 }) end,
             "option 'ascii_only'")
expect_error(function() return json.encode(1, { allow_shared = "yes" }) end,
             "option 'allow_shared'")
expect_error(function() return json.encode(1, { unsupported = "string" }) end,
             "option 'unsupported'")
expect_error(function() return json.encode(1, { cdata = "bogus" }) end,
             "option 'cdata'")
expect_error(function() return json.decode("1", { null_mode = "x" }) end,
             "option 'null_mode'")
expect_error(function()
  return json.decode("1", { duplicate_keys = "x" })
end, "option 'duplicate_keys'")
expect_error(function() return json.decode(1) end, "[type]",
             "decode non-string input rejected")
expect_error(function() return json.encode(1, { max_size = 0 }) end,
             "option 'max_size'")

-- 11. Decode grammar, errors, positions and categories.
local ws_arr = json.decode(" \t\r\n [ 1 , 2 ] \n")
eq(ws_arr[1], 1, "JSON whitespace item 1")
eq(ws_arr[2], 2, "JSON whitespace item 2")
eq(json.decode("-12.34E+1"), -123.4, "number exponent plus")
eq(json.decode("1e-2"), 0.01, "number negative exponent")
eq(json.decode("-0"), 0, "negative zero number")
eq(json.decode("0"), 0)

decode_error("", "[eof]")
decode_error(" \n\t", "[eof]")
decode_error("tru", "[syntax]")
decode_error("nul", "[syntax]")
decode_error("falsex", "[syntax]")
decode_error("True", "[syntax]")
decode_error("nullx", "[syntax]")
decode_error("01", "[number]")
decode_error("-01", "[number]")
decode_error("+1", "[syntax]")
decode_error(".5", "[syntax]")
decode_error("1.", "[number]")
decode_error("1e", "[number]")
decode_error("1e+", "[number]")
decode_error("1e-", "[number]")
decode_error("-", "[number]")
decode_error("0x10", "[number]")
decode_error("1a", "[number]")
decode_error("1e400", "[number]", nil, "number overflow rejected")
decode_error("-1e400", "[number]", nil, "negative overflow rejected")
decode_error("[1,]", "[array]")
decode_error("[1 2]", "[array]")
decode_error("[", "[array]")
decode_error("[1,", "[array]")
decode_error("{", "[object]")
decode_error("{,}", "[object]")
decode_error([[{"a":1,}]], "[object]")
decode_error([[{"a" 1}]], "[object]")
decode_error("{1:2}", "[object]")
decode_error([[{"a":1 "b":2}]], "[object]")
decode_error('"abc', "[string]")
decode_error('"a\nb"', "[string]")
decode_error('"a\1b"', "[string]")
decode_error([["\x"]], "[escape]")
decode_error([["\'"]], "[escape]")
decode_error([["\u12"]], "[unicode]")
decode_error([["\u12G4"]], "[unicode]")
decode_error([["\ud800"]], "[unicode]")
decode_error([["\ud800\u0041"]], "[unicode]")
decode_error([["\udc00"]], "[unicode]")
decode_error([["\ud800\u"]], "[unicode]")
decode_error("1 2", "[trailing]", nil, "trailing data")
decode_error([[{"a":1}
x]], "[trailing]", nil, "trailing line")
decode_error(string.char(0xef, 0xbb, 0xbf) .. "1", "[syntax]",
             nil, "BOM rejected")

decode_error("\01", "[syntax]", nil, "raw control at top level")

local pos_err = decode_error("{\n  \"a\": ]\n}", "[syntax]", nil,
                             "positioned syntax error")
eq(pos_err:find("at byte 10", 1, true) ~= nil, true, "byte position")
eq(pos_err:find("line 2, column 8", 1, true) ~= nil, true,
   "line/column position")

-- 12. Duplicate object keys and nested structures.
decode_error([[{"a":1,"a":2}]], "[duplicate-key]", nil,
             "duplicate key default")
eq(json.decode([[{"a":1,"a":2}]], { duplicate_keys = "last" }).a,
   2, "duplicate key last")
eq(json.decode([[{"a":1,"a":2}]], { duplicate_keys = "first" }).a,
   1, "duplicate key first")
local nested = json.decode([[{"x":{"a":1},"y":{"a":2},"z":[true,false,null]}]],
                           { null_value = "NULL" })
eq(nested.x.a, 1)
eq(nested.y.a, 2)
eq(nested.z[1], true)
eq(nested.z[2], false)
eq(nested.z[3], "NULL")

local encoded_again = json.encode(nested)
eq(encoded_again, [[{"x":{"a":1},"y":{"a":2},"z":[true,false,"NULL"]}]])

-- 13. Repeated encode/decode deterministic stress (no hidden state).
for i = 1, 200 do
  local value = { i = i, s = "row-" .. i, arr = { i, i + 1 }, ok = (i % 2 == 0) }
  local text = json.encode(value)
  local back = json.decode(text)
  eq(back.i, i, "stress i")
  eq(back.s, "row-" .. i, "stress s")
  eq(back.arr[1], i, "stress arr1")
  eq(back.arr[2], i + 1, "stress arr2")
  eq(back.ok, i % 2 == 0, "stress ok")
  eq(json.encode(back), text, "stress stable re-encode")
end

package.path = old_path
print("serializer_json ok (" .. checks .. " checks)")
