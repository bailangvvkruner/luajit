-- W3 independent concise M13-S1 differential/contract test.
-- Self-contained (no candidate test/probe code reused); deterministic stdout
-- across default, -joff, checkhook and ASan-only lanes.
local xi = require("jit.xi")
local ju = require("jit.util")
local jitmod = require("jit")
local bit = require("bit")

local jit_on0 = jitmod and type(jitmod.status) == "function" and
                jitmod.status() and true or false
if jitmod and type(jitmod.off) == "function" then
  local self = debug.getinfo(1, "f")
  if self and self.func then pcall(jitmod.off, self.func, true) end
  pcall(jitmod.off)
end

local checks, fails = 0, 0
local function check(name, ok, detail)
  checks = checks + 1
  if ok then
    io.write("PASS m13s1_diff ", name, "\n")
  else
    fails = fails + 1
    io.write("FAIL m13s1_diff ", name, " ",
             tostring(detail or ""):gsub("\n", "\\n"), "\n")
  end
end

local STAT_KEYS = {
  "entry_call_boundaries", "entry_compiled", "entry_declined",
  "entry_deopts", "entry_executed", "entry_guard_failures",
  "entry_other_boundaries", "entry_rejected", "entry_replays",
  "entry_return_boundaries", "entry_tailcall_boundaries",
  "entry_upvalue_write_boundaries", "entry_vararg_boundaries",
}
local BKEYS = {
  call = "entry_call_boundaries",
  tailcall = "entry_tailcall_boundaries",
  vararg = "entry_vararg_boundaries",
  upvalue = "entry_upvalue_write_boundaries",
  ["return"] = "entry_return_boundaries",
  other = "entry_other_boundaries",
}
local EXPECT_KEYS = table.concat(STAT_KEYS, ",")

local function pack(...)
  return { n = select("#", ...), ... }
end
local function callp(fn, args)
  args = args or { n = 0 }
  local p = pack(pcall(fn, unpack(args, 1, args.n)))
  if p[1] then
    local r = { n = p.n - 1 }
    for i = 2, p.n do r[i - 1] = p[i] end
    return { ok = true, res = r }
  end
  return { ok = false, err = p[2] }
end
local function same_res(a, b)
  if a.ok ~= b.ok then return false end
  if not a.ok then return a.err == b.err end
  if a.res.n ~= b.res.n then return false end
  for i = 1, a.res.n do
    local x, y = a.res[i], b.res[i]
    if type(x) ~= type(y) then return false end
    if type(x) == "table" then
      if not rawequal(x, y) then return false end
    elseif x ~= y then
      return false
    end
  end
  return true
end
local function snap()
  local s = xi.m13s1.stats()
  local out = {}
  for k, v in pairs(s) do out[k] = v end
  return out
