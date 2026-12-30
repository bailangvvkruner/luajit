-- M12-S2 implementation test: distinct runtime-only xi.m12s2 whole-function
-- entry for bounded raw LEN and guarded CAT fast paths through official
-- helpers, exact-PC deopt/no-replay, noncomposition, mode separation,
-- v6/format-4 serialization, fail-closed mutations, and default/-joff identity.
local xi = require("jit.xi")
local bit = require("bit")
assert(type(xi) == "table")
assert(type(xi.m12s2) == "table")
assert(type(xi.m12s2.optin) == "function")
assert(type(xi.m12s2.stats) == "function")
assert(type(xi.m12s2.statsreset) == "function")
assert(type(xi.m11) == "table" and type(xi.m11.optin) == "function")
assert(type(xi.m11s2) == "table" and type(xi.m11s2.optin) == "function")
assert(type(xi.m12s1) == "table" and type(xi.m12s1.optin) == "function")

-- Keep hot counter assertions deterministic in both default and -joff lanes;
-- traces can inline bytecode calls and bypass the runtime-only entry hooks.
-- Restore the original JIT state before returning.
local jit_ok0, jitmod0 = pcall(require, "jit")
local jit_on0 = jit_ok0 and type(jitmod0.status) == "function" and
                jitmod0.status()
if jit_on0 then jitmod0.off() end

local function fresh(src)
  return assert(loadstring(src))()
end

local function s12()
  return xi.m12s2.stats()
end

local function s1()
  return xi.m11.stats()
end

local function s2()
  return xi.m11s2.stats()
end

local function sm12()
  return xi.m12s1.stats()
end

local STAT_KEYS = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
  "entry_postcommit_deopts", "entry_cat_commits", "entry_len_commits",
}

