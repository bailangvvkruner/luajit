-- W3 independent deterministic M12-S2 differential/stability test.
-- Self-contained verifier-owned test; run under default, -joff, checkhook and
-- ASan-only isolated builds. Stdout must be identical across those lanes.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "../../v3/verify_m12s2/probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)

local fails = 0
local function check(name, ok, detail)
  if ok then
    io.write("PASS m12s2_diff ", name, "\n")
  else
    fails = fails + 1
    io.write("FAIL m12s2_diff ", name, " ", tostring(detail or ""), "\n")
  end
end

local function u32le(s, o)
  local a, b, c, d = s:byte(o + 1, o + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end

local function dump_f(f)
  local ok, res, err = pcall(L.xi.dump, f)
  if ok and type(res) == "string" then return true, res end
  return false, tostring(ok and err or res)
end

local function preload_f(f, blob)
  local ok, res, err = pcall(L.xi.preload, f, blob)
  return ok, res, err
end

local function find_op(blob, op)
  local nblocks = u32le(blob, 52)
  local ninsns = u32le(blob, 56)
  local base = 48 + 44 + nblocks * 44
  for i = 0, ninsns - 1 do
    local off = base + i * 28
    if off + 4 <= #blob and u32le(blob, off) == op then return i end
  end
  return nil
end

local SRC_ADD = [[
local function f(x) return x + 1 end
return f
]]
local SRC_LC = [[
local function f(a, b) return a .. b, #a end
return f
]]
local SRC_LEN = [[
local function f(x) return #x end
return f
]]
local SRC_CAT = [[
local function f(a, b) return a .. b end
return f
]]
local SRC_LOOP = [[
local function f(n)
  local s = "s"
  for i = 1, n do s = s .. "x" end
  return s
end
return f
]]

local function body()
  if type(L.xi) ~= "table" or type(L.m12s2) ~= "table" then
    check("api_present", false, "jit.xi/m12s2 missing")
    return
  end
  local names = {}
  for k in pairs(L.m12s2) do names[#names + 1] = tostring(k) end
  table.sort(names)
  check("api_namespace", table.concat(names, ",") == "optin,stats,statsreset" and
    type(L.entry_api) == "function" and type(L.stats_fn) == "function" and
    type(L.statsreset_fn) == "function", table.concat(names, ","))

  L.statsreset()
  collectgarbage("collect")
  local z = L.entry_stats()
  local zok = z.available and z.complete and z.keys_exact
  for i = 1, #L.ENTRY_STAT_KEYS do
    if (z.raw[L.ENTRY_STAT_KEYS[i]] or -1) ~= 0 then zok = false end
  end
  check("stats_keys_zero", zok and
    L.raw_keys_string(z.raw) ==
    "entry_cat_commits,entry_compiled,entry_declined,entry_deopts,entry_executed,entry_guard_failures,entry_len_commits,entry_postcommit_deopts,entry_rejected,entry_replays",
    L.fmt_entry(z))

  -- Rejection and identity/idempotence.
  local rb = L.entry_stats()
  local okn, rn, en = pcall(L.entry_api, 42)
  local ra = L.entry_stats()
  local dr = L.stats_delta(ra, rb)
  check("optin_reject_invalid", okn and rn == nil and
    type(en) == "string" and en == "expected a Lua function" and
    dr.complete and dr.rejected == 1 and dr.compiled == 0 and dr.executed == 0,
    "en=" .. tostring(en) .. " d=" .. L.fmt_entry(dr))

  local f = L.fresh("m12s2_diff_lc", SRC_LC)[1]
  local fo = L.fresh("m12s2_diff_lc_o", SRC_LC)[1]
  local b0 = L.entry_stats()
  local ok1, r1, e1 = L.optin(f)
  local ok2, r2, e2 = pcall(L.entry_api, f)
  local b1 = L.entry_stats()
  local d1 = L.stats_delta(b1, b0)
  check("optin_identity_idempotent", ok1 and r1 == f and ok2 and r2 == f and
    d1.complete and d1.compiled == 1 and d1.rejected == 0 and d1.replays == 0,
    tostring(e1) .. "/" .. tostring(e2) .. " " .. L.fmt_entry(d1))

  -- Accepted LEN+CAT call, exact counters, bytecode-oracle equality.
  collectgarbage("collect")
  L.statsreset()
  local c0 = L.entry_stats()
  local cr = L.call(f, "ab", "c")
  local c1 = L.entry_stats()
  local dc = L.stats_delta(c1, c0)
  local cor = L.call(fo, "ab", "c")
  check("accepted_len_cat", cr == cor and dc.complete and dc.keys_exact and
    dc.executed == 1 and dc.len_commits == 1 and dc.cat_commits == 1 and
    dc.deopts == 0 and dc.declined == 0 and dc.replays == 0 and
    dc.guard_failures == 0, "call=" .. cr .. " oracle=" .. cor .. " " ..
    L.fmt_entry(dc))

  -- LEN semantics: string, raw table, metatable delegation.
  local fl = L.fresh("m12s2_diff_len", SRC_LEN)[1]
  local flo = L.fresh("m12s2_diff_len_o", SRC_LEN)[1]
  L.optin(fl)
  collectgarbage("collect")
  local ls = L.call(fl, "abcdef")
  local lso = L.call(flo, "abcdef")
  local lt = L.call(fl, { 1, 2, 3, 4 })
  local lto = L.call(flo, { 1, 2, 3, 4 })
  local seen = 0
  local mt = setmetatable({}, { __len = function() seen = seen + 1 return 42 end })
  local lm = L.call(fl, mt)
  local lmo = L.call(flo, setmetatable({}, { __len = function() return 42 end }))
  -- Official LEN of a raw table ignores __len when LJ_52=0 (default x64);
  -- with LUA52COMPAT the __len metamethod runs exactly once. Both are strict
  -- canonical results and must match the independent oracle call.
  local meta_ok = ((lm == "OK:42" and seen == 1) or
                   (lm == "OK:0" and seen == 0))
  check("len_string_table_meta", ls == lso and lt == lto and lm == lmo and
    meta_ok, "s=" .. ls .. " t=" .. lt .. " m=" .. lm ..
    " o=" .. lmo .. " seen=" .. tostring(seen))

  -- CAT semantics: numbers, overlap, metamethod delegation exact once.
  local fc = L.fresh("m12s2_diff_cat", SRC_CAT)[1]
  local fco = L.fresh("m12s2_diff_cat_o", SRC_CAT)[1]
  L.optin(fc)
  collectgarbage("collect")
  local n1, n2 = L.call(fc, 12, -3.5), L.call(fco, 12, -3.5)
  local cseen = 0
  local cmt = setmetatable({}, { __concat = function() cseen = cseen + 1 return "M" end })
  local cmt2 = setmetatable({}, { __concat = function() return "M" end })
  local m1, m2 = L.call(fc, "a", cmt), L.call(fco, "a", cmt2)
  local cclose = L.call(fc, "b", "c")
  check("cat_numbers_delegate", n1 == n2 and m1 == m2 and m1 == "OK:M" and
    cseen == 1, "n=" .. n1 .. "/" .. n2 .. " m=" .. m1 .. "/" .. m2 ..
    " seen=" .. tostring(cseen))

  local SRC_OVER = [[
local function f(a, b, c)
  local x = a .. b
  local y = c .. x
  return x, y, a .. b .. c
end
return f
]]
  local fod = L.fresh("m12s2_diff_over", SRC_OVER)[1]
  local fxd = L.fresh("m12s2_diff_over_o", SRC_OVER)[1]
  L.optin(fod)
  collectgarbage("collect")
  check("cat_overlap_multi", L.call(fod, "a", "b", "c") ==
    L.call(fxd, "a", "b", "c"), "mismatch")

  -- Loop PHI / post-commit deopt must not replay whole call.
  local flp = L.fresh("m12s2_diff_loop", SRC_LOOP)[1]
  local flpo = L.fresh("m12s2_diff_loop_o", SRC_LOOP)[1]
  L.optin(flp)
  collectgarbage("collect")
  L.statsreset()
  local l0 = L.entry_stats()
  local lres = L.call(flp, 5)
  local l1 = L.entry_stats()
  local dl = L.stats_delta(l1, l0)
  local lores = L.call(flpo, 5)
  check("loop_phi_no_replay", lres == lores and lres == "OK:sxxxxx" and
    dl.complete and dl.replays == 0, "res=" .. lres .. " o=" .. lores ..
    " " .. L.fmt_entry(dl))

  -- GC stopped/restarted around accepted CAT: no replay and correct result.
  collectgarbage("stop")
  local g0 = L.entry_stats()
  local gres = L.call(fc, "g", "h")
  local g1 = L.entry_stats()
  collectgarbage("restart")
  local dg = L.stats_delta(g1, g0)
  check("gc_stop_restart_safe", gres == "OK:gh" and dg.complete and
    dg.replays == 0, gres .. " " .. L.fmt_entry(dg))

  -- Format 4 / version 6 serialization roundtrip and legacy V4 unchanged.
  collectgarbage("collect")
  L.statsreset()
  local f6 = L.fresh("m12s2_diff_ser", SRC_LC)[1]
  local o6ok, o6 = L.optin(f6)
  local dok, blob = dump_f(f6)
  local hdr_ok = dok and type(blob) == "string" and #blob >= 48 and
    blob:sub(1, 4) == "XIB1" and u32le(blob, 4) == 4 and
    u32le(blob, 8) == 6 and u32le(blob, 12) == #blob - 48 and
    u32le(blob, 36) == 0 and find_op(blob, 33) ~= nil and
    find_op(blob, 34) ~= nil
  local d2ok, blob2 = dump_f(f6)
  check("serial_v6_format4", o6ok and o6 == f6 and hdr_ok and d2ok and
    blob2 == blob, (dok and #blob or 0) .. "/" .. tostring(o6) .. "/" ..
    tostring(blob and blob:sub(1, 4)))

  -- Same-blob preload clears active marker inertly; re-opt-in attaches once.
  local fcl = L.fresh("m12s2_diff_clear", SRC_LC)[1]
  local fclo = L.fresh("m12s2_diff_clear_o", SRC_LC)[1]
  local oc1, rc1 = L.optin(fcl)
  local clok = oc1 and rc1 == fcl
  if clok then
    local pk, pr = preload_f(fcl, blob)
    collectgarbage("collect")
    L.statsreset()
    local s0 = L.entry_stats()
    local rcall = L.call(fcl, "xy", "z")
    local rcall_o = L.call(fclo, "xy", "z")
    local s1 = L.entry_stats()
    local dd = L.stats_delta(s1, s0)
    local d3ok, b3 = dump_f(fcl)
    local oc2, rc2 = L.optin(fcl)
    collectgarbage("collect")
    L.statsreset()
    local s2 = L.entry_stats()
    local rcall2 = L.call(fcl, "ab", "c")
    local rcall2_o = L.call(fclo, "ab", "c")
    local s3 = L.entry_stats()
    local dd2 = L.stats_delta(s3, s2)
    clok = pk and pr == true and
      rcall == rcall_o and rcall == "OK:{1=xyz;2=2;n=2}" and
      dd.complete and dd.executed == 0 and dd.cat_commits == 0 and
      dd.len_commits == 0 and
      d3ok and b3 == blob and oc2 and rc2 == fcl and
      rcall2 == rcall2_o and rcall2 == "OK:{1=abc;2=2;n=2}" and
      dd2.complete and dd2.executed == 1 and dd2.cat_commits == 1 and
      dd2.len_commits == 1 and dd2.replays == 0
  end
  check("preload_clear_reoptin", clok, "clear/reoptin failed")

  -- Mutated blob rejects atomically and leaves target on bytecode.
  local fm = L.fresh("m12s2_diff_mut", SRC_CAT)[1]
  local bad = blob:sub(1, 5) .. string.char((blob:byte(6) + 1) % 256) ..
    blob:sub(7)
  local pk2, pr2, pe2 = preload_f(fm, bad)
  check("preload_bad_format_reject", pk2 and pr2 == nil and
    type(pe2) == "string" and #pe2 > 0 and L.call(fm, "a", "b") == "OK:ab",
    tostring(pr2) .. ":" .. tostring(pe2))

  -- Legacy xi.compile remains V4-oriented and rejects CAT/LEN source.
  local fcat = L.fresh("m12s2_diff_lcat", SRC_CAT)[1]
  local fllen = L.fresh("m12s2_diff_llen", SRC_LEN)[1]
  local lc1ok, lc1res, lc1err = pcall(L.xi.compile, fcat)
  local lc2ok, lc2res, lc2err = pcall(L.xi.compile, fllen)
  local ldok, lderr = dump_f(fcat)
  check("legacy_compile_rejects_len_cat", lc1ok and lc1res == nil and
    type(lc1err) == "string" and not ldok and type(lderr) == "string" and
    lc2ok and lc2res == nil and type(lc2err) == "string" and
    L.call(fcat, "a", "b") == "OK:ab" and L.call(fllen, "abc") == "OK:3",
    tostring(lc1err) .. "/" .. tostring(lc2err))
end

local ok, err = xpcall(body, function(e)
  return tostring(e) .. "\n" .. debug.traceback("", 1)
end)
if not ok then
  fails = fails + 1
  io.write("FAIL m12s2_diff runtime ", tostring(err):gsub("\n", "\\n"), "\n")
end
io.write("M12S2_DIFF_SUMMARY failures=", tostring(fails), "\n")
if fails == 0 then io.write("M12S2_DIFF_PASS\n") end
os.exit(fails == 0 and 0 or 1)
