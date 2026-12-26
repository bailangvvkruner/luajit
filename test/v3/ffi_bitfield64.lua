-- FFI 64 bit bitfields: parsing, layout, access and arithmetic.
local ffi = require("ffi")

local function fail(msg) error(msg, 2) end
local function eq(got, exp, what)
  if got ~= exp then
    fail((what or "value")..": got "..tostring(got)..", expected "..tostring(exp))
  end
end
local function bytes(x)
  local p = ffi.cast("uint8_t*", x)
  local s = ffi.string(p, ffi.sizeof(x))
  return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

do -- Issue #951 snippet must parse.
  local ok, err = pcall(ffi.cdef, [[
    typedef union {
      uint64_t u;
      int64_t s;
      struct {
        uint64_t offset:12;
        uint64_t pt_index:9;
        uint64_t pd_index:9;
        uint64_t pdpt_index:9;
        uint64_t pml4_index:9;
      } u;
    } IA64_LIN_ADDR_951;
  ]])
  eq(ok, true, "issue #951 cdef")
  if not ok then fail(err) end
  eq(ffi.sizeof("IA64_LIN_ADDR_951"), 8, "issue #951 sizeof")
  eq(ffi.alignof("IA64_LIN_ADDR_951"), 8, "issue #951 alignof")
end

do -- Issue #951 layout and field access (with distinct member name).
  ffi.cdef[[
    typedef union {
      uint64_t u;
      int64_t s;
      struct {
        uint64_t offset:12;
        uint64_t pt_index:9;
        uint64_t pd_index:9;
        uint64_t pdpt_index:9;
        uint64_t pml4_index:9;
      } bits;
    } IA64_LIN_ADDR;
  ]]
  local ct = ffi.typeof("IA64_LIN_ADDR")
  eq(ffi.sizeof(ct), 8, "IA64 sizeof")
  eq(ffi.alignof(ct), 8, "IA64 alignof")
  local a = ffi.new(ct)
  a.u = 0x123456789abcdef0ULL
  eq(a.bits.offset, 3824, "offset field")
  eq(a.bits.pt_index, 461, "pt_index")
  eq(a.bits.pd_index, 213, "pd_index")
  eq(a.bits.pdpt_index, 482, "pdpt_index")
  eq(a.bits.pml4_index, 172, "pml4_index")
  eq(a.bits.offset, bit.band(0xef0, 0xfff), "offset mask")
  a.bits.offset = 0xabc
  a.bits.pml4_index = 0x1ff
  eq(a.u, 0x1234fff89abcdabcULL, "u after inserts")
  local ofs, pos, bsz = ffi.offsetof(ct, "bits")
  eq(ofs, 0, "union member offset")
  local bct = ffi.typeof("struct { uint64_t offset:12; uint64_t pt_index:9; uint64_t pd_index:9; uint64_t pdpt_index:9; uint64_t pml4_index:9; }")
  ofs, pos, bsz = ffi.offsetof(bct, "offset")
  eq(ofs, 0, "offsetof offset ofs"); eq(pos, 0, "offsetof offset pos"); eq(bsz, 12, "offsetof offset size")
  ofs, pos, bsz = ffi.offsetof(bct, "pml4_index")
  eq(ofs, 0, "offsetof pml4 ofs"); eq(pos, 39, "offsetof pml4 pos"); eq(bsz, 9, "offsetof pml4 size")
end

