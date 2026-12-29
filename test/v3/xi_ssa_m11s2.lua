-- M11-S2 implementation test: runtime-only xi.m11s2 whole-function entry
-- surface, generalized scalar/string/table-key/read-only-upvalue subset,
-- exact-PC deopt, effect-once, coexistence, preload clearing, fail-closed
-- negatives, and default/-joff identical behavior (tested by run.sh).
local xi = require("jit.xi")
local bit = require("bit")
assert(type(xi) == "table")
assert(type(xi.m11s2) == "table")
assert(type(xi.m11s2.optin) == "function")
assert(type(xi.m11s2.stats) == "function")
assert(type(xi.m11s2.statsreset) == "function")
assert(type(xi.m11) == "table" and type(xi.m11.optin) == "function")

local function fresh(src)
  return assert(loadstring(src))()
end

local function s1()
  return xi.m11.stats()
end

local function s2()
  return xi.m11s2.stats()
end

local function opt2(f)
  local r, err = xi.m11s2.optin(f)
  assert(r == f, "M11-S2 optin failed: " .. tostring(err))
  return f
end

local function reject2(src, label)
  local f = fresh(src)
  local before = s2()
  local ok, r, err = pcall(xi.m11s2.optin, f)
  local after = s2()
  assert(ok, label .. ": optin threw: " .. tostring(err))
  assert(r == nil and type(err) == "string" and #err > 0,
         label .. ": expected nil+error, got " .. tostring(r) .. "/" .. tostring(err))
  assert(after.entry_rejected == before.entry_rejected + 1,
         label .. ": rejected counter did not increment")
  assert(after.entry_compiled == before.entry_compiled,
         label .. ": rejection counted as compiled")
  assert(after.entry_replays == 0, label .. ": rejection replayed")
  return err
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

-- Compute the 0-based payload offset of the serialized paramreq byte array
-- from the XIB1 v4 header/count layout without changing the format.
local function paramreq_offset(blob)
  local function count(i) return u32le(blob, 48 + i * 4) end
  local offset = 48 + 44 +
    count(1) * 44 + count(2) * 28 + count(3) * 16 +
    count(4) * 4 + count(5) * 4 + count(6) * 16 + count(8) * 4
  return offset, u32le(blob, 28)
end

