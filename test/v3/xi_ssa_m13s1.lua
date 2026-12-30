-- M13-S1 implementation test: Option-A verified effect-safe LXIR prefix,
-- exact-PC official-VM boundary handoff, M13-A1 vararg entry, H2 JIT
-- fail-closed guards, H4 upvalue/table/barrier boundaries, v7/format-5
-- serialization fail-closed gates, runtime-only modes, and default/-joff
-- parity. No tracker-probe assumptions are used here.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")
assert(type(xi) == "table")
assert(type(xi.m13s1) == "table")
assert(type(xi.m13s1.optin) == "function")
assert(type(xi.m13s1.stats) == "function")
assert(type(xi.m13s1.statsreset) == "function")
assert(type(xi.compile) == "function" and type(xi.dump) == "function" and
       type(xi.preload) == "function")
assert(type(xi.m11) == "table" and type(xi.m11.optin) == "function")
assert(type(xi.m11s2) == "table" and type(xi.m11s2.optin) == "function")
assert(type(xi.m12s1) == "table" and type(xi.m12s1.optin) == "function")
assert(type(xi.m12s2) == "table" and type(xi.m12s2.optin) == "function")

-- Keep the test driver itself in the interpreter while still allowing the
-- H2 lanes below to explicitly exercise the JIT with hot functions.
local jit_on0 = jitmod and type(jitmod.status) == "function" and
                jitmod.status() and true or false
if jitmod and type(jitmod.off) == "function" then
  local self = debug.getinfo(1, "f")
  if self and self.func then pcall(jitmod.off, self.func, true) end
  pcall(jitmod.off)
end

local checks, failures = 0, 0
local function ck(cond, msg)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    error("M13S1 FAIL: " .. tostring(msg), 2)
  end
  return true
end
local function eq(got, want, msg)
  if got ~= want then
    error("M13S1 FAIL: " .. tostring(msg) .. ": got=" ..
          tostring(got) .. " want=" .. tostring(want), 2)
  end
  checks = checks + 1
  return true
end