do -- Parser rejects invalid bitfield declarations, accepts 64 bit types.
  local bad = {
    "struct { int a:33; }",
    "struct { long long a:65; }",
    "struct { uint64_t a:65; }",
    "struct { uint64_t a:0; }",
    "struct { uint64_t a:-1; }",
    "struct { double a:40; }",
    "struct { __int128 a:40; }",
    "struct { __int128 a:1; }",
    "struct { __int128 a:128; }",
    "struct { int __attribute__((mode(__TI__))) a:2; }",
    "struct { uint64_t a[2]:40; }",
  }
  for _, d in ipairs(bad) do
    local ok = pcall(ffi.typeof, d)
    eq(ok, false, "reject "..d)
  end
  local good = {
    "struct { long long a:40; }",
    "struct { unsigned long long a:40; }",
    "struct { int64_t a:40; }",
    "struct { uint64_t a:40; }",
    "struct { __int64 a:40; }",
    "struct { int __attribute__((mode(DI))) a:40; }",
    "struct { uint64_t :0; uint64_t a:1; }",
    "struct { uint64_t a:64; }",
  }
  for _, d in ipairs(good) do
    local ok = pcall(ffi.typeof, d)
    eq(ok, true, "accept "..d)
  end
end

do -- Layout (matches GCC x86-64/ARM64 rules used by C bitfield extension).
  local layouts = {
    { "struct { uint64_t a:12; }", 8, 8 },
    { "struct { uint64_t a:40; }", 8, 8 },
    { "struct { uint64_t a:40; uint32_t b:8; }", 8, 8 },
    { "struct { uint64_t a:40; uint64_t b:24; }", 8, 8 },
    { "struct { uint64_t a:40; uint64_t b:25; }", 16, 8 },
    { "struct { uint64_t a:40; uint8_t x; }", 8, 8 },
    { "struct { uint64_t a:40; uint8_t b:8; }", 8, 8 },
    { "struct { int64_t a:40; uint64_t b:24; }", 8, 8 },
    { "struct { uint64_t a:12, b:9, c:9, d:9, e:9; }", 8, 8 },
    { "struct { uint32_t a:20; uint64_t b:40; }", 8, 8 },
    { "struct { uint64_t a:33; uint32_t b:20; }", 8, 8 },
    { "struct { uint64_t a:33; uint64_t b:20; }", 8, 8 },
    { "struct { char a; uint64_t b:40; }", 8, 8 },
    { "struct { uint64_t a:40; char b:4; }", 8, 8 },
    { "struct { uint64_t a:40; uint32_t b:25; }", 16, 8 },
    { "struct { uint64_t a:40; uint32_t b:24; }", 8, 8 },
    { "struct { uint64_t a:40; uint32_t b:20; }", 8, 8 },
    { "struct { uint64_t a:40; uint32_t b:16; }", 8, 8 },
    { "struct __attribute__((packed)) { char x; uint64_t a:40; }", 6, 1 },
    { "struct __attribute__((packed)) { uint64_t a:40; uint32_t b:24; }", 8, 1 },
    { "struct { uint64_t a:64; }", 8, 8 },
  }
  for _, l in ipairs(layouts) do
    local ct = ffi.typeof(l[1])
    eq(ffi.sizeof(ct), l[2], "sizeof "..l[1])
    eq(ffi.alignof(ct), l[3], "alignof "..l[1])
  end

  -- Bitfield offsetof returns (byte offset, bit position, bit size).
  local ct = ffi.typeof("struct { uint64_t a:40; uint32_t b:25; }")
  local ofs, pos, bsz = ffi.offsetof(ct, "b")
  eq(ofs, 8, "b ofs"); eq(pos, 0, "b pos"); eq(bsz, 25, "b size")
  ct = ffi.typeof("struct { uint64_t a:40; uint32_t b:24; }")
  ofs, pos, bsz = ffi.offsetof(ct, "b")
  eq(ofs, 4, "b shared ofs"); eq(pos, 8, "b shared pos"); eq(bsz, 24, "b shared size")
  ct = ffi.typeof("struct { char a; uint64_t b:40; }")
  ofs, pos, bsz = ffi.offsetof(ct, "b")
  eq(ofs, 0, "char+u64 ofs"); eq(pos, 8, "char+u64 pos"); eq(bsz, 40, "char+u64 size")
  ct = ffi.typeof("struct { uint64_t a:33; uint32_t b:20; }")
  ofs, pos, bsz = ffi.offsetof(ct, "b")
  eq(ofs, 4, "a33+b20 ofs"); eq(pos, 1, "a33+b20 pos"); eq(bsz, 20, "a33+b20 size")
  ct = ffi.typeof("struct { uint64_t a:40; char b:4; }")
  ofs, pos, bsz = ffi.offsetof(ct, "b")
  eq(ofs, 5, "a40+b4 ofs"); eq(pos, 0, "a40+b4 pos"); eq(bsz, 4, "a40+b4 size")
