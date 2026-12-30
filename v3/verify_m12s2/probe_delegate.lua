-- W3 independent M12-S2 delegation/decline/noncomposition probe.
local info = debug.getinfo(1, "S")
local dir = info.source:match("@(.*/)") or "./"
local L = dofile(dir .. "probe_lib.lua")
L.disable_harness_jit(debug.getinfo(1, "f").func)
local probe = "probe_delegate"
L.header(probe)

local SRC_CAT2 = [[
local function f(a, b) return a .. b end
return f
]]
local SRC_LEN = [[
local function f(x) return #x end
return f
]]
local SRC_GETUPVAL = [[
local u = 12
local function f(a) return a .. u end
return f
]]
local SRC_GLOBALREAD = [[
local function f(a) return a .. probe_global_m12s2 end
return f
]]

local function pair(label, src)
  local fo = L.fresh(label, src)[1]
  local fx = L.fresh(label, src)[1]
  if L.is_candidate then L.must_optin(fx, label) end
  return fo, fx
end

local function record_reject(f, label)
  if not L.is_candidate then return true, "" end
  local b = L.entry_stats()
  local okc, res, err = L.optin(f)
  local a = L.entry_stats()
  local d = L.stats_delta(a, b)
  local pass = (not okc) and type(err) == "string" and #err > 0 and
    d.complete and d.keys_exact and d.rejected == 1 and d.compiled == 0 and
    d.executed == 0 and d.deopts == 0 and d.declined == 0 and d.replays == 0
  return pass, tostring(err)
end