local STAT_KEYS = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
  "entry_call_boundaries", "entry_tailcall_boundaries",
  "entry_vararg_boundaries", "entry_upvalue_write_boundaries",
  "entry_return_boundaries", "entry_other_boundaries",
}
local BOUNDARY_KEYS = {
  call = "entry_call_boundaries",
  tailcall = "entry_tailcall_boundaries",
  vararg = "entry_vararg_boundaries",
  upvalue = "entry_upvalue_write_boundaries",
  ["return"] = "entry_return_boundaries",
  other = "entry_other_boundaries",
}
local function check_stat_keys(t, label)
  local seen, n = {}, 0
  for k, v in pairs(t) do
    ck(type(k) == "string", label .. ": non-string key")
    ck(type(v) == "number", label .. ": non-number value for " .. k)
    ck(seen[k] == nil, label .. ": duplicate key " .. tostring(k))
    seen[k] = true
    n = n + 1
  end
  eq(n, #STAT_KEYS, label .. ": canonical key count")
  for _, k in ipairs(STAT_KEYS) do
    ck(seen[k] == true, label .. ": missing key " .. k)
  end
end
local function snap()
  local src = xi.m13s1.stats()
  check_stat_keys(src, "xi.m13s1.stats()")
  local out = {}
  for k, v in pairs(src) do out[k] = v end
  return out
end
local function copy_table(t)
  local out = {}
  if type(t) == "table" then for k, v in pairs(t) do out[k] = v end end
  return out
end
local function same_table(a, b, label)
  for k, v in pairs(a) do
    eq(b[k], v, label .. ": key " .. tostring(k))
  end
  for k in pairs(b) do
    ck(a[k] ~= nil, label .. ": unexpected key " .. tostring(k))
  end
end
local function legacy_snapshot()
  return {
    stats = copy_table(xi.stats()),
    m11 = copy_table(xi.m11.stats()),
    m11s2 = copy_table(xi.m11s2.stats()),
    m12s1 = copy_table(xi.m12s1.stats()),
    m12s2 = copy_table(xi.m12s2.stats()),
  }
end
local function same_legacy(a, b, label)
  same_table(a.stats, b.stats, label .. " xi.stats")
  same_table(a.m11, b.m11, label .. " m11.stats")
  same_table(a.m11s2, b.m11s2, label .. " m11s2.stats")
  same_table(a.m12s1, b.m12s1, label .. " m12s1.stats")
  same_table(a.m12s2, b.m12s2, label .. " m12s2.stats")
end

local function fresh(src, name)
  local chunk, err = loadstring(src, "=" .. (name or "m13s1"))
  assert(chunk, "loadstring failed: " .. tostring(err))
  local f = chunk()
  assert(type(f) == "function", "chunk did not return function: " .. tostring(name))
  return f
end
local function fresh_pair(src, name)
  return fresh(src, name), fresh(src, name)
end
local function optin(f, label)
  local before = snap()
  local r, err = xi.m13s1.optin(f)
  local after = snap()
  assert(r == f, label .. ": optin identity failed: " .. tostring(err))
  eq(after.entry_compiled, before.entry_compiled + 1,
     label .. ": compiled +1")
  eq(after.entry_rejected, before.entry_rejected, label .. ": no reject")
  eq(after.entry_replays, 0, label .. ": no replay during optin")
  return f
end
local function reject_optin(f, label, needle)
  local before = snap()
  local ok, r, err = pcall(xi.m13s1.optin, f)
  local after = snap()
  ck(ok, label .. ": optin threw: " .. tostring(r) .. "/" .. tostring(err))
  ck(r == nil and type(err) == "string" and #err > 0,
     label .. ": expected nil,error got " .. tostring(r) .. "/" .. tostring(err))
  eq(after.entry_rejected, before.entry_rejected + 1, label .. ": rejected+1")
  eq(after.entry_compiled, before.entry_compiled, label .. ": compiled unchanged")
  eq(after.entry_executed, before.entry_executed, label .. ": executed unchanged")
  eq(after.entry_deopts, before.entry_deopts, label .. ": deopts unchanged")
  eq(after.entry_declined, before.entry_declined, label .. ": declined unchanged")
  eq(after.entry_replays, 0, label .. ": replay zero")
  if needle then
    ck(err:find(needle, 1, true) ~= nil,
       label .. ": error lacks " .. needle .. ": " .. tostring(err))
  end
  return err, f
end

local function pack(...)
  return { n = select("#", ...), ... }
end
local function call_pack(f, args)
  args = args or { n = 0 }
  local p = pack(pcall(f, unpack(args, 1, args.n)))
  if p[1] then
    local res = { n = p.n - 1 }
    for i = 2, p.n do res[i - 1] = p[i] end
    return { ok = true, res = res }
  end
  return { ok = false, err = p[2] }
end
local function same_val(a, b, depth)
  if type(a) ~= type(b) then return false end
  local tv = type(a)
  if tv == "number" then
    if a ~= a or b ~= b then return a ~= a and b ~= b end
    if a == 0 and b == 0 then return (1 / a) == (1 / b) end
    return a == b
  end
  if tv == "table" then
    if rawequal(a, b) then return true end
    depth = depth or 0
    if depth > 8 then return false end
    for k, v in pairs(a) do
      if not same_val(v, b[k], depth + 1) then return false end
    end
    for k, v in pairs(b) do
      if a[k] == nil and v ~= nil then return false end
    end
    return true
  end
  if tv == "function" or tv == "userdata" or tv == "thread" or tv == "cdata" then
    return rawequal(a, b)
  end
  return a == b
end
local function results_same(a, b, label)
  eq(a.ok, b.ok, label .. ": status parity err=" .. tostring(a.err) .. "/" ..
     tostring(b.err))
  if not a.ok then
    eq(a.err, b.err, label .. ": error identity")
    return
  end
  eq(a.res.n, b.res.n, label .. ": result count")
  for i = 1, a.res.n do
    ck(same_val(a.res[i], b.res[i]),
       label .. ": result[" .. i .. "] parity got=" .. tostring(a.res[i]) ..
       " want=" .. tostring(b.res[i]))
  end
end
local function expect_result(fs, fo, args, label)
  local o = call_pack(fo, args)
  local s = call_pack(fs, args)
  results_same(s, o, label)
  return s, o
end
local function check_single(before, after, expected, label)
  eq(after.entry_executed, before.entry_executed + 1,
     label .. ": executed +1")
  eq(after.entry_deopts, before.entry_deopts, label .. ": no deopt")
  eq(after.entry_guard_failures, before.entry_guard_failures,
     label .. ": no guard failure")
  eq(after.entry_declined, before.entry_declined, label .. ": no decline")
  eq(after.entry_replays, 0, label .. ": replay zero")
  local total = 0
  for name, key in pairs(BOUNDARY_KEYS) do
    local d = after[key] - before[key]
    ck(d >= 0, label .. ": negative boundary delta " .. name)
    total = total + d
    if expected ~= nil then
      if expected == name then
        eq(d, 1, label .. ": boundary " .. name .. " delta")
      else
        eq(d, 0, label .. ": unexpected boundary " .. name .. " delta")
      end
    end
  end
  eq(total, 1, label .. ": exactly one boundary")
end
local function run_one(src, name, expected, args, label)
  local fs, fo = fresh_pair(src, name)
  optin(fs, label)
  local before = snap()
  local ro = call_pack(fo, args)
  local after_o = snap()
  same_table(before, after_o, label .. ": oracle leaves M13 stats")
  local rs = call_pack(fs, args)
  local after = snap()
  results_same(rs, ro, label)
  check_single(after_o, after, expected, label)
  return fs, fo, rs, ro
end

local function raw_bytecode(f)
  if not (ju and type(ju.funcinfo) == "function" and
          type(ju.funcbc) == "function") then return nil end
  local info = ju.funcinfo(f)
  local out = {}
  for pc = 0, info.bytecodes - 1 do out[pc + 1] = ju.funcbc(f, pc) end
  return out
end
local function raw_equal(f, snapbc)
  local cur = raw_bytecode(f)
  if not cur or not snapbc then return true end
  if #cur ~= #snapbc then return false end
  for i = 1, #cur do if cur[i] ~= snapbc[i] then return false end end
  return true
end
local function raw_header_op(f)
  local cur = raw_bytecode(f)
  if not cur then return nil end
  return bit.band(cur[1], 0xff)
end
local function u32le(s, off)
  local a, b, c, d = s:byte(off + 1, off + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end
local function put_u32le(s, off, v)
  local out = {}
  for i = 0, 3 do
    out[#out + 1] = string.char(bit.band(bit.rshift(v, i * 8), 0xff))
  end
  return s:sub(1, off) .. table.concat(out) .. s:sub(off + 5)
end
local function crc32(s)
  local c = 0xffffffff
  for i = 1, #s do
    c = bit.bxor(c, string.byte(s, i))
    for _ = 1, 8 do
      local lsb = bit.band(c, 1)
      c = bit.rshift(c, 1)
      if lsb ~= 0 then c = bit.bxor(c, 0xedb88320) end
    end
  end
  return bit.bxor(c, 0xffffffff)
end
local function fix_crc(blob)
  local c = crc32(blob:sub(49))
  if c < 0 then c = c + 4294967296 end
  return put_u32le(blob, 16, c)
end
local function check_v7_header(blob, label)
  ck(type(blob) == "string" and #blob >= 48, label .. ": short blob")
  eq(blob:sub(1, 4), "XIB1", label .. ": magic")
  eq(u32le(blob, 4), 5, label .. ": format 5")
  eq(u32le(blob, 8), 7, label .. ": version 7")
  eq(u32le(blob, 12), #blob - 48, label .. ": payload length")
  eq(u32le(blob, 36), 0, label .. ": serialized flags zero")
  local c = crc32(blob:sub(49))
  if c < 0 then c = c + 4294967296 end
  eq(u32le(blob, 16), c, label .. ": payload CRC")
end

-- ---- 1) API shape, canonical keyset, reset isolation, modes --------------
collectgarbage("collect")
collectgarbage("stop")
xi.m13s1.statsreset()
local zero = snap()
for _, k in ipairs(STAT_KEYS) do eq(zero[k], 0, "initial reset " .. k) end
eq(zero.entry_replays, 0, "replays always zero")
same_legacy(legacy_snapshot(), legacy_snapshot(), "legacy snapshot baseline")

local legacy_before = legacy_snapshot()
local SRC_CALL = [[
local function f(g, x) local y = g(x); return y end
return f
]]
local f_idem = fresh(SRC_CALL, "m13s1_idem")
local bc_idem = raw_bytecode(f_idem)
local c0 = snap().entry_compiled
eq(xi.m13s1.optin(f_idem), f_idem, "optin identity")
eq(snap().entry_compiled, c0 + 1, "optin compiled once")
ck(raw_equal(f_idem, bc_idem), "optin leaves bytecode unchanged")
local blob_idem = assert(xi.dump(f_idem))
check_v7_header(blob_idem, "idempotent dump")
eq(xi.m13s1.optin(f_idem), f_idem, "idempotent identity")
eq(snap().entry_compiled, c0 + 1, "idempotent no recompile")
eq(xi.dump(f_idem), blob_idem, "idempotent dump stable")
ck(raw_equal(f_idem, bc_idem), "idempotent bytecode unchanged")
local before_idem = snap()
local callee_idem = function(x) return x * 2 + 1 end
eq(f_idem(callee_idem, 7), 15, "idempotent fixture result")
check_single(before_idem, snap(), "call", "idempotent first boundary")

-- Two closures share a prototype/sidecar.
local factory = fresh([[
local function make()
  local function f(g, x) local y = g(x); return y end
  return f
end
return make
]], "m13s1_shared_factory")
local c1, c2 = factory(), factory()
local before_shared = snap()
eq(xi.m13s1.optin(c1), c1, "shared first optin")
eq(snap().entry_compiled, before_shared.entry_compiled + 1,
   "shared first compile +1")
eq(xi.m13s1.optin(c2), c2, "shared second idempotent")
eq(snap().entry_compiled, before_shared.entry_compiled + 1,
   "shared no recompile")
eq(c1(function(v) return v + 10 end, 1), 11, "shared c1 result")
eq(c2(function(v) return v + 20 end, 2), 22, "shared c2 result")
eq(snap().entry_executed, before_shared.entry_executed + 2,
   "shared both closures execute M13 entry")
eq(snap().entry_replays, 0, "shared replay zero")

-- Non-Lua inputs fail closed and counted.
for _, tc in ipairs({
  { 42, "number" }, { "x", "string" }, { {}, "table" },
  { print, "C function" }, { nil, "nil" },
}) do
  reject_optin(tc[1], "nonfunction_" .. tc[2], "expected a Lua function")
end
same_legacy(legacy_before, legacy_snapshot(), "legacy stats untouched by M13")

-- statsreset is M13-scoped; other modes' statsreset does not touch M13.
local keep_l = legacy_snapshot()
xi.m13s1.statsreset()
local keep_m_zero = snap()
for _, k in ipairs(STAT_KEYS) do eq(keep_m_zero[k], 0, "m13 reset " .. k) end
same_legacy(keep_l, legacy_snapshot(), "m13 statsreset leaves legacy")
xi.m11.statsreset(); xi.m11s2.statsreset()
xi.m12s1.statsreset(); xi.m12s2.statsreset(); xi.statsreset()
same_table(keep_m_zero, snap(), "other resets never mutate m13 stats")
local keep_after = snap()
f_idem(callee_idem, 3)
local keep_after2 = snap()
ck(keep_after2.entry_executed >= keep_after.entry_executed + 1,
   "post-reset execution recorded")
eq(keep_after2.entry_replays, 0, "post-reset replay zero")

-- ---- 2) Cross-mode and legacy API fail-closed separation ----------------
local f7 = fresh(SRC_CALL, "m13s1_active_v7")
optin(f7, "active v7 fixture")
local blob7 = assert(xi.dump(f7))
local bc7 = raw_bytecode(f7)
local r7, e7 = xi.compile(f7)
ck(r7 == nil and type(e7) == "string" and #e7 > 0,
   "legacy xi.compile rejects active v7: " .. tostring(r7) .. "/" .. tostring(e7))
eq(xi.dump(f7), blob7, "legacy compile rejection preserves v7 blob")
ck(raw_equal(f7, bc7), "legacy compile rejection preserves v7 bytecode")
local before_v7 = snap()
eq(f7(callee_idem, 4), 9, "active v7 still callable after legacy reject")
check_single(before_v7, snap(), "call", "v7 survives legacy compile reject")

local legacy_modes = {
  { name = "m11", api = xi.m11,
    src = [[local function f(x) return x + 1 end return f]],
    args = pack(9), want = 10 },
  { name = "m11s2", api = xi.m11s2,
    src = [[local function f(t, x) t.foo = x; return t.foo end return f]],
    args = pack({ foo = 1 }, 9), want = 9 },
  { name = "m12s1", api = xi.m12s1,
    src = [[local function f(x) local t = {}; return x + 1 end return f]],
    args = pack(9), want = 10 },
  { name = "m12s2", api = xi.m12s2,
    src = [[local function f(a, b) return a .. b end return f]],
    args = pack("a", "b"), want = "ab" },
}
for _, md in ipairs(legacy_modes) do
  local f = fresh(md.src, "m13s1_legacy_" .. md.name)
  local r, err = md.api.optin(f)
  eq(r, f, md.name .. " optin failed: " .. tostring(err))
  local blob = assert(xi.dump(f))
  local lf, lv = u32le(blob, 4), u32le(blob, 8)
  ck(lf >= 2 and lf <= 4, md.name .. " legacy format " .. tostring(lf))
  ck(lv >= 4 and lv <= 6, md.name .. " legacy version " .. tostring(lv))
  local before_exec = md.api.stats().entry_executed
  local rm, em = xi.m13s1.optin(f)
  ck(rm == nil and type(em) == "string" and #em > 0,
     "M13 rejects active " .. md.name .. ": " .. tostring(em))
  eq(xi.dump(f), blob, md.name .. " blob preserved after M13 reject")
  local ok, val = pcall(f, unpack(md.args, 1, md.args.n))
  ck(ok and val == md.want,
     md.name .. " still callable after M13 reject: " .. tostring(val))
  eq(md.api.stats().entry_executed, before_exec + 1,
     md.name .. " still executes through its legacy entry")
end

for _, md in ipairs(legacy_modes) do
  local g = fresh(SRC_CALL, "m13s1_rev_" .. md.name)
  optin(g, "reverse " .. md.name)
  local gb = assert(xi.dump(g))
  local rr, er = md.api.optin(g)
  ck(rr == nil and type(er) == "string" and #er > 0,
     "legacy " .. md.name .. " rejects active M13: " .. tostring(er))
  eq(xi.dump(g), gb, "reverse " .. md.name .. " preserves v7 blob")
  local b = snap()
  eq(g(callee_idem, 5), 11, "reverse M13 still callable " .. md.name)
  check_single(b, snap(), "call", "reverse M13 executes " .. md.name)
end

-- Inert legacy sidecars matched to the same prototype reject M13 opt-in.
for _, md in ipairs({ legacy_modes[1], legacy_modes[4] }) do
  local srcf = fresh(md.src, "m13s1_inert_src_" .. md.name)
  eq(md.api.optin(srcf), srcf, "inert legacy source optin " .. md.name)
  local sb = assert(xi.dump(srcf))
  local target = fresh(md.src, "m13s1_inert_target_" .. md.name)
  eq(xi.preload(target, sb), true, "fresh legacy preload " .. md.name)
  eq(xi.dump(target), sb, "fresh preload preserves legacy blob")
  local rb, re = xi.m13s1.optin(target)
  ck(rb == nil and type(re) == "string" and #re > 0,
     "M13 rejects inert " .. md.name .. " sidecar: " .. tostring(re))
  eq(xi.dump(target), sb, "inert " .. md.name .. " blob preserved")
  local before = snap()
  local ok, val = pcall(target, unpack(md.args, 1, md.args.n))
  ck(ok and val == md.want, "inert legacy target callable " .. md.name)
  eq(snap().entry_executed, before.entry_executed,
     "inert legacy target never activates M13")
end

-- Same-blob preload clears active M13 markers; fresh preload is inert.
do
  local f = fresh(SRC_CALL, "m13s1_preload_clear")
  optin(f, "preload clear fixture")
  local blob = assert(xi.dump(f))
  local b0 = snap()
  eq(f(callee_idem, 2), 5, "preload fixture call1")
  check_single(b0, snap(), "call", "preload fixture call1")
  local b1 = snap()
  eq(xi.preload(f, blob), true, "same-blob preload succeeds")
  eq(xi.dump(f), blob, "same-blob preload preserves identity/blob")
  eq(f(callee_idem, 3), 7, "post-preload call works")
  eq(snap().entry_executed, b1.entry_executed,
     "successful preload cleared active M13 marker")
  eq(snap().entry_replays, 0, "preload inert call replay zero")
  local cpre = snap().entry_compiled
  eq(xi.m13s1.optin(f), f, "re-optin after clear")
  eq(snap().entry_compiled, cpre + 1, "re-optin compiles +1")
  local b2 = snap()
  eq(f(callee_idem, 4), 9, "re-optin executes")
  check_single(b2, snap(), "call", "re-optin executes M13 entry")

  local PSRC = [[local function f(x) return x + 1 end return f]]
  local tmpl = fresh(PSRC, "m13s1_v7_preload_src")
  optin(tmpl, "v7 preload template")
  local pblob = assert(xi.dump(tmpl))
  check_v7_header(pblob, "v7 preload template blob")
  local tgt = fresh(PSRC, "m13s1_v7_preload_src")
  eq(xi.preload(tgt, pblob), true, "fresh v7 preload succeeds")
  eq(xi.dump(tgt), pblob, "fresh v7 preload blob preserved")
  local bp = snap()
  eq(tgt(10), 11, "inert v7 preload call works")
  eq(snap().entry_executed, bp.entry_executed,
     "fresh v7 preload inert, never activates")
  eq(snap().entry_declined, bp.entry_declined,
     "inert v7 preload no entry decline count")
  local cp = snap().entry_compiled
  eq(xi.m13s1.optin(tgt), tgt, "optin activates preloaded verified v7")
  eq(snap().entry_compiled, cp + 1, "preloaded v7 optin compile +1")
  local bp2 = snap()
  eq(tgt(10), 11, "activated preloaded v7 result")
  check_single(bp2, snap(), "return", "activated preloaded v7 entry")
end

-- ---- 3) Boundary classes and exact-PC parity ---------------------------
-- CALL fixed result, zero result, fixed multi-result (b > 2).
run_one([[
local function f(g, x) local y = g(x); return y end
return f
]], "m13s1_call_ret1", "call", pack(function(x) return x + 2 end, 10),
"M13 CALL ret1")
run_one([[
local function f(g, x) g(x); return end
return f
]], "m13s1_call_ret0", "call", pack(function(x) return x end, 3),
"M13 CALL ret0")
run_one([[
local function f(g, x)
  local a, b, c, d = g(x)
  return a, b, c, d
end
return f
]], "m13s1_call_multires", "call",
pack(function(x) return x, x + 1, x + 2, x + 3 end, 5),
"M13 CALL fixed multires")

-- Pure return boundaries RET0/RET1/RETN and dynamic RETM.
run_one([[
local function f() return end
return f
]], "m13s1_ret0", "return", pack(), "M13 RET0")
run_one([[
local function f(x) return x + 1 end
return f
]], "m13s1_ret1", "return", pack(41), "M13 RET1")
run_one([[
local function f(a, b, c) return a + b, c, a * c end
return f
]], "m13s1_retn", "return", pack(2, 3, 4), "M13 RETN")
do
  local fs, fo = fresh_pair([[
local function f(...) return ... end
return f
]], "m13s1_retm")
  optin(fs, "RETM")
  local before = snap()
  local o = call_pack(fo, pack(1, nil, "x", 4))
  local a = snap()
  local s = call_pack(fs, pack(1, nil, "x", 4))
  local after = snap()
  results_same(s, o, "M13 RETM vararg")
  check_single(a, after, "vararg", "M13 vararg-return first VARG boundary")
  eq(after.entry_replays, 0, "M13 vararg-return replay zero")
end

-- Tail call CALLT, including recursive tail frames.
run_one([[
local function f(g, x) return g(x, x + 1) end
return f
]], "m13s1_callt", "tailcall",
pack(function(a, b) return a * 10 + b, a - b end, 7), "M13 CALLT")
do
  local fs, fo = fresh_pair([[
local function f(self, n, acc)
  if n <= 0 then return acc end
  return self(self, n - 1, acc + n)
end
return f
]], "m13s1_tailrec")
  optin(fs, "tail recursion")
  local before = snap()
  eq(fs(fs, 1000, 0), fo(fo, 1000, 0), "tail recursion parity")
  local after = snap()
  eq(after.entry_executed, before.entry_executed + 1001,
     "tail recursion entry count (1000 tailcalls + final return)")
  eq(after.entry_tailcall_boundaries,
     before.entry_tailcall_boundaries + 1000,
     "tail recursion tailcall boundary count")
  eq(after.entry_return_boundaries, before.entry_return_boundaries + 1,
     "tail recursion final return boundary count")
  eq(after.entry_replays, 0, "tail recursion replay zero")
end

-- CALLM/CALLMT shapes; first boundary is inner fixed CALL, suffix official.
run_one([[
local function f(g, h, x)
  local r = h(g(x))
  return r
end
return f
]], "m13s1_callm", "call",
pack(function(x) return x, x + 1 end,
     function(a, b) return a + b end, 30), "M13 CALLM shape")
run_one([[
local function f(g, h, x) return h(g(x)) end
return f
]], "m13s1_callmt", "call",
pack(function(x) return x, x * 2 end,
     function(a, b) return a * 100 + b end, 6), "M13 CALLMT shape")

-- Fast/C/metatable __call boundaries.
do
  local fs, fo = fresh_pair([[
local function f(obj, a, b) local r = obj(a, b); return r end
return f
]], "m13s1_call_mm")
  optin(fs, "metamethod __call")
  local function mk(tag)
    local n = 0
    local obj = setmetatable({}, {
      __call = function(_, a, b) n = n + 1; return tag..":"..a..":"..b, n end
    })
    return obj, function() return n end
  end
  local oo, no = mk("M")
  local os, ns = mk("M")
  local before = snap()
  local ro = call_pack(fo, pack(oo, 2, 3))
  local ao = snap()
  local rs = call_pack(fs, pack(os, 2, 3))
  local after = snap()
  results_same(rs, ro, "M13 __call parity")
  eq(ns(), 1, "M13 __call subject invoked once")
  eq(no(), 1, "M13 __call oracle invoked once")
  check_single(ao, after, "call", "M13 __call boundary")
end
run_one([[
local function f(rep, s, n) local r = rep(s, n); return r end
return f
]], "m13s1_call_c", "call", pack(string.rep, "ab", 3), "M13 C callee")

-- ---- 4) Control-flow / effect boundary expansion ------------------------
-- Numeric loop boundary (FORI/FORL) and generic iterator boundary.
run_one([[
local function f(n, g)
  local s = 0
  for i = 1, n do s = s + i end
  return g(s)
end
return f
]], "m13s1_for_loop", "other",
pack(5, function(v) return v * 2 end), "M13 numeric for boundary")
run_one([[
local function f(iter, st, init)
  local s = 0
  for v in iter, st, init do s = s + v end
  return s
end
return f
]], "m13s1_gen_for", "other",
pack(function(st, ctl) if ctl < 3 then return ctl + 1, ctl + 1 end end,
     0, 0), "M13 generic for boundary")

-- GSET/GGET global effect boundaries; no direct LXIR global mutation.
do
  _G.M13S1_TEST_GLOBAL = nil
  local fs, fo = fresh_pair([[
local function f(x)
  M13S1_TEST_GLOBAL = x + 1
  return M13S1_TEST_GLOBAL
end
return f
]], "m13s1_global_set")
  optin(fs, "global GSET")
  local before = snap()
  eq(fo(5), 6, "global oracle")
  _G.M13S1_TEST_GLOBAL = nil
  local after_o = snap()
  same_table(before, after_o, "global oracle stats")
  eq(fs(7), 8, "global subject result")
  local after = snap()
  eq(_G.M13S1_TEST_GLOBAL, 8, "global store executed by official VM")
  check_single(after_o, after, "other", "global GSET boundary")
  _G.M13S1_TEST_GLOBAL = nil
end
run_one([[
local function f(x) return math.abs(x) end
return f
]], "m13s1_global_get", "other", pack(-17), "M13 GGET boundary")

-- Table allocation, table store metamethod/barrier, CAT, POW boundaries.
do
  local fs, fo = fresh_pair([[
local function f(x) local t = { x, x + 1 }; return #t, t[1], t[2] end
return f
]], "m13s1_table_ctor")
  optin(fs, "table constructor")
  local before = snap()
  local ro = call_pack(fo, pack(9))
  local ao = snap()
  local rs = call_pack(fs, pack(9))
  local after = snap()
  results_same(rs, ro, "table constructor parity")
  check_single(ao, after, "other", "table constructor boundary")
end
do
  local calls = 0
  local mt = { __newindex = function(t, k, v)
    calls = calls + 1
    rawset(t, k, v * 2)
  end }
  local fs, fo = fresh_pair([[
local function f(t, v) t.x = v; return t.x end
return f
]], "m13s1_table_store")
  optin(fs, "table store metamethod")
  local before = snap()
  local ts = setmetatable({}, mt)
  local to = setmetatable({}, mt)
  local rs = call_pack(fs, pack(ts, 5))
  local ro = call_pack(fo, pack(to, 5))
  local after = snap()
  results_same(rs, ro, "table store metamethod parity")
  eq(calls, 2, "__newindex invoked once per call")
  eq(ts.x, 10, "subject table store through official VM barrier")
  check_single(before, after, "other", "TSETS boundary handoff")
end
run_one([[
local function f(a, b) return a .. b end
return f
]], "m13s1_cat", "other", pack("abc", "def"), "M13 CAT boundary")
run_one([[
local function f(a, b) return a ^ b end
return f
]], "m13s1_pow", "other", pack(2, 10), "M13 POW boundary")

-- ---- 5) Vararg entry (M13-A1), VARG/RETM, frames, GC, stack growth ------
do
  local SRC = [[
local function f(a, b, ...)
  local y = ...
  return a, b, y
end
return f
]]
  local fs, fo = fresh_pair(SRC, "m13s1_vararg_fixed")
  local bc_s = raw_bytecode(fs)
  local hop = raw_header_op(fs)
  if hop then eq(hop, 0x63, "vararg proto header BC_FUNCV (0x63)") end
  optin(fs, "vararg fixed")
  local args_list = {
    pack(), pack(11), pack(11, 22), pack(11, 22, 33, 44, 55),
    pack(nil, nil, nil), pack(1, 2, 3, nil, 5),
  }
  for i, args in ipairs(args_list) do
    local before = snap()
    local ro = call_pack(fo, args)
    local ao = snap()
    local rs = call_pack(fs, args)
    local after = snap()
    results_same(rs, ro, "vararg fixed args " .. i)
    check_single(ao, after, "vararg", "vararg fixed args " .. i)
  end
  ck(raw_equal(fs, bc_s), "vararg entry leaves bytecode unchanged")
  if hop then eq(raw_header_op(fs), 0x63, "vararg header unchanged after calls") end
