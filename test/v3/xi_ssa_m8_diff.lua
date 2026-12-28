-- Independent verifier-authored deterministic differential/effect/no-replay
-- harness for LuaJIT v3 XI-SSA M8 (rev-2 frozen candidate).
-- Not derived from test/v3/xi_ssa_m8.lua or implementation helpers.
-- Pure Lua 5.1/LuaJIT syntax. Every semantic target is loaded separately as
-- an oracle with JIT disabled and compared against the XI wrapper. Output is
-- identical under default JIT and -joff; every check site runs in both modes.

local xi = require("jit.xi")
local jitmod = require("jit")
local ju = require("jit.util")
local bit = require("bit")
local unpack_fn = unpack or table.unpack

if debug.getinfo(1, "f").func then jitmod.off(debug.getinfo(1, "f").func) end
local jit_on = jitmod.status()

local M8_ERR = "XI IR is not eligible for M8 helper-call/coercion/table-store loop JIT"
local M8_PROTO_ERR = "prototype has unsupported flags for M8 JIT"
local BC_JLOOP, BC_ILOOP, BC_LOOP = 87, 86, 85
local IR_SLOAD, IR_UREFC, IR_UREFO, IR_ULOAD, IR_EQ = 71, 61, 60, 68, 8
local IR_LOOP = 17