end
local function stat_names(t)
  local a = {}
  for k in pairs(t) do a[#a + 1] = tostring(k) end
  table.sort(a)
  return table.concat(a, ",")
end
local function delta(a, b)
  local d = {}
  for _, k in ipairs(STAT_KEYS) do
    d[k] = (b[k] or 0) - (a[k] or 0)
  end
  return d
end
local function all_zero(d)
  for _, k in ipairs(STAT_KEYS) do
    if d[k] ~= 0 then return false end
  end
  return true
end
local function fmt_delta(d)
  local p = {}
  for _, k in ipairs(STAT_KEYS) do
    if d[k] ~= 0 then p[#p + 1] = k .. "=" .. tostring(d[k]) end
  end
  return table.concat(p, " ")
end
local function expect_single(name, d, kind)
  local ok = true
  if d.entry_compiled ~= 0 or d.entry_rejected ~= 0 or
     d.entry_deopts ~= 0 or d.entry_guard_failures ~= 0 or
     d.entry_declined ~= 0 or d.entry_replays ~= 0 or
     d.entry_executed ~= 1 then ok = false end
  local total = 0
  for k, key in pairs(BKEYS) do
    local v = d[key]
    if v < 0 then ok = false end
    total = total + v
    if kind ~= nil then
      if key == BKEYS[kind] then
        if v ~= 1 then ok = false end
      elseif v ~= 0 then
        ok = false
      end
    end
  end
  if total ~= 1 then ok = false end
  check(name, ok, fmt_delta(d))
end
local function expect_deopt(name, d)
  local ok = d.entry_compiled == 0 and d.entry_rejected == 0 and
             d.entry_executed == 0 and d.entry_deopts == 1 and
             d.entry_guard_failures == 1 and d.entry_replays == 0
  local total_b = 0
  for _, key in pairs(BKEYS) do
    if d[key] ~= 0 then ok = false end
    total_b = total_b + d[key]
  end
  if total_b ~= 0 then ok = false end
  check(name, ok, fmt_delta(d))
end
local function fresh(src, name)
  local chunk, err = loadstring(src, "=" .. (name or "m13s1_diff"))
  assert(chunk, "loadstring failed: " .. tostring(err))
  local f = chunk()
  assert(type(f) == "function", "chunk did not return function")
  return f
end
local function pair(src, name)
  return fresh(src, name), fresh(src, name)
end
local function optin(f, label)
  local b = snap()
  local r, err = xi.m13s1.optin(f)
  local d = delta(b, snap())
  check(label, r == f and d.entry_compiled == 1 and
             d.entry_rejected == 0 and d.entry_replays == 0,
        tostring(r) .. "/" .. tostring(err) .. " " .. fmt_delta(d))
  return f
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
local function v7_header_ok(blob)
  if type(blob) ~= "string" or #blob < 48 then return false end
  if blob:sub(1, 4) ~= "XIB1" then return false end
  if u32le(blob, 4) ~= 5 or u32le(blob, 8) ~= 7 then return false end
  if u32le(blob, 12) ~= #blob - 48 then return false end
  if u32le(blob, 36) ~= 0 then return false end
  local c = crc32(blob:sub(49))
  if c < 0 then c = c + 4294967296 end
  return u32le(blob, 16) == c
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
local function legacy_snap()
  local out = {}
  for _, fn in ipairs({ xi.stats, xi.m11.stats, xi.m11s2.stats,
                        xi.m12s1.stats, xi.m12s2.stats }) do
    local t = fn()
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    out[#out + 1] = c
  end
  return out
end
local function same_legacy(a, b)
  for i = 1, #a do
    for k, v in pairs(a[i]) do if b[i][k] ~= v then return false end end
    for k, v in pairs(b[i]) do if a[i][k] ~= v then return false end end
  end
  return true
end

local SRC_ADD = [[
local function f(x) return x + 1 end
return f
]]
local SRC_CALL = [[
local function f(g, x) local y = x + 1; local r = g(y); return r + 1 end
return f
]]

local function body()
  collectgarbage("collect")
  collectgarbage("stop")

  check("selftest", xi._verify_selftest() == true, "verify selftest")
  check("api_surface", type(xi.m13s1) == "table" and
    type(xi.m13s1.optin) == "function" and
    type(xi.m13s1.stats) == "function" and
    type(xi.m13s1.statsreset) == "function" and
    type(xi.m11) == "table" and type(xi.m11s2) == "table" and
    type(xi.m12s1) == "table" and type(xi.m12s2) == "table",
    "jit.xi M13-S1/legacy API missing")

  xi.m13s1.statsreset()
  local z = snap()
  local zok = all_zero(delta({}, z)) and stat_names(z) == EXPECT_KEYS
  check("stats_keyset_and_reset", zok and z.entry_replays == 0,
        stat_names(z))

  local l0 = legacy_snap()
  local b0 = snap()
  local okn, rn, en = pcall(xi.m13s1.optin, 42)
  local dn = delta(b0, snap())
  check("optin_invalid_reject", okn and rn == nil and
    type(en) == "string" and en:find("expected a Lua function", 1, true) ~= nil and
    dn.entry_rejected == 1 and dn.entry_compiled == 0 and
    dn.entry_executed == 0 and dn.entry_replays == 0, tostring(rn) .. "/" .. tostring(en))
  check("legacy_stats_untouched_by_m13_reject", same_legacy(l0, legacy_snap()))
  local lm13 = snap()
  xi.m11.statsreset(); xi.m11s2.statsreset(); xi.m12s1.statsreset()
  xi.m12s2.statsreset(); xi.statsreset()
  check("other_resets_do_not_touch_m13", all_zero(delta(lm13, snap())))

  local fa = fresh(SRC_ADD, "m13s1_add")
  local bc_add = raw_bytecode(fa)
  local c0 = snap()
  local ok1, r1, e1 = pcall(xi.m13s1.optin, fa)
  local c1 = snap()
  local ok2, r2, e2 = pcall(xi.m13s1.optin, fa)
  local c2 = snap()
  local d1 = delta(c0, c1)
  local d2 = delta(c1, c2)
  check("optin_identity_idempotent", ok1 and r1 == fa and ok2 and r2 == fa and
    d1.entry_compiled == 1 and d1.entry_rejected == 0 and d1.entry_replays == 0 and
    d2.entry_compiled == 0 and d2.entry_rejected == 0 and d2.entry_replays == 0 and
    raw_equal(fa, bc_add), tostring(e1) .. "/" .. tostring(e2))
  local okd, blob = pcall(xi.dump, fa)
  local blob2 = nil
  if okd and type(blob) == "string" then blob2 = xi.dump(fa) end
  check("v7_format5_header_crc_flags_boundary_op", okd and v7_header_ok(blob) and
    blob2 == blob and find_op(blob, 35) ~= nil,
    okd and (type(blob) == "string" and tostring(#blob) or tostring(blob)) or tostring(blob))
  check("dump_does_not_activate_entry", all_zero(delta(c2, snap())))

  -- C1 exact-PC/no-replay call boundary.
  local fs, fo = pair(SRC_CALL, "m13s1_exact_call")
  optin(fs, "c1_optin_call_fixture")
  local bc_call = raw_bytecode(fs)
  local nsub, nor = 0, 0
  local cb_sub = function(v) nsub = nsub + 1; return v * 2 end
  local cb_or = function(v) nor = nor + 1; return v * 2 end
  local b_call = snap()
  local rs = callp(fs, pack(cb_sub, 10))
  local d_call = delta(b_call, snap())
  local ao = snap()
  local ro = callp(fo, pack(cb_or, 10))
  local d_or = delta(ao, snap())
  check("c1_call_result_once_no_replay", same_res(rs, ro) and rs.ok and
    rs.res[1] == 23 and nsub == 1 and nor == 1 and all_zero(d_or) and
    raw_equal(fs, bc_call), tostring(rs.err) .. "/" .. tostring(ro.err))
  expect_single("c1_call_exact_pc_single_boundary", d_call, "call")

  local SRC_ERR = [[
local function f(x)
  local y = x + 1
  local z = y * 2
  error("E" .. z)
end
return f
]]
  local fs2, fo2 = pair(SRC_ERR, "m13s1_exact_pc")
  optin(fs2, "c1_optin_error_fixture")
  local function run_err(fn, x)
    local ok, res = xpcall(function() return fn(x) end, function(e)
      return tostring(e) .. "|" .. debug.traceback("", 2)
    end)
    return ok, res
  end
  local function norm_tb(v)
    v = tostring(v)
    v = v:gsub("test/v3/xi_ssa_m13s1_diff%.lua:%d+",
               "test/v3/xi_ssa_m13s1_diff.lua:N")
    v = v:gsub("%[C%]: at 0x%x+", "[C]: at 0xADDR")
    return v
  end
  local ok_o, res_o = run_err(fo2, 5)
  local b_err = snap()
  local ok_s, res_s = run_err(fs2, 5)
  local d_err = delta(b_err, snap())
  check("c1_exact_pc_error_traceback_identity", ok_s == ok_o and
    type(res_s) == "string" and type(res_o) == "string" and
    norm_tb(res_s) == norm_tb(res_o) and
    res_s:find("m13s1_exact_pc:4:", 1, true) ~= nil,
    tostring(res_s) .. " VS " .. tostring(res_o))
  expect_single("c1_error_global_boundary_exact_pc", d_err, "other")

  -- C2 boundary classes and return forms.
  local function probe_call(label, src, args, kind)
    local s, o = pair(src, label)
    local ra, ea = xi.m13s1.optin(s)
    local b = snap()
    local rsub = callp(s, args)
    local d = delta(b, snap())
    local bo = snap()
    local ror = callp(o, args)
    local do_ = delta(bo, snap())
    check(label .. "_parity_identity", ra == s and same_res(rsub, ror) and
      all_zero(do_), tostring(ea) .. " " .. tostring(rsub.err) .. "/" .. tostring(ror.err))
    expect_single(label .. "_single_boundary", d, kind)
  end

  probe_call("c2_call_ret0", [[
local function f(g, x) g(x); return end
return f
]], pack(function(x) return x end, 3), "call")
  probe_call("c2_call_fixed_multires", [[
local function f(g, x)
  local a, b, c, d = g(x)
  return a, b, c, d
end
return f
]], pack(function(x) return x, x + 1, x + 2, x + 3 end, 5), "call")
  probe_call("c2_tailcall", [[
local function f(g, x) return g(x, x + 1) end
return f
]], pack(function(a, b) return a * 10 + b, a - b end, 7), "tailcall")
  probe_call("c2_callm", [[
local function f(g, h, x)
  local r = h(g(x))
  return r
end
return f
]], pack(function(x) return x, x + 1 end,
        function(a, b) return a + b end, 30), "call")
  probe_call("c2_callmt", [[
local function f(g, h, x) return h(g(x)) end
return f
]], pack(function(x) return x, x * 2 end,
        function(a, b) return a * 100 + b end, 6), "call")
  probe_call("c2_ret0", [[
local function f() return end
return f
]], pack(), "return")
  probe_call("c2_ret1", [[
local function f(x) return x + 1 end
return f
]], pack(41), "return")
  probe_call("c2_retn", [[
local function f(a, b, c) return a + b, c, a * c end
return f
]], pack(2, 3, 4), "return")
  probe_call("c2_other_cat", [[
local function f(a, b) return a .. b end
return f
]], pack("abc", "def"), "other")
  probe_call("c2_other_fori", [[
local function f(n, g)
  local s = 0
  for i = 1, n do s = s + i end
  return g(s)
end
return f
]], pack(5, function(v) return v * 2 end), "other")

  -- C3 vararg entry (M13-A1): header, fixed/missing args, VARG, growth, debug.
  local SRC_VAR = [[
local function f(a, b, ...)
  local y = ...
  return a, b, y
end
return f
]]
  local fvs, fvo = pair(SRC_VAR, "m13s1_vararg_fixed")
  local h_before = raw_header_op(fvs)
  local bc_var = raw_bytecode(fvs)
  optin(fvs, "c3_vararg_optin")
  local var_ok = (h_before == nil or h_before == 0x63)
  local var_args = {
    pack(), pack(11), pack(11, 22), pack(11, 22, 33, 44, 55),
    pack(nil, nil, nil),
  }
  for i, args in ipairs(var_args) do
    local b = snap()
    local rsub = callp(fvs, args)
    local d = delta(b, snap())
    local ro = callp(fvo, args)
    if not same_res(rsub, ro) then var_ok = false end
    if not (d.entry_executed == 1 and d.entry_vararg_boundaries == 1 and
            d.entry_deopts == 0 and d.entry_declined == 0 and
            d.entry_replays == 0) then var_ok = false end
  end
  if not raw_equal(fvs, bc_var) then var_ok = false end
  if h_before ~= nil and raw_header_op(fvs) ~= 0x63 then var_ok = false end
  check("c3_vararg_header_fixed_missing_varg_boundary", var_ok,
        tostring(h_before) .. "/" .. tostring(raw_header_op(fvs)))

  local SRC_BIG = [[
local function f(sel, ...)
  local n = sel("#", ...)
  local acc = 0
  for i = 1, n do acc = acc + (sel(i, ...) or 0) end
  return n, acc
end
return f
]]
  local fbs, fbo = pair(SRC_BIG, "m13s1_vararg_big")
  optin(fbs, "c3_big_optin")
  local bigargs = { select }
  for i = 2, 501 do bigargs[i] = i - 1 end
  local bbig = snap()
  local rbs = callp(fbs, pack(unpack(bigargs, 1, 501)))
  local dbig = delta(bbig, snap())
  local rbo = callp(fbo, pack(unpack(bigargs, 1, 501)))
  check("c3_vararg_500_growth", same_res(rbs, rbo) and rbs.ok and
    rbs.res[1] == 500 and rbs.res[2] == 125250 and
    dbig.entry_executed >= 1 and dbig.entry_replays == 0 and
    dbig.entry_declined == 0, tostring(rbs.err) .. "/" .. tostring(rbo.err))

  local SRC_VTAIL = [[
local function f(g, ...) return g(...) end
return f
]]
  local fts, fto = pair(SRC_VTAIL, "m13s1_vararg_tail")
  optin(fts, "c3_vtail_optin")
  local bt = snap()
  local rts = callp(fts, pack(function(...) return select("#", ...), ... end,
                              1, 2, nil, 4))
  local dt = delta(bt, snap())
  local rto = callp(fto, pack(function(...) return select("#", ...), ... end,
                              1, 2, nil, 4))
  check("c3_vararg_tailcall_no_replay", same_res(rts, rto) and
    dt.entry_executed == 1 and dt.entry_replays == 0 and dt.entry_declined == 0 and
    (dt.entry_call_boundaries + dt.entry_tailcall_boundaries +
     dt.entry_vararg_boundaries + dt.entry_upvalue_write_boundaries +
     dt.entry_return_boundaries + dt.entry_other_boundaries) == 1,
    fmt_delta(dt))

  local SRC_DBG = [[
local function capture(probe, a, ...)
  local y = ...
  local r = probe(a, y)
  return r
end
return capture
]]
  local fds, fdo = pair(SRC_DBG, "m13s1_vararg_dbg")
  optin(fds, "c3_vararg_dbg_optin")
  local function capture_profile(a, y)
    local info = debug.getinfo(2, "nSfl")
    local parts = {
      "what=" .. tostring(info.what),
      "src=" .. tostring(info.source), "line=" .. tostring(info.currentline),
      "def=" .. tostring(info.linedefined),
    }
    for i = 1, 8 do
      local ok, n, v = pcall(debug.getlocal, 2, i)
      if not ok then parts[#parts + 1] = "ERR"
      elseif n ~= nil then parts[#parts + 1] = n .. ":" .. type(v) end
    end
    return table.concat(parts, ",")
  end
  local function invoke_direct(fn, ...)
    return fn(...)
  end
  local function run_dbg(fn, probe)
    local r = invoke_direct(fn, probe, 5, "v1", 7, "v3")
    return r
  end
  local bdbg = snap()
  local subp = pack(pcall(run_dbg, fds, capture_profile))
  local ddbg = delta(bdbg, snap())
  local orp = pack(pcall(run_dbg, fdo, capture_profile))
  local rds_ok = subp[1] and orp[1] and type(subp[2]) == "string" and
                 subp[2] == orp[2]
  local rdo = orp[2]
  check("c3_vararg_debug_frame_locals_parity", rds_ok and
    type(rdo) == "string" and rdo:find("what=Lua", 1, true) ~= nil and
    rdo:find("a:number", 1, true) ~= nil and
    rdo:find("line=3", 1, true) ~= nil and
    rdo:find("def=1", 1, true) ~= nil and
    ddbg.entry_executed == 1 and ddbg.entry_vararg_boundaries == 1 and
    ddbg.entry_replays == 0, tostring(subp[1]) .. " " .. tostring(subp[2]) ..
    " VS " .. tostring(orp[2]) .. " " .. fmt_delta(ddbg))

  -- C4/H4 upvalues, tables, GC barrier, FNEW and metamethod fail-closed.
  do
    local SRC_UP = [[
local function make(init)
  local slot = init
  local function set(v) slot = v; return slot end
  local function get() return slot end
  return set, get
end
return make
]]
    local fs_u = fresh(SRC_UP, "m13s1_upclosed")
    local fo_u = fresh(SRC_UP, "m13s1_upclosed")
    local weak_old = { old = true }
    local set_s, get_s = fs_u(weak_old)
    local set_o, get_o = fo_u({ old = true })
    optin(set_s, "h4_usetv_optin")
    local weak = setmetatable({}, { __mode = "v" })
    weak[1] = weak_old
    weak_old = nil
    local newv = { new = true }
    local newor = { new = true }
    local bu = snap()
    local rsu = set_s(newv)
    local du = delta(bu, snap())
    local rso = set_o(newor)
    check("h4_usetv_closed_open_barrier_parity", rawequal(rsu, newv) and
      rawequal(rso, newor) and rawequal(get_s(), newv) and
      rawequal(get_o(), newor), tostring(rsu) .. "/" .. tostring(rso))
    expect_single("h4_usetv_single_upvalue_boundary", du, "upvalue")
    collectgarbage("collect"); collectgarbage("collect")
    check("h4_usetv_weak_old_cleared_by_official_barrier",
      weak[1] == nil and du.entry_replays == 0, tostring(weak[1]))
  end
  local up_cases = {
    { label = "h4_usets", src = [[local u; local function f() u = "str"; return u end return f]],
      want = "str" },
    { label = "h4_usetn", src = [[local u; local function f() u = 42; return u end return f]],
      want = 42 },
    { label = "h4_usetp_nil", src = [[local u; local function f() u = nil; return u end return f]],
      want = "NIL" },
  }
  for _, tc in ipairs(up_cases) do
    local s, o = pair(tc.src, "m13s1_" .. tc.label)
    local ra, ea = xi.m13s1.optin(s)
    local bup = snap()
    local rsu = callp(s, pack())
    local dup = delta(bup, snap())
    local rso = callp(o, pack())
    local got = rsu.ok and rsu.res[1]
    local want = tc.want
    if want == "NIL" then want = nil end
    check(tc.label .. "_parity", ra == s and same_res(rsu, rso) and
      got == want, tostring(ea) .. " " .. tostring(rso.err))
    expect_single(tc.label .. "_single_upvalue_boundary", dup, "upvalue")
  end
  do
    local SRC_OPEN = [[
local function outer(init, cb)
  local x = init
  local function set(v) x = v; return x end
  local function get() return x end
  if cb then return cb(set, get), get(), x end
  return set, get
end
return outer
]]
    local outer_s, outer_o = pair(SRC_OPEN, "m13s1_upopen")
    local seed_s = outer_s(1)
    optin(seed_s, "h4_open_upvalue_optin")
    local bo = snap()
    local rs_o = callp(outer_s, pack(1, function(set, get)
      local r = set(42)
      return r, get()
    end))
    local d_o = delta(bo, snap())
    local ro_o = callp(outer_o, pack(1, function(set, get)
      local r = set(42)
      return r, get()
    end))
    check("h4_open_upvalue_shared_write_parity", same_res(rs_o, ro_o) and
      rs_o.ok and rs_o.res[1] == 42 and rs_o.res[2] == 42 and
      rs_o.res[3] == 42, tostring(rs_o.err) .. "/" .. tostring(ro_o.err))
    check("h4_open_upvalue_single_boundary_no_replay",
      d_o.entry_executed == 1 and d_o.entry_upvalue_write_boundaries == 1 and
      d_o.entry_call_boundaries == 0 and d_o.entry_return_boundaries == 0 and
      d_o.entry_other_boundaries == 0 and d_o.entry_deopts == 0 and
      d_o.entry_replays == 0, fmt_delta(d_o))
  end
  do
    local SRC_FNEW = [[
local function make(init)
  local x = init
  local function inc(d) x = x + d; return x end
  local function get() return x end
  return inc, get
end
return make
]]
    local fs_f, fo_f = pair(SRC_FNEW, "m13s1_fnew")
    local bf = snap()
    local okf, rf, ef = pcall(xi.m13s1.optin, fs_f)
    local df = delta(bf, snap())
    local bf2 = snap()
    local rs_f = callp(fs_f, pack(10))
    local df2 = delta(bf2, snap())
    local ro_f = callp(fo_f, pack(10))
    local s_inc, s_get = rs_f.res[1], rs_f.res[2]
    local o_inc, o_get = ro_f.res[1], ro_f.res[2]
    local post_ok = rs_f.ok and ro_f.ok and type(s_inc) == "function" and
      s_get() == 10 and s_inc(5) == 15 and s_get() == 15 and
      o_get() == 10 and o_inc(5) == 15 and o_get() == 15
    check("h4_fnew_optin_reject_pre_effect", okf and rf == nil and
      type(ef) == "string" and ef:find("unsupported flags", 1, true) ~= nil and
      df.entry_rejected == 1 and df.entry_compiled == 0 and
      df.entry_executed == 0 and df.entry_replays == 0, tostring(rf) .. "/" .. tostring(ef))
    check("h4_fnew_factory_unchanged_not_entered", post_ok and all_zero(df2),
      tostring(rs_f.err) .. " " .. fmt_delta(df2))
  end
  do
    local calls = 0
    local fs_m, fo_m = pair([[
local function f(t, k) local v = t[k]; return v end
return f
]], "m13s1_mm_index")
    optin(fs_m, "h4_mm_index_optin")
    local mt = { __index = function(_, k)
      calls = calls + 1
      return "mm:" .. tostring(k)
    end }
    local ts, to = setmetatable({}, mt), setmetatable({}, mt)
    local bm = snap()
    local ro_m = callp(fo_m, pack(to, "kk"))
    local ao_m = snap()
    local rs_m = callp(fs_m, pack(ts, "kk"))
    local dm = delta(ao_m, snap())
    check("h4_index_metamethod_once_parity", same_res(rs_m, ro_m) and
      rs_m.ok and rs_m.res[1] == "mm:kk" and calls == 2 and all_zero(delta(bm, ao_m)),
      tostring(rs_m.err) .. "/" .. tostring(ro_m.err) .. " calls=" .. tostring(calls))
    expect_deopt("h4_index_deopt_exact_pc_pre_effect", dm)
    check("h4_index_replay_zero", dm.entry_replays == 0)
  end
  do
    local calls = 0
    local fs_a, fo_a = pair([[
local function f(a, b) return a + b end
return f
]], "m13s1_mm_add")
    optin(fs_a, "h4_mm_add_optin")
    local mt = { __add = function(a, b)
      calls = calls + 1
      return 100 + b
    end }
    local ta, tb = setmetatable({}, mt), setmetatable({}, mt)
    local bm = snap()
    local ro_a = callp(fo_a, pack(tb, 7))
    local ao_m = snap()
    local rs_a = callp(fs_a, pack(ta, 7))
    local dm = delta(ao_m, snap())
    check("h4_add_metamethod_once_parity", same_res(rs_a, ro_a) and
      rs_a.ok and rs_a.res[1] == 107 and calls == 2 and all_zero(delta(bm, ao_m)),
      tostring(rs_a.err) .. "/" .. tostring(ro_a.err) .. " calls=" .. tostring(calls))
    expect_deopt("h4_add_deopt_exact_pc_pre_effect", dm)
    check("h4_add_replay_zero", dm.entry_replays == 0)
  end
  do
    local calls = 0
    local mt = { __newindex = function(t, k, v)
      calls = calls + 1
      rawset(t, k, v * 2)
    end }
    local fs_t, fo_t = pair([[
local function f(t, v) t.x = v; return t.x end
return f
]], "m13s1_tset_mm")
    optin(fs_t, "h4_tset_mm_optin")
    local ts, to = setmetatable({}, mt), setmetatable({}, mt)
    local bt = snap()
    local rts = callp(fs_t, pack(ts, 5))
    local dts = delta(bt, snap())
    local rto = callp(fo_t, pack(to, 5))
    check("h4_tsets_official_vm_metamethod_barrier",
      same_res(rts, rto) and rts.ok and rts.res[1] == 10 and
      ts.x == 10 and to.x == 10 and calls == 2,
      tostring(rts.err) .. "/" .. tostring(rto.err) .. " calls=" .. tostring(calls))
    expect_single("h4_tsets_single_other_boundary", dts, "other")
  end

  -- Hooks, coroutine fail-closed, opaque multi-result branches.
  do
    local fs_h = fresh(SRC_CALL, "m13s1_hook")
    optin(fs_h, "c4_hook_optin")
    local function callee(v) return v * 2 end
    local hook_calls = 0
    debug.sethook(function() hook_calls = hook_calls + 1 end, "l")
    local bh = snap()
    local ok = pcall(function() return fs_h(callee, 5) end)
    local dh = delta(bh, snap())
    debug.sethook()
    local work_after = fs_h(callee, 6)
    check("c4_hook_declines_pre_effect_no_replay", ok and hook_calls >= 1 and
      dh.entry_declined >= 1 and dh.entry_executed == 0 and
      dh.entry_replays == 0 and work_after == 15,
      tostring(ok) .. " " .. fmt_delta(dh) .. " work=" .. tostring(work_after))
  end
  do
    local SRC_CORO = [[
local function worker(y, x)
  local a = y(x)
  local b = y(a + 1)
  return b * 2
end
return worker
]]
    local fs_c, fo_c = pair(SRC_CORO, "m13s1_coro")
    optin(fs_c, "c4_coro_optin")
    local function drive(fn)
      local co = coroutine.create(fn)
      local r1 = { coroutine.resume(co, coroutine.yield, 10) }
      local r2 = { coroutine.resume(co, 20) }
      local r3 = { coroutine.resume(co, 30) }
      return r1[1], r1[2], r2[1], r2[2], r3[1], r3[2]
    end
    local bc = snap()
    local s1, s2, s3, s4, s5, s6 = drive(fs_c)
    local dc = delta(bc, snap())
    local o1, o2, o3, o4, o5, o6 = drive(fo_c)
    check("c4_coroutine_nonmain_fail_closed_parity",
      s1 == o1 and s2 == o2 and s3 == o3 and s4 == o4 and s5 == o5 and s6 == o6 and
      s1 == true and s2 == 10 and s3 == true and s4 == 21 and s5 == true and s6 == 60 and
      dc.entry_executed == 0 and dc.entry_declined >= 1 and dc.entry_replays == 0,
      string.format("%s/%s/%s/%s/%s/%s", tostring(s1),
      tostring(s2), tostring(s3), tostring(s4), tostring(s5), tostring(s6)))
    local boundary_zero = true
    for _, key in pairs(BKEYS) do if dc[key] ~= 0 then boundary_zero = false end end
    check("c4_coroutine_no_boundary_executed", boundary_zero and dc.entry_replays == 0,
      fmt_delta(dc))
  end
  do
    local SRC_MR = [[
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
]]
    local fs_m, fo_m = pair(SRC_MR, "m13s1_multires_branch")
    optin(fs_m, "c4_multires_optin")
    local function mret(mode)
      if mode == 0 then return "zero" end
      if mode == 1 then return "one", 2 end
      return "many", 2, 3, 4
    end
    local mr_ok = true
    for mode = 0, 2 do
      local bmr = snap()
      local rsm = callp(fs_m, pack(mret, mode))
      local dmr = delta(bmr, snap())
      local rom = callp(fo_m, pack(mret, mode))
      if not same_res(rsm, rom) then mr_ok = false end
      if not (dmr.entry_executed == 1 and dmr.entry_call_boundaries == 1 and
              dmr.entry_deopts == 0 and dmr.entry_declined == 0 and
              dmr.entry_replays == 0) then mr_ok = false end
    end
    check("c4_opaque_multires_branch_dominance_no_replay", mr_ok)
  end

  -- Serialization v7/format5 fail-closed and runtime-only clear/inert.
  local SRC_SER = SRC_ADD
  local fser = fresh(SRC_SER, "m13s1_ser_src")
  optin(fser, "ser_optin")
  local blob = xi.dump(fser)
  local s0 = snap()
  check("ser_dump_no_activation", all_zero(delta(s0, snap())))
  local function reject_blob(label, bad, needle)
    local target = fresh(SRC_SER, "m13s1_ser_target")
    local bc = raw_bytecode(target)
    local b = snap()
    local ok, r, err = pcall(xi.preload, target, bad)
    local d = delta(b, snap())
    local dl = xi.dump(target)
    local legacy = type(dl) == "string" and u32le(dl, 4) == 2 and u32le(dl, 8) == 4
    local callok = false
    local eb = snap()
    local res = callp(target, pack(11))
    local de = delta(eb, snap())
    callok = res.ok and res.res[1] == 12 and all_zero(de)
    local good = ok and r == nil and type(err) == "string" and #err > 0 and
      (needle == nil or err:find(needle, 1, true) ~= nil) and
      raw_equal(target, bc) and d.entry_compiled == 0 and
      d.entry_rejected == 0 and d.entry_executed == 0 and legacy and callok
    check("ser_reject_" .. label, good, tostring(r) .. "/" .. tostring(err))
  end
  reject_blob("truncated_header", blob:sub(1, 20), "truncated XI serialized")
  reject_blob("bad_magic", put_u32le(blob, 0, u32le(blob, 0) + 1),
              "bad XI blob magic")
  reject_blob("format_version_mismatch", put_u32le(blob, 4, 4),
              "format/version mismatch")
  reject_blob("historical_format5_wrong_version", put_u32le(blob, 8, 6),
              "unsupported XI blob format")
  reject_blob("nonzero_flags", put_u32le(blob, 36, 1), "bad XI blob flags")
  reject_blob("payload_length_mismatch",
              put_u32le(blob, 12, u32le(blob, 12) + 1),
              "payload length mismatch")
  reject_blob("trailing_byte", blob .. "\0", "payload length mismatch")
  local flip = blob:sub(1, 48) ..
    string.char(bit.bxor(blob:byte(49) or 0, 1)) .. blob:sub(50)
  reject_blob("checksum_mutation", flip, "checksum mismatch")
  reject_blob("payload_mutation_valid_crc", fix_crc(flip), nil)
  do
    local target = fresh([[
local function f(a, b) local c = a + b; return c end
return f
]], "m13s1_ser_other_proto")
    local ok, r, err = pcall(xi.preload, target, blob)
    check("ser_fingerprint_mismatch_atomic_reject", ok and r == nil and
      type(err) == "string" and #err > 0 and target(4, 5) == 9,
      tostring(r) .. "/" .. tostring(err))
  end
  do
    -- Gate declines during GC sweep/finalize; settle GC to pause and stop.
    collectgarbage("restart"); collectgarbage("collect"); collectgarbage("stop")
    local fcl = fresh(SRC_SER, "m13s1_ser_clear")
    optin(fcl, "ser_clear_optin")
    local bcl = xi.dump(fcl)
    local b0 = snap()
    local r1 = fcl(2)
    local d1 = delta(b0, snap())
    local b1 = snap()
    local pk, pr = pcall(xi.preload, fcl, bcl)
    local b2 = snap()
    local r2 = fcl(3)
    local d2 = delta(b2, snap())
    local cpre = snap()
    local ro = xi.m13s1.optin(fcl)
    local d3 = delta(cpre, snap())
    local b3 = snap()
    local r3 = fcl(4)
    local d4 = delta(b3, snap())
    local dump_ok = xi.dump(fcl) == bcl
    local ser_ok = pk and pr == true and r1 == 3 and d1.entry_executed == 1 and
      d1.entry_return_boundaries == 1 and dump_ok and
      r2 == 4 and all_zero(d2) and ro == fcl and
      d3.entry_compiled == 1 and r3 == 5 and d4.entry_executed == 1 and
      d4.entry_return_boundaries == 1 and d4.entry_replays == 0
    check("ser_same_blob_preload_clears_active_marker", ser_ok,
      "pk=" .. tostring(pk) .. " pr=" .. tostring(pr) ..
      " r=" .. tostring(r1) .. "/" .. tostring(r2) .. "/" .. tostring(r3) ..
      " dump=" .. tostring(dump_ok) .. " ro=" .. tostring(ro == fcl) ..
      " d1=" .. fmt_delta(d1) .. " d2=" .. fmt_delta(d2) ..
      " d3=" .. fmt_delta(d3) .. " d4=" .. fmt_delta(d4))
    check("ser_clear_reoptin_replay_zero", d4.entry_replays == 0 and
      xi.dump(fcl) == bcl)
  end
  do
    local tmpl = fresh(SRC_SER, "m13s1_ser_inert")
    optin(tmpl, "ser_inert_tmpl_optin")
    local pblob = xi.dump(tmpl)
    local tgt = fresh(SRC_SER, "m13s1_ser_inert")
    local pk, pr = pcall(xi.preload, tgt, pblob)
    local bi = snap()
    local val = tgt(10)
    local di = delta(bi, snap())
    local cp = snap()
    local rot = xi.m13s1.optin(tgt)
    local dp = delta(cp, snap())
    local bi2 = snap()
    local val2 = tgt(10)
    local di2 = delta(bi2, snap())
    check("ser_fresh_preload_inert_then_clean_optin",
      pk and pr == true and val == 11 and all_zero(di) and
      xi.dump(tgt) == pblob and rot == tgt and dp.entry_compiled == 1 and
      val2 == 11 and di2.entry_executed == 1 and di2.entry_return_boundaries == 1 and
      di2.entry_replays == 0, tostring(val) .. " " .. fmt_delta(di) .. " " ..
      fmt_delta(di2))
  end

  -- Legacy v4/v5/v6 and default parity, cross-mode fail-closed.
  do
    local fv4 = fresh(SRC_ADD, "m13s1_legacy_v4")
    local fo4 = fresh(SRC_ADD, "m13s1_legacy_v4_o")
    local r4, e4 = xi.m11.optin(fv4)
    local b4 = xi.dump(fv4)
    local h4 = type(b4) == "string" and #b4 >= 48 and
      u32le(b4, 4) == 2 and u32le(b4, 8) == 4 and u32le(b4, 36) == 0
    local bs = snap()
    local m11b = xi.m11.stats().entry_executed
    local r4s = callp(fv4, pack(10))
    local r4o = callp(fo4, pack(10))
    local d4 = delta(bs, snap())
    local m11a = xi.m11.stats().entry_executed
    check("legacy_v4_blob_behavior_parity", r4 == fv4 and h4 and
      xi.dump(fv4) == b4 and same_res(r4s, r4o) and r4s.res[1] == 11 and
      m11a == m11b + 1 and all_zero(d4), tostring(e4) .. " " .. fmt_delta(d4))
    local by = snap()
    local rr4, er4 = xi.m13s1.optin(fv4)
    local dy = delta(by, snap())
    check("legacy_v4_rejects_active_m13_optin",
      rr4 == nil and type(er4) == "string" and #er4 > 0 and
      xi.dump(fv4) == b4 and dy.entry_rejected == 1 and
      dy.entry_compiled == 0 and fv4(4) == 5, tostring(rr4) .. "/" .. tostring(er4))
    local inert4 = fresh(SRC_ADD, "m13s1_legacy_v4_inert")
    local pi4, pri4 = pcall(xi.preload, inert4, b4)
    local bi4 = snap()
    local ri4r, ri4e = xi.m13s1.optin(inert4)
    local di4 = delta(bi4, snap())
    check("legacy_v4_inert_preload_rejects_m13_unactivated",
      pi4 and pri4 == true and ri4r == nil and type(ri4e) == "string" and
      xi.dump(inert4) == b4 and inert4(7) == 8 and di4.entry_executed == 0 and
      di4.entry_rejected == 1, tostring(ri4r) .. "/" .. tostring(ri4e))
  end
  do
    local SRC_V5 = [[
local function helper(x) return x + 1 end
local function f(n)
  local i, acc = 1, 0
  while i <= n do acc = acc + helper(i); i = i + 1 end
  return acc
end
return f
]]
    local fv5 = fresh(SRC_V5, "m13s1_legacy_v5")
    local fo5 = fresh(SRC_V5, "m13s1_legacy_v5_o")
    local cv5, ev5 = xi.jit.compile_callframe(fv5)
    local b5 = nil
    if cv5 == fv5 then b5 = xi.dump(fv5) end
    local h5 = type(b5) == "string" and #b5 >= 48 and
      u32le(b5, 4) == 3 and u32le(b5, 8) == 5 and u32le(b5, 36) == 0
    local r5 = callp(fv5, pack(5))
    local r5o = callp(fo5, pack(5))
    local rr5, er5 = xi.m13s1.optin(fv5)
    check("legacy_v5_format3_blob_behavior_m13_reject",
      cv5 == fv5 and h5 and xi.dump(fv5) == b5 and same_res(r5, r5o) and
      r5.ok and r5.res[1] == 20 and rr5 == nil and type(er5) == "string" and
      #er5 > 0 and xi.dump(fv5) == b5,
      tostring(cv5) .. "/" .. tostring(ev5) .. "/" ..
      tostring(rr5) .. "/" .. tostring(er5) .. " " .. fmt_delta(delta(snap(), snap())))
  end
  do
    local SRC_V6 = [[
local function f(x, y) return #x .. y end
return f
]]
    local fv6 = fresh(SRC_V6, "m13s1_legacy_v6")
    local fo6 = fresh(SRC_V6, "m13s1_legacy_v6_o")
    local r6, e6 = xi.m12s2.optin(fv6)
    local b6 = xi.dump(fv6)
    local h6 = type(b6) == "string" and #b6 >= 48 and
      u32le(b6, 4) == 4 and u32le(b6, 8) == 6 and u32le(b6, 36) == 0
    local b6s = snap()
    local r6s = callp(fv6, pack("ab", "c"))
    local d6 = delta(b6s, snap())
    local r6o = callp(fo6, pack("ab", "c"))
    local rr6, er6 = xi.m13s1.optin(fv6)
    check("legacy_v6_format4_blob_behavior_m13_reject",
      r6 == fv6 and h6 and xi.dump(fv6) == b6 and same_res(r6s, r6o) and
      r6s.ok and r6s.res[1] == "2c" and all_zero(d6) and
      rr6 == nil and type(er6) == "string" and #er6 > 0 and xi.dump(fv6) == b6,
      tostring(e6) .. "/" .. tostring(rr6) .. "/" .. tostring(er6))
  end
  do
    local SRC_V6 = [[local function f(x) return x + 1 end return f]]
    local fm = fresh(SRC_V6, "m13s1_active_m13_conflict")
    optin(fm, "legacy_m13_conflict_optin")
    local bm = xi.dump(fm)
    check("legacy_active_m13_is_v7_format5", v7_header_ok(bm))
    local callm = fm(8)
    local r1, e1 = xi.m11.optin(fm)
    local r2, e2 = xi.m12s2.optin(fm)
    local r7, e7 = xi.compile(fm)
    check("legacy_modes_reject_active_m13_preserve_blob",
      callm == 9 and r1 == nil and type(e1) == "string" and
      r2 == nil and type(e2) == "string" and r7 == nil and type(e7) == "string" and
      xi.dump(fm) == bm, tostring(r1) .. "/" .. tostring(r2) .. "/" .. tostring(r7))
  end
  do
    local plain = fresh(SRC_CALL, "m13s1_default_plain")
    local bo = snap()
    local cnt = 0
    local r = callp(plain, pack(function(v) cnt = cnt + 1; return v * 3 end, 4))
    local d = delta(bo, snap())
    check("default_plain_function_untouched", r.ok and r.res[1] == 16 and
      cnt == 1 and all_zero(d), tostring(r.err) .. " " .. fmt_delta(d))
  end

  -- H2 active-V7 JIT fail-closed lanes and clean activation hazards.
  if jitmod and type(jitmod.on) == "function" then
    local self = debug.getinfo(1, "f")
    if self and self.func then pcall(jitmod.off, self.func, true) end
    pcall(jitmod.on)
  end
  local jit_ready = jitmod and type(jitmod.status) == "function" and
                    jitmod.status() and true or false
  check("h2_jit_enabled_for_lane", jit_ready)
  if jit_ready then
    if type(jitmod.opt) == "table" and type(jitmod.opt.start) == "function" then
      pcall(jitmod.opt.start, "hotloop=40", "hotexit=20")
    end
    pcall(function() if jitmod.flush then jitmod.flush() end end)
    pcall(collectgarbage, "restart")
    collectgarbage("collect")
    pcall(collectgarbage, "stop")
    if debug and type(debug.sethook) == "function" then pcall(debug.sethook) end
    xi.m13s1.statsreset()

    -- W3 A2 p11 regression: hot unmarked caller directly tailcalls active V7.
    do
      local fs_tc = fresh([[
local function f(x) return x + 5 end
return f
]], "m13s1_w3_tail_active")
      optin(fs_tc, "w3_tail_active_optin")
      local fcaller = fresh([[
local function caller(fn, x) return fn(x) end
return caller
]], "m13s1_w3_tail_caller")
      local btc = snap()
      local sum = 0
      for i = 1, 500 do sum = sum + fcaller(fs_tc, i) end
      local dtc = delta(btc, snap())
      local ctr = ju and type(ju.funcinfo) == "function" and
                  tonumber(ju.funcinfo(fcaller).trace) or 0
      local ktr = ju and type(ju.funcinfo) == "function" and
                  tonumber(ju.funcinfo(fs_tc).trace) or 0
      check("h2_a2_direct_tailcall_active_v7_no_bypass",
        sum == 500 * 5 + (500 * 501) / 2 and dtc.entry_executed == 500 and
        dtc.entry_declined == 0 and dtc.entry_replays == 0 and
        ctr == 0 and ktr == 0,
        "sum=" .. tostring(sum) .. " " .. fmt_delta(dtc) ..
        " caller_trace=" .. tostring(ctr) .. " callee_trace=" .. tostring(ktr))
    end

    do
      local fs_h2 = fresh(SRC_ADD, "m13s1_h2_root")
      optin(fs_h2, "h2_root_optin")
      local h0 = raw_header_op(fs_h2)
      local bh2 = snap()
      local sum = 0
      for i = 1, 300 do sum = sum + fs_h2(i) end
      local dh2 = delta(bh2, snap())
      local trace_ok = true
      if ju and type(ju.funcinfo) == "function" then
        trace_ok = ju.funcinfo(fs_h2).trace == 0
      end
      local h1 = raw_header_op(fs_h2)
      check("h2_active_v7_root_no_trace_header_unchanged",
        (h0 == nil or h0 == 0x60) and (h1 == nil or h1 == 0x60) and
        sum == 45450 and dh2.entry_executed == 300 and
        dh2.entry_declined == 0 and dh2.entry_replays == 0 and trace_ok,
        tostring(h0) .. "/" .. tostring(h1) .. " " .. fmt_delta(dh2))
    end
    do
      local tmpl = fresh(SRC_ADD, "m13s1_h2_inert")
      optin(tmpl, "h2_inert_tmpl_optin")
      local pblob = xi.dump(tmpl)
      local tgt = fresh(SRC_ADD, "m13s1_h2_inert")
      local pk, pr = pcall(xi.preload, tgt, pblob)
      local bi = snap()
      local sum = 0
      for i = 1, 300 do sum = sum + tgt(i) end
      local di = delta(bi, snap())
      local traced = false
      if ju and type(ju.funcinfo) == "function" then
        local tr = ju.funcinfo(tgt).trace
        traced = type(tr) == "number" and tr ~= 0
      end
      local hop = raw_header_op(tgt)
      if hop then traced = traced or (hop ~= 0x60) end
      check("h2_inert_v7_preload_default_jit_not_blocked",
        pk and pr == true and sum == 45450 and di.entry_executed == 0 and
        di.entry_declined == 0 and traced,
        tostring(sum) .. " " .. fmt_delta(di) .. " traced=" .. tostring(traced))
    end
    do
      local SRC_LOOP = [[
local function f(n)
  local s = 0
  for i = 1, n do s = s + i end
  return s
end
return f
]]
      local fl = fresh(SRC_LOOP, "m13s1_h2_flush")
      local sum = 0
      for _ = 1, 120 do sum = sum + fl(4) end
      local had_trace = false
      if ju and type(ju.funcinfo) == "function" then
        local tr = ju.funcinfo(fl).trace
        had_trace = type(tr) == "number" and tr ~= 0
      end
      local bf = snap()
      local r, err = xi.m13s1.optin(fl)
      local df = delta(bf, snap())
      local trace_after = 1
      if ju and type(ju.funcinfo) == "function" then
        trace_after = ju.funcinfo(fl).trace
      end
      local bf2 = snap()
      local val = fl(5)
      local df2 = delta(bf2, snap())
      check("h2_clean_optin_flushes_preexisting_trace",
        sum == 1200 and had_trace and r == fl and df.entry_compiled == 1 and
        trace_after == 0 and val == 15 and df2.entry_executed == 1 and
        df2.entry_other_boundaries == 1 and df2.entry_replays == 0,
        tostring(err) .. " " .. fmt_delta(df) .. " " .. fmt_delta(df2))
    end
    do
      local callee = fresh([[
local function f(self, x)
  if type(self) == "table" then return x + 1 end
  return self + 1
end
return f
]], "m13s1_h2_callee")
      optin(callee, "h2_callee_optin")
      local caller = fresh([[
local function caller(fn, n)
  local s = 0
  for i = 1, n do s = s + fn(i) end
  return s
end
return caller
]], "m13s1_h2_caller")
      local bc = snap()
      local total = 0
      for _ = 1, 80 do total = total + caller(callee, 10) end
      local dc = delta(bc, snap())
      check("h2_direct_active_v7_callee_guard",
        total == 80 * 65 and dc.entry_executed == 800 and dc.entry_replays == 0,
        tostring(total) .. " " .. fmt_delta(dc))
      local callable = setmetatable({}, { __call = callee })
      local bm = snap()
      local total2 = 0
      for _ = 1, 80 do total2 = total2 + caller(callable, 10) end
      local dm = delta(bm, snap())
      check("h2_call_metamethod_active_v7_guard",
        total2 == 80 * 65 and dm.entry_executed == 800 and dm.entry_replays == 0,
        tostring(total2) .. " " .. fmt_delta(dm))
    end
    do
      local victim = fresh(SRC_ADD, "m13s1_h2_gc_victim")
      local res = {}
      local proxy = newproxy(true)
      getmetatable(proxy).__gc = function()
        local ok, r, err = pcall(xi.m13s1.optin, victim)
        res.ok, res.r, res.err = ok, r, err
      end
      proxy = nil
      pcall(collectgarbage, "restart")
      collectgarbage("collect")
      collectgarbage("collect")
      pcall(collectgarbage, "stop")
      check("h2_gc_hook_finalizer_hazard_rejects_optin",
        res.ok == true and res.r == nil and type(res.err) == "string" and
        res.err:find("hazard", 1, true) ~= nil,
        tostring(res.r) .. "/" .. tostring(res.err))
    end
    do
      local victim = fresh(SRC_ADD, "m13s1_h2_trace_victim")
      local calls = {}
      local cb = function()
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
        local all_rej, all_msg = #calls >= 1, #calls >= 1
        for i = 1, #calls do
          local c = calls[i]
          if not (c.ok and c.r == nil and type(c.err) == "string" and #c.err > 0) then
            all_rej = false
          end
          if not (type(c.err) == "string" and c.err:find("hazard", 1, true) ~= nil) then
            all_msg = false
          end
        end
        check("h2_trace_hazard_callback_rejects_optin", all_rej and all_msg,
              "calls=" .. tostring(#calls))
      else
        check("h2_trace_hazard_callback_rejects_optin", false, "attach failed")
      end
    end
    pcall(function() if jitmod.flush then jitmod.flush() end end)
  end

  if jitmod and type(jitmod.on) == "function" and
     type(jitmod.off) == "function" then
    if jit_on0 then pcall(jitmod.on) else pcall(jitmod.off) end
  end
  pcall(collectgarbage, "restart")
  xi.m13s1.statsreset()
  local zf = snap()
  check("final_keyset_reset_replay_zero",
    stat_names(zf) == EXPECT_KEYS and zf.entry_replays == 0 and
    all_zero(delta({}, zf)), stat_names(zf))
end

local ok, err = xpcall(body, function(e)
  return tostring(e) .. "\n" .. debug.traceback("", 1)
end)
if not ok then
  fails = fails + 1
  io.write("FAIL m13s1_diff runtime ",
           tostring(err):gsub("\n", "\\n"), "\n")
end
io.write("M13S1_DIFF_SUMMARY checks=", tostring(checks),
         " failures=", tostring(fails), "\n")
if fails == 0 then io.write("M13S1_DIFF_PASS\n") end
os.exit(fails == 0 and 0 or 1)
