-- XI-SSA preload/serialization tooling tests (canonical blob + fingerprint).
local xi = require("jit.xi")
local bit = require("bit")

local function fmt(v)
  if type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end

local function sameval(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) == "number" and a ~= a and b ~= b then return true end
  return a == b
end

local function eq(a, b, msg)
  if not sameval(a, b) then
    error(tostring(msg or "eq") .. ": " .. fmt(a) .. " ~= " .. fmt(b), 2)
  end
end

local function pack(...)
  return { n = select("#", ...), ... }
end

local function samepack(pa, pb, msg)
  eq(pa.n, pb.n, tostring(msg or "samepack") .. " result count")
  for i = 1, pa.n do
    if not sameval(pa[i], pb[i]) then
      error(tostring(msg or "samepack") .. " result[" .. i .. "]: " ..
        fmt(pa[i]) .. " ~= " .. fmt(pb[i]), 2)
    end
  end
end

local function pcall_same(f, w, ...)
  local a = pack(pcall(f, ...))
  local b = pack(pcall(w, ...))
  eq(a[1], b[1], "pcall status")
  if a[1] then
    local pa = { n = a.n - 1 }
    local pb = { n = b.n - 1 }
    for i = 2, a.n do pa[i - 1] = a[i] end
    for i = 2, b.n do pb[i - 1] = b[i] end
    samepack(pa, pb, "pcall results")
  else
    eq(a[2], b[2], "pcall error message")
  end
end

local function fresh(code)
  local chunk = assert(loadstring(code))
  return chunk()
end

