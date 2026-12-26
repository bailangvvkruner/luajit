-- Self-contained -jv trace-abort verification for packed bitfields (F-03).
-- Safe to run with default JIT or -joff; the trace assertions only run when
-- the JIT is enabled and the jit.v module is available.
local ffi = require("ffi")

local dir = arg[0] and arg[0]:match("^(.*)/[^/]+$") or "."
local oldpath = package.path
package.path = dir.."/../../src/?.lua;"..oldpath

local okjit, jit = pcall(require, "jit")
local jit_on = okjit and jit.status()
local okjv, jv = pcall(require, "jit.v")

ffi.cdef[[
typedef struct __attribute__((packed)) {
  uint8_t x;
  uint64_t a:40;
} fixbfjv_over_t;
typedef struct __attribute__((packed)) {
  uint8_t a:4;
  uint8_t b:8;
} fixbfjv_cross_t;
]]

local function rmw_over(x, n)
  for i = 1, n do
    x.a = x.a + 1
    x.x = x.x + 1
  end
end

local function access_cross(x)
  local sum = 0
  for i = 1, 100 do
    x.a = x.a + 1
    sum = sum + x.a
  end
  return sum
end

local function touch_cross(x)
  for i = 1, 2 do
    if i == 2 then return x.b end
    x.a = x.a + 1
  end
end

local function do_semantics()
  local p = ffi.new("fixbfjv_over_t")
  p.x = 250
  p.a = 0xabcdef0000ULL
  rmw_over(p, 200)
  assert(p.a == 0xabcdef00c8ULL, "overhang jv a")
  assert(p.x == (250 + 200) % 256, "overhang jv x")
  local c = ffi.new("fixbfjv_cross_t")
  local s = access_cross(c)
  local exp = 0
  for i = 1, 100 do exp = exp + (i % 16) end
  assert(s == exp and c.a == 4, "cross valid field loop")
  -- The crossing field must still abort to interpreter and raise its error.
  local ok, err = pcall(function() c.b = 7 end)
  assert(not ok and tostring(err):find("packed bit fields", 1, true),
         "crossing field error: "..tostring(err))
end

if jit_on and okjv then
  local tmp = os.tmpname()
  jv.start(tmp)
  do_semantics()
  -- Force an immediate trace attempt that records the crossing container
  -- access, so crec_index_bf must abort with bad argument type before any
  -- shift/load is emitted; the interpreter then raises the consistent error.
  if jit.opt then jit.opt.start("hotloop=1") end
  local c = ffi.new("fixbfjv_cross_t")
  for _ = 1, 3 do
    local ok, err = pcall(touch_cross, c)
    assert(not ok and tostring(err):find("packed bit fields", 1, true),
           "hot crossing field error: "..tostring(err))
  end
  jv.off()
  local f = assert(io.open(tmp, "r"))
  local text = f:read("*a") or ""
  f:close()
  os.remove(tmp)
  if not text:find("TRACE", 1, true) or
     not text:find("bad argument type", 1, true) then
    error("expected packed bitfield trace abort in -jv output, got:\n"..text)
  end
  assert(text:find("bad argument type at", 1, true),
         "expected crossing/overhang bad argument type abort in -jv output:\n"..text)
  -- Also verify the hot overhang loop really runs correctly after abort.
  local p = ffi.new("fixbfjv_over_t")
  p.x = 1; p.a = 1
  rmw_over(p, 500)
  assert(p.a == 501 and p.x == (1 + 500) % 256, "post-abort overhang rmw")
else
  do_semantics()
end

package.path = oldpath
print("fix_ffi_bitfield_jv: OK")
