-- W3 independent scoped configuration smoke test (Lua52-compat / non-DUALNUM).
-- Compares opt-in M12-S2 results against same-build bytecode oracle only.
-- Does not claim default/full legacy parity; reports exact build mode.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local mode = os.getenv("M12S2_CFG_MODE") or "unknown"
local fails = 0
local function check(name, ok, detail)
  if ok then
    io.write("CFG_PASS ", mode, " ", name, "\n")
  else
    fails = fails + 1
    io.write("CFG_FAIL ", mode, " ", name, " ", tostring(detail or ""), "\n")
  end
end

local SRC_LEN = [[local function f(x) return #x end; return f]]
local SRC_CAT = [[local function f(a, b) return a .. b end; return f]]
local SRC_BOTH = [[local function f(a, b) return #a .. b end; return f]]
local SRC_LOOP = [[
local function f(n) local s = "c" for i = 1, n do s = s .. "y" end return s end
return f
]]

local function body()
  if type(L.xi) ~= "table" or type(L.m12s2) ~= "table" or
     type(L.m12s2.optin) ~= "function" then
    check("api_present", false, "xi.m12s2.optin unavailable")
    return
  end
  if L.is_joff then
    if L.jit_initial_on then
      check("jit_status", false, "joff config lane expected jit disabled")
      return
    end
  elseif not L.jit_initial_on then
    check("jit_status", false, "default config lane expected jit enabled")
    return
  end
  L.statsreset()
  local z = L.entry_stats()
  check("stats_zero", z.complete and z.keys_exact, L.fmt_entry(z))

  local fl = L.fresh("cfg_len", SRC_LEN)[1]
  local flo = L.fresh("cfg_len_o", SRC_LEN)[1]
  local ol, rl = L.optin(fl)
  check("len_optin", ol and rl == fl)
  collectgarbage("collect")
  local s1, s1o = L.call(fl, "string-len"), L.call(flo, "string-len")
  local t1, t1o = L.call(fl, { 1, 2, 3, 4, 5 }), L.call(flo, { 1, 2, 3, 4, 5 })
  check("len_string_table", s1 == s1o and t1 == t1o and s1 == "OK:10" and
    t1 == "OK:5", s1 .. "/" .. s1o .. " " .. t1 .. "/" .. t1o)

  -- Table with metatable/__len must match bytecode oracle and its exact
  -- __len call count on this build (LUA52COMPAT honors __len; default build
  -- LJ_52=0 ignores it), and must deopt pre-effect without LEN/CAT commits.
  local calls, calls_o = 0, 0
  local mt = setmetatable({ 1, 2 }, { __len = function()
    calls = calls + 1
    return 77
  end })
  local sb = L.entry_stats()
  local lm = L.call(fl, mt)
  local sa = L.entry_stats()
  local d = L.stats_delta(sa, sb)
  local lmo = L.call(flo, setmetatable({ 1, 2 }, {
    __len = function() calls_o = calls_o + 1 return 77 end }))
  check("len_meta_matches_oracle_declined", lm == lmo and d.complete and
    d.keys_exact and d.executed == 0 and d.deopts == 1 and
    d.guard_failures == 1 and d.len_commits == 0 and
    d.cat_commits == 0 and d.postcommit_deopts == 0 and d.replays == 0 and
    calls == calls_o,
    "m=" .. lm .. " o=" .. lmo .. " d=" .. L.fmt_entry(d) ..
    " calls=" .. tostring(calls) .. "/" .. tostring(calls_o))

  local fc = L.fresh("cfg_cat", SRC_CAT)[1]
  local fco = L.fresh("cfg_cat_o", SRC_CAT)[1]
  local oc, rc = L.optin(fc)
  check("cat_optin", oc and rc == fc)
  collectgarbage("collect")
  L.statsreset()
  local c0 = L.entry_stats()
  local rr = L.call(fc, "ab", 12)
  local c1 = L.entry_stats()
  local dd = L.stats_delta(c1, c0)
  local rro = L.call(fco, "ab", 12)
  check("cat_string_number", rr == rro and rr == "OK:ab12" and dd.complete and
    dd.executed == 1 and dd.cat_commits == 1 and dd.replays == 0,
    rr .. "/" .. rro .. " " .. L.fmt_entry(dd))

  local cseen = 0
  local cmt = setmetatable({}, { __concat = function() cseen = cseen + 1 return "Z" end })
  local cr, cro = L.call(fc, "a", cmt),
    L.call(fco, "a", setmetatable({}, { __concat = function() return "Z" end }))
  check("cat_meta_delegates", cr == cro and cr == "OK:Z" and cseen == 1,
    cr .. "/" .. cro .. " cseen=" .. tostring(cseen))

  local f6 = L.fresh("cfg_ser", SRC_BOTH)[1]
  local o6, r6 = L.optin(f6)
  local okd, blob = pcall(L.xi.dump, f6)
  local hdr = okd and type(blob) == "string" and #blob >= 48 and
    blob:sub(1, 4) == "XIB1" and
    (blob:byte(5) + blob:byte(6) * 256) == 4 and
    (blob:byte(9) + blob:byte(10) * 256) == 6
  check("serial_format4", o6 and r6 == f6 and hdr, tostring(blob and #blob))

  local flp = L.fresh("cfg_loop", SRC_LOOP)[1]
  local flpo = L.fresh("cfg_loop_o", SRC_LOOP)[1]
  L.optin(flp)
  collectgarbage("collect")
  L.statsreset()
  local l0 = L.entry_stats()
  local lr = L.call(flp, 4)
  local l1 = L.entry_stats()
  local dl = L.stats_delta(l1, l0)
  local lro = L.call(flpo, 4)
  check("loop_phi", lr == lro and lr == "OK:cyyyy" and dl.complete and
    dl.replays == 0, lr .. "/" .. lro .. " " .. L.fmt_entry(dl))
end

local ok, err = xpcall(body, function(e)
  return tostring(e) .. "\n" .. debug.traceback("", 1)
end)
if not ok then
  fails = fails + 1
  io.write("CFG_FAIL ", mode, " runtime ", tostring(err):gsub("\n", "\\n"), "\n")
end
io.write("CFG_SMOKE_SUMMARY mode=", mode, " failures=", tostring(fails), "\n")
if fails == 0 then io.write("CFG_SMOKE_PASS mode=", mode, "\n") end
os.exit(fails == 0 and 0 or 1)
