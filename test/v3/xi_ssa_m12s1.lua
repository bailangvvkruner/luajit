-- M12-S1 implementation test: distinct runtime-only xi.m12s1 whole-function
-- entry for bounded TNEW/TDUP allocation and GC-visible raw-table stores
-- through official helpers, exact-PC deopt/no-replay, mode separation,
-- preload clearing, fail-closed negatives, and default/-joff identity.
local xi = require("jit.xi")
local bit = require("bit")
assert(type(xi) == "table")
assert(type(xi.m12s1) == "table")
assert(type(xi.m12s1.optin) == "function")
assert(type(xi.m12s1.stats) == "function")
assert(type(xi.m12s1.statsreset) == "function")
assert(type(xi.m11) == "table" and type(xi.m11.optin) == "function")
assert(type(xi.m11s2) == "table" and type(xi.m11s2.optin) == "function")

local function fresh(src)
  return assert(loadstring(src))()
end

local function s12()
  return xi.m12s1.stats()
end

local function s1()
  return xi.m11.stats()
end

local function s2()
  return xi.m11s2.stats()
end

local STAT_KEYS = {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
  "entry_postcommit_deopts", "entry_alloc_commits", "entry_store_commits",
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

local function opt12(f, label)
  local c0 = s12().entry_compiled
  local r, err = xi.m12s1.optin(f)
  assert(r == f, (label or "M12") .. " optin failed: " .. tostring(err))
  assert(s12().entry_compiled == c0 + 1,
         (label or "M12") .. " compile counter did not increment once")
  assert(s12().entry_replays == 0, "M12 replay during optin")
  return f
end

local function reject12(src_or_fn, label)
  local f = type(src_or_fn) == "string" and fresh(src_or_fn) or src_or_fn
  local before = s12()
  local ok, r, err = pcall(xi.m12s1.optin, f)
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
  return err, after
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

local function keys_of(t)
  local ks = {}
  for k, v in pairs(t) do
    ks[#ks + 1] = tostring(k) .. "=" .. tostring(v)
  end
  table.sort(ks)
  return table.concat(ks, ";")
end

do
-- P12 stats key shape + initial reset isolation.
xi.m11.statsreset()
xi.m11s2.statsreset()
xi.m12s1.statsreset()
xi.statsreset()
check_stat_keys(s12(), STAT_KEYS, "xi.m12s1.stats()")
check_stat_keys(s1(), {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
}, "xi.m11.stats()")
check_stat_keys(s2(), {
  "entry_compiled", "entry_rejected", "entry_executed", "entry_deopts",
  "entry_guard_failures", "entry_replays", "entry_declined",
}, "xi.m11s2.stats()")
for k, v in pairs(s12()) do
  assert(v == 0, "initial M12 counter " .. k .. " nonzero: " .. tostring(v))
end
assert(s12().entry_replays == 0)

end

do
-- P01: TNEW/TDUP allocation, fresh identity, no wrapper/metatable.
local f_new = fresh([[
local function f()
  local t = {}
  return t
end
return f
]])
opt12(f_new, "TNEW empty")
assert(debug.getinfo(f_new, "S").what == "Lua", "M12 opt-in must not wrap")
local c_tnew = s12().entry_compiled
local a_tnew = s12().entry_alloc_commits
assert(xi.m12s1.optin(f_new) == f_new)
assert(s12().entry_compiled == c_tnew, "M12 idempotent opt-in no recompile")
local t_ne1 = f_new()
local t_ne2 = f_new()
assert(type(t_ne1) == "table" and type(t_ne2) == "table")
assert(t_ne1 ~= t_ne2, "TNEW must allocate a fresh table per call")
assert(next(t_ne1) == nil and getmetatable(t_ne1) == nil)
assert(s12().entry_executed == 2)
assert(s12().entry_alloc_commits == a_tnew + 2,
       "TNEW allocation commit count must be exact")
assert(s12().entry_store_commits == 0)
assert(s12().entry_deopts == 0 and s12().entry_replays == 0)

local f_dup = fresh([[
local function f()
  local t = { 1, 2, 3, a = "x", b = true }
  return t
end
return f
]])
opt12(f_dup, "TDUP template")
local d0 = s12()
local td1 = f_dup()
assert(td1[1] == 1 and td1[2] == 2 and td1[3] == 3)
assert(td1.a == "x" and td1.b == true and getmetatable(td1) == nil)
local td_a = s12()
assert(td_a.entry_alloc_commits == d0.entry_alloc_commits + 1,
       "TDUP must commit one allocation")
assert(td_a.entry_store_commits == d0.entry_store_commits)
assert(td_a.entry_executed == d0.entry_executed + 1)
-- Mutating the returned duplicate must not modify the proto template or
-- later duplicates. TDUP has no TSET ops in this function.
td1[1] = 99
td1.a = "changed"
td1.newkey = "added"
local td2 = f_dup()
assert(td2 ~= td1 and td2[1] == 1 and td2.a == "x" and
       td2.newkey == nil and td2.b == true,
       "TDUP template/result must be unshared/fresh")

local f_nested = fresh([[
local function f()
  local a = {}
  a[1] = { x = 1 }
  a[2] = { x = 2 }
  return a
end
return f
]])
opt12(f_nested, "nested table allocations")
local n1 = f_nested()
local n2 = f_nested()
assert(n1 ~= n2 and n1[1] ~= n2[1] and n1[2] ~= n2[2])
assert(n1[1].x == 1 and n1[2].x == 2 and n2[1].x == 1 and n2[2].x == 2)
-- Outer TNEW + two inner TDUP/TNEW tables per call.
local an0 = s12()
f_nested()
assert(s12().entry_alloc_commits == an0.entry_alloc_commits + 3,
       "nested allocation commit count")

end

do
-- P02: raw reads/writes, new keys, growth/rehash, alias/dynamic keys, values.
local f_read = fresh([[
local function f(t, k)
  local a = t[k]
  local b = t.foo
  local c = t[1]
  return a, b, c
end
return f
]])
opt12(f_read, "raw reads")
local rt = { foo = 7, key = "dyn", [1] = 9 }
local r0 = s12()
local ra, rb, rc = f_read(rt, "key")
assert(ra == "dyn" and rb == 7 and rc == 9)
assert(s12().entry_executed == r0.entry_executed + 1)
assert(s12().entry_deopts == r0.entry_deopts)
assert(s12().entry_store_commits == r0.entry_store_commits)
local rm1, rm2, rm3 = f_read(rt, "missing")
assert(rm1 == nil and rm2 == 7 and rm3 == 9)
assert(s12().entry_deopts == r0.entry_deopts)

local f_store = fresh([[
local function f(t, k, v)
  t[k] = v
  return t[k]
end
return f
]])
opt12(f_store, "raw dynamic store")
local st1 = {}
local k0 = s12()
assert(f_store(st1, "strkey", "sv") == "sv" and st1.strkey == "sv")
assert(f_store(st1, 1, 11) == 11 and st1[1] == 11)
assert(f_store(st1, 2.5, "f") == "f" and st1[2.5] == "f")
assert(f_store(st1, true, false) == false and st1[true] == false)
local sk = s12()
assert(sk.entry_deopts == k0.entry_deopts,
       "admitted primitive keys/values must not deopt")
assert(sk.entry_store_commits == k0.entry_store_commits + 4,
       "store commit count for four dynamic stores")
-- Overwrite and nil delete.
assert(f_store(st1, "strkey", 42) == 42 and st1.strkey == 42)
assert(f_store(st1, "strkey", nil) == nil and st1.strkey == nil)
local sk2 = s12()
assert(sk2.entry_store_commits == sk.entry_store_commits + 2)
assert(sk2.entry_deopts == sk.entry_deopts)

local f_const_store = fresh([[
local function f(t, v)
  t.foo = v
  t[1] = v
  t[2] = v
  return t.foo, t[1], t[2]
end
return f
]])
opt12(f_const_store, "string/byte constant stores")
local ct = { foo = "old" }
local c0s = s12()
local ca, cb, cc = f_const_store(ct, "new")
assert(ca == "new" and cb == "new" and cc == "new")
assert(ct.foo == "new" and ct[1] == "new" and ct[2] == "new")
local c1s = s12()
assert(c1s.entry_store_commits == c0s.entry_store_commits + 3)
assert(c1s.entry_deopts == c0s.entry_deopts)
assert(c1s.entry_executed == c0s.entry_executed + 1)

local f_dyn_alloc = fresh([[
local function f(k, v)
  local a = {}
  a[k] = v
  a.hello = v
  a[1] = v
  return a
end
return f
]])
opt12(f_dyn_alloc, "TNEW plus new-key stores")
local ad0 = s12()
local at = f_dyn_alloc("dyn", "strval")
assert(at.dyn == "strval" and at.hello == "strval" and at[1] == "strval")
local ad1 = s12()
assert(ad1.entry_alloc_commits == ad0.entry_alloc_commits + 1)
assert(ad1.entry_store_commits == ad0.entry_store_commits + 3)
assert(ad1.entry_deopts == ad0.entry_deopts)
assert(ad1.entry_executed == ad0.entry_executed + 1)

local f_grow = fresh([[
local function f(t, n)
  local i = 1
  while i <= n do
    t[i] = i * 2
    i = i + 1
  end
  return t
end
return f
]])
opt12(f_grow, "array growth loop")
local gt = {}
local g0 = s12()
assert(f_grow(gt, 0) == gt and next(gt) == nil)
assert(f_grow(gt, 24) == gt)
for i = 1, 24 do assert(gt[i] == i * 2) end
local g1 = s12()
assert(g1.entry_store_commits == g0.entry_store_commits + 24)
assert(g1.entry_deopts == g0.entry_deopts)
assert(g1.entry_executed == g0.entry_executed + 2)

local f_grow_hash = fresh([[
local function f(t, keys, n)
  local i = 1
  while i <= n do
    local k = keys[i]
    t[k] = i
    i = i + 1
  end
  return t
end
return f
]])
opt12(f_grow_hash, "hash growth loop with dynamic string keys")
local keys = {}
for i = 1, 40 do keys[i] = "k" .. tostring(i) end
local ht = { keep = "yes" }
local h0 = s12()
f_grow_hash(ht, keys, 40)
for i = 1, 40 do assert(ht["k" .. tostring(i)] == i) end
assert(ht.keep == "yes")
local h1 = s12()
assert(h1.entry_store_commits == h0.entry_store_commits + 40)
assert(h1.entry_deopts == h0.entry_deopts)
-- pairs/next content parity with an oracle table.
local oracle = { keep = "yes" }
for i = 1, 40 do oracle["k" .. tostring(i)] = i end
assert(keys_of(ht) == keys_of(oracle), "pairs/next parity for grown table")

local f_alias = fresh([[
local function f(a, b, v)
  a.x = v
  b.y = a.x
  return a.y, b.x
end
return f
]])
opt12(f_alias, "alias/caller-visible writes")
local al = {}
local ala, alb = f_alias(al, al, "z")
assert(ala == "z" and alb == "z" and al.x == "z" and al.y == "z")
local alt = f_alias(al, al, al)
assert(alt == al and al.x == al and al.y == al,
       "table-valued alias store must be GC-visible")

local f_del = fresh([[
local function f(t, k)
  t[k] = nil
  return t[k]
end
return f
]])
opt12(f_del, "nil delete store")
local dt = { gone = 123 }
assert(f_del(dt, "gone") == nil and dt.gone == nil)
local dd0 = s12()
assert(f_del(dt, "missing") == nil)
assert(s12().entry_deopts == dd0.entry_deopts)
assert(s12().entry_executed == dd0.entry_executed + 1)

end

do
-- P03: GC-visible string/table stores, barriers/rooting and survival.
local f_gc = fresh([[
local function f(t, s)
  local v = {}
  v[1] = 42
  t.s = s
  t.v = v
  return v
end
return f
]])
opt12(f_gc, "GC-visible stores")
collectgarbage("collect")
local gtab = { keep = 1 }
collectgarbage("step")
local gstr = string.rep("q", 1024)
local gv = f_gc(gtab, gstr)
assert(gtab.s == gstr and gtab.v == gv and gtab.v[1] == 42)
gstr = nil
gv = nil
collectgarbage("collect")
assert(type(gtab.s) == "string" and #gtab.s == 1024)
assert(type(gtab.v) == "table" and gtab.v[1] == 42)
collectgarbage("step")
collectgarbage("collect")
assert(type(gtab.s) == "string" and gtab.v[1] == 42,
       "GC-visible values must survive forced GC")

local f_tdup_sur = fresh([[
local function f()
  local t = { a = 1, b = "keep" }
  return t
end
return f
]])
opt12(f_tdup_sur, "TDUP returned survival")
local sur = f_tdup_sur()
collectgarbage("collect")
assert(sur.a == 1 and sur.b == "keep" and type(sur) == "table")

end

do
-- P04/P08: after-effect exact-PC deopt, no replay, exact effect counters.
local SRC_AFTER = [[
local function f(t, k)
  local tmp = {}
  t.n = t.n + 1
  t.tmp = tmp
  local y = t[k]
  return tmp, y
end
return f
]]
local f_after = fresh(SRC_AFTER)
local oracle_after = fresh(SRC_AFTER)
opt12(f_after, "after-effect deopt")
local ta = { n = 0 }
local oa = { n = 0 }
local s_after0 = s12()
local ok1, ra1, ra2 = pcall(f_after, ta, nil)
local ok2, oa1, oa2 = pcall(oracle_after, oa, nil)
assert(ok1 == ok2, "after-effect pcall status parity")
if ok1 then
  assert(ra1 == ta.tmp and ra2 == oa2)
else
  assert(type(ra1) == "string" and ra1:find("table index", 1, true),
         "nil key read expected exact bytecode error: " .. tostring(ra1))
end
assert(ta.n == 1 and oa.n == 1 and ta.n == oa.n,
       "effect must commit exactly once (no replay)")
assert(type(ta.tmp) == "table")
local s_after1 = s12()
assert(s_after1.entry_alloc_commits == s_after0.entry_alloc_commits + 1,
       "after-effect TNEW allocation commit")
assert(s_after1.entry_store_commits == s_after0.entry_store_commits + 2,
       "after-effect stores committed before later guard failure")
assert(s_after1.entry_deopts > s_after0.entry_deopts and
       s_after1.entry_guard_failures > s_after0.entry_guard_failures)
assert(s_after1.entry_postcommit_deopts ==
       s_after0.entry_postcommit_deopts + 1,
       "postcommit deopt counter")
assert(s_after1.entry_replays == 0, "after-effect deopt must never replay")

-- Nil/NaN key pre-effect guard declines with bytecode error parity.
local SRC_KEYERR = [[
local function f(t, k, v)
  t[k] = v
  return t[k]
end
return f
]]
local f_keyerr = fresh(SRC_KEYERR)
local oracle_keyerr = fresh(SRC_KEYERR)
opt12(f_keyerr, "nil/NaN key errors")
local function call_pair(a, b, k, v)
  local pa, pb, pc = pcall(a, { seed = 1 }, k, v)
  local oa_, ob, oc = pcall(b, { seed = 1 }, k, v)
  return pa, pb, pc, oa_, ob, oc
end
local p1, e1, _ = call_pair(f_keyerr, oracle_keyerr, nil, 1)
local o1, oe1 = call_pair(oracle_keyerr, f_keyerr, nil, 1)
assert(p1 == false and o1 == false and type(e1) == "string" and
       e1:find("table index is nil", 1, true),
       "nil store key must error via bytecode: " .. tostring(e1))
local nan = 0 / 0
local ke0 = s12()
local p2, e2 = call_pair(f_keyerr, oracle_keyerr, nan, 1)
local o2, oe2 = call_pair(oracle_keyerr, f_keyerr, nan, 1)
assert(p2 == false and o2 == false and type(e2) == "string" and
       e2:find("table index is NaN", 1, true),
       "NaN store key must error via bytecode: " .. tostring(e2))
local ke1 = s12()
assert(ke1.entry_store_commits == ke0.entry_store_commits,
       "pre-effect key guard must not commit a store")
assert(ke1.entry_deopts > ke0.entry_deopts)
assert(ke1.entry_replays == 0)

end

do
-- P05: pre-effect metatable/metamethod/value/base guard declines.
local f_meta = fresh([[
local function f(t, v)
  t.x = v
  return t.x
end
return f
]])
opt12(f_meta, "metatable store guard")
local mm = 0
local mt = { __newindex = function(tt, k, v)
  mm = mm + 1
  rawset(tt, k, v)
end }
local mtab = setmetatable({}, mt)
local me0 = s12()
assert(f_meta(mtab, "meta-v") == "meta-v")
assert(mm == 1, "metamethod must run exactly once in original frame")
assert(rawget(mtab, "x") == "meta-v")
local me1 = s12()
assert(me1.entry_store_commits == me0.entry_store_commits,
       "metatable guard must decline before LXIR store")
assert(me1.entry_deopts > me0.entry_deopts)
assert(me1.entry_postcommit_deopts == me0.entry_postcommit_deopts)
assert(me1.entry_replays == 0)
local okm, r_meta = pcall(f_meta, 123, "v")
local okmo, r_metao = pcall(fresh([[
local function f(t, v)
  t.x = v
  return t.x
end
return f
]]), 123, "v")
assert(okm == okmo and okm == false and type(r_meta) == "string" and
       r_meta:find("attempt to index", 1, true))

local f_val = fresh([[
local function f(t, v)
  t.x = v
  t.y = v
  return t.x
end
return f
]])
opt12(f_val, "unsupported store value guard")
local flat_vals = { print, coroutine.create(function() end), io.stdout }
local ffi_ok, ffi = pcall(require, "ffi")
if ffi_ok then
  flat_vals[#flat_vals + 1] = ffi.new("int", 7)
end
for _, v in ipairs(flat_vals) do
  local vt = {}
  local v0 = s12()
  local vr = f_val(vt, v)
  assert(vr == v and vt.x == v and vt.y == v,
         "declined GC/non-scalar store must run in bytecode")
  local v1 = s12()
  assert(v1.entry_store_commits == v0.entry_store_commits,
         "unsupported value guard must decline pre-effect")
  assert(v1.entry_deopts > v0.entry_deopts and
         v1.entry_replays == 0)
end

local f_tblval = fresh([[
local function f(t)
  local v = { 1, 2 }
  v[3] = "three"
  t.v = v
  t.s = "gc-str"
  t[1] = v
  return v
end
return f
]])
opt12(f_tblval, "table/string value store acceptance")
local tvtab = {}
local tv0 = s12()
local tvv = f_tblval(tvtab)
assert(tvtab.v == tvv and tvtab.s == "gc-str" and tvtab[1] == tvv)
assert(tvv[1] == 1 and tvv[3] == "three")
local tv1 = s12()
assert(tv1.entry_store_commits == tv0.entry_store_commits + 4)
assert(tv1.entry_alloc_commits == tv0.entry_alloc_commits + 1)
assert(tv1.entry_deopts == tv0.entry_deopts)

end

do
-- P06: loops/PHIs/branches with allocation/store, multi-returns.
local f_loopnew = fresh([[
local function f(n)
  local out = {}
  local i = 1
  while i <= n do
    local x = {}
    x[1] = i
    out[i] = x
    i = i + 1
  end
  return out
end
return f
]])
opt12(f_loopnew, "loop allocation/store")
local ln0 = s12()
local lo0 = f_loopnew(0)
assert(type(lo0) == "table" and next(lo0) == nil)
local lo5 = f_loopnew(5)
assert(#lo5 == 5)
for i = 1, 5 do
  assert(type(lo5[i]) == "table" and lo5[i][1] == i)
  for j = i + 1, 5 do assert(lo5[i] ~= lo5[j]) end
end
local ln1 = s12()
assert(ln1.entry_alloc_commits == ln0.entry_alloc_commits + 1 + 1 + 5,
       "loop TNEW commits per iteration plus entry/exit")
assert(ln1.entry_store_commits == ln0.entry_store_commits + 5 + 5,
       "loop stores per iteration")
assert(ln1.entry_deopts == ln0.entry_deopts and ln1.entry_replays == 0)

local f_phitab = fresh([[
local function f(n, a, b)
  local out = {}
  local t = a
  local i = 1
  while i <= n do
    if i == 2 then
      t = b
    end
    out[i] = t
    i = i + 1
  end
  return out
end
return f
]])
opt12(f_phitab, "table-valued PHI")
local pa_t, pb_t = { name = "a" }, { name = "b" }
local ph = f_phitab(4, pa_t, pb_t)
assert(ph[1] == pa_t and ph[2] == pb_t and ph[3] == pb_t and
       ph[4] == pb_t, "table PHI values")
assert(s12().entry_replays == 0)

local f_branchalloc = fresh([[
local function f(c, x)
  local t
  if c then
    t = {}
  else
    t = { 1, 2 }
  end
  t[3] = x
  return t
end
return f
]])
opt12(f_branchalloc, "branch allocation with PHI table")
local b1 = f_branchalloc(true, "x1")
local b2 = f_branchalloc(false, "x2")
assert(b1[1] == nil and b1[2] == nil and b1[3] == "x1")
assert(b2[1] == 1 and b2[2] == 2 and b2[3] == "x2")
assert(b1 ~= b2)
assert(s12().entry_replays == 0)

local f_rets = fresh([[
local function f(n)
  local a = {}
  a[1] = n
  local b = { 1, 2 }
  b[3] = n
  return a, b
end
return f
]])
opt12(f_rets, "RETN table returns")
local ra_t, rb_t = f_rets(7)
assert(ra_t[1] == 7 and rb_t[1] == 1 and rb_t[2] == 2 and rb_t[3] == 7)
local new_s0 = s12()
local ra_t2, rb_t2 = f_rets(8)
assert(ra_t2 ~= ra_t and rb_t2 ~= rb_t and ra_t2[1] == 8)
assert(s12().entry_alloc_commits == new_s0.entry_alloc_commits + 2,
       "two allocations in one return path")

end

do
-- P01/P08 primitive ops, constants, branches, RET0, NOT/UNM/comparisons.
local f_ops = fresh([[
local function f(a, b, c)
  local x = -a + b * c - a / b + a % c
  local y = not (a == b)
  if a < b and c >= a then
    y = true
  end
  if a ~= b then
    x = x + 1
  end
  return x, y
end
return f
]])
local oracle_ops = fresh([[
local function f(a, b, c)
  local x = -a + b * c - a / b + a % c
  local y = not (a == b)
  if a < b and c >= a then
    y = true
  end
  if a ~= b then
    x = x + 1
  end
  return x, y
end
return f
]])
opt12(f_ops, "primitive ops")
local op0 = s12()
local oa_, ob_ = f_ops(7, 3, 5)
local ooa, oob = oracle_ops(7, 3, 5)
assert(oa_ == ooa and ob_ == oob, "arithmetic/comparison/branch parity")
local op1 = s12()
assert(op1.entry_deopts == op0.entry_deopts and
       op1.entry_executed == op0.entry_executed + 1)

local f_consts = fresh([[
local function f()
  return nil, true, false, "s", 123
end
return f
]])
opt12(f_consts, "constant/RETN values")
local c1, c2, c3, c4, c5 = f_consts()
assert(c1 == nil and c2 == true and c3 == false and c4 == "s" and c5 == 123)

local f_ret0 = fresh([[
local function f(x)
  local t = {}
  t[1] = x
end
return f
]])
opt12(f_ret0, "RET0 plus TNEW/store")
local rr = f_ret0(5)
assert(rr == nil)
assert(s12().entry_replays == 0)

local f_not = fresh([[
local function f(a)
  return not a
end
return f
]])
opt12(f_not, "NOT truthiness")
assert(f_not(nil) == true and f_not(false) == true and
       f_not(0) == false and f_not("") == false and f_not({}) == false)

local f_up = fresh([[
local up = { k = 11 }
local function f()
  return up.k
end
return f
]])
opt12(f_up, "GETUPVAL read")
assert(f_up() == 11)
local f_aritherr = fresh([[
local function f(a, b)
  return a + b
end
return f
]])
local f_arithoracle = fresh([[
local function f(a, b)
  return a + b
end
return f
]])
opt12(f_aritherr, "mixed arithmetic deopt")
local am0 = s12()
local aok, ares = pcall(f_aritherr, "1", "2")
local aok2, ares2 = pcall(f_arithoracle, "1", "2")
assert(aok == aok2 and (not aok or ares == ares2),
       "mixed arithmetic must delegate with bytecode parity")
assert(s12().entry_deopts > am0.entry_deopts and
       s12().entry_replays == 0)

local f_cmp = fresh([[
local function f(a, b)
  return a < b
end
return f
]])
local f_cmporacle = fresh([[
local function f(a, b)
  return a < b
end
return f
]])
opt12(f_cmp, "mixed ordered comparison deopt")
local cm0 = s12()
local cok, cres = pcall(f_cmp, "2", 10)
local cok2, cres2 = pcall(f_cmporacle, "2", 10)
assert(cok == cok2 and (not cok or cres == cres2),
       "mixed ordered compare bytecode parity")
if not cok then
  assert(type(cres) == "string" and cres:find("attempt to compare", 1, true))
end
assert(s12().entry_deopts > cm0.entry_deopts and
       s12().entry_replays == 0)

local f_addmeta = fresh([[
local function f(a, b)
  return a + b
end
return f
]])
opt12(f_addmeta, "arithmetic metamethod delegation")
local addmm = 0
local addmt = setmetatable({}, {
  __add = function(a, b) addmm = addmm + 1; return "added" end
})
local f_addoracle = fresh([[
local function f(a, b)
  return a + b
end
return f
]])
local add0 = s12()
local ar1, ar2 = f_addmeta(addmt, addmt)
local ao1, ao2 = f_addoracle(addmt, addmt)
assert(ar1 == ao1 and ar1 == "added" and addmm == 2,
       "metamethod must run once per oracle/M12 call in original frame")
assert(s12().entry_deopts > add0.entry_deopts and
       s12().entry_replays == 0)

end

do
-- P08: hooks and non-main-thread entry decline (bytecode/oracle parity).
local f_hook = fresh([[
local function f(t, x)
  t[1] = x + 1
  return t[1]
end
return f
]])
opt12(f_hook, "hooks gate")
local hook_hits = 0
local hook_whats = {}
debug.sethook(function()
  hook_hits = hook_hits + 1
  local inf = debug.getinfo(2, "S")
  hook_whats[#hook_whats + 1] = inf and inf.what or "?"
end, "l", 0)
local h0s = s12()
local htab = { 0 }
local hres = f_hook(htab, 4)
debug.sethook()
assert(hres == 5 and htab[1] == 5)
assert(hook_hits >= 1, "hook must fire in original bytecode frame")
for _, w in ipairs(hook_whats) do
  assert(w == "Lua" or w == "main",
         "hook observed C/wrapper frame: " .. tostring(w))
end
local h1s = s12()
assert(h1s.entry_declined == h0s.entry_declined + 1,
       "active hook must decline at entry gate")
assert(h1s.entry_executed == h0s.entry_executed)
assert(h1s.entry_deopts == h0s.entry_deopts)

local f_co = fresh([[
local function f(t, x)
  t[1] = x + 1
  return t[1]
end
return f
]])
opt12(f_co, "non-main-thread gate")
local co0s = s12()
local co = coroutine.create(function()
  local t = { 0 }
  local r = f_co(t, 7)
  return r, t[1]
end)
local cok2_, cr, crt = coroutine.resume(co)
assert(cok2_ and cr == 8 and crt == 8)
local co1s = s12()
assert(co1s.entry_declined == co0s.entry_declined + 1,
       "non-main-thread call must decline at entry gate")
assert(co1s.entry_executed == co0s.entry_executed)
assert(co1s.entry_deopts == co0s.entry_deopts)

end

do
-- P07: allocator-limit entry gate decline and threshold exact-PC delegation.
local ALCUR = collectgarbage("getallocatorlimit")
local used_bytes = collectgarbage("allocated")
local oldlim = collectgarbage("setallocatorlimit", used_bytes + 4 * 1024 * 1024)
local f_lim = fresh([[
local function f()
  local t = {}
  t[1] = 9
  return t
end
return f
]])
opt12(f_lim, "alloclimit entry gate")
local lim0 = s12()
local limt = f_lim()
assert(limt[1] == 9)
local lim1 = s12()
assert(lim1.entry_declined == lim0.entry_declined + 1,
       "alloclimit active must decline at entry gate")
assert(lim1.entry_executed == lim0.entry_executed and
       lim1.entry_alloc_commits == lim0.entry_alloc_commits and
       lim1.entry_store_commits == lim0.entry_store_commits)
collectgarbage("setallocatorlimit", oldlim)
assert(collectgarbage("getallocatorlimit") == ALCUR)

local f_thr = fresh([[
local function f()
  local t = {}
  return t
end
return f
]])
opt12(f_thr, "TNEW threshold pre-effect guard")
local oldpause = collectgarbage("setpause", 1)
collectgarbage("collect")
local thr0 = s12()
local thrtab = f_thr()
assert(type(thrtab) == "table")
local thr1 = s12()
assert(thr1.entry_alloc_commits == thr0.entry_alloc_commits,
       "TNEW threshold guard must decline before allocation commit")
assert(thr1.entry_deopts > thr0.entry_deopts)
assert(thr1.entry_postcommit_deopts == thr0.entry_postcommit_deopts)
assert(thr1.entry_replays == 0)
collectgarbage("setpause", oldpause)
collectgarbage("collect")
collectgarbage("collect")
local thr2 = s12()
local thrtab2 = f_thr()
assert(type(thrtab2) == "table" and thrtab2 ~= thrtab)
local thr3 = s12()
assert(thr3.entry_alloc_commits == thr2.entry_alloc_commits + 1,
       "healthy threshold call must commit TNEW")
assert(thr3.entry_executed == thr2.entry_executed + 1)
assert(thr3.entry_deopts == thr2.entry_deopts)

end

do
-- P09: fail-closed negatives (calls/writes/CAT/LEN/varargs, cross-mode,
-- preload/serialization, malformed blobs, v5 callframe).
reject12([[
local function h(x) return x + 1 end
local function f(x) return h(x) end
return f
]], "call")
reject12([[
local function f(...) return ... end
return f
]], "vararg")
reject12([[
local n = 1
local function f(x) n = x; return n end
return f
]], "SETUPVAL")
reject12([[
local function f(x) g_m12s1_global = x; return x end
return f
]], "global write")
reject12([[
local function f(x) return x .. "a" end
return f
]], "CAT")
reject12([[
local function f(x) return #x end
return f
]], "LEN")
reject12([[
local function f() local function g() return 1 end return g() end
return f
]], "child proto/CALL")
assert(reject12(42, "non-function") ~= nil)
-- NOJIT flag negative (if jit module present).
local okj, jitmod = pcall(require, "jit")
if okj then
  local f_nj = fresh([[
local function f(x) return x + 1 end
return f
]])
  pcall(jitmod.off, f_nj)
  local nj_ok, nj_r, nj_e = pcall(xi.m12s1.optin, f_nj)
  assert(nj_ok and nj_r == nil and type(nj_e) == "string" and
         nj_e:find("unsupported flags", 1, true),
         "PROTO_NOJIT must reject at opt-in: " .. tostring(nj_e))
end

end

do
-- P10: cross-mode active conflict fail-closed in every direction; legacy
-- stats and sidecars untouched; idempotence/identity.
local f_m12 = fresh([[
local function f(t, x)
  t.foo = x
  return t.foo
end
return f
]])
opt12(f_m12, "cross-mode M12 target")
local m12blob = assert(xi.dump(f_m12))
assert(type(m12blob) == "string" and #m12blob > 48)
assert(m12blob:sub(1, 4) == "XIB1" and u32le(m12blob, 4) == 2 and
       u32le(m12blob, 8) == 4 and u32le(m12blob, 36) == 0,
       "M12 serialized header must remain XIB1 format2 v4 flags0")
local mtabc = { foo = 1 }
local m12c0, m12e0 = s12().entry_compiled, s12().entry_executed
assert(f_m12(mtabc, 2) == 2 and s12().entry_executed == m12e0 + 1)
local m11c0, m12r0 = s1().entry_compiled, s1().entry_rejected
local r_m11, e_m11 = xi.m11.optin(f_m12)
assert(r_m11 == nil and type(e_m11) == "string" and #e_m11 > 0,
       "M11 optin must reject active M12")
assert(s1().entry_rejected == m12r0 + 1 and
       s1().entry_compiled == m11c0)
assert(xi.m11.optin(f_m12) == nil, "M11 cross reject must repeat fail-closed")
local r_m11s2, e_m11s2 = xi.m11s2.optin(f_m12)
assert(r_m11s2 == nil and type(e_m11s2) == "string" and #e_m11s2 > 0,
       "M11-S2 optin must reject active M12")
assert(xi.m11s2.optin(f_m12) == nil)
assert(s12().entry_compiled == m12c0 and s12().entry_executed == m12e0 + 1)
assert(xi.dump(f_m12) == m12blob, "cross reject must not alter M12 sidecar")
local mtabc2 = { foo = 1 }
assert(f_m12(mtabc2, 3) == 3 and s12().entry_executed == m12e0 + 2,
       "M12 marker must remain active after cross rejection")

local f_s1 = fresh([[
local function f(t, x)
  t[1] = t[1] + x
  return t[1]
end
return f
]])
assert(xi.m11.optin(f_s1) == f_s1, "legacy M11 optin must remain valid")
local s1tab = { 10 }
assert(f_s1(s1tab, 2) == 12 and s1tab[1] == 12)
local s1blob = assert(xi.dump(f_s1))
local s12c0, s12r0 = s12().entry_compiled, s12().entry_rejected
local rm12, em12 = xi.m12s1.optin(f_s1)
assert(rm12 == nil and type(em12) == "string" and #em12 > 0,
       "M12 optin must reject active M11")
assert(s12().entry_rejected == s12r0 + 1 and
       s12().entry_compiled == s12c0)
assert(xi.m11.optin(f_s1) == f_s1)
assert(xi.dump(f_s1) == s1blob)
local s1tab2 = { 20 }
assert(f_s1(s1tab2, 3) == 23 and s1tab2[1] == 23)

local f_s2 = fresh([[
local function f(t, x)
  t.foo = x
  return t.foo
end
return f
]])
assert(xi.m11s2.optin(f_s2) == f_s2, "M11-S2 optin must remain valid")
local s2tab = { foo = 1 }
assert(f_s2(s2tab, 2) == 2 and s2tab.foo == 2)
local s2blob = assert(xi.dump(f_s2))
local s12c1, s12r1 = s12().entry_compiled, s12().entry_rejected
local rm12b, em12b = xi.m12s1.optin(f_s2)
assert(rm12b == nil and type(em12b) == "string" and #em12b > 0,
       "M12 optin must reject active M11-S2")
assert(s12().entry_rejected == s12r1 + 1 and
       s12().entry_compiled == s12c1)
assert(xi.m11s2.optin(f_s2) == f_s2)
assert(xi.dump(f_s2) == s2blob)
local s2tab2 = { foo = 1 }
assert(f_s2(s2tab2, 4) == 4 and s2tab2.foo == 4)

-- M12 optin on an already M12-marked function is idempotent (identity, no
-- recompile/registry churn), even across rejected cross-mode attempts.
local fi_c = s12().entry_compiled
assert(xi.m12s1.optin(f_m12) == f_m12)
assert(xi.m12s1.optin(f_m12) == f_m12)
assert(s12().entry_compiled == fi_c, "repeated M12 optin no recompile")

-- Inert VERIFIED provenance does not activate entry; preload clear/redump.
local f_inert = fresh([[
local function f(x)
  return x + 1
end
return f
]])
assert(xi.m11.optin(f_inert) == f_inert)
local inert_blob = assert(xi.dump(f_inert))
local inert_ok, inert_res, inert_err = pcall(xi.preload, f_inert, inert_blob)
assert(inert_ok and inert_res == true,
       "same-blob preload clear failed: " .. tostring(inert_err))
local inert_c = s1().entry_compiled
local inert_e = s1().entry_executed
assert(f_inert(4) == 5)
assert(s1().entry_compiled == inert_c and s1().entry_executed == inert_e,
       "inert VERIFIED must not activate M11 entry")
assert(xi.dump(f_inert) == inert_blob, "inert dump identity preserved")
opt12(f_inert, "M12 optin after inert M11 VERIFIED provenance")
local inert_m12_e = s12().entry_executed
assert(f_inert(5) == 6)
assert(s12().entry_executed == inert_m12_e + 1)

-- Same-blob preload clears active M12 marker/registry; failed preload clears
-- nothing; fresh preload never activates; re-optin attaches cleanly.
local SRC_PRELOAD = [[
local function f(t, v)
  local a = {}
  a[1] = v
  t.tag = a
  return a[1]
end
return f
]]
local f_p = fresh(SRC_PRELOAD)
opt12(f_p, "preload target")
local pblob = assert(xi.dump(f_p))
local ptab = {}
local pc0 = s12()
assert(f_p(ptab, 9) == 9 and ptab.tag[1] == 9)
assert(s12().entry_alloc_commits == pc0.entry_alloc_commits + 1)
assert(s12().entry_store_commits == pc0.entry_store_commits + 2)
local pf_ok, pf_res, pf_err = pcall(xi.preload, f_p, "not-the-same-blob")
assert(pf_ok and pf_res == nil and type(pf_err) == "string")
local ptab2 = {}
assert(f_p(ptab2, 10) == 10 and s12().entry_executed == pc0.entry_executed + 2,
       "failed preload must leave active M12 marker intact")
local pre_before = s12()
local pb_ok, pb_res, pb_err = pcall(xi.preload, f_p, pblob)
assert(pb_ok and pb_res == true, "same-blob M12 preload failed: " ..
       tostring(pb_err))
assert(s12().entry_compiled == pre_before.entry_compiled)
local ptab3 = {}
assert(f_p(ptab3, 11) == 11 and ptab3.tag[1] == 11)
assert(s12().entry_executed == pre_before.entry_executed and
       s12().entry_alloc_commits == pre_before.entry_alloc_commits,
       "successful preload must clear M12 marker/registry")
assert(xi.dump(f_p) == pblob, "preload clear must preserve blob identity")
opt12(f_p, "re-optin after preload")
assert(xi.dump(f_p) == pblob, "re-optin dump identity")
local ptab4 = {}
assert(f_p(ptab4, 12) == 12 and ptab4.tag[1] == 12)
assert(s12().entry_executed == pre_before.entry_executed + 1)

-- Fresh preload of a legacy-admitted local-table M12 sidecar: preload
-- succeeds byte-identically but never activates M12 entry; re-opt-in works.
local f_fp = fresh([[
local function f()
  local t = {}
  t[1] = 1
  return t
end
return f
]])
opt12(f_fp, "fresh preload target")
local fpblob = assert(xi.dump(f_fp))
local g_fp = fresh([[
local function f()
  local t = {}
  t[1] = 1
  return t
end
return f
]])
local fp_ok, fp_res, fp_err = pcall(xi.preload, g_fp, fpblob)
assert(fp_ok and fp_res == true,
       "fresh legacy-admitted M12 preload failed: " .. tostring(fp_err))
local fp_exec0 = s12().entry_executed
local fpt = g_fp()
assert(fpt[1] == 1 and s12().entry_executed == fp_exec0,
       "fresh preload must never activate M12 entry")
opt12(g_fp, "fresh preload then M12 optin")
local fp_exec1 = s12().entry_executed
local fpt2 = g_fp()
assert(fpt2[1] == 1 and s12().entry_executed == fp_exec1 + 1 and
       fpt2 ~= fpt)

-- Fresh preload of an M12 blob whose shape legacy verification rejects fails
-- closed (never activates M12 entry and clears nothing).
local g_p = fresh(SRC_PRELOAD)
local p2_c0, p2_r0, p2_e0, p2_d0 =
  s12().entry_compiled, s12().entry_rejected,
  s12().entry_executed, s12().entry_deopts
local p2_ok, p2_res, p2_err = pcall(xi.preload, g_p, pblob)
if p2_ok and p2_res == true then
  local ptab5 = {}
  assert(g_p(ptab5, 21) == 21 and ptab5.tag[1] == 21)
  assert(s12().entry_executed == p2_e0 and
         s12().entry_compiled == p2_c0 and
         s12().entry_rejected == p2_r0 and
         s12().entry_deopts == p2_d0,
         "fresh preload must never activate M12 entry")
  opt12(g_p, "fresh preload then M12 optin")
  local ptab6 = {}
  assert(g_p(ptab6, 22) == 22 and ptab6.tag[1] == 22)
  assert(s12().entry_compiled == p2_c0 + 1 and
         s12().entry_executed == p2_e0 + 1)
else
  assert(p2_ok and p2_res == nil and type(p2_err) == "string" and #p2_err > 0,
         "fresh M12 preload must fail closed or not activate")
  assert(s12().entry_compiled == p2_c0 and
         s12().entry_executed == p2_e0 and
         s12().entry_deopts == p2_d0 and
         s12().entry_rejected == p2_r0)
end

-- Nonzero serialized flags / damaged blobs fail closed; failed preload clears
-- nothing and leaves fresh targets unmarked.
local bad_flags = fix_crc(put_u32le(pblob, 36, 1))
assert(u32le(bad_flags, 36) == 1)
local gf_bad = fresh(SRC_PRELOAD)
local bf_c0, bf_r0, bf_e0 = s12().entry_compiled, s12().entry_rejected,
                           s12().entry_executed
local bf_ok, bf_res, bf_err = pcall(xi.preload, gf_bad, bad_flags)
assert(bf_ok and bf_res == nil and type(bf_err) == "string" and
       bf_err:find("bad XI blob flags", 1, true),
       "nonzero blob flags must reject: " .. tostring(bf_err))
assert(s12().entry_compiled == bf_c0 and s12().entry_rejected == bf_r0 and
       s12().entry_executed == bf_e0)
local pbad_ok, pbad_res, pbad_err = pcall(xi.preload, f_p, bad_flags)
assert(pbad_ok and pbad_res == nil and type(pbad_err) == "string")
assert(xi.dump(f_p) == pblob, "failed damaged preload must preserve active dump")
local ptab7 = {}
assert(f_p(ptab7, 13) == 13 and s12().entry_executed == bf_e0 + 1,
       "failed damaged preload must preserve active M12 marker")
local trunc_ok, trunc_res, trunc_err = pcall(xi.preload, gf_bad,
                                             pblob:sub(1, 20))
assert(trunc_ok and trunc_res == nil and type(trunc_err) == "string" and
       #trunc_err > 0, "truncated blob must reject")

-- v5 callframe sidecar rejection on M12 optin (when callframe API exists).
if type(xi.jit) == "table" and type(xi.jit.compile_callframe) == "function" then
  local f_v5 = fresh([[
local function f(x)
  return x + 1
end
return f
]])
  local v5ok, v5res = pcall(xi.jit.compile_callframe, f_v5)
  if v5ok and v5res == f_v5 then
    local rv5, ev5 = xi.m12s1.optin(f_v5)
    assert(rv5 == nil and type(ev5) == "string" and
           ev5:find("XI v5 callframe sidecar rejected by M12-S1 opt-in",
                    1, true),
           "v5 callframe must reject at M12 optin: " .. tostring(ev5))
  end
end

end

do
-- P11: genuine default/-joff identical behavior is enforced by run.sh; here
-- verify opt-in/address/identity and deterministic repeated calls.
local f_repeat = fresh([[
local function f(n)
  local t = {}
  local i = 1
  while i <= n do
    local x = { i }
    t[i] = x
    i = i + 1
  end
  return t
end
return f
]])
opt12(f_repeat, "repeat deterministic")
local rep_keys = {}
for r = 1, 3 do
  local t = f_repeat(8)
  assert(#t == 8)
  local sig = {}
  for i = 1, 8 do
    assert(t[i][1] == i)
    sig[#sig + 1] = tostring(t[i][1])
  end
  rep_keys[#rep_keys + 1] = table.concat(sig, ",")
  assert(s12().entry_replays == 0)
end
assert(rep_keys[1] == rep_keys[2] and rep_keys[2] == rep_keys[3])

end

do
-- P12: namespace reset isolation and counter sanity.
local snapshot_m11 = snap(s1())
local snapshot_m11s2 = snap(s2())
local snapshot_xi = snap(xi.stats())
local m12_before_reset = snap(s12())
xi.m12s1.statsreset()
for k, v in pairs(s12()) do
  assert(v == 0, "M12 statsreset left " .. k .. "=" .. tostring(v))
end
same_stats(s1(), snapshot_m11, "M12 statsreset vs M11")
same_stats(s2(), snapshot_m11s2, "M12 statsreset vs M11-S2")
same_stats(xi.stats(), snapshot_xi, "M12 statsreset vs legacy xi.stats")
assert(m12_before_reset.entry_compiled > 0 or
       m12_before_reset.entry_rejected > 0)
-- Now execute one call so M12 has counters, then reset other namespaces and
-- verify they do not touch M12.
local once_f = fresh([[
local function f(t, x)
  local a = {}
  a[1] = x
  t[1] = a
  return a
end
return f
]])
opt12(once_f, "reset isolation")
assert(once_f({}, 3)[1] == 3)
local m12_keep = snap(s12())
local keep_m11, keep_s2, keep_xi = snap(s1()), snap(s2()), snap(xi.stats())
xi.m11.statsreset()
xi.m11s2.statsreset()
xi.statsreset()
same_stats(s12(), m12_keep, "other statsreset vs M12")
assert(s1().entry_compiled == 0 and s2().entry_compiled == 0)
assert(m12_keep.entry_compiled > 0 and m12_keep.entry_alloc_commits > 0 and
       m12_keep.entry_store_commits > 0)
assert(s12().entry_replays == 0)
assert(s1().entry_replays == 0 and s2().entry_replays == 0)
check_stat_keys(s12(), STAT_KEYS, "final xi.m12s1.stats()")
end

xi.m11.statsreset()
xi.m11s2.statsreset()
xi.m12s1.statsreset()
assert(s12().entry_replays == 0, "M12 never replays")
assert(s1().entry_replays == 0, "legacy S1 never replays")
assert(s2().entry_replays == 0, "legacy S2 never replays")
print("M12S1_OK compiled=" .. tostring(s12().entry_compiled) ..
      " executed=" .. tostring(s12().entry_executed) ..
      " deopts=" .. tostring(s12().entry_deopts) ..
      " rejected=" .. tostring(s12().entry_rejected) ..
      " alloc_commits=" .. tostring(s12().entry_alloc_commits) ..
      " store_commits=" .. tostring(s12().entry_store_commits))
