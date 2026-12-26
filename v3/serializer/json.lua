--[[
  LuaJIT v3 experimental serializer prototype: deterministic JSON codec.

  This is a pure-Lua module. It does not change or replace the official
  binary serializer in src/lj_serialize.c / string.buffer.

  Module name: v3.serializer.json (file v3/serializer/json.lua)

  Public API:
    json.encode(value [, opts]) -> JSON string
    json.decode(str   [, opts]) -> Lua value (or opts.null_value for null)
    json.null                   -> immutable sentinel decoded from JSON null
    json.array_mt / json.object_mt -> metatable markers for explicit tables
    json.is_null(value)         -> true iff value is json.null
    json._VERSION               -> module version string

  Main encode options:
    max_depth=128, max_size=1048576,
    array_mode="auto"|"array"|"object", empty_table="object"|"array",
    number_keys="error"|"string", nil_mode="error"|"null",
    nonfinite="error"|"null"|"string", ascii_only=false,
    allow_shared=false, unsupported="error"|"null"|"tostring"|fn,
    cdata="error"|"null"|"string"|"number"|fn

  Main decode options:
    max_depth=128, max_size=1048576,
    null_mode="sentinel"|"nil", null_value=<any non-nil Lua value>,
    duplicate_keys="error"|"last"|"first"

  See v3/serializer/README.md for the complete contract and limitations.
]]

local json = {}

json._NAME = "v3.serializer.json"
json._VERSION = "v3-json 0.1"

local type, next, tostring, tonumber = type, next, tostring, tonumber
local error, pcall, select = error, pcall, select
local setmetatable, getmetatable, rawget = setmetatable, getmetatable, rawget
local math_floor, math_huge = math.floor, math.huge
local table_sort, table_concat = table.sort, table.concat
local string_byte, string_char = string.byte, string.char
local string_sub, string_format = string.sub, string.format
local string_gsub = string.gsub

-- JSON null sentinel. It is a table with identity equality and is immutable
-- through normal assignment. Use json.null in Lua data or opts.nil_mode="null"
-- to encode a bare Lua nil.
local NULL = setmetatable({}, {
  __tostring = function() return "json.null" end,
  __newindex = function() error("json.null is immutable", 2) end,
  __metatable = "json.null",
})

local ARRAY_MT = {}
local OBJECT_MT = {}

json.null = NULL
json.array_mt = ARRAY_MT
json.object_mt = OBJECT_MT

function json.is_null(value)
  return value == NULL
end

local DEFAULT_MAX_DEPTH = 128
local MAX_DEPTH_CAP = 1000
local DEFAULT_MAX_SIZE = 1024 * 1024
local MAX_SIZE_CAP = 2147483647
local MAX_CONVERSIONS = 8

local ENCODE_OPTS = {
  max_depth = true, max_size = true,
  array_mode = true, empty_table = true, number_keys = true,
  nil_mode = true, nonfinite = true, ascii_only = true,
  allow_shared = true, unsupported = true, cdata = true,
}

local DECODE_OPTS = {
  max_depth = true, max_size = true,
  null_mode = true, null_value = true, duplicate_keys = true,
}

local ARRAY_MODES = { auto = true, array = true, object = true }
local EMPTY_MODES = { object = true, array = true }
local NUMBER_KEY_MODES = { error = true, string = true }
local NIL_MODES = { error = true, ["null"] = true }
local NONFINITE_MODES = { error = true, ["null"] = true, string = true }
local NULL_MODES = { sentinel = true, ["nil"] = true }
local DUP_MODES = { error = true, last = true, first = true }

-- -- Options ---------------------------------------------------------------

local function opt_error(phase, message)
  error("json " .. phase .. " option error: " .. message, 0)
end

local function copy_options(opts, allowed, phase)
  if opts == nil then return {} end
  if type(opts) ~= "table" then
    opt_error(phase, "options must be a table")
  end
  local out = {}
  for key, value in next, opts do
    if type(key) ~= "string" then
      opt_error(phase, "option keys must be strings")
    end
    if not allowed[key] then
      opt_error(phase, "unknown option '" .. key .. "'")
    end
    out[key] = value
  end
  return out
end

local function check_bool(value, name, default, phase)
  if value == nil then return default end
  if type(value) ~= "boolean" then
    opt_error(phase, "option '" .. name .. "' must be boolean")
  end
  return value
end

local function check_enum(value, name, default, allowed, description, phase)
  if value == nil then return default end
  if type(value) ~= "string" or not allowed[value] then
    opt_error(phase, "option '" .. name .. "' must be " .. description)
  end
  return value
end

local function check_limit(value, name, default, minimum, maximum, phase)
  if value == nil then return default end
  if type(value) ~= "number" or value ~= value or
     value == math_huge or value == -math_huge or
     math_floor(value) ~= value then
    opt_error(phase, "option '" .. name .. "' must be an integer")
  end
  if value < minimum or value > maximum then
    opt_error(phase, "option '" .. name .. "' out of range " ..
              minimum .. ".." .. maximum)
  end
  return value
end

