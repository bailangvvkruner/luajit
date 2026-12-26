-- Packed/overhanging bitfield JIT boundary tests (F-03).
-- Run with default JIT, -joff, and -jv; output/behavior must match.
local ffi = require("ffi")

local function fail(msg) error(msg, 2) end
local function eq(got, exp, what)
  if got ~= exp then
    fail((what or "value")..": got "..tostring(got)..", expected "..tostring(exp))
  end
end
local function expect_packed_err(fn, what)
  local ok, err = pcall(fn)
  if ok then fail((what or "access").." unexpectedly succeeded") end
  if not tostring(err):find("packed bit fields", 1, true) then
    fail((what or "access")..": unexpected error: "..tostring(err))
  end
end

ffi.cdef[[
typedef struct __attribute__((packed)) {
  char x;
  uint64_t a:40;
} fixbf_over_t;

typedef struct __attribute__((packed)) {
  char a:4;
  char b:8;
} fixbf_cross8_t;

typedef struct __attribute__((packed)) {
  uint8_t a:4;
  uint16_t b:16;
} fixbf_cross16_t;

typedef struct __attribute__((packed)) {
  uint8_t a:1;
  uint32_t b:32;
} fixbf_cross32_t;

typedef struct __attribute__((packed)) {
  uint16_t a:4;
  uint16_t b:12;
} fixbf_share16_t;

typedef struct __attribute__((packed)) {
  uint8_t a:4;
  uint16_t b:12;
} fixbf_share16b_t;

typedef struct __attribute__((packed)) {
  uint64_t a:40;
  uint32_t b:24;
} fixbf_over2_t;

typedef union __attribute__((packed)) {
  uint64_t a:40;
  uint8_t raw[5];
} fixbf_uover_t;

typedef struct __attribute__((packed)) {
  uint8_t head;
  fixbf_over_t inner;
  uint8_t tail;
} fixbf_nest_t;
]]

-- Layout/byte sanity on a tiny array: overhanging writes must not clobber
-- the next element or adjacent fields, under both interpreter and JIT.
do
  local arr = ffi.new("fixbf_over_t[3]")
  eq(ffi.sizeof("fixbf_over_t"), 6, "over sizeof")
  eq(ffi.alignof("fixbf_over_t"), 1, "over align")
  local function write_loop(a, n)
    for i = 1, n do
      a[0].x = 0x12; a[0].a = 0xabcdeULL
      a[1].x = 0x34; a[1].a = 0x123456789aULL
      a[2].x = 0x56; a[2].a = 0xfedcba9876ULL
    end
  end
  for _ = 1, 20 do
    write_loop(arr, 40)
    eq(arr[0].x, 0x12, "over 0 x")
    eq(arr[0].a, 0xabcdeULL, "over 0 a")
    eq(arr[1].x, 0x34, "over 1 x")
    eq(arr[1].a, 0x123456789aULL, "over 1 a")
    eq(arr[2].x, 0x56, "over 2 x")
    eq(arr[2].a, 0xfedcba9876ULL, "over 2 a")
  end

  -- Read-modify-write in hot loops (forces trace recording attempt).
  local function rmw(x, n)
    for i = 1, n do
      x.a = x.a + 1
      x.x = x.x + 1
    end
  end
  local p = ffi.new("fixbf_over_t")
  for _ = 1, 20 do
    p.x = 10; p.a = 0x1000000000ULL
    rmw(p, 100)
    eq(p.a, 0x1000000064ULL, "over rmw a")
    eq(p.x, 110, "over rmw x")
  end
  -- Struct constructor inside a loop (may abort/fallback to interpreter).
  local function ctor_loop(n)
    local count = 0
    for i = 1, n do
      local t = ffi.new("fixbf_over_t")
      t.x = i
      t.a = i
      if t.x == (i % 256) and t.a == i then count = count + 1 end
    end
    return count
  end
  for _ = 1, 10 do eq(ctor_loop(50), 50, "over ctor loop") end
end