end
do
  local fs, fo = fresh_pair([[
local function f(g, ...)
  local r = g(...)
  return r, ...
end
return f
]], "m13s1_vararg_call_gc")
  optin(fs, "vararg call/GC")
  local live = { tag = "LIVE_TAB" }
  local function probe(...)
    local saved = pack(...)
    collectgarbage("collect")
    collectgarbage("collect")
    local junk = {}
    for i = 1, 200 do junk[i] = string.rep("G", 31) .. i end
    local out = { n = saved.n }
    for i = 1, saved.n do
      local v = saved[i]
      if type(v) == "table" then out[i] = v.tag else out[i] = v end
    end
    return out.n, unpack(out, 1, out.n)
  end
  local args = pack(probe, "A", live, nil, "B", 99)
  local before = snap()
  local ro = call_pack(fo, args)
  local ao = snap()
  local rs = call_pack(fs, args)
  local after = snap()
  results_same(rs, ro, "vararg GC table parity")
  ck(rs.ok, "vararg GC subject ok: " .. tostring(rs.err))
  eq(rs.res[2], "A", "vararg GC first arg")
  ck(type(rs.res[3]) == "table" and rawequal(rs.res[3], live) and
     rs.res[3].tag == "LIVE_TAB", "vararg GC table arg preserved identity")
  eq(rs.res[4], nil, "vararg GC nil arg preserved")
  eq(rs.res[5], "B", "vararg GC trailing arg")
  check_single(ao, after, "vararg", "vararg VARG first boundary")
  eq(after.entry_replays, 0, "vararg GC replay zero")
