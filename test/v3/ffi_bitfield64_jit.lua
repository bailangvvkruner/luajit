-- JIT/interpreter consistency for 64 bit bitfield loads and stores.
-- Run with default JIT and with -joff; both must produce identical output.
local ffi = require("ffi")

ffi.cdef[[
typedef struct {
  uint64_t u12:12;
  uint64_t u40:40;
  int64_t s12:12;
  int64_t s40:40;
  uint32_t m20:20;
  uint64_t u32:32;
} bfjit_t;

typedef struct __attribute__((packed)) {
  uint8_t x;
  uint64_t a:40;
} bfjit_packed_t;
]]

local MOD12, MOD40, MOD20, MOD32 = 2^12, 2^40, 2^20, 2^32
local MIN40 = -2^39

local function mirror(n)
  local u12, u40 = 4000, 1099511620000
  local s12, s40 = 2000, 500000000000
  local m20, u32 = 1048000, 4294000000
  for _ = 1, n do
    u12 = u12 + 3; if u12 >= MOD12 then u12 = u12 - MOD12 end
    u40 = u40 + 109951162777; if u40 >= MOD40 then u40 = u40 - MOD40 end
    s12 = s12 - 5; if s12 < -2048 then s12 = s12 + 4096 end
    s40 = s40 - 12345678901; if s40 < MIN40 then s40 = s40 + MOD40 end
    m20 = m20 + 65537; if m20 >= MOD20 then m20 = m20 - MOD20 end
    u32 = u32 + 1000003; if u32 >= MOD32 then u32 = u32 - MOD32 end
  end
  return u12, u40, s12, s40, m20, u32
end

local function run(x, n)
  for _ = 1, n do
    x.u12 = x.u12 + 3
    x.u40 = x.u40 + 109951162777
    x.s12 = x.s12 - 5
    x.s40 = x.s40 - 12345678901
    x.m20 = x.m20 + 65537
    x.u32 = x.u32 + 1000003
  end
end

local function check(x, eu12, eu40, es12, es40, em20, eu32)
  assert(x.u12 == eu12, "u12")
  assert(x.u40 == eu40, "u40")
  assert(x.s12 == es12, "s12")
  assert(x.s40 == es40, "s40")
  assert(x.m20 == em20, "m20")
  assert(x.u32 == eu32, "u32")
end

do
  local n = 250
  local reps = 40
  local eu12, eu40, es12, es40, em20, eu32 = mirror(n * reps)
  local x = ffi.new("bfjit_t", {
    u12 = 4000, u40 = 1099511620000,
    s12 = 2000, s40 = 500000000000,
    m20 = 1048000, u32 = 4294000000,
  })
  -- Warm up and run enough iterations to compile loops with all field widths.
  for _ = 1, reps do run(x, n) end
  check(x, eu12, eu40, es12, es40, em20, eu32)
  -- Same operations via an array element/pointer path.
  local y = ffi.new("bfjit_t[2]")
  local src = ffi.new("bfjit_t", {
    u12 = 4000, u40 = 1099511620000,
    s12 = 2000, s40 = 500000000000,
    m20 = 1048000, u32 = 4294000000,
  })
  y[1] = src
  local p = ffi.cast("bfjit_t*", y)
  for _ = 1, reps do run(p[1], n) end
  check(y[1], eu12, eu40, es12, es40, em20, eu32)
end

do -- Bitfield access inside conditional branches (signed comparisons).
  ffi.cdef[[typedef struct { int64_t a:40; uint64_t b:40; } bfjit_cmp_t;]]
  local function branches(x, n)
    local count = 0
    for _ = 1, n do
      x.a = x.a - 1000
      x.b = x.b + 1
      if x.a < 0LL then count = count + 1 end
      if x.b > 100ULL then count = count + 2 end
    end
    return count
  end
  for _ = 1, 20 do
    local x = ffi.new("bfjit_cmp_t", { a = 0, b = 0 })
    local count = branches(x, 1000)
    assert(count == 1000 + 900 * 2, "branch count "..count)
    assert(x.a == -1000000LL, "branch a")
    assert(x.b == 1000ULL, "branch b")
  end
end

do -- Packed overhanging bitfield (overlap-safe path, no JIT recording).
  local n = 150
  local p = ffi.new("bfjit_packed_t")
  p.x = 250
  p.a = 0xfffffffff0ULL
  local function packrun(q, n)
    for _ = 1, n do
      q.a = q.a + 1
      q.x = q.x + 3
    end
  end
  for _ = 1, 20 do
    p.x = 250
    p.a = 0xfffffffff0ULL
    packrun(p, n)
    assert(p.a == 134ULL, "packed a "..tostring(p.a))
    assert(p.x == 188, "packed x "..tostring(p.x))
  end
  assert(ffi.sizeof(p) == 6, "packed size")
end

do -- Struct constructors inside loops (may abort or fall back to interpreter).
  local function construct(n)
    local matched = 0
    for i = 1, n do
      local t = ffi.new("bfjit_t")
      t.u40 = i
      t.s40 = -i
      if t.u40 == i and t.s40 == -i then matched = matched + 1 end
    end
    return matched
  end
  for _ = 1, 20 do
    assert(construct(50) == 50, "construct loop")
  end
end

print("ffi_bitfield64_jit: OK")
