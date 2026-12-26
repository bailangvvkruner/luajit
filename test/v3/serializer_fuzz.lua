-- Deterministic mutation/fuzz matrix for the v3 serializer layers:
--   * v3.serializer.envelope (versioned frame: magic/version/schema/length/checksum)
--   * v3.serializer.json (strict deterministic JSON payload)
--   * string.buffer / src/lj_serialize.c (official binary serializer)
--   * CTFE JSON/protected-value serialization consistency within its subset
--
-- Run with: luajit test/v3/serializer_fuzz.lua
--           luajit -joff test/v3/serializer_fuzz.lua
-- Default and -joff must print the exact same final line (checks + digest).

local script = arg and arg[0] or "test/v3/serializer_fuzz.lua"
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
local root = dir .. "/../.."
local old_path = package.path
package.path = root .. "/?.lua;" .. old_path

local json = assert(require("v3.serializer.json"))
local envelope = assert(require("v3.serializer.envelope"))
local buffer = assert(require("string.buffer"))
local ctfe = assert(dofile(root .. "/v3/ctfe/ctfe.lua"))

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------
local checks = 0
local digest_a, digest_b = 1, 0

local function mix_byte(b)
  digest_a = digest_a + b
  if digest_a >= 65521 then digest_a = digest_a - 65521 end
  digest_b = digest_b + digest_a
  if digest_b >= 65521 then digest_b = digest_b - 65521 end
end

local function mix_string(s)
  for i = 1, #s do mix_byte(string.byte(s, i)) end
end

local function check(cond, msg)
  checks = checks + 1
  if not cond then
    error(msg or "check failed", 2)
  end
end

local function eq(a, b, msg)
  checks = checks + 1
  if a ~= b then
    error((msg or "mismatch") .. ": got " .. tostring(a) ..
          ", expected " .. tostring(b), 2)
  end
end

local function expect_error(fn, needle, msg)
  local ok, err = pcall(fn)
  checks = checks + 1
  if ok then
    error((msg or "expected error") .. ": call unexpectedly succeeded", 2)
  end
  local s = tostring(err)
  if needle and not s:find(needle, 1, true) then
    error((msg or "wrong error") .. ": [" .. s .. "] does not contain [" ..
          tostring(needle) .. "]", 2)
  end
  return s
end

local function expect_nil_err(fn, needle, msg)
  local result, err = fn()
  checks = checks + 1
  if result ~= nil then
    error((msg or "expected nil,error") .. ": result was not nil", 2)
  end
  if type(err) ~= "string" then
    error((msg or "expected error string") .. ": got " .. type(err), 2)
  end
  if needle and not err:find(needle, 1, true) then
    error((msg or "wrong error") .. ": [" .. err .. "] does not contain [" ..
          tostring(needle) .. "]", 2)
  end
  return err
end

local function deep_equal(a, b, path)
  path = path or "$"
  if type(a) ~= type(b) then
    return false, path .. " type"
  end
  if a == json.null or b == json.null then
    if a == b then return true end
    return false, path .. " null"
  end
  if type(a) ~= "table" then
    if type(a) == "number" then
      if a ~= b then return false, path end
      if a == 0 and 1 / a ~= 1 / b then return false, path .. " -0" end
      return true
    end
    if a ~= b then return false, path end
    return true
  end
  local seen = {}
  for k, va in next, a do
    if rawget(b, k) == nil and va ~= nil then
      return false, path .. " missing key " .. tostring(k)
    end
    seen[k] = true
    local ok, where = deep_equal(va, rawget(b, k),
                                 path .. "." .. tostring(k))
    if not ok then return false, where end
  end
  for k in next, b do
    if not seen[k] then return false, path .. " extra key " .. tostring(k) end
  end
  return true
end

local function check_deep_equal(a, b, msg)
  local ok, where = deep_equal(a, b)
  checks = checks + 1
  if not ok then
    error((msg or "deep mismatch") .. " at " .. tostring(where), 2)
  end
end

-- Deterministic 32-bit LCG (all intermediate products stay below 2^53).
local rng_state = 123456789
local function rng_reset(seed)
  rng_state = seed % 4294967296
  if rng_state == 0 then rng_state = 1 end