-- Packed container crossing its own storage unit: interpreter rejects with
-- the standard packed bitfield error; JIT must abort recording and fall back
-- to the exact same error rather than emitting out-of-range shifts.
do
  local x = ffi.new("fixbf_cross8_t")
  x.a = 1
  eq(x.a, 1, "cross8 valid a")
  expect_packed_err(function() x.b = 2 end, "cross8 b write")
  expect_packed_err(function() return x.b end, "cross8 b read")

  local y = ffi.new("fixbf_cross16_t")
  y.a = 3
  eq(y.a, 3, "cross16 valid a")
  expect_packed_err(function() y.b = 0x1234 end, "cross16 b write")
  expect_packed_err(function() return y.b end, "cross16 b read")

  local z = ffi.new("fixbf_cross32_t")
  z.a = 1
  eq(z.a, 1, "cross32 valid a")
  expect_packed_err(function() z.b = 7 end, "cross32 b write")
  expect_packed_err(function() return z.b end, "cross32 b read")
end

-- Packed fields that exactly fit a shared container work in both engines.
do
  local x = ffi.new("fixbf_share16_t")
  x.a = 0xf
  x.b = 0xabc
  eq(x.a, 0xf, "share16 a")
  eq(x.b, 0xabc, "share16 b")
  local function run(t, n)
    for i = 1, n do
      t.a = (t.a + 1) % 16
      t.b = (t.b + 3) % 4096
    end
  end
  for _ = 1, 20 do
    x.a = 0; x.b = 0
    run(x, 300)
    eq(x.a, 300 % 16, "share16 loop a")
    eq(x.b, (300 * 3) % 4096, "share16 loop b")
  end
  local y = ffi.new("fixbf_share16b_t")
  y.a = 0xa
  y.b = 0xdef
  eq(y.a, 0xa, "share16b a")
  eq(y.b, 0xdef, "share16b b")
  y.b = 0x123
  eq(y.a, 0xa, "share16b a preserved")
  eq(y.b, 0x123, "share16b b updated")
end

-- More overhang forms: packed 64/32 bit overhang, union overhang, nesting.
do
  local arr = ffi.new("fixbf_over2_t[2]")
  eq(ffi.sizeof("fixbf_over2_t"), 8, "over2 sizeof")
  for _ = 1, 20 do
    arr[0].a = 0xffffffffffULL; arr[0].b = 0xabcdef
    arr[1].a = 0x123456789aULL; arr[1].b = 0x123456
    eq(arr[0].a, 0xffffffffffULL, "over2 0 a")
    eq(arr[0].b, 0xabcdef, "over2 0 b")
    eq(arr[1].a, 0x123456789aULL, "over2 1 a")
    eq(arr[1].b, 0x123456, "over2 1 b")
  end

  local uarr = ffi.new("fixbf_uover_t[2]")
  eq(ffi.sizeof("fixbf_uover_t"), 5, "uover sizeof")
  for _ = 1, 20 do
    uarr[0].a = 0xabcdef1234ULL
    uarr[1].a = 0x56789abcdeULL
    eq(uarr[0].a, 0xabcdef1234ULL, "uover 0")
    eq(uarr[1].a, 0x56789abcdeULL, "uover 1")
  end

  local n = ffi.new("fixbf_nest_t")
  n.head = 0x11
  n.inner.x = 0x22
  n.inner.a = 0x123456789aULL
  n.tail = 0x33
  local function read_nest(q)
    local s = 0
    for _ = 1, 20 do
      s = s + q.inner.a
      q.inner.a = q.inner.a + 1
    end
    return s
  end
  local s = read_nest(n)
  eq(tonumber(s), 20 * 0x123456789a + 190, "nest sum")
  eq(n.inner.a, 0x123456789aULL + 20, "nest a")
  eq(n.head, 0x11, "nest head")
  eq(n.tail, 0x33, "nest tail")
  eq(n.inner.x, 0x22, "nest inner x")
end

-- Non-crossing packed overhang RMW with JIT loops and signed field.
do
  ffi.cdef[[
  typedef struct __attribute__((packed)) {
    uint8_t p;
    int64_t s:40;
  } fixbf_signed_over_t;
  ]]
  local function run(t, n)
    for i = 1, n do
      t.s = t.s - 3
      t.p = t.p + 1
    end
  end
  local t = ffi.new("fixbf_signed_over_t")
  t.p = 250
  t.s = -1000
  for _ = 1, 20 do
    t.p = 250; t.s = -1000
    run(t, 100)
    eq(t.s, -1300LL, "signed over s")
    eq(t.p, (250 + 100) % 256, "signed over p")
  end
  eq(ffi.sizeof("fixbf_signed_over_t"), 6, "signed over sizeof")
end

print("fix_ffi_bitfield_jit: OK")