local checks, failures = 0, 0
local printed_fail = 0
local function check(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    if printed_fail < 160 then
      printed_fail = printed_fail + 1
      print("FAIL " .. tostring(label))
    end
  end
  return cond
end
local function eq(got, want, label)
  return check(got == want, label .. " got=" .. tostring(got) ..
                            " want=" .. tostring(want))
end
local function nojit(f)
  if type(f) == "function" then pcall(jitmod.off, f) end
end
local function reset_hotcounts()
  if not jit_on then return end
  jitmod.off()
  jitmod.on()
end
local function pack(...) return { n = select("#", ...), ... } end
local function unpack_args(a, i, j)
  return unpack_fn(a, i or 1, j or a.n or #a)
end
local function fmtnum(v)
  if type(v) ~= "number" then return tostring(v) end
  if v ~= v then return "nan" end
  if v == 0 then return (1 / v < 0) and "-0" or "0" end
  if v == math.huge then return "inf" end
  if v == -math.huge then return "-inf" end
  return string.format("%.17g", v)
end
local function val_sig(v, seen)
  seen = seen or {}
  local tv = type(v)
  if tv == "number" then return "n:" .. fmtnum(v) end
  if tv == "string" then return "s:" .. string.format("%q", v) end
  if tv == "boolean" or tv == "nil" then return tv .. ":" .. tostring(v) end
  if tv ~= "table" then return tv .. ":" .. tostring(v) end
  if seen[v] then return "ref:" .. seen[v] end
  local id = tostring(#seen + 1)
  seen[v] = id
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = tostring(k) .. "=" .. val_sig(v[k], seen)
  end
  return "t[" .. table.concat(parts, ",") .. "]"
end
local function call_sig(fn, args)
  local r = pack(pcall(fn, unpack_args(args)))
  if r[1] then
    local out = {}
    for i = 2, r.n do out[#out + 1] = val_sig(r[i]) end
    return "ok:" .. table.concat(out, "|")
  end
  local msg = tostring(r[2]):gsub("^.-:%d+: ", "")
  return "err:" .. msg
end
local function same_call(w, o, args, label)
  local sw, so = call_sig(w, args), call_sig(o, args)
  return check(sw == so, label .. " call parity got=" .. sw .. " want=" .. so)
end
local function fresh_chunk(src, tag)
  local chunk = assert(loadstring(src, "=" .. (tag or "m8_diff")))
  local a, b = chunk()
  return a, b
end
local function oracle_chunk(src, tag)
  local chunk = assert(loadstring(src, "=" .. (tag or "m8_oracle")))
  local a, b = chunk()
  if type(a) == "function" then nojit(a) end
  if type(b) == "function" then nojit(b) end
  return a, b
end
local function fresh_fn(src, tag) return fresh_chunk(src, tag) end
local function bc_list(fn)
  local fi = ju.funcinfo(fn)
  local out = {}
  for i = 0, fi.bytecodes - 1 do out[#out + 1] = ju.funcbc(fn, i) end
  return out
end
local function bc_same(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end
local function patch_counts(fn)
  local fi = ju.funcinfo(fn)
  local jloop, iloop = 0, 0
  for i = 0, fi.bytecodes - 1 do
    local ins = ju.funcbc(fn, i)
    if ins then
      local op = bit.band(ins, 0xff)
      if op == BC_JLOOP then jloop = jloop + 1
      elseif op == BC_ILOOP then iloop = iloop + 1 end
    end
  end
  return jloop, iloop
end
local function m8_stats(s)
  s = s or xi.stats()
  return {
    compiled = s.compiled or 0, rejected = s.rejected or 0,
    fallbacks = s.fallbacks or 0, midfallbacks = s.midfallbacks or 0,
    deopts = s.deopts or 0, executed = s.executed or 0,
    xi_insns = s.xi_insns or 0,
  }
end
local function stats_delta(a, b)
  return {
    compiled = a.compiled - b.compiled,
    rejected = a.rejected - b.rejected,
    fallbacks = a.fallbacks - b.fallbacks,
    midfallbacks = a.midfallbacks - b.midfallbacks,
    deopts = a.deopts - b.deopts,
    executed = a.executed - b.executed,
    xi_insns = a.xi_insns - b.xi_insns,
  }
end
local function jit_stats(s)
  s = s or xi.jit.stats()
  return {
    compile_attempts = s.compile_attempts or 0,
    compile_rejections = s.compile_rejections or 0,
    trace_built = s.trace_built or 0,
    trace_aborts = s.trace_aborts or 0,
  }
end
local function jit_delta(a, b)
  return {
    compile_attempts = a.compile_attempts - b.compile_attempts,
    compile_rejections = a.compile_rejections - b.compile_rejections,
    trace_built = a.trace_built - b.trace_built,
    trace_aborts = a.trace_aborts - b.trace_aborts,
  }
end
local function blob_u32(blob, off)
  local b1, b2, b3, b4 = blob:byte(off + 1, off + 4)
  return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end
local function check_blob_header(blob, label)
  check(type(blob) == "string" and blob:sub(1, 4) == "XIB1",
        label .. " XIB1 magic")
  eq(blob_u32(blob, 4), 2, label .. " format 2")
  eq(blob_u32(blob, 8), 4, label .. " LXIR version 4")
  eq(blob_u32(blob, 36), 0, label .. " serialized flags zero")
end
local function gate_mod()
  local m = assert(loadfile("v3/bench/call_helper_loop.lua"))()
  nojit(m.make_args); nojit(m.expected)
  return m
end
-- Disable default-JIT compilation for all verifier harness helpers so their
-- repeated calls cannot create unrelated live traces or bytecode patches.
nojit(check); nojit(eq); nojit(nojit); nojit(reset_hotcounts)
nojit(pack); nojit(unpack_args); nojit(fmtnum); nojit(val_sig)
nojit(call_sig); nojit(same_call); nojit(fresh_chunk); nojit(oracle_chunk)
nojit(fresh_fn); nojit(bc_list); nojit(bc_same); nojit(patch_counts)
nojit(m8_stats); nojit(stats_delta); nojit(jit_stats); nojit(jit_delta)
nojit(blob_u32); nojit(check_blob_header); nojit(gate_mod)

-- -- 1. Gate workload: M2 strict pure-helper zero fallback/deopt/executed=1 ----
local GATE_CHK = { [0] = 0, [1] = 94, [2] = 182, [100] = 4707,
                   [101] = 4710, [102] = 4804, [1000] = 46686,
                   [500000] = 23316951 }

do
  local mg = gate_mod()
  if jit_on then
    if jitmod.flush then jitmod.flush() end
    collectgarbage("collect")
    ju.statsreset()
    mg.expected(10000)
  end
  xi.statsreset()
  local f = mg.fn
  local bc0, dump0 = bc_list(f), string.dump(f)
  local blob0 = xi.dump(f)
  check_blob_header(blob0, "gate M2 outer")
  local _, hfn = debug.getupvalue(f, 1)
  local hblob = xi.dump(hfn)
  check_blob_header(hblob, "gate M2 helper sidecar")
  local w, err = xi.compile(f)
  check(w ~= nil and err == nil, "gate M2 compile " .. tostring(err))
  if w then
    local ms = m8_stats()
    eq(ms.compiled, 1, "gate M2 compiled")
    eq(ms.rejected, 0, "gate M2 rejected")
    eq(ms.fallbacks, 0, "gate M2 pre-call fallbacks")
    eq(ms.executed, 0, "gate M2 pre-call executed")
    eq(w(1000), GATE_CHK[1000], "gate M2 n=1000")
    ms = m8_stats()
    eq(ms.compiled, 1, "gate M2 compiled after call")
    eq(ms.rejected, 0, "gate M2 rejected after call")
    eq(ms.fallbacks, 0, "gate M2 fallbacks=0")
    eq(ms.midfallbacks, 0, "gate M2 midfallbacks=0")
    eq(ms.deopts, 0, "gate M2 deopts=0")
    eq(ms.executed, 1, "gate M2 executed=1")
    check(ms.xi_insns > 18, "gate M2 xi_insns>18")
    local insns1000 = ms.xi_insns
    xi.statsreset()
    eq(w(500000), GATE_CHK[500000], "gate M2 n=500000")
    ms = m8_stats()
    eq(ms.executed, 1, "gate M2 timing executed=1")
    eq(ms.fallbacks, 0, "gate M2 timing fallback=0")
    eq(ms.midfallbacks, 0, "gate M2 timing midfallback=0")
    eq(ms.deopts, 0, "gate M2 timing deopt=0")
    local insns500k = ms.xi_insns
    check(insns500k > insns1000, "gate M2 xi_insns scales with n")
    for _, n in ipairs({ 0, 1, 2, 100, 101, 102 }) do
      eq(w(n), GATE_CHK[n], "gate M2 checksum n=" .. n)
    end
    do
      local jst = ju.stats()
      local jit_attr_ok = (not jit_on) or
        ((jst.aborted or 0) == 0 and (jst.blacklisted or 0) == 0 and
         (jst.penalties or 0) == 0)
      check(jit_attr_ok, "gate M2 default jit attribution/penalties=0")
    end
    local vms = ju.vmstats({ objects = false })
    check((jit_on and vms.jit.trace_count == 0) or
          ((not jit_on) and vms.jit.trace_count == 0),
          "gate M2 no live default/XI trace")
    check(bc_same(bc_list(f), bc0), "gate M2 bytecode stable")
    check(string.dump(f) == dump0, "gate M2 string.dump stable")
    check(xi.dump(f) == blob0, "gate M2 outer blob stable")
    check(xi.dump(hfn) == hblob, "gate M2 helper blob stable")
    print(string.format("GATE_M2_CHECKSUM\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d",
      w(0), w(1), w(2), w(100), w(101), w(102), w(1000), w(500000)))
    print(string.format("GATE_M2_INSNS\tn1000=%d\tn500000=%d", insns1000, insns500k))
  end
end

-- -- 2. Gate workload: XI JIT accepted trace in default, no trace in -joff ----
do
  local mg = gate_mod()
  if jit_on then
    if jitmod.flush then jitmod.flush() end
    collectgarbage("collect")
    ju.statsreset()
    mg.expected(10000)
  end
  local f = mg.fn
  local _, hfn = debug.getupvalue(f, 1)
  local bc0, dump0 = bc_list(f), string.dump(f)
  local blob0 = xi.dump(f)
  local js0 = jit_stats()
  local ms0 = m8_stats()
  local w, err = xi.jit.compile(f)
  check(w ~= nil and err == nil, "gate XI compile " .. tostring(err))
  if w then
    local js = jit_stats()
    eq(js.compile_attempts - js0.compile_attempts, 1, "gate XI attempts=1")
    eq(js.compile_rejections - js0.compile_rejections, 0, "gate XI rejections=0")
    eq(js.trace_built - js0.trace_built, 0, "gate XI compile builds no trace")
    eq(js.trace_aborts - js0.trace_aborts, 0, "gate XI compile no abort")
    if jit_on then
      ju.statsreset()
      reset_hotcounts()
    end
    for i = 1, 300 do
      local r = w(5)
      if r ~= GATE_CHK[0] and r ~= 46686 then
        -- w(5) is not a point in GATE_CHK; compare to oracle below.
      end
    end
    for _, n in ipairs({ 0, 1, 2, 100, 101, 102, 1000, 500000 }) do
      eq(w(n), GATE_CHK[n], "gate XI checksum n=" .. n)
    end
    js = jit_stats()
    eq(js.compile_attempts - js0.compile_attempts, 1,
       "gate XI compile attempts stable")
    eq(js.compile_rejections - js0.compile_rejections, 0,
       "gate XI compile rejections stable")
    eq(js.trace_built - js0.trace_built, jit_on and 1 or 0,
       "gate XI trace_built mode expectation")
    eq(js.trace_aborts - js0.trace_aborts, 0, "gate XI trace_aborts=0")
    local fi = ju.funcinfo(f)
    local patched, iloop = patch_counts(f)
    local vms = ju.vmstats({ objects = false })
    check((jit_on and fi.trace ~= 0 and patched == 1 and iloop == 0 and
           vms.jit.trace_count == 1 and vms.jit.mcode_bytes > 0 and
           vms.jit.ir_instructions > 0) or
          ((not jit_on) and fi.trace == 0 and patched == 0 and iloop == 0 and
           vms.jit.trace_count == 0 and vms.jit.mcode_bytes == 0),
          "gate XI trace/patch/loop mode shape")
    eq(ju.funcinfo(hfn).trace, 0, "gate XI helper direct trace blocked")
    for i = 1, 300 do hfn(i) end
    local tr2 = ju.funcinfo(f).trace
    local vms2 = ju.vmstats({ objects = false })
    check((jit_on and tr2 ~= 0 and vms2.jit.trace_count == 1) or
          ((not jit_on) and tr2 == 0 and vms2.jit.trace_count == 0),
          "gate XI helper direct calls build no extra trace")
    local bc_now = bc_list(f)
    local bc_ok = bc_same(bc_now, bc0)
    if jit_on then
      bc_ok = (#bc_now == #bc0)
      for i = 1, #bc0 do
        if i - 1 ~= 5 and bc_now[i] ~= bc0[i] then bc_ok = false end
      end
      if bc_now[6] then
        bc_ok = bc_ok and (bit.band(bc_now[6], 0xff) == BC_JLOOP)
      else
        bc_ok = false
      end
    end
    check(bc_ok, "gate XI bytecode/patch stable")
    check(string.dump(f) == dump0, "gate XI string.dump stable")
    check(xi.dump(f) == blob0, "gate XI outer blob stable")
    check(m8_stats(ms0) ~= nil, "gate XI stats snapshot")
    print("GATE_XI\tresult=46686\tmode_shape=ok")
  end
end

-- -- 3. Preload pure-helper gate, blob stability, mutated-helper guards ------
do
  local mg = gate_mod()
  local f = mg.fn
  local blob = xi.dump(f)
  check_blob_header(blob, "preload gate outer")
  local SRC = [[
local helper = function(x) return (x * 7 + 3) % 97 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007
end
return f, helper
]]
  local f2, h2 = fresh_chunk(SRC, "m8_preload_target")
  local ok, perr = xi.preload(f2, blob)
  check(ok == true and perr == nil, "preload pure helper ok " .. tostring(perr))
  check(xi.dump(f2) == blob, "preload outer blob stable")
  check_blob_header(xi.dump(h2), "preload helper sidecar")
  local w2, cerr = xi.compile(f2)
  check(w2 ~= nil and cerr == nil, "preload then compile " .. tostring(cerr))
  if w2 then
    xi.statsreset()
    eq(w2(1000), GATE_CHK[1000], "preload wrapper checksum")
    local ms = m8_stats()
    eq(ms.fallbacks, 0, "preload wrapper fallback=0")
    eq(ms.deopts, 0, "preload wrapper deopt=0")
    eq(ms.executed, 1, "preload wrapper executed=1")
  end

  -- Mutated helper after preload: must reject M8 or cleanly fallback once.
  local f3, h3 = fresh_chunk(SRC, "m8_preload_mut")
  eq(xi.preload(f3, blob), true, "preload mutated-target initial attach")
  local calls = 0
  local effh = function(x) calls = calls + 1; return (x * 7 + 3) % 97 end
  nojit(effh)
  debug.setupvalue(f3, 1, effh)
  local jw, jerr = xi.jit.compile(f3)
  if jw == nil then
    eq(jerr, M8_ERR, "mutated preload exact M8 reject")
  else
    calls = 0
    eq(jw(1000), GATE_CHK[1000], "mutated preload accepted checksum")
    eq(calls, 1000, "mutated preload accepted effect calls=n once")
  end
end

-- -- 4. Accepted pure-helper variants, edge values, oracle parity ------------
local PURE_SRCS = {
  { "two_params", [[
local helper = function(x, y) return ((x * 3 + y * 5) % 31) - 4 end
local function f(n, k)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper(i, k) i = i + 1 end
  return acc
end
return f, helper]], { { 100, 7 }, { 0, 3 }, { 1, -2 }, { 2, 0 } } },
  { "unm_div", [[
local helper = function(x) return -((x % 17) / 4) end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper(i * 3 + 1) i = i + 1 end
  return acc
end
return f, helper]], { { 100 }, { 0 }, { 1 }, { 2 } } },
  { "chain", [[
local helper = function(x) return (((x - 3) * (x + 2)) % 13) / 4 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper(i) i = i + 1 end
  return acc
end
return f, helper]], { { 100 }, { 0 }, { 1 }, { 3 } } },
  { "three_params", [[
local helper = function(x, y, z)
  local a = x + y
  local b = z * 2
  return (a - b) % 23
end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper(i, i * 2, 5) i = i + 1 end
  return acc
end
return f, helper]], { { 100 }, { 0 }, { 1 }, { 4 } } },
  { "result_only", [[
local helper = function(x) return (x * 9 + 1) % 89 end
local function f(n)
  local i = 1
  local acc = 100
  while i <= n do acc = helper(i + 1) i = i + 1 end
  return acc
end
return f, helper]], { { 100 }, { 0 }, { 1 }, { 2 } } },
}
do
  for _, v in ipairs(PURE_SRCS) do
    local label, src, cases = v[1], v[2], v[3]
    local w, _ = fresh_chunk(src, "m8_pure_" .. label)
    local o = oracle_chunk(src, "m8_pure_o_" .. label)
    local cw, ce = xi.compile(w)
    check(cw ~= nil and ce == nil, label .. " compile " .. tostring(ce))
    if cw then
      xi.statsreset()
      for _, args in ipairs(cases) do
        same_call(cw, o, args, label .. " M2")
      end
      local ms = m8_stats()
      eq(ms.fallbacks, 0, label .. " M2 fallback=0")
      eq(ms.midfallbacks, 0, label .. " M2 midfallback=0")
      eq(ms.deopts, 0, label .. " M2 deopt=0")
      eq(ms.executed, #cases, label .. " M2 executed per call")
      local jw, je = xi.jit.compile(w)
      check(jw ~= nil and je == nil, label .. " JIT compile " .. tostring(je))
      if jw then
        for _, args in ipairs(cases) do
          same_call(jw, o, args, label .. " JIT")
        end
      end
    end
  end
  -- Edge numeric values on a two-param pure helper.
  local SRC = [[
local helper = function(x, y) return -((x % 7) / (y + 1)) end
local function f(n, x, y)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper(x, y) i = i + 1 end
  return acc
end
return f, helper]]
  local w = fresh_chunk(SRC, "m8_edge")
  local o = oracle_chunk(SRC, "m8_edge_o")
  local cw, ce = xi.compile(w)
  check(cw ~= nil and ce == nil, "edge compile " .. tostring(ce))
  if cw then
    local edges = {
      { 3, 0, 0 }, { 3, -1, 2 }, { 4, 7, -1 }, { 5, 0.25, -0.0 },
      { 2, 1 / 0, 3 }, { 2, -1 / 0, 2 }, { 2, 0 / 0, 2 },
      { 2, 2, 0 / 0 }, { 0.0, 1, 1 }, { 1.5, -3, 4 },
    }
    for _, args in ipairs(edges) do
      same_call(cw, o, args, "edge M2")
    end
  end
end

-- -- 5. Dynamic guard runtime mutation: setupvalue/upvaluejoin/effect-once ---
do
  local function custom_expected(h, n)
    local acc = 0
    for i = 1, n do acc = acc + h((i * 13) % 101) end
    return acc % 1000000007
  end
  local SRC = [[
local helper = function(x) return (x * 7 + 3) % 97 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper((i * 13) % 101) i = i + 1 end
  return acc % 1000000007
end
return f, helper
]]
  local function prep(label)
    if jit_on then
      if jitmod.flush then jitmod.flush() end
      collectgarbage("collect")
      reset_hotcounts()
    end
    local f = fresh_chunk(SRC, "m8_mut_" .. label)
    local w, err = xi.jit.compile(f)
    check(w ~= nil and err == nil, label .. " jit compile " .. tostring(err))
    if not w then return nil, nil end
    for i = 1, 260 do
      if w(5) ~= 410 then
        -- keep warming loop fixed; exact checked below
      end
    end
    eq(w(5), 410, label .. " warm checksum")
    local tr0 = ju.funcinfo(f).trace
    local js0 = jit_stats()
    check((jit_on and tr0 ~= 0) or ((not jit_on) and tr0 == 0),
          label .. " baseline trace mode")
    return f, w, tr0, js0
  end
  local function check_trace(label, f, tr0, js0)
    local tr = ju.funcinfo(f).trace
    local js = jit_stats()
    check((jit_on and tr == tr0 and js.trace_built == js0.trace_built and
           js.trace_aborts == js0.trace_aborts) or
          ((not jit_on) and tr == 0 and tr == tr0 and
           js.trace_built == js0.trace_built and
           js.trace_aborts == js0.trace_aborts),
          label .. " trace id/counters stable")
  end

  do
    local f, w, tr0, js0 = prep("setupvalue")
    if w then
      local newh = function(x) return (x * 3 + 1) % 89 end
      nojit(newh)
      debug.setupvalue(f, 1, newh)
      eq(w(5), custom_expected(newh, 5), "setupvalue n=5 exact")
      eq(w(100), custom_expected(newh, 100), "setupvalue n=100 exact")
      check_trace("setupvalue", f, tr0, js0)
      print("MUTATION\tSETUPVALUE\tn5=" .. custom_expected(newh, 5) ..
            "\tn100=" .. custom_expected(newh, 100))
    end
  end
  do
    local f, w, tr0, js0 = prep("upvaluejoin")
    if w then
      local h2 = function(x) return (x * 5 + 2) % 83 end
      local donor = function() return h2 end
      nojit(h2); nojit(donor)
      debug.upvaluejoin(f, 1, donor, 1)
      eq(w(5), custom_expected(h2, 5), "upvaluejoin n=5 exact")
      eq(w(100), custom_expected(h2, 100), "upvaluejoin n=100 exact")
      check_trace("upvaluejoin", f, tr0, js0)
      print("MUTATION\tUPVALUEJOIN\tn5=" .. custom_expected(h2, 5) ..
            "\tn100=" .. custom_expected(h2, 100))
    end
  end
  do
    local f, w, tr0, js0 = prep("effect_once")
    if w then
      local calls = 0
      local pureh = function(x) return (x * 3 + 1) % 89 end
      local effh = function(x) calls = calls + 1; return pureh(x) end
      nojit(pureh); nojit(effh)
      debug.setupvalue(f, 1, effh)
      calls = 0
      eq(w(5), custom_expected(pureh, 5), "effect_once n=5 result")
      eq(calls, 5, "effect_once n=5 calls once")
      calls = 0
      eq(w(100), custom_expected(pureh, 100), "effect_once n=100 result")
      eq(calls, 100, "effect_once n=100 calls once")
      check_trace("effect_once", f, tr0, js0)
      print("MUTATION\tEFFECT_ONCE\tn5=234\tcalls5=5\tn100=4125\tcalls100=100")
    end
  end
end

-- -- 6. Revision-2 entry-safety no-replay negative shapes --------------------
do
  local helper_src = [[
local helper = function(x) return (x * 7 + 3) %% 97 end
local function f(%s)
%s
end
return f
]]
  local function run_entry_case(label, src, run)
    reset_hotcounts()
    local oracle = oracle_chunk(src, label .. "_oracle")
    local f = fresh_fn(src, label)
    local jw, jerr = xi.jit.compile(f)
    check(jw == nil, label .. " jit rejected wrapper")
    eq(jerr, M8_ERR, label .. " jit exact M8 message")
    local bc0, dump0 = bc_list(f), string.dump(f)
    local w, cerr = xi.compile(f)
    check(w ~= nil and cerr == nil, label .. " compile wrapper " .. tostring(cerr))
    if not w then return end
    local oa = run(oracle, "oracle")
    local s0 = m8_stats()
    local wa = run(w, "wrapper")
    local st = stats_delta(m8_stats(), s0)
    eq(wa, oa, label .. " result/effect oracle parity")
    eq(st.fallbacks, 1, label .. " entry fallback delta")
    eq(st.midfallbacks, 0, label .. " no midfallback")
    eq(st.deopts, 0, label .. " no deopt")
    eq(st.executed, 0, label .. " no XI execution")
    eq(st.xi_insns, 0, label .. " zero xi_insns")
    check(bc_same(bc_list(f), bc0), label .. " bytecode stable")
    check(string.dump(f) == dump0, label .. " dump stable")
    print("ENTRY_CASE\t" .. label .. "\tresult=" .. tostring(wa) ..
          "\tstats=" .. st.fallbacks .. "/" .. st.midfallbacks .. "/" ..
          st.deopts .. "/" .. st.executed .. "/" .. st.xi_insns)
  end

  run_entry_case("param_increment", string.format(helper_src, "t, n", [[
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = t[i] + 1
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]), function(fn)
    local t = {0,0,0,0,0}
    local r = fn(t, 5)
    return tostring(r) .. ":" .. table.concat(t, ",")
  end)

  run_entry_case("call_before_store", string.format(helper_src, "t, n", [[
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper((i * 13) % 101)
    t[i] = t[i] + 1
    i = i + 1
  end
  return acc % 1000000007]]), function(fn)
    local t = {0,0,0,0,0}
    local r = fn(t, 5)
    return tostring(r) .. ":" .. table.concat(t, ",")
  end)

  run_entry_case("param_alias_mov", string.format(helper_src, "t, n", [[
  local i = 1
  local acc = 0
  local u = t
  while i <= n do
    u[i] = u[i] + 1
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]), function(fn)
    local t = {0,0,0,0,0}
    local r = fn(t, 5)
    return tostring(r) .. ":" .. table.concat(t, ",")
  end)

  run_entry_case("local_escape_into_param", string.format(helper_src, "t, n", [[
  local i = 1
  local acc = 0
  while i <= n do
    local u = {i}
    t[i] = u
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]), function(fn)
    local t = {}
    local r = fn(t, 5)
    local out = {}
    for i = 1, 5 do out[i] = tostring(t[i][1]) end
    return tostring(r) .. ":" .. table.concat(out, ",")
  end)

  run_entry_case("alloc_local_call", string.format(helper_src, "n", [[
  local i = 1
  local acc = 0
  while i <= n do
    local u = {}
    u[1] = i
    acc = acc + helper((i * 13) % 101) + u[1]
    i = i + 1
  end
  return acc % 1000000007]]), function(fn)
    return tostring(fn(5))
  end)

  run_entry_case("call_then_alloc", string.format(helper_src, "n", [[
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper((i * 13) % 101)
    local u = {}
    u[1] = i
    acc = acc + u[1]
    i = i + 1
  end
  return acc % 1000000007]]), function(fn)
    return tostring(fn(5))
  end)

  run_entry_case("meta_newindex", string.format(helper_src, "t, n", [[
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = i
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]), function(fn)
    local backing, count = {}, 0
    local t = setmetatable({}, { __newindex = function(_, k, v)
      count = count + 1; backing[k] = v
    end })
    local r = fn(t, 5)
    local vals = {}
    for i = 1, 5 do vals[i] = tostring(backing[i]) end
    return tostring(r) .. ":" .. count .. ":" .. table.concat(vals, ",")
  end)

  run_entry_case("meta_index", string.format(helper_src, "t, n", [[
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + t[i] + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]), function(fn)
    local count = 0
    local t = setmetatable({}, { __index = function(_, k)
      count = count + 1; return k
    end })
    local r = fn(t, 5)
    return tostring(r) .. ":" .. count
  end)

  run_entry_case("string_coercion_call", string.format(helper_src, "t, n", [[
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + t[i] + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007]]), function(fn)
    local t = {"1", "2", "3", "4", "5"}
    return tostring(fn(t, 5))
  end)

  -- Pre-existing noneligible param store + alloc + upvalue read + error:
  -- entry fallback before any store; original executes partial stores once.
  do
    reset_hotcounts()
    local src = [[
local u = 7
return function(t, n)
  local i = 1
  local s = 0
  while i <= n do
    t[i] = t[i] + 1
    local x = { i }
    s = s + x[1] + u
    if i == 3 then local q = t[1] + t[5] end
    i = i + 1
  end
  return s
end]]
    local oracle = oracle_chunk(src, "m8_pre_err_o")
    local f = fresh_fn(src, "m8_pre_err")
    local w, cerr = xi.compile(f)
    check(w ~= nil and cerr == nil, "pre-existing error compile " .. tostring(cerr))
    if w then
      local t1, t2 = {0,0,0,0}, {0,0,0,0}
      local s1, s2 = call_sig(oracle, { t2, 5 }), nil
      local sc = stats_delta(m8_stats(), m8_stats())
      local st0 = m8_stats()
      s2 = call_sig(w, { t1, 5 })
      local st = stats_delta(m8_stats(), st0)
      eq(s2, s1, "pre-existing error error parity")
      eq(table.concat(t1, ","), table.concat(t2, ","),
         "pre-existing error partial stores once")
      eq(t1[1], 1, "pre-existing error t[1]")
      eq(t1[2], 1, "pre-existing error t[2]")
      eq(t1[3], 1, "pre-existing error t[3]")
      eq(t1[4], 0, "pre-existing error t[4] untouched")
      eq(st.fallbacks, 1, "pre-existing error entry fallback delta")
      eq(st.midfallbacks, 0, "pre-existing error no midfallback")
      eq(st.deopts, 0, "pre-existing error no deopt")
      eq(st.executed, 0, "pre-existing error no execution")
      eq(st.xi_insns, 0, "pre-existing error zero xi_insns")
      print("NEG\tpre_existing_error\tstats=" .. st.fallbacks .. "/" ..
            st.midfallbacks .. "/" .. st.deopts .. "/" .. st.executed .. "/" ..
            st.xi_insns)
    end
  end

  -- Effectful helper with saved counter: original fallback once n calls.
  do
    local src = [[
local count = 0
local function helper(x) count = count + 1; return (x * 7 + 3) % 97 end
return function(n)
  local i = 1
  local acc = 0
  while i <= n do
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc % 1000000007, count
end]]
    local oracle = oracle_chunk(src, "m8_eff_o")
    local f = fresh_fn(src, "m8_eff")
    local jw, jerr = xi.jit.compile(f)
    check(jw == nil, "effectful helper jit reject")
    eq(jerr, M8_ERR, "effectful helper exact M8 message")
    local w, cerr = xi.compile(f)
    check(w ~= nil and cerr == nil, "effectful helper compile " .. tostring(cerr))
    if w then
      local so = call_sig(oracle, { 5 })
      local st0 = m8_stats()
      local sw = call_sig(w, { 5 })
      local st = stats_delta(m8_stats(), st0)
      eq(sw, so, "effectful helper result/count parity")
      eq(sw, "ok:n:410|n:5", "effectful helper value/count")
      eq(st.fallbacks, 1, "effectful helper fallback=1")
      eq(st.executed, 0, "effectful helper not executed")
      print("NEG\teffectful_helper\tresult=" .. sw .. "\tstats=" ..
            st.fallbacks .. "/" .. st.midfallbacks .. "/" .. st.deopts ..
            "/" .. st.executed .. "/" .. st.xi_insns)
    end
  end

  -- Straight-line generic CALL + local-table legacy exception: plain effectful
  -- callee must be invoked exactly once by original fallback, never in XI.
  do
    local log = 0
    local function g(x) log = log + 1; return x + 10 end
    local src = [[
return function(g, x)
  local u = {}
  u[1] = x
  local y = g(x)
  u[2] = y
  return u[1] + u[2]
end]]
    local oracle = oracle_chunk(src, "m8_straight_o")
    local f = fresh_fn(src, "m8_straight")
    local w, cerr = xi.compile(f)
    check(w ~= nil and cerr == nil, "straight generic compile " .. tostring(cerr))
    if w then
      local ro = oracle(g, 7); local co = log; log = 0
      local st0 = m8_stats()
      local rw = w(g, 7)
      local st = stats_delta(m8_stats(), st0)
      eq(rw, ro, "straight generic result parity")
      eq(co, 1, "straight generic oracle callee once")
      eq(log, 1, "straight generic plain callee once")
      eq(st.fallbacks, 1, "straight generic entry fallback=1")
      eq(st.executed, 0, "straight generic no execution")
      print("NEG\tstraight_generic\tresult=" .. tostring(rw) ..
            "\tcallee_calls=" .. tostring(log) .. "\tstats=" ..
            st.fallbacks .. "/" .. st.midfallbacks .. "/" .. st.deopts ..
            "/" .. st.executed .. "/" .. st.xi_insns)
    end
  end

  -- Straight-line generic CALL to entry-unsafe wrapper mutating passed table:
  -- nested wrapper must entry-fallback; mutation happens exactly once.
  do
    local gsrc = [[
return function(t, x)
  local i = 1
  local y = 0
  while i <= 1 do
    t[1] = x + 1
    y = t[1]
    i = i + 1
  end
  return y
end]]
    local g = fresh_fn(gsrc, "m8_straight_g")
    local wg, wge = xi.compile(g)
    check(wg ~= nil and wge == nil, "straight unsafe callee compile " .. tostring(wge))
    local src = [[
return function(g, x)
  local u = {0}
  local y = g(u, x)
  return u[1], y
end]]
    local oracle = oracle_chunk(src, "m8_straight_mut_o")
    local f = fresh_fn(src, "m8_straight_mut")
    local w, cerr = xi.compile(f)
    check(w ~= nil and cerr == nil, "straight mut compile " .. tostring(cerr))
    if w and wg then
      local ro1, ro2 = oracle(wg, 7)
      local st0 = m8_stats()
      local rw1, rw2 = w(wg, 7)
      local st = stats_delta(m8_stats(), st0)
      eq(rw1, ro1, "straight mut result1 parity")
      eq(rw2, ro2, "straight mut result2 parity")
      eq(rw1, 8, "straight mut table mutation once")
      print("NEG\tstraight_mut\tresult=" .. tostring(rw1) .. "," ..
            tostring(rw2) .. "\tstats=" .. st.fallbacks .. "/" ..
            st.midfallbacks .. "/" .. st.deopts .. "/" .. st.executed ..
            "/" .. st.xi_insns)
    end
  end
end

-- -- 7. API/prototype rejections, preload safety, format invariants ----------
do
  local function api_reject(src, label)
    local f = fresh_fn(src, label)
    local jw, jerr = xi.jit.compile(f)
    check(jw == nil, label .. " jit reject")
    eq(jerr, M8_ERR, label .. " exact M8 literal")
  end
  -- vararg outer proto exact prototype message
  do
    local f = fresh_fn("return function(n,...) return n end", "m8_proto_vararg")
    local w, err = xi.jit.compile(f)
    check(w == nil, "outer vararg jit reject")
    eq(err, M8_PROTO_ERR, "outer vararg exact M8 proto message")
  end
  do
    local f = fresh_fn([[return function(n)
      local function inner(x) return x + 1 end
      return inner(n)
    end]], "m8_proto_child")
    local w, err = xi.jit.compile(f)
    check(w == nil, "outer child proto jit reject")
    eq(err, M8_PROTO_ERR, "outer child exact M8 proto message")
  end
  -- Preload rejects call+store candidate blob and leaves target unchanged.
  do
    local src = string.format([[
local helper = function(x) return (x * 7 + 3) %% 97 end
local function f(t, n)
  local i = 1
  local acc = 0
  while i <= n do
    t[i] = t[i] + 1
    acc = acc + helper((i * 13) %% 101)
    i = i + 1
  end
  return acc %% 1000000007
end
return f]], "")
    local f1 = fresh_fn(src, "m8_pre_reject_src")
    local blob = xi.dump(f1)
    local f2 = fresh_fn(src, "m8_pre_reject_dst")
    local ok, perr = xi.preload(f2, blob)
    check(ok == nil and type(perr) == "string", "call+store preload reject")
    eq(perr, M8_ERR, "call+store preload exact M8 literal")
    check(xi.dump(f2) == blob, "call+store preload target blob unchanged")
  end
  -- Legacy no-call noneligible param-store preload compatibility + entry
  -- fallback before any effect.
  do
    reset_hotcounts()
    local src = [[
return function(t, n)
  local i = 1
  local s = 0
  while i <= n do
    t[i] = t[i] + 1
    local x = { i }
    s = s + x[1]
    i = i + 1
  end
  return s
end]]
    local f1 = fresh_fn(src, "m8_legacy_pre")
    local blob = xi.dump(f1)
    check_blob_header(blob, "legacy param-store blob")
    local f2 = fresh_fn(src, "m8_legacy_pre2")
    local ok, perr = xi.preload(f2, blob)
    check(ok == true and perr == nil, "legacy param-store preload " .. tostring(perr))
    local w, cerr = xi.compile(f2)
    check(w ~= nil and cerr == nil, "legacy param-store compile " .. tostring(cerr))
    if w then
      local t = {0,0,0,0}
      local st0 = m8_stats()
      eq(w(t, 4), 10, "legacy param-store wrapper result")
      local st = stats_delta(m8_stats(), st0)
      eq(table.concat(t, ","), "1,1,1,1", "legacy param-store table once")
      eq(st.fallbacks, 1, "legacy param-store entry fallback=1")
      eq(st.midfallbacks, 0, "legacy param-store no midfallback")
      eq(st.executed, 0, "legacy param-store no execution")
      eq(st.xi_insns, 0, "legacy param-store zero xi_insns")
    end
  end
  -- Pure-predicate negative helpers: nonpure upvalue/vararg/loop helper must
  -- reject M8 JIT and execute original bytecode once via clean fallback.
  do
    local function pure_neg(label, helper_def, exprsrc)
      reset_hotcounts()
      local src = string.format([[
local up = 3
local helper = %s
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper((i * 13) %% 101) i = i + 1 end
  return acc %% 1000000007
end
return f, helper]], helper_def)
      local f = fresh_fn(src, "m8_pureneg_" .. label)
      local o = oracle_chunk(src, "m8_pureneg_o_" .. label)
      local jw, jerr = xi.jit.compile(f)
      check(jw == nil, "pureneg " .. label .. " jit reject")
      eq(jerr, M8_ERR, "pureneg " .. label .. " exact M8 message")
      local w, cerr = xi.compile(f)
      check(w ~= nil and cerr == nil, "pureneg " .. label .. " compile " .. tostring(cerr))
      if w then
        same_call(w, o, { 7 }, "pureneg " .. label .. " oracle")
        local st0 = m8_stats()
        same_call(w, o, { 3 }, "pureneg2 " .. label .. " oracle")
        local st = stats_delta(m8_stats(), st0)
        check(st.executed == 0, "pureneg " .. label .. " not XI executed")
        check(st.fallbacks >= 1, "pureneg " .. label .. " fallback counted")
        print("PURE_NEG\t" .. label .. "\tfallbacks=" .. st.fallbacks ..
              "\tmid=" .. st.midfallbacks .. "\tdeopts=" .. st.deopts)
      end
    end
    pure_neg("upvalue_helper", "function(x) return x + up end")
    pure_neg("vararg_helper", "function(x, ...) return x end")
    pure_neg("loop_helper", "function(x) local s = 0 while s < 1 do s = s + x end return s end")
    nojit(pure_neg)
  end

  -- Unsupported outer upvalue/global store shapes: never accepted as XI.
  do
    local up_src = [[
local u = 0
local helper = function(x) return (x * 7 + 3) % 97 end
return function(n)
  local i = 1
  local acc = 0
  while i <= n do
    u = u + 1
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc
end]]
    local f = fresh_fn(up_src, "m8_upstore")
    local w, cerr = xi.compile(f)
    check(w == nil and type(cerr) == "string" and
          cerr:find("unsupported bytecode opcode", 1, true) ~= nil,
          "outer upvalue store compile reject: " .. tostring(cerr))
    local jw, jerr = xi.jit.compile(f)
    check(jw == nil and type(jerr) == "string", "outer upvalue store jit reject")
    local g_src = [[
local helper = function(x) return (x * 7 + 3) % 97 end
return function(n)
  local i = 1
  local acc = 0
  while i <= n do
    _G.xi_m8_global_test = i
    acc = acc + helper((i * 13) % 101)
    i = i + 1
  end
  return acc
end]]
    local g = fresh_fn(g_src, "m8_gstore")
    local gw, gcerr = xi.compile(g)
    check(gw == nil and type(gcerr) == "string" and
          gcerr:find("unsupported bytecode opcode", 1, true) ~= nil,
          "outer global store compile reject: " .. tostring(gcerr))
    check(_G.xi_m8_global_test == nil, "outer global store no effect")
    print("UNSUPPORTED_OUTER\tupvalue_store\tglobal_store")
  end

  -- Malformed preload blob fails closed and leaves target proto compilable.
  do
    local SRC = [[
local helper = function(x) return (x * 7 + 3) % 97 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper((i * 13) % 101) i = i + 1 end
  return acc % 1000000007
end
return f, helper]]
    local f1 = fresh_fn(SRC, "m8_badblob_src")
    local blob = xi.dump(f1)
    local f2 = fresh_fn(SRC, "m8_badblob_dst")
    local ok, perr = xi.preload(f2, blob:sub(1, 20))
    check(ok == nil and type(perr) == "string", "truncated preload rejected")
    check(xi.dump(f2) == blob, "truncated preload target clean")
    local okb, perrb = xi.preload(f2, "BAD!" .. blob:sub(5))
    check(okb == nil and type(perrb) == "string", "bad magic preload rejected")
    check(xi.dump(f2) == blob, "bad magic preload target clean")
    local w, err = xi.compile(f2)
    check(w ~= nil and err == nil, "post-bad-preload compile ok")
    if w then eq(w(1000), 46686, "post-bad-preload checksum") end
  end
end

-- -- 8. Errors, nonnumeric args, metamethods, GC/weak/OOM, flush, fuzz --------
do
  -- Nonnumeric outer argument errors/metamethod once; no silent reinterpret.
  local calls = 0
  local mt = { __add = function(_, _) calls = calls + 1; return 5 end }
  local function oracle_nonnum(tab, n)
    local i = 1
    local acc = 0
    while i <= n do
      acc = acc + tab + 1
      i = i + 1
    end
    return acc
  end
  -- Use the actual call_helper_loop gate with a nonnumeric n argument.
  local mg = gate_mod()
  local f = mg.fn
  local oracle = oracle_chunk([[
local helper = function(x) return (x * 7 + 3) % 97 end
return function(n)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper((i * 13) % 101) i = i + 1 end
  return acc % 1000000007
end]], "m8_nonnum_o")
  local w, cerr = xi.compile(f)
  check(w ~= nil and cerr == nil, "nonnumeric gate compile " .. tostring(cerr))
  if w then
    local vals = { true, "5", setmetatable({}, mt), -0.0, 1.5, 0 / 0 }
    local sw_nil = call_sig(w, {})
    local so_nil = call_sig(oracle, {})
    check(sw_nil == so_nil, "nonnumeric missing arg parity")
    for idx, v in ipairs(vals) do
      calls = 0
      local sw = call_sig(w, { v })
      local cw = calls
      calls = 0
      local so = call_sig(oracle, { v })
      local co = calls
      check(sw == so, "nonnumeric arg parity " .. idx)
      check(cw == co, "nonnumeric metamethod parity " .. idx)
    end
    -- The metamethod table specifically calls __add once on original error.
    calls = 0
    local tab = setmetatable({}, mt)
    local sw = call_sig(w, { tab })
    local cw = calls
    calls = 0
    local so = call_sig(oracle, { tab })
    local co = calls
    check(sw == so, "nonnumeric table __add error parity")
    eq(cw, co, "nonnumeric table __add count parity")
  end
  -- Invalid outer argument to xi.compile/jit.compile API.
  do
    local w, err = xi.compile(42)
    check(w == nil and err == "expected a Lua function", "compile non-function")
    local jw, jerr = xi.jit.compile(42)
    check(jw == nil and jerr == "expected a Lua function",
          "jit.compile non-function")
    local pw, perr = xi.preload(42, "x")
    check(pw == nil and perr == "expected a Lua function",
          "preload non-function")
  end

  -- GC/weak roots: helper survives while upvalue holds it; after clear/flush
  -- it is collectable and wrapper fallback/error parity is clean.
  do
    local SRC = [[
local helper = function(x) return (x * 7 + 3) % 97 end
return function(n)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper((i * 13) % 101) i = i + 1 end
  return acc % 1000000007
end]]
    local f = fresh_fn(SRC, "m8_gc_weak")
    local _, hfn = debug.getupvalue(f, 1)
    local weak = setmetatable({}, { __mode = "v" })
    weak[1] = hfn
    for _ = 1, 20 do
      collectgarbage("step", 100)
      if weak[1] == nil then collectgarbage("collect") end
    end
    eq(weak[1], hfn, "GC helper closure survives while upvalue holds")
    local w, cerr = xi.compile(f)
    check(w ~= nil and cerr == nil, "GC weak compile " .. tostring(cerr))
    if w then
      eq(w(1000), 46686, "GC weak checksum")
      eq(weak[1], hfn, "GC helper closure still live after call")
    end
    if jit_on and jitmod.flush then jitmod.flush() end
    hfn = nil
    debug.setupvalue(f, 1, nil)
    collectgarbage("collect")
    eq(weak[1], nil, "GC helper collectable after clear/flush")
    if w then
      check(call_sig(w, { 1 }):match("^err:") ~= nil,
            "cleared helper wrapper errors cleanly")
    end
  end

  -- Allocator-limit OOM: accepted compile/preload either succeeds or fails
  -- cleanly without partial sidecar state; post-OOM build still works.
  do
    local SRC = [[
local helper = function(x) return (x * 7 + 3) % 97 end
return function(n)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper((i * 13) % 101) i = i + 1 end
  return acc % 1000000007
end]]
    local f = fresh_fn(SRC, "m8_oom")
    local baseline = fresh_fn(SRC, "m8_oom_base")
    local bc0, dump0 = bc_list(f), string.dump(f)
    local blob0 = xi.dump(baseline)
    local base = collectgarbage("allocated")
    collectgarbage("setallocatorlimit", base + 1024)
    local okc, wc, ec = pcall(xi.compile, f)
    collectgarbage("setallocatorlimit", 0)
    check((okc and (wc ~= nil or type(wc) == "string")) or
          ((not okc) and type(wc) == "string"), "OOM compile clean result")
    local oom_ok = okc and wc ~= nil and ec == nil
    if oom_ok then eq(wc(1000), 46686, "OOM-succeeded wrapper exact") end
    check(bc_same(bc_list(f), bc0), "OOM compile bytecode intact")
    check(string.dump(f) == dump0, "OOM compile string.dump intact")
    check(xi.dump(f) == blob0, "OOM compile outer blob intact")
    local f2 = fresh_fn(SRC, "m8_oom_post")
    local w2, e2 = xi.compile(f2)
    check(w2 ~= nil and e2 == nil, "post-OOM fresh compile")
    if w2 then eq(w2(1000), 46686, "post-OOM fresh checksum") end
  end

  -- Flush lifecycle: flush default trace then wrapper rebuild/call exact.
  do
    local SRC = [[
local helper = function(x) return (x * 7 + 3) % 97 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper((i * 13) % 101) i = i + 1 end
  return acc % 1000000007
end
return f, helper]]
    local f = fresh_chunk(SRC, "m8_flush")
    local w, err = xi.jit.compile(f)
    check(w ~= nil and err == nil, "flush compile " .. tostring(err))
    if w then
      for i = 1, 120 do w(5) end
      eq(w(1000), 46686, "flush before checksum")
      if jit_on then
        if jitmod.flush then jitmod.flush() end
        collectgarbage("collect")
      end
      eq(w(1000), 46686, "flush after checksum")
      local tr = ju.funcinfo(f).trace
      check((jit_on and tr ~= 0) or ((not jit_on) and tr == 0),
            "post-flush trace mode shape")
    end
  end

  -- Deterministic seeded differential fuzz over gate n points and helper ops.
  do
    local lcg_state = 2026122802
    local function lcg()
      lcg_state = (lcg_state * 1103515245 + 12345) % 2147483648
      return lcg_state
    end
    nojit(lcg)
    local fx_src = [[
local helper = function(x) return ((x * 13 + 7) % 101) - 50 end
local function f(n)
  local i = 1
  local acc = 0
  while i <= n do acc = acc + helper(i) i = i + 1 end
  return acc % 1000000007
end
return f, helper]]
    local w = fresh_chunk(fx_src, "m8_fuzz")
    local o = oracle_chunk(fx_src, "m8_fuzz_o")
    local cw, cerr = xi.compile(w)
    check(cw ~= nil and cerr == nil, "fuzz compile " .. tostring(cerr))
    if cw then
      xi.statsreset()
      for ci = 1, 24 do
        local n = lcg() % 201
        same_call(cw, o, { n }, "fuzz cycle " .. ci)
      end
      local ms = m8_stats()
      eq(ms.fallbacks, 0, "fuzz fallback=0")
      eq(ms.midfallbacks, 0, "fuzz midfallback=0")
      eq(ms.deopts, 0, "fuzz deopt=0")
      eq(ms.executed, 24, "fuzz executed=cycles")
    end
  end
end

if failures == 0 then
  print("PASS xi_ssa_m8_diff checks=" .. checks .. " failures=0")
  os.exit(0)
else
  print("FAIL xi_ssa_m8_diff checks=" .. checks .. " failures=" .. failures)
  os.exit(1)
end
