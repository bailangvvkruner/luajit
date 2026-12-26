--[[
  LuaJIT v3 experimental serializer prototype: versioned envelope.

  Pure Lua 5.1 module (file v3/serializer/envelope.lua, module
  v3.serializer.envelope). It wraps a deterministic JSON payload produced by
  v3.serializer.json in a self-describing, length-delimited, checksummed
  binary frame. It does not change src/lj_serialize.c or string.buffer's
  binary wire format.

  Format version 1 (big-endian integers, 1-based byte offsets):
    1..4      magic "LJ3S" (0x4c 0x4a 0x33 0x53)
    5         format version byte = 1
    6         flags byte = 0 (reserved; any other value is rejected)
    7         schema length S (1..64)
    8..7+S    schema bytes: ASCII [A-Za-z0-9_.-]
    8+S..11+S payload length P as u32 big-endian
    12+S..    P payload bytes
    ..+4      ADLER-32 checksum (u32 big-endian) over bytes 1..(11+S+P)

  Total frame size is 15 + S + P bytes. The checksum covers the magic,
  version, flags, schema, length header and payload. It is an integrity
  checksum, not a cryptographic MAC.

  Public API:
    envelope.encode(value [, opts])       -> frame string (raises on error)
    envelope.decode(frame [, opts])       -> value (raises on error)
    envelope.try_encode(value [, opts])   -> frame | nil, err
    envelope.try_decode(frame [, opts])   -> value | nil, err
    envelope.frame(payload [, opts])      -> raw frame string
    envelope.unframe(frame [, opts])      -> payload, meta
    envelope._VERSION / FORMAT_VERSION / MAGIC / MAX_SCHEMA_LEN /
    MAX_OVERHEAD / DEFAULT_MAX_PAYLOAD / MAX_PAYLOAD_CAP / DEFAULT_SCHEMA

  Envelope options (the remaining options are passed to json.encode/decode):
    schema       ASCII token 1..64 chars; encode/frame default "value".
                 decode/unframe validate the header token and, if opts.schema
                 is supplied, require an exact match.
    max_payload  integer 1..2147483647, default 1048576 (1 MiB). Bounds the
                 payload bytes on encode/frame and the declared/actual payload
                 on decode/unframe before checksum processing.

  See v3/serializer/README.md and v3/docs/SERIALIZER_ENVELOPE.md for details.
]]

local json = require("v3.serializer.json")

local envelope = {}

envelope._NAME = "v3.serializer.envelope"
envelope._VERSION = "v3-envelope 0.1"
envelope.FORMAT_VERSION = 1
envelope.MAGIC = "LJ3S"
envelope.MAX_SCHEMA_LEN = 64
envelope.MAX_PAYLOAD_CAP = 2147483647
envelope.DEFAULT_MAX_PAYLOAD = 1024 * 1024
envelope.MAX_OVERHEAD = 4 + 1 + 1 + 1 + envelope.MAX_SCHEMA_LEN + 4 + 4
envelope.DEFAULT_SCHEMA = "value"

local type, next, error, pcall = type, next, error, pcall
local math_floor = math.floor
local math_huge = math.huge
local string_byte, string_char = string.byte, string.char
local string_sub, string_format = string.sub, string.format

local MAGIC = envelope.MAGIC
local FORMAT_VERSION = envelope.FORMAT_VERSION
local MAX_SCHEMA_LEN = envelope.MAX_SCHEMA_LEN
local MAX_PAYLOAD_CAP = envelope.MAX_PAYLOAD_CAP
local DEFAULT_MAX_PAYLOAD = envelope.DEFAULT_MAX_PAYLOAD
local MAX_OVERHEAD = envelope.MAX_OVERHEAD

local ADLER_MOD = 65521

local ENVELOPE_OPTIONS = {
  schema = true,
  max_payload = true,
}

-- -- Options and errors ----------------------------------------------------

local function opt_error(phase, message)
  error("envelope " .. phase .. " option error: " .. message, 0)
end

local function encode_error(category, detail)
  error("envelope encode error [" .. category .. "]: " .. detail, 0)
end

local function decode_error(category, detail)
  error("envelope decode error [" .. category .. "]: " .. detail, 0)
end

local function split_options(opts, phase)
  if opts == nil then return {}, {} end
  if type(opts) ~= "table" then
    opt_error(phase, "options must be a table")
  end
  local env_opts, json_opts = {}, {}
  for key, value in next, opts do
    if type(key) ~= "string" then
      opt_error(phase, "option keys must be strings")
    end
    if ENVELOPE_OPTIONS[key] then
      env_opts[key] = value
    else
      json_opts[key] = value
    end
  end
  return env_opts, json_opts