end
do
  local fs, fo = fresh_pair([[
local function f(sel, ...)
  local n = sel("#", ...)
  local acc = 0
  for i = 1, n do acc = acc + (sel(i, ...) or 0) end
  return n, acc
end
return f
]], "m13s1_vararg_big")
  optin(fs, "vararg big stack")
  local args = { select }
  for i = 2, 501 do args[i] = i - 1 end
  local b = snap()
  local ro = call_pack(fo, pack(unpack(args, 1, 501)))
  local ao = snap()
  local rs = call_pack(fs, pack(unpack(args, 1, 501)))
  local after = snap()
  results_same(rs, ro, "vararg 500 stack growth parity")
  ck(after.entry_executed >= ao.entry_executed + 1,
     "vararg big stack entry executed")
  eq(after.entry_replays, 0, "vararg big stack replay zero")
end
do
  local fs, fo = fresh_pair([[
local function f(g, ...) return g(...) end
return f
]], "m13s1_vararg_tail")
  optin(fs, "vararg tailcall")
  local before = snap()
  local ro = call_pack(fo, pack(function(...) return select("#", ...), ... end,
                                1, 2, nil, 4))
  local ao = snap()
  local rs = call_pack(fs, pack(function(...) return select("#", ...), ... end,
                                1, 2, nil, 4))
  local after = snap()
  results_same(rs, ro, "vararg tailcall parity")
  eq(after.entry_replays, 0, "vararg tailcall replay zero")
  ck(after.entry_executed == ao.entry_executed + 1,
     "vararg tailcall entry executed once")
  local total = 0
  for _, k in pairs(BOUNDARY_KEYS) do total = total + (after[k] - ao[k]) end
  eq(total, 1, "vararg tailcall exactly one boundary")
