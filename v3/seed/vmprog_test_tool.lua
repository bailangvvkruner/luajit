-- v3/seed/vmprog_test_tool.lua
-- Build-time test helper for M0c program-loader negatives.  Uses host LuaJIT
-- only (never part of the standalone runtime).  Reads a canonical LJ3VM
-- program, applies one deterministic corruption/mutation, and writes a new
-- file.  Most mutations refresh the CRC so they exercise deeper validation
-- rather than only checksum rejection.

local function die(msg)
  io.stderr:write("vmprog_test_tool: " .. tostring(msg) .. "\n")
  os.exit(1)
end

local function read_file(path)
  local f, err = io.open(path, "rb")
  if not f then die("cannot read " .. tostring(path) .. ": " .. tostring(err)) end
  local d = f:read("*a")
  f:close()
  if d == nil then die("cannot read " .. tostring(path)) end
  return d
end

local function write_file(path, data)
  local f, err = io.open(path, "wb")
  if not f then die("cannot write " .. tostring(path) .. ": " .. tostring(err)) end
  local ok, werr = f:write(data)
  if not ok then f:close(); die("write failed: " .. tostring(werr)) end
  f:close()
end

local function get_u32(s, off)
  local b1, b2, b3, b4 = string.byte(s, off + 1, off + 4)
  return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

local function put_u32(s, off, v)
  v = v % 4294967296
  local b1 = v % 256; v = (v - b1) / 256
  local b2 = v % 256; v = (v - b2) / 256
  local b3 = v % 256; v = (v - b3) / 256
  local b4 = v % 256
  return s:sub(1, off) .. string.char(b1, b2, b3, b4) .. s:sub(off + 5)
end

local function put_u64(s, off, v)
  local lo = v % 4294967296
  local hi = (v - lo) / 4294967296
  s = put_u32(s, off, lo)
  return put_u32(s, off + 4, hi)
end

local function crc32(data)
  local bit = require("bit")
  local band, bxor, rshift = bit.band, bit.bxor, bit.rshift
  local crc = -1
  for i = 1, #data do
    crc = bxor(crc, string.byte(data, i))
    for _ = 1, 8 do
      if band(crc, 1) ~= 0 then
        crc = bxor(rshift(crc, 1), -306674912)
      else
        crc = rshift(crc, 1)
      end
    end
  end
  return bxor(crc, -1) % 4294967296
end

local function refresh_crc(data)
  data = put_u32(data, 32, 0)
  return put_u32(data, 32, crc32(data))
end

local function parse_sections(data)
  if #data < 272 then die("base program too small") end
  local sec = {}
  for i = 0, 12 do
    local base = 64 + i * 16
    sec[i] = {
      off = get_u32(data, base),
      len = get_u32(data, base + 4),
      count = get_u32(data, base + 8),
    }
  end
  return sec
end