end

local function copy_envelope_options(opts, phase)
  if opts == nil then return {} end
  if type(opts) ~= "table" then
    opt_error(phase, "options must be a table")
  end
  local out = {}
  for key, value in next, opts do
    if type(key) ~= "string" then
      opt_error(phase, "option keys must be strings")
    end
    if not ENVELOPE_OPTIONS[key] then
      opt_error(phase, "unknown option '" .. key .. "'")
    end
    out[key] = value
  end
  return out
end

local function check_max_payload(value, phase)
  if value == nil then return DEFAULT_MAX_PAYLOAD end
  if type(value) ~= "number" or value ~= value or
     value == math_huge or value == -math_huge or
     math_floor(value) ~= value then
    opt_error(phase, "option 'max_payload' must be an integer")
  end
  if value < 1 or value > MAX_PAYLOAD_CAP then
    opt_error(phase, "option 'max_payload' out of range 1.." ..
              MAX_PAYLOAD_CAP)
  end
  return value
end

local function schema_valid(s)
  local n = #s
  if n < 1 then return false, "empty schema token" end
  if n > MAX_SCHEMA_LEN then
    return false, "schema token longer than " .. MAX_SCHEMA_LEN .. " bytes"
  end
  for i = 1, n do
    local b = string_byte(s, i)
    local ok = (b >= 48 and b <= 57) or   -- 0-9
               (b >= 65 and b <= 90) or   -- A-Z
               (b >= 97 and b <= 122) or  -- a-z
               b == 46 or b == 45 or b == 95  -- . - _
    if not ok then
      return false, string_format("invalid schema byte 0x%02x at offset %d",
                                  b, i)
    end
  end
  return true
end

local function check_schema(value, phase, default_schema, optional)
  if value == nil then
    if optional then return nil end
    value = default_schema
  end
  if type(value) ~= "string" then
    opt_error(phase, "option 'schema' must be a string")
  end
  local ok, why = schema_valid(value)
  if not ok then
    opt_error(phase, "option 'schema' invalid (" .. why .. ")")
  end
  return value
end

local function normalize_envelope_options(env_opts, phase, optional_schema)
  local max_payload = check_max_payload(env_opts.max_payload, phase)
  local schema = check_schema(env_opts.schema, phase,
                              envelope.DEFAULT_SCHEMA, optional_schema)
  return { schema = schema, max_payload = max_payload }
end

-- -- Primitive encoding/checksum -------------------------------------------

local function put_u32_be(n)
  local b1 = math_floor(n / 16777216) % 256
  local b2 = math_floor(n / 65536) % 256
  local b3 = math_floor(n / 256) % 256
  local b4 = n % 256
  return string_char(b1, b2, b3, b4)
end

local function get_u32_be(s, pos)
  local b1, b2, b3, b4 = string_byte(s, pos, pos + 3)
  return (((b1 * 256 + b2) * 256 + b3) * 256 + b4)
end

local function adler32_range(s, first_pos, last_pos, a, b)
  for i = first_pos, last_pos do
    a = a + string_byte(s, i)
    if a >= ADLER_MOD then a = a - ADLER_MOD end
    b = b + a
    if b >= ADLER_MOD then b = b - ADLER_MOD end
  end
  return a, b
end

