-- M11-S1 implementation test: VM-mediated whole-function entry in the
-- original Lua frame, exact-PC pre/post-effect deopt, and fail-closed rejects.
local ffi_ok, ffi = pcall(require, "ffi")
if ffi_ok and ffi.os == "Windows" and ffi.arch == "x64" then
  -- Still exercise the interpreter path on Windows x64 (no OS-specific code).
end
local xi = require("jit.xi")
assert(type(xi) == "table")
assert(type(xi.m11) == "table")
assert(type(xi.m11.optin) == "function")
assert(type(xi.m11.stats) == "function")
assert(type(xi.m11.statsreset) == "function")

local function fresh(src)
  local chunk = assert(loadstring(src))
  return chunk()
end

local function stats()
  return xi.m11.stats()
end

local function u32le(s, o)
  local a, b, c, d = s:byte(o + 1, o + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end

local function check_reject(src, label)
  local f = fresh(src)
  local before = stats()
  local ok, res, err = pcall(xi.m11.optin, f)
  local after = stats()
  assert(ok, label .. ": optin threw: " .. tostring(err))
  assert(res == nil and type(err) == "string" and #err > 0,
         label .. ": expected nil+error, got " .. tostring(res) .. "/" .. tostring(err))
  assert(after.entry_rejected == before.entry_rejected + 1,
         label .. ": rejected counter did not increment")
  assert(after.entry_compiled == before.entry_compiled,
         label .. ": rejection counted as compiled")
  assert(after.entry_executed == before.entry_executed and
         after.entry_replays == 0,
         label .. ": rejection executed/replayed")
  return err
end

-- P1: opt-in returns the exact Lua function object; no wrapper; counters.
local f_end = fresh([[
local function f(t, x)
  t[1] = t[1] + x
  return t[1], x + 1
end
return f
]])
local e0 = stats()
local r_end, e_err = xi.m11.optin(f_end)
assert(r_end == f_end, "optin must return identity function: " .. tostring(e_err))
assert(type(debug.getinfo(f_end, "S").what) == "string" and
       debug.getinfo(f_end, "S").what == "Lua", "wrapper frame must not replace Lua identity")
local e1 = stats()
assert(e1.entry_compiled == e0.entry_compiled + 1, "compile counter")
assert(e1.entry_executed == 0, "no execution at opt-in")
local t_end = { 10, 0 }
local a1, b1 = f_end(t_end, 2)
assert(a1 == 12 and b1 == 3 and t_end[1] == 12, "endpoint semantics")
local e2 = stats()
assert(e2.entry_executed >= 1, "entry executed counter")
assert(e2.entry_replays == 0, "no replay")
assert(e2.entry_compiled == e1.entry_compiled, "no recompile on run")
assert(xi.m11.optin(f_end) == f_end, "idempotent opt-in identity")
assert(stats().entry_compiled == e1.entry_compiled,
       "idempotent opt-in must not count a recompile")

-- P6: whole-function branches/returns, not a loop-only pattern.
local f_branch = fresh([[
local function f(a, b)
  local x = a + b
  if x > 10 then return x - 1, x + 2 else return x, x * 2 end
end
return f
]])
local wrap = xi.m11.optin(f_branch)
assert(wrap == f_branch, "branch identity")
local br1, br2 = f_branch(7, 8)
assert(br1 == 14 and br2 == 17, "true branch")
local br3, br4 = f_branch(2, 3)
assert(br3 == 5 and br4 == 10, "false branch")

-- P2/P5: post-committed-effect guard deopt resumes at exact later PC,
-- preserves committed heap state once, never replays whole call.
local f_resume = fresh([[
local function f(t, x, y)
  local a = x + 1
  t[1] = t[1] + 1
  local b = a * 2 + y
  t[2] = t[2] + b
  return a, b, t[1], t[2]
end
return f
]])
wrap = xi.m11.optin(f_resume)
assert(wrap == f_resume, "resume identity")
local tr = { 1, 2 }
local ra, rb, rc, rd = f_resume(tr, 3, 4)
assert(ra == 4 and rb == 12 and rc == 2 and rd == 14, "resume warm semantics")
xi.m11.statsreset()
local tr2 = { 1, 2 }
local ok_bad, err_bad = pcall(f_resume, tr2, 3, "bad")
assert(not ok_bad and type(err_bad) == "string", "non-number string must error after effect")
assert(tr2[1] == 2 and tr2[2] == 2,
       "committed store once; later store not reached: t1=" .. tostring(tr2[1]) ..
       " t2=" .. tostring(tr2[2]))
local s_bad = stats()
assert(s_bad.entry_deopts >= 1 and s_bad.entry_replays == 0,
       "deopt counter/no replay")
assert(s_bad.entry_guard_failures >= 1, "post-commit guard failure recorded")
local tr3 = { 1, 2 }
local a3, b3, c3, d3 = f_resume(tr3, 3, "4")
assert(a3 == 4 and b3 == 12 and c3 == 2 and d3 == 14,
       "numeric string resumes original bytecode arithmetic")
assert(tr3[1] == 2 and tr3[2] == 14, "bytecode finishes remaining store once")
local s_num = stats()
assert(s_num.entry_replays == 0 and s_num.entry_guard_failures >= 1,
       "post-commit numeric-string deopt/no replay")

-- P2/P5: metatable mutation after warm guards before effect and resumes at
-- the exact table-read source PC; no partial M11 store, no replay.
local f_pre = fresh([[
local function f(t, x)
  t[1] = t[1] + x
  return t[1]
end
return f
]])
wrap = xi.m11.optin(f_pre)
local tp = { 10 }
assert(f_pre(tp, 2) == 12 and tp[1] == 12, "pre warm")
xi.m11.statsreset()
setmetatable(tp, {
  __index = function() return 100 end,
  __newindex = function(tt, k, v) rawset(tt, k, v) end,
})
local rp = f_pre(tp, 5)
assert(rp == 17 and tp[1] == 17, "metatable guard deopt parity")
local s_pre = stats()
assert(s_pre.entry_replays == 0 and s_pre.entry_deopts >= 1,
       "pre-effect deopt recorded")
assert(s_pre.entry_guard_failures >= 1, "pre-commit guard failure recorded")

-- P5: runtime stores are restricted to numeric keys and primitive numeric
-- values; string key/value mutation guards before effect and resumes exactly.
local f_key = fresh([[
local function f(t, k, x)
  local a = t[k]
  t[k] = (a or 0) + x
  return t[k], t[1]
end
return f
]])
wrap = xi.m11.optin(f_key)
assert(wrap == f_key, "key guard identity")
local tk = { 10 }
assert(f_key(tk, 1, 2) == 12 and tk[1] == 12, "numeric key warm")
xi.m11.statsreset()
local tb = { bad = 7 }
local kv1, kv2 = f_key(tb, "bad", 3)
assert(kv1 == 10 and kv2 == nil and tb.bad == 10 and tb[1] == nil,
       "string key store deopts before effect and bytecode finishes exactly once")
local s_key = stats()
assert(s_key.entry_deopts >= 1 and s_key.entry_replays == 0 and
       s_key.entry_guard_failures >= 1, "string key pre-effect guard counters")

-- P9 plan section 4.4: successful same-blob preload on an already M11-opted
-- function clears the runtime-only marker and metadata registry; subsequent
-- calls execute legacy original bytecode with no M11 entry counters, while
-- preload return/blob identity/fresh non-activation stay intact and opt-in can
-- cleanly reattach exactly once afterwards.
local SRC_SAME_PRELOAD = [[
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
local f_same = fresh(SRC_SAME_PRELOAD)
local s_same0 = stats()
assert(xi.m11.optin(f_same) == f_same, "same-blob optin identity")
local s_same1 = stats()
assert(s_same1.entry_compiled == s_same0.entry_compiled + 1,
       "same-blob optin compiled once")
assert(s_same1.entry_rejected == s_same0.entry_rejected,
       "same-blob optin not rejected")
local t_same = { 10, 0 }
local sa, sb = f_same(t_same, 2)
assert(sa == 3 and sb == 13 and t_same[1] == 13,
       "same-blob pre-optin M11 semantics")
local s_same_pre = stats()
assert(s_same_pre.entry_executed == s_same1.entry_executed + 1,
       "same-blob pre-optin entry execution")
local blob_same, berr_same = xi.dump(f_same)
assert(type(blob_same) == "string" and #blob_same > 48,
       "same-blob dump failed: " .. tostring(berr_same))
assert(blob_same:sub(1, 4) == "XIB1" and u32le(blob_same, 4) == 2 and
       u32le(blob_same, 8) == 4 and u32le(blob_same, 36) == 0,
       "same-blob header must remain format 2 version 4 flags 0")
local ok_same, res_same, err_same = pcall(xi.preload, f_same, blob_same)
assert(ok_same and res_same == true,
       "same-blob preload on opted target failed: " .. tostring(err_same))
assert(xi.dump(f_same) == blob_same, "same-blob dump identity after preload")
local s_same_clear = stats()
assert(s_same_clear.entry_compiled == s_same_pre.entry_compiled and
       s_same_clear.entry_rejected == s_same_pre.entry_rejected and
       s_same_clear.entry_deopts == s_same_pre.entry_deopts,
       "same-blob preload must not recompile/reject/deopt M11")
local t_same2 = { 20, 0 }
local sc, sd = f_same(t_same2, 3)
assert(sc == 6 and sd == 26, "legacy semantics after same-blob preload")
local s_same_legacy = stats()
assert(s_same_legacy.entry_executed == s_same_clear.entry_executed and
       s_same_legacy.entry_deopts == s_same_clear.entry_deopts and
       s_same_legacy.entry_declined == s_same_clear.entry_declined and
       s_same_legacy.entry_replays == 0,
       "preload must clear marker/registry so calls use legacy bytecode")
local t_same3 = { 30, 0 }
local se, sf = f_same(t_same3, 4)
assert(se == 10 and sf == 40 and
       stats().entry_executed == s_same_legacy.entry_executed,
       "second post-preload call remains legacy original bytecode")

-- Fresh target with the same blob still preloads without activating M11 entry.
local f_samefresh = fresh(SRC_SAME_PRELOAD)
local ok_sfresh, res_sfresh, err_sfresh =
  pcall(xi.preload, f_samefresh, blob_same)
assert(ok_sfresh and res_sfresh == true,
       "same-blob fresh preload failed: " .. tostring(err_sfresh))
local s_fresh0 = stats()
local sfa, sfb = f_samefresh({ 10, 0 }, 2)
local sfc, sfd = f_samefresh({ 10, 0 }, 2)
assert(sfa == 3 and sfb == 13 and sfc == 3 and sfd == 13,
       "fresh preloaded semantics")
local s_fresh1 = stats()
assert(s_fresh1.entry_executed == s_fresh0.entry_executed and
       s_fresh1.entry_compiled == s_fresh0.entry_compiled and
       s_fresh1.entry_declined == s_fresh0.entry_declined and
       s_fresh1.entry_replays == 0,
       "fresh preload must not activate M11 entry")

-- A no-loop raw-table-parameter M11 sidecar has no legacy fresh-preload
-- shape, but same-blob preload on the already-opted target must still clear
-- entry/registry and preserve in-memory re-dump identity.
local SRC_RAW_NO_LOOP = [[
local function f(t, x)
  t[1] = t[1] + x
  return t[1], x + 1
end
return f
]]
local f_nl = fresh(SRC_RAW_NO_LOOP)
assert(xi.m11.optin(f_nl) == f_nl, "no-loop optin identity")
local blob_nl, berr_nl = xi.dump(f_nl)
assert(type(blob_nl) == "string" and #blob_nl > 48,
       "no-loop dump failed: " .. tostring(berr_nl))
local s_nl0 = stats()
assert(f_nl({ 10, 0 }, 2) == 12, "no-loop pre-optin semantics")
local s_nl1 = stats()
assert(s_nl1.entry_executed == s_nl0.entry_executed + 1,
       "no-loop pre-optin entry executes")
local ok_nl, res_nl, err_nl = pcall(xi.preload, f_nl, blob_nl)
assert(ok_nl and res_nl == true,
       "no-loop same-blob preload failed: " .. tostring(err_nl))
local s_nl2 = stats()
local na, nb = f_nl({ 5, 0 }, 3)
assert(na == 8 and nb == 4, "no-loop legacy semantics after preload")
local s_nl3 = stats()
assert(s_nl3.entry_executed == s_nl2.entry_executed and
       s_nl3.entry_declined == s_nl2.entry_declined and
       s_nl3.entry_replays == 0,
       "no-loop preload clears marker/registry")
local blob_nl2, berr_nl2 = xi.dump(f_nl)
assert(blob_nl2 == blob_nl and berr_nl2 == nil,
       "no-loop same-blob re-dump identity: " .. tostring(berr_nl2))

-- Re-opt-in after preload clear must attach/derive once, then be idempotent;
-- a second same-blob preload clears the marker/registry again cleanly.
local s_reopt0 = stats()
assert(xi.m11.optin(f_same) == f_same, "re-optin after clear identity")
local s_reopt1 = stats()
assert(s_reopt1.entry_compiled == s_reopt0.entry_compiled + 1 and
       s_reopt1.entry_rejected == s_reopt0.entry_rejected,
       "re-optin after clear compiles exactly once")
assert(xi.m11.optin(f_same) == f_same,
       "re-optin after clear idempotent identity")
assert(stats().entry_compiled == s_reopt1.entry_compiled,
       "idempotent re-optin must not recompile")
local s_rerun0 = stats()
local ta = { 1, 0 }
assert(f_same(ta, 1) == 1 and ta[1] == 2, "re-opted M11 semantics")
local s_rerun1 = stats()
assert(s_rerun1.entry_executed == s_rerun0.entry_executed + 1,
       "re-opted target executes M11 entry")
local ok_same2, res_same2, err_same2 = pcall(xi.preload, f_same, blob_same)
assert(ok_same2 and res_same2 == true,
       "second same-blob preload failed: " .. tostring(err_same2))
local s_clear2 = stats()
local sl1, sl2 = f_same({ 5, 0 }, 2)
assert(sl1 == 3 and sl2 == 8,
       "legacy semantics after second same-blob preload")
local s_legacy2 = stats()
assert(s_legacy2.entry_executed == s_clear2.entry_executed and
       xi.dump(f_same) == blob_same,
       "second same-blob preload clears marker and preserves blob identity")

-- Failed preload must leave an existing marker/registry unchanged and
-- idempotent; failed preload on a fresh target must not leave stale state.
local f_fail = fresh(SRC_SAME_PRELOAD)
assert(xi.m11.optin(f_fail) == f_fail, "failed-preload optin identity")
local fw1, fw2 = f_fail({ 10, 0 }, 2)
assert(fw1 == 3 and fw2 == 13, "failed-preload warm semantics")
local s_fail0 = stats()
local badblob = blob_same:sub(1, #blob_same - 1)
local ok_fail, res_fail, err_fail = pcall(xi.preload, f_fail, badblob)
assert(ok_fail and res_fail == nil and type(err_fail) == "string" and
       #err_fail > 0, "bad preload must return nil+error")
local s_fail1 = stats()
assert(s_fail1.entry_compiled == s_fail0.entry_compiled and
       s_fail1.entry_rejected == s_fail0.entry_rejected and
       s_fail1.entry_deopts == s_fail0.entry_deopts,
       "failed preload must not change marker counters")
assert(xi.m11.optin(f_fail) == f_fail,
       "failed preload preserves idempotent marker/registry")
assert(stats().entry_compiled == s_fail0.entry_compiled,
       "failed preload leaves marker/registry consistent")
local tf = { 5, 0 }
local ff1, ff2 = f_fail(tf, 3)
assert(ff1 == 6 and ff2 == 11 and tf[1] == 11,
       "failed-preload M11 semantics")
assert(stats().entry_executed == s_fail1.entry_executed + 1,
       "failed preload preserves M11 entry execution")
local f_badfresh = fresh(SRC_SAME_PRELOAD)
local ok_bf, res_bf, err_bf = pcall(xi.preload, f_badfresh, badblob)
assert(ok_bf and res_bf == nil and type(err_bf) == "string" and #err_bf > 0,
       "bad preload on fresh target must return nil+error")
local s_bf0 = stats()
assert(f_badfresh({ 1, 0 }, 2) == 3,
       "failed fresh preload leaves legacy semantics")
local s_bf1 = stats()
assert(s_bf1.entry_executed == s_bf0.entry_executed and
       s_bf1.entry_declined == s_bf0.entry_declined,
       "failed fresh preload leaves no stale M11 marker/registry")
assert(xi.m11.optin(f_badfresh) == f_badfresh,
       "optin after failed fresh preload succeeds")
local s_bf2 = stats()
assert(s_bf2.entry_compiled == s_bf1.entry_compiled + 1 and
       s_bf2.entry_rejected == s_bf1.entry_rejected,
       "optin after failed fresh preload compiles cleanly")
assert(f_badfresh({ 1, 0 }, 2) == 3,
       "optin after failed fresh preload executes M11 semantics")
assert(stats().entry_executed == s_bf2.entry_executed + 1,
       "optin after failed fresh preload executes entry once")

-- Rejected opt-in must not leave a stale M11 marker/registry.
local f_opt_rej = fresh([[
local function f(t, x)
  local a = { x }
  t[1] = a[1]
  return t[1]
end
return f
]])
local s_or0 = stats()
local ok_or, res_or, err_or = pcall(xi.m11.optin, f_opt_rej)
assert(ok_or and res_or == nil and type(err_or) == "string" and #err_or > 0,
       "unsupported allocation optin must reject")
local s_or1 = stats()
assert(s_or1.entry_rejected == s_or0.entry_rejected + 1 and
       s_or1.entry_compiled == s_or0.entry_compiled,
       "rejected optin not counted as compiled")
local tor = { 0 }
assert(f_opt_rej(tor, 5) == 5 and tor[1] == 5,
       "rejected optin semantics remain original bytecode")
local s_or2 = stats()
assert(s_or2.entry_executed == s_or1.entry_executed and
       s_or2.entry_declined == s_or1.entry_declined and
       s_or2.entry_replays == 0,
       "rejected optin leaves no stale M11 marker/registry")
local ok_or2, res_or2, err_or2 = pcall(xi.m11.optin, f_opt_rej)
assert(ok_or2 and res_or2 == nil and type(err_or2) == "string" and #err_or2 > 0,
       "repeated rejected optin must reject without state corruption")
xi.m11.statsreset()

local f_val = fresh([[
local function f(t, v)
  t[1] = v
  return t[1]
end
return f
]])
wrap = xi.m11.optin(f_val)
local tv = { 1 }
assert(f_val(tv, 5) == 5 and tv[1] == 5, "numeric value warm")
xi.m11.statsreset()
local tv2 = { 1 }
assert(f_val(tv2, "bad") == "bad" and tv2[1] == "bad",
       "nonnumeric store value resumes in original bytecode")
local s_val = stats()
assert(s_val.entry_deopts >= 1 and s_val.entry_replays == 0 and
       s_val.entry_guard_failures >= 1, "nonnumeric store value pre-effect guard")

-- P9/P10: negative constructs reject pre-effect with non-empty reasons.
local n0 = stats().entry_rejected
check_reject([[
local function helper(x) return x + 1 end
local function f(t, x) return helper(x), t[1] end
return f
]], "call")
check_reject([[
local function f(t, ...) return t, ... end
return f
]], "vararg")
check_reject([[
local function f(t, x) t.foo = x; return t.foo end
return f
]], "string-key")
check_reject([[
local function f(t, x) local a = { x }; t[1] = a[1]; return t[1] end
return f
]], "allocation")
check_reject([[
local up = 1
local function f(t, x) up = up + x; return up end
return f
]], "upvalue-write")
check_reject([[
local function f(t) return "str" end
return f
]], "string-const")
assert(stats().entry_rejected >= n0 + 6, "all rejects counted")
assert(stats().entry_replays == 0, "no replay after rejects")

-- P9/P10: runtime-only entry marker is never serialized; a legacy v4 blob
-- from an M11-opted function preloads onto a fresh prototype without
-- activating M11 entry, and serialized format 2/version 4 headers stay stable.
local blob, derr = xi.dump(f_branch)
assert(type(blob) == "string" and #blob > 48,
       "M11 function dump failed: " .. tostring(derr))
assert(blob:sub(1, 4) == "XIB1" and u32le(blob, 4) == 2 and
       u32le(blob, 8) == 4 and u32le(blob, 36) == 0,
       "serialized header must remain XIB1 format 2 version 4 flags 0")
local g = fresh([[
local function f(a, b)
  local x = a + b
  if x > 10 then return x - 1, x + 2 else return x, x * 2 end
end
return f
]])
local p_ok, p_res, p_err = pcall(xi.preload, g, blob)
assert(p_ok and p_res == true, "legacy v4 preload failed: " .. tostring(p_err))
local pb = stats()
local g1, g2 = g(7, 8)
assert(g1 == 14 and g2 == 17, "preloaded function semantics")
local pa = stats()
assert(pa.entry_executed == pb.entry_executed and
       pa.entry_compiled == pb.entry_compiled and pa.entry_deopts == pb.entry_deopts,
       "preloaded blob must not activate M11 entry")
local ga1, ga2 = g(2, 3)
assert(ga1 == 5 and ga2 == 10, "preloaded function second call")

-- Legacy v4/v5 APIs and -joff/default modes remain operational.
local lfun = fresh([[
local function helper(x) return (x * 7 + 3) % 97 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[1] = t[1] + 1
    acc = acc + helper(i)
    i = i + 1
  end
  return acc, t[1]
end
return f
]])
local w, werr = xi.compile(lfun)
assert(type(w) == "function", "legacy compile intact: " .. tostring(werr))
local lt = { 0 }
local wa, wb = w(lt, 5)
assert(type(wa) == "number" and wb == 5 and lt[1] == 5, "legacy wrapper semantics")
-- Final normal-return call guarantees entry execution is exercised in both
-- default and genuine -joff lanes.
local q1, q2 = f_branch(3, 4)
assert(q1 == 7 and q2 == 14, "final whole-function return")
assert(stats().entry_executed >= 1, "final entry execution counted")
print("M11_OK executed=" .. tostring(stats().entry_executed) ..
      " deopts=" .. tostring(stats().entry_deopts) ..
      " rejected=" .. tostring(stats().entry_rejected) ..
      " replays=" .. tostring(stats().entry_replays))