local function mutate(data, case)
  if case == "empty" then return "" end
  if case == "short_header" then return data:sub(1, 8) end
  if case == "truncated_header" then return data:sub(1, 32) end
  if case == "truncated_payload" then return data:sub(1, #data - 1) end
  if case == "trailing_byte" then return data .. string.char(0) end
  if case == "bad_magic" then
    return string.char(0) .. data:sub(2)
  end
  if case == "bad_format_version" then
    return refresh_crc(put_u32(data, 8, 2))
  end
  if case == "bad_program_version" then
    return refresh_crc(put_u32(data, 12, 99))
  end
  if case == "bad_header_size" then
    return refresh_crc(put_u32(data, 16, 64))
  end
  if case == "bad_flags" then
    return refresh_crc(put_u32(data, 20, 1))
  end
  if case == "bad_total_size" then
    return refresh_crc(put_u64(data, 24, #data - 1))
  end
  if case == "bad_checksum" then
    local pos = 273
    local b = string.byte(data, pos)
    return data:sub(1, pos - 1) .. string.char((b + 1) % 256) ..
      data:sub(pos + 1)
  end
  if case == "bad_section_count" then
    return refresh_crc(put_u32(data, 44, 12))
  end
  if case == "bad_reserved_header" then
    return refresh_crc(put_u32(data, 48, 1))
  end
  if case == "bad_reserved_section" then
    return refresh_crc(put_u32(data, 64 + 12, 1))
  end
  if case == "bad_section_offset" then
    local off = get_u32(data, 64)
    return refresh_crc(put_u32(data, 64, off + 1))
  end
  if case == "bad_section_length" then
    local len = get_u32(data, 64 + 4)
    return refresh_crc(put_u32(data, 64 + 4, len + 4))
  end
  if case == "bad_section_count_field" then
    local cnt = get_u32(data, 64 + 8)
    return refresh_crc(put_u32(data, 64 + 8, cnt + 1))
  end

  local sec = parse_sections(data)
  local nprotos = sec[0].count
  local nterms = sec[6].count

  if case == "bad_entry_proto" then
    return refresh_crc(put_u32(data, 36, nprotos))
  end
  if case == "bad_max_phis" then
    local mp = get_u32(data, 40)
    return refresh_crc(put_u32(data, 40, mp + 1))
  end
  if case == "bad_const_kind" then
    return refresh_crc(put_u32(data, sec[1].off, 9))
  end
  if case == "bad_string_slice" then
    for i = 0, sec[1].count - 1 do
      local rec = sec[1].off + i * 20
      if get_u32(data, rec) == 4 then
        return refresh_crc(put_u32(data, rec + 16, 4294967295))
      end
    end
    die("base program has no string constant")
  end
  if case == "bad_entry_nupvals" then
    return refresh_crc(put_u32(data, sec[0].off + 28, 1))
  end
  if case == "bad_proto_const_off" then
    return refresh_crc(put_u32(data, sec[0].off + 12, 1))
  end
  if case == "bad_block_term" then
    return refresh_crc(put_u32(data, sec[2].off + 16, 4294967295))
  end
  if case == "bad_instr_op" then
    return refresh_crc(put_u32(data, sec[3].off, 0))
  end
  if case == "bad_instr_value" then
    for i = 0, sec[3].count - 1 do
      local rec = sec[3].off + i * 44
      if get_u32(data, rec + 8) ~= 4294967295 then
        return refresh_crc(put_u32(data, rec + 8, 0))
      end
    end
    die("base program has no instruction destination")
  end
  if case == "bad_instr_unsupported" then
    return refresh_crc(put_u32(data, sec[3].off, 49))
  end
  if case == "bad_phiarg_val" then
    if sec[5].count == 0 then die("base program has no PHI args") end
    return refresh_crc(put_u32(data, sec[5].off + 4, 0))
  end
  if case == "bad_phiarg_pred" then
    if sec[5].count == 0 then die("base program has no PHI args") end
    return refresh_crc(put_u32(data, sec[5].off, 4294967295))
  end
  if case == "bad_term_op" then
    if sec[6].count == 0 then die("base program has no terms") end
    return refresh_crc(put_u32(data, sec[6].off, 0))
  end
  if case == "bad_term_target" then
    for i = 0, sec[6].count - 1 do
      local rec = sec[6].off + i * 32
      if get_u32(data, rec) == 37 then -- JMP
        return refresh_crc(put_u32(data, rec + 8, 4294967295))
      end
    end
    die("base program has no JMP terminator")
  end
  if case == "bad_closure_child" then
    for i = 0, sec[3].count - 1 do
      local rec = sec[3].off + i * 44
      if get_u32(data, rec) == 36 then -- CLOSURE
        return refresh_crc(put_u32(data, rec + 12, nprotos))
      end
    end
    die("base program has no CLOSURE instruction")
  end
  if case == "bad_closure_src_kind" then
    for i = 0, sec[3].count - 1 do
      local rec = sec[3].off + i * 44
      if get_u32(data, rec) == 36 then
        local srcs_off = get_u32(data, rec + 36)
        local nsrcs = get_u32(data, rec + 40)
        if nsrcs > 0 then
          local pos = sec[10].off + srcs_off * 8
          return refresh_crc(put_u32(data, pos, 2))
        end
      end
    end
    die("base program has no CLOSURE with sources")
  end
  die("unknown mutation case: " .. tostring(case))
end

local function main()
  if arg[1] ~= "mutate" or #arg ~= 4 then
    die("usage: vmprog_test_tool.lua mutate <in.vmprog> <out.vmprog> <case>")
  end
  local data = read_file(arg[2])
  local out = mutate(data, arg[4])
  write_file(arg[3], out)
end

local ok, err = pcall(main)
if not ok then die(err) end