local function adler32(s)
  local a, b = adler32_range(s, 1, #s, 1, 0)
  return b * 65536 + a
end

-- -- Framing API -----------------------------------------------------------

-- Frame arbitrary payload bytes. `opts.schema` defaults to "value".
function envelope.frame(payload, opts)
  local o = normalize_envelope_options(copy_envelope_options(opts, "encode"),
                                       "encode", false)
  if type(payload) ~= "string" then
    encode_error("type", "payload must be a string, got " .. type(payload))
  end
  local plen = #payload
  if plen > o.max_payload then
    encode_error("size", "payload length " .. plen ..
                 " exceeds max_payload " .. o.max_payload)
  end
  local schema = o.schema
  local header = MAGIC ..
                 string_char(FORMAT_VERSION, 0, #schema) ..
                 schema .. put_u32_be(plen)
  local body = header .. payload
  return body .. put_u32_be(adler32(body))
end

-- Validate and unpack a single frame. Rejects bad magic/version/flags/schema,
-- oversized/truncated/trailing data and checksum corruption. Returns the raw
-- payload bytes and a metadata table.
function envelope.unframe(data, opts)
  local o = normalize_envelope_options(
    copy_envelope_options(opts, "decode"), "decode", true)
  if type(data) ~= "string" then
    decode_error("type", "input must be a string, got " .. type(data))
  end
  local len = #data
  if len < 4 then
    decode_error("truncated", "input length " .. len .. " is shorter than magic")
  end
  if string_byte(data, 1) ~= 76 or string_byte(data, 2) ~= 74 or
     string_byte(data, 3) ~= 51 or string_byte(data, 4) ~= 83 then
    decode_error("magic", "invalid magic (expected 'LJ3S')")
  end
  if len < 5 then
    decode_error("truncated", "input truncated before format version")
  end
  local version = string_byte(data, 5)
  if version ~= FORMAT_VERSION then
    decode_error("version", "unsupported format version " .. version ..
                 " (supported " .. FORMAT_VERSION .. ")")
  end
  if len < 6 then
    decode_error("truncated", "input truncated before flags")
  end
  local flags = string_byte(data, 6)
  if flags ~= 0 then
    decode_error("flags", string_format("unsupported flags 0x%02x", flags))
  end
  if len < 7 then
    decode_error("truncated", "input truncated before schema length")
  end
  local schema_len = string_byte(data, 7)
  if schema_len < 1 or schema_len > MAX_SCHEMA_LEN then
    decode_error("schema", "invalid schema length " .. schema_len)
  end
  if len < 7 + schema_len then
    decode_error("truncated", "input truncated in schema token")
  end
  local schema = string_sub(data, 8, 7 + schema_len)
  local schema_ok, schema_why = schema_valid(schema)
  if not schema_ok then
    decode_error("schema", "invalid schema token (" .. schema_why .. ")")
  end
  if o.schema ~= nil and schema ~= o.schema then
    decode_error("schema", "schema mismatch: expected '" .. o.schema ..
                 "', got '" .. schema .. "'")
  end
  if len < 11 + schema_len then
    decode_error("truncated", "input truncated before payload length")
  end
  local payload_len = get_u32_be(data, 8 + schema_len)
  if payload_len > o.max_payload then
    decode_error("size", "declared payload length " .. payload_len ..
                 " exceeds max_payload " .. o.max_payload)
  end
  local max_total = o.max_payload + MAX_OVERHEAD
  if len > max_total then
    decode_error("size", "input length " .. len .. " exceeds maximum " ..
                 max_total)
  end
  local payload_start = 12 + schema_len
  local expected_len = 15 + schema_len + payload_len
  if len < expected_len then
    decode_error("truncated", "input length " .. len ..
                 " is shorter than declared envelope length " .. expected_len)
  elseif len > expected_len then
    decode_error("trailing", (len - expected_len) ..
                 " trailing byte(s) after envelope")
  end
  local checksum_pos = payload_start + payload_len
  local stored = get_u32_be(data, checksum_pos)
  local a, b = adler32_range(data, 1, checksum_pos - 1, 1, 0)
  local computed = b * 65536 + a
  if stored ~= computed then
    decode_error("checksum", string_format(
      "checksum mismatch: stored 0x%08x, computed 0x%08x", stored, computed))
  end
  local payload = string_sub(data, payload_start, payload_start + payload_len - 1)
  local meta = {
    version = version,
    flags = flags,
    schema = schema,
    payload_len = payload_len,
    checksum = stored,
    total_size = len,
  }
  return payload, meta
end

-- -- JSON value API -------------------------------------------------------

function envelope.encode(value, opts)
  local env_opts, json_opts = split_options(opts, "encode")
  local o = normalize_envelope_options(env_opts, "encode", false)
  if json_opts.max_size == nil then
    json_opts.max_size = o.max_payload
  end
  local ok, payload = pcall(json.encode, value, json_opts)
  if not ok then
    error("envelope encode error [payload]: " .. tostring(payload), 0)
  end
  if #payload > o.max_payload then
    encode_error("size", "payload length " .. #payload ..
                 " exceeds max_payload " .. o.max_payload)
  end
  return envelope.frame(payload, {
    schema = o.schema,
    max_payload = o.max_payload,
  })
end

function envelope.decode(data, opts)
  local env_opts, json_opts = split_options(opts, "decode")
  local o = normalize_envelope_options(env_opts, "decode", true)
  local payload = envelope.unframe(data, {
    schema = o.schema,
    max_payload = o.max_payload,
  })
  if json_opts.max_size == nil then
    json_opts.max_size = o.max_payload
  end
  local ok, value = pcall(json.decode, payload, json_opts)
  if not ok then
    error("envelope decode error [payload]: " .. tostring(value), 0)
  end
  return value
end

function envelope.try_encode(value, opts)
  local ok, result = pcall(envelope.encode, value, opts)
  if ok then return result end
  return nil, result
end

function envelope.try_decode(data, opts)
  local ok, result = pcall(envelope.decode, data, opts)
  if ok then return result end
  return nil, result
end

return envelope