end

do -- Raw byte layout checks (little-endian x86-64/ARM64).
  if ffi.abi("le") then
    local cases = {
      { "struct { uint64_t a:40; uint32_t b:8; }", 0xffffffffffULL, 0xffULL, "ffffffffffff0000" },
      { "struct { uint64_t a:40; uint64_t b:24; }", 0xffffffffffULL, 0xffffffULL, "ffffffffffffffff" },
      { "struct { uint64_t a:40; uint32_t b:24; }", 0xffffffffffULL, 0xffffffULL, "ffffffffffffffff" },
      { "struct { uint64_t a:40; uint32_t b:25; }", 0xffffffffffULL, 0x1ffffffULL, "ffffffffff000000ffffff0100000000" },
      { "struct { uint64_t a:33; uint32_t b:20; }", 0x1ffffffffULL, 0xfffffULL, "ffffffffffff1f00" },
      { "struct { uint64_t a:40; uint32_t b:16; }", 0xffffffffffULL, 0xffffULL, "ffffffffffffff00" },
      { "struct { uint32_t a:20; uint64_t b:40; }", 0xfffffULL, 0xffffffffffULL, "ffffffffffffff0f" },
    }
    for _, c in ipairs(cases) do
      local ct = ffi.typeof(c[1])
      local x = ffi.new(ct)
      x.a = c[2]; x.b = c[3]
      eq(bytes(x), c[4], "raw bytes "..c[1])
    end
  end
end