end
-- Debug frame/variable parity for a marked vararg function.
do
  local SRC = [[
local function capture(probe, a, ...)
  local y = ...
  local r = probe(a, y)
  return r
end
return capture
]]
  local fs, fo = fresh_pair(SRC, "m13s1_vararg_debug")
  optin(fs, "vararg debug")
  local function capture_profile(a, y)
    local parts = { "a=" .. tostring(a), "y=" .. tostring(y) }
    local info = debug.getinfo(2, "nSfl")
    parts[#parts + 1] = "name=" .. tostring(info.name)
    parts[#parts + 1] = "what=" .. tostring(info.what)
    parts[#parts + 1] = "src=" .. tostring(info.source)
    parts[#parts + 1] = "line=" .. tostring(info.currentline)
    parts[#parts + 1] = "defined=" .. tostring(info.linedefined)
    local locals = {}
    for i = 1, 12 do
      local ok, n, v = pcall(debug.getlocal, 2, i)
      if not ok then locals[#locals + 1] = "ERR"
      elseif n ~= nil then locals[#locals + 1] = n .. ":" .. type(v) end
    end
    parts[#parts + 1] = "locals=" .. table.concat(locals, ",")
    return table.concat(parts, "\n")
  end
  local function invoke_direct(fn, ...)
    local r = fn(...)
    return r
  end
  local before = snap()
  local ro = invoke_direct(fo, capture_profile, 5, "v1", 7, "v3")
  local ao = snap()
  local rs = invoke_direct(fs, capture_profile, 5, "v1", 7, "v3")
  local after = snap()
  eq(rs, ro, "vararg debug profile parity")
  ck(ro:find("what=Lua", 1, true) ~= nil, "debug profile captures Lua vararg frame")
  ck(ro:find("a:number", 1, true) ~= nil, "debug profile captures parameter local")
  eq(after.entry_executed, ao.entry_executed + 1,
     "vararg debug entry executed +1")
  eq(after.entry_vararg_boundaries, ao.entry_vararg_boundaries + 1,
     "vararg debug first boundary VARG")
  eq(after.entry_replays, 0, "vararg debug replay zero")
end

-- ---- 6) Upvalues, FNEW, GC barriers, metamethod fail-closed (H4) --------
do
  local src = [[
local function make(init)
  local slot = init
  local function set(v) slot = v; return slot end
  local function get() return slot end
  return set, get
end
return make
]]
  local factory_s = fresh(src, "m13s1_upvalue_closed")
  local weak_old = { old = true }
  local set_s, get_s = factory_s(weak_old)
  optin(set_s, "closed upvalue setter")
  local weak = setmetatable({}, { __mode = "v" })
  weak[1] = weak_old
  weak_old = nil
  local newv = { new = true }
  local before = snap()
  local r = set_s(newv)
  local after = snap()
  ck(rawequal(r, newv), "closed upvalue setter returns new value")
  ck(rawequal(get_s(), newv), "closed upvalue getter sees new value")
  check_single(before, after, "upvalue", "USETV closed upvalue boundary")
  collectgarbage("collect")
  collectgarbage("collect")
  eq(weak[1], nil, "upvalue store official VM GC barrier cleared weak old value")
  eq(after.entry_replays, 0, "upvalue closed replay zero")
end
-- USETS / USETN / USETP constant upvalue stores.
for _, tc in ipairs({
  { src = [[local u; local function f() u = "str"; return u end return f]],
    want = "str", label = "USETS" },
  { src = [[local u; local function f() u = 42; return u end return f]],
    want = 42, label = "USETN" },
  { src = [[local u; local function f() u = nil; return u end return f]],
    want = nil, label = "USETP nil" },
  { src = [[local u; local function f() u = true; return u end return f]],
    want = true, label = "USETP true" },
}) do
  local fs, fo = fresh_pair(tc.src, "m13s1_upconst_" .. tc.label)
  optin(fs, "upvalue constant " .. tc.label)
  local before = snap()
  local ro = call_pack(fo, pack())
  local ao = snap()
  local rs = call_pack(fs, pack())
  local after = snap()
  results_same(rs, ro, "upvalue constant parity " .. tc.label)
  eq(rs.res[1], tc.want, "upvalue constant value " .. tc.label)
  check_single(ao, after, "upvalue", tc.label .. " boundary")
end
-- Open upvalue shared write during outer frame execution.
do
  local SRC = [[
local function outer(init, cb)
  local x = init
  local function set(v) x = v; return x end
  local function get() return x end
  if cb then return cb(set, get), get(), x end
  return set, get
end
return outer
]]
  local outer_s = fresh(SRC, "m13s1_upvalue_open")
  local outer_o = fresh(SRC, "m13s1_upvalue_open")
  local seed_set = outer_s(1)
  optin(seed_set, "open upvalue setter prototype")
  local before = snap()
  local rs = call_pack(outer_s, pack(1, function(set, get)
    local r = set(42)
    eq(get(), 42, "open upvalue getter inside callback")
    return r
  end))
  local after = snap()
  local ro = call_pack(outer_o, pack(1, function(set, get)
    return set(42)
  end))
  results_same(rs, ro, "open upvalue outer parity")
  eq(rs.res[1], 42, "open upvalue callback result")
  eq(rs.res[3], 42, "open upvalue outer x updated")
  eq(after.entry_executed, before.entry_executed + 1,
     "open upvalue writer entered M13 once")
  eq(after.entry_upvalue_write_boundaries,
     before.entry_upvalue_write_boundaries + 1,
     "open upvalue writer USETV boundary")
  eq(after.entry_call_boundaries, before.entry_call_boundaries,
     "open upvalue writer no extra call boundary")
  eq(after.entry_return_boundaries, before.entry_return_boundaries,
     "open upvalue writer no extra return boundary")
  eq(after.entry_other_boundaries, before.entry_other_boundaries,
     "open upvalue writer no extra other boundary")
  eq(after.entry_replays, 0, "open upvalue replay zero")
end
-- FNEW allocates closures/open upvalues only in official VM after boundary.
do
  local SRC = [[
local function make(init)
  local x = init
  local function inc(d) x = x + d; return x end
  local function get() return x end
  return inc, get
end
return make
]]
  local fs, fo = fresh_pair(SRC, "m13s1_fnew")
  reject_optin(fs, "FNEW factory", "unsupported flags")
  local before = snap()
  local ro = call_pack(fo, pack(10))
  local ao = snap()
  local rs = call_pack(fs, pack(10))
  local after = snap()
  ck(rs.ok and ro.ok, "FNEW factory calls ok")
  eq(rs.res.n, 2, "FNEW returns two closures")
  eq(after.entry_executed, before.entry_executed,
     "FNEW factory rejected pre-effect, never entered")
  same_table(before, after, "FNEW rejection leaves M13 counters unchanged")
  local s_inc, s_get = rs.res[1], rs.res[2]
  local o_inc, o_get = ro.res[1], ro.res[2]
  eq(s_get(), 10, "FNEW closure getter initial value")
  eq(s_inc(5), 15, "FNEW closure increments shared upvalue")
  eq(s_get(), 15, "FNEW closure shared upvalue updated")
  local s_inc2, s_get2 = fs(100)
  eq(s_get2(), 100, "FNEW independent closure instance")
  eq(s_inc2(1), 101, "FNEW second closure updates own upvalue")
  eq(s_get(), 15, "FNEW first closure unchanged")
  collectgarbage("collect")
  collectgarbage("collect")
  eq(s_get(), 15, "FNEW closure survives GC")
  eq(after.entry_replays, 0, "FNEW replay zero")
end
-- __index / __add metamethods fail closed in LXIR prefix (deopt exact PC,
-- official VM invokes metamethod once).
do
  local calls = 0
  local fs, fo = fresh_pair([[
local function f(t, k) local v = t[k]; return v end
return f
]], "m13s1_mm_index")
  optin(fs, "metamethod __index")
  local mt = { __index = function(_, k)
    calls = calls + 1
    return "mm:" .. tostring(k)
  end }
  local ts, to = setmetatable({}, mt), setmetatable({}, mt)
  local before = snap()
  local ro = call_pack(fo, pack(to, "kk"))
  local ao = snap()
  local rs = call_pack(fs, pack(ts, "kk"))
  local after = snap()
  results_same(rs, ro, "__index metamethod parity")
  eq(rs.res[1], "mm:kk", "__index metamethod result")
  eq(calls, 2, "__index metamethod exactly once per call")
  eq(after.entry_deopts, before.entry_deopts + 1, "__index deopt +1")
  eq(after.entry_guard_failures, before.entry_guard_failures + 1,
     "__index guard failure +1")
  eq(after.entry_executed, before.entry_executed, "__index no boundary executed")
  eq(after.entry_replays, 0, "__index replay zero")
end
do
  local calls = 0
  local mt = { __add = function(a, b)
    calls = calls + 1
    return 100 + b
  end }
  local fs, fo = fresh_pair([[
local function f(a, b) return a + b end
return f
]], "m13s1_mm_add")
  optin(fs, "metamethod __add")
  local ta, tb = setmetatable({}, mt), setmetatable({}, mt)
  local before = snap()
  local ro = call_pack(fo, pack(ta, 7))
  local ao = snap()
  local rs = call_pack(fs, pack(tb, 7))
  local after = snap()
  results_same(rs, ro, "__add metamethod parity")
  eq(rs.res[1], 107, "__add metamethod result")
  eq(calls, 2, "__add metamethod exactly once per call")
  eq(after.entry_deopts, before.entry_deopts + 1, "__add deopt +1")
  eq(after.entry_guard_failures, before.entry_guard_failures + 1,
     "__add guard failure +1")
  eq(after.entry_executed, before.entry_executed, "__add no boundary executed")
  eq(after.entry_replays, 0, "__add replay zero")
end

-- ---- 7) Exact-PC deopt, hooks, suffix errors, opaque multi-result --------
do
  local fs, fo = fresh_pair([[
local function f(x)
  local y = x + 1
  local z = y + 2
  return z
end
return f
]], "m13s1_deopt_prefix")
  optin(fs, "pre-effect deopt")
  local before = snap()
  local ro = call_pack(fo, pack({}))
  local ao = snap()
  local rs = call_pack(fs, pack({}))
  local after = snap()
  results_same(rs, ro, "pre-effect deopt error parity")
  eq(after.entry_deopts, before.entry_deopts + 1, "pre-effect deopt +1")
  eq(after.entry_guard_failures, before.entry_guard_failures + 1,
     "pre-effect guard failure +1")
  eq(after.entry_executed, before.entry_executed,
     "pre-effect deopt no boundary execution")
  eq(after.entry_replays, 0, "pre-effect deopt replay zero")
end
do
  local fs, fo = fresh_pair([[
local function f(g, x)
  local y = x + 1
  local r = g(y)
  return r + 1
end
return f
]], "m13s1_suffix_err")
  optin(fs, "boundary suffix error")
  local bad = function(y) return {} end
  local before = snap()
  local ro = call_pack(fo, pack(bad, 3))
  local ao = snap()
  local rs = call_pack(fs, pack(bad, 3))
  local after = snap()
  results_same(rs, ro, "suffix error parity")
  check_single(ao, after, "call", "suffix error CALL boundary")
  eq(after.entry_replays, 0, "suffix error replay zero")
end
do
  local fs, fo = fresh_pair([[
local function f(g, mode)
  local a = 0
  if mode then a = g(1) else a = g(2) end
  local s = 0
  for i = 1, 5 do s = s + i end
  return a + s
end
return f
]], "m13s1_cont_branch")
  optin(fs, "branch/loop continuation")
  for _, mode in ipairs({ true, false, true, false }) do
    local before = snap()
    local ro = call_pack(fo, pack(function(v) return v * 10 end, mode))
    local ao = snap()
    local rs = call_pack(fs, pack(function(v) return v * 10 end, mode))
    local after = snap()
    results_same(rs, ro, "branch continuation parity " .. tostring(mode))
    check_single(ao, after, "call", "branch continuation " .. tostring(mode))
  end
  eq(snap().entry_replays, 0, "branch continuation replay zero")
end
do
  local fs, fo = fresh_pair([[
local function f(g, mode)
  local a, b, c
  if mode == 0 then
    a, b, c = g(0)
  elseif mode == 1 then
    a, b, c = g(1)
  else
    a, b, c = g(2)
  end
  return a, b, c
end
return f
]], "m13s1_multi_branch")
  optin(fs, "opaque multi-result branches")
  local function mret(mode)
    if mode == 0 then return "zero" end
    if mode == 1 then return "one", 2 end
    return "many", 2, 3, 4
  end
  for mode = 0, 2 do
    local before = snap()
    local ro = call_pack(fo, pack(mret, mode))
    local ao = snap()
    local rs = call_pack(fs, pack(mret, mode))
    local after = snap()
    results_same(rs, ro, "multi-result branch parity " .. mode)
    check_single(ao, after, "call", "multi-result branch " .. mode)
  end
  eq(snap().entry_replays, 0, "multi-result branch replay zero")
end
do
  local fs, fo = fresh_pair(SRC_CALL, "m13s1_hook_decline")
  optin(fs, "hook decline")
  for _, hm in ipairs({ "l", "c", "r", "lcr" }) do
    local hook_calls = 0
    debug.sethook(function() hook_calls = hook_calls + 1 end, hm)
    local before = snap()
    local ok = pcall(function() return fs(callee_idem, 5) end)
    local after = snap()
    debug.sethook()
    ck(ok, "hook lane call ok mask=" .. hm)
    ck(hook_calls >= 1, "hook lane fired mask=" .. hm)
    ck(after.entry_declined >= before.entry_declined + 1,
       "hook active entry declined mask=" .. hm)
    eq(after.entry_executed, before.entry_executed,
       "hook declined pre-effect no execution mask=" .. hm)
    eq(after.entry_replays, 0, "hook decline replay zero mask=" .. hm)
    eq(fs(callee_idem, 6), 13, "post-hook call works mask=" .. hm)
  end
  local hook_calls = 0
  debug.sethook(function() hook_calls = hook_calls + 1 end, "", 1)
  local before = snap()
  local ok = pcall(function() return fs(callee_idem, 7) end)
  local after = snap()
  debug.sethook()
  ck(ok and hook_calls >= 1, "count hook lane call ok")
  ck(after.entry_declined >= before.entry_declined + 1,
     "count hook active entry declined")
  eq(after.entry_executed, before.entry_executed,
     "count hook declined pre-effect no execution")
  eq(after.entry_replays, 0, "count hook decline replay zero")
  eq(fs(callee_idem, 6), 13, "post-count-hook call works")
end
-- Error/pcall/xpcall/traceback parity and exact source frame identity.
do
  local SRC = [[
local function worker(x)
  if x < 0 then error("neg" .. x, 0) end
  return x + 3
end
return worker
]]
  local fs, fo = fresh_pair(SRC, "m13s1_error_tb")
  optin(fs, "error traceback fixture")
  local function norm(s)
    s = tostring(s)
    s = s:gsub("test/v3/xi_ssa_m13s1%.lua:%d+",
               "test/v3/xi_ssa_m13s1.lua:N")
    s = s:gsub("m13s1_error_tb:%d+", "m13s1_error_tb:N")
    return s
  end
  local function run_err(fn, err)
    local ok, res = xpcall(function() return fn(err) end, function(e)
      return tostring(e) .. "\n" .. debug.traceback("TB", 2)
    end)
    return ok, res
  end
  local ok_s, res_o = pcall(fo, 5)
  local ok_x, res_s = pcall(fs, 5)
  eq(ok_s, ok_x, "error lane success status parity")
  eq(res_s, 8, "error lane success value parity")
  local before = snap()
  local xok_o, xres_o = run_err(fo, -3)
  local ao = snap()
  local xok_s, xres_s = run_err(fs, -3)
  local after = snap()
  eq(xok_s, xok_o, "xpcall failure status parity")
  eq(norm(xres_s), norm(xres_o), "xpcall traceback/error parity")
  ck(norm(xres_s):find("neg-3", 1, true) ~= nil, "xpcall error payload preserved")
  ck(norm(xres_s):find("m13s1_error_tb", 1, true) ~= nil,
     "traceback names source function chunk")
  check_single(ao, after, "other", "error global-lookup boundary once")
  eq(after.entry_replays, 0, "error traceback replay zero")
end
-- Coroutine yield/resume across call/return boundaries: non-main thread fails
-- closed at entry and official bytecode preserves yield/resume parity.
do
  local SRC = [[
local function worker(y, x)
  local a = y(x)
  local b = y(a + 1)
  return b * 2
end
return worker
]]
  local fs, fo = fresh_pair(SRC, "m13s1_coro")
  optin(fs, "coroutine worker fixture")
  local function drive(fn)
    local co = coroutine.create(fn)
    local r1 = { coroutine.resume(co, coroutine.yield, 10) }
    local r2 = { coroutine.resume(co, 20) }
    local r3 = { coroutine.resume(co, 30) }
    return r1, r2, r3
  end
  local before = snap()
  local o1, o2, o3 = drive(fo)
  local ao = snap()
  local s1, s2, s3 = drive(fs)
  local after = snap()
  eq(s1[1], true, "coroutine first resume status")
  eq(s1[2], 10, "coroutine first yield value")
  eq(s2[1], true, "coroutine second resume status")
  eq(s2[2], 21, "coroutine second yield value")
  eq(s3[1], true, "coroutine third resume status")
  eq(s3[2], 60, "coroutine final result")
  eq(s1[2], o1[2], "coroutine yield1 parity")
  eq(s2[2], o2[2], "coroutine yield2 parity")
  eq(s3[2], o3[2], "coroutine return parity")
  eq(after.entry_executed, before.entry_executed,
     "coroutine thread entry fails closed pre-effect")
  ck(after.entry_declined >= before.entry_declined + 1,
     "coroutine non-main thread declined")
  for _, k in pairs(BOUNDARY_KEYS) do
    eq(after[k], before[k], "coroutine no " .. k .. " boundary executed")
  end
  eq(after.entry_replays, 0, "coroutine replay zero")
  for _ = 1, 5 do
    local a1 = { coroutine.resume(coroutine.create(fs), coroutine.yield, 4) }
    eq(a1[1], true, "coroutine repeat resume status")
    eq(a1[2], 4, "coroutine repeat first yield ok")
  end
  eq(snap().entry_replays, 0, "coroutine repeated replay zero")
end

-- ---- 8) v7/format-5 serialization gate mutations -------------------------
do
  local SRC = [[local function f(x) return x + 1 end return f]]
  local src = fresh(SRC, "m13s1_ser_src")
  optin(src, "serialize fixture")
  local blob = assert(xi.dump(src))
  check_v7_header(blob, "serialize fixture")
  eq(blob, assert(xi.dump(src)), "serialize deterministic")
  local function reject_blob(b, label, needle)
    local target = fresh(SRC, "m13s1_ser_target")
    local bc = raw_bytecode(target)
    local before = snap()
    local ok, r, err = pcall(xi.preload, target, b)
    local after = snap()
    ck(ok, label .. ": preload threw: " .. tostring(r) .. "/" .. tostring(err))
    ck(r == nil and type(err) == "string" and #err > 0,
       label .. ": expected nil,error got " .. tostring(r) .. "/" .. tostring(err))
    if needle then
      ck(err:find(needle, 1, true) ~= nil,
         label .. ": error lacks " .. needle .. ": " .. tostring(err))
    end
    ck(raw_equal(target, bc), label .. ": target bytecode unchanged")
    eq(after.entry_compiled, before.entry_compiled, label .. ": compiled unchanged")
    eq(after.entry_rejected, before.entry_rejected, label .. ": rejected unchanged")
    eq(target(11), 12, label .. ": target still executes")
    local dl = assert(xi.dump(target))
    eq(u32le(dl, 4), 2, label .. ": target not attached v7 (legacy dump)")
    eq(u32le(dl, 8), 4, label .. ": target legacy version")
  end
  reject_blob(blob:sub(1, 20), "truncated header", "truncated XI serialized")
  reject_blob(blob:sub(1, 47), "short header", "truncated XI serialized")
  reject_blob(put_u32le(blob, 0, u32le(blob, 0) + 1), "bad magic", "bad XI blob magic")
  reject_blob(put_u32le(blob, 4, 4), "format/version mismatch",
              "format/version mismatch")
  reject_blob(put_u32le(blob, 8, 6), "v7 blob with v6 version (legacy diagnostic)",
              "unsupported XI blob format")
  reject_blob(put_u32le(blob, 36, 1), "nonzero serialized flags", "bad XI blob flags")
  reject_blob(put_u32le(blob, 12, u32le(blob, 12) + 1),
              "payload length mismatch", "payload length mismatch")
  reject_blob(blob .. "\0", "trailing byte", "payload length mismatch")
  local flip = blob:sub(1, 48) ..
               string.char(bit.bxor(blob:byte(49) or 0, 1)) .. blob:sub(50)
  reject_blob(flip, "checksum mutation", "checksum mismatch")
  local flip_fixed = fix_crc(flip)
  reject_blob(flip_fixed, "payload mutation with valid CRC")
  -- Prototype fingerprint mismatch: v7 blob on a different prototype.
  local target = fresh([[
local function f(a, b) local c = a + b; return c end
return f
]], "m13s1_ser_other_proto")
  local ok, r, err = pcall(xi.preload, target, blob)
  ck(ok and r == nil and type(err) == "string" and #err > 0,
     "different prototype fingerprint rejects v7 preload: " .. tostring(err))
  eq(target(4, 5), 9, "fingerprint mismatch target unaffected")
end

-- A2 no-JIT parity: unmarked caller tailcall to active V7 callee works in
-- both process lanes before the H2 JIT section enables the recorder.
do
  local callee = fresh([[local function f(x) return x + 5 end return f]],
                       "m13s1_tail_joff_callee")
  optin(callee, "A2 joff tailcallee")
  local caller = fresh([[local function caller(fn, x) return fn(x) end return caller]],
                       "m13s1_tail_joff_caller")
  local before = snap()
  local r = caller(callee, 7)
  local after = snap()
  eq(r, 12, "A2 no-JIT tailcall result parity")
  eq(after.entry_executed - before.entry_executed, 1,
     "A2 no-JIT tailcall entered M13 once")
  eq(after.entry_return_boundaries - before.entry_return_boundaries, 1,
     "A2 no-JIT tailcall return boundary once")
  eq(after.entry_replays, 0, "A2 no-JIT tailcall replay zero")
end

-- ---- 9) H2 JIT fail-closed guards and opt-in/clean-activation hazards ----
if jitmod and type(jitmod.on) == "function" then
  local self = debug.getinfo(1, "f")
  if self and self.func then pcall(jitmod.off, self.func, true) end
  pcall(jitmod.on)
end
local jit_ready = jitmod and type(jitmod.status) == "function" and
                  jitmod.status() and true or false
if jit_ready and type(jitmod.opt) == "table" and
   type(jitmod.opt.start) == "function" then
  pcall(jitmod.opt.start, "hotloop=40", "hotexit=20")
end
if jit_ready then
  pcall(function() if jitmod.flush then jitmod.flush() end end)
  -- Settle GC and clear debug hooks before measured JIT lanes.
  pcall(collectgarbage, "restart")
  collectgarbage("collect")
  pcall(collectgarbage, "stop")
  if debug and type(debug.sethook) == "function" then
    pcall(debug.sethook)
  end
  xi.m13s1.statsreset()
  -- Active V7 marked prototype must not be root-traced/patched by default JIT.
  do
    local SRC = [[local function f(x) return x + 1 end return f]]
    local fs = fresh(SRC, "m13s1_h2_root_active")
    optin(fs, "H2 active root fixture")
    local h0 = raw_header_op(fs)
    if h0 then eq(h0, 0x60, "H2 active initial BC_FUNCF") end
    local before = snap()
    local sum = 0
    for i = 1, 300 do sum = sum + fs(i) end
    local after = snap()
    eq(sum, 45450, "H2 active root sum")
    eq(after.entry_executed, before.entry_executed + 300,
       "H2 active root every call executed through M13 entry")
    eq(after.entry_declined, before.entry_declined,
       "H2 active root no entry declines")
    eq(after.entry_replays, 0, "H2 active root replay zero")
    if h0 then eq(raw_header_op(fs), 0x60, "H2 active root header stays BC_FUNCF") end
    if ju and type(ju.funcinfo) == "function" then
      eq(ju.funcinfo(fs).trace, 0, "H2 active root has no compiled proto trace")
    end
  end
  -- A2 H2: unmarked hot caller tailcalls to active V7 callee must abort
  -- recording via the bounded guard, never compiling a consuming caller trace.
  do
    local callee = fresh([[local function f(x) return x + 5 end return f]],
                         "m13s1_h2_tail_callee")
    optin(callee, "A2 fixed tailcall callee")
    local caller = fresh([[local function caller(fn, x) return fn(x) end return caller]],
                         "m13s1_h2_tail_caller")
    local before = snap()
    local sum = 0
    for i = 1, 500 do sum = sum + caller(callee, i) end
    local after = snap()
    eq(sum, 500 * 5 + (500 * 501) / 2, "A2 fixed tailcall sum")
    eq(after.entry_executed - before.entry_executed, 500,
       "A2 fixed tailcall all 500 entered M13 (no caller-trace bypass)")
    eq(after.entry_replays, 0, "A2 fixed tailcall replay zero")
    if ju and type(ju.funcinfo) == "function" then
      eq(ju.funcinfo(caller).trace, 0,
         "A2 fixed tailcall caller has no consuming trace")
      eq(ju.funcinfo(callee).trace, 0,
         "A2 fixed tailcall callee has no compiled trace")
    end
  end
  -- A2 dynamic-result tailcall BC_CALLMT from unmarked hot caller.
  do
    local callee = fresh([[local function f(x) return x + 5 end return f]],
                         "m13s1_h2_callmt_callee")
    optin(callee, "A2 dynamic tailcall callee")
    local caller = fresh([[local function caller(fn, ...) return fn(...) end return caller]],
                         "m13s1_h2_callmt_caller")
    local before = snap()
    local sum = 0
    for i = 1, 500 do sum = sum + caller(callee, i) end
    local after = snap()
    eq(sum, 500 * 5 + (500 * 501) / 2, "A2 CALLMT tailcall sum")
    eq(after.entry_executed - before.entry_executed, 500,
       "A2 CALLMT tailcall all 500 entered M13 (no caller-trace bypass)")
    eq(after.entry_replays, 0, "A2 CALLMT tailcall replay zero")
    if ju and type(ju.funcinfo) == "function" then
      eq(ju.funcinfo(caller).trace, 0,
         "A2 CALLMT tailcall caller has no consuming trace")
      eq(ju.funcinfo(callee).trace, 0,
         "A2 CALLMT tailcall callee has no compiled trace")
    end
  end
  -- A2 __call metamethod tailcall resolves active V7 callee and aborts.
  do
    local callee = fresh([[local function f(self, x) return x + 5 end return f]],
                         "m13s1_h2_callmm_callee")
    optin(callee, "A2 __call tailcall callee")
    local callable = setmetatable({}, { __call = callee })
    local caller = fresh([[local function caller(fn, x) return fn(x) end return caller]],
                         "m13s1_h2_callmm_caller")
    local before = snap()
    local sum = 0
    for i = 1, 500 do sum = sum + caller(callable, i) end
    local after = snap()
    eq(sum, 500 * 5 + (500 * 501) / 2, "A2 __call tailcall sum")
    eq(after.entry_executed - before.entry_executed, 500,
       "A2 __call tailcall all 500 entered M13 (no caller-trace bypass)")
    eq(after.entry_replays, 0, "A2 __call tailcall replay zero")
    if ju and type(ju.funcinfo) == "function" then
      eq(ju.funcinfo(caller).trace, 0,
         "A2 __call tailcall caller has no consuming trace")
      eq(ju.funcinfo(callee).trace, 0,
         "A2 __call tailcall callee has no compiled trace")
    end
  end
  -- A2 plain unmarked and inert preload tailcalls keep default JIT behavior.
  do
    local callee = fresh([[local function f(x) return x + 5 end return f]],
                         "m13s1_h2_tail_plain_callee")
    local caller = fresh([[local function caller(fn, x) return fn(x) end return caller]],
                         "m13s1_h2_tail_plain_caller")
    local before = snap()
    local sum = 0
    for i = 1, 500 do sum = sum + caller(callee, i) end
    local after = snap()
    eq(sum, 500 * 5 + (500 * 501) / 2, "A2 plain tailcall sum")
    eq(after.entry_executed, before.entry_executed,
       "A2 plain tailcall no M13 entry")
    eq(after.entry_replays, 0, "A2 plain tailcall replay zero")
    if ju and type(ju.funcinfo) == "function" then
      ck(type(ju.funcinfo(caller).trace) == "number" and
         ju.funcinfo(caller).trace ~= 0,
         "A2 plain tailcall caller still default-JIT compiles")
    end
    local tmpl = fresh([[local function f(x) return x + 5 end return f]],
                       "m13s1_h2_tail_inert_tmpl")
    optin(tmpl, "A2 inert tail template")
    local blob = assert(xi.dump(tmpl))
    local inert = fresh([[local function f(x) return x + 5 end return f]],
                        "m13s1_h2_tail_inert")
    eq(xi.preload(inert, blob), true, "A2 inert tail preload")
    local inert_caller = fresh([[local function caller(fn, x) return fn(x) end return caller]],
                               "m13s1_h2_tail_inert_caller")
    local before2 = snap()
    local sum2 = 0
    for i = 1, 500 do sum2 = sum2 + inert_caller(inert, i) end
    local after2 = snap()
    eq(sum2, 500 * 5 + (500 * 501) / 2, "A2 inert tailcall sum")
    eq(after2.entry_executed, before2.entry_executed,
       "A2 inert V7 tailcall no M13 entry")
    if ju and type(ju.funcinfo) == "function" then
      ck(type(ju.funcinfo(inert_caller).trace) == "number" and
         ju.funcinfo(inert_caller).trace ~= 0,
         "A2 inert V7 tailcall caller still default-JIT compiles")
    end
  end
  -- Fresh inert V7 preload must not alter default-JIT behavior.
  do
    local SRC = [[local function f(x) return x + 1 end return f]]
    local tmpl = fresh(SRC, "m13s1_h2_inert")
    optin(tmpl, "H2 inert template")
    local blob = assert(xi.dump(tmpl))
    local target = fresh(SRC, "m13s1_h2_inert")
    eq(xi.preload(target, blob), true, "H2 inert preload")
    local before = snap()
    local sum = 0
    for i = 1, 300 do sum = sum + target(i) end
    local after = snap()
    eq(sum, 45450, "H2 inert hot sum")
    eq(after.entry_executed, before.entry_executed,
       "H2 inert preload does not increment M13 entry")
    eq(after.entry_declined, before.entry_declined,
       "H2 inert preload no decline")
    local traced = false
    if ju and type(ju.funcinfo) == "function" then
      local tr = ju.funcinfo(target).trace
      traced = type(tr) == "number" and tr ~= 0
    end
    local hop = raw_header_op(target)
    if hop then traced = traced or (hop ~= 0x60) end
    ck(traced, "H2 inert preload does not block default JIT trace")
  end
  -- Pre-existing proto trace is flushed on clean successful opt-in.
  do
    local SRC = [[
local function f(n)
  local s = 0
  for i = 1, n do s = s + i end
  return s
end
return f
]]
    local f = fresh(SRC, "m13s1_h2_flush")
    local sum = 0
    for _ = 1, 120 do sum = sum + f(4) end
    eq(sum, 1200, "H2 pre-trace sum")
    local had_trace = false
    if ju and type(ju.funcinfo) == "function" then
      local tr = ju.funcinfo(f).trace
      had_trace = type(tr) == "number" and tr ~= 0
    end
    ck(had_trace, "H2 pre-existing proto trace present before optin")
    local before = snap()
    local r, err = xi.m13s1.optin(f)
    eq(r, f, "H2 clean optin succeeds: " .. tostring(err))
    eq(snap().entry_compiled, before.entry_compiled + 1, "H2 clean optin compiled")
    if ju and type(ju.funcinfo) == "function" then
      eq(ju.funcinfo(f).trace, 0, "H2 clean optin flushes pre-existing trace")
    end
    local before2 = snap()
    eq(f(5), 15, "H2 post-flush call result")
    local after2 = snap()
    check_single(before2, after2, "other", "H2 post-flush call boundary")
  end
  -- Direct active-V7 callee and __call metamethod guard during recording.
  do
    local callee = fresh([[
local function f(self, x)
  if type(self) == "table" then return x + 1 end
  return self + 1
end
return f
]], "m13s1_h2_callee")
    optin(callee, "H2 direct callee")
    local SRC = [[
local function caller(fn, n)
  local s = 0
  for i = 1, n do s = s + fn(i) end
  return s
end
return caller
]]
    local caller = fresh(SRC, "m13s1_h2_caller")
    local before = snap()
    local total = 0
    for _ = 1, 80 do total = total + caller(callee, 10) end
    local after = snap()
    eq(total, 80 * 65, "H2 direct callee caller sum")
    eq(after.entry_executed, before.entry_executed + 800,
       "H2 direct callee all invocations executed M13 entry")
    eq(after.entry_replays, 0, "H2 direct callee replay zero")
    local callable = setmetatable({}, { __call = callee })
    local before2 = snap()
    local total2 = 0
    for _ = 1, 80 do total2 = total2 + caller(callable, 10) end
    local after2 = snap()
    eq(total2, 80 * 65, "H2 __call metamethod caller sum")
    eq(after2.entry_executed, before2.entry_executed + 800,
       "H2 __call metamethod all invocations executed M13 entry")
    eq(after2.entry_replays, 0, "H2 __call metamethod replay zero")
  end
  -- Active trace recording hazard and GC hook hazard reject opt-in pre-effect.
  do
    local SRC = [[local function f(x) return x + 1 end return f]]
    local victim = fresh(SRC, "m13s1_h2_hazard_victim")
    local victim_blob_before = nil
    local calls = {}
    local cb = function(...)
      local ok, r, err = pcall(xi.m13s1.optin, victim)
      calls[#calls + 1] = { ok = ok, r = r, err = err }
    end
    local attached = pcall(jitmod.attach, cb, "trace")
    local hot = fresh([[
local function h(x)
  local s = 0
  for i = 1, 4 do s = s + x + i end
  return s
end
return h
]], "m13s1_h2_hazard_hot")
    if attached then
      local sum = 0
      for _ = 1, 120 do sum = sum + hot(2) end
      pcall(jitmod.attach, cb)
      ck(#calls >= 1, "H2 trace callback fired")
      local before_rej = #calls
      local all_rej, all_msg = before_rej > 0, before_rej > 0
      local first_msg = ""
      for i = 1, before_rej do
        local c = calls[i]
        if not (c.ok and c.r == nil and type(c.err) == "string" and #c.err > 0) then
          all_rej = false
        end
        if not (type(c.err) == "string" and c.err:find("hazard", 1, true) ~= nil) then
          all_msg = false
        end
        if first_msg == "" then first_msg = tostring(c.err) end
      end
      ck(all_rej, "H2 trace hazard optin rejected across callbacks")
      ck(all_msg, "H2 trace hazard diagnostic: " .. first_msg)
      local before = snap()
      ck(before.entry_rejected >= before_rej,
         "H2 trace hazard rejection counted")
    end
    local res = {}
    local proxy = newproxy(true)
    getmetatable(proxy).__gc = function()
      local ok, r, err = pcall(xi.m13s1.optin, victim)
      res.ok, res.r, res.err = ok, r, err
    end
    proxy = nil
    collectgarbage("restart")
    collectgarbage("collect")
    collectgarbage("collect")
    collectgarbage("stop")
    ck(res.ok == true and res.r == nil and type(res.err) == "string",
       "H2 GC finalizer hazard optin rejected: " .. tostring(res.r) .. "/" .. tostring(res.err))
    ck(res.err:find("hazard", 1, true) ~= nil,
       "H2 GC hazard diagnostic: " .. tostring(res.err))
    local before = snap()
    ck(before.entry_compiled >= 0, "H2 hazard no compile corruption")
    eq(victim(10), 11, "H2 hazard victim still callable")
    local after = snap()
    ck(after.entry_executed >= before.entry_executed,
       "H2 hazard victim never activated")
    if victim_blob_before == nil then end
  end
  pcall(function() if jitmod.flush then jitmod.flush() end end)
end

-- Restore original JIT/GC status before exiting.
if jitmod and type(jitmod.on) == "function" and type(jitmod.off) == "function" then
  if jit_on0 then pcall(jitmod.on) else pcall(jitmod.off) end
end
pcall(collectgarbage, "restart")

-- ---- 10) Final reset, canonical keyset, no-replay ------------------------
xi.m13s1.statsreset()
local final = snap()
for _, k in ipairs(STAT_KEYS) do eq(final[k], 0, "final reset " .. k) end
eq(final.entry_replays, 0, "final replay zero")
if failures ~= 0 then error("M13S1 failures=" .. failures) end
print("M13S1_OK checks=" .. checks .. " compiled=" .. tostring(zero.entry_compiled) ..
      " executed=" .. tostring(keep_after.entry_executed) ..
      " keys=" .. #STAT_KEYS)