local function mutate_last_paramreq(blob, value)
  local off, np = paramreq_offset(blob)
  assert(np >= 1 and off + np <= #blob, "bad paramreq blob layout")
  local pos = off + np  -- 1-based position of last paramreq byte
  local out = blob:sub(1, pos - 1) .. string.char(value) .. blob:sub(pos + 1)
  return fix_crc(out)
end

xi.m11.statsreset()
xi.m11s2.statsreset()
assert(s1().entry_compiled == 0 and s1().entry_executed == 0)
assert(s2().entry_compiled == 0 and s2().entry_executed == 0)

-- S2 namespace/statistics isolation and idempotence.
local f_iso = fresh([[
local function f(x) return x + 1 end
return f
]])
opt2(f_iso)
assert(s1().entry_compiled == 0 and s1().entry_executed == 0,
       "S2 opt-in must not touch legacy S1 stats")
assert(s2().entry_compiled == 1)
local c_iso = s2().entry_compiled
assert(xi.m11s2.optin(f_iso) == f_iso, "S2 opt-in idempotent identity")
assert(s2().entry_compiled == c_iso, "idempotent S2 opt-in no recompile")
assert(f_iso(4) == 5)
assert(s1().entry_executed == 0 and s2().entry_executed == 1,
       "S2 execution must not touch legacy S1 stats")

-- String constants as scalar values; legacy xi.m11.optin still rejects them
-- as M11-S1, while xi.m11s2.optin admits them.
local f_sc = fresh([[
local function f() return "hello" end
return f
]])
local s1r0 = s1()
local r_sc, e_sc = xi.m11.optin(f_sc)
assert(r_sc == nil and type(e_sc) == "string" and #e_sc > 0,
       "legacy M11 must reject string const")
assert(s1().entry_rejected == s1r0.entry_rejected + 1)
assert(s2().entry_compiled == c_iso, "legacy reject must not compile S2")
local c0 = s2().entry_compiled
opt2(f_sc)
assert(s2().entry_compiled == c0 + 1)
assert(f_sc() == "hello")
assert(s2().entry_executed == 2)

-- Primitive/string scalar EQ/NE including string constants.
local f_eq = fresh([[
local function f(a, b) return a == b, a ~= b end
return f
]])
opt2(f_eq)
local eq1, ne1 = f_eq("x", "x")
assert(eq1 == true and ne1 == false)
eq1, ne1 = f_eq("x", "y")
assert(eq1 == false and ne1 == true)
eq1, ne1 = f_eq("x", 1)
assert(eq1 == false and ne1 == true)
eq1, ne1 = f_eq(1, 1.0)
assert(eq1 == true and ne1 == false)
eq1, ne1 = f_eq(true, true)
assert(eq1 == true and ne1 == false)
eq1, ne1 = f_eq(nil, nil)
assert(eq1 == true and ne1 == false)

local f_eqc = fresh([[
local function f(x) return x == "foo", x ~= "foo" end
return f
]])
opt2(f_eqc)
eq1, ne1 = f_eqc("foo")
assert(eq1 == true and ne1 == false)
eq1, ne1 = f_eqc("bar")
assert(eq1 == false and ne1 == true)
eq1, ne1 = f_eqc(1)
assert(eq1 == false and ne1 == true)
eq1, ne1 = f_eqc(nil)
assert(eq1 == false and ne1 == true)

-- String relational LT/LE/GT/GE through official lj_str_cmp, plus numeric
-- relational and fail-closed mixed-type pre-effect decline.
local f_rel = fresh([[
local function f(a, b) return a < b, a <= b, a > b, a >= b end
return f
]])
opt2(f_rel)
local lt, le, gt, ge = f_rel("abc", "abd")
assert(lt == true and le == true and gt == false and ge == false)
lt, le, gt, ge = f_rel("abc", "abc")
assert(lt == false and le == true and gt == false and ge == true)
lt, le, gt, ge = f_rel("b", "a")
assert(lt == false and le == false and gt == true and ge == true)
lt, le, gt, ge = f_rel("10", "2")
assert(lt == true and le == true and gt == false and ge == false,
       "string relation must be lexicographic, not numeric coercion")
lt, le, gt, ge = f_rel(1, 2)
assert(lt == true and le == true and gt == false and ge == false)
xi.m11s2.statsreset()
local ok_mix, err_mix = pcall(f_rel, "a", 1)
assert(not ok_mix and type(err_mix) == "string", "mixed relation must error in oracle")
assert(s2().entry_deopts >= 1 and s2().entry_replays == 0 and
       s2().entry_guard_failures >= 1, "mixed relation pre-effect deopt counters")

local f_ltc = fresh([[
local function f(x) return "abc" < x end
return f
]])
opt2(f_ltc)
assert(f_ltc("abd") == true and f_ltc("abc") == false)
xi.m11s2.statsreset()
local ok_mix2 = pcall(f_ltc, 5)
assert(not ok_mix2, "mixed const relation must error")
assert(s2().entry_deopts >= 1 and s2().entry_replays == 0)

local f_relcc = fresh([[
local function f() return "abc" < "abd", "abc" >= "abd" end
return f
]])
opt2(f_relcc)
local cc1, cc2 = f_relcc()
assert(cc1 == true and cc2 == false)

-- Fixed string-key raw TGETS/TSETS with no-metatable and existing-slot guards.
local f_tsets = fresh([[
local function f(t, v) t.foo = v; return t.foo end
return f
]])
opt2(f_tsets)
local ts = { foo = 1, bar = 2 }
xi.m11s2.statsreset()
assert(f_tsets(ts, 42) == 42 and ts.foo == 42 and ts.bar == 2)
assert(f_tsets(ts, false) == false and ts.foo == false)
assert(f_tsets(ts, nil) == nil)
assert(s2().entry_deopts == 0, "numeric/boolean/nil scalar stores are accepted")
xi.m11s2.statsreset()
local ts_bad = { foo = 1 }
assert(f_tsets(ts_bad, "str-value") == "str-value" and ts_bad.foo == "str-value")
assert(s2().entry_deopts >= 1 and s2().entry_replays == 0 and
       s2().entry_guard_failures >= 1,
       "string store value must deopt pre-effect and finish once in bytecode")
xi.m11s2.statsreset()
local ts_missing = { bar = 2 }
assert(f_tsets(ts_missing, 7) == 7 and ts_missing.foo == 7 and ts_missing.bar == 2)
assert(s2().entry_deopts >= 1 and s2().entry_replays == 0,
       "missing TSETS slot must deopt and let bytecode create it")

local f_tgets = fresh([[
local function f(t) return t.foo end
return f
]])
opt2(f_tgets)
local tg = { foo = 9 }
assert(f_tgets(tg) == 9)
assert(f_tgets({}) == nil)
xi.m11s2.statsreset()
local tg_mt = setmetatable({}, { __index = function() return 99 end })
assert(f_tgets(tg_mt) == 99)
assert(s2().entry_deopts >= 1 and s2().entry_replays == 0 and
       s2().entry_guard_failures >= 1,
       "metatable TGETS guard must deopt before effect")

-- Dynamic TGETV/TSETV primitive/string key guards and scalar value guards.
local f_tgetv = fresh([[
local function f(t, k) return t[k] end
return f
]])
opt2(f_tgetv)
local tv = { foo = 11, [1] = 22, [true] = 33, ["10"] = 44 }
assert(f_tgetv(tv, "foo") == 11)
assert(f_tgetv(tv, 1) == 22)
assert(f_tgetv(tv, true) == 33)
assert(f_tgetv(tv, "missing") == nil)
xi.m11s2.statsreset()
assert(f_tgetv(tv, {}) == nil)
assert(s2().entry_deopts >= 1 and s2().entry_replays == 0)
xi.m11s2.statsreset()
assert(f_tgetv(tv, "10") == 44)
xi.m11s2.statsreset()
local ok_nan, nan_res = pcall(f_tgetv, tv, 0/0)
assert(ok_nan and nan_res == nil)
assert(s2().entry_deopts >= 1 and s2().entry_replays == 0)

local f_tsetb = fresh([[
local function f(t, v) t[1] = v; return t[1] end
return f
]])
opt2(f_tsetb)
local tsb = { 1 }
assert(f_tsetb(tsb, true) == true and tsb[1] == true)
assert(f_tsetb(tsb, nil) == nil and tsb[1] == nil)
xi.m11s2.statsreset()
assert(f_tsetb(tsb, 7) == 7)
assert(s2().entry_deopts == 0, "S2 TSETB numeric/boolean/nil scalar accepted")

local f_tsetv = fresh([[
local function f(t, k, v) t[k] = v end
return f
]])
opt2(f_tsetv)
local tsv = { foo = 1, [1] = 2, [true] = 3 }
f_tsetv(tsv, "foo", 5)
assert(tsv.foo == 5)
f_tsetv(tsv, 1, nil)
assert(tsv[1] == nil)
f_tsetv(tsv, true, false)
assert(tsv[true] == false)
xi.m11s2.statsreset()
f_tsetv(tsv, "newkey", 8)
assert(tsv.newkey == 8)
assert(s2().entry_deopts >= 1 and s2().entry_replays == 0,
       "new key TSETV must deopt and bytecode creates key")
xi.m11s2.statsreset()
f_tsetv(tsv, "foo", "gc-value")
assert(tsv.foo == "gc-value")
assert(s2().entry_deopts >= 1 and s2().entry_replays == 0,
       "GC/string store value must deopt before effect")
xi.m11s2.statsreset()
f_tsetv(tsv, {}, 1)
assert(tsv[{}] == nil)
local tkey = {}
f_tsetv(tsv, tkey, 2)
assert(tsv[tkey] == 2)
assert(s2().entry_deopts >= 1 and s2().entry_replays == 0,
       "non-primitive dynamic key must deopt to bytecode")

-- Exact-once post-effect deopt with dynamic string-key store: committed store
-- happens once, later non-number guard deopts at exact source PC, and resume
-- must not replay the whole function.
local f_once = fresh([[
local function f(t, k, x)
  t[k] = t[k] + 1
  return x + 1
end
return f
]])
opt2(f_once)
local t_once = { a = 1 }
local x_meta = setmetatable({}, { __add = function() return 70 end })
xi.m11s2.statsreset()
assert(f_once(t_once, "a", x_meta) == 70)
assert(t_once.a == 2, "committed string-key store must occur exactly once")
assert(s2().entry_deopts >= 1 and s2().entry_guard_failures >= 1 and
       s2().entry_replays == 0, "post-effect exact-PC deopt/no replay")

-- Read-only GETUPVAL values (rooted by closure/upvalue), including live
-- upvalue mutation through an external writer, and SETUPVAL rejection.
local up_eq, up_lt, up_add, up_set = fresh([[
local u = "hello"
local n = 7
local function eq(x) return x == u end
local function lt(x) return u < x end
local function add(x) return n + x end
local function setn(v) n = v end
return eq, lt, add, setn
]])
opt2(up_eq)
opt2(up_lt)
opt2(up_add)
assert(up_eq("hello") == true and up_eq("nope") == false and up_eq(1) == false)
assert(up_lt("hellp") == true and up_lt("a") == false)
assert(up_add(3) == 10)
up_set(9)
assert(up_add(3) == 12, "GETUPVAL must read live upvalue value")
assert(up_eq("hello") == true and up_lt("hellp") == true)
local up_read, up_tbl = fresh([[
local t = { foo = 8, ["k"] = 9 }
local function read(x) return t.foo, t[x] end
return read, t
]])
opt2(up_read)
local ur1, ur2 = up_read("k")
assert(ur1 == 8 and ur2 == 9)
up_tbl.foo = 12
up_tbl.k = 13
ur1, ur2 = up_read("k")
assert(ur1 == 12 and ur2 == 13,
       "GETUPVAL-rooted table reads must observe live table contents")
reject2([[
local n = 1
local function f(x) n = x; return n end
return f
]], "set-upvalue write")

-- Negative surface rejects remain fail-closed before effect.
reject2([[
local function h(x) return x + 1 end
local function f(x) return h(x) end
return f
]], "call")
reject2([[
local function f(...) return ... end
return f
]], "vararg")
reject2([[
local function f(x) local t = { x }; return t[1] end
return f
]], "table allocation")
reject2([[
local function f(x) return x .. "a" end
return f
]], "string concat")
reject2([[
local function f(x) return #x end
return f
]], "string/table len")
reject2([[
local function f(x) g_global = x; return x end
return f
]], "global write")

-- Cross-API coexistence: neither API may silently downgrade or activate both.
local f_s2only = fresh([[
local function f(t, x) t.foo = x; return t.foo end
return f
]])
local s1_before = s1()
local rc, errc = xi.m11.optin(f_s2only)
assert(rc == nil and type(errc) == "string" and #errc > 0,
       "legacy M11 must still reject string-key shape")
assert(s1().entry_rejected == s1_before.entry_rejected + 1)
opt2(f_s2only)
local co_t = { foo = 1 }
assert(f_s2only(co_t, 4) == 4 and co_t.foo == 4)
local s2_co = s2()
local s1_r1 = s1()
local rc2, errc2 = xi.m11.optin(f_s2only)
assert(rc2 == nil and type(errc2) == "string" and #errc2 > 0,
       "S1 optin on S2-marked function must reject")
assert(s1().entry_rejected == s1_r1.entry_rejected + 1)
assert(s2().entry_compiled == s2_co.entry_compiled,
       "cross rejection must not compile/downgrade S2")
assert(xi.m11s2.optin(f_s2only) == f_s2only, "S2 marker must remain intact")
assert(f_s2only(co_t, 5) == 5 and co_t.foo == 5,
       "S2 function still executes after cross rejection")
assert(s2().entry_executed == s2_co.entry_executed + 1)

local f_s1 = fresh([[
local function f(t, x) t[1] = t[1] + x; return t[1] end
return f
]])
assert(xi.m11.optin(f_s1) == f_s1, "legacy M11 opt-in must still work")
local t_s1 = { 10 }
assert(f_s1(t_s1, 2) == 12 and t_s1[1] == 12)
local s2_before_cross = s2()
local s2_compiled_before = s2().entry_compiled
local r2c, e2c = xi.m11s2.optin(f_s1)
assert(r2c == nil and type(e2c) == "string" and #e2c > 0,
       "S2 optin on S1-marked function must reject")
assert(s2().entry_rejected == s2_before_cross.entry_rejected + 1)
assert(s2().entry_compiled == s2_compiled_before,
       "cross rejection must not compile S2 over S1")
assert(xi.m11.optin(f_s1) == f_s1, "S1 marker must remain intact")
local t_s1b = { 20 }
assert(f_s1(t_s1b, 3) == 23 and t_s1b[1] == 23,
       "S1 function still executes after cross rejection")

-- Plan 4.4 compatibility for S2: failed preload clears nothing; successful
-- same-blob preload clears runtime S2 marker/registry while preserving blob/
-- return identity and byte-identical re-dump provenance; fresh preload cannot
-- activate entry; re-opt-in works cleanly.
local SRC_PRELOAD = [[
local function f(t, v) t.foo = v; return t.foo end
return f
]]
local f_p = fresh(SRC_PRELOAD)
opt2(f_p)
local blob, derr = xi.dump(f_p)
assert(type(blob) == "string" and #blob > 48, "S2 dump failed: " .. tostring(derr))
assert(blob:sub(1, 4) == "XIB1" and u32le(blob, 4) == 2 and
       u32le(blob, 8) == 4 and u32le(blob, 36) == 0,
       "S2 serialized header must remain XIB1 format 2 version 4 flags 0")
xi.m11s2.statsreset()
local ptab = { foo = 1 }
assert(f_p(ptab, 2) == 2 and s2().entry_executed == 1)
local pf_ok, pf_res, pf_err = pcall(xi.preload, f_p, "not-the-same-blob")
assert(pf_ok and pf_res == nil and type(pf_err) == "string")
local ptab2 = { foo = 1 }
assert(f_p(ptab2, 3) == 3 and ptab2.foo == 3)
assert(s2().entry_executed == 2,
       "failed preload must leave S2 marker/registry intact")
local pb_ok, pb_res = pcall(xi.preload, f_p, blob)
assert(pb_ok and pb_res == true, "same-blob S2 preload failed")
xi.m11s2.statsreset()
local ptab3 = { foo = 1 }
assert(f_p(ptab3, 4) == 4 and ptab3.foo == 4)
assert(s2().entry_executed == 0 and s2().entry_deopts == 0,
       "successful preload must clear S2 entry marker/registry")
opt2(f_p)
assert(s2().entry_compiled == 1, "re-opt-in after preload must reattach once")
assert(xi.dump(f_p) == blob, "verified provenance must preserve identical re-dump")
local ptab4 = { foo = 1 }
assert(f_p(ptab4, 5) == 5 and ptab4.foo == 5)
assert(s2().entry_executed == 1, "re-opted S2 function executes via S2 entry")

-- A fresh legacy preload cannot activate S2 entry. A generalized string-key
-- blob with the legacy single-loop parameter-store shape deserializes and
-- preloads successfully, but runs without S2 entry counters until re-opted.
local SRC_PRELOAD_LOOP = [[
local function f(t)
  local i = 1
  while i <= 3 do
    t.foo = t.foo + 1
    i = i + 1
  end
  return t.foo
end
return f
]]
local f_pl = fresh(SRC_PRELOAD_LOOP)
opt2(f_pl)
local loopblob, lderr = xi.dump(f_pl)
assert(type(loopblob) == "string" and #loopblob > 48, "loop dump: " .. tostring(lderr))
local g_p = fresh(SRC_PRELOAD_LOOP)
local pg_ok, pg_res, pg_err = pcall(xi.preload, g_p, loopblob)
assert(pg_ok and pg_res == true, "fresh S2-compatible preload failed: " .. tostring(pg_err))
xi.m11s2.statsreset()
local gtab = { foo = 0 }
assert(g_p(gtab) == 3 and gtab.foo == 3)
assert(s2().entry_executed == 0 and s2().entry_deopts == 0,
       "fresh preload must not activate S2 entry")
opt2(g_p)
assert(s2().entry_compiled == 1, "fresh preload + S2 opt-in reattach once")
local gtab2 = { foo = 0 }
assert(g_p(gtab2) == 3 and gtab2.foo == 3)
assert(s2().entry_executed == 1)
xi.m11s2.statsreset()
local g_fail = fresh(SRC_PRELOAD)
local pf2_ok, pf2_res, pf2_err = pcall(xi.preload, g_fail, blob)
assert(pf2_ok and pf2_res == nil and type(pf2_err) == "string" and #pf2_err > 0,
       "fresh preload of non-loop string-key S2 blob must fail closed")
assert(s2().entry_compiled == 0 and s2().entry_executed == 0,
       "fresh preload failure must not activate S2 entry")

-- S2-only relational blobs fail closed on fresh legacy preload (flags zero
-- verifier remains legacy M0-M11), so no S2 entry can be activated.
local SRC_S2REL = [[
local function f(x) return "abc" < x end
return f
]]
local f_relp = fresh(SRC_S2REL)
opt2(f_relp)
local relblob = assert(xi.dump(f_relp))
local g_relp = fresh(SRC_S2REL)
xi.m11s2.statsreset()
local rg_ok, rg_res, rg_err = pcall(xi.preload, g_relp, relblob)
assert(rg_ok and rg_res == nil and type(rg_err) == "string" and #rg_err > 0,
       "fresh preload of S2-only relational blob must fail closed")
assert(s2().entry_compiled == 0 and s2().entry_executed == 0,
       "fresh preload failure must not activate S2 entry")

-- Regression for tracker p10/p13 parameter-guard cross-mode provenance:
-- a legacy-preloaded numeric-loop v4 sidecar with parameter ordered compare
-- stores legacy preq NUM while S2 verification derives no NUM; S2 opt-in
-- must accept, execute, preserve byte-identical dump, same-blob clear, and
-- post-clear S2 counters zero; S1-clear -> S2 optin route must also work.
local SRC_LOOP_PARAM = [[
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + i
    acc = acc + i
    i = i + 1
  end
  return acc, t[1]
end
return f
]]
local function assert_loop_call(fn, t0, n, wa, wt, label)
  local t = { [1] = t0 }
  local a, b = fn(t, n)
  assert(a == wa and b == wt and t[1] == wt, label .. ": loop result parity")
end
local function dump_equal(fn, blob, label)
  local b, e = xi.dump(fn)
  assert(type(b) == "string" and b == blob,
         label .. ": byte-identical dump (err=" .. tostring(e) .. ")")
end
local function preload_same_blob(fn, blob, label)
  local okc, r, e = pcall(xi.preload, fn, blob)
  assert(okc and r == true, label .. ": preload failed: " .. tostring(e))
end

xi.m11.statsreset()
xi.m11s2.statsreset()
local f_lp = fresh(SRC_LOOP_PARAM)
local blob_lp, lp_err = xi.dump(f_lp)
assert(type(blob_lp) == "string" and #blob_lp > 48,
       "loop dump: " .. tostring(lp_err))
assert(u32le(blob_lp, 36) == 0, "legacy loop blob flags must be zero")
local lp_ok, lp_res = pcall(xi.preload, f_lp, blob_lp)
assert(lp_ok and lp_res == true, "fresh legacy preload of numeric loop failed")
assert(s2().entry_compiled == 0 and s2().entry_executed == 0,
       "fresh legacy preload must not activate S2")
opt2(f_lp)
assert(s2().entry_compiled == 1)
assert_loop_call(f_lp, 10, 3, 6, 16, "legacy sidecar S2 call")
assert(s2().entry_executed == 1)
dump_equal(f_lp, blob_lp, "legacy sidecar after S2 optin")
preload_same_blob(f_lp, blob_lp, "legacy sidecar same-blob clear")
xi.m11s2.statsreset()
assert_loop_call(f_lp, 20, 2, 3, 23, "legacy sidecar post-clear call")
assert(s2().entry_executed == 0 and s2().entry_compiled == 0 and
       s2().entry_deopts == 0 and s2().entry_rejected == 0,
       "same-blob clear must remove S2 entry and leave post-clear S2 stats zero")
dump_equal(f_lp, blob_lp, "legacy sidecar after clear")
opt2(f_lp)
assert(s2().entry_compiled == 1)
assert_loop_call(f_lp, 30, 2, 3, 33, "legacy sidecar re-optin call")
assert(s2().entry_executed == 1)
dump_equal(f_lp, blob_lp, "legacy sidecar after re-optin")
preload_same_blob(f_lp, blob_lp, "legacy sidecar second clear")
local lp_clear_exec = s2().entry_executed
assert_loop_call(f_lp, 40, 1, 1, 41, "legacy sidecar second post-clear call")
assert(s2().entry_executed == lp_clear_exec,
       "second clear must not execute S2 entry")
dump_equal(f_lp, blob_lp, "legacy sidecar after second clear")

local f_s1_lp = fresh(SRC_LOOP_PARAM)
local blob_s1_lp = assert(xi.dump(f_s1_lp))
assert(xi.m11.optin(f_s1_lp) == f_s1_lp, "S1 optin numeric loop failed")
assert(xi.dump(f_s1_lp) == blob_s1_lp, "S1 optin dump identity")
preload_same_blob(f_s1_lp, blob_s1_lp, "S1 same-blob clear")
local s1_clear_compiled = s2().entry_compiled
opt2(f_s1_lp)
assert(s2().entry_compiled == s1_clear_compiled + 1,
       "S2 optin after S1 clear failed")
local s1_clear_exec = s2().entry_executed
assert_loop_call(f_s1_lp, 50, 2, 3, 53, "S1-clear S2 optin call")
assert(s2().entry_executed == s1_clear_exec + 1,
       "S2 entry must execute after S1 clear + S2 optin")
dump_equal(f_s1_lp, blob_s1_lp, "S1-clear + S2 optin dump")
preload_same_blob(f_s1_lp, blob_s1_lp, "S1-clear + S2 optin same-blob clear")
local s1_clear_post = s2().entry_executed
assert_loop_call(f_s1_lp, 60, 1, 1, 61, "S1-clear post-clear call")
assert(s2().entry_executed == s1_clear_post,
       "S1-clear same-blob clear must remove S2 entry")
dump_equal(f_s1_lp, blob_s1_lp, "S1-clear final dump")

-- S2-compiled param-relational sidecar (stored S2 preq differs from legacy)
-- supports byte-identical same-blob dump/preload/clear and re-opt-in; fresh
-- unmarked preload remains fail-closed.
local f_s2_lp = fresh(SRC_LOOP_PARAM)
opt2(f_s2_lp)
local blob_s2_lp = assert(xi.dump(f_s2_lp))
assert(blob_s2_lp ~= blob_s1_lp,
       "S2-compiled numeric loop preq bytes must differ from legacy")
local s2_lp_before = s2().entry_executed
assert_loop_call(f_s2_lp, 10, 2, 3, 13, "S2-compiled numeric loop call")
assert(s2().entry_executed == s2_lp_before + 1)
preload_same_blob(f_s2_lp, blob_s2_lp, "S2-compiled numeric loop clear")
local s2_lp_after_clear = s2().entry_executed
assert_loop_call(f_s2_lp, 20, 1, 1, 21, "S2-compiled numeric loop post-clear")
assert(s2().entry_executed == s2_lp_after_clear)
dump_equal(f_s2_lp, blob_s2_lp, "S2-compiled numeric loop after clear")
opt2(f_s2_lp)
assert_loop_call(f_s2_lp, 30, 2, 3, 33, "S2-compiled numeric loop reoptin")
dump_equal(f_s2_lp, blob_s2_lp, "S2-compiled numeric loop after reoptin")
local g_s2_lp = fresh(SRC_LOOP_PARAM)
local gs2_c, gs2_e = s2().entry_compiled, s2().entry_executed
local gs2_r, gs2_j = s2().entry_rejected, s2().entry_deopts
local gs2_ok, gs2_res, gs2_err = pcall(xi.preload, g_s2_lp, blob_s2_lp)
assert(gs2_ok and gs2_res == nil and type(gs2_err) == "string" and
       #gs2_err > 0, "fresh S2-preq blob preload must fail closed")
assert(s2().entry_compiled == gs2_c and s2().entry_executed == gs2_e and
       s2().entry_rejected == gs2_r and s2().entry_deopts == gs2_j,
       "fresh S2-preq failure must not change S2 stats")
assert_loop_call(g_s2_lp, 40, 1, 1, 41, "fresh S2-preq target legacy call")
assert(s2().entry_executed == gs2_e,
       "fresh S2-preq failure must not activate S2 entry")

-- S2-only parameter relational shape: S2 sidecar same-blob clear/re-optin
-- works including parameter preq differences; fresh preload fails closed.
local SRC_PARAM_REL = [[
local function f(a, b)
  return a < b, a <= b, a > b, a >= b
end
return f
]]
local f_pr = fresh(SRC_PARAM_REL)
opt2(f_pr)
local blob_pr = assert(xi.dump(f_pr))
local lt, le, gt, ge = f_pr("10", "2")
assert(lt == true and le == true and gt == false and ge == false)
lt, le, gt, ge = f_pr(1, 2)
assert(lt == true and le == true and gt == false and ge == false)
local pr_exec = s2().entry_executed
preload_same_blob(f_pr, blob_pr, "S2 param relational same-blob clear")
local pr_comp, pr_rej = s2().entry_compiled, s2().entry_rejected
local pr_dep = s2().entry_deopts
assert(s2().entry_executed == pr_exec,
       "S2 param relational same-blob clear must not execute entry")
lt, le, gt, ge = f_pr("abc", "abd")
assert(lt == true and le == true and gt == false and ge == false)
assert(s2().entry_executed == pr_exec and s2().entry_compiled == pr_comp and
       s2().entry_rejected == pr_rej and s2().entry_deopts == pr_dep,
       "S2 param relational post-clear call must leave S2 stats unchanged")
dump_equal(f_pr, blob_pr, "S2 param relational after clear")
opt2(f_pr)
assert(s2().entry_compiled == pr_comp + 1)
lt, le, gt, ge = f_pr("abc", "abc")
assert(lt == false and le == true and gt == false and ge == true)
assert(s2().entry_executed == pr_exec + 1)
dump_equal(f_pr, blob_pr, "S2 param relational after reoptin")
local g_pr = fresh(SRC_PARAM_REL)
local gpr_c, gpr_e = s2().entry_compiled, s2().entry_executed
local gpr_r, gpr_j = s2().entry_rejected, s2().entry_deopts
local gpr_ok, gpr_res, gpr_err = pcall(xi.preload, g_pr, blob_pr)
assert(gpr_ok and gpr_res == nil and type(gpr_err) == "string" and
       #gpr_err > 0, "fresh S2-only param relational preload must fail closed")
assert(s2().entry_compiled == gpr_c and s2().entry_executed == gpr_e and
       s2().entry_rejected == gpr_r and s2().entry_deopts == gpr_j,
       "fresh param relational failure must not change S2 stats")
local gpr_call_exec = s2().entry_executed
lt, le, gt, ge = g_pr("10", "2")
assert(lt == true and le == true and gt == false and ge == false)
assert(s2().entry_executed == gpr_call_exec and
       s2().entry_compiled == gpr_c,
       "fresh param relational failure must not activate S2 entry")
opt2(g_pr)
assert(s2().entry_compiled == gpr_c + 1)
dump_equal(g_pr, blob_pr, "fresh param relational after optin")

-- Malformed paramreq metadata (neither exact legacy nor exact S2 derivation)
-- is rejected fail-closed by fresh preload and does not corrupt an active S2
-- sidecar or its marker/metadata.
local bad_preq_blob = mutate_last_paramreq(blob_s1_lp, 3)
assert(bad_preq_blob ~= blob_s1_lp)
local g_bad = fresh(SRC_LOOP_PARAM)
local bad_c, bad_e = s2().entry_compiled, s2().entry_executed
local bad_r, bad_j = s2().entry_rejected, s2().entry_deopts
local bad_ok, bad_res, bad_err = pcall(xi.preload, g_bad, bad_preq_blob)
assert(bad_ok and bad_res == nil and type(bad_err) == "string" and
       bad_err:find("bad parameter guard metadata", 1, true),
       "malformed paramreq failed wrong: " .. tostring(bad_err))
assert(s2().entry_compiled == bad_c and s2().entry_executed == bad_e and
       s2().entry_rejected == bad_r and s2().entry_deopts == bad_j,
       "malformed paramreq failure must not change S2 stats")
local g_bad_t = { [1] = 1 }
local g_bad_a, g_bad_b = g_bad(g_bad_t, 2)
assert(g_bad_a == 3 and g_bad_b == 4 and g_bad_t[1] == 4 and
       s2().entry_executed == bad_e,
       "failed malformed preload target must stay unmarked")

local f_bad_active = fresh(SRC_LOOP_PARAM)
opt2(f_bad_active)
local bad_active_blob = assert(xi.dump(f_bad_active))
local fba_c, fba_e = s2().entry_compiled, s2().entry_executed
local fba_ok, fba_res, fba_err = pcall(xi.preload, f_bad_active, bad_preq_blob)
assert(fba_ok and fba_res == nil and type(fba_err) == "string" and #fba_err > 0,
       "mismatched malformed preload on active S2 target must reject")
assert(xi.dump(f_bad_active) == bad_active_blob,
       "failed malformed preload must preserve active S2 dump")
local fba_call_exec = s2().entry_executed
assert_loop_call(f_bad_active, 5, 1, 1, 6, "active S2 after malformed preload")
assert(s2().entry_executed == fba_call_exec + 1 and
       s2().entry_compiled == fba_c and fba_e == fba_call_exec,
       "failed malformed preload must preserve active S2 marker/registry")

xi.m11.statsreset()
xi.m11s2.statsreset()
assert(s2().entry_replays == 0, "S2 never replays")
assert(s1().entry_replays == 0, "legacy S1 never replays")
print("M11S2_OK compiled=" .. tostring(s2().entry_compiled) ..
      " executed=" .. tostring(s2().entry_executed) ..
      " deopts=" .. tostring(s2().entry_deopts) ..
      " rejected=" .. tostring(s2().entry_rejected))