do -- Unsigned/signed 64 bit bitfields: reads, writes, boundaries, wraparound.
  ffi.cdef[[
    typedef struct { uint64_t v:40; } bf_u40;
    typedef struct { int64_t v:40; } bf_s40;
    typedef struct { uint64_t v:12; } bf_u12;
    typedef struct { int64_t v:12; } bf_s12;
    typedef struct { uint64_t v:33; } bf_u33;
    typedef struct { int64_t v:33; } bf_s33;
    typedef struct { char pad; uint64_t v:32; } bf_u32p;
    typedef struct { const uint64_t v:40; } bf_cu40;
  ]]
  local x = ffi.new("bf_u40")
  eq(type(x.v), "cdata", "u40 read type")
  eq(ffi.istype("uint64_t", x.v), true, "u40 boxed type")
  x.v = 0;           eq(x.v, 0ULL, "u40 zero")
  x.v = 1;           eq(x.v, 1ULL, "u40 one")
  x.v = 0xffffffffffULL; eq(x.v, 0xffffffffffULL, "u40 max")
  eq(tostring(x.v), "1099511627775ULL", "u40 tostring")
  x.v = -1;          eq(x.v, 0xffffffffffULL, "u40 -1 wraps max")
  x.v = ffi.new("uint64_t", 0x10000000000ULL); eq(x.v, 0ULL, "u40 wraps 2^40")
  x.v = 0xffffffffffULL
  x.v = x.v + 1;     eq(x.v, 0ULL, "u40 arithmetic wrap")
  x.v = 100; x.v = x.v * 3 + 7; eq(x.v, 307ULL, "u40 compound arithmetic")
  x.v = 0xffffffffffULL; x.v = x.v - 1; eq(x.v, 0xfffffffffeULL, "u40 sub")

  local s = ffi.new("bf_s40")
  eq(type(s.v), "cdata", "s40 read type")
  eq(ffi.istype("int64_t", s.v), true, "s40 boxed type")
  s.v = 0; eq(s.v, 0LL, "s40 zero")
  s.v = 1; eq(s.v, 1LL, "s40 one")
  s.v = -1; eq(s.v, -1LL, "s40 -1")
  s.v = 549755813887; eq(s.v, 549755813887LL, "s40 max")
  s.v = -549755813888; eq(s.v, -549755813888LL, "s40 min")
  s.v = 549755813888; eq(s.v, -549755813888LL, "s40 max+1 wraps min")
  s.v = -549755813889; eq(s.v, 549755813887LL, "s40 min-1 wraps max")
  s.v = 549755813887; s.v = s.v + 1; eq(s.v, -549755813888LL, "s40 add wrap")
  s.v = -549755813888; s.v = s.v - 1; eq(s.v, 549755813887LL, "s40 sub wrap")
  s.v = -123456; s.v = s.v * 2; eq(s.v, -246912LL, "s40 mul")
  eq(tostring(s.v), "-246912LL", "s40 tostring")

  local u12 = ffi.new("bf_u12")
  eq(type(u12.v), "number", "u12 read type")
  u12.v = 4095; eq(u12.v, 4095, "u12 max")
  u12.v = 0xfff + 1; eq(u12.v, 0, "u12 wrap")
  u12.v = -1; eq(u12.v, 4095, "u12 -1")
  local s12 = ffi.new("bf_s12")
  eq(type(s12.v), "number", "s12 read type")
  s12.v = 2047; eq(s12.v, 2047, "s12 max")
  s12.v = -2048; eq(s12.v, -2048, "s12 min")
  s12.v = 2048; eq(s12.v, -2048, "s12 max+1 wraps min")
  s12.v = -2049; eq(s12.v, 2047, "s12 min-1 wraps max")

  local u33 = ffi.new("bf_u33")
  eq(type(u33.v), "cdata", "u33 read type")
  u33.v = 0x1ffffffffULL; eq(u33.v, 0x1ffffffffULL, "u33 max")
  u33.v = -1; eq(u33.v, 0x1ffffffffULL, "u33 -1")
  local s33 = ffi.new("bf_s33")
  eq(type(s33.v), "cdata", "s33 read type")
  s33.v = 0xffffffff; eq(s33.v, 0xffffffffLL, "s33 max")
  s33.v = -0x100000000; eq(s33.v, -0x100000000LL, "s33 min")
  s33.v = 0x100000000; eq(s33.v, -0x100000000LL, "s33 max+1 wraps min")
  s33.v = -0x100000001; eq(s33.v, 0xffffffffLL, "s33 min-1 wraps max")
  s33.v = 0x80000000; eq(s33.v, 0x80000000LL, "s33 positive high bit 31")

  local u32p = ffi.new("bf_u32p")
  eq(type(u32p.v), "number", "u32 pos read type")
  u32p.v = 0xffffffff; eq(u32p.v, 0xffffffff, "u32 max number")
  u32p.pad = 0x5a
  eq(bytes(u32p), "5affffffff000000", "u32 pos raw bytes")
  eq(u32p.pad, 0x5a, "u32 pos preserves pad")

  local c = ffi.new("bf_cu40", { v = 123 })
  eq(c.v, 123ULL, "const bitfield read")
  local ok = pcall(function() c.v = 1 end)
  eq(ok, false, "const bitfield write rejected")
end

