-- Verifier-only candidate probe (not the independent M3 harness).
-- Demonstrates candidate preload provenance and JIT-patch normalization gaps.
local xi = require("jit.xi")
local bit = require("bit")

local function u32le(v)
  local b = {}
  for i = 0, 3 do b[#b+1] = string.char(bit.band(bit.rshift(v, i*8), 0xff)) end
  return table.concat(b)
end
local function get_u32(s, off)
  local a, b, c, d = string.byte(s, off+1, off+4)
  return a + b*256 + c*65536 + d*16777216
end
local function put_u32(s, off, v)
  return s:sub(1, off) .. u32le(v) .. s:sub(off+5)
end
local function crc32(s)
  local crc = 0xffffffff
  for i = 1, #s do
    crc = bit.bxor(crc, string.byte(s, i))
    for _ = 1, 8 do
      local lsb = bit.band(crc, 1)
      crc = bit.rshift(crc, 1)
      if lsb ~= 0 then crc = bit.bxor(crc, 0xedb88320) end
    end
  end
  return bit.bxor(crc, 0xffffffff)
end
local function fix_crc(blob)
  return put_u32(blob, 16, crc32(blob:sub(49)))
end
local function fresh(code)
  return assert(loadstring(code))()
end

local code = "return function(a) return a + 1 end"
local f = fresh(code)
local blob = assert(xi.dump(f))
local nb = get_u32(blob, 48+4)
local ni = get_u32(blob, 48+8)
local np = get_u32(blob, 48+12)
local na = get_u32(blob, 48+16)
local npr = get_u32(blob, 48+20)
local nc = get_u32(blob, 48+24)
local coff = 48 + 44 + nb*44 + ni*28 + np*16 + na*4 + npr*4
local mut = nil
for i = 0, nc - 1 do
  local co = coff + i*16
  if get_u32(blob, co) == 3 then
    -- Replace the IEEE-754 double payload with 2.0 (little-endian).
    local bits2 = string.char(0, 0, 0, 0, 0, 0, 0, 0x40)
    local b = blob:sub(1, co+7) .. bits2 .. blob:sub(co+16)
    mut = fix_crc(b)
    break
  end
end
assert(mut, "numeric constant not found")
local g = fresh(code)
local ok, err = xi.preload(g, mut)
print("CANDIDATE_PROVENANCE_PRELOAD", ok, err or "")
if ok then
  local w = assert(xi.compile(g))
  print("CANDIDATE_PROVENANCE_RESULT", w(5))
end

local loopcode = [[return function(n)
  local i = 0
  local s = 0
  while i < n do s = s + i; i = i + 1 end
  return s
end]]
local h = fresh(loopcode)
local b1 = assert(xi.dump(h))
local w = assert(xi.jit.compile(h))
for i = 1, 500 do assert(w(20) == 190) end
local ok2, b2 = xi.dump(h)
print("CANDIDATE_PATCHED_DUMP", ok2 ~= nil, ok2 and (b2 == b1) or tostring(b2))

local st = xi.jit.stats()
print("CANDIDATE_JIT_STATS", st.compile_attempts, st.compile_rejections,
      st.trace_built, st.trace_aborts)
print("CANDIDATE_SELFTEST", xi._verify_selftest())