L.run(probe, function()
  local fo, fx = pair("m12s2_del_cat", SRC_CAT2)
  local lo, lx = pair("m12s2_del_len", SRC_LEN)

  -- 1) Table __concat metamethod: left/right/both lookup, side effects once,
  -- non-string results, errors, non-callable metamethod.
  local concat_calls = {}
  local function mk_mm(tag)
    return setmetatable({}, { __concat = function(a, b)
      concat_calls[#concat_calls + 1] = tag
      local sa = type(a) == "table" and "T" or tostring(a)
      local sb = type(b) == "table" and "T" or tostring(b)
      return tag .. ":" .. sa .. "+" .. sb
    end })
  end
  local tL = mk_mm("L")
  local tR = mk_mm("R")
  local cases = {
    { "a", tL, "left_table" },
    { tL, "b", "right_table" },
    { tL, tR, "both_tables" },
    { "a", tR, "right_only" },
  }
  local res_cat = {}
  for i = 1, #cases do
    local c = cases[i]
    concat_calls = {}
    local o = L.call(fo, c[1], c[2])
    local n_o = #concat_calls
    local oc = table.concat(concat_calls, ",")
    concat_calls = {}
    local x = L.call(fx, c[1], c[2])
    local n_x = #concat_calls
    local xc = table.concat(concat_calls, ",")
    if o ~= x or n_o ~= n_x or oc ~= xc then
      L.harness_error(probe, "concat_meta_" .. c[3], tostring(o) .. " / " .. tostring(x) .. " calls=" .. tostring(oc) .. "/" .. tostring(xc))
    end
    res_cat[#res_cat + 1] = c[3] .. "=" .. x .. "|n=" .. n_x .. "|c=" .. xc
  end
  local retnum = setmetatable({}, { __concat = function() return 12345 end })
  local retbool = setmetatable({}, { __concat = function() return false end })
  local errcat = setmetatable({}, { __concat = function() error("cat_boom") end })
  local nocall = setmetatable({}, { __concat = 42 })
  local mm_cases = {
    { "retnum", "a", retnum }, { "retbool", "a", retbool },
    { "errcat", "a", errcat }, { "nocall", "a", nocall },
    { "bad_nil", "a", nil }, { "bad_true", "a", true },
    { "bad_fn", "a", function() end },
  }
  for i = 1, #mm_cases do
    local c = mm_cases[i]
    local o = L.call(fo, c[2], c[3])
    local x = L.call(fx, c[2], c[3])
    if o ~= x then
      L.harness_error(probe, "concat_case_" .. c[1], tostring(o) .. " / " .. tostring(x))
    end
    res_cat[#res_cat + 1] = c[1] .. "=" .. x
  end
  L.sem(probe, "shared_concat_delegate", table.concat(res_cat, "|"))

  -- 2) Table __len metamethod and string metatable behavior.
  local len_calls = 0
  local len_cases = {
    { "fn", setmetatable({ 1, 2 }, { __len = function() len_calls = len_calls + 1; return 7, "extra" end }) },
    { "err", setmetatable({}, { __len = function() error("len_boom") end }) },
    { "num", setmetatable({ 1 }, { __len = 42 }) },
    { "none", setmetatable({ 1, 2, 3 }, {}) },
  }
  local res_len = {}
  for i = 1, #len_cases do
    local c = len_cases[i]
    local o = L.call(lo, c[2])
    local x = L.call(lx, c[2])
    if o ~= x then
      L.harness_error(probe, "len_meta_" .. c[1], tostring(o) .. " / " .. tostring(x))
    end
    res_len[#res_len + 1] = c[1] .. "=" .. x
  end
  local smeta = getmetatable("")
  if type(smeta) == "table" then
    local oldl = rawget(smeta, "__len")
    rawset(smeta, "__len", function() return 999 end)
    local o = L.call(lo, "abc")
    local x = L.call(lx, "abc")
    if oldl == nil then rawset(smeta, "__len", nil) else rawset(smeta, "__len", oldl) end
    if o ~= x or x ~= "OK:3" then
      L.harness_error(probe, "len_string_meta_delegate", tostring(o) .. " / " .. tostring(x))
    end
    res_len[#res_len + 1] = "smeta=" .. x
  end
  L.sem(probe, "shared_len_delegate", table.concat(res_len, "|") .. "|calls=" .. tostring(len_calls))

  -- 3) String.buffer operands: bytecode helper accepts, LXIR declines.
  local okbuf, bufmod = pcall(require, "string.buffer")
  local buf_ok = true
  if okbuf and type(bufmod) == "table" and type(bufmod.new) == "function" then
    local buf = bufmod.new():put("buf")
    local o = L.call(fo, "x", buf)
    local x = L.call(fx, "x", buf)
    local o2 = L.call(fo, buf, "y")
    local x2 = L.call(fx, buf, "y")
    buf_ok = (o == x) and (o2 == x2)
    L.sem(probe, "shared_buffer_delegate", buf_ok and "ok" or "bad")
    if L.is_candidate then
      collectgarbage("collect")
      L.statsreset()
      local b = L.entry_stats()
      local r1 = L.call(fx, "x", buf)
      local a = L.entry_stats()
      local d = L.stats_delta(a, b)
      L.crit(probe, "P08", "buffer_operand_declines_no_cat_commit",
        buf_ok and r1 == o and d.complete and d.keys_exact and
        d.cat_commits == 0 and d.executed == 0 and d.deopts == 1 and
        d.guard_failures == 1 and d.postcommit_deopts == 0 and d.replays == 0,
        "buf_ok=" .. tostring(buf_ok) .. " r1=" .. tostring(r1) ..
        " d=" .. L.fmt_entry(d))
    end
  else
    L.sem(probe, "shared_buffer_delegate", "absent")
  end

  -- 4) Candidate-only exact pre-effect counters for lazy/metamethod declines.
  if L.is_candidate then
    collectgarbage("collect")
    L.statsreset()
    local b0 = L.entry_stats()
    local r = L.call(fx, "a", tL)
    local b1 = L.entry_stats()
    local d = L.stats_delta(b1, b0)
    L.crit(probe, "P08", "concat_metamethod_predecline_no_commit",
      r:find("L:a+T", 1, true) ~= nil and d.complete and d.keys_exact and
      d.cat_commits == 0 and d.len_commits == 0 and d.executed == 0 and
      d.deopts == 1 and d.guard_failures == 1 and d.postcommit_deopts == 0 and
      d.replays == 0,
      "r=" .. tostring(r) .. " d=" .. L.fmt_entry(d))

    collectgarbage("collect")
    L.statsreset()
    local e0 = L.entry_stats()
    local er = L.call(fx, "a", errcat)
    local e1 = L.entry_stats()
    local de = L.stats_delta(e1, e0)
    L.crit(probe, "P08", "concat_metamethod_error_predecline",
      er:match("^ERR:") ~= nil and er:find("cat_boom", 1, true) ~= nil and
      de.complete and de.cat_commits == 0 and de.executed == 0 and
      de.deopts == 1 and de.guard_failures == 1 and de.postcommit_deopts == 0,
      "er=" .. tostring(er) .. " d=" .. L.fmt_entry(de))

    -- LEN metamethod declines pre-effect with no len commit.
    collectgarbage("collect")
    L.statsreset()
    local l0 = L.entry_stats()
    local lr = L.call(lx, len_cases[1][2])
    local l1 = L.entry_stats()
    local dl = L.stats_delta(l1, l0)
    L.crit(probe, "P08", "len_metamethod_predecline_no_commit",
      lr == L.call(lo, len_cases[1][2]) and dl.complete and dl.len_commits == 0 and
      dl.executed == 0 and dl.deopts == 1 and dl.guard_failures == 1 and
      dl.postcommit_deopts == 0 and dl.replays == 0,
      "lr=" .. tostring(lr) .. " d=" .. L.fmt_entry(dl))

    -- Unsupported bytecode / effect opcodes reject opt-in fail-closed.
    local bad = {
      { "tnew_empty", [[local function f(a, b) local t = {}; return a .. b end return f]], { "a", "b" } },
      { "tdup", [[local function f(a, b) local t = { 1 }; return a .. b end return f]], { "a", "b" } },
      { "tsetv", [[local function f(a, b, t) t.x = 1; return a .. b end return f]], { "a", "b", {} } },
      { "tsetb", [[local function f(a, b, t) t[1] = 1; return a .. b end return f]], { "a", "b", {} } },
      { "tsets", [[local function f(a, b, t) t["k"] = 1; return a .. b end return f]], { "a", "b", {} } },
      { "child_proto", [[local function f(a, b) local function g() return 1 end; return a .. b end return f]], { "a", "b" } },
      { "upval_write", [[local n = 1; local function f(a, b) n = 2; return #a .. b end return f]], { "aa", "b" } },
      { "global_write", [[local function f(a, b) probe_m12s2_glob = 1; return a .. b end return f]], { "a", "b" } },
      { "arith_on_cat", [[local function f(a, b) return (a .. b) + #a end return f]], { "1", "2" } },
      { "vararg", [[local function f(...) return #... end return f]], { "abc" } },
      { "call", [[local function g(x) return x end; local function f(a, b) return g(a) .. b end return f]], { "a", "b" } },
      { "global_read", SRC_GLOBALREAD, { "a" } },
      { "unreachable_tnew", [[local function f(a, b, x) if x then return a .. b end local t = {}; return t end return f]], { "a", "b", true } },
    }
    local rej_all = true
    local rej_details = {}
    for i = 1, #bad do
      local ent = bad[i]
      local foc = L.fresh("m12s2_del_bad_" .. ent[1], ent[2])[1]
      local fxc = L.fresh("m12s2_del_bad_" .. ent[1], ent[2])[1]
      if ent[1] == "global_read" then
        probe_global_m12s2 = "GLOB"
      end
      local pass, err = record_reject(fxc, ent[1])
      local o = L.call(foc, L.unpackn({ n = #ent[3], unpack(ent[3]) }))
      local x = L.call(fxc, L.unpackn({ n = #ent[3], unpack(ent[3]) }))
      if not pass or o ~= x then rej_all = false end
      rej_details[#rej_details + 1] = ent[1] .. "=" .. tostring(pass) ..
        "/" .. tostring(o == x) .. "/" .. tostring(err)
    end
    probe_global_m12s2 = nil
    L.crit(probe, "P08", "unsupported_effect_shapes_reject_fail_closed",
      rej_all, table.concat(rej_details, "|"))

    -- NOJIT prototype rejection with exact unsupported flags diagnostic.
    local okj, jitmod = pcall(require, "jit")
    if okj and type(jitmod) == "table" and type(jitmod.off) == "function" then
      local f_nj_o = L.fresh("m12s2_del_nojit", SRC_CAT2)[1]
      local f_nj = L.fresh("m12s2_del_nojit", SRC_CAT2)[1]
      pcall(jitmod.off, f_nj)
      local bnj = L.entry_stats()
      local rnj, rnjres, enj = L.optin(f_nj)
      local anj = L.entry_stats()
      local dnj = L.stats_delta(anj, bnj)
      local o = L.call(f_nj_o, "n", "j")
      local x = L.call(f_nj, "n", "j")
      L.crit(probe, "P08", "nojit_proto_rejected_preserves_code",
        rnj == false and rnjres == nil and type(enj) == "string" and
        enj:find("unsupported flags", 1, true) ~= nil and o == x and
        dnj.rejected == 1 and dnj.compiled == 0 and x == "OK:nj",
        "rnj=" .. tostring(rnj) .. " rnjres=" .. tostring(rnjres) ..
        " enj=" .. tostring(enj) ..
        " o/x=" .. tostring(o) .. "/" .. tostring(x) ..
        " d=" .. L.fmt_entry(dnj))
    end

    -- Upvalue READ is admitted and executes CAT normally.  Settle GC before
    -- each call; if a legitimate guard refusal occurs after allocations,
    -- retry after a full collection to prove the active marker is retained.
    local uo, ux = pair("m12s2_del_uvread", SRC_GETUPVAL)
    local expect_ur = L.call(uo, "v=")
    local uv_ok, uv_last, uv_refused = false, nil, false
    for attempt = 1, 3 do
      collectgarbage("collect")
      L.statsreset()
      local ub = L.entry_stats()
      local ur = L.call(ux, "v=")
      local ua = L.entry_stats()
      local du = L.stats_delta(ua, ub)
      uv_last = du
      local exact = ur == expect_ur and ur == "OK:v=12"
      local accepted = du.complete and du.keys_exact and du.executed == 1 and
        du.cat_commits == 1 and du.len_commits == 0 and du.deopts == 0 and
        du.declined == 0 and du.replays == 0
      local refused_ok = du.complete and du.keys_exact and du.executed == 0 and
        du.cat_commits == 0 and du.len_commits == 0 and du.replays == 0 and
        (du.declined >= 1 or (du.deopts >= 1 and du.guard_failures >= 1))
      if exact and accepted then
        uv_ok = true
        break
      elseif exact and refused_ok then
        uv_refused = true
      else
        break
      end
    end
    L.crit(probe, "P08", "upvalue_read_admitted_and_executes",
      uv_ok, "expect=" .. tostring(expect_ur) ..
      " refused_then_retried=" .. tostring(uv_refused) ..
      " d=" .. L.fmt_entry(uv_last))

    -- Active hook and coroutine non-main thread decline with no effects.
    local hx = L.fresh("m12s2_del_hook", SRC_CAT2)[1]
    L.must_optin(hx, "del_hook")
    collectgarbage("collect")
    local hookn = 0
    local function hook() hookn = hookn + 1 end
    debug.sethook(hook, "l")
    L.statsreset()
    local hb = L.entry_stats()
    local hok, hres = pcall(hx, "h", "k")
    debug.sethook()
    local ha = L.entry_stats()
    local dh = L.stats_delta(ha, hb)
    L.crit(probe, "P08", "active_hook_declines_no_effects",
      hok and hres == "hk" and hookn > 0 and dh.complete and
      dh.declined >= 1 and dh.executed == 0 and dh.cat_commits == 0 and
      dh.deopts == 0 and dh.replays == 0,
      "hok=" .. tostring(hok) .. " hres=" .. tostring(hres) ..
      " hookn=" .. tostring(hookn) .. " d=" .. L.fmt_entry(dh))

    collectgarbage("collect")
    L.statsreset()
    local cb = L.entry_stats()
    local co = coroutine.create(function() return hx("co", "routine") end)
    local cok, cres = coroutine.resume(co)
    local ca = L.entry_stats()
    local dc = L.stats_delta(ca, cb)
    L.crit(probe, "P08", "coroutine_nonmain_declines_no_effects",
      cok and cres == "coroutine" and dc.complete and dc.declined >= 1 and
      dc.executed == 0 and dc.cat_commits == 0 and dc.deopts == 0 and
      dc.replays == 0,
      "cok=" .. tostring(cok) .. " cres=" .. tostring(cres) ..
      " d=" .. L.fmt_entry(dc))
  end

  if L.is_candidate then
    local s = L.entry_stats()
    L.crit(probe, "P08", "delegate_probe_replays_zero",
      s.complete and s.keys_exact and s.raw.entry_replays == 0,
      L.fmt_entry(s))
  end
  L.crit(probe, "P08", "delegate_probe_completed",
    L.is_oracle or (L.entry_stats().complete and L.entry_stats().keys_exact),
    "completed")
end)