local function u32le(v)
  local b = {}
  for i = 0, 3 do
    b[#b+1] = string.char(bit.band(bit.rshift(v, i*8), 0xff))
  end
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
  eq(blob:sub(1, 4), "XIB1", "blob magic before fix_crc")
  local payload = blob:sub(49)
  return put_u32(blob, 16, crc32(payload))
end

local function expect_reject(f, blob, name)
  local ok, err = xi.preload(f, blob)
  eq(ok, nil, name .. ": expected rejection")
  eq(type(err), "string", name .. ": missing error string")
  return err
end

local function expect_reject_contains(f, blob, needle, name)
  local err = expect_reject(f, blob, name)
  if not string.find(err, needle, 1, true) then
    error(name .. ": expected error containing " .. fmt(needle) ..
          ", got " .. fmt(err), 2)
  end
  return err
end

local function stats_zero(msg)
  local st = xi.stats()
  eq(st.compiled, 0, msg .. " compiled")
  eq(st.rejected, 0, msg .. " rejected")
  eq(st.fallbacks, 0, msg .. " fallbacks")
  eq(st.executed, 0, msg .. " executed")
  eq(st.xi_insns, 0, msg .. " xi_insns")
  eq(st.reused, 0, msg .. " reused")
  eq(st.midfallbacks, 0, msg .. " midfallbacks")
  eq(st.deopts, 0, msg .. " deopts")
end

eq(type(xi), "table")
eq(type(xi.dump), "function", "xi.dump missing")
eq(type(xi.preload), "function", "xi.preload missing")
eq(xi._verify_selftest(), true, "verifier selftest")

-- 1. Deterministic canonical blobs and zero M2 stats side effects.
do
  local code = "return function(a, b) return a + b * 2 end"
  local f1, f2 = fresh(code), fresh(code)
  xi.statsreset()
  local b1, err1 = xi.dump(f1)
  assert(b1, tostring(err1))
  eq(type(b1), "string")
  eq(b1:sub(1, 4), "XIB1", "blob magic")
  eq(#b1 >= 48, true, "blob header size")
  eq(get_u32(b1, 4), 2, "blob format")
  eq(get_u32(b1, 8), 4, "blob LXIR version")
  eq(get_u32(b1, 36), 0, "blob flags")
  local b2 = assert(xi.dump(f2))
  eq(b1, b2, "deterministic blob across fresh protos")
  eq(assert(xi.dump(f1)), b1, "deterministic repeated dump")
  stats_zero("dump")

  local f3 = fresh(code)
  eq(xi.preload(f3, b1), true, "preload fresh proto")
  stats_zero("preload")
  eq(assert(xi.dump(f3)), b1, "dump after preload")
  local w = assert(xi.compile(f3))
  eq(w(2, 3), 8, "preloaded wrapper result")
  local st = xi.stats()
  eq(st.compiled, 1, "compile after preload compiled")
  eq(st.reused, 1, "compile after preload reused")
  eq(st.executed, 1, "compile after preload executed")
  eq(st.fallbacks, 0, "compile after preload fallback")
  eq(xi.preload(f3, b1), true, "idempotent preload same blob")
  local other = assert(xi.dump(fresh("return function(a) return a + 1 end")))
  local ok, err = xi.preload(f3, other)
  eq(ok, nil, "preload different blob on attached proto")
  eq(type(err), "string")
  eq(w(4, 5), 14, "attached proto still works")
end

-- 2. Roundtrip across M2 op families (numbers, branches, RETN, tables,
-- strings, upvalues, calls, loops).
do
  local cases = {
    { "arith", [[
      return function(a, b)
        local x = a + b
        local y = a * b - x
        if a < b then y = y + 1 else y = y - 1 end
        return y, a == b
      end
    ]], { {2, 3}, {-4, 5}, {0, 0}, {1.5, -2.5} } },
    { "tables", [[
      return function(a)
        local t = {x = 1, y = 2}
        t.x = a
        t.z = t.x + t.y
        local u = {10, 20, 30}
        u[2] = a
        return t.x, t.z, u[1] + u[2] + u[3]
      end
    ]], { {7}, {-2.5}, {0} } },
    { "strings", [[
      return function(a)
        if a == "x" then return 1 end
        if a == "y" then return 2 end
        return 3
      end
    ]], { {"x"}, {"y"}, {"z"}, {""} } },
    { "loop", [[
      return function(n, acc)
        local i = 1
        while i <= n do
          acc = acc + i
          i = i + 1
        end
        return acc
      end
    ]], { {0, 10}, {1, 0}, {10, 0}, {100, 7} } },
    { "retn", [[
      return function(a, b, c) return a + b, a - c, a * b * c end
    ]], { {1, 2, 3}, {0, 0, 0}, {-1, 2, -3} } },
    { "call", [[
      return function(f, a) return (f(a, 3)) end
    ]], { {function(x, y) return x + y end, 4},
          {function(x, y) return x * y end, 5} } },
  }
  for _, c in ipairs(cases) do
    local name, code, vectors = c[1], c[2], c[3]
    local f = fresh(code)
    local blob = assert(xi.dump(f))
    local g = fresh(code)
    eq(xi.preload(g, blob), true, name .. " preload")
    local w = assert(xi.compile(g), name .. " compile")
    for i, v in ipairs(vectors) do
      pcall_same(f, g, v[1], v[2], v[3])
      pcall_same(f, w, v[1], v[2], v[3])
    end
  end
end

do
  local facsrc = [[
    return function(v)
      local function get() return v end
      return get
    end
  ]]
  local get1 = assert(loadstring(facsrc))()(41)
  local blob = assert(xi.dump(get1))
  local get2 = assert(loadstring(facsrc))()(99)
  eq(xi.preload(get2, blob), true, "upvalue preload")
  local w = assert(xi.compile(get2))
  eq(w(), 99, "upvalue value comes from live closure")
  eq(get1(), 41, "original closure untouched")
end

-- 3. Prototype fingerprint/metadata binding: same shape with different
-- numeric/string/table constants and different layout must reject.
do
  local base = "return function(a) return a + %s end"
  local f1 = fresh(string.format(base, "1"))
  local f2 = fresh(string.format(base, "2"))
  local b1 = assert(xi.dump(f1))
  expect_reject_contains(f2, b1, "fingerprint", "different numeric constant")
  local w2 = assert(xi.compile(f2))
  eq(w2(5), 7, "rejected preload leaves proto clean")

  local s1 = fresh("return function(a) if a == 'x' then return 1 end return 0 end")
  local s2 = fresh("return function(a) if a == 'y' then return 1 end return 0 end")
  local sb = assert(xi.dump(s1))
  expect_reject_contains(s2, sb, "fingerprint", "different string constant")

  local t1 = fresh("return function(a) local t = {1, 2} t[1] = a return t[1] + t[2] end")
  local t2 = fresh("return function(a) local t = {3, 4} t[1] = a return t[1] + t[2] end")
  local tb = assert(xi.dump(t1))
  expect_reject_contains(t2, tb, "fingerprint", "different table template")

  local p1 = fresh("return function(a) return a end")
  local p2 = fresh("return function(a, b) return a end")
  local pb = assert(xi.dump(p1))
  local err = expect_reject(p2, pb, "different parameter layout")
  eq(type(err), "string")

  local bc1 = fresh("return function(a) return a end")
  local bc2 = fresh("return function(a) local x = a return x end")
  local bcb = assert(xi.dump(bc1))
  expect_reject(bc2, bcb, "different bytecode size")

  -- Canonical table-content binding: layout/capacity independent and
  -- self-marker/cyclic template safe.
  do
    local code = "return function(a) local t = {1, 2, 3}; t[1] = a; return t[1] end"
    local f = fresh(code)
    local b = assert(xi.dump(f))
    local gd = assert(loadstring(string.dump(f)))
    local gdet = assert(loadstring(string.dump(f, "d")))
    eq(xi.preload(gd, b), true, "array3 default string.dump preload")
    eq(xi.preload(gdet, b), true, "array3 deterministic string.dump preload")
    local w = assert(xi.compile(gdet))
    eq(w(9), 9, "array3 deterministic preload execution")
  end
  do
    local code = "return function(a) local t = {x = 1, y = 2}; t.x = a; return t.x + t.y end"
    local f = fresh(code)
    local b = assert(xi.dump(f))
    local okutil, jutil = pcall(require, "jit.util")
    local tmpl
    if okutil and jutil and jutil.funck then
      local info = jutil.funcinfo(f)
      for i = 0, info.gcconsts - 1 do
        local v = jutil.funck(f, -(i + 1))
        if type(v) == "table" then tmpl = v break end
      end
    end
    if tmpl then
      tmpl.z = 3
      tmpl.z = nil
      local b2 = assert(xi.dump(f))
      eq(b2, b, "content-preserving template capacity mutation stable")
      local g = fresh(code)
      eq(xi.preload(g, b2), true, "mutated-capacity template preload")
    end
  end
  do
    local code = [[return function(a)
      local t = {a = nil, b = nil, c = nil, d = nil}
      t.a = a
      return t.a
    end]]
    local f = fresh(code)
    local b = assert(xi.dump(f))
    local g = fresh(code)
    eq(xi.preload(g, b), true, "self-marker template preload")
    local w = assert(xi.compile(g))
    eq(w(7), 7, "self-marker template execution")
    local b2 = assert(xi.dump(g))
    eq(b2, b, "self-marker template dump stable")
  end

  -- Provenance: a structurally valid forged payload must be rejected unless
  -- it equals the compiler lowering for this prototype (line metadata aside).
  do
    local code = "return function(a) if a then return 1 else return 2 end end"
    local f = fresh(code)
    local b = assert(xi.dump(f))
    local nb = get_u32(b, 48 + 4)
    local ni = get_u32(b, 48 + 8)
    local np = get_u32(b, 48 + 12)
    local na = get_u32(b, 48 + 16)
    local npr = get_u32(b, 48 + 20)
    local nc = get_u32(b, 48 + 24)
    local ioff = 48 + 44 + nb * 44
    local coff = 44 + nb * 44 + ni * 28 + np * 16 + na * 4 + npr * 4
    local nums = {}
    for i = 0, nc - 1 do
      if get_u32(b, 48 + coff + i * 16) == 3 then nums[#nums + 1] = i end
    end
    eq(#nums >= 2, true, "found two numeric constants for provenance test")
    local found = false
    for i = 0, ni - 1 do
      local io = ioff + i * 28
      if get_u32(b, io) == 1 and get_u32(b, io + 20) ~= 0 then
        local cur = get_u32(b, io + 16)
        local alt = (cur == nums[1]) and nums[2] or nums[1]
        if cur == nums[1] or cur == nums[2] then
          local m = fix_crc(put_u32(b, io + 16, alt))
          expect_reject_contains(fresh(code), m,
            "does not match prototype lowering", "forged CONST imm")
          found = true
          break
        end
      end
    end
    eq(found, true, "found CONST instruction for provenance test")
    local g = fresh(code)
    local mline = fix_crc(put_u32(b, ioff + 24, 0x7fffffff))
    eq(xi.preload(g, mline), true, "line metadata mutation accepted")
    local w = assert(xi.compile(g))
    eq(w(true), 1, "line metadata preload execution")
  end

  -- JIT-patched bytecode normalization: dumping an already-compiled sidecar
  -- after a hot loop patched BC_LOOP/BC_JLOOP remains stable.
  do
    local code = [[return function(n)
      local i = 0
      local s = 0
      while i < n do i = i + 1; s = s + i end
      return s
    end]]
    local f = fresh(code)
    local b = assert(xi.dump(f))
    local w = assert(xi.compile(f))
    eq(w(10), 55, "loop precompile result")
    local okjit, jit = pcall(require, "jit")
    if okjit and jit and jit.status then
      local on = jit.status()
      if on then
        for i = 1, 500 do f(50) end
      end
    end
    local b2 = assert(xi.dump(f))
    eq(b2, b, "JIT-patched prototype dump stable")
    local g = fresh(code)
    eq(xi.preload(g, b2), true, "JIT-patched blob preload fresh")
    local wg = assert(xi.compile(g))
    eq(wg(10), 55, "JIT-patched blob execution")
  end
end

-- 4. Corrupt/truncated/malformed blob rejection without attaching anything.
do
  local code = "return function(a) return a + 1 end"
  local src = fresh(code)
  local blob = assert(xi.dump(src))

  local f = fresh(code)
  expect_reject_contains(f, "", "truncated", "empty blob")
  expect_reject_contains(f, blob:sub(1, 10), "truncated", "short header")
  expect_reject_contains(f, blob:sub(1, 47), "truncated", "47-byte header")
  expect_reject_contains(f, blob:sub(1, #blob-1), "length", "truncated payload")
  expect_reject_contains(f, blob .. "\0", "length", "trailing byte")
  expect_reject_contains(f, "\0" .. blob:sub(2), "magic", "bad magic")
  expect_reject_contains(f, put_u32(blob, 4, 1), "format", "bad format")
  expect_reject_contains(f, put_u32(blob, 4, 3), "format", "bad format 3")
  expect_reject_contains(f, put_u32(blob, 8, 99), "version", "bad version")
  expect_reject_contains(f, put_u32(blob, 12, get_u32(blob, 12)+1),
                         "length", "bad payload length")
  expect_reject_contains(f, put_u32(blob, 16, get_u32(blob, 16)+1),
                         "checksum", "bad checksum")
  expect_reject_contains(f, put_u32(blob, 36, 1), "flags", "bad flags")
  expect_reject_contains(f, put_u32(blob, 20, get_u32(blob, 20)+1),
                         "metadata", "bad proto_sizebc")
  expect_reject_contains(f, put_u32(blob, 24, get_u32(blob, 24)+1),
                         "metadata", "bad proto_sizekgc")
  expect_reject_contains(f, put_u32(blob, 28, get_u32(blob, 28)+1),
                         "metadata", "bad numparams")
  expect_reject_contains(f, put_u32(blob, 32, get_u32(blob, 32)+1),
                         "metadata", "bad framesize")
  expect_reject_contains(f, put_u32(blob, 40, get_u32(blob, 40)+1),
                         "fingerprint", "bad proto hash")

  -- Payload-level mutations with a valid CRC.
  local function mutated_payload(off, val)
    local b = put_u32(blob, 48 + off, val)
    return fix_crc(b)
  end
  expect_reject_contains(f, mutated_payload(4, 0), "limits", "zero blocks")
  expect_reject_contains(f, mutated_payload(4, 0xffffffff), "limits",
                         "huge block count")
  expect_reject_contains(f, mutated_payload(8, get_u32(blob, 48+8)+1),
                         "layout", "ninsns count mismatch")
  expect_reject_contains(f, mutated_payload(0, 999), "entry",
                         "bad entry block")

  -- Constant tag is validated before generic verification. Locate the
  -- constant array from counts and payload layout.
  local nb = get_u32(blob, 48+4)
  local ni = get_u32(blob, 48+8)
  local np = get_u32(blob, 48+12)
  local na = get_u32(blob, 48+16)
  local npr = get_u32(blob, 48+20)
  local nc = get_u32(blob, 48+24)
  eq(nc >= 1, true, "expected at least one constant")
  local coff = 44 + nb*44 + ni*28 + np*16 + na*4 + npr*4
  local badconst = put_u32(blob, 48 + coff, 99)
  expect_reject_contains(f, fix_crc(badconst), "constant", "bad constant tag")

  -- No failed preload may leave a sidecar attached.
  local w = assert(xi.compile(f))
  eq(w(10), 11, "clean compile after all rejects")
end

-- 5. Invalid API arguments.
do
  local code = "return function(a) return a + 1 end"
  local f = fresh(code)
  local blob = assert(xi.dump(f))
  local function bad_dump(...)
    local ok, err = xi.dump(...)
    eq(ok, nil, "dump bad arg")
    eq(type(err), "string", "dump bad arg error")
  end
  bad_dump()
  bad_dump(1)
  bad_dump(print)
  bad_dump(fresh("return function(...) return ... end"))
  bad_dump(fresh("return function() return _G end"))
  local function bad_preload(...)
    local ok, err = xi.preload(...)
    eq(ok, nil, "preload bad arg")
    eq(type(err), "string", "preload bad arg error")
  end
  bad_preload()
  bad_preload(f)
  bad_preload(f, 1)
  bad_preload(f, {})
  bad_preload(1, blob)
  bad_preload(print, blob)
end

-- 6. Entry guard/fallback behavior and string.dump interaction.
do
  local code = "return function(a, b) return a + b end"
  local f = fresh(code)
  local blob = assert(xi.dump(f))
  local g = fresh(code)
  eq(xi.preload(g, blob), true)
  xi.statsreset()
  local w = assert(xi.compile(g))
  eq(w(2, 3), 5)
  local st = xi.stats()
  eq(st.executed, 1)
  eq(st.fallbacks, 0)
  pcall_same(f, w, "x", 1)
  pcall_same(f, w, nil, 1)
  st = xi.stats()
  eq(st.fallbacks, 2, "entry fallbacks counted")

  local h = fresh(code)
  local h2 = assert(loadstring(string.dump(h)))
  local hb = assert(xi.dump(h))
  eq(xi.preload(h2, hb), true, "preload after string.dump")
  local wh = assert(xi.compile(h2))
  eq(wh(6, 7), 13, "string.dump preload result")

  local tcode = "return function(a) local t = {1, 2} t[1] = a return t[1] + t[2] end"
  local t1 = fresh(tcode)
  local t2 = assert(loadstring(string.dump(t1)))
  local tb = assert(xi.dump(t1))
  eq(xi.preload(t2, tb), true, "table template after string.dump")
  local wt = assert(xi.compile(t2))
  eq(wt(5), 7, "table template string.dump result")
end

-- 7. GC/lifecycle stress: fresh protos, dumps, preloads and wrappers.
do
  local code = [[
    return function(a, b)
      local t = {x = a, y = b}
      t.z = t.x * t.y + 1
      if t.z > 10 then t.z = t.z - 3 end
      return t.z, t.x + t.y
    end
  ]]
  local f = fresh(code)
  local blob = assert(xi.dump(f))
  for i = 1, 120 do
    local g = fresh(code)
    eq(xi.preload(g, blob), true, "stress preload " .. i)
    local w = assert(xi.compile(g))
    pcall_same(f, w, i, i + 1)
    if i % 10 == 0 then collectgarbage("collect") end
  end
  collectgarbage("collect")
  eq(xi._verify_selftest(), true, "selftest after stress")
end

print("XI SSA PRELOAD TESTS PASSED")