do -- Arrays, pointers, constructors, ffi.copy and ffi.cast.
  ffi.cdef[[
    typedef struct { uint64_t a:40; int64_t b:40; uint32_t c:8; } bf_mix_t;
  ]]
  local ct = ffi.typeof("bf_mix_t")
  eq(ffi.sizeof(ct), 16, "mix sizeof")
  local x = ffi.new(ct, { a = 123, b = -5, c = 7 })
  eq(x.a, 123ULL, "named init a"); eq(x.b, -5LL, "named init b"); eq(x.c, 7, "named init c")
  local y = ffi.new(ct, 1000, -2000, 3)
  eq(y.a, 1000ULL, "positional init a"); eq(y.b, -2000LL, "pos init b"); eq(y.c, 3, "pos init c")
  y.a = y.a + 1; y.b = y.b - 1; y.c = y.c + 1
  eq(y.a, 1001ULL, "post init a"); eq(y.b, -2001LL, "post init b"); eq(y.c, 4, "post init c")

  local arr = ffi.new("bf_mix_t[3]")
  arr[0].a = 0xffffffffffULL; arr[0].b = -549755813888
  arr[1].a = 42; arr[1].b = 43
  arr[2].c = 255
  eq(arr[0].a, 0xffffffffffULL, "array 0 a")
  eq(arr[0].b, -549755813888LL, "array 0 b")
  eq(arr[1].a, 42ULL, "array 1 a")
  eq(arr[2].c, 255, "array 2 c")

  local p = ffi.cast("bf_mix_t*", arr)
  p[1].a = 555
  p[1].b = -666
  eq(arr[1].a, 555ULL, "ptr write a"); eq(arr[1].b, -666LL, "ptr write b")
  eq(p[0].a, 0xffffffffffULL, "ptr read a")

  -- ffi.copy and reinterpretation through a byte buffer.
  local buf = ffi.new("uint8_t[16]")
  ffi.copy(buf, y, ffi.sizeof(ct))
  local z = ffi.cast("bf_mix_t*", buf)[0]
  eq(z.a, 1001ULL, "copy a"); eq(z.b, -2001LL, "copy b"); eq(z.c, 4, "copy c")
  ffi.copy(y, buf, ffi.sizeof(ct))
  eq(y.a, 1001ULL, "copy back a")

  -- Nested structs and arrays of structs with bitfields.
  ffi.cdef[[
    typedef struct { bf_mix_t m; char tail; } bf_nest_t;
  ]]
  local nct = ffi.typeof("bf_nest_t")
  eq(ffi.sizeof(nct), 24, "nested sizeof")
  local n = ffi.new(nct)
  n.m.a = 0x123456789ULL; n.m.b = -999; n.m.c = 17; n.tail = 0x22
  eq(n.m.a, 0x123456789ULL, "nested a"); eq(n.m.b, -999LL, "nested b")
  eq(n.m.c, 17, "nested c"); eq(n.tail, 0x22, "nested tail")
end

do -- Packed bitfields: overhanging container must not clobber neighbours.
  local ct = ffi.typeof("struct __attribute__((packed)) { char x; uint64_t a:40; }")
  eq(ffi.sizeof(ct), 6, "packed overhang sizeof")
  eq(ffi.alignof(ct), 1, "packed overhang alignof")
  local arr = ffi.new("struct __attribute__((packed)) { char x; uint64_t a:40; }[2]")
  arr[0].x = 0x12; arr[0].a = 0xabcde
  arr[1].x = 0x34; arr[1].a = 0x123456789aULL
  eq(arr[0].x, 0x12, "packed 0 x")
  eq(arr[0].a, 0xabcdeULL, "packed 0 a")
  eq(arr[1].x, 0x34, "packed 1 x")
  eq(arr[1].a, 0x123456789aULL, "packed 1 a")
  if ffi.abi("le") then
    eq(bytes(arr[0]), "12debc0a0000", "packed 0 bytes")
    eq(bytes(arr[1]), "349a78563412", "packed 1 bytes")
  end
  -- Packed fields crossing a container boundary remain explicitly NYI.
  local pct = ffi.typeof("struct __attribute__((packed)) { char a:4; char b:8; }")
  local px = ffi.new(pct)
  px.a = 1
  local ok, err = pcall(function() px.b = 2 end)
  eq(ok, false, "packed crossing rejected at access")
  if ok or not tostring(err):find("packed bit fields", 1, true) then
    fail("unexpected packed crossing error: "..tostring(err))
  end
end

print("ffi_bitfield64: OK")
