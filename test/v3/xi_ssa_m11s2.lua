-- M11-S2 implementation test: runtime-only xi.m11s2 whole-function entry
-- surface, generalized scalar/string/table-key/read-only-upvalue subset,
-- exact-PC deopt, effect-once, coexistence, preload clearing, fail-closed
-- negatives, and default/-joff identical behavior (tested by run.sh).
local xi = require("jit.xi")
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

assert(s2().entry_replays == 0, "S2 never replays")
assert(s1().entry_replays == 0, "legacy S1 never replays")
print("M11S2_OK compiled=" .. tostring(s2().entry_compiled) ..
      " executed=" .. tostring(s2().entry_executed) ..
      " deopts=" .. tostring(s2().entry_deopts) ..
      " rejected=" .. tostring(s2().entry_rejected))