local function normalize_encode_options(opts)
  local copy = copy_options(opts, ENCODE_OPTS, "encode")
  local out = {}
  out.max_depth = check_limit(copy.max_depth, "max_depth",
                              DEFAULT_MAX_DEPTH, 1, MAX_DEPTH_CAP, "encode")
  out.max_size = check_limit(copy.max_size, "max_size",
                             DEFAULT_MAX_SIZE, 1, MAX_SIZE_CAP, "encode")
  out.array_mode = check_enum(copy.array_mode, "array_mode", "auto",
                              ARRAY_MODES, "'auto', 'array' or 'object'",
                              "encode")
  out.empty_table = check_enum(copy.empty_table, "empty_table", "object",
                               EMPTY_MODES, "'object' or 'array'", "encode")
  out.number_keys = check_enum(copy.number_keys, "number_keys", "error",
                               NUMBER_KEY_MODES, "'error' or 'string'",
                               "encode")
  out.nil_mode = check_enum(copy.nil_mode, "nil_mode", "error", NIL_MODES,
                            "'error' or 'null'", "encode")
  out.nonfinite = check_enum(copy.nonfinite, "nonfinite", "error",
                             NONFINITE_MODES,
                             "'error', 'null' or 'string'", "encode")
  out.ascii_only = check_bool(copy.ascii_only, "ascii_only", false, "encode")
  out.allow_shared = check_bool(copy.allow_shared, "allow_shared", false,
                                "encode")

  local unsupported = copy.unsupported
  if unsupported == nil then
    unsupported = "error"
  elseif type(unsupported) == "string" then
    if unsupported ~= "error" and unsupported ~= "null" and
       unsupported ~= "tostring" then
      opt_error("encode", "option 'unsupported' must be 'error', 'null', " ..
                "'tostring' or a function")
    end
  elseif type(unsupported) ~= "function" then
    opt_error("encode", "option 'unsupported' must be 'error', 'null', " ..
              "'tostring' or a function")
  end
  out.unsupported = unsupported

  local cdata = copy.cdata
  if cdata ~= nil then
    if type(cdata) == "string" then
      if cdata ~= "error" and cdata ~= "null" and cdata ~= "string" and
         cdata ~= "number" then
        opt_error("encode", "option 'cdata' must be 'error', 'null', " ..
                  "'string', 'number' or a function")
      end
    elseif type(cdata) ~= "function" then
      opt_error("encode", "option 'cdata' must be 'error', 'null', " ..
                "'string', 'number' or a function")
    end
  end
  out.cdata = cdata
  return out
end

local function normalize_decode_options(opts)
  local copy = copy_options(opts, DECODE_OPTS, "decode")
  local out = {}
  out.max_depth = check_limit(copy.max_depth, "max_depth",
                              DEFAULT_MAX_DEPTH, 1, MAX_DEPTH_CAP, "decode")
  out.max_size = check_limit(copy.max_size, "max_size",
                             DEFAULT_MAX_SIZE, 1, MAX_SIZE_CAP, "decode")
  out.null_mode = check_enum(copy.null_mode, "null_mode", "sentinel",
                             NULL_MODES, "'sentinel' or 'nil'", "decode")
  out.duplicate_keys = check_enum(copy.duplicate_keys, "duplicate_keys",
                                  "error", DUP_MODES,
                                  "'error', 'last' or 'first'", "decode")
  if copy.null_value ~= nil then
    out.null_value = copy.null_value
  elseif out.null_mode == "nil" then
    out.null_value = nil
  else
    out.null_value = NULL
  end
  return out
end

-- -- Shared helpers --------------------------------------------------------

local function is_digit_byte(b)
  return b ~= nil and b >= 48 and b <= 57
end

local function valid_number_text(s)
  local n = #s
  if n == 0 then return false end
  local i = 1
  local b = string_byte(s, i)
  if b == 45 then  -- '-'
    i = i + 1
    if i > n then return false end
    b = string_byte(s, i)
  end
  if b == 48 then  -- '0'
    i = i + 1
    if i <= n and is_digit_byte(string_byte(s, i)) then return false end
  elseif b ~= nil and b >= 49 and b <= 57 then
    i = i + 1
    while i <= n and is_digit_byte(string_byte(s, i)) do i = i + 1 end
  else
    return false
  end
  if i <= n and string_byte(s, i) == 46 then  -- '.'
    i = i + 1
    local start = i
    while i <= n and is_digit_byte(string_byte(s, i)) do i = i + 1 end
    if i == start then return false end
  end
  if i <= n then
    local e = string_byte(s, i)
    if e == 101 or e == 69 then  -- 'e' / 'E'
      i = i + 1
      local sign = string_byte(s, i)
      if sign == 43 or sign == 45 then i = i + 1 end
      local start = i
      while i <= n and is_digit_byte(string_byte(s, i)) do i = i + 1 end
      if i == start then return false end
    end
  end
  return i > n
end

local function number_to_json_text(x)
  if x == 0 then return "0" end  -- also canonicalizes -0
  local s = tostring(x)
  if valid_number_text(s) and tonumber(s) == x then return s end
  s = string_format("%.17g", x)
  if valid_number_text(s) and tonumber(s) == x then return s end
  local s2 = string_gsub(s, ",", ".")
  if s2 ~= s and valid_number_text(s2) and tonumber(s2) == x then
    return s2
  end
  return nil
end