end

local function rng_next()
  rng_state = (rng_state * 1664525 + 1013904223) % 4294967296
  return rng_state
end

local function rng_int(n)
  return (rng_next() % n) + 1
end

local function rng_byte()
  return rng_next() % 256
end

local function flip_bit_byte(b, bit)
  local mask = 2 ^ bit
  local digit = math.floor(b / mask) % 2
  if digit == 1 then return b - mask end
  return b + mask
end

local function replace_byte(s, pos, b)
  return s:sub(1, pos - 1) .. string.char(b) .. s:sub(pos + 1)
end

local function random_bytes(len)
  local t = {}
  for i = 1, len do t[i] = string.char(rng_byte()) end
  return table.concat(t)
end

local function mutate_stream(s)
  local kind = rng_int(5)
  if kind == 1 then
    local n = rng_int(#s) - 1
    return s:sub(1, n)
  elseif kind == 2 then
    local pos = rng_int(#s)
    return replace_byte(s, pos, flip_bit_byte(string.byte(s, pos),
                                              rng_int(8) - 1))
  elseif kind == 3 then
    local pos = rng_int(#s)
    local old = string.byte(s, pos)
    local nb = rng_byte()
    if nb == old then nb = (nb + 1) % 256 end
    return replace_byte(s, pos, nb)
  elseif kind == 4 then
    local pos = rng_int(#s + 1)
    return s:sub(1, pos - 1) .. string.char(rng_byte()) .. s:sub(pos)
  else
    local pos = rng_int(#s)
    return s:sub(1, pos - 1) .. s:sub(pos + 1)
  end
end

---------------------------------------------------------------------------
-- 1. Versioned envelope: format, API and deterministic round-trips
---------------------------------------------------------------------------
do
  eq(envelope.FORMAT_VERSION, 1, "format version constant")
  eq(envelope.MAGIC, "LJ3S", "magic constant")
  eq(envelope.MAX_SCHEMA_LEN, 64, "schema length cap")
  eq(envelope._VERSION, "v3-envelope 0.1", "module version")

  local value = { b = 2, a = { 1, true, "x" } }
  local enc = envelope.encode(value)
  eq(enc:sub(1, 4), "LJ3S", "header magic")
  eq(enc:byte(5), 1, "header version byte")
  eq(enc:byte(6), 0, "header flags byte")
  eq(enc:byte(7), 5, "default schema length")
  eq(enc:sub(8, 12), "value", "default schema token")
  local payload, meta = envelope.unframe(enc)
  eq(payload, json.encode(value), "payload is deterministic JSON")
  eq(meta.version, 1)
  eq(meta.flags, 0)
  eq(meta.schema, "value")
  eq(meta.payload_len, #payload)
  eq(meta.total_size, #enc)
  eq(#enc, 15 + #meta.schema + #payload, "exact frame size")
  eq(envelope.encode(value), enc, "repeat encode is byte-identical")
  check_deep_equal(envelope.decode(enc), value, "envelope round-trip")
  mix_string(enc)

  local custom = envelope.encode({ x = "y" }, { schema = "ir-v1" })
  local cpayload, cmeta = envelope.unframe(custom)
  eq(cmeta.schema, "ir-v1")
  eq(cpayload, json.encode({ x = "y" }))
  check_deep_equal(envelope.decode(custom, { schema = "ir-v1" }),
                   { x = "y" })
  check_deep_equal(envelope.decode(custom), { x = "y" })
  expect_error(function()
    return envelope.decode(custom, { schema = "value" })
  end, "[schema]", "schema mismatch rejected")

  local raw = envelope.frame("raw\0bytes", { schema = "raw" })
  local raw_payload, raw_meta = envelope.unframe(raw)
  eq(raw_payload, "raw\0bytes")
  eq(raw_meta.schema, "raw")
  eq(raw_meta.payload_len, 9)
  local empty_frame = envelope.frame("", { schema = "empty" })
  local empty_payload, empty_meta = envelope.unframe(empty_frame)
  eq(empty_payload, "")
  eq(empty_meta.payload_len, 0)
  expect_error(function() return envelope.decode(empty_frame) end,
               "[payload]", "empty payload rejected by JSON decoder")
  mix_string(raw)

  -- try_* wrappers return nil,error instead of raising.
  local okframe, ferr = envelope.try_encode({ 1, 2, 3 })
  check(okframe ~= nil and ferr == nil, "try_encode success")
  local okval, verr = envelope.try_decode(okframe, { schema = "value" })
  eq(okval[3], 3)
  eq(verr, nil)
  expect_nil_err(function()
    return envelope.try_encode(function() end)
  end, "[unsupported]", "try_encode unsupported")
  expect_nil_err(function()
    return envelope.try_decode("bad")
  end, "[truncated]", "try_decode truncated")

  -- Option validation.
  expect_error(function() return envelope.frame("x", { bogus = 1 }) end,
               "option error", "frame unknown option")
  expect_error(function() return envelope.encode({}, { schema = 1 }) end,
               "option error", "encode schema type")
  expect_error(function() return envelope.encode({}, { max_payload = 0 }) end,
               "option error", "encode max_payload low")
  expect_error(function() return envelope.decode(enc, { max_payload = 1.5 }) end,
               "option error", "decode max_payload integer")
  expect_error(function() return envelope.unframe(enc, { schema = false }) end,
               "option error", "unframe schema type")
  expect_error(function()
    return envelope.frame("x", { schema = string.rep("a", 65) })
  end, "option error", "schema too long")
  expect_error(function()
    return envelope.frame("x", { schema = "bad!" })
  end, "option error", "schema invalid byte")
  expect_error(function()
    return envelope.frame("0123456789", { max_payload = 8 })
  end, "[size]", "frame payload oversized")
  expect_nil_err(function()
    return envelope.try_encode({ a = "0123456789" }, { max_payload = 8 })
  end, "[size]", "encode payload oversized")
end

---------------------------------------------------------------------------
-- 2. Envelope corruption matrix: every malformed frame must reject cleanly
---------------------------------------------------------------------------
do
  local sample = envelope.encode({ a = { 1, true, "x" }, b = 2 })
  local L = #sample

  -- All proper prefixes are truncated, including empty input.
  for n = 0, L - 1 do
    local err = expect_error(function()
      return envelope.decode(sample:sub(1, n))
    end, "[truncated]", "envelope truncation at " .. n)
    mix_byte(1)
    check(type(err) == "string" and #err > 0)
  end

  -- Every single-bit flip must be detected before returning a value.
  for pos = 1, L do
    local b = string.byte(sample, pos)
    for bit = 0, 7 do
      local mut = replace_byte(sample, pos, flip_bit_byte(b, bit))
      local ok, err = pcall(envelope.decode, mut)
      checks = checks + 1
      if ok then
        error("envelope bit flip accepted at byte " .. pos ..
              " bit " .. bit, 2)
      end
      if type(err) ~= "string" or
         err:find("envelope decode error", 1, true) ~= 1 then
        error("envelope bit flip gave unexpected error: " .. tostring(err), 2)
      end
      mix_byte(2)
    end
  end

  -- Appended/prepended/concatenated data.
  expect_error(function() return envelope.decode(sample .. "x") end,
               "[trailing]", "trailing byte rejected")
  expect_error(function() return envelope.decode(sample .. "\0") end,
               "[trailing]", "trailing NUL rejected")
  expect_error(function() return envelope.decode(sample .. sample) end,
               "[trailing]", "concatenated frame rejected")
  expect_error(function() return envelope.decode("x" .. sample) end,
               "[magic]", "prepended byte rejected")

  -- Header field corruptions.
  expect_error(function()
    return envelope.decode(replace_byte(sample, 5, 2))
  end, "[version]", "unknown version rejected")
  expect_error(function()
    return envelope.decode(replace_byte(sample, 5, 0))
  end, "[version]", "zero version rejected")
  expect_error(function()
    return envelope.decode(replace_byte(sample, 6, 1))
  end, "[flags]", "unknown flags rejected")
  expect_error(function()
    return envelope.decode(replace_byte(sample, 8, string.byte("!")))
  end, "[schema]", "invalid schema byte rejected")
  expect_error(function()
    return envelope.decode(replace_byte(sample, 7, 0))
  end, "[schema]", "zero schema length rejected")
  expect_error(function()
    return envelope.decode(replace_byte(sample, 7, 65))
  end, "[schema]", "oversized schema length rejected")

  -- Payload-length field at bytes 13..16 for schema "value".
  expect_error(function()
    return envelope.decode(sample:sub(1, 12) ..
                           string.char(0xff, 0xff, 0xff, 0xff) ..
                           sample:sub(17))
  end, "[size]", "declared payload length bomb rejected")
  expect_error(function()
    return envelope.decode(sample, { max_payload = 10 })
  end, "[size]", "declared payload over max_payload rejected")
  expect_error(function()
    return envelope.decode(sample .. string.rep("x", 100),
                           { max_payload = 64 })
  end, "[size]", "oversized total input rejected")

  -- Payload/checksum corruption (same length).
  local payload_pos = 17
  expect_error(function()
    return envelope.decode(replace_byte(sample, payload_pos,
                                        flip_bit_byte(string.byte(sample,
                                                                   payload_pos),
                                                      0)))
  end, "[checksum]", "payload corruption rejected")
  expect_error(function()
    return envelope.decode(replace_byte(sample, L,
                                        flip_bit_byte(string.byte(sample, L),
                                                      0)))
  end, "[checksum]", "checksum corruption rejected")

  -- Well-framed but invalid payloads are rejected by the JSON layer.
  expect_error(function()
    return envelope.decode(envelope.frame('"\255"'))
  end, "[payload]", "framed invalid UTF-8 rejected")
  expect_error(function()
    return envelope.decode(envelope.frame('{"a":1,"a":2}'))
  end, "[duplicate-key]", "framed duplicate JSON key rejected")
  expect_error(function()
    return envelope.decode(envelope.frame('true false'))
  end, "[trailing]", "framed trailing JSON rejected")
  expect_error(function()
    return envelope.decode(envelope.frame(
      string.rep("[", 130) .. string.rep("]", 130)))
  end, "[depth]", "framed deep JSON rejected")

  -- Deterministic random garbage and mutations of valid frames.
  rng_reset(0xC0FFEE)
  for i = 1, 250 do
    local len = rng_int(80) - 1
    local s = random_bytes(len)
    local ok, err = pcall(envelope.decode, s)
    checks = checks + 1
    if ok then
      error("random envelope garbage accepted at case " .. i, 2)
    end
    if type(err) ~= "string" or
       err:find("envelope decode error", 1, true) ~= 1 then
      error("random envelope garbage error mismatch: " .. tostring(err), 2)
    end
    mix_byte(3)
  end

  local frames = {
    sample,
    envelope.frame("raw payload", { schema = "raw" }),
    envelope.encode({ a = { true, false, "é" }, b = 3 }),
  }
  for i = 1, 400 do
    local base = frames[rng_int(#frames)]
    local mut = mutate_stream(base)
    if mut ~= base then
      local ok, err = pcall(envelope.decode, mut)
      checks = checks + 1
      if ok then
        error("mutated envelope frame accepted at case " .. i, 2)
      end
      if type(err) ~= "string" or
         err:find("envelope decode error", 1, true) ~= 1 then
        error("mutated envelope error mismatch: " .. tostring(err), 2)
      end
      mix_byte(4)
    end
  end
end

---------------------------------------------------------------------------
-- 3. JSON strict grammar / cycle / depth / UTF-8 / mutation fuzz
---------------------------------------------------------------------------
do
  local json_corpus = {
    json.encode(true),
    json.encode(false),
    json.encode(json.null),
    json.encode("abc"),
    json.encode({ 1, 2, 3 }),
    json.encode({ b = 2, a = 1 }),
    json.encode({ a = { x = true, y = "é" }, z = json.null }),
  }

  -- Every proper prefix of these non-number documents is invalid JSON.
  for idx = 1, #json_corpus do
    local s = json_corpus[idx]
    for n = 0, #s - 1 do
      expect_error(function()
        return json.decode(s:sub(1, n))
      end, nil, "json truncation #" .. idx .. " at " .. n)
      mix_byte(5)
    end
  end

  -- Raw control byte injection anywhere is invalid JSON.
  for idx = 1, #json_corpus do
    local s = json_corpus[idx]
    for pos = 1, #s do
      expect_error(function()
        return json.decode(replace_byte(s, pos, 1))
      end, nil, "json control injection #" .. idx .. " byte " .. pos)
      mix_byte(6)
    end
  end

  -- Bit flips may form another valid JSON document, but must never crash;
  -- failures must be clean json decode errors.
  for idx = 1, #json_corpus do
    local s = json_corpus[idx]
    for pos = 1, #s do
      local b = string.byte(s, pos)
      for bit = 0, 7 do
        local mut = replace_byte(s, pos, flip_bit_byte(b, bit))
        local ok, res = pcall(json.decode, mut)
        checks = checks + 1
        if not ok then
          if type(res) ~= "string" or
             res:find("json decode error", 1, true) ~= 1 then
            error("json bit flip error mismatch: " .. tostring(res), 2)
          end
          mix_byte(7)
        else
          mix_byte(8)
        end
      end
    end
  end

  -- Targeted strictness checks.
  expect_error(function() json.decode('{"a":1,"a":2}') end,
               "[duplicate-key]", "duplicate key default reject")
  expect_error(function() json.decode('{"a":1,"b":2,"a":3}') end,
               "[duplicate-key]", "duplicate non-adjacent key reject")
  eq(json.decode('{"a":1,"a":2}', { duplicate_keys = "last" }).a, 2)
  eq(json.decode('{"a":1,"a":2}', { duplicate_keys = "first" }).a, 1)
  expect_error(function() json.decode('true x') end,
               "[trailing]", "trailing JSON token")
  expect_error(function() json.decode('"\\uD800"') end,
               "[unicode]", "unpaired surrogate")
  expect_error(function() json.decode('"a' .. string.char(1) .. '"') end,
               "[string]", "raw control in string")
  expect_error(function() json.decode('"' .. string.char(255) .. '"') end,
               "[utf8]", "invalid UTF-8 in JSON string")
  expect_error(function() json.encode("a" .. string.char(255) .. "b") end,
               "[utf8]", "invalid UTF-8 on encode")

  local cyc = {}
  cyc.self = cyc
  expect_error(function() return json.encode(cyc) end,
               "[cycle]", "cycle rejected")
  local shared = { x = 1 }
  expect_error(function() return json.encode({ shared, shared }) end,
               "[shared]", "shared table rejected by default")
  local shared_copy = json.encode({ shared, shared },
                                  { allow_shared = true })
  check_deep_equal(json.decode(shared_copy), { { x = 1 }, { x = 1 } })

  local deep = {}
  local cur = deep
  for _ = 2, 130 do
    local nxt = {}
    cur[1] = nxt
    cur = nxt
  end
  expect_error(function() return json.encode(deep) end,
               "[depth]", "encode depth rejected")
  expect_error(function()
    return json.decode(string.rep("[", 130) .. string.rep("]", 130))
  end, "[depth]", "decode depth rejected")

  expect_error(function()
    return json.decode("{}", { max_size = 1 })
  end, "[size]", "decode max_size")
  expect_error(function()
    return json.encode({ a = "0123456789" }, { max_size = 4 })
  end, "[size]", "encode max_size")

  -- Deterministic random byte fuzz against the JSON decoder.
  rng_reset(0x5EED1234)
  for i = 1, 300 do
    local len = rng_int(64) - 1
    local s = random_bytes(len)
    local ok, res = pcall(json.decode, s)
    checks = checks + 1
    if not ok then
      if type(res) ~= "string" or
         res:find("json decode error", 1, true) ~= 1 then
        error("json random error mismatch: " .. tostring(res), 2)
      end
      mix_byte(9)
    else
      mix_byte(10)
    end
  end

  -- Deterministic mutations of valid JSON documents: clean reject or value.
  for i = 1, 400 do
    local base = json_corpus[rng_int(#json_corpus)]
    local mut = mutate_stream(base)
    local ok, res = pcall(json.decode, mut)
    checks = checks + 1
    if not ok then
      if type(res) ~= "string" or
         res:find("json decode error", 1, true) ~= 1 then
        error("json mutated error mismatch: " .. tostring(res), 2)
      end
      mix_byte(11)
    else
      mix_byte(12)
    end
  end
end

---------------------------------------------------------------------------
-- 4. Official binary serializer (string.buffer / src/lj_serialize.c) fuzz
---------------------------------------------------------------------------
local function run_binary_fuzz()
  local buf_corpus = {
    nil, false, true, 0, 1, 42, -7, 1.5, -2.5,
    "", "abc", "a\0b\255c",
    { 1, 2, 3 }, { "x", true, { 4, 5 } },
  }

  for i = 1, #buf_corpus do
    local v = buf_corpus[i]
    local enc = buffer.encode(v)
    eq(buffer.encode(v), enc, "buffer repeat encode #" .. i)
    mix_string(enc)
    local ok, dec = pcall(buffer.decode, enc)
    check(ok, "buffer roundtrip decode #" .. i)
    check_deep_equal(dec, v, "buffer roundtrip value #" .. i)

    -- All proper prefixes of a single complete value fail with EOB.
    for n = 0, #enc - 1 do
      expect_error(function()
        return buffer.decode(enc:sub(1, n))
      end, "unexpected end of buffer",
      "buffer truncation #" .. i .. " at " .. n)
      mix_byte(13)
    end

    -- Standalone decode rejects appended/concatenated data.
    expect_error(function() return buffer.decode(enc .. "\0") end,
                 "left-over data in buffer", "buffer trailing byte #" .. i)
    expect_error(function() return buffer.decode(enc .. enc) end,
                 "left-over data in buffer", "buffer concatenated #" .. i)
  end

  -- Hash table round-trip (not mixed into the cross-mode digest because
  -- the C encoder uses internal hash node order).
  local hash_val = { a = 1, b = "x", c = { 1, 2 } }
  local hash_enc = buffer.encode(hash_val)
  eq(buffer.encode(hash_val), hash_enc, "buffer repeat hash encode")
  local hash_back = buffer.decode(hash_enc)
  check_deep_equal(hash_back, hash_val, "buffer hash roundtrip")

  -- Every single-bit flip must either decode or fail cleanly.
  local bit_corpus = {
    buffer.encode(42),
    buffer.encode("abc"),
    buffer.encode({ 1, 2, 3 }),
    buffer.encode({ a = 1 }),
    buffer.encode(1.5),
  }
  for idx = 1, #bit_corpus do
    local s = bit_corpus[idx]
    for pos = 1, #s do
      local b = string.byte(s, pos)
      for bit = 0, 7 do
        local mut = replace_byte(s, pos, flip_bit_byte(b, bit))
        local ok, res = pcall(buffer.decode, mut)
        checks = checks + 1
        if not ok then
          if type(res) ~= "string" or #res == 0 then
            error("buffer bit flip error is not a string: " ..
                  tostring(res), 2)
          end
          mix_byte(14)
        else
          mix_byte(15)
        end
      end
    end
  end

  -- Deterministic random byte strings against C decode and buffer method.
  rng_reset(0xB0FFEE42)
  for i = 1, 350 do
    local len = rng_int(48) - 1
    local s = random_bytes(len)
    local ok, res = pcall(buffer.decode, s)
    checks = checks + 1
    if not ok then
      if type(res) ~= "string" or #res == 0 then
        error("buffer random error is not a string: " .. tostring(res), 2)
      end
      mix_byte(16)
    else
      mix_byte(17)
    end
    local ok2, res2 = pcall(function()
      local b = buffer.new()
      b:set(s)
      return b:decode()
    end)
    checks = checks + 1
    if not ok2 then
      if type(res2) ~= "string" or #res2 == 0 then
        error("buffer method random error is not a string: " ..
              tostring(res2), 2)
      end
      mix_byte(18)
    else
      mix_byte(19)
    end
  end

  -- Deterministic mutations of valid C streams stay crash-free.
  local encoded_corpus = {}
  for i = 1, #buf_corpus do encoded_corpus[i] = buffer.encode(buf_corpus[i]) end
  for i = 1, 450 do
    local base = encoded_corpus[rng_int(#encoded_corpus)]
    local mut = mutate_stream(base)
    local ok, res = pcall(buffer.decode, mut)
    checks = checks + 1
    if not ok then
      if type(res) ~= "string" or #res == 0 then
        error("buffer mutated error is not a string: " .. tostring(res), 2)
      end
      mix_byte(20)
    else
      mix_byte(21)
    end
  end

  -- Targeted malformed binary tags/counts/dictionaries/duplicate keys.
  for tag = 0x13, 0x1f do
    expect_error(function() return buffer.decode(string.char(tag)) end,
                 string.format("cannot deserialize tag 0x%02x", tag),
                 string.format("invalid tag 0x%02x", tag))
  end
  expect_error(function() return buffer.decode(string.char(9, 0)) end,
               "cannot deserialize tag 0x09", "hash tag with zero count")
  expect_error(function() return buffer.decode(string.char(10, 0)) end,
               "cannot deserialize tag 0x0a", "array tag with zero count")
  expect_error(function() return buffer.decode(string.char(12, 0)) end,
               "cannot deserialize tag 0x0c", "hole array zero count")
  expect_error(function() return buffer.decode(string.char(12, 1)) end,
               "cannot deserialize tag 0x0c", "hole array count 1")
  expect_error(function() return buffer.decode(string.char(13, 1, 1)) end,
               "cannot deserialize tag 0x0d", "hole hash array count 1")
  expect_error(function() return buffer.decode(string.char(13, 2, 0)) end,
               "cannot deserialize tag 0x0d", "hole hash array zero hash")
  expect_error(function() return buffer.decode(string.char(11, 0, 1)) end,
               "cannot deserialize tag 0x0b", "mixed array zero array")

  local huge_u124 = string.char(0xff, 0xff, 0xff, 0xff, 0xff)
  expect_error(function()
    return buffer.decode(string.char(10) .. huge_u124)
  end, "unexpected end of buffer", "huge array count bomb")
  expect_error(function()
    return buffer.decode(string.char(9) .. huge_u124)
  end, "unexpected end of buffer", "huge hash count bomb")
  expect_error(function()
    return buffer.decode(string.char(10, 0xff, 1, 0, 0, 8))
  end, "unexpected end of buffer", "large array count bomb")

  local dup_key = string.char(9, 2, 0x21, 97, 2, 0x21, 97, 1)
  expect_error(function() return buffer.decode(dup_key) end,
               "duplicate table key", "duplicate binary key")
  expect_error(function() return buffer.decode(string.char(9, 1, 0, 0)) end,
               "table index is nil", "nil binary key")
  -- NaN key: tag 9, nhash=1, key tag NUM, canonical NaN, value nil tag.
  local nan_key = string.char(9, 1, 7,
                              0, 0, 0, 0, 0, 0, 0xf8, 0x7f, 0)
  expect_error(function() return buffer.decode(nan_key) end,
               "table index is NaN", "NaN binary key")

  -- Crafted depth 101 is rejected by the existing depth guard.
  local deep_bad = string.rep(string.char(12, 2), 100) .. string.char(8)
  expect_error(function() return buffer.decode(deep_bad) end,
               "too deep to serialize", "crafted binary depth 101")

  -- Dictionary index 0xffffffff must not wrap to slot 0 while incrementing.
  local dict_bomb = string.char(0x0f, 0xff, 0xff, 0xff, 0xff, 0xff)
  expect_error(function()
    local b = buffer.new({ dict = { "alpha" } })
    b:set(dict_bomb)
    return b:decode()
  end, "dictionary index", "dictionary index overflow")
  local mt = {}
  local mt_bomb = string.char(0x0e, 0xff, 0xff, 0xff, 0xff, 0xff, 8)
  expect_error(function()
    local b = buffer.new({ metatable = { mt } })
    b:set(mt_bomb)
    return b:decode()
  end, "dictionary index", "metatable index overflow")

  -- Encoder-side clean rejection paths remain intact.
  expect_error(function() return buffer.encode(function() end) end,
               "cannot serialize", "buffer encode function")
  local cyc = {}
  cyc.self = cyc
  expect_error(function() return buffer.encode(cyc) end,
               "too deep to serialize", "buffer encode cycle")
  local deep = {}
  local cur = deep
  for _ = 2, 102 do
    local nxt = {}
    cur[1] = nxt
    cur = nxt
  end
  expect_error(function() return buffer.encode(deep) end,
               "too deep to serialize", "buffer encode depth 101")

  -- Streaming method still consumes one value at a time; standalone rejects
  -- leftovers (the frame unit is one value per decode call).
  local stream_bytes = buffer.encode(1) .. buffer.encode("two")
  local b = buffer.new()
  b:set(stream_bytes)
  eq(b:decode(), 1)
  eq(b:decode(), "two")
  eq(#b, 0)
  expect_error(function() return buffer.decode(stream_bytes) end,
               "left-over data in buffer", "stream bytes as standalone")
end

-- Run the C mutation loops without JIT tracing for this function. Mixing
-- failing buffer.decode calls in a hot pcall loop hits a pre-existing JIT
-- fast-function recorder issue unrelated to the C decoder itself; the same
-- paths are exercised in default and -joff builds without a crash.
if jit and jit.off then jit.off(run_binary_fuzz, true) end
run_binary_fuzz()

---------------------------------------------------------------------------
-- 5. CTFE JSON / protected-value serialization consistency (supported subset)
---------------------------------------------------------------------------
do
  local ctfe_values = {
    true, false,
    0, 1, -1, 42, 10, 20, 30, 1.5, 2147483647,
    "", "a\n\"\\", "hello", "é中😀",
    { 10, 20, 30 },
    {},
    { b = 2, a = 1 },
    { a = { 1, 2 }, b = "x" },
    { x = { z = 1, y = { 1, 2, 3 } }, a = "é" },
  }

  for i = 1, #ctfe_values do
    local v = ctfe_values[i]
    local text = ctfe.to_json(v)
    local ok, jv = pcall(json.decode, text)
    check(ok, "CTFE JSON decodes with v3 JSON #" .. i .. ": " ..
          tostring(jv))
    check_deep_equal(jv, v, "CTFE JSON semantic consistency #" .. i)

    local wrapped = envelope.frame(text, { schema = "ctfe-json" })
    local okw, ev = pcall(envelope.decode, wrapped,
                          { schema = "ctfe-json" })
    check(okw, "CTFE JSON decodes through envelope #" .. i .. ": " ..
          tostring(ev))
    check_deep_equal(ev, v, "CTFE JSON envelope consistency #" .. i)

    local lit = ctfe.serialize(v)
    local f, ferr = loadstring("return " .. lit)
    check(f ~= nil, "CTFE literal loads #" .. i .. ": " .. tostring(ferr))
    local okr, loaded = pcall(f)
    check(okr, "CTFE literal executes #" .. i)
    check_deep_equal(loaded, v, "CTFE literal roundtrip #" .. i)

    mix_string(text)
    mix_string(envelope.encode(v))
  end

  -- Exact byte equality where both deterministic encoders share a subset
  -- (strings escaped identically, sorted string keys, integer numbers).
  local exact_values = {
    true, false, 0, 1, -1, 42, 10, 20, 30, 1.5,
    "hello", "a\n\"\\", "é中😀",
    { 10, 20, 30 },
    { b = 2, a = 1 },
    { a = { 1, 2 }, b = "x" },
  }
  for i = 1, #exact_values do
    local v = exact_values[i]
    local joint = ctfe.to_json(v)
    local direct = json.encode(v)
    eq(joint, direct, "CTFE/v3 JSON exact bytes #" .. i)
    mix_string(joint)
  end

  -- Unsupported CTFE JSON cases still fail cleanly within their contract.
  expect_error(function() return ctfe.to_json(0 / 0) end, "JSON",
               "CTFE JSON nonfinite rejected")
  local cyc = {}
  cyc.self = cyc
  expect_error(function() return ctfe.to_json(cyc) end, "cyclic",
               "CTFE JSON cycle rejected")
end

local digest = string.format("%08x", digest_b * 65536 + digest_a)
print("serializer_fuzz ok (" .. checks .. " checks, digest=" .. digest .. ")")