local function check_stat_keys(t, expected, label)
  local seen = {}
  local n = 0
  for k, v in pairs(t) do
    assert(type(k) == "string", label .. ": non-string key")
    assert(type(v) == "number", label .. ": non-number value for " .. k)
    assert(seen[k] == nil, label .. ": duplicate key " .. k)
    seen[k] = true
    n = n + 1
  end
  assert(n == #expected, label .. ": key count " .. n .. " expected " ..
         #expected)
  for i = 1, #expected do
    assert(seen[expected[i]] ~= nil, label .. ": missing key " ..
           expected[i])
  end
end

local function snap(t)
  local o = {}
  for k, v in pairs(t) do o[k] = v end
  return o
end

local function same_stats(a, b, label)
  for k, v in pairs(a) do
    assert(b[k] == v, label .. ": changed key " .. k .. " from " ..
           tostring(v) .. " to " .. tostring(b[k]))
  end
  for k, v in pairs(b) do
    assert(a[k] == v, label .. ": added key " .. k .. "=" .. tostring(v))
  end
end

local function opt(f, label)
  local c0 = s12().entry_compiled
  local r, err = xi.m12s2.optin(f)
  assert(r == f, (label or "M12S2") .. " optin failed: " .. tostring(err))
  assert(s12().entry_compiled == c0 + 1,
         (label or "M12S2") .. " compile counter did not increment once")
  assert(s12().entry_replays == 0, "M12S2 replay during optin")
  return f
end

local function reject(f_or_src, label, needle)
  local f = type(f_or_src) == "string" and fresh(f_or_src) or f_or_src
  local before = s12()
  local ok, r, err = pcall(xi.m12s2.optin, f)
  local after = s12()
  assert(ok, label .. ": optin threw: " .. tostring(err))
  assert(r == nil and type(err) == "string" and #err > 0,
         label .. ": expected nil+error, got " .. tostring(r) .. "/" ..
         tostring(err))
  assert(after.entry_rejected == before.entry_rejected + 1,
         label .. ": rejected counter did not increment")
  assert(after.entry_compiled == before.entry_compiled,
         label .. ": rejection counted as compiled")
  assert(after.entry_executed == before.entry_executed and
         after.entry_deopts == before.entry_deopts and
         after.entry_declined == before.entry_declined,
         label .. ": rejection changed execution counters")
  assert(after.entry_replays == 0, label .. ": rejection replayed")
  if needle then
    assert(err:find(needle, 1, true), label .. ": error lacks " ..
           tostring(needle) .. ": " .. tostring(err))
  end
  return err, after, f
end

local function u32le(s, o)
  local a, b, c, d = s:byte(o + 1, o + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end

local function put_u32le(s, o, v)
  local bytes = {}
  for i = 0, 3 do
    bytes[#bytes + 1] = string.char(bit.band(bit.rshift(v, i * 8), 0xff))
  end
  return s:sub(1, o) .. table.concat(bytes) .. s:sub(o + 5)
end

local function crc32(s)
  local crc = 0xffffffff
  for i = 1, #s do
    crc = bit.bxor(crc, s:byte(i))
    for _ = 1, 8 do
      local lsb = bit.band(crc, 1)
      crc = bit.rshift(crc, 1)
      if lsb ~= 0 then crc = bit.bxor(crc, 0xedb88320) end
    end
  end
  return bit.bxor(crc, 0xffffffff)
end

local function fix_crc(blob)
  local c = crc32(blob:sub(49))
  if c < 0 then c = c + 4294967296 end
  return put_u32le(blob, 16, c)
end

local function hdr_info(blob)
  assert(type(blob) == "string" and #blob >= 48 and
         blob:sub(1, 4) == "XIB1", "not a XIB1 blob")
  return {
    format = u32le(blob, 4), version = u32le(blob, 8),
    payload_len = u32le(blob, 12), checksum = u32le(blob, 16),
    sizebc = u32le(blob, 20), sizekgc = u32le(blob, 24),
    numparams = u32le(blob, 28), framesize = u32le(blob, 32),
    flags = u32le(blob, 36), hash_lo = u32le(blob, 40),
  }
end

local function v6_layout(blob)
  local h = hdr_info(blob)
  assert(h.format == 4 and h.version == 6, "expected v6 format4")
  local p = 48
  local c = {}
  for i = 1, 11 do c[i] = u32le(blob, p + (i - 1) * 4) end
  local blocks = p + 44
  local insns = blocks + c[2] * 44
  local after_insns = insns + c[3] * 28
  local phis = after_insns
  local phiargs = phis + c[4] * 16
  local preds = phiargs + c[5] * 4
  local consts = preds + c[6] * 4
  local opargs = consts + c[7] * 16
  local paramreq = opargs + c[9] * 4
  local defslots = paramreq + h.numparams
  local loops = defslots + c[10] * 8
  return {
    h = h, nblocks = c[2], ninsns = c[3], nphis = c[4],
    nphiargs = c[5], npreds = c[6], nconsts = c[7], ndefs = c[8],
    nopargs = c[9], ndefslots = c[10], nloops = c[11],
    blocks = blocks, insns = insns, phis = phis, phiargs = phiargs,
    preds = preds, consts = consts, opargs = opargs,
    defslots = defslots, loops = loops,
  }
end

local function find_insn(blob, lay, op)
  for i = 0, lay.ninsns - 1 do
    local off = lay.insns + i * 28
    if u32le(blob, off) == op then return off, i end
  end
  return nil
end

local function with_payload_mut(blob, off, val)
  return fix_crc(put_u32le(blob, off, val))
end

local function preload_must_reject(target, blob, label, needle)
  local b = s12()
  local ok, r, err = pcall(xi.preload, target, blob)
  local a = s12()
  assert(ok, label .. ": preload threw: " .. tostring(err))
  assert(r == nil and type(err) == "string" and #err > 0,
         label .. ": expected nil+error, got " .. tostring(r) .. "/" ..
         tostring(err))
  assert(a.entry_compiled == b.entry_compiled and
         a.entry_executed == b.entry_executed and
         a.entry_deopts == b.entry_deopts and
         a.entry_rejected == b.entry_rejected,
         label .. ": rejection changed counters")
  if needle then
    assert(err:find(needle, 1, true), label .. ": error lacks " ..
           tostring(needle) .. ": " .. tostring(err))
  end
  return err, a
end

local function cmp_call(fo, fx, label, ...)
  local ok1, v1 = pcall(fo, ...)
  local ok2, v2 = pcall(fx, ...)
  assert(ok1 == ok2, label .. ": status mismatch " .. tostring(v1) ..
         " / " .. tostring(v2))
  if ok1 then
    assert(v1 == v2, label .. ": value mismatch " ..
           tostring(v1) .. " / " .. tostring(v2))
  else
    assert(v1 == v2, label .. ": error mismatch " ..
           tostring(v1) .. " / " .. tostring(v2))
  end
  return v1, v2
end

local function oracle_opt(src, label)
  local fo = fresh(src)
  local fx = fresh(src)
  opt(fx, label)
  return fo, fx
end

do
-- P03/P12 initial key shape/reset isolation.
xi.m11.statsreset()
xi.m11s2.statsreset()
xi.m12s1.statsreset()
xi.m12s2.statsreset()
xi.statsreset()
check_stat_keys(s12(), STAT_KEYS, "xi.m12s2.stats()")
check_stat_keys(s1(), {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
}, "xi.m11.stats()")
check_stat_keys(s2(), {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
}, "xi.m11s2.stats()")
for k, v in pairs(s12()) do
  assert(v == 0, "initial M12-S2 counter " .. k .. " nonzero: " ..
         tostring(v))
end
assert(s12().entry_replays == 0)
end

do
-- P03 API identity, idempotence, non-function/type rejections, entry decline.
local f_add = fresh([[
local function f(x) return x + 1 end
return f
]])
opt(f_add, "pure add")
assert(debug.getinfo(f_add, "S").what == "Lua", "M12-S2 must not wrap")
local c0 = s12().entry_compiled
assert(xi.m12s2.optin(f_add) == f_add)
assert(xi.m12s2.optin(f_add) == f_add)
assert(s12().entry_compiled == c0, "idempotent opt-in incremented compiled")
collectgarbage("collect")
assert(f_add(4) == 5 and s12().entry_executed == 1)
assert(s12().entry_replays == 0)
assert(reject(42, "non-function", "expected a Lua function"))
assert(reject([[
local function f(...) return ... end
return f
]], "vararg", "unsupported flags"))
assert(reject([[
local function f() local function g() return 1 end return g() end
return f
]], "child proto", "unsupported flags"))
-- Rejected mixed/effect shapes stay callable and uncorrupted, fail closed.
local f_mixed = fresh([[
local function f(a, b)
  local t = {}
  return a .. b
end
return f
]])
reject(f_mixed, "mixed TNEW+CAT", nil)
collectgarbage("collect")
assert(f_mixed("x", "y") == "xy", "mixed shape bytecode changed")
assert(s12().entry_executed == 1)
reject(f_mixed, "repeat mixed reject")
assert(f_mixed("z", "w") == "zw")
-- Entry declines on active hook and non-main thread (coroutine).
local f_d = fresh([[
local function f(a, b) return a .. b end
return f
]])
opt(f_d, "decline target")
local hookn = 0
local function hook() hookn = hookn + 1 end
debug.sethook(hook, "l")
local d0 = s12()
assert(f_d("h", "k") == "hk")
debug.sethook()
assert(hookn > 0, "hook did not run on declined entry")
assert(s12().entry_declined > d0.entry_declined,
       "hook entry decline not counted")
assert(s12().entry_executed == d0.entry_executed,
       "hook entry should not execute LXIR")
local co = coroutine.create(function()
  return f_d("co", "routine")
end)
local cok, cres = coroutine.resume(co)
assert(cok and cres == "coroutine", "coroutine call mismatch")
assert(s12().entry_declined > d0.entry_declined,
       "coroutine entry decline not counted")
-- NOJIT prototype rejection.
local okj, jitmod = pcall(require, "jit")
if okj then
  local f_nj = fresh([[
local function f(a, b) return a .. b end
return f
]])
  pcall(jitmod.off, f_nj)
  local nj_r, nj_e = xi.m12s2.optin(f_nj)
  assert(nj_r == nil and type(nj_e) == "string" and
         nj_e:find("unsupported flags", 1, true),
         "PROTO_NOJIT must reject: " .. tostring(nj_e))
end
end

do
-- P03/P12 canonical reset isolation across all runtime namespaces.
local before_m12 = snap(s12())
xi.m12s2.statsreset()
local zero = snap(s12())
for k, v in pairs(zero) do
  assert(v == 0, "statsreset left " .. k .. "=" .. tostring(v))
end
assert(before_m12.entry_compiled > 0 or
       before_m12.entry_rejected > 0)
local f_iso = fresh([[
local function f(a, b) return a .. b end
return f
]])
opt(f_iso, "isolation")
assert(f_iso("a", "b") == "ab")
local keep = snap(s12())
local keep1, keep2, keepm = snap(s1()), snap(s2()), snap(sm12())
xi.m11.statsreset()
xi.m11s2.statsreset()
xi.m12s1.statsreset()
xi.statsreset()
same_stats(s12(), keep, "other statsreset vs M12-S2")
same_stats(s1(), keep1, "M12 reset vs M11")
same_stats(s2(), keep2, "M12 reset vs M11-S2")
same_stats(sm12(), keepm, "M12 reset vs M12-S1")
xi.m11.statsreset()
xi.m11s2.statsreset()
xi.m12s1.statsreset()
xi.statsreset()
assert(s12().entry_replays == 0)
end

do
-- P04 LEN differential raw string/table semantics and guard rejection.
local SRC = [[
local function f(x) return #x end
return f
]]
local fo, fx = oracle_opt(SRC, "LEN differential")
collectgarbage("collect")
local strings = {
  "", "abc", "\0a", "a\0b", "\255\0\254", string.rep("x", 1000),
  string.rep("ab", 40) .. tostring({}), string.char(0, 1, 2, 255),
  ("long-interned-"):rep(3),
}
for i = 1, #strings do
  local before = s12()
  cmp_call(fo, fx, "LEN string " .. i, strings[i])
  assert(s12().entry_len_commits == before.entry_len_commits + 1,
         "LEN string commit counter: " .. i)
  assert(s12().entry_cat_commits == before.entry_cat_commits,
         "LEN changed cat_commits")
end
collectgarbage("collect")
local tabs = {
  {}, { 1 }, { 1, 2 }, { 1, 2, 3 }, { 1, 2, 3, 4 },
  { [1] = 1, [3] = 3 }, { [1] = 1, [2] = nil, [4] = 4 },
  { a = 1, b = 2 }, { [1] = 1, [2] = 2, x = 3 },
  { [0] = 5, [1] = 6, [2] = 7 }, { [1] = 1, [2] = 2, [3] = nil },
  { [1] = 1, [2] = 2, [4] = 4 }, { [1] = 1, [2] = nil, [3] = nil, [4] = 4 },
  { [0] = 0 }, { [-1] = 1 }, { [1.5] = 1 }, { ["1"] = 1 }, { ["x"] = 1 },
  { 1, 2, 3, nil, 5 }, { [100000] = 1 }, { [1] = 1, [3] = 3, [5] = 5 },
}
for i = 1, #tabs do
  local before = s12()
  cmp_call(fo, fx, "LEN table " .. i, tabs[i])
  assert(s12().entry_len_commits == before.entry_len_commits + 1,
         "LEN table commit counter: " .. i)
  assert(s12().entry_cat_commits == before.entry_cat_commits)
end
-- Table metatable forms always decline pre-effect; compare against bytecode.
collectgarbage("collect")
local meta_cases = {
  function() return setmetatable({ 1, 2 }, { __len = function() return 99 end }) end,
  function() return setmetatable({}, { __len = function() error("lenerr") end }) end,
  function() return setmetatable({ 7 }, { __len = 42 }) end,
  function() return setmetatable({ 8 }, {}) end,
  function() return setmetatable({ 1, 2, 3 }, getmetatable("")) end,
}
for i = 1, #meta_cases do
  local before = s12()
  local ok1, v1 = pcall(fo, meta_cases[i]())
  local ok2, v2 = pcall(fx, meta_cases[i]())
  assert(ok1 == ok2, "LEN meta status " .. i .. ": " .. tostring(v1) ..
         "/" .. tostring(v2))
  assert(v1 == v2, "LEN meta value " .. i)
  assert(s12().entry_len_commits == before.entry_len_commits,
         "LEN meta committed: " .. i)
  assert(s12().entry_deopts > before.entry_deopts,
         "LEN meta deopt missing: " .. i)
end
-- Non-str/non-table values decline and produce exact bytecode errors.
local badvals = { true, false, function() end }
for i = 1, #badvals do
  local before = s12()
  local ok1, v1 = pcall(fo, badvals[i])
  local ok2, v2 = pcall(fx, badvals[i])
  assert(not ok1 and not ok2, "LEN bad type should error")
  assert(v1 == v2, "LEN bad type error mismatch: " .. tostring(v1) ..
         "/" .. tostring(v2))
  assert(s12().entry_len_commits == before.entry_len_commits)
  assert(s12().entry_deopts > before.entry_deopts)
end
-- Embedded result use, overwritten source slot, and post-LEN TGETV raw/deopt.
local f_chain = fresh([[
local function f(x) local n = #x; return n + 1 end
return f
]])
opt(f_chain, "LEN result used")
assert(f_chain("abcd") == 5 and f_chain({ 1, 2 }) == 3)
assert(pcall(f_chain, true) == false)
local f_self = fresh([[
local function f(x) x = #x; return x end
return f
]])
opt(f_self, "LEN A==D")
assert(f_self("abc") == 3 and f_self({ 1, 2, 3, 4 }) == 4)
local f_tget = fresh([[
local function f(t, x) return t[#x] end
return f
]])
opt(f_tget, "LEN then TGETV")
local tab1 = { three = 3 }
assert(f_tget(tab1, "abc") == nil) -- key "three" vs index 3
assert(f_tget({ [3] = "three" }, "abc") == "three")
assert(f_tget({ [2] = "two" }, { 1, 2 }) == "two")
-- TGETV metatable declines after pure LEN commit; postcommit stays zero.
local mt_t = setmetatable({}, { __index = function() return "meta" end })
collectgarbage("collect")
local before = s12()
assert(f_tget(mt_t, "abc") == "meta")
assert(s12().entry_len_commits == before.entry_len_commits + 1)
assert(s12().entry_deopts > before.entry_deopts)
assert(s12().entry_postcommit_deopts == before.entry_postcommit_deopts,
       "pure LEN must not count postcommit deopt")
assert(s12().entry_replays == 0)
end

do
-- P05 CAT formatting, interning identity, operand windows, result use.
local SRC2 = [[
local function f(a, b) return a .. b end
return f
]]
local fo2, fx2 = oracle_opt(SRC2, "CAT binary")
local vals = {
  "", "a", "ab", "a\0b", "\255\0x", string.rep("q", 1000),
  0, 1, -1, 42, -2147483648, 2147483647, 1.5, 0.1, -1 / 3,
  1e-5, 1e-4, 1e14, 1e15, 1e100, math.huge, -math.huge, 0 / 0, -0 / 0,
}
for i = 1, #vals do
  for j = 1, #vals do
    if (i <= 7 and j <= 7) or (i > 7 and j > 7) or (i % 5 == 0) then
      local before = s12()
      local ok1, v1 = pcall(fo2, vals[i], vals[j])
      local ok2, v2 = pcall(fx2, vals[i], vals[j])
      assert(ok1 and ok2, "CAT binary failed: " .. i .. "," .. j)
      assert(v1 == v2, "CAT binary mismatch " .. i .. "," .. j .. ": " ..
             string.format("%q / %q", tostring(v1), tostring(v2)))
      assert(type(v2) == "string")
      if s12().entry_cat_commits == before.entry_cat_commits then
        assert(s12().entry_deopts > before.entry_deopts or
               s12().entry_declined > before.entry_declined,
               "CAT noncommit without deopt/decline count")
      end
    end
  end
end
assert(rawequal(fx2("a", "b"), "ab"), "CAT result must intern to 'ab'")
assert(rawequal(fx2("a", "\0b"), "a\0b"))
-- Multi-operand and nested result window.
local SRC3 = [[
local function f(a, b, c) return a .. b .. c end
return f
]]
local fo3, fx3 = oracle_opt(SRC3, "CAT ternary")
for _, t in ipairs({
  { "a", "b", "c" }, { 1, 2, 3 }, { "x", 12, "y" },
  { -0.0, 1.25, "\0" }, { "", "", "" }, { math.huge, "z", -1 },
}) do
  cmp_call(fo3, fx3, "CAT ternary " .. tostring(t[1]), t[1], t[2], t[3])
end
local SRC_NEST = [[
local function f(a, b) local s = a .. b; return s .. s end
return f
]]
local fo4, fx4 = oracle_opt(SRC_NEST, "CAT nested")
cmp_call(fo4, fx4, "CAT nested 1", "a", "b")
cmp_call(fo4, fx4, "CAT nested 2", 12, -3.5)
local SRC_USE2 = [[
local function f(a, b) local s = a .. b; return (s == (a .. b)) end
return f
]]
local fo6, fx6 = oracle_opt(SRC_USE2, "CAT compare result")
collectgarbage("collect")
local b6 = s12()
assert(fo6("a", "bc") == fx6("a", "bc"))
assert(s12().entry_cat_commits >= b6.entry_cat_commits + 2)
assert(fo6("x", "y") == fx6("x", "y"))
local SRC_USE3 = [[
local function f(a, b) local s = a .. b; return s == "ab" end
return f
]]
local fo7, fx7 = oracle_opt(SRC_USE3, "CAT constant compare")
assert(fo7("a", "b") == fx7("a", "b"))
assert(fx7("a", "b") == true)
local SRC_TGET = [[
local function f(t, a, b) local s = a .. b; return t[s] end
return f
]]
local fo8, fx8 = oracle_opt(SRC_TGET, "CAT result TGETV")
local rawt = { ab = 7 }
collectgarbage("collect")
assert(fo8(rawt, "a", "b") == 7 and fx8(rawt, "a", "b") == 7)
assert(fo8(rawt, "a", "c") == nil and fx8(rawt, "a", "c") == nil)
local mtt = setmetatable({}, { __index = function() return 99 end })
collectgarbage("collect")
local b8 = s12()
assert(fo8(mtt, "a", "b") == fx8(mtt, "a", "b"))
assert(fx8(mtt, "a", "b") == 99)
assert(s12().entry_cat_commits == b8.entry_cat_commits + 2,
       "CAT before TGETV meta should commit each call")
assert(s12().entry_postcommit_deopts >= b8.entry_postcommit_deopts + 2,
       "post-CAT TGETV deopt must count postcommit")
assert(s12().entry_replays == 0)
end

do
-- P05/P08 CAT metamethod/non-str-num/buffer/string-metatable delegation.
local f_cat = fresh([[
local function f(a, b) return a .. b end
return f
]])
opt(f_cat, "CAT delegation")
local mtcat = {
  __concat = function(a, b)
    local sa = type(a) == "table" and "T" or tostring(a)
    local sb = type(b) == "table" and "T" or tostring(b)
    return sa .. "+" .. sb
  end,
}
local tcat = setmetatable({}, mtcat)
local fo_cat = fresh([[
local function f(a, b) return a .. b end
return f
]])
local before = s12()
assert(f_cat("a", tcat) == "a+T" and fo_cat("a", tcat) == "a+T")
assert(f_cat(tcat, "b") == "T+b" and fo_cat(tcat, "b") == "T+b")
assert(s12().entry_cat_commits == before.entry_cat_commits,
       "metamethod CAT must decline pre-effect")
assert(s12().entry_deopts > before.entry_deopts)
assert(s12().entry_postcommit_deopts == before.entry_postcommit_deopts)
-- Erroring and non-callable __concat.
local errmt = setmetatable({}, { __concat = function() error("catmm") end })
local badmt = setmetatable({}, { __concat = 42 })
for _, mm in ipairs({ errmt, badmt }) do
  local b = s12()
  local ok1, v1 = pcall(fo_cat, "a", mm)
  local ok2, v2 = pcall(f_cat, "a", mm)
  assert(ok1 == ok2 and v1 == v2,
         "CAT mm error mismatch: " .. tostring(v1) .. "/" .. tostring(v2))
  assert(s12().entry_cat_commits == b.entry_cat_commits)
end
-- Nil/boolean/function operands decline to bytecode errors.
for _, bad in ipairs({ true, false, function() end }) do
  local b = s12()
  local ok1, v1 = pcall(fo_cat, "a", bad)
  local ok2, v2 = pcall(f_cat, "a", bad)
  assert(not ok1 and not ok2 and v1 == v2,
         "CAT bad operand mismatch: " .. tostring(v1) .. "/" .. tostring(v2))
  assert(s12().entry_cat_commits == b.entry_cat_commits)
end
-- Buffer operands decline but bytecode helper fast path handles them.
local okbuf, bufmod = pcall(require, "string.buffer")
if okbuf and type(bufmod) == "table" and type(bufmod.new) == "function" then
  local buf = bufmod.new():put("buf")
  local b = s12()
  local ok1, v1 = pcall(fo_cat, "x", buf)
  local ok2, v2 = pcall(f_cat, "x", buf)
  assert(ok1 == ok2 and v1 == v2, "CAT buffer mismatch: " ..
         tostring(v1) .. "/" .. tostring(v2))
  assert(s12().entry_cat_commits == b.entry_cat_commits,
         "buffer CAT must not commit LXIR")
end
-- String metatable __concat is ignored by both VM fast path and LXIR fast path.
local smeta = getmetatable("")
if type(smeta) == "table" then
  local old = rawget(smeta, "__concat")
  rawset(smeta, "__concat", function() return "STRMETA" end)
  local okz, errz = pcall(function()
    local ok1, v1 = pcall(fo_cat, "a", "b")
    local ok2, v2 = pcall(f_cat, "a", "b")
    assert(ok1 and ok2 and v1 == "ab" and v2 == "ab",
           "string metatable __concat must be bypassed: " ..
           tostring(v1) .. "/" .. tostring(v2))
  end)
  if old == nil then rawset(smeta, "__concat", nil)
  else rawset(smeta, "__concat", old) end
  assert(okz, "string metatable test failed: " .. tostring(errz))
end
-- nil operand errors.
local b = s12()
local ok1, v1 = pcall(fo_cat, "a", nil)
local ok2, v2 = pcall(f_cat, "a", nil)
assert(not ok1 and not ok2 and v1 == v2)
assert(s12().entry_cat_commits == b.entry_cat_commits)
-- Long concatenation exercises tmpbuf growth; result matches oracle.
local longa = string.rep("A", 70000)
local longb = string.rep("B", 30000)
local lr1 = fo_cat(longa, longb)
local lr2 = f_cat(longa, longb)
assert(lr1 == lr2 and #lr2 == 100000)
assert(lr2:sub(1, 2) == "AA" and lr2:sub(-2) == "BB")
collectgarbage("collect")
assert(#f_cat(longa, longb) == 100000)
assert(s12().entry_replays == 0)
end

do
-- P05/P07 post-commit exact-PC deopt and A/B/C slot relations.
local SRC = [[
local function f(a, b, c)
  a = a .. b
  return a .. c
end
return f
]]
local fo, fx = oracle_opt(SRC, "CAT overlap A==B")
collectgarbage("collect")
-- First CAT has A in B..C window; accepted strings then commit second too.
cmp_call(fo, fx, "CAT A==B strings 1", "a", "b", "c")
cmp_call(fo, fx, "CAT A==B strings 2", 12, 3, "!")
local b1 = s12()
assert(fx("x", "y", "z") == "xyz")
assert(s12().entry_cat_commits == b1.entry_cat_commits + 2)
-- Second CAT guard fails on table c after first CAT commit.
local t = setmetatable({}, { __concat = function(a, b)
  return tostring(a):sub(1, 2) .. "MM"
end })
collectgarbage("collect")
local b2 = s12()
local ok1, v1 = pcall(fo, "p", "q", t)
local ok2, v2 = pcall(fx, "p", "q", t)
assert(ok1 == ok2 and v1 == v2,
       "post-CAT deopt mismatch: " .. tostring(v1) .. "/" .. tostring(v2))
assert(v2 == "pqMM", "post-CAT metamethod result expected pqMM, got " ..
       tostring(v2))
assert(s12().entry_cat_commits == b2.entry_cat_commits + 1,
       "first CAT must commit exactly once before later decline")
assert(s12().entry_postcommit_deopts == b2.entry_postcommit_deopts + 1,
       "post-CAT deopt must increment postcommit_deopts")
assert(s12().entry_deopts == b2.entry_deopts + 1)
assert(s12().entry_guard_failures == b2.entry_guard_failures + 1)
assert(s12().entry_executed == b2.entry_executed)
assert(s12().entry_replays == 0)
-- Same pattern with error in second CAT to compare exact error text.
local emt = setmetatable({}, { __concat = function() error("laterr") end })
collectgarbage("collect")
local b3 = s12()
local ok3, v3 = pcall(fx, "r", "s", emt)
assert(not ok3 and tostring(v3):find("laterr", 1, true))
assert(s12().entry_cat_commits == b3.entry_cat_commits + 1)
assert(s12().entry_postcommit_deopts == b3.entry_postcommit_deopts + 1)
-- Subsequent arithmetic guard deopt after CAT using parameter table operand
-- via TGETV (no verifier dtype rejection).
local SRC2 = [[
local function f(t, a, b)
  local s = a .. b
  return t[s]
end
return f
]]
local fo2, fx2 = oracle_opt(SRC2, "post-CAT TGETV deopt")
local mt = setmetatable({}, { __index = function(_, k)
  return "idx:" .. k
end })
local x1 = fo2(mt, "m", "n")
local x2 = fx2(mt, "m", "n")
assert(x1 == x2 and x2 == "idx:mn")
end

do
-- P05 loop compatibility: numeric loop PHI and loop-carried string CAT PHIs
-- execute through the V6 runtime PHI/slot path without replay.
local f_loop_cat = fresh([[
local function f(n, a)
  local i = 1
  while i <= n do
    local s = a .. i
    if s == "a2" then return 1 end
    i = i + 1
  end
  return 0
end
return f
]])
opt(f_loop_cat, "loop numeric PHI CAT")
local flo = fresh([[
local function f(n, a)
  local i = 1
  while i <= n do
    local s = a .. i
    if s == "a2" then return 1 end
    i = i + 1
  end
  return 0
end
return f
]])
for n = 0, 5 do
  assert(f_loop_cat(n, "a") == flo(n, "a"))
end
assert(f_loop_cat(3, "a") == 1 and f_loop_cat(3, "z") == 0)
local f_loop_len = fresh([[
local function f(n, x)
  local i = 1
  while i <= n do
    if #x == i then return i end
    i = i + 1
  end
  return 0
end
return f
]])
opt(f_loop_len, "loop numeric PHI LEN")
assert(f_loop_len(4, "abcd") == 4 and f_loop_len(4, { 1, 2 }) == 2)
local f_loop_str = fresh([[
local function f(n)
  local s = ""
  local i = 1
  while i <= n do
    s = s .. i
    i = i + 1
  end
  return s
end
return f
]])
local f_loop_str_o = fresh([[
local function f(n)
  local s = ""
  local i = 1
  while i <= n do
    s = s .. i
    i = i + 1
  end
  return s
end
return f
]])
collectgarbage("collect")
opt(f_loop_str, "loop string PHI CAT")
local lcb = s12().entry_cat_commits
for n = 0, 4 do
  assert(f_loop_str(n) == f_loop_str_o(n))
end
assert(f_loop_str(3) == "123")
-- Postcommit deopt inside loop (TGETV metatable) resumes exact loop PC and
-- bytecode continues once; no whole-function/loop replay.
local SRC_LOOPD = [[
local function f(n, t)
  local s = ""
  local i = 1
  while i <= n do
    s = s .. "x"
    if t[s] then return s end
    i = i + 1
  end
  return s
end
return f
]]
local flo_d_o = fresh(SRC_LOOPD)
local flo_d = fresh(SRC_LOOPD)
opt(flo_d, "loop postcommit deopt")
local mtl = setmetatable({}, { __index = function(_, k)
  return k == "xx"
end })
collectgarbage("collect")
local lb = s12()
local vd1 = flo_d_o(4, mtl)
local vd2 = flo_d(4, mtl)
assert(vd1 == vd2 and vd2 == "xx", "loop postcommit deopt value: " ..
       tostring(vd2))
assert(s12().entry_cat_commits == lb.entry_cat_commits + 1,
       "loop first CAT should commit once before in-loop deopt")
assert(s12().entry_postcommit_deopts == lb.entry_postcommit_deopts + 1,
       "loop postcommit deopt count")
assert(s12().entry_replays == 0)
end

do
-- P05/P10 noncomposition fail-closed: every M12-S1 effect op + other effects
-- rejects M12-S2 opt-in before marker/sidecar/effects; existing function roles.
local bad_srcs = {
  [[local function f(a,b) local t = {} return a .. b end return f]],
  [[local function f(a,b) local t = { 1 } return a .. b end return f]],
  [[local function f(a,b,t) t.x = 1 return a .. b end return f]],
  [[local function f(a,b,t) t[1] = 1 return a .. b end return f]],
  [[local function f(a,b,t) t[true] = 1 return a .. b end return f]],
  [[local function f(a,b) local function g() return 1 end return a .. b end return f]],
  [[local n = 1; local function f(a,b) n = 2; return #a .. b end return f]],
  [[local function f(a,b) g_m12s2 = 1 return a .. b end return f]],
  [[local function f(a,b) return (a..b) + #a end return f]],
  [[local function f(...) return #... end return f]],
}
for i, src in ipairs(bad_srcs) do
  local err = reject(src, "noncomposition " .. i, nil)
  assert(type(err) == "string" and #err > 0)
end
-- TNEW/TDUP/CALL in unreachable or dead branch still fail closed.
reject([[
local function f(a, b, x)
  if x then return a .. b end
  local t = {}
  return t
end
return f
]], "unreachable TNEW mixed", nil)
-- Upvalue read is admitted; global read is not.
local f_uv = fresh([[
local u = 12
local function f(a) return a .. u end
return f
]])
opt(f_uv, "GETUPVAL read")
assert(f_uv("v=") == "v=12")
local f_glob = fresh([[
local function f(a) return a .. tostring(g_m12s2_global) end
return f
]])
reject(f_glob, "CALL/global read", nil)
-- Existing non-allocating TGETV/S/B and arithmetic still admitted.
local f_reads = fresh([[
local function f(t, a, b)
  local x = t[a]
  local y = a + b
  return #t .. x .. y
end
return f
]])
opt(f_reads, "nonalloc ops + LEN/CAT")
local tr = { [1] = 7 }
-- Table key string through raw TGETV; arithmetic on numbers; LEN raw table.
local tr2 = setmetatable({}, { __index = function(_, k) return k end })
local vb = s12()
assert(f_reads(tr2, 1, 2) == "0" .. "1" .. "3")
assert(s12().entry_cat_commits >= vb.entry_cat_commits)
assert(s12().entry_replays == 0)
end

do
-- P07/P08 GC pressure/rooting/finalizer/weak probes around accepted calls.
local f_cat = fresh([[
local function f(a, b) return a .. b end
return f
]])
opt(f_cat, "GC pressure CAT")
local f_len = fresh([[
local function f(x) return #x end
return f
]])
opt(f_len, "GC pressure LEN")
local keep = {}
for i = 1, 800 do
  local a = string.rep("a", (i % 37) + 1) .. i
  local b = string.rep("b", (i % 11) + 1)
  local r = f_cat(a, b)
  assert(#r > 0 and r:sub(1, #a) == a)
  if i % 7 == 0 then keep[(i % 31) + 1] = r end
  local t = { i, [1] = i }
  local n = f_len(t)
  assert(n >= 1 and f_len(a) == #a)
  if i % 50 == 0 then collectgarbage("collect") end
end
collectgarbage("collect")
local cnt = 0
for k, v in pairs(keep) do assert(type(v) == "string") cnt = cnt + 1 end
assert(cnt > 0)
-- Weak tables and finalizer sentinel outside accepted calls.
local weak = setmetatable({}, { __mode = "v" })
local token = {}
weak.k = token
collectgarbage("collect")
assert(weak.k == token, "weak value unexpectedly cleared while rooted")
weak.k = nil
collectgarbage("collect")
assert(weak.k == nil, "weak value not cleared outside LXIR")
if type(newproxy) == "function" then
  local finalized = 0
  local px = newproxy(true)
  getmetatable(px).__gc = function() finalized = finalized + 1 end
  px = nil
  collectgarbage("collect")
  collectgarbage("collect")
  assert(finalized == 1, "finalizer did not run on forced collect")
  -- Between calls / before or after entry boundaries only.
  local r = f_cat("f", "gc")
  assert(r == "fgc" and finalized == 1)
  collectgarbage("collect")
  assert(finalized == 1)
end
assert(s12().entry_replays == 0)
end

do
-- P06/P07 GC stop/threshold guard boundary, forced GC, phases/hook state.
local SRC = [[
local function f(a, b) return a .. b end
return f
]]
local fo, fx = oracle_opt(SRC, "threshold guard")
local biga = string.rep("T", 2048)
local bigb = string.rep("U", 2048)
collectgarbage("collect")
collectgarbage("stop")
local keeper = {}
local pres0 = s12()
for i = 1, 3000 do
  keeper[(i % 256) + 1] = string.rep("x", 1024 + (i % 17))
  local before = s12()
  local ok1, v1 = pcall(fo, biga, bigb)
  local ok2, v2 = pcall(fx, biga, bigb)
  assert(ok1 and ok2 and v1 == v2, "threshold pressure mismatch at " .. i)
  if s12().entry_cat_commits == before.entry_cat_commits and
     s12().entry_deopts > before.entry_deopts then
    assert(s12().entry_postcommit_deopts ==
           before.entry_postcommit_deopts)
  end
end
assert(s12().entry_cat_commits > pres0.entry_cat_commits,
       "threshold pressure must observe accepted CAT commits")
assert(s12().entry_deopts > pres0.entry_deopts,
       "threshold pressure must observe guard deopts")
collectgarbage("restart")
collectgarbage("collect")
assert(fx("a", "b") == "ab")
-- GC phase probes around accepted calls after stop/restart/collect/step.
for i = 1, 40 do
  if i % 4 == 0 then collectgarbage("step") end
  if i % 9 == 0 then collectgarbage("collect") end
  assert(fx("p", tostring(i)) == "p" .. i)
  local okb = pcall(fx, { 1, 2 }, "q")
  assert(not okb, "table CAT must decline and error in bytecode")
end
-- Active debug hook forces entry decline and bytecode fallback; hook truthful.
local hn = 0
local function hk() hn = hn + 1 end
debug.sethook(hk, "l")
local hb = s12()
local okh, vh = pcall(fx, "h", "t")
debug.sethook()
assert(okh and vh == "ht")
assert(hn > 0, "hook not invoked on fallback")
assert(s12().entry_declined > hb.entry_declined)
assert(s12().entry_executed == hb.entry_executed)
-- Allocator-limit present forces entry decline pre-effect; bytecode fallback
-- remains exact and leaves cat/len commit counters unchanged.
collectgarbage("collect")
local oldlim = collectgarbage("getallocatorlimit")
local basealloc = collectgarbage("allocated")
collectgarbage("setallocatorlimit", basealloc + 4096)
local ab = s12()
assert(fx("l1", "l2") == "l1l2")
assert(s12().entry_declined > ab.entry_declined,
       "allocator limit must decline entry")
assert(s12().entry_cat_commits == ab.entry_cat_commits and
       s12().entry_len_commits == ab.entry_len_commits)
collectgarbage("setallocatorlimit", oldlim)
-- String-table headroom/load pressure with many live unique interned strings.
collectgarbage("collect")
local uniq = {}
for i = 1, 1200 do
  local s = string.rep("h", (i % 13) + 1) .. ":" .. i
  uniq[i] = s
  assert(fx(s, "!") == s .. "!")
end
uniq = nil
collectgarbage("collect")
-- stop GC state probe: accepted or guard-declined must still be exact.
collectgarbage("stop")
assert(fx("s", "t") == "st")
collectgarbage("restart")
collectgarbage("collect")
assert(fx("r", "s") == "rs")
assert(s12().entry_replays == 0)
end

do
-- P09 serialization V4/V5 legacy byte identity + v6 format4 identity.
collectgarbage("collect")
-- V4 legacy sidecar via M11 optin.
local f_v4 = fresh([[
local function f(x) return x + 1 end
return f
]])
assert(xi.m11.optin(f_v4) == f_v4)
local v4blob = assert(xi.dump(f_v4))
local v4h = hdr_info(v4blob)
assert(v4h.format == 2 and v4h.version == 4 and v4h.flags == 0,
       "V4 dump must stay format2 version4 flags0")
assert(xi.dump(f_v4) == v4blob)
local f_v4_fresh = fresh([[
local function f(x) return x + 1 end
return f
]])
local p4 = xi.preload(f_v4_fresh, v4blob)
assert(p4 == true, "fresh V4 preload failed")
assert(xi.dump(f_v4_fresh) == v4blob, "fresh V4 redump identity")
local e4 = xi.stats().compiled
-- M12-S2 opt-in on existing V4 sidecar rejects without replacement.
local rej_v4 = s12().entry_rejected
local rv4, ev4 = xi.m12s2.optin(f_v4)
assert(rv4 == nil and type(ev4) == "string" and #ev4 > 0,
       "M12-S2 must reject existing V4 sidecar")
assert(s12().entry_rejected == rej_v4 + 1)
assert(xi.m12s2.optin(f_v4_fresh) == nil,
       "M12-S2 must reject existing inert V4 sidecar")
assert(xi.dump(f_v4) == v4blob and xi.dump(f_v4_fresh) == v4blob)
-- V5 callframe sidecar when available.
if type(xi.jit) == "table" and type(xi.jit.compile_callframe) == "function" then
  local f_v5 = fresh([[
local function f(x) return x + 1 end
return f
]])
  local cv5 = xi.jit.compile_callframe(f_v5)
  if cv5 == f_v5 then
    local v5blob = assert(xi.dump(f_v5))
    local v5h = hdr_info(v5blob)
    assert(v5h.format == 3 and v5h.version == 5 and v5h.flags == 0,
           "V5 dump must be format3 version5 flags0")
    assert(xi.dump(f_v5) == v5blob)
    local rv5, ev5 = xi.m12s2.optin(f_v5)
    assert(rv5 == nil and type(ev5) == "string" and #ev5 > 0)
    assert(xi.dump(f_v5) == v5blob)
    local pk, pr, pe = pcall(xi.preload, f_v5, v5blob)
    assert(pk and pr == nil and type(pe) == "string")
  end
end
-- V6 active sidecar format4, stable dump, no activation from dump.
local SRC6 = [[
local function f(x, y) return #x .. y end
return f
]]
local f_v6 = fresh(SRC6)
opt(f_v6, "V6 dump fixture")
assert(f_v6("ab", "c") == "2c")
local blob6 = assert(xi.dump(f_v6))
local h6 = hdr_info(blob6)
assert(h6.format == 4 and h6.version == 6 and h6.flags == 0,
       "V6 dump header")
assert(h6.payload_len == #blob6 - 48, "V6 payload length")
local crc = crc32(blob6:sub(49))
if crc < 0 then crc = crc + 4294967296 end
assert(h6.checksum == crc, "V6 checksum")
assert(xi.dump(f_v6) == blob6 and xi.dump(f_v6) == blob6)
collectgarbage("collect")
local eb = s12().entry_executed
assert(xi.dump(f_v6) == blob6)
assert(s12().entry_executed == eb, "xi.dump must not execute or activate")
-- Same-blob preload clears marker; blob/dump identity preserved.
local p_before = s12()
local p6ok, p6res = pcall(xi.preload, f_v6, blob6)
assert(p6ok and p6res == true, "same-blob V6 preload failed")
assert(s12().entry_executed == p_before.entry_executed)
assert(f_v6("xy", "z") == "2z")
assert(s12().entry_executed == p_before.entry_executed,
       "same-blob clear must leave entry inactive")
assert(xi.dump(f_v6) == blob6, "preload clear dump identity")
-- Re-optin after clear attaches once and remains byte-identical.
local reopt_before = s12().entry_compiled
assert(xi.m12s2.optin(f_v6) == f_v6)
assert(s12().entry_compiled == reopt_before + 1)
assert(xi.dump(f_v6) == blob6)
assert(f_v6("abc", "!") == "3!")
assert(s12().entry_executed == p_before.entry_executed + 1)
assert(s12().entry_replays == 0)
-- Fresh V6 preload inert, never activates, matches blob, then re-optin works.
local g_v6 = fresh(SRC6)
local gb = s12()
local gpp_ok, gpp_res = pcall(xi.preload, g_v6, blob6)
assert(gpp_ok and gpp_res == true, "fresh V6 preload failed")
assert(s12().entry_executed == gb.entry_executed)
assert(g_v6("ab", "c") == "2c")
assert(s12().entry_executed == gb.entry_executed,
       "fresh V6 preload must be inert")
assert(xi.dump(g_v6) == blob6, "fresh V6 redump identity")
assert(xi.m12s2.optin(g_v6) == g_v6)
assert(s12().entry_compiled == gb.entry_compiled + 1)
collectgarbage("collect")
assert(g_v6("ab", "c") == "2c")
assert(s12().entry_executed == gb.entry_executed + 1)
assert(xi.dump(g_v6) == blob6)
-- Failed preload clears nothing; existing marker remains active.
local fb = s12()
local pf_ok, pf_res, pf_err = pcall(xi.preload, f_v6, "not-a-blob")
assert(pf_ok and pf_res == nil and type(pf_err) == "string")
assert(xi.dump(f_v6) == blob6)
collectgarbage("collect")
assert(f_v6("ab", "d") == "2d")
assert(s12().entry_executed == fb.entry_executed + 1)
-- Fresh mismatch preload fails atomically and leaves no sidecar.
local gh = fresh([[
local function f(x, y) return x .. y end
return f
]])
local mp_ok, mp_res, mp_err = pcall(xi.preload, gh, blob6)
assert(mp_ok and mp_res == nil and type(mp_err) == "string")
assert(gh("a", "b") == "ab")
local hb = s12()
-- gh has no XI sidecar: optin compiles fresh v6 once and executes.
assert(xi.m12s2.optin(gh) == gh)
assert(s12().entry_compiled == hb.entry_compiled + 1)
collectgarbage("collect")
assert(gh("a", "b") == "ab")
assert(s12().entry_executed == hb.entry_executed + 1)
-- Legacy compile/dump no-sidecar CAT/LEN reject without v4/v6 sidecar.
local lcat = fresh([[
local function f(a, b) return a .. b end
return f
]])
local lr, le = xi.compile(lcat)
assert(lr == nil and type(le) == "string" and #le > 0,
       "legacy xi.compile must reject CAT")
local ldr, lde = xi.dump(lcat)
assert(ldr == nil and type(lde) == "string" and #lde > 0,
       "legacy xi.dump must reject no-sidecar CAT")
assert(lcat("a", "b") == "ab")
assert(xi.m12s2.optin(lcat) == lcat,
       "rejected legacy dump must not create sidecar")
assert(xi.dump(lcat):sub(1, 4) == "XIB1" and u32le(xi.dump(lcat), 4) == 4)
local llen = fresh([[
local function f(x) return #x end
return f
]])
local llr, lle = xi.compile(llen)
assert(llr == nil and type(lle) == "string" and #lle > 0,
       "legacy xi.compile must reject LEN")
local lldr, llde = xi.dump(llen)
assert(lldr == nil and type(llde) == "string" and #llde > 0,
       "legacy xi.dump must reject no-sidecar LEN")
assert(llen("abc") == 3)
-- Legacy compile on existing V6 sidecar rejects without mutation/activation.
local cb = s12()
local cr, ce = xi.compile(f_v6)
assert(cr == nil and type(ce) == "string" and
       ce:find("v6 sidecar rejected", 1, true),
       "legacy compile must reject V6 sidecar: " .. tostring(ce))
assert(xi.dump(f_v6) == blob6)
collectgarbage("collect")
assert(f_v6("ab", "e") == "2e")
assert(s12().entry_executed == cb.entry_executed + 1)
end

do
-- P09 Section 6.3 malformed/mutated header, count, opcode, payload pins.
local SRC6 = [[
local function f(x, y) return #x .. y end
return f
]]
local f0 = fresh(SRC6)
opt(f0, "mutation source")
local blob = assert(xi.dump(f0))
local lay = v6_layout(blob)
local lenoff = assert(find_insn(blob, lay, 33), "no LEN in V6 fixture")
local catoff = assert(find_insn(blob, lay, 34), "no CAT in V6 fixture")
assert(lay.ninsns > 2 and lay.ndefs > 2 and lay.nopargs >= 2)
-- Helper: fresh target same source must reject mutation and stay inert.
local function mut_reject(mblob, label, needle)
  local g = fresh(SRC6)
  preload_must_reject(g, mblob, label, needle)
  assert(g("ab", "z") == "2z")
  return
end
-- Header pins.
preload_must_reject(fresh(SRC6), blob:sub(1, 20), "short header", nil)
preload_must_reject(fresh(SRC6), put_u32le(blob, 0, 0x31424959),
                    "bad magic", "bad XI blob magic")
for _, fmt in ipairs({ 0, 1, 5, 99 }) do
  preload_must_reject(fresh(SRC6), put_u32le(blob, 4, fmt),
                      "format " .. fmt, "unsupported XI blob format")
end
for _, ver in ipairs({ 0, 3, 7, 99 }) do
  preload_must_reject(fresh(SRC6), put_u32le(blob, 8, ver),
                      "version " .. ver, nil)
end
-- Mismatched format/version pairs (all non-exact combinations).
for _, p in ipairs({
  { 2, 4 }, { 2, 5 }, { 2, 6 }, { 3, 4 }, { 3, 5 }, { 3, 6 },
  { 4, 4 }, { 4, 5 },
}) do
  preload_must_reject(fresh(SRC6),
    put_u32le(put_u32le(blob, 4, p[1]), 8, p[2]),
    "format" .. p[1] .. "/version" .. p[2], nil)
end
-- format2/version4 with V6 LEN/CAT payload still fails version-gated verifier.
preload_must_reject(fresh(SRC6),
  put_u32le(put_u32le(blob, 4, 2), 8, 4), "format2/v4 V6 payload", nil)
-- format3/version5 reads extra call-frame count; layout rejects.
preload_must_reject(fresh(SRC6),
  put_u32le(put_u32le(blob, 4, 3), 8, 5), "format3/v5 V6 payload", nil)
preload_must_reject(fresh(SRC6), put_u32le(blob, 12, lay.h.payload_len - 1),
                    "payload length", nil)
local badcrc = put_u32le(blob, 16, bit.bxor(lay.h.checksum, 1))
preload_must_reject(fresh(SRC6), badcrc, "bad CRC", "checksum mismatch")
preload_must_reject(fresh(SRC6), put_u32le(blob, 36, 1),
                    "nonzero lxflags", "bad XI blob flags")
preload_must_reject(fresh(SRC6), put_u32le(blob, 36, 0x100),
                    "unknown lxflags", "bad XI blob flags")
preload_must_reject(fresh(SRC6), put_u32le(blob, 20, lay.h.sizebc + 1),
                    "proto sizebc", nil)
preload_must_reject(fresh(SRC6), put_u32le(blob, 24, lay.h.sizekgc + 1),
                    "proto sizekgc", nil)
preload_must_reject(fresh(SRC6), put_u32le(blob, 28, lay.h.numparams + 1),
                    "numparams", nil)
preload_must_reject(fresh(SRC6), put_u32le(blob, 32, lay.h.framesize + 1),
                    "framesize", nil)
preload_must_reject(fresh(SRC6), put_u32le(blob, 40, lay.h.hash_lo + 1),
                    "fingerprint", "fingerprint mismatch")
-- Trailing bytes with adjusted payload length/CRC and call-frame count bytes.
local trail = blob .. "\0"
trail = fix_crc(put_u32le(trail, 12, lay.h.payload_len + 1))
preload_must_reject(fresh(SRC6), trail, "trailing payload", nil)
local insertpos = 48 + 44
local callcount = blob:sub(1, insertpos) .. "\0\0\0\0" .. blob:sub(insertpos + 1)
callcount = fix_crc(put_u32le(callcount, 12, lay.h.payload_len + 4))
preload_must_reject(fresh(SRC6), callcount, "format4 callframe count", nil)
-- Payload count/layout mutations.
preload_must_reject(fresh(SRC6),
  with_payload_mut(blob, 48 + 4, lay.nblocks + 1), "nblocks overflow", nil)
preload_must_reject(fresh(SRC6),
  with_payload_mut(blob, 48 + 8, 0xffffffff), "ninsns overflow", nil)
preload_must_reject(fresh(SRC6),
  with_payload_mut(blob, 48 + 36, lay.ndefslots + 1), "ndefslots", nil)
preload_must_reject(fresh(SRC6), blob:sub(1, #blob - 1),
                    "truncated payload", nil)
-- Instruction opcode/payload mutations in V6.
local first_insn = lay.insns
preload_must_reject(fresh(SRC6),
  with_payload_mut(blob, first_insn, 99), "unknown opcode", nil)
preload_must_reject(fresh(SRC6),
  with_payload_mut(blob, first_insn, 31), "CALL opcode transplanted", nil)
preload_must_reject(fresh(SRC6),
  with_payload_mut(blob, first_insn, 35), "opcode35 unknown", nil)
-- LEN invalid imm/D/R/source PC.
for _, pair in ipairs({
  { 4, 1, "LEN imm" }, { 3, 255, "LEN b" },
  { 5, 0, "LEN srcpc0" }, { 5, lay.h.sizebc, "LEN srcpc out" },
}) do
  preload_must_reject(fresh(SRC6),
    with_payload_mut(blob, lenoff + pair[1] * 4, pair[2]), pair[3], nil)
end
-- CAT invalid n/B/C/A/oparg/source PC.
for _, pair in ipairs({
  { 4, 1, "CAT n<2" }, { 3, lay.nopargs + 7, "CAT b range" },
  { 2, lay.nopargs + 1, "CAT a out" }, { 5, 0, "CAT srcpc0" },
  { 5, lay.h.sizebc, "CAT srcpc out" },
}) do
  preload_must_reject(fresh(SRC6),
    with_payload_mut(blob, catoff + pair[1] * 4, pair[2]), pair[3], nil)
end
-- CAT oparg replaced with out-of-range def; defslot broken.
local cat_a = u32le(blob, catoff + 2 * 4)
local cat_def = u32le(blob, catoff + 1 * 4)
assert(cat_a < lay.nopargs and cat_def < lay.ndefs)
preload_must_reject(fresh(SRC6),
  with_payload_mut(blob, lay.opargs + cat_a * 4, lay.ndefs),
  "CAT oparg range", nil)
preload_must_reject(fresh(SRC6),
  with_payload_mut(blob, lay.defslots + cat_def * 8, 255),
  "CAT defslot range", nil)
preload_must_reject(fresh(SRC6),
  with_payload_mut(blob, lay.defslots + cat_def * 8 + 4, 0),
  "CAT defslot nslots0", nil)
-- Active sidecar must be preserved on failed mutated preload.
local ab = s12()
local active = fresh(SRC6)
opt(active, "active mutation target")
local activeblob = assert(xi.dump(active))
local muts = {
  put_u32le(activeblob, 0, 0x31424959),
  put_u32le(activeblob, 36, 1),
  badcrc,
  with_payload_mut(activeblob, first_insn, 99),
  put_u32le(activeblob, 40, lay.h.hash_lo + 1),
}
for i = 1, #muts do
  local ok, r, err = pcall(xi.preload, active, muts[i])
  assert(ok and r == nil and type(err) == "string", "active mut " .. i)
  assert(xi.dump(active) == activeblob, "active blob mutated " .. i)
  collectgarbage("collect")
  local eb = s12()
  assert(active("ab", "q") == "2q")
  assert(s12().entry_executed == eb.entry_executed + 1,
         "active marker lost after mutated preload " .. i)
end
assert(s12().entry_replays == 0)
end

do
-- P09/P10 V4/V5 opcode version gating, cross-mode sidecar conflict, legacy.
local f_v4 = fresh([[
local function f(x) return x + 1 end
return f
]])
assert(xi.m11.optin(f_v4) == f_v4)
local v4blob = assert(xi.dump(f_v4))
local v4h = hdr_info(v4blob)
local nblocks4 = u32le(v4blob, 48 + 4)
local insns4 = 48 + 44 + nblocks4 * 44
for _, op in ipairs({ 33, 34 }) do
  local mut = with_payload_mut(v4blob, insns4, op)
  local g = fresh([[
local function f(x) return x + 1 end
return f
]])
  preload_must_reject(g, mut, "V4 opcode " .. op, nil)
  assert(g(3) == 4)
end
-- V5 blob opcode 33/34 mutation when callframe available.
if type(xi.jit) == "table" and type(xi.jit.compile_callframe) == "function" then
  local f_v5 = fresh([[
local function f(x) return x + 1 end
return f
]])
  local cv5 = xi.jit.compile_callframe(f_v5)
  if cv5 == f_v5 then
    local v5blob = assert(xi.dump(f_v5))
    local nblocks5 = u32le(v5blob, 48 + 4)
    local insns5 = 48 + 48 + nblocks5 * 44
    for _, op in ipairs({ 33, 34 }) do
      local mut = with_payload_mut(v5blob, insns5, op)
      local g = fresh([[
local function f(x) return x + 1 end
return f
]])
      preload_must_reject(g, mut, "V5 opcode " .. op, nil)
      assert(g(4) == 5)
    end
    -- Existing V5 sidecar plus V6 blob rejects atomically in both directions.
    local f6 = fresh([[
local function f(a, b) return a .. b end
return f
]])
    opt(f6, "V6 conflict fixture")
    local blob6 = assert(xi.dump(f6))
    local pb = xi.preload(f_v5, blob6)
    assert(pb == nil, "existing V5 sidecar must reject V6 blob")
    assert(xi.dump(f_v5) == v5blob)
    local pg = fresh([[
local function f(a, b) return a .. b end
return f
]])
    local okp = pcall(xi.preload, pg, v5blob)
    assert(not okp or xi.dump(pg) ~= blob6)
  end
end
-- Existing V4 sidecar + V6 blob and V6 sidecar + V4 blob reject atomically.
local f6c = fresh([[
local function f(a, b) return a .. b end
return f
]])
opt(f6c, "V6/V4 conflict fixture")
local blob6c = assert(xi.dump(f6c))
local pv = xi.preload(f_v4, blob6c)
assert(pv == nil, "existing V4 sidecar must reject V6 blob")
assert(xi.dump(f_v4) == v4blob)
local rr4, er4 = xi.m11.optin(f_v4)
assert(rr4 == f_v4)
local p6 = xi.preload(f6c, v4blob)
assert(p6 == nil, "existing V6 sidecar must reject V4 blob")
assert(xi.dump(f6c) == blob6c)
collectgarbage("collect")
local eb6 = s12()
assert(f6c("x", "y") == "xy")
assert(s12().entry_executed == eb6.entry_executed + 1,
       "failed V4 preload must preserve V6 active mode")
-- Fresh V4 blob preload never activates M12-S2; existing v4 blocks M12 optin.
local g_v4 = fresh([[
local function f(x) return x + 1 end
return f
]])
assert(xi.preload(g_v4, v4blob) == true)
assert(g_v4(5) == 6)
local rv, ev = xi.m12s2.optin(g_v4)
assert(rv == nil and type(ev) == "string")
assert(g_v4(6) == 7)
assert(xi.dump(g_v4) == v4blob)
-- Fresh V6 blob preload on V4-sidecar function rejects atomically.
local g_v4b = fresh([[
local function f(x) return x + 1 end
return f
]])
assert(xi.preload(g_v4b, v4blob) == true)
local pvb = xi.preload(g_v4b, blob6c)
assert(pvb == nil)
assert(xi.dump(g_v4b) == v4blob)
end

do
-- P10 cross-mode coexistence all modes/directions + Plan 4.4 clear/idempotence.
collectgarbage("collect")
-- M11 active vs M12-S2 reject both ways.
local f11 = fresh([[
local function f(x) return x + 1 end
return f
]])
assert(xi.m11.optin(f11) == f11)
local b11 = assert(xi.dump(f11))
local r, e = xi.m12s2.optin(f11)
assert(r == nil and type(e) == "string", "M12-S2 must reject active M11")
assert(xi.dump(f11) == b11)
collectgarbage("collect")
local e11 = s1().entry_executed
assert(f11(3) == 4 and s1().entry_executed == e11 + 1)
assert(xi.m11.optin(f11) == f11)
-- M11-S2 active vs M12-S2 reject both ways.
local f12 = fresh([[
local function f(t, x) t.foo = x; return t.foo end
return f
]])
assert(xi.m11s2.optin(f12) == f12)
local b12 = assert(xi.dump(f12))
local r12, e12 = xi.m12s2.optin(f12)
assert(r12 == nil and type(e12) == "string", "M12-S2 must reject active M11-S2")
assert(xi.dump(f12) == b12)
collectgarbage("collect")
local t12 = { foo = 1 }
assert(f12(t12, 2) == 2 and t12.foo == 2)
assert(xi.m11s2.optin(f12) == f12)
-- M12-S1 active vs M12-S2 reject both ways.
local fm12 = fresh([[
local function f(x) local t = {}; return x + 1 end
return f
]])
assert(xi.m12s1.optin(fm12) == fm12)
local bm12 = assert(xi.dump(fm12))
assert(hdr_info(bm12).format == 2 and hdr_info(bm12).version == 4)
local rm12, em12 = xi.m12s2.optin(fm12)
assert(rm12 == nil and type(em12) == "string",
       "M12-S2 must reject active M12-S1")
assert(xi.dump(fm12) == bm12)
collectgarbage("collect")
local em = sm12().entry_executed
assert(fm12(4) == 5 and sm12().entry_executed == em + 1)
assert(xi.m12s1.optin(fm12) == fm12)
-- M12-S2 active vs legacy modes all reject and preserve M12-S2 state.
local f2 = fresh([[
local function f(x) return x + 1 end
return f
]])
opt(f2, "cross-mode M12-S2 active")
local b2 = assert(xi.dump(f2))
for _, mode in ipairs({
  { "m11", xi.m11 },
  { "m11s2", xi.m11s2 },
  { "m12s1", xi.m12s1 },
}) do
  local rr, ee = mode[2].optin(f2)
  assert(rr == nil and type(ee) == "string" and #ee > 0,
         mode[1] .. " must reject active M12-S2")
  assert(xi.dump(f2) == b2, mode[1] .. " cross reject mutated V6 sidecar")
end
collectgarbage("collect")
local eb2 = s12()
assert(f2(7) == 8 and s12().entry_executed == eb2.entry_executed + 1)
assert(xi.m12s2.optin(f2) == f2)
-- Inert VERIFIED after same-blob clear doesn't activate; reoptin works once.
local f_inert = fresh([[
local function f(a, b) return a .. b end
return f
]])
opt(f_inert, "inert fixture")
local bi = assert(xi.dump(f_inert))
assert(xi.preload(f_inert, bi) == true)
local ei = s12().entry_executed
assert(f_inert("a", "b") == "ab" and s12().entry_executed == ei,
       "cleared marker still active through VERIFIED provenance")
assert(xi.dump(f_inert) == bi)
local ci = s12().entry_compiled
assert(xi.m12s2.optin(f_inert) == f_inert)
assert(s12().entry_compiled == ci + 1)
collectgarbage("collect")
assert(f_inert("c", "d") == "cd" and s12().entry_executed == ei + 1)
assert(xi.dump(f_inert) == bi)
-- Same-blob preload clears active M11-S2/M12-S1 too, one opt-in each.
local fclear = fresh([[
local function f(t, x) t.foo = x; return t.foo end
return f
]])
assert(xi.m11s2.optin(fclear) == fclear)
local bc = assert(xi.dump(fclear))
assert(xi.preload(fclear, bc) == true)
local cclear = s2().entry_executed
local tc = { foo = 1 }
assert(fclear(tc, 4) == 4 and s2().entry_executed == cclear,
       "preload did not clear M11-S2 marker")
assert(xi.preload(fclear, bc) == true)
assert(xi.dump(fclear) == bc)
assert(s12().entry_replays == 0)
end

do
-- P11/P12 default/-joff run identity enforced by runner; deterministic repeat.
local f_rep = fresh([[
local function f(n, x)
  local i = 1
  local out = ""
  local last = #x
  while i <= n do
    local s = x .. i
    if s == "abc" .. i then last = #s end
    i = i + 1
  end
  return last
end
return f
]])
opt(f_rep, "repeat deterministic")
local sigs = {}
for r = 1, 3 do
  sigs[r] = f_rep(5, "abc")
  assert(s12().entry_replays == 0)
end
assert(sigs[1] == sigs[2] and sigs[2] == sigs[3] and sigs[1] == 4,
       "repeat deterministic output mismatch: " .. tostring(sigs[1]))
-- Final reset/stat shape and no-replay invariant.
xi.m12s2.statsreset()
check_stat_keys(s12(), STAT_KEYS, "final xi.m12s2.stats()")
for k, v in pairs(s12()) do assert(v == 0, "reset nonzero " .. k) end
assert(s12().entry_replays == 0)
print("M12S2_OK compiled=" .. tostring(s12().entry_compiled) ..
      " executed=" .. tostring(s12().entry_executed) ..
      " deopts=" .. tostring(s12().entry_deopts) .. " keys=10")
end

if jit_on0 then pcall(jitmod0.on) end