-- Decode one UTF-8 scalar value at byte index i.
-- Returns cp, n on success, or nil, 0, error_byte, category, detail on failure.
local function utf8_decode(s, i)
  local len = #s
  local b1 = string_byte(s, i)
  if b1 < 0x80 then return b1, 1 end
  if b1 >= 0xc2 and b1 <= 0xdf then
    local b2 = string_byte(s, i + 1)
    if not b2 then
      return nil, 0, i, "utf8", "truncated 2-byte UTF-8 sequence"
    end
    if b2 < 0x80 or b2 > 0xbf then
      return nil, 0, i + 1, "utf8",
        string_format("invalid UTF-8 continuation byte 0x%02x", b2)
    end
    return ((b1 - 0xc0) * 0x40) + (b2 - 0x80), 2
  elseif b1 >= 0xe0 and b1 <= 0xef then
    local b2 = string_byte(s, i + 1)
    if not b2 then
      return nil, 0, i, "utf8", "truncated 3-byte UTF-8 sequence"
    end
    if b1 == 0xe0 then
      if b2 >= 0x80 and b2 <= 0x9f then
        return nil, 0, i, "utf8", "overlong 3-byte UTF-8 sequence"
      elseif b2 < 0xa0 or b2 > 0xbf then
        return nil, 0, i + 1, "utf8",
          string_format("invalid UTF-8 continuation byte 0x%02x", b2)
      end
    elseif b1 == 0xed then
      if b2 >= 0xa0 and b2 <= 0xbf then
        return nil, 0, i, "utf8", "UTF-8 encoded surrogate code point"
      elseif b2 < 0x80 or b2 > 0x9f then
        return nil, 0, i + 1, "utf8",
          string_format("invalid UTF-8 continuation byte 0x%02x", b2)
      end
    elseif b2 < 0x80 or b2 > 0xbf then
      return nil, 0, i + 1, "utf8",
        string_format("invalid UTF-8 continuation byte 0x%02x", b2)
    end
    local b3 = string_byte(s, i + 2)
    if not b3 then
      return nil, 0, i, "utf8", "truncated 3-byte UTF-8 sequence"
    end
    if b3 < 0x80 or b3 > 0xbf then
      return nil, 0, i + 2, "utf8",
        string_format("invalid UTF-8 continuation byte 0x%02x", b3)
    end
    return ((b1 - 0xe0) * 0x1000) + ((b2 - 0x80) * 0x40) +
           (b3 - 0x80), 3
  elseif b1 >= 0xf0 and b1 <= 0xf4 then
    local b2 = string_byte(s, i + 1)
    if not b2 then
      return nil, 0, i, "utf8", "truncated 4-byte UTF-8 sequence"
    end
    local lo, hi = 0x80, 0xbf
    if b1 == 0xf0 then
      lo = 0x90
    elseif b1 == 0xf4 then
      hi = 0x8f
    end
    if b2 < lo or b2 > hi then
      if b1 == 0xf0 and b2 >= 0x80 and b2 <= 0x8f then
        return nil, 0, i, "utf8", "overlong 4-byte UTF-8 sequence"
      elseif b1 == 0xf4 and b2 >= 0x90 and b2 <= 0xbf then
        return nil, 0, i, "utf8", "UTF-8 code point out of range"
      end
      return nil, 0, i + 1, "utf8",
        string_format("invalid UTF-8 continuation byte 0x%02x", b2)
    end
    local b3 = string_byte(s, i + 2)
    if not b3 then
      return nil, 0, i, "utf8", "truncated 4-byte UTF-8 sequence"
    end
    if b3 < 0x80 or b3 > 0xbf then
      return nil, 0, i + 2, "utf8",
        string_format("invalid UTF-8 continuation byte 0x%02x", b3)
    end
    local b4 = string_byte(s, i + 3)
    if not b4 then
      return nil, 0, i, "utf8", "truncated 4-byte UTF-8 sequence"
    end
    if b4 < 0x80 or b4 > 0xbf then
      return nil, 0, i + 3, "utf8",
        string_format("invalid UTF-8 continuation byte 0x%02x", b4)
    end
    return ((b1 - 0xf0) * 0x40000) + ((b2 - 0x80) * 0x1000) +
           ((b3 - 0x80) * 0x40) + (b4 - 0x80), 4
  elseif b1 >= 0x80 and b1 <= 0xbf then
    return nil, 0, i, "utf8",
      string_format("unexpected UTF-8 continuation byte 0x%02x", b1)
  elseif b1 == 0xc0 or b1 == 0xc1 then
    return nil, 0, i, "utf8",
      string_format("overlong UTF-8 lead byte 0x%02x", b1)
  elseif b1 >= 0xf5 and b1 <= 0xff then
    return nil, 0, i, "utf8",
      string_format("invalid UTF-8 lead byte 0x%02x", b1)
  else
    return nil, 0, i, "utf8",
      string_format("invalid UTF-8 lead byte 0x%02x", b1)
  end
end

local function utf8_char(cp)
  if cp < 0x80 then
    return string_char(cp)
  elseif cp < 0x800 then
    return string_char(0xc0 + math_floor(cp / 0x40),
                       0x80 + (cp % 0x40))
  elseif cp < 0x10000 then
    return string_char(0xe0 + math_floor(cp / 0x1000),
                       0x80 + (math_floor(cp / 0x40) % 0x40),
                       0x80 + (cp % 0x40))
  else
    return string_char(0xf0 + math_floor(cp / 0x40000),
                       0x80 + (math_floor(cp / 0x1000) % 0x40),
                       0x80 + (math_floor(cp / 0x40) % 0x40),
                       0x80 + (cp % 0x40))
  end
end

local function hex4(n)
  return string_format("%04x", n)
end

local function path_string(stack, n)
  local out = "$"
  for i = 1, n do
    local seg = stack[i]
    if type(seg) == "number" then
      out = out .. "[" .. seg .. "]"
    elseif seg:match("^[%a_][%w_]*$") then
      out = out .. "." .. seg
    else
      out = out .. "[" .. string_format("%q", seg) .. "]"
    end
  end
  return out
end

-- -- Encoder --------------------------------------------------------------

local enc_value

local function enc_error(ctx, category, detail)
  local path = path_string(ctx.stack, #ctx.stack)
  error("json encode error at " .. path .. " [" .. category .. "]: " ..
        detail, 0)
end

local function enc_emit(ctx, piece)
  local n = #piece
  if ctx.outlen + n > ctx.max_size then
    enc_error(ctx, "size", "output exceeds max_size " .. ctx.max_size)
  end
  ctx.out[#ctx.out + 1] = piece
  ctx.outlen = ctx.outlen + n
end

local function push_path(ctx, segment)
  local stack = ctx.stack
  stack[#stack + 1] = segment
end

local function pop_path(ctx)
  ctx.stack[#ctx.stack] = nil
end

local function enc_unicode_escape(ctx, cp)
  if cp <= 0xffff then
    enc_emit(ctx, "\\u" .. hex4(cp))
  else
    local x = cp - 0x10000
    local hi = 0xd800 + math_floor(x / 0x400)
    local lo = 0xdc00 + (x % 0x400)
    enc_emit(ctx, "\\u" .. hex4(hi) .. "\\u" .. hex4(lo))
  end
end

local function enc_string(ctx, s)
  local len = #s
  if ctx.outlen + len + 2 > ctx.max_size then
    enc_error(ctx, "size", "encoded string exceeds max_size " ..
              ctx.max_size)
  end
  enc_emit(ctx, '"')
  local run_start = 1
  local i = 1
  while i <= len do
    local b = string_byte(s, i)
    if b == 34 then  -- '"'
      if i > run_start then enc_emit(ctx, string_sub(s, run_start, i - 1)) end
      enc_emit(ctx, '\\"')
      i = i + 1
      run_start = i
    elseif b == 92 then  -- '\'
      if i > run_start then enc_emit(ctx, string_sub(s, run_start, i - 1)) end
      enc_emit(ctx, "\\\\")
      i = i + 1
      run_start = i
    elseif b == 8 or b == 9 or b == 10 or b == 12 or b == 13 then
      if i > run_start then enc_emit(ctx, string_sub(s, run_start, i - 1)) end
      if b == 8 then enc_emit(ctx, "\\b")
      elseif b == 9 then enc_emit(ctx, "\\t")
      elseif b == 10 then enc_emit(ctx, "\\n")
      elseif b == 12 then enc_emit(ctx, "\\f")
      else enc_emit(ctx, "\\r") end
      i = i + 1
      run_start = i
    elseif b < 0x20 then
      if i > run_start then enc_emit(ctx, string_sub(s, run_start, i - 1)) end
      enc_emit(ctx, "\\u" .. hex4(b))
      i = i + 1
      run_start = i
    elseif b < 0x80 then
      i = i + 1
    else
      local cp, n, errpos, category, detail = utf8_decode(s, i)
      if not cp then
        enc_error(ctx, category or "utf8",
                  detail .. " at string byte " .. errpos)
      end
      if ctx.o.ascii_only then
        if i > run_start then
          enc_emit(ctx, string_sub(s, run_start, i - 1))
        end
        enc_unicode_escape(ctx, cp)
        i = i + n
        run_start = i
      else
        i = i + n
      end
    end
  end
  if run_start <= len then enc_emit(ctx, string_sub(s, run_start, len)) end
  enc_emit(ctx, '"')
end

local function enc_number(ctx, x)
  if x ~= x then  -- NaN
    local mode = ctx.o.nonfinite
    if mode == "error" then
      enc_error(ctx, "number", "non-finite number (NaN) is not valid JSON")
    elseif mode == "null" then
      enc_emit(ctx, "null")
    else
      enc_emit(ctx, '"NaN"')
    end
    return
  end
  if x == math_huge or x == -math_huge then
    local positive = x == math_huge
    local label = positive and "Infinity" or "-Infinity"
    local mode = ctx.o.nonfinite
    if mode == "error" then
      enc_error(ctx, "number",
                "non-finite number (" .. label .. ") is not valid JSON")
    elseif mode == "null" then
      enc_emit(ctx, "null")
    else
      enc_emit(ctx, '"' .. label .. '"')
    end
    return
  end
  local text = number_to_json_text(x)
  if not text then
    enc_error(ctx, "number", "cannot format number deterministically")
  end
  enc_emit(ctx, text)
end

local function enc_unsupported(ctx, value, vtype, depth, conversions_left)
  local mode
  if vtype == "cdata" then
    mode = ctx.o.cdata
    if mode == nil then mode = ctx.o.unsupported end
  else
    mode = ctx.o.unsupported
  end

  if type(mode) == "function" then
    if conversions_left <= 0 then
      enc_error(ctx, "unsupported",
                "too many unsupported-value conversions")
    end
    local path = path_string(ctx.stack, #ctx.stack)
    local replacement = mode(value, vtype, path)
    enc_value(ctx, replacement, depth, conversions_left - 1)
  elseif mode == "error" then
    enc_error(ctx, "unsupported", "cannot encode " .. vtype)
  elseif mode == "null" then
    enc_emit(ctx, "null")
  elseif mode == "tostring" or
         (vtype == "cdata" and mode == "string") then
    local ok, result = pcall(tostring, value)
    if not ok or type(result) ~= "string" then
      enc_error(ctx, "unsupported",
                "cannot convert " .. vtype .. " to string: " ..
                tostring(result))
    end
    enc_string(ctx, result)
  elseif vtype == "cdata" and mode == "number" then
    local n = tonumber(value)
    if n == nil then
      enc_error(ctx, "unsupported", "cannot convert cdata to number")
    end
    enc_value(ctx, n, depth, conversions_left)
  else
    enc_error(ctx, "unsupported", "invalid conversion mode")
  end
end

local function collect_keys(t)
  local keys = {}
  for key in next, t do keys[#keys + 1] = key end
  return keys
end

local function enc_array(ctx, t, keys, depth, conversions_left)
  local maxn = 0
  for i = 1, #keys do
    local key = keys[i]
    if type(key) ~= "number" or key ~= key or key < 1 or
       key ~= math_floor(key) then
      enc_error(ctx, "array", "array table has non-positive-integer key")
    end
    if key > maxn then maxn = key end
  end
  if maxn > ctx.o.max_size then
    enc_error(ctx, "size", "array length " .. maxn ..
              " exceeds max_size " .. ctx.o.max_size)
  end
  enc_emit(ctx, "[")
  for i = 1, maxn do
    if i > 1 then enc_emit(ctx, ",") end
    local value = rawget(t, i)
    if value == nil then
      if ctx.o.nil_mode == "null" then
        enc_emit(ctx, "null")
      else
        enc_error(ctx, "nil", "missing array element at index " .. i ..
                  " (use nil_mode='null' or json.null)")
      end
    else
      push_path(ctx, i)
      enc_value(ctx, value, depth, conversions_left)
      pop_path(ctx)
    end
  end
  enc_emit(ctx, "]")
end

local function enc_object(ctx, t, keys, depth, conversions_left)
  local entries = {}
  local used = {}
  local number_keys = ctx.o.number_keys
  for i = 1, #keys do
    local key = keys[i]
    local ktype = type(key)
    local keystr
    if ktype == "string" then
      keystr = key
    elseif ktype == "number" and number_keys == "string" then
      if key ~= key or key == math_huge or key == -math_huge then
        enc_error(ctx, "key", "non-finite numeric object key")
      end
      keystr = number_to_json_text(key)
      if not keystr then
        enc_error(ctx, "key", "cannot format numeric object key")
      end
    elseif ktype == "number" then
      enc_error(ctx, "key",
                "non-string table key (number); use an array table or " ..
                "number_keys='string'")
    else
      enc_error(ctx, "key", "unsupported table key type " .. ktype)
    end
    if used[keystr] then
      enc_error(ctx, "key",
                "duplicate JSON object key " .. string_format("%q", keystr))
    end
    used[keystr] = true
    entries[#entries + 1] = { key = keystr, value = rawget(t, key) }
  end

  table_sort(entries, function(a, b) return a.key < b.key end)
  enc_emit(ctx, "{")
  for i = 1, #entries do
    if i > 1 then enc_emit(ctx, ",") end
    local entry = entries[i]
    push_path(ctx, entry.key)
    enc_string(ctx, entry.key)
    enc_emit(ctx, ":")
    enc_value(ctx, entry.value, depth, conversions_left)
    pop_path(ctx)
  end
  enc_emit(ctx, "}")
end

local function enc_table(ctx, t, depth, conversions_left)
  local o = ctx.o
  local next_depth = depth + 1
  if next_depth > o.max_depth then
    enc_error(ctx, "depth", "maximum nesting depth " .. o.max_depth ..
              " exceeded")
  end
  if ctx.active[t] then
    enc_error(ctx, "cycle", "circular table reference")
  end
  if ctx.seen[t] and not o.allow_shared then
    enc_error(ctx, "shared",
              "shared table reference (set allow_shared=true to copy)")
  end

  ctx.active[t] = true
  local keys = collect_keys(t)
  local kind
  local mt = getmetatable(t)
  if mt == ARRAY_MT then
    kind = "array"
  elseif mt == OBJECT_MT then
    kind = "object"
  elseif o.array_mode ~= "auto" then
    kind = o.array_mode
  elseif #keys == 0 then
    kind = o.empty_table
  else
    local count = #keys
    local dense = true
    for i = 1, count do
      local key = keys[i]
      if type(key) ~= "number" or key ~= key or key < 1 or
         key > count or key ~= math_floor(key) then
        dense = false
        break
      end
    end
    kind = dense and "array" or "object"
  end

  if kind == "array" then
    enc_array(ctx, t, keys, next_depth, conversions_left)
  else
    enc_object(ctx, t, keys, next_depth, conversions_left)
  end
  ctx.active[t] = nil
  ctx.seen[t] = true
end

enc_value = function(ctx, value, depth, conversions_left)
  local vtype = type(value)
  if vtype == "nil" then
    if ctx.o.nil_mode == "null" then
      enc_emit(ctx, "null")
    else
      enc_error(ctx, "nil",
                "cannot encode nil (use json.null or nil_mode='null')")
    end
  elseif vtype == "boolean" then
    enc_emit(ctx, value and "true" or "false")
  elseif vtype == "number" then
    enc_number(ctx, value)
  elseif vtype == "string" then
    enc_string(ctx, value)
  elseif vtype == "table" then
    if value == NULL then
      enc_emit(ctx, "null")
    else
      enc_table(ctx, value, depth, conversions_left)
    end
  else
    enc_unsupported(ctx, value, vtype, depth, conversions_left)
  end
end

function json.encode(value, opts)
  local o = normalize_encode_options(opts)
  local ctx = {
    o = o,
    out = {},
    outlen = 0,
    max_size = o.max_size,
    stack = {},
    active = {},
    seen = {},
  }
  enc_value(ctx, value, 0, MAX_CONVERSIONS)
  return table_concat(ctx.out)
end

-- -- Decoder --------------------------------------------------------------

local parse_value

local function dec_error(ctx, pos, category, detail)
  local s = ctx.s
  local len = ctx.len
  local line, col = 1, 1
  local limit = pos - 1
  if limit > len then limit = len end
  for i = 1, limit do
    if string_byte(s, i) == 10 then
      line = line + 1
      col = 1
    else
      col = col + 1
    end
  end
  error(string_format(
    "json decode error at byte %d (line %d, column %d) [%s]: %s",
    pos, line, col, category, detail), 0)
end

local function skip_ws(ctx)
  local s = ctx.s
  local len = ctx.len
  local pos = ctx.pos
  while pos <= len do
    local b = string_byte(s, pos)
    if b == 32 or b == 9 or b == 10 or b == 13 then
      pos = pos + 1
    else
      break
    end
  end
  ctx.pos = pos
end

local function expect_literal(ctx, word, result)
  local pos = ctx.pos
  local s = ctx.s
  if string_sub(s, pos, pos + #word - 1) ~= word then
    dec_error(ctx, pos, "syntax",
              "invalid literal (expected '" .. word .. "')")
  end
  local after = pos + #word
  if after <= ctx.len then
    local b = string_byte(s, after)
    if not (b == 32 or b == 9 or b == 10 or b == 13 or
            b == 44 or b == 93 or b == 125) then
      dec_error(ctx, after, "syntax",
                "invalid character after '" .. word .. "'")
    end
  end
  ctx.pos = after
  return result
end

local function parse_number(ctx)
  local s = ctx.s
  local len = ctx.len
  local start = ctx.pos
  local pos = start
  local b = string_byte(s, pos)

  if b == 45 then  -- '-'
    pos = pos + 1
    if pos > len then
      dec_error(ctx, pos, "number", "expected digit after '-'")
    end
    b = string_byte(s, pos)
  end

  if b == 48 then  -- '0'
    pos = pos + 1
    local nb = string_byte(s, pos)
    if is_digit_byte(nb) then
      dec_error(ctx, pos, "number", "leading zeros are not allowed")
    end
  elseif is_digit_byte(b) then
    pos = pos + 1
    while is_digit_byte(string_byte(s, pos)) do pos = pos + 1 end
  else
    dec_error(ctx, pos, "number", "expected digit in number")
  end

  b = string_byte(s, pos)
  if b == 46 then  -- '.'
    pos = pos + 1
    if not is_digit_byte(string_byte(s, pos)) then
      dec_error(ctx, pos, "number",
                "expected digit after decimal point")
    end
    while is_digit_byte(string_byte(s, pos)) do pos = pos + 1 end
  end

  b = string_byte(s, pos)
  if b == 101 or b == 69 then  -- 'e' / 'E'
    pos = pos + 1
    local sign = string_byte(s, pos)
    if sign == 43 or sign == 45 then pos = pos + 1 end
    if not is_digit_byte(string_byte(s, pos)) then
      dec_error(ctx, pos, "number", "expected digit in exponent")
    end
    while is_digit_byte(string_byte(s, pos)) do pos = pos + 1 end
  end

  local stop = string_byte(s, pos)
  if stop ~= nil and not (stop == 32 or stop == 9 or stop == 10 or
                          stop == 13 or stop == 44 or stop == 93 or
                          stop == 125) then
    dec_error(ctx, pos, "number",
              string_format("invalid character 0x%02x after number", stop))
  end

  local text = string_sub(s, start, pos - 1)
  local number = tonumber(text)
  if number == nil or number ~= number or
     number == math_huge or number == -math_huge then
    dec_error(ctx, start, "number",
              "number out of range for Lua double: " .. text)
  end
  ctx.pos = pos
  return number
end

local function hex_digit(b)
  if b == nil then return nil end
  if b >= 48 and b <= 57 then return b - 48 end
  if b >= 97 and b <= 102 then return b - 87 end
  if b >= 65 and b <= 70 then return b - 55 end
  return nil
end

local function read_hex4(ctx, pos)
  local s = ctx.s
  local value = 0
  for k = 0, 3 do
    local b = string_byte(s, pos + k)
    local h = hex_digit(b)
    if h == nil then
      if b == nil then
        dec_error(ctx, pos + k, "unicode",
                  "truncated \\u escape (expected 4 hex digits)")
      else
        dec_error(ctx, pos + k, "unicode",
                  string_format("invalid hex digit 0x%02x in \\u escape", b))
      end
    end
    value = value * 16 + h
  end
  return value
end

local function parse_unicode_escape(ctx, u_pos)
  local esc_pos = u_pos - 1
  local code = read_hex4(ctx, u_pos + 1)
  local pos = u_pos + 5
  if code >= 0xd800 and code <= 0xdbff then
    local s = ctx.s
    local bs = string_byte(s, pos)
    local u = string_byte(s, pos + 1)
    if bs ~= 92 or u ~= 117 then
      dec_error(ctx, pos, "unicode",
                string_format("unpaired high surrogate \\u%04x " ..
                              "(expected low surrogate)", code))
    end
    local low = read_hex4(ctx, pos + 2)
    if low < 0xdc00 or low > 0xdfff then
      dec_error(ctx, pos + 2, "unicode",
                string_format("invalid low surrogate \\u%04x after " ..
                              "high surrogate \\u%04x", low, code))
    end
    pos = pos + 6
    local cp = 0x10000 + ((code - 0xd800) * 0x400) + (low - 0xdc00)
    return utf8_char(cp), pos
  elseif code >= 0xdc00 and code <= 0xdfff then
    dec_error(ctx, esc_pos, "unicode",
              string_format("unpaired low surrogate \\u%04x", code))
  end
  return utf8_char(code), pos
end

local function parse_string(ctx)
  local s = ctx.s
  local len = ctx.len
  local start = ctx.pos
  local pos = start + 1
  local pieces = {}
  local nparts = 0
  local run_start = pos

  while true do
    if pos > len then
      dec_error(ctx, pos, "string", "unterminated string")
    end
    local b = string_byte(s, pos)
    if b == 34 then  -- '"'
      if pos > run_start then
        nparts = nparts + 1
        pieces[nparts] = string_sub(s, run_start, pos - 1)
      end
      ctx.pos = pos + 1
      return table_concat(pieces, "", 1, nparts)
    elseif b == 92 then  -- '\'
      if pos > run_start then
        nparts = nparts + 1
        pieces[nparts] = string_sub(s, run_start, pos - 1)
      end
      pos = pos + 1
      if pos > len then
        dec_error(ctx, pos, "escape", "unterminated escape sequence")
      end
      local e = string_byte(s, pos)
      local decoded
      if e == 34 then decoded = '"'
      elseif e == 92 then decoded = "\\"
      elseif e == 47 then decoded = "/"
      elseif e == 98 then decoded = "\b"
      elseif e == 102 then decoded = "\f"
      elseif e == 110 then decoded = "\n"
      elseif e == 114 then decoded = "\r"
      elseif e == 116 then decoded = "\t"
      elseif e == 117 then
        decoded, pos = parse_unicode_escape(ctx, pos)
      else
        local shown
        if e >= 32 and e < 127 then
          shown = string_char(e)
        else
          shown = string_format("0x%02x", e)
        end
        dec_error(ctx, pos, "escape",
                  "invalid escape sequence '\\" .. shown .. "'")
      end
      if e ~= 117 then pos = pos + 1 end
      nparts = nparts + 1
      pieces[nparts] = decoded
      run_start = pos
    elseif b < 32 then
      dec_error(ctx, pos, "string",
                string_format("unescaped control character 0x%02x " ..
                              "in string", b))
    elseif b < 0x80 then
      pos = pos + 1
    else
      local cp, n, errpos, category, detail = utf8_decode(s, pos)
      if not cp then
        dec_error(ctx, errpos, category or "utf8", detail)
      end
      pos = pos + n
    end
  end
end

local function parse_array(ctx, depth)
  local max_depth = ctx.o.max_depth
  if depth + 1 > max_depth then
    dec_error(ctx, ctx.pos, "depth",
              "maximum nesting depth " .. max_depth .. " exceeded")
  end
  local next_depth = depth + 1
  local s = ctx.s
  local arr = {}
  ctx.pos = ctx.pos + 1  -- skip '['
  skip_ws(ctx)
  if ctx.pos > ctx.len then
    dec_error(ctx, ctx.pos, "array", "unterminated array (expected ']')")
  end
  if string_byte(s, ctx.pos) == 93 then  -- ']'
    ctx.pos = ctx.pos + 1
    return arr
  end

  local index = 0
  while true do
    index = index + 1
    arr[index] = parse_value(ctx, next_depth)
    skip_ws(ctx)
    if ctx.pos > ctx.len then
      dec_error(ctx, ctx.pos, "array",
                "unterminated array (expected ']')")
    end
    local b = string_byte(s, ctx.pos)
    if b == 44 then  -- ','
      ctx.pos = ctx.pos + 1
      skip_ws(ctx)
      if ctx.pos > ctx.len then
        dec_error(ctx, ctx.pos, "array",
                  "unterminated array after ','")
      end
      if string_byte(s, ctx.pos) == 93 then
        dec_error(ctx, ctx.pos, "array",
                  "trailing comma not allowed in array")
      end
    elseif b == 93 then  -- ']'
      ctx.pos = ctx.pos + 1
      break
    else
      dec_error(ctx, ctx.pos, "array",
                string_format("expected ',' or ']' in array, got 0x%02x", b))
    end
  end
  return arr
end

local function parse_object(ctx, depth)
  local max_depth = ctx.o.max_depth
  if depth + 1 > max_depth then
    dec_error(ctx, ctx.pos, "depth",
              "maximum nesting depth " .. max_depth .. " exceeded")
  end
  local next_depth = depth + 1
  local s = ctx.s
  local obj = {}
  local seen = {}
  local dup_mode = ctx.o.duplicate_keys
  ctx.pos = ctx.pos + 1  -- skip '{'
  skip_ws(ctx)
  if ctx.pos > ctx.len then
    dec_error(ctx, ctx.pos, "object", "unterminated object (expected '}')")
  end
  if string_byte(s, ctx.pos) == 125 then  -- '}'
    ctx.pos = ctx.pos + 1
    return obj
  end

  while true do
    skip_ws(ctx)
    if ctx.pos > ctx.len then
      dec_error(ctx, ctx.pos, "object",
                "unterminated object (expected string key)")
    end
    if string_byte(s, ctx.pos) ~= 34 then
      dec_error(ctx, ctx.pos, "object", "expected string key in object")
    end
    local key_pos = ctx.pos
    local key = parse_string(ctx)
    skip_ws(ctx)
    if ctx.pos > ctx.len or string_byte(s, ctx.pos) ~= 58 then
      dec_error(ctx, ctx.pos, "object",
                "expected ':' after object key")
    end
    ctx.pos = ctx.pos + 1
    local value = parse_value(ctx, next_depth)

    if seen[key] then
      if dup_mode == "error" then
        dec_error(ctx, key_pos, "duplicate-key",
                  "duplicate object key " .. string_format("%q", key))
      elseif dup_mode == "last" then
        obj[key] = value
      end
    else
      seen[key] = true
      obj[key] = value
    end

    skip_ws(ctx)
    if ctx.pos > ctx.len then
      dec_error(ctx, ctx.pos, "object",
                "unterminated object (expected '}')")
    end
    local b = string_byte(s, ctx.pos)
    if b == 44 then  -- ','
      ctx.pos = ctx.pos + 1
      skip_ws(ctx)
      if ctx.pos > ctx.len then
        dec_error(ctx, ctx.pos, "object",
                  "unterminated object after ','")
      end
      if string_byte(s, ctx.pos) == 125 then
        dec_error(ctx, ctx.pos, "object",
                  "trailing comma not allowed in object")
      end
    elseif b == 125 then  -- '}'
      ctx.pos = ctx.pos + 1
      break
    else
      dec_error(ctx, ctx.pos, "object",
                string_format("expected ',' or '}' in object, got 0x%02x", b))
    end
  end
  return obj
end

parse_value = function(ctx, depth)
  skip_ws(ctx)
  local pos = ctx.pos
  if pos > ctx.len then
    dec_error(ctx, pos, "eof", "unexpected end of input; expected JSON value")
  end
  local b = string_byte(ctx.s, pos)
  if b == 34 then  -- '"'
    return parse_string(ctx)
  elseif b == 123 then  -- '{'
    return parse_object(ctx, depth)
  elseif b == 91 then  -- '['
    return parse_array(ctx, depth)
  elseif b == 116 then  -- 't'
    return expect_literal(ctx, "true", true)
  elseif b == 102 then  -- 'f'
    return expect_literal(ctx, "false", false)
  elseif b == 110 then  -- 'n'
    return expect_literal(ctx, "null", ctx.o.null_value)
  elseif b == 45 or (b >= 48 and b <= 57) then
    return parse_number(ctx)
  else
    if b < 32 then
      dec_error(ctx, pos, "syntax",
                string_format("unexpected control character 0x%02x", b))
    else
      dec_error(ctx, pos, "syntax",
                string_format("unexpected byte 0x%02x", b))
    end
  end
end

function json.decode(str, opts)
  local o = normalize_decode_options(opts)
  if type(str) ~= "string" then
    error("json decode error at byte 1 [type]: expected string, got " ..
          type(str), 0)
  end
  local ctx = {
    s = str,
    len = #str,
    pos = 1,
    o = o,
  }
  if ctx.len > o.max_size then
    dec_error(ctx, o.max_size + 1, "size",
              "input length " .. ctx.len .. " exceeds max_size " ..
              o.max_size)
  end
  local value = parse_value(ctx, 0)
  skip_ws(ctx)
  if ctx.pos <= ctx.len then
    local b = string_byte(str, ctx.pos)
    dec_error(ctx, ctx.pos, "trailing",
              string_format("unexpected trailing content 0x%02x", b))
  end
  return value
end

return json
